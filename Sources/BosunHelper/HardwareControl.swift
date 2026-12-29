import BosunHelperKit
import CBridge
import Darwin
import Foundation
import IOKit

/// Fan speed and the AirDrop radio interface: the two things in Bosun's Tools
/// that need root. Everything here is temporary. It goes back to macOS when
/// Bosun says so, disconnects or stops calling, when the helper stops, and, if
/// the helper itself was killed, the next time it starts. Main queue only.
final class HardwareControl {
    private var fanPercent: Int?
    private var lowLatencyWiFi = false
    private var status = HardwareStatus()
    private var lastCall = Date.distantPast
    private let fans = FanControl()

    // /var/run is emptied at boot, exactly when the hardware state resets too.
    private static let fanMarker = "/var/run/local.jinqiu.Bosun.fans"
    private static let wifiMarker = "/var/run/local.jinqiu.Bosun.awdl"

    func restoreAfterCrash() {
        let manager = FileManager.default
        if manager.fileExists(atPath: Self.fanMarker) {
            HelperLog.info("fans were left under manual control; giving them back")
            _ = fans.setAutomatic()
            try? manager.removeItem(atPath: Self.fanMarker)
        }
        if manager.fileExists(atPath: Self.wifiMarker) {
            HelperLog.info("awdl0 was left down; bringing it back")
            _ = Interface.setUp("awdl0", true)
            try? manager.removeItem(atPath: Self.wifiMarker)
        }
    }

    func set(fanPercent: Int?, lowLatencyWiFi: Bool) -> HardwareStatus {
        lastCall = Date()
        if fanPercent != self.fanPercent { HelperLog.info("fans: \(fanPercent.map { "\($0)%" } ?? "automatic")") }
        if lowLatencyWiFi != self.lowLatencyWiFi { HelperLog.info("low latency Wi-Fi: \(lowLatencyWiFi ? "on" : "off")") }
        self.fanPercent = fanPercent
        self.lowLatencyWiFi = lowLatencyWiFi
        apply()
        return status
    }

    func restore(_ reason: String) {
        guard fanPercent != nil || lowLatencyWiFi || status.fansManual || status.awdlDown else { return }
        HelperLog.info("fans and Wi-Fi back to macOS: \(reason)")
        fanPercent = nil
        lowLatencyWiFi = false
        apply()
    }

    /// Once a second: sleep and macOS itself undo both settings now and then.
    func tick() {
        guard fanPercent != nil || lowLatencyWiFi || status.fansManual || status.awdlDown else { return }
        if Date().timeIntervalSince(lastCall) > HelperConstants.hardwareTimeout {
            restore("Bosun stopped responding")
        } else {
            apply()
        }
    }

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
            FileManager.default.createFile(atPath: Self.fanMarker, contents: nil)
            status.fanError = fans.setManual(percent: fanPercent)
            status.fansManual = status.fanError == nil
            if status.fanError != nil { _ = fans.setAutomatic() }
        } else if status.fansManual || FileManager.default.fileExists(atPath: Self.fanMarker) {
            status.fanError = fans.setAutomatic()
            if status.fanError == nil {
                status.fansManual = false
                try? FileManager.default.removeItem(atPath: Self.fanMarker)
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
            guard up else { status.awdlDown = FileManager.default.fileExists(atPath: Self.wifiMarker); return }
            FileManager.default.createFile(atPath: Self.wifiMarker, contents: nil)
            status.wifiError = Interface.setUp("awdl0", false)
            status.awdlDown = status.wifiError == nil
        } else if status.awdlDown || FileManager.default.fileExists(atPath: Self.wifiMarker) {
            status.wifiError = Interface.setUp("awdl0", true)
            if status.wifiError == nil {
                status.awdlDown = false
                try? FileManager.default.removeItem(atPath: Self.wifiMarker)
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
