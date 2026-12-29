import BosunHelperKit
import Foundation

/// The rules applied to raw keys from keyboards the helper has taken over, the
/// way Karabiner-Elements does it: physical key → key remaps (what `hidutil`
/// does otherwise) → `KeyEngine` (what the event tap does otherwise) → the
/// state of the virtual keyboard. Pure and single-threaded so it can be checked
/// headlessly; `DriverMode` runs it on its own queue.
struct DriverPipeline {
    struct Config: Equatable {
        /// `page << 32 | usage` → same, for every keyboard.
        var global: [UInt64: UInt64] = [:]
        /// Per keyboard ("vendor:product"); checked before `global`.
        var devices: [String: [UInt64: UInt64]] = [:]
        var engine = KeyEngine.Config()
        /// Built-in keyboards ("vendor:product") → F-key → media key. Apple's
        /// driver does this translation, but it never sees a taken-over keyboard.
        var functionKeys: [String: [UInt64: UInt64]] = [:]
        /// "Use F1, F2, etc. keys as standard function keys": media keys need fn.
        var standardFunctionKeys = false
    }

    enum Effect: Equatable {
        case report(HelperReport)
        case launch(String)
        /// Caps Lock's own function went to the virtual keyboard; its light may need updating.
        case capsLockSent
    }

    private(set) var config = Config()
    var app: String?
    /// Replaceable so the pipeline can be checked without a Finder.
    var finderCut: (UInt16, Mods, String?) -> KeyEngine.Action? = {
        FinderCut.shared.action(keycode: $0, mods: $1, app: $2)
    }

    private var state = KeyEngine.State()
    /// What each physical key (device + usage) turned into when it went down.
    private var routed: [String: UInt64] = [:]
    /// Modifier keys (after remapping) that are physically down.
    private var modifiersDown: Set<UInt64> = []
    private var fnDown = false

    // The virtual keyboard as the system sees it.
    private var reportModifiers: UInt8 = 0
    private var keyboardKeys: [UInt16] = []
    private var consumerKeys: [UInt16] = []
    private var topCaseKeys: [UInt16] = []
    private var appleKeyboardKeys: [UInt16] = []
    private var genericDesktopKeys: [UInt16] = []
    /// Keys the rules pressed with modifiers of their own, and those modifiers.
    private var heldExtras: [UInt64: UInt8] = [:]

    static let genericDesktopPage: UInt64 = 0x01
    static let keyboardPage: UInt64 = 0x07
    static let consumerPage: UInt64 = 0x0C
    static let topCasePage: UInt64 = 0xFF
    static let appleKeyboardPage: UInt64 = 0xFF01
    static let fnUsage: UInt64 = topCasePage << 32 | 0x03
    static let capsLockUsage: UInt64 = keyboardPage << 32 | 0x39

    /// HID modifier bits by keyboard usage (0xE0…0xE7), with their CGEventFlags.
    private static let modifierTable: [(usage: UInt64, hidBit: UInt8, mod: Mods, deviceBit: UInt64)] = [
        (0xE0, 0x01, .control, 0x1), (0xE1, 0x02, .shift, 0x2), (0xE2, 0x04, .option, 0x20), (0xE3, 0x08, .command, 0x8),
        (0xE4, 0x10, .control, 0x2000), (0xE5, 0x20, .shift, 0x4), (0xE6, 0x40, .option, 0x40), (0xE7, 0x80, .command, 0x10),
    ]

    // MARK: Input

