import Foundation

// The 0.3.0 agent as the app runs it (spec v2 §4): the protection loop (`ProtectionAgent`), the
// agent's own fixes, the one-time move from 0.2.x, the restart advice, and the answers to the
// command line. It takes the place of 0.2's `Service` in the app: no app is started with a zone of
// its own any more (no TZ, no __XPC_TZ), and the 0.2 commands that set zones and rules say that
// 0.3.0 sets the system zone itself, and point to the window.
//
// Everything here runs on one thread (the app's main thread). Whatever touches the system is the
// host's (`AgentHost`, the macOS layer): reads, requests, signals, preferences, the window. Every
// completion the host hands back comes back on that same thread; it may come at once.

/// What only the macOS layer can do for the agent.
public protocol AgentHost: AgentRestoreHost {
    /// Both clocks: the wall clock, and awake time (`ProcessInfo.systemUptime`).
    func now() -> AgentTime
    /// Call `AgentService.wake()` at this awake time (a later call replaces an earlier one).
    func scheduleWake(atMono: Double)
    /// One line for the agent's own log (it holds no zone, address, city or node).
    func log(_ line: String)

    // The protection loop. Each completion comes exactly once.
    func readClient(full: Bool, completion: @escaping (ClientObservation) -> Void)
    /// `nil`: the helper did not answer (no connection, a timeout, an answer that could not be read).
    func send(_ request: HelperRequest, completion: @escaping (HelperReply?) -> Void)
    /// An administrative request: the host makes the empty authorisation, sends its external form
    /// with the request and keeps it until the answer (`HelperRequest.admin`).
    func sendAdmin(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void)
    /// Sends a request and waits for the helper's answer on the calling thread, at most `limit`
    /// seconds: for the moment just before the process ends, when a request still waiting on a
    /// queue of this process may never leave it. `true` when the helper answered.
    func sendBeforeExit(_ request: HelperRequest, limit: Double) -> Bool
    /// Whether the system helper is installed: its public pin file (`AgentHelperLink.pinFile`) is
    /// there, root's, and holds a pin, the test the connection to the helper makes. A copy of the
    /// app opened from the download, before any installer ran, finds none. A look that failed for
    /// another reason says `unknown` (`HelperPinRead.installation`), never "not installed".
    func helperInstalled() -> HelperInstallation
    /// launchd's job for the agent as it stands (`AgentJob`: its file, `launchctl print`,
    /// `launchctl print-disabled`), read off the agent's thread. Asked by an agent that launchd
    /// did not start (`AgentService.lookAtJob`).
    func readAgentJob(completion: @escaping (AgentJob) -> Void)
    /// The same reading, here and now, on the caller's thread (two runs of launchctl, each given
    /// up after ten seconds): for "Restore Background Job", which goes by what launchd says at the
    /// click and right after its load, not by a look that may be a minute old (0.4.2).
    func readAgentJobNow() -> AgentJob
    /// Has launchd start its job's agent now (`launchctl kickstart`). `false` when launchd refused.
    func kickstartAgentJob() -> Bool
    /// Has launchd load its job for the agent, from the job's file (`launchctl bootstrap`), for a
    /// job switched on that launchd has not loaded (0.4.1, `LaunchPolicy.jobStartsTheAgent`).
    /// `false` when launchd refused.
    func bootstrapAgentJob() -> Bool
    /// Where this copy of the app runs from (`Bundle.main.bundlePath`): only the installed copy
    /// puts the job back (0.4.2, `AgentJobRestore`).
    var bundlePath: String { get }
    /// The home directory the passwd database gives this user (`getpwuid(getuid())`), where the
    /// installer's job lives; `nil` when it cannot be read.
    var passwdHome: String? { get }
    /// Writes the job's file into `<homeDirectory>/Library/LaunchAgents` as `AgentJobFileWriter`
    /// does, owned by this user (0.4.2). Only when "Restore Background Job" is pressed (a click,
    /// or `debug press`).
    func writeAgentJobFile(_ contents: Data, homeDirectory: String) -> AgentJobFileWriter.Result
    /// Has launchd load the job from this file (`launchctl bootstrap gui/<uid> <path>`, 0.4.2).
    /// `false` when launchd refused.
    func bootstrapAgentJob(path: String) -> Bool
    /// Removes this session's loaded LaunchAgent without deleting its file.
    func bootoutAgentJob() -> Bool
    /// Whether the agent's window is on the screen.
    func windowIsOpen() -> Bool
    /// Ends this process, which has left the agent to launchd's job and holds the state directory
    /// no longer: nothing is saved and nothing is answered any more. With `askedForWindow` the
    /// job's agent is brought to the front first, once it is there. It does not come back on a Mac.
    func leaveToJob(askedForWindow: Bool)
    func fetch(_ request: SyncRequest, completion: @escaping (SyncAnswer) -> Void)
    func readClientConnections(completion: @escaping ([ClientConnection], [String: ClientProxy]) -> Void)
    /// For a VPN with its own daemon, in place of `readClientConnections`: read its status again
    /// and hand back the exit address its daemon stands behind (`DaemonVPNObservation.vouchedExit`
    /// of `DaemonVPNProbe.observe`), `nil` when there is none. A host that does not, never answers.
    func readDaemonExit(clientID: String, completion: @escaping (IPAddress?) -> Void)
    /// The fake-IP probe: one question for a fresh random name to each of the system's DNS servers
    /// on this Mac, or, with none there, to each only while every one is reached through a tunnel
    /// (`DNSProbe.word`), never through the system resolver; with the system's DNS servers read
    /// right before it and right after it (`DNSProbe.reading`).
    func probeDNS(completion: @escaping (DNSProbe.Reading) -> Void)
    func readLocationServices(completion: @escaping (Bool?) -> Void)

    // The agent's own freeze, over its own user's processes only.
    var userID: UInt32 { get }
    /// The process table as the agent reads it, and the pids it shows stopped (or exited). `nil`
    /// when the kernel's list could not be had: never an empty table, which would read as "every
    /// process is gone" (review RT-1).
    func ownProcesses() -> (table: [ProcessEntry], stopped: Set<Int32>)?
    /// What must never be stopped: the agent's own bundle, the running VPN clients' bundles and the
    /// coalitions of their main processes.
    func freezeExclusions() -> (ownBundle: String?, clientBundles: [String], clientCoalitions: Set<UInt64>)
    /// SIGSTOP to each pid, own user's processes only.
    func stopOwn(_ pids: [Int32])
    /// SIGCONT to the process a record names, judged at that moment on what the kernel says about
    /// its pid (`AgentFreezer.continueRecord`), with no table: only while the pid holds the
    /// recorded start time and runs as the agent's own user.
    func continueOwn(_ record: FrozenRecord) -> AgentFreezer.ThawResult

    // Restarts.
    func runningInstances(of apps: [ProtectedApp]) -> [RunningInstance]
    func relaunch(_ apps: [BundleID], completion: @escaping (Bool) -> Void)

    // What 0.2.x left (with `read` and `apply` of `AgentRestoreHost`).
    func installedPath(of bundleID: BundleID) -> String?
    func systemZone() -> ZoneID?
    var userHome: String { get }

    // The window, the menu, the process.
    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void)
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void)
    func windowText(_ request: WindowRequest) -> String
    func pressControl(_ id: String) -> String?
    /// Whether root has switched the test hooks on (`TestHooks`).
    func testHooksEnabled() -> Bool
    func showMenu(holdSeconds: Double)
    /// Ends the process. Called once every answer is written.
    func terminate()
}

public extension AgentHost {
    /// Non-macOS hosts have no LaunchAgent to unload.
    func bootoutAgentJob() -> Bool { true }
}

/// Whether the system helper is installed, as one look at its pin file tells.
public enum HelperInstallation: Equatable, Sendable {
    case installed
    /// The pin file is not there, or it is not one to believe.
    case notInstalled
    /// The look itself failed (no descriptor left, an interrupted call, a disk error): it says
    /// nothing about the helper, and the agent keeps what it knew (`AgentService.lookForHelper`).
    case unknown
}

