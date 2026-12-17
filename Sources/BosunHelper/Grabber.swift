import BosunHelperKit
import Foundation
import IOKit.hid

/// Takes keyboards over (IOHIDDeviceOpen with kIOHIDOptionsTypeSeizeDevice):
/// while seized, macOS no longer sees their keys; only the helper does.
/// A keyboard is seized only once none of its keys is down, so nothing the
/// system saw go down stays stuck (the same rule Karabiner-Elements follows).
final class Grabber {
    private final class Keyboard {
        let device: IOHIDDevice
        let vendorID: UInt32
        let productID: UInt32
        let name: String
        var seized = false
        var openedAt = Date()
        var lastEvent = Date.distantPast
        /// page << 32 | usage of everything currently down on this keyboard.
        var pressed: Set<UInt64> = []
        init(device: IOHIDDevice, vendorID: UInt32, productID: UInt32, name: String) {
            self.device = device; self.vendorID = vendorID; self.productID = productID; self.name = name
        }
        var id: String { "\(vendorID):\(productID)" }
    }

    private let onInput: ([HelperInput]) -> Void
    private let onEmergency: () -> Void
    private let onChange: () -> Void
    private var manager: IOHIDManager?
    private var keyboards: [IOHIDDevice: Keyboard] = [:]
    private var excluded: Set<String> = []
    private var settleTimer: Timer?
    private(set) var isGrabbing = false
    private var capsLockLED = false

    init(onInput: @escaping ([HelperInput]) -> Void, onEmergency: @escaping () -> Void, onChange: @escaping () -> Void) {
        self.onInput = onInput
        self.onEmergency = onEmergency
        self.onChange = onChange
    }

    var grabbedDevices: [HelperStatus.Device] {
        var seen = Set<String>()
        return keyboards.values.filter(\.seized).compactMap { keyboard in
            seen.insert(keyboard.id).inserted ? HelperStatus.Device(id: keyboard.id, name: keyboard.name) : nil
        }.sorted { $0.name < $1.name }
    }