    mutating func process(_ input: HelperInput) -> [Effect] {
        let source = UInt64(input.page) << 32 | UInt64(input.usage)
        let device = "\(input.vendorID):\(input.productID)"
        let physical = "\(device)|\(source)"
        let target: UInt64
        if input.pressed {
            let remapped = config.devices[device]?[source] ?? config.global[source] ?? source
            // The top row of a built-in keyboard: media keys unless fn says otherwise.
            if let media = config.functionKeys[device]?[remapped], fnDown == config.standardFunctionKeys {
                target = media
            } else {
                target = remapped
            }
            routed[physical] = target
        } else {
            target = routed.removeValue(forKey: physical) ?? source
        }
        var effects: [Effect] = []
        // A remap to "no key" (or the reserved low usages) swallows the key.
        if target >> 32 == Self.keyboardPage, target & 0xFFFF_FFFF < 4 { return effects }
        if target >> 32 == 0 { return effects }

        let time = input.timeMs
        if Self.isModifier(target) {
            if input.pressed { modifiersDown.insert(target) } else { modifiersDown.remove(target) }
            let keycode = KeyCatalog.key(usage: target)?.keycode ?? 0
            run(.init(kind: .flagsChanged, keycode: keycode, flags: physicalFlags(), timeMs: time, app: app),
                key: target, down: input.pressed, isModifier: true, into: &effects)
        } else if target == Self.fnUsage {
            fnDown = input.pressed
            run(.init(kind: .flagsChanged, keycode: 63, flags: physicalFlags(), timeMs: time, app: app),
                key: target, down: input.pressed, isModifier: true, into: &effects)
        } else if let keycode = KeyCatalog.key(usage: target)?.keycode {
            let flags = physicalFlags() | KeyCatalog.intrinsicFlags(keycode: keycode)
            var event = KeyEngine.Input(kind: input.pressed ? .keyDown : .keyUp, keycode: keycode, flags: flags, timeMs: time, app: app)
            if input.pressed, config.engine.finderCut { event.fallback = finderCut(keycode, Mods(flags: flags), app) }
            run(event,
                key: target, down: input.pressed, isModifier: false, into: &effects)
        } else {
            // No virtual keycode (media keys, F21–F24…): straight through.
            setKey(target, input.pressed, modifiers: baseline(), into: &effects)
        }
        if heldExtras.isEmpty { setModifiers(baseline(), into: &effects) }
        return effects
    }

    /// New rules start from a clean slate: whatever the old ones had pressed is
    /// released, so nothing they produced can stay down.
    mutating func update(_ new: Config) -> [Effect] {
        guard new != config else { return [] }
        config = new
        return reset()
    }

    /// Lets go of every key on the virtual keyboard and forgets all state.
    mutating func reset() -> [Effect] {
        state = .init()
        routed = [:]
        modifiersDown = []
        fnDown = false
        reportModifiers = 0
        keyboardKeys = []; consumerKeys = []; topCaseKeys = []; appleKeyboardKeys = []; genericDesktopKeys = []
        heldExtras = [:]
        return [.report(HelperReport(kind: .reset))]
    }

    private mutating func run(_ event: KeyEngine.Input, key: UInt64, down: Bool, isModifier: Bool, into effects: inout [Effect]) {
        let outputs = KeyEngine.process(event, config: config.engine, state: &state)
        for output in outputs {
            switch output {
            case .original(let flags):
                if isModifier {
                    // The modifier itself: shown as down/up, with whatever the rules add.
                    if key == Self.fnUsage { setTopCase(0x03, down, into: &effects) }
                    setModifiers(Self.hidModifiers(flags: flags) | heldExtraBits(), into: &effects)
                } else {
                    press(key, down: down, flags: flags, into: &effects)
                }
            case .key(let down, let keycode, _, let flags):
                guard let usage = KeyCatalog.key(keycode: keycode)?.usage else { continue }
                press(usage, down: down, flags: flags, into: &effects)
            case .launch(let bundleID):
                effects.append(.launch(bundleID))
            case .capsLock:
                setKey(Self.capsLockUsage, true, modifiers: baseline(), into: &effects)
                setKey(Self.capsLockUsage, false, modifiers: baseline(), into: &effects)
                effects.append(.capsLockSent)
            }
        }
    }

    /// A key as the rules decided: these exact modifiers while it goes down.
    private mutating func press(_ usage: UInt64, down: Bool, flags: UInt64, into effects: inout [Effect]) {
        if Self.isModifier(usage) {
            // A rule produced a modifier key: hold it like a physical one.
            if down { modifiersDown.insert(usage) } else { modifiersDown.remove(usage) }
            setModifiers(Self.hidModifiers(flags: physicalFlags()), into: &effects)
            return
        }
        if down {
            let wanted = Self.hidModifiers(flags: flags)
            let extra = wanted & ~baseline()
            heldExtras[usage] = extra == 0 ? nil : extra
            setModifiers(wanted, into: &effects)
            setKey(usage, true, modifiers: wanted, into: &effects)
        } else {
            setKey(usage, false, modifiers: reportModifiers, into: &effects)
            heldExtras[usage] = nil
        }
        if usage == Self.capsLockUsage { effects.append(.capsLockSent) }
    }

    // MARK: Modifiers

    /// The flags the physical modifier state amounts to, as an event tap would see them.
    private func physicalFlags() -> UInt64 {
        var flags: UInt64 = 0
        for modifier in Self.modifierTable where modifiersDown.contains(Self.keyboardPage << 32 | modifier.usage) {
            flags |= Mods.all.first { $0.mod == modifier.mod }!.flag | modifier.deviceBit
        }
        if fnDown { flags |= RawFlag.secondaryFn }
        return flags
    }