/// One read of the helper's public pin file, as the macOS layer made it (`HelperClient.pin`). What
/// it means is decided here, once, for the connection to the helper (`requirement`) and for
/// whether the helper counts as installed (`installation`), so that the two cannot drift apart
/// (review INSTALL-3).
public enum HelperPinRead: Equatable, Sendable {
    /// `open` failed, with this `errno`.
    case openFailed(errno: Int32)
    /// The file was opened, and `fstat` or `read` failed, or gave nothing where there was something.
    case unreadable
    /// The file is not one to believe (`AgentHelperLink.pinFileIsTrusted`), or not of a pin's size.
    case untrusted
    /// What the file holds.
    case text(String)

    /// The requirement the connection sets; `nil` whenever the read gave no pin, for whatever
    /// reason: nothing is asked of a helper that cannot be told from other code.
    public var requirement: String? {
        if case .text(let text) = self { return AgentHelperLink.requirement(pinText: text) }
        return nil
    }

    /// "Not installed" only for what a Mac without the helper shows, or one whose pin file is not
    /// the installer's: no file (also no directory to hold it, or a link where the file should
    /// be, which is never followed), a file that fails the trust check, a text that is no pin. Any
    /// other failure is the look's own (`EMFILE`, `EINTR`, `EIO`): the agent lets its own freeze
    /// go when told "not installed", and one failed call must not let the protected apps run.
    public var installation: HelperInstallation {
        switch self {
        case .openFailed(let code): return [ENOENT, ENOTDIR, ELOOP].contains(code) ? .notInstalled : .unknown
        case .unreadable: return .unknown
        case .untrusted: return .notInstalled
        case .text: return requirement == nil ? .notInstalled : .installed
        }
    }
}

/// The helper's self-test as far as the agent can follow it: it asks, the helper runs its
/// read-only checks and answers with its status.
public enum AgentSelfTestRun: Equatable, Sendable {
    case never
    case running
    /// The helper answered, at this time.
    case answered(Timestamp)
    /// It did not answer.
    case failed
}

public final class AgentService {
    public let store: Store
    public let catalog: ZoneCatalog
    public let version: String
    public var language: Language
    public private(set) var agent: ProtectionAgent
    public private(set) var state: AgentState
    public private(set) var environment: EnvironmentState = .never
    /// When the environment check last gave facts (wall clock), for `WindowInput03.environmentAt`.
    public private(set) var environmentAt: Timestamp?
    public private(set) var selfTest: AgentSelfTestRun = .never
    /// The verdicts of the helper's last self-test (`HelperStatus.selfTest`, check name → verdict),
    /// from its answer to the self-test, or from a later status that carries newer ones. Kept here
    /// and not read from the helper's last status: every heartbeat's answer replaces that status,
    /// and a status that does not carry them would leave the window's self-test without a result
    /// five seconds after it came.
    public private(set) var selfTestVerdicts: [String: String] = [:]
    /// The protected apps to restart to show the zone the system has now.
    public private(set) var appsToRestart: [BundleID] = []
    /// Whether the system helper is installed (`AgentHost.helperInstalled`), as the last look
    /// that told found it (one that failed changes nothing: `noteHelper`): at the start, and again
    /// with the helper's status every few seconds, for the app may be installed while it runs.
    /// Until it is, the agent leaves the user's things alone: it neither moves 0.2.x's files (the
    /// installer hands their list to the helper) nor makes its fixes (field review INST-1,
    /// INST-2). For the window, to say that ZoneCloak is not installed.
    public private(set) var helperIsInstalled = false
    /// A read of the client that took this long is worth a line in the log.
    static let slowClientRead: Double = 1
    /// A step of the agent's that took this long is worth one too.
    static let slowStep: Double = 1
    /// Whether a look has told yet whether the helper is installed: before `start` the menu and
    /// the window may already ask, and "not known" is not "not installed". A look that failed
    /// (`HelperInstallation.unknown`) tells nothing: after it, this is as it was.
    private var lookedForHelper = false
    /// The last look for the helper failed: said once in the log, not at every look.
    private var helperLookFailed = false
    /// What the window and the status command say about the installation.
    private var installedAsShown: Bool? { lookedForHelper ? helperIsInstalled : nil }
    /// This agent has left the agent to launchd's job and let go of the state directory
    /// (`lookAtJob`): the process ends, and nothing is read, written or answered any more.
    public private(set) var leftToJob = false
    /// An answer about launchd's job is on its way.
    private var jobLookPending = false
    /// When launchd's job is looked at again, and what launchd said to this agent's kickstarts.
    private var jobLooks = LaunchPolicy.JobLooks()
    /// launchd's job as this agent last looked at it; `nil` before the first look.
    private var lastJob: AgentJob?
    /// What the log last said of where the job's file was found (0.4.2).
    private var lastJobFileSaid: String?
    /// At the last look, this agent could not leave yet (`waitsForItself`).
    private var waitedForItself = false
    /// What the window started and has no answer to yet: an administrator's request (its prompt
    /// may be on the screen), apps that were quit to be opened again, the helper's self-test.
    /// While there is one, this agent does not leave the agent to launchd's job (`mayLeaveToJob`):
    /// the prompt would go with the process, or the apps would stay quit.
    private var windowOperations = 0
    /// Waits on the agent's thread, for the moments of the hand-over to launchd's job that wait
    /// for another process (`LaunchPolicy.leaveToJob`). Replaced in tests.
    var pause: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
    /// When the file of launchd's job was last written (`LaunchPolicy.jobFileStamp`). Replaced in tests.
    /// 0.4.2: in the passwd home too, where the installer writes it (review fix: only this process's
    /// home was watched, while the job's file is looked for in both).
    lazy var jobFileStamp: () -> Double? = { [unowned self] in
        LaunchPolicy.jobFileStamp(homeDirectories: [self.host.passwdHome, self.host.userHome])
    }
    /// Called when what the window and the menu show may have changed.
    public var onChange: (() -> Void)?
    /// The updater (0.4.0), which the macOS layer makes and drives; `zonecloak update` is handed to it.
    public var updates: UpdateCoordinator?

    private unowned let host: AgentHost

    /// The commands of 0.2.x that set zones and rules, which 0.3.0 does not have.
    public static func isRetired(_ command: CLICommand) -> Bool {
        switch command {
        case .setZone, .setRule, .removeRule, .open, .relaunch, .relaunchAll, .cancel, .resume: return true
        default: return false
        }
    }

    /// Where the helper's program is (spec v2 §0): never stopped by the agent's own freeze.
    public static let helperBinary = "/Library/PrivilegedHelperTools/dev.lumen.helper"
    /// How often the agent's own freeze looks for newcomers and for processes let go on.
    static let ownPassInterval: Double = 0.5
    /// How often the agent's fixes are looked at without a reason (the stored cities come back).
    static let fixInterval: Double = 600
    static let restartInterval: Double = 10
    static let environmentLimit: Double = 25
    static let windowLimit: Double = 15
    static let selfTestLimit: Double = 60
    /// How often the agent looks again whether the system helper is installed: as often as it
    /// hears from the helper (`ProtectionAgentTiming.heartbeat`).
    static let helperLookInterval: Double = 5

    // Stepping.
    private var stepping = false
    private var queued: [ProtectionAgentEvent] = []
    /// What the exit check concluded last, as logged (its kind only: never a zone or an address).
    private var loggedExit: String?
    private var agentWake: Double?
    // The agent's own freeze.
    private var ownRules: FreezeRules?
    private var nextOwnPass: Double?
    /// The last pass had no process table: said once in the log, not at every pass.
    private var ownTableMissing = false
    // The fixes and the restart advice.
    private var fixCountry: String?
    private var nextFixCheck: Double
    private var fixesDue = true
    /// When the agent looks again whether the system helper is installed.
    private var nextHelperLook: Double = 0
    /// `restore` took the agent's fixes back: none is made again in this run (the uninstaller
    /// boots the agent out next; a restart of the agent makes them again).
    public private(set) var fixesSuspended = false
    private var nextRestartCheck: Double
    // The command line.
    private var lookDepth = 0
    private var endOwed = false
    private var quitting = false
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiterID = 1
    private var windowRequests = 0

