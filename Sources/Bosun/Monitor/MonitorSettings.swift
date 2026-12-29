import SwiftUI
import AppKit

/// The System tab of the settings window.
struct MonitorSettings: View {
    @ObservedObject var module: MonitorModule

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            MenuBarSettings(module: module)
            PanelSettings(module: module)
            ReadingSettings(module: module)
            AlertSettings(module: module, notifier: module.notifier)
            SensorBrowser(module: module)
        }
        // The tab previews live readings, so it counts as "visible" for polling while
        // its window is on screen. Tracked here because the shell has no hook for it.
        .background(VisibilityProbe { module.settingsVisibilityChanged($0) })
    }
}

// MARK: - Menu bar

private struct MenuBarSettings: View {
    @ObservedObject var module: MonitorModule

    var body: some View {
        let prefs = module.prefs
        let pieces = StatusComposer.pieces(prefs: prefs, snapshot: module.snapshot)
        SettingsCard("Menu bar") {
            HStack(spacing: 10) {
                StatusPreview(pieces: pieces, dark: false)
                StatusPreview(pieces: pieces, dark: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            SwitchRow("Omna icon", detail: !prefs.showIcon && prefs.widgets.isEmpty ? "Stays visible until something else is on" : nil,
                      isOn: $module.prefs.showIcon)
            SwitchRow("Captions above the numbers", isOn: $module.prefs.widgetLabels)
            ForEach(prefs.widgetOrder) { widget in
                ReorderRow(
                    isOn: Binding(get: { prefs.widgets.contains(widget) }, set: { setWidget(widget, $0) }),
                    title: widget.title, detail: widget.detail,
                    canMoveUp: widget != prefs.widgetOrder.first, canMoveDown: widget != prefs.widgetOrder.last,
                    move: { moveWidget(widget, $0) }) { EmptyView() }
            }
        }
    }

    private func setWidget(_ widget: StatusWidget, _ on: Bool) {
        var enabled = Set(module.prefs.widgets)
        if on { enabled.insert(widget) } else { enabled.remove(widget) }
        module.prefs.widgets = module.prefs.widgetOrder.filter(enabled.contains)
    }

    private func moveWidget(_ widget: StatusWidget, _ offset: Int) {
        var prefs = module.prefs
        prefs.widgetOrder = MonitorPrefs.moved(widget, by: offset, in: prefs.widgetOrder)
        prefs.widgets = prefs.widgetOrder.filter(Set(prefs.widgets).contains)
        module.prefs = prefs
    }
}

private struct StatusPreview: View {
    let pieces: [StatusPiece]
    let dark: Bool

    var body: some View {
        Image(nsImage: StatusRenderer.image(pieces))
            .renderingMode(.template)
            .foregroundStyle(dark ? Color.white : Color.black)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(dark ? Color(white: 0.14) : Color(white: 0.93), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .accessibilityLabel("Menu bar preview, \(dark ? "dark" : "light")")
    }
}

// MARK: - Panel

private struct PanelSettings: View {
    @ObservedObject var module: MonitorModule

    var body: some View {
        let prefs = module.prefs
        SettingsCard("Panel") {
            ForEach(prefs.blockOrder) { block in
                ReorderRow(
                    isOn: Binding(get: { !prefs.hiddenBlocks.contains(block) },
                                  set: { if $0 { module.prefs.hiddenBlocks.remove(block) } else { module.prefs.hiddenBlocks.insert(block) } }),
                    title: block.title, detail: block.detailSummary,
                    canMoveUp: block != prefs.blockOrder.first, canMoveDown: block != prefs.blockOrder.last,
                    move: { module.prefs.blockOrder = MonitorPrefs.moved(block, by: $0, in: module.prefs.blockOrder) }) {
                    Picker("\(block.title) density", selection: Binding(
                        get: { prefs.detailedBlocks.contains(block) },
                        set: { if $0 { module.prefs.detailedBlocks.insert(block) } else { module.prefs.detailedBlocks.remove(block) } })) {
                        Text("Compact").tag(false)
                        Text("Detailed").tag(true)
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                    .disabled(prefs.hiddenBlocks.contains(block))
                }
            }
            SettingRow("Processes in the detailed list") {
                Picker("Processes in the detailed list", selection: $module.prefs.processCount) {
                    ForEach(MonitorPrefs.processCounts, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }
        }
    }
}

// MARK: - Readings

private struct ReadingSettings: View {
    @ObservedObject var module: MonitorModule

    var body: some View {
        SettingsCard("Readings") {
            SettingRow("Refresh every") {
                Picker("Refresh every", selection: $module.prefs.interval) {
                    ForEach(MonitorPrefs.intervals, id: \.self) { Text("\(Int($0)) s").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            SettingRow("Temperature") {
                Picker("Temperature", selection: $module.prefs.fahrenheit) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            SettingRow("Network speed") {
                Picker("Network speed", selection: $module.prefs.networkInterface) {
                    Text("All physical interfaces").tag("")
                    ForEach(interfaceChoices, id: \.name) { Text($0.title).tag($0.name) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private var interfaceChoices: [InterfaceReading] {
        var choices = module.snapshot.network.interfaces
        let selected = module.prefs.networkInterface
        if !selected.isEmpty, !choices.contains(where: { $0.name == selected }) {
            choices.append(InterfaceReading(name: selected))
        }
        return choices
    }
}

// MARK: - Alerts

private struct AlertSettings: View {
    @ObservedObject var module: MonitorModule
    @ObservedObject var notifier: MonitorNotifier

    var body: some View {
        SettingsCard("Alerts") {
            Button("Send Test") {
                if notifier.status == .notDetermined { notifier.requestAuthorization() }
                notifier.post(AlertEvent(kind: .cpuTemperature, title: "Omna test notification",
                                         body: "Alerts from the System module will look like this."))
            }
            .disabled(notifier.status == .unavailable || notifier.status == .denied)
        } content: {
            statusLine
            ForEach(AlertKind.allCases) { kind in
                SettingRow(kind.title) {
                    threshold(kind).disabled(!module.prefs.alertsEnabled.contains(kind))
                    MiniSwitch(kind.title, isOn: Binding(
                        get: { module.prefs.alertsEnabled.contains(kind) },
                        set: { if $0 { module.prefs.alertsEnabled.insert(kind) } else { module.prefs.alertsEnabled.remove(kind) } }))
                }
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch notifier.status {
        case .denied:
            NoticeRow("bell.slash.fill", .orange, "Notifications are turned off for Omna") {
                Button("Open Settings") { notifier.openSystemSettings() }
            }
        case .unavailable:
            NoticeRow("bell.slash.fill", .secondary, "Notifications need Omna to run as an app")
        case .notDetermined:
            if !module.prefs.alertsEnabled.isEmpty {
                NoticeRow("bell.badge.fill", .orange, "Omna may not send notifications yet") {
                    Button("Allow…") { notifier.requestAuthorization() }
                }
            }
        case .authorized, .unknown:
            EmptyView()
        }
    }

    @ViewBuilder private func threshold(_ kind: AlertKind) -> some View {
        let value = module.prefs.threshold(kind)
        let binding = Binding<Double>(get: { module.prefs.threshold(kind) }, set: { module.prefs.alertThresholds[kind] = $0 })
        if kind == .memoryPressure {
            Picker("Level", selection: binding) {
                Text("Warning").tag(2.0)
                Text("Critical").tag(4.0)
            }
            .labelsHidden().fixedSize().controlSize(.small)
        } else {
            Stepper(value: binding, in: kind.range, step: kind.step) {
                Text(label(kind, value)).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
            }
            .controlSize(.small)
            .accessibilityLabel(kind.title)
            .accessibilityValue(label(kind, value))
        }
    }

    private func label(_ kind: AlertKind, _ value: Double) -> String {
        switch kind {
        case .cpuTemperature: Format.temperature(value, fahrenheit: module.prefs.fahrenheit)
        case .diskSpace: "\(Int(value)) GB"
        case .batteryLow, .batteryCharged, .batteryHealth: "\(Int(value))%"
        case .memoryPressure: ""
        }
    }
}

// MARK: - Sensors

private struct SensorBrowser: View {
    @ObservedObject var module: MonitorModule
    @State private var expanded = false

    var body: some View {
        let sensors = module.snapshot.sensors
        SettingsCard("Sensors") {
            SwitchRow("Include unnamed SMC sensors", isOn: $module.prefs.showAllSensors)
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(sensors.fans.enumerated()), id: \.offset) { index, fan in
                        DetailRow("Fan \(index + 1)", fan.rpm == 0 ? "Off" : "\(fan.rpm) rpm  (range \(fan.min)–\(fan.max))")
                    }
                    if let power = sensors.systemPower { DetailRow("System power", String(format: "%.1f W", power)) }
                    SensorGrid(sensors: sensors.named, fahrenheit: module.prefs.fahrenheit, columns: 3)
                }
                .font(.caption)
                .padding(.top, 6)
            } label: {
                Text(sensors.named.isEmpty ? "All sensors" : "All sensors (\(sensors.named.count) temperatures, \(sensors.fans.count) fans)")
            }
        }
    }
}

// MARK: - Building blocks

/// A row that can be moved and switched off, with an optional control of its own.
private struct ReorderRow<Trailing: View>: View {
    @Binding var isOn: Bool
    let title: String
    let detail: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(isOn ? .primary : .secondary).help(detail)
            Spacer(minLength: 8)
            trailing()
            ReorderButtons(title: title, canMoveUp: canMoveUp, canMoveDown: canMoveDown, move: move)
            MiniSwitch(title, isOn: $isOn)
        }
    }
}

/// Reports whether the hosting window is on screen (ordered in and not miniaturised).
/// SwiftUI's onDisappear does not fire when an AppKit-owned window is closed, so the
/// window's own notifications are observed instead.
private struct VisibilityProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var reported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                             NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                             NSWindow.didBecomeKeyNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                        let closing = note.name == NSWindow.willCloseNotification
                        MainActor.assumeIsolated { self?.report(closing: closing) }
                    })
                }
            }
            // The window may be ordered in just after the view is attached.
            report()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.report() }
        }

        func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            send(false)
        }

        private func report(closing: Bool = false) {
            send(!closing && (window?.isVisible ?? false) && !(window?.isMiniaturized ?? false))
        }

        private func send(_ visible: Bool) {
            guard reported != visible else { return }
            reported = visible
            // Never mutate the model from inside a view update.
            DispatchQueue.main.async { [onChange] in onChange?(visible) }
        }
    }
}
