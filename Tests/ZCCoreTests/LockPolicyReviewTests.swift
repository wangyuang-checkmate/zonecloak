import XCTest
@testable import ZCCore

/// The lock checked against the brief by someone other than its author: the edges of each rule,
/// the reasons worked out a second time straight from the brief's words (without `LockPolicy`'s
/// own code), and inputs nobody should send but a damaged file or a broken clock can: a state that
/// contradicts itself, a time that is no number, settings of the wrong type.
final class LockPolicyReviewTests: XCTestCase {
    private let limits = LockLimits()
    private let t0: Timestamp = 1_000_000

    /// Nothing wrong: the tests change one fact at a time, or many at random.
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

    private func decide(_ inputs: LockInputs, at now: Timestamp, after previous: LockState, limits: LockLimits? = nil) -> LockState {
        var inputs = inputs
        inputs.now = now
        return LockPolicy.decide(inputs, previous: previous, limits: limits ?? self.limits)
    }

    private var thawed: LockState { LockState(frozen: false, since: t0 - 100) }

    // MARK: The brief's rules, read a second time

    /// The first reading of the brief gave the switch its reasons with no condition. Spec v2 §1
    /// decides the other way: the automatic zone needs Location Services to find a zone, so while
    /// they are read as off the switch gives no reason, on or unreadable (timed's store may not be
    /// readable at all, and the lock would never thaw). Location Services that come back on, or
    /// can no longer be read, make the switch count again in the same decision: the freeze does
    /// not wait for anything else to be read.
    func testTheAutomaticZoneFreezesOnlyWhileLocationServicesMayBeOn() {
        XCTAssertEqual(reasons(with { $0.locationServices = false; $0.automaticZone = true }), [])
        XCTAssertEqual(reasons(with { $0.locationServices = false; $0.automaticZone = nil }), [])
        XCTAssertEqual(reasons(with { $0.locationServices = false; $0.automaticZone = false }), [])

        // Thawed, both off; the switch can no longer be read: moot while Location Services are off.
        var state = decide(with { $0.automaticZone = nil }, at: t0, after: thawed)
        XCTAssertEqual(state, thawed)
        // Location Services can no longer be read either: the apps stop at once, for both.
        state = decide(with { $0.automaticZone = nil; $0.locationServices = nil }, at: t0 + 1, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.automaticZoneUnreadable, .locationServicesUnreadable], since: t0 + 1))
        // Location Services come back on while the switch is on: both are listed.
        state = decide(with { $0.automaticZone = true; $0.locationServices = true }, at: t0 + 2, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.automaticZoneOn, .locationServicesOn], since: t0 + 1))
    }

    /// The brief names the modes that give `clientNotGlobal` (rule, direct, global ending at
    /// DIRECT) and the answers that give nothing (locked, no interface, conflicting, none). A client
    /// that answers in a mode this version does not know is in neither list. It did answer, and
    /// what it said is not "global": Clash Premium's "script" mode decides per connection like
    /// rules do, and sing-box takes any label. Fail closed: not global.
    func testAClientThatAnswersInAModeItDoesNotNameIsNotGlobal() throws {
        XCTAssertEqual(reasons(with { $0.client = read(.unknown) }), [.clientNotGlobal])
        XCTAssertEqual(reasons(with { $0.client = read(.unknown, tun: false) }), [.clientNotGlobal, .clientTunOff])
        XCTAssertEqual(reasons(with { $0.client = read(.unknown, tun: nil, node: nil, endsDirect: true) }), [.clientNotGlobal])

        // What a real answer in script mode turns into.
        let configs = Data(#"{"mode":"script","tun":{"enable":true,"device":"utun9"}}"#.utf8)
        let state = try XCTUnwrap(ClientAPI.state(configs: configs, proxies: nil))
        XCTAssertEqual(state.mode, .unknown)
        let observation = ClientObservation(running: ["clash"], status: .read(state, core: .otherClash, clientID: nil, source: .socket))
        XCTAssertEqual(reasons(with { $0.client = observation }), [.clientNotGlobal])
        XCTAssertTrue(decide(with { $0.client = observation }, at: t0, after: thawed).frozen)

        // An interface that could not be read still adds nothing: the window says so.
        let unreadable: [ClientObservation?] = [
            nil, ClientObservation(running: [], status: .noInterface), ClientObservation(running: ["stash"], status: .locked),
            ClientObservation(running: ["surge", "stash"], status: .conflicting),
        ]
        for client in unreadable {
            XCTAssertEqual(reasons(with { $0.client = client }), [], "\(String(describing: client?.status))")
        }
    }

    /// Every reason, worked out from the brief's words over random facts, all changed together:
    /// one fact hiding or clearing another is what one-fact-at-a-time tests cannot see. The second
    /// reading is written without `LockPolicy`'s code; it takes the implementer's documented
    /// readings where they are at least as strict as the brief (a heartbeat further in the future
    /// than the limit is silent, a zone name that is no zone's is unknown, the resolver on this Mac
    /// only clears the unknown when a server is on this Mac).
    func testTheReasonsAreTheBriefsRulesWhateverTheFactsAreTogether() {
        func briefReasons(_ inputs: LockInputs, heartbeat: Double) -> Set<LockReason> {
            var out = Set(inputs.conditions.map { LockReason(rawValue: $0.rawValue)! })
            let verified = inputs.localResolverIsClient == true
            let onlyHereOrTunnel = !inputs.dnsPaths.isEmpty && !inputs.dnsPaths.contains { $0 != .local && $0 != .tunnel }
            if verified && onlyHereOrTunnel && inputs.dnsPaths.contains(.local) { out.remove(.dnsUnknown) }
            if case .read(let state, _, _, _)? = inputs.client?.status {
                if state.mode != .global || state.globalEndsDirect { out.insert(.clientNotGlobal) }
                if state.tunEnabled == false { out.insert(.clientTunOff) }
            }
            switch inputs.exit {
            case .confirmed: break
            case .unconfirmed: out.insert(.exitUnconfirmed)
            case .direct: out.insert(.exitDirect)
            case .unstable: out.insert(.exitUnstable)
            case .stoppedFollowing: out.insert(.exitStoppedFollowing)
            }
            if inputs.transition {
                out.insert(.zoneChanging)
            } else {
                var same = false
                if let system = inputs.systemZone, let accepted = inputs.acceptedZone,
                   ZoneCatalog.isPassable(system), ZoneCatalog.isPassable(accepted) {
                    same = ZoneCatalog.equivalent(system, accepted)
                }
                if !same { out.insert(.zoneMismatch) }
            }
            // Spec v2 §1: the automatic zone is moot while Location Services are read as off.
            if inputs.automaticZone == true && inputs.locationServices != false { out.insert(.automaticZoneOn) }
            if inputs.automaticZone == nil && inputs.locationServices != false { out.insert(.automaticZoneUnreadable) }
            if inputs.locationServices == true { out.insert(.locationServicesOn) }
            if inputs.locationServices == nil { out.insert(.locationServicesUnreadable) }
            if let age = inputs.agentHeartbeatAge, age.isFinite, age <= heartbeat, -age <= heartbeat {} else {
                out.insert(.agentSilent)
            }
            if !inputs.agentRegistered { out.insert(.agentNotRegistered) }
            if inputs.power == .goingToSleep { out.insert(.sleeping) }
            if inputs.power == .justWoke { out.insert(.wakeUnverified) }
            return out
        }

        let paths: [EnvironmentFacts.Path] = [.tunnel, .physical, .local, .none, .unknown]
        let clients: [ClientObservation?] = [
            nil, ClientObservation(running: [], status: .noInterface), ClientObservation(running: ["stash"], status: .locked),
            ClientObservation(running: ["surge", "stash"], status: .conflicting),
            read(.global), read(.rule), read(.direct), read(.unknown), read(.global, tun: false), read(.global, tun: nil),
            read(.global, node: nil, endsDirect: true), read(.unknown, tun: false), read(.rule, tun: nil),
        ]
        let exits: [ExitState] = [.unconfirmed, .confirmed("Asia/Tokyo"), .confirmed(""), .direct, .unstable, .stoppedFollowing]
        let zones: [ZoneID?] = [nil, "Asia/Tokyo", "Europe/Berlin", "Asia/Calcutta", "Asia/Kolkata", "", "asia/tokyo",
                                "Tokyo", "Asia/Tokyo ", "US/Pacific", "America/Los_Angeles", "UTC", "Etc/UTC"]
        let ages: [Double?] = [nil, 0, 4.9, 5, 5.1, 19.999, 20, 20.001, 119, 120, 121, -0.5, -5, -20, -20.001, -121,
                               .nan, .infinity, -.infinity, .greatestFiniteMagnitude]
        var random = ChaosRandom(seed: 42_017)
        var mismatches: [String] = []
        for _ in 0..<40_000 {
            var inputs = clear()
            inputs.conditions = Set(LeakCondition.allCases.filter { _ in random.chance(0.15) })
            inputs.dnsPaths = (0..<random.below(4)).map { _ in random.pick(paths) }
            inputs.localResolverIsClient = random.pick([nil, true, false])
            if random.chance(0.4) { inputs.conditions.insert(.dnsUnknown) }
            inputs.client = random.pick(clients)
            inputs.exit = random.pick(exits)
            inputs.systemZone = random.pick(zones)
            inputs.acceptedZone = random.chance(0.5) ? inputs.systemZone : random.pick(zones)
            inputs.automaticZone = random.pick([nil, true, false])
            inputs.locationServices = random.pick([nil, true, false])
            inputs.agentHeartbeatAge = random.pick(ages)
            inputs.agentRegistered = random.chance(0.8)
            inputs.power = random.pick(LockInputs.Power.allCases)
            inputs.transition = random.chance(0.2)
            let limits = LockLimits(heartbeat: random.pick([1, 5, 20, 120, 500]), thawAfter: 3)

            let got = LockPolicy.reasons(inputs, limits: limits)
            let expected = briefReasons(inputs, heartbeat: limits.heartbeat)
            if Set(got) != expected && mismatches.count < 10 {
                mismatches.append("\(inputs)\n  got \(got)\n  brief \(LockReason.allCases.filter(expected.contains))")
            }
            XCTAssertEqual(got, LockReason.allCases.filter(Set(got).contains), "listed in the order of the cases")
            let state = LockPolicy.decide(inputs, previous: thawed, limits: limits)
            XCTAssertEqual(state.frozen, !expected.isEmpty)
        }
        XCTAssertTrue(mismatches.isEmpty, mismatches.joined(separator: "\n"))
    }

    /// Over many random sequences, the facts that freeze are checked straight from the inputs,
    /// without any list of reasons: the settings, the client's mode, the zones and the agent.
    func testOverManyRandomSequencesEveryFactThatFreezesKeepsTheAppsFrozen() {
        let clients: [ClientObservation?] = [nil, read(.global), read(.rule), read(.unknown), read(.global, tun: false),
                                             read(.global, node: nil, endsDirect: true), ClientObservation(running: [], status: .locked)]
        let zones: [ZoneID?] = [nil, "Asia/Tokyo", "Europe/Berlin", ""]
        var failures: [String] = []
        var frozenDecisions = 0, thawedDecisions = 0
        for seed in ChaosRandom.spaced(90_001, 200) {
            var random = ChaosRandom(seed: seed)
            var now: Timestamp = 1_700_000_000
            var state = LockState.fresh(at: now)
            for step in 0..<200 {
                now += random.pick([0, 0.5, 1, 3, 4, 30])
                var inputs = clear(at: now)
                if random.chance(0.6) {
                    switch random.below(6) {
                    case 0: inputs.automaticZone = random.pick([nil, true])
                    case 1: inputs.locationServices = random.pick([nil, true])
                    case 2: inputs.client = random.pick(clients)
                    case 3: inputs.systemZone = random.pick(zones)
                    case 4: inputs.agentHeartbeatAge = random.pick([nil, 21, -21, .nan])
                    default: inputs.automaticZone = nil; inputs.locationServices = false
                    }
                }
                state = LockPolicy.decide(inputs, previous: state, limits: limits)
                if state.frozen { frozenDecisions += 1 } else { thawedDecisions += 1 }
                func expect(_ holds: Bool, _ what: String) {
                    if !holds && failures.count < 10 { failures.append("seed \(seed), step \(step): \(what), \(inputs)") }
                }
                expect(inputs.automaticZone == false || inputs.locationServices == false || state.frozen,
                       "automatic zone not read as off, Location Services not read as off, but thawed")
                expect(inputs.locationServices == false || state.frozen, "location services not read as off but thawed")
                if case .read(let client, _, _, _)? = inputs.client?.status {
                    expect((client.mode == .global && !client.globalEndsDirect && client.tunEnabled != false) || state.frozen,
                           "client not in global mode but thawed")
                }
                expect(inputs.systemZone == "Asia/Tokyo" || state.frozen, "system zone not the accepted one but thawed")
                if let age = inputs.agentHeartbeatAge, abs(age) <= limits.heartbeat {} else {
                    expect(state.frozen, "agent silent but thawed")
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
        XCTAssertGreaterThan(frozenDecisions, 5000)
        XCTAssertGreaterThan(thawedDecisions, 5000)
    }

    /// Every list of up to three DNS paths, as the environment check judges it, online and
    /// offline: a resolver on this Mac verified as the client clears exactly the unknown it caused,
    /// and nothing else.
    func testAVerifiedLocalResolverClearsOnlyTheUnknownItCausedForEveryListOfServers() {
        let kinds: [EnvironmentFacts.Path] = [.tunnel, .physical, .local, .none, .unknown]
        var lists: [[EnvironmentFacts.Path]] = [[]]
        var last: [[EnvironmentFacts.Path]] = [[]]
        for _ in 1...3 {
            last = last.flatMap { list in kinds.map { list + [$0] } }
            lists += last
        }
        for ipv4 in [EnvironmentFacts.Path.tunnel, .none, .physical] {
            for dns in lists {
                let conditions = EnvironmentCheck.conditions(EnvironmentFacts(proxy: .none, ipv4: ipv4, ipv6: .none, dns: dns))
                // What the conditions would be if the servers on this Mac were reached through the
                // tunnel instead: the unknown the local resolver caused is the difference.
                let withoutLocal = EnvironmentCheck.conditions(EnvironmentFacts(
                    proxy: .none, ipv4: ipv4, ipv6: .none, dns: dns.map { $0 == .local ? .tunnel : $0 }))
                for verified in [nil, false, true] as [Bool?] {
                    let got = Set(reasons(with {
                        $0.conditions = conditions
                        $0.dnsPaths = dns
                        $0.localResolverIsClient = verified
                    }))
                    var expected = Set(conditions.map(LockReason.init))
                    let clears = verified == true && dns.contains(.local) && dns.allSatisfy { $0 == .local || $0 == .tunnel }
                    if clears {
                        expected.remove(.dnsUnknown)
                        XCTAssertFalse(withoutLocal.contains(.dnsUnknown), "\(dns): the unknown had another cause")
                    }
                    XCTAssertEqual(got, expected, "ipv4 \(ipv4), dns \(dns), verified \(String(describing: verified))")
                    if conditions.contains(.dnsOutsideTunnel) {
                        XCTAssertTrue(got.contains(.dnsOutsideTunnel), "\(dns)")
                    }
                }
            }
        }
    }

    // MARK: Freezing and thawing at the edges

    func testTheThawComesAtTheEndOfTheDelayAndNotOneTickBefore() {
        for delay in [1.0, 3, 7.5, 60] {
            let limits = LockLimits(thawAfter: delay)
            var state = decide(with { $0.conditions = [.offline] }, at: t0, after: thawed, limits: limits)
            state = decide(clear(), at: t0 + 1, after: state, limits: limits)
            let end = t0 + 1 + delay
            XCTAssertEqual(LockPolicy.nextCheck(state, limits: limits), end)
            XCTAssertTrue(decide(clear(), at: end.nextDown, after: state, limits: limits).frozen, "delay \(delay)")
            XCTAssertFalse(decide(clear(), at: end, after: state, limits: limits).frozen, "delay \(delay)")
            // A reason seen at that very moment wins over the end of the delay.
            let flapped = decide(with { $0.exit = .unconfirmed }, at: end, after: state, limits: limits)
            XCTAssertEqual(flapped, LockState(frozen: true, reasons: [.exitUnconfirmed], since: t0))
            XCTAssertNil(LockPolicy.nextCheck(flapped, limits: limits))
        }
    }

    /// A route that comes and goes a little faster than the delay never lets the apps run, however
    /// long it goes on.
    func testFlappingFasterThanTheDelayNeverThaws() {
        var state = LockState.fresh(at: t0)
        var now = t0
        for step in 0..<2_000 {
            now += 1.49
            let inputs = step.isMultiple(of: 2) ? clear() : with { $0.conditions = [.noTunnel] }
            state = decide(inputs, at: now, after: state)
            XCTAssertTrue(state.frozen, "step \(step)")
            XCTAssertEqual(state.since, t0)
        }
    }

    /// `decide` never writes a clear period next to a reason. A state that has both (written by
    /// hand, by another version of the helper, or damaged on disk) has no clear period to go on
    /// from: the decision before it saw a reason, so the facts have been clear since now at most.
    func testAStateThatListsAReasonHasNoClearPeriodToEnd() throws {
        let contradictory = LockState(frozen: true, reasons: [.noTunnel], since: t0 - 500, clearSince: t0 - 400)
        let state = decide(clear(), at: t0, after: contradictory)
        XCTAssertEqual(state, LockState(frozen: true, since: t0 - 500, clearSince: t0))
        XCTAssertEqual(LockPolicy.nextCheck(state, limits: limits), t0 + limits.thawAfter)

        // The same, read from disk.
        let json = #"{"frozen":true,"reasons":["noTunnel"],"since":999500,"clearSince":999600}"#
        let read = try JSONDecoder().decode(LockState.self, from: Data(json.utf8))
        XCTAssertTrue(decide(clear(), at: t0, after: read).frozen)

        // A reason this version does not know is still a reason: it is dropped from the list, and
        // the clear period written next to it is dropped with it.
        let newer = #"{"frozen":true,"reasons":["somethingNew"],"since":999500,"clearSince":999600}"#
        let fromNewer = try JSONDecoder().decode(LockState.self, from: Data(newer.utf8))
        XCTAssertEqual(fromNewer, LockState(frozen: true, since: 999_500))
        XCTAssertEqual(decide(clear(), at: t0, after: fromNewer), LockState(frozen: true, since: 999_500, clearSince: t0))
    }

    /// A time that is no number (a clock read that failed, a division by zero upstream) measures
    /// no delay. Infinity is later than any end of the delay, and would end a freeze on the very
    /// decision that begins the clear period.
    func testATimeThatIsNoNumberNeverEndsAFreeze() {
        let previous = [
            LockState.fresh(at: t0),
            LockState(frozen: true, since: t0, clearSince: t0 + 1),
            LockState(frozen: true, reasons: [.offline], since: t0),
        ]
        for bad in [Timestamp.infinity, -.infinity, .nan] {
            for before in previous {
                let state = LockPolicy.decide(clear(at: bad), previous: before, limits: limits)
                XCTAssertTrue(state.frozen, "now \(bad), after \(before)")
                if let due = LockPolicy.nextCheck(state, limits: limits) {
                    XCTAssertTrue(due.isFinite, "told to come back at \(due)")
                }
                // The next decision with a real time measures the delay from there.
                let next = decide(clear(), at: t0 + 2, after: state)
                XCTAssertTrue(next.frozen, "now \(bad), after \(before)")
            }
        }
    }

    func testTheHeartbeatLimitIsTheOneInRange() {
        let short = LockLimits(heartbeat: 1)
        XCTAssertEqual(short.heartbeat, 5)
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 4.9 }, limits: short), [], "a limit below the range is the lower bound")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 5.1 }, limits: short), [.agentSilent])
        let long = LockLimits(heartbeat: 3600)
        XCTAssertEqual(long.heartbeat, 120)
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 120 }, limits: long), [])
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = 121 }, limits: long), [.agentSilent], "an hour-long limit would hide a dead agent")
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = .greatestFiniteMagnitude }), [.agentSilent])
        XCTAssertEqual(reasons(with { $0.agentHeartbeatAge = -.greatestFiniteMagnitude }), [.agentSilent])
    }

    /// Zones are compared as zones, never as strings, and a name that is not a zone's is not known.
    func testZoneNamesThatAreNotZonesNeverCountAsTheAcceptedOne() {
        XCTAssertEqual(reasons(with { $0.systemZone = "Asia/Saigon"; $0.acceptedZone = "Asia/Ho_Chi_Minh" }), [])
        XCTAssertEqual(reasons(with { $0.systemZone = "Asia/Rangoon"; $0.acceptedZone = "Asia/Yangon" }), [])
        for odd: ZoneID in ["asia/tokyo", "Asia/Tokyo ", " Asia/Tokyo", "Asia//Tokyo", "Asia/Tokyo/", "Asia/T\u{043E}kyo", "Tokyo", "Etc/GMT-9"] {
            XCTAssertEqual(reasons(with { $0.systemZone = odd }), [.zoneMismatch], odd)
            XCTAssertEqual(reasons(with { $0.systemZone = odd; $0.acceptedZone = odd }), [.zoneMismatch], odd)
        }
    }

    /// Switched off and on again: switching off thaws at once and forgets the clear period; a
    /// reason at the moment it is switched on again freezes at once.
    func testSwitchingProtectionOffAndOnAgainKeepsNoClearPeriod() {
        var state = decide(with { $0.conditions = [.noTunnel] }, at: t0, after: thawed)
        state = decide(clear(), at: t0 + 1, after: state)
        XCTAssertEqual(state.clearSince, t0 + 1)
        state = decide(with { $0.enabled = false; $0.conditions = [.noTunnel] }, at: t0 + 2, after: state)
        XCTAssertEqual(state, LockState(frozen: false, since: t0 + 2))
        XCTAssertNil(LockPolicy.nextCheck(state, limits: limits))
        state = decide(with { $0.conditions = [.noTunnel] }, at: t0 + 2.5, after: state)
        XCTAssertEqual(state, LockState(frozen: true, reasons: [.noTunnel], since: t0 + 2.5))
        state = decide(clear(), at: t0 + 3, after: state)
        XCTAssertEqual(state.clearSince, t0 + 3, "the clear period before the switch-off does not count")
        XCTAssertTrue(decide(clear(), at: t0 + 5.9, after: state).frozen)
    }

    // MARK: Settings and state read from disk

    /// The limits' own contract: a value that is no number at all is replaced by the default. Text
    /// or a switch where a number belongs is no number either, and must not make the whole
    /// settings file unreadable.
    func testLimitsOfTheWrongTypeGetTheDefaults() throws {
        let decoder = JSONDecoder()
        func limits(_ json: String) throws -> LockLimits { try decoder.decode(LockLimits.self, from: Data(json.utf8)) }
        XCTAssertEqual(try limits(#"{"heartbeat": "45", "thawAfter": true}"#), LockLimits())
        XCTAssertEqual(try limits(#"{"heartbeat": [1], "thawAfter": {"seconds": 1}}"#), LockLimits())
        XCTAssertEqual(try limits(#"{"heartbeat": "abc", "thawAfter": 30}"#), LockLimits(heartbeat: 20, thawAfter: 30))
        XCTAssertEqual(try limits(#"{"heartbeat": null, "thawAfter": null}"#), LockLimits())
    }

    /// A state file that is damaged in a way that cannot be read throws; it never reads as a
    /// thawed state.
    func testADamagedStateDoesNotReadAsThawed() {
        let decoder = JSONDecoder()
        for json in [#"{"since": 1}"#, #"{"frozen": "no", "since": 1}"#, #"{"frozen": false}"#, #"[]"#, #"{"frozen": true, "reasons": [1], "since": 1}"#] {
            XCTAssertThrowsError(try decoder.decode(LockState.self, from: Data(json.utf8)), json)
        }
        let duplicated = #"{"frozen": true, "reasons": ["zoneMismatch", "offline", "zoneMismatch", ""], "since": 1}"#
        XCTAssertEqual(try decoder.decode(LockState.self, from: Data(duplicated.utf8)),
                       LockState(frozen: true, reasons: [.offline, .zoneMismatch], since: 1))
    }

    // MARK: Determinism and privacy

    /// The same facts give the same decision and the same log line, whatever order they were
    /// gathered in (a `Set`'s order changes from one run of the helper to the next).
    func testTheSameFactsReadTheSameWhateverTheirOrder() {
        var first = clear()
        var second = clear()
        for condition in LeakCondition.allCases { first.conditions.insert(condition) }
        for condition in LeakCondition.allCases.reversed() { second.conditions.insert(condition) }
        XCTAssertEqual(reasons(first), reasons(second))
        XCTAssertEqual(String(describing: first), String(describing: second))
        XCTAssertEqual(LockPolicy.decide(first, previous: thawed, limits: limits), LockPolicy.decide(second, previous: thawed, limits: limits))
    }

    /// Whatever the client and the zones are, what is printed about the inputs names none of them,
    /// nor the client.
    func testNothingPrintedAboutAnyClientOrZoneNamesThem() {
        let secretNode = "Salta Home 01"
        let clients: [ClientObservation] = [
            read(.unknown, node: secretNode), read(.global, node: secretNode), read(.rule, tun: nil, node: secretNode, endsDirect: true),
            ClientObservation(running: ["clash-verge-rev", "surge"], status: .conflicting),
        ]
        for client in clients {
            let inputs = with {
                $0.client = client
                $0.systemZone = "America/Argentina/Salta"
                $0.acceptedZone = "Asia/Kathmandu"
                $0.exit = .confirmed("Asia/Kathmandu")
            }
            var dumped = ""
            dump(inputs, to: &dumped)
            for text in [String(describing: inputs), String(reflecting: inputs), dumped] {
                for word in ["Salta", "Home", "Argentina", "Kathmandu", "clash-verge-rev", "surge"] {
                    XCTAssertFalse(text.contains(word), "\(word) in: \(text)")
                }
            }
        }
    }
}
