import SwiftUI

struct ToolsSection: View {
    let module: ToolsModule

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                AwakeTile(awake: module.awake)
                DesktopTile(desktop: module.desktop)
                HardwareTiles(hardware: module.hardware)
                ToolTile("Clean Screen", symbol: "drop.fill", status: "Esc to exit") { CleanScreen.shared.begin() }
                KeyboardLockTile(lock: module.keyboardLock)
                ToolTile("Clean Up Disk", symbol: "trash.fill", status: "Caches") { SettingsWindow.show(.cleanup) }
            }
            HardwareProblem(hardware: module.hardware)
            UseRows(use: module.use)
        }
        .font(.system(size: 12))
    }
}

/// A Control Center style button: a round symbol that fills with color while
/// the tool is on, its name, and its state.
private struct ToolTile<Accessory: View>: View {
    let title: String
    let symbol: String
    let status: String?
    var warning = false
    /// nil for a one-time action.
    var isOn: Bool?
    let action: () -> Void
    @ViewBuilder var accessory: () -> Accessory
    @State private var hovering = false

    init(_ title: String, symbol: String, status: String?, warning: Bool = false, isOn: Bool? = nil,
         action: @escaping () -> Void, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.symbol = symbol
        self.status = status
        self.warning = warning
        self.isOn = isOn
        self.action = action
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                ToolTileLabel(title: title, symbol: symbol, status: status, warning: warning, isOn: isOn == true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOn.map { $0 ? "On" : "Off" } ?? "")
            accessory()
        }
        .toolTile(hovering: hovering)
        .onHover { hovering = $0 }
    }
}

extension ToolTile where Accessory == EmptyView {
    init(_ title: String, symbol: String, status: String?, warning: Bool = false, isOn: Bool? = nil, action: @escaping () -> Void) {
        self.init(title, symbol: symbol, status: status, warning: warning, isOn: isOn, action: action) { EmptyView() }
    }
}

