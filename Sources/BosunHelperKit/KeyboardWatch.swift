import Foundation

/// Decides when the helper has to let the keyboards go. Times are uptime
/// seconds, which stand still while the Mac sleeps.
public struct WatchState: Sendable {
    public enum Verdict: Equatable, Sendable {
        case fine
        /// Bosun stopped pinging: release the keyboards.
        case appStalled
        /// The helper's own main thread, which moves the keys, is stuck.
        case mainStalled
    }

    private let timeout: TimeInterval
    private let maxGap: TimeInterval
    private var lastPing: TimeInterval
    private var lastBeat: TimeInterval
    private var lastCheck: TimeInterval

    public init(now: TimeInterval, timeout: TimeInterval, maxGap: TimeInterval) {
        self.timeout = timeout
        self.maxGap = maxGap
        lastPing = now
        lastBeat = now
        lastCheck = now
    }

    public mutating func ping(_ now: TimeInterval) { lastPing = now }
    public mutating func beat(_ now: TimeInterval) { lastBeat = now }

    public mutating func check(_ now: TimeInterval, grabbing: Bool) -> Verdict {
        defer { lastCheck = now }
        // The checks themselves were held up, so the whole process was. That says
        // nothing about Bosun or the main thread: give both a fresh start.
        if now - lastCheck > maxGap {
            lastPing = now
            lastBeat = now
        }
        guard grabbing else { return .fine }
        if now - lastBeat > timeout { return .mainStalled }
        if now - lastPing > timeout { return .appStalled }
        return .fine
    }
}

/// Runs `WatchState` on a high-priority thread of its own, so that a stuck main
/// thread cannot keep the keyboards. All methods may be called from any thread.
public final class KeyboardWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var state: WatchState
    private var grabbing = false
    private var stopped = false
    private let interval: TimeInterval
    private let onStall: @Sendable (WatchState.Verdict) -> Void

    /// `onStall` is called on the watch thread, at every check while the stall lasts.
    public init(timeout: TimeInterval, interval: TimeInterval = 0.5, onStall: @escaping @Sendable (WatchState.Verdict) -> Void) {
        self.interval = interval
        self.onStall = onStall
        state = WatchState(now: Self.now, timeout: timeout, maxGap: interval * 3)
    }

    public func start() {
        let thread = Thread { [self] in
            while true {
                Thread.sleep(forTimeInterval: interval)
                lock.lock()
                let done = stopped
                let verdict = state.check(Self.now, grabbing: grabbing)
                lock.unlock()
                if done { return }
                if verdict != .fine { onStall(verdict) }
            }
        }
        thread.name = "bosun.helper.watch"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() { lock.withLock { stopped = true } }
    public func ping() { lock.withLock { state.ping(Self.now) } }
    public func beat() { lock.withLock { state.beat(Self.now) } }
    public func setGrabbing(_ on: Bool) { lock.withLock { grabbing = on } }

    private static var now: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}
