import Foundation

// The updater as the agent runs it (0.4.0): `UpdateCoordinator` carries out the steps
// `UpdatePolicy.next` names, through two narrow doors of the macOS layer: `UpdateFetching` (the
// three requests to GitHub) and `UpdateHost` (the facts, the helper, the result file, the
// notification, the file it keeps). It runs on the agent's one thread, like `AgentService`; every
// completion comes back on that thread, and may come at once.
//
// Also here: what the window and the command line are told (`UpdateStatus`, `UpdateView`) and
// the words for it (`UpdateText`). `UpdateText.failure` is the one place that decides whether a
// failure is followed by the Terminal install command.

// MARK: - What is shown

/// The one status line of the "Updates" section.
public enum UpdateStatus: Equatable, Sendable {
    /// The build does not say where it was published: there is no channel to read.
    case unavailable
    case neverChecked
    case checking
    case upToDate(checkedAt: Timestamp)
    case checkFailed(at: Timestamp)
    /// There is a newer release; "install" is offered.
    case available(ReleaseVersion)
    /// There is one, and it needs a newer macOS than this Mac runs.
    case needsNewerSystem(ReleaseVersion)
    case downloading(ReleaseVersion)
    case downloadFailed(ReleaseVersion)
    case waitingForQuiet(ReleaseVersion)
    /// Handed to the helper. The version is the helper's once it accepted, the manifest's before.
    case installing(ReleaseVersion?)
    case installed(ReleaseVersion)
    case failed(UpdateState.Failure)
}

/// What the coordinator is doing right now (not kept between runs).
public enum UpdateActivity: Equatable, Sendable {
    case idle
    case checking
    case downloading(UpdateManifest)
    case submitting(UpdateManifest)
}

/// Everything the window shows about updates.
public struct UpdateView: Equatable, Sendable {
    public var mode: UpdateMode
    public var status: UpdateStatus
    /// The default route goes through a tunnel: what the user asks for goes out through the VPN.
    public var tunnel: Bool
    /// The system's DNS is answered through the tunnel too (`UpdateFacts.dnsThroughTunnel`).
    public var dnsThroughTunnel: Bool
    /// "Check now" can be pressed: there is a channel and nothing is under way.
    public var canCheck: Bool
    /// The newer release is here already: installing it asks nothing of the network.
    public var downloaded: Bool

    public init(mode: UpdateMode = .automatic, status: UpdateStatus = .neverChecked, tunnel: Bool = true, dnsThroughTunnel: Bool = true,
                canCheck: Bool = true, downloaded: Bool = false) {
        self.mode = mode
        self.status = status
        self.tunnel = tunnel
        self.dnsThroughTunnel = dnsThroughTunnel
        self.canCheck = canCheck
        self.downloaded = downloaded
    }

    /// A request leaves through the VPN as a whole: its route and the lookup of the host's name.
    public var throughVPN: Bool { tunnel && dnsThroughTunnel }

    /// What automatic checks and downloads wait for, when they wait: the route first, then DNS.
    /// `nil` when nothing is waited for (or nothing happens by itself: the mode is off).
    public var waitNote: StringKey? {
        guard mode != .off else { return nil }
        if !tunnel { return .updNoTunnelNote }
        if !dnsThroughTunnel { return .updNoDNSTunnelNote }
        return nil
    }

    /// "Install" is offered.
    public var canInstall: Bool {
        if case .available = status { return true }
        if case .downloadFailed = status { return true }
        return false
    }
}

/// One notification to the user. Each is posted once.
public enum UpdateNotice: Equatable, Sendable {
    case installed(ReleaseVersion)
    /// `notify` mode: a newer release is there.
    case available(ReleaseVersion)
    case failed(UpdateState.Failure)
}

