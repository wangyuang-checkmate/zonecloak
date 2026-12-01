import XCTest
@testable import ZCCore

/// The helper's freeze decision (0.3.0): which fact gives which reason, when a freeze begins and
/// when it ends, and that what can be printed about the inputs names no zone and no node.
final class LockPolicyTests: XCTestCase {
    private let limits = LockLimits()
    private let t0: Timestamp = 1_000_000

    /// A Mac on which nothing is wrong: everything goes into the tunnel, the client is in global
    /// mode with its TUN on, the exit is confirmed and the system is in the zone the helper
    /// accepted for it. The tests change one fact at a time.
    private func clear(at now: Timestamp? = nil) -> LockInputs {
        LockInputs(conditions: [], dnsPaths: [.tunnel], localResolverIsClient: nil,
                   client: read(.global), exit: .confirmed("Asia/Tokyo"),
                   systemZone: "Asia/Tokyo", acceptedZone: "Asia/Tokyo",
                   automaticZone: false, locationServices: false,
                   agentHeartbeatAge: 2, agentRegistered: true,
                   power: .awake, transition: false, enabled: true, now: now ?? t0)
    }

    private func with(_ change: (inout LockInputs) -> Void) -> LockInputs {
        var inputs = clear()
        change(&inputs)
        return inputs
    }

    private func read(_ mode: ClientMode, tun: Bool? = true, node: String? = "Tokyo 01", endsDirect: Bool = false) -> ClientObservation {
        ClientObservation(running: ["clash-verge-rev"],
                          status: .read(ClientState(mode: mode, tunEnabled: tun, globalNode: node, globalEndsDirect: endsDirect),
                                        core: .mihomo, clientID: "clash-verge-rev", source: .socket))
    }

    private func reasons(_ inputs: LockInputs, limits: LockLimits? = nil) -> [LockReason] {
        LockPolicy.reasons(inputs, limits: limits ?? self.limits)
    }

    private func decide(_ inputs: LockInputs, at now: Timestamp, after previous: LockState) -> LockState {
        var inputs = inputs
        inputs.now = now
        return LockPolicy.decide(inputs, previous: previous, limits: limits)
    }

    private var thawed: LockState { LockState(frozen: false, since: t0 - 100) }

    // MARK: The reasons and their kinds

    func testEveryLeakConditionIsAReasonOfTheSameName() {
        for condition in LeakCondition.allCases {
            let reason = LockReason(condition)
            XCTAssertEqual(reason.rawValue, condition.rawValue)
            XCTAssertEqual(reason.condition, condition)
            XCTAssertEqual(reason.kind, .network, "\(reason)")
        }
        // The network reasons are the leak conditions, no more and no fewer.
        XCTAssertEqual(Set(LockReason.allCases.filter { $0.kind == .network }), Set(LeakCondition.allCases.map(LockReason.init)))
        for reason in LockReason.allCases {
            XCTAssertEqual(reason.condition != nil, reason.kind == .network, "\(reason)")
        }
    }

    func testEveryReasonBelongsToOneKindForTheWindow() {
        let expected: [LockReason: LockReasonKind] = [
            .clientNotGlobal: .client, .clientTunOff: .client,
            .exitUnconfirmed: .exit, .exitDirect: .exit, .exitUnstable: .exit, .exitStoppedFollowing: .exit,
            .zoneMismatch: .zone, .zoneChanging: .zone,
            .automaticZoneOn: .systemSetting, .automaticZoneUnreadable: .systemSetting,
            .locationServicesOn: .systemSetting, .locationServicesUnreadable: .systemSetting,
            .agentSilent: .agent, .agentNotRegistered: .agent,
            .sleeping: .power, .wakeUnverified: .power,
        ]
        for reason in LockReason.allCases where reason.kind != .network {
            XCTAssertEqual(reason.kind, expected[reason], "\(reason)")
        }
        XCTAssertEqual(LockReason.allCases.count, LeakCondition.allCases.count + expected.count, "a reason nobody has placed")
        XCTAssertEqual(LockReasonKind.allCases, [.network, .client, .exit, .zone, .systemSetting, .agent, .power])
        for kind in LockReasonKind.allCases {
            XCTAssertTrue(LockReason.allCases.contains { $0.kind == kind }, "\(kind) has no reason")
        }
        // The reasons are listed kind by kind, in the order of the kinds.
        let ranks = LockReason.allCases.map { LockReasonKind.allCases.firstIndex(of: $0.kind)! }
        XCTAssertEqual(ranks, ranks.sorted())
    }

