import XCTest
@testable import ZCCore

/// The adversarial review of exit following (brief, Module C). Each test aims at the edge of one
/// rule: of the brief, or of a rule the implementation states for itself. The first four failed on
/// the reviewed commit and pass with its fixes; the others pin edges that already held.
final class ExitFollowReviewTests: XCTestCase {

    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"
    private let newYork = "America/New_York"
    private let firstExit = "203.0.113.7"
    private let secondExit = "198.51.100.23"
    private let thirdExit = "192.0.2.44"
    private let echoHost = "ipv4.icanhazip.com"

    private var throughNode: [ClientConnection] {
        [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])]
    }

    private var throughDIRECT: [ClientConnection] {
        [ExitFollowSim.connection(to: echoHost, through: ["DIRECT"])]
    }

    private func move(_ sim: ExitFollowSim, to address: String, zone: String) {
        sim.exit = address
        for service in sim.zones.keys { sim.zones[service] = zone }
    }

    // MARK: Failed on the reviewed commit

    // Brief: zero requests while a client observation says the mode is not global. A client that
    // answers with a mode this version cannot name (Clash's script mode, a mode field that is
    // missing) has not said global: its rules may send the echo out directly, which shows this
    // network's own address to the echo service, the leak the gate exists to prevent. The lock
    // (Module A) freezes on the same observation. The reviewed commit let every check out.
    func testAClientThatAnswersWithoutSayingGlobalModeStopsEveryRequest() {
        XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: ExitFollowSim.observed(.unknown)))

        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.unknown)
        sim.connections = throughNode
        for minute in 0..<(24 * 60) {
            if minute % 120 == 0 { sim.send(.networkChanged) }
            if minute % 180 == 90 { sim.send(.manualCheck) }
            sim.send(.tick)
            sim.advance(60)
        }
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.connectionReads, 0)
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        XCTAssertNil(sim.wakeAt, "nothing to wait for")

        // The client says global again: checked once the path has settled.
        sim.client = ExitFollowSim.observed(.global)
        let global = sim.now
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.sent.first?.at, global + 10)
        XCTAssertEqual(sim.proposals.map(\.evidence), [.throughNode])

        // Mid-check, the mode becomes one this version cannot name: the check is dropped, its
        // answers are not taken, and the exit is no longer vouched for.
        move(sim, to: secondExit, zone: tokyo)
        sim.clear()
        while sim.state.check?.phase != .recheckWait { sim.advance(0.5) }
        sim.client = ExitFollowSim.observed(.unknown)
        sim.send(.tick)
        sim.advance(600)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertEqual(sim.state.status, .unconfirmed)
    }

    // The implementation's own rule: a wall clock set back pulls every deadline in to at most its
    // own duration. The recheck of a new exit is due 2.5 s after its echo answered. Set back while
    // the client's connection list was awaited, the time of the echo stayed in the old timeline,
    // and the recheck was put off until the old time came round again: a day here, with the new
    // exit unconfirmed and the protected apps frozen all that while.
    func testAClockSetBackWhileTheListIsAwaitedDoesNotPutTheRecheckOff() throws {
        for listArrives in [true, false] {
            let sim = ExitFollowSim()
            sim.client = ExitFollowSim.observed(.global)
            sim.connections = nil // the list is handed in below, or never
            sim.send(.tick)
            sim.advance(10.5)
            XCTAssertEqual(sim.state.check?.phase, .evidence)

            // The clock is set back by a day; the caller ticks, or the list arrives.
            sim.now -= 86_400
            let back = sim.now
            if listArrives {
                sim.send(.clientConnections(throughNode, proxies: sim.proxies))
            } else {
                sim.send(.tick)
            }
            XCTAssertLessThanOrEqual(try XCTUnwrap(sim.wakeAt) - back, 2.5, "list \(listArrives)")
            sim.advance(30)
            let afterwards = sim.sent.filter { $0.at >= back && $0.at < back + 60 }
            XCTAssertEqual(afterwards.map(\.request.endpoint), ["icanhazip-v4", "geojs", "ipinfo"], "list \(listArrives)")
            XCTAssertEqual(sim.proposals.map(\.evidence), [listArrives ? .throughNode : .unverified])
            XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        }
    }

    // House rule: nothing printable carries a zone. The lock reads `ExitFollowState.exitState`,
    // whose synthesized description, debug description and mirror printed the zone of a confirmed
    // exit, the real one when the exit turns out to be this Mac's own network. (ExitState.swift has
    // to stay the brief's one-line declaration, so the redaction lives next to the machine.)
    func testTheExitStateHandedToTheLockPrintsNoZone() {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.exitState, .confirmed(tokyo), "the zone is there for the lock to read")
        let states: [ExitState] = [sim.state.exitState, .confirmed("Europe/Kyiv"), .unconfirmed, .direct, .unstable, .stoppedFollowing]
        var descriptions: Set<String> = []
        for state in states {
            var dumped = ""
            dump(state, to: &dumped)
            for text in [String(describing: state), String(reflecting: state), "\(state)", dumped] {
                for secret in ["Tokyo", "Asia", "Kyiv", "Europe"] {
                    XCTAssertFalse(text.contains(secret), "\(secret) in: \(text)")
                }
            }
            descriptions.insert(String(describing: state))
        }
        XCTAssertEqual(descriptions.count, 5, "the five cases are still told apart")
    }

    // The configuration states that IPv6 has no part in a check. The echo endpoints kept to that;
    // the geolocation services did not: one listed over IPv6 was asked over IPv6 and, listed before
    // the IPv4 entry of its service, took that service's place.
    func testAGeolocationServiceListedOverIPv6IsNeverAsked() {
        let sim = ExitFollowSim()
        let overIPv6 = SyncEndpoint(id: "geojs-v6", url: "https://get.geojs.io/v1/ip/geo/{ip}.json", decoder: .geojs, family: .ipv6)
        sim.config.endpoints.insert(overIPv6, at: sim.config.endpoints.firstIndex { $0.id == "geojs" } ?? 0)
        sim.zones["geojs-v6"] = tokyo
        sim.send(.tick)
        sim.advance(30)
        XCTAssertFalse(sim.asked.contains("geojs-v6"))
        XCTAssertTrue(sim.sent.allSatisfy { $0.request.family == .ipv4 })
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    // Hostile configuration: durations that are valid JSON but absurd. The implementation clamps
    // them from below so that the machine cannot spin; from above it took them as they were, and
    // the interval plus its spread overflowed: the machine asked to be woken at +infinity, a time
    // no caller can set a timer by (converting it to an integer traps).
    func testDurationsTooLongForAnyClockStillGiveFiniteTimes() throws {
        // A seed whose spread after the first check is large, so the sum does overflow.
        let seed = try XCTUnwrap((UInt64(1)...1000).first { ExitFollow.jitter(seed: $0, check: 1, range: 1) > 0.9 })
        let sim = ExitFollowSim(seed: seed)
        let huge = """
        {"interval": 1e308, "jitter": 1e308, "requestTimeout": 1e308, "retryDelay": 1e308,
         "endpointCooldown": 1.7976931348623157e308, "undecidedHold": 1e308}
        """
        sim.config.timing = try JSONDecoder().decode(ExitFollowTiming.self, from: Data(huge.utf8))
        sim.client = ExitFollowSim.observed(.global)
        sim.connections = throughNode
        for round in 0..<40 {
            switch round % 4 {
            case 0: sim.send(.manualCheck)
            case 1: sim.replies["icanhazip-v4"] = round % 8 == 1 ? .failure(.http(429)) : nil
            case 2: sim.exit = round % 8 == 2 ? secondExit : firstExit
            default: break
            }
            sim.advance(30)
        }
        XCTAssertGreaterThan(sim.checkStarts.count, 5)
        XCTAssertFalse(sim.proposals.isEmpty)
        for step in sim.steps {
            for action in step.actions {
                switch action {
                case .wake(let at): XCTAssertTrue(at.isFinite, "wake at \(at)")
                case .request(let request): XCTAssertTrue(request.deadline.isFinite)
                default: break
                }
            }
        }
        XCTAssertTrue(sim.state.persisted.cooldowns.values.allSatisfy(\.isFinite))
    }

    // MARK: Edges that held

    // Every opening of the gate waits ten quiet seconds. A path, or a client mode, that comes and
    // goes faster than that never lets a check out; a manual check asked while requests are stopped
    // is not kept for when they resume.
    func testAGateThatFlapsFasterThanTheSettleLetsNothingOut() {
        let sim = ExitFollowSim()
        for (index, second) in stride(from: 0, to: 7200, by: 4).enumerated() {
            let open = index % 2 == 0
            if second < 3600 {
                sim.pathClear = open
            } else {
                sim.pathClear = true
                sim.client = ExitFollowSim.observed(open ? .global : .rule)
            }
            sim.send(.tick)
            if !open { sim.send(.manualCheck) }
            sim.advance(4)
        }
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.connectionReads, 0)
        XCTAssertEqual(sim.state.status, .unconfirmed)

        sim.client = ExitFollowSim.observed(.global)
        let steady = sim.now
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.sent.first?.at, steady + 10)
    }

    // The windows of the follow rules, five seconds either side. Located checks 595 s apart in two
    // zones are a flip (unstable); 605 s apart, a change followed at once. A second change of the
    // followed zone 3595 s after the first stops following; 3605 s after, it is followed too.
    func testTheUnstableWindowAndTheHourAtTheirEdges() throws {
        /// A machine whose first exit, Tokyo, is located, and that checks only when asked.
        func started() throws -> (ExitFollowSim, Timestamp) {
            let sim = ExitFollowSim()
            sim.config.timing.interval = 1_000_000
            sim.send(.tick)
            sim.advance(20)
            return (sim, try XCTUnwrap(sim.time(of: .confirmed(tokyo))))
        }
        /// Asks for a check so that a new exit is located `after` seconds after `since`: an echo,
        /// the recheck 2.5 s after it answered, two lookups, each answer 0.1 s after its request.
        func locate(_ sim: ExitFollowSim, _ address: String, _ zone: String, after: Double, since: Timestamp) {
            move(sim, to: address, zone: zone)
            sim.advance(since + after - 2.8 - sim.now)
            sim.send(.manualCheck)
            sim.advance(10)
        }

        let (near, nearStart) = try started()
        locate(near, secondExit, london, after: 595, since: nearStart)
        XCTAssertEqual(near.state.status, .unstable)
        XCTAssertEqual(near.proposals.map(\.zone), [tokyo])
        let (far, farStart) = try started()
        locate(far, secondExit, london, after: 605, since: farStart)
        XCTAssertEqual(far.state.status, .confirmed(london))
        XCTAssertEqual(far.proposals.map(\.zone), [tokyo, london])

        for (after, stops) in [(3595.0, true), (3605.0, false)] {
            let (sim, start) = try started()
            locate(sim, secondExit, london, after: 700, since: start)
            let firstChange = try XCTUnwrap(sim.time(of: .confirmed(london)))
            locate(sim, thirdExit, newYork, after: after, since: firstChange)
            XCTAssertEqual(sim.state.status, stops ? .stoppedFollowing : .confirmed(newYork), "\(after)")
            XCTAssertEqual(sim.proposals.map(\.zone), stops ? [tokyo, london] : [tokyo, london, newYork], "\(after)")
            XCTAssertEqual(sim.state.persisted.stoppedFollowing, stops)
        }
    }

    // DIRECT for the very exit already located: the exit is direct, and nothing more is asked.
    // Through a node again, it is confirmed again without a lookup or a proposal.
    func testTheSameExitSeenLeavingThroughDIRECTIsDirect() {
        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.global)
        sim.connections = throughNode
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.clear()
        sim.connections = throughDIRECT
        sim.runCheck()
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.state.status, .direct)
        XCTAssertEqual(sim.state.exitState, .direct)
        sim.connections = throughNode
        sim.runCheck()
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4"])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertTrue(sim.proposals.isEmpty)
    }

    // The echo's connection is found by its whole host name: a DIRECT connection to a host that
    // only contains the echo host's name says nothing about the echo; the name in capitals is it.
    func testTheEchoConnectionIsFoundByItsWholeHostName() {
        func checked(_ list: [ClientConnection]) -> ExitFollowSim {
            let sim = ExitFollowSim()
            sim.client = ExitFollowSim.observed(.global)
            sim.connections = list
            sim.send(.tick)
            sim.advance(30)
            return sim
        }
        let lookalikes = checked([ExitFollowSim.connection(to: echoHost + ".example", through: ["DIRECT"]),
                                  ExitFollowSim.connection(to: "x" + echoHost, through: ["DIRECT"])])
        XCTAssertEqual(lookalikes.state.status, .confirmed(tokyo))
        XCTAssertEqual(lookalikes.proposals.map(\.evidence), [.unverified])
        let capitals = checked([ExitFollowSim.connection(to: echoHost.uppercased(), through: ["DIRECT"])])
        XCTAssertEqual(capitals.state.status, .direct)
        XCTAssertEqual(capitals.asked, ["icanhazip-v4"])
    }

    // Answers about another address do not count; the exit in its IPv4-mapped IPv6 spelling is
    // the same address and does.
    func testAnAnswerNamingTheExitInItsMappedSpellingCounts() {
        let sim = ExitFollowSim()
        sim.replies["geojs"] = .body(ExitFollowSim.zoneBody(.geojs, about: "::ffff:" + firstExit, zone: tokyo, asn: 64510, country: "JP"))
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
        XCTAssertEqual(sim.proposals.map(\.asn), [64510])
    }

    // Persisted state from a damaged or hand-edited file: a cool-down from the far future lasts an
    // hour at most from the first step, an expired one is dropped, and a file that says something
    // other than true or false about following is refused rather than read as "following".
    func testAPersistedFileFromAnotherClockOrHandIsReadSafely() throws {
        var persisted = ExitFollowPersisted()
        persisted.cooldowns = ["icanhazip-v4": 9e15, "amazon": -1e15, "no-such-endpoint": 9e15]
        let sim = ExitFollowSim(persisted: persisted)
        let start = sim.now
        sim.send(.tick)
        XCTAssertEqual(sim.actions.first, .persist)
        XCTAssertTrue(sim.state.persisted.cooldowns.values.allSatisfy { $0 <= start + 3600 })
        sim.advance(30)
        XCTAssertEqual(sim.asked.first, "amazon", "the refusing endpoint waits, the expired one does not")
        XCTAssertNil(sim.state.persisted.cooldowns["amazon"])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.clear()
        sim.advance(3700)
        XCTAssertTrue(sim.asked.contains("icanhazip-v4"), "asked again an hour after the first step at the latest")

        for text in [#"{"stoppedFollowing": "yes"}"#, #"{"stoppedFollowing": 1}"#,
                     #"{"stoppedFollowing": true, "cooldowns": {"amazon": "soon"}}"#, #"{"cooldowns": []}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(ExitFollowPersisted.self, from: Data(text.utf8)), text)
        }
        let stopped = try JSONDecoder().decode(ExitFollowPersisted.self, from: Data(#"{"stoppedFollowing": true, "later": 1}"#.utf8))
        XCTAssertEqual(ExitFollowState(seed: 1, persisted: stopped).status, .stoppedFollowing)
    }

    // A hand-edited endpoint list: entries that are not well-formed https endpoints are skipped,
    // never repaired; an id listed twice is used once, in its first form.
    func testAHandEditedEndpointListOnlyEverAsksWellFormedHTTPSEndpoints() throws {
        let json = """
        {"endpoints": [
          {"id": "plain-http", "url": "http://ipv4.icanhazip.com/", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "echo-with-address", "url": "https://echo.example/{ip}", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "bad id", "url": "https://echo.example/", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "reference", "url": "https://echo.example/", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "geo-without-address", "url": "https://geo.example/json", "decoder": "geojs", "family": "ipv4"},
          {"id": "icanhazip-v4", "url": "https://ipv4.icanhazip.com/", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "icanhazip-v4", "url": "https://checkip.amazonaws.com/", "decoder": "plainAddress", "family": "ipv4"},
          {"id": "from-a-later-version", "url": "https://x.example/", "decoder": "telepathy", "family": "ipv4"},
          {"id": "geojs", "url": "https://get.geojs.io/v1/ip/geo/{ip}.json", "decoder": "geojs", "family": "ipv4"},
          {"id": "ipinfo", "url": "https://ipinfo.io/{ip}/json", "decoder": "ipinfo", "family": "ipv4"}
        ]}
        """
        let sim = ExitFollowSim()
        sim.config = try JSONDecoder().decode(ExitFollowConfig.self, from: Data(json.utf8))
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        XCTAssertEqual(Array(sim.sent.map(\.request.url).prefix(2)), ["https://ipv4.icanhazip.com/", "https://ipv4.icanhazip.com/"])
        XCTAssertTrue(sim.sent.allSatisfy { $0.request.url.hasPrefix("https://") })
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    // Determinism: the same seed and the same events give the same actions, down to the request
    // ids, the URLs and the wake times.
    func testTheSameSeedAndEventsGiveTheSameActions() {
        struct Dice {
            var state: UInt64
            mutating func below(_ bound: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % UInt64(bound))
            }
        }
        func history(_ seed: UInt64, events: UInt64) -> (times: [Timestamp], actions: [ExitFollowAction], urls: [String]) {
            var dice = Dice(state: events)
            let sim = ExitFollowSim(seed: seed)
            sim.client = ExitFollowSim.observed(.global)
            sim.connections = throughNode
            for _ in 0..<300 {
                switch dice.below(8) {
                case 0: sim.send(.networkChanged)
                case 1: sim.send(.manualCheck)
                case 2: move(sim, to: [firstExit, secondExit, thirdExit][dice.below(3)], zone: [tokyo, london, newYork][dice.below(3)])
                case 3: sim.replies["geojs"] = dice.below(2) == 0 ? .failure(.http(429)) : nil
                case 4: sim.zones["ipwho"] = [tokyo, london][dice.below(2)]
                default: sim.advance(Double(dice.below(300)))
                }
            }
            return (sim.timeline.map(\.at), sim.actions, sim.sent.map(\.request.url))
        }
        for seed: UInt64 in [3, 17, 99] {
            let first = history(seed, events: seed)
            let second = history(seed, events: seed)
            XCTAssertGreaterThan(first.urls.count, 20)
            XCTAssertEqual(first.times, second.times, "seed \(seed)")
            XCTAssertEqual(first.actions, second.actions, "seed \(seed)")
            XCTAssertEqual(first.urls, second.urls, "seed \(seed)")
        }
        // The same events with another seed: the schedule is spread differently.
        XCTAssertNotEqual(history(3, events: 3).times, history(4, events: 3).times)
    }
}