public enum UpdateText {
    /// What the user is told about a failure, and the command that may follow it.
    ///
    /// A hard rule: ONLY a failure of the swap after the helper proved the archive
    /// (`UpdateFailureKind.provenSwapFailure`) is followed by the Terminal install command, and
    /// that command is made from the version the HELPER proved, never from the manifest. A refusal
    /// on provenance says that the update does not match the published build and offers nothing,
    /// no command and no address: otherwise whoever replaced a release asset could make the check
    /// fail and then walk the user into running their script.
    public static func failure(_ failure: UpdateState.Failure, repository: String?, language: Language) -> (text: String, command: String?) {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        switch failure.kind {
        case .swap, .swapNotBack, .noResult:
            let told = SwapTold(failure.kind)
            guard let version = provenCommandVersion(failure),
                  let command = WindowModel.installCommand(repository: repository, version: version.description) else {
                return (t(told.withoutCommand), nil)
            }
            return (t(told.withCommand, ["version": version.description]), command)
        case .refused(let refusal):
            // A build for a newer macOS is refused as "not for this Mac now", and said as just that.
            if refusal == .systemTooOld { return (t(.updFailedSystemTooOld), nil) }
            switch refusal.refusalClass {
            case .provenance: return (t(.updFailedProvenance), nil)
            case .notApplicable: return (t(.updFailedNotApplicable), nil)
            case .local: return (t(.updFailedLocal), nil)
            }
        case .unsettled:
            return (t(.updFailedLocal), nil)
        }
    }

    /// The version a command may be made from: the one the helper proved, for a failure after
    /// which a command may follow at all.
    private static func provenCommandVersion(_ failure: UpdateState.Failure) -> ReleaseVersion? {
        guard failure.kind.provenSwapFailure, let version = failure.provenVersion, version.isRelease else { return nil }
        return version
    }

    /// What is said of a proven update that could not be put in place. Only a result that says
    /// the job rolled back knows that the previous version is back; a job that said it failed
    /// otherwise, a job that died and an install that never had a result at all are not said to
    /// have put anything back.
    private enum SwapTold {
        /// Rolled back: the version from before runs.
        case back
        /// Rolled back, because macOS's App Management did not let the app be replaced.
        case appManagement
        /// Not everything is back as it was: said as it is, since this Mac may now run a mix.
        case incomplete
        /// The job failed otherwise, died, or left no result: nothing is known to be back.
        case notBack

        init(_ kind: UpdateFailureKind) {
            switch kind {
            case .swap(.rollbackIncomplete), .swapNotBack(.rollbackIncomplete): self = .incomplete
            case .swap(.appManagement): self = .appManagement
            case .swap: self = .back
            default: self = .notBack
            }
        }

        /// The window's sentence, which leads to the command shown under it.
        var withCommand: StringKey {
            switch self {
            case .back: return .updFailedSwap
            case .appManagement: return .updFailedAppManagement
            case .incomplete: return .updFailedIncomplete
            case .notBack: return .updFailedNotBack
            }
        }

        /// The sentence where no command can be given (the build does not say where it was published).
        var withoutCommand: StringKey {
            switch self {
            case .back: return .updFailedSwapNoCommand
            case .appManagement: return .updFailedAppManagementNoCommand
            case .incomplete: return .updFailedIncompleteNoCommand
            case .notBack: return .updFailedNotBackNoCommand
            }
        }

        /// The sentence that stands alone (a notification, the command line's status line): the
        /// version, and where the rest is. The command itself is the window's alone.
        var elsewhere: StringKey {
            switch self {
            case .back: return .updNoticeFailedSwap
            case .appManagement: return .updNoticeFailedAppManagement
            case .incomplete: return .updNoticeFailedIncomplete
            case .notBack: return .updNoticeFailedNotBack
            }
        }
    }

    /// A failure said in one sentence that stands alone: no command, and nothing that announces
    /// one. Where the window would show the command, it says that the window has the rest.
    static func failureElsewhere(_ failure: UpdateState.Failure, repository: String?, language: Language) -> String {
        let told = UpdateText.failure(failure, repository: repository, language: language)
        guard told.command != nil, let version = provenCommandVersion(failure) else { return told.text }
        return Strings.text(SwapTold(failure.kind).elsewhere, language, ["version": version.description])
    }

    /// How long ago, in whole minutes, hours or days. No clock time: the line is copied into
    /// reports, and a time of day says something about where the Mac is.
    public static func ago(_ at: Timestamp, now: Timestamp, language: Language) -> String {
        let seconds = now - at
        guard seconds.isFinite, seconds >= 60 else { return Strings.text(.updAgoNow, language) }
        if seconds < 3600 { return Strings.count(.updAgoMinutes_one, .updAgoMinutes_other, Int(seconds / 60), language) }
        if seconds < 86_400 { return Strings.count(.updAgoHours_one, .updAgoHours_other, Int(seconds / 3600), language) }
        return Strings.count(.updAgoDays_one, .updAgoDays_other, Int(min(seconds / 86_400, 9999)), language)
    }

