import BosunHelperKit
import Foundation

/// Headless checks for the helper (driver) path.
enum DriverChecks {
    static let all: [SelfTest.Check] = [
        ("driver wire format: inputs, reports and status round trip", wire),
        ("driver pipeline: the user's rules (Caps + WASD, Right Control → fn)", userRules),
        ("driver pipeline: plain typing and modifiers pass through", plainTyping),
        ("driver pipeline: remaps per keyboard, media keys, swallowed keys", remaps),
        ("driver pipeline: nothing stays down", hygiene),
        ("driver pipeline: built-in top row sends media keys, fn sends F-keys", functionKeys),
        ("helper watch: lets go when Bosun or the main thread stalls, not after a pause", watchRules),
        ("helper watch: its thread reports a stuck main thread", watchThread),
        ("built-in keyboards on this Mac have an F-key table", builtInTables),
    ]

    private static func watchRules() -> String? {
        func run(_ seconds: Int, ping: Bool, beat: Bool, grabbing: Bool = true) -> WatchState.Verdict {
            var state = WatchState(now: 100, timeout: 3, maxGap: 1.5)
            var verdict = WatchState.Verdict.fine
            for step in 1...(seconds * 2) {
                let now = 100 + Double(step) / 2
                if ping { state.ping(now) }
                if beat { state.beat(now) }
                verdict = state.check(now, grabbing: grabbing)
            }
            return verdict
        }
        if run(10, ping: true, beat: true) != .fine { return "stalled while both answer" }
        if run(3, ping: false, beat: true) != .fine { return "gave up on Bosun too early" }
        if run(4, ping: false, beat: true) != .appStalled { return "missed a silent Bosun" }
        if run(4, ping: true, beat: false) != .mainStalled { return "missed a stuck main thread" }
        if run(4, ping: false, beat: false, grabbing: false) != .fine { return "acted without holding keyboards" }
        // The whole process was held up for 28 s: a fresh start, then the usual limit.
        var state = WatchState(now: 100, timeout: 3, maxGap: 1.5)
        if state.check(128, grabbing: true) != .fine { return "acted right after a pause" }
        for step in 1...6 where state.check(128 + Double(step) / 2, grabbing: true) != .fine { return "no grace after a pause" }
        if state.check(131.5, grabbing: true) != .mainStalled { return "never acted after a pause" }
        return nil
    }

    private static func watchThread() -> String? {
        let stalled = DispatchSemaphore(value: 0)
        let watch = KeyboardWatch(timeout: 0.3, interval: 0.05) { if $0 == .mainStalled { stalled.signal() } }
        watch.setGrabbing(true)
        watch.start()
        defer { watch.stop() }
        // This thread now blocks without a beat, like a stuck main thread.
        return stalled.wait(timeout: .now() + 3) == .success ? nil : "no report within 3 s"
    }

    /// The rules as stored on this Mac (keyboard.ruleset, version 2).
    static let userRuleset = #"{"rules":[{"enabled":true,"id":"rctrl-to-fn","name":"Right Control → fn","remap":{"from":"right_control","to":"fn"},"type":"remap"},{"enabled":true,"hold":{"alone":"normal","apps":{"apps":[],"mode":"all"},"holdAfterThreshold":false,"holdMods":[],"mappings":[{"from":{"key":"w","mods":[]},"id":"315DFF02-5DBB-490A-9AB5-8913698E489E","to":{"key":"up_arrow","mods":["control"]}},{"from":{"key":"a","mods":[]},"id":"B5F533CB-7AE5-4A8C-B766-59C15942D35B","to":{"key":"left_arrow","mods":["control"]}},{"from":{"key":"s","mods":[]},"id":"CBFCF6C0-B8DD-4228-B90D-94F939CC565B","to":{"key":"down_arrow","mods":["control"]}},{"from":{"key":"d","mods":[]},"id":"3FBCB18F-6C8F-4958-AC43-1A6D571470B0","to":{"key":"right_arrow","mods":["control"]}}],"tap":{"mods":[]},"thresholdMs":300,"trigger":"caps_lock"},"id":"caps-wasd","name":"Caps Lock + W A S D → arrows","type":"hold"}],"version":2}"#

