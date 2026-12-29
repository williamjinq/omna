import BosunHelperKit
import Foundation
import IOKit.hid
import VHIDClient

/// Everything runs on the main queue; XPC and driver callbacks hop onto it.
/// Only the watch over the heartbeat has a thread of its own.
final class Helper: NSObject, NSXPCListenerDelegate, BosunHelperProtocol {
    private var status = HelperStatus()
    private var connection: NSXPCConnection?
    private var client: BosunHelperClientProtocol? {
        connection?.remoteObjectProxyWithErrorHandler { _ in } as? BosunHelperClientProtocol
    }
    private lazy var grabber = Grabber(onInput: { [weak self] events in self?.forward(events) },
                                       onEmergency: { [weak self] in self?.release("emergency keys (⌃⌥⌘ Esc)") },
                                       onChange: { [weak self] in self?.grabbedChanged() })
    private var wantGrab = false
    private var excluded: Set<String> = []
    private lazy var watch = KeyboardWatch(timeout: HelperConstants.heartbeatTimeout) { [weak self] in self?.stalled($0) }
    private var heartbeat: Timer?
    private let accessQueue = DispatchQueue(label: "bosun.helper.access", qos: .utility)
    private var checkingAccess = false
    private var daemon: Process?
    private var lastDaemonSpawn = Date.distantPast
    private var serviceStarted = false
    private let hardware = HardwareControl()
    private var hardwareConnection: NSXPCConnection?

    func start() {
        hardware.restoreAfterCrash()
        status.daemonVersion = Self.daemonVersion()
        status.inputAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        HelperLog.info("driver package \(status.daemonVersion ?? "missing"); input monitoring \(status.inputAccess ? "granted" : "not granted")")
        startService()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        watch.start()
    }

    func shutdown() {
        watch.stop()
        hardware.restore("the helper is stopping")
        grabber.releaseAll()
        bvhid_reset()
        bvhid_stop()
        daemon?.terminate()
        HelperLog.info("stopped")
    }