    /// The status line as the window and the command line say it: a second try is promised only
    /// where one is made by itself. A check is made again by itself in every mode but `off`; a
    /// download only in `automatic` (elsewhere the user started it, and the line says how to start
    /// it again).
    public static func status(_ view: UpdateView, now: Timestamp, repository: String?, language: Language) -> String {
        func t(_ key: StringKey, _ parameters: [String: String]) -> String { Strings.text(key, language, parameters) }
        switch view.status {
        case .checkFailed(let at) where view.mode == .off:
            return t(.updCheckFailedNoRetry, ["when": ago(at, now: now, language: language)])
        case .downloadFailed(let version) where view.mode != .automatic:
            return t(.updDownloadFailedManual, ["version": version.description])
        default:
            return status(view.status, now: now, repository: repository, language: language)
        }
    }

    /// The status line, a failed check or download said as in the `automatic` mode (the overload
    /// that takes the whole `UpdateView` says them for its mode). For a failure it is one sentence
    /// that stands alone: never the command, and never the window's lead-in to it
    /// (`failureElsewhere`).
    public static func status(_ status: UpdateStatus, now: Timestamp, repository: String?, language: Language) -> String {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        switch status {
        case .unavailable: return t(.updNoRepository)
        case .neverChecked: return t(.updNever)
        case .checking: return t(.updChecking)
        case .upToDate(let at): return t(.updUpToDate, ["when": ago(at, now: now, language: language)])
        case .checkFailed(let at): return t(.updCheckFailed, ["when": ago(at, now: now, language: language)])
        case .available(let version): return t(.updAvailable, ["version": version.description])
        case .needsNewerSystem(let version): return t(.updNeedsNewerSystem, ["version": version.description])
        case .downloading(let version): return t(.updDownloading, ["version": version.description])
        case .downloadFailed(let version): return t(.updDownloadFailed, ["version": version.description])
        case .waitingForQuiet(let version): return t(.updWaitingQuiet, ["version": version.description])
        case .installing(let version): return t(.updInstalling, ["version": version?.description ?? ""]).replacingOccurrences(of: "  ", with: " ")
        case .installed(let version): return t(.updInstalled, ["version": version.description])
        case .failed(let failure): return failureElsewhere(failure, repository: repository, language: language)
        }
    }

    /// A notification's text. Never a command: a notification is read in passing.
    public static func notice(_ notice: UpdateNotice, repository: String?, language: Language) -> String {
        switch notice {
        case .installed(let version): return Strings.text(.updInstalled, language, ["version": version.description])
        case .available(let version): return Strings.text(.updNoticeAvailable, language, ["version": version.description])
        case .failed(let failure): return failureElsewhere(failure, repository: repository, language: language)
        }
    }
}

extension UpdatePolicy {
    /// The status line's state, from what is kept, what is under way and the facts of now.
    public static func status(settings: UpdateSettings, state: UpdateState, activity: UpdateActivity, facts: UpdateFacts,
                              hasChannel: Bool) -> UpdateStatus {
        guard hasChannel else { return .unavailable }
        switch activity {
        case .checking: return .checking
        case .downloading(let manifest): return .downloading(manifest.version)
        case .submitting(let manifest): return .installing(manifest.version)
        case .idle: break
        }
        if let flight = state.installing { return .installing(flight.acceptedVersion ?? state.available?.version) }
        if let manifest = state.available {
            switch assess(manifest, state: state, facts: facts) {
            case .applicable:
                let here = state.downloadedSHA256 == manifest.zipSHA256
                if !here, let retry = state.retryAfter, facts.now < retry { return .downloadFailed(manifest.version) }
                if here && settings.mode == .automatic { return .waitingForQuiet(manifest.version) }
                return .available(manifest.version)
            case .failedBefore(let failure):
                return .failed(failure)
            case .systemTooOld:
                return .needsNewerSystem(manifest.version)
            case .notNewer, .notRelease:
                break
            }
        }
        // Nothing to do: the latest news is what is said.
        let check = state.lastCheck
        if let failure = state.failures.last, facts.now - failure.at < failureMemory, failure.at >= (state.lastInstalled?.at ?? -.infinity),
           failure.at >= (check?.at ?? -.infinity) {
            return .failed(failure)
        }
        if let installed = state.lastInstalled, installed.at >= (check?.at ?? -.infinity) { return .installed(installed.version) }
        guard let check = check else { return .neverChecked }
        return check.outcome == .read ? .upToDate(checkedAt: check.at) : .checkFailed(at: check.at)
    }
}

