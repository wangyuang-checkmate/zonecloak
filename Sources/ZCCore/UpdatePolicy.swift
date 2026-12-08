import Foundation

// The agent's part of an update (0.4.0), the decisions only. The unprivileged agent does all the
// networking: it reads the channel's manifest, downloads the archive and its provenance bundle,
// and hands both to the root helper, which decides alone whether they are installed
// (`HelperUpdate`). Nothing the agent believes here is believed by the helper.
//
// `UpdatePolicy.next` is a pure function from the user's choice (`UpdateSettings`), what is kept
// between runs (`UpdateState`) and the facts of this moment (`UpdateFacts`) to the one next step.
// `UpdateCoordinator` carries the steps out through the macOS layer and feeds what came of them
// back into the state with the transitions below. The rules, and why:
//
// - Automatic checks: once after the agent starts, after a delay of one to ten minutes, and then
//   every 24 hours give or take an hour; never within an hour of the last one. Only while the
//   default route goes through a tunnel, so that GitHub sees the VPN's address. Deliberately NOT
//   "while the exit is verified": a build that can never verify the exit must still be able to
//   fetch its own fix. With the mode `off`, never.
// - What the user asks for by hand without a tunnel is asked back first: the request would go out
//   without the VPN (`UpdateStep.ask`).
// - The manifest only says a version exists. One that is not newer than what is installed, not a
//   release, for a newer macOS, or whose archive failed here in the last seven days is nothing
//   to do, and the state says which (`UpdateAssessment`).
// - `automatic`: download, then install at a quiet moment (no input for two minutes, or no
//   protected app running), never while the session is ending. Being frozen does NOT block an
//   install: the fix for a Mac that is frozen by mistake arrives this way. `notify`: tell once per
//   archive, and download and install when the user says so.
// - A failure is remembered by the archive's SHA-256, never by the version the manifest states:
//   a manifest somebody forged must not be able to put a genuine version on the list.
// - Once the helper has accepted, the agent expects to be replaced. The helper's result file
//   settles it; with none after ten minutes the install counts as failed.

/// What the user chose for updates.
public enum UpdateMode: String, Equatable, Sendable, Codable, CaseIterable {
    /// Download and install at a quiet moment.
    case automatic
    /// Say that there is one; download and install when the user presses "install".
    case notify
    /// No automatic check. "Check now" still works.
    case off
}

public struct UpdateSettings: Equatable, Sendable, Codable {
    public var mode: UpdateMode

    public init(mode: UpdateMode = .automatic) {
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey { case mode }

    // A mode this version does not know (a file from a newer one, or one edited by hand) is the
    // default, not an error: nothing in the file may stop the agent.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = ((try? container.decodeIfPresent(String.self, forKey: .mode)) ?? nil).flatMap(UpdateMode.init(rawValue:)) ?? .automatic
    }
}

/// Why an archive was not installed, as the agent remembers it.
public enum UpdateFailureKind: Equatable, Sendable, Codable {
    /// The helper refused it.
    case refused(UpdateRefusal)
    /// The helper proved and accepted it, the swap failed, and the job put everything back: the
    /// version from before runs (`UpdateResult.Outcome.rolledBack`).
    case swap(UpdateFailureWord)
    /// The helper proved and accepted it, the swap failed, and the job did not get everything back
    /// or no helper answered after it, or the job died (`UpdateResult.Outcome.failed`): what runs
    /// now is not known to be the version from before.
    case swapNotBack(UpdateFailureWord)
    /// The helper proved and accepted it, and no result came in time.
    case noResult
    /// It was handed to the helper and neither an answer nor a result ever came (the agent was
    /// stopped in between): whether it was proven is not known.
    case unsettled