    func grab(excluding excluded: Set<String>) {
        self.excluded = excluded
        if !isGrabbing {
            isGrabbing = true
            startManager()
        }
        // Apply a changed exclusion list to keyboards already held.
        for keyboard in keyboards.values where excluded.contains(keyboard.id) { drop(keyboard.device) }
        if let manager, let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
            for device in devices where keyboards[device] == nil { add(device) }
        }
        scheduleSettle()
    }

    func releaseAll() {
        guard isGrabbing else { return }
        isGrabbing = false
        settleTimer?.invalidate()
        settleTimer = nil
        for device in Array(keyboards.keys) { drop(device) }
        if let manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        HelperLog.info("released all keyboards")
        onChange()
    }

    func setCapsLockLED(_ on: Bool) {
        capsLockLED = on
        for keyboard in keyboards.values where keyboard.seized { applyLED(keyboard.device) }
    }

    // MARK: Devices

    private func startManager() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<Grabber>.fromOpaque(context).takeUnretainedValue().add(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<Grabber>.fromOpaque(context).takeUnretainedValue().removed(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
    }

    private func add(_ device: IOHIDDevice) {
        guard isGrabbing, keyboards[device] == nil else { return }
        let vendor = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.uint32Value ?? 0
        let product = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.uint32Value ?? 0
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Keyboard"
        // Never the virtual keyboard itself: its keys are the helper's own output.
        if (vendor == 0x16C0 && product == 0x27DB) || name.localizedCaseInsensitiveContains("Karabiner") { return }
        let keyboard = Keyboard(device: device, vendorID: vendor, productID: product, name: name)
        guard !excluded.contains(keyboard.id) else { return }
        // Watch first (not seized) to learn which keys are down.
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            HelperLog.info("cannot open \(name) (\(keyboard.id))")
            return
        }
        keyboards[device] = keyboard
        register(keyboard)
        scheduleSettle()
    }

    private func removed(_ device: IOHIDDevice) {
        guard let keyboard = keyboards.removeValue(forKey: device) else { return }
        HelperLog.info("\(keyboard.name) (\(keyboard.id)) went away")
        if keyboard.seized { flushReleases(keyboard) }
        onChange()
    }

    private func drop(_ device: IOHIDDevice) {
        guard let keyboard = keyboards.removeValue(forKey: device) else { return }
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(keyboard.seized ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone))
        if keyboard.seized {
            flushReleases(keyboard)
            HelperLog.info("released \(keyboard.name) (\(keyboard.id))")
        }
    }

    /// Key-ups for whatever was down when a keyboard was let go, so Bosun's
    /// state (and the virtual keyboard) never keeps a key held.
    private func flushReleases(_ keyboard: Keyboard) {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let releases = keyboard.pressed.map {
            HelperInput(vendorID: keyboard.vendorID, productID: keyboard.productID,
                        page: UInt32($0 >> 32), usage: UInt32($0 & 0xFFFF_FFFF), pressed: false, timeMs: now)
        }
        keyboard.pressed = []
        if !releases.isEmpty { onInput(releases) }
    }

    private func register(_ keyboard: Keyboard) {
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(keyboard.device, { context, _, sender, value in
            guard let context, let sender else { return }
            let grabber = Unmanaged<Grabber>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            grabber.value(value, from: device)
        }, context)
        IOHIDDeviceScheduleWithRunLoop(keyboard.device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    /// Seizes every watched keyboard that has been quiet with no key down.
    private func scheduleSettle() {
        guard settleTimer == nil else { return }
        settleTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.settle() }
    }

    private func settle() {
        var waiting = false
        for keyboard in keyboards.values where !keyboard.seized {
            let quiet = Date().timeIntervalSince(keyboard.lastEvent) > 0.15 && Date().timeIntervalSince(keyboard.openedAt) > 0.15
            guard keyboard.pressed.isEmpty && quiet else { waiting = true; continue }
            seize(keyboard)
        }
        if !waiting {
            settleTimer?.invalidate()
            settleTimer = nil
        }
    }

    private func seize(_ keyboard: Keyboard) {
        let device = keyboard.device
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard result == kIOReturnSuccess else {
            HelperLog.info("cannot take over \(keyboard.name) (\(keyboard.id)): \(String(format: "0x%08x", result))")
            keyboards[device] = nil
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            onChange()
            return
        }
        keyboard.seized = true
        keyboard.pressed = []
        IOHIDDeviceRegisterInputValueCallback(device, { context, _, sender, value in
            guard let context, let sender else { return }
            let grabber = Unmanaged<Grabber>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            grabber.value(value, from: device)
        }, Unmanaged.passUnretained(self).toOpaque())
        applyLED(device)
        HelperLog.info("took over \(keyboard.name) (\(keyboard.id))")
        onChange()
    }

    // MARK: Input

    private static let topCasePage: UInt32 = 0x00FF
    private static let appleKeyboardPage: UInt32 = 0xFF01

    private func value(_ value: IOHIDValue, from device: IOHIDDevice) {
        guard let keyboard = keyboards[device] else { return }
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let integer = IOHIDValueGetIntegerValue(value)
        switch page {
        case UInt32(kHIDPage_KeyboardOrKeypad):
            guard (0x04...0xE7).contains(usage) else { return }
        case UInt32(kHIDPage_Consumer):
            guard usage > 0, usage < 0xFFFF else { return }
        case Self.topCasePage, Self.appleKeyboardPage:
            guard usage > 0, usage < 0x100 else { return }
        default:
            return
        }
        let key = UInt64(page) << 32 | UInt64(usage)
        let down = integer != 0
        keyboard.lastEvent = Date()
        guard down != keyboard.pressed.contains(key) else { return }
        if down { keyboard.pressed.insert(key) } else { keyboard.pressed.remove(key) }
        guard keyboard.seized else { return }
        if down, isEmergency() {
            onEmergency()
            return
        }
        let time = IOHIDValueGetTimeStamp(value)
        onInput([HelperInput(vendorID: keyboard.vendorID, productID: keyboard.productID, page: page, usage: usage,
                             pressed: down, timeMs: Self.milliseconds(time))])
    }

    /// Left ⌃ + left ⌥ + left ⌘ + Esc on any one keyboard: let go of everything.
    private func isEmergency() -> Bool {
        let keyboardPage = UInt64(kHIDPage_KeyboardOrKeypad) << 32
        let combo: Set<UInt64> = [keyboardPage | 0xE0, keyboardPage | 0xE2, keyboardPage | 0xE3, keyboardPage | 0x29]
        return keyboards.values.contains { combo.isSubset(of: $0.pressed) }
    }

    private static func milliseconds(_ machTime: UInt64) -> UInt64 {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return machTime * UInt64(info.numer) / UInt64(info.denom) / 1_000_000
    }

    private func applyLED(_ device: IOHIDDevice) {
        let matching = [kIOHIDElementUsagePageKey: kHIDPage_LEDs, kIOHIDElementUsageKey: kHIDUsage_LED_CapsLock] as CFDictionary
        guard let elements = IOHIDDeviceCopyMatchingElements(device, matching, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else { return }
        for element in elements {
            let value = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, mach_absolute_time(), capsLockLED ? 1 : 0)
            IOHIDDeviceSetValue(device, element, value)
        }
    }
}
