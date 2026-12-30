import Foundation

/// The contract between Bosun and its root helper (`BosunHelper`), which takes
/// over the keyboards and types through the Karabiner DriverKit virtual
/// keyboard. Bosun runs the rules; the helper only moves key events.
public enum HelperConstants {
    public static let machService = "local.jinqiu.Bosun.helper"
    public static let daemonPlist = "local.jinqiu.Bosun.helper.plist"
    /// Bumped whenever the protocol, the helper or its launchd plist changes;
    /// Bosun replaces an older helper.
    public static let version = 4
    public static let teamID = "65N4VF5643"
    public static let appIdentifier = "local.jinqiu.Bosun"
    public static let helperIdentifier = "local.jinqiu.Bosun.helper"
    /// Without a ping from Bosun for this long, the helper lets the keyboards go.
    public static let heartbeatTimeout: TimeInterval = 3
    /// Without a `setHardware` call for this long, fans and Wi-Fi go back to macOS.
    public static let hardwareTimeout: TimeInterval = 10
    public static let vhidRoot = "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice"
    public static let vhidDaemon = vhidRoot + "/Applications/Karabiner-VirtualHIDDevice-Daemon.app"
    public static let vhidSocket = "/Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock"
    /// The first daemon release that speaks the client protocol the helper was built with.
    public static let vhidMinimumVersion = "9.0.0"
    public static let vhidPackageURL = URL(string: "https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/releases/download/v9.0.0/Karabiner-DriverKit-VirtualHIDDevice-9.0.0.pkg")!
}

/// Called by Bosun on the helper.
@objc public protocol BosunHelperProtocol {
    func hello(version: Int, reply: @escaping (Int, Data) -> Void)
    /// Take over (or release) every keyboard except the excluded "vendor:product" ids.
    func setGrab(_ enabled: Bool, excluded: [String], reply: @escaping (Data) -> Void)
    /// One or more `HelperReport`s, in order.
    func post(_ reports: Data)
    func ping()
    func setCapsLockLED(_ on: Bool)
    /// The fan and Wi-Fi state Bosun wants. Repeated every few seconds while
    /// anything is changed; that repetition is also the heartbeat. The reply is
    /// a `HardwareStatus`. Separate from the keyboard side: a connection that
    /// only calls this never takes the keyboards over.
    /// `fanPercent`: 0...100 between each fan's minimum and maximum, or -1 for automatic.
    func setHardware(fanPercent: Int, lowLatencyWiFi: Bool, reply: @escaping (Data) -> Void)
    /// Exits so launchd starts the (possibly updated) binary next time.
    func quit()
}

/// Called by the helper on Bosun.
@objc public protocol BosunHelperClientProtocol {
    /// One or more `HelperInput`s, in the order they happened.
    func input(_ events: Data)
    func status(_ status: Data)
}

/// A physical key change on a grabbed keyboard.
public struct HelperInput: Equatable, Sendable {
    public var vendorID: UInt32
    public var productID: UInt32
    public var page: UInt32
    public var usage: UInt32
    public var pressed: Bool
    public var timeMs: UInt64

    public init(vendorID: UInt32, productID: UInt32, page: UInt32, usage: UInt32, pressed: Bool, timeMs: UInt64) {
        self.vendorID = vendorID; self.productID = productID; self.page = page; self.usage = usage
        self.pressed = pressed; self.timeMs = timeMs
    }

    static let size = 4 * 4 + 1 + 8

    public static func encode(_ events: [HelperInput]) -> Data {
        var data = Data(capacity: events.count * size)
        for event in events {
            data.append(le: event.vendorID); data.append(le: event.productID)
            data.append(le: event.page); data.append(le: event.usage)
            data.append(event.pressed ? 1 : 0); data.append(le: event.timeMs)
        }
        return data
    }

