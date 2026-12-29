import AppKit
import BosunHelperKit
import Foundation
import ServiceManagement

/// Bosun's side of the root helper: installs it (a launch daemon the user
/// approves once), talks to it over XPC, and runs `DriverPipeline` on every
/// key from the keyboards it took over. Key handling lives on `queue`, never
/// the main thread; the heartbeat comes from that same queue, so if key
/// handling ever stalls the helper lets go of the keyboards within seconds.
final class DriverMode: NSObject, BosunHelperClientProtocol, @unchecked Sendable {
    enum Install: Equatable {
        case notRegistered, requiresApproval, enabled, notFound
    }

    /// Main-thread callbacks.
    var onStatus: (HelperStatus?) -> Void = { _ in }
    var onLaunch: (String) -> Void = { _ in }

    private let queue = DispatchQueue(label: "bosun.driver", qos: .userInteractive)
    // queue only
    private var pipeline = DriverPipeline()
    private var proxy: BosunHelperProtocol?
    private var heartbeat: DispatchSourceTimer?
    // main only
    private var connection: NSXPCConnection?
    private var retry: DispatchWorkItem?
    private(set) var connected = false
    private var replacedHelper = false
    private var replacing = false
    /// Set while the helper is unregistered on purpose, so that quitting halfway
    /// through a replacement is finished at the next start.
    private static let replacingKey = "driver.replacingHelper"

    private var service: SMAppService { .daemon(plistName: HelperConstants.daemonPlist) }

    var install: Install {
        switch service.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws {
        try service.register()
        Log.info("helper registered (\(install))", "driver")
    }

    func unregister() {
        disconnect()
        UserDefaults.standard.removeObject(forKey: Self.replacingKey)
        try? service.unregister()
        Log.info("helper unregistered", "driver")
    }

    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: Connection (main thread)

    func connect() {
        guard connection == nil, !replacing else { return }
        retry?.cancel()
        let connection = NSXPCConnection(machServiceName: HelperConstants.machService, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: BosunHelperProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: BosunHelperClientProtocol.self)
        connection.exportedObject = self
        connection.setCodeSigningRequirement(
            "identifier \"\(HelperConstants.helperIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(HelperConstants.teamID)\"")
        connection.invalidationHandler = { [weak self] in DispatchQueue.main.async { self?.lost("invalidated") } }
        connection.interruptionHandler = { [weak self] in DispatchQueue.main.async { self?.lost("interrupted") } }
        connection.resume()
        self.connection = connection
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            Log.info("helper call failed: \(error.localizedDescription)", "driver")
        } as? BosunHelperProtocol
        queue.async { self.proxy = proxy }
        proxy?.hello(version: HelperConstants.version) { [weak self] version, data in
            DispatchQueue.main.async { self?.greeted(version: version, data) }
        }
    }

    private func greeted(version: Int, _ data: Data) {
        guard connection != nil else { return }
        if version != HelperConstants.version {
            replaceHelper()
            return
        }
        connected = true
        Log.info("connected to the helper", "driver")
        startHeartbeat()
        onStatus(HelperStatus.decode(data))
    }

    /// An older helper is still running from before an update. It quits by itself,
    /// which puts fans and Wi-Fi back; registering again makes launchd read the
    /// new plist, which it otherwise keeps from the first install.
    private func replaceHelper() {
        // Closing the connection right away would drop the message.
        queue.async { self.proxy?.quit() }
        let old = connection
        let register = !replacedHelper
        replacedHelper = true
        replacing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            // Unless `lost` saw the helper go and cleaned up already.
            if self.connection === old, old != nil {
                self.disconnect()
                self.onStatus(nil)
            }
            self.retry?.cancel()
            guard register else {
                self.replacing = false
                return self.scheduleRetry(after: 1.5)
            }
            UserDefaults.standard.set(true, forKey: Self.replacingKey)
            let service = self.service
            service.unregister { error in
                if let error { Log.info("old helper not unregistered: \(error.localizedDescription)", "driver") }
                DispatchQueue.main.async { self.registerAgain(tries: 8) }
            }
        }
    }

    /// Call once at start.
    func finishReplacement() {
        guard UserDefaults.standard.bool(forKey: Self.replacingKey), !replacing else { return }
        Log.info("finishing the helper replacement", "driver")
        replacedHelper = true
        replacing = true
        registerAgain(tries: 8)
    }

    /// macOS refuses ("Operation not permitted") until the old job is fully gone.
    private func registerAgain(tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            do { try self.register() } catch {
                if tries > 1, self.install != .requiresApproval { return self.registerAgain(tries: tries - 1) }
                Log.info("helper registration: \(error)", "driver")
            }
            UserDefaults.standard.removeObject(forKey: Self.replacingKey)
            self.replacing = false
            self.scheduleRetry(after: 0.5)
        }
    }

    func disconnect() {
        retry?.cancel()
        stopHeartbeat()
        let old = connection
        connection = nil
        connected = false
        old?.invalidationHandler = nil
        old?.interruptionHandler = nil
        old?.invalidate()
        queue.async {
            self.proxy = nil
            _ = self.pipeline.reset()
        }
    }

    private func lost(_ why: String) {
        guard connection != nil else { return }
        Log.info("helper connection \(why)", "driver")
        disconnect()
        onStatus(nil)
        scheduleRetry(after: 2)
    }

    private func scheduleRetry(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.install == .enabled else { return }
            self.connect()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Requests

    func setGrab(_ enabled: Bool) {
        queue.async {
            self.proxy?.setGrab(enabled, excluded: []) { [weak self] data in
                DispatchQueue.main.async { self?.onStatus(HelperStatus.decode(data)) }
            }
        }
    }

    func update(_ config: DriverPipeline.Config) {
        queue.async { self.post(self.pipeline.update(config)) }
    }

    func setFrontApp(_ bundleID: String?) {
        queue.async { self.pipeline.app = bundleID }
    }

    func syncCapsLockLight() {
        queue.asyncAfter(deadline: .now() + 0.15) {
            guard let on = CapsLock.isOn else { return }
            self.proxy?.setCapsLockLED(on)
        }
    }

    // MARK: BosunHelperClientProtocol (XPC queue)

    func input(_ events: Data) {
        let inputs = HelperInput.decode(events)
        queue.async {
            var effects: [DriverPipeline.Effect] = []
            for input in inputs { effects += self.pipeline.process(input) }
            self.post(effects)
        }
    }

    func status(_ status: Data) {
        let decoded = HelperStatus.decode(status)
        DispatchQueue.main.async { self.onStatus(decoded) }
    }

    // MARK: queue

    private func post(_ effects: [DriverPipeline.Effect]) {
        var reports: [HelperReport] = []
        for effect in effects {
            switch effect {
            case .report(let report): reports.append(report)
            case .launch(let bundleID): DispatchQueue.main.async { self.onLaunch(bundleID) }
            case .capsLockSent: syncCapsLockLight()
            }
        }
        if !reports.isEmpty { proxy?.post(HelperReport.encode(reports)) }
    }

    private func startHeartbeat() {
        queue.async {
            self.heartbeat?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.proxy?.ping() }
            timer.resume()
            self.heartbeat = timer
        }
    }

    private func stopHeartbeat() {
        queue.async {
            self.heartbeat?.cancel()
            self.heartbeat = nil
        }
    }
}
