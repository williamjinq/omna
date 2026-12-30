import BosunHelperKit
import AppKit
import IOKit.pwr_mgt

enum ToolsChecks {
    static let all: [SelfTest.Check] = [
        ("tools: keep awake pauses at critical heat and resumes only when cool", {
            typealias S = ProcessInfo.ThermalState
            let cases: [(S, Bool, Bool)] = [(.nominal, false, false), (.serious, false, false), (.critical, false, true),
                                            (.serious, true, true), (.fair, true, false)]
            for (state, paused, want) in cases where KeepAwake.shouldPause(state, paused: paused) != want { return "\(state.rawValue) \(paused)" }
            return nil
        }),
        ("tools: keep awake holds a power assertion and lets go", {
            MainActor.assumeIsolated {
                func held() -> Bool {
                    var all: Unmanaged<CFDictionary>?
                    guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess,
                          let mine = (all?.takeRetainedValue() as? [NSNumber: [[String: Any]]])?[NSNumber(value: getpid())] else { return false }
                    return mine.contains { $0[kIOPMAssertionNameKey] as? String == "Omna Keep Awake" }
                }
                let awake = KeepAwake()
                awake.start(minutes: 30)
                defer { awake.stop() }
                if !awake.pausedForHeat, !held() { return "no assertion" }
                awake.stop()
                return held() ? "still held" : nil
            }
        }),
        ("tools: one press of Esc ends the clean screen, other keys do not", {
            MainActor.assumeIsolated {
                let block = KeyBlock()
                var ended = 0
                block.onEscape = { ended += 1 }
                block.handle(.keyDown, keycode: 0); block.handle(.keyUp, keycode: 0)
                block.handle(.keyDown, keycode: 53)
                if ended != 0 { return "ended early" }
                block.handle(.keyUp, keycode: 53)
                return ended == 1 ? nil : "ended \(ended) times"
            }
        }),
        ("tools: microphone and camera notifications", {
            let zoom = DeviceUse.App(id: "zoom", name: "Zoom"), memo = DeviceUse.App(id: "memo", name: "Memos")
            let events = DeviceUse.started(before: ([zoom], []), now: ([zoom, memo], ["FaceTime HD"]), muted: [])
            if events != ["Memos is using the microphone", "FaceTime HD is on"] { return "\(events)" }
            let quiet = DeviceUse.started(before: ([], ["FaceTime HD"]), now: ([memo], ["FaceTime HD"]), muted: ["memo"])
            return quiet.isEmpty ? nil : "\(quiet)"
        }),
        ("tools: live camera and microphone readers answer", {
            _ = DeviceUse.runningCameras(); _ = DeviceUse.recordingProcesses(); return nil
        }),
        ("tools: desktop cover sits between widgets and windows, wallpaper fills the display", {
            guard DesktopHide.level > Int(CGWindowLevelForKey(.desktopIconWindow)) + 2, DesktopHide.level < 0 else { return "level \(DesktopHide.level)" }
            let screen = CGRect(x: 0, y: 0, width: 200, height: 100), square = CGSize(width: 50, height: 50)
            let filled = DesktopLayout.rect(image: square, in: screen, scaling: .scaleProportionallyUpOrDown, clips: true)
            let fitted = DesktopLayout.rect(image: square, in: screen, scaling: .scaleProportionallyUpOrDown, clips: false)
            if filled != CGRect(x: 0, y: -50, width: 200, height: 200) { return "\(filled)" }
            return fitted == CGRect(x: 50, y: 0, width: 100, height: 100) ? nil : "\(fitted)"
        }),
        ("tools: which processes can be quit", {
            if ProcessQuit.allowed(pid: getpid(), name: "Bosun", readable: true) { return "itself" }
            if ProcessQuit.allowed(pid: 500, name: "loginwindow", readable: true) { return "loginwindow" }
            if ProcessQuit.allowed(pid: 500, name: "node", readable: false) { return "another user's" }
            return ProcessQuit.allowed(pid: 500, name: "node", readable: true) ? nil : "node refused"
        }),
        ("tools: helper hardware status round trip", {
            var status = HardwareStatus()
            status.fansManual = true; status.awdlDown = true; status.fanError = "x"
            return HardwareStatus.decode(status.encoded()) == status ? nil : "differs"
        }),
        ("tools: a restarted helper reads back the fan speed", {
            for percent in [0, 70, 100] where FanMarker.decode(FanMarker.encode(percent)) != percent { return "\(percent)" }
            for bad in ["", "x", "-1", "101"] where FanMarker.decode(Data(bad.utf8)) != nil { return "accepted \"\(bad)\"" }
            return nil
        }),
        ("finder cut: only what ⌘X copied is moved, once", {
            var t = FinderCut.Tracker()
            t.pressedCut(count: 5); t.observed(count: 5, hasFiles: true)
            if t.takePaste(count: 5) { return "nothing was selected, yet an older copy would move" }
            t.pressedCut(count: 5); t.observed(count: 6, hasFiles: true)
            if !t.takePaste(count: 6) { return "cut files do not move" }
            if t.takePaste(count: 6) { return "moved twice" }
            t.pressedCut(count: 6); t.observed(count: 7, hasFiles: true)
            if t.takePaste(count: 8) { return "a later copy would move" }
            t.pressedCut(count: 8); t.observed(count: 9, hasFiles: false)
            return t.takePaste(count: 9) ? "text would move" : nil
        }),
        ("finder cut: ⌘X becomes ⌘C and ⌘V becomes ⌥⌘V on the virtual keyboard", {
            var config = DriverPipeline.Config()
            config.engine.finderCut = true
            var pipeline = DriverPipeline()
            _ = pipeline.update(config)
            pipeline.app = FinderCut.finder
            pipeline.finderCut = { key, mods, app in
                guard mods == .command, app == FinderCut.finder else { return nil }
                return key == FinderCut.x ? .key(FinderCut.c, .command) : key == FinderCut.v ? .key(FinderCut.v, [.command, .option]) : nil
            }
            var time: UInt64 = 0
            func key(_ id: String, _ down: Bool) -> [HelperReport] {
                time += 20
                let usage = KeyCatalog.key(id)!.usage
                return pipeline.process(HelperInput(vendorID: 1, productID: 1, page: UInt32(usage >> 32), usage: UInt32(usage & 0xFFFF), pressed: down, timeMs: time))
                    .compactMap { if case .report(let report) = $0 { report } else { nil } }
            }
            _ = key("left_command", true)
            guard let cut = key("x", true).last, cut.keys == [0x06], cut.modifiers == 0x08 else { return "x" }
            _ = key("x", false)
            guard let paste = key("v", true).last, paste.keys == [0x19], paste.modifiers == 0x0C else { return "v" }
            _ = key("v", false)
            guard let end = key("left_command", false).last, end.keys.isEmpty, end.modifiers == 0 else { return "something stays down" }
            guard key("x", true).last?.keys == [0x1B] else { return "plain x changed" }
            return nil
        }),
        ("cleanup: what may be touched", catalog),
        ("cleanup: moving to the Trash and back", mover),
        ("cleanup: files in use", {
            let home = "/Users/me"
            let open = FilesInUse.parseLsof("p1\ncpython3\nf3\nn/Users/me/.cache/uv/a.so\nn/usr/lib/x\n", home: home)
            let run = FilesInUse.parseCommands("node /Users/me/.npm/_cacache/x.js --a\n/bin/zsh\n", home: home)
            let use = FilesInUse(paths: open + run, complete: true)
            if use.user(of: "/Users/me/.cache/uv") != "python3" { return "open file" }
            if use.user(of: "/Users/me/.npm/_cacache") != "x.js" { return "command line" }
            if use.user(of: "/Users/me/.cache/u") != nil { return "prefix of a name" }
            if !CleanupModel.belongs("com.a.b", id: "com.a.b", name: "") || !CleanupModel.belongs("Dia", id: "x.y", name: "Dia") { return "running app" }
            return CleanupModel.belongs("com.a.bc", id: "com.a.b", name: "B") ? "different app" : nil
        }),
    ]