    private struct Waiter {
        var deadline: Double
        var onTimeout: () -> (Int32, String)
        var reply: (Int32, String) -> Void
    }

    public init(store: Store, host: AgentHost, catalog: ZoneCatalog, version: String, language: Language, startedByLaunchd: Bool,
                seed: UInt64) {
        self.store = store
        self.host = host
        self.catalog = catalog
        self.version = version
        self.language = language
        let time = host.now()
        state = store.loadAgentState(now: time.wall)
        agent = ProtectionAgent(version: version, startedByLaunchd: startedByLaunchd, persisted: state.protection, seed: seed, at: time,
                                catalog: catalog, ownFrozen: !state.ownFreeze.records.isEmpty)
        nextFixCheck = time.mono
        nextRestartCheck = time.mono
    }

    // MARK: Starting

    /// Whether the system helper is installed, the move from 0.2.x when it is due (only with the
    /// helper installed), the first step of the loop, and the first look at the inbox.
    public func start() {
        let time = host.now()
        nextHelperLook = time.mono + AgentService.helperLookInterval
        noteHelper(host.helperInstalled(), at: time)
        step(.tick)
        pollInbox()
    }

    /// What a look for the system helper found.
    ///
    /// A look that failed changes nothing: the agent goes by what it knew (second review round).
    /// Told "not installed", it lets go on what it stopped itself, so one call that failed while
    /// the helper is silent would let the protected apps run until the next look. Before any look
    /// has told, nothing is known: the agent is told nothing either, so it holds what an earlier
    /// run stopped and stands in for a silent helper, and nothing of the user's is moved or fixed
    /// until the helper is known to be there.
    private func noteHelper(_ found: HelperInstallation, at time: AgentTime) {
        guard found != .unknown else {
            if !helperLookFailed {
                host.log("whether the system helper is installed could not be read: "
                         + (lookedForHelper ? "ZoneCloak goes by what it knew" : "not known until it can"))
            }
            helperLookFailed = true
            return
        }
        helperLookFailed = false
        let installed = found == .installed
        let first = !lookedForHelper
        guard first || installed != helperIsInstalled else { return }
        lookedForHelper = true
        helperIsInstalled = installed
        // The agent's own freeze goes by it: not installed, it stops nothing in the helper's
        // place, and what it stopped itself, or an earlier run did, goes on at once, as the window
        // says from now on (field review LOCK-5).
        for action in agent.note(helperInstalled: installed, at: time) { carryOut(action) }
        if installed {
            if !first { host.log("the system helper is installed now") }
            // Its job for the agent comes next: looked for now, however slow the looks had become.
            jobLooks.helperAppeared()
            moveFrom02IfDue(time)
            fixesDue = true
        } else {
            host.log(first ? "the system helper is not installed: nothing of 0.2 is moved and no fix is made until it is"
                           : "the system helper is not installed any more: ZoneCloak makes none of its fixes")
        }
    }

    /// The move from 0.2.x, when 0.2.x left its files here. Called only with the system helper
    /// installed: the installer hands the list made here to the helper, and an installer that runs
    /// after a copy was merely opened has to find 0.2.x's files and its login item as they were.
    private func moveFrom02IfDue(_ time: AgentTime) {
        guard AgentMigration.pending(store) else { return }
        let outcome = AgentMigration.run(store, systemZone: host.systemZone(), userHome: host.userHome, catalog: catalog, now: time.wall,
                                         resolvePath: { [host] in host.installedPath(of: $0) }, read: { [host] in host.read($0) },
                                         apply: { [host] in host.apply($0) })
        host.log("\(outcome)")
        // The notes went into the state file; this run's copy has to have them too.
        state.migrationNotes = store.loadAgentState(now: time.wall).migrationNotes
    }

    /// Looks again whether the system helper is installed, at most every few seconds. Installed
    /// while the agent ran: what waited for it (the move from 0.2.x, the fixes) is due now.
    private func lookForHelper(_ time: AgentTime) {
        guard time.mono >= nextHelperLook else { return }
        nextHelperLook = time.mono + AgentService.helperLookInterval
        // After what the helper's arrival makes due: whether launchd's job runs the agent by now.
        defer { lookAtJob(time) }
        let shown = installedAsShown
        noteHelper(host.helperInstalled(), at: time)
        if installedAsShown != shown { onChange?() }
    }

    /// An agent that launchd did not start looks where launchd's job stands, and leaves the agent
    /// to it once it runs one for this state directory (review WINDOW-4): the installer ran while a
    /// copy opened from the download was running, or the job was switched on again in Login Items.
    /// The job is loaded some time after the helper's pin file is there, hence a look with every
    /// look for the helper and not only at its arrival, until the same answer has come for a
    /// minute; from then on once a minute (`LaunchPolicy.JobLooks`: each look runs launchctl twice,
    /// and this agent may run for days next to a job that is switched off).
    ///
    /// 0.4.1 (U15.1 A): looking and leaving are apart. It looks also while it may not leave (it
    /// holds the apps it stopped itself, or owes an answer), so that what the window says of the
    /// job stays current (`jobStanding`); it leaves only as `LaunchPolicy.whileRunning` says, with
    /// every one of its conditions as before.
    private func lookAtJob(_ time: AgentTime) {
        noteJobStanding()
        guard !agent.startedByLaunchd, helperIsInstalled, !leftToJob, !quitting, !jobLookPending else { return }
        // What kept it here is over: the job is looked at now, not at the slow pace.
        let waits = waitsForItself
        if waitedForItself, !waits { jobLooks.freeToLeave() }
        waitedForItself = waits
        // The installer writing the job's file anew is worth a look now, however slow the looks
        // had become: it waits only so long for this copy to leave.
        jobLooks.note(fileStamp: jobFileStamp(), wall: time.wall)
        guard jobLooks.due(at: time.mono) else { return }
        jobLookPending = true
        host.readAgentJob { [weak self] job in
            guard let self = self else { return }
            self.jobLookPending = false
            self.lookedAtJob(job)
        }
    }

    /// This agent may not leave the agent to launchd's job yet, whatever the job does: it holds the
    /// protected apps stopped itself, or owes somebody an answer (`LaunchPolicy.whileRunning`).
    private var waitsForItself: Bool {
        ownRules != nil || !state.ownFreeze.records.isEmpty || owesAnswers
    }

    /// What `LaunchPolicy.whileRunning` says of this agent as it stands, given what the job does.
    private func mayLeaveToJob(jobRunsTheAgent: Bool, windowIsOpen: Bool) -> LaunchPolicy.FirstStart {
        guard !leftToJob, !quitting else { return .runAsAgent }
        return LaunchPolicy.whileRunning(startedByLaunchd: agent.startedByLaunchd, helperInstalled: helperIsInstalled,
                                         jobRunsTheAgent: jobRunsTheAgent,
                                         holdsAppsItself: ownRules != nil || !state.ownFreeze.records.isEmpty,
                                         owesAnswers: owesAnswers, windowIsOpen: windowIsOpen)
    }

    /// Somebody waits for something only this process can give: the command line for an answer,
    /// or the window for the end of what it started (`windowOperations`).
    private var owesAnswers: Bool {
        !waiters.isEmpty || lookDepth > 0 || windowOperations > 0
    }

    /// Something the window started is on its way, until `windowOperationEnded`.
    private func windowOperationBegan() {
        windowOperations += 1
    }

    /// It has its answer. Never below nothing: an answer that came twice must not make the next
    /// operation count for none.
    private func windowOperationEnded() {
        windowOperations = max(0, windowOperations - 1)
    }

    /// Where launchd's job stands for this agent, from its last look (`LaunchPolicy.jobStanding`),
    /// handed to the protection loop (what the window says goes by it) and written to the log
    /// whenever it changes: its name only, no path.
    private func noteJobStanding() {
        let standing = jobStanding(of: lastJob)
        guard agent.note(jobStanding: standing) else { return }
        host.log("launchd's job for the agent: \(standing.rawValue)")
        onChange?()
    }

