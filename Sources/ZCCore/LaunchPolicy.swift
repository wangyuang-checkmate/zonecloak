import Foundation

/// What the app knows about how it came to be started, at the moment it decides about its window.
public struct LaunchFacts: Equatable, Sendable {
    /// The command line started it, to answer a command.
    public var startedForCommand: Bool
    /// The system marked the start as one made by the login item.
    public var markedAsLoginItemStart: Bool
    /// How long after the login the process was started; `nil` when the login is not known.
    public var secondsSinceLogin: Double?
    /// The tool is registered to start with the login session.
    public var loginItemRegistered: Bool
    /// The last time a window was being opened, the process ended before it was up.
    public var lastWindowOpenCrashed: Bool

    public init(startedForCommand: Bool, markedAsLoginItemStart: Bool, secondsSinceLogin: Double?,
                loginItemRegistered: Bool, lastWindowOpenCrashed: Bool) {
        self.startedForCommand = startedForCommand
        self.markedAsLoginItemStart = markedAsLoginItemStart
        self.secondsSinceLogin = secondsSinceLogin
        self.loginItemRegistered = loginItemRegistered
        self.lastWindowOpenCrashed = lastWindowOpenCrashed
    }
}

/// Whether a start of the app brings its window up. Somebody who opens the app wants to see it;
/// a start at login, or one made to answer a command, should not put a window on the screen.
/// When in doubt the window comes: one window too many is the smaller mistake.
///
/// And who runs the agent: launchd's job, once the installer has set it up. A start outside
/// launchd (a person, the command line) leaves the agent to that job rather than becoming a
/// second one next to it.
public enum LaunchPolicy {

    public struct Decision: Equatable, Sendable {
        public var show: Bool
        /// For the log: which rule decided.
        public var why: String
    }

    public static func windowAtLaunch(_ facts: LaunchFacts, loginGrace: Double) -> Decision {
        if facts.startedForCommand {
            return Decision(show: false, why: "started to answer a command")
        }
        if facts.lastWindowOpenCrashed {
            return Decision(show: false, why: "the window did not come up the last time; it opens when asked for")
        }
        if facts.markedAsLoginItemStart {
            return Decision(show: false, why: "started by the login item (the system says so)")
        }
        if startedWithTheLogin(facts, loginGrace: loginGrace) {
            return Decision(show: false, why: "started with the login session")
        }
        return Decision(show: true, why: "opened by a person")
    }

    /// The same allowance the engine gives apps that the system starts at login: within
    /// `loginGrace` of the login. Only with the login item registered, for without it nothing
    /// but a person starts the tool that early.
    private static func startedWithTheLogin(_ facts: LaunchFacts, loginGrace: Double) -> Bool {
        guard facts.loginItemRegistered, let since = facts.secondsSinceLogin else { return false }
        return since >= 0 && since <= loginGrace
    }

    public enum SecondStart: Equatable, Sendable {
        /// Hand the wish for the window to the app that runs, then leave.
        case askRunningAppForWindow(pid: Int32)
        case leave
    }

    /// What a start does that found the app already running: opened by a person, it asks the
    /// running app for its window. Whether the last window came up does not matter here.
    public static func secondStart(origin: Store.StartOrigin, outcome: Store.StartOutcome, _ facts: LaunchFacts,
                                   loginGrace: Double) -> SecondStart {
        guard origin == .plain, case .appAlreadyRuns(let pid) = outcome else { return .leave }
        var asked = facts
        asked.lastWindowOpenCrashed = false
        return windowAtLaunch(asked, loginGrace: loginGrace).show ? .askRunningAppForWindow(pid: pid) : .leave
    }

    // MARK: launchd's job for the agent

    /// Whether `launchctl print-disabled` lists this job as switched off, read as the installer
    /// reads it: '"<label>" => disabled' on macOS 15 to 27, '=> true' on earlier systems.
    public static func isSwitchedOff(listing: String, label: String) -> Bool {
        listing.contains("\"\(label)\" => disabled") || listing.contains("\"\(label)\" => true")
    }