    /// The archive's provenance was proven by the helper, and what failed was the swap on this
    /// Mac. The ONE kind of failure after which the window may show the Terminal install command
    /// (`UpdateText.failure`): in every other case whoever caused the failure could be the one who
    /// wrote what the user would then run.
    public var provenSwapFailure: Bool {
        switch self {
        case .swap, .swapNotBack, .noResult: return true
        case .refused, .unsettled: return false
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, word }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let word = try container.decodeIfPresent(String.self, forKey: .word)
        func corrupt() -> DecodingError {
            DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown failure")
        }
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "refused":
            guard let refusal = word.flatMap(UpdateRefusal.init(rawValue:)) else { throw corrupt() }
            self = .refused(refusal)
        case "swap", "swapNotBack":
            guard let failure = word.flatMap(UpdateFailureWord.init(rawValue:)) else { throw corrupt() }
            self = kind == "swap" ? .swap(failure) : .swapNotBack(failure)
        case "noResult": self = .noResult
        case "unsettled": self = .unsettled
        default: throw corrupt()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .refused(let refusal):
            try container.encode("refused", forKey: .kind)
            try container.encode(refusal.rawValue, forKey: .word)
        case .swap(let word):
            try container.encode("swap", forKey: .kind)
            try container.encode(word.rawValue, forKey: .word)
        case .swapNotBack(let word):
            try container.encode("swapNotBack", forKey: .kind)
            try container.encode(word.rawValue, forKey: .word)
        case .noResult: try container.encode("noResult", forKey: .kind)
        case .unsettled: try container.encode("unsettled", forKey: .kind)
        }
    }
}

/// What the agent keeps about updates between runs. No address and no path is in it.
public struct UpdateState: Equatable, Sendable, Codable {
    /// How a look at the channel ended.
    public enum CheckOutcome: String, Equatable, Sendable, Codable {
        /// The manifest was read (what it means for this Mac is `UpdatePolicy.assess`, asked anew
        /// whenever it matters).
        case read
        /// The channel could not be reached, or answered with something else than the file.
        case unreachable
        /// What came is no manifest.
        case unreadable
    }

    public struct Check: Equatable, Sendable, Codable {
        public var at: Timestamp
        public var outcome: CheckOutcome

        public init(at: Timestamp, outcome: CheckOutcome) {
            self.at = at
            self.outcome = outcome
        }
    }

    /// An archive handed to the helper.
    public struct InFlight: Equatable, Sendable, Codable {
        public var zipSHA256: String
        /// The version the HELPER read from the proven bundle, once it has accepted; `nil` until
        /// then. Never the manifest's word.
        public var acceptedVersion: ReleaseVersion?
        public var since: Timestamp

        public init(zipSHA256: String, acceptedVersion: ReleaseVersion? = nil, since: Timestamp) {
            self.zipSHA256 = zipSHA256
            self.acceptedVersion = acceptedVersion
            self.since = since
        }
    }

    public struct Failure: Equatable, Sendable, Codable {
        public var zipSHA256: String
        public var kind: UpdateFailureKind
        public var at: Timestamp
        /// The version the helper proved, for the install command of a proven swap failure; `nil`
        /// whenever the helper did not prove one.
        public var provenVersion: ReleaseVersion?

        public init(zipSHA256: String, kind: UpdateFailureKind, at: Timestamp, provenVersion: ReleaseVersion? = nil) {
            self.zipSHA256 = zipSHA256
            self.kind = kind
            self.at = at
            self.provenVersion = provenVersion
        }
    }

    public struct Installed: Equatable, Sendable, Codable {
        public var version: ReleaseVersion
        public var at: Timestamp

        public init(version: ReleaseVersion, at: Timestamp) {
            self.version = version
            self.at = at
        }
    }

