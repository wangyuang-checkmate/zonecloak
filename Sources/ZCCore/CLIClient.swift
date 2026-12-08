import Foundation

/// The command line's side of the request channel: parse, hand the request to the running app
/// (when it is not running, having launchd start its agent, or starting the app), wait for the one
/// answer, and turn it into an exit code.
///
/// Everything that touches the system is passed in, so the whole flow is tested on Linux.
public enum CLIClient {

    public struct Environment {
        /// The arguments after the program name.
        public var arguments: [String]
        public var store: Store
        public var version: String
        public var language: Language
        public var now: () -> Timestamp
        public var sleep: (Double) -> Void
        public var makeID: () -> String
        /// Turns an app path or name into a bundle identifier.
        public var resolveApp: (String) -> BundleID?
        /// The zones this system offers, for giving a zone by the name of a place.
        public var places: ZoneCatalog?
        /// The user's home directory: the state directory of a launchd job that names none is in it.
        public var homeDirectory: String
        /// launchd's job for the agent as it stands, looked at each time the app is to be started.
        public var agentJob: () -> AgentJob
        /// Has launchd start the job's agent now (`launchctl kickstart`). `false` when launchd
        /// refused. Not called for a job whose process runs already (`AgentJob.running`).
        public var kickstartJob: () -> Bool
        /// Has launchd load the job from its file (`launchctl bootstrap`); `false` when launchd
        /// refused (`LaunchPolicy.jobStartsTheAgent`). Never called here as things stand: a command
        /// line leaves only a job launchd has loaded to start the agent (`jobRunsTheAgent`).
        public var bootstrapJob: () -> Bool
        /// Starts the app this command line belongs to, as a new instance (when launchd's job does
        /// not run the agent, or launchd refused). `false` when that failed.
        public var startApp: () -> Bool
        /// Undoes every external change in this process. Only called while this process holds the lock.
        public var restoreOffline: (Store) -> CLIResponse

        public init(arguments: [String], store: Store, version: String, language: Language,
                    now: @escaping () -> Timestamp = { Date().timeIntervalSince1970 },
                    sleep: @escaping (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
                    makeID: @escaping () -> String = { UUID().uuidString },
                    resolveApp: @escaping (String) -> BundleID? = { _ in nil },
                    places: ZoneCatalog? = nil,
                    homeDirectory: String = NSHomeDirectory(),
                    agentJob: @escaping () -> AgentJob = { .notInstalled },
                    kickstartJob: @escaping () -> Bool = { false },
                    bootstrapJob: @escaping () -> Bool = { false },
                    startApp: @escaping () -> Bool,
                    restoreOffline: @escaping (Store) -> CLIResponse) {
            self.arguments = arguments
            self.store = store
            self.version = version
            self.language = language
            self.now = now
            self.sleep = sleep
            self.makeID = makeID
            self.resolveApp = resolveApp
            self.places = places
            self.homeDirectory = homeDirectory
            self.agentJob = agentJob
            self.kickstartJob = kickstartJob
            self.bootstrapJob = bootstrapJob
            self.startApp = startApp
            self.restoreOffline = restoreOffline
        }
    }

    public struct Result: Equatable {
        public var exitCode: Int32
        public var output: String
    }

    /// How long the command line waits for the app's answer. Each is longer than the longest the
    /// app itself takes to answer that command, so the app's answer always arrives first.
    static func timeout(for command: CLICommand) -> Double {
        switch command {
        case .open, .relaunch: return 110
        case .doctor: return 300
        case .restore: return 60
        case .quit: return 45
        default: return 30
        }
    }

    /// How long a started app is given to take the state directory before the start counts as
    /// lost, and how often the app is started for one command at most.
    static let startGrace = 10.0
    static let maxStarts = 3