    /// Whether launchd's job runs the agent for this state directory: launchd has the job, it is
    /// not switched off, its program is there, and it hands its agent this state directory. Then
    /// nothing else starts the agent (field review INST-3, RT-2): a second agent next to launchd's
    /// takes the lock, launchd's leaves and KeepAlive starts it again every ten seconds, and the
    /// window asks for a login item that is there. When in doubt (it cannot be read whether the job
    /// is switched off, its program is gone, it runs another state directory) a start goes on as
    /// before.
    public static func jobRunsTheAgent(_ job: AgentJob, stateHome: URL, homeDirectory: String,
                                       isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Bool {
        guard job.loaded, job.switchedOff == false, let file = job.file, isExecutable(file.program) else { return false }
        return samePath(Store.defaultHome(environment: file.environment, homeDirectory: homeDirectory), stateHome)
    }

    /// Two directories by their paths, whatever slashes end them.
    static func samePath(_ one: URL, _ other: URL) -> Bool {
        func plain(_ url: URL) -> String {
            var path = url.standardizedFileURL.path
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return plain(one) == plain(other)
    }

    /// What a start does that took the state directory (`Store.StartOutcome.run`).
    public enum FirstStart: Equatable, Sendable {
        /// It is the agent.
        case runAsAgent
        /// It leaves the agent to launchd's job: its wish for the window, if any, goes to the
        /// inbox, launchd starts the job, and this start lets go of the lock and leaves. Should
        /// launchd not start the job, it is the agent after all.
        case leaveToJob(askForWindow: Bool)
    }

    /// launchd's own start is the agent. Any other start that took the state directory is the
    /// agent only while launchd's job does not run one for it (`jobRunsTheAgent`); otherwise it
    /// leaves the agent to the job. Started to answer a command, it asks for nothing: the command
    /// waits in the inbox. Opened by a person, it asks the job's agent for its window as a second
    /// start asks the agent that runs (`secondStart`).
    public static func firstStart(startedByLaunchd: Bool, origin: Store.StartOrigin, _ facts: LaunchFacts,
                                  jobRunsTheAgent: Bool, loginGrace: Double) -> FirstStart {
        guard !startedByLaunchd, jobRunsTheAgent else { return .runAsAgent }
        guard origin == .plain, !facts.startedForCommand else { return .leaveToJob(askForWindow: false) }
        var asked = facts
        asked.lastWindowOpenCrashed = false
        return .leaveToJob(askForWindow: windowAtLaunch(asked, loginGrace: loginGrace).show)
    }
}

/// The agent's job as the installer writes it (~/Library/LaunchAgents/dev.lumen.agent.plist):
/// the program launchd runs and the variables it hands the agent.
public struct AgentJobFile: Equatable, Sendable {
    public var program: String
    public var environment: [String: String]

    public init(program: String, environment: [String: String] = [:]) {
        self.program = program
        self.environment = environment
    }

    /// Read from the file; `nil` for anything that is not the agent's job: no property list,
    /// another label, no program given by its full path.
    public init?(plist: Data) {
        guard let object = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let job = object as? [String: Any], job["Label"] as? String == HelperNames.agentLabel else { return nil }
        // launchd runs Program when there is one, the first of ProgramArguments otherwise.
        guard let program = (job["Program"] as? String) ?? (job["ProgramArguments"] as? [Any])?.first as? String,
              program.hasPrefix("/") else { return nil }
        self.program = program
        environment = (job["EnvironmentVariables"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }
}

/// What launchd has of the agent's job (`HelperNames.agentLabel`, in the user's GUI domain), as
/// the macOS layer finds it with the installer's own tests (`agent_loaded`, `switched_off`).
public struct AgentJob: Equatable, Sendable {
    /// The job's file; `nil` when there is none, or it is not the agent's job.
    public var file: AgentJobFile?
    /// launchd has the job: `launchctl print gui/<uid>/dev.lumen.agent` exited 0.
    public var loaded: Bool
    /// launchd keeps a "disabled" override for it (`launchctl print-disabled gui/<uid>`,
    /// `LaunchPolicy.isSwitchedOff`), which keeps launchd from starting it; `nil` when that could
    /// not be read.
    public var switchedOff: Bool?

    public init(file: AgentJobFile?, loaded: Bool, switchedOff: Bool?) {
        self.file = file
        self.loaded = loaded
        self.switchedOff = switchedOff
    }

    /// No job: a Mac the installer has not been run on.
    public static let notInstalled = AgentJob(file: nil, loaded: false, switchedOff: nil)
}