    private static let nuphy = (vendor: UInt32(0x19F5), product: UInt32(0x6120))

    private struct Sim {
        var pipeline = DriverPipeline()
        var time: UInt64 = 1000
        var log: [String] = []

        init(_ config: DriverPipeline.Config) { _ = pipeline.update(config) }

        /// Sends a key and returns the resulting virtual keyboard reports, compactly.
        mutating func key(_ id: String, _ down: Bool, device: (vendor: UInt32, product: UInt32) = nuphy, after ms: UInt64 = 20) -> [String] {
            time += ms
            let usage = KeyCatalog.key(id)!.usage
            let input = HelperInput(vendorID: device.vendor, productID: device.product, page: UInt32(usage >> 32),
                                    usage: UInt32(usage & 0xFFFF_FFFF), pressed: down, timeMs: time)
            return pipeline.process(input).map(Self.text)
        }

        mutating func reset() -> [String] { pipeline.reset().map(Self.text) }

        static func text(_ effect: DriverPipeline.Effect) -> String {
            switch effect {
            case .report(let report):
                let keys = report.keys.map { String(format: "%02X", $0) }.joined(separator: ",")
                switch report.kind {
                case .keyboard: return "kb m\(String(format: "%02X", report.modifiers)) [\(keys)]"
                case .consumer: return "consumer [\(keys)]"
                case .appleVendorTopCase: return "topcase [\(keys)]"
                case .appleVendorKeyboard: return "apple [\(keys)]"
                case .genericDesktop: return "desktop [\(keys)]"
                case .reset: return "reset"
                }
            case .launch(let id): return "launch \(id)"
            case .capsLockSent: return "caps sent"
            }
        }
    }

    private static func expect(_ got: [String], _ want: [String], _ what: String) -> String? {
        got == want ? nil : "\(what): got \(got), want \(want)"
    }

    private static func userConfig() -> DriverPipeline.Config? {
        guard let set = try? JSONDecoder().decode(KeyRuleSet.self, from: Data(userRuleset.utf8)) else { return nil }
        return DriverPipeline.Config(program: KeyCompiler.compile(set.rules))
    }

    // MARK: Checks

    private static func wire() -> String? {
        let inputs = [HelperInput(vendorID: 0x19F5, productID: 0x6120, page: 7, usage: 0x39, pressed: true, timeMs: 123_456_789_012),
                      HelperInput(vendorID: 1, productID: 2, page: 0xFF01, usage: 0x10, pressed: false, timeMs: 0)]
        if HelperInput.decode(HelperInput.encode(inputs)) != inputs { return "inputs" }
        let reports = [HelperReport(kind: .keyboard, modifiers: 0x11, keys: [0x52, 0x04]), HelperReport(kind: .reset),
                       HelperReport(kind: .consumer, keys: [0xE9])]
        if HelperReport.decode(HelperReport.encode(reports)) != reports { return "reports" }
        var status = HelperStatus()
        status.grabbed = [.init(id: "1:2", name: "K")]
        status.keyboardReady = true
        if HelperStatus.decode(status.encoded()) != status { return "status" }
        return nil
    }

    private static func userRules() -> String? {
        guard let config = userConfig() else { return "ruleset does not decode" }
        var sim = Sim(config)
        // Caps (carried as F18) is swallowed; W becomes ⌃↑; letting go of W and Caps ends ⌃.
        if let e = expect(sim.key("caps_lock", true), [], "caps down") { return e }
        if let e = expect(sim.key("w", true), ["kb m01 []", "kb m01 [52]"], "caps+w") { return e }
        if let e = expect(sim.key("w", false), ["kb m01 []", "kb m00 []"], "w up") { return e }
        if let e = expect(sim.key("d", true), ["kb m01 []", "kb m01 [4F]"], "caps+d") { return e }
        if let e = expect(sim.key("d", false), ["kb m01 []", "kb m00 []"], "d up") { return e }
        if let e = expect(sim.key("caps_lock", false), [], "caps up after use") { return e }
        // Caps alone toggles Caps Lock on the virtual keyboard.
        _ = sim.key("caps_lock", true)
        if let e = expect(sim.key("caps_lock", false), ["kb m00 [39]", "kb m00 []", "caps sent"], "caps alone") { return e }
        // Right Control is fn (Apple top case usage 3), and fn+arrow works with it.
        if let e = expect(sim.key("right_control", true), ["topcase [03]"], "right control down") { return e }
        if let e = expect(sim.key("right_control", false), ["topcase []"], "right control up") { return e }
        // Caps with a real modifier: ⌘ held stays, ⌃ is added for the arrow.
        _ = sim.key("left_command", true)
        _ = sim.key("caps_lock", true)
        if let e = expect(sim.key("a", true), ["kb m09 []", "kb m09 [50]"], "cmd+caps+a") { return e }
        if let e = expect(sim.key("a", false), ["kb m09 []", "kb m08 []"], "a up keeps command") { return e }
        _ = sim.key("caps_lock", false)
        if let e = expect(sim.key("left_command", false), ["kb m00 []"], "command up") { return e }
        return nil
    }