    public static func run(_ environment: Environment) -> Result {
        func text(_ key: StringKey) -> String { Strings.text(key, environment.language) }

        let invocation: CLIArguments.Invocation
        switch CLIArguments.parse(environment.arguments, resolveApp: environment.resolveApp, places: environment.places,
                                  language: environment.language) {
        case .failure(let usage): return Result(exitCode: CLIExit.usage, output: usage.message)
        case .success(let parsed): invocation = parsed
        }
        if case .version = invocation.command { return Result(exitCode: CLIExit.ok, output: environment.version) }

        let store = environment.store
        do {
            try store.prepare()
        } catch {
            return Result(exitCode: CLIExit.error, output: text(.cliCannotStart))
        }

        let running = store.isLocked()
        if !running {
            switch invocation.command {
            case .restore:
                // Uninstalling must work without the app: this process takes its place for the moment.
                guard store.acquireLock(role: .restore, waitingUpTo: 5, sleep: environment.sleep) else {
                    return Result(exitCode: CLIExit.error, output: text(.cliNoAnswer))
                }
                defer { store.releaseLock() }
                let response = environment.restoreOffline(store)
                return Result(exitCode: response.exitCode, output: response.output)
            case .quit:
                return Result(exitCode: CLIExit.ok, output: text(.cliNotRunning))
            default:
                break
            }
        }

        // Who starts the app: launchd, when its job runs the agent for this state directory (an
        // instance started here would take the lock from launchd's agent: field review INST-3);
        // this command line, as a new instance, otherwise and when launchd refuses. A job whose
        // process runs already (the agent is on its way to the lock, as right after the installer
        // loaded the job) is started: launchd is asked nothing, and the agent is waited for.
        func start() -> Bool {
            let job = environment.agentJob()
            if LaunchPolicy.jobRunsTheAgent(job, stateHome: store.home, homeDirectory: environment.homeDirectory),
               LaunchPolicy.jobStartsTheAgent(job, kickstart: environment.kickstartJob, bootstrap: environment.bootstrapJob) {
                return true
            }
            return environment.startApp()
        }

        let request = CLIRequest(id: environment.makeID(), createdAt: environment.now(), command: invocation.command)
        do {
            // The request goes in first: an app that is just starting picks it up from the inbox.
            try store.submit(request)
        } catch ProtocolError.tooLarge {
            // Found beforehand as a rule (the usage check); said for what it is here as well,
            // not as an app that did not answer.
            return Result(exitCode: CLIExit.usage, output: environment.language == .zhHans ? "网址太多或太长" : "too many or too long addresses")
        } catch {
            return Result(exitCode: CLIExit.error, output: text(.cliNoAnswer))
        }
        var starts = 0
        var lastStart: Timestamp?
        if !running {
            guard start() else {
                store.withdraw(id: request.id)
                return Result(exitCode: CLIExit.error, output: text(.cliCannotStart))
            }
            starts = 1
            lastStart = environment.now()
        }

        let limit = timeout(for: invocation.command)
        let started = environment.now()
        var lastLook = started
        while environment.now() - started < limit {
            if let response = store.takeResponse(id: request.id) {
                return Result(exitCode: response.exitCode, output: response.output)
            }
            // Once a second: is there still an app that could answer? The app that held the lock
            // when this command began may have been on its way out, an app may have died over the
            // request, and a start may have come to nothing.
            let now = environment.now()
            let settled = lastStart.map { now - $0 >= CLIClient.startGrace } ?? true
            if now - lastLook >= 1, settled {
                lastLook = now
                if !store.isLocked() {
                    // An app writes its answer before it goes: look once more.
                    if let response = store.takeResponse(id: request.id) {
                        return Result(exitCode: response.exitCode, output: response.output)
                    }
                    if !store.hasRequest(id: request.id) {
                        // The app took the request and is gone without an answer. The request is
                        // not sent again: it may have been half carried out.
                        return Result(exitCode: CLIExit.timeout, output: text(.cliNoAnswer))
                    }
                    // Nobody is there to quit, and nobody is started in order to be quit. (If the
                    // request is gone after all, an app took it in this moment: its answer comes.)
                    if case .quit = invocation.command {
                        if store.withdraw(id: request.id) {
                            return Result(exitCode: CLIExit.ok, output: text(.cliNotRunning))
                        }
                        continue
                    }
                    if starts < CLIClient.maxStarts, start() {
                        starts += 1
                        lastStart = now
                    }
                }
            }
            environment.sleep(0.05)
        }
        // An answer written during the last nap is still an answer.
        if let response = store.takeResponse(id: request.id) {
            return Result(exitCode: response.exitCode, output: response.output)
        }
        // Too late to matter to anybody; if the app has already taken the request this changes nothing.
        store.withdraw(id: request.id)
        return Result(exitCode: CLIExit.timeout, output: text(.cliNoAnswer))
    }
}

extension Service {
    /// `restore` for a command line that holds the lock because the app is not running: the same
    /// journal, the same three-way rule, no engine.
    public static func restoreOffline(store: Store, host: ServiceHost, language: Language, now: Timestamp,
                                      loginTime: Timestamp? = nil) -> CLIResponse {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        var manifest = Manifest()
        var journalReset = false
        switch store.loadManifest(now: now) {
        case .value(let loaded): manifest = loaded
        case .missing: break
        case .unreadable: journalReset = true
        }
        // As at a start of the app: a variable in the login session does not outlive that
        // session, so an entry written before this login began is about a variable that is
        // gone, and one of the same name and value found now is somebody else's.
        if let login = loginTime {
            let stale = manifest.entries.filter { entry in
                if case .sessionEnv = entry.target { return entry.writtenAt < login }
                return false
            }
            manifest.forget(stale.map(\.target))
        }
        var saved = true
        if case .value(var config) = store.loadConfig(now: now) {
            config.enabled = false
            config.startAtLogin = false
            // Undone all the same when this cannot be saved, but then the answer says so and is
            // not a clean one: the next start of the app would switch everything on again.
            do { try store.saveConfig(config) } catch { saved = false }
        }
        let plan = manifest.plan(desired: [:], current: { host.read($0) }, now: now)
        var undone = 0
        var failed: [OwnedTarget] = []
        var ops = plan.ops
        // The login item is this app's own registration: taken back also when the journal has
        // no entry for it (after a reset of the state directory, or when the journal was lost).
        if manifest.entry(for: .loginItem) == nil, host.read(.loginItem) == .bool(true) { ops.append(.restore(.loginItem, nil)) }
        for op in ops {
            if Service.isAllowed(op.target), host.apply(op) { undone += 1 } else { failed.append(op.target) }
        }
        manifest.forget(plan.forget.filter { !failed.contains($0) })
        try? store.saveManifest(manifest)

        var lines = [t(.cliRestoreDone, ["count": String(undone)])]
        for conflict in plan.conflicts { lines.append(t(.cliRestoreConflict, ["target": conflict.target.displayName])) }
        for target in failed { lines.append(t(.cliRestoreFailed, ["target": target.displayName])) }
        if saved { lines.append(t(.cliRestoreSwitchedOff)) } else { lines.append(t(.cliWriteFailed)) }
        if journalReset { lines.append(t(.noticeFileReset, ["file": "manifest.json"])) }
        let clean = saved && !journalReset && plan.conflicts.isEmpty && failed.isEmpty
        return CLIResponse(id: "", exitCode: clean ? CLIExit.ok : CLIExit.conflicts, output: lines.joined(separator: "\n"))
    }
}