    public static func decode(_ data: Data) -> [HelperInput] {
        var reader = Reader(data: data)
        var out: [HelperInput] = []
        while reader.remaining >= size {
            out.append(HelperInput(vendorID: reader.u32(), productID: reader.u32(), page: reader.u32(),
                                   usage: reader.u32(), pressed: reader.u8() != 0, timeMs: reader.u64()))
        }
        return out
    }
}

/// The full state of one page of the virtual keyboard.
public struct HelperReport: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        case keyboard = 0, consumer, appleVendorKeyboard, appleVendorTopCase, genericDesktop
        case reset = 255
    }
    public var kind: Kind
    /// HID modifier byte, keyboard reports only.
    public var modifiers: UInt8
    public var keys: [UInt16]

    public init(kind: Kind, modifiers: UInt8 = 0, keys: [UInt16] = []) {
        self.kind = kind; self.modifiers = modifiers; self.keys = keys
    }

    public static func encode(_ reports: [HelperReport]) -> Data {
        var data = Data()
        for report in reports {
            data.append(report.kind.rawValue); data.append(report.modifiers)
            data.append(UInt8(min(report.keys.count, 32)))
            for key in report.keys.prefix(32) { data.append(le: key) }
        }
        return data
    }

    public static func decode(_ data: Data) -> [HelperReport] {
        var reader = Reader(data: data)
        var out: [HelperReport] = []
        while reader.remaining >= 3 {
            guard let kind = Kind(rawValue: reader.u8()) else { break }
            let modifiers = reader.u8()
            let count = Int(reader.u8())
            guard reader.remaining >= count * 2 else { break }
            out.append(HelperReport(kind: kind, modifiers: modifiers, keys: (0..<count).map { _ in reader.u16() }))
        }
        return out
    }
}

/// What the helper reports about itself.
public struct HelperStatus: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var id: String         // "vendor:product"
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }
    public var version = HelperConstants.version
    /// The virtual HID daemon socket accepted the connection.
    public var serviceConnected = false
    public var driverActivated = false
    public var driverConnected = false
    public var driverVersionMismatched = false
    public var keyboardReady = false
    /// Installed daemon version, nil when the driver package is missing.
    public var daemonVersion: String?
    /// Input Monitoring for the helper (needed to take over keyboards).
    public var inputAccess = true
    public var grabbing = false
    public var grabbed: [Device] = []
    /// Why keyboards were let go, when it was not Bosun's request.
    public var released: String?
    public var error: String?

    public init() {}

    public var ready: Bool { serviceConnected && driverConnected && !driverVersionMismatched && keyboardReady }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public static func decode(_ data: Data) -> HelperStatus? { try? JSONDecoder().decode(HelperStatus.self, from: data) }
}

/// The file that says the fans are under manual control, and at what speed, so
/// that a helper started after a crash can carry on. Empty from older helpers.
public enum FanMarker {
    public static func encode(_ percent: Int) -> Data { Data("\(percent)".utf8) }
    public static func decode(_ data: Data) -> Int? {
        Int(String(decoding: data, as: UTF8.self)).flatMap { (0...100).contains($0) ? $0 : nil }
    }
}

/// What the helper did about fans and Wi-Fi.
public struct HardwareStatus: Codable, Equatable, Sendable {
    /// The fans are under manual control right now.
    public var fansManual = false
    /// The Mac is too hot for a manual speed, so macOS has the fans.
    public var fansYielded = false
    public var fanError: String?
    public var awdlDown = false
    public var wifiError: String?

    public init() {}
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public static func decode(_ data: Data) -> HardwareStatus? { try? JSONDecoder().decode(HardwareStatus.self, from: data) }
}

private struct Reader {
    let data: Data
    var offset: Int
    init(data: Data) { self.data = data; offset = data.startIndex }
    var remaining: Int { data.endIndex - offset }
    mutating func u8() -> UInt8 { defer { offset += 1 }; return data[offset] }
    mutating func u16() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
    mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
    mutating func u64() -> UInt64 { UInt64(u32()) | UInt64(u32()) << 32 }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(le value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
