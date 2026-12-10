import Foundation

// The root helper's lock loop (0.3.0, spec v2 §3): at every event (the agent's report, the one
// second timer, a change of the zone link, of the network, of power, an administrator's request)
// the helper puts together what it knows and decides again. Everything that decides is here; the
// macOS layer gathers the facts and carries the outcome out (freeze, thaw, write the zone).
//
// What goes into one decision, and why:
// - The exit is composed by `LockExit` from the agent's report, the last submission and the
//   helper's verdict on it, and the record, never taken from the agent as it is. One more rule
//   comes first (spec v2 §2.3): when the client's node changes (the report's node epoch moves on),
//   the exit counts as unconfirmed until the agent has seen the change (a report that is not
//   confirmed) and confirmed again. The agent unconfirms on its own when its node changes; a
//   report that says confirmed with a new node, stale or wrong, is not believed.
// - After a wake the lock gives `wakeUnverified` until the exit is confirmed by a report the
//   agent sent after the wake: a report from before the sleep says nothing about the network the
//   Mac woke up in.
// - While the user's session ends (the agent said `sessionEnding`), nothing is frozen and the
//   agent's silence does not count, for three minutes at most, until the session resumes or the
//   console user changes: a stopped app cannot answer the request to quit, and would stall the
//   logout or lose its work.
// - The DNS server on this Mac counts as the client's (`localResolverIsClient`) when the agent's
//   probe saw fake-IP answers (spec v2 §2.5), and only a probe made under the DNS servers the
//   helper reads now: the agent's last report can be from before a change of the network that the
//   helper has already read, and a word on the DNS before the change says nothing about the DNS
//   after it (`probedFakeIP`, review LOCK-1).
// - Location Services: the agent's reading (CLLocationManager, the effect a fix aims at) when its
//   report has one, else the helper's own read of locationd's preferences.
// - The zone: the helper writes the accepted zone when the link does not hold it. Its own change
//   (an exit just accepted, an administrator's zone) is a plain write; a link that held the zone
//   the helper wrote and holds another now was changed by something else, and the zone guard
//   decides (at most two rewrites in ten minutes, then an alarm). Nothing is written while
//   protection is off, while a write is under way, or while the session ends.
//
// The facts hold the real zone (the link) and the client's state; nothing here prints them.

/// Sleep and wake, as the helper tracks them between IOKit's notices.
public enum HelperPower: Equatable, Sendable {
    case awake
    /// The system announced sleep: the apps are frozen before it sleeps.
    case goingToSleep
    /// The Mac woke at this monotonic time: just woken until an exit is confirmed by a report the
    /// agent sent after it.
    case woke(at: Double)
}

/// The node at the end of the client's GLOBAL group, as the agent's reports say it (spec v2 §2.3).
public struct NodeEpochGuard: Equatable, Sendable {
    /// The last node epoch of a report whose client was read.
    public private(set) var epoch: Int?
    /// The node changed and the agent has not been seen to notice it yet.
    public private(set) var awaitingRecheck = false

    public init() {}

    /// Takes in the next report. A change of the node is noticed only from one read client to
    /// another: the agent cannot know the node of a client it could not read.
    public mutating func observe(_ report: AgentReport) {
        if let client = report.client, client.status == .read {
            if let known = epoch, known != client.nodeEpoch { awaitingRecheck = true }
            epoch = client.nodeEpoch
        }
        // A report that is not confirmed shows the agent checking again: what it confirms next is
        // its own fresh word about the new node.
        if case .confirmed = report.exit {} else { awaitingRecheck = false }
    }

    /// The agent's exit as the helper takes it: unconfirmed while the node changed and the agent
    /// still says confirmed.
    public func exit(of report: AgentReport) -> ExitState {
        if awaitingRecheck, case .confirmed = report.exit { return .unconfirmed }
        return report.exit
    }
}

/// The user's session is ending (the agent saw `willPowerOffNotification`).
public struct HelperSessionState: Equatable, Sendable {
    /// The longest a session may take to end before the lock applies again (a logout that was
    /// cancelled without the agent saying so).
    public static let limit: Double = 180

    /// The monotonic time the agent said the session is ending.
    public private(set) var endingSince: Double?

    public init() {}

    public mutating func ending(at mono: Double) { endingSince = mono }
    /// The session goes on (a logout was cancelled), or another user is at the console now.
    public mutating func resumed() { endingSince = nil }

    /// Whether the session counts as ending now. A clock that runs backwards ends it: the lock
    /// applies again.
    public func isEnding(at mono: Double) -> Bool {
        guard let since = endingSince, mono.isFinite, since.isFinite else { return false }
        return mono >= since && mono - since < HelperSessionState.limit
    }
}

