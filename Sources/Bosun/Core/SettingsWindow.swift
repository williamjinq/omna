import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, system, tint, displays, sound, keyboard, tools, cleanup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .system: "System"
        case .tint: "Color Temperature"
        case .displays: "Displays"
        case .sound: "Sound"
        case .keyboard: "Keyboard"
        case .tools: "Tools"
        case .cleanup: "Cleanup"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .system: "cpu"
        case .tint: "sun.max"
        case .displays: "display"
        case .sound: "speaker.wave.2"
        case .keyboard: "keyboard"
        case .tools: "wrench.and.screwdriver"
        case .cleanup: "trash"
        }
    }
    var tint: Color {
        switch self {
        case .general: .gray
        case .system: .blue
        case .tint: .orange
        case .displays: .cyan
        case .sound: .pink
        case .keyboard: .indigo
        case .tools: .green
        case .cleanup: .teal
        }
    }

    /// The page of a module.
    init?(moduleID: String) {
        self.init(rawValue: moduleID == "monitor" ? "system" : moduleID == "audio" ? "sound" : moduleID)
    }
}

/// The one settings window. Everything that does not fit the compact menu bar
/// panel lives here, one tab per module.
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    private static let selection = SettingsSelection()

    static func show(_ tab: SettingsTab? = nil) {
        if let tab { selection.tab = tab }
        if window == nil {
            let window = make(size: NSSize(width: 800, height: 620), selection: selection)
            window.center()
            // A new name: the page widths changed, so the old saved frame no longer fits.
            window.setFrameAutosaveName("OmnaSettings")
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Also used by `--snapshot`, so that checks see the real window.
    static func make(size: NSSize, selection: SettingsSelection) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Omna Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 720, height: 460)
        window.contentView = NSHostingView(rootView: SettingsView(state: AppState.shared, selection: selection))
        return window
    }
}

@MainActor
final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab = .general
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var selection: SettingsSelection

    private static let sections: [[SettingsTab]] = [
        [.general], [.system, .tint, .displays, .sound, .keyboard, .tools], [.cleanup],
    ]

    var body: some View {
        // Not NavigationSplitView: it restores an old sidebar width that cuts titles off.
        HStack(spacing: 0) {
            List(selection: Binding(get: { selection.tab }, set: { selection.tab = $0 ?? .general })) {
                ForEach(Self.sections, id: \.self) { tabs in
                    Section {
                        ForEach(tabs) { tab in
                            HStack(spacing: 8) {
                                IconTile(symbol: tab.symbol, tint: tab.tint, size: 20)
                                Text(tab.title).font(.system(size: 13)).lineLimit(1).fixedSize()
                            }
                            .padding(.vertical, 1)
                            .tag(tab)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .background(SidebarMaterial().ignoresSafeArea())
            .frame(width: 200)
            Rectangle().fill(Surface.line).frame(width: 0.5).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if selection.tab != .general { pageHeader }
                    switch selection.tab {
                    case .general: GeneralSettings(state: state)
                    case .system: MonitorSettings(module: state.monitor)
                    case .tint: TintSettings(module: state.tint)
                    case .displays: DisplaysSettings(module: state.displays)
                    case .sound: AudioSettings(module: state.audio)
                    case .keyboard: KeyboardSettings(module: state.keyboard)
                    case .tools: ToolsSettings(module: state.tools)
                    case .cleanup: CleanupSettings(model: .shared)
                    }
                }
                .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 28)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                // Compact controls throughout: the default-size switches and
                // buttons look heavy in a dense settings page.
                .controlSize(.small)
            }
            // A new page starts at its top.
            .id(selection.tab)
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 12) {
            IconTile(symbol: selection.tab.symbol, tint: selection.tab.tint, size: 34)
            Text(selection.tab.title).font(.system(size: 20, weight: .semibold))
            Spacer()
            if let module = module(for: selection.tab) {
                Toggle("Enable \(module.title)", isOn: Binding(
                    get: { state.isEnabled(module) }, set: { state.setEnabled(module, $0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
    }

    private func module(for tab: SettingsTab) -> (any BosunModule)? {
        switch tab {
        case .general, .cleanup: nil
        case .system: state.monitor
        case .tint: state.tint
        case .displays: state.displays
        case .sound: state.audio
        case .keyboard: state.keyboard
        case .tools: state.tools
        }
    }
}

private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Shared Accessibility-permission helper (event taps need it).
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt the first time; afterwards it only opens nothing, so pair with `openSettings()`.
    static func prompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