    private static func plainTyping() -> String? {
        guard let config = userConfig() else { return "ruleset does not decode" }
        var sim = Sim(config)
        if let e = expect(sim.key("a", true), ["kb m00 [04]"], "a") { return e }
        if let e = expect(sim.key("a", false), ["kb m00 []"], "a up") { return e }
        if let e = expect(sim.key("left_shift", true), ["kb m02 []"], "shift") { return e }
        if let e = expect(sim.key("w", true), ["kb m02 [1A]"], "shift+w without caps is W") { return e }
        if let e = expect(sim.key("left_shift", false), ["kb m00 [1A]"], "shift up while w held") { return e }
        if let e = expect(sim.key("w", false), ["kb m00 []"], "w up") { return e }
        // Rollover: two keys down at once keep both in the report.
        _ = sim.key("j", true)
        if let e = expect(sim.key("k", true), ["kb m00 [0D,0E]"], "rollover") { return e }
        _ = sim.key("j", false)
        if let e = expect(sim.key("k", false), ["kb m00 []"], "rollover up") { return e }
        // Right shift keeps its side.
        if let e = expect(sim.key("right_shift", true), ["kb m20 []"], "right shift") { return e }
        if let e = expect(sim.key("right_shift", false), ["kb m00 []"], "right shift up") { return e }
        return nil
    }

    private static func remaps() -> String? {
        let caps = KeyCatalog.key("caps_lock")!.usage, esc = KeyCatalog.key("escape")!.usage
        let a = KeyCatalog.key("a")!.usage
        var config = DriverPipeline.Config()
        config.devices["\(nuphy.vendor):\(nuphy.product)"] = [caps: esc]
        config.global[a] = 0x7_0000_0000   // "no key"
        var sim = Sim(config)
        if let e = expect(sim.key("caps_lock", true), ["kb m00 [29]"], "per-keyboard caps→esc") { return e }
        _ = sim.key("caps_lock", false)
        if let e = expect(sim.key("caps_lock", true, device: (1, 2)), ["kb m00 [39]", "caps sent"], "other keyboard keeps caps") { return e }
        _ = sim.key("caps_lock", false, device: (1, 2))
        if let e = expect(sim.key("a", true), [], "a swallowed") { return e }
        if let e = expect(sim.key("a", false), [], "a up swallowed") { return e }
        if let e = expect(sim.key("volume_increment", true), ["consumer [E9]"], "media key") { return e }
        if let e = expect(sim.key("volume_increment", false), ["consumer []"], "media key up") { return e }
        if let e = expect(sim.key("mission_control", true), ["apple [10]"], "apple vendor key") { return e }
        if let e = expect(sim.key("mission_control", false), ["apple []"], "apple vendor key up") { return e }
        return nil
    }

    /// This Mac's `FnFunctionUsageMap` (MacBook Pro, Apple Silicon).
    static let builtInFnMap = "0x0007003a,0x00ff0005,0x0007003b,0x00ff0004,0x0007003c,0xff010010,0x0007003d,0x000c0221,0x0007003e,0x000c00cf,0x0007003f,0x0001009b,0x00070040,0x000c00b4,0x00070041,0x000c00cd,0x00070042,0x000c00b3,0x00070043,0x000c00e2,0x00070044,0x000c00ea,0x00070045,0x000c00e9"