    func testReasonsAreKeptInOneOrderWithoutRepeats() {
        let state = LockState(frozen: true, reasons: [.wakeUnverified, .offline, .zoneMismatch, .offline], since: t0)
        XCTAssertEqual(state.reasons, [.offline, .zoneMismatch, .wakeUnverified])
        XCTAssertEqual(LockReason.ordered([.sleeping, .clientTunOff, .dnsUnknown, .sleeping]), [.dnsUnknown, .clientTunOff, .sleeping])

        // Whatever the facts, the decision lists its reasons in the order of the cases.
        let inputs = with {
            $0.power = .goingToSleep
            $0.agentRegistered = false
            $0.exit = .direct
            $0.conditions = [.ipv6Unknown, .noTunnel]
            $0.client = read(.rule, tun: false)
            $0.locationServices = nil
        }
        let expected: [LockReason] = [.noTunnel, .ipv6Unknown, .clientNotGlobal, .clientTunOff, .exitDirect,
                                      .locationServicesUnreadable, .agentNotRegistered, .sleeping]
        XCTAssertEqual(reasons(inputs), expected)
        XCTAssertEqual(LockPolicy.decide(inputs, previous: thawed, limits: limits).reasons, expected)
    }

    // MARK: Each fact and its reason

    func testAMacOnWhichNothingIsWrongHasNoReason() {
        XCTAssertEqual(reasons(clear()), [])
        let state = LockPolicy.decide(clear(), previous: thawed, limits: limits)
        XCTAssertEqual(state, thawed, "nothing changes for a thawed lock")
    }

    func testEveryLeakConditionFreezes() {
        for condition in LeakCondition.allCases {
            let inputs = with { $0.conditions = [condition] }
            XCTAssertEqual(reasons(inputs), [LockReason(condition)], "\(condition)")
            XCTAssertTrue(LockPolicy.decide(inputs, previous: thawed, limits: limits).frozen, "\(condition)")
        }
        let all = with { $0.conditions = Set(LeakCondition.allCases) }
        XCTAssertEqual(reasons(all), LeakCondition.allCases.map(LockReason.init))
    }

    func testAClientThatIsNotInGlobalModeFreezes() {
        XCTAssertEqual(reasons(with { $0.client = read(.rule) }), [.clientNotGlobal], "rules may send a connection out directly")
        XCTAssertEqual(reasons(with { $0.client = read(.direct) }), [.clientNotGlobal])
        XCTAssertEqual(reasons(with { $0.client = read(.global, node: nil, endsDirect: true) }), [.clientNotGlobal],
                       "global mode that ends at DIRECT sends nothing through a node")
        XCTAssertEqual(reasons(with { $0.client = read(.global, node: nil) }), [],
                       "a node that cannot be told is no reason: route, DNS and the exit are judged on their own")
    }

    func testAClientWhoseTunIsOffFreezes() {
        XCTAssertEqual(reasons(with { $0.client = read(.global, tun: false) }), [.clientTunOff])
        XCTAssertEqual(reasons(with { $0.client = read(.rule, tun: false) }), [.clientNotGlobal, .clientTunOff])
        XCTAssertEqual(reasons(with { $0.client = read(.global, tun: nil) }), [], "sing-box never says")
    }

    func testAClientThatCannotBeReadGivesNoReason() {
        let unreadable: [ClientObservation?] = [
            nil,
            ClientObservation(running: [], status: .noInterface),
            ClientObservation(running: ["stash"], status: .locked),
            ClientObservation(running: ["clash-verge-rev", "clashx-meta"], status: .conflicting),
        ]
        for client in unreadable {
            XCTAssertEqual(reasons(with { $0.client = client }), [], "\(String(describing: client?.status))")
        }
        // A client that answered in a mode this version does not know is not unreadable: it did
        // not say global mode (LockPolicyReviewTests).
        XCTAssertEqual(reasons(with { $0.client = read(.unknown) }), [.clientNotGlobal])
    }

    /// The client's interface is only what the client says about itself (DESIGN §8): it can add a
    /// reason, never take one away that the Mac's own facts give.
    func testWhatTheClientSaysNeverClearsWhatTheMacShows() {
        let inputs = with {
            $0.client = read(.global)
            $0.conditions = [.noTunnel, .dnsOutsideTunnel]
            $0.exit = .direct
        }
        XCTAssertEqual(reasons(inputs), [.noTunnel, .dnsOutsideTunnel, .exitDirect])
    }

    func testEveryExitButAConfirmedOneFreezes() {
        let expected: [(ExitState, [LockReason])] = [
            (.confirmed("Asia/Tokyo"), []),
            (.unconfirmed, [.exitUnconfirmed]),
            (.direct, [.exitDirect]),
            (.unstable, [.exitUnstable]),
            (.stoppedFollowing, [.exitStoppedFollowing]),
        ]
        for (exit, reasons) in expected {
            XCTAssertEqual(self.reasons(with { $0.exit = exit }), reasons, "\(reasons)")
        }
    }

