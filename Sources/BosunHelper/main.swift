import BosunHelperKit
import Foundation
import IOKit
import IOKit.hid
import VHIDClient

// BosunHelper: a root launch daemon that takes over the keyboards and types
// through the Karabiner DriverKit virtual keyboard, the way Karabiner-Elements
// does, so remapping keeps working where event taps are blocked (Secure Input).
// Bosun runs the rules; this process only moves key events and keeps the
// keyboards safe: whenever Bosun goes away or stops answering, it lets go.

HelperLog.info("starting (pid \(getpid()), uid \(getuid()), protocol \(bvhid_client_protocol_version()))")
let helper = Helper()
let listener = NSXPCListener(machServiceName: HelperConstants.machService)
listener.setConnectionCodeSigningRequirement(
    "identifier \"\(HelperConstants.appIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(HelperConstants.teamID)\"")
listener.delegate = helper
listener.resume()
signal(SIGTERM, SIG_IGN)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler { helper.shutdown(); exit(0) }
sigterm.resume()
helper.start()
RunLoop.main.run()