    public var lastCheck: Check?
    /// What the channel last named, as it was read. Not believed: whether it is anything to do is
    /// asked of `UpdatePolicy.assess` each time.
    public var available: UpdateManifest?
    /// SHA-256 of the archive that lies in the updates folder with its bundle, checked against the
    /// manifest when it was downloaded.
    public var downloadedSHA256: String?
    public var installing: InFlight?
    /// The newest last; at most `UpdatePolicy.maxFailures`.
    public var failures: [Failure] = []
    /// SHA-256 of the archive the user was last told about (`notify`): each is told once.
    public var notifiedSHA256: String?
    public var lastInstalled: Installed?
    /// Nothing is fetched automatically before this time: set after a download that failed.
    public var retryAfter: Timestamp?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case lastCheck, available, downloadedSHA256, installing, failures, notifiedSHA256, lastInstalled, retryAfter
    }

    // Any part that cannot be read starts afresh (as `AgentState`): the file is the user's to
    // write, and a manifest or a version in it is held to the same rules as one from the network.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func part<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? container.decodeIfPresent(type, forKey: key)) ?? nil
        }
        lastCheck = part(Check.self, .lastCheck)
        available = part(UpdateManifest.self, .available)
        downloadedSHA256 = part(String.self, .downloadedSHA256).flatMap { UpdateManifest.isSHA256($0) ? $0 : nil }
        installing = part(InFlight.self, .installing).flatMap { UpdateManifest.isSHA256($0.zipSHA256) ? $0 : nil }
        failures = Array((part([Failure].self, .failures) ?? []).filter { UpdateManifest.isSHA256($0.zipSHA256) }
            .suffix(UpdatePolicy.maxFailures))
        notifiedSHA256 = part(String.self, .notifiedSHA256).flatMap { UpdateManifest.isSHA256($0) ? $0 : nil }
        lastInstalled = part(Installed.self, .lastInstalled)
        retryAfter = part(Timestamp.self, .retryAfter)
    }
}

extension ReleaseVersion: Codable {
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let version = ReleaseVersion(text) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "not a version"))
        }
        self = version
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// What the user just asked for.
public enum UpdateRequest: Equatable, Sendable {
    /// "Check now". `offTunnelConfirmed`: the user said yes to a request that goes out without the VPN.
    case check(offTunnelConfirmed: Bool)
    /// "Install".
    case install(offTunnelConfirmed: Bool)
}

/// The facts of this moment, each gathered by the macOS layer.
public struct UpdateFacts: Equatable, Sendable {
    public var now: Timestamp
    /// When this agent started (wall clock).
    public var startedAt: Timestamp
    /// A number in 0..<1, drawn once when the agent started: the schedule's jitter. It is no
    /// identifier (it is never sent, and a new one is drawn at every start).
    public var jitter: Double
    /// A check was made since this agent started.
    public var checkedSinceStart: Bool
    /// `ZCVersion` of the running app.
    public var installedVersion: String
    /// The running macOS; `nil` when it could not be read.
    public var systemVersion: String?
    /// The default route goes through a tunnel interface.
    public var tunnelIsDefaultRoute: Bool
    /// The system's DNS is answered through the tunnel too (0.4.1): every server of its default
    /// resolver is reached through a tunnel and the resolver is bound to no physical interface.
    /// `false` when it is not known: the name of the update host would otherwise be looked up by
    /// the network's DNS, outside the VPN.
    public var dnsThroughTunnel: Bool
    /// Seconds since the last keyboard or pointer input; `nil` when not known.
    public var secondsSinceInput: Double?
    public var protectedAppRunning: Bool
    public var sessionEnding: Bool
    public var request: UpdateRequest?

    public init(now: Timestamp, startedAt: Timestamp, jitter: Double, checkedSinceStart: Bool, installedVersion: String,
                systemVersion: String?, tunnelIsDefaultRoute: Bool, dnsThroughTunnel: Bool = false, secondsSinceInput: Double?,
                protectedAppRunning: Bool,
                sessionEnding: Bool, request: UpdateRequest? = nil) {
        self.now = now
        self.startedAt = startedAt
        self.jitter = jitter
        self.checkedSinceStart = checkedSinceStart
        self.installedVersion = installedVersion
        self.systemVersion = systemVersion
        self.tunnelIsDefaultRoute = tunnelIsDefaultRoute
        self.dnsThroughTunnel = dnsThroughTunnel
        self.secondsSinceInput = secondsSinceInput
        self.protectedAppRunning = protectedAppRunning
        self.sessionEnding = sessionEnding
        self.request = request
    }
}

extension UpdateFacts {
    /// A request leaves through the VPN as a whole: its route, and the lookup of the host's name
    /// before it. Nothing goes out by itself otherwise, and what the user asks for is asked first.
    public var throughVPN: Bool { tunnelIsDefaultRoute && dnsThroughTunnel }
}