    private static func sandbox(_ body: (String) throws -> String?) -> String? {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bosun-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        do { return try body(home.path) } catch { return "\(error)" }
    }

    private static func write(_ path: String, age days: Double = 0) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: path)
    }

    private static let old = "11111111-1111-4111-8111-111111111111", resumed = "22222222-2222-4222-8222-222222222222"

    private static func catalog() -> String? {
        sandbox { home in
            let project = "\(home)/.claude/projects/-p"
            try write("\(project)/\(old).jsonl", age: 10)
            try write("\(project)/\(old)/subagents/a.jsonl", age: 10)
            try write("\(project)/\(resumed).jsonl", age: 10)
            try write("\(project)/\(resumed)/subagents/a.jsonl", age: 1)       // one fresh file keeps the session
            try write("\(project)/memory/MEMORY.md", age: 90)
            try write("\(project)/notes.jsonl", age: 90)
            try write("\(home)/Documents/x/file", age: 90)
            try write("\(home)/Library/Caches/com.apple.Safari/x")
            try write("\(home)/Library/Caches/com.a.b.ShipIt/x")
            try FileManager.default.createDirectory(atPath: "\(home)/.cache", withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: "\(home)/.cache/uv", withDestinationPath: "\(home)/Documents/x")
            let items = CleanupCatalog.items(home: home, claudeDays: 7)
            let paths = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.paths) })
            if paths["claude-sessions"] != ["\(project)/\(old)", "\(project)/\(old).jsonl"] { return "sessions \(paths["claude-sessions"] ?? [])" }
            if paths["claude-subagents"] != ["\(project)/\(old)/subagents"] { return "subagents \(paths["claude-subagents"] ?? [])" }
            if paths["uv"] != nil { return "follows a link" }
            if paths["cache:com.apple.Safari"] != nil { return "Apple cache listed" }
            if paths["cache:com.a.b.ShipIt"] == nil { return "updater not listed" }
            if items.contains(where: { $0.group == .ai && $0.preselected }) { return "AI data ticked by itself" }
            for path in ["\(home)/Documents/x", home, "\(home)/Library/Caches/", "\(home)/Library/Caches/../x", "\(project)/memory", "/etc"]
            where CleanupCatalog.isSafe(path, home: home) { return "\(path) allowed" }
            return nil
        }
    }

    private static func mover() -> String? {
        sandbox { home in
            let project = "\(home)/.claude/projects/-p", manager = FileManager.default
            let paths = ["\(project)/\(old)", "\(project)/\(old)/subagents", "\(project)/\(old).jsonl"]
            try write("\(project)/\(old)/subagents/a.jsonl")
            try write("\(project)/\(old).jsonl")
            try write("\(project)/memory/MEMORY.md")
            let sizes = Dictionary(uniqueKeysWithValues: paths.map { ($0, FileTree.size($0)) })
            if sizes[paths[2]] != 8192 { return "size \(sizes[paths[2]] ?? -1)" }
            let staging = URL(fileURLWithPath: "\(home)/staging")
            // A Trash that refuses: everything goes back.
            let refused = CleanupMover.move(paths, sizes: sizes, home: home, staging: staging) { _ in throw POSIXError(.EPERM) }
            if refused.moved != 0 || !paths.allSatisfy(manager.fileExists) { return "not put back" }
            try manager.removeItem(at: staging)
            let result = CleanupMover.move(paths, sizes: sizes, home: home, staging: staging) { try manager.moveItem(at: $0, to: URL(fileURLWithPath: "\(home)/trash")) }
            if !result.problems.isEmpty { return "\(result.problems)" }
            if result.moved != sizes[paths[0]]! + sizes[paths[2]]! { return "counted twice" }
            if paths.contains(where: manager.fileExists) { return "still there" }
            if !manager.fileExists(atPath: "\(home)/trash/.claude/projects/-p/\(old)/subagents/a.jsonl") { return "paths not kept" }
            return manager.fileExists(atPath: "\(project)/memory/MEMORY.md") ? nil : "memory gone"
        }
    }
}
