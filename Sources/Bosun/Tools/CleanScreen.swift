import AppKit
import SwiftUI

/// Fills every display with a plain color and ignores the keyboard, so both can
/// be wiped. Ends when Esc is pressed, or by itself after five minutes.
@MainActor
final class CleanScreen {
    static let shared = CleanScreen()
    static let limit: TimeInterval = 300

    private var windows: [NSWindow] = []
    private let block = KeyBlock()
    private var monitor: Any?
    private var limitTimer: Timer?
    private var screenObserver: NSObjectProtocol?

    var isActive: Bool { !windows.isEmpty }

    func begin() {
        guard !isActive else { return }
        block.onEscape = { [weak self] in self?.escapePressed() }
        let locked = block.start()
        // Sees Esc when the tap does not: without Accessibility, or while an
        // app has secure input on.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.block.handle(event.type == .keyUp ? .keyUp : .keyDown, keycode: Int64(event.keyCode))
            }
            return nil
        }
        cover()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cover() }
        }
        let timer = Timer(timeInterval: Self.limit, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.end() } }
        RunLoop.main.add(timer, forMode: .common)
        limitTimer = timer
        NSCursor.hide()
        Log.info("clean screen on (keyboard \(locked ? "locked" : "not locked: no Accessibility"))", "tools")
    }

    func end() {
        guard isActive else { return }
        limitTimer?.invalidate(); limitTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        block.stop()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
        NSCursor.unhide()
        Log.info("clean screen off", "tools")
    }

    /// Next turn of the run loop: `end()` tears down the tap that is calling.
    private func escapePressed() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.end() } }
    }

    private func cover() {
        windows.forEach { $0.orderOut(nil) }
        let white = UserDefaults.standard.bool(forKey: "tools.clean.white")
        windows = NSScreen.screens.map { screen in
            let window = CoverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.backgroundColor = white ? .white : .black
            window.contentView = NSHostingView(rootView: CleanScreenHint(white: white))
            window.setFrame(screen.frame, display: true)
            return window
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        windows.first?.makeKey()
    }

    private final class CoverWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }
}

/// Shown for a few seconds, then the screen is plain.
private struct CleanScreenHint: View {
    let white: Bool
    @State private var visible = true

    var body: some View {
        Text("Press Esc to exit")
            .font(.title3)
            .foregroundStyle(white ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
            .opacity(visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .seconds(4))
                withAnimation(.easeOut(duration: 0.6)) { visible = false }
            }
    }
}
