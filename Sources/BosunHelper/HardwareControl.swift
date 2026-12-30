import BosunHelperKit
import CBridge
import Darwin
import Foundation
import IOKit

/// Fan speed and the AirDrop radio interface: the two things in Bosun's Tools
/// that need root. Everything here is temporary. It goes back to macOS when
/// Bosun says so, disconnects or stops calling, and when the helper stops. A
/// helper started after a crash carries on, and gives both back if Bosun does
/// not call in time. Runs on a queue of its own: a slow disk or fan controller
/// must not hold up the main thread, which moves the keys.
final class HardwareControl: @unchecked Sendable {
    private let queue = DispatchQueue(label: "bosun.helper.hardware", qos: .userInitiated)
    // queue only
    private var fanPercent: Int?
    private var lowLatencyWiFi = false
    private var status = HardwareStatus()
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private let fans = FanControl()
    /// What the marker files say, so they are written only when that changes.
    private var markedFans: Int?
    private var markedWiFi = false
    // any thread
    private let lock = NSLock()
    private var lastCall: TimeInterval = 0

    // /var/run is emptied at boot, exactly when the hardware state resets too.
    private static let fanMarker = "/var/run/local.jinqiu.Bosun.fans"
    private static let wifiMarker = "/var/run/local.jinqiu.Bosun.awdl"

    func start() {
        noteCall()
        queue.async { [self] in
            resumeAfterCrash()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Gives everything back, but does not wait long: the hardware may be what is stuck.
    func stop() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            stopped = true
            timer?.cancel()
            restore("the helper is stopping")
            done.signal()
        }
        if done.wait(timeout: .now() + 2) == .timedOut { HelperLog.info("fans and Wi-Fi did not answer in time") }
    }

    func set(fanPercent: Int?, lowLatencyWiFi: Bool, reply: @escaping (HardwareStatus) -> Void) {
        noteCall()
        queue.async { [self] in
            guard !stopped else { return reply(status) }
            if fanPercent != self.fanPercent { HelperLog.info("fans: \(fanPercent.map { "\($0)%" } ?? "automatic")") }
            if lowLatencyWiFi != self.lowLatencyWiFi { HelperLog.info("low latency Wi-Fi: \(lowLatencyWiFi ? "on" : "off")") }
            self.fanPercent = fanPercent
            self.lowLatencyWiFi = lowLatencyWiFi
            apply()
            reply(status)
        }
    }

    func disconnected() {
        queue.async { [self] in restore("Bosun disconnected") }
    }

    // MARK: queue

    private func resumeAfterCrash() {
        let manager = FileManager.default
        if let data = manager.contents(atPath: Self.fanMarker) {
            fanPercent = FanMarker.decode(data)
            markedFans = fanPercent ?? -1
            HelperLog.info("fans were left under manual control; \(fanPercent.map { "keeping \($0)%" } ?? "giving them back")")
        }
        if manager.fileExists(atPath: Self.wifiMarker) {
            HelperLog.info("awdl0 was left down; keeping it down")
            lowLatencyWiFi = true
            markedWiFi = true
        }
        if markedFans != nil || markedWiFi { apply() }
    }

    private func restore(_ reason: String) {
        guard inUse else { return }
        HelperLog.info("fans and Wi-Fi back to macOS: \(reason)")
        fanPercent = nil
        lowLatencyWiFi = false
        apply()
    }

    /// Once a second: sleep and macOS itself undo both settings now and then.
    private func tick() {
        guard inUse else { return }
        if Self.now - lock.withLock({ lastCall }) > HelperConstants.hardwareTimeout {
            restore("Bosun stopped responding")
        } else {
            apply()
        }
    }

    private var inUse: Bool { fanPercent != nil || lowLatencyWiFi || markedFans != nil || markedWiFi }

    /// Noted as the call arrives: a busy queue is not Bosun's silence.
    private func noteCall() { lock.withLock { lastCall = Self.now } }

    /// Uptime, which stands still while the Mac sleeps.
    private static var now: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    private func apply() {
        applyFans()
        applyWiFi()
    }

    private func applyFans() {
        // A fixed speed can be lower than what macOS would pick. Once the Mac
        // is throttling, macOS decides.
        let hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        status.fansYielded = fanPercent != nil && hot
        if let fanPercent, !hot {
            if markedFans != fanPercent {
                FileManager.default.createFile(atPath: Self.fanMarker, contents: FanMarker.encode(fanPercent))
                markedFans = fanPercent
            }
            status.fanError = fans.setManual(percent: fanPercent)
            status.fansManual = status.fanError == nil
            if status.fanError != nil { _ = fans.setAutomatic() }
        } else if markedFans != nil {
            status.fanError = fans.setAutomatic()
            if status.fanError == nil {
                status.fansManual = false
                try? FileManager.default.removeItem(atPath: Self.fanMarker)
                markedFans = nil
            }
        } else {
            status.fanError = nil
        }
    }

    private func applyWiFi() {
        if lowLatencyWiFi {
            guard let up = Interface.isUp("awdl0") else {
                status.wifiError = "This Mac has no awdl0 interface."
                return
            }
            guard up else { status.awdlDown = markedWiFi; return }
            if !markedWiFi {
                FileManager.default.createFile(atPath: Self.wifiMarker, contents: nil)
                markedWiFi = true
            }
            status.wifiError = Interface.setUp("awdl0", false)
            status.awdlDown = status.wifiError == nil
        } else if markedWiFi {
            status.wifiError = Interface.setUp("awdl0", true)
            if status.wifiError == nil {
                status.awdlDown = false
                try? FileManager.default.removeItem(atPath: Self.wifiMarker)
                markedWiFi = false
            }
        } else {
            status.wifiError = nil
        }
    }
}

