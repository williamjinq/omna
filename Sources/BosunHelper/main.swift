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

/// Every key waits for this process, so ask for the lowest latency, as
/// Karabiner-Elements does. ProcessType in the launchd plist is the other half.
func raisePriority() {
    var policy = task_qos_policy(task_latency_qos_tier: task_latency_qos_t(LATENCY_QOS_TIER_0.rawValue),
                                 task_throughput_qos_tier: task_throughput_qos_t(THROUGHPUT_QOS_TIER_0.rawValue))
    let count = mach_msg_type_number_t(MemoryLayout<task_qos_policy>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &policy) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_policy_set(mach_task_self_, task_policy_flavor_t(TASK_BASE_QOS_POLICY), $0, count)
        }
    }
    if result != KERN_SUCCESS { HelperLog.info("could not raise the process priority (\(result))") }
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
}

raisePriority()
HelperLog.info("starting (pid \(getpid()), uid \(getuid()), protocol \(bvhid_client_protocol_version()))")
let helper = Helper()
let listener = NSXPCListener(machServiceName: HelperConstants.machService)
listener.setConnectionCodeSigningRequirement(
    "identifier \"\(HelperConstants.appIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(HelperConstants.teamID)\"")
listener.delegate = helper
listener.resume()
signal(SIGTERM, SIG_IGN)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler { helper.shutdown(); HelperLog.flush(); _exit(0) }
sigterm.resume()
helper.start()
RunLoop.main.run()
