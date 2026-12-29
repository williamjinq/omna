import SwiftUI

/// `Bosun --snapshot <file.png>` renders the panel off-screen with live data and
/// exits. Used to check the UI without clicking the menu bar item.
enum Snapshot {
    @MainActor
    static func run(path: String, settle: TimeInterval = 9) {
        // Never take the focus from whatever is in front.
        NSApp.setActivationPolicy(.prohibited)
        let state = AppState.shared
        state.panelVisibilityChanged(true)
        // `--settings <tab>` renders that settings tab instead of the panel.
        var settingsTab: SettingsTab?
        if let index = CommandLine.arguments.firstIndex(of: "--settings"), CommandLine.arguments.count > index + 1 {
            settingsTab = SettingsTab(rawValue: CommandLine.arguments[index + 1])
        }
        var size = settingsTab == nil ? NSSize(width: 360, height: 1400) : NSSize(width: 800, height: 900)
        // `--height <points>` for tabs or panels taller than the default canvas.
        if let index = CommandLine.arguments.firstIndex(of: "--height"), CommandLine.arguments.count > index + 1,
           let height = Double(CommandLine.arguments[index + 1]) {
            size.height = height
        }
        // `--settle <seconds>` for pages that take longer to fill in.
        var settle = settle
        if let index = CommandLine.arguments.firstIndex(of: "--settle"), CommandLine.arguments.count > index + 1,
           let seconds = Double(CommandLine.arguments[index + 1]) {
            settle = seconds
        }
        let window: NSWindow
        if let settingsTab {
            let selection = SettingsSelection()
            selection.tab = settingsTab
            window = SettingsWindow.make(size: size, selection: selection)
        } else {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: PanelView(state: state, unboundedHeight: true)
                .frame(height: size.height, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor)))
        }
        // `--light` / `--dark` instead of the system appearance.
        if CommandLine.arguments.contains("--light") { window.appearance = NSAppearance(named: .aqua) }
        if CommandLine.arguments.contains("--dark") { window.appearance = NSAppearance(named: .darkAqua) }
        // AppKit may pull a titled window back onto a screen; keep it invisible there.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        // The frame view, so that the title bar is part of the picture.
        guard let host = window.contentView?.superview ?? window.contentView else { exit(1) }
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: rep)
            let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
            state.stopAll()
            exit(ok ? 0 : 1)
        }
    }
}
