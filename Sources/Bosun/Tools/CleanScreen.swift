import AppKit
import SwiftUI

/// Fills every display with a plain color and ignores the keyboard, so both can
/// be wiped. Ends when Esc is held, or by itself after five minutes.
@MainActor
final class CleanScreen {
    static let shared = CleanScreen()
    static let holdSeconds = 2.0
    static let limit: TimeInterval = 300
    private static let escape: Int64 = 53

    private var windows: [NSWindow] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitor: Any?
    private var holdTimer: Timer?
    private var limitTimer: Timer?
    private var screenObserver: NSObjectProtocol?

    var isActive: Bool { !windows.isEmpty }

    func begin() {
        guard !isActive else { return }
        let locked = installTap()
        if !locked {
            // Without Accessibility keys cannot be swallowed, only watched here.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.key(Int64(event.keyCode), down: event.type == .keyDown, isRepeat: event.type == .keyDown && event.isARepeat)
                }
                return nil
            }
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
        holdTimer?.invalidate(); holdTimer = nil
        limitTimer?.invalidate(); limitTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
        NSCursor.unhide()
        Log.info("clean screen off", "tools")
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

    /// Esc has to be held on its own clock: other keys may be pressed meanwhile.
    fileprivate func key(_ code: Int64, down: Bool, isRepeat: Bool) {
        guard code == Self.escape, !isRepeat else { return }
        holdTimer?.invalidate()
        holdTimer = nil
        guard down else { return }
        let timer = Timer(timeInterval: Self.holdSeconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.end() } }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    fileprivate func reenableTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private func installTap() -> Bool {
        // 14 = system-defined events: brightness, volume and media keys.
        let mask = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue, 14]
            .reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1) }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: cleanScreenTap, userInfo: nil),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        tap = port
        self.source = source
        return true
    }

    private final class CoverWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }
}

/// Runs on the main run loop, where its source was added.
private func cleanScreenTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    MainActor.assumeIsolated {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput: CleanScreen.shared.reenableTap()
        case .keyDown: CleanScreen.shared.key(code, down: true, isRepeat: isRepeat)
        case .keyUp: CleanScreen.shared.key(code, down: false, isRepeat: false)
        default: break
        }
    }
    return nil
}

/// Shown for a few seconds, then the screen is plain.
private struct CleanScreenHint: View {
    let white: Bool
    @State private var visible = true

    var body: some View {
        Text("Hold Esc to exit")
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