/// The environment as the helper reads it as root, reduced to what the lock and the fixes use.
public struct HelperEnvironment: Equatable, Sendable {
    public var conditions: Set<LeakCondition>
    public var dnsPaths: [EnvironmentFacts.Path]
    /// `nil` when it could not be read, and when only the older record was found.
    public var automaticZone: Bool?
    public var uplinkHasIPv4: Bool
    public var globalIPv6OutsideTunnel: Bool
    /// A physical service whose IPv6 is on has a router advertisement (0.4.6,
    /// `EnvironmentFacts.ipv6RouterAdvertised`): the `raPresent` of `FixPlan.ipv6Decision`.
    /// Not read counts as none, as a global address not seen does.
    public var ipv6RouterAdvertisedOutsideTunnel: Bool

    public init(conditions: Set<LeakCondition>, dnsPaths: [EnvironmentFacts.Path], automaticZone: Bool?, uplinkHasIPv4: Bool,
                globalIPv6OutsideTunnel: Bool, ipv6RouterAdvertisedOutsideTunnel: Bool = false) {
        self.conditions = conditions
        self.dnsPaths = dnsPaths
        self.automaticZone = automaticZone
        self.uplinkHasIPv4 = uplinkHasIPv4
        self.globalIPv6OutsideTunnel = globalIPv6OutsideTunnel
        self.ipv6RouterAdvertisedOutsideTunnel = ipv6RouterAdvertisedOutsideTunnel
    }

    public init(facts: EnvironmentFacts) {
        self.init(conditions: EnvironmentCheck.conditions(facts), dnsPaths: facts.dns,
                  automaticZone: facts.automaticZoneConfirmed ? facts.automaticZone : nil,
                  uplinkHasIPv4: facts.uplinkHasIPv4, globalIPv6OutsideTunnel: facts.globalIPv6OutsideTunnel,
                  ipv6RouterAdvertisedOutsideTunnel: facts.ipv6RouterAdvertised == true)
    }

    /// Before the environment was read, or when the reading is too old to go by: where traffic,
    /// IPv6 and DNS go is not known. IPv4 is not taken for granted either, so the IPv6 fix waits.
    public static let unknown = HelperEnvironment(conditions: [.routeUnknown, .ipv6Unknown, .dnsUnknown], dnsPaths: [],
                                                  automaticZone: nil, uplinkHasIPv4: false, globalIPv6OutsideTunnel: false)
}

extension ClientObservation {
    /// The agent's summary as the lock reads it (`LockPolicy` looks at the mode, the TUN and the
    /// DIRECT ending only). The summary names no core and no way the interface was found; those
    /// two are filled with fixed values the lock never reads.
    public init(summary: ClientSummary) {
        switch summary.status {
        case .noInterface: self.init(running: [], status: .noInterface)
        case .locked: self.init(running: [], status: .locked)
        case .conflicting: self.init(running: [], status: .conflicting)
        case .read:
            let state = ClientState(mode: summary.mode ?? .unknown, tunEnabled: summary.tunEnabled, globalNode: nil,
                                    globalEndsDirect: summary.globalEndsDirect)
            self.init(running: [], status: .read(state, core: .otherClash, clientID: nil, source: .socket))
        }
    }
}