    /// What the virtual keyboard's modifiers should be when no rule is holding extra ones.
    private func baseline() -> UInt8 {
        let injected = KeyEngine.injected(config.engine, state)
        let flags = Mods(flags: physicalFlags()).union(injected).applied(to: physicalFlags())
        return Self.hidModifiers(flags: flags)
    }

    private func heldExtraBits() -> UInt8 { heldExtras.values.reduce(0, |) }

    /// CGEventFlags → HID modifier byte. Sides come from the device bits; a
    /// modifier added without one counts as the left key.
    static func isModifier(_ usage: UInt64) -> Bool {
        usage >> 32 == keyboardPage && (0xE0...0xE7).contains(usage & 0xFFFF_FFFF)
    }

    static func hidModifiers(flags: UInt64) -> UInt8 {
        var bits: UInt8 = 0
        for info in Mods.all where flags & info.flag != 0 {
            let left = modifierTable.first { $0.mod == info.mod && $0.deviceBit == info.leftBit }!
            let right = modifierTable.first { $0.mod == info.mod && $0.deviceBit == info.rightBit }!
            let hasLeft = flags & info.leftBit != 0, hasRight = flags & info.rightBit != 0
            if hasRight { bits |= right.hidBit }
            if hasLeft || !hasRight { bits |= left.hidBit }
        }
        return bits
    }

    // MARK: Reports

    private mutating func setModifiers(_ modifiers: UInt8, into effects: inout [Effect]) {
        guard modifiers != reportModifiers else { return }
        reportModifiers = modifiers
        effects.append(.report(HelperReport(kind: .keyboard, modifiers: reportModifiers, keys: keyboardKeys)))
    }

    private mutating func setKey(_ usage: UInt64, _ down: Bool, modifiers: UInt8, into effects: inout [Effect]) {
        let page = usage >> 32, code = UInt16(truncatingIfNeeded: usage & 0xFFFF)
        func toggle(_ keys: inout [UInt16]) -> Bool {
            if down {
                guard !keys.contains(code), keys.count < 32 else { return false }
                keys.append(code)
            } else {
                guard let index = keys.firstIndex(of: code) else { return false }
                keys.remove(at: index)
            }
            return true
        }
        switch page {
        case Self.keyboardPage:
            let changed = toggle(&keyboardKeys)
            guard changed || modifiers != reportModifiers else { return }
            reportModifiers = modifiers
            effects.append(.report(HelperReport(kind: .keyboard, modifiers: reportModifiers, keys: keyboardKeys)))
        case Self.consumerPage:
            if toggle(&consumerKeys) { effects.append(.report(HelperReport(kind: .consumer, keys: consumerKeys))) }
        case Self.topCasePage:
            if toggle(&topCaseKeys) { effects.append(.report(HelperReport(kind: .appleVendorTopCase, keys: topCaseKeys))) }
        case Self.appleKeyboardPage:
            if toggle(&appleKeyboardKeys) { effects.append(.report(HelperReport(kind: .appleVendorKeyboard, keys: appleKeyboardKeys))) }
        case Self.genericDesktopPage:
            if toggle(&genericDesktopKeys) { effects.append(.report(HelperReport(kind: .genericDesktop, keys: genericDesktopKeys))) }
        default:
            break
        }
    }

    private mutating func setTopCase(_ usage: UInt16, _ down: Bool, into effects: inout [Effect]) {
        setKey(Self.topCasePage << 32 | UInt64(usage), down, modifiers: reportModifiers, into: &effects)
    }
}

extension DriverPipeline.Config {
    /// Everything the rules ask for, as the helper path applies it: the key
    /// remaps (Caps Lock carrier included — the pipeline swallows it like the
    /// tap does), per-keyboard remaps, and the tap rules.
    init(program: KeyProgram, global: [HIDMapping.Entry]? = nil, devices: [KeyboardDevice: [HIDMapping.Entry]]? = nil,
         engine: KeyEngine.Config? = nil) {
        self.init()
        for entry in global ?? program.global { self.global[entry.src] = entry.dst }
        for (device, entries) in devices ?? program.devices {
            var map: [UInt64: UInt64] = [:]
            for entry in entries { map[entry.src] = entry.dst }
            self.devices["\(device.vendorID):\(device.productID)"] = map
        }
        self.engine = engine ?? program.tap
    }
}
