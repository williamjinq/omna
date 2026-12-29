import Foundation
import IOKit.pwr_mgt

/// Holds a power assertion so the Mac does not idle to sleep. Lets go while the
/// Mac is critically hot and takes it again once it has cooled down.
@MainActor
final class KeepAwake: ObservableObject {
    /// Minutes offered in the menu; 0 = until turned off.
    static let durations = [0, 30, 60, 120, 300, 480]

    @Published private(set) var isOn = false
    @Published private(set) var until: Date?
    @Published private(set) var pausedForHeat = false
    @Published var keepDisplayOn = UserDefaults.standard.object(forKey: "tools.awake.display") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepDisplayOn, forKey: "tools.awake.display")
            if isOn { release(); update() }
        }
    }

    private var assertion: IOPMAssertionID?
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func start(minutes: Int) {
        stop()
        isOn = true
        if minutes > 0 {
            let end = Date().addingTimeInterval(Double(minutes) * 60)
            until = end
            let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        until = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        release()
        isOn = false
        pausedForHeat = false
    }

    /// Stays paused until the Mac is properly cool again, not just below critical.
    nonisolated static func shouldPause(_ state: ProcessInfo.ThermalState, paused: Bool) -> Bool {
        state == .critical || (paused && state == .serious)
    }

    private func update() {
        guard isOn else { return }
        pausedForHeat = Self.shouldPause(ProcessInfo.processInfo.thermalState, paused: pausedForHeat)
        if pausedForHeat {
            Log.info("keep awake paused: the Mac is too hot", "tools")
            release()
        } else if assertion == nil {
            var id: IOPMAssertionID = 0
            let type = keepDisplayOn ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Omna Keep Awake" as CFString, &id)
            if result == kIOReturnSuccess { assertion = id } else {
                Log.info("keep awake failed: \(result)", "tools")
                stop()
            }
        }
    }

    private func release() {
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
    }
}
