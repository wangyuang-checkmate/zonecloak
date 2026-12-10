import Foundation

// The agent's half of the protection (0.3.0, spec v2 §4): what the app does all day while it runs
// as the user's LaunchAgent. It measures, reports and, only when the helper is gone, freezes:
//
// - It reads the VPN client every two seconds (cheaply: the endpoint that answered last; a full
//   discovery every minute, after a read that failed, and at most every ten seconds while nothing
//   can be read). A change of the node at the end of the client's GLOBAL group moves the node
//   epoch on: a counter seeded from the agent's start time in milliseconds, so that it never
//   repeats across restarts and a node the helper confirmed with an earlier agent never passes
//   for the node now. ExitFollow hears of the change before the next report is built, so the
//   report that says "another node" also says "unconfirmed" (spec v2 §2.3; WP1 item 1).
// - It sends the helper a heartbeat every five seconds, and at once when anything the helper
//   decides by changed: the exit, the client (node, mode, TUN), DNS, Location Services; and at
//   once with the apps it saw start while the helper's lock holds, which the helper only takes as
//   a reason to look at the process table now.
// - It drives ExitFollow. Requests are made only while the helper's own route check is clear
//   (spec v2 §4: "the helper's route check gates"): the helper answers, protection is on, and its
//   lock names no reason of the network kind. Without that, an echo could leave outside the
//   tunnel and show this network's address to a third party.
// - It submits every exit ExitFollow proposes, keeps the last submission, and submits it again
//   when the helper says unconfirmed while ExitFollow says confirmed in that zone: the helper
//   restarted, protection came back on, or a refusal was for a passing reason. At most once every
//   thirty seconds (WP1's open Major: re-submission liveness). ExitFollow proposes every new
//   address it locates and never the same one twice, so whenever it says confirmed, the last
//   proposal is the exit it confirmed. The helper answers "refused" to an exit sent again in the
//   zone it has accepted already, and counts that exit from then on; so the window is told "the
//   exit was not taken" only once a status the agent asked for after such an answer still says
//   unconfirmed (`RefusalCheck`).
// - It probes DNS for the client's fake-IP mode every minute, at once after a change of the
//   network or a wake and once more two seconds after it, and says with each word which DNS
//   servers it was probed under; it reads Location Services every five seconds (the helper checks
//   its own fix by their effect, spec v2 §1).
// - When the helper has not answered for `ProtectionSnapshot.helperSilenceLimit` seconds of awake
//   time, it freezes the protected apps itself (spec v2 §4; review: escape-paths): only its own
//   user's processes, the list the helper gave last. When the helper answers again, it lets them
//   go on, or, when the helper's lock holds too, leaves them stopped for the helper, which
//   continues them itself (a SIGCONT from the agent would let them run for the moment until the
//   helper stopped them again). While the user's session is ending it freezes nothing: a stopped
//   app cannot answer the request to quit (review: logout-with-frozen-apps). Nor does a copy that
//   is not installed: it has no helper to stand in for, and its window says that it freezes
//   nothing (field review LOCK-5).
// - It says `.changed` whenever what the window and the menu show differs from what they showed
//   when it last said so, also when only time made the difference (the helper's silence reaching
//   the limit): an open window is redrawn on that word alone (field review LOCK-2, WINDOW-3).
//
// A pure state machine like ExitFollow: events in, actions out, both clocks handed in. The glue
// (the app) carries the actions out and reports their outcomes as events. Nothing here prints a
// zone, an address or a node: the description of every type says what it is without them.

/// The two clocks the agent goes by.
public struct AgentTime: Equatable, Sendable, CustomStringConvertible {
    /// Seconds since 1970: what ExitFollow and records go by.
    public var wall: Timestamp
    /// Seconds on a clock that never goes back and stands still while the Mac sleeps (awake time):
    /// what intervals and the helper's silence are measured with. A helper that answered just
    /// before a long sleep has not been silent for the length of the sleep.
    public var mono: Double

    public init(wall: Timestamp, mono: Double) {
        self.wall = wall
        self.mono = mono
    }

    public var description: String { "time \(wall) (awake \(mono))" }
}

/// How often the agent does what it does, in seconds.
public struct ProtectionAgentTiming: Equatable, Sendable {
    /// Between two reads of the client.
    public var clientRead: Double = 2
    /// The longest a cached endpoint is trusted before the client is discovered afresh.
    public var discovery: Double = 60
    /// The least time between two full discoveries while nothing could be read: discovering reads
    /// the process table and the client's files, and a Mac without a client would do it every
    /// two seconds otherwise.
    public var discoveryWhileUnread: Double = 10
    public var heartbeat: Double = 5
    public var dnsProbe: Double = 60
    /// After a change of the network or a wake, DNS is probed at once and once more this long after
    /// the change: right after it the system's resolver can still answer from the configuration
    /// before it, and that answer would otherwise stand for a minute (review LOCK-1). The probe no
    /// longer asks through the resolver (0.4.1): every server it asks, on this Mac or through the
    /// tunnel, is asked itself and answers for itself at once (`DNSProbe.word`).
    public var dnsSettle: Double = 2
    public var locationRead: Double = 5
    /// The least time between two submissions of the same exit.
    public var resubmitGap: Double = 30

    public init() {}
}

/// What the agent keeps on disk (its state directory, 0600): nothing that names an address, a
/// zone or a node.
public struct ProtectionAgentPersisted: Equatable, Codable, Sendable {
    public var exitFollow: ExitFollowPersisted
    /// The protected apps as the helper last listed them (with the paths it resolved): what the
    /// agent freezes itself while the helper is silent, after a restart of the agent too.
    public var protectedApps: [ProtectedApp]
    /// Whether protection was on as the helper last said (`nil`: it never said): an administrator's
    /// "off" holds for the agent's own freeze after a restart of the agent too, while the helper
    /// does not answer (review: protection-off-forgotten-on-restart).
    public var enabled: Bool?
    /// Fields a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as read:
    /// written back unchanged, never interpreted.
    public private(set) var unknownFields: [String: JSONValue] = [:]

