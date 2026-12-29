import SwiftUI

struct PanelView: View {
    @ObservedObject var state: AppState
    @State private var contentHeight: CGFloat = 400
    /// Set by the off-screen snapshot, which wants the whole panel unclipped.
    var unboundedHeight = false

    private var maxListHeight: CGFloat {
        unboundedHeight ? .infinity : max(300, (NSScreen.main?.visibleFrame.height ?? 800) - 80)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 8) {
                    ModuleCard(state: state, module: state.monitor) { MonitorSection(module: state.monitor) }
                    ModuleCard(state: state, module: state.tint) { TintSection(module: state.tint) }
                    ModuleCard(state: state, module: state.displays) { DisplaysSection(module: state.displays) }
                    ModuleCard(state: state, module: state.audio) { AudioSection(module: state.audio) }
                    ModuleCard(state: state, module: state.keyboard) { KeyboardSection(module: state.keyboard) }
                    ModuleCard(state: state, module: state.tools) { ToolsSection(module: state.tools) }
                }
                .padding(10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, maxListHeight))
            Rectangle().fill(Surface.line).frame(height: 0.5)
            HStack {
                FooterButton(title: "Settings", symbol: "gearshape") { SettingsWindow.show() }
                Spacer()
                FooterButton(title: "Quit", symbol: "power") { NSApplication.shared.terminate(nil) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .frame(width: 360)
        .onAppear { state.panelVisibilityChanged(true) }
        .onDisappear { state.panelVisibilityChanged(false) }
    }
}

private struct FooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(title).font(.system(size: 12))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(hovering ? .primary : .secondary)
        .onHover { hovering = $0 }
    }
}

struct ModuleCard<Content: View>: View {
    @ObservedObject var state: AppState
    let module: any BosunModule
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    var body: some View {
        let on = state.isEnabled(module)
        let tab = SettingsTab(moduleID: module.id) ?? .general
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { SettingsWindow.show(tab) } label: {
                    HStack(spacing: 8) {
                        IconTile(symbol: tab.symbol, tint: on ? tab.tint : .gray, size: 20)
                        Text(tab.title).font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary).opacity(hovering ? 1 : 0)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("\(tab.title) settings").accessibilityLabel("\(tab.title) settings")
                MiniSwitch("\(tab.title) enabled", isOn: Binding(get: { on }, set: { state.setEnabled(module, $0) }))
            }
            if on { content() }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(radius: 12)
    }
}

/// A caption/value row used across module sections.
struct StatRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}
