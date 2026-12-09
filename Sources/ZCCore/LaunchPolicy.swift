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
        job.loaded && jobCanRunTheAgent(job, stateHome: stateHome, homeDirectory: homeDirectory, isExecutable: isExecutable)
    }

    /// The same, loaded or not (0.4.1): the job's file is there and the agent's, its program is
    /// there, it hands its agent this state directory, and launchd's listing says plainly that it
    /// is switched on. A job switched on in Login Items that launchd has not loaded (it loads it
    /// at the next login) is such a job: an agent that runs loads it (`jobStartsTheAgent`). One
    /// whose switch cannot be read is not.
    public static func jobCanRunTheAgent(_ job: AgentJob, stateHome: URL, homeDirectory: String,
                                         isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Bool {
        JobReading(job, stateHome: stateHome, homeDirectory: homeDirectory, isExecutable: isExecutable).canRunTheAgent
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
    ///
    /// 0.4.1: a job launchd has not loaded, whose switch reads plainly as on, is loaded
    /// (`launchctl bootstrap`; `false` when launchd refused), and launchd starts its agent then
    /// (RunAtLoad). Nothing else is ever asked: a job switched off, or whose switch cannot be read,
    /// is left as it is, and nothing here ever switches a job on (`launchctl enable`): that is the
    /// user's choice in Login Items.
    public static func jobStartsTheAgent(_ job: AgentJob, kickstart: () -> Bool, bootstrap: () -> Bool) -> Bool {
        if job.running { return true }
        if job.loaded { return kickstart() }
        if job.file != nil, job.switchedOff == false { return bootstrap() }
        return false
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
                                  kickstart: () -> Bool, bootstrap: () -> Bool,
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
        if jobStartsTheAgent(job, kickstart: kickstart, bootstrap: bootstrap) { return .left(askedForWindow: wish != nil) }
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

    /// The same for each home the job's file is looked for in (0.4.2: the passwd home's and this
    /// process's, `AgentJob.read`): the newest of their files; `nil` without any. A file written
    /// anew in either is newer than any, so the installer's write is seen whichever home it took;
    /// a file removed is seen when it was the newest (one that was not shows at the next slow look).
    /// Homes that are no home (`usableHome`) and the same home twice count once.
    public static func jobFileStamp(homeDirectories: [String?]) -> Double? {
        var seen: Set<String> = []
        var newest: Double?
        for case let home? in homeDirectories.map(usableHome) where seen.insert(home).inserted {
            if let stamp = jobFileStamp(homeDirectory: home) { newest = max(newest ?? stamp, stamp) }
        }
        return newest
    }

    /// When an agent that launchd did not start asks launchd about its job (`AgentService.lookAtJob`).
    /// Each look runs launchctl twice, and such an agent may run for days next to a job that does
    /// not run the agent for it (switched off in Login Items, or set up for another state
    /// directory): the looks come with every look for the helper only while something may be
    /// about to change, and once a minute after that.
    ///
    /// 0.4.1 (U15.1 A): looking and leaving are apart. The looks go on for as long as the agent
    /// runs, also while it may not leave (it holds the apps it stopped itself, or owes an answer),
    /// so that what the window says of the job is current (`JobStanding`). What waits after a
    /// refusal is asking launchd to start the job (`mayStart`), longer each time (`retryPauses`)
    /// and never for good: launchd's answer may change with the next login, an installer run, a
    /// switch in Login Items. Whatever may have changed it (another answer from launchd, the job's
    /// file written anew, the window opened, the user's "Check Again") starts the count afresh.
    public struct JobLooks: Equatable, Sendable {
        /// Looks that may find the same job that does not run the agent, one after the other,
        /// before they slow down: a minute's worth at the pace of the looks for the helper. The
        /// installer loads the job some seconds after the helper's pin file is there, and the copy
        /// that waits for it should leave within one look of it.
        public static let eagerLooks = 12
        /// How long after such a look the next one comes, once they have slowed down.
        public static let slowInterval = 60.0
        /// How long after a start of the job that launchd refused it is asked again: after the
        /// first refusal soon (the installer may have taken the job out of launchd between the look
        /// and the kickstart, and once it has loaded it again it waits some twenty seconds for this
        /// copy to leave), then a minute on, five minutes on, and every fifteen minutes from then on.
        public static let retryPauses: [Double] = [10, 60, 300, 900]
        /// How long a job that launchd has not loaded, and whose switch reads as on, has to be
        /// seen so before this agent loads it (`launchctl bootstrap`). The installer and the
        /// uninstaller take the job out of launchd and put it back themselves, within seconds of
        /// writing its file or switching it on; loaded by this agent in that moment, their own
        /// bootstrap would fail. Counted afresh whenever the job's file is written anew. Not waited
        /// for when the user switched the job on (seen switched off, then on and not loaded) and
        /// its file was written longer than this ago: then no installer is at work (it writes the
        /// file before it switches the job on and loads it), and the plan's check of a switch
        /// turned on again (z3_login_item_again) wants the job running within 90 seconds, of which
        /// a slowed-down look may take 60 (review 0.4.1, finding 3).
        public static let loadSettle = 40.0

        /// What decides whether the job runs the agent, of the last job looked at. Not whether
        /// its process ran at that moment: launchd's agent comes and goes next to this one.
        private struct Answer: Equatable, Sendable {
            var file: AgentJobFile?
            var loaded: Bool
            var switchedOff: Bool?
        }
        private var lastAnswer: Answer?
        /// The answer of the last look, kept when the looks are made eager (unlike `lastAnswer`):
        /// what tells another answer, which forgets the refusals.
        private var previousAnswer: Answer?
        private var sameAnswers = 0
        /// The job's file as it was at the last look for it (`jobFileStamp`); not looked at yet.
        private var fileStamp: Double??
        /// The job's file was written at least `loadSettle` before the last look for it (by the
        /// wall clock): no installer is at work on it.
        private var fileIsOld = false
        private var slowUntil = 0.0
        /// No start is asked of launchd before this awake time (the pause after a refusal).
        private var startPausedUntil = 0.0
        /// A look at the end of that pause, for when the looks have slowed down by then.
        private var retryAt: Double?
        /// Since when the job has been seen switched on and not loaded, one this agent could leave
        /// the agent to: when `loadSettle` began.
        private var notLoadedSince: Double?
        /// One look when `loadSettle` ends, for when the looks have slowed down by then; once, not
        /// at every look from then on (review 0.4.1, finding 2: a job launchd keeps refusing to
        /// load, or one next to an agent that holds its own apps, was looked at every 5 seconds).
        private var settleLookAt: Double?
        /// launchd refused this agent's last start, and the refusals were forgotten for a look now
        /// (`lookNow`) that has not come yet: until launchd answers again, the job still stands
        /// refused (review 0.4.1, finding 4: the window coming to the front said "handing over").
        private var refusalUnanswered = false
        /// Starts launchd refused since the job's answer last changed. Never a reason to stop asking.
        public private(set) var refusals = 0

        public init() {}

        /// Whether a look is due at this awake time.
        public func due(at mono: Double) -> Bool {
            if mono >= slowUntil { return true }
            if let retry = retryAt, mono >= retry { return true }
            if let settled = settleLookAt, mono >= settled { return true }
            return false
        }

        /// Whether launchd refused this agent's last start of the job, and the job's answer has not
        /// changed since: what the job's standing says (`JobStanding.refused`). A look made now
        /// (`lookNow`) asks launchd at once, and the job stands refused until it has answered.
        public var standsRefused: Bool {
            refusals > 0 || refusalUnanswered
        }

        /// Whether launchd may be asked to start the job at this awake time: not within the pause
        /// after a refusal.
        public func mayStart(at mono: Double) -> Bool {
            mono >= startPausedUntil
        }

        /// Whether a job seen switched on and not loaded has been seen so for `loadSettle`.
        public func loadSettled(at mono: Double) -> Bool {
            notLoadedSince.map { mono >= $0 + JobLooks.loadSettle } ?? false
        }

        /// How long this agent waits before it asks launchd again, after the refusals so far.
        public var currentPause: Double? {
            refusals == 0 ? nil : JobLooks.retryPauses[min(refusals, JobLooks.retryPauses.count) - 1]
        }

        /// The system helper was found installed: the installer is at work, and its job for the
        /// agent comes next. Looked at now, and eagerly again. A pause after a refusal stays.
        public mutating func helperAppeared() {
            lookEagerly()
        }

        /// What kept this agent from leaving is over (the apps it held, an answer it owed): the job
        /// is looked at now rather than at the slow pace. A pause after a refusal stays.
        public mutating func freeToLeave() {
            lookEagerly()
        }

        /// The window was opened, or the user asked to check again: looked at now, and launchd may
        /// be asked at once, whatever it refused before.
        public mutating func lookNow() {
            if refusals > 0 { refusalUnanswered = true }
            lookEagerly()
            forgetRefusals()
        }

        /// The job's file as it is now. Written anew, or gone, or there for the first time: the
        /// installer (or the uninstaller) is at work, with the helper in place all along, so no
        /// arrival of the helper tells. Looked at now, and eagerly again: the installer waits
        /// some twenty seconds for a copy that runs from elsewhere to leave the agent to the job.
        /// What launchd refused was refused of another file; and a job not loaded is given its
        /// `loadSettle` again, for the installer to load it itself.
        /// `wall`: the wall-clock time now, which tells how long ago the file was written; without
        /// it the file is never taken for old.
        public mutating func note(fileStamp stamp: Double?, wall: Double? = nil) {
            if let known = fileStamp, known != stamp {
                lookEagerly()
                forgetRefusals()
                refusalUnanswered = false
                notLoadedSince = nil
                settleLookAt = nil
            }
            fileStamp = .some(stamp)
            if let stamp = stamp, let wall = wall { fileIsOld = wall - stamp >= JobLooks.loadSettle } else { fileIsOld = false }
        }

        private mutating func lookEagerly() {
            lastAnswer = nil
            sameAnswers = 0
            slowUntil = 0
        }

        private mutating func forgetRefusals() {
            refusals = 0
            startPausedUntil = 0
            retryAt = nil
        }

        /// A look's answer. `canTakeOver`: the job runs the agent for this state directory, or can
        /// once loaded (`jobCanRunTheAgent`). `waiting`: this agent may not leave yet (it holds the
        /// apps it stopped itself, or owes an answer). A job that can take over from an agent free
        /// to leave is looked at with every look for the helper until this agent has left, unless
        /// launchd refused it: then the pause after the refusal decides when it is asked again. Any
        /// other job is looked at eagerly while its answer is new, then once a minute for as long
        /// as it stays the same. Another answer than the last one (loaded, switched on or off,
        /// another file) forgets what launchd refused.
        public mutating func found(_ job: AgentJob, canTakeOver: Bool, waiting: Bool, at mono: Double) {
            let answer = Answer(file: job.file, loaded: job.loaded, switchedOff: job.switchedOff)
            let changed = previousAnswer != nil && answer != previousAnswer
            // The user switched the job on (Login Items), the same file all along.
            let switchedOn = previousAnswer?.switchedOff == true && previousAnswer?.file == answer.file && answer.switchedOff == false
            previousAnswer = answer
            refusalUnanswered = false
            if changed { forgetRefusals() }
            if let retry = retryAt, mono >= retry { retryAt = nil }
            if let settled = settleLookAt, mono >= settled { settleLookAt = nil }
            if canTakeOver, !job.loaded {
                if switchedOn, fileIsOld {
                    notLoadedSince = mono - JobLooks.loadSettle
                    settleLookAt = nil
                } else if changed || notLoadedSince == nil {
                    notLoadedSince = mono
                    settleLookAt = mono + JobLooks.loadSettle
                }
            } else {
                notLoadedSince = nil
                settleLookAt = nil
            }
            if canTakeOver, !waiting, refusals == 0 { return lookEagerly() }
            sameAnswers = answer == lastAnswer ? sameAnswers + 1 : 1
            lastAnswer = answer
            slowUntil = sameAnswers >= JobLooks.eagerLooks ? mono + JobLooks.slowInterval : 0
        }

        /// launchd refused to start (or load) the job, and this agent took the state directory again.
        public mutating func refused(at mono: Double) {
            refusals += 1
            startPausedUntil = mono + (currentPause ?? 0)
            retryAt = startPausedUntil
        }
    }

    // MARK: Where the job stands (0.4.1, U15.1 A)

    /// Where launchd's job for the agent stands, as this process last measured it: what the
    /// window says about it (`ProtectionSnapshot`, `Advice`), and what the log says when it
    /// changes. Measured, not assumed: up to 0.4.0 the window went by how this process was
    /// started, fixed at its start, and kept asking for a login item that had been switched on.
    public enum JobStanding: String, Equatable, Sendable, CaseIterable {
        /// This process is launchd's agent.
        case isTheJob
        /// The job runs the agent for this state directory, or can once loaded, and this process
        /// leaves it the agent: now, or once nothing holds it here (the apps it stopped itself, an
        /// answer it owes), or once a job not loaded has been seen so for `JobLooks.loadSettle`.
        case handingOver
        /// launchd's listing says the job is switched off ("Allow in the Background" off in Login
        /// Items): the user's choice, which this process never changes.
        case switchedOff
        /// Switched on, and launchd has not loaded it, and this process does not load it.
        case notLoaded
        /// launchd refused to start or load it when this process asked, and nothing has changed
        /// since (it is asked again after a pause).
        case refused
        /// launchd does not have the job, and there is no job file (where launchd, the passwd
        /// database and this process say the home is), or not the agent's, or its program is not
        /// there: the installation is incomplete (0.4.2: never while launchd has the job).
        case noJobFile
        /// Not known: not looked at yet, the switch could not be read, or the job is set up for
        /// another state directory. Nothing is said about it.
        case unknown
    }

    /// One look at the job, reduced to what its standing goes by.
    public struct JobReading: Equatable, Sendable {
        /// The job file is there and is the agent's (`AgentJobFile`).
        public var fileValid: Bool
        /// Its program is there to run.
        public var programExecutable: Bool
        /// It hands its agent this process's state directory.
        public var sameStateDirectory: Bool
        public var loaded: Bool
        /// `nil` when launchd's listing could not be read: never taken for on, nor for off.
        public var switchedOff: Bool?
        public var running: Bool

        public init(fileValid: Bool, programExecutable: Bool, sameStateDirectory: Bool, loaded: Bool, switchedOff: Bool?,
                    running: Bool = false) {
            self.fileValid = fileValid
            self.programExecutable = programExecutable
            self.sameStateDirectory = sameStateDirectory
            self.loaded = loaded
            self.switchedOff = switchedOff
            self.running = running
        }

        public init(_ job: AgentJob, stateHome: URL, homeDirectory: String,
                    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
            fileValid = job.file != nil
            programExecutable = job.file.map { isExecutable($0.program) } ?? false
            sameStateDirectory = job.file.map {
                LaunchPolicy.samePath(Store.defaultHome(environment: $0.environment, homeDirectory: homeDirectory), stateHome)
            } ?? false
            loaded = job.loaded
            switchedOff = job.switchedOff
            running = job.running
        }

        /// Whether the job runs the agent for this state directory, or can once loaded.
        public var canRunTheAgent: Bool {
            fileValid && programExecutable && sameStateDirectory && switchedOff == false
        }
    }

    /// Where the job stands for a process, from its last look at the job (`nil`: none yet).
    /// - Parameters:
    ///   - waitsForItself: this process may not leave yet: it holds the apps it stopped itself, or
    ///     owes an answer.
    ///   - mayHandOver: this process leaves the agent to a job that can take over, once nothing
    ///     holds it here (the system helper is installed, and it is not on its way out).
    ///   - refused: launchd refused this process's last start of the job, and the job's answer has
    ///     not changed since.
    public static func jobStanding(startedByLaunchd: Bool, reading: JobReading?, waitsForItself: Bool, mayHandOver: Bool,
                                   refused: Bool) -> JobStanding {
        if startedByLaunchd { return .isTheJob }
        guard let reading = reading else { return .unknown }
        // 0.4.2: missing only when launchd does not have the job either. A job launchd has whose
        // file was not found where it was looked for (or whose program is gone) is launchd's
        // matter, and nothing is said of it: 0.4.1 asked to put back a job that was there.
        guard reading.fileValid, reading.programExecutable else { return reading.loaded ? .unknown : .noJobFile }
        guard reading.sameStateDirectory else { return .unknown }
        switch reading.switchedOff {
        case nil: return .unknown
        case true?: return .switchedOff
        case false?: break
        }
        if refused { return .refused }
        if reading.loaded || mayHandOver || waitsForItself { return .handingOver }
        return .notLoaded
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
    /// What `launchctl print` said of the job, when launchd has it (0.4.2, `LaunchdJobPrint`).
    /// `nil` when launchd does not have it, or the reading did not ask (a test's job).
    public var printed: LaunchdJobPrint?
    /// Where the file was looked for and what each place gave (0.4.2, `AgentJobFileSearch`); `nil`
    /// when the reading did not look (a test's job).
    public var fileSearch: AgentJobFileSearch?

    public init(file: AgentJobFile?, loaded: Bool, switchedOff: Bool?, running: Bool = false, printed: LaunchdJobPrint? = nil,
                fileSearch: AgentJobFileSearch? = nil) {
        self.file = file
        self.loaded = loaded
        self.switchedOff = switchedOff
        self.running = running
        self.printed = printed
        self.fileSearch = fileSearch
    }

    /// No job: a Mac the installer has not been run on.
    public static let notInstalled = AgentJob(file: nil, loaded: false, switchedOff: nil)
}
