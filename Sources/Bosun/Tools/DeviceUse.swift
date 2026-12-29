import AppKit
import CoreAudio
import CoreMediaIO
import UserNotifications

/// Who is using the microphone, and whether a camera is on. Read from live use,
/// not from the permission lists.
@MainActor
final class DeviceUse: ObservableObject {
    struct App: Codable, Hashable, Identifiable {
        var id: String
        var name: String
    }

    @Published private(set) var microphone: [App] = []
    @Published private(set) var cameras: [String] = []
    /// Apps seen using the microphone, for the notification switches.
    @Published private(set) var seen: [App]
    @Published private(set) var muted: Set<String>
    @Published var notify = UserDefaults.standard.bool(forKey: "tools.use.notify") {
        didSet {
            guard notify != oldValue else { return }
            UserDefaults.standard.set(notify, forKey: "tools.use.notify")
            if notify { requestNotifications() }
            schedule()
        }
    }

    private var timer: Timer?
    private var running = false
    private var panelVisible = false
    /// The first look only records what is already in use.
    private var primed = false
    private let queue = DispatchQueue(label: "bosun.deviceuse", qos: .utility)

    init() {
        let defaults = UserDefaults.standard
        seen = defaults.data(forKey: "tools.use.seen").flatMap { try? JSONDecoder().decode([App].self, from: $0) } ?? []
        muted = Set(defaults.stringArray(forKey: "tools.use.muted") ?? [])
    }

    func start() { running = true; schedule() }

    func stop() {
        running = false
        schedule()
        microphone = []
        cameras = []
    }

    func setPanelVisible(_ visible: Bool) { panelVisible = visible; schedule() }

    func setMuted(_ app: App, _ on: Bool) {
        if on { muted.insert(app.id) } else { muted.remove(app.id) }
        UserDefaults.standard.set(muted.sorted(), forKey: "tools.use.muted")
    }

    /// Only polls while someone is looking or notifications are on.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard running, notify || panelVisible else {
            primed = false
            return
        }
        poll()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        queue.async { [weak self] in
            let processes = Self.recordingProcesses()
            let cameras = Self.runningCameras()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.update(processes, cameras) }
            }
        }
    }

    private func update(_ processes: [AudioProcess], _ nowCameras: [String]) {
        guard timer != nil else { return }
        let apps = AudioProcesses.group(processes).map { App(id: $0.id, name: $0.name) }
        let events = Self.started(before: (microphone, cameras), now: (apps, nowCameras), muted: muted)
        if microphone != apps { microphone = apps }
        if cameras != nowCameras { cameras = nowCameras }
        let new = apps.filter { app in !seen.contains { $0.id == app.id } }
        if !new.isEmpty {
            seen = (seen + new).sorted { $0.name.lowercased() < $1.name.lowercased() }
            UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: "tools.use.seen")
        }
        if primed, notify { events.forEach(post) }
        primed = true
    }

    /// The notifications a change deserves.
    nonisolated static func started(before: (microphone: [App], cameras: [String]), now: (microphone: [App], cameras: [String]),
                                    muted: Set<String>) -> [String] {
        let old = Set(before.microphone.map(\.id))
        return now.microphone.filter { !old.contains($0.id) && !muted.contains($0.id) }.map { "\($0.name) is using the microphone" }
            + now.cameras.filter { !before.cameras.contains($0) }.map { "\($0) is on" }
    }

    private func post(_ text: String) {
        guard MonitorNotifier.isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "use.\(text)", content: content, trigger: nil))
    }

    private func requestNotifications() {
        guard MonitorNotifier.isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Readers (any thread)

    nonisolated static func recordingProcesses() -> [AudioProcess] {
        // The speech daemon listens for "Hey Siri" around the clock.
        AudioProcesses.list().filter {
            (CA.value($0.objectID, CA.address(kAudioProcessPropertyIsRunningInput), initial: UInt32(0)) ?? 0) != 0
                && $0.bundleID != "com.apple.CoreSpeech"
        }
    }

    nonisolated static func runningCameras() -> [String] {
        func address(_ selector: Int) -> CMIOObjectPropertyAddress {
            CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                      mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                      mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        }
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var list = address(kCMIOHardwarePropertyDevices), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &list, 0, nil, &size) == 0, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &list, 0, nil, size, &used, &devices) == 0 else { return [] }
        return devices.compactMap { device in
            var running = address(kCMIODevicePropertyDeviceIsRunningSomewhere), on: UInt32 = 0
            guard CMIOObjectGetPropertyData(device, &running, 0, nil, 4, &used, &on) == 0, on != 0 else { return nil }
            var nameAddress = address(kCMIOObjectPropertyName)
            var name: Unmanaged<CFString>?
            let nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard CMIOObjectGetPropertyData(device, &nameAddress, 0, nil, nameSize, &used, &name) == 0,
                  let name else { return "A camera" }
            return name.takeRetainedValue() as String
        }.sorted()
    }
}