    public init(exitFollow: ExitFollowPersisted = ExitFollowPersisted(), protectedApps: [ProtectedApp] = [], enabled: Bool? = nil) {
        self.exitFollow = exitFollow
        self.protectedApps = protectedApps
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case exitFollow, protectedApps, enabled
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A file from before a field existed lacks it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        exitFollow = (try? container.decodeIfPresent(ExitFollowPersisted.self, forKey: .exitFollow)) ?? ExitFollowPersisted()
        protectedApps = (try? container.decodeIfPresent([ProtectedApp].self, forKey: .protectedApps)) ?? []
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil
        unknownFields = UnknownKeys.read(from: decoder, known: ProtectionAgentPersisted.knownKeys)
    }

    // As the synthesized form wrote it up to 0.4.0, then what a later version wrote.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(exitFollow, forKey: .exitFollow)
        try container.encode(protectedApps, forKey: .protectedApps)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try UnknownKeys.write(unknownFields, to: encoder, known: ProtectionAgentPersisted.knownKeys)
    }
}

public enum ProtectionAgentEvent: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// A wake-up the agent asked for, or any moment the glue wants it to look at the clocks.
    case tick
    /// What a read of the client found; `full` when it was a full discovery.
    case clientRead(ClientObservation, full: Bool)
    /// The helper answered a request the agent made.
    case helperAnswered(HelperRequest, HelperReply)
    /// The helper did not answer it: no connection, a timeout, an answer that could not be read.
    case helperFailed(HelperRequest)
    /// The primary interface, the default route, the DNS servers or the proxy settings changed.
    case networkChanged
    case woke
    /// The user asked for a check of the exit now (or an administrator's "follow again" went through).
    case manualCheck
    case exitAnswer(requestID: Int, result: SyncAnswer)
    case clientConnections([ClientConnection], proxies: [String: ClientProxy])
    /// The answer to `.readClientConnections` for a VPN with its own daemon: the exit address
    /// its daemon stands behind (`DaemonVPNObservation.vouchedExit`), `nil` when there is none.
    case daemonExit(IPAddress?)
    /// The DNS probe's answer: fake-IP (`true`), real answers or none (`false`), or not known; and
    /// which DNS it is a word on (`DNSProbe.Reading.servers`: the digest of the system's DNS
    /// servers while the probe ran; `nil` when they are not known, and the helper then takes no
    /// word from it).
    case dnsProbed(Bool?, under: String? = nil)
    case locationServices(Bool?)
    /// An app started (the workspace's launch notice): a hint for the helper.
    case appLaunched(Int32)
    /// The user's session is ending (logout, restart, shut down).
    case sessionEnding
    /// The session goes on after all.
    case sessionResumed

    public var description: String {
        switch self {
        case .tick: return "tick"
        case .clientRead(_, let full): return full ? "client discovered" : "client read"
        case .helperAnswered(let request, let reply): return "helper answered \(request): \(reply)"
        case .helperFailed(let request): return "helper did not answer \(request)"
        case .networkChanged: return "network changed"
        case .woke: return "woke"
        case .manualCheck: return "manual check"
        case .exitAnswer(let id, _): return "answer to request \(id)"
        case .clientConnections(let connections, _): return "client connections (\(connections.count))"
        case .daemonExit(let address): return "the daemon's exit (\(address == nil ? "none" : "an address"))"
        case .dnsProbed(let value, _): return "dns probed (\(value.map { $0 ? "fake-IP" : "not fake-IP" } ?? "unknown"))"
        case .locationServices(let value): return "location services (\(value.map { $0 ? "on" : "off" } ?? "unknown"))"
        case .appLaunched(let pid): return "app launched (\(pid))"
        case .sessionEnding: return "session ending"
        case .sessionResumed: return "session resumed"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum ProtectionAgentAction: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Read the client: a full discovery, or the endpoint that answered last.
    case readClient(full: Bool)
    /// Send this to the helper; the answer comes back as `.helperAnswered` or `.helperFailed`.
    case send(HelperRequest)
    /// One HTTPS GET of ExitFollow's; its outcome comes back as `.exitAnswer`.
    case exitRequest(SyncRequest)
    /// Read the client's connections and proxies now, for `.clientConnections`.
    case readClientConnections
    /// Resolve a fresh random name, for `.dnsProbed`.
    case probeDNS
    case readLocationServices
    /// `persisted` changed: write it.
    case persist
    /// Stop these apps' processes of the agent's own user, and keep stopping newcomers, until told
    /// otherwise. Sent again when the list changes.
    case freezeOwn([ProtectedApp])
    /// Let go on what the agent stopped.
    case thawOwn
    /// Forget what the agent stopped without letting it go on: the helper's lock holds, and the
    /// helper stops and continues those processes now.
    case releaseOwn
    /// What the window and the menu show may have changed.
    case changed
    /// Send `.tick` no later than this awake time. Each step states the whole need.
    case wake(atMono: Double)

    public var description: String {
        switch self {
        case .readClient(let full): return full ? "discover the client" : "read the client"
        case .send(let request): return "send \(request)"
        case .exitRequest(let request): return "exit \(request)"
        case .readClientConnections: return "read the client's connections"
        case .probeDNS: return "probe DNS"
        case .readLocationServices: return "read Location Services"
        case .persist: return "persist"
        case .freezeOwn(let apps): return "freeze \(apps.count) apps"
        case .thawOwn: return "thaw what the agent froze"
        case .releaseOwn: return "leave what the agent froze to the helper"
        case .changed: return "changed"
        case .wake(let at): return "wake at \(at)"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What a read of the client should be at a given moment.
public enum ClientReadPlan: Equatable, Sendable {
    case full
    case cached
    /// Nothing worth reading: no endpoint answered, and the last discovery was moments ago.
    case skip

    /// - Parameters:
    ///   - lastFull: when the last full discovery finished (awake time), `nil` when there was none.
    ///   - lastRead: whether the last read gave the client's state.
    ///   - lastWasCachedFailure: the last read used the cached endpoint and it did not answer.
    public static func next(at mono: Double, lastFull: Double?, lastRead: Bool, lastWasCachedFailure: Bool,
                            timing: ProtectionAgentTiming) -> ClientReadPlan {
        guard let full = lastFull, mono.isFinite, full.isFinite, mono >= full else { return .full }
        if mono - full >= timing.discovery || lastWasCachedFailure { return .full }
        if lastRead { return .cached }
        return mono - full >= timing.discoveryWhileUnread ? .full : .skip
    }
}

/// How the agent's own freeze stands (the fallback while the helper is silent).
public enum AgentOwnFreeze: String, Equatable, Sendable {
    case none
    case frozen
}

/// What the agent makes of a "refused" to an exit it sent again. The answer alone says nothing:
/// the helper never says why (`HelperVerdict.reply`), and it answers "refused" to an exit in the
/// zone it has accepted already, which it goes on to count. That is the answer a helper gives
/// that restarted, that heard the agent say unconfirmed across a wake, a change of the network or
/// a session that ended and went on, or that holds an administrator's zone. Whether the exit
/// counts is in the helper's status, and only in one it composed after it looked at the exit: one
/// that answers a heartbeat sent after the "refused" came back (second review round, LOCK-6).
enum RefusalCheck: Equatable, Sendable {
    /// Nothing to find out.
    case none
    /// The exit sent again came back refused, and no heartbeat has gone out since.
    case refused
    /// The heartbeat under way went out after the "refused": the status that answers it decides.
    case asked

    /// An exit sent again came back refused.
    mutating func noteRefused() {
        if self == .none { self = .refused }
    }

    /// A heartbeat goes out.
    mutating func noteHeartbeatSent() {
        if self == .refused { self = .asked }
    }

    /// The heartbeat under way was answered, with a status or with something else, or not at all.
    /// Returns whether that settles a refusal: the status of a heartbeat that asked for the
    /// helper's word, which says the exit is still unconfirmed while sending it again is wanted
    /// (`stillWanted`, by that status). An answer that is no status asks again with the next
    /// heartbeat.
    mutating func heartbeatSettled(status: Bool, stillWanted: Bool) -> Bool {
        guard self == .asked else { return false }
        self = status ? .none : .refused
        return status && stillWanted
    }
}

public struct ProtectionAgent: Sendable, CustomStringConvertible, CustomReflectable {
    public let version: String
    /// Started by launchd as the user's LaunchAgent (`ZC_STARTED_BY=launchd`).
    public let startedByLaunchd: Bool
    /// Where launchd's job for the agent stands, as the glue last measured it (0.4.1, U15.1 A:
    /// `note(jobStanding:)`): what the window says about Login Items goes by it. launchd's own
    /// agent is the job from its start; any other is not known until its first look at the job.
    public private(set) var jobStanding: LaunchPolicy.JobStanding
    public let timing: ProtectionAgentTiming
    let exitConfig: ExitFollowConfig
    let catalog: ZoneCatalog

    public private(set) var persisted: ProtectionAgentPersisted
    public private(set) var exit: ExitFollowState
    /// The client as last read; `nil` before the first read.
    public private(set) var client: ClientObservation?
    public private(set) var nodeEpoch: Int
    /// The helper's last status; `nil` until it first answered.
    public private(set) var helper: HelperStatus?
    /// What the window's row of the system DNS fix remembers (0.4.4): whether it was in effect
    /// and went back while still wanted because the tunnel stopped carrying the route
    /// (`WindowInput03.dnsFollowDropped`).
    public private(set) var dnsFollowRow = DNSFollowRowMemory()
    /// The fake-IP probe (`DNSProbe`) on the DNS as it is now: `nil` until probed, and again from a
    /// change of the network or a wake until the probe that followed it answered. The helper takes a
    /// DNS server on this Mac for the client's on this word alone (`HelperLoop.resolverIsClient`), so
    /// a word about the DNS before a change must not be carried across it.
    public private(set) var dnsFakeIP: Bool?
    /// Which DNS `dnsFakeIP` is a word on (`DNSProbe.digest` of the system's DNS servers while the
    /// probe ran), sent with it: the helper may hear of a change before the agent does, and takes
    /// the word only for the servers it reads itself (`HelperLoop.probedFakeIP`). `nil` without a
    /// word, or when the servers are not known.
    public private(set) var dnsProbedUnder: String?
    public private(set) var locationServices: Bool?
    /// The exit the agent last submitted, and the proposal it came from (which also has the
    /// country, for the region format). In memory only.
    public private(set) var lastSubmission: ExitProposalSubmission?
    public private(set) var lastProposal: ExitProposal?
    /// When the user's session was said to be ending (awake time); `nil` while it goes on.
    var sessionEndingSince: Double?
    public private(set) var ownFreeze: AgentOwnFreeze
    /// Whether this copy is installed with its system helper, as the glue last found it
    /// (`note(helperInstalled:at:)`); `nil` until it looked.
    public private(set) var helperInstalled: Bool?

    // Bookkeeping, by awake time.
    let startedAt: Double
    var lastAnswer: Double?
    var nextClientRead: Double
    var clientReadInFlight = false
    var lastFull: Double?
    var lastWasCachedFailure = false
    /// The node of the last read that gave the client's state: `.some(nil)` when that read could
    /// not name one (a load-balancing group). `nil` before the first such read.
    var lastNode: String??
    var nextHeartbeat: Double
    var heartbeatInFlight = false
    var heartbeatOwed = false
    var lastSentReport: AgentReport?
    var launched: [Int32] = []
    var lastSubmitAt: Double?
    /// The sendings of the last submission the helper has not answered yet, in the order they
    /// went out: `true` for one sent again.
    var submitsInFlight: [Bool] = []
    /// How often the helper refused the last submission sent again, while sending it again stayed
    /// wanted: answered "refused", and said unconfirmed in a status asked for after that answer.
    var refusedResubmissions = 0
    /// Where the helper's "refused" to the last submission sent again stands (`RefusalCheck`).
    var refusalCheck = RefusalCheck.none
    var nextDNSProbe: Double
    var dnsInFlight = false
    var dnsOwed = false
    /// The network changed or the Mac woke, and no probe has begun `timing.dnsSettle` or longer
    /// after it yet: one is due at this awake time.
    var dnsSettleAt: Double?
    var nextLocationRead: Double
    var locationInFlight = false
    /// ExitFollow's wake-up, by the wall clock; `nil` when it needs none.
    var exitWake: Timestamp?
    /// What ExitFollow was last told about the path and the client.
    var exitGate: Bool?
    var exitClient: ClientObservation?
    /// The apps the agent's own freeze was last told to stop.
    var frozenApps: [ProtectedApp] = []
    /// What the window showed when `.changed` was last said (at the start: what it shows first).
    var lastShown: Shown?
    /// Checks by hand (0.4.4): the counts of `manualCheck`; whether ExitFollow measures for a
    /// click; whether that check proposed an exit; and, past ExitFollow's conclusion of a check
    /// that proposed one, the wait for the helper's word on it: `false` until a heartbeat goes out
    /// after the helper answered the submission, `true` while that heartbeat is answered; `nil`
    /// when nothing waits.
    var manualCounts = ManualExitCheck()
    var manualMeasuring = false
    var manualProposed = false
    var manualAwaitsHelper: Bool?
    /// The tunnel guard's last apply time the helper named (`HelperStatus.tunnelGuardApplied`) and
    /// the exit was measured afresh for (0.4.6).
    var guardApplySeen: Timestamp?

    /// - Parameters:
    ///   - version: as the bundle states it; anything that is not a plain version is reported as "0.0.0".
    ///   - seed: spreads ExitFollow's schedule (drawn by the glue).
    ///   - ownFrozen: the agent's glue still holds processes a run before this one stopped.
    public init(version: String, startedByLaunchd: Bool, persisted: ProtectionAgentPersisted, seed: UInt64, at time: AgentTime,
                catalog: ZoneCatalog, exitConfig: ExitFollowConfig = ExitFollowConfig(), timing: ProtectionAgentTiming = ProtectionAgentTiming(),
                ownFrozen: Bool = false) {
        self.version = HelperRequest.isVersion(version) ? version : "0.0.0"
        self.startedByLaunchd = startedByLaunchd
        jobStanding = startedByLaunchd ? .isTheJob : .unknown
        self.timing = timing
        self.exitConfig = exitConfig
        self.catalog = catalog
        self.persisted = persisted
        exit = ExitFollowState(seed: seed, persisted: persisted.exitFollow)
        nodeEpoch = ProtectionAgent.seedEpoch(wall: time.wall)
        startedAt = time.mono
        nextClientRead = time.mono
        nextHeartbeat = time.mono
        nextDNSProbe = time.mono
        nextLocationRead = time.mono
        // Processes an earlier run stopped stay stopped until the helper answers (then they go on,
        // or are left to it) or its silence reaches the limit (then the freeze is taken up again,
        // newcomers included: `frozenApps` starts empty so that it is asked for anew).
        ownFreeze = ownFrozen ? .frozen : .none
        lastShown = shown(at: time)
    }

    /// The longest a session counts as ending: a logout that was cancelled says nothing, and the
    /// helper re-arms after as long (`HelperSessionState.limit`).
    public static let sessionEndingLimit: Double = 180

    /// The user's session is ending (and has not been for longer than the limit).
    public func sessionEnding(at time: AgentTime) -> Bool {
        guard let since = sessionEndingSince, time.mono.isFinite, since.isFinite else { return false }
        return time.mono >= since && time.mono - since < ProtectionAgent.sessionEndingLimit
    }

    /// The node epoch a run starts from: its start time in milliseconds, so that no two runs share
    /// one (spec v2 §2.3, WP1 item 1). A clock that cannot be read starts from zero.
    public static func seedEpoch(wall: Timestamp) -> Int {
        guard wall.isFinite, wall > 0, wall < 1e15 else { return 0 }
        return Int(wall * 1000)
    }

    // MARK: What the window shows

    /// Seconds of awake time since the helper last answered, or since the agent began asking.
    public func helperSilentFor(at time: AgentTime) -> Double {
        time.mono - (lastAnswer ?? startedAt)
    }

    /// The helper answers: it has, and not longer ago than the limit.
    public func helperReachable(at time: AgentTime) -> Bool {
        helper != nil && helperSilentFor(at: time) < ProtectionSnapshot.helperSilenceLimit
    }

    /// - Parameter helperInstalled: whether this copy is installed, when the caller knows better
    ///   than the agent was told (`note(helperInstalled:at:)`); `nil` for the agent's own word.
    public func snapshot(at time: AgentTime, appsToRestart: [BundleID] = [], helperInstalled: Bool? = nil) -> ProtectionSnapshot {
        var made = ProtectionSnapshot(helper: helper, client: client, exit: exit.status, dnsFakeIP: dnsFakeIP,
                                      helperSilentFor: helperSilentFor(at: time), agentJob: jobStanding, appsToRestart: appsToRestart,
                                      enabledBefore: persisted.enabled, agentHoldsApps: ownFreeze == .frozen || !fallbackApps.isEmpty,
                                      helperInstalled: helperInstalled ?? self.helperInstalled, exitNotTaken: exitNotTaken(at: time),
                                      exitKeepsMoving: exit.keepsMoving)
        made.manualCheck = manualCheck
        made.agentSessionEnding = sessionEnding(at: time)
        return made
    }

    /// A check of the VPN location the user asked for (0.4.4): running from the click until that
    /// check, or the one it merged into, has its answer. The answer is the check's conclusion, and
    /// for a check that proposed a new exit, the helper's word on it: the status that answers a
    /// heartbeat sent after the helper answered the submission. A helper that does not answer
    /// gives the answer it can (the window says it does not answer).
    public var manualCheck: ManualExitCheck {
        var made = manualCounts
        made.running = manualMeasuring || manualAwaitsHelper != nil
        return made
    }

    /// The located exit was sent again and the helper refused it: it answered "refused", and a
    /// status asked for after that answer still says unconfirmed. Not a helper that restarted and
    /// forgot, or that heard the agent say unconfirmed for a while (it answers "refused" to the
    /// exit sent again, since its zone is in effect already, and counts the exit from then on),
    /// and not an exit sent again that nobody has answered yet (field review LOCK-4, LOCK-6). Only
    /// for as long as sending it again is wanted.
    public func exitNotTaken(at time: AgentTime) -> Bool {
        refusedResubmissions >= 1 && resubmitWanted(time)
    }

    /// What ExitFollow's echo said about the exit the agent confirmed last.
    public var exitEvidence: ExitProposalSubmission.Evidence? { lastSubmission?.evidence }

    /// The country of the exit, once the helper has composed it as confirmed in the zone of the
    /// agent's last proposal, and that zone is the accepted one: the region format follows it. A
    /// zone the agent measured that the helper did not take may be the real one, and so may its
    /// country: nothing follows that.
    public func confirmedExitCountry(at time: AgentTime) -> String? {
        guard helperReachable(at: time), let helper = helper, helper.enabled, case .confirmed(let zone) = helper.exit,
              let proposal = lastProposal, let accepted = helper.acceptedZone,
              ZoneCatalog.isPassable(zone), ZoneCatalog.isPassable(accepted), ZoneCatalog.isPassable(proposal.zone),
              ZoneCatalog.equivalent(zone, proposal.zone), ZoneCatalog.equivalent(accepted, proposal.zone) else { return nil }
        return FixPlan.countryCode(proposal.country)
    }

    // MARK: One step

    public mutating func handle(_ event: ProtectionAgentEvent, at time: AgentTime) -> [ProtectionAgentAction] {
        var out: [ProtectionAgentAction] = []
        let persistedBefore = persisted

        switch event {
        case .tick:
            break
        case .clientRead(let observation, let full):
            clientReadInFlight = false
            if full { lastFull = time.mono }
            lastWasCachedFailure = !full && !ProtectionAgent.isRead(observation)
            // A VPN with its own daemon: how long it has been in its state (`DaemonVPNProbe.carried`).
            client = DaemonVPNProbe.carried(observation, from: client, at: time.mono)
            if noteNode(observation) { stepExit(.nodeChanged, time, &out) }
        case .helperAnswered(let request, let reply):
            answered(request, reply, time, &out)
        case .helperFailed(let request):
            failed(request, time)
        case .networkChanged:
            stepExit(.networkChanged, time, &out)
            forgetDNSProbe(time)
        case .woke:
            stepExit(.woke, time, &out)
            forgetDNSProbe(time)
        case .manualCheck:
            stepExit(.manualCheck, time, &out)
            if exit.manualCheckRunning {
                // Measured afresh, also when an answer was waiting for the helper's word.
                manualMeasuring = true
                manualAwaitsHelper = nil
                manualCounts.cutShortBecause = nil
            } else {
                // Requests are stopped: no check starts, and the click says why.
                manualCounts.cannotNow += 1
                manualCounts.cannotNowBecause = cannotCheckBecause(time)
            }
        case .exitAnswer(let id, let result):
            stepExit(.answer(requestID: id, result: result), time, &out)
        case .clientConnections(let connections, let proxies):
            stepExit(.clientConnections(connections, proxies: proxies), time, &out)
        case .daemonExit(let address):
            stepExit(.daemonExit(address), time, &out)
        case .dnsProbed(let value, let under):
            dnsInFlight = false
            // A probe that began before a change of the network speaks of the DNS before it: not
            // taken, and the one owed goes out at once.
            if !dnsOwed {
                dnsFakeIP = value
                dnsProbedUnder = value == nil ? nil : under
            }
            nextDNSProbe = dnsOwed ? time.mono : time.mono + timing.dnsProbe
            dnsOwed = false
            // The probe that settles a change is still to come: no later than its time.
            if let settle = dnsSettleAt { nextDNSProbe = min(nextDNSProbe, settle) }
        case .locationServices(let value):
            locationInFlight = false
            locationServices = value
            nextLocationRead = time.mono + timing.locationRead
        case .appLaunched(let pid):
            if pid > 1, !launched.contains(pid), launched.count < HelperChannel.maxLaunchedPids { launched.append(pid) }
        case .sessionEnding:
            if !sessionEnding(at: time) {
                sessionEndingSince = time.mono
                out.append(.send(.sessionEnding))
            }
        case .sessionResumed:
            if sessionEndingSince != nil {
                sessionEndingSince = nil
                out.append(.send(.sessionResumed))
            }
        }

        // ExitFollow looks at the clock when its wake-up is due, and whenever what gates it changed.
        let gate = pathClear(at: time)
        let wakeDue = exitWake.map { time.wall >= $0 } ?? false
        if wakeDue || gate != exitGate || client != exitClient { stepExit(.tick, time, &out) }

        settleManualCheck(time)
        resubmitIfDue(time, &out)
        readClientIfDue(time, &out)
        probeDNSIfDue(time, &out)
        readLocationIfDue(time, &out)
        heartbeatIfDue(time, &out)
        decideOwnFreeze(time, &out)

        if persisted != persistedBefore { out.insert(.persist, at: 0) }
        // Against what was shown when this was last said, not against the start of this step:
        // what only the passing of time changed (the helper's silence reaching the limit) changed
        // between two steps, and the window has to hear of that too.
        let shownNow = shown(at: time)
        if shownNow != lastShown {
            lastShown = shownNow
            out.append(.changed)
        }
        out.append(.wake(atMono: nextWake(time)))
        return out
    }

    /// Where launchd's job stands, as the glue measured it (`AgentService.lookAtJob`). Returns
    /// whether that is news: the glue then tells the window and the log. launchd's own agent is
    /// the job whatever is said.
    public mutating func note(jobStanding standing: LaunchPolicy.JobStanding) -> Bool {
        let now = startedByLaunchd ? LaunchPolicy.JobStanding.isTheJob : standing
        guard now != jobStanding else { return false }
        jobStanding = now
        lastShown?.jobStanding = now
        return true
    }

    /// Whether the system helper is installed, as the glue found it: at its start, before the
    /// first step, and whenever that changed. Returns what follows for the agent's own freeze at
    /// once, for the glue to carry out: found missing, what the agent stopped goes on now and not
    /// at the next step, since the window says from this moment that nothing is frozen.
    public mutating func note(helperInstalled installed: Bool, at time: AgentTime) -> [ProtectionAgentAction] {
        helperInstalled = installed
        var out: [ProtectionAgentAction] = []
        decideOwnFreeze(time, &out)
        return out
    }

    // MARK: The client and its node

    static func isRead(_ observation: ClientObservation) -> Bool {
        if case .read = observation.status { return true }
        return false
    }

    /// Notes the node of a read; moves the epoch on and says so when it changed. Only a read can
    /// name a node: a client that could not be read changes nothing, and the node it shows when it
    /// can be read again is compared with the last one read.
    mutating func noteNode(_ observation: ClientObservation) -> Bool {
        guard case .read(let state, _, _, _) = observation.status else { return false }
        let node = state.globalNode
        defer { lastNode = .some(node) }
        guard let last = lastNode, last != node else { return false }
        nodeEpoch += 1
        return true
    }

    // MARK: Exit following

    /// The helper's own route check: it answers, protection is on, and its lock names no reason
    /// about where traffic, IPv6 or DNS leave this Mac. Never while the session is ending, as this
    /// agent heard it or the helper says: the lock is suspended then and names no reason, while the
    /// VPN client may already be gone (review: agent-gate-open-during-session-ending).
    func pathClear(at time: AgentTime) -> Bool {
        guard !sessionEnding(at: time), helperReachable(at: time), let helper = helper, helper.enabled, !helper.sessionEnding
        else { return false }
        return !helper.lock.reasons.contains { $0.kind == .network }
    }

    mutating func stepExit(_ event: ExitFollowEvent, _ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        let gate = pathClear(at: time)
        exitGate = gate
        exitClient = client
        let input = ExitFollowInput(now: time.wall, pathClear: gate, client: client, catalog: catalog)
        var sawWake = false
        for action in ExitFollow.step(&exit, config: exitConfig, input: input, event: event) {
            switch action {
            case .request(let request):
                out.append(.exitRequest(request))
            case .readClientConnections:
                out.append(.readClientConnections)
            case .propose(let proposal):
                let evidence: ExitProposalSubmission.Evidence
                switch proposal.evidence {
                case .throughNode: evidence = .throughNode
                case .daemonExit: evidence = .daemonExit
                case .unverified: evidence = .unverified
                }
                let submission = ExitProposalSubmission(ip: proposal.ip, zone: proposal.zone, evidence: evidence)
                lastProposal = proposal
                lastSubmission = submission
                if manualMeasuring { manualProposed = true }
                lastSubmitAt = time.mono
                refusedResubmissions = 0
                refusalCheck = .none
                submitsInFlight = [false]
                out.append(.send(.submitExit(submission)))
            case .status:
                break
            case .persist:
                persisted.exitFollow = exit.persisted
            case .wake(let at):
                exitWake = at
                sawWake = true
            }
        }
        // A step without a wake-up needs none.
        if !sawWake { exitWake = nil }
    }

    /// Why the agent may not measure now, as the window would say it (`CheckNowBlock`).
    func cannotCheckBecause(_ time: AgentTime) -> CheckNowBlock {
        CheckNowBlock.of(snapshot(at: time), client: client) ?? .sessionEnding
    }

    /// Where a check by hand stands after this step's events (0.4.4). ExitFollow no longer
    /// measures for the click: its check concluded, or requests stopped under it. One that
    /// requests stopping cut short is answered now, with why they stopped: nothing was verified,
    /// whatever the helper last said. A check that proposed an exit waits for the helper's word on
    /// it, while the helper answers; any other is answered now. A helper that stops answering ends
    /// the wait: its silence is the answer the window gives.
    mutating func settleManualCheck(_ time: AgentTime) {
        if manualMeasuring, !exit.manualCheckRunning {
            manualMeasuring = false
            if exit.manualCheckCutShort {
                manualCounts.cutShortBecause = cannotCheckBecause(time)
                answerManualCheck()
            } else if manualProposed, helperReachable(at: time) {
                manualAwaitsHelper = false
            } else {
                answerManualCheck()
            }
            manualProposed = false
        }
        // Requests stopped while the click waits for the helper's word: the word that comes was
        // asked for before they stopped and speaks of an exit no longer known to hold. Cut short,
        // answered now with why they stopped.
        if manualAwaitsHelper != nil, !ExitFollow.requestsAllowed(pathClear: pathClear(at: time), client: client) {
            manualCounts.cutShortBecause = cannotCheckBecause(time)
            answerManualCheck()
        }
        if manualAwaitsHelper != nil, !helperReachable(at: time) { answerManualCheck() }
    }

    mutating func answerManualCheck() {
        manualAwaitsHelper = nil
        manualCounts.answered += 1
    }

    /// The helper says unconfirmed while ExitFollow says confirmed in the zone of the last
    /// submission: the helper has not heard of this exit, or not since it restarted. Sent again,
    /// at most once every `resubmitGap` seconds.
    mutating func resubmitIfDue(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        // Nothing to send again (the helper took the exit, composed something else or is silent,
        // or the exit is being measured anew): what it refused before says nothing about the next
        // time sending again is wanted, which may be after a mere restart of the helper.
        if !resubmitWanted(time) {
            refusedResubmissions = 0
            refusalCheck = .none
        }
        guard resubmitDue(time), let submission = lastSubmission else { return }
        lastSubmitAt = time.mono
        submitsInFlight.append(true)
        out.append(.send(.submitExit(submission)))
    }

    /// The helper's word on a sending of an exit, or its silence. Only a sending of the last
    /// submission counts, and only one sent again: the first may have been refused for a reason
    /// that passes. Its "refused" is not counted here: the helper answers so for an exit it goes
    /// on to count as well, and only its status tells the two apart (`RefusalCheck`). Answers are
    /// matched to sendings in the order these went out; two of the same submission are thirty
    /// seconds apart.
    mutating func settleSubmit(_ submission: ExitProposalSubmission, refused: Bool) {
        guard submission == lastSubmission, !submitsInFlight.isEmpty else { return }
        let sentAgain = submitsInFlight.removeFirst()
        if sentAgain, refused { refusalCheck.noteRefused() }
    }

    /// Never while a fresh check's proposal is owed (`ExitFollowState.freshProposalOwed`): the
    /// last submission was measured before the helper's tunnel guard went up, and the helper would
    /// take it for a measurement through it.
    func resubmitDue(_ time: AgentTime) -> Bool {
        resubmitWanted(time) && !exit.freshProposalOwed && lastSubmitAt.map { !(time.mono - $0 < timing.resubmitGap) } ?? true
    }

    func resubmitWanted(_ time: AgentTime) -> Bool {
        guard helperReachable(at: time), let helper = helper, helper.exit == .unconfirmed, case .confirmed(let zone) = exit.status,
              let submission = lastSubmission, ZoneCatalog.isPassable(zone), ZoneCatalog.isPassable(submission.zone) else { return false }
        return ZoneCatalog.equivalent(submission.zone, zone)
    }

    // MARK: Reads and probes

    mutating func readClientIfDue(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        guard !clientReadInFlight, time.mono >= nextClientRead else { return }
        nextClientRead = time.mono + timing.clientRead
        let lastRead = client.map(ProtectionAgent.isRead) ?? false
        switch ClientReadPlan.next(at: time.mono, lastFull: lastFull, lastRead: lastRead, lastWasCachedFailure: lastWasCachedFailure,
                                   timing: timing) {
        case .full:
            clientReadInFlight = true
            out.append(.readClient(full: true))
        case .cached:
            clientReadInFlight = true
            out.append(.readClient(full: false))
        case .skip:
            break
        }
    }

    mutating func probeDNSSoon(_ time: AgentTime) {
        if dnsInFlight { dnsOwed = true } else { nextDNSProbe = time.mono }
    }

    /// The network changed or the Mac woke: the DNS may be another one, and what was probed before
    /// is no word on it (fail closed until probed again). Probed at once, and once more when the
    /// change has settled (`timing.dnsSettle`): the first answer can still be the old DNS's.
    mutating func forgetDNSProbe(_ time: AgentTime) {
        dnsFakeIP = nil
        dnsProbedUnder = nil
        dnsSettleAt = time.mono + timing.dnsSettle
        probeDNSSoon(time)
    }

    /// The probe sends its name only to DNS servers on this Mac or reached through a tunnel, and
    /// otherwise gives no word (`DNSProbe.word`). The lock goes by its word only where a server on
    /// this Mac answers (`LockPolicy.resolverIsTheClient` needs a `.local` DNS path), so a probe
    /// left out changes no freeze; the word otherwise feeds the window's line on the client's DNS
    /// and the choice between two advices (`ProtectionSnapshot`: fake-IP or DNS through the VPN).
    mutating func probeDNSIfDue(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        guard !dnsInFlight, time.mono >= nextDNSProbe else { return }
        dnsInFlight = true
        // A probe that begins once the change has settled is the one that settles it.
        if let settle = dnsSettleAt, !(time.mono < settle) { dnsSettleAt = nil }
        out.append(.probeDNS)
    }

    mutating func readLocationIfDue(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        guard !locationInFlight, time.mono >= nextLocationRead else { return }
        locationInFlight = true
        out.append(.readLocationServices)
    }

    // MARK: The heartbeat

    /// The report as it would be sent now.
    public func report() -> AgentReport {
        AgentReport(version: version, exit: exit.exitState, client: client.map { ClientSummary($0, nodeEpoch: nodeEpoch) },
                    dnsFakeIP: dnsFakeIP, launchedPids: launched, locationServicesEnabled: locationServices,
                    dnsServersDigest: dnsFakeIP == nil ? nil : dnsProbedUnder)
    }

    /// Whether two reports differ in anything the helper decides by (the launched processes aside).
    /// The DNS servers a word was probed under are among it: the same word about other servers is
    /// the word the helper waits for after a change.
    static func differs(_ a: AgentReport, _ b: AgentReport?) -> Bool {
        guard let b = b else { return true }
        return a.version != b.version || a.exit != b.exit || a.client != b.client || a.dnsFakeIP != b.dnsFakeIP
            || a.dnsServersDigest != b.dnsServersDigest || a.locationServicesEnabled != b.locationServicesEnabled
    }

    mutating func heartbeatIfDue(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        let current = report()
        let urgentLaunches = !launched.isEmpty && helper?.lock.frozen == true
        let wanted = time.mono >= nextHeartbeat || ProtectionAgent.differs(current, lastSentReport) || urgentLaunches || heartbeatOwed
        guard wanted else { return }
        guard !heartbeatInFlight else {
            // The one in flight was built before this change: another goes out with its answer.
            if ProtectionAgent.differs(current, lastSentReport) || urgentLaunches { heartbeatOwed = true }
            return
        }
        heartbeatInFlight = true
        heartbeatOwed = false
        refusalCheck.noteHeartbeatSent()
        // The helper has answered the submission of a check by hand: this heartbeat asks for its word.
        if manualAwaitsHelper == false, submitsInFlight.isEmpty { manualAwaitsHelper = true }
        lastSentReport = current
        launched = []
        nextHeartbeat = time.mono + timing.heartbeat
        out.append(.send(.heartbeat(current)))
    }

    // MARK: Answers

    mutating func answered(_ request: HelperRequest, _ reply: HelperReply, _ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        lastAnswer = time.mono
        if case .status(let status) = reply {
            helper = status
            // The helper loaded its tunnel guard and waits for a measurement through it (0.4.6):
            // measured at once, and proposed again even when it is the same exit. Once per apply.
            // A heartbeat goes out in this same step, right behind the check's requests (0.4.6,
            // after the second review of the macOS layer): the helper counts a submission only once
            // a heartbeat came after the status that named the apply, and requests reach it in
            // the order they were sent. The next routine heartbeat is seconds away, and the check's
            // submission would beat it and not count. Only a heartbeat's answer counts (after the
            // third review): the helper names the apply in no other (`TunnelGuard.statusAnswer`),
            // and a `.status` answer runs beside the heartbeats, so a heartbeat sent before it
            // arrived would not say that the agent had it.
            if case .heartbeat = request, let applied = status.tunnelGuardApplied, applied != guardApplySeen {
                guardApplySeen = applied
                stepExit(.freshCheck, time, &out)
                heartbeatOwed = true
            }
            // The lock of the same status says whether the tunnel stopped carrying the route.
            dnsFollowRow.observe(status.fixes[.systemDNSFollowsVPN], lock: status.lock)
            if status.protectedApps != persisted.protectedApps { persisted.protectedApps = status.protectedApps }
            if status.enabled != persisted.enabled { persisted.enabled = status.enabled }
        }
        switch request {
        case .heartbeat:
            heartbeatInFlight = false
            nextHeartbeat = time.mono + timing.heartbeat
            // The helper's word on an exit it answered "refused" to: still unconfirmed, by a
            // status composed after that answer, is a refusal.
            var isStatus = false
            if case .status = reply { isStatus = true }
            if refusalCheck.heartbeatSettled(status: isStatus, stillWanted: resubmitWanted(time)) { refusedResubmissions += 1 }
            // The helper's word on the exit a check by hand proposed: the answer to the click,
            // unless that word itself stops requests (offline, no tunnel): then the check was cut
            // short, and is never told as verified.
            if manualAwaitsHelper == true {
                if !ExitFollow.requestsAllowed(pathClear: pathClear(at: time), client: client) {
                    manualCounts.cutShortBecause = cannotCheckBecause(time)
                }
                answerManualCheck()
            }
        case .submitExit(let submission):
            settleSubmit(submission, refused: reply == .refused)
            // The helper decided on the exit: its word on it comes with the next status, at once.
            heartbeatOwed = true
        case .status, .sessionEnding, .sessionResumed, .selfTest, .admin, .installUpdate, .listSavedWiFi:
            break
        }
    }

    mutating func failed(_ request: HelperRequest, _ time: AgentTime) {
        if case .heartbeat = request {
            heartbeatInFlight = false
            nextHeartbeat = time.mono + timing.heartbeat
            // Nobody said anything about the exit: the next heartbeat asks again.
            _ = refusalCheck.heartbeatSettled(status: false, stillWanted: false)
            // No word will come for a check by hand: what the window shows now is its answer.
            if manualAwaitsHelper == true { answerManualCheck() }
        }
        // No answer is no refusal.
        if case .submitExit(let submission) = request { settleSubmit(submission, refused: false) }
    }

    // MARK: The agent's own freeze

    /// The apps to freeze while the helper is silent: its last list, or the one kept on disk.
    var fallbackApps: [ProtectedApp] { helper?.protectedApps ?? persisted.protectedApps }

    mutating func decideOwnFreeze(_ time: AgentTime, _ out: inout [ProtectionAgentAction]) {
        let silent = !(helperSilentFor(at: time) < ProtectionSnapshot.helperSilenceLimit)
        let enabled = helper?.enabled ?? persisted.enabled ?? true
        // A copy that is not installed has no helper to stand in for, and none that will come
        // back and take the apps over: it freezes nothing, whatever list an earlier installation
        // left, and lets go on what it stopped once the helper is found missing. Its window says
        // "not installed: this copy can neither set the time zone nor freeze apps", and a freeze
        // nothing on screen admits to is one the user cannot get out of (field review LOCK-5).
        // Not known yet (`nil`) is not "not installed".
        if sessionEnding(at: time) || !enabled || helperInstalled == false {
            if ownFreeze == .frozen { out.append(.thawOwn) }
            ownFreeze = .none
            frozenApps = []
            return
        }
        if silent {
            let apps = fallbackApps
            guard !apps.isEmpty else { return }
            if ownFreeze != .frozen || apps != frozenApps {
                ownFreeze = .frozen
                frozenApps = apps
                out.append(.freezeOwn(apps))
            }
            return
        }
        guard ownFreeze == .frozen, let helper = helper else { return }
        // The helper answers again.
        out.append(helper.lock.frozen ? .releaseOwn : .thawOwn)
        ownFreeze = .none
        frozenApps = []
    }

    // MARK: Time

    func nextWake(_ time: AgentTime) -> Double {
        var times: [Double] = []
        if !clientReadInFlight { times.append(nextClientRead) }
        if !heartbeatInFlight { times.append(nextHeartbeat) }
        if !dnsInFlight { times.append(nextDNSProbe) }
        if !locationInFlight { times.append(nextLocationRead) }
        if let wall = exitWake { times.append(time.mono + max(0, wall - time.wall)) }
        // The moment the helper's silence reaches the limit: the agent's own freeze starts on
        // time, and the window, which says something else from that moment whether or not
        // anything is frozen, is told on time.
        let reaches = (lastAnswer ?? startedAt) + ProtectionSnapshot.helperSilenceLimit
        if reaches > time.mono { times.append(reaches) }
        // The end of a session's ending that nobody called off.
        if let since = sessionEndingSince, sessionEnding(at: time) { times.append(since + ProtectionAgent.sessionEndingLimit) }
        // Not while a fresh check's proposal is owed: ExitFollow's own wake-up covers that check.
        if resubmitWanted(time), !exit.freshProposalOwed, let last = lastSubmitAt { times.append(last + timing.resubmitGap) }
        let next = times.filter(\.isFinite).min() ?? time.mono + timing.heartbeat
        return max(next, time.mono)
    }

    /// What the window shows, to tell whether it changed: everything `snapshot(at:)` is made of
    /// that can change while the agent runs.
    struct Shown: Equatable, Sendable {
        var helper: HelperStatus?
        var reachable: Bool
        /// The helper's silence has reached the limit. Not the same as "not reachable": a helper
        /// that never answered is not reachable from the start, and the window says "waiting"
        /// until the limit and "does not answer" from it.
        var longSilent: Bool
        var exit: ExitFollowStatus
        var exitKeepsMoving: Bool
        var exitNotTaken: Bool
        var client: ClientObservation?
        var dnsFakeIP: Bool?
        var ownFreeze: AgentOwnFreeze
        var evidence: ExitProposalSubmission.Evidence?
        var helperInstalled: Bool?
        var jobStanding: LaunchPolicy.JobStanding
        /// A check by hand: running, its answers, the clicks that could not start one (0.4.4).
        var manualCheck: ManualExitCheck
        /// The agent's own word that the session is ending (`agentSessionEnding`): its start, its
        /// end and its lapse after `sessionEndingLimit` (a wake is asked for then) change what may
        /// be told.
        var sessionEnding: Bool
    }

    func shown(at time: AgentTime) -> Shown {
        Shown(helper: helper, reachable: helperReachable(at: time),
              longSilent: !(helperSilentFor(at: time) < ProtectionSnapshot.helperSilenceLimit), exit: exit.status,
              exitKeepsMoving: exit.keepsMoving, exitNotTaken: exitNotTaken(at: time), client: client, dnsFakeIP: dnsFakeIP,
              ownFreeze: ownFreeze, evidence: exitEvidence, helperInstalled: helperInstalled, jobStanding: jobStanding,
              manualCheck: manualCheck, sessionEnding: sessionEnding(at: time))
    }

    public var description: String {
        "agent (\(exit.status), helper \(helper == nil ? "never answered" : "answered"), own freeze \(ownFreeze.rawValue)"
            + (sessionEndingSince != nil ? ", session ending)" : ")")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}
