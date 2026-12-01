import Darwin
import Foundation
import ZCCore

// The system helper of ZoneCloak 0.3.0 (spec v2 §3), installed by the install script as the root
// launch daemon `dev.lumen.helper` (/Library/PrivilegedHelperTools/dev.lumen.helper).
//
//   dev.lumen.helper                 the daemon, as launchd starts it (no arguments)
//   dev.lumen.helper admin <command> root-only maintenance for the installer, the uninstaller and
//                                    CI: status [--json], set-protected <bundle path>...,
//                                    set-enabled on|off, restore-all, self-test [--json]
//
// The daemon runs as root only, on root's own directory only (`RootFiles`), and holds the record's
// lock for its whole life: a second copy started by hand waits for it, and `admin` hands its
// requests to the one that holds it.

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "admin" {
    exit(AdminCLI.run(Array(arguments.dropFirst())))
}
guard arguments.isEmpty else {
    FileHandle.standardError.write(Data((HelperAdminCommand.usage + "\n").utf8))
    exit(64)
}
guard getuid() == 0, geteuid() == 0 else {
    FileHandle.standardError.write(Data("dev.lumen.helper: runs as root only\n".utf8))
    exit(77)
}
umask(0o077)
guard RootFiles.prepareDirectories() else {
    // Somebody else's files in the helper's place: it does not run on them.
    FileHandle.standardError.write(Data("dev.lumen.helper: its folder is not root's alone\n".utf8))
    exit(78)
}
guard let recordLock = RootFiles.lockRecord(wait: 60) else {
    FileHandle.standardError.write(Data("dev.lumen.helper: another helper or admin holds the record\n".utf8))
    exit(75)
}

let helper = Helper(mode: .daemon)
helper.core.async { helper.start() }

// The main run loop delivers the Darwin notification of the zone link (SystemEvents); a timer
// keeps it running while nothing else is scheduled on it.
RunLoop.main.add(Timer(timeInterval: 3600, repeats: true) { _ in }, forMode: .default)
withExtendedLifetime(recordLock) {
    RunLoop.main.run()
}
