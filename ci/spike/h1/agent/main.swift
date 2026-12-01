import Foundation

// H2 agent (experiment only, never shipped): no user interface, does nothing, stays until it is
// stopped, so that launchd's KeepAlive can be watched from outside. Compiled twice with different marks
// (ZC_AGENT_B: the build an update brings), so that the two builds have different cdhashes. When its
// plist gives it ZC_AGENT_MARK_FILE, it notes there which build started, with its pid. H1 also uses a
// copy of it as the program of a daemon whose binary carries the quarantine attribute.

#if ZC_AGENT_B
let agentMark = "zcspike-h2-agent-second-build"
#else
let agentMark = "zcspike-h2-agent-first-build"
#endif

if let path = ProcessInfo.processInfo.environment["ZC_AGENT_MARK_FILE"], !path.isEmpty {
    let line = "\(agentMark) pid=\(getpid()) at=\(String(format: "%.3f", Date().timeIntervalSince1970))\n"
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    if descriptor >= 0 {
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBufferPointer { buffer in write(descriptor, buffer.baseAddress, buffer.count) }
        close(descriptor)
    }
}

while true {
    sleep(3600)
}