    // MARK: XPC

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: BosunHelperProtocol.self)
        newConnection.exportedObject = self
        newConnection.remoteObjectInterface = NSXPCInterface(with: BosunHelperClientProtocol.self)
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            DispatchQueue.main.async { self?.disconnected(newConnection) }
        }
        newConnection.interruptionHandler = newConnection.invalidationHandler
        newConnection.resume()
        return true
    }

    /// The connection that says hello is the keyboard one. Bosun's fan and Wi-Fi
    /// connection never does, so the two can come and go independently.
    private func claim(_ newConnection: NSXPCConnection?) {
        guard let newConnection, newConnection !== connection else { return }
        if let old = connection {
            HelperLog.info("a new Bosun connection replaces the old one")
            old.invalidationHandler = nil
            old.interruptionHandler = nil
            old.invalidate()
        }
        connection = newConnection
        HelperLog.info("Bosun connected (pid \(newConnection.processIdentifier))")
    }

    func setHardware(fanPercent: Int, lowLatencyWiFi: Bool, reply: @escaping (Data) -> Void) {
        let caller = NSXPCConnection.current()
        DispatchQueue.main.async {
            self.hardwareConnection = caller
            reply(self.hardware.set(fanPercent: fanPercent < 0 ? nil : min(fanPercent, 100), lowLatencyWiFi: lowLatencyWiFi).encoded())
        }
    }

    private func disconnected(_ which: NSXPCConnection?) {
        if let which, which === hardwareConnection {
            hardwareConnection = nil
            hardware.restore("Bosun disconnected")
        }
        guard let which, which === connection else { return }
        connection = nil
        HelperLog.info("Bosun disconnected")
        release("Bosun disconnected")
        wantGrab = false
    }

    func hello(version: Int, reply: @escaping (Int, Data) -> Void) {
        let caller = NSXPCConnection.current()
        watch.ping()
        DispatchQueue.main.async {
            self.claim(caller)
            self.refreshPassiveStatus()
            reply(HelperConstants.version, self.status.encoded())
        }
    }

    func setGrab(_ enabled: Bool, excluded: [String], reply: @escaping (Data) -> Void) {
        watch.ping()
        DispatchQueue.main.async {
            self.wantGrab = enabled
            self.excluded = Set(excluded)
            self.status.released = nil
            HelperLog.info("Bosun asks to \(enabled ? "take over keyboards" : "release keyboards")\(excluded.isEmpty ? "" : " (excluding \(excluded.joined(separator: ", ")))")")
            self.syncGrab()
            reply(self.status.encoded())
        }
    }

    func post(_ reports: Data) {
        let decoded = HelperReport.decode(reports)
        // Straight to the driver client (it is thread-safe) to keep latency low.
        for report in decoded {
            report.keys.withUnsafeBufferPointer { keys in
                let count = Int32(keys.count)
                switch report.kind {
                case .keyboard: bvhid_post_keyboard(report.modifiers, keys.baseAddress, count)
                case .consumer: bvhid_post_consumer(keys.baseAddress, count)
                case .appleVendorKeyboard: bvhid_post_apple_vendor_keyboard(keys.baseAddress, count)
                case .appleVendorTopCase: bvhid_post_apple_vendor_top_case(keys.baseAddress, count)
                case .genericDesktop: bvhid_post_generic_desktop(keys.baseAddress, count)
                case .reset: bvhid_reset()
                }
            }
        }
    }

    /// Noted right on the XPC queue: a busy main thread is not Bosun's silence.
    func ping() { watch.ping() }

    func setCapsLockLED(_ on: Bool) {
        DispatchQueue.main.async { self.grabber.setCapsLockLED(on) }
    }

    func quit() {
        DispatchQueue.main.async {
            HelperLog.info("Bosun asked the helper to quit")
            self.shutdown()
            HelperLog.flush()
            // Not exit(): the vendored client's static destructors abort.
            _exit(0)
        }
    }

    // MARK: Grabbing

    private func syncGrab() {
        refreshPassiveStatus()
        let can = status.ready && status.inputAccess
        if wantGrab && can {
            grabber.grab(excluding: excluded)
        } else if grabber.isGrabbing {
            grabber.releaseAll()
            bvhid_reset()
        }
        grabbedChanged()
    }

    private func release(_ reason: String) {
        guard grabber.isGrabbing || wantGrab else { return }
        HelperLog.info("releasing keyboards: \(reason)")
        wantGrab = false
        grabber.releaseAll()
        bvhid_reset()
        status.released = reason
        grabbedChanged()
    }

    private func grabbedChanged() {
        status.grabbing = grabber.isGrabbing
        watch.setGrabbing(grabber.isGrabbing)
        status.grabbed = grabber.grabbedDevices
        pushStatus()
    }

    private func forward(_ events: [HelperInput]) {
        guard let client else { return }
        client.input(HelperInput.encode(events))
    }

    private func tick() {
        watch.beat()
        hardware.tick()
        checkAccess()
        if !status.serviceConnected { ensureDaemon() }
    }

    /// Asks another process (tccd) and waits for it, so never on the main thread.
    private func checkAccess() {
        guard !checkingAccess else { return }
        checkingAccess = true
        accessQueue.async {
            let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
            DispatchQueue.main.async {
                self.checkingAccess = false
                guard access != self.status.inputAccess else { return }
                self.status.inputAccess = access
                HelperLog.info("input monitoring \(access ? "granted" : "revoked")")
                self.syncGrab()
            }
        }
    }

    /// On the watch thread.
    private func stalled(_ verdict: WatchState.Verdict) {
        switch verdict {
        case .fine: break
        case .appStalled:
            DispatchQueue.main.async { self.release("Bosun stopped responding") }
        case .mainStalled:
            // The main thread cannot release anything now, but macOS takes the
            // keyboards back the moment this process ends. Crashing makes launchd
            // start the helper again and leaves a report of where it was stuck.
            HelperLog.info("main thread stuck; ending the helper to free the keyboards")
            HelperLog.flush()
            abort()
        }
    }

    // MARK: Virtual HID service

    private func startService() {
        guard !serviceStarted else { return }
        serviceStarted = true
        ensureDaemon()
        let context = Unmanaged.passUnretained(self).toOpaque()
        bvhid_start({ event, value, message, context in
            guard let context else { return }
            let helper = Unmanaged<Helper>.fromOpaque(context).takeUnretainedValue()
            let text = message.map { String(cString: $0) }
            DispatchQueue.main.async { helper.serviceEvent(event, Int(value), text) }
        }, context)
    }

    private func serviceEvent(_ event: BVHIDEvent, _ value: Int, _ message: String?) {
        let before = status
        switch event {
        case BVHIDEventConnected:
            status.serviceConnected = true
            status.error = nil
        case BVHIDEventConnectFailed:
            status.serviceConnected = false
            status.keyboardReady = false
            if status.error != message { HelperLog.info("virtual keyboard service: connect failed (\(message ?? "\(value)"))") }
            status.error = "Cannot reach the virtual keyboard service: \(message ?? "\(value)")"
        case BVHIDEventClosed:
            status.serviceConnected = false
            status.keyboardReady = false
        case BVHIDEventError:
            status.error = message
        case BVHIDEventDriverActivated: status.driverActivated = value != 0
        case BVHIDEventDriverConnected: status.driverConnected = value != 0
        case BVHIDEventDriverVersionMismatched: status.driverVersionMismatched = value != 0
        case BVHIDEventKeyboardReady: status.keyboardReady = value != 0
        case BVHIDEventWarning:
            HelperLog.info("virtual keyboard service warning: \(message ?? "")")
            return
        default:
            return
        }
        guard status != before else { return }
        if status.ready != before.ready || status.serviceConnected != before.serviceConnected {
            HelperLog.info("virtual keyboard: connected \(status.serviceConnected), driver \(status.driverConnected ? "on" : "off")\(status.driverVersionMismatched ? " (version mismatch)" : ""), ready \(status.keyboardReady)")
        }
        // Losing the virtual keyboard while holding the real ones would leave no keyboard at all.
        if before.ready && !status.ready && grabber.isGrabbing {
            grabber.releaseAll()
            status.released = "the virtual keyboard went away"
            HelperLog.info("releasing keyboards: the virtual keyboard went away")
        } else if !before.ready && status.ready && wantGrab {
            syncGrab()
            return
        }
        grabbedChanged()
    }

    /// Starts the driver's daemon when nothing else (Karabiner-Elements) runs it.
    private func ensureDaemon() {
        if let daemon, daemon.isRunning { return }
        guard Date().timeIntervalSince(lastDaemonSpawn) > 10 else { return }
        let executable = HelperConstants.vhidDaemon + "/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
        guard FileManager.default.isExecutableFile(atPath: executable) else { return }
        if Self.daemonRunning() { return }
        lastDaemonSpawn = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            daemon = process
            HelperLog.info("started the virtual keyboard daemon (pid \(process.processIdentifier))")
        } catch {
            HelperLog.info("could not start the virtual keyboard daemon: \(error)")
        }
    }

    private func refreshPassiveStatus() {
        status.daemonVersion = Self.daemonVersion()
    }

    private func pushStatus() {
        client?.status(status.encoded())
    }

    static func daemonVersion() -> String? {
        let plist = URL(fileURLWithPath: HelperConstants.vhidDaemon + "/Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plist) else { return nil }
        return dict["CFBundleShortVersionString"] as? String
    }

    static func daemonRunning() -> Bool {
        var size = 0
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return false }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return false }
        let wanted = String("Karabiner-VirtualHIDDevice-Daemon".prefix(16))
        for index in 0..<(size / MemoryLayout<kinfo_proc>.stride) {
            let name = withUnsafeBytes(of: &procs[index].kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name == wanted { return true }
        }
        return false
    }
}