    /// Where launchd's job stands for this agent by one reading of it (`nil`: none yet).
    private func jobStanding(of job: AgentJob?) -> LaunchPolicy.JobStanding {
        let reading = job.map { LaunchPolicy.JobReading($0, stateHome: store.home, homeDirectory: host.userHome) }
        return LaunchPolicy.jobStanding(startedByLaunchd: agent.startedByLaunchd, reading: reading, waitsForItself: waitsForItself,
                                        mayHandOver: helperIsInstalled && !quitting && !leftToJob,
                                        refused: jobLooks.standsRefused)
    }

    /// Where launchd's job stands, as this agent last measured it.
    public var jobStanding: LaunchPolicy.JobStanding { agent.jobStanding }

    /// Whether this copy could put launchd's job back at all (`AgentJobRestore.couldRestore`): the
    /// window offers "Restore Background Job" only then (`WindowInput03.jobRestorable`).
    public var agentJobRestorable: Bool {
        AgentJobRestore.couldRestore(bundlePath: host.bundlePath, helperInstalled: helperIsInstalled)
    }

    /// The window was opened (0.4.1): what it says of launchd's job is looked at again now, and
    /// launchd may be asked at once, whatever it refused before.
    public func windowShown() {
        lookAtJobNow()
    }

    /// The user asked to check launchd's job again ("Check Again", `WindowEffect.checkAgentJob`).
    public func checkAgentJobAgain() {
        lookAtJobNow()
    }

    /// The user asked to put launchd's job back ("Restore Background Job", 0.4.2,
    /// `WindowEffect.restoreAgentJob`): when this is the installed copy with the helper installed,
    /// and the job is missing as launchd says it right now (asked again here: the last look may be
    /// a minute old, and the installer may have run since), the file goes back exactly as the
    /// installer writes it, for this state directory, into the passwd home; launchd loads it when
    /// its switch, read with it, reads plainly as on; it counts as loaded only when launchd has the
    /// job right after. The job is looked at again at once in every case but a refusal of this
    /// copy (`lookAtJob`: the hand-over as from any copy). Only when the button is pressed (a
    /// click, or `debug press`), never by itself. The log says what came of it, by labels.
    @discardableResult
    public func restoreAgentJob() -> AgentJobRestore.Outcome {
        var refusal: AgentJobRestore.Refusal? = leftToJob || quitting ? .jobNotMissing
            : AgentJobRestore.refusal(bundlePath: host.bundlePath, helperInstalled: helperIsInstalled, standing: jobStanding,
                                      startedByLaunchd: agent.startedByLaunchd)
        // launchd, asked again right before anything is written: a job it has now (or a file found
        // now) is not rewritten on the strength of an older look; it is only looked at again.
        var now: AgentJob?
        if refusal == nil {
            let fresh = host.readAgentJobNow()
            now = fresh
            if jobStanding(of: fresh) != .noJobFile { refusal = .jobNotMissing }
        }
        let passwdHome = LaunchPolicy.usableHome(host.passwdHome)
        let contents = AgentJobFile.render(program: AgentJobRestore.program,
                                           zcHome: AgentJobRestore.zcHome(stateHome: store.home, passwdHome: passwdHome))
        let outcome: AgentJobRestore.Outcome
        if refusal == nil, passwdHome == nil {
            // No home to write into (none, or "/", which is every user's: the installer refuses it too).
            outcome = .notWritten(.noHome)
        } else {
            outcome = AgentJobRestore.perform(refusal: refusal, contents: contents, switchedOff: now?.switchedOff,
                                              write: { [host] in host.writeAgentJobFile($0, homeDirectory: passwdHome ?? "") },
                                              bootstrap: { [host] in host.bootstrapAgentJob(path: $0) },
                                              launchdHasIt: { [host] in host.readAgentJobNow().loaded })
        }
        host.log("restoring launchd's job for the agent: \(outcome.logText)")
        if now != nil { lookAtJobNow() }
        return outcome
    }

    private func lookAtJobNow() {
        guard !agent.startedByLaunchd, !leftToJob, !quitting else { return }
        jobLooks.lookNow()
        // With the next step, as with every look for the helper: never from inside the caller.
        nextHelperLook = min(nextHelperLook, host.now().mono)
        host.scheduleWake(atMono: host.now().mono)
    }

    /// What a look at launchd's job found: where the job stands, and whether this agent leaves the
    /// agent to it now. It does when the job runs one for this state directory, or can once loaded
    /// and has been seen so for `LaunchPolicy.JobLooks.loadSettle`; when launchd is not within the
    /// pause after a refusal; and when `LaunchPolicy.whileRunning` lets it. The state goes to disk
    /// for the job's agent, then the hand-over as at a start (`LaunchPolicy.leaveToJob`), and the
    /// host ends the process. Should launchd refuse, this agent goes on as before and asks again
    /// after a pause, longer each time and never for good (`LaunchPolicy.JobLooks`): the refusal
    /// may be of that moment, the installer taking the job out of launchd between the look and the
    /// kickstart.
    ///
    /// This agent held the state directory while the job was read, so a job seen running is not
    /// taken at its word (`heldAtTheRead`).
    private func lookedAtJob(_ job: AgentJob) {
        guard !leftToJob, !quitting else { return }
        let mono = host.now().mono
        lastJob = job
        // Where the file was found, or why at no place (0.4.2): once per change, labels and errno only.
        if let search = job.fileSearch {
            let said = "launchd \(job.loaded ? "has" : "does not have") the job; its file: " + search.summary
            if said != lastJobFileSaid {
                lastJobFileSaid = said
                host.log("launchd's job for the agent, as looked at: \(said)")
            }
        }
        let canTakeOver = LaunchPolicy.jobCanRunTheAgent(job, stateHome: store.home, homeDirectory: host.userHome)
        jobLooks.found(job, canTakeOver: canTakeOver, waiting: waitsForItself, at: mono)
        defer { noteJobStanding() }
        let startable = canTakeOver && jobLooks.mayStart(at: mono) && (job.loaded || jobLooks.loadSettled(at: mono))
        guard case .leaveToJob(let askForWindow) = mayLeaveToJob(jobRunsTheAgent: startable, windowIsOpen: host.windowIsOpen()),
              save() else { return }
        let leaving = LaunchPolicy.leaveToJob(store: store, job: job, askForWindow: askForWindow, origin: .plain, heldAtTheRead: true,
                                              kickstart: { [host] in host.kickstartAgentJob() },
                                              bootstrap: { [host] in host.bootstrapAgentJob() },
                                              now: { [host] in host.now().wall }, sleep: pause)
        switch leaving {
        case .stays:
            jobLooks.refused(at: host.now().mono)
            let pause = Int(jobLooks.currentPause ?? 0)
            host.log("launchd did not " + (job.loaded ? "start" : "load") + " its job: this process stays the agent, and asks again in \(pause) s")
        case .left(let asked):
            stopForGood()
            host.log((job.loaded ? "launchd's job runs the agent for this state directory now"
                                 : "launchd's job was switched on but not loaded, and is loaded now")
                     + ": this process leaves" + (asked ? ", and asks it for its window" : ""))
            host.leaveToJob(askedForWindow: asked)
        case .lost(_, let asked):
            stopForGood()
            host.log("launchd did not start its job, and the state directory went to another agent: this process leaves")
            host.leaveToJob(askedForWindow: asked)
        }
    }

    /// After the state directory was let go for good: nothing is stepped, read from the inbox,
    /// fixed or saved any more, whatever still runs before the host has ended the process.
    private func stopForGood() {
        leftToJob = true
        fixesSuspended = true
        queued.removeAll()
    }

    // MARK: The loop

    /// The host's timer fired.
    public func wake() {
        step(.tick)
        expireWaiters()
    }

    /// Something the system reported: a network change, a wake, an app that started, the session
    /// ending or going on.
    public func notice(_ event: ProtectionAgentEvent) {
        step(event)
    }

    /// The protection as the window shows it.
    public var snapshot: ProtectionSnapshot {
        agent.snapshot(at: host.now(), appsToRestart: appsToRestart, helperInstalled: installedAsShown)
    }