// MARK: - The macOS layer's side

/// The facts the macOS layer gathers for one decision.
public struct UpdateSystemFacts: Equatable, Sendable {
    public var now: Timestamp
    /// `ZCVersion` of the running app.
    public var installedVersion: String
    /// The running macOS ("15.6.1"); `nil` when it could not be read.
    public var systemVersion: String?
    /// The default route goes through a tunnel interface (utun, ipsec, ppp), by the routing
    /// table of this Mac alone: nothing is asked of the network for it.
    public var tunnelIsDefaultRoute: Bool
    /// The system's DNS is answered through the tunnel too (`UpdateFacts.dnsThroughTunnel`);
    /// `false` when not known.
    public var dnsThroughTunnel: Bool
    /// Seconds since the last keyboard or pointer input in this session; `nil` when not known.
    public var secondsSinceInput: Double?
    /// A protected app is running.
    public var protectedAppRunning: Bool
    /// The session is ending (the agent saw `willPowerOffNotification`).
    public var sessionEnding: Bool

    public init(now: Timestamp, installedVersion: String, systemVersion: String?, tunnelIsDefaultRoute: Bool, dnsThroughTunnel: Bool = false,
                secondsSinceInput: Double?, protectedAppRunning: Bool, sessionEnding: Bool) {
        self.now = now
        self.installedVersion = installedVersion
        self.systemVersion = systemVersion
        self.tunnelIsDefaultRoute = tunnelIsDefaultRoute
        self.dnsThroughTunnel = dnsThroughTunnel
        self.secondsSinceInput = secondsSinceInput
        self.protectedAppRunning = protectedAppRunning
        self.sessionEnding = sessionEnding
    }
}

/// What only the macOS layer can do for the updater. Everything is called on the agent's thread.
public protocol UpdateHost: AnyObject {
    func updateFacts() -> UpdateSystemFacts
    /// Sends `HelperRequest.installUpdate` and hands back the helper's `HelperReply.update`;
    /// `nil` when the helper did not answer, or answered with anything else. Exactly once.
    func submitUpdate(_ submission: UpdateSubmission, completion: @escaping (UpdateReply?) -> Void)
    /// The helper's result file (`HelperUpdate.resultFile`), opened without following a link,
    /// believed only as root's own (`UpdateResult.fileIsTrusted`) and read by `UpdateResult.parse`;
    /// `nil` when there is none to believe.
    func readUpdateResult() -> UpdateResult?
    /// Removes everything in the updates folder (`UpdatePaths.directory`).
    func clearUpdateDownloads()
    /// Shows one notification (`UpdateText.notice`).
    func post(_ notice: UpdateNotice)
    /// Writes the update file (`Store.saveUpdate`).
    func saveUpdate(_ kept: UpdatePersisted)
    /// What the window shows has changed.
    func updateChanged()
    /// Call `UpdateCoordinator.wake()` at this wall-clock time (a later call replaces an earlier one).
    func scheduleUpdateWake(at: Timestamp)
}

/// What a request of the user's got.
public enum UpdateRequestAnswer: Equatable, Sendable {
    /// Under way. For `status`: nothing was started, the status is the answer.
    case started
    /// The request would go out without the VPN, and the user has not said yes to that.
    case needsConfirmation
    /// Something is under way already.
    case busy
    case nothingToInstall
    /// The build does not say where it was published.
    case noChannel
}