/// Fans through AppleSMC: `F<n>Md` 1 = manual, `F<n>Tg` = target rpm. The target
/// always stays inside the fan's own `F<n>Mn`...`F<n>Mx` range.
final class FanControl {
    private var connection: io_connect_t = 0

    func setManual(percent: Int) -> String? {
        guard let count = fanCount, count > 0 else { return "No fans found." }
        for fan in 0..<count {
            guard let low = float("F\(fan)Mn"), let high = float("F\(fan)Mx"), high > low, low > 0 else {
                return "Fan \(fan + 1) does not report its speed range."
            }
            let target = low + (high - low) * Float(min(max(percent, 0), 100)) / 100
            if read("F\(fan)Md")?.bytes != [1], !write("F\(fan)Md", [1]) {
                return "This Mac does not allow manual fan control."
            }
            if let now = float("F\(fan)Tg"), abs(now - target) < 1 { continue }
            guard write("F\(fan)Tg", withUnsafeBytes(of: target) { Array($0) }) else { return "Fan \(fan + 1) did not accept a speed." }
        }
        return nil
    }

    func setAutomatic() -> String? {
        guard let count = fanCount else { return "The fan controller does not answer." }
        var failed = false
        for fan in 0..<count where read("F\(fan)Md")?.bytes != [0] {
            if !write("F\(fan)Md", [0]) { failed = true }
        }
        return failed ? "Could not hand the fans back to macOS." : nil
    }

    private var fanCount: Int? { read("FNum")?.bytes.first.map(Int.init) }

    private func float(_ key: String) -> Float? {
        guard let value = read(key), value.type == 0x666c7420, value.bytes.count == 4 else { return nil }   // 'flt '
        let result = value.bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        return result.isFinite ? result : nil
    }

    private func read(_ key: String) -> (bytes: [UInt8], type: UInt32)? {
        var query = BosunSMCParamStruct()
        query.key = Self.code(key)
        query.data8 = UInt8(kBosunSMCReadKeyInfo)
        guard let info = call(query), info.keyInfo.dataSize > 0, info.keyInfo.dataSize <= 32 else { return nil }
        query = BosunSMCParamStruct()
        query.key = Self.code(key)
        query.keyInfo.dataSize = info.keyInfo.dataSize
        query.data8 = UInt8(kBosunSMCReadBytes)
        guard let output = call(query) else { return nil }
        return (withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.keyInfo.dataSize))) }, info.keyInfo.dataType)
    }

    /// Writes only when the key exists with exactly this size.
    private func write(_ key: String, _ bytes: [UInt8]) -> Bool {
        guard let current = read(key), current.bytes.count == bytes.count else { return false }
        var query = BosunSMCParamStruct()
        query.key = Self.code(key)
        query.keyInfo.dataSize = UInt32(bytes.count)
        query.data8 = UInt8(kBosunSMCWriteBytes)
        withUnsafeMutableBytes(of: &query.bytes) { $0.copyBytes(from: bytes) }
        return call(query) != nil
    }

    private func call(_ query: BosunSMCParamStruct) -> BosunSMCParamStruct? {
        if connection == 0 {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
                connection = 0
                return nil
            }
        }
        var input = query, output = BosunSMCParamStruct()
        var size = MemoryLayout<BosunSMCParamStruct>.stride
        let result = IOConnectCallStructMethod(connection, UInt32(kBosunSMCHandleYPCEvent), &input,
                                               MemoryLayout<BosunSMCParamStruct>.stride, &output, &size)
        guard result == kIOReturnSuccess else {
            IOServiceClose(connection)
            connection = 0
            return nil
        }
        return output.result == UInt8(kBosunSMCResultSuccess) ? output : nil
    }

    private static func code(_ key: String) -> UInt32 { key.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
}

/// A network interface's up / down flag, what `ifconfig <name> up|down` changes.
enum Interface {
    private static let getFlags: UInt = 0xC020_6911    // SIOCGIFFLAGS
    private static let setFlags: UInt = 0x8020_6910    // SIOCSIFFLAGS

    static func isUp(_ name: String) -> Bool? {
        withRequest(name) { socket, request in
            ioctl(socket, getFlags, &request) == 0 ? Int32(request.ifr_ifru.ifru_flags) & IFF_UP != 0 : nil
        }
    }

    /// nil on success, else what went wrong.
    static func setUp(_ name: String, _ up: Bool) -> String? {
        withRequest(name) { socket, request -> String? in
            guard ioctl(socket, getFlags, &request) == 0 else { return String(cString: strerror(errno)) }
            let flags = Int32(request.ifr_ifru.ifru_flags)
            request.ifr_ifru.ifru_flags = Int16(truncatingIfNeeded: up ? flags | IFF_UP : flags & ~IFF_UP)
            return ioctl(socket, setFlags, &request) == 0 ? nil : String(cString: strerror(errno))
        }
    }

    private static func withRequest<T>(_ name: String, _ body: (Int32, inout ifreq) -> T?) -> T? {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var request = ifreq()
        withUnsafeMutableBytes(of: &request.ifr_name) { $0.copyBytes(from: name.utf8.prefix(Int(IFNAMSIZ) - 1)) }
        return body(descriptor, &request)
    }
}
