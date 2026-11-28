import AppKit

// ZCProbe: the canary and the experiment driver. See ci/README.md for the interface.
//
// It is always started through LaunchServices, never as a child of a shell, because privacy
// decisions and environment inheritance differ between the two. It writes one JSON object to
// the file named by --out and exits.

// Top-level code runs on the main thread; say so, so that the main-actor types below can be used.
MainActor.assumeIsolated {
    let probe = ProbeDelegate(arguments: Array(CommandLine.arguments.dropFirst()))
    NSApplication.shared.delegate = probe
    _ = NSApplication.shared.setActivationPolicy(.accessory)
    // run() does not return, which also keeps the delegate alive (the application holds it weakly).
    NSApplication.shared.run()
}