public final class UpdateCoordinator {
    fileprivate unowned let host: UpdateHost
    private let fetcher: UpdateFetching
    /// Where the build came from; `nil` when the build does not say (a build without `ZCRepository`).
    public let repository: UpdateRepository?
    private let userHome: String
    private let startedAt: Timestamp
    private let jitter: Double
    public private(set) var kept: UpdatePersisted
    public private(set) var activity: UpdateActivity = .idle
    private var checkedSinceStart = false
    /// What the user asked for and is not done with yet.
    private var wanted: UpdateRequest?

    /// - Parameters:
    ///   - repository: the app's `ZCRepository` ("owner/name"), as its Info.plist states it.
    ///   - kept: `Store.loadUpdate()`.
    ///   - startedAt: the wall clock now.
    ///   - jitter: one random number in 0..<1, drawn for this run.
    public init(host: UpdateHost, fetcher: UpdateFetching, repository: String?, userHome: String, kept: UpdatePersisted,
                startedAt: Timestamp, jitter: Double) {
        self.host = host
        self.fetcher = fetcher
        self.repository = UpdateRepository(repository)
        self.userHome = userHome
        self.kept = kept
        self.startedAt = startedAt
        self.jitter = jitter
    }

    private func facts(_ system: UpdateSystemFacts) -> UpdateFacts {
        UpdateFacts(now: system.now, startedAt: startedAt, jitter: jitter, checkedSinceStart: checkedSinceStart,
                    installedVersion: system.installedVersion, systemVersion: system.systemVersion,
                    tunnelIsDefaultRoute: system.tunnelIsDefaultRoute, dnsThroughTunnel: system.dnsThroughTunnel,
                    secondsSinceInput: system.secondsSinceInput,
                    protectedAppRunning: system.protectedAppRunning, sessionEnding: system.sessionEnding, request: wanted)
    }

    private func save() {
        host.saveUpdate(kept)
        host.updateChanged()
    }

    // MARK: What the window and the command line ask

    public func view() -> UpdateView {
        let system = host.updateFacts()
        var facts = self.facts(system)
        facts.request = nil
        let status = UpdatePolicy.status(settings: kept.settings, state: kept.state, activity: activity, facts: facts,
                                         hasChannel: repository != nil)
        let here = kept.state.available.map { $0.zipSHA256 == kept.state.downloadedSHA256 } ?? false
        return UpdateView(mode: kept.settings.mode, status: status, tunnel: system.tunnelIsDefaultRoute,
                          dnsThroughTunnel: system.dnsThroughTunnel,
                          canCheck: repository != nil && activity == .idle && kept.state.installing == nil, downloaded: here)
    }

    public func setMode(_ mode: UpdateMode) {
        guard kept.settings.mode != mode else { return }
        kept.settings.mode = mode
        save()
        wake()
    }

    /// "Check now" and "install", from the window or the command line.
    public func request(_ verb: UpdateVerb, offTunnelConfirmed: Bool) -> UpdateRequestAnswer {
        if verb == .status { return .started }
        guard repository != nil else { return .noChannel }
        guard activity == .idle, kept.state.installing == nil else { return .busy }
        let request: UpdateRequest = verb == .check ? .check(offTunnelConfirmed: offTunnelConfirmed)
            : .install(offTunnelConfirmed: offTunnelConfirmed)
        var facts = self.facts(host.updateFacts())
        facts.request = request
        switch UpdatePolicy.next(settings: kept.settings, state: kept.state, facts: facts) {
        case .ask:
            return .needsConfirmation
        case .idle where verb == .install:
            return .nothingToInstall
        default:
            wanted = request
            wake()
            return .started
        }
    }

    // MARK: The loop