    func step(_ event: ProtectionAgentEvent) {
        // Left to launchd's job: the state directory is another agent's.
        guard !leftToJob else { return }
        queued.append(event)
        guard !stepping else { return }
        stepping = true
        defer { stepping = false }
        while !queued.isEmpty, !leftToJob {
            let next = queued.removeFirst()
            let time = host.now()
            let actions = agent.handle(next, at: time)
            for action in actions { carryOut(action) }
            afterStep(host.now())
            // The steps run one after the other on the main thread: one that takes long keeps
            // every answer behind it waiting, and a new node or a drop is acted on that much
            // later. Said in the log, with the kind of event and nothing of what it carried.
            let took = host.now().mono - time.mono
            if took >= AgentService.slowStep {
                host.log("a step took \(String(format: "%.1f", took)) s (\(AgentService.kind(of: next)))")
            }
        }
    }

    /// The first word of an event's description: what kind it was, without what it carried.
    static func kind(of event: ProtectionAgentEvent) -> String {
        String(String(describing: event).prefix { $0.isLetter })
    }

    private func carryOut(_ action: ProtectionAgentAction) {
        switch action {
        case .readClient(let full):
            // A read that takes long keeps the next one waiting (one at a time), and a new node is
            // seen that much later: said in the log, with nothing of what was read.
            let began = host.now().mono
            host.readClient(full: full) { [weak self] observation in
                guard let self = self else { return }
                let took = self.host.now().mono - began
                if took >= AgentService.slowClientRead {
                    self.host.log("\(full ? "discovering" : "reading") the client took \(String(format: "%.1f", took)) s")
                }
                self.step(.clientRead(observation, full: full))
            }
        case .send(let request):
            host.send(request) { [weak self] reply in
                // A status that carries self-test verdicts has the helper's latest ones.
                if case .status(let status)? = reply, let verdicts = status.selfTest { self?.selfTestVerdicts = verdicts }
                self?.step(reply.map { .helperAnswered(request, $0) } ?? .helperFailed(request))
            }
        case .exitRequest(let request):
            host.fetch(request) { [weak self] answer in self?.step(.exitAnswer(requestID: request.id, result: answer)) }
        case .readClientConnections:
            // A VPN with its own daemon lists no connections: its own word on its exit is asked for.
            if let daemon = agent.client?.daemonVPN {
                host.readDaemonExit(clientID: daemon.clientID) { [weak self] address in self?.step(.daemonExit(address)) }
                return
            }
            host.readClientConnections { [weak self] connections, proxies in
                self?.step(.clientConnections(connections, proxies: proxies))
            }
        case .probeDNS:
            host.probeDNS { [weak self] reading in self?.step(.dnsProbed(reading.fakeIP, under: reading.servers)) }
        case .readLocationServices:
            host.readLocationServices { [weak self] value in self?.step(.locationServices(value)) }
        case .persist:
            state.protection = agent.persisted
            save()
        case .freezeOwn(let apps):
            let exclusions = host.freezeExclusions()
            ownRules = AgentFreezer.rules(apps: apps, ownUID: host.userID, ownBundle: exclusions.ownBundle,
                                          helperBinary: AgentService.helperBinary, clientBundles: exclusions.clientBundles,
                                          clientCoalitions: exclusions.clientCoalitions)
            host.log("the system helper does not answer: ZoneCloak freezes the protected apps itself")
            ownPass()
        case .thawOwn:
            thawOwn()
        case .releaseOwn:
            endOwnPasses()
            state.ownFreeze.release()
            save()
            host.log("the system helper answers again and holds the protected apps")
        case .changed:
            onChange?()
        case .wake(let at):
            agentWake = at
        }
    }

    /// After each step: the accepted zone, the fixes, the restart advice, the own freeze's pass,
    /// and the next wake-up.
    private func afterStep(_ time: AgentTime) {
        // The exit check's conclusions, by kind: why the exit is not confirmed shows in the log
        // ("failed (noAgreement)": the location services did not agree on a zone).
        let exit = "\(agent.exit.status)"
        if exit != loggedExit {
            loggedExit = exit
            host.log("the exit check: \(exit)")
        }
        if let helper = agent.helper, agent.helperReachable(at: time) {
            settleNewFixesOffer(helper)
            let before = state.acceptedZoneDigest
            state.note(acceptedZone: helper.acceptedZone, at: time.wall)
            if state.acceptedZoneDigest != before {
                save()
                // The system writes the stored city again when the zone changes: look now.
                fixesDue = true
                nextRestartCheck = time.mono
            }
        }
        checkFixes(time)
        checkRestarts(time)
        if let due = nextOwnPass, time.mono >= due { ownPass() }
        var times = [agentWake, nextOwnPass, nextFixCheck, nextRestartCheck].compactMap { $0 }
        times += waiters.values.map(\.deadline)
        if let next = times.filter(\.isFinite).min() { host.scheduleWake(atMono: max(next, time.mono)) }
    }

    // MARK: The agent's own freeze

    private func ownPass() {
        guard let rules = ownRules else { return }
        defer { nextOwnPass = host.now().mono + AgentService.ownPassInterval }
        var freezer = state.ownFreeze
        // Without the process table (or with one that lists no process at all) nothing is
        // planned, no record is dropped and agent.json is not written: a table read as empty would
        // forget every process stopped. The next pass tries again (review RT-1).
        guard let found = host.ownProcesses(), let stop = freezer.pass(found.table, stopped: found.stopped, rules: rules) else {
            if !ownTableMissing { host.log("the process table could not be read: the own freeze stopped nothing and forgot nothing") }
            ownTableMissing = true
            return
        }
        ownTableMissing = false
        if freezer != state.ownFreeze {
            let saved = state.ownFreeze
            state.ownFreeze = freezer
            // Record before write: a process is stopped only once a thaw can find it again. A
            // record that could not be written is not kept in memory either: the next pass would
            // find nothing new to write and stop the process with no record of it on disk.
            guard save() else {
                state.ownFreeze = saved
                return
            }
        }
        if !stop.isEmpty { host.stopOwn(stop) }
    }

    /// An own freeze is over, by a thaw or by leaving the processes to the helper: no pass is made
    /// any more, and the next own freeze starts afresh. That includes the log's "the process table
    /// could not be read", said once per own freeze: left set by a freeze that ended with the
    /// helper taking over, the next one would stop nothing and not say so (review BRANCH-RUNTIME-2).
    private func endOwnPasses() {
        ownRules = nil
        nextOwnPass = nil
        ownTableMissing = false
    }

    /// Lets go on what the agent stopped itself. No table is read: the host looks at each recorded
    /// pid at the moment of its SIGCONT (`AgentFreezer.continueRecord`), so a table that could not
    /// be read cannot make the thaw continue nothing and forget every record (review RT-1). A record
    /// leaves the disk only after its signal, and only once handled; one whose pid could not be
    /// looked at stays on disk for the next run, which starts with the freeze held and lets it go
    /// on, or leaves it to the helper, once the helper answers.
    private func thawOwn() {
        endOwnPasses()
        guard !state.ownFreeze.records.isEmpty else { return }
        var freezer = state.ownFreeze
        let done = freezer.thaw { host.continueOwn($0) }
        if freezer != state.ownFreeze {
            state.ownFreeze = freezer
            save()
        }
        host.log("ZoneCloak let \(done.continued) processes it had stopped itself go on"
                 + (done.kept > 0 ? "; \(done.kept) could not be looked at and stay on record for the next run" : ""))
    }

    // MARK: The agent's fixes

