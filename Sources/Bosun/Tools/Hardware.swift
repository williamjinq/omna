import BosunHelperKit
import Foundation
import ServiceManagement

/// Fan speed and low latency Wi-Fi, done by the root helper. Connected only
/// while one of them is changed; the helper undoes both when this goes away.
/// The fan speed is remembered and set again at the next start.
@MainActor
final class Hardware: ObservableObject {
    @Published private(set) var fanPercent: Int?
    @Published private(set) var lowLatencyWiFi = false
    @Published private(set) var status = HardwareStatus()
    /// Why the helper cannot be used right now.
    @Published private(set) var problem: String?
    let hasFans = (Sensors.smcFanCount() ?? 0) > 0

    private var connection: NSXPCConnection?
    private var timer: Timer?
    /// Calls that failed in a row.
    private var failures = 0
    private static let fanKey = "tools.fanPercent"

    var helperInstalled: Bool { SMAppService.daemon(plistName: HelperConstants.daemonPlist).status == .enabled }

    func start() {
        guard hasFans, helperInstalled, fanPercent == nil,
              let saved = UserDefaults.standard.object(forKey: Self.fanKey) as? Int, (0...100).contains(saved) else { return }
        Log.info("fans: back to \(saved)%", "tools")
        fanPercent = saved
        changed()
    }

    func setFans(_ percent: Int?) {
        UserDefaults.standard.set(percent, forKey: Self.fanKey)
        fanPercent = percent
        changed()
    }

    func setLowLatencyWiFi(_ on: Bool) { lowLatencyWiFi = on; changed() }

    /// Back to macOS for now; the chosen fan speed stays remembered.
    func reset() {
        fanPercent = nil
        lowLatencyWiFi = false
        changed()
    }

    private var active: Bool { fanPercent != nil || lowLatencyWiFi }

    private func changed() {
        problem = nil
        failures = 0
        guard active || connection != nil else { return }
        send()
        timer?.invalidate()
        timer = nil
        guard active else { return }
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.send() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func send() {
        guard let proxy = connect().remoteObjectProxyWithErrorHandler({ error in
            let text = error.localizedDescription
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.failed(text) } }
        }) as? BosunHelperProtocol else { return }
        proxy.setHardware(fanPercent: fanPercent ?? -1, lowLatencyWiFi: lowLatencyWiFi) { [weak self] data in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(HardwareStatus.decode(data)) } }
        }
    }

    private func received(_ new: HardwareStatus?) {
        guard let new else { return }
        problem = nil
        failures = 0
        if new != status { status = new }
        if !active { disconnect() }
    }

    private func failed(_ text: String) {
        Log.info("helper call failed: \(text)", "tools")
        disconnect()
        status = HardwareStatus()
        guard active else { return }
        // The timer calls again. A helper that crashed or is being replaced is back
        // by then; one from before an update does not know this call: have it quit.
        failures += 1
        if failures == 3 {
            (connect().remoteObjectProxyWithErrorHandler { _ in } as? BosunHelperProtocol)?.quit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.disconnect() }
        } else if failures > 3 {
            problem = "The Omna helper is not answering."
        }
    }

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let new = NSXPCConnection(machServiceName: HelperConstants.machService, options: .privileged)
        new.remoteObjectInterface = NSXPCInterface(with: BosunHelperProtocol.self)
        new.setCodeSigningRequirement(
            "identifier \"\(HelperConstants.helperIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(HelperConstants.teamID)\"")
        new.invalidationHandler = { [weak self, weak new] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.connection === new { self.connection = nil } } }
        }
        new.resume()
        connection = new
        return new
    }

    private func disconnect() {
        let old = connection
        connection = nil
        old?.invalidationHandler = nil
        old?.invalidate()
    }
}
