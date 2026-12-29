import AppKit
import Carbon
import SwiftUI

/// Swallows every key, including brightness, volume and media keys, until
/// stopped. Needs Accessibility.
@MainActor
final class KeyBlock {
    private static let escape: Int64 = 53

    /// Called when Esc is let go. Not on key-down: the rest of the press would
    /// then reach whatever app is in front.
    var onEscape: () -> Void = {}
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// False when macOS refuses the tap, i.e. Accessibility is not granted.
    func start() -> Bool {
        guard tap == nil else { return true }
        // 14 = system-defined events: brightness, volume and media keys.
        let mask = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue, 14]
            .reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1) }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: keyBlockTap,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        tap = port
        self.source = source
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    func handle(_ type: CGEventType, keycode: Int64) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyUp where keycode == Self.escape: onEscape()
        default: break
        }
    }
}

/// Runs on the main run loop, where its source was added.
private func keyBlockTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let block = Unmanaged<KeyBlock>.fromOpaque(refcon).takeUnretainedValue()
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    MainActor.assumeIsolated { block.handle(type, keycode: code) }
    return nil
}

/// Turns the keyboard off so it can be wiped, with the screen still visible.
/// No key ends it, only the mouse does, or five minutes passing.
@MainActor
final class KeyboardLock: ObservableObject {
    static let limit: TimeInterval = 300

    @Published private(set) var isOn = false
    private let block = KeyBlock()
    private var panel: NSPanel?
    private var timer: Timer?

    func start() {
        guard !isOn else { return }
        guard block.start() else {
            Log.info("keyboard lock refused: no Accessibility", "tools")
            Accessibility.prompt()
            Accessibility.openSettings()
            return
        }
        isOn = true
        let timer = Timer(timeInterval: Self.limit, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        showPanel()
        Log.info("keyboard lock on", "tools")
    }

    func stop() {
        guard isOn else { return }
        block.stop()
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        isOn = false
        Log.info("keyboard lock off", "tools")
    }

    private func showPanel() {
        // Keys typed under secure input (a password field) bypass every tap.
        let view = NSHostingView(rootView: KeyboardLockView(secureInput: IsSecureEventInputEnabled()) { [weak self] in self?.stop() })
        let size = view.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        let mouse = NSEvent.mouseLocation
        if let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct KeyboardLockView: View {
    let secureInput: Bool
    let unlock: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "keyboard").font(.system(size: 30)).foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text("Keyboard Locked").font(.headline)
                Text("Unlocks by itself after 5 minutes").font(.callout).foregroundStyle(.secondary)
                if secureInput {
                    Text("A password field is active, so some keys may still work")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            Button("Unlock", action: unlock).controlSize(.large)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .fixedSize()
    }
}