/// Whether the system's DNS is answered through the tunnel, for the updater (0.4.1, U15.1 E): the
/// environment check's classification of each server of the default resolver
/// (`EnvironmentParse.dnsPath`), which the macOS layer reads (`scutil --dns`, resolver #1, and the
/// interface it is bound to). Every server reached through a tunnel: through. For a server
/// elsewhere the interface the resolver is bound to decides, when it is bound, else the route
/// (`dnsPath`). A server on this Mac (a client's DNS, a forwarder) is `.local` whatever interface
/// the resolver is bound to, as the lock and the environment check take it (the 0.3.1 field fix:
/// a query to 127.0.0.0/8 or ::1 never leaves the Mac), and counts only on the helper's word: it
/// answers, protection is on, the session is not ending, and its lock names neither `.dnsUnknown`
/// nor `.dnsOutsideTunnel` (the lock lists every reason that holds while it is on, and none while
/// it is off), and it has decided at all: a helper that has just started holds `LockState.fresh`,
/// frozen with no reason and no clear period, for it has checked nothing yet (`LockState.undecided`;
/// security review 0.4.1). Anything else, and anything not known: not through.
public enum UpdateDNSGate {
    public static func throughTunnel(servers: [String], bound: EnvironmentFacts.Path?, route: (String) -> EnvironmentFacts.Path,
                                     helper: HelperStatus?, helperReachable: Bool) -> Bool {
        guard !servers.isEmpty else { return false }
        let localVouched: Bool = {
            guard helperReachable, let helper = helper, helper.enabled, !helper.sessionEnding, !helper.lock.undecided else { return false }
            return !helper.lock.reasons.contains(.dnsUnknown) && !helper.lock.reasons.contains(.dnsOutsideTunnel)
        }()
        return servers.allSatisfy { server in
            switch EnvironmentParse.dnsPath(server: server, boundInterface: bound, route: { route(server) }) {
            case .tunnel: return true
            case .local: return localVouched
            case .physical, .none, .unknown: return false
            }
        }
    }
}

/// What a manifest means for this Mac now.
public enum UpdateAssessment: Equatable, Sendable {
    /// Newer, a release, for this system, and not failed lately: something to do.
    case applicable
    case notNewer
    case notRelease
    case systemTooOld
    /// Its archive failed here within `UpdatePolicy.failureMemory`.
    case failedBefore(UpdateState.Failure)
}

public enum UpdateStep: Equatable, Sendable {
    /// Nothing now. `until`: when to ask again although nothing has changed; `nil` when only a
    /// change of the facts can change the answer.
    case idle(until: Timestamp?)
    /// Ask the user first: what they asked for goes out without the VPN.
    case ask(UpdateRequest)
    /// Read the channel's manifest.
    case check
    /// Download the provenance bundle and the archive.
    case download(UpdateManifest)
    /// The archive is here; the install waits for a quiet moment.
    case waitForQuiet(UpdateManifest, until: Timestamp?)
    /// Hand the downloaded archive to the helper.
    case install(UpdateManifest)
    /// Tell the user that this version is available (once).
    case notify(UpdateManifest)
    /// The install in flight has had no result for too long: it failed.
    case expire(UpdateState.InFlight)
}

public enum UpdatePolicy {
    /// The first automatic check comes this long after the agent starts: one to ten minutes.
    public static let startDelay: ClosedRange<Double> = 60...600
    /// Between automatic checks: 24 hours, give or take an hour.
    public static let checkInterval: Double = 24 * 3600
    public static let checkJitter: Double = 3600
    /// After a check that did not reach the channel the next one comes sooner.
    public static let retryInterval: Double = 3600
    /// No automatic check within this of the last one, whatever the schedule says (an agent that
    /// is restarted often does not ask often).
    public static let minimumInterval: Double = 3600
    /// The user has not touched the Mac for this long: a quiet moment.
    public static let quietAfter: Double = 120
    /// How long an archive that failed is left alone.
    public static let failureMemory: Double = 7 * 24 * 3600
    public static let maxFailures = 16
    /// An install the helper accepted has its result within seconds; after this it failed.
    public static let installLimit: Double = 600

