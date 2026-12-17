import SwiftUI

/// One feature area of Bosun. A module does nothing until `start()` and must
/// undo every system-level change it made in `stop()`.
@MainActor
protocol BosunModule: AnyObject {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }
    /// Whether the module is on the first time Bosun runs.
    var enabledByDefault: Bool { get }
    func start()
    func stop()
    /// Called when the panel opens or closes, so modules can poll faster
    /// (or at all) only while someone is looking.
    func panelVisibilityChanged(_ visible: Bool)
}

extension BosunModule {
    var enabledByDefault: Bool { true }
    func panelVisibilityChanged(_ visible: Bool) {}
    var enabledKey: String { "module.\(id).enabled" }
}

/// Writes to stderr and to ~/Library/Logs/Bosun/bosun.log, so what happened
/// before a "it stopped working" report is still there afterwards. The file
/// rolls over to bosun.1.log at 1 MB. Safe to call from any thread.
enum Log {
    static func info(_ message: @autoclosure () -> String, _ tag: String = "bosun") {
        let text = message()
        FileHandle.standardError.write(Data("[\(tag)] \(text)\n".utf8))
        guard !isSelfTest else { return }
        let stamp = Date()
        queue.async { append("\(formatter.string(from: stamp)) [\(tag)] \(text)\n") }
    }

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Bosun", isDirectory: true)
    static let file = directory.appendingPathComponent("bosun.log")
    private static let previous = directory.appendingPathComponent("bosun.1.log")
    private static let limit: UInt64 = 1_000_000
    private static let isSelfTest = CommandLine.arguments.contains("--selftest")
    private static let queue = DispatchQueue(label: "bosun.log", qos: .utility)
    private static var handle: FileHandle?
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// Runs on `queue` only.
    private static func append(_ line: String) {
        let manager = FileManager.default
        if handle == nil {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: file.path) { manager.createFile(atPath: file.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: file)
        }
        guard let current = handle, let end = try? current.seekToEnd() else { return }
        if end >= limit {
            try? current.close()
            handle = nil
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: file, to: previous)
            append(line)
            return
        }
        try? current.write(contentsOf: Data(line.utf8))
    }
}