    private static func functionKeys() -> String? {
        let builtIn = (vendor: UInt32(0x5AC), product: UInt32(0x342))
        let pairs = HIDMapping.parseFnUsagePairs(builtInFnMap)
        if pairs.count != 12 { return "parsed \(pairs.count) pairs, want 12" }
        guard let base = userConfig() else { return "ruleset does not decode" }
        var config = base
        config.functionKeys["\(builtIn.vendor):\(builtIn.product)"] = pairs
        var sim = Sim(config)
        // No fn: the media keys, through the pages the virtual keyboard understands.
        if let e = expect(sim.key("f1", true, device: builtIn), ["consumer [70]"], "F1 → brightness down") { return e }
        if let e = expect(sim.key("f1", false, device: builtIn), ["consumer []"], "F1 up") { return e }
        if let e = expect(sim.key("f2", true, device: builtIn), ["consumer [6F]"], "F2 → brightness up") { return e }
        _ = sim.key("f2", false, device: builtIn)
        if let e = expect(sim.key("f3", true, device: builtIn), ["apple [10]"], "F3 → Mission Control") { return e }
        _ = sim.key("f3", false, device: builtIn)
        if let e = expect(sim.key("f6", true, device: builtIn), ["desktop [9B]"], "F6 → Do Not Disturb") { return e }
        if let e = expect(sim.key("f6", false, device: builtIn), ["desktop []"], "F6 up") { return e }
        if let e = expect(sim.key("f12", true, device: builtIn), ["consumer [E9]"], "F12 → volume up") { return e }
        _ = sim.key("f12", false, device: builtIn)
        // fn (here Right Control, remapped) held: the plain F-key.
        _ = sim.key("right_control", true, device: builtIn)
        if let e = expect(sim.key("f1", true, device: builtIn), ["kb m00 [3A]"], "fn + F1 → F1") { return e }
        _ = sim.key("right_control", false, device: builtIn)
        // Released after fn: the key-up still releases F1, not brightness.
        if let e = expect(sim.key("f1", false, device: builtIn), ["kb m00 []"], "F1 up after fn up") { return e }
        // External keyboards are left alone.
        if let e = expect(sim.key("f1", true), ["kb m00 [3A]"], "external F1") { return e }
        _ = sim.key("f1", false)
        // "Use F1, F2, etc. as standard function keys": the other way round.
        config.standardFunctionKeys = true
        sim = Sim(config)
        if let e = expect(sim.key("f1", true, device: builtIn), ["kb m00 [3A]"], "standard F1") { return e }
        _ = sim.key("f1", false, device: builtIn)
        _ = sim.key("right_control", true, device: builtIn)
        if let e = expect(sim.key("f1", true, device: builtIn), ["consumer [70]"], "standard fn + F1 → brightness") { return e }
        _ = sim.key("f1", false, device: builtIn)
        _ = sim.key("right_control", false, device: builtIn)
        return nil
    }

    private static func builtInTables() -> String? {
        let classified = HIDMapping.classifiedKeyboards()
        for device in classified.builtIn where classified.builtInFnMaps[device]?.count != 12 {
            return "\(device.name) (\(device.id)): \(classified.builtInFnMaps[device]?.count ?? 0) F-keys"
        }
        if !classified.builtIn.isEmpty, HIDMapping.registryFnUsageMaps().isEmpty { return "FnFunctionUsageMap not found in the IORegistry" }
        return nil
    }

    private static func hygiene() -> String? {
        guard let config = userConfig() else { return "ruleset does not decode" }
        var sim = Sim(config)
        // Config changes mid-press: the key-up still releases what its key-down pressed.
        _ = sim.key("caps_lock", true)
        _ = sim.key("w", true)
        if let e = expect(sim.pipeline.update(DriverPipeline.Config()).map(Sim.text), ["reset"], "config change releases everything") { return e }
        if let e = expect(sim.key("w", false), [], "stray w up after the reset") { return e }
        if let e = expect(sim.reset(), ["reset"], "reset") { return e }
        if let e = expect(sim.key("x", true), ["kb m00 [1B]"], "fresh after reset") { return e }
        return nil
    }
}
