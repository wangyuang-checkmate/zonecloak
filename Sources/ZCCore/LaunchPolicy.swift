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
/// second one next to it, and so does an agent that launchd did not start, once it finds the job
/// set up while it runs (a copy opened from the download, installed since).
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

    /// Whether `launchctl print` of the job says that its process runs: the job's own
    /// "state = running" line, the first "state" line of the listing (those of what the job holds
    /// come further down, further in). A job between two runs says "not running", "spawn
    /// scheduled" or "waiting".
    public static func isRunning(printed: String) -> Bool {
        for line in printed.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("state = ") { return text == "state = running" }
        }
        return false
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
        /// It leaves the agent to launchd's job (`leaveToJob`): its wish for the window, if any,
        /// goes to the inbox, it lets go of the lock, and launchd starts the job. Should launchd
        /// not start the job, it is the agent after all.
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

    /// What an agent that runs does each time it looks at launchd's job (review WINDOW-4). One
    /// that launchd did not start leaves the agent to the job as soon as the job runs one for its
    /// state directory: a copy opened from the download and installed since, or one opened by hand
    /// while the job was switched off. Next to the job it would keep the state directory, launchd's
    /// agent would leave and come back every ten seconds, and the window would ask for a login
    /// item that is there. Its window, when open, is asked of the job's agent.
    ///
    /// Never without the system helper (the job is the installer's, and so is the helper), and not
    /// at a moment when leaving would let something go: while this agent holds the protected apps
    /// stopped itself (until the job's agent is up nobody would stop one that starts, and should
    /// that agent not come, nobody would be there to let them go on), or while it owes somebody an
    /// answer: the command line, or the window, which waits for the end of what it started (an
    /// administrator's prompt would go with the process, apps quit to be opened again would stay
    /// quit). The next look comes a few seconds later; the helper that answers again takes the
    /// apps over, and then this agent leaves.
    public static func whileRunning(startedByLaunchd: Bool, helperInstalled: Bool, jobRunsTheAgent: Bool, holdsAppsItself: Bool,
                                    owesAnswers: Bool, windowIsOpen: Bool) -> FirstStart {
        guard !startedByLaunchd, helperInstalled, jobRunsTheAgent, !holdsAppsItself, !owesAnswers else { return .runAsAgent }
        return .leaveToJob(askForWindow: windowIsOpen)
    }

    /// Whether launchd's job has an agent running or coming: one whose process runs is left as it
    /// is, and nothing is asked of launchd (what `launchctl kickstart` says of a job that runs
    /// already is not relied on: review INSTALL-7); one that does not run is started now
    /// (`kickstart`, `false` when launchd refused). For a job read before the state directory was
    /// taken; one read while the reader held it is not taken at its word (`leaveToJob`).
    public static func jobStartsTheAgent(_ job: AgentJob, kickstart: () -> Bool) -> Bool {
        job.running || kickstart()
    }

    /// How leaving the agent to launchd's job ended (`leaveToJob`).
    public enum Leaving: Equatable, Sendable {
        /// launchd's job has an agent running or coming, and this process has let go of the state
        /// directory: it leaves. `askedForWindow`: its wish for the window waits in the inbox.
        case left(askedForWindow: Bool)
        /// launchd refused to start the job, and this process took the state directory again: it
        /// is the agent after all. Its wish for the window is taken back.
        case stays
        /// launchd refused, and the state directory is not this process's any more: what a start
        /// finds then (an agent that came up meanwhile, as a rule). `askedForWindow`: the wish
        /// still waits in the inbox, for that agent.
        case lost(Store.StartOutcome, askedForWindow: Bool)
    }

    /// Leaves the agent to launchd's job (`FirstStart.leaveToJob`), for a process that holds the
    /// state directory: the wish for the window goes to the inbox, the process lets go of the lock,
    /// and only then is launchd asked to start the job. In this order launchd's agent finds the
    /// directory free whenever it looks: one that found it held would leave again, the kickstart
    /// would find that agent still on its way out and do nothing, and launchd would bring the agent
    /// back only after its ten seconds (review INSTALL-1). Should launchd refuse, the process takes
    /// the directory again as a start takes it (`Store.beginAppStart`).
    ///
    /// `heldAtTheRead`: the process held the state directory while the job was read (an agent
    /// that runs: `AgentService.lookAtJob`; a start reads the job before it takes the directory).
    /// Then a job seen running is not left to as it is. The process seen can only be launchd's
    /// agent bouncing off the held directory: either it has yet to look at the lock, and takes the
    /// directory now that it is free, or it has made up its mind and is on its way out. So it is
    /// waited for a moment (`bounceWait`); when it has not taken the directory by then it is gone,
    /// and launchd is asked to start the job, as for one that does not run. Left to without the
    /// kickstart, nobody would hold the directory until launchd's next start of its own, up to ten
    /// seconds later (second review round). The kickstart comes after the wait and not at once:
    /// asked while the bouncing agent is still on its way out, launchd would do nothing.
    public static func leaveToJob(store: Store, job: AgentJob, askForWindow: Bool, origin: Store.StartOrigin, heldAtTheRead: Bool = false,
                                  kickstart: () -> Bool,
                                  now: () -> Timestamp = { Date().timeIntervalSince1970 }, makeID: () -> String = { UUID().uuidString },
                                  pid: Int32 = getpid(), isAlive: (Int32) -> Bool = Store.isAlive,
                                  sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Leaving {
        var wish: CLIRequest?
        if askForWindow {
            let request = CLIRequest(id: makeID(), createdAt: now(), command: .showWindow(page: nil))
            if (try? store.submit(request)) != nil { wish = request }
        }
        store.releaseLock()
        var job = job
        if heldAtTheRead, job.running {
            if agentThatTookOver(store: store, from: pid, waitingUpTo: bounceWait, isAlive: isAlive, sleep: sleep) != nil {
                return .left(askedForWindow: wish != nil)
            }
            job.running = false
        }
        if jobStartsTheAgent(job, kickstart: kickstart) { return .left(askedForWindow: wish != nil) }
        let outcome = store.beginAppStart(origin: origin, now: now, pid: pid, isAlive: isAlive, sleep: sleep)
        guard outcome == .run else { return .lost(outcome, askedForWindow: wish.map { store.hasRequest(id: $0.id) } ?? false) }
        if let wish = wish { store.withdraw(id: wish.id) }
        return .stays
    }

    /// The agent that took the state directory after this process let go of it, looked for until
    /// `seconds` have passed: the lock's note names another app that is alive. For bringing that
    /// agent to the front with the window it was asked for (review INSTALL-2); `nil` when none came
    /// in time (launchd starts it later, and its window comes then).
    public static func agentThatTookOver(store: Store, from pid: Int32 = getpid(), waitingUpTo seconds: Double,
                                         isAlive: (Int32) -> Bool = Store.isAlive,
                                         sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Int32? {
        var waited = 0.0
        while true {
            if let holder = store.lockHolder(), holder.role == .app, holder.pid != pid, isAlive(holder.pid) { return holder.pid }
            if waited >= seconds - 0.05 { return nil }
            sleep(0.1)
            waited += 0.1
        }
    }

    /// How long a process that left the agent to launchd's job waits for that agent before it goes.
    public static let takeOverWait = 5.0
    /// How long an agent that saw the job's process run while it held the state directory waits
    /// for that process to take the directory, before it asks launchd to start the job
    /// (`leaveToJob`). Such a process makes up its mind within two looks at the lock, a tenth of a
    /// second apart (`Store.beginAppStart`), and is gone right after when it found the lock held.
    public static let bounceWait = 2.0

    /// Where the installer writes the agent's job (`AgentJobFile`).
    public static func jobFilePath(homeDirectory: String) -> String {
        homeDirectory + "/Library/LaunchAgents/\(HelperNames.agentLabel).plist"
    }

    /// When the job's file was last written; `nil` without one. The installer writes it anew at
    /// every run, right before it loads the job: a cheap sign (one `stat`, no launchctl) that the
    /// job is about to change (`JobLooks.note(fileStamp:)`).
    public static func jobFileStamp(homeDirectory: String) -> Double? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: jobFilePath(homeDirectory: homeDirectory))
        return (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970
    }

    /// When an agent that launchd did not start asks launchd about its job (`AgentService.lookAtJob`).
    /// Each look runs launchctl twice, and such an agent may run for days next to a job that does
    /// not run the agent for it (switched off in Login Items, or set up for another state
    /// directory): the looks come with every look for the helper only while something may be
    /// about to change, and once a minute after that.
    public struct JobLooks: Equatable, Sendable {
        /// Looks that may find the same job that does not run the agent, one after the other,
        /// before they slow down: a minute's worth at the pace of the looks for the helper. The
        /// installer loads the job some seconds after the helper's pin file is there, and the copy
        /// that waits for it should leave within one look of it.
        public static let eagerLooks = 12
        /// How long after such a look the next one comes, once they have slowed down.
        public static let slowInterval = 60.0
        /// How long after a kickstart that launchd refused the job is looked at again, and how
        /// many times it is tried again in one run. The refusal may be a passing one: the
        /// installer taking the job out of launchd between the look and the kickstart. It loads
        /// the job again after its administrator's part (seconds to minutes) and then waits some
        /// twenty seconds for this copy to leave. The first refusal of a run is followed up after
        /// ten seconds, so that a job loaded again by then is taken at the next look; a job still
        /// out of launchd is asked nothing and counts no refusal. Later refusals of the same run
        /// are followed up a minute on.
        public static let firstRetryPause = 10.0
        public static let retryPause = 60.0
        public static let retries = 3

        /// What decides whether the job runs the agent, of the last job that did not. Not whether
        /// its process ran at that moment: launchd's agent comes and goes next to this one.
        private struct Answer: Equatable, Sendable {
            var file: AgentJobFile?
            var loaded: Bool
            var switchedOff: Bool?
        }
        private var lastAnswer: Answer?
        private var sameAnswers = 0
        /// The job's file as it was at the last look for it (`jobFileStamp`); not looked at yet.
        private var fileStamp: Double??
        private var slowUntil = 0.0
        private var pausedUntil = 0.0
        /// Kickstarts launchd refused in this run.
        public private(set) var refusals = 0

        public init() {}

        /// launchd refused more often than is tried again: the job is left alone for this run.
        public var givenUp: Bool { refusals > JobLooks.retries }

        /// Whether a look is due at this awake time.
        public func due(at mono: Double) -> Bool {
            !givenUp && mono >= max(slowUntil, pausedUntil)
        }

        /// The system helper was found installed: the installer is at work, and its job for the
        /// agent comes next. Looked at now, and eagerly again. A pause after a refusal stays.
        public mutating func helperAppeared() {
            lookEagerly()
        }

        /// The job's file as it is now. Written anew, or gone, or there for the first time: the
        /// installer (or the uninstaller) is at work, with the helper in place all along, so no
        /// arrival of the helper tells. Looked at now, and eagerly again: the installer waits
        /// some twenty seconds for a copy that runs from elsewhere to leave the agent to the job.
        public mutating func note(fileStamp stamp: Double?) {
            if let known = fileStamp, known != stamp { lookEagerly() }
            fileStamp = .some(stamp)
        }

        private mutating func lookEagerly() {
            lastAnswer = nil
            sameAnswers = 0
            slowUntil = 0
        }

        /// A look's answer. A job that runs the agent is looked at with every look for the helper
        /// until this agent has left (it may have to give an answer first, or to wait for the
        /// helper to take the apps over). One that does not is looked at eagerly while the answer
        /// is new, then once a minute for as long as it stays the same.
        public mutating func found(_ job: AgentJob, runsTheAgent: Bool, at mono: Double) {
            guard !runsTheAgent else { return lookEagerly() }
            let answer = Answer(file: job.file, loaded: job.loaded, switchedOff: job.switchedOff)
            sameAnswers = answer == lastAnswer ? sameAnswers + 1 : 1
            lastAnswer = answer
            slowUntil = sameAnswers >= JobLooks.eagerLooks ? mono + JobLooks.slowInterval : 0
        }

        /// launchd refused to start the job, and this agent took the state directory again.
        public mutating func refused(at mono: Double) {
            refusals += 1
            pausedUntil = mono + (refusals == 1 ? JobLooks.firstRetryPause : JobLooks.retryPause)
        }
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
    /// The job's process runs: the same `launchctl print` says "state = running"
    /// (`LaunchPolicy.isRunning`). Such a job needs no start, unless whoever read it held the
    /// state directory: the process seen is then one that leaves again (`LaunchPolicy.leaveToJob`).
    public var running: Bool

    public init(file: AgentJobFile?, loaded: Bool, switchedOff: Bool?, running: Bool = false) {
        self.file = file
        self.loaded = loaded
        self.switchedOff = switchedOff
        self.running = running
    }

    /// No job: a Mac the installer has not been run on.
    public static let notInstalled = AgentJob(file: nil, loaded: false, switchedOff: nil)
}
