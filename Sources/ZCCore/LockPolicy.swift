import Foundation

// The helper's freeze decision (0.3.0): given what is known at this moment, are the protected
// apps stopped, and why.
//
// The root helper stops the protected apps (SIGSTOP, never a kill) while any reason holds and
// lets them go on (SIGCONT) once none has held for a short while. This file is the decision only:
// a pure function of a snapshot of facts and of the previous decision. The helper gathers the
// facts, keeps the state on disk, sends the signals, and decides again whenever a fact changes and
// when `nextCheck` says so.
//
// The rules, and why:
// - Any reason freezes at once, and the reasons are worked out anew at every decision. Stopping
//   the apps is the only thing that keeps a running app from showing what it should not.
// - A fact that could not be read is a reason of its own (`automaticZoneUnreadable`,
//   `agentSilent`…): what nobody knows is taken for the bad case.
// - A thaw waits until the facts have shown no reason for `thawAfter` without a break. A client
//   that reconnects, or a route that comes and goes, would otherwise let the apps run for a
//   moment between two freezes: the very moment they would leak.
// - The client's control interface only adds reasons. Its answer is what the client says about
//   itself; the route, DNS and the exit are judged on their own (DESIGN §8). An interface that
//   cannot be read adds nothing, and the window says that it could not be read.
// - Switched off (only an administrator can), nothing is frozen and no reason is listed.
// - A helper that has just started decides from a frozen state: nothing has been checked since.

/// What a reason is about, for grouping reasons in the window. In the order they are shown.
public enum LockReasonKind: String, CaseIterable, Codable, Sendable {
    /// Where traffic and DNS queries leave this Mac: the environment check's leak conditions.
    case network
    /// What the VPN client says about itself.
    case client
    /// What the exit checks found.
    case exit
    /// The system zone against the zone the helper accepted for the exit.
    case zone
    /// System settings that would put the real zone back or tell apps where the Mac is.
    case systemSetting
    /// ZoneCloak's agent, which measures the exit.
    case agent
    /// Sleep and wake.
    case power
}

/// Why the protected apps are frozen: a closed set, which the helper's log and the window show and
/// nothing else. The cases are in the order reasons are listed in, kind by kind.
public enum LockReason: String, CaseIterable, Codable, Sendable {
    // The leak conditions of the environment check (`LeakCondition`), under the same names.
    case offline
    case noTunnel
    case proxyOnly
    case proxyNotListening
    case automaticProxy
    case routeUnknown
    case ipv6OutsideTunnel
    case ipv6Unknown
    case dnsOutsideTunnel
    case dnsUnknown

    /// The client says it is in rule or direct mode, in a mode this version does not know, or in
    /// global mode with GLOBAL ending at DIRECT: some connections, or all, may leave without going
    /// through a node.
    case clientNotGlobal
    /// The client says its TUN is off: only what follows the system proxy reaches it.
    case clientTunOff

    /// No exit check has succeeded since the helper started, the Mac woke or the network changed.
    case exitUnconfirmed
    /// The exit is the home network: traffic leaves as it would without a VPN.
    case exitDirect
    /// The exit alternates between regions: no zone stays right for long.
    case exitUnstable
    /// The region changed too often: following stopped until a check is asked for by hand.
    case exitStoppedFollowing

    /// The system zone is not the zone the helper accepted for the exit, or either is not known.
    case zoneMismatch
    /// The helper is changing the system zone right now; apps must not watch it happen.
    case zoneChanging

    /// "Set time zone automatically" is on: the system would put the real zone back. Only while
    /// Location Services are on or not known: without them the switch has no location to act on.
    case automaticZoneOn
    /// The switch could not be read, while Location Services are on or not known.
    case automaticZoneUnreadable
    /// Location Services are on: apps can ask where the Mac is.
    case locationServicesOn
    case locationServicesUnreadable

    /// ZoneCloak's agent has not been heard from within the limit: nobody watches the exit.
    case agentSilent
    /// The ZoneCloak program talking to the helper is not one the install script recorded (an
    /// update that did not go through it): what it measures is not to be relied on.
    case agentNotRegistered

    /// The Mac is about to sleep: the apps are stopped before it does, not after it wakes
    /// somewhere else.
    case sleeping
    /// The Mac woke and no exit has been confirmed since.
    case wakeUnverified
}

