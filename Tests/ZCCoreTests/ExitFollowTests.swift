import XCTest
@testable import ZCCore

/// A scripted network, a scripted VPN client and a fake clock around `ExitFollow.step`.
///
/// It answers the machine's requests the way the recorded services do (see `Recorded` in
/// DecodersTests.swift), with whatever exit address, zones and failures a test sets, each after
/// its latency. It lists the client's connections when the machine asks for them. It sends
/// `.tick` at the time the machine asked to be woken in its latest step and at no other time, so
/// a deadline the machine forgets to ask for is not kept here either.
final class ExitFollowSim {
    enum Reply {
        case body(String)
        case failure(SyncFailure)
        /// No answer at all: the machine's own deadline has to deal with it.
        case silence
    }

    /// Spelled as an older Mac lists the zones: Asia/Calcutta, not Asia/Kolkata.
    /// One zone is listed under two names, as some systems list it.
    static let catalog = ZoneCatalog(names: [
        "Asia/Tokyo", "Europe/London", "America/New_York", "America/Los_Angeles", "Asia/Calcutta", "Europe/Paris",
        "Europe/Kiev", "Europe/Kyiv",
    ])

    var state: ExitFollowState
    var config = ExitFollowConfig()
    var now: Timestamp = 1_800_000_000
    var pathClear = true
    var client: ClientObservation?

    // The network. Addresses are from the documentation ranges, network numbers from 64496-64511.
    /// What the IPv4 echo endpoints see. `nil`: there is no network at all.
    var exit: String? = "203.0.113.7"
    /// Echo endpoints that see another address than the rest.
    var exitSeenBy: [String: String] = [:]
    /// The zone each geolocation service reports. A service without an entry answers 500.
    var zones: [String: String] = ["geojs": "Asia/Tokyo", "ipinfo": "Asia/Tokyo", "ipwho": "Asia/Tokyo"]
    var country: String? = "JP"
    var countrySeenBy: [String: String] = [:]
    var asn: Int? = 64510
    var asnSeenBy: [String: Int] = [:]
    /// A fixed reply of an endpoint, in place of the simulated one.
    var replies: [String: Reply] = [:]
    /// Replies for the next calls of an endpoint, one each; `nil` stands for the simulated reply.
    var queued: [String: [Reply?]] = [:]
    var latency: [String: Double] = [:]
    var defaultLatency = 0.1

    /// What the client's control interface lists when asked. `nil`: the caller never answers.
    var connections: [ClientConnection]?
    var proxies: [String: ClientProxy] = [
        "Tokyo 01": ClientProxy(name: "Tokyo 01", type: "Trojan"),
        "Proxy": ClientProxy(name: "Proxy", type: "Selector", now: "Tokyo 01", members: ["Tokyo 01", "DIRECT"]),
    ]
    var connectionsLatency = 0.05

    private(set) var timeline: [(at: Timestamp, action: ExitFollowAction)] = []
    /// Every step: when, whether its input allowed requests, whether a check was under way after
    /// it, and what it returned.
    private(set) var steps: [(at: Timestamp, allowed: Bool, checking: Bool, actions: [ExitFollowAction])] = []
    private(set) var checkStarts: [Timestamp] = []
    private(set) var checkEnds: [Timestamp] = []
    private(set) var wakeAt: Timestamp?
    private var deliveries: [(at: Timestamp, order: Int, event: ExitFollowEvent)] = []
    private var deliveryCount = 0

    init(seed: UInt64 = 0x5EED, persisted: ExitFollowPersisted = ExitFollowPersisted()) {
        state = ExitFollowState(seed: seed, persisted: persisted)
    }

    // MARK: Driving the machine

    func send(_ event: ExitFollowEvent) {
        let input = ExitFollowInput(now: now, pathClear: pathClear, client: client, catalog: ExitFollowSim.catalog)
        let wasChecking = state.isChecking
        let produced = ExitFollow.step(&state, config: config, input: input, event: event)
        steps.append((now, ExitFollow.requestsAllowed(pathClear: pathClear, client: client), state.isChecking, produced))
        if !wasChecking && state.isChecking { checkStarts.append(now) }
        if wasChecking && !state.isChecking { checkEnds.append(now) }
        wakeAt = nil
        for action in produced {
            timeline.append((now, action))
            switch action {
            case .request(let request):
                deliver(reply(to: request), for: request)
            case .readClientConnections:
                if let list = connections { schedule(.clientConnections(list, proxies: proxies), at: now + connectionsLatency) }
            case .wake(let at):
                wakeAt = at
            default:
                break
            }
        }
    }

    /// Moves the clock forward, delivering answers when they are due and ticking when asked to.
    func advance(_ seconds: Double) {
        let end = now + seconds
        var rounds = 0
        while true {
            rounds += 1
            precondition(rounds < 200_000, "the machine keeps asking to be woken at once")
            var next = end
            if let wake = wakeAt, wake < next { next = wake }
            if let first = deliveries.map(\.at).min(), first < next { next = first }
            now = max(now, next)

            let due = deliveries.filter { $0.at <= now }.sorted { ($0.at, $0.order) < ($1.at, $1.order) }
            if !due.isEmpty {
                deliveries.removeAll { $0.at <= now }
                for item in due { send(item.event) }
                continue
            }
            if let wake = wakeAt, wake <= now {
                send(.tick)
                continue
            }
            if now >= end { break }
        }
    }

    /// Runs until the next check has ended (or ten minutes have passed without one).
    func runCheck() {
        let ended = checkEnds.count
        var waited = 0.0
        while checkEnds.count == ended, waited < 600 {
            advance(1)
            waited += 1
        }
    }

    func clear() {
        timeline = []
        steps = []
        checkStarts = []
        checkEnds = []
    }

    // MARK: Reading results

    var actions: [ExitFollowAction] { timeline.map(\.action) }

    var sent: [(at: Timestamp, request: SyncRequest)] {
        timeline.compactMap { if case .request(let request) = $0.action { return ($0.at, request) } else { return nil } }
    }

    var asked: [String] { sent.map(\.request.endpoint) }
    var lookups: [String] { asked.filter { ["geojs", "ipinfo", "ipwho", "freeipapi"].contains($0) } }

    var proposals: [ExitProposal] {
        actions.compactMap { if case .propose(let proposal) = $0 { return proposal } else { return nil } }
    }

    var statuses: [ExitFollowStatus] {
        actions.compactMap { if case .status(let status) = $0 { return status } else { return nil } }
    }

    func time(of status: ExitFollowStatus) -> Timestamp? {
        timeline.first { $0.action == .status(status) }?.at
    }

    var connectionReads: Int { actions.filter { $0 == .readClientConnections }.count }
    var persistCount: Int { actions.filter { $0 == .persist }.count }

    // MARK: The simulated services and client

    private func endpoint(_ id: String) -> SyncEndpoint? {
        config.endpoints.first { $0.id == id }
    }

    private func reply(to request: SyncRequest) -> Reply {
        if var queue = queued[request.endpoint], !queue.isEmpty {
            let next = queue.removeFirst()
            queued[request.endpoint] = queue
            if let next = next { return next }
        } else if let fixed = replies[request.endpoint] {
            return fixed
        }
        guard let endpoint = endpoint(request.endpoint) else { return .failure(.noRoute) }
        switch endpoint.decoder.role {
        case .echo:
            guard let address = exitSeenBy[endpoint.id] ?? exit else { return .failure(.noRoute) }
            return .body(ExitFollowSim.echoBody(endpoint.decoder, address))
        case .zone:
            guard exit != nil else { return .failure(.noRoute) }
            guard let zone = zones[endpoint.id] else { return .failure(.http(500)) }
            return .body(ExitFollowSim.zoneBody(endpoint.decoder, about: ExitFollowSim.subject(of: request, endpoint), zone: zone,
                                                asn: asnSeenBy[endpoint.id] ?? asn, country: countrySeenBy[endpoint.id] ?? country))
        case .zoneList:
            return .failure(.http(500))
        }
    }

    private func deliver(_ reply: Reply, for request: SyncRequest) {
        let result: SyncAnswer
        switch reply {
        case .silence: return
        case .body(let text): result = .body(Data(text.utf8))
        case .failure(let failure): result = .failure(failure)
        }
        schedule(.answer(requestID: request.id, result: result), at: now + (latency[request.endpoint] ?? defaultLatency))
    }

