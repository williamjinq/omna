import BosunHelperKit
import SwiftUI

/// Driver mode in the Keyboard tab: the switch, and the one thing to do next
/// when it cannot run yet.
struct DriverSettings: View {
    @ObservedObject var module: KeyboardModule

    @ViewBuilder var body: some View {
        SwitchRow("Remap through a virtual keyboard", detail: "Rules also work in password fields", isOn: $module.useDriver)
        if module.useDriver { step }
    }

    @ViewBuilder private var step: some View {
        let status = module.driverStatus
        if !DriverSettings.driverInstalled {
            action("exclamationmark.triangle.fill", .orange,
                   "The virtual keyboard driver is not installed. Install the Karabiner-DriverKit-VirtualHIDDevice package (\(HelperConstants.vhidMinimumVersion)), then approve its system extension.",
                   "Download Driver…") { module.installVirtualKeyboardDriver() }
        } else if let version = DriverSettings.installedVersion, version.compare(HelperConstants.vhidMinimumVersion, options: .numeric) == .orderedAscending {
            action("exclamationmark.triangle.fill", .orange,
                   "The installed virtual keyboard driver is \(version); Omna needs \(HelperConstants.vhidMinimumVersion) or later.",
                   "Download Driver…") { module.installVirtualKeyboardDriver() }
        } else if module.driverInstall == .notRegistered || module.driverInstall == .notFound {
            action("arrow.down.circle", .secondary,
                   "Omna needs to install its keyboard helper. macOS asks you to approve it once in Login Items.",
                   "Install Helper") { module.installDriverHelper() }
        } else if module.driverInstall == .requiresApproval {
            action("hand.raised.fill", .orange,
                   "Turn on “Omna” under Allow in the Background in Login Items & Extensions.",
                   "Open Login Items") { DriverMode.openLoginItems() }
        } else if status == nil {
            NoticeRow("hourglass", Color.secondary, "Connecting to the keyboard helper…")
        } else if let status, !status.inputAccess {
            action("hand.raised.fill", .orange,
                   "Allow BosunHelper in Input Monitoring. If it is not listed, add it with + from Bosun.app/Contents/MacOS/BosunHelper.",
                   "Open Input Monitoring") { DriverSettings.openInputMonitoring() }
        } else if let status, !status.ready {
            NoticeRow("xmark.octagon.fill", .red, notReadyText(status))
        } else if module.driverSuspended {
            action("pause.circle.fill", .orange,
                   "Keyboards were released with ⌃⌥⌘ Esc. Rules run through the event tap until you resume.",
                   "Resume") { module.useDriver = false; module.useDriver = true }
        } else if let status, status.grabbing {
            let names = status.grabbed.map(\.name)
            NoticeRow("checkmark.circle.fill", .green, names.isEmpty ? "Waiting for keys to be released before taking over keyboards…"
                           : "Handling \(names.joined(separator: ", ")). Emergency release: left ⌃⌥⌘ + Esc.")
        } else {
            NoticeRow("hourglass", Color.secondary, "Taking over keyboards…")
        }
        if let error = module.driverError {
            NoticeRow("xmark.octagon.fill", .red, error)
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
        NoticeRow(symbol, tint, text) { Button(button, action: perform) }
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
