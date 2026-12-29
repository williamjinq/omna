import SwiftUI

struct DisplaysSettings: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            DisplaysGroup(module: module)
            KeysGroup(module: module)
            AutomationGroup(module: module)
            ShortcutsGroup(module: module)
        }
    }
}

private extension DisplaysModule {
    /// A binding to one global setting.
    func binding<Value>(_ keyPath: WritableKeyPath<DisplaysConfig, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: keyPath] }, set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    /// A binding to one setting of one display.
    func binding<Value>(_ key: String, _ keyPath: WritableKeyPath<DisplayPrefs, Value>) -> Binding<Value> {
        Binding(get: { self.config.prefs(key)[keyPath: keyPath] },
                set: { value in self.updatePrefs(key) { $0[keyPath: keyPath] = value } })
    }
}

// MARK: - Keys

private struct KeysGroup: View {
    @ObservedObject var module: DisplaysModule

    private var externals: [DisplayState] { module.displays.filter { !$0.isBuiltIn } }

    var body: some View {
        let config = module.config
        SettingsCard("Brightness and volume keys", info: "Hold ⌥⇧ for quarter steps. Hold ⌃⌥⌘ with the brightness keys to change contrast. The built-in display and outputs macOS can control are left to macOS.") {
            if config.brightnessKeys || config.volumeKeys, module.isRunning { KeyStatusRow(module: module) }
            if config.brightnessKeys || config.volumeKeys,
               NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "MonitorControl" }) {
                NoticeRow("exclamationmark.triangle.fill", .orange, "MonitorControl handles the same keys. Quit it, or each press applies twice.")
            }
            SwitchRow("Brightness keys control external displays", isOn: module.binding(\.brightnessKeys))
            if config.brightnessKeys {
                SettingRow("Brightness keys act on") {
                    Picker("Brightness keys act on", selection: module.binding(\.brightnessTarget)) {
                        ForEach(DisplayKeyTarget.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                if config.brightnessTarget == .chosen {
                    DisplayPicker(label: "Display", displays: externals, selection: module.binding(\.brightnessChosen))
                }
                SwitchRow("F14 and F15 are brightness keys too", isOn: module.binding(\.alternateBrightnessKeys))
            }
            SwitchRow("Volume keys control display speakers", detail: config.volumeKeys ? volumeStatus : nil, isOn: module.binding(\.volumeKeys))
            if config.volumeKeys {
                SettingRow("Volume keys act on") {
                    Picker("Volume keys act on", selection: module.binding(\.volumeTarget)) {
                        ForEach(DisplayVolumeTarget.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                if config.volumeTarget == .chosen {
                    DisplayPicker(label: "Display", displays: externals.filter { $0.volume != nil }, selection: module.binding(\.volumeChosen))
                }
                SwitchRow("Even when macOS can control the output", isOn: module.binding(\.volumeAlways))
            }
            SettingRow("Step size") {
                Picker("Step size", selection: module.binding(\.stepPercent)) {
                    Text("16 steps, like macOS").tag(6.25)
                    Text("10%").tag(10.0)
                    Text("5%").tag(5.0)
                    Text("2%").tag(2.0)
                    Text("1%").tag(1.0)
                }
                .labelsHidden().fixedSize()
            }
            SettingRow("On-screen display") {
                Picker("On-screen display", selection: module.binding(\.osd)) {
                    ForEach(DisplayOSDStyle.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SwitchRow("Change brightness gradually", isOn: module.binding(\.smooth))
        }
    }

    private var volumeStatus: String {
        guard let output = module.soundOutput else { return "No sound output found" }
        let targets = module.volumeKeyTargets
        if targets.isEmpty { return "\(output.name) is left to macOS" }
        return "Now controlling \(targets.joined(separator: ", "))"
    }
}

private struct KeyStatusRow: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        switch module.keyStatus {
        case .active:
            NoticeRow("checkmark.circle.fill", .green, "Listening for keys")
        case .nothingToControl:
            NoticeRow("pause.circle.fill", .secondary, "No connected display has a control these keys could drive")
        case .needsAccessibility:
            NoticeRow("exclamationmark.triangle.fill", .orange, "Omna needs Accessibility access to see these keys") {
                Button("Allow…") { Accessibility.prompt(); Accessibility.openSettings() }
                Button("Check Again") { module.updateKeyHandling() }
            }
        case .off:
            EmptyView()
        }
    }
}

private struct DisplayPicker: View {
    let label: String
    let displays: [DisplayState]
    @Binding var selection: String?

    var body: some View {
        SettingRow(label) {
            Picker(label, selection: $selection) {
                Text("Choose…").tag(String?.none)
                ForEach(displays) { Text($0.name).tag(String?.some($0.key)) }
                if let selection, !displays.contains(where: { $0.key == selection }) {
                    Text("Not connected").tag(String?.some(selection))
                }
            }
            .labelsHidden().fixedSize()
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutsGroup: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        SettingsCard("Shortcuts") {
            ForEach(DisplayKeyAction.allCases, id: \.self) { action in
                SettingRow(action.label) {
                    if module.shortcutFailures.contains(action) {
                        Text("In use by another app").font(.system(size: 11)).foregroundStyle(.orange)
                    }
                    ShortcutRecorder(name: action.label, shortcut: Binding(
                        get: { module.config.shortcuts[action.rawValue] },
                        set: { value in module.update { $0.shortcuts[action.rawValue] = value } }))
                }
            }
        }
    }
}

/// Click, press a key combination, done. Esc cancels, Delete clears.
private struct ShortcutRecorder: View {
    let name: String
    @Binding var shortcut: DisplayShortcut?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.tertiary)
                .opacity(shortcut == nil || recording ? 0 : 1)
                .disabled(shortcut == nil || recording)
                .help("Remove shortcut")
                .accessibilityLabel("Remove \(name) shortcut")
            Button { recording ? stopRecording() : startRecording() } label: {
                Text(recording ? "Press keys…" : shortcut?.label ?? "Record").frame(minWidth: 84)
            }
            .accessibilityLabel("\(name) shortcut")
            .accessibilityValue(recording ? "Recording" : shortcut?.label ?? "None")
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = Int(event.keyCode)
            var modifiers: DisplayKeyModifiers = []
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            if keyCode == 53, modifiers.isEmpty {                   // Esc
                stopRecording()
            } else if keyCode == 51 || keyCode == 117, modifiers.isEmpty {   // Delete
                shortcut = nil
                stopRecording()
            } else if ShortcutRecorder.acceptable(keyCode: keyCode, modifiers: modifiers) {
                shortcut = DisplayShortcut(keyCode: keyCode, modifiers: modifiers,
                                    keyLabel: DisplayKeyNames.label(keyCode: keyCode, characters: event.charactersIgnoringModifiers))
                stopRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }

    /// Function keys may stand alone; everything else needs ⌘, ⌃ or ⌥ so that
    /// a shortcut cannot swallow ordinary typing.
    static func acceptable(keyCode: Int, modifiers: DisplayKeyModifiers) -> Bool {
        let functionKeys: Set<Int> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        if functionKeys.contains(keyCode) { return true }
        return !modifiers.isDisjoint(with: [.command, .control, .option])
    }
}

// MARK: - Sync and restore

private struct AutomationGroup: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        SettingsCard("Automation") {
            SwitchRow("External displays follow the built-in display",
                      detail: module.config.syncEnabled && !module.displays.contains(where: { $0.isBuiltIn && $0.control == .native })
                          ? "No built-in display is active right now" : nil,
                      isOn: module.binding(\.syncEnabled))
            SwitchRow("Restore brightness and contrast", detail: "On launch, wake and reconnect", isOn: module.binding(\.restore))
            SwitchRow("Reconnect disconnected displays when Omna quits", isOn: module.binding(\.reconnectOnQuit))
        }
    }
}

// MARK: - Per display

private struct DisplaysGroup: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        ForEach(module.displays) { display in
            DisplayCard(module: module, display: display, prefs: module.config.prefs(display.key))
        }
        if !module.disconnected.isEmpty {
            SettingsCard("Disconnected") {
                ForEach(module.disconnected) { display in
                    SettingRow(display.name) {
                        Button("Reconnect") { module.reconnect(display.id) }.accessibilityLabel("Reconnect \(display.name)")
                    }
                }
            }
        }
    }
}

private struct DisplayCard: View {
    @ObservedObject var module: DisplaysModule
    let display: DisplayState
    let prefs: DisplayPrefs

