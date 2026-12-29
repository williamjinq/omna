import Foundation

/// /Library/Logs/Bosun/helper.log, readable by the user; rolls over at 1 MB.
enum HelperLog {
    static let directory = URL(fileURLWithPath: "/Library/Logs/Bosun", isDirectory: true)
    static let file = directory.appendingPathComponent("helper.log")
    private static let queue = DispatchQueue(label: "bosun.helper.log")
    private static var handle: FileHandle?
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func info(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async {
            FileHandle.standardError.write(Data(line.utf8))
            append(line)
        }
    }

    /// Waits for queued lines, but not for long: the disk may be what is stuck.
    static func flush() {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + 0.3)
    }

    private static func append(_ line: String) {
        let manager = FileManager.default
        if handle == nil {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o755])
            if !manager.fileExists(atPath: file.path) {
                manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o644])
            }
            handle = try? FileHandle(forWritingTo: file)
        }
        guard let current = handle, let end = try? current.seekToEnd() else { return }
        if end > 1_000_000 {
            try? current.close()
            handle = nil
            let previous = directory.appendingPathComponent("helper.1.log")
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: file, to: previous)
            append(line)
            return
        }
        try? current.write(contentsOf: Data(line.utf8))
    }
}
