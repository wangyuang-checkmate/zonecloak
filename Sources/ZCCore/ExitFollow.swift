import Foundation

// Following the VPN exit, for 0.3.0: the agent's measurement of the exit this Mac's traffic leaves
// by, and of the zone that exit is in. It takes the place of the 0.2 exit sync (Sync.swift) and
// reuses its endpoints, decoders, requests and answers; the model is new. The 0.2 machine was
// handed the real zone and compared every exit with it. Nothing here knows the real zone: whether
// an exit is this Mac's own network is for the root helper to judge, from the address in the
// proposal this machine makes and from its own records. What the agent contributes is a
// measurement it can vouch for: taken only while traffic is meant to go through the VPN, seen
// twice, located by two services that agree, and, when the client's control interface can be
// read, shown to have gone through a node.
//
// Like Sync, a pure state machine: events in, actions out. It opens no connection, reads no clock
// and draws no random number; the spread of its schedule comes from a seed the caller hands in.
//
// One check, in order:
//
//   gate      Nothing at all is asked while the caller says the path is not clear (a leak
//             condition holds), or while the client answers without saying global mode, or says
//             that its global group ends at DIRECT. The answer would then describe this network,
//             and asking would show its address to a third party.
//   echo      One IPv4 echo endpoint gives the exit address.
//   evidence  When the client's control interface was read, the caller lists the client's
//             connections: the check waits two seconds for the list, and takes it later as long
//             as the check lasts. An echo that left through DIRECT ends the check: the exit is
//             direct, and nobody else is told its address.
//   same      The address of the last located exit: done, nothing else is asked.
//   recheck   A new address has to be seen again 2.5 s later, or the exit was moving.
//   locate    Geolocation services are asked, two at a time; two that agree decide the zone.
//   follow    The zone is followed and the exit proposed to the helper, unless the zone has just
//             flipped (unstable) or has changed too often (stopped following).
//
// A service that answered 403 or 429 is left alone for an hour. A check that cannot finish without
// such a service asks it once more in two cases: the user asked for the check (Check Now), or the
// exit is another one than those the service refused (the user chose another node). The window
// tells the user to do just that, so it has to work (field review LOCK-3). "Cannot finish" is
// found out as the check goes, not only when it begins: fewer than two services that can be
// asked, or two that were asked and did not settle the exit, because they disagree or one of them
// gave no answer (second review round).
//
// The address of an exit exists only in this machine's memory and in the requests and proposals
// it hands out. `IPAddress` cannot be encoded, and nothing here prints an address, a zone, a
// country, a network number or a node name: an exit that turns out to be this Mac's own network
// has the real ones.

// MARK: - Configuration

/// Every duration of exit following, in seconds.
public struct ExitFollowTiming: Equatable, Codable, Sendable {
    /// From the end of one check to the start of the next, give or take `jitter`.
    public var interval: Double = 90
    /// The schedule is spread by up to this much either way, so that the requests do not beat
    /// like a clock that sets this tool apart from everything else on the network.
    public var jitter: Double = 30
    /// After a network change, a wake, or the path becoming clear, this long has to pass without
    /// another one before a check: what is measured while a tunnel comes up does not last.
    public var settleDelay: Double = 10
    /// Pause between the echo that saw a new address and the one that has to see it again.
    public var recheckDelay: Double = 2.5
    /// How long a check holds still after the echo for the caller to list the client's
    /// connections. A list that comes later is still taken for as long as the check lasts.
    public var evidenceWait: Double = 2
    /// How long one request may take.
    public var requestTimeout: Double = 8
    /// How long an endpoint that answered 403 or 429 is left alone.
    public var endpointCooldown: Double = 3600
    /// When to check again after a check in which every echo endpoint failed, or which saw the
    /// exit move: the protected apps stay frozen until then, and both usually pass quickly.
    public var retryDelay: Double = 30
    /// Two located checks this close together in different zones make the exit unstable.
    public var unstableWindow: Double = 600
    /// More than `ExitFollow.regionChangesAllowed` changes of the followed zone within this long
    /// stop following.
    public var regionChangeWindow: Double = 3600
    /// An address the services disagreed about is not looked up again for this long, unless the
    /// user asks for a check: their databases do not change by the minute, and every lookup
    /// tells a third party the address.
    public var undecidedHold: Double = 3600
    /// Least time between the end of one check and the start of the next, whatever asks for it.
    public var minimumGap: Double = 5

    public init() {}

    // A file written by another version may lack a field; it takes the default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ExitFollowTiming()
        func value(_ key: CodingKeys, _ fallback: Double) throws -> Double {
            try container.decodeIfPresent(Double.self, forKey: key) ?? fallback
        }
        interval = try value(.interval, defaults.interval)
        jitter = try value(.jitter, defaults.jitter)
        settleDelay = try value(.settleDelay, defaults.settleDelay)
        recheckDelay = try value(.recheckDelay, defaults.recheckDelay)
        evidenceWait = try value(.evidenceWait, defaults.evidenceWait)
        requestTimeout = try value(.requestTimeout, defaults.requestTimeout)
        endpointCooldown = try value(.endpointCooldown, defaults.endpointCooldown)
        retryDelay = try value(.retryDelay, defaults.retryDelay)
        unstableWindow = try value(.unstableWindow, defaults.unstableWindow)
        regionChangeWindow = try value(.regionChangeWindow, defaults.regionChangeWindow)
        undecidedHold = try value(.undecidedHold, defaults.undecidedHold)
        minimumGap = try value(.minimumGap, defaults.minimumGap)
    }
}