    /// Decides and acts. Call it at the agent's start, at the time last given to
    /// `scheduleUpdateWake`, and whenever a fact may have changed: the default route, the session,
    /// a protected app starting or quitting, the helper's result file appearing.
    public func wake() {
        // Each turn either starts something that comes back later, or changes the state for good:
        // a few turns settle whatever one call found.
        for _ in 0..<6 {
            // Without a channel there is nothing to fetch; an install in flight is still settled.
            guard activity == .idle, repository != nil || kept.state.installing != nil else { return }
            let system = host.updateFacts()
            if kept.state.installing != nil, let result = host.readUpdateResult(),
               let settled = kept.state.settled(result, now: system.now) {
                finish(settled)
                continue
            }
            let facts = self.facts(system)
            switch UpdatePolicy.next(settings: kept.settings, state: kept.state, facts: facts) {
            case .idle(let until):
                wanted = nil
                if let until = until { host.scheduleUpdateWake(at: until) }
                return
            case .ask:
                // Asked without the user's yes to a request off the VPN: not carried out.
                wanted = nil
            case .check:
                _ = startCheck()
                return
            case .download(let manifest):
                _ = startDownload(manifest)
                return
            case .waitForQuiet(_, let until):
                if let until = until { host.scheduleUpdateWake(at: until) }
                return
            case .install(let manifest):
                startInstall(manifest)
                return
            case .notify(let manifest):
                kept.state.notifiedSHA256 = manifest.zipSHA256
                save()
                host.post(.available(manifest.version))
            case .expire:
                if let settled = kept.state.expired(installedVersion: system.installedVersion, now: system.now) { finish(settled) }
            }
        }
    }

    private func finish(_ settled: UpdateState.Settled) {
        host.clearUpdateDownloads()
        save()
        switch settled {
        case .installed(let version): host.post(.installed(version))
        case .failed(let failure): host.post(.failed(failure))
        }
    }

    private func startCheck() -> Bool {
        guard let repository = repository,
              let request = UpdateFetchRequest(url: UpdateChannel.manifestURL(repository), cap: UpdateLimits.manifestBytes,
                                               destination: .memory) else {
            wanted = nil
            return false
        }
        activity = .checking
        host.updateChanged()
        fetcher.fetch(request) { [weak self] answer in
            guard let self = self, self.activity == .checking else { return }
            let now = self.host.updateFacts().now
            let bytes: Result<Data, UpdateFetchError> = answer.flatMap { fetched in
                if case .bytes(let data) = fetched { return .success(data) }
                return .failure(.file)
            }
            self.kept.state.checked(bytes, now: now)
            self.checkedSinceStart = true
            if case .check? = self.wanted { self.wanted = nil }
            self.activity = .idle
            self.save()
            self.wake()
        }
        return true
    }

    private func startDownload(_ manifest: UpdateManifest) -> Bool {
        guard let repository = repository,
              let bundle = UpdateFetchRequest(url: UpdateChannel.bundleURL(repository, manifest), cap: UpdateLimits.bundleBytes,
                                              destination: .file(name: manifest.bundleName)),
              let zip = UpdateFetchRequest(url: UpdateChannel.zipURL(repository, manifest), cap: manifest.zipBytes,
                                           destination: .file(name: manifest.zipName)) else {
            wanted = nil
            return false
        }
        activity = .downloading(manifest)
        host.updateChanged()
        func done(_ result: Result<UpdateFetched, UpdateFetchError>) {
            guard activity == .downloading(manifest) else { return }
            let now = host.updateFacts().now
            if !kept.state.downloaded(manifest, zip: result, now: now) {
                // What came is not the archive: nothing of it stays, and what the user asked for ends here.
                host.clearUpdateDownloads()
                wanted = nil
            }
            activity = .idle
            save()
            wake()
        }
        // The bundle first: it is small, and without it the archive is of no use.
        fetcher.fetch(bundle) { [weak self] answer in
            guard let self = self, self.activity == .downloading(manifest) else { return }
            guard case .success(.file(manifest.bundleName, _, _)) = answer else {
                if case .failure(let error) = answer { return done(.failure(error)) }
                return done(.failure(.file))
            }
            // The route or the DNS may have changed while the bundle came: the archive goes the
            // way the first request was allowed to go, or not at all. Off the tunnel only on the
            // user's yes for this very request.
            let confirmed: Bool
            if case .install(offTunnelConfirmed: true)? = self.wanted { confirmed = true } else { confirmed = false }
            let now = self.host.updateFacts()
            guard (now.tunnelIsDefaultRoute && now.dnsThroughTunnel) || confirmed else { return done(.failure(.network)) }
            self.fetcher.fetch(zip) { [weak self] answer in
                guard self != nil else { return }
                done(answer)
            }
        }
        return true
    }