extension LockReason {
    /// The reason a leak condition gives: the one of the same name. Spelled out so that a new
    /// condition cannot be added without a reason.
    public init(_ condition: LeakCondition) {
        switch condition {
        case .offline: self = .offline
        case .noTunnel: self = .noTunnel
        case .proxyOnly: self = .proxyOnly
        case .proxyNotListening: self = .proxyNotListening
        case .automaticProxy: self = .automaticProxy
        case .routeUnknown: self = .routeUnknown
        case .ipv6OutsideTunnel: self = .ipv6OutsideTunnel
        case .ipv6Unknown: self = .ipv6Unknown
        case .dnsOutsideTunnel: self = .dnsOutsideTunnel
        case .dnsUnknown: self = .dnsUnknown
        }
    }

    /// The leak condition this reason stands for; `nil` for every reason that is not one.
    public var condition: LeakCondition? { LeakCondition(rawValue: rawValue) }

    public var kind: LockReasonKind {
        switch self {
        case .offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown,
             .ipv6OutsideTunnel, .ipv6Unknown, .dnsOutsideTunnel, .dnsUnknown:
            return .network
        case .clientNotGlobal, .clientTunOff:
            return .client
        case .exitUnconfirmed, .exitDirect, .exitUnstable, .exitStoppedFollowing:
            return .exit
        case .zoneMismatch, .zoneChanging:
            return .zone
        case .automaticZoneOn, .automaticZoneUnreadable, .locationServicesOn, .locationServicesUnreadable:
            return .systemSetting
        case .agentSilent, .agentNotRegistered:
            return .agent
        case .sleeping, .wakeUnverified:
            return .power
        }
    }

    /// Reasons without repeats, in the order of the cases: the same reasons always read the same.
    public static func ordered<S: Sequence>(_ reasons: S) -> [LockReason] where S.Element == LockReason {
        let wanted = Set(reasons)
        return allCases.filter(wanted.contains)
    }
}

/// What the helper knows at the moment it decides. An optional fact is `nil` when it is not known.
public struct LockInputs: Equatable, Sendable {
    public enum Power: String, CaseIterable, Sendable {
        case awake
        /// The system has announced sleep.
        case goingToSleep
        /// The Mac woke and no exit has been confirmed since: the caller passes this until one is.
        case justWoke
    }

    /// `EnvironmentCheck.conditions` of the facts of this moment.
    public var conditions: Set<LeakCondition>
    /// The paths to the DNS servers (`EnvironmentFacts.dns`) the conditions were judged from.
    public var dnsPaths: [EnvironmentFacts.Path]
    /// When a program on this Mac answers DNS: whether the helper verified that the program
    /// listening there is the VPN client. `nil` when nobody looked.
    public var localResolverIsClient: Bool?
    /// What the client's control interface says; `nil` when no client was looked for.
    public var client: ClientObservation?
    public var exit: ExitState
    /// The zone /etc/localtime names. It may be the real zone, so it is never printed.
    public var systemZone: ZoneID?
    /// The zone the helper accepted for the exit.
    public var acceptedZone: ZoneID?
    /// "Set time zone automatically". `nil` when it could not be read, and when only the older
    /// record was found (`EnvironmentFacts.automaticZoneConfirmed` false): on the runners that
    /// record said "on" while the switch was off.
    public var automaticZone: Bool?
    public var locationServices: Bool?
    /// Seconds since the agent was last heard from; `nil` when it never was.
    public var agentHeartbeatAge: Double?
    /// The agent's program is one the install script recorded.
    public var agentRegistered: Bool
    public var power: Power
    /// The helper is changing the system zone right now (freeze, change, verify, thaw).
    public var transition: Bool
    /// Protection is on. Only an administrator can switch it off.
    public var enabled: Bool
    public var now: Timestamp

    /// Every fact is asked for: a default would be a fact nobody looked at, taken for a good one.
    public init(conditions: Set<LeakCondition>, dnsPaths: [EnvironmentFacts.Path], localResolverIsClient: Bool?,
                client: ClientObservation?, exit: ExitState, systemZone: ZoneID?, acceptedZone: ZoneID?,
                automaticZone: Bool?, locationServices: Bool?, agentHeartbeatAge: Double?, agentRegistered: Bool,
                power: Power, transition: Bool, enabled: Bool, now: Timestamp) {
        self.conditions = conditions
        self.dnsPaths = dnsPaths
        self.localResolverIsClient = localResolverIsClient
        self.client = client
        self.exit = exit
        self.systemZone = systemZone
        self.acceptedZone = acceptedZone
        self.automaticZone = automaticZone
        self.locationServices = locationServices
        self.agentHeartbeatAge = agentHeartbeatAge
        self.agentRegistered = agentRegistered
        self.power = power
        self.transition = transition
        self.enabled = enabled
        self.now = now
    }
}

