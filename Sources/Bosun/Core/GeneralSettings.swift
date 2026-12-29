import SwiftUI
import AVFoundation
import CoreLocation
import UserNotifications

struct GeneralSettings: View {
    @ObservedObject var state: AppState
    @StateObject private var permissions = PermissionCenter()

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            SettingsCard("Modules") {
                ForEach(state.modules, id: \.id) { module in
                    if let tab = SettingsTab(moduleID: module.id) {
                        ModuleRow(state: state, module: module, tab: tab)
                    }
                }
            }
            SettingsCard("Startup") {
                SwitchRow("Open Omna at login", isOn: Binding(
                    get: { state.launchAtLogin }, set: { state.setLaunchAtLogin($0) }))
            }
            MenuBarIconPicker(icon: MenuBarIcon.shared)
            SettingsCard("Permissions") {
                ForEach(permissions.items) { PermissionRow(item: $0, center: permissions) }
            }
        }
        .onAppear { permissions.startWatching() }
        .onDisappear { permissions.stopWatching() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Omna").font(.system(size: 24, weight: .semibold))
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct ModuleRow: View {
    @ObservedObject var state: AppState
    let module: any BosunModule
    let tab: SettingsTab

    var body: some View {
        HStack(spacing: 10) {
            Button { SettingsWindow.show(tab) } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: tab.symbol, tint: state.isEnabled(module) ? tab.tint : .gray)
                    Text(tab.title)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tab.title) settings")
            MiniSwitch(module.title, isOn: Binding(
                get: { state.isEnabled(module) }, set: { state.setEnabled(module, $0) }))
        }
    }
}

private struct PermissionRow: View {
    let item: PermissionItem
    let center: PermissionCenter

    var body: some View {
        SettingRow(item.title, detail: item.purpose) {
            if item.status == .granted {
                Label(item.status.label, systemImage: item.status.symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.green)
            } else {
                if item.status == .denied {
                    Text(item.status.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                }
                if item.status == .notAsked, item.canRequest {
                    Button("Allow…") { center.request(item.kind) }
                        .accessibilityLabel("Allow \(item.title)")
                } else {
                    Button("Open Settings") { center.openSettings(item.kind) }
                        .accessibilityLabel("Open \(item.title) in System Settings")
                }
            }
        }
    }
}

enum PermissionKind: String, CaseIterable {
    case accessibility, audioCapture, microphone, location, notifications
}

enum PermissionStatus: Equatable {
    case granted, denied, notAsked, unavailable

    var label: String {
        switch self {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .notAsked: "Not asked yet"
        case .unavailable: "Unknown"
        }
    }
    var symbol: String {
        switch self {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notAsked: "questionmark.circle"
        case .unavailable: "minus.circle"
        }
    }
    var color: Color {
        switch self {
        case .granted: .green
        case .denied: .orange
        case .notAsked, .unavailable: .gray
        }
    }
}

struct PermissionItem: Identifiable {
    let kind: PermissionKind
    let title: String
    let symbol: String
    let purpose: String
    var status: PermissionStatus
    var canRequest = true
    var id: String { kind.rawValue }
}

/// Reads every macOS permission Bosun can use, in one place, and keeps the
/// list fresh while the General tab is on screen (grants happen in System
/// Settings, outside the app, so there is nothing to observe).
@MainActor
final class PermissionCenter: ObservableObject {
    @Published private(set) var items: [PermissionItem] = []
    private var timer: Timer?
    private var notificationStatus: PermissionStatus = .unavailable
    private lazy var locationManager = CLLocationManager()

    init() { refresh() }

    func startWatching() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        readNotificationStatus()
        items = [
            PermissionItem(kind: .accessibility, title: "Accessibility", symbol: "accessibility",
                           purpose: "Shortcuts, layers, display keys, Clean Screen and Lock Keyboard",
                           status: Accessibility.isTrusted ? .granted : .denied),
            PermissionItem(kind: .audioCapture, title: "System Audio Recording", symbol: "waveform",
                           purpose: "Volume of individual apps. Nothing is recorded.",
                           status: Self.audioCaptureStatus()),
            PermissionItem(kind: .microphone, title: "Microphone", symbol: "mic",
                           purpose: "Input level meter",
                           status: Self.microphoneStatus(), canRequest: AudioMicAccess.canRequest),
            PermissionItem(kind: .location, title: "Location", symbol: "location",
                           purpose: "Sunrise and sunset times",
                           status: locationStatus(), canRequest: false),
            PermissionItem(kind: .notifications, title: "Notifications", symbol: "bell",
                           purpose: "System, camera and microphone alerts",
                           status: notificationStatus, canRequest: Self.isBundled),
        ]
    }

    func request(_ kind: PermissionKind) {
        switch kind {
        case .accessibility:
            Accessibility.prompt()
        case .audioCapture:
            AudioCaptureAccess.request { [weak self] _ in self?.refresh() }
        case .microphone:
            AudioMicAccess.request { [weak self] _ in self?.refresh() }
        case .location:
            SettingsWindow.show(.tint)
        case .notifications:
            guard Self.isBundled else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            }
        }
    }

    func openSettings(_ kind: PermissionKind) {
        if kind == .accessibility, !Accessibility.isTrusted {
            // Adds Bosun to the Accessibility list so there is a switch to flip.
            Accessibility.prompt()
        }
        NSWorkspace.shared.open(Self.settingsURL(kind))
    }

    static func settingsURL(_ kind: PermissionKind) -> URL {
        let privacy = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?"
        switch kind {
        case .accessibility: return URL(string: privacy + "Privacy_Accessibility")!
        case .audioCapture: return AudioCaptureAccess.settingsURL
        case .microphone: return AudioMicAccess.settingsURL
        case .location: return URL(string: privacy + "Privacy_LocationServices")!
        case .notifications:
            let id = Bundle.main.bundleIdentifier ?? ""
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!
        }
    }

    // MARK: Readers (none of these prompt)

    /// UserNotifications raises an exception in a process without a bundle (the bare test binary).
    private static var isBundled: Bool { Bundle.main.bundleIdentifier != nil }

    private static func audioCaptureStatus() -> PermissionStatus {
        switch AudioCaptureAccess.current() {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .notAsked
        case .unknown: .unavailable
        }
    }

    private static func microphoneStatus() -> PermissionStatus {
        switch AudioMicAccess.status {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notAsked
        @unknown default: .unavailable
        }
    }

    private func locationStatus() -> PermissionStatus {
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse, .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notAsked
        @unknown default: .unavailable
        }
    }

    private func readNotificationStatus() {
        guard Self.isBundled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status: PermissionStatus
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: status = .granted
            case .denied: status = .denied
            case .notDetermined: status = .notAsked
            @unknown default: status = .unavailable
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.notificationStatus != status else { return }
                    self.notificationStatus = status
                    self.refresh()
                }
            }
        }
    }
}
