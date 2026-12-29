import ApplicationServices
import BosunHelperKit
import SwiftUI

/// A driverless key remapper. Key → key remaps go through the HID event system
/// (`hidutil`); shortcuts, layers and tap/hold keys through an event tap, which
/// needs Accessibility permission. `KeyCompiler` turns the user's rules into
/// both halves.
@MainActor
final class KeyboardModule: ObservableObject, BosunModule {
    let id = "keyboard"
    let title = "Keyboard"
    let symbol = "keyboard"
    let enabledByDefault = false

    @Published private(set) var rules: [KeyRule]
    @Published private(set) var program: KeyProgram
    @Published private(set) var isRunning = false
    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()
    @Published private(set) var tapRunning = false
    @Published private(set) var tapLocation: KeyTap.Location?
    /// nil while the key remaps are in place, else what went wrong.
    @Published private(set) var mappingError: String?
    @Published private(set) var karabinerRunning = false
    @Published private(set) var keyboards: [KeyboardDevice] = []
    @Published private(set) var builtInKeyboards: [KeyboardDevice] = []
    @Published private(set) var externalKeyboards: [KeyboardDevice] = []
    // Driver mode: a root helper takes the keyboards over and types through the
    // Karabiner DriverKit virtual keyboard, so rules also work in secure input.
    @Published private(set) var driverInstall: DriverMode.Install = .notRegistered
    @Published private(set) var driverStatus: HelperStatus?
    /// Set when the keyboards were let go with the emergency keys; cleared by
    /// turning driver mode off and on, or by restarting the module.
    @Published private(set) var driverSuspended = false
    @Published private(set) var driverError: String?
    @Published var useDriver: Bool {
        didSet {
            guard useDriver != oldValue else { return }
            UserDefaults.standard.set(useDriver, forKey: Self.useDriverKey)
            driverSuspended = false
            if isRunning { sync() }
        }
    }
    @Published var disableBuiltInWhenExternalConnected: Bool {
        didSet {
            guard disableBuiltInWhenExternalConnected != oldValue else { return }
            UserDefaults.standard.set(disableBuiltInWhenExternalConnected, forKey: Self.disableBuiltInKey)
            if isRunning { sync() }
        }
    }

    /// ⌘X then ⌘V moves files in Finder.
    @Published var cutInFinder: Bool {
        didSet {
            guard cutInFinder != oldValue else { return }
            UserDefaults.standard.set(cutInFinder, forKey: Self.cutInFinderKey)
            program = Self.compile(rules, finderCut: cutInFinder)
            if isRunning { sync() }
        }
    }

    private static func compile(_ rules: [KeyRule], finderCut: Bool) -> KeyProgram {
        var program = KeyCompiler.compile(rules)
        program.tap.finderCut = finderCut
        return program
    }

    var builtInDisabled: Bool {
        isRunning && disableBuiltInWhenExternalConnected && !builtInKeyboards.isEmpty && !externalKeyboards.isEmpty
    }

    private static let appliedKey = "keyboard.appliedMapping"
    private static let disableBuiltInKey = "keyboard.disableBuiltInWhenExternalConnected"
    private static let cutInFinderKey = "keyboard.cutInFinder"
    private static let useDriverKey = "keyboard.useDriver"
    let driver = DriverMode()
    private var grabRequested = false
    private var grabFailedAt: Date?
    private let tap = KeyTap()
    private let watcher = KeyboardWatcher()
    private var builtInFnUsages: [UInt64] = []
    private var builtInFnMaps: [KeyboardDevice: [UInt64: UInt64]] = [:]
    private var fnStateObserver: NSObjectProtocol?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var panelVisible = false
    private var recording: RecordingMode?