// The inputs hold the system zone, which may be the real one, the accepted zone, and the client's
// node names, which are the user's own and often name a place. What the standard library prints
// for them (in a log line, an assertion message, a dump) is the facts without any of these.
extension LockInputs: CustomStringConvertible, CustomReflectable {
    public var description: String {
        func known(_ value: Bool?, _ yes: String, _ no: String) -> String {
            value.map { $0 ? yes : no } ?? "unknown"
        }
        let conditionNames = LeakCondition.allCases.filter(conditions.contains).map(\.rawValue)
        let zones = comparedZones(systemZone, acceptedZone).map { $0 ? "same" : "different" } ?? "unknown"
        let heard = agentHeartbeatAge.map { "heard \($0) s ago" } ?? "never heard"
        return "lock inputs at \(now): protection \(enabled ? "on" : "off")"
            + "; conditions [\(conditionNames.joined(separator: ", "))]"
            + "; dns [\(dnsPaths.map(\.rawValue).joined(separator: ", "))]"
            + "; local resolver is the client: \(known(localResolverIsClient, "yes", "no"))"
            + "; client \(clientWord(client))"
            + "; exit \(exitWord(exit))"
            + "; zones \(zones)"
            + "; changing the zone: \(transition ? "yes" : "no")"
            + "; automatic zone \(known(automaticZone, "on", "off"))"
            + "; location services \(known(locationServices, "on", "off"))"
            + "; agent \(heard), \(agentRegistered ? "registered" : "not registered")"
            + "; power \(power.rawValue)"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The decision, as the helper keeps it on disk.
public struct LockState: Equatable, Codable, Sendable {
    /// The protected apps are stopped.
    public var frozen: Bool
    /// What holds, in the order of `LockReason`'s cases. Empty while frozen: the facts are clear
    /// and the thaw delay runs (`clearSince`), or, right after a start, nothing is decided yet.
    public var reasons: [LockReason]
    /// When `frozen` took its present value.
    public var since: Timestamp
    /// While frozen and no reason holds: since when none has, without a break. `nil` otherwise.
    public var clearSince: Timestamp?

    public init(frozen: Bool, reasons: [LockReason] = [], since: Timestamp, clearSince: Timestamp? = nil) {
        self.frozen = frozen
        self.reasons = LockReason.ordered(reasons)
        self.since = since
        self.clearSince = clearSince
    }

    /// What the helper decides from after it starts, whatever an earlier run left on disk: frozen,
    /// for nothing has been checked since the start. The first decision is therefore frozen
    /// whatever the facts: apps that a run which died had let go on are stopped again, and none
    /// goes on before the facts have been clear for the delay.
    public static func fresh(at now: Timestamp) -> LockState {
        LockState(frozen: true, since: now)
    }

    /// Nothing is decided yet: the state `fresh` gives, frozen with no reason and no clear period.
    /// Once the helper has looked, a frozen lock either names a reason or runs the clear period,
    /// so an empty list of reasons here says nothing about the facts.
    public var undecided: Bool { frozen && reasons.isEmpty && clearSince == nil }

    private enum CodingKeys: String, CodingKey {
        case frozen, reasons, since, clearSince
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frozen = try container.decode(Bool.self, forKey: .frozen)
        // A newer helper may have written a reason this one does not know. It is left out rather
        // than making the whole state unreadable: every decision works the reasons out anew.
        let names = try container.decodeIfPresent([String].self, forKey: .reasons) ?? []
        reasons = LockReason.ordered(names.compactMap(LockReason.init(rawValue:)))
        since = try container.decode(Timestamp.self, forKey: .since)
        // A clear period only runs while no reason holds. One written next to a reason (known or
        // not: leaving the name out must not leave the period in) has nothing to go on from.
        clearSince = names.isEmpty ? try container.decodeIfPresent(Timestamp.self, forKey: .clearSince) : nil
    }
}

/// The time limits of the lock, in seconds. They come from the helper's settings, where tests
/// shorten them: a value nobody can have meant is brought into range, one that is no number at
/// all is replaced by the default. Values made in code are held to the same bounds.
public struct LockLimits: Equatable, Codable, Sendable {
    public static let defaultHeartbeat: Double = 20
    public static let defaultThawAfter: Double = 3
    /// Shorter than 5 s, an agent that is fine would count as silent between two of its
    /// heartbeats; longer than two minutes, an agent that is gone would go unnoticed while the
    /// exit moves on without anybody measuring it.
    public static let heartbeatRange: ClosedRange<Double> = 5...120
    /// At least a second, or a route that flickers would stop and start the apps again and again;
    /// at most a minute of apps kept frozen after everything is fine again.
    public static let thawAfterRange: ClosedRange<Double> = 1...60

    /// The agent counts as silent once it was last heard from longer ago than this.
    public let heartbeat: Double
    /// How long no reason must have held, without a break, before the apps go on.
    public let thawAfter: Double

    public init(heartbeat: Double = LockLimits.defaultHeartbeat, thawAfter: Double = LockLimits.defaultThawAfter) {
        self.heartbeat = LockLimits.bounded(heartbeat, LockLimits.defaultHeartbeat, LockLimits.heartbeatRange)
        self.thawAfter = LockLimits.bounded(thawAfter, LockLimits.defaultThawAfter, LockLimits.thawAfterRange)
    }

    private enum CodingKeys: String, CodingKey {
        case heartbeat, thawAfter
    }

    /// Settings written before a limit existed lack it and get the default; so does a value of
    /// another type (text, a switch), which is no number at all, rather than making the whole
    /// settings file unreadable.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(heartbeat: (try? container.decodeIfPresent(Double.self, forKey: .heartbeat)) ?? LockLimits.defaultHeartbeat,
                  thawAfter: (try? container.decodeIfPresent(Double.self, forKey: .thawAfter)) ?? LockLimits.defaultThawAfter)
    }