    private func schedule(_ event: ExitFollowEvent, at time: Timestamp) {
        deliveryCount += 1
        deliveries.append((time, deliveryCount, event))
    }

    /// The address a geolocation request asks about: what stands in the URL where the endpoint has `{ip}`.
    static func subject(of request: SyncRequest, _ endpoint: SyncEndpoint) -> String {
        let parts = endpoint.url.components(separatedBy: SyncEndpoint.addressPlaceholder)
        guard parts.count == 2, request.url.hasPrefix(parts[0]), request.url.hasSuffix(parts[1]) else { return "" }
        return String(request.url.dropFirst(parts[0].count).dropLast(parts[1].count))
    }

    // Bodies in the recorded formats, with the values a test sets.

    static func echoBody(_ decoder: DecoderKind, _ address: String) -> String {
        switch decoder {
        case .cloudflareTrace:
            return "fl=464f180\nh=www.cloudflare.com\nip=\(address)\nts=1795859118.000\nvisit_scheme=https\nuag=curl/8.7.1\ncolo=SJC\nsliver=none\nhttp=http/1.1\nloc=US\ntls=TLSv1.3\nsni=plaintext\nwarp=off\ngateway=off\nrbi=off\nkex=X25519MLKEM768\n"
        case .jsonIP:
            return "{\"ip\":\"\(address)\"}"
        default:
            return address + "\n"
        }
    }

    static func zoneBody(_ decoder: DecoderKind, about address: String, zone: String, asn: Int?, country: String?) -> String {
        switch decoder {
        case .ipinfo:
            let org = asn.map { "  \"org\": \"AS\($0) Example Net\",\n" } ?? ""
            let code = country.map { "  \"country\": \"\($0)\",\n" } ?? ""
            return "{\n  \"ip\": \"\(address)\",\n  \"city\": \"Anytown\",\n\(code)\(org)  \"timezone\": \"\(zone)\"\n}"
        case .ipwhois:
            let connection = asn.map { "\"connection\": {\"asn\": \($0), \"org\": \"Example Net\"}, " } ?? ""
            let code = country.map { "\"country_code\": \"\($0)\", " } ?? ""
            return "{\"ip\": \"\(address)\", \"success\": true, \(code)\(connection)\"timezone\": {\"id\": \"\(zone)\", \"utc\": \"+00:00\"}}"
        default:
            let number = asn.map { "\"asn\":\($0)," } ?? ""
            let code = country.map { "\"country_code\":\"\($0)\"," } ?? ""
            let escaped = zone.replacingOccurrences(of: "/", with: "\\/")
            return "{\"accuracy\":20,\(number)\(code)\"ip\":\"\(address)\",\"timezone\":\"\(escaped)\"}\n"
        }
    }

    // The client, as `ClientProbe.observe` reports it.

    static func observed(_ mode: ClientMode, node: String? = "Tokyo 01", endsDirect: Bool = false,
                         tun: Bool? = true) -> ClientObservation {
        ClientObservation(running: ["clash-verge-rev"],
                          status: .read(ClientState(mode: mode, tunEnabled: tun, globalNode: node, globalEndsDirect: endsDirect),
                                        core: .mihomo, clientID: "clash-verge-rev", source: .socket))
    }

    static func connection(to host: String, through chains: [String]) -> ClientConnection {
        ClientConnection(host: host, destinationIP: nil, chains: chains, rule: "Match", rulePayload: nil, process: "zonecloak")
    }
}

/// A small deterministic generator for the random histories.
private struct ExitFollowDice {
    var state: UInt64

    mutating func below(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }

    mutating func pick<Item>(_ items: [Item]) -> Item { items[below(items.count)] }
}

// Where each rule of exit following is exercised:
//
//   gate        zero requests while the path is not clear  testADayWithTheVPNOffSendsNothing
//               ... or the client says not global          testADayWithTheClientOutOfGlobalModeSendsNothing,
//                                                          testOnlyAClientThatSaysTrafficLeavesDirectlyStopsAClearPath
//               closing mid-check                          testWhenRequestsStopMidCheckNothingMoreIsAskedOrProposed
//               every history                              testWhateverHappensNothingIsAskedWhileRequestsAreStopped
//   schedule    interval and seeded jitter                 testChecksFollowEachOtherAtTheIntervalSpreadByTheSeed,
//                                                          testTheSpreadComesFromTheSeedAloneAndCoversTheRange
//               settle after network change / wake / start testAfterANetworkChangeOrAWakeNothingIsAskedForTenQuietSeconds,
//                                                          testANetworkChangeAbandonsTheCheckUnderWay,
//                                                          testANewExitIsRecheckedThenLocatedByTwoServicesAndProposed
//               manual check at once                       testAManualCheckGoesOutAtOnceEvenWhileTheNetworkSettles,
//                                                          testAManualCheckDuringACheckIsAnsweredByIt, testManualChecksKeepTheirDistance,
//                                                          testAManualCheckWaitingForItsTurnWaitsForTheNetworkAfterAChange
//   echo        same address: no geolocation               testTheSameExitAgainIsDoneAfterOneEcho
//               new address: unconfirmed at once           testANewExitIsUnconfirmedFromItsFirstEchoUntilItIsLocated
//               IPv4 only                                  testAnEchoThatReportsAnAddressOfTheOtherFamilyDoesNotCount
//               recheck                                    testAnExitThatMovesBeforeItsRecheckIsNotLocated
//   locate      two of N                                   testANewExitIsRecheckedThenLocatedByTwoServicesAndProposed,
//                                                          testADisagreementIsSettledByTheNextService,
//                                                          testWithoutTwoAgreeingServicesNothingIsLocated,
//                                                          testAServiceThatFailsIsReplacedAtOnce,
//                                                          testWithFewerThanTwoServicesNobodyIsToldTheAddress,
//                                                          testOneServiceListedTwiceCannotAgreeWithItself
//               canonical names, unusable answers          testAnswersUnderTwoNamesOfOneZoneAgreeInThisMacsSpelling,
//                                                          testAZoneKeepsOneSpellingWhicheverNameTheServicesUse,
//                                                          testAnAnswerAboutAnotherAddressOrAnUnknownZoneDoesNotCount
//               proposal contents                          testTheProposalCarriesOnlyWhatTheAgreeingServicesShare,
//                                                          testTheCountryIsReadFromTheRecordedFields
//               undecided addresses                        testWithoutTwoAgreeingServicesNothingIsLocated,
//                                                          testAManualCheckLooksUpAnUndecidedAddressAgain
//   evidence    DIRECT / node / not listed / no client     testAnEchoThatLeftThroughDIRECTMakesTheExitDirect,
//                                                          testAnEchoThroughANodeIsProposedAsSuch,
//                                                          testAnEchoTheClientDoesNotListIsUnverified,
//                                                          testWithoutAReadableClientTheEvidenceIsUnverified,
//               a list that is late or never comes         testAListThatComesAfterTheWaitIsStillTakenWhileTheCheckLasts,
//                                                          testAListThatNeverComesOrComesAfterTheCheckLeavesTheEvidenceUnverified
//   follow      unstable                                   testAZoneThatFlipsWithinMinutesIsUnstableUntilSeenTwiceInARow,
//                                                          testRegionsThatKeepAlternatingStayUnstable,
//                                                          testAZoneChangeAfterAQuietSpellIsFollowedAtOnce
//               stopped following                          testASecondRegionChangeWithinAnHourStopsFollowing,
//                                                          testRegionChangesMoreThanAnHourApartAreAllFollowed,
//                                                          testStoppedFollowingSurvivesARestartOfTheAgent,
//                                                          testAManualCheckResumesFollowing,
//                                                          testAManualCheckWhileFollowingForgivesNoRegionChange
//   failures    cooling, timeouts, all failing             testAnEndpointThatRefusesIsLeftAloneForAnHour,
//                                                          testAGeolocationServiceThatRateLimitsIsLeftAloneToo,
//                                                          testATimeoutCoolsNothingAndTheEndpointIsAskedAgainNextTime,
//                                                          testWhenEveryEchoEndpointFailsTheCheckHasFailed
//   lock        ExitState                                  testTheLockReadsAFailedCheckAsAnUnconfirmedExit
//   privacy                                                testNothingPrintableShowsTheAddressZoneCountryOrNodes,
//                                                          testThePersistedPartHoldsNoAddressOrZone
//   robustness  clock, durations, decoding                 testAClockSetBackDoesNotLeaveTheMachineWaiting,
//                                                          testZeroDurationsDoNotMakeTheMachineSpin,
//                                                          testTheDefaultsAreTheDesignsAndMissingFieldsTakeThem
final class ExitFollowTests: XCTestCase {

    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"
    private let newYork = "America/New_York"
    private let firstExit = "203.0.113.7"
    private let secondExit = "198.51.100.23"
    private let thirdExit = "192.0.2.44"
    private let echoHost = "ipv4.icanhazip.com"