    /// What a manifest means for this Mac now. An installed version or a system that cannot be
    /// read is no reason to hold an update back: the helper judges both again from root's own
    /// facts, and refuses what is not newer.
    public static func assess(_ manifest: UpdateManifest, state: UpdateState, facts: UpdateFacts) -> UpdateAssessment {
        guard manifest.version.isRelease else { return .notRelease }
        if let installed = ReleaseVersion(facts.installedVersion), !(installed < manifest.version) { return .notNewer }
        if let system = facts.systemVersion.flatMap(SystemVersion.init), system < manifest.minimumSystem { return .systemTooOld }
        if let failure = recentFailure(of: manifest.zipSHA256, state: state, now: facts.now) { return .failedBefore(failure) }
        return .applicable
    }

    /// The last failure of this archive, when it is younger than `failureMemory`. One from a time
    /// after now (the clock was set back) counts: it is not older than seven days.
    public static func recentFailure(of zipSHA256: String, state: UpdateState, now: Timestamp) -> UpdateState.Failure? {
        state.failures.last { $0.zipSHA256 == zipSHA256 && now - $0.at < failureMemory }
    }

    /// When the next automatic check is due.
    public static func nextCheck(state: UpdateState, facts: UpdateFacts) -> Timestamp {
        let jitter = min(max(facts.jitter.isFinite ? facts.jitter : 0, 0), 1)
        let atStart = facts.startedAt + startDelay.lowerBound + jitter * (startDelay.upperBound - startDelay.lowerBound)
        // A last check that lies after now (the clock was set back) says nothing about when.
        guard let last = state.lastCheck, last.at <= facts.now else { return atStart }
        let scheduled: Timestamp
        switch last.outcome {
        case .read: scheduled = last.at + checkInterval + (jitter * 2 - 1) * checkJitter
        case .unreachable, .unreadable: scheduled = last.at + retryInterval
        }
        // The first check of a run keeps its delay however long ago the last one was: right after
        // a start (a login, a wake) the tunnel is often not up yet, and the start is not announced.
        let floor = last.at + minimumInterval
        return max(facts.checkedSinceStart ? scheduled : atStart, floor)
    }

    /// A quiet moment: the user has not touched the Mac for two minutes, or no protected app runs
    /// (nothing would be seen to pause).
    public static func isQuiet(_ facts: UpdateFacts) -> Bool {
        if !facts.protectedAppRunning { return true }
        guard let idle = facts.secondsSinceInput else { return false }
        return idle >= quietAfter
    }

    /// The one next step.
    public static func next(settings: UpdateSettings, state: UpdateState, facts: UpdateFacts) -> UpdateStep {
        // An install in flight comes before everything: the agent is about to be replaced, and
        // nothing else is started under it.
        if let flight = state.installing {
            let age = facts.now - flight.since
            // An age below zero (the clock was set back) measures nothing: no result will be waited for longer.
            if !(age >= 0) || age >= installLimit { return .expire(flight) }
            return .idle(until: flight.since + installLimit)
        }

        let applicable = state.available.flatMap { assess($0, state: state, facts: facts) == .applicable ? $0 : nil }
        let downloaded = applicable.map { $0.zipSHA256 == state.downloadedSHA256 } ?? false

        // What the user asked for by hand.
        switch facts.request {
        case .check(let confirmed)?:
            if !facts.throughVPN && !confirmed { return .ask(.check(offTunnelConfirmed: true)) }
            return .check
        case .install(let confirmed)?:
            guard let manifest = applicable else { return .idle(until: nil) }
            if downloaded {
                // The user's word is the quiet moment. Only a session that ends is waited out.
                return facts.sessionEnding ? .waitForQuiet(manifest, until: nil) : .install(manifest)
            }
            if !facts.throughVPN && !confirmed { return .ask(.install(offTunnelConfirmed: true)) }
            return .download(manifest)
        case nil:
            break
        }

        guard settings.mode != .off else { return .idle(until: nil) }

        // The schedule first: a look at the channel is small, and may name a newer version than
        // the one that waits here.
        let due = nextCheck(state: state, facts: facts)
        if facts.now >= due && facts.throughVPN { return .check }
        let wake: Timestamp? = facts.throughVPN ? due : nil

        guard let manifest = applicable else { return .idle(until: wake) }
        switch settings.mode {
        case .off:
            return .idle(until: nil)
        case .notify:
            if state.notifiedSHA256 != manifest.zipSHA256 { return .notify(manifest) }
            return .idle(until: wake)
        case .automatic:
            // After a download that broke, or a helper that was busy or silent: not again at once.
            // A time further away than the pause itself (the clock was set back) holds nothing.
            if let retry = state.retryAfter, facts.now < retry, retry - facts.now <= retryInterval {
                return .idle(until: min(retry, wake ?? retry))
            }
            if !downloaded {
                guard facts.throughVPN else { return .idle(until: nil) }
                return .download(manifest)
            }
            if facts.sessionEnding { return .waitForQuiet(manifest, until: nil) }
            if isQuiet(facts) { return .install(manifest) }
            // Still in use: ask again when the two minutes could be over.
            let idle = max(0, facts.secondsSinceInput ?? 0)
            return .waitForQuiet(manifest, until: facts.now + max(1, quietAfter - idle))
        }
    }
}

