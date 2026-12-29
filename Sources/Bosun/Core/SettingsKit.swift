import SwiftUI

// The pieces every settings page and the menu bar panel are built from, so
// that spacing, corners and control sizes are decided in one place.

enum Surface {
    static let radius: CGFloat = 10
    static let fill = Color.primary.opacity(0.045)
    static let line = Color.primary.opacity(0.08)
}

extension View {
    /// The rounded surface behind a group of rows.
    func surface(radius: CGFloat = Surface.radius) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Surface.fill, in: shape).overlay(shape.strokeBorder(Surface.line, lineWidth: 0.5))
    }
}

/// A white symbol on a colored rounded square.
struct IconTile: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A titled card. Every view in `content` becomes a row, with a hairline between rows.
struct SettingsCard<Content: View, Trailing: View>: View {
    let title: String?
    var info: String?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, info: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.info = info
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    if let info { InfoButton(text: info) }
                    Spacer(minLength: 8)
                    trailing()
                }
                .padding(.horizontal, 2)
                .frame(minHeight: 20)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Rectangle().fill(Surface.line).frame(height: 0.5).padding(.leading, 12) }
                        row
                            .font(.system(size: 13))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    }
                }
            }
            .surface()
        }
    }
}

extension SettingsCard where Trailing == EmptyView {
    init(_ title: String? = nil, info: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, info: info, trailing: { EmptyView() }, content: content)
    }
}

/// Label on the left, control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: () -> Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                if let detail { RowDetail(detail) }
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

/// The same row with a switch.
struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, detail: detail) { MiniSwitch(title, isOn: $isOn) }
    }
}

struct MiniSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
    }
}

struct RowDetail: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Something that needs attention, with the button that deals with it.
struct NoticeRow<Actions: View>: View {
    let symbol: String
    let tint: Color
    let text: String
    @ViewBuilder var actions: () -> Actions

    init(_ symbol: String, _ tint: Color, _ text: String, @ViewBuilder actions: @escaping () -> Actions) {
        self.symbol = symbol
        self.tint = tint
        self.text = text
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
    }
}

extension NoticeRow where Actions == EmptyView {
    init(_ symbol: String, _ tint: Color, _ text: String) {
        self.init(symbol, tint, text) { EmptyView() }
    }
}

/// Longer background on a setting, out of the way until asked for.
struct InfoButton: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle").font(.system(size: 11)) }
            .buttonStyle(.plain).foregroundStyle(.tertiary)
            .accessibilityLabel("More information")
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading).padding(14)
            }
    }
}

/// Move up / move down.
struct ReorderButtons: View {
    let title: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("chevron.up", "Move \(title) up", canMoveUp) { move(-1) }
            button("chevron.down", "Move \(title) down", canMoveDown) { move(1) }
        }
    }

    private func button(_ symbol: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(enabled ? .secondary : .quaternary)
        .disabled(!enabled).help(label).accessibilityLabel(label)
    }
}