    private func startInstall(_ manifest: UpdateManifest) {
        wanted = nil
        guard let submission = UpdateSubmission(userHome: userHome, zipName: manifest.zipName) else { return }
        let now = host.updateFacts().now
        // Kept before the request leaves: the agent may be replaced before the answer comes.
        kept.state.submitted(manifest, now: now)
        activity = .submitting(manifest)
        save()
        host.submitUpdate(submission) { [weak self] reply in
            guard let self = self, self.activity == .submitting(manifest) else { return }
            let now = self.host.updateFacts().now
            let failure = self.kept.state.answered(reply, now: now)
            self.activity = .idle
            if let failure = failure {
                self.host.clearUpdateDownloads()
                self.kept.state.downloadedSHA256 = nil
                self.save()
                self.host.post(.failed(failure))
            } else {
                self.save()
            }
            self.wake()
        }
    }
}

/// The three words of `zonecloak update`.
public enum UpdateVerb: String, Equatable, Sendable, CaseIterable {
    case check
    case install
    case status
}

extension UpdateCoordinator {
    /// `zonecloak update …` as the agent answers it: one line, and the exit code. The command line
    /// never says yes to a request that goes out without the VPN: that question is the window's,
    /// where the user reads it (any program of the user can run the command line).
    /// A failure's line stands alone: the Terminal command is shown in the window only, and the
    /// line says where the rest is instead of announcing it (`UpdateText.failureElsewhere`).
    public static func command(_ verb: UpdateVerb, of coordinator: UpdateCoordinator?, language: Language) -> (exitCode: Int32, output: String) {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        guard let coordinator = coordinator, coordinator.repository != nil else {
            return (CLIExit.error, t(.updNoRepository))
        }
        switch coordinator.request(verb, offTunnelConfirmed: false) {
        case .started:
            switch verb {
            case .check: return (CLIExit.ok, t(.updCliCheckStarted))
            case .install: return (CLIExit.ok, t(.updCliInstallStarted))
            case .status:
                let view = coordinator.view()
                let line = UpdateText.status(view, now: coordinator.now, repository: coordinator.repository?.name, language: language)
                // What automatic checks wait for, on the same line (`CI: update status` names the DNS wait).
                guard let wait = view.waitNote else { return (CLIExit.ok, line) }
                return (CLIExit.ok, line + (language == .zhHans ? "；" : "; ") + t(wait))
            }
        case .needsConfirmation:
            // Said by what is missing: the route first, then DNS.
            let facts = coordinator.host.updateFacts()
            return (CLIExit.refused, t(facts.tunnelIsDefaultRoute && !facts.dnsThroughTunnel ? .updCliNeedsWindowDNS : .updCliNeedsWindow))
        case .busy: return (CLIExit.refused, t(.updMsgBusy))
        case .nothingToInstall: return (CLIExit.error, t(.updMsgNothingToInstall))
        case .noChannel: return (CLIExit.error, t(.updNoRepository))
        }
    }

    /// The wall clock as the host reads it.
    var now: Timestamp { host.updateFacts().now }
}

extension WindowModel {
    /// Whether "check now" or "install" would send a request without the VPN: the window asks
    /// first then. Installing what is here already asks nothing of the network.
    static func updateGoesOffVPN(_ action: WindowAction, input: WindowInput03) -> Bool {
        switch action {
        case .checkForUpdates: return input.update.canCheck && !input.update.throughVPN
        case .installUpdate: return input.update.canInstall && !input.update.throughVPN && !input.update.downloaded
        default: return false
        }
    }

    /// What the window is told of the coordinator's answer to `WindowEffect.update`.
    public static func updateAnswer(_ answer: UpdateRequestAnswer, language: Language) -> WindowAnswer {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        switch answer {
        case .started: return .done
        // The window asked already; the route changed in between. Said as it is, and asked again
        // at the next click.
        case .needsConfirmation: return .text(exitCode: CLIExit.error, output: t(.updMsgRouteChanged))
        case .busy: return .text(exitCode: CLIExit.error, output: t(.updMsgBusy))
        case .nothingToInstall: return .text(exitCode: CLIExit.error, output: t(.updMsgNothingToInstall))
        case .noChannel: return .text(exitCode: CLIExit.error, output: t(.updNoRepository))
        }
    }
}
