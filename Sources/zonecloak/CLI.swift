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

    /// What launchd has of the agent's job, by the installer's own tests: its file in
    /// ~/Library/LaunchAgents, `launchctl print` (`agent_loaded`; its "state" line says whether
    /// the job's process runs) and `launchctl print-disabled` (`switched_off`).
    /// `LaunchPolicy.jobRunsTheAgent` decides what that means. Without the file no tool is run.
    static func agentJob() -> AgentJob {
        let label = HelperNames.agentLabel
        let path = NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
        guard let file = FileManager.default.contents(atPath: path).flatMap(AgentJobFile.init(plist:)) else { return .notInstalled }
        let domain = "gui/\(getuid())"
        let printed = SystemFacts.run("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 10)
        guard printed.status == 0 else { return AgentJob(file: file, loaded: false, switchedOff: nil) }
        let listing = SystemFacts.run("/bin/launchctl", ["print-disabled", domain], timeout: 10)
        return AgentJob(file: file, loaded: true,
                        switchedOff: listing.status == 0 ? LaunchPolicy.isSwitchedOff(listing: listing.output, label: label) : nil,
                        running: LaunchPolicy.isRunning(printed: printed.output))
    }

    /// Has launchd start the agent's job now. Without -k: an agent of the job's that runs is left
    /// as it is. `false` when launchd refused. Asked of a job whose process does not run
    /// (`LaunchPolicy.jobStartsTheAgent`), and of one seen running from the directory this copy
    /// held that did not take it within `LaunchPolicy.bounceWait` (that process was on its way out).
    static func kickstartAgentJob() -> Bool {
        SystemFacts.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(HelperNames.agentLabel)"], timeout: 10).status == 0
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