public struct ExitFollowConfig: Equatable, Codable, Sendable {
    /// The services, in the order they are asked. Of these, a check uses the IPv4 echo endpoints
    /// and the single-zone geolocation endpoints. A service that lists every zone of a country can
    /// contradict a zone but never decide one, and would be one more party told the address. IPv6
    /// has no part in a check: the lock already freezes on IPv6 leaving outside the tunnel.
    public var endpoints: [SyncEndpoint] = SyncEndpoint.defaults
    public var timing = ExitFollowTiming()

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.endpoints) {
            // An entry this version cannot read must not cost the whole list: it is skipped.
            endpoints = try container.decode([LenientEntry<SyncEndpoint>].self, forKey: .endpoints).compactMap(\.value)
        }
        timing = try container.decodeIfPresent(ExitFollowTiming.self, forKey: .timing) ?? ExitFollowTiming()
    }

    private struct LenientEntry<Value: Decodable>: Decodable {
        var value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

/// What the caller tells the machine with every event.
public struct ExitFollowInput: Sendable, CustomStringConvertible, CustomReflectable {
    public var now: Timestamp
    /// No leak condition holds: traffic, IPv6 and DNS go into the tunnel as far as this Mac can
    /// tell. The caller decides (from `EnvironmentCheck.conditions`); `false` stops every request.
    public var pathClear: Bool
    /// What the VPN client's control interface says, when it was looked at.
    public var client: ClientObservation?
    public var catalog: ZoneCatalog

    public init(now: Timestamp, pathClear: Bool, client: ClientObservation?, catalog: ZoneCatalog) {
        self.now = now
        self.pathClear = pathClear
        self.client = client
        self.catalog = catalog
    }

    // The observation names the client's node, which often names a place.
    public var description: String {
        "input at \(now): path \(pathClear ? "clear" : "not clear"), requests "
            + (ExitFollow.requestsAllowed(pathClear: pathClear, client: client) ? "allowed" : "stopped")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - Events in, actions out

public enum ExitFollowEvent: Equatable, Sendable {
    /// A wake-up the machine asked for, or any other moment the caller wants it to look at the
    /// clock. The caller also sends it whenever `pathClear` or the client observation changed.
    case tick
    /// The network path changed: the primary interface, the default route, the DNS servers or the
    /// proxy settings (spec v2 §2.4's list; the helper counts the same changes for the fast thaw).
    case networkChanged
    /// The Mac woke from sleep.
    case woke
    /// The user asked for a check now. It also ends "stopped following".
    case manualCheck
    /// The node at the end of the client's GLOBAL group changed (the agent reads the client every
    /// two seconds). The exit may be another one from this moment: nothing is vouched for until a
    /// check has measured it, and that check starts at once, as soon as the minimum gap after the
    /// previous one allows. There is no settle delay: the local path is as it was.
    case nodeChanged
    /// The outcome of the request with this id.
    case answer(requestID: Int, result: SyncAnswer)
    /// The client's connections and proxies, read in answer to `.readClientConnections`.
    case clientConnections([ClientConnection], proxies: [String: ClientProxy])
    /// The answer to `.readClientConnections` of a VPN with its own daemon, which has no such
    /// list: the exit address its daemon reports as its own while its tunnel carries the route
    /// (`DaemonVPNObservation.vouchedExit`), `nil` when it reports none.
    case daemonExit(IPAddress?)
    /// Something on the path changed that the exit has to be measured through again (0.4.6: the
    /// helper loaded its tunnel guard, `HelperStatus.tunnelGuardApplied`). The check under way is
    /// dropped (what it asked went out before), the next one starts as soon as the minimum gap
    /// allows, and the exit it locates is proposed even when that address was proposed before: the
    /// helper counts only a proposal as a measurement through its guard. Nothing is unconfirmed
    /// meanwhile: the apps do not freeze for it, and a guard that cut the tunnel shows in the
    /// check's own failure (and in the helper's window running out).
    case freshCheck
}

/// A located exit, for the helper to accept or refuse. Only the helper can tell whether the
/// address is this Mac's own network; the agent proposes every new address it locates.
public struct ExitProposal: Equatable, Sendable {
    /// What the client's connection list said about the echo request.
    public enum Evidence: String, Equatable, Codable, Sendable, CaseIterable {
        /// The echo request went through a node of the client.
        case throughNode
        /// Nobody could tell: no control interface was read, or it did not list the connection.
        case unverified
        /// The daemon of a VPN with its own daemon reported this very address as its exit.
        case daemonExit
    }

    public var ip: IPAddress
    /// As this Mac's catalog spells it.
    public var zone: ZoneID
    /// The network number the agreeing services gave, when they gave one and did not contradict
    /// each other.
    public var asn: UInt32?
    /// The country, two capital letters, on the same terms.
    public var country: String?
    public var evidence: Evidence

    public init(ip: IPAddress, zone: ZoneID, asn: UInt32?, country: String?, evidence: Evidence) {
        self.ip = ip
        self.zone = zone
        self.asn = asn
        self.country = country
        self.evidence = evidence
    }
}

/// Where following the exit stands. The lock takes `exitState`.
public enum ExitFollowStatus: Equatable, Sendable {
    /// Why a check ended without an exit.
    public enum Failure: String, Equatable, Codable, Sendable, CaseIterable {
        /// No echo endpoint gave an address: each one failed, timed out or is cooling down.
        case unreachable
        /// The recheck saw another address than the echo before it.
        case exitMoved
        /// No two geolocation services agreed on a zone, or too few of them could be asked.
        case noAgreement
    }

    /// Nothing located since the machine started, the Mac woke, the network changed or the path
    /// became clear; or a new exit address is being located.
    case unconfirmed
    case confirmed(ZoneID)
    /// The echo request left through DIRECT: the exit is this network's own.
    case direct
    /// The last two located checks, minutes apart, found different zones.
    case unstable
    /// The followed zone changed too often. Nothing is checked or proposed until a manual check.
    case stoppedFollowing
    case failed(Failure)

    /// The lock's view: a check that failed leaves the exit unconfirmed.
    public var exitState: ExitState {
        switch self {
        case .unconfirmed, .failed: return .unconfirmed
        case .confirmed(let zone): return .confirmed(zone)
        case .direct: return .direct
        case .unstable: return .unstable
        case .stoppedFollowing: return .stoppedFollowing
        }
    }
}

public enum ExitFollowAction: Equatable, Sendable {
    /// One HTTPS GET for the transport to carry out; its outcome comes back as `.answer`.
    case request(SyncRequest)
    /// Read the client's /connections and /proxies now and send them back as `.clientConnections`.
    case readClientConnections
    /// Submit this exit to the helper.
    case propose(ExitProposal)
    /// The status changed during this step; this is the new one.
    case status(ExitFollowStatus)
    /// `ExitFollowState.persisted` changed: write it to disk.
    case persist
    /// Send `.tick` no later than this time. Every step states the machine's whole need: the
    /// wake of the latest step replaces any earlier one, and after a step that returns none the
    /// machine does not need to be woken at all.
    case wake(at: Timestamp)
}

// MARK: - State

/// The part of the state that is written to disk. It holds no address, zone or network number.
public struct ExitFollowPersisted: Equatable, Codable, Sendable {
    /// Endpoints that answered 403 or 429: id -> the time until which they are skipped.
    public var cooldowns: [String: Timestamp] = [:]
    /// Following stopped after too many region changes. A manual check resumes it, and since
    /// 0.4.0 the machine does by itself once the stop is old enough (`stoppedAt`); a restart of
    /// the agent must not.
    public var stoppedFollowing = false
    /// When following stopped (0.4.0), on the clock of `ExitFollowInput.now`. `nil` while it has
    /// not, and for a stop written by 0.3.x, which is stamped at the first step: its wait starts
    /// then.
    public var stoppedAt: Timestamp?
    /// The last time following resumed by itself, and how long it had waited: a stop soon after
    /// waits longer, by the helper's own table (`HelperPolicy.resumeWait`).
    public var lastResume: FollowResume?

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cooldowns = try container.decodeIfPresent([String: Timestamp].self, forKey: .cooldowns) ?? [:]
        stoppedFollowing = try container.decodeIfPresent(Bool.self, forKey: .stoppedFollowing) ?? false
        // What cannot be read is not on record: the stop is stamped anew, and the wait is the first one.
        stoppedAt = ((try? container.decodeIfPresent(Timestamp.self, forKey: .stoppedAt)) ?? nil).flatMap { $0.isFinite ? $0 : nil }
        lastResume = (try? container.decodeIfPresent(FollowResume.self, forKey: .lastResume)) ?? nil
    }
}

public struct ExitFollowState: Equatable, Sendable {
    public var persisted: ExitFollowPersisted
    public internal(set) var status: ExitFollowStatus

    // Volatile. Everything below starts empty when the agent starts, and addresses exist only
    // here: `IPAddress` is not `Codable`, so none of it can be written out by mistake.
    /// Spreads the schedule; drawn by the caller, so that the machine needs no randomness.
    let seed: UInt64
    /// Whether the last step's input allowed requests.
    var gateOpen = false
    var check: Check?
    /// The exit of the last check that located one, followed or not.
    var located: Located?
    /// The zone followed: the one last proposed, or confirmed again since.
    var followed: ZoneID?
    /// The address of the last proposal.
    var proposed: IPAddress?
    /// That proposal carried the word of the VPN's own daemon on the address (`.daemonExit`).
    var proposedWithDaemonExit = false
    /// When the followed zone changed, within the last `regionChangeWindow`.
    var regionChanges: [Timestamp] = []
    /// An address the services could not agree on.
    var undecided: Undecided?
    /// For each geolocation service that is cooling down, the exits it refused: it was the exit
    /// that asked, so the refusal may be about that exit and not about this Mac. Empty for a
    /// cool-down read from disk (nobody knows the exit any more) and for an echo service (it
    /// refused before any address was known). In memory only, like every address.
    var refusedExits: [String: [IPAddress]] = [:]
    /// How many checks in a row ended with the exit's address changing while it was looked at.
    var movedInARow = 0
    /// A network change, a wake or the path becoming clear waits for the network until then.
    var settleUntil: Timestamp?
    var manualPending = false
    /// The user asked for a check, and no check has concluded since (0.4.4): it waits its turn,
    /// runs, or merged into the one under way. A change of the network keeps it: the check after
    /// the settle answers it. Requests stopping end it: no check will answer it.
    var manualAsked = false
    /// The last click's check ended because requests stopped under it, not with a conclusion:
    /// nothing was measured that answers it. Cleared by the next click that starts one.
    var manualCutShort = false
    /// The client's node changed and no check has started since.
    var nodePending = false
    /// A fresh check (`ExitFollowEvent.freshCheck`) is asked for and none has started since.
    var freshPending = false
    /// The exit a check locates from now on is proposed, even an address proposed before: owed
    /// since a `.freshCheck`, until a proposal goes out.
    var freshOwed = false
    var lastCheckEnded: Timestamp?
    /// When the next routine check is due.
    var nextCheckAt: Timestamp?
    var checksDone = 0
    var nextRequestID = 1

    struct Check: Equatable, Sendable {
        enum Phase: Equatable, Sendable {
            case echo
            /// Waiting for the caller's list of the client's connections.
            case evidence
            /// Waiting for the pause before the recheck to pass.
            case recheckWait
            case recheck
            case locate
        }

        var phase: Phase = .echo
        var requests: [Int: Flight] = [:]
        /// Every endpoint asked in this check.
        var asked: Set<String> = []
        /// Echo endpoints that failed in this check: not asked again in it.
        var failed: Set<String> = []
        /// What the echo reported, the host that reported it (as the client's connection list
        /// names it), and when.
        var address: IPAddress?
        var echoHost: String?
        var echoAt: Timestamp?
        var evidenceUntil: Timestamp?
        var sighting: Sighting?
        var recheckAt: Timestamp?
        /// Usable geolocation answers, in the order they arrived.
        var votes: [Vote] = []
        /// The user asked for this check: where it cannot finish without a service that is
        /// cooling down, that service is asked once more.
        var manual = false
        /// Geolocation services this check asks although they are cooling down.
        var lifted: Set<String> = []
    }

    enum Purpose: Equatable, Sendable {
        case echo
        case recheck
        case locate
    }

    struct Flight: Equatable, Sendable {
        var endpoint: String
        /// Position of the endpoint in the configuration.
        var order: Int
        var decoder: DecoderKind
        var purpose: Purpose
        var deadline: Timestamp
    }

    /// What the client's connection list showed of the echo request.
    enum Sighting: Equatable, Sendable {
        case throughNode
        case direct
        case notListed
        /// The daemon of a VPN with its own daemon reported the echoed address as its exit.
        case daemonExit
    }

    struct Vote: Equatable, Sendable {
        var order: Int
        /// As the catalog spells it.
        var zone: ZoneID
        var asn: UInt32?
        var country: String?
    }

    struct Located: Equatable, Sendable {
        var address: IPAddress
        var zone: ZoneID
        var asn: UInt32?
        var country: String?
        var at: Timestamp
    }

    struct Undecided: Equatable, Sendable {
        var address: IPAddress
        var at: Timestamp
    }

    public init(seed: UInt64, persisted: ExitFollowPersisted = ExitFollowPersisted()) {
        self.seed = seed
        self.persisted = persisted
        status = persisted.stoppedFollowing ? .stoppedFollowing : .unconfirmed
    }

    public var isChecking: Bool { check != nil }

    /// A check the user asked for is under way, waits its turn, or is the one under way it merged
    /// into: from the click until a check concludes (0.4.4). Never while requests are stopped.
    public var manualCheckRunning: Bool { manualAsked }

    /// The last check by hand ended because requests stopped while it waited or ran (the path
    /// stopped being clear, the client left global mode, the session began to end), not because a
    /// check concluded: its answer is why they stopped, never what was confirmed before.
    public var manualCheckCutShort: Bool { manualCutShort }

    public var exitState: ExitState { status.exitState }
    /// A proposal is owed to a fresh check (`ExitFollowEvent.freshCheck`) and has not gone out:
    /// the agent sends no earlier submission again meanwhile, since it was measured before.
    public var freshProposalOwed: Bool { freshOwed }

    /// Check after check ended with the exit's address changing while it was looked at: not an
    /// exit that happened to move once (the next check settles that), but one that is another
    /// address at every connection, as under a group that spreads the load over its nodes. No
    /// check will ever locate it (field review LOCK-4).
    public var keepsMoving: Bool { status == .failed(.exitMoved) && movedInARow >= ExitFollow.movesInARowThatLast }
}

// MARK: - The machine

public enum ExitFollow {

    /// More changes of the followed zone than this within `regionChangeWindow` stop following.
    public static let regionChangesAllowed = 1

    /// A check considers at most this many configured endpoints; a longer list is cut off.
    static let maxEndpoints = 32

    /// From this many checks in a row that saw the exit move, the exit keeps moving
    /// (`ExitFollowState.keepsMoving`).
    public static let movesInARowThatLast = 2

    /// A geolocation service that has refused this many exits within one cool-down refuses this
    /// Mac, whatever the exit: no further exit has it asked again before the cool-down ends.
    static let refusedExitsAllowed = 3

    /// Advances the machine by one event and returns what the caller has to do, in order. When the
    /// persisted part changed, `.persist` comes first; a changed status comes as `.status`, after
    /// everything else but the `.wake`, which comes last.
    ///
    /// The caller's part:
    /// - It sends `.networkChanged` and `.woke` as the system reports them, `.manualCheck` when the
    ///   user asks, `.tick` at the time of the latest `.wake` and whenever `pathClear` or the client
    ///   observation changed.
    /// - It carries out each `.request` as one HTTPS GET over the given address family and reports
    ///   back with `.answer`: the body of a successful answer (a few kilobytes at most), or
    ///   `.http(status)`, `.timeout`, `.noRoute`.
    /// - On `.readClientConnections` it reads the client's connections and proxies and sends them
    ///   as `.clientConnections`, at once: a connection is listed only while it is open. When they
    ///   cannot be read it sends nothing; the check goes on after `evidenceWait`.
    /// - It submits each `.propose` to the helper, passes each `.status` on, and writes
    ///   `state.persisted` to disk on `.persist`.
    public static func step(_ state: inout ExitFollowState, config: ExitFollowConfig, input: ExitFollowInput,
                            event: ExitFollowEvent) -> [ExitFollowAction] {
        var stepper = ExitFollowStepper(state: state, config: config, input: input)
        stepper.take(event)
        state = stepper.s
        return stepper.out
    }

    /// Whether anything may be asked: the path is clear, and a client that answered says global
    /// mode with a group that does not end at DIRECT. A mode this version cannot name (Clash's
    /// script mode, an answer without one) is not global: its rules may send the echo out
    /// directly, and the echo service would see this network's own address. The lock freezes on
    /// the same answer. A client that cannot be read leaves the decision to the path.
    public static func requestsAllowed(pathClear: Bool, client: ClientObservation?) -> Bool {
        guard pathClear else { return false }
        guard case .read(let state, _, _, _)? = client?.status else { return true }
        switch state.mode {
        case .global: return !state.globalEndsDirect
        case .rule, .direct, .unknown: return false
        }
    }

    /// The spread of the wait after check number `check`, in [-range, range): the output of
    /// SplitMix64 seeded with `seed` at that position. Integer arithmetic and one exact
    /// conversion, so the same on every run and every platform.
    public static func jitter(seed: UInt64, check: Int, range: Double) -> Double {
        guard range > 0, range.isFinite else { return 0 }
        var z = seed &+ UInt64(truncatingIfNeeded: check) &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        let unit = Double(z >> 11) / 9_007_199_254_740_992
        return (unit * 2 - 1) * range
    }

    /// The country a geolocation answer gives next to the zone, from the field the service's
    /// recorded answer has it in (DecodersTests.swift): "country_code" for geojs and ipwho.is,
    /// "country" for ipinfo.io. Two capital letters, or nothing. The decoders leave the country
    /// out; it is read here on the same terms, strict about the value and nothing else.
    static func country(_ kind: DecoderKind, _ body: Data) -> String? {
        let key: String
        switch kind {
        case .geojs, .ipwhois: key = "country_code"
        case .ipinfo: key = "country"
        case .plainAddress, .cloudflareTrace, .jsonIP, .freeipapi: return nil
        }
        guard !body.isEmpty, body.count <= Decoders.maxBodyBytes,
              let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let code = root[key] as? String else { return nil }
        let letters = Array(code.utf8)
        guard letters.count == 2, letters.allSatisfy({ $0 >= 65 && $0 <= 90 }) else { return nil }
        return code
    }
}

private struct ExitFollowStepper {
    typealias State = ExitFollowState

    struct Slot {
        var order: Int
        var endpoint: SyncEndpoint
    }

    var s: State
    let t: ExitFollowTiming
    let i: ExitFollowInput
    var out: [ExitFollowAction] = []

    /// The IPv4 echo endpoints, in order, and the geolocation endpoints, one per host.
    private let echoes: [Slot]
    private let locators: [Slot]

    init(state: State, config: ExitFollowConfig, input: ExitFollowInput) {
        s = state
        t = config.timing
        i = input

        var echoes: [Slot] = []
        var locators: [Slot] = []
        var ids: Set<String> = []
        var hosts: Set<String> = []
        for (order, endpoint) in config.endpoints.enumerated() where endpoint.isWellFormed && !ids.contains(endpoint.id) {
            switch endpoint.role {
            case .echo:
                guard endpoint.family == .ipv4 else { continue }
                echoes.append(Slot(order: order, endpoint: endpoint))
            case .zone:
                // Asked over IPv4 like the echo whose address it is told: IPv6 has no part in a
                // check. Skipped before its host is taken, so the service's IPv4 entry still counts.
                guard endpoint.family == .ipv4 else { continue }
                // The same service listed twice would agree with itself and pass for two.
                guard hosts.insert(endpoint.host).inserted else { continue }
                locators.append(Slot(order: order, endpoint: endpoint))
            case .zoneList:
                continue
            }
            ids.insert(endpoint.id)
            if echoes.count + locators.count == ExitFollow.maxEndpoints { break }
        }
        self.echoes = echoes
        self.locators = locators
    }

    // MARK: Durations

    private var now: Timestamp { i.now }

    // A configuration with a zero, a negative or a non-number where a duration goes must not make
    // the machine spin: at most one check a second, and a request always gets a moment. Nor may a
    // huge one overflow: the interval plus its spread, added to the clock, has to stay a time a
    // caller can set a timer by. A year is far beyond any sensible setting.
    private static let longest: Double = 365 * 86_400

    private static func duration(_ value: Double, atLeast least: Double, otherwise fallback: Double) -> Double {
        value.isFinite ? min(max(value, least), longest) : fallback
    }

    private var gap: Double { Self.duration(t.minimumGap, atLeast: 1, otherwise: 5) }
    private var interval: Double { Self.duration(t.interval, atLeast: 1, otherwise: 90) }
    private var spread: Double { Self.duration(t.jitter, atLeast: 0, otherwise: 30) }
    private var settle: Double { Self.duration(t.settleDelay, atLeast: 0, otherwise: 10) }
    private var recheckDelay: Double { Self.duration(t.recheckDelay, atLeast: 0, otherwise: 2.5) }
    private var evidenceWait: Double { Self.duration(t.evidenceWait, atLeast: 0, otherwise: 2) }
    private var patience: Double { Self.duration(t.requestTimeout, atLeast: 1, otherwise: 8) }
    private var cooldown: Double { Self.duration(t.endpointCooldown, atLeast: 0, otherwise: 3600) }
    private var retry: Double { Self.duration(t.retryDelay, atLeast: gap, otherwise: 30) }
    private var unstableWindow: Double { Self.duration(t.unstableWindow, atLeast: 0, otherwise: 600) }
    private var changeWindow: Double { Self.duration(t.regionChangeWindow, atLeast: 0, otherwise: 3600) }
    private var hold: Double { Self.duration(t.undecidedHold, atLeast: 0, otherwise: 3600) }

    // MARK: One step

    mutating func take(_ event: ExitFollowEvent) {
        let persistedBefore = s.persisted
        let statusBefore = s.status

        clampToClock()
        resumeIfDue()
        updateGate()
        handle(event)
        expireRequests()
        expireEvidenceWait()
        advanceRecheck()
        startCheckIfDue()

        if s.status != statusBefore { out.append(.status(s.status)) }
        scheduleWake()
        if s.persisted != persistedBefore { out.insert(.persist, at: 0) }
    }

    /// Time is the wall clock, and that can be set back. No deadline may then lie further ahead
    /// than the duration it was made from, or the machine would sit still until the old time
    /// comes round again; and no past event may count as more recent than now.
    private mutating func clampToClock() {
        let now = self.now
        if let ended = s.lastCheckEnded, ended > now { s.lastCheckEnded = now }
        if let until = s.settleUntil { s.settleUntil = min(until, now + settle) }
        if let at = s.nextCheckAt { s.nextCheckAt = min(at, now + max(interval + spread, retry, gap)) }
        let latestCooldown = now + cooldown
        for (id, until) in s.persisted.cooldowns where until > latestCooldown {
            s.persisted.cooldowns[id] = latestCooldown
        }
        if let held = s.undecided, held.at > now { s.undecided?.at = now }
        if let located = s.located, located.at > now { s.located?.at = now }
        s.regionChanges = s.regionChanges.map { min($0, now) }
        if let check = s.check {
            let latestDeadline = now + patience
            for (id, flight) in check.requests where flight.deadline > latestDeadline {
                s.check?.requests[id]?.deadline = latestDeadline
            }
            // The recheck is timed from the echo: an echo left in the old timeline would put it
            // off until that time came round again, with the new exit unconfirmed meanwhile.
            if let at = check.echoAt, at > now { s.check?.echoAt = now }
            let latestEvidence = now + evidenceWait
            if let until = check.evidenceUntil, until > latestEvidence { s.check?.evidenceUntil = latestEvidence }
            let latestRecheck = now + recheckDelay
            if let at = check.recheckAt, at > latestRecheck { s.check?.recheckAt = latestRecheck }
        }
    }

    /// Following that stopped resumes by itself (0.4.0), as the helper's does and by the same
    /// table (`HelperPolicy.resumeWait`): an hour after the stop, twice the last wait for a stop
    /// within a day of such a resume, eight hours at most. It has to happen here too, and first:
    /// this machine counts the region changes as strictly as the helper and before it, so it is
    /// the one that stops, and the helper, which is then proposed nothing, never does. The pardon
    /// is the manual check's: the changes that stopped it no longer count, the exit is unconfirmed,
    /// and the next check follows the exit as it is now. What the helper makes of that proposal is
    /// still the helper's to say, by its own count.
    ///
    /// The clock is not trusted to run forward: a stop "after now" is waited for from its own
    /// time, unless it lies further ahead than a whole wait; then the wait starts again from now.
    private mutating func resumeIfDue() {
        guard s.persisted.stoppedFollowing, now.isFinite else { return }
        guard let since = s.persisted.stoppedAt, since.isFinite else {
            s.persisted.stoppedAt = now
            return
        }
        let wait = HelperPolicy.resumeWait(stoppedAt: since, last: s.persisted.lastResume)
        if since - now > wait {
            s.persisted.stoppedAt = now
            return
        }
        guard now - since >= wait else { return }
        s.persisted.stoppedFollowing = false
        s.persisted.stoppedAt = nil
        s.persisted.lastResume = FollowResume(at: now, waited: wait)
        s.regionChanges = []
        s.status = .unconfirmed
    }

    private mutating func updateGate() {
        let open = ExitFollow.requestsAllowed(pathClear: i.pathClear, client: i.client)
        guard open != s.gateOpen else { return }
        s.gateOpen = open
        if open {
            // The VPN came up, or the client went back to global mode: measured like after any
            // other change of the network, once it has settled.
            s.settleUntil = now + settle
        } else {
            // From here on an answer would describe this network rather than the exit.
            abandonCheck()
            if s.manualAsked { s.manualCutShort = true }
            s.manualPending = false
            s.manualAsked = false
            s.nodePending = false
            unconfirm()
        }
    }

    private mutating func handle(_ event: ExitFollowEvent) {
        switch event {
        case .tick:
            break

        case .networkChanged, .woke:
            // Whatever is in flight was measured on a network that is no longer the current one,
            // and what was confirmed before is not known to hold any more.
            abandonCheck()
            unconfirm()
            s.settleUntil = now + settle
            // The check after the settle answers a manual check asked for before the change, and
            // a change of node too.
            s.manualPending = false
            s.nodePending = false

        case .freshCheck:
            // What the check under way asked went out before the change: no measurement through
            // it. The exit stays as it was vouched for; the next check, at once, proposes what it
            // locates. Stopped following stays stopped, and owes the proposal until it resumes.
            abandonCheck()
            s.freshPending = true
            s.freshOwed = true

        case .nodeChanged:
            // A check under way may be measuring the node before the switch, and what was
            // confirmed was that node's exit. The protected apps freeze now; the check that
            // follows needs no settle delay, since only the client's choice of node changed. A
            // network change that is still settling keeps its delay: the check after it answers
            // this too. Following that has stopped stays stopped: a switch of node is no pardon.
            abandonCheck()
            unconfirm()
            if s.gateOpen { s.nodePending = true }

        case .manualCheck:
            resumeFollowing()
            // A check under way is the answer, and the user's own from here on; while requests
            // are stopped there is none to give.
            if s.check != nil {
                s.check?.manual = true
                s.manualAsked = true
                s.manualCutShort = false
            } else if s.gateOpen {
                s.manualPending = true
                s.manualAsked = true
                s.manualCutShort = false
            }

        case .answer(let requestID, let result):
            // Not waited for: an abandoned check, a request that already timed out, a repeat.
            guard let flight = s.check?.requests.removeValue(forKey: requestID) else { break }
            switch result {
            case .failure(let failure):
                failed(flight, failure)
            case .body(let body):
                if let decoded = Decoders.decode(flight.decoder, body) {
                    accept(flight, decoded, body: body)
                } else {
                    failed(flight, .undecodable)
                }
            }

        case .clientConnections(let connections, let proxies):
            // About this check's echo, whenever it comes while the check is under way: the wait
            // only bounds how long the check holds still for it. After the check, it is too late.
            guard let check = s.check, check.address != nil, let host = check.echoHost else { break }
            switch ClientAPI.wentThroughNode(host: host, in: connections, proxies: proxies) {
            case true?: s.check?.sighting = .throughNode
            case false?: s.check?.sighting = .direct
            // A list the connection has already left says nothing new: it undoes no sighting.
            case nil: if check.sighting == nil { s.check?.sighting = .notListed }
            }
            if check.phase == .evidence {
                afterEvidence()
            } else if s.check?.sighting == .direct {
                // Late, but still before the address is told to anyone else, or before a proposal.
                conclude(.direct)
            }

        case .daemonExit(let reported):
            // About this check's echo, as above. The daemon's address equal to the echoed one is
            // the evidence; another address, or none, is no evidence at all: never "direct" (the
            // daemon measures now and then, and its word can be a moment old), and it undoes no
            // sighting.
            guard let check = s.check, let address = check.address else { break }
            if let reported = reported, reported == address {
                s.check?.sighting = .daemonExit
            } else if check.sighting == nil {
                s.check?.sighting = .notListed
            }
            if check.phase == .evidence { afterEvidence() }
        }
    }

    private var clientWasRead: Bool {
        guard case .read? = i.client?.status else { return false }
        return true
    }

    /// The status after something that leaves the exit unknown. Stopped following stays.
    private mutating func unconfirm() {
        // Another network or another node: how the exit moved before says nothing about this one.
        s.movedInARow = 0
        guard !s.persisted.stoppedFollowing else { return }
        s.status = .unconfirmed
    }

    /// A manual check: the user asks to look again, an address the services disagreed about
    /// included, and, when following had stopped, to follow again. Only then are the region
    /// changes that stopped it forgiven: a check asked for while following is no pardon.
    private mutating func resumeFollowing() {
        s.undecided = nil
        guard s.persisted.stoppedFollowing else { return }
        s.persisted.stoppedFollowing = false
        s.persisted.stoppedAt = nil
        s.regionChanges = []
        s.status = .unconfirmed
    }

    // MARK: Endpoints

    private func available(_ slot: Slot) -> Bool {
        guard let until = s.persisted.cooldowns[slot.endpoint.id] else { return true }
        return now >= until
    }

    /// The echo endpoint to ask next in this check: the first that has not failed in it and is
    /// not cooling down. The user's own check asks one that is cooling down rather than give up,
    /// each at most once: it fails in this check when it refuses again.
    private func nextEcho(_ check: State.Check) -> Slot? {
        let untried = echoes.filter { !check.failed.contains($0.endpoint.id) }
        return untried.first(where: available) ?? (check.manual ? untried.first : nil)
    }

    /// Whether a geolocation service that is cooling down may be asked about `address` all the
    /// same, by a check that cannot locate the exit without it. The user's own check may ask any.
    /// Otherwise only a service that refused other exits than this one, and no more than a few:
    /// asking again from the exit it refused only makes a rate limit worse, and a service that
    /// refuses exit after exit refuses this Mac.
    private func mayLift(_ slot: Slot, for address: IPAddress, manual: Bool) -> Bool {
        if manual { return true }
        guard let refused = s.refusedExits[slot.endpoint.id], !refused.isEmpty else { return false }
        return !refused.contains(address) && refused.count < ExitFollow.refusedExitsAllowed
    }

    private mutating func send(_ slot: Slot, _ purpose: State.Purpose, about address: IPAddress? = nil) {
        let id = s.nextRequestID
        s.nextRequestID += 1
        let endpoint = slot.endpoint
        var url = endpoint.url
        if let address = address {
            url = url.replacingOccurrences(of: SyncEndpoint.addressPlaceholder, with: address.fullText)
        }
        let deadline = now + patience
        s.check?.requests[id] = State.Flight(endpoint: endpoint.id, order: slot.order, decoder: endpoint.decoder,
                                             purpose: purpose, deadline: deadline)
        s.check?.asked.insert(endpoint.id)
        out.append(.request(SyncRequest(id: id, endpoint: endpoint.id, url: url, family: endpoint.family, deadline: deadline)))
    }

    // MARK: Answers

    private mutating func failed(_ flight: State.Flight, _ failure: SyncFailure) {
        if case .http(let status) = failure, status == 403 || status == 429 {
            // The service refuses this client or is rate-limiting it: asking again only makes that
            // worse. A timeout cools nothing: the same endpoint may well answer the next check.
            s.persisted.cooldowns[flight.endpoint] = now + cooldown
            // Which exit a geolocation service refused is kept in memory, never on disk.
            if flight.purpose == .locate, let address = s.check?.address {
                var refused = s.refusedExits[flight.endpoint] ?? []
                if !refused.contains(address) { refused.append(address) }
                s.refusedExits[flight.endpoint] = refused
            } else {
                s.refusedExits[flight.endpoint] = nil
            }
        }
        switch flight.purpose {
        case .echo:
            s.check?.failed.insert(flight.endpoint)
            askEcho()
        case .recheck:
            s.check?.failed.insert(flight.endpoint)
            askRecheck()
        case .locate:
            weigh()
        }
    }

    private mutating func accept(_ flight: State.Flight, _ decoded: Decoded, body: Data) {
        guard let check = s.check else { return }
        switch (flight.purpose, decoded) {
        case (.echo, .address(let address)):
            guard address.family == .ipv4 else { failed(flight, .wrongFamily); return }
            echoed(address, by: flight.endpoint)

        case (.recheck, .address(let address)):
            guard address.family == .ipv4 else { failed(flight, .wrongFamily); return }
            // The same address as a moment ago, or the exit was changing while it was measured.
            guard address == check.address else {
                conclude(.failed(.exitMoved))
                return
            }
            locate()

        case (.locate, .zone(let answer)):
            if let subject = answer.subject, subject != check.address { failed(flight, .wrongSubject); return }
            guard let zone = i.catalog.canonicalize(answer.zone) else { failed(flight, .unknownZone); return }
            s.check?.votes.append(State.Vote(order: flight.order, zone: zone, asn: answer.asn,
                                             country: ExitFollow.country(flight.decoder, body)))
            weigh()

        default:
            // Cannot happen: the endpoint's decoder fixes the shape of its answer.
            failed(flight, .undecodable)
        }
    }

    // MARK: Echo, evidence, recheck

    private mutating func askEcho() {
        guard let check = s.check else { return }
        guard let next = nextEcho(check) else {
            conclude(.failed(.unreachable))
            return
        }
        s.check?.phase = .echo
        send(next, .echo)
    }

    private mutating func echoed(_ address: IPAddress, by endpoint: String) {
        let now = self.now
        let host = echoes.first { $0.endpoint.id == endpoint }?.endpoint.host
        s.check?.address = address
        s.check?.echoHost = host
        s.check?.echoAt = now
        // A new address is enough to stop vouching for the zone: the protected apps freeze now,
        // not after the recheck and the lookups.
        if case .confirmed = s.status, s.located?.address != address { s.status = .unconfirmed }
        if clientWasRead {
            let until = now + evidenceWait
            s.check?.phase = .evidence
            s.check?.evidenceUntil = until
            out.append(.readClientConnections)
        } else {
            afterEvidence()
        }
    }

    /// The evidence is in, or will not come.
    private mutating func afterEvidence() {
        guard let check = s.check, let address = check.address else { return }
        if check.sighting == .direct {
            // The echo left without a node: the address it reported is this network's own, and
            // no one else is told it.
            conclude(.direct)
            return
        }
        if let located = s.located, located.address == address {
            // The exit of the last located check: nothing more to ask.
            arrived(address: address, zone: located.zone, asn: located.asn, country: located.country)
            return
        }
        if let held = s.undecided, held.address == address, now < held.at + hold {
            conclude(.failed(.noAgreement))
            return
        }
        let at = (check.echoAt ?? now) + recheckDelay
        s.check?.phase = .recheckWait
        s.check?.recheckAt = at
        advanceRecheck()
    }

    private mutating func advanceRecheck() {
        guard let check = s.check, check.phase == .recheckWait, let at = check.recheckAt, now >= at else { return }
        askRecheck()
    }

    private mutating func askRecheck() {
        guard let check = s.check else { return }
        // The first endpoint that has not failed in this check is the one that gave the address:
        // the same route as a moment ago. Should it fail now, the next one, since in global mode
        // every host is reached through the same node.
        guard let next = nextEcho(check) else {
            conclude(.failed(.unreachable))
            return
        }
        s.check?.phase = .recheck
        send(next, .recheck)
    }

    // MARK: Locating

    private mutating func locate() {
        guard let check = s.check, let address = check.address else { return }
        // Before anyone is told the address: can two services be asked at all?
        var ready = locators.filter(available).count
        if ready < 2 {
            // Not without a service that is cooling down: the check asks those it may (`mayLift`),
            // once. While two others can be asked, such a service is left alone at first, whatever
            // the exit and whoever asks; `weigh` turns to it when those two did not settle the exit.
            let lifted = locators.filter { !available($0) && mayLift($0, for: address, manual: check.manual) }.map(\.endpoint.id)
            s.check?.lifted = Set(lifted)
            ready += lifted.count
        }
        guard ready >= 2 else {
            conclude(.failed(.noAgreement))
            return
        }
        s.check?.phase = .locate
        weigh()
    }

    /// Looks at the answers so far. Decides as soon as two agree, and asks one more service
    /// whenever those still to come could no longer make a pair, as long as the services left
    /// could still complete one; it gives up otherwise, also with a service left that could not.
    /// Two are asked at first: the fewest that can decide, and the fewest third parties told the
    /// address.
    /// A service that is cooling down comes last, and only if it may be asked at all (`mayLift`).
    private mutating func weigh() {
        guard let check = s.check, check.phase == .locate, let address = check.address else { return }
        if let pair = ExitFollowStepper.agreement(check.votes) {
            // Of the names the agreeing services gave, the one from the endpoint that comes first
            // in the configuration, so that which answer arrived first does not decide the spelling.
            let zone = pair.min { $0.order < $1.order }?.zone ?? pair[0].zone
            arrived(address: address, zone: zone, asn: ExitFollowStepper.shared(pair.compactMap(\.asn)),
                    country: ExitFollowStepper.shared(pair.compactMap(\.country)))
            return
        }
        // A request whose time is up is no answer still to come, even while its timeout is still
        // being worked through (`expireRequests` takes them one at a time).
        var pending = check.requests.values.filter { $0.purpose == .locate && $0.deadline > now }.count
        // A pair needs an answer still to come, and two answers in all.
        while !(pending >= 1 && check.votes.count + pending >= 2) {
            let asked = s.check?.asked ?? []
            let lifted = s.check?.lifted ?? []
            let manual = s.check?.manual ?? false
            let unasked = locators.filter { !asked.contains($0.endpoint.id) }
            let ready = unasked.filter { available($0) || lifted.contains($0.endpoint.id) }
            // The services that could be asked did not settle the exit: they disagree, or one of
            // them did not answer (a timeout cools nothing, so it counted when the check began).
            // Before giving up, a service that is cooling down is asked on the same terms as at
            // the start (`mayLift`), once in this check. Only now: while the others could still
            // make a pair it was left alone.
            let cooling = unasked.filter { !available($0) && !lifted.contains($0.endpoint.id) && mayLift($0, for: address, manual: manual) }
            // Nobody is told the address for nothing: one more service is asked only while those
            // that can still be asked, with the answers here and still to come, could make a pair.
            guard check.votes.count + pending + ready.count + cooling.count >= 2 else {
                notLocated()
                return
            }
            if let next = ready.first {
                send(next, .locate, about: address)
            } else if let next = cooling.first {
                s.check?.lifted.insert(next.endpoint.id)
                send(next, .locate, about: address)
            } else {
                notLocated()
                return
            }
            pending += 1
        }
    }

    /// The first answers, in the order they arrived, that name one zone.
    private static func agreement(_ votes: [State.Vote]) -> [State.Vote]? {
        for (index, vote) in votes.enumerated() {
            let allies = votes[..<index].filter { ZoneCatalog.equivalent($0.zone, vote.zone) }
            if !allies.isEmpty { return allies + [vote] }
        }
        return nil
    }

    /// The value every answer that gives one agrees on; nothing when they differ or none gives one.
    private static func shared<Value: Equatable>(_ values: [Value]) -> Value? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private mutating func notLocated() {
        if let check = s.check, let address = check.address, check.votes.count >= 2 {
            // The services answered and disagree. Their databases will not agree a minute later.
            s.undecided = State.Undecided(address: address, at: now)
        }
        conclude(.failed(.noAgreement))
    }

    // MARK: Following

    /// A check located the exit. Whether its zone is followed depends on the checks before it.
    private mutating func arrived(address: IPAddress, zone decided: ZoneID, asn: UInt32?, country: String?) {
        let previous = s.located
        // One spelling per zone: a zone that merely comes back under its other name is no change.
        var zone = decided
        if let followed = s.followed, ZoneCatalog.equivalent(followed, zone) {
            zone = followed
        } else if let previous = previous, ZoneCatalog.equivalent(previous.zone, zone) {
            zone = previous.zone
        }
        s.located = State.Located(address: address, zone: zone, asn: asn, country: country, at: now)

        // Two located checks minutes apart in different zones: the exit flips between regions (a
        // group that picks its node by latency does that). Nothing is followed until the same zone
        // is seen twice in a row: every change of the system zone is seen by every running app.
        if let previous = previous, now - previous.at <= unstableWindow, !ZoneCatalog.equivalent(previous.zone, zone) {
            conclude(.unstable)
            return
        }

        if let followed = s.followed, !ZoneCatalog.equivalent(followed, zone) {
            s.regionChanges = s.regionChanges.filter { now - $0 < changeWindow }
            s.regionChanges.append(now)
            if s.regionChanges.count > ExitFollow.regionChangesAllowed {
                // An exit that keeps changing region would have the system zone say more than it
                // hides: each change is seen by every running app and recorded where any app can
                // read it. The user decides when to follow again; left alone, the machine
                // does after an hour, and ever more slowly (`resumeIfDue`).
                s.persisted.stoppedFollowing = true
                s.persisted.stoppedAt = now
                conclude(.stoppedFollowing)
                return
            }
        }
        s.followed = zone
        let evidence: ExitProposal.Evidence
        switch s.check?.sighting {
        case .throughNode?: evidence = .throughNode
        case .daemonExit?: evidence = .daemonExit
        case .direct?, .notListed?, nil: evidence = .unverified
        }
        // An address is proposed once. One proposed before the daemon's own word on it was in is
        // proposed once more with that word: the helper refuses an exit in the Mac's own zone
        // without it, the daemon's word can be a moment late, and the same server gives the same
        // address at every check, so nothing else would ever tell the helper.
        let daemonWordIsNew = evidence == .daemonExit && !s.proposedWithDaemonExit
        // A fresh check's exit is proposed whatever was proposed before (`freshCheck`): only a
        // proposal tells the helper of a measurement made now.
        if s.proposed != address || daemonWordIsNew || s.freshOwed {
            s.freshOwed = false
            s.proposed = address
            s.proposedWithDaemonExit = evidence == .daemonExit
            out.append(.propose(ExitProposal(ip: address, zone: zone, asn: asn, country: country, evidence: evidence)))
        }
        conclude(.confirmed(zone))
    }

    // MARK: Ending a check

    private mutating func conclude(_ status: ExitFollowStatus) {
        guard s.check != nil else { return }
        s.check = nil
        s.status = status
        // Whatever check concludes answers a click that waited for it or merged into it.
        s.manualAsked = false
        // Counted to the number that matters and no further.
        s.movedInARow = status == .failed(.exitMoved) ? min(s.movedInARow + 1, ExitFollow.movesInARowThatLast) : 0
        s.lastCheckEnded = now
        s.checksDone += 1
        let wait: Double
        switch status {
        case .stoppedFollowing:
            s.nextCheckAt = nil
            return
        case .failed(.unreachable), .failed(.exitMoved):
            wait = retry
        case .unconfirmed, .confirmed, .direct, .unstable, .failed(.noAgreement):
            wait = interval + ExitFollow.jitter(seed: s.seed, check: s.checksDone, range: spread)
        }
        s.nextCheckAt = now + max(wait, gap)
    }

    /// Drops the check without an outcome. Answers to its requests are stale from here on.
    private mutating func abandonCheck() {
        guard s.check != nil else { return }
        s.check = nil
        s.lastCheckEnded = now
    }

    // MARK: Time

    private mutating func expireRequests() {
        guard let check = s.check else { return }
        for id in check.requests.filter({ $0.value.deadline <= now }).keys.sorted() {
            // An earlier timeout in this loop may have ended the check.
            guard let flight = s.check?.requests.removeValue(forKey: id) else { continue }
            failed(flight, .timeout)
        }
    }

    private mutating func expireEvidenceWait() {
        guard let check = s.check, check.phase == .evidence, let until = check.evidenceUntil, now >= until else { return }
        // The list did not come: nobody can tell which way the echo went.
        afterEvidence()
    }

    /// When the next check is due; `nil` when nothing calls for one. Both starting a check and the
    /// wake-up the machine asks for come from here.
    private func nextCheck() -> Timestamp? {
        guard s.gateOpen, !s.persisted.stoppedFollowing else { return nil }
        let gate = s.lastCheckEnded.map { $0 + gap } ?? now
        // A manual check is the one thing that does not wait for the network to settle.
        if s.manualPending { return gate }
        if let until = s.settleUntil { return max(gate, until) }
        // A switch of node does not wait for the next interval, only for the minimum gap; nor
        // does a fresh check.
        if s.nodePending || s.freshPending { return gate }
        return max(gate, s.nextCheckAt ?? now)
    }

    private mutating func startCheckIfDue() {
        guard s.check == nil, let due = nextCheck(), now >= due else { return }
        // This check serves every reason there was for one. A settle delay that has not passed
        // stays: the check it stands for is still to come.
        let manual = s.manualPending
        s.manualPending = false
        s.nodePending = false
        s.freshPending = false
        if let until = s.settleUntil, now >= until { s.settleUntil = nil }
        s.persisted.cooldowns = s.persisted.cooldowns.filter { now < $0.value }
        s.refusedExits = s.refusedExits.filter { s.persisted.cooldowns[$0.key] != nil }
        s.check = State.Check(manual: manual)
        askEcho()
    }

    private mutating func scheduleWake() {
        var times: [Timestamp] = []
        if let check = s.check {
            times += check.requests.values.map(\.deadline)
            if check.phase == .evidence, let until = check.evidenceUntil { times.append(until) }
            if check.phase == .recheckWait, let at = check.recheckAt { times.append(at) }
        } else if let next = nextCheck() {
            times.append(next)
        }
        // Stopped: nothing is asked, and the one thing to wake for is the resume.
        if s.persisted.stoppedFollowing, let since = s.persisted.stoppedAt {
            times.append(since + HelperPolicy.resumeWait(stoppedAt: since, last: s.persisted.lastResume))
        }
        // Everything that was due has been dealt with above, so this lies ahead. Should it not,
        // an immediate wake-up is still better than none.
        if let next = times.min() { out.append(.wake(at: max(next, now))) }
    }
}

// MARK: - Printing

// What can end up in a log: never an address (not even truncated), a zone, a country, a network
// number or a node name. The mirrors have no children, so that `dump` cannot reach them either.

extension ExitProposal: CustomStringConvertible, CustomReflectable {
    public var description: String { "exit proposal (evidence: \(evidence.rawValue))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension ExitFollowStatus: CustomStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .unconfirmed: return "unconfirmed"
        case .confirmed: return "confirmed"
        case .direct: return "direct"
        case .unstable: return "unstable"
        case .stoppedFollowing: return "stopped following"
        case .failed(let failure): return "failed (\(failure.rawValue))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension ExitFollowAction: CustomStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        // Without the URL, which carries the address of a lookup.
        case .request(let request): return request.description
        case .readClientConnections: return "read the client's connections"
        case .propose(let proposal): return proposal.description
        case .status(let status): return "status \(status)"
        case .persist: return "persist"
        case .wake(let at): return "wake at \(at)"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension ExitFollowEvent: CustomStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .tick: return "tick"
        case .networkChanged: return "network changed"
        case .woke: return "woke"
        case .manualCheck: return "manual check"
        case .nodeChanged: return "node changed"
        case .answer(let id, .body(let body)): return "answer to request \(id) (\(body.count) bytes)"
        case .answer(let id, .failure(let failure)): return "answer to request \(id) (\(failure.label))"
        case .clientConnections(let connections, _): return "client connections (\(connections.count))"
        case .daemonExit(let address): return "the daemon's exit (\(address == nil ? "none" : "an address"))"
        case .freshCheck: return "fresh check"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension ExitFollowState: CustomStringConvertible, CustomReflectable {
    public var description: String { "exit following: \(status), " + (isChecking ? "checking" : "idle") }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

// What the lock is handed (`ExitFollowState.exitState`). A confirmed exit carries its zone, the real
// one when the exit turns out to be this Mac's own network. ExitState.swift has to stay the brief's
// one-line declaration, shared with the lock, so its redaction lives here; the integrator keeps
// exactly one such conformance.
extension ExitState: CustomStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .unconfirmed: return "unconfirmed"
        case .confirmed: return "confirmed"
        case .direct: return "direct"
        case .unstable: return "unstable"
        case .stoppedFollowing: return "stopped following"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}
