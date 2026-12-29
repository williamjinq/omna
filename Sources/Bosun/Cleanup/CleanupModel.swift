import AppKit
import SwiftUI

/// What running programs hold open or were started from.
struct FilesInUse {
    var paths: [(path: String, program: String)] = []
    /// False when the check itself failed; then nothing may be moved.
    var complete = false

    func user(of path: String) -> String? {
        paths.first { $0.path == path || $0.path.hasPrefix(path + "/") }?.program
    }

    static func read(home: String) -> FilesInUse {
        var result = FilesInUse()
        guard let open = output("/usr/sbin/lsof", ["-nP", "-Fcn", "-u", String(getuid())]),
              let commands = output("/bin/ps", ["-xww", "-o", "command="]) else { return result }
        result.paths = parseLsof(open, home: home) + parseCommands(commands, home: home)
        result.complete = open.contains("\nn/")
        return result
    }

    static func parseLsof(_ text: String, home: String) -> [(path: String, program: String)] {
        var program = "", found: [(String, String)] = []
        for line in text.split(separator: "\n") {
            if line.first == "c" { program = String(line.dropFirst()) }
            if line.first == "n", line.dropFirst().hasPrefix(home + "/") { found.append((String(line.dropFirst()), program)) }
        }
        return found
    }

    /// Scripts are read once and closed, so a tool running out of a cache only shows in its command line.
    static func parseCommands(_ text: String, home: String) -> [(path: String, program: String)] {
        var found: [(String, String)] = []
        for line in text.split(separator: "\n") {
            for word in line.split(separator: " ") {
                guard let start = word.range(of: home + "/") else { continue }
                let path = String(word[start.lowerBound...])
                found.append((path, (path as NSString).lastPathComponent))
            }
        }
        return found
    }

    private static func output(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()      // lsof exits 1 when any file could not be read; the output is still good
        return String(decoding: data, as: UTF8.self)
    }
}

enum CleanupMover {
    struct Result: Equatable {
        var moved: Int64 = 0
        var problems: [String] = []
    }

