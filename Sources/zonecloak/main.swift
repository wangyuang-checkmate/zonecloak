import AppKit
import ZCCore

// One binary, two roles. Started by LaunchServices (no arguments, no terminal) it is the
// menu-bar app; started with a command it is the command line that talks to that app.

// A process serial number argument, which the system used to hand to apps it starts, is not a command.
let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }

if arguments.first == "hello" {
    Hello.run(arguments)
}
if arguments.first == "make-icon" {
    MakeIcon.run(arguments)
}
if arguments.first == "probe-listening" {
    ProbeListening.run(arguments)
}
if arguments.first == "probe-client" {
    ProbeClient.run(arguments)
}
if arguments.first == "probe-resolver" {
    ProbeResolver.run(arguments)
}
if arguments.first == "probe-coalitions" {
    ProbeCoalitions.run(arguments)
}
if arguments.first == "probe-routes" {
    ProbeRoutes.run(arguments)
}
// 0.4.6: Chrome's remembered country, for the root helper, which runs it as the user.
if arguments.first == BrowserPrefs.subcommand {
    BrowserPrefsCommand.run(arguments)
}

if arguments.isEmpty && isatty(STDIN_FILENO) == 0 {
    // Top-level code runs on the main thread; say so, so that the main-actor types can be used.
    MainActor.assumeIsolated {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        _ = NSApplication.shared.setActivationPolicy(.accessory)
        // run() does not return, which also keeps the delegate alive (the application holds it weakly).
        NSApplication.shared.run()
    }
} else {
    // With no arguments in a terminal this prints the usage.
    CommandLineTool.run(arguments: arguments)
}