// MARK: - Transitions

extension UpdateState {
    /// A look at the channel ended with these bytes, or with none.
    public mutating func checked(_ answer: Result<Data, UpdateFetchError>, now: Timestamp) {
        switch answer {
        case .failure:
            lastCheck = Check(at: now, outcome: .unreachable)
        case .success(let data):
            guard let manifest = UpdateManifest.parse(data) else {
                lastCheck = Check(at: now, outcome: .unreadable)
                return
            }
            lastCheck = Check(at: now, outcome: .read)
            if manifest != available {
                available = manifest
                // What lies in the folder belongs to another archive.
                if downloadedSHA256 != manifest.zipSHA256 { downloadedSHA256 = nil }
                retryAfter = nil
            }
        }
    }

    /// The download of a manifest's archive ended. `zip` is what the transport wrote: it counts
    /// only when it is exactly what the manifest named, by size and by SHA-256. A convenience
    /// only (the helper hashes its own copy): it keeps the helper from being asked about a file
    /// that is plainly not the one.
    /// - Returns: whether the archive is here now.
    @discardableResult
    public mutating func downloaded(_ manifest: UpdateManifest, zip: Result<UpdateFetched, UpdateFetchError>, now: Timestamp) -> Bool {
        if case .success(.file(let name, let bytes, let digest)) = zip,
           name == manifest.zipName, bytes == manifest.zipBytes, digest == manifest.zipSHA256 {
            downloadedSHA256 = manifest.zipSHA256
            retryAfter = nil
            return true
        }
        // Not remembered against the archive: a download that broke, or a file somebody else put
        // behind the name, says nothing about the published build. Tried again in an hour.
        downloadedSHA256 = nil
        retryAfter = now + UpdatePolicy.retryInterval
        return false
    }

    /// The archive is being handed to the helper. Kept (and saved) BEFORE the request leaves: the
    /// agent may be replaced before the answer comes.
    public mutating func submitted(_ manifest: UpdateManifest, now: Timestamp) {
        installing = InFlight(zipSHA256: manifest.zipSHA256, since: now)
    }

    /// The helper answered the submission; `nil` when it did not answer at all.
    /// - Returns: the failure to tell the user about, when there is one.
    @discardableResult
    public mutating func answered(_ reply: UpdateReply?, now: Timestamp) -> Failure? {
        guard var flight = installing else { return nil }
        switch reply {
        case .accepted(let version)?:
            flight.acceptedVersion = version
            installing = flight
            return nil
        case .refused(.busy)?, nil:
            // Another update is under way, or the helper is silent: nothing is known against this
            // archive. Tried again later.
            installing = nil
            retryAfter = now + UpdatePolicy.retryInterval
            return nil
        case .refused(let refusal)?:
            installing = nil
            // Nothing of a refused archive stays (the coordinator empties the folder).
            downloadedSHA256 = nil
            return remember(Failure(zipSHA256: flight.zipSHA256, kind: .refused(refusal), at: now))
        }
    }

    /// What settling an install gave.
    public enum Settled: Equatable, Sendable {
        case installed(ReleaseVersion)
        case failed(Failure)
    }

