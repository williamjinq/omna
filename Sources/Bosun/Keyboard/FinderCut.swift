import AppKit
import ApplicationServices

/// ⌘X on files in Finder: the press is sent as ⌘C, and the next ⌘V as ⌥⌘V
/// ("Move Item Here"), so Finder itself does the move. Called from whichever
/// thread handles keys.
final class FinderCut: @unchecked Sendable {
    static let shared = FinderCut()
    static let finder = "com.apple.finder"
    static let x: UInt16 = 7, c: UInt16 = 8, v: UInt16 = 9

    /// Follows the pasteboard so that only what ⌘X put there is ever moved.
    struct Tracker {
        /// Pasteboard count when ⌘X was pressed, until Finder's copy arrives.
        private(set) var waitingFrom: Int?
        /// Pasteboard count that holds the cut files.
        private(set) var cutCount: Int?

        mutating func pressedCut(count: Int) {
            waitingFrom = count
            cutCount = nil
        }
        /// Nothing selected: the pasteboard never changes and nothing is cut.
        mutating func observed(count: Int, hasFiles: Bool) {
            guard let from = waitingFrom, count != from else { return }
            waitingFrom = nil
            cutCount = hasFiles ? count : nil
        }
        mutating func gaveUp() { waitingFrom = nil }
        /// True if this paste should move; a cut is good for one move.
        mutating func takePaste(count: Int) -> Bool {
            defer { cutCount = nil; waitingFrom = nil }
            return cutCount == count
        }
    }

    private let lock = NSLock()
    private var tracker = Tracker()
    private let queue = DispatchQueue(label: "bosun.findercut", qos: .userInitiated)

    /// What a ⌘X or ⌘V press in Finder should be instead, or nil to leave it alone.
    func action(keycode: UInt16, mods: Mods, app: String?) -> KeyEngine.Action? {
        guard app == Self.finder, mods == .command, keycode == Self.x || keycode == Self.v,
              AXIsProcessTrusted(), !Self.isEditingText() else { return nil }
        let count = NSPasteboard.general.changeCount
        lock.lock()
        defer { lock.unlock() }
        if keycode == Self.x {
            tracker.pressedCut(count: count)
            watch(from: count, attempt: 0)
            return .key(Self.c, .command)
        }
        if tracker.waitingFrom != nil { tracker.observed(count: count, hasFiles: Self.pasteboardHasFiles()) }
        return tracker.takePaste(count: count) ? .key(Self.v, [.command, .option]) : nil
    }

    private func watch(from count: Int, attempt: Int) {
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in
            let now = NSPasteboard.general.changeCount
            let hasFiles = now != count && Self.pasteboardHasFiles()
            lock.lock()
            defer { lock.unlock() }
            guard tracker.waitingFrom == count else { return }
            if now != count {
                tracker.observed(count: NSPasteboard.general.changeCount, hasFiles: hasFiles)
            } else if attempt < 20 {
                watch(from: count, attempt: attempt + 1)
            } else {
                tracker.gaveUp()
            }
        }
    }

    private static func pasteboardHasFiles() -> Bool {
        NSPasteboard.general.types?.contains(.fileURL) ?? false
    }

    /// Renaming a file or typing in the search field: ⌘X must stay a text cut.
    /// If Finder does not answer in time, treat it as text and change nothing.
    private static func isEditingText() -> Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finder).first else { return true }
        let element = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused)
        if result == .noValue { return false }          // the desktop, or an empty window
        guard result == .success, let focused else { return true }
        let target = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(target, 0.15)
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXRoleAttribute as CFString, &role) == .success else { return true }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role as? String ?? "")
    }
}