    private func checkFixes(_ time: AgentTime) {
        // With the helper's status: whether it is installed decides whether there are fixes at all.
        lookForHelper(time)
        guard !fixesSuspended else {
            // No check is due any more: nothing to wake up for.
            nextFixCheck = .infinity
            return
        }
        // Without the system helper (a copy opened from the download, before any installer ran)
        // the user's settings stay as they are: no stored city is removed, no region format set.
        // The check is due again once the helper is there (`lookForHelper`).
        guard helperIsInstalled else {
            nextFixCheck = .infinity
            return
        }
        let country = agent.confirmedExitCountry(at: time)
        let countryChanged = country != nil && country != fixCountry
        guard fixesDue || countryChanged || time.mono >= nextFixCheck else { return }
        fixesDue = false
        if country != nil { fixCountry = country }
        nextFixCheck = time.mono + AgentService.fixInterval
        let facts = host.readAgentFixFacts()
        let steps = AgentFixes.plan(facts: facts, state: state.fixes, exitCountry: country)
        var applied: [FixStep] = []
        if !steps.isEmpty {
            // Record before write: the originals are on disk before anything is changed (not a
            // stored city's, which names the home: AgentFixes.keepsOriginal).
            state.fixes.recordBeforeWrite(steps, at: time.wall)
            guard save() else { return }
            applied = steps.filter { host.applyAgentFix($0) }
            host.log("own fixes: \(applied.count) of \(steps.count) changes made")
        }
        let next = AgentFixes.settle(state.fixes, steps: steps, applied: applied, facts: facts, exitCountry: country)
        if next != state.fixes {
            state.fixes = next
            save()
            onChange?()
        }
    }

    // MARK: Restarts

    private func checkRestarts(_ time: AgentTime) {
        guard time.mono >= nextRestartCheck else { return }
        nextRestartCheck = time.mono + AgentService.restartInterval
        let apps = agent.helper?.protectedApps ?? agent.persisted.protectedApps
        let found = apps.isEmpty ? [] : RestartNeeds.apps(host.runningInstances(of: apps), protected: apps,
                                                          zoneChangedAt: state.zoneChangedAt, firstSwitchAt: state.firstSwitchAt)
        if found != appsToRestart {
            appsToRestart = found
            onChange?()
        }
    }

    // MARK: What the window asks for

    /// A request that needs an administrator (`WindowEffect.adminRequest`). Following again
    /// (`manualZone(nil)`) that went through is measured at once: following resumes on both sides.
    public func admin(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void) {
        host.log("asking the system helper, with an administrator: \(request)")
        windowOperationBegan()
        host.sendAdmin(request) { [weak self] reply in
            guard let self = self else { return }
            self.windowOperationEnded()
            if reply == .accepted, case .manualZone(nil) = request { self.step(.manualCheck) }
            // Whatever the answer: a request the helper carried out after all (an approval that
            // came late) shows at once (field review W6).
            self.refreshStatus()
            completion(reply)
        }
    }

    /// The saved Wi‑Fi networks as the helper reads them (0.4.5, `HelperRequest.listSavedWiFi`):
    /// for the window's forget list only, never logged or kept; `nil` when the helper did not
    /// answer with a list.
    public func listSavedWiFi(completion: @escaping ([SavedWiFiNetwork]?) -> Void) {
        windowOperationBegan()
        host.send(.listSavedWiFi) { [weak self] reply in
            self?.windowOperationEnded()
            if case .savedWiFi(let networks)? = reply { completion(networks) } else { completion(nil) }
        }
    }

    /// The helper's read-only self-test.
    public func runSelfTest(completion: @escaping (Bool) -> Void) {
        guard selfTest != .running else { return completion(false) }
        selfTest = .running
        onChange?()
        windowOperationBegan()
        host.send(.selfTest) { [weak self] reply in
            guard let self = self else { return }
            self.windowOperationEnded()
            if let reply = reply {
                // The answer to this self-test: its verdicts, or none (a result the agent cannot read).
                if case .status(let status) = reply { self.selfTestVerdicts = status.selfTest ?? [:] } else { self.selfTestVerdicts = [:] }
                self.step(.helperAnswered(.selfTest, reply))
                self.selfTest = .answered(self.host.now().wall)
            } else {
                self.selfTest = .failed
            }
            self.onChange?()
            completion(reply != nil)
        }
    }

    /// Measure the exit now.
    public func checkExit() {
        step(.manualCheck)
    }

    /// Quit these apps normally and open them again (no zone is handed to them).
    public func relaunch(_ apps: [BundleID], completion: @escaping (Bool) -> Void) {
        windowOperationBegan()
        host.relaunch(apps) { [weak self] done in
            self?.windowOperationEnded()
            self?.nextRestartCheck = 0
            self?.step(.tick)
            completion(done)
        }
    }

    /// When the helper's self-test last gave an answer (wall clock), for `WindowInput03.selfTestAt`.
    public var selfTestAt: Timestamp? {
        if case .answered(let at) = selfTest { return at }
        return nil
    }

    /// The user's switches for what the agent does by itself (`WindowEffect.setAutomation`), kept
    /// in the agent's state from now on.
    public func setAutomation(_ settings: AutomationSettings) {
        // The switches this version shows; what a later version wrote next to them stays.
        var settings = settings
        settings.unknownFields = state.automation.unknownFields
        guard settings != state.automation else { return }
        state.automation = settings
        save()
        onChange?()
    }

    /// How ZoneCloak looks (`WindowEffect.setAppearance`, 0.4.4), kept in the agent's state from
    /// now on. What a later version wrote next to it stays.
    public func setAppearance(_ appearance: AppearanceChoice) {
        guard appearance != state.display.appearance || state.display.unknownAppearance != nil else { return }
        state.display.appearance = appearance
        save()
        onChange?()
    }

    /// The country of the VPN location as the agent confirmed it now (`confirmedExitCountry`),
    /// two capital letters; `nil` while there is none. The leak test compares what points at the
    /// real country with it (0.4.4).
    public var exitCountry: String? { agent.confirmedExitCountry(at: host.now()) }

    /// What the restart plan remembers (`RestartPolicy.plan`), kept with the agent's state when it
    /// changed: an app is restarted by itself at most once per zone change, also across runs.
    public func noteRestarts(_ memory: RestartMemory) {
        guard memory != state.restarts else { return }
        state.restarts = memory
        save()
    }

    /// The fixes the offer of 0.4.5's new fixes turns on: those on by default for a fresh install,
    /// never the opt-in lease pin (`WindowModel.Page.offeredFixes` is the same set).
    static let offeredFixes: Set<FixID> = Set(HelperFixes.recommendedNew.filter(HelperFixes.defaultFixes.contains))

    /// The offer is for a Mac updated from 0.4.4 only, and is asked once. Once the helper's status
    /// has had one of the fixes it turns on (a fresh install from the start; an updated Mac once the
    /// offer was taken, from the offer or a row), it is settled for good, as "Not Now" settles it:
    /// a fix turned off later (from its row, by restoring everything, from the command line) is
    /// gone from the status as one never turned on is, and must not be offered back.
    private func settleNewFixesOffer(_ helper: HelperStatus) {
        guard !state.newFixesDeclined else { return }
        guard helper.fixes.contains(where: { AgentService.offeredFixes.contains($0.key) && $0.value != .notWanted }) else { return }
        state.newFixesDeclined = true
        save()
        onChange?()
    }

    /// "Not Now" on the offer of 0.4.5's new fixes: kept, and not offered again.
    public func declineNewFixes() {
        guard !state.newFixesDeclined else { return }
        state.newFixesDeclined = true
        save()
        onChange?()
    }

    public func dismissMigrationNotes() {
        guard !state.migrationNotes.isEmpty else { return }
        state.migrationNotes = []
        save()
        onChange?()
    }

    private func refreshStatus() {
        host.send(.status) { [weak self] reply in
            guard let reply = reply else { return }
            self?.step(.helperAnswered(.status, reply))
        }
    }

    // MARK: The command line

    /// Carries out a command from the window, as the command line would, with its answer.
    public func perform(_ command: CLICommand, reply: @escaping (Int32, String) -> Void) {
        do {
            try CLIProtocol.check(command)
        } catch {
            return reply(CLIExit.usage, Strings.text(.cliInvalidRequest, language, ["reason": "\(error)"]))
        }
        windowRequests += 1
        handle(CLIRequest(id: "window-\(windowRequests)", createdAt: host.now().wall, command: command)) { reply($0.exitCode, $0.output) }
    }

