import AppKit

/// Hides desktop icons and widgets behind a copy of the wallpaper: a window on
/// every display, above the desktop and below everything else. The switches in
/// System Settings would be the obvious way, but on macOS 27 a running
/// WindowManager ignores them when another program writes them. This changes no
/// setting, so nothing is left behind if Bosun goes away.
@MainActor
final class DesktopHide: ObservableObject {
    @Published private(set) var isHidden = false

    /// Above icons and widgets, far below normal windows.
    nonisolated static let level = Int(CGWindowLevelForKey(.desktopIconWindow)) + 10

    private var windows: [NSWindow] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func setHidden(_ hide: Bool) {
        guard hide != isHidden else { return }
        isHidden = hide
        if hide {
            cover()
            // Displays come and go, and each Space can have its own wallpaper.
            observe(.default, NSApplication.didChangeScreenParametersNotification)
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)
        } else {
            observers.forEach { $0.0.removeObserver($0.1) }
            observers = []
            windows.forEach { $0.orderOut(nil) }
            windows = []
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cover() }
        }))
    }

    private func cover() {
        guard isHidden else { return }
        let old = windows
        windows = NSScreen.screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Self.level)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.hasShadow = false
            window.backgroundColor = .black
            window.contentView = WallpaperView(screen: screen)
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            return window
        }
        old.forEach { $0.orderOut(nil) }
    }
}

/// The display's wallpaper, placed the way System Settings places it.
private final class WallpaperView: NSView {
    private let image: NSImage?
    private let fill: NSColor
    private let scaling: NSImageScaling
    private let clips: Bool

    init(screen: NSScreen) {
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        image = NSWorkspace.shared.desktopImageURL(for: screen).flatMap { NSImage(contentsOf: $0) }
        fill = options[.fillColor] as? NSColor ?? .black
        scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
        guard let image else { return }
        image.draw(in: DesktopLayout.rect(image: image.size, in: bounds, scaling: scaling, clips: clips))
    }
}

enum DesktopLayout {
    static func rect(image: CGSize, in bounds: CGRect, scaling: NSImageScaling, clips: Bool) -> CGRect {
        guard image.width > 0, image.height > 0 else { return bounds }
        let x = bounds.width / image.width, y = bounds.height / image.height
        let scale: CGFloat
        switch scaling {
        case .scaleAxesIndependently: return bounds
        case .scaleNone: scale = 1
        default: scale = clips ? max(x, y) : min(x, y)
        }
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}