    func testASystemZoneThatIsNotTheAcceptedOneFreezes() {
        XCTAssertEqual(reasons(with { $0.systemZone = "Europe/Berlin" }), [.zoneMismatch])
        XCTAssertEqual(reasons(with { $0.systemZone = nil }), [.zoneMismatch], "a link that could not be read")
        XCTAssertEqual(reasons(with { $0.acceptedZone = nil }), [.zoneMismatch], "nothing accepted yet")
        XCTAssertEqual(reasons(with { $0.systemZone = nil; $0.acceptedZone = nil }), [.zoneMismatch])
        XCTAssertEqual(reasons(with { $0.systemZone = ""; $0.acceptedZone = "" }), [.zoneMismatch], "an empty name is no zone")
        XCTAssertEqual(reasons(with { $0.systemZone = "Tokyo"; $0.acceptedZone = "Tokyo" }), [.zoneMismatch],
                       "nor is a name that is not a zone's")
        // One zone, two names: systemsetup only takes the old one.
        XCTAssertEqual(reasons(with { $0.systemZone = "Asia/Calcutta"; $0.acceptedZone = "Asia/Kolkata" }), [])
        XCTAssertEqual(reasons(with { $0.systemZone = "Europe/Kiev"; $0.acceptedZone = "Europe/Kyiv" }), [])
        XCTAssertEqual(reasons(with { $0.systemZone = "Europe/Stockholm"; $0.acceptedZone = "Europe/Berlin" }), [.zoneMismatch],
                       "the same clock is not the same zone: a page sees the name")
    }

    func testAZoneChangeInProgressFreezesAsSuch() {
        let changing = with { $0.transition = true; $0.systemZone = "Europe/Berlin" }
        XCTAssertEqual(reasons(changing), [.zoneChanging], "the zone differs because it is being changed")
        XCTAssertEqual(reasons(with { $0.transition = true }), [.zoneChanging], "changed but not yet verified")
        XCTAssertEqual(reasons(with { $0.transition = true; $0.systemZone = nil; $0.acceptedZone = nil }), [.zoneChanging])
    }

    func testLocationServicesAndTheAutomaticZoneMustBeReadAsOff() {
        XCTAssertEqual(reasons(with { $0.locationServices = true }), [.locationServicesOn])
        XCTAssertEqual(reasons(with { $0.locationServices = nil }), [.locationServicesUnreadable])
        XCTAssertEqual(reasons(with { $0.locationServices = true; $0.automaticZone = true }), [.automaticZoneOn, .locationServicesOn])
        XCTAssertEqual(reasons(with { $0.locationServices = true; $0.automaticZone = nil }), [.automaticZoneUnreadable, .locationServicesOn])
        XCTAssertEqual(reasons(with { $0.locationServices = nil; $0.automaticZone = true }), [.automaticZoneOn, .locationServicesUnreadable])
        XCTAssertEqual(reasons(with { $0.locationServices = nil; $0.automaticZone = nil }),
                       [.automaticZoneUnreadable, .locationServicesUnreadable])
        XCTAssertEqual(reasons(with { $0.locationServices = nil; $0.automaticZone = false }), [.locationServicesUnreadable])
    }

    /// Spec v2 §1: the automatic time zone needs Location Services to find a zone, so while they
    /// are read as off the switch gives no reason, whether it is on or cannot be read (on the
    /// user's Mac timed's store is not readable at all, and would otherwise freeze forever). While
    /// Location Services are on or not known, the switch freezes as before.
    func testTheAutomaticZoneIsMootWhileLocationServicesAreOff() {
        XCTAssertEqual(reasons(with { $0.locationServices = false; $0.automaticZone = true }), [])
        XCTAssertEqual(reasons(with { $0.locationServices = false; $0.automaticZone = nil }), [])
        XCTAssertEqual(reasons(with { $0.locationServices = nil; $0.automaticZone = true }), [.automaticZoneOn, .locationServicesUnreadable])
        XCTAssertEqual(reasons(with { $0.locationServices = true; $0.automaticZone = nil }), [.automaticZoneUnreadable, .locationServicesOn])
        XCTAssertFalse(decide(with { $0.locationServices = false; $0.automaticZone = nil }, at: t0, after: thawed).frozen)
        // Location Services come back on: the switch counts again at once.
        XCTAssertEqual(decide(with { $0.locationServices = true; $0.automaticZone = true }, at: t0, after: thawed),
                       LockState(frozen: true, reasons: [.automaticZoneOn, .locationServicesOn], since: t0))
    }