    /// Takes every request waiting in the inbox and answers it, or starts answering it.
    public func pollInbox() {
        // Left to launchd's job: what waits in the inbox is for its agent.
        guard !leftToJob else { return }
        lookDepth += 1
        defer {
            lookDepth -= 1
            if lookDepth == 0, endOwed {
                endOwed = false
                host.terminate()
            }
        }
        // The state directory was removed (the uninstaller): this instance leaves.
        if store.lostTheLockFile {
            if !quitting { beginQuit(handover: false) {} }
            return
        }
        let now = host.now().wall
        let found = store.takeRequests(now: now)
        for rejected in found.rejected {
            host.log("inbox: dropped \(rejected.fileName): \(rejected.reason)")
            if let id = rejected.id {
                send(CLIResponse(id: id, exitCode: CLIExit.usage, output: Strings.text(.cliInvalidRequest, language, ["reason": rejected.reason])))
            }
        }
        // Quits last: what arrived in the same look is answered before the agent leaves.
        func isQuit(_ request: CLIRequest) -> Bool { if case .quit = request.command { return true } else { return false } }
        for request in found.requests.filter({ !isQuit($0) }) + found.requests.filter(isQuit) {
            handle(request) { [weak self] response in self?.send(response) }
        }
        store.sweepOutbox(now: now)
    }