    init() {
        let rules = KeyRuleSet.load().rules
        self.rules = rules
        self.disableBuiltInWhenExternalConnected = UserDefaults.standard.bool(forKey: Self.disableBuiltInKey)
        self.useDriver = UserDefaults.standard.object(forKey: Self.useDriverKey) as? Bool ?? true
        let cutInFinder = UserDefaults.standard.bool(forKey: Self.cutInFinderKey)
        self.cutInFinder = cutInFinder
        program = Self.compile(rules, finderCut: cutInFinder)
        tap.onLaunch = { bundleID in DispatchQueue.main.async { Self.open(bundleID) } }
        tap.onCapsLock = { CapsLock.pressed(long: $0) }
        driver.onLaunch = { bundleID in Self.open(bundleID) }
        driver.onStatus = { [weak self] status in MainActor.assumeIsolated { self?.driverStatusChanged(status) } }
        driverInstall = driver.install
    }

    // MARK: BosunModule

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tap.setFrontApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        driver.setFrontApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        driverSuspended = false
        driver.finishReplacement()
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                // The mapping can be lost across sleep.
                Log.info("woke from sleep; re-syncing", "keyboard")
                MainActor.assumeIsolated { self?.sync() }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.tap.setFrontApp(bundleID)
                    self?.driver.setFrontApp(bundleID)
                }
            },
        ]
        // System Settings → Keyboard → "Use F1, F2, etc. keys as standard function keys".
        fnStateObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.keyboard.fnstatedidchange"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.driver.update(self.driverConfig)
            }
        }
        watcher.start { [weak self] in
            guard let self else { return }
            Log.info("keyboards changed: \(Self.keyboardSummary())", "keyboard")
            sync()
        }
        Log.info("keyboard module started; accessibility \(AXIsProcessTrusted() ? "granted" : "missing"); keyboards: \(Self.keyboardSummary())", "keyboard")
        sync()
        refreshStatus()
        scheduleTimer()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        watcher.stop()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        if let fnStateObserver { DistributedNotificationCenter.default().removeObserver(fnStateObserver) }
        fnStateObserver = nil
        driver.setGrab(false)
        grabRequested = false
        driver.disconnect()
        driverStatus = nil
        tap.stop()
        tapRunning = false
        tapLocation = nil
        applyMapping()
    }

    func panelVisibilityChanged(_ visible: Bool) {
        panelVisible = visible
        if visible { refreshClassifiedKeyboards() }
        guard isRunning else { return }
        if visible { tick() }
        scheduleTimer()
    }

    // MARK: Editing

    func rule(_ id: String) -> KeyRule? { rules.first { $0.id == id } }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].enabled = enabled
        rulesChanged()
    }

    /// Replaces the rule with the same id, or appends it.
    func save(_ rule: KeyRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
        rulesChanged()
    }

    func add(_ new: [KeyRule]) {
        guard !new.isEmpty else { return }
        rules.append(contentsOf: new)
        rulesChanged()
    }

    func delete(_ id: String) {
        rules.removeAll { $0.id == id }
        rulesChanged()
    }

    func duplicate(_ id: String) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        var copy = KeyPreset(id: "", title: "", detail: "", rules: [rules[index]]).instantiate()[0]
        if !copy.name.isEmpty { copy.name += " copy" }
        rules.insert(copy, at: index + 1)
        rulesChanged()
    }

    func move(_ id: String, by offset: Int) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard rules.indices.contains(target) else { return }
        rules.swapAt(index, target)
        rulesChanged()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        rules.move(fromOffsets: fromOffsets, toOffset: toOffset)
        rulesChanged()
    }

    func issues(_ id: String) -> [KeyProgram.Issue] { program.issues[id] ?? [] }

    private func rulesChanged() {
        KeyRuleSet(rules: rules).save()
        program = Self.compile(rules, finderCut: cutInFinder)
        if isRunning { sync() }
    }

    // MARK: Key recorder support

    enum RecordingMode {
        /// The key as the keyboard sends it: all of Bosun's remaps are lifted.
        case physical
        /// The key as the event tap will see it: only the automatic Caps Lock
        /// carrier is lifted, so Caps Lock records as Caps Lock.
        case logical
    }

    /// The recorder must see the user's real keys, not what the rules make of them.
    func beginRecording(_ mode: RecordingMode) {
        recording = mode
        tap.setPaused(true)
        driver.update(driverConfig)
        if isRunning { applyMapping() }
    }

    func endRecording() {
        guard recording != nil else { return }
        recording = nil
        tap.setPaused(false)
        driver.update(driverConfig)
        if isRunning { applyMapping() }
    }

    func refreshKeyboards() {
        keyboards = HIDMapping.keyboards()
        refreshClassifiedKeyboards()
    }

    private func refreshClassifiedKeyboards() {
        let classified = HIDMapping.classifiedKeyboards()
        if builtInKeyboards != classified.builtIn { builtInKeyboards = classified.builtIn }
        if externalKeyboards != classified.external { externalKeyboards = classified.external }
        builtInFnUsages = classified.builtInFnUsages
        if builtInFnMaps != classified.builtInFnMaps {
            builtInFnMaps = classified.builtInFnMaps
            Log.info("top row tables: " + (builtInFnMaps.isEmpty ? "none" : builtInFnMaps.map { "\($0.key.name) (\($0.value.count) keys)" }.joined(separator: ", ")), "keyboard")
        }
    }

    // MARK: Accessibility

    var needsTap: Bool { program.needsTap }

    /// Shows the system prompt (first time only) and opens the settings pane.
    func requestAccessibility() {
        Accessibility.prompt()
        Accessibility.openSettings()
        scheduleTimer()
    }

    // MARK: Polling

    /// Permission can be granted or revoked while the panel is closed (opening
    /// System Settings closes it), keyboards come and go, and other tools may
    /// rewrite the mapping, so this runs whenever the module is on: quickly
    /// while waiting for permission, lazily otherwise.
    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard isRunning else { return }
        let waiting = needsTap && !tapRunning
        let interval: TimeInterval = waiting ? (panelVisible ? 1 : 2) : (panelVisible ? 3 : 15)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let wasRunning = tapRunning
        sync(quiet: true)
        refreshStatus()
        if wasRunning != tapRunning { scheduleTimer() }
    }

    private func refreshStatus() {
        if panelVisible { karabinerRunning = Self.detectKarabiner() }
    }

    /// Brings the tap and the system mapping in line with the rules.
    private func sync(quiet: Bool = false) {
        refreshClassifiedKeyboards()
        prepareDriver()
        syncTap()
        // The system mapping must be out of the way before the keyboards are
        // taken over: it would also apply to the virtual keyboard.
        applyMapping(quiet: quiet)
        requestGrab()
    }

    // MARK: Driver mode

    /// True while the helper does all the remapping: no event tap, no `hidutil` entries.
    var driverEngaged: Bool {
        guard isRunning, useDriver, !driverSuspended, driverInstall == .enabled, let status = driverStatus else { return false }
        if let failed = grabFailedAt, Date().timeIntervalSince(failed) < 30 { return false }
        return status.ready && status.inputAccess
    }

    var driverActive: Bool { driverEngaged && driverStatus?.grabbing == true }

    func installDriverHelper() {
        do {
            try driver.register()
            driverError = nil
        } catch {
            Log.info("helper registration: \(error)", "driver")
            // macOS refuses until the user approves it in Login Items; that is the next step, not an error.
            driverError = driver.install == .requiresApproval || driver.install == .enabled ? nil : error.localizedDescription
        }
        driverInstall = driver.install
        if driverInstall == .requiresApproval { DriverMode.openLoginItems() }
        if isRunning { sync() }
    }

    func uninstallDriverHelper() {
        driver.setGrab(false)
        grabRequested = false
        driver.unregister()
        driverStatus = nil
        driverInstall = driver.install
        if isRunning { sync() }
    }

    func installVirtualKeyboardDriver() {
        NSWorkspace.shared.open(HelperConstants.vhidPackageURL)
    }

    private func prepareDriver() {
        let install = driver.install
        if install != driverInstall { driverInstall = install }
        if install == .enabled, driverError != nil { driverError = nil }
        if isRunning && useDriver && install == .enabled {
            driver.connect()
        } else if driver.connected {
            driver.setGrab(false)
            grabRequested = false
            driver.disconnect()
            driverStatus = nil
        }
        driver.update(driverConfig)
    }

    private func requestGrab() {
        let want = driverEngaged
        guard want != grabRequested || (want && driverStatus?.grabbing == false) else { return }
        grabRequested = want
        Log.info(want ? "handing the keyboards to the helper" : "taking the keyboards back from the helper", "driver")
        driver.setGrab(want)
    }

    /// The rules as the helper path applies them.
    private var driverConfig: DriverPipeline.Config {
        switch recording {
        case .physical:
            return DriverPipeline.Config()
        case .logical:
            var config = DriverPipeline.Config(program: program, global: program.global.filter { !program.carriers.contains($0) },
                                               devices: driverDevices, engine: KeyEngine.Config())
            addFunctionKeys(to: &config)
            return config
        case nil:
            var config = DriverPipeline.Config(program: program, devices: driverDevices)
            addFunctionKeys(to: &config)
            return config
        }
    }

    /// The built-in keyboards' top row, translated the way Apple's driver would.
    private func addFunctionKeys(to config: inout DriverPipeline.Config) {
        for (device, map) in builtInFnMaps { config.functionKeys[device.id] = map }
        config.standardFunctionKeys = Self.standardFunctionKeys
    }

    /// Read fresh each time: System Settings writes it from another process.
    private static var standardFunctionKeys: Bool {
        let key = "com.apple.keyboard.fnState" as CFString
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return (CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) as? NSNumber)?.boolValue ?? false
    }

    private var driverDevices: [KeyboardDevice: [HIDMapping.Entry]] {
        var devices = program.devices
        if disableBuiltInWhenExternalConnected && !externalKeyboards.isEmpty {
            let disableEntries = HIDMapping.buildDisableEntries(extra: builtInFnUsages)
            for device in builtInKeyboards { devices[device] = disableEntries }
        }
        return devices
    }

    private func driverStatusChanged(_ status: HelperStatus?) {
        let before = driverStatus
        driverStatus = status
        guard let status else {
            if before != nil, isRunning { sync() }
            return
        }
        if before?.grabbing != status.grabbing || before?.grabbed != status.grabbed {
            Log.info("helper \(status.grabbing ? "holds" : "does not hold") the keyboards: \(status.grabbed.map(\.name).joined(separator: ", "))", "driver")
            if status.grabbing { driver.syncCapsLockLight() }
        }
        if let released = status.released, before?.released != released {
            Log.info("helper let go of the keyboards: \(released)", "driver")
            grabRequested = false
            if released.hasPrefix("emergency") { driverSuspended = true }
        }
        if grabRequested && !status.grabbing && status.released == nil && before?.grabbing == true {
            grabFailedAt = Date()
        }
        if before?.ready != status.ready || before?.inputAccess != status.inputAccess || before?.grabbing != status.grabbing
            || status.released != before?.released {
            if isRunning { sync() }
        }
    }

    // MARK: Event tap

    private func syncTap() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityGranted {
            Log.info("accessibility \(trusted ? "granted" : "revoked")", "keyboard")
            accessibilityGranted = trusted
        }
        if tap.isRunning, !tap.ensureEnabled() {
            // A dead tap never comes back; the code below builds a new one.
            tap.stop()
            Log.info("event tap dropped to be rebuilt", "keyboard")
        }
        tap.update(program.tap)
        let wanted = isRunning && needsTap && trusted && !driverEngaged
        if wanted, !tap.isRunning {
            if tap.start() { Log.info("event tap started at the \(tap.location?.rawValue ?? "?") level", "keyboard") }
            else { Log.info("event tap could not be created (accessibility \(trusted ? "granted" : "missing"))", "keyboard") }
        } else if !wanted, tap.isRunning {
            // Also reached when permission is revoked: a tap left behind then
            // would swallow every keystroke.
            tap.stop()
            Log.info("event tap stopped", "keyboard")
        }
        if tapRunning != tap.isRunning { tapRunning = tap.isRunning }
        if tapLocation != tap.location { tapLocation = tap.location }
    }

    // MARK: hidutil mapping

    private var storedApplied: HIDMapping.Applied? {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.appliedKey) else { return nil }
            return try? JSONDecoder().decode(HIDMapping.Applied.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.appliedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.appliedKey)
            }
        }
    }

    /// What should be in the system mapping right now.
    private var desiredMapping: HIDMapping.Desired {
        guard isRunning, recording != .physical, !driverEngaged else { return .init() }
        // Without the tap to swallow it, a carried Caps Lock would be a dead key.
        let carriers = tap.isRunning && recording == nil ? [] : program.carriers
        var devices = program.devices
        if disableBuiltInWhenExternalConnected && !externalKeyboards.isEmpty {
            let disableEntries = HIDMapping.buildDisableEntries(extra: builtInFnUsages)
            for device in builtInKeyboards {
                devices[device] = disableEntries
            }
        }
        return .init(global: program.global.filter { !carriers.contains($0) }, devices: devices)
    }

    /// Makes the system mapping "everyone else's entries plus ours", per
    /// keyboard where a rule asks for it. Safe to repeat: whatever Bosun wrote
    /// before (even in a run that crashed) is taken out first, and nothing is
    /// written when the system already matches.
    private func applyMapping(quiet: Bool = false) {
        let plan = HIDMapping.plan(current: HIDMapping.snapshot(), previous: storedApplied, desired: desiredMapping)
        if plan.isNoop {
            storedApplied = plan.applied.isEmpty || !isRunning ? nil : plan.applied
            return
        }
        if let failure = HIDMapping.execute(plan) {
            mappingError = failure
            Log.info("mapping failed: \(failure)", "keyboard")
            return       // keep the old record so a later attempt can still clean up
        }
        storedApplied = plan.applied.isEmpty || !isRunning ? nil : plan.applied
        let after = HIDMapping.plan(current: HIDMapping.snapshot(), previous: storedApplied, desired: desiredMapping)
        mappingError = after.isNoop ? nil : "The system did not keep the mapping"
        Log.info("mapping written: \(plan.applied.ours.count) global, \(plan.applied.devices.reduce(0) { $0 + $1.ours.count }) per keyboard"
                 + (quiet ? " (had drifted)" : ""), "keyboard")
    }

    // MARK: Helpers

    /// Attached keyboards for the log, e.g. "NuPhy Air75 HE, Apple Internal Keyboard / Trackpad".
    nonisolated static func keyboardSummary() -> String {
        let names = HIDMapping.keyboards().map { $0.name.isEmpty ? $0.id : $0.name }
        return names.isEmpty ? "none" : names.joined(separator: ", ")
    }

    private static func open(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.info("no app with bundle id \(bundleID)", "keyboard")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Karabiner-Elements grabs the keyboard itself; while it runs, both remap.
    nonisolated static func detectKarabiner() -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return false }
        let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        size = capacity * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return false }
        // p_comm holds at most 16 characters, so compare prefixes.
        // The root Core-Service daemon keeps running after "Quit Karabiner-Elements";
        // only the per-user server means Karabiner is actually remapping.
        let names = ["karabiner_console_user_server", "Karabiner-Console-User-Server"].map { String($0.prefix(16)) }
        for index in 0..<(size / MemoryLayout<kinfo_proc>.stride) {
            let name = withUnsafeBytes(of: &procs[index].kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if names.contains(name) { return true }
        }
        return false
    }
}