    private let ipv4Echoes = ["icanhazip-v4", "amazon", "akamai", "ipify", "cloudflare-v4-literal", "cloudflare-trace"]

    /// A machine that has located its first exit (203.0.113.7, Tokyo) and proposed it. The record
    /// starts afresh after that.
    private func runningSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertEqual(sim.proposals.count, 1)
        sim.clear()
        return sim
    }

    /// Moves the simulated exit to another address in `zone`, as a switch to another node does.
    private func move(_ sim: ExitFollowSim, to address: String, zone: String, country: String) {
        sim.exit = address
        for service in sim.zones.keys { sim.zones[service] = zone }
        sim.country = country
    }

    /// A machine that followed Tokyo, then London, and stopped following when the exit went on
    /// to New York within the hour. The exit stays in New York.
    private func stoppedSim() -> ExitFollowSim {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        move(sim, to: thirdExit, zone: newYork, country: "US")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        sim.advance(60)
        sim.clear()
        return sim
    }

    // MARK: The gate

    func testADayWithTheVPNOffSendsNothing() {
        let sim = ExitFollowSim()
        sim.pathClear = false
        // Whatever the caller sends in a day: ticks, network changes, a wake, manual checks.
        for minute in 0..<(24 * 60) {
            if minute % 120 == 0 { sim.send(.networkChanged) }
            if minute == 480 { sim.send(.woke) }
            if minute % 180 == 90 { sim.send(.manualCheck) }
            sim.send(.tick)
            sim.advance(60)
        }
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.connectionReads, 0)
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        XCTAssertEqual(sim.state.exitState, .unconfirmed)
        XCTAssertNil(sim.wakeAt, "nothing to wait for while the VPN is off")

        // The same machine asks as soon as the VPN is up and the path has settled.
        let up = sim.now
        sim.pathClear = true
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.sent.first?.at, up + 10)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testADayWithTheClientOutOfGlobalModeSendsNothing() {
        let outOfGlobal = [ExitFollowSim.observed(.rule), ExitFollowSim.observed(.direct),
                           ExitFollowSim.observed(.global, node: nil, endsDirect: true)]
        for client in outOfGlobal {
            let sim = ExitFollowSim()
            sim.client = client
            sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])]
            for minute in 0..<(24 * 60) {
                if minute % 120 == 0 { sim.send(.networkChanged) }
                if minute % 180 == 90 { sim.send(.manualCheck) }
                sim.send(.tick)
                sim.advance(60)
            }
            XCTAssertTrue(sim.sent.isEmpty, "\(String(describing: client.status))")
            XCTAssertEqual(sim.connectionReads, 0)
            XCTAssertEqual(sim.state.status, .unconfirmed)

            // Back in global mode, through a node: checked once the path has settled.
            sim.client = ExitFollowSim.observed(.global)
            sim.send(.tick)
            sim.advance(30)
            XCTAssertEqual(sim.proposals.map(\.evidence), [.throughNode])
        }
    }

    func testOnlyAClientThatSaysTrafficLeavesDirectlyStopsAClearPath() {
        let allowed = ExitFollow.requestsAllowed
        XCTAssertFalse(allowed(false, nil))
        XCTAssertFalse(allowed(false, ExitFollowSim.observed(.global)))
        XCTAssertTrue(allowed(true, nil))
        XCTAssertTrue(allowed(true, ExitFollowSim.observed(.global)))
        XCTAssertFalse(allowed(true, ExitFollowSim.observed(.rule)))
        XCTAssertFalse(allowed(true, ExitFollowSim.observed(.direct)))
        XCTAssertFalse(allowed(true, ExitFollowSim.observed(.global, node: nil, endsDirect: true)))
        // A client that answers without saying global mode stops requests too: its rules may send
        // the echo out directly (ExitFollowReviewTests). One that cannot be read leaves the
        // decision to the path.
        XCTAssertFalse(allowed(true, ExitFollowSim.observed(.unknown)))
        for status in [ClientObservation.Status.locked, .noInterface, .conflicting] {
            XCTAssertTrue(allowed(true, ClientObservation(running: ["stash"], status: status)))
        }
        // TUN being off is the lock's to judge (and the path's): the measurement itself is sound.
        XCTAssertTrue(allowed(true, ExitFollowSim.observed(.global, tun: false)))
    }

    func testWhenRequestsStopMidCheckNothingMoreIsAskedOrProposed() {
        let stops: [(String, (ExitFollowSim) -> Void)] = [
            ("the path", { $0.pathClear = false }),
            ("rule mode", { $0.client = ExitFollowSim.observed(.rule) }),
        ]
        for (name, stop) in stops {
            // While the recheck is waited for.
            let sim = runningSim()
            move(sim, to: secondExit, zone: tokyo, country: "JP")
            while sim.state.check?.phase != .recheckWait { sim.advance(0.5) }
            stop(sim)
            sim.send(.tick)
            sim.advance(600)
            XCTAssertEqual(sim.asked, ["icanhazip-v4"], name)
            XCTAssertTrue(sim.proposals.isEmpty, name)
            XCTAssertEqual(sim.state.status, .unconfirmed, name)

            // While the services are being asked: their answers arrive and are not taken.
            let late = runningSim()
            move(late, to: secondExit, zone: tokyo, country: "JP")
            late.latency["geojs"] = 5
            late.latency["ipinfo"] = 5
            while !late.asked.contains("geojs") { late.advance(0.5) }
            stop(late)
            late.send(.tick)
            late.advance(600)
            XCTAssertEqual(late.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"], name)
            XCTAssertTrue(late.proposals.isEmpty, name)
            XCTAssertEqual(late.state.status, .unconfirmed, name)
        }
    }

    func testWhateverHappensNothingIsAskedWhileRequestsAreStopped() {
        let addresses = [firstExit, secondExit, thirdExit]
        let zoneNames = [tokyo, london, newYork, "Asia/Kolkata", "Europe/Paris"]
        let clients: [ClientObservation?] = [nil, ExitFollowSim.observed(.global), ExitFollowSim.observed(.rule),
                                             ExitFollowSim.observed(.direct), ExitFollowSim.observed(.global, endsDirect: true),
                                             ClientObservation(running: [], status: .locked)]
        let failures: [ExitFollowSim.Reply] = [.failure(.http(403)), .failure(.http(429)), .failure(.http(500)),
                                               .failure(.timeout), .failure(.noRoute), .silence, .body("<html>")]
        let endpoints = ipv4Echoes + ["geojs", "ipinfo", "ipwho"]
        var proposals = 0

        for seed in UInt64(1)...40 {
            var dice = ExitFollowDice(state: seed)
            let sim = ExitFollowSim(seed: seed)
            for _ in 0..<300 {
                switch dice.below(13) {
                case 0: sim.pathClear.toggle(); sim.send(.tick)
                case 1: sim.client = dice.pick(clients); sim.send(.tick)
                case 2: sim.send(.networkChanged)
                case 3: sim.send(.woke)
                case 4: sim.send(.manualCheck)
                case 5: sim.exit = dice.pick(addresses)
                case 6:
                    let service = dice.pick(["geojs", "ipinfo", "ipwho"])
                    sim.zones[service] = dice.pick(zoneNames)
                case 7:
                    let endpoint = dice.pick(endpoints)
                    sim.replies[endpoint] = dice.pick(failures)
                case 8: sim.replies = [:]
                case 9:
                    sim.connections = dice.pick([nil, [ExitFollowSim.connection(to: echoHost, through: ["DIRECT"])],
                                                 [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])], []])
                case 10:
                    let endpoint = dice.pick(endpoints)
                    sim.latency[endpoint] = Double(dice.below(120)) / 10
                default: sim.advance(Double(dice.below(400)))
                }
            }
            proposals += sim.proposals.count
            for step in sim.steps {
                if !step.allowed {
                    XCTAssertFalse(step.actions.contains { if case .request = $0 { return true } else { return false } },
                                   "seed \(seed): a request while requests are stopped")
                    XCTAssertFalse(step.actions.contains(.readClientConnections), "seed \(seed)")
                    XCTAssertFalse(step.actions.contains { if case .propose = $0 { return true } else { return false } },
                                   "seed \(seed): a proposal while requests are stopped")
                    XCTAssertFalse(step.checking, "seed \(seed): a check survived requests being stopped")
                }
                var wake: Timestamp?
                for case .wake(let at) in step.actions { wake = at }
                if let wake = wake {
                    XCTAssertGreaterThanOrEqual(wake, step.at, "seed \(seed): a wake in the past")
                    XCTAssertEqual(step.actions.last, .wake(at: wake), "seed \(seed): the wake comes last")
                }
                if step.actions.contains(.persist) {
                    XCTAssertEqual(step.actions.first, .persist, "seed \(seed): persist comes first")
                }
                // A check never stalls: while one is under way, the machine always has a time to be woken.
                if step.checking { XCTAssertNotNil(wake, "seed \(seed): a check without a wake") }
            }
            for proposal in sim.proposals {
                XCTAssertNotNil(ExitFollowSim.catalog.validate(proposal.zone), "seed \(seed): a zone this Mac does not have")
            }
        }
        XCTAssertGreaterThan(proposals, 0, "the histories do reach proposals")
    }

    // MARK: The schedule

    func testChecksFollowEachOtherAtTheIntervalSpreadByTheSeed() {
        func gaps(seed: UInt64) -> [Double] {
            let sim = ExitFollowSim(seed: seed)
            sim.send(.tick)
            sim.advance(6 * 3600)
            XCTAssertEqual(sim.proposals.count, 1)
            XCTAssertEqual(Set(sim.asked.dropFirst(4)), ["icanhazip-v4"], "one echo a check once the exit is known")
            // From the end of each check to the start of the next.
            return zip(sim.checkEnds, sim.checkStarts.dropFirst()).map { $1 - $0 }
        }
        let schedule = gaps(seed: 1)
        XCTAssertGreaterThan(schedule.count, 150)
        for (index, gap) in schedule.enumerated() {
            XCTAssertEqual(gap, 90 + ExitFollow.jitter(seed: 1, check: index + 1, range: 30), accuracy: 1e-5)
            XCTAssertTrue(gap >= 60 && gap <= 120, "\(gap)")
        }
        XCTAssertGreaterThan(Set(schedule.map { Int($0) }).count, 30, "spread, not a fixed beat")
        let mean = schedule.reduce(0, +) / Double(schedule.count)
        XCTAssertEqual(mean, 90, accuracy: 5)
        XCTAssertEqual(gaps(seed: 1), schedule, "the same seed, the same schedule")
        XCTAssertNotEqual(gaps(seed: 2), schedule)
    }

    func testTheSpreadComesFromTheSeedAloneAndCoversTheRange() {
        // SplitMix64: its first output for the seed 0 is 0xE220A8397B1DCDAF on every platform.
        XCTAssertEqual(ExitFollow.jitter(seed: 0, check: 1, range: 30),
                       (Double(UInt64(0xE220_A839_7B1D_CDAF) >> 11) / 9_007_199_254_740_992 * 2 - 1) * 30)
        let values = (1...2000).map { ExitFollow.jitter(seed: 42, check: $0, range: 30) }
        XCTAssertTrue(values.allSatisfy { $0 >= -30 && $0 < 30 })
        XCTAssertLessThan(values.min() ?? 0, -29)
        XCTAssertGreaterThan(values.max() ?? 0, 29)
        XCTAssertEqual((1...2000).map { ExitFollow.jitter(seed: 42, check: $0, range: 30) }, values)
        XCTAssertNotEqual((1...2000).map { ExitFollow.jitter(seed: 43, check: $0, range: 30) }, values)
        XCTAssertEqual(ExitFollow.jitter(seed: 42, check: 7, range: 0), 0)
    }

    func testAfterANetworkChangeOrAWakeNothingIsAskedForTenQuietSeconds() {
        for event in [ExitFollowEvent.networkChanged, .woke] {
            let sim = runningSim()
            let first = sim.now
            sim.send(event)
            // What was confirmed before is not known to hold any more.
            XCTAssertEqual(sim.state.status, .unconfirmed, "\(event)")
            XCTAssertEqual(sim.statuses, [.unconfirmed], "\(event)")
            sim.advance(6)
            sim.send(event)
            sim.advance(9.9)
            XCTAssertTrue(sim.sent.isEmpty, "\(event): every event starts the quiet time again")
            sim.advance(1)
            XCTAssertEqual(sim.sent.first?.at, first + 16, "\(event)")
            // The same exit as before: one echo confirms it again.
            XCTAssertEqual(sim.asked, ["icanhazip-v4"], "\(event)")
            XCTAssertEqual(sim.state.status, .confirmed(tokyo), "\(event)")
            XCTAssertTrue(sim.proposals.isEmpty, "\(event)")
        }
    }

    func testANetworkChangeAbandonsTheCheckUnderWay() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: tokyo, country: "JP")
        sim.latency["geojs"] = 5
        sim.latency["ipinfo"] = 5
        while !sim.asked.contains("geojs") { sim.advance(0.5) }
        let changed = sim.now
        sim.send(.networkChanged)
        XCTAssertFalse(sim.state.isChecking)
        sim.advance(9)
        // The answers about the abandoned check arrived and were not taken.
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        XCTAssertEqual(sim.asked.count, 4)
        // A fresh check after the quiet time measures the exit again from the start.
        sim.advance(20)
        XCTAssertEqual(sim.sent[4].at, changed + 10)
        XCTAssertEqual(Array(sim.asked.dropFirst(4)), ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress(secondExit)])
    }

    func testAManualCheckGoesOutAtOnceEvenWhileTheNetworkSettles() {
        let sim = runningSim()
        sim.advance(20)
        sim.send(.manualCheck)
        XCTAssertEqual(sim.sent.map(\.at), [sim.now], "not at the next interval: now")
        sim.advance(10)
        sim.send(.networkChanged)
        sim.advance(2)
        sim.clear()
        sim.send(.manualCheck)
        XCTAssertEqual(sim.sent.map(\.at), [sim.now], "not after the quiet time: now")
        sim.advance(1)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testAManualCheckDuringACheckIsAnsweredByIt() {
        let sim = runningSim()
        sim.advance(20)
        sim.send(.manualCheck)
        sim.send(.manualCheck)
        sim.advance(0.05)
        sim.send(.manualCheck)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.checkStarts.count, 1)
    }

    func testManualChecksKeepTheirDistance() {
        let sim = runningSim()
        sim.advance(20)
        let start = sim.now
        for _ in 0..<20 {
            sim.send(.manualCheck)
            sim.advance(0.5)
        }
        // A caller that asks twice a second gets a check every five seconds at most.
        XCTAssertEqual(sim.checkStarts.count, 2)
        XCTAssertEqual(sim.checkStarts[1] - sim.checkStarts[0], 5 + 0.1, accuracy: 1e-6)
        XCTAssertEqual(sim.checkStarts[0], start)
    }

    func testAManualCheckWaitingForItsTurnWaitsForTheNetworkAfterAChange() {
        let sim = runningSim()
        let start = sim.now
        sim.send(.manualCheck)
        sim.advance(1)
        // Within five seconds of that check: this one waits its turn...
        sim.send(.manualCheck)
        sim.advance(1)
        // ...and the network changes meanwhile: the check after the quiet time answers it.
        sim.send(.networkChanged)
        sim.advance(20)
        XCTAssertEqual(sim.checkStarts, [start, start + 12])
    }

    // MARK: Echo and recheck

    func testANewExitIsRecheckedThenLocatedByTwoServicesAndProposed() throws {
        let sim = ExitFollowSim()
        let start = sim.now
        sim.send(.tick)
        XCTAssertTrue(sim.sent.isEmpty, "the path is given time to settle first")
        sim.advance(30)

        // The echo, the recheck from the same endpoint, then two services about the address.
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        XCTAssertEqual(sim.sent.map(\.request.url), [
            "https://ipv4.icanhazip.com/", "https://ipv4.icanhazip.com/",
            "https://get.geojs.io/v1/ip/geo/203.0.113.7.json", "https://ipinfo.io/203.0.113.7/json",
        ])
        XCTAssertEqual(sim.sent.map(\.request.id), [1, 2, 3, 4])
        XCTAssertTrue(sim.sent.allSatisfy { $0.request.family == .ipv4 && $0.request.deadline == $0.at + 8 })
        XCTAssertEqual(sim.sent[0].at, start + 10)
        XCTAssertEqual(sim.sent[1].at - sim.sent[0].at, 0.1 + 2.5, accuracy: 1e-6, "2.5 s after the echo answered")
        XCTAssertEqual(sim.sent[2].at, sim.sent[1].at + 0.1, accuracy: 1e-6)

        let proposal = try XCTUnwrap(sim.proposals.first)
        XCTAssertEqual(sim.proposals.count, 1)
        XCTAssertEqual(proposal.ip, IPAddress(firstExit))
        XCTAssertEqual(proposal.zone, tokyo)
        XCTAssertEqual(proposal.asn, 64510)
        XCTAssertEqual(proposal.country, "JP")
        XCTAssertEqual(proposal.evidence, .unverified)
        XCTAssertEqual(sim.statuses, [.confirmed(tokyo)])
        XCTAssertEqual(sim.state.exitState, .confirmed(tokyo))
        XCTAssertFalse(sim.state.isChecking)
        XCTAssertEqual(sim.persistCount, 0, "nothing worth writing down happened")
    }

    func testTheSameExitAgainIsDoneAfterOneEcho() {
        let sim = runningSim()
        for _ in 0..<5 { sim.runCheck() }
        XCTAssertEqual(sim.asked, Array(repeating: "icanhazip-v4", count: 5), "no recheck, no geolocation")
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertTrue(sim.statuses.isEmpty, "the status stays confirmed throughout")
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testANewExitIsUnconfirmedFromItsFirstEchoUntilItIsLocated() throws {
        let sim = runningSim()
        move(sim, to: secondExit, zone: tokyo, country: "JP")
        sim.runCheck()
        // The new address alone stops the machine vouching for the zone: the protected apps
        // freeze before anything else is asked. Located in the same zone, it is confirmed again.
        XCTAssertEqual(sim.statuses, [.unconfirmed, .confirmed(tokyo)])
        let unconfirmed = try XCTUnwrap(sim.time(of: .unconfirmed))
        XCTAssertEqual(unconfirmed, sim.sent[0].at + 0.1, accuracy: 1e-6, "when the echo answered")
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        // The helper is told about a new address even in the same zone: only it can tell home.
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress(secondExit)])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testAnExitThatMovesBeforeItsRecheckIsNotLocated() throws {
        let sim = runningSim()
        sim.queued["icanhazip-v4"] = [.body(secondExit + "\n"), .body(thirdExit + "\n")]
        sim.runCheck()
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4"], "nobody is asked where a moving exit is")
        XCTAssertEqual(sim.state.status, .failed(.exitMoved))
        XCTAssertEqual(sim.state.exitState, .unconfirmed)
        XCTAssertTrue(sim.proposals.isEmpty)
        // Tried again 30 s later rather than after a whole interval: the protected apps are frozen meanwhile.
        let failed = try XCTUnwrap(sim.checkEnds.last)
        sim.runCheck()
        XCTAssertEqual(try XCTUnwrap(sim.checkStarts.last) - failed, 30, accuracy: 1e-6)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    // MARK: Locating

    func testADisagreementIsSettledByTheNextService() {
        let sim = ExitFollowSim()
        sim.zones = ["geojs": london, "ipinfo": tokyo, "ipwho": tokyo]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testWithoutTwoAgreeingServicesNothingIsLocated() {
        let sim = ExitFollowSim()
        sim.zones = ["geojs": london, "ipinfo": tokyo, "ipwho": newYork]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"])
        XCTAssertFalse(sim.asked.contains("freeipapi"), "a list of a country's zones decides nothing")
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        XCTAssertEqual(sim.state.exitState, .unconfirmed)

        // Their databases will not agree a minute later: the address is not looked up again for an hour...
        sim.clear()
        sim.advance(3000)
        XCTAssertGreaterThan(sim.checkStarts.count, 20)
        XCTAssertEqual(Set(sim.asked), ["icanhazip-v4"])
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        // ...and then it is.
        sim.clear()
        sim.advance(700)
        XCTAssertEqual(Array(sim.lookups.prefix(3)), ["geojs", "ipinfo", "ipwho"])
    }

    func testAManualCheckLooksUpAnUndecidedAddressAgain() {
        let sim = ExitFollowSim()
        sim.zones = ["geojs": london, "ipinfo": tokyo, "ipwho": newYork]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        sim.zones = ["geojs": tokyo, "ipinfo": tokyo, "ipwho": tokyo]
        sim.clear()
        sim.send(.manualCheck)
        sim.advance(10)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testAServiceThatFailsIsReplacedAtOnce() {
        let sim = ExitFollowSim()
        sim.replies["geojs"] = .failure(.http(500))
        sim.latency["ipinfo"] = 1
        sim.send(.tick)
        sim.advance(30)
        let lookups = sim.sent.filter { ["geojs", "ipinfo", "ipwho"].contains($0.request.endpoint) }
        XCTAssertEqual(lookups.map(\.request.endpoint), ["geojs", "ipinfo", "ipwho"])
        // When geojs fails, not when ipinfo answers: alone, ipinfo could never make a pair.
        XCTAssertEqual(lookups[2].at, lookups[0].at + 0.1, accuracy: 1e-6)
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty, "a 500 cools nothing")
    }

    func testWithFewerThanTwoServicesNobodyIsToldTheAddress() {
        var persisted = ExitFollowPersisted()
        persisted.cooldowns = ["ipinfo": 1_800_000_000 + 1800, "ipwho": 1_800_000_000 + 1800]
        let sim = ExitFollowSim(persisted: persisted)
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4"])
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        XCTAssertTrue(sim.proposals.isEmpty)
        // Nobody disagreed: the address is looked up as soon as two services can be asked again.
        sim.advance(1900)
        XCTAssertEqual(Array(sim.lookups.prefix(2)), ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testOneServiceListedTwiceCannotAgreeWithItself() {
        let sim = ExitFollowSim()
        // The same service under a second name, first in the list: its two entries would agree.
        let again = SyncEndpoint(id: "geojs-again", url: "https://get.geojs.io/v1/ip/geo/{ip}.json", decoder: .geojs, family: .ipv4)
        sim.config.endpoints.insert(again, at: 1)
        sim.zones = ["geojs-again": london, "geojs": london, "ipinfo": tokyo, "ipwho": tokyo]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(Array(sim.asked.dropFirst(2)), ["geojs-again", "ipinfo", "ipwho"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testAnswersUnderTwoNamesOfOneZoneAgreeInThisMacsSpelling() {
        let sim = ExitFollowSim()
        sim.zones = ["geojs": "Asia/Kolkata", "ipinfo": "Asia/Calcutta", "ipwho": "Asia/Kolkata"]
        sim.country = "IN"
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), ["Asia/Calcutta"])
        XCTAssertEqual(sim.state.status, .confirmed("Asia/Calcutta"))
    }

    func testAnAnswerAboutAnotherAddressOrAnUnknownZoneDoesNotCount() {
        let sim = ExitFollowSim()
        sim.replies["geojs"] = .body(ExitFollowSim.zoneBody(.geojs, about: "198.51.100.99", zone: tokyo, asn: 64510, country: "JP"))
        sim.zones["ipinfo"] = "Asia/Atlantis"
        sim.send(.tick)
        sim.advance(30)
        // With geojs and ipinfo out, ipwho alone could make no pair: the check ends without waiting for it.
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"])
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        XCTAssertTrue(sim.proposals.isEmpty)
        // No two services disagreed, so nothing holds the address back: the next check looks it up.
        sim.replies = [:]
        sim.zones["ipinfo"] = tokyo
        sim.clear()
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testAZoneKeepsOneSpellingWhicheverNameTheServicesUse() {
        let sim = ExitFollowSim()
        sim.zones = ["geojs": "Europe/Kyiv", "ipinfo": "Europe/Kiev", "ipwho": "Europe/Kiev"]
        sim.latency["geojs"] = 1
        sim.country = "UA"
        sim.send(.tick)
        sim.advance(30)
        // ipinfo answered first; the name is that of the agreeing service first in the list.
        XCTAssertEqual(sim.proposals.map(\.zone), ["Europe/Kyiv"])
        // A new address the services now all call Europe/Kiev is the same zone, under the same name.
        sim.exit = secondExit
        sim.zones = ["geojs": "Europe/Kiev", "ipinfo": "Europe/Kiev", "ipwho": "Europe/Kiev"]
        sim.clear()
        sim.runCheck()
        XCTAssertEqual(sim.proposals.map(\.zone), ["Europe/Kyiv"])
        XCTAssertEqual(sim.state.status, .confirmed("Europe/Kyiv"))
        XCTAssertEqual(sim.statuses, [.unconfirmed, .confirmed("Europe/Kyiv")])
    }

    func testAnEchoThatReportsAnAddressOfTheOtherFamilyDoesNotCount() {
        let sim = ExitFollowSim()
        sim.exitSeenBy = ["icanhazip-v4": "2001:db8::7"]
        sim.send(.tick)
        sim.advance(30)
        // Asked over IPv4, an echo that reports an IPv6 address has not answered the question.
        XCTAssertEqual(Array(sim.asked.prefix(3)), ["icanhazip-v4", "amazon", "amazon"])
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress(firstExit)])
    }

    func testTheProposalCarriesOnlyWhatTheAgreeingServicesShare() {
        let differentNetworks = ExitFollowSim()
        differentNetworks.asnSeenBy = ["ipinfo": 64511]
        differentNetworks.send(.tick)
        differentNetworks.advance(30)
        XCTAssertNil(differentNetworks.proposals.first?.asn)
        XCTAssertEqual(differentNetworks.proposals.first?.country, "JP")

        let differentCountries = ExitFollowSim()
        differentCountries.countrySeenBy = ["geojs": "KR"]
        differentCountries.send(.tick)
        differentCountries.advance(30)
        XCTAssertNil(differentCountries.proposals.first?.country)
        XCTAssertEqual(differentCountries.proposals.first?.asn, 64510)

        let nothingSaid = ExitFollowSim()
        nothingSaid.asn = nil
        nothingSaid.country = nil
        nothingSaid.send(.tick)
        nothingSaid.advance(30)
        XCTAssertEqual(nothingSaid.proposals.map(\.zone), [tokyo])
        XCTAssertNil(nothingSaid.proposals.first?.asn)
        XCTAssertNil(nothingSaid.proposals.first?.country)
    }

    func testTheCountryIsReadFromTheRecordedFields() {
        XCTAssertEqual(ExitFollow.country(.geojs, Data(Recorded.geojs.utf8)), "US")
        XCTAssertEqual(ExitFollow.country(.ipinfo, Data(Recorded.ipinfo.utf8)), "US")
        XCTAssertEqual(ExitFollow.country(.ipwhois, Data(Recorded.ipwho.utf8)), "US")
        // Not the name of the country (geojs and ipwho.is also send "country": "United States").
        XCTAssertNil(ExitFollow.country(.ipinfo, Data(#"{"country": "United States"}"#.utf8)))
        XCTAssertNil(ExitFollow.country(.geojs, Data(#"{"country_code": "us"}"#.utf8)))
        XCTAssertNil(ExitFollow.country(.geojs, Data(#"{"country_code": "USA"}"#.utf8)))
        XCTAssertNil(ExitFollow.country(.geojs, Data(#"{"country_code": 1}"#.utf8)))
        XCTAssertNil(ExitFollow.country(.freeipapi, Data(Recorded.freeipapi.utf8)))
        XCTAssertNil(ExitFollow.country(.plainAddress, Data(Recorded.amazon.utf8)))
    }

    // MARK: The client's evidence

    func testAnEchoThatLeftThroughDIRECTMakesTheExitDirect() {
        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.global)
        sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["DIRECT"])]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"], "no recheck, and nobody is told this network's own address")
        XCTAssertEqual(sim.connectionReads, 1)
        XCTAssertEqual(sim.state.status, .direct)
        XCTAssertEqual(sim.state.exitState, .direct)
        XCTAssertTrue(sim.proposals.isEmpty)

        // Through a node at the next check, the exit is located and proposed.
        sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])]
        sim.runCheck()
        XCTAssertEqual(sim.proposals.map(\.evidence), [.throughNode])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testAnEchoThroughANodeIsProposedAsSuch() {
        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.global)
        sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"]),
                           ExitFollowSim.connection(to: "updates.example", through: ["DIRECT"])]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.connectionReads, 1)
        XCTAssertEqual(sim.proposals.map(\.evidence), [.throughNode])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testAnEchoTheClientDoesNotListIsUnverified() {
        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.global)
        sim.connections = [ExitFollowSim.connection(to: "updates.example", through: ["DIRECT"])]
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.connectionReads, 1)
        XCTAssertEqual(sim.proposals.map(\.evidence), [.unverified])
        // The list came at once, so nothing waited for the rest of the evidence time.
        XCTAssertEqual(sim.sent[1].at - sim.sent[0].at, 0.1 + 2.5, accuracy: 1e-6)
    }

    func testWithoutAReadableClientTheEvidenceIsUnverified() {
        let unreadable: [ClientObservation?] = [nil, ClientObservation(running: ["stash"], status: .locked),
                                                ClientObservation(running: [], status: .noInterface),
                                                ClientObservation(running: ["clash-party", "flclash"], status: .conflicting)]
        for client in unreadable {
            let sim = ExitFollowSim()
            sim.client = client
            sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["DIRECT"])]
            sim.send(.tick)
            sim.advance(30)
            XCTAssertEqual(sim.connectionReads, 0)
            XCTAssertEqual(sim.proposals.map(\.evidence), [.unverified])
        }
    }

    func testAListThatNeverComesOrComesAfterTheCheckLeavesTheEvidenceUnverified() throws {
        // The caller never answers: the check goes on after two seconds, the recheck on time.
        let silent = ExitFollowSim()
        silent.client = ExitFollowSim.observed(.global)
        silent.send(.tick)
        silent.advance(30)
        XCTAssertEqual(silent.connectionReads, 1)
        XCTAssertEqual(silent.proposals.map(\.evidence), [.unverified])
        XCTAssertEqual(silent.sent[1].at - silent.sent[0].at, 0.1 + 2.5, accuracy: 1e-6)

        // The caller answers once the check is over: too late to change anything.
        let late = ExitFollowSim()
        late.client = ExitFollowSim.observed(.global)
        late.connections = [ExitFollowSim.connection(to: echoHost, through: ["DIRECT"])]
        late.connectionsLatency = 3
        late.send(.tick)
        late.advance(30)
        XCTAssertEqual(late.proposals.map(\.evidence), [.unverified])
        XCTAssertEqual(late.state.status, .confirmed(tokyo))

        // The same address again waits for the list too, and no longer than the two seconds.
        late.clear()
        late.runCheck()
        XCTAssertEqual(late.asked, ["icanhazip-v4"])
        XCTAssertEqual(try XCTUnwrap(late.checkEnds.last) - (late.sent.first?.at ?? 0), 0.1 + 2, accuracy: 1e-6)
        XCTAssertEqual(late.state.status, .confirmed(tokyo))
    }

    func testAListThatComesAfterTheWaitIsStillTakenWhileTheCheckLasts() {
        /// A first check whose connection list comes `latency` seconds after the echo answered.
        func checked(through chains: [String], listedAfter latency: Double) -> ExitFollowSim {
            let sim = ExitFollowSim()
            sim.client = ExitFollowSim.observed(.global)
            sim.connections = [ExitFollowSim.connection(to: echoHost, through: chains)]
            sim.connectionsLatency = latency
            sim.send(.tick)
            sim.advance(30)
            return sim
        }
        // DIRECT, while the recheck is waited for: the check ends there, and nobody is told the address.
        let beforeRecheck = checked(through: ["DIRECT"], listedAfter: 2.3)
        XCTAssertEqual(beforeRecheck.asked, ["icanhazip-v4"])
        XCTAssertEqual(beforeRecheck.state.status, .direct)

        // DIRECT, while the services are being asked: nothing is proposed from their answers.
        let whileLocating = checked(through: ["DIRECT"], listedAfter: 2.65)
        XCTAssertEqual(whileLocating.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        XCTAssertTrue(whileLocating.proposals.isEmpty)
        XCTAssertEqual(whileLocating.state.status, .direct)

        // Through a node, while the services are being asked: the proposal says so.
        let throughNode = checked(through: ["Tokyo 01", "Proxy"], listedAfter: 2.65)
        XCTAssertEqual(throughNode.proposals.map(\.evidence), [.throughNode])

        // A second list, which the connection has left by then, takes nothing back.
        let twice = ExitFollowSim()
        twice.client = ExitFollowSim.observed(.global)
        twice.connections = [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])]
        twice.send(.tick)
        twice.advance(11)
        XCTAssertEqual(twice.state.check?.phase, .recheckWait)
        twice.send(.clientConnections([], proxies: twice.proxies))
        twice.advance(20)
        XCTAssertEqual(twice.proposals.map(\.evidence), [.throughNode])
    }

    // MARK: Following

    func testAZoneThatFlipsWithinMinutesIsUnstableUntilSeenTwiceInARow() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .unstable)
        XCTAssertEqual(sim.state.exitState, .unstable)
        XCTAssertTrue(sim.proposals.isEmpty, "a zone seen once after another is not followed")
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(london))
        XCTAssertEqual(sim.proposals.map(\.zone), [london])
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress(secondExit)])
        XCTAssertEqual(sim.proposals.map(\.country), ["GB"])
        XCTAssertEqual(sim.statuses, [.unconfirmed, .unstable, .confirmed(london)])
        // The second sighting was of the same address: no lookup.
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
    }

    func testRegionsThatKeepAlternatingStayUnstable() {
        let sim = runningSim()
        for round in 0..<6 {
            if round % 2 == 0 {
                move(sim, to: secondExit, zone: london, country: "GB")
            } else {
                move(sim, to: firstExit, zone: tokyo, country: "JP")
            }
            sim.runCheck()
            XCTAssertEqual(sim.state.status, .unstable, "round \(round)")
        }
        XCTAssertTrue(sim.proposals.isEmpty)
        XCTAssertFalse(sim.state.persisted.stoppedFollowing, "unstable is not a change of the followed zone")
    }

    func testAZoneChangeAfterAQuietSpellIsFollowedAtOnce() {
        let sim = runningSim()
        // The VPN is off for a quarter of an hour, and comes back with an exit in London.
        sim.pathClear = false
        sim.send(.tick)
        XCTAssertEqual(sim.state.status, .unconfirmed, "with the VPN off, the exit is not known any more")
        sim.advance(900)
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.pathClear = true
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.state.status, .confirmed(london))
        XCTAssertEqual(sim.proposals.map(\.zone), [london])
        XCTAssertFalse(sim.statuses.contains(.unstable))
    }

    func testASecondRegionChangeWithinAnHourStopsFollowing() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.proposals.map(\.zone), [london], "the first change is followed")
        move(sim, to: thirdExit, zone: newYork, country: "US")
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .unstable)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        XCTAssertEqual(sim.state.exitState, .stoppedFollowing)
        XCTAssertEqual(sim.proposals.map(\.zone), [london], "the second is not")
        XCTAssertTrue(sim.state.persisted.stoppedFollowing)
        XCTAssertGreaterThan(sim.persistCount, 0)

        // Nothing is asked any more, whatever happens, until the user asks for a check; or, since
        // 0.4.0, until the hour is over after which following resumes by itself
        // (FollowResumeAgentTests).
        sim.clear()
        sim.send(.networkChanged)
        sim.advance(1500)
        sim.send(.woke)
        sim.advance(1500)
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        XCTAssertTrue(sim.statuses.isEmpty)
    }

    func testRegionChangesMoreThanAnHourApartAreAllFollowed() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        sim.advance(3600)
        move(sim, to: thirdExit, zone: newYork, country: "US")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.proposals.map(\.zone), [london, newYork])
        XCTAssertEqual(sim.state.status, .confirmed(newYork))
        XCTAssertFalse(sim.state.persisted.stoppedFollowing)
    }

    func testAManualCheckWhileFollowingForgivesNoRegionChange() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.proposals.map(\.zone), [london])
        // A check asked for while following is only a check: the next change within the hour
        // still stops following.
        sim.send(.manualCheck)
        sim.advance(10)
        move(sim, to: thirdExit, zone: newYork, country: "US")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        XCTAssertEqual(sim.proposals.map(\.zone), [london])
    }

    func testStoppedFollowingSurvivesARestartOfTheAgent() throws {
        let stopped = stoppedSim()
        let file = try JSONEncoder().encode(stopped.state.persisted)
        let restarted = ExitFollowSim(persisted: try JSONDecoder().decode(ExitFollowPersisted.self, from: file))
        XCTAssertEqual(restarted.state.status, .stoppedFollowing)
        restarted.send(.tick)
        restarted.advance(3600)
        XCTAssertTrue(restarted.sent.isEmpty)
        XCTAssertEqual(restarted.state.status, .stoppedFollowing)
    }

    func testAManualCheckResumesFollowing() {
        let sim = stoppedSim()
        sim.send(.manualCheck)
        XCTAssertEqual(sim.sent.map(\.at), [sim.now], "the check goes out at once")
        XCTAssertFalse(sim.state.persisted.stoppedFollowing)
        sim.advance(10)
        // The exit has stayed in New York: followed now, and the earlier changes no longer count.
        XCTAssertEqual(sim.state.status, .confirmed(newYork))
        XCTAssertEqual(sim.proposals.map(\.zone), [newYork])
        XCTAssertEqual(sim.statuses, [.unconfirmed, .confirmed(newYork)])
        XCTAssertGreaterThan(sim.persistCount, 0)
    }

    // MARK: Failures

    func testAnEndpointThatRefusesIsLeftAloneForAnHour() {
        for status in [403, 429] {
            let sim = runningSim()
            sim.replies["icanhazip-v4"] = .failure(.http(status))
            sim.runCheck()
            XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon"], "\(status): the next endpoint answers the same check")
            XCTAssertEqual(sim.state.status, .confirmed(tokyo))
            XCTAssertEqual(sim.state.persisted.cooldowns["icanhazip-v4"].map { $0 - (sim.sent.first?.at ?? 0) } ?? 0,
                           0.1 + 3600, accuracy: 1e-6)
            XCTAssertEqual(sim.persistCount, 1)
            sim.replies = [:]
            sim.clear()
            sim.advance(3400)
            XCTAssertFalse(sim.asked.isEmpty)
            XCTAssertEqual(Set(sim.asked), ["amazon"], "\(status)")
            sim.clear()
            sim.advance(400)
            XCTAssertEqual(sim.asked.last, "icanhazip-v4", "\(status): asked again after the hour")
            XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
        }
    }

    func testAGeolocationServiceThatRateLimitsIsLeftAloneToo() {
        let sim = ExitFollowSim()
        sim.replies["geojs"] = .failure(.http(429))
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"])
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
        XCTAssertNotNil(sim.state.persisted.cooldowns["geojs"])
        // The next new exit is located without it.
        move(sim, to: secondExit, zone: tokyo, country: "JP")
        sim.clear()
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["ipinfo", "ipwho"])
    }

    func testATimeoutCoolsNothingAndTheEndpointIsAskedAgainNextTime() {
        let sim = runningSim()
        sim.queued["icanhazip-v4"] = [.silence]
        sim.runCheck()
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon"])
        XCTAssertEqual(sim.sent[1].at - sim.sent[0].at, 8, accuracy: 1e-6, "the next endpoint when the first times out")
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.clear()
        sim.runCheck()
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
    }

    func testWhenEveryEchoEndpointFailsTheCheckHasFailed() throws {
        let sim = runningSim()
        sim.exit = nil
        sim.runCheck()
        // Each IPv4 echo endpoint once; IPv6 has no part in a check.
        XCTAssertEqual(sim.asked, ipv4Echoes)
        XCTAssertEqual(sim.state.status, .failed(.unreachable))
        XCTAssertEqual(sim.state.exitState, .unconfirmed, "the lock treats the exit as unconfirmed")
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
        // Tried again 30 s later.
        let failed = try XCTUnwrap(sim.checkEnds.last)
        sim.exit = firstExit
        sim.runCheck()
        XCTAssertEqual(try XCTUnwrap(sim.checkStarts.last) - failed, 30, accuracy: 1e-6)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    // MARK: What the lock sees

    func testTheLockReadsAFailedCheckAsAnUnconfirmedExit() {
        XCTAssertEqual(ExitFollowStatus.unconfirmed.exitState, .unconfirmed)
        XCTAssertEqual(ExitFollowStatus.confirmed(tokyo).exitState, .confirmed(tokyo))
        XCTAssertEqual(ExitFollowStatus.direct.exitState, .direct)
        XCTAssertEqual(ExitFollowStatus.unstable.exitState, .unstable)
        XCTAssertEqual(ExitFollowStatus.stoppedFollowing.exitState, .stoppedFollowing)
        for failure in ExitFollowStatus.Failure.allCases {
            XCTAssertEqual(ExitFollowStatus.failed(failure).exitState, .unconfirmed)
        }
        XCTAssertEqual(ExitFollowState(seed: 1).exitState, .unconfirmed)
    }

    // MARK: Privacy

    func testNothingPrintableShowsTheAddressZoneCountryOrNodes() throws {
        let sim = ExitFollowSim()
        sim.client = ExitFollowSim.observed(.global, node: "Tokyo 01")
        sim.connections = [ExitFollowSim.connection(to: echoHost, through: ["Tokyo 01", "Proxy"])]
        sim.send(.tick)
        sim.advance(30)
        let proposal = try XCTUnwrap(sim.proposals.first)
        XCTAssertEqual(proposal.evidence, .throughNode)

        var texts: [String] = []
        func record<Value>(_ value: Value) {
            texts.append(String(describing: value))
            texts.append(String(reflecting: value))
            var dumped = ""
            dump(value, to: &dumped)
            texts.append(dumped)
        }
        record(sim.state)
        record(proposal)
        record(sim.state.status)
        record(ExitFollowStatus.confirmed(tokyo))
        record(ExitFollowInput(now: sim.now, pathClear: true, client: sim.client, catalog: ExitFollowSim.catalog))
        for action in sim.actions { record(action) }
        record(ExitFollowEvent.answer(requestID: 3, result: .body(Data(ExitFollowSim.zoneBody(.geojs, about: firstExit, zone: tokyo,
                                                                                                 asn: 64510, country: "JP").utf8))))
        record(ExitFollowEvent.clientConnections(sim.connections ?? [], proxies: sim.proxies))
        XCTAssertGreaterThan(texts.count, 30)
        // "203.0." stands for the whole address and for its truncated form ("203.0.x.x") alike;
        // a timestamp has one dot at most.
        for text in texts {
            for secret in ["203.0.", "Tokyo", "Asia/", "JP", "64510", "Proxy", "icanhazip.com"] {
                XCTAssertFalse(text.contains(secret), "\(secret) in: \(text)")
            }
        }
        // What the proposal is for has to come out somewhere: by name, to the helper.
        XCTAssertEqual(proposal.ip.fullText, firstExit)
    }

    func testThePersistedPartHoldsNoAddressOrZone() throws {
        let sim = stoppedSim()
        sim.replies["icanhazip-v4"] = .failure(.http(429))
        sim.send(.manualCheck)
        sim.advance(30)
        XCTAssertFalse(sim.state.persisted.cooldowns.isEmpty)
        let json = String(decoding: try JSONEncoder().encode(sim.state.persisted), as: UTF8.self)
        for secret in ["203.0.", "198.51.", "192.0.", "Tokyo", "London", "New_York", "Asia", "Europe", "America"] {
            XCTAssertFalse(json.contains(secret), "\(secret) in \(json)")
        }
        XCTAssertEqual(try JSONDecoder().decode(ExitFollowPersisted.self, from: Data(json.utf8)), sim.state.persisted)
        // A file from another version, lacking fields, reads with the defaults.
        XCTAssertEqual(try JSONDecoder().decode(ExitFollowPersisted.self, from: Data("{}".utf8)), ExitFollowPersisted())
        // Everything else stays in memory: neither the state nor a proposal can be encoded at all.
        XCTAssertFalse((sim.state as Any) is Encodable)
        XCTAssertFalse((sim.proposals.first as Any) is Encodable)
    }

    // MARK: Robustness

    func testAClockSetBackDoesNotLeaveTheMachineWaiting() throws {
        let sim = runningSim()
        sim.replies["icanhazip-v4"] = .failure(.http(403))
        sim.runCheck()
        sim.replies = [:]
        // The clock is set back by a day.
        sim.now -= 86_400
        sim.send(.tick)
        let wake = try XCTUnwrap(sim.wakeAt)
        XCTAssertLessThanOrEqual(wake - sim.now, 120)
        XCTAssertTrue(sim.state.persisted.cooldowns.values.allSatisfy { $0 <= sim.now + 3600 })
        sim.clear()
        sim.advance(3700)
        XCTAssertTrue(sim.asked.contains("icanhazip-v4"), "the cool-down ends an hour after the new time at the latest")
    }

    func testZeroDurationsDoNotMakeTheMachineSpin() throws {
        let sim = ExitFollowSim()
        let zero = """
        {"interval": 0, "jitter": 0, "settleDelay": 0, "recheckDelay": 0, "evidenceWait": 0, "requestTimeout": 0,
         "endpointCooldown": 0, "retryDelay": 0, "unstableWindow": 0, "regionChangeWindow": 0, "undecidedHold": 0,
         "minimumGap": 0}
        """
        sim.config.timing = try JSONDecoder().decode(ExitFollowTiming.self, from: Data(zero.utf8))
        sim.client = ExitFollowSim.observed(.global)
        sim.queued["icanhazip-v4"] = [nil, nil, .silence]
        sim.send(.tick)
        sim.advance(120)
        // At most a check a second, and still checks.
        XCTAssertGreaterThan(sim.checkStarts.count, 10)
        XCTAssertLessThanOrEqual(sim.checkStarts.count, 121)
        XCTAssertEqual(sim.proposals.map(\.zone), [tokyo])
    }

    func testTheDefaultsAreTheDesignsAndMissingFieldsTakeThem() throws {
        let timing = ExitFollowTiming()
        XCTAssertEqual(timing.interval, 90)
        XCTAssertEqual(timing.jitter, 30)
        XCTAssertEqual(timing.settleDelay, 10)
        XCTAssertEqual(timing.recheckDelay, 2.5)
        XCTAssertEqual(timing.endpointCooldown, 3600)
        XCTAssertEqual(timing.unstableWindow, 600)
        XCTAssertEqual(timing.regionChangeWindow, 3600)
        XCTAssertEqual(ExitFollow.regionChangesAllowed, 1)
        XCTAssertEqual(ExitFollowConfig().endpoints, SyncEndpoint.defaults)

        let partial = try JSONDecoder().decode(ExitFollowTiming.self, from: Data(#"{"interval": 120}"#.utf8))
        var expected = ExitFollowTiming()
        expected.interval = 120
        XCTAssertEqual(partial, expected)

        let config = try JSONDecoder().decode(ExitFollowConfig.self, from: Data("""
        {"endpoints": [{"id": "x", "url": "https://x.example/", "decoder": "plainAddress", "family": "ipv4"},
                       {"id": "y", "url": "https://y.example/", "decoder": "fromALaterVersion", "family": "ipv4"}]}
        """.utf8))
        XCTAssertEqual(config.endpoints.map(\.id), ["x"], "an entry this version cannot read is skipped")
        XCTAssertEqual(config.timing, ExitFollowTiming())
        let roundTrip = try JSONDecoder().decode(ExitFollowConfig.self, from: try JSONEncoder().encode(ExitFollowConfig()))
        XCTAssertEqual(roundTrip, ExitFollowConfig())
    }
}
