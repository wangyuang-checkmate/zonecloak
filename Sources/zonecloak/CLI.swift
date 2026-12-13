import Foundation
import ZCCore
import ZCMac

/// The command-line side of the same binary: `…/ZoneCloak.app/Contents/MacOS/zonecloak <command>`.
enum CommandLineTool {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "ZCVersion") as? String ?? "0.0.0"
    }

    /// The release channel's repository ("owner/name") the packaged app states; `nil` in a
    /// development build, which then has no update channel.
    static var repository: String? {
        Bundle.main.object(forInfoDictionaryKey: "ZCRepository") as? String
    }

    /// Chinese when the user's first language is Chinese, English otherwise; ZC_LANG overrides (tests).
    static func language(_ environment: [String: String]) -> Language {
        switch environment["ZC_LANG"] {
        case "en": return .en
        case "zh": return .zhHans
        default: return Language.preferred(Locale.preferredLanguages)
        }
    }

    /// Variables handed on to an app started from the command line: where its state lives, and test switches.
    static let passedOn = ["ZC_HOME", "ZC_LANG", "ZC_DEBUG_ENV_UNREADABLE"]

    /// The mark on an app the command line started. Such an app is there to answer a command,
    /// and leaves again when it finds none waiting (`Store.beginAppStart`). The LaunchAgent the
    /// installer writes sets it to `launchd`: the agent then runs without opening its window.
    static let startedByVariable = "ZC_STARTED_BY"
    static let startedByCommandLine = "cli"
    static let startedByLaunchd = "launchd"

    /// Starts the app this binary belongs to, as a new instance and in the background. The app
    /// is addressed by where this binary is, never by bundle identifier, so that the copy the
    /// user ran is the copy that starts. A new instance, because LaunchServices would do nothing
    /// while it still lists an instance that is on its way out; what keeps two instances from
    /// both staying is the lock on the state directory and the mark. Only when launchd's job does
    /// not run the agent: otherwise launchd starts it (`kickstartAgentJob`, `CLIClient`).
    static func startApp(_ environment: [String: String]) -> Bool {
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return false }
        var arguments = ["-n", "-g", bundle, "--env", "\(startedByVariable)=\(startedByCommandLine)"]
        for name in passedOn {
            if let value = environment[name] { arguments += ["--env", "\(name)=\(value)"] }
        }
        return SystemFacts.run("/usr/bin/open", arguments).status == 0
    }

    // MARK: launchd's job for the agent

    /// What launchd has of the agent's job, by the installer's own tests: `launchctl print`
    /// (`agent_loaded`; its "state" line says whether the job's process runs) and `launchctl
    /// print-disabled` (`switched_off`), then its file. `LaunchPolicy.jobRunsTheAgent` decides what
    /// that means. 0.4.1: the listing is read also when launchd does not have the job, so that a
    /// job switched on in Login Items that launchd has not loaded can be told from one switched off
    /// (`LaunchPolicy.JobStanding`). A listing that cannot be read is `nil`: neither on nor off.
    ///
    /// 0.4.2: launchd is asked first, and the file is looked for where launchd says it loaded it
    /// from, then in the passwd home, then in this process's home (`AgentJob.read`). 0.4.1 read the
    /// file from this process's home before it asked launchd anything, and took a file it did not
    /// find there for a missing job.
    static func agentJob() -> AgentJob {
        let domain = "gui/\(getuid())"
        let printed = SystemFacts.run("/bin/launchctl", ["print", "\(domain)/\(HelperNames.agentLabel)"], timeout: 10)
        let listing = SystemFacts.run("/bin/launchctl", ["print-disabled", domain], timeout: 10)
        return AgentJob.read(printed: (printed.status, printed.output), disabledListing: (listing.status, listing.output),
                             passwdHome: passwdHome(), processHome: NSHomeDirectory(),
                             readFile: AgentJobFileReader.read,
                             isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    /// This user's home directory as the passwd database has it (`getpwuid(getuid())`), where the
    /// installer (run with that $HOME) wrote the job's file; `nil` when it cannot be read, or is no
    /// home (`LaunchPolicy.usableHome`: not a full path, or "/", which the installer refuses too).
    static func passwdHome() -> String? {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return LaunchPolicy.usableHome(String(cString: directory))
    }

    /// Has launchd start the agent's job now. Without -k: an agent of the job's that runs is left
    /// as it is. `false` when launchd refused. Asked of a job whose process does not run
    /// (`LaunchPolicy.jobStartsTheAgent`), and of one seen running from the directory this copy
    /// held that did not take it within `LaunchPolicy.bounceWait` (that process was on its way out).
    static func kickstartAgentJob() -> Bool {
        SystemFacts.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(HelperNames.agentLabel)"], timeout: 10).status == 0
    }

    /// Has launchd load the agent's job from its file in ~/Library/LaunchAgents, as the installer
    /// does (`load_agent`), and so start its agent (RunAtLoad). Asked only of a job whose file is
    /// the agent's, that launchd does not have, and whose switch reads plainly as on
    /// (`LaunchPolicy.jobStartsTheAgent`): never `launchctl enable`, which is the user's switch.
    /// `false` when launchd refused, or did not answer within ten seconds.
    ///
    /// 0.4.2: from the file the reading took (`AgentJob.read`: the passwd home's before this
    /// process's), or the one given (the file "Restore Background Job" wrote).
    static func bootstrapAgentJob(path: String? = nil) -> Bool {
        // A job launchd does not have: its file where the reading looks for one, launchd aside.
        let found = LaunchPolicy.lookForJobFile(LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: passwdHome(),
                                                                               processHome: NSHomeDirectory()),
                                                read: AgentJobFileReader.read,
                                                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        let file = path ?? found.path ?? LaunchPolicy.jobFilePath(homeDirectory: passwdHome() ?? NSHomeDirectory())
        return SystemFacts.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", file], timeout: 10).status == 0
    }

    /// Removes the currently running LaunchAgent from this login's GUI domain. Its file remains
    /// in ~/Library/LaunchAgents, so opening the app or starting a later login can load it again.
    static func bootoutAgentJob() -> Bool {
        SystemFacts.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(HelperNames.agentLabel)"], timeout: 10).status == 0
    }

    static func run(arguments: [String]) -> Never {
        // The release workflow's two hidden commands, before the ordinary command line reads the
        // arguments: they are carried out here and never sent to the app.
        if let maintenance = UpdateMaintenanceCommand.parse(arguments) {
            switch maintenance {
            case .success(let command): MaintenanceTool.run(command)
            case .failure(let error): MaintenanceTool.usage(error)
            }
        }
        let environment = ProcessInfo.processInfo.environment
        let chosen = language(environment)
        let store = Store(home: Store.defaultHome(environment: environment, homeDirectory: NSHomeDirectory()))
        let result = CLIClient.run(CLIClient.Environment(
            arguments: arguments, store: store, version: version, language: chosen,
            resolveApp: { text in text.hasSuffix(".app") ? Bundle(path: text)?.bundleIdentifier : nil },
            places: ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers),
            homeDirectory: NSHomeDirectory(),
            agentJob: { agentJob() },
            kickstartJob: { kickstartAgentJob() },
            bootstrapJob: { bootstrapAgentJob() },
            startApp: { startApp(environment) },
            restoreOffline: { store in
                // The agent's own fixes and what 0.2.x left, with no agent running (the uninstaller).
                AgentService.restoreOffline(store: store, host: SystemRestoreHost.shared, language: chosen,
                                            now: Date().timeIntervalSince1970)
            }))
        if !result.output.isEmpty {
            let handle = result.exitCode == 0 ? FileHandle.standardOutput : FileHandle.standardError
            handle.write(Data((result.output + "\n").utf8))
        }
        exit(result.exitCode)
    }
}