private struct ToolTileLabel: View {
    let title: String
    let symbol: String
    let status: String?
    var warning = false
    let isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn ? Color.white : Color.primary.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(isOn ? AnyShapeStyle(SettingsTab.tools.tint.gradient) : AnyShapeStyle(Color.primary.opacity(0.09)), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let status {
                    Text(status).font(.system(size: 10)).foregroundStyle(warning ? Color.orange : Color.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private extension View {
    func toolTile(hovering: Bool) -> some View {
        padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(Color.primary.opacity(hovering ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct AwakeTile: View {
    @ObservedObject var awake: KeepAwake

    var body: some View {
        ToolTile("Keep Awake", symbol: "cup.and.saucer.fill", status: status, warning: awake.pausedForHeat, isOn: awake.isOn) {
            awake.isOn ? awake.stop() : awake.start(minutes: 0)
        } accessory: {
            Menu {
                ForEach(KeepAwake.durations, id: \.self) { minutes in
                    Button(Self.label(minutes)) { awake.start(minutes: minutes) }
                }
            } label: { Image(systemName: "timer") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Keep awake for…").accessibilityLabel("Keep awake for")
        }
    }

    private var status: String {
        if awake.pausedForHeat { return "Paused, too hot" }
        if let until = awake.until { return "Until \(until.formatted(date: .omitted, time: .shortened))" }
        return awake.isOn ? "On" : "Off"
    }

    static func label(_ minutes: Int) -> String {
        minutes == 0 ? "Until turned off" : minutes < 60 ? "\(minutes) minutes" : minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
    }
}

private struct DesktopTile: View {
    @ObservedObject var desktop: DesktopHide

    var body: some View {
        ToolTile("Hide Desktop", symbol: "menubar.dock.rectangle", status: desktop.isHidden ? "On" : "Off", isOn: desktop.isHidden) {
            desktop.setHidden(!desktop.isHidden)
        }
        .help("Hides desktop icons and widgets")
    }
}

private struct KeyboardLockTile: View {
    @ObservedObject var lock: KeyboardLock

    var body: some View {
        ToolTile("Lock Keyboard", symbol: "keyboard.fill", status: lock.isOn ? "On" : "Off", isOn: lock.isOn) {
            lock.isOn ? lock.stop() : lock.start()
        }
        .help("Ignores every key so the keyboard can be wiped")
    }
}

private struct HardwareTiles: View {
    @ObservedObject var hardware: Hardware
    @State private var hovering = false

    private static let speeds: [(title: String, percent: Int)] = [("Medium", 40), ("High", 70), ("Full speed", 100)]

    var body: some View {
        if hardware.hasFans {
            if hardware.helperInstalled {
                Menu {
                    Picker("Fans", selection: Binding(get: { hardware.fanPercent ?? -1 }, set: { hardware.setFans($0 < 0 ? nil : $0) })) {
                        Text("Automatic").tag(-1)
                        ForEach(Self.speeds, id: \.percent) { Text($0.title).tag($0.percent) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    ToolTileLabel(title: "Fans", symbol: "fan.fill", status: fanStatus,
                                  warning: hardware.status.fanError != nil, isOn: hardware.fanPercent != nil)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .toolTile(hovering: hovering)
                .onHover { hovering = $0 }
                .accessibilityLabel("Fans").accessibilityValue(fanStatus)
            } else {
                ToolTile("Fans", symbol: "fan.fill", status: "Set up helper…") { SettingsWindow.show(.keyboard) }
            }
        }
        if hardware.helperInstalled {
            ToolTile("Low Latency", symbol: "wifi", status: wifiStatus, warning: hardware.status.wifiError != nil, isOn: hardware.lowLatencyWiFi) {
                hardware.setLowLatencyWiFi(!hardware.lowLatencyWiFi)
            }
            .help("Low latency Wi-Fi: pauses AirDrop while on")
        } else {
            ToolTile("Low Latency", symbol: "wifi", status: "Set up helper…") { SettingsWindow.show(.keyboard) }
        }
    }

    private var fanStatus: String {
        if let error = hardware.status.fanError { return error }
        if hardware.status.fansYielded { return "Automatic, too hot" }
        return Self.speeds.first { $0.percent == hardware.fanPercent }?.title ?? "Automatic"
    }

    private var wifiStatus: String {
        hardware.status.wifiError ?? (hardware.status.awdlDown ? "On, AirDrop off" : hardware.lowLatencyWiFi ? "On" : "Off")
    }
}

private struct HardwareProblem: View {
    @ObservedObject var hardware: Hardware

    var body: some View {
        if let problem = hardware.problem { NoticeRow("exclamationmark.triangle.fill", .orange, problem) }
    }
}

private struct UseRows: View {
    @ObservedObject var use: DeviceUse

    var body: some View {
        if !use.cameras.isEmpty { StatRow(label: "Camera on", value: use.cameras.joined(separator: ", ")) }
        if !use.microphone.isEmpty { StatRow(label: "Microphone in use", value: use.microphone.map(\.name).joined(separator: ", ")) }
    }
}

struct ToolsSettings: View {
    @ObservedObject var awake: KeepAwake
    @ObservedObject var use: DeviceUse
    @AppStorage("tools.clean.white") private var white = false

    init(module: ToolsModule) {
        awake = module.awake
        use = module.use
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsCard("Keep awake") {
                SwitchRow("Keep the display on too", isOn: $awake.keepDisplayOn)
            }
            SettingsCard("Clean screen") {
                SettingRow("Color") {
                    Picker("Color", selection: $white) {
                        Text("Black").tag(false)
                        Text("White").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if !Accessibility.isTrusted {
                    NoticeRow("exclamationmark.triangle.fill", .orange, "Allow Accessibility to lock the keyboard while cleaning") {
                        Button("Open Settings") { Accessibility.prompt(); Accessibility.openSettings() }
                    }
                }
            }
            SettingsCard("Camera and microphone") {
                SwitchRow("Notify when an app starts using them", isOn: $use.notify)
                if use.notify {
                    ForEach(use.seen) { app in
                        SwitchRow(app.name, isOn: Binding(get: { !use.muted.contains(app.id) }, set: { use.setMuted(app, !$0) }))
                            .padding(.leading, 16)
                    }
                }
            }
        }
    }
}
