import BosunHelperKit
import SwiftUI

/// Driver mode in the Keyboard tab: the switch, and the one thing to do next
/// when it cannot run yet.
struct DriverSettings: View {
    @ObservedObject var module: KeyboardModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Remap through a virtual keyboard", isOn: $module.useDriver)
                .toggleStyle(.switch)
            Text("Like Karabiner-Elements: a helper takes over your keyboards and types through a virtual keyboard, so every rule also works in password fields and secure input.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if module.useDriver { step }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var step: some View {
        let status = module.driverStatus
        if !DriverSettings.driverInstalled {
            action("exclamationmark.triangle.fill", .orange,
                   "The virtual keyboard driver is not installed. Install the Karabiner-DriverKit-VirtualHIDDevice package (\(HelperConstants.vhidMinimumVersion)), then approve its system extension.",
                   "Download Driver…") { module.installVirtualKeyboardDriver() }
        } else if let version = DriverSettings.installedVersion, version.compare(HelperConstants.vhidMinimumVersion, options: .numeric) == .orderedAscending {
            action("exclamationmark.triangle.fill", .orange,
                   "The installed virtual keyboard driver is \(version); Bosun needs \(HelperConstants.vhidMinimumVersion) or later.",
                   "Download Driver…") { module.installVirtualKeyboardDriver() }
        } else if module.driverInstall == .notRegistered || module.driverInstall == .notFound {
            action("arrow.down.circle", .secondary,
                   "Bosun needs to install its keyboard helper. macOS asks you to approve it once in Login Items.",
                   "Install Helper") { module.installDriverHelper() }
        } else if module.driverInstall == .requiresApproval {
            action("hand.raised.fill", .orange,
                   "Turn on “Bosun” under Allow in the Background in Login Items & Extensions.",
                   "Open Login Items") { DriverMode.openLoginItems() }
        } else if status == nil {
            StatusLine(symbol: "hourglass", tint: .secondary, text: "Connecting to the keyboard helper…")
        } else if let status, !status.inputAccess {
            action("hand.raised.fill", .orange,
                   "Allow BosunHelper in Input Monitoring. If it is not listed, add it with + from Bosun.app/Contents/MacOS/BosunHelper.",
                   "Open Input Monitoring") { DriverSettings.openInputMonitoring() }
        } else if let status, !status.ready {
            StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: notReadyText(status))
        } else if module.driverSuspended {
            action("pause.circle.fill", .orange,
                   "Keyboards were released with ⌃⌥⌘ Esc. Rules run through the event tap until you resume.",
                   "Resume") { module.useDriver = false; module.useDriver = true }
        } else if let status, status.grabbing {
            let names = status.grabbed.map(\.name)
            StatusLine(symbol: "checkmark.circle.fill", tint: .green,
                       text: names.isEmpty ? "Waiting for keys to be released before taking over keyboards…"
                           : "Handling \(names.joined(separator: ", ")). Emergency release: left ⌃⌥⌘ + Esc.")
        } else {
            StatusLine(symbol: "hourglass", tint: .secondary, text: "Taking over keyboards…")
        }
        if let error = module.driverError {
            StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: error)
        }
    }

    private func notReadyText(_ status: HelperStatus) -> String {
        if status.driverVersionMismatched { return "The virtual keyboard driver needs an update or a restart of your Mac." }
        if !status.serviceConnected { return status.error ?? "Cannot reach the virtual keyboard service." }
        if !status.driverActivated { return "The virtual keyboard system extension is not active. Approve it in Login Items & Extensions → Driver Extensions." }
        if !status.driverConnected { return "The virtual keyboard driver is not running yet." }
        return "The virtual keyboard is starting…"
    }

    private func action(_ symbol: String, _ tint: Color, _ text: String, _ button: String, _ perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            StatusLine(symbol: symbol, tint: tint, text: text)
            Spacer(minLength: 4)
            Button(button, action: perform).controlSize(.small)
        }
    }

    static var installedVersion: String? {
        let plist = URL(fileURLWithPath: HelperConstants.vhidDaemon + "/Contents/Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
    }

    static var driverInstalled: Bool { installedVersion != nil }

    static func openInputMonitoring() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
}