    private static func bounded(_ value: Double, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

public enum LockPolicy {
    /// The reasons that hold for these facts, in the order of the cases. Whether protection is on
    /// does not change what holds; `decide` is what leaves the apps alone when it is off.
    public static func reasons(_ inputs: LockInputs, limits: LockLimits) -> [LockReason] {
        var found = Set(inputs.conditions.map(LockReason.init))
        if resolverIsTheClient(inputs) { found.remove(.dnsUnknown) }
        found.formUnion(clientReasons(inputs.client))
        if let reason = exitReason(inputs.exit) { found.insert(reason) }

        // While the helper changes the zone, the system zone differs from the accepted one because
        // it is being changed, and that is said as such; whether the change took is seen once the
        // transition is over.
        if inputs.transition {
            found.insert(.zoneChanging)
        } else if comparedZones(inputs.systemZone, inputs.acceptedZone) != true {
            found.insert(.zoneMismatch)
        }

        // The automatic time zone needs Location Services to find a zone (spec v2 §1). While they
        // are read as off it has nothing to act on, on or unreadable alike; and its store (timed's,
        // readable by root only, not always even then) is the one fact that could otherwise keep
        // the apps frozen forever on a Mac where Location Services are off. While Location
        // Services are on or not known, the switch on, or not known, freezes (the plan, U8.4: "on
        // or unreadable: do not change the zone, freeze"). Should Location Services come back on,
        // the decision that reads them counts the switch again.
        if inputs.locationServices != false {
            switch inputs.automaticZone {
            case true?: found.insert(.automaticZoneOn)
            case nil: found.insert(.automaticZoneUnreadable)
            case false?: break
            }
        }
        switch inputs.locationServices {
        case true?: found.insert(.locationServicesOn)
        case nil: found.insert(.locationServicesUnreadable)
        case false?: break
        }

        if !heardInTime(inputs.agentHeartbeatAge, limit: limits.heartbeat) { found.insert(.agentSilent) }
        if !inputs.agentRegistered { found.insert(.agentNotRegistered) }

        switch inputs.power {
        case .awake: break
        case .goingToSleep: found.insert(.sleeping)
        case .justWoke: found.insert(.wakeUnverified)
        }
        return LockReason.ordered(found)
    }

    /// The decision for this moment, from the one before. A helper that has just started passes
    /// `LockState.fresh(at:)` as `previous`.
    public static func decide(_ inputs: LockInputs, previous: LockState, limits: LockLimits) -> LockState {
        let now = inputs.now
        guard inputs.enabled else {
            return LockState(frozen: false, since: previous.frozen ? now : previous.since)
        }
        let holding = reasons(inputs, limits: limits)
        if !holding.isEmpty {
            return LockState(frozen: true, reasons: holding, since: previous.frozen ? previous.since : now)
        }
        guard previous.frozen else {
            return LockState(frozen: false, since: previous.since)
        }
        // Frozen and nothing holds: the clear period. A time that is no number measures no delay
        // (infinity is past any end of it): the apps stay frozen, and the period begins at the
        // next decision that has a time.
        guard now.isFinite else { return LockState(frozen: true, since: previous.since) }
        // The period only goes on from a decision that saw no reason either: a previous state that
        // lists a reason next to a clear period (written by hand, by another version, or damaged)
        // has none to go on from. One that seems to have begun later than now (the clock was set
        // back) begins now instead, so that the apps wait the delay and no longer. The end is
        // compared as the sum `nextCheck` gives, so that a decision at that very moment thaws
        // whatever the rounding.
        var start = now
        if previous.reasons.isEmpty, let began = previous.clearSince, began <= now { start = began }
        if now >= start + limits.thawAfter {
            return LockState(frozen: false, since: now)
        }
        return LockState(frozen: true, since: previous.since, clearSince: start)
    }

    /// When the caller has to decide again although no fact has changed: the end of the thaw
    /// delay. `nil` when only a change of the facts can change the decision.
    ///
    /// The age of the agent's heartbeat grows without any event, and is not part of the state:
    /// the caller decides again when that age would pass `limits.heartbeat`, as it knows when it
    /// last heard from the agent.
    public static func nextCheck(_ state: LockState, limits: LockLimits) -> Timestamp? {
        guard state.frozen, state.reasons.isEmpty, let start = state.clearSince else { return nil }
        return start + limits.thawAfter
    }

    /// A program on this Mac answers DNS and the helper verified that it is the VPN client: the
    /// unknown that the resolver on this Mac gave is then no unknown. Only when every server is
    /// on this Mac or reached through the tunnel: any other path gives the unknown (or a leak)
    /// for a reason of its own.
    private static func resolverIsTheClient(_ inputs: LockInputs) -> Bool {
        inputs.localResolverIsClient == true && inputs.dnsPaths.contains(.local)
            && inputs.dnsPaths.allSatisfy { $0 == .local || $0 == .tunnel }
    }

    /// Locked, without an interface, several interfaces that disagree, or not looked for: nothing
    /// the client says can be read, so it adds nothing. A client that did answer, in a mode this
    /// version does not know ("script" in Clash Premium, a label of the user's own in sing-box),
    /// did not say global mode: such a mode may send connections out directly, as rules do.
    private static func clientReasons(_ observation: ClientObservation?) -> [LockReason] {
        guard let observation = observation, case .read(let state, _, _, _) = observation.status else { return [] }
        var found: [LockReason] = []
        switch state.mode {
        case .rule, .direct, .unknown: found.append(.clientNotGlobal)
        case .global: if state.globalEndsDirect { found.append(.clientNotGlobal) }
        }
        if state.tunEnabled == false { found.append(.clientTunOff) }
        return found
    }

    /// Which zone a confirmed exit is in is not looked at here: the zone apps see is judged by the
    /// system zone against the zone the helper accepted.
    private static func exitReason(_ exit: ExitState) -> LockReason? {
        switch exit {
        case .confirmed: return nil
        case .unconfirmed: return .exitUnconfirmed
        case .direct: return .exitDirect
        case .unstable: return .exitUnstable
        case .stoppedFollowing: return .exitStoppedFollowing
        }
    }

    /// Heard from no longer ago than the limit. A heartbeat a moment ahead of the clock was taken
    /// just after the clock was read; one further ahead than the limit means the clock was set
    /// back, and says nothing about the agent now. An age that is no number (or infinite) fails
    /// the comparison: not known.
    private static func heardInTime(_ age: Double?, limit: Double) -> Bool {
        guard let age = age else { return false }
        return abs(age) <= limit
    }
}

/// Whether two zones are the same zone, under whichever of its names (systemsetup takes only the
/// old ones, Asia/Calcutta for Asia/Kolkata); `nil` when either is not known. A name that cannot
/// be a zone's (empty, a city without a region) is not known either.
private func comparedZones(_ a: ZoneID?, _ b: ZoneID?) -> Bool? {
    guard let a = a, let b = b, ZoneCatalog.isPassable(a), ZoneCatalog.isPassable(b) else { return nil }
    return ZoneCatalog.equivalent(a, b)
}

private func clientWord(_ observation: ClientObservation?) -> String {
    guard let observation = observation else { return "not looked for" }
    switch observation.status {
    case .noInterface: return "without an interface"
    case .locked: return "locked"
    case .conflicting: return "conflicting"
    case .read(let state, _, _, _):
        let tun = state.tunEnabled.map { $0 ? "tun on" : "tun off" } ?? "tun unknown"
        return "says \(state.mode.rawValue), \(tun)" + (state.globalEndsDirect ? ", global ends at direct" : "")
    }
}

private func exitWord(_ exit: ExitState) -> String {
    switch exit {
    case .unconfirmed: return "unconfirmed"
    case .confirmed: return "confirmed"
    case .direct: return "direct"
    case .unstable: return "unstable"
    case .stoppedFollowing: return "stoppedFollowing"
    }
}