    func testAnAgentThatIsSilentOrUnknownFreezes() {
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = nil }), [.agentSilent], "never heard from")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 0 }), [])
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 20 }), [], "the limit itself is still in time")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 20.001 }), [.agentSilent])
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 30 }, limits: LockLimits(heartbeat: 60)), [], "the limit is the caller's")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = .nan }), [.agentSilent], "an age that is no number is not known")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = .infinity }), [.agentSilent])
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = -0.002 }), [], "a heartbeat taken a moment after the clock was read")
        // A clock that went back makes the last heartbeat look like one from the future: it says
        // nothing about the agent now.
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = -3600 }), [.agentSilent])
        XCTAssertEqual(reasons(with { $0.agentRegistered = false }), [.agentNotRegistered])
        XCTAssertEqual(reasons(with { $0.agentRegistered = false; $0.agentHeartbeatAge = nil }), [.agentSilent, .agentNotRegistered])
    }

    func testSleepFreezesAndAWakeStaysFrozenUntilTheExitIsConfirmedAgain() {
        XCTAssertEqual(reasons(with { $0.power = .goingToSleep }), [.sleeping])
        XCTAssertEqual(reasons(with { $0.power = .justWoke }), [.wakeUnverified],
                       "a confirmed exit from before the sleep does not count: the caller says when one after it came")
        XCTAssertEqual(reasons(with { $0.power = .awake }), [])
    }

    // MARK: A resolver on this Mac

    func testALocalResolverVerifiedAsTheClientClearsTheUnknownItCaused() {
        // The facts of a Mac whose DNS a program on it answers, as the environment check sees them.
        let facts = EnvironmentFacts(proxy: .none, ipv4: .tunnel, ipv6: .none, dns: [.local])
        let conditions = EnvironmentCheck.conditions(facts)
        XCTAssertEqual(conditions, [.dnsUnknown])
        func dns(_ paths: [EnvironmentFacts.Path], verified: Bool?, conditions: Set<LeakCondition> = [.dnsUnknown]) -> [LockReason] {
            reasons(with {
                $0.conditions = conditions
                $0.dnsPaths = paths
                $0.localResolverIsClient = verified
            })
        }
        XCTAssertEqual(dns(facts.dns, verified: true, conditions: conditions), [])
        XCTAssertEqual(dns([.local, .tunnel], verified: true), [])
        XCTAssertEqual(dns([.local], verified: false), [.dnsUnknown], "something else listens there")
        XCTAssertEqual(dns([.local], verified: nil), [.dnsUnknown], "nobody looked")
        // Only the unknown that the resolver on this Mac caused is cleared.
        XCTAssertEqual(dns([.local, .none], verified: true), [.dnsUnknown], "a server with no way to it")
        XCTAssertEqual(dns([.local, .unknown], verified: true), [.dnsUnknown], "an interface of unknown kind")
        XCTAssertEqual(dns([], verified: true), [.dnsUnknown], "no servers read")
        XCTAssertEqual(dns([.tunnel], verified: true), [.dnsUnknown], "nothing on this Mac to vouch for")
        XCTAssertEqual(dns([.local, .physical], verified: true, conditions: [.dnsOutsideTunnel]), [.dnsOutsideTunnel],
                       "a server outside the tunnel is never cleared")
    }

    // MARK: Freezing and thawing

    func testAReasonFreezesAtOnce() {
        let state = decide(with { $0.conditions = [.noTunnel] }, at: t0, after: thawed)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.noTunnel], since: t0))
    }

    func testWhileFrozenTheReasonsFollowTheFactsAndSinceStays() {
        var state = decide(with { $0.conditions = [.offline] }, at: t0, after: thawed)
        state = decide(with { $0.exit = .unconfirmed }, at: t0 + 5, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.exitUnconfirmed], since: t0))
        state = decide(clear(), at: t0 + 6, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [], since: t0, clearSince: t0 + 6))
    }

    func testAFreezeEndsOnlyAfterTheClearHasHeldForTheDelay() {
        var state = decide(with { $0.conditions = [.noTunnel] }, at: t0, after: thawed)
        state = decide(clear(), at: t0 + 1, after: state)
        XCTAssertTrue(state.frozen)
        XCTAssertEqual(state.clearSince, t0 + 1)
        state = decide(clear(), at: t0 + 2, after: state)
        XCTAssertTrue(state.frozen)
        XCTAssertEqual(state.clearSince, t0 + 1, "the clear period runs from its first decision")
        state = decide(clear(), at: t0 + 3.99, after: state)
        XCTAssertTrue(state.frozen)
        state = decide(clear(), at: t0 + 4, after: state)
        XCTAssertEqual(state, LockState(frozen: false, since: t0 + 4))
        state = decide(clear(), at: t0 + 60, after: state)
        XCTAssertEqual(state, LockState(frozen: false, since: t0 + 4))
    }

    func testANewReasonDuringTheClearPeriodStartsItAgain() {
        var state = decide(with { $0.conditions = [.noTunnel] }, at: t0, after: thawed)
        state = decide(clear(), at: t0 + 10, after: state)
        XCTAssertEqual(state.clearSince, t0 + 10)
        // The tunnel goes away for a moment while the client reconnects.
        state = decide(with { $0.conditions = [.noTunnel] }, at: t0 + 12, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.noTunnel], since: t0))
        state = decide(clear(), at: t0 + 12.5, after: state)
        XCTAssertEqual(state.clearSince, t0 + 12.5)
        state = decide(clear(), at: t0 + 15, after: state)
        XCTAssertTrue(state.frozen, "13 seconds after the first clear, but only 2.5 after the last reason")
        state = decide(clear(), at: t0 + 15.5, after: state)
        XCTAssertFalse(state.frozen)
    }

    func testTheCallerIsToldWhenToDecideAgain() {
        XCTAssertNil(LockPolicy.nextCheck(thawed, limits: limits))
        XCTAssertNil(LockPolicy.nextCheck(LockState(frozen: true, reasons: [.offline], since: t0), limits: limits),
                     "a fact has to change first")
        XCTAssertNil(LockPolicy.nextCheck(LockState.fresh(at: t0), limits: limits), "the first decision comes anyway")
        let waiting = LockState(frozen: true, since: t0, clearSince: t0 + 1)
        XCTAssertEqual(LockPolicy.nextCheck(waiting, limits: limits), t0 + 4)
        XCTAssertEqual(LockPolicy.nextCheck(waiting, limits: LockLimits(thawAfter: 10)), t0 + 11)

        // Deciding at the time given thaws, whatever the rounding: otherwise the caller would be
        // told the same time again and again. Delays such as 1.3 s are not exact in binary.
        for delay in [1.3, 2.7, 3, 3.3] {
            let limits = LockLimits(thawAfter: delay)
            for index in 0..<500 {
                let start = 1_700_000_000 + Double(index) * 0.1037
                var state = LockPolicy.decide(clear(at: start), previous: LockState(frozen: true, reasons: [.offline], since: start - 9),
                                              limits: limits)
                guard let due = LockPolicy.nextCheck(state, limits: limits) else { return XCTFail("no time given") }
                XCTAssertGreaterThan(due, start)
                state = LockPolicy.decide(clear(at: due), previous: state, limits: limits)
                XCTAssertFalse(state.frozen, "delay \(delay), start \(start)")
                XCTAssertNil(LockPolicy.nextCheck(state, limits: limits))
            }
        }
    }

    func testSwitchedOffProtectionNeverFreezes() {
        let everything = with {
            $0.conditions = Set(LeakCondition.allCases)
            $0.exit = .unconfirmed
            $0.transition = true
            $0.power = .goingToSleep
            $0.agentHeartbeatAge = nil
            $0.enabled = false
        }
        XCTAssertEqual(decide(everything, at: t0, after: thawed), thawed, "no reasons are listed either")
        let frozen = LockState(frozen: true, reasons: [.offline], since: t0 - 50)
        XCTAssertEqual(decide(everything, at: t0, after: frozen), LockState(frozen: false, since: t0), "at once, without the delay")
        let waiting = LockState(frozen: true, since: t0 - 50, clearSince: t0 - 1)
        XCTAssertEqual(decide(everything, at: t0, after: waiting), LockState(frozen: false, since: t0))
        XCTAssertEqual(decide(everything, at: t0, after: .fresh(at: t0 - 5)), LockState(frozen: false, since: t0))
    }

    func testTheFirstDecisionAfterAStartIsFrozen() {
        let start = LockState.fresh(at: t0)
        XCTAssertTrue(start.frozen)
        XCTAssertEqual(start.since, t0)
        // Nothing has been checked since the start: the exit is unconfirmed like any other reason.
        var state = decide(with { $0.exit = .unconfirmed }, at: t0 + 0.25, after: start)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.exitUnconfirmed], since: t0))
        // Even facts that are all fine at the first decision have to hold for the delay first.
        state = decide(clear(), at: t0 + 0.25, after: start)
        XCTAssertEqual(state, LockState(frozen: true, since: t0, clearSince: t0 + 0.25))
        state = decide(clear(), at: t0 + 3.125, after: state)
        XCTAssertTrue(state.frozen)
        state = decide(clear(), at: t0 + 3.25, after: state)
        XCTAssertFalse(state.frozen)
    }

    func testAZoneChangeKeepsTheAppsFrozenUntilItIsVerified() {
        // Thawed in Tokyo; the helper accepts Berlin and begins the change.
        var state = decide(with { $0.acceptedZone = "Europe/Berlin"; $0.transition = true }, at: t0, after: thawed)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.zoneChanging], since: t0))
        // Written, not yet verified.
        state = decide(with { $0.acceptedZone = "Europe/Berlin"; $0.systemZone = "Europe/Berlin"; $0.transition = true },
                       at: t0 + 1, after: state)
        XCTAssertEqual(state.reasons, [.zoneChanging])
        // Verified: the transition is over, the usual delay follows.
        let done = with { $0.acceptedZone = "Europe/Berlin"; $0.systemZone = "Europe/Berlin"; $0.exit = .confirmed("Europe/Berlin") }
        state = decide(done, at: t0 + 2, after: state)
        XCTAssertEqual(state, LockState(frozen: true, since: t0, clearSince: t0 + 2))
        state = decide(done, at: t0 + 5, after: state)
        XCTAssertEqual(state, LockState(frozen: false, since: t0 + 5))
        // A change that did not take: the transition ends with the zones still apart.
        state = decide(with { $0.acceptedZone = "Europe/Berlin" }, at: t0 + 9, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.zoneMismatch], since: t0 + 9))
    }

    /// A clock set back during the clear period would otherwise put its end far ahead and keep the
    /// apps frozen for as long as the clock went back. The period starts again instead: still the
    /// full delay, measured on the clock as it is now.
    func testAClockThatGoesBackStartsTheClearPeriodAgain() {
        let waiting = LockState(frozen: true, since: t0, clearSince: t0 + 100)
        var state = decide(clear(), at: t0 + 50, after: waiting)
        XCTAssertEqual(state, LockState(frozen: true, since: t0, clearSince: t0 + 50))
        state = decide(clear(), at: t0 + 52, after: state)
        XCTAssertTrue(state.frozen)
        state = decide(clear(), at: t0 + 53, after: state)
        XCTAssertFalse(state.frozen)
    }

    // MARK: Many random sequences

    /// Over many random sequences of facts: a reason always freezes, switched off never does, a
    /// thaw comes exactly when the facts have shown no reason for the delay without a break, and
    /// the time the caller is given lies ahead. Some facts are checked against the inputs
    /// directly, without the policy's own list of reasons.
    func testOverManyRandomSequencesNoReasonIsIgnoredAndSwitchedOffNeverFreezes() {
        let dnsSets: [[EnvironmentFacts.Path]] = [[], [.tunnel], [.local], [.local, .tunnel], [.local, .none], [.physical, .local], [.unknown]]
        let clients: [ClientObservation?] = [
            nil, ClientObservation(running: [], status: .noInterface), ClientObservation(running: ["stash"], status: .locked),
            ClientObservation(running: ["surge", "stash"], status: .conflicting),
            read(.global), read(.rule), read(.direct), read(.unknown), read(.global, tun: false), read(.global, tun: nil),
            read(.global, node: nil, endsDirect: true),
        ]
        let exits: [ExitState] = [.unconfirmed, .confirmed("Asia/Tokyo"), .confirmed("Europe/Berlin"), .direct, .unstable, .stoppedFollowing]
        let zones: [ZoneID?] = [nil, "Asia/Tokyo", "Europe/Berlin", "Asia/Calcutta", "Asia/Kolkata", ""]
        let ages: [Double?] = [nil, 0, 5, 19.9, 20, 20.1, 59, 61, -0.01, -45, .nan]

        func randomInputs(_ random: inout ChaosRandom, now: Timestamp) -> LockInputs {
            var inputs = clear(at: now)
            // Half the decisions see a Mac on which nothing is wrong, so that freezes also end.
            guard random.chance(0.5) else { return inputs }
            for _ in 0...random.below(3) {
                switch random.below(14) {
                case 0: inputs.conditions.insert(random.pick(LeakCondition.allCases))
                case 1:
                    inputs.dnsPaths = random.pick(dnsSets)
                    inputs.localResolverIsClient = random.pick([nil, true, false])
                    inputs.conditions.insert(.dnsUnknown)
                case 2: inputs.client = random.pick(clients)
                case 3: inputs.exit = random.pick(exits)
                case 4: inputs.systemZone = random.pick(zones)
                case 5: inputs.acceptedZone = random.pick(zones)
                case 6: inputs.automaticZone = random.pick([nil, true, false])
                case 7: inputs.locationServices = random.pick([nil, true, false])
                case 8: inputs.agentHeartbeatAge = random.pick(ages)
                case 9: inputs.agentRegistered = random.chance(0.5)
                case 10: inputs.power = random.pick(LockInputs.Power.allCases)
                case 11: inputs.transition = random.chance(0.5)
                case 12: inputs.enabled = false
                default:
                    inputs.dnsPaths = [.local]
                    inputs.localResolverIsClient = random.pick([nil, true, false])
                    inputs.conditions.insert(.dnsUnknown)
                }
            }
            return inputs
        }

        var failures: [String] = []
        var decisions = 0, freezes = 0, thaws = 0, toldToComeBack = 0
        for seed in ChaosRandom.spaced(70_001, 300) {
            var random = ChaosRandom(seed: seed)
            let limits = LockLimits(heartbeat: random.pick([20, 60]), thawAfter: random.pick([1, 1.3, 3, 7.5]))
            var now: Timestamp = 1_700_000_000 + random.uniform(0, 1000)
            var state = LockState.fresh(at: now)
            var inputs = clear(at: now)
            // When the decisions that were switched on and saw no reason, one after the other, began.
            var clearRunStart: Timestamp?
            for step in 0..<300 {
                func expect(_ holds: Bool, _ what: @autoclosure () -> String) {
                    if !holds && failures.count < 10 { failures.append("seed \(seed), step \(step): \(what())") }
                }
                if let due = LockPolicy.nextCheck(state, limits: limits), random.chance(0.3) {
                    // The caller comes back when it was told to, nothing having changed.
                    now = due
                    toldToComeBack += 1
                } else {
                    now += random.pick([0, 0, 0.1, 0.5, 1, 1.3, 2, 3, 5, 12])
                    inputs = randomInputs(&random, now: now)
                }
                inputs.now = now
                let previous = state
                state = LockPolicy.decide(inputs, previous: previous, limits: limits)
                let holding = LockPolicy.reasons(inputs, limits: limits)
                decisions += 1
                if state.frozen && !previous.frozen { freezes += 1 }
                if !state.frozen && previous.frozen { thaws += 1 }

                if inputs.enabled && holding.isEmpty {
                    if clearRunStart == nil { clearRunStart = now }
                } else {
                    clearRunStart = nil
                }
                expect(state.since == (state.frozen == previous.frozen ? previous.since : now), "since \(state.since) after \(previous)")

                if !inputs.enabled {
                    expect(!state.frozen && state.reasons.isEmpty && state.clearSince == nil, "switched off but \(state)")
                    continue
                }
                expect(holding.isEmpty || (state.frozen && state.reasons == holding), "reasons \(holding) but \(state)")
                // Straight from the inputs.
                if case .confirmed = inputs.exit {} else { expect(state.frozen, "exit not confirmed but thawed") }
                expect(inputs.power == .awake || state.frozen, "\(inputs.power) but thawed")
                expect(!inputs.transition || state.frozen, "zone changing but thawed")
                expect(inputs.agentRegistered || state.frozen, "agent not registered but thawed")
                expect(inputs.conditions.subtracting([.dnsUnknown]).isEmpty || state.frozen, "\(inputs.conditions) but thawed")

                if let start = clearRunStart, state.frozen {
                    expect(now < start + limits.thawAfter, "clear since \(start), delay \(limits.thawAfter), still frozen at \(now)")
                }
                if previous.frozen && !state.frozen {
                    if let start = clearRunStart {
                        expect(now >= start + limits.thawAfter, "thawed at \(now) though clear only since \(start)")
                    } else {
                        expect(false, "thawed at \(now) without a clear decision")
                    }
                }
                if let due = LockPolicy.nextCheck(state, limits: limits) {
                    expect(due > now, "told to come back at \(due), now \(now)")
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
        XCTAssertEqual(decisions, 300 * 300)
        // The campaign is only worth something if it froze, thawed and waited often.
        XCTAssertGreaterThan(freezes, 3000)
        XCTAssertGreaterThan(thaws, 3000)
        XCTAssertGreaterThan(toldToComeBack, 1000)
    }

    // MARK: What is kept on disk

    func testTheStateIsWrittenAndReadBack() throws {
        let states = [
            LockState.fresh(at: t0),
            LockState(frozen: true, reasons: [.dnsUnknown, .exitUnconfirmed, .wakeUnverified], since: t0),
            LockState(frozen: true, since: t0, clearSince: t0 + 1.25),
            LockState(frozen: false, since: t0 + 9),
        ]
        for state in states {
            let data = try JSONEncoder().encode(state)
            XCTAssertEqual(try JSONDecoder().decode(LockState.self, from: data), state)
        }
    }

    /// A newer helper may have written a reason this one does not know: the state still reads,
    /// with the reasons it knows, in their order.
    func testAStateWrittenByANewerHelperStillReads() throws {
        let json = #"{"frozen":true,"reasons":["wakeUnverified","somethingNew","offline"],"since":1000000,"clearSince":null}"#
        let state = try JSONDecoder().decode(LockState.self, from: Data(json.utf8))
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.offline, .wakeUnverified], since: 1_000_000))
    }

    func testTheLimitsHaveTheirDefaultsAndStayInRange() throws {
        XCTAssertEqual(LockLimits().heartbeat, 20)
        XCTAssertEqual(LockLimits().thawAfter, 3)
        let decoder = JSONDecoder()
        func limits(_ json: String) throws -> LockLimits { try decoder.decode(LockLimits.self, from: Data(json.utf8)) }
        XCTAssertEqual(try limits("{}"), LockLimits(), "an older file without them")
        XCTAssertEqual(try limits(#"{"heartbeat": 45, "thawAfter": 1.5}"#), LockLimits(heartbeat: 45, thawAfter: 1.5), "what CI writes")
        // A delay nobody can have meant: no thaw delay at all, or apps frozen long after the fact;
        // a heartbeat limit shorter than the agent's beat, or one that would not notice it gone.
        let odd = try limits(#"{"heartbeat": 1, "thawAfter": 100000}"#)
        XCTAssertEqual(odd.heartbeat, LockLimits.heartbeatRange.lowerBound)
        XCTAssertEqual(odd.thawAfter, LockLimits.thawAfterRange.upperBound)
        let negative = try limits(#"{"heartbeat": 1e9, "thawAfter": -3}"#)
        XCTAssertEqual(negative.heartbeat, LockLimits.heartbeatRange.upperBound)
        XCTAssertEqual(negative.thawAfter, LockLimits.thawAfterRange.lowerBound)
        XCTAssertTrue(LockLimits.heartbeatRange.contains(20) && LockLimits.thawAfterRange.contains(3))
        XCTAssertLessThanOrEqual(LockLimits.thawAfterRange.upperBound, 60)
        XCTAssertGreaterThan(LockLimits.thawAfterRange.lowerBound, 0)

        // Values that are no number are not taken at all.
        let lenient = JSONDecoder()
        lenient.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        let broken = try lenient.decode(LockLimits.self, from: Data(#"{"heartbeat": "nan", "thawAfter": "inf"}"#.utf8))
        XCTAssertEqual(broken, LockLimits())
        XCTAssertEqual(LockLimits(heartbeat: .nan, thawAfter: -.infinity), LockLimits())
        XCTAssertEqual(LockLimits(heartbeat: 0, thawAfter: 0),
                       LockLimits(heartbeat: LockLimits.heartbeatRange.lowerBound, thawAfter: LockLimits.thawAfterRange.lowerBound),
                       "made in code, the same bounds")

        let written = LockLimits(heartbeat: 30, thawAfter: 2)
        XCTAssertEqual(try decoder.decode(LockLimits.self, from: JSONEncoder().encode(written)), written)
    }

    // MARK: Privacy

    /// The inputs hold the system zone (which may be the real one), the accepted zone and the
    /// client's node names: none of them may show in a log line or an assertion message.
    func testNothingPrintedAboutTheInputsNamesAZoneOrANode() {
        let inputs = with {
            $0.systemZone = "America/Argentina/Salta"
            $0.acceptedZone = "Pacific/Chatham"
            $0.exit = .confirmed("Asia/Kathmandu")
            $0.client = read(.global, node: "Kathmandu Premium 01")
            $0.conditions = [.dnsUnknown]
            $0.dnsPaths = [.local]
        }
        var dumped = ""
        dump(inputs, to: &dumped)
        for text in [String(describing: inputs), String(reflecting: inputs), "\(inputs)", dumped] {
            for word in ["Salta", "Argentina", "Chatham", "Kathmandu", "Premium", "Asia", "Pacific", "America", "clash-verge-rev"] {
                XCTAssertFalse(text.contains(word), "\(word) in: \(text)")
            }
            XCTAssertFalse(text.isEmpty)
        }
        // What it does say: enough to read a log by.
        let text = String(describing: inputs)
        XCTAssertTrue(text.contains("dnsUnknown"), text)
        XCTAssertTrue(text.contains("confirmed"), text)
        XCTAssertTrue(text.contains("different"), text)
    }
}