/// What the helper does about the zone link.
public enum ZoneAction: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The helper's own change: an accepted zone, or an administrator's, not written yet.
    case write(ZoneID)
    /// Something else changed the link: put the accepted zone back (record the rewrite first).
    case guardRewrite(ZoneID)

    public var zone: ZoneID {
        switch self {
        case .write(let zone), .guardRewrite(let zone): return zone
        }
    }

    public var description: String {
        switch self {
        case .write: return "write the accepted zone"
        case .guardRewrite: return "put the accepted zone back"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Everything one decision goes by.
public struct HelperLoopInput: Sendable {
    public var record: HelperRecord
    /// The lock as decided last (`LockState.fresh` after a start).
    public var previous: LockState
    /// The agent's last report, and the monotonic time it came at; `nil` when none came since
    /// the helper started.
    public var report: AgentReport?
    public var reportAt: Double?
    /// The node guard, with the report already taken in.
    public var nodeGuard: NodeEpochGuard
    public var lastSubmission: ExitProposalSubmission?
    public var lastVerdict: HelperVerdict?
    /// `nil` before the environment was read, or when the reading is too old.
    public var environment: HelperEnvironment?
    /// Root saw the client's code behind the DNS server on this Mac (`ClientIdentity`); `nil`
    /// when there is no such server or it was not looked at.
    public var resolverOwnerIsClient: Bool?
    /// The system's DNS servers (State:/Network/Global/DNS, ServerAddresses) as the helper read
    /// them with the environment; `nil` before the first reading. The agent's fake-IP word counts
    /// only when it was probed under these (`HelperLoop.probedFakeIP`). Addresses: never printed.
    public var dnsServers: [String]?
    /// What root saw of a VPN with its own daemon (`DaemonVPNHelperFacts`); `nil` when it was not
    /// looked at. With such a daemon behind port 53 and the route in a tunnel, the DNS on this Mac
    /// counts as the VPN's without the fake-IP probe (`DaemonVPNPolicy.dnsGoesThroughDaemon`).
    public var daemonVPN: DaemonVPNHelperFacts?
    /// The text of /etc/localtime; `nil` when it could not be read.
    public var linkText: String?
    /// Location Services as the helper read locationd's preferences; `nil` when it could not.
    public var locationServicesFile: Bool?
    /// The agent's program is the one the installer pinned.
    public var agentRegistered: Bool
    public var power: HelperPower
    /// The helper is changing the zone right now.
    public var transition: Bool
    public var session: HelperSessionState
    /// When the helper last saw the Mac wake or the network change (wall clock).
    public var lastChange: Timestamp?
    /// The zone the helper last wrote, or found in place, since it started.
    public var writtenZone: ZoneID?
    /// This helper started under a fresh update marker and the swap is not confirmed yet
    /// (`HelperUpdate.onProbation`): what is frozen stays frozen and no zone is written.
    public var updateProbation = false
    public var now: Timestamp
    /// The monotonic clock, which runs through sleep: the age of the agent's report.
    public var mono: Double
    public var limits: LockLimits

    public init(record: HelperRecord, previous: LockState, report: AgentReport?, reportAt: Double?, nodeGuard: NodeEpochGuard,
                lastSubmission: ExitProposalSubmission?, lastVerdict: HelperVerdict?, environment: HelperEnvironment?,
                resolverOwnerIsClient: Bool?, linkText: String?, locationServicesFile: Bool?, agentRegistered: Bool,
                power: HelperPower, transition: Bool, session: HelperSessionState, lastChange: Timestamp?, writtenZone: ZoneID?,
                now: Timestamp, mono: Double, limits: LockLimits = LockLimits(), dnsServers: [String]? = nil,
                daemonVPN: DaemonVPNHelperFacts? = nil) {
        self.record = record
        self.previous = previous
        self.report = report
        self.reportAt = reportAt
        self.nodeGuard = nodeGuard
        self.lastSubmission = lastSubmission
        self.lastVerdict = lastVerdict
        self.environment = environment
        self.resolverOwnerIsClient = resolverOwnerIsClient
        self.dnsServers = dnsServers
        self.daemonVPN = daemonVPN
        self.linkText = linkText
        self.locationServicesFile = locationServicesFile
        self.agentRegistered = agentRegistered
        self.power = power
        self.transition = transition
        self.session = session
        self.lastChange = lastChange
        self.writtenZone = writtenZone
        self.now = now
        self.mono = mono
        self.limits = limits
    }
}

/// What one decision gives.
public struct HelperLoopOutcome: Sendable, CustomStringConvertible, CustomReflectable {
    /// The exit the lock went by, and the rule that gave it.
    public var exit: ExitState
    public var basis: LockExit.Basis
    /// The confirmed pair the record keeps from now on (`record.confirmedPair`).
    public var pair: ConfirmedPair?
    public var inputs: LockInputs
    public var lock: LockState
    /// The power state from now on: a wake is over once an exit was confirmed after it.
    public var power: HelperPower
    public var guardDecision: ZoneGuardDecision
    public var zoneAction: ZoneAction?

    public var description: String {
        "decision: " + (lock.frozen ? "frozen (\(lock.reasons.map(\.rawValue).joined(separator: ", ")))" : "not frozen")
            + ", exit \(exit) (\(basis.rawValue)), guard \(guardDecision.rawValue)" + (zoneAction.map { ", \($0)" } ?? "")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum HelperLoop {
    /// How old the environment reading may be before it counts as not known: the helper reads it
    /// again at every change of the network and every ten seconds, so an older one means the
    /// reading itself is stuck.
    public static let environmentMaxAge: Double = 60

    public static func decide(_ input: HelperLoopInput) -> HelperLoopOutcome {
        let record = input.record
        let report = input.report.map { report -> AgentReport in
            var guarded = report
            guarded.exit = input.nodeGuard.exit(of: report)
            return guarded
        }
        let composed = LockExit.evaluate(agent: report, lastSubmission: input.lastSubmission, lastVerdict: input.lastVerdict,
                                         record: record, confirmedPair: record.confirmedPair, lastChange: input.lastChange,
                                         now: input.now)

        // A wake is over once the exit is confirmed by a report that came after it.
        var power = input.power
        if case .woke(let at) = power, case .confirmed = composed.exit, let came = input.reportAt, came >= at {
            power = .awake
        }
        let lockPower: LockInputs.Power
        switch power {
        case .awake: lockPower = .awake
        case .goingToSleep: lockPower = .goingToSleep
        case .woke: lockPower = .justWoke
        }

        let environment = input.environment ?? .unknown
        let sessionEnding = input.session.isEnding(at: input.mono)
        let age = input.reportAt.map { input.mono - $0 }
        // A VPN with its own daemon forwards DNS itself and answers with real addresses: root's own
        // sight of it settles the question there, and only there (`DaemonVPNPolicy`).
        let daemonDNS = DaemonVPNPolicy.dnsGoesThroughDaemon(input.daemonVPN, conditions: environment.conditions,
                                                             client: input.report?.client)
        let inputs = LockInputs(conditions: environment.conditions, dnsPaths: environment.dnsPaths,
                                localResolverIsClient: daemonDNS ? true
                                    : resolverIsClient(owner: input.resolverOwnerIsClient,
                                                       fakeIP: probedFakeIP(report: input.report, dnsServers: input.dnsServers)),
                                client: input.report?.client.map(ClientObservation.init(summary:)), exit: composed.exit,
                                systemZone: ZoneLinkText.zone(of: input.linkText), acceptedZone: record.acceptedZone,
                                automaticZone: environment.automaticZone,
                                locationServices: input.report?.locationServicesEnabled ?? input.locationServicesFile,
                                agentHeartbeatAge: age, agentRegistered: input.agentRegistered, power: lockPower,
                                transition: input.transition, enabled: record.enabled && !sessionEnding, now: input.now)
        let decided = LockPolicy.decide(inputs, previous: input.previous, limits: input.limits)
        let lock = input.updateProbation ? HelperUpdate.probationLock(decided: decided, previous: input.previous, enabled: inputs.enabled) : decided
        let zone = zoneAction(record: record, linkText: input.linkText, writtenZone: input.writtenZone, transition: input.transition,
                              sessionEnding: sessionEnding, now: input.now)
        return HelperLoopOutcome(exit: composed.exit, basis: composed.basis, pair: composed.pair, inputs: inputs, lock: lock,
                                 power: power, guardDecision: zone.guardDecision,
                                 zoneAction: input.updateProbation ? nil : zone.action)
    }

    /// The DNS server on this Mac answers for the VPN client. What settles it is the agent's probe:
    /// a random name that exists nowhere came back with an address of the fake-IP range, which
    /// only a VPN client's fake-IP DNS gives (directly, or through a forwarder that asks it). Names
    /// then are not resolved on this Mac for what goes through the tunnel, whichever program holds
    /// port 53 (field review VC-1, VC-2, LOCK-1: the owner check alone kept the root cores of real
    /// clients, ClashX Meta's among them, and every forwarder in front of a client, frozen for
    /// good). A real answer is a no: that resolver looks names up itself, and where it sends them
    /// cannot be told. Without a probe yet: a no only when the program behind port 53 is known
    /// not to be the client's code; otherwise not known. `fakeIP` is the agent's word as far as it
    /// is one on the DNS in effect now (`probedFakeIP`).
    public static func resolverIsClient(owner: Bool?, fakeIP: Bool?) -> Bool? {
        if let fakeIP = fakeIP { return fakeIP }
        return owner == false ? false : nil
    }

    /// The agent's fake-IP word, as far as it is a word on the DNS the helper reads now (review
    /// LOCK-1). The agent's last report can be older than a change of the network the helper has
    /// already read: the system DNS was the tunnel's, answered with fake addresses, and is a
    /// forwarder on this Mac now. The agent forgets its probe when it hears of the change, but the
    /// helper may decide before that report comes, and `resolverIsClient` lets a fake-IP word
    /// outweigh root's own "not the client's code". So the word counts only when the report says
    /// which DNS servers it was probed under (`AgentReport.dnsServersDigest`) and they are the ones
    /// the helper read (`DNSProbe.digest`). Otherwise there is no word: not known, and frozen until
    /// the agent has probed the DNS in effect, which it does at once after a change and every
    /// minute. A report without the digest (an agent from before 0.3.1) has no word either.
    public static func probedFakeIP(report: AgentReport?, dnsServers: [String]?) -> Bool? {
        guard let report = report, let word = report.dnsFakeIP, let probedUnder = report.dnsServersDigest,
              let servers = dnsServers, probedUnder == DNSProbe.digest(servers: servers) else { return nil }
        return word
    }

    /// What to do about the zone link now (see the top of this file).
    public static func zoneAction(record: HelperRecord, linkText: String?, writtenZone: ZoneID?, transition: Bool,
                                  sessionEnding: Bool, now: Timestamp) -> (guardDecision: ZoneGuardDecision, action: ZoneAction?) {
        guard record.enabled, !transition, !sessionEnding, let accepted = record.acceptedZone else { return (.ok, nil) }
        guard ZoneCatalog.isPassable(accepted) else { return (.alarm, nil) }
        if ZoneLinkText.holds(linkText, zone: accepted) { return (.ok, nil) }
        // Not written since the helper started, or another zone was: the helper's own change.
        let written = writtenZone.map { ZoneCatalog.isPassable($0) && ZoneCatalog.equivalent($0, accepted) } ?? false
        guard written else { return (.ok, .write(accepted)) }
        switch ZoneGuard.decide(linkZone: ZoneLinkText.zone(of: linkText), acceptedZone: accepted, inTransition: false,
                                history: record.zoneGuardRewrites, now: now) {
        case .ok: return (.ok, nil)
        case .rewrite: return (.rewrite, .guardRewrite(accepted))
        case .alarm: return (.alarm, nil)
        }
    }
}

/// Which process one signal of the freeze executor may reach, judged on what the kernel says about
/// the pid at the moment the signal is sent (`proc_pidinfo` PROC_PIDTBSDINFO), not on the table the
/// plan was made from:
/// - never launchd or anything at or below it: kill() reads 0 and negative pids as process groups,
///   and -1 as every process there is;
/// - only the process that was recorded: a pid taken over by another process (another start time,
///   or none that is a number) is left alone;
/// - only a process of the user the helper serves, and never root's. A process the plan chose as the
///   owner's can be another user's by the time the signal goes out (it ran a set-user-ID program in
///   between): it is not stopped. Nor is it continued: a process cannot change its user while it is
///   stopped, so one that runs as someone else now is not one the helper holds stopped.
public enum FreezeSignal {
    /// `start` and `uid` are what the kernel says now (`nil` when the pid is gone or unreadable);
    /// `recordedStart` is the start time the helper recorded; `owner` is the uid the records are for.
    public static func mayReach(pid: Int32, recordedStart: Timestamp, start: Timestamp?, uid: UInt32?, owner: UInt32) -> Bool {
        guard pid > 1, owner != 0, recordedStart.isFinite, let start = start, let uid = uid else { return false }
        return start == recordedStart && uid == owner
    }
}

/// What of the network can move the exit, as the helper compares it between two notices of the
/// system configuration (spec v2 §2.4): the primary interface and the default route of either
/// family, the DNS servers, the proxy settings. A notice that changes none of these (a lease
/// renewed, an address added to another service) is no change of the network: it would freeze the
/// apps for a check that cannot find anything new. It holds addresses: never printed.
public struct NetworkSignature: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var primaryInterface4: String?
    public var router4: String?
    public var primaryInterface6: String?
    public var router6: String?
    public var dnsServers: [String]
    /// The proxy settings that decide where traffic goes, as "key=value", in a fixed order.
    public var proxies: [String]

    /// The proxy settings' keys that count (the system configuration's own names).
    static let proxyKeys = ["HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy", "HTTPSPort", "SOCKSEnable", "SOCKSProxy",
                            "SOCKSPort", "ProxyAutoConfigEnable", "ProxyAutoConfigURLString", "ProxyAutoDiscoveryEnable"]

    /// From the values of State:/Network/Global/IPv4, /IPv6, /DNS and /Proxies (`nil` when a key is
    /// not in the store).
    public init(ipv4: [String: Any]?, ipv6: [String: Any]?, dns: [String: Any]?, proxies: [String: Any]?) {
        primaryInterface4 = ipv4?["PrimaryInterface"] as? String
        router4 = ipv4?["Router"] as? String
        primaryInterface6 = ipv6?["PrimaryInterface"] as? String
        router6 = ipv6?["Router"] as? String
        dnsServers = (dns?["ServerAddresses"] as? [String]) ?? []
        self.proxies = NetworkSignature.proxyKeys.compactMap { key in
            guard let value = proxies?[key] else { return nil }
            return "\(key)=\(value)"
        }
    }

    public var description: String { "network (\(dnsServers.count) DNS servers, \(proxies.count) proxy settings)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