    /// The helper's result file was read. It settles the install in flight when it is the word on
    /// this very attempt: about the same archive, and written at or after the second the archive
    /// was handed over (the job writes whole seconds). Any other result is not news: an older
    /// update's stays in the helper's folder, and so does the result of an EARLIER attempt at the
    /// same archive (one that failed is tried again after some days), which must not settle the
    /// attempt that is under way now.
    public mutating func settled(_ result: UpdateResult, now: Timestamp) -> Settled? {
        guard let flight = installing, flight.zipSHA256 == result.zipSHA256, result.at >= flight.since.rounded(.down) else { return nil }
        installing = nil
        switch result.outcome {
        case .installed:
            return finishInstalled(result.version, now: now)
        case .rolledBack(let word):
            downloadedSHA256 = nil
            return .failed(remember(Failure(zipSHA256: flight.zipSHA256, kind: .swap(word), at: now, provenVersion: result.version)))
        case .failed(let word):
            downloadedSHA256 = nil
            return .failed(remember(Failure(zipSHA256: flight.zipSHA256, kind: .swapNotBack(word), at: now, provenVersion: result.version)))
        }
    }

    /// The install in flight had no result in time (`UpdateStep.expire`). When the running app is
    /// already the version the helper accepted, the swap evidently happened and only the result
    /// is missing. An agent that was replaced before the helper's answer reached it never learned
    /// that version: it then goes by the version the channel named for this very archive. What it
    /// reports as installed is in both cases the running app's own version, nobody else's word.
    public mutating func expired(installedVersion: String, now: Timestamp) -> Settled? {
        guard let flight = installing else { return nil }
        installing = nil
        let expected = flight.acceptedVersion ?? available.flatMap { $0.zipSHA256 == flight.zipSHA256 ? $0.version : nil }
        if let expected = expected, let installed = ReleaseVersion(installedVersion), !(installed < expected) {
            return finishInstalled(installed, now: now)
        }
        downloadedSHA256 = nil
        let kind: UpdateFailureKind = flight.acceptedVersion == nil ? .unsettled : .noResult
        return .failed(remember(Failure(zipSHA256: flight.zipSHA256, kind: kind, at: now, provenVersion: flight.acceptedVersion)))
    }

    private mutating func finishInstalled(_ version: ReleaseVersion, now: Timestamp) -> Settled {
        available = nil
        downloadedSHA256 = nil
        retryAfter = nil
        lastInstalled = Installed(version: version, at: now)
        return .installed(version)
    }

    @discardableResult
    mutating func remember(_ failure: Failure) -> Failure {
        failures.append(failure)
        if failures.count > UpdatePolicy.maxFailures { failures.removeFirst(failures.count - UpdatePolicy.maxFailures) }
        return failure
    }
}

// MARK: - Kept between runs

/// The agent's update file: the user's choice and the state, next to its other files
/// (`Store.updateURL`).
public struct UpdatePersisted: Equatable, Sendable, Codable {
    public static let currentSchema = 1

    public var schemaVersion = UpdatePersisted.currentSchema
    public var settings = UpdateSettings()
    public var state = UpdateState()

    public init(settings: UpdateSettings = UpdateSettings(), state: UpdateState = UpdateState()) {
        self.settings = settings
        self.state = state
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, settings, state }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? UpdatePersisted.currentSchema
        settings = (try? container.decodeIfPresent(UpdateSettings.self, forKey: .settings)) ?? UpdateSettings()
        state = (try? container.decodeIfPresent(UpdateState.self, forKey: .state)) ?? UpdateState()
    }
}

extension Store {
    /// `<home>/update.json` (0600, written atomically like the agent's other files).
    public var updateURL: URL { home.appendingPathComponent("update.json") }

    /// The update file; a fresh one when there is none, it cannot be read, or a newer version
    /// wrote it. Unlike the agent's state an unreadable one is simply replaced at the next save:
    /// nothing in it is worth keeping aside.
    public func loadUpdate() -> UpdatePersisted {
        guard let data = readOwnFile(updateURL, limit: Store.fileLimit), let kept = try? StateCoding.decode(UpdatePersisted.self, from: data),
              kept.schemaVersion <= UpdatePersisted.currentSchema else { return UpdatePersisted() }
        return kept
    }

    public func saveUpdate(_ kept: UpdatePersisted) throws {
        try writeAtomically(try StateCoding.encode(kept), to: updateURL)
    }
}
