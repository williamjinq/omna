import SwiftUI

/// Small switches that change something for a while. Nothing is touched until
/// one is used, and `stop()` puts everything back.
@MainActor
final class ToolsModule: ObservableObject, BosunModule {
    let id = "tools"
    let title = "Tools"
    let symbol = "wrench.and.screwdriver"

    let awake = KeepAwake()
    let desktop = DesktopHide()
    let keyboardLock = KeyboardLock()
    let use = DeviceUse()
    let hardware = Hardware()

    func start() {
        use.start()
        hardware.start()
    }

    func stop() {
        CleanScreen.shared.end()
        keyboardLock.stop()
        awake.stop()
        desktop.setHidden(false)
        use.stop()
        hardware.reset()
    }

    func panelVisibilityChanged(_ visible: Bool) { use.setPanelVisible(visible) }
}

/// Ends a process from the System list.
enum ProcessQuit {
    static let protected: Set<String> = ["loginwindow", "launchd", "WindowServer"]

    static func allowed(pid: pid_t, name: String, readable: Bool) -> Bool {
        readable && pid > 1 && pid != getpid() && !protected.contains(name)
    }

    /// The list is seconds old: makes sure the pid still belongs to the same program.
    @MainActor
    static func quit(_ process: ProcessLoad, force: Bool) {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard process.canQuit, proc_pidpath(process.pid, &buffer, UInt32(buffer.count)) > 0,
              ProcessSampler.displayName(path: String(cString: buffer)) == process.name else { return }
        Log.info("\(force ? "force quit" : "quit") \(process.name) (\(process.pid))", "tools")
        if let app = NSRunningApplication(processIdentifier: process.pid) {
            _ = force ? app.forceTerminate() : app.terminate()
        } else {
            kill(process.pid, force ? SIGKILL : SIGTERM)
        }
    }
}