    /// Leaves out paths that lie inside another selected path.
    static func outermost(_ paths: [String]) -> [String] {
        let all = Set(paths)
        return all.filter { path in
            var parent = (path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if all.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }.sorted()
    }

    /// Gathers everything in one folder that keeps the paths below home, then puts
    /// that folder in the Trash, so putting something back is one drag.
    static func move(_ paths: [String], sizes: [String: Int64], home: String, staging: URL,
                     trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Result {
        let manager = FileManager.default
        var result = Result(), done: [(from: String, to: String)] = []
        for path in outermost(paths) {
            guard CleanupCatalog.isSafe(path, home: home) else { continue }
            let target = staging.path + path.dropFirst(home.count)
            do {
                try manager.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // rename, not moveItem: it either happens at once or not at all.
                guard rename(path, target) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                done.append((path, target))
                result.moved += sizes[path] ?? 0
            } catch {
                result.problems.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard !done.isEmpty else {
            try? manager.removeItem(at: staging)      // only the empty folders made above
            return result
        }
        do {
            try trash(staging)
        } catch {
            var stuck = false
            for item in done.reversed() where rename(item.to, item.from) != 0 { stuck = true }
            result.moved = 0
            result.problems.append("The Trash did not accept the files: \(error.localizedDescription)"
                                   + (stuck ? " Some are still in \(staging.path)." : " Everything was put back."))
        }
        return result
    }
}

@MainActor
final class CleanupModel: ObservableObject {
    static let shared = CleanupModel()
    static let ages = [1, 3, 7, 14, 30]

    @Published private(set) var items: [CleanupItem] = []
    @Published var selected: Set<String> = []
    @Published private(set) var scanning = false
    @Published private(set) var moving = false
    @Published private(set) var message: String?
    @Published var claudeDays = UserDefaults.standard.object(forKey: "cleanup.claudeDays") as? Int ?? 7 {
        didSet {
            UserDefaults.standard.set(claudeDays, forKey: "cleanup.claudeDays")
            if oldValue != claudeDays { scan() }
        }
    }
    private var generation = 0

    var selectedItems: [CleanupItem] { items.filter { selected.contains($0.id) && $0.blocked == nil } }
    var selectedSize: Int64 { Self.total(selectedItems) }

    static func total(_ items: [CleanupItem]) -> Int64 {
        let sizes = items.reduce(into: [String: Int64]()) { $0.merge($1.sizes) { a, _ in a } }
        return CleanupMover.outermost(Array(sizes.keys)).reduce(0) { $0 + (sizes[$1] ?? 0) }
    }

    private struct RunningApp { let id: String; let name: String }
    private static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.map { RunningApp(id: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "") }
    }

    func scan(keepMessage: Bool = false) {
        generation += 1
        let run = generation, days = claudeDays, apps = Self.runningApps(), home = NSHomeDirectory()
        let firstScan = items.isEmpty
        scanning = true
        if !keepMessage { message = nil }
        Task.detached(priority: .userInitiated) {
            let found = Self.load(home: home, days: days, apps: apps)
            await MainActor.run {
                guard run == self.generation else { return }
                self.items = found.map { item in
                    var item = item
                    if item.group == .apps || item.group == .updates { item.title = Self.appName(item) }
                    return item
                }
                let usable = Set(found.filter { $0.blocked == nil }.map(\.id))
                self.selected = firstScan ? Set(found.filter { $0.preselected && $0.blocked == nil }.map(\.id))
                                          : self.selected.intersection(usable)
                self.scanning = false
            }
        }
    }

    nonisolated private static func load(home: String, days: Int, apps: [RunningApp]) -> [CleanupItem] {
        let inUse = FilesInUse.read(home: home)
        var items = CleanupCatalog.items(home: home, claudeDays: days).map { block($0, inUse: inUse, apps: apps) }
        let paths = Array(Set(items.flatMap(\.paths)))
        var sizes = [Int64](repeating: 0, count: paths.count)
        sizes.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: paths.count) { out[$0] = FileTree.size(paths[$0]) }
        }
        let byPath = Dictionary(uniqueKeysWithValues: zip(paths, sizes))
        for index in items.indices { for path in items[index].paths { items[index].sizes[path] = byPath[path] } }
        return items.filter { $0.size >= ($0.group == .apps ? CleanupCatalog.minimumAppCache : CleanupCatalog.minimumSize) }
            .sorted { $0.size > $1.size }
    }

    nonisolated private static func block(_ item: CleanupItem, inUse: FilesInUse, apps: [RunningApp]) -> CleanupItem {
        var item = item
        if !inUse.complete {
            item.blocked = "Could not check what is in use"
        } else if item.skipsBusyPaths {
            item.paths.removeAll { inUse.user(of: $0) != nil }
        } else if let owner = item.app, let app = apps.first(where: { belongs(owner, id: $0.id, name: $0.name) }) {
            item.blocked = "\(app.name.isEmpty ? owner : app.name) is open"
        } else if let program = item.paths.lazy.compactMap({ inUse.user(of: $0) }).first {
            item.blocked = "In use by \(program)"
        }
        return item
    }

    /// Does a cache folder name belong to this running app?
    nonisolated static func belongs(_ owner: String, id: String, name: String) -> Bool {
        let owner = owner.lowercased(), id = id.lowercased(), name = name.lowercased()
        if !id.isEmpty, owner == id || owner.hasPrefix(id + ".") || id.hasPrefix(owner + ".") { return true }
        return !name.isEmpty && (owner == name || owner == name.replacingOccurrences(of: " ", with: ""))
    }

    private static func appName(_ item: CleanupItem) -> String {
        guard let app = item.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return item.title }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Everything is looked up afresh: a session resumed or an app opened since
    /// the scan is left alone.
    func moveSelectedToTrash() {
        guard !moving, !scanning else { return }
        let ids = Set(selectedItems.map(\.id)), days = claudeDays, apps = Self.runningApps(), home = NSHomeDirectory()
        let shown = selectedItems.reduce(into: [String: Int64]()) { $0.merge($1.sizes) { a, _ in a } }
        guard !ids.isEmpty else { return }
        moving = true
        message = nil
        Task.detached(priority: .userInitiated) {
            let inUse = FilesInUse.read(home: home)
            let fresh = CleanupCatalog.items(home: home, claudeDays: days).filter { ids.contains($0.id) }
                .map { Self.block($0, inUse: inUse, apps: apps) }
            // Only what the list showed, minus what is busy by now.
            let paths = fresh.filter { $0.blocked == nil }.flatMap(\.paths).filter { shown[$0] != nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let staging = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Bosun/Omna Cleanup \(formatter.string(from: Date()))")
            let result = CleanupMover.move(paths, sizes: shown, home: home, staging: staging)
            Log.info("cleanup: \(result.moved) bytes from \(paths.count) paths to the Trash; problems: \(result.problems)", "cleanup")
            await MainActor.run {
                self.moving = false
                self.selected = []
                self.message = (result.moved > 0 ? "Moved \(Format.disk(result.moved)) to the Trash. Empty the Trash to free the space." : "Nothing was moved.")
                    + (result.problems.isEmpty ? "" : "\n" + result.problems.prefix(5).joined(separator: "\n"))
                self.scan(keepMessage: true)
            }
        }
    }
}