    private var key: String { display.key }

    var body: some View {
        SettingsCard(display.name) {
            Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
        } content: {
            SwitchRow("Control this display", isOn: module.binding(key, \.enabled))
            if prefs.enabled {
                SettingRow("Name") {
                    TextField("Name", text: module.binding(key, \.friendlyName), prompt: Text(display.systemName))
                        .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 200)
                        .accessibilityLabel("\(display.systemName) name")
                }
                if display.control == .ddc {
                    SettingRow("Show in the menu bar panel") {
                        HStack(spacing: 12) {
                            Toggle("Brightness", isOn: module.binding(key, \.showBrightness))
                            if display.contrast != nil { Toggle("Contrast", isOn: module.binding(key, \.showContrast)) }
                            if display.volume != nil { Toggle("Volume", isOn: module.binding(key, \.showVolume)) }
                            if display.input != nil { Toggle("Input", isOn: module.binding(key, \.showInput)) }
                        }
                        .toggleStyle(.checkbox)
                    }
                    ForEach(DisplayControl.allCases, id: \.self) { control in
                        if let deviceMax = display.deviceMax[control] {
                            ClampRow(module: module, display: display, control: control, deviceMax: Int(deviceMax))
                        }
                    }
                    if let input = display.input {
                        SettingRow("Input source", detail: "Switch back with the display's own buttons") {
                            InputMenu(module: module, display: display, input: input).fixedSize()
                        }
                    }
                    if display.volume != nil {
                        SettingRow("Mute", detail: muteDescription) {
                            if prefs.muteSupport != .unknown {
                                Button("Test Again") { module.resetMuteSupport(key) }
                            }
                        }
                    }
                }
                if !display.isBuiltIn, display.control != .native {
                    SwitchRow(display.answersDDC ? "Dim below the display's minimum" : "Dim in software",
                              isOn: module.binding(key, \.softwareDimming))
                    if module.config.syncEnabled, display.control != .none {
                        SwitchRow("Follow the built-in display", isOn: module.binding(key, \.followBuiltIn))
                        if prefs.followBuiltIn {
                            SettingRow("Offset") {
                                Slider(value: module.binding(key, \.syncOffset), in: -0.5...0.5, step: 0.05)
                                    .frame(width: 200)
                                    .accessibilityLabel("\(display.name) brightness offset")
                                Text(String(format: "%+d%%", Int((prefs.syncOffset * 100).rounded())))
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            if DisplayEnabler.isAvailable {
                SettingRow("Disconnect without unplugging",
                           detail: module.canDisconnect(display.id) ? nil : "This is the only active display") {
                    Button("Disconnect") { module.disconnect(display.id) }
                        .disabled(!module.canDisconnect(display.id))
                        .accessibilityLabel("Disconnect \(display.name)")
                }
            }
        }
    }

    private var status: String {
        if !prefs.enabled { return "Not controlled" }
        switch display.control {
        case .native: return display.isBuiltIn ? "Built-in display" : "Controlled through macOS"
        case .ddc: return "DDC control"
        case .software: return "No DDC control, software dimming"
        case .none: return "No DDC control"
        }
    }

    private var muteDescription: String {
        switch prefs.muteSupport {
        case .unknown: "Tested the first time you mute"
        case .hardware: "Uses the display's own mute"
        case .fallback: "Sets the volume to zero"
        }
    }
}

private struct ClampRow: View {
    @ObservedObject var module: DisplaysModule
    let display: DisplayState
    let control: DisplayControl
    let deviceMax: Int

    var body: some View {
        let prefs = module.config.prefs(display.key)
        SettingRow("\(control.label) range") {
            HStack(spacing: 6) {
                field("minimum", value: prefs.clampMin[control.rawValue] ?? 0) { value in
                    module.updatePrefs(display.key) { $0.clampMin[control.rawValue] = value == 0 ? nil : value }
                }
                Text("to")
                field("maximum", value: prefs.clampMax[control.rawValue] ?? deviceMax) { value in
                    module.updatePrefs(display.key) { $0.clampMax[control.rawValue] = value >= deviceMax ? nil : value }
                }
                Text("of 0–\(deviceMax)").foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ name: String, value: Int, set: @escaping (Int) -> Void) -> some View {
        TextField(name, value: Binding(get: { value }, set: { set(Swift.min(Swift.max($0, 0), deviceMax)) }), format: .number)
            .textFieldStyle(.roundedBorder)
            .frame(width: 56)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel("\(display.name) \(control.label.lowercased()) \(name)")
    }
}