    private func send(_ response: CLIResponse) {
        do { try store.respond(response) } catch { host.log("an answer could not be written to the outbox") }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public func handle(_ request: CLIRequest, reply: @escaping (CLIResponse) -> Void) {
        let id = request.id
        func answer(_ code: Int32, _ text: String) { reply(CLIResponse(id: id, exitCode: code, output: text)) }
        func say(_ key: AgentTextKey, _ parameters: [String: String] = [:]) -> String { AgentText.text(key, language, parameters) }
        if quitting {
            if case .quit = request.command { answer(CLIExit.ok, Strings.text(.cliQuitting, language)) } else {
                answer(CLIExit.error, Strings.text(.cliShuttingDown, language))
            }
            return
        }
        if AgentService.isRetired(request.command) { return answer(CLIExit.refused, say(.retired)) }

        switch request.command {
        case .version:
            answer(CLIExit.ok, version)
        case .status(let json):
            answer(CLIExit.ok, json ? statusJSON() : statusText())
        case .setEnabled:
            answer(CLIExit.refused, say(.needsAdministrator))
        case .setStartAtLogin(let on):
            guard !on else { return answer(CLIExit.refused, say(.autostartLaunchAgent)) }
            // 0.3.0 starts as a LaunchAgent; what can be switched off here is 0.2's login item.
            guard host.read(.loginItem) == .bool(true) else { return answer(CLIExit.ok, say(.autostartNothing)) }
            if host.apply(.restore(.loginItem, nil)) { answer(CLIExit.ok, say(.autostartOldItemRemoved)) } else {
                answer(CLIExit.error, say(.autostartFailed))
            }
        case .restore:
            fixesSuspended = true
            let result = AgentService.restore(store: store, state: &state, host: host, language: language, now: host.now().wall)
            answer(result.clean ? CLIExit.ok : CLIExit.conflicts, result.text)
        case .doctor:
            let waiter = wait(seconds: AgentService.selfTestLimit, onTimeout: { [weak self] in
                (CLIExit.timeout, self.map { AgentText.text(.doctorHelperSilent, $0.language) } ?? "")
            }, reply: answer)
            runSelfTest { [weak self] answered in
                guard let self = self else { return }
                self.resolve(waiter, answered ? (CLIExit.ok, AgentText.text(.doctorHelperAnswered, self.language))
                             : (CLIExit.error, AgentText.text(.doctorHelperSilent, self.language)))
            }
        case .environment(let json):
            let first = environment != .running
            let waiter = wait(seconds: AgentService.environmentLimit, onTimeout: { [weak self] in
                let text = self.map { Strings.text(.cliEnvironmentUnavailable, $0.language) } ?? ""
                if first, self?.environment == .running {
                    self?.environment = .failed(text)
                    self?.onChange?()
                }
                return (CLIExit.timeout, text)
            }, reply: answer)
            if first {
                environment = .running
                onChange?()
            }
            host.environmentFacts { [weak self] read in
                guard let self = self else { return }
                // 0.4.5: the helper's fixes in effect and the router's answer, as its status gave them.
                let facts = EnvironmentCheck.addHelper(self.agent.helper, to: read)
                if first {
                    self.environment = .finished(facts)
                    self.environmentAt = self.host.now().wall
                    self.onChange?()
                }
                // Judged against the zone the helper set, the target the system zone should have.
                let lines = EnvironmentCheck.assess(facts, target: self.agent.helper?.acceptedZone, exitCountry: self.exitCountry,
                                                    regionFix: self.agent.helper?.fixes[.deviceRegionFollowsExit],
                                                    language: self.language)
                self.resolve(waiter, (CLIExit.ok, json ? EnvironmentCheck.json(lines, version: self.version, os: facts.os)
                                                    : EnvironmentCheck.render(lines, version: self.version, os: facts.os,
                                                                              language: self.language)))
            }
        case .showWindow(let page):
            showWindow(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }), reply: answer)
        case .debugWindow(let page, let sample, let language, let dark, let close):
            showWindow(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }, sample: sample,
                                     language: language.flatMap { WindowLanguageName.all[$0] }, dark: dark, close: close, wantsFacts: true),
                       reply: answer)
        case .debugAbout(let language, let dark, let close):
            showWindow(WindowRequest(language: language.flatMap { WindowLanguageName.all[$0] }, dark: dark, close: close, wantsFacts: true,
                                     about: true),
                       reply: answer)
        case .debugDump(let page, let sample, let language):
            answer(CLIExit.ok, host.windowText(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }, sample: sample,
                                                             language: language.flatMap { WindowLanguageName.all[$0] })))
        case .debugPress(let control):
            if let why = host.pressControl(control) { answer(CLIExit.error, why) } else { answer(CLIExit.ok, "pressed") }
        case .debugSession(let ending):
            // The same path as the system's announcement (AppDelegate's observers), without the
            // request to quit that follows a real one. It lets the protected apps run, so it is a
            // test hook only root can switch on.
            guard host.testHooksEnabled() else { return answer(CLIExit.refused, "the test hooks are off") }
            notice(ending ? .sessionEnding : .sessionResumed)
            answer(CLIExit.ok, ending ? "session ending" : "session resumed")
        case .debugShowMenu(let hold):
            host.showMenu(holdSeconds: hold)
            answer(CLIExit.ok, "")
        case .quit(let handover):
            if handover {
                beginQuit(handover: true) { [weak self] in
                    answer(CLIExit.ok, self.map { Strings.text(.cliQuitting, $0.language) } ?? "")
                }
            } else {
                quitForThisSession(answer: answer)
            }
        case .setZone, .setRule, .removeRule, .open, .relaunch, .relaunchAll, .cancel, .resume:
            answer(CLIExit.refused, say(.retired))
        case .update(let verb):
            let told = UpdateCoordinator.command(verb, of: updates, language: language)
            answer(told.exitCode, told.output)
        }
    }

    private func showWindow(_ request: WindowRequest, reply: @escaping (Int32, String) -> Void) {
        let waiter = wait(seconds: AgentService.windowLimit, onTimeout: { (CLIExit.timeout, "the window did not answer") }, reply: reply)
        host.showWindow(request) { [weak self] facts in self?.resolve(waiter, (CLIExit.ok, facts)) }
    }

    /// A normal quit must not leave the helper protecting apps without its heartbeat, and a
    /// LaunchAgent with KeepAlive would otherwise start this process again immediately. Turn the
    /// helper's protection off with fresh administrator authorization, unload this session's job,
    /// then leave. The job file remains so a manual launch or the next login can start ZoneCloak.
    /// Installer handovers use the separate `handover` path and keep protection in place.
    public func quitForThisSession(answer: @escaping (Int32, String) -> Void) {
        func finish() {
            guard !self.agent.startedByLaunchd || self.host.bootoutAgentJob() else {
                answer(CLIExit.error, Strings.text(.cliQuitStopFailed, self.language))
                return
            }
            self.beginQuit(handover: false) {
                answer(CLIExit.ok, Strings.text(.cliQuitting, self.language))
            }
        }

        // A failed/unknown installation check is not proof that no helper is protecting apps.
        // Ask it directly unless a completed look established that no helper is installed.
        if lookedForHelper && !helperIsInstalled { finish(); return }
        if agent.helper?.enabled == false { finish(); return }
        admin(.setEnabled(false)) { reply in
            switch reply {
            case .accepted?: finish()
            case .needsAdmin?: answer(CLIExit.refused, Strings.text(.msgNotAuthorized, self.language))
            case .refused?: answer(CLIExit.refused, Strings.text(.msgRefused, self.language))
            case nil: answer(CLIExit.error, Strings.text(.msgUnreachable, self.language))
            default: answer(CLIExit.error, Strings.text(.msgRefused, self.language))
            }
        }
    }

    func statusText() -> String {
        let time = host.now()
        let snapshot = agent.snapshot(at: time, appsToRestart: appsToRestart, helperInstalled: installedAsShown)
        return AgentStatus.text(snapshot, client: agent.client, dnsFakeIP: agent.dnsFakeIP, protectedApps: agent.helper?.protectedApps.count,
                                restart: appsToRestart, silentFor: agent.helperSilentFor(at: time), language: language)
    }

    func statusJSON() -> String {
        let snapshot = agent.snapshot(at: host.now(), appsToRestart: appsToRestart, helperInstalled: installedAsShown)
        let count = agent.helper?.protectedApps.count ?? agent.persisted.protectedApps.count
        return AgentStatus.json(AgentStatusReport(version: version, snapshot: snapshot, client: agent.client, dnsFakeIP: agent.dnsFakeIP,
                                                  protectedApps: count, restart: appsToRestart.count))
    }

    // MARK: Waiters

    private func wait(seconds: Double, onTimeout: @escaping () -> (Int32, String), reply: @escaping (Int32, String) -> Void) -> Int {
        let id = nextWaiterID
        nextWaiterID += 1
        waiters[id] = Waiter(deadline: host.now().mono + seconds, onTimeout: onTimeout, reply: reply)
        afterStep(host.now())
        return id
    }

    /// The one answer of a waiter; a waiter that has answered already is left alone.
    private func resolve(_ id: Int, _ outcome: (Int32, String)) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.reply(outcome.0, outcome.1)
    }

    private func expireWaiters() {
        let now = host.now().mono
        for (id, waiter) in waiters.sorted(by: { $0.key < $1.key }) where now >= waiter.deadline {
            resolve(id, waiter.onTimeout())
        }
    }

    // MARK: Quitting

    /// Quits: what the agent stopped itself goes on (a quitting agent cannot watch it), every
    /// answer still owed is given, then the process ends. With `handover` the installer replaces
    /// the app; the next agent takes over from the state on disk, records the thaw could not look
    /// at among it.
    public func beginQuit(handover: Bool, completion: @escaping () -> Void) {
        guard !quitting else { return completion() }
        quitting = true
        thawOwn()
        save()
        for id in waiters.keys.sorted() { resolve(id, (CLIExit.error, Strings.text(.cliShuttingDown, language))) }
        host.log(handover ? "quitting for the installer" : "quitting")
        completion()
        if lookDepth > 0 { endOwed = true } else { host.terminate() }
    }

    /// The process is being ended from outside (SIGTERM, the session ending): what the agent
    /// stopped itself goes on and the state is saved, with the records the thaw could not look at
    /// for the next run; nothing is waited for, and no process table is needed.
    public func endNow() {
        thawOwn()
        save()
    }

    /// How long the agent waits for the helper's answer to "the session is ending" before its
    /// process ends with the session.
    static let sessionEndingWait: Double = 2

    /// The process ends because the user's session does (a logout, restart or shut down was
    /// announced): as `endNow`, and the helper is told that the session ends, and heard from,
    /// before the process goes. The notice sent when the logout was announced left on queues of
    /// this process, and the system asks it to quit at once after the announcement: a notice that
    /// never got out would leave the helper holding the protected apps stopped, and a stopped app
    /// cannot answer the request to quit, so the logout would stall (review:
    /// logout-with-frozen-apps). The helper takes a second notice as it takes the first.
    public func endWithSession() {
        endNow()
        let heard = host.sendBeforeExit(.sessionEnding, limit: AgentService.sessionEndingWait)
        host.log(heard ? "the session ends: the system helper knows" : "the session ends: the system helper did not answer")
    }

    // MARK: Files

    @discardableResult
    private func save() -> Bool {
        // Left to launchd's job: its agent writes the state now.
        guard !leftToJob else { return false }
        do {
            try store.saveAgentState(state)
            return true
        } catch {
            host.log("agent.json could not be written")
            return false
        }
    }

    // MARK: Restore

    /// `zonecloak restore` (the uninstaller's user part): the agent's own fixes back, three-way,
    /// and what 0.2.x left outside (its login item, the session's zone variables). The helper's
    /// changes are root's, and the uninstaller puts them back as an administrator.
    public static func restore(store: Store, state: inout AgentState, host: AgentRestoreHost, language: Language,
                               now: Timestamp) -> (clean: Bool, text: String) {
        var undone = 0
        var lines: [String] = []
        var clean = true

        let facts = host.readAgentFixFacts()
        let back = AgentFixes.restore(state.fixes, facts: facts)
        var forget = back.forget
        for step in back.steps {
            if host.applyAgentFix(step) {
                undone += 1
            } else {
                forget.removeAll { $0 == step.target }
                lines.append(Strings.text(.cliRestoreFailed, language, ["target": "\(step.target)"]))
                clean = false
            }
        }
        for conflict in back.conflicts {
            lines.append(Strings.text(.cliRestoreConflict, language, ["target": "\(conflict.target)"]))
            clean = false
        }
        state.fixes.forget(forget)
        if state.fixes.nothingOnRecord { state.fixes = state.fixes.afreshKeepingLaterVersions }
        if (try? store.saveAgentState(state)) == nil { clean = false }

        // What 0.2.x left.
        if case .value(var manifest) = store.loadManifest(now: now) {
            let plan = manifest.plan(desired: [:], current: { host.read($0) }, now: now)
            var failed: [OwnedTarget] = []
            for op in plan.ops {
                if Service.isAllowed(op.target), host.apply(op) { undone += 1 } else { failed.append(op.target) }
            }
            for target in failed { lines.append(Strings.text(.cliRestoreFailed, language, ["target": target.displayName])) }
            for conflict in plan.conflicts { lines.append(Strings.text(.cliRestoreConflict, language, ["target": conflict.target.displayName])) }
            manifest.forget(plan.forget.filter { !failed.contains($0) })
            try? store.saveManifest(manifest)
            if !failed.isEmpty || !plan.conflicts.isEmpty { clean = false }
        }
        if host.read(.loginItem) == .bool(true) {
            if host.apply(.restore(.loginItem, nil)) { undone += 1 } else {
                lines.append(Strings.text(.cliRestoreFailed, language, ["target": OwnedTarget.loginItem.displayName]))
                clean = false
            }
        }
        return (clean, ([AgentText.text(.restoreAgentDone, language, ["count": String(undone)])] + lines
                        + [AgentText.text(.restoreHelperByUninstaller, language)]).joined(separator: "\n"))
    }

    /// `restore` for a command line that holds the lock because the agent is not running.
    public static func restoreOffline(store: Store, host: AgentRestoreHost, language: Language, now: Timestamp) -> CLIResponse {
        var state = store.loadAgentState(now: now)
        let result = restore(store: store, state: &state, host: host, language: language, now: now)
        return CLIResponse(id: "", exitCode: result.clean ? CLIExit.ok : CLIExit.conflicts, output: result.text)
    }
}

/// What `restore` needs of the system, also from a command line with no agent running.
public protocol AgentRestoreHost: AnyObject {
    /// The region format and the stored cities of the user's own domain.
    func readAgentFixFacts() -> FixFacts
    /// Writes the step's value and reads it back: `true` when it took.
    func applyAgentFix(_ step: FixStep) -> Bool
    /// The outside state 0.2.x's journal names (its login item, the session's variables).
    func read(_ target: OwnedTarget) -> PlistValue?
    func apply(_ op: ManifestOp) -> Bool
}
