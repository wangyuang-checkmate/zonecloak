import XCTest
@testable import ZCCore

/// A scripted network and a fake clock around `Sync.step`.
///
/// It answers the machine's requests the way the recorded services do, with whatever exit
/// address, zones and failures a test sets, and delivers each answer after its latency. It sends
/// `.tick` at the time the machine asked to be woken in its latest step and at no other time, so
/// a deadline the machine forgets to ask for is not kept here either.
final class SyncSim {
    enum Reply {
        case body(String)
        case failure(SyncFailure)
        /// No answer at all: the machine's own deadline has to deal with it.
        case silence
    }

    static let salt = "c2FsdC1mb3ItdGVzdHMtb25seQ"

    /// The one place the tests build a catalog. The zones are spelled as a Mac lists them.
    static let catalog = ZoneCatalog(names: [
        "America/Los_Angeles", "America/New_York", "Asia/Shanghai", "Asia/Tokyo", "Europe/London",
        "Europe/Kiev", "Europe/Kyiv", "Asia/Calcutta", "Asia/Kolkata", "Pacific/Honolulu",
    ])

    var state = SyncState()
    var config = SyncConfig()
    var now: Timestamp = 1_800_000_000
    var realZone: ZoneID = "Asia/Shanghai"
    var managedAppRunning = false

    // The network. Addresses are from the documentation ranges, network numbers from 64496-64511.
    /// What IPv4 echo endpoints see. `nil`: there is no network at all.
    var exit: String? = "203.0.113.7"
    /// What IPv6 echo endpoints see. `nil`: this network has no IPv6.
    var exitV6: String?
    /// Echo endpoints that see another address than the rest (traffic split by destination).
    var exitSeenBy: [String: String] = [:]
    /// The zone each single-zone service reports. A service without an entry answers 500.
    var zones: [String: String] = ["geojs": "America/Los_Angeles", "ipinfo": "America/Los_Angeles", "ipwho": "America/Los_Angeles"]
    /// The country's zones as the list service reports them. `nil`: it answers 500.
    var listZones: [String]? = ["America/Los_Angeles", "America/New_York", "Pacific/Honolulu"]
    var asn: Int? = 64510
    /// Services whose database gives another network number than the rest.
    var asnSeenBy: [String: Int] = [:]
    /// A fixed reply of an endpoint, in place of the simulated one.
    var replies: [String: Reply] = [:]
    /// Replies for the next calls of an endpoint, one each; `nil` stands for the simulated reply.
    var queued: [String: [Reply?]] = [:]
    var latency: [String: Double] = [:]
    var defaultLatency = 0.1
    /// Deliver every answer a second time a little later, as a transport with a retry bug would.
    var duplicateAnswers = false

    private(set) var timeline: [(at: Timestamp, step: Int, action: SyncAction)] = []
    private var stepCount = 0
    private(set) var sent: [(at: Timestamp, request: SyncRequest)] = []
    /// What the most recent step returned.
    private(set) var lastStep: [SyncAction] = []
    private(set) var wakeAt: Timestamp?
    private var deliveries: [(at: Timestamp, order: Int, event: SyncEvent)] = []
    private var deliveryCount = 0

    // MARK: Driving the machine

    func send(_ event: SyncEvent) {
        let input = SyncInput(now: now, realZone: realZone, managedAppRunning: managedAppRunning, catalog: SyncSim.catalog)
        let produced = Sync.step(&state, config: config, input: input, event: event)
        lastStep = produced
        wakeAt = nil
        stepCount += 1
        for action in produced {
            timeline.append((now, stepCount, action))
            switch action {
            case .request(let request):
                sent.append((now, request))
                deliver(reply(to: request), for: request)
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

    /// Records the current network as the home network, the way the wizard does.
    func recordHome() {
        send(.recordHome(salt: SyncSim.salt))
        advance(30)
    }

    func clear() {
        timeline = []
        sent = []
    }

    // MARK: Reading results

    var actions: [SyncAction] { timeline.map(\.action) }
    var asked: [String] { sent.map(\.request.endpoint) }

    var commits: [ZoneID] {
        actions.compactMap { if case .commit(let zone) = $0 { return zone } else { return nil } }
    }

    var finished: [(at: Timestamp, outcome: SyncOutcome)] {
        timeline.compactMap { if case .finished(let outcome) = $0.action { return ($0.at, outcome) } else { return nil } }
    }

    var outcomes: [SyncOutcome] { finished.map(\.outcome) }

    var logs: [String] {
        actions.compactMap { if case .log(let line) = $0 { return line } else { return nil } }
    }

    var exitChecks: [Bool] {
        actions.compactMap { if case .exitChecked(_, let confirmed) = $0 { return confirmed } else { return nil } }
    }

    var persistCount: Int { actions.filter { $0 == .persist }.count }

    // MARK: The simulated services

    private func endpoint(_ id: String) -> SyncEndpoint? {
        if id == Sync.referenceEndpointID, let site = config.referenceSite {
            return SyncEndpoint(id: id, url: site, decoder: .cloudflareTrace, family: .ipv4)
        }
        return config.endpoints.first { $0.id == id }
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
            let seen = exitSeenBy[endpoint.id] ?? (endpoint.family == .ipv4 ? exit : exitV6)
            guard let address = seen else { return .failure(.noRoute) }
            return .body(SyncSim.echoBody(endpoint.decoder, address))
        case .zone:
            guard exit != nil else { return .failure(.noRoute) }
            guard let zone = zones[endpoint.id] else { return .failure(.http(500)) }
            return .body(SyncSim.zoneBody(endpoint.decoder, about: SyncSim.subject(of: request, endpoint), zone: zone,
                                          asn: asnSeenBy[endpoint.id] ?? asn))
        case .zoneList:
            guard exit != nil else { return .failure(.noRoute) }
            guard let list = listZones else { return .failure(.http(500)) }
            return .body(SyncSim.listBody(about: SyncSim.subject(of: request, endpoint), zones: list,
                                          asn: asnSeenBy[endpoint.id] ?? asn))
        }
    }

    private func deliver(_ reply: Reply, for request: SyncRequest) {
        let result: SyncAnswer
        switch reply {
        case .silence: return
        case .body(let text): result = .body(Data(text.utf8))
        case .failure(let failure): result = .failure(failure)
        }
        let at = now + (latency[request.endpoint] ?? defaultLatency)
        deliveryCount += 1
        deliveries.append((at, deliveryCount, .answer(requestID: request.id, result: result)))
        if duplicateAnswers {
            deliveryCount += 1
            deliveries.append((at + 0.05, deliveryCount, .answer(requestID: request.id, result: result)))
        }
    }

    /// The address a geolocation request asks about: what stands in the URL where the endpoint has `{ip}`.
    static func subject(of request: SyncRequest, _ endpoint: SyncEndpoint) -> String {
        let parts = endpoint.url.components(separatedBy: SyncEndpoint.addressPlaceholder)
        guard parts.count == 2, request.url.hasPrefix(parts[0]), request.url.hasSuffix(parts[1]) else { return "" }
        return String(request.url.dropFirst(parts[0].count).dropLast(parts[1].count))
    }

    // Bodies in the recorded formats (see `Recorded` in DecodersTests.swift), with the values a test sets.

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

    static func zoneBody(_ decoder: DecoderKind, about address: String, zone: String, asn: Int?) -> String {
        switch decoder {
        case .ipinfo:
            let org = asn.map { "  \"org\": \"AS\($0) Example Net\",\n" } ?? ""
            return "{\n  \"ip\": \"\(address)\",\n  \"city\": \"Anytown\",\n\(org)  \"timezone\": \"\(zone)\"\n}"
        case .ipwhois:
            let connection = asn.map { "\"connection\": {\"asn\": \($0), \"org\": \"Example Net\"}, " } ?? ""
            return "{\"ip\": \"\(address)\", \"success\": true, \(connection)\"timezone\": {\"id\": \"\(zone)\", \"utc\": \"+00:00\"}}"
        default:
            let number = asn.map { "\"asn\":\($0)," } ?? ""
            let escaped = zone.replacingOccurrences(of: "/", with: "\\/")
            return "{\"accuracy\":20,\(number)\"ip\":\"\(address)\",\"timezone\":\"\(escaped)\"}\n"
        }
    }

    static func listBody(about address: String, zones: [String], asn: Int?) -> String {
        let names = zones.map { "\"" + $0.replacingOccurrences(of: "/", with: "\\/") + "\"" }.joined(separator: ",")
        let number = asn.map { ",\"asn\":\"\($0)\"" } ?? ""
        return "{\"ipVersion\":4,\"ipAddress\":\"\(address)\",\"timeZones\":[\(names)]\(number)}"
    }
}

/// A small deterministic generator: the same sequences on every run and on every platform.
struct Dice {
    var state: UInt64

    mutating func below(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(bound))
    }

    mutating func pick<Item>(_ items: [Item]) -> Item { items[below(items.count)] }

    mutating func chance(_ hits: Int, in total: Int) -> Bool { below(total) < hits }
}

// Where each part of the design (section 11, "exit sync") is exercised:
//
//   triggers: settle after path change / wake      testNothingIsAskedUntilTheNetworkHasBeenQuiet..., testEveryPathChangeRestarts...
//             manual                               testAManualSyncDoesNotWaitForTheNetworkToSettle, testAManualSyncDuringARun...
//             the tool launches an app             testAnAppLaunchStartsARunInTheBackground
//             polling while a managed app runs     testPollingHappensOnlyWhileAManagedAppIsRunning
//             15 s between runs                    testRunsAreAtLeastFifteenSecondsApart
//   step 1    echo, home prefix, unchanged, split  testANewExitIsCommitted, testTheHomePrefixEndsTheRunBeforeAnyGeolocation,
//                                                  testAnUnchangedExitEndsTheRunAfterOneRequest, testTwoExitsAreSplitRouting
//             reference site                       testTheReferenceSiteReplacesTheFirstEcho...
//   step 2    IPv6                                 testIPv6LeavingFromHomeIsABypass, testNoIPv6AtAllIsNormal, ...
//   step 3    recheck                              testAnExitThatChangesDuringTheRunIsUnstableAndRetried, testTheRecheck...,
//                                                  testTheRetryWaitsForTheNetworkToSettle
//   step 4    geolocation                          testTwoOfThreeAgreeInEveryArrivalOrder, testDisagreementIsUncertain,
//                                                  testFewerThanTwoUsableAnswersIsUncertain, testTheListServiceCanContradict...
//   step 5    home determination                   testRecordingTheHomeNetwork..., testWithoutAFingerprintTheRealZoneIsHome,
//                                                  testWithAFingerprintTheSameZoneAndNetworkIsHome, ...OtherNetworkIsCommitted,
//                                                  testInTheRealZoneEveryNetworkNumberIsHeardBeforeACommit,
//                                                  testInTheHomeNetworkTheDisguiseStaysAndPollingStops
//   step 6    commit                               testANewExitIsCommitted, testActionsMapToEngineEvents,
//                                                  testTheEngineTakesTheCommittedZone
//   failures  keep the zone, cool-down, unavailable testOfflineKeepsThePreviousZone, testRefusedEndpointsAreLeftAloneForAnHour,
//                                                  testTooFewGeolocationServices..., testNoPathYieldsTheRealZone
//   privacy                                        testThePersistedPartHoldsNoAddress, testLogsAndStatusNeverShowAWholeAddress
//   requests  ids, deadlines, stale answers        testARequestWithoutAnAnswerTimesOut, testStaleAnswersAreIgnored
//   exit check for keep-warm                       testAnExitCheckIsAnsweredByAFreshRun, ...
final class SyncTests: XCTestCase {

    private let losAngeles = "America/Los_Angeles"
    private let homeAddress = "192.0.2.44"
    private let homeAddressV6 = "2001:db8:aaaa:1::10"
    private let homeNetwork = 64500
    private let otherExit = "198.51.100.23"

    /// A machine that has recorded the home network (192.0.2.0/24, 2001:db8:aaaa::/48, AS64500,
    /// in the real zone) and is idle again. The network is left as it was at home.
    private func simAtHome(withIPv6: Bool = true) -> SyncSim {
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.exitV6 = withIPv6 ? homeAddressV6 : nil
        sim.asn = homeNetwork
        for service in sim.zones.keys { sim.zones[service] = sim.realZone }
        sim.listZones = [sim.realZone]
        sim.recordHome()
        XCTAssertTrue(sim.state.hasHomeFingerprint)
        sim.clear()
        return sim
    }

    /// Switches the simulated network to a VPN exit in Los Angeles.
    private func connectVPN(_ sim: SyncSim, exit: String = "203.0.113.7", v6: String? = nil) {
        sim.exit = exit
        sim.exitV6 = v6
        sim.asn = 64510
        for service in sim.zones.keys { sim.zones[service] = losAngeles }
        sim.listZones = [losAngeles, "America/New_York"]
    }

    private func isGeolocation(_ id: String) -> Bool {
        ["geojs", "ipinfo", "ipwho", "freeipapi"].contains(id)
    }

    // MARK: The whole run

    func testANewExitIsCommitted() {
        let sim = SyncSim()
        let start = sim.now
        sim.send(.pathChanged)
        XCTAssertTrue(sim.sent.isEmpty)
        sim.advance(30)

        // Step 1: one echo, then a second one from another operator. Step 3: the first one again.
        // Step 4: the three single-zone services and the list service, about the exit address.
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "icanhazip-v4", "geojs", "ipinfo", "ipwho", "freeipapi"])
        XCTAssertEqual(sim.sent.map(\.request.id), Array(1...7))
        XCTAssertEqual(sim.sent.map(\.request.url), [
            "https://ipv4.icanhazip.com/", "https://checkip.amazonaws.com/", "https://ipv4.icanhazip.com/",
            "https://get.geojs.io/v1/ip/geo/203.0.113.7.json", "https://ipinfo.io/203.0.113.7/json",
            "https://ipwho.is/203.0.113.7", "https://free.freeipapi.com/api/json/203.0.113.7",
        ])
        XCTAssertTrue(sim.sent.allSatisfy { $0.request.family == .ipv4 })
        XCTAssertTrue(sim.sent.allSatisfy { $0.request.deadline == $0.at + 8 })
        XCTAssertEqual(sim.sent[0].at, start + 10)
        // The recheck goes out 2.5 s after the first echo was answered.
        XCTAssertEqual(sim.sent[2].at - sim.sent[0].at, 0.1 + 2.5, accuracy: 1e-6)

        // Step 6.
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(sim.state.status?.outcome, .committed(losAngeles))
        XCTAssertFalse(sim.state.isRunning)
        XCTAssertNil(sim.state.status?.outcome.attention)
        // Nothing about the persisted part changed, so nothing was written.
        XCTAssertEqual(sim.persistCount, 0)
        XCTAssertEqual(sim.state.persisted, SyncPersisted())
    }

    func testActionsMapToEngineEvents() {
        XCTAssertEqual(SyncAction.commit("Asia/Tokyo").engineEvent, .syncCommitted("Asia/Tokyo"))
        XCTAssertEqual(SyncAction.exitChecked(bundleID: "com.example.app", confirmed: true).engineEvent,
                       .exitChecked(bundleID: "com.example.app", confirmed: true))
        XCTAssertNil(SyncAction.persist.engineEvent)
        XCTAssertNil(SyncAction.finished(.homeNetwork).engineEvent)
        XCTAssertNil(SyncAction.wake(at: 1).engineEvent)

        // A whole run tells the engine exactly one thing: the zone.
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(10)
        XCTAssertEqual(sim.actions.compactMap(\.engineEvent), [.syncCommitted(losAngeles)])
    }

    func testTheEngineTakesTheCommittedZone() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(10)

        // Step 6 ends here: the zone is handed over, and what happens to running apps is the engine's business.
        var engine = EngineState()
        var config = Config(manualZone: "Asia/Tokyo")
        config.syncEnabled = true
        let world = World(now: sim.now, systemZone: sim.realZone)
        for event in sim.actions.compactMap(\.engineEvent) {
            _ = Planner.step(&engine, config: config, world: world, event: event)
        }
        XCTAssertEqual(engine.syncedZone, losAngeles)
        XCTAssertEqual(Planner.activeZone(engine, config, world), losAngeles)
    }

    // MARK: Triggers

    func testNothingIsAskedUntilTheNetworkHasBeenQuietForTenSeconds() {
        for event in [SyncEvent.pathChanged, .woke, .toolStarted] {
            let sim = SyncSim()
            let start = sim.now
            sim.send(event)
            XCTAssertEqual(sim.wakeAt, start + 10)
            sim.advance(9.99)
            XCTAssertTrue(sim.sent.isEmpty, "\(event)")
            sim.advance(20)
            XCTAssertEqual(sim.sent.first?.at, start + 10, "\(event)")
            XCTAssertEqual(sim.outcomes, [.committed(losAngeles)], "\(event)")
        }
    }

    func testEveryPathChangeRestartsTheSettleDelay() {
        let sim = SyncSim()
        let start = sim.now
        sim.send(.pathChanged)
        sim.advance(6)
        sim.send(.pathChanged)
        sim.advance(6)
        sim.send(.woke)
        sim.advance(9.5)
        // 21.5 s after the first event, but only 9.5 s after the last one.
        XCTAssertTrue(sim.sent.isEmpty)
        sim.advance(10)
        XCTAssertEqual(sim.sent.first?.at, start + 22)
        // The three events stood for one run.
        sim.advance(120)
        XCTAssertEqual(sim.outcomes.count, 1)
    }

    func testAPathChangeDuringARunAbandonsIt() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(1)
        XCTAssertTrue(sim.state.isRunning)
        let before = sim.sent.count

        // The tunnel comes up in the middle of the run: another exit, in another zone.
        connectVPN(sim, exit: otherExit)
        for service in sim.zones.keys { sim.zones[service] = "Asia/Tokyo" }
        sim.listZones = ["Asia/Tokyo"]
        let changedAt = sim.now
        sim.send(.pathChanged)
        XCTAssertFalse(sim.state.isRunning)
        XCTAssertTrue(sim.outcomes.isEmpty)

        sim.advance(60)
        // The abandoned run produced nothing; the run after the settle delay measured the new exit.
        XCTAssertEqual(sim.sent[before].at, changedAt + 15)
        XCTAssertEqual(sim.commits, ["Asia/Tokyo"])
        XCTAssertEqual(sim.outcomes, [.committed("Asia/Tokyo")])
    }

    func testAManualSyncDoesNotWaitForTheNetworkToSettle() {
        let sim = SyncSim()
        let start = sim.now
        sim.send(.pathChanged)
        sim.advance(1)
        sim.send(.manual)
        XCTAssertEqual(sim.sent.count, 1)
        XCTAssertEqual(sim.sent[0].at, start + 1)
        sim.advance(7)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        let ended = sim.finished[0].at
        XCTAssertLessThan(ended, start + 10)

        // The settle delay still stands for a run of its own, which keeps its distance from the manual one.
        let before = sim.sent.count
        sim.advance(60)
        XCTAssertEqual(sim.sent[before].at, ended + 15)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles), .unchanged])
    }

    func testAManualSyncDuringARunLeavesTheRunAlone() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(0.15)
        XCTAssertTrue(sim.state.isRunning)
        let state = sim.state
        let requests = sim.sent.count

        sim.send(.manual)
        sim.send(.manual)
        XCTAssertEqual(sim.state, state)
        XCTAssertEqual(sim.sent.count, requests)

        sim.advance(120)
        // The run that was under way is the answer; no second run follows.
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(sim.sent.count, 7)
    }

    func testRunsAreAtLeastFifteenSecondsApart() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(5)
        let ended = sim.finished[0].at
        connectVPN(sim, exit: otherExit)

        sim.send(.manual)
        XCTAssertEqual(sim.sent.count, 7)
        XCTAssertEqual(sim.wakeAt, ended + 15)
        sim.send(.appLaunching)
        sim.send(.manual)
        sim.advance(ended + 14.99 - sim.now)
        XCTAssertEqual(sim.sent.count, 7)
        sim.advance(30)
        XCTAssertEqual(sim.sent[7].at, ended + 15)
        // Three requests for a run in those 15 s were one run.
        XCTAssertEqual(sim.outcomes.count, 2)
    }

    func testAnAppLaunchStartsARunInTheBackground() {
        let sim = SyncSim()
        sim.send(.appLaunching)
        // The step returns at once with a request to make and a time to be woken at. There is
        // nothing in it for a launch to wait for.
        XCTAssertEqual(sim.lastStep.count, 2)
        XCTAssertEqual(sim.sent.count, 1)
        guard case .wake = sim.lastStep[1] else { return XCTFail("expected a wake-up, got \(sim.lastStep)") }
        sim.advance(10)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])

        // While the network is settling, the run waits for that like any other.
        let settling = SyncSim()
        let start = settling.now
        settling.send(.pathChanged)
        settling.advance(2)
        settling.send(.appLaunching)
        XCTAssertTrue(settling.sent.isEmpty)
        settling.advance(30)
        XCTAssertEqual(settling.sent.first?.at, start + 10)
        XCTAssertEqual(settling.outcomes.count, 1)
    }

    func testPollingHappensOnlyWhileAManagedAppIsRunning() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(5)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])

        // No managed app: nothing is asked, and no wake-up is even requested.
        XCTAssertNil(sim.wakeAt)
        sim.advance(3600)
        XCTAssertEqual(sim.sent.count, 7)

        // A managed app appears. More than ten minutes have passed, so the poll is due now.
        sim.managedAppRunning = true
        sim.send(.tick)
        XCTAssertEqual(sim.sent.count, 8)
        sim.advance(1)
        XCTAssertEqual(sim.outcomes.last, .unchanged)

        // From then on every ten minutes, one request each while the exit stays the same.
        let ended = sim.finished[1].at
        XCTAssertEqual(sim.wakeAt, ended + 600)
        sim.advance(599)
        XCTAssertEqual(sim.sent.count, 8)
        sim.advance(1201.5)
        XCTAssertEqual(sim.sent.count, 11)
        XCTAssertEqual(sim.sent[8].at, ended + 600)
        XCTAssertEqual(sim.sent[9].at - sim.sent[8].at, 600.1, accuracy: 1e-6)
        XCTAssertEqual(Array(sim.outcomes.suffix(3)), [.unchanged, .unchanged, .unchanged])

        // The app quits: polling ends.
        sim.managedAppRunning = false
        sim.advance(7200)
        XCTAssertEqual(sim.sent.count, 11)
        XCTAssertNil(sim.wakeAt)
    }

    func testAPollFindsAnExitThatChangedWithoutAnySystemEvent() {
        let sim = SyncSim()
        sim.managedAppRunning = true
        sim.send(.tick)
        sim.advance(5)
        XCTAssertEqual(sim.commits, [losAngeles])

        // A proxy that picks exits by rule switches to another one: no path change is reported.
        connectVPN(sim, exit: otherExit)
        for service in sim.zones.keys { sim.zones[service] = "Asia/Tokyo" }
        sim.listZones = ["Asia/Tokyo"]
        sim.advance(620)
        XCTAssertEqual(sim.commits, [losAngeles, "Asia/Tokyo"])
    }

    // MARK: Step 1: the exit address

    func testAnUnchangedExitEndsTheRunAfterOneRequest() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(30)
        sim.clear()

        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.outcomes, [.unchanged])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertTrue(SyncOutcome.unchanged.confirmsExit)
    }

    func testTheHomePrefixEndsTheRunBeforeAnyGeolocation() {
        let sim = simAtHome()
        // Another host address in the same /24, as after a new DHCP lease.
        sim.exit = "192.0.2.201"
        sim.send(.pathChanged)
        sim.advance(30)

        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertEqual(sim.state.status?.outcome.attention, .homeNetwork)
    }

    func testTheHomePrefixWinsOverTheLastCommit() {
        // The exit of the last commit turns out to be the home network once that is recorded.
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
        sim.recordHome()
        sim.clear()

        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
    }

    func testTwoExitsAreSplitRouting() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(30)
        sim.clear()

        // A new exit, but the second endpoint is reached another way.
        sim.exit = otherExit
        sim.exitSeenBy["amazon"] = "192.0.2.9"
        sim.send(.pathChanged)
        sim.advance(30)

        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon"])
        XCTAssertEqual(sim.outcomes, [.splitRouting])
        XCTAssertTrue(sim.commits.isEmpty)
        // Nothing changed: the last commit is still the one to compare against.
        XCTAssertEqual(sim.state.lastCommitted?.zone, losAngeles)
        XCTAssertEqual(sim.state.lastCommitted?.address, IPAddress("203.0.113.7"))
        XCTAssertFalse(SyncOutcome.splitRouting.confirmsExit)
    }

    func testAFailingEchoEndpointIsReplacedByTheNext() {
        let sim = SyncSim()
        sim.replies["icanhazip-v4"] = .failure(.http(500))
        sim.send(.manual)
        sim.advance(30)

        // The one that failed is neither asked again nor used to confirm; the recheck goes to
        // the endpoint that gave the address.
        XCTAssertEqual(Array(sim.asked.prefix(4)), ["icanhazip-v4", "amazon", "akamai", "amazon"])
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertTrue(sim.logs.contains("sync: icanhazip-v4 failed (http 500)"))
    }

    func testAnEchoOfTheWrongFamilyIsNotTheExit() {
        let sim = SyncSim()
        // A dual-stack endpoint that was reached over IPv6 although it is listed as IPv4.
        sim.exitSeenBy["icanhazip-v4"] = "2001:db8:bbbb::5"
        sim.send(.manual)
        sim.advance(30)

        XCTAssertEqual(Array(sim.asked.prefix(3)), ["icanhazip-v4", "amazon", "akamai"])
        XCTAssertTrue(sim.logs.contains("sync: icanhazip-v4 failed (wrong address family)"))
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertTrue(sim.sent.filter { isGeolocation($0.request.endpoint) }.allSatisfy { $0.request.url.contains("203.0.113.7") })
    }

    func testTheReferenceSiteReplacesTheFirstEcho() {
        let sim = SyncSim()
        sim.config.referenceSite = "https://reference.example/cdn-cgi/trace"
        sim.send(.manual)
        sim.advance(30)

        // The site gives the address and is the one asked again in step 3; an ordinary endpoint confirms it.
        XCTAssertEqual(sim.asked, ["reference", "icanhazip-v4", "reference", "geojs", "ipinfo", "ipwho", "freeipapi"])
        XCTAssertEqual(sim.sent[0].request.url, "https://reference.example/cdn-cgi/trace")
        XCTAssertEqual(sim.sent[0].request.family, .ipv4)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testTheReferenceSiteIsNotQuietlyReplacedByAnotherRoute() {
        // The site and the ordinary endpoints are reached through different exits.
        let split = SyncSim()
        split.config.referenceSite = "https://reference.example/cdn-cgi/trace"
        split.exitSeenBy["reference"] = otherExit
        split.send(.manual)
        split.advance(30)
        XCTAssertEqual(split.outcomes, [.splitRouting])
        XCTAssertTrue(split.commits.isEmpty)

        // The site does not answer: no other endpoint is asked in its place.
        let down = SyncSim()
        down.config.referenceSite = "https://reference.example/cdn-cgi/trace"
        down.replies["reference"] = .failure(.timeout)
        down.send(.manual)
        down.advance(30)
        XCTAssertEqual(down.asked, ["reference"])
        XCTAssertEqual(down.outcomes, [.unavailable])

        // The site answers in another format than the one it must have.
        let other = SyncSim()
        other.config.referenceSite = "https://reference.example/ip"
        other.replies["reference"] = .body("203.0.113.7\n")
        other.send(.manual)
        other.advance(30)
        XCTAssertEqual(other.asked, ["reference"])
        XCTAssertEqual(other.outcomes, [.unavailable])

        // Not an https address: nothing is asked of anyone.
        for site in ["http://reference.example/cdn-cgi/trace", "reference.example", "https://reference.example/a b", ""] {
            let bad = SyncSim()
            bad.config.referenceSite = site
            bad.send(.manual)
            bad.advance(30)
            XCTAssertTrue(bad.sent.isEmpty, site)
            XCTAssertEqual(bad.outcomes, [.unavailable], site)
        }
    }

    // MARK: Step 2: IPv6

    func testIPv6LeavingFromHomeIsABypass() {
        let sim = simAtHome()
        // The tunnel carries IPv4 only: IPv6 still leaves from the home network, from another host address.
        connectVPN(sim, v6: "2001:db8:aaaa:ffff::77")
        sim.send(.pathChanged)
        sim.advance(30)

        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "cloudflare-v6-literal"])
        XCTAssertEqual(sim.sent[2].request.family, .ipv6)
        XCTAssertEqual(sim.sent[2].request.url, "https://[2606:4700:4700::1111]/cdn-cgi/trace")
        XCTAssertEqual(sim.outcomes, [.ipv6Bypass])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertEqual(sim.state.status?.outcome.attention, .ipv6Bypass)
        XCTAssertFalse(SyncOutcome.ipv6Bypass.confirmsExit)
    }

    func testNoIPv6AtAllIsNormal() {
        let sim = simAtHome()
        connectVPN(sim, v6: nil)
        sim.send(.pathChanged)
        sim.advance(30)

        // One question, answered with "no route": that settles it, and the run goes on.
        XCTAssertEqual(sim.asked.filter { $0.hasSuffix("-v6") || $0.contains("v6") }, ["cloudflare-v6-literal"])
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
    }

    func testIPv6ThroughTheTunnelIsNotABypass() {
        let sim = simAtHome()
        connectVPN(sim, v6: "2001:db8:bbbb::5")
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.asked.filter { $0.contains("v6") }, ["cloudflare-v6-literal"])
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testIPv6IsNotAskedWithoutARecordedHomePrefix() {
        // No fingerprint at all.
        let plain = SyncSim()
        plain.exitV6 = "2001:db8:bbbb::5"
        plain.send(.manual)
        plain.advance(30)
        XCTAssertFalse(plain.asked.contains { $0.contains("v6") })
        XCTAssertEqual(plain.commits, [losAngeles])

        // A fingerprint of a home network that had no IPv6.
        let sim = simAtHome(withIPv6: false)
        XCTAssertNil(sim.state.persisted.home?.ipv6)
        connectVPN(sim, v6: "2001:db8:aaaa::1")
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertFalse(sim.asked.contains { $0.contains("v6") })
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testAFailingIPv6EndpointIsReplacedByTheNext() {
        // The first endpoint fails in a way that says nothing about the network.
        let sim = simAtHome()
        connectVPN(sim, v6: "2001:db8:aaaa::99")
        sim.replies["cloudflare-v6-literal"] = .failure(.http(503))
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "cloudflare-v6-literal", "icanhazip-v6"])
        XCTAssertEqual(sim.outcomes, [.ipv6Bypass])

        // An IPv4 address from an IPv6 endpoint is no IPv6 evidence either way.
        let mapped = simAtHome()
        connectVPN(mapped, v6: "2001:db8:aaaa::99")
        mapped.replies["cloudflare-v6-literal"] = .body("ip=::ffff:203.0.113.7\n")
        mapped.replies["icanhazip-v6"] = .body("garbage")
        mapped.send(.pathChanged)
        mapped.advance(30)
        XCTAssertEqual(Array(mapped.asked.prefix(5)), ["icanhazip-v4", "amazon", "cloudflare-v6-literal", "icanhazip-v6", "ipify-v6"])
        XCTAssertEqual(mapped.outcomes, [.ipv6Bypass])

        // None of them answers: the run goes on without IPv6, after their deadlines.
        let silent = simAtHome()
        connectVPN(silent, v6: "2001:db8:aaaa::99")
        for id in ["cloudflare-v6-literal", "icanhazip-v6", "ipify-v6"] { silent.replies[id] = .silence }
        silent.send(.pathChanged)
        silent.advance(60)
        XCTAssertEqual(silent.asked.filter { $0.contains("v6") }, ["cloudflare-v6-literal", "icanhazip-v6", "ipify-v6"])
        XCTAssertEqual(silent.commits, [losAngeles])
    }

    // MARK: Step 3: the recheck

    func testAnExitThatChangesDuringTheRunIsUnstableAndRetried() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(1)
        XCTAssertEqual(sim.state.run?.phase, .recheckWait)

        // A kill switch lets go between the first echo and the second look.
        sim.exit = otherExit
        sim.advance(5)
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "icanhazip-v4"])
        XCTAssertEqual(sim.outcomes, [.unstable])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertFalse(SyncOutcome.unstable.confirmsExit)

        // Tried again half a minute later, without anyone asking; by then the exit holds still.
        let ended = sim.finished[0].at
        XCTAssertEqual(sim.wakeAt, ended + 30)
        sim.advance(60)
        XCTAssertEqual(sim.sent[3].at, ended + 30)
        XCTAssertEqual(sim.outcomes, [.unstable, .committed(losAngeles)])
        XCTAssertTrue(sim.sent.suffix(4).allSatisfy { $0.request.url.contains(otherExit) })
    }

    func testTheRetryWaitsForTheNetworkToSettle() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(1)
        sim.exit = otherExit
        sim.advance(5)
        XCTAssertEqual(sim.outcomes, [.unstable])
        let ended = sim.finished[0].at

        // Five seconds before the retry is due, the path changes once more.
        sim.advance(ended + 25 - sim.now)
        let changed = sim.now
        sim.send(.pathChanged)
        sim.advance(60)
        XCTAssertEqual(sim.sent[3].at, changed + 10)
        // One run serves both the retry and the path change.
        XCTAssertEqual(sim.outcomes, [.unstable, .committed(losAngeles)])
    }

    func testTheRecheckDoesNotWaitLongerThanNeeded() {
        // The IPv6 question took four seconds: the 2.5 s have long passed when it is answered.
        let sim = simAtHome()
        connectVPN(sim, v6: "2001:db8:bbbb::5")
        sim.latency["cloudflare-v6-literal"] = 4
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(Array(sim.asked.prefix(4)), ["icanhazip-v4", "amazon", "cloudflare-v6-literal", "icanhazip-v4"])
        XCTAssertEqual(sim.sent[3].at - sim.sent[2].at, 4, accuracy: 1e-6)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testTheRecheckFallsBackToTheEndpointThatConfirmed() {
        let sim = SyncSim()
        sim.queued["icanhazip-v4"] = [nil, .silence]
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(Array(sim.asked.prefix(4)), ["icanhazip-v4", "amazon", "icanhazip-v4", "amazon"])
        XCTAssertEqual(sim.sent[3].at - sim.sent[2].at, 8, accuracy: 1e-6)
        XCTAssertEqual(sim.commits, [losAngeles])

        // Neither of the two answers any more: the network is not what it was.
        let gone = SyncSim()
        gone.queued["icanhazip-v4"] = [nil, .failure(.noRoute)]
        gone.queued["amazon"] = [nil, .failure(.noRoute)]
        gone.send(.manual)
        gone.advance(10)
        XCTAssertEqual(gone.asked, ["icanhazip-v4", "amazon", "icanhazip-v4", "amazon"])
        XCTAssertEqual(gone.outcomes, [.unstable])
        XCTAssertTrue(gone.commits.isEmpty)
    }

    // MARK: Step 4: geolocation

    private func orders<Item>(_ items: [Item]) -> [[Item]] {
        guard items.count > 1 else { return [items] }
        var out: [[Item]] = []
        for index in items.indices {
            var rest = items
            let head = rest.remove(at: index)
            out += orders(rest).map { [head] + $0 }
        }
        return out
    }

    func testTwoOfThreeAgreeInEveryArrivalOrder() {
        let services = ["geojs", "ipinfo", "ipwho"]
        let dissents: [(String, (SyncSim, String) -> Void)] = [
            ("another zone", { sim, id in sim.zones[id] = "Asia/Tokyo" }),
            ("http 500", { sim, id in sim.zones[id] = nil }),
            ("no answer", { sim, id in sim.replies[id] = .silence }),
            ("not an answer", { sim, id in sim.replies[id] = .body("<html>Just a moment...</html>") }),
            ("a zone this Mac does not know", { sim, id in sim.zones[id] = "Europe/Nowhere" }),
        ]
        var cases = 0
        for order in orders(services) {
            for dissenter in services {
                for (name, dissent) in dissents {
                    let sim = SyncSim()
                    for (position, id) in order.enumerated() { sim.latency[id] = 0.2 + 0.1 * Double(position) }
                    sim.latency["freeipapi"] = 0.05
                    dissent(sim, dissenter)
                    sim.send(.manual)
                    sim.advance(30)

                    let label = "\(order) dissenter \(dissenter): \(name)"
                    XCTAssertEqual(sim.commits, [losAngeles], label)
                    XCTAssertEqual(sim.outcomes, [.committed(losAngeles)], label)
                    // Decided as soon as the second of the two that agree arrives, without waiting for the third.
                    let asked = sim.sent.first { $0.request.endpoint == "geojs" }?.at ?? 0
                    let second = order.filter { $0 != dissenter }[1]
                    XCTAssertEqual(sim.finished[0].at - asked, sim.latency[second] ?? 0, accuracy: 1e-6, label)
                    cases += 1
                }
            }
        }
        XCTAssertEqual(cases, 6 * 3 * 5)
    }

    func testAllThreeAgreeing() {
        let sim = SyncSim()
        sim.latency = ["geojs": 0.3, "ipinfo": 0.1, "ipwho": 0.2, "freeipapi": 0.05]
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testDisagreementIsUncertain() {
        // Three services, three zones.
        let three = SyncSim()
        three.zones = ["geojs": losAngeles, "ipinfo": "Asia/Tokyo", "ipwho": "Europe/London"]
        three.send(.manual)
        three.advance(30)
        XCTAssertEqual(three.outcomes, [.uncertain])
        XCTAssertTrue(three.commits.isEmpty)

        // Two answers that disagree, and the third never comes: uncertain once its deadline has passed.
        for order in orders(["geojs", "ipinfo", "ipwho"]) {
            let sim = SyncSim()
            sim.zones = [order[0]: losAngeles, order[1]: "Asia/Tokyo"]
            sim.replies[order[2]] = .silence
            sim.send(.manual)
            sim.advance(5)
            XCTAssertTrue(sim.state.isRunning, "\(order)")
            sim.advance(30)
            XCTAssertEqual(sim.outcomes, [.uncertain], "\(order)")
            XCTAssertTrue(sim.commits.isEmpty, "\(order)")
        }
        XCTAssertFalse(SyncOutcome.uncertain.confirmsExit)
    }

    func testFewerThanTwoUsableAnswersIsUncertain() {
        let spoilers: [(String, (SyncSim, String) -> Void)] = [
            ("http 500", { sim, id in sim.zones[id] = nil }),
            ("timeout", { sim, id in sim.replies[id] = .failure(.timeout) }),
            ("no route", { sim, id in sim.replies[id] = .failure(.noRoute) }),
            ("no answer", { sim, id in sim.replies[id] = .silence }),
            ("not an answer", { sim, id in sim.replies[id] = .body("{\"error\": true}") }),
            ("a zone this Mac does not know", { sim, id in sim.zones[id] = "Europe/Nowhere" }),
            ("an abbreviation", { sim, id in sim.zones[id] = "PST" }),
            ("an answer about another address", { sim, id in
                sim.replies[id] = .body(SyncSim.zoneBody(.geojs, about: "198.51.100.200", zone: "America/Los_Angeles", asn: 64510))
            }),
        ]
        for (name, spoil) in spoilers {
            for survivor in ["geojs", "ipinfo", "ipwho"] {
                let sim = SyncSim()
                for id in ["geojs", "ipinfo", "ipwho"] where id != survivor { spoil(sim, id) }
                sim.send(.manual)
                sim.advance(30)
                XCTAssertEqual(sim.outcomes, [.uncertain], "\(name), only \(survivor) answers")
                XCTAssertTrue(sim.commits.isEmpty, name)
            }
        }
        // When two have failed, the third cannot make a pair any more: the run does not wait for it.
        let sim = SyncSim()
        sim.zones["geojs"] = nil
        sim.zones["ipinfo"] = nil
        sim.replies["ipwho"] = .silence
        sim.send(.manual)
        sim.advance(4)
        XCTAssertEqual(sim.outcomes, [.uncertain])
    }

    func testAnswersUnderOneZonesTwoNamesAgree() throws {
        for (older, newer) in [("Europe/Kiev", "Europe/Kyiv"), ("Asia/Calcutta", "Asia/Kolkata")] {
            for order in orders(["geojs", "ipinfo", "ipwho"]) {
                let sim = SyncSim()
                sim.zones = ["geojs": older, "ipinfo": newer, "ipwho": older]
                sim.listZones = [newer, "Europe/London"]
                for (position, id) in order.enumerated() { sim.latency[id] = 0.2 + 0.1 * Double(position) }
                sim.send(.manual)
                sim.advance(30)
                let zone = try XCTUnwrap(sim.commits.first, "\(order)")
                XCTAssertEqual(sim.commits.count, 1)
                XCTAssertTrue(ZoneCatalog.equivalent(zone, newer), zone)
                // A name this Mac knows, whichever of the two the catalog prefers.
                XCTAssertEqual(SyncSim.catalog.validate(zone), zone)
            }
        }
    }

    func testWhichOfTwoAnswersArrivesFirstDoesNotDecideTheSpelling() throws {
        for (older, newer) in [("Europe/Kiev", "Europe/Kyiv"), ("Asia/Calcutta", "Asia/Kolkata")] {
            var spellings: Set<String> = []
            for (first, second) in [("geojs", "ipwho"), ("ipwho", "geojs")] {
                let sim = SyncSim()
                sim.zones = ["geojs": older, "ipwho": newer]
                sim.listZones = nil
                sim.latency[first] = 0.2
                sim.latency[second] = 0.4
                sim.send(.manual)
                sim.advance(30)
                spellings.insert(try XCTUnwrap(sim.commits.first))
            }
            XCTAssertEqual(spellings.count, 1, "\(spellings)")
        }
    }

    func testAZoneKeepsItsNameFromOneCommitToTheNext() throws {
        for (older, newer) in [("Europe/Kiev", "Europe/Kyiv"), ("Asia/Calcutta", "Asia/Kolkata")] {
            let sim = SyncSim()
            sim.zones = ["geojs": older, "ipinfo": older]
            sim.listZones = nil
            sim.send(.manual)
            sim.advance(30)
            let first = try XCTUnwrap(sim.commits.first)

            // Another exit in the same zone, and this time the services use the zone's other name.
            sim.exit = otherExit
            sim.zones = ["ipinfo": newer, "ipwho": newer]
            sim.send(.manual)
            sim.advance(60)
            XCTAssertEqual(sim.commits, [first, first], older)
        }
    }

    func testAZoneThisMacDoesNotKnowIsNeverCommitted() {
        // Two services agree, on a name that is no zone here; no list service is there to object.
        let sim = SyncSim()
        sim.zones = ["geojs": "Europe/Nowhere", "ipinfo": "Europe/Nowhere"]
        sim.listZones = nil
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.uncertain])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertEqual(sim.logs.filter { $0.hasSuffix("failed (unknown zone)") }.count, 2)
    }

    func testOneServiceListedTwiceIsOneVoice() {
        let sim = SyncSim()
        sim.config.endpoints = SyncEndpoint.defaults.filter { $0.id != "ipwho" && $0.id != "freeipapi" } + [
            // The id of an endpoint that is already there, and two more names for its host.
            SyncEndpoint(id: "geojs", url: "https://geo.example/{ip}", decoder: .geojs, family: .ipv4),
            SyncEndpoint(id: "geojs-again", url: "https://get.geojs.io/v2/{ip}?x=1", decoder: .geojs, family: .ipv4),
            SyncEndpoint(id: "geojs-shout", url: "https://GET.GEOJS.IO/{ip}", decoder: .geojs, family: .ipv4),
        ]
        sim.zones = ["geojs": losAngeles, "geojs-again": losAngeles, "geojs-shout": losAngeles]
        sim.send(.manual)
        sim.advance(30)
        // One answer from one service, however often it is listed: not an agreement.
        XCTAssertEqual(sim.asked.filter { $0.hasPrefix("geojs") }, ["geojs"])
        XCTAssertEqual(sim.sent.filter { $0.request.endpoint == "geojs" }.map(\.request.url), ["https://get.geojs.io/v1/ip/geo/203.0.113.7.json"])
        XCTAssertEqual(sim.outcomes, [.uncertain])
        XCTAssertTrue(sim.commits.isEmpty)
    }

    func testTheListServiceCanContradictButNotDecide() {
        // The agreed zone is not among the zones of the country the list service sees.
        for listLatency in [0.05, 0.6] {
            let sim = SyncSim()
            sim.latency = ["geojs": 0.2, "ipinfo": 0.3, "ipwho": 0.4, "freeipapi": listLatency]
            sim.listZones = ["Asia/Tokyo", "Europe/London"]
            sim.send(.manual)
            sim.advance(30)
            XCTAssertEqual(sim.outcomes, [.uncertain], "list after \(listLatency) s")
            XCTAssertTrue(sim.commits.isEmpty)
        }

        // The zone is in the list: committed, but only once the list service has answered.
        let late = SyncSim()
        late.latency = ["geojs": 0.2, "ipinfo": 0.3, "ipwho": 0.4, "freeipapi": 2]
        late.send(.manual)
        late.advance(30)
        XCTAssertEqual(late.commits, [losAngeles])
        let asked = late.sent.first { $0.request.endpoint == "freeipapi" }?.at ?? 0
        XCTAssertEqual(late.finished[0].at - asked, 2, accuracy: 1e-6)

        // The list alone decides nothing, even when it names a single zone.
        let alone = SyncSim()
        alone.zones = [:]
        alone.listZones = [losAngeles]
        alone.send(.manual)
        alone.advance(30)
        XCTAssertEqual(alone.outcomes, [.uncertain])
        XCTAssertTrue(alone.commits.isEmpty)

        // A list under the zone's other name does not contradict.
        let alias = SyncSim()
        alias.zones = ["geojs": "Europe/Kiev", "ipinfo": "Europe/Kiev", "ipwho": "Europe/Kiev"]
        alias.listZones = ["Europe/Kyiv"]
        alias.send(.manual)
        alias.advance(30)
        XCTAssertEqual(alias.commits.count, 1)
    }

    func testAListServiceThatDoesNotAnswerDoesNotStandInTheWay() {
        let failures: [(String, SyncSim.Reply?)] = [
            ("http 500", nil), ("no answer", .silence), ("http 403", .failure(.http(403))),
            ("not an answer", .body("{\"timeZones\":[]}")),
            ("an answer about another address", .body(SyncSim.listBody(about: "198.51.100.200", zones: ["Asia/Tokyo"], asn: nil))),
        ]
        for (name, reply) in failures {
            let sim = SyncSim()
            sim.listZones = nil
            if let reply = reply { sim.replies["freeipapi"] = reply }
            sim.send(.manual)
            sim.advance(30)
            XCTAssertEqual(sim.commits, [losAngeles], name)
        }
    }

    // MARK: Step 5: the home network

    func testRecordingTheHomeNetworkKeepsOnlySaltedDigests() throws {
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.exitV6 = homeAddressV6
        sim.asn = homeNetwork
        for service in sim.zones.keys { sim.zones[service] = sim.realZone }
        sim.send(.recordHome(salt: SyncSim.salt))
        sim.advance(10)

        // Both echoes, the IPv6 echo, and the services that know the network number. No recheck.
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "cloudflare-v6-literal", "geojs", "ipinfo", "ipwho", "freeipapi"])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])

        let home = try XCTUnwrap(sim.state.persisted.home)
        XCTAssertEqual(home.scheme, HomeFingerprint.currentScheme)
        XCTAssertEqual(home.salt, SyncSim.salt)
        // What is stored is SHA-256 over salt, a label and the value: the /24, the /48, the number.
        func digest(_ label: String, _ value: [UInt8]) -> String {
            SHA256.hex(Array(SyncSim.salt.utf8) + [0] + Array(label.utf8) + [0] + value)
        }
        XCTAssertEqual(home.ipv4, digest("ipv4/24", [192, 0, 2]))
        XCTAssertEqual(home.ipv6, digest("ipv6/48", [0x20, 0x01, 0x0d, 0xb8, 0xaa, 0xaa]))
        XCTAssertEqual(home.asns, [digest("asn", Array("64500".utf8))])

        // Written to disk in the step that recorded it, and announced.
        let step = sim.lastStepContaining { if case .homeRecorded = $0 { return true } else { return false } }
        XCTAssertEqual(step.first, .persist)
        XCTAssertTrue(step.contains(.homeRecorded(ipv6: true, networks: 1)))
        XCTAssertTrue(sim.state.hasHomeFingerprint)
    }

    func testAnotherSaltGivesOtherDigests() throws {
        func record(_ salt: String) throws -> HomeFingerprint {
            let sim = SyncSim()
            sim.exit = homeAddress
            sim.send(.recordHome(salt: salt))
            sim.advance(10)
            return try XCTUnwrap(sim.state.persisted.home)
        }
        let first = try record("the first salt, long enough")
        let again = try record("the first salt, long enough")
        let second = try record("the second salt, long enough")
        XCTAssertEqual(first, again)
        XCTAssertNotEqual(first.ipv4, second.ipv4)
        XCTAssertNotEqual(first.asns, second.asns)
        XCTAssertNil(first.ipv6)
    }

    func testRecordingWaitsForTheNetworkToSettle() {
        // The VPN has just been switched off: the path changed a second ago.
        let sim = SyncSim()
        let start = sim.now
        sim.send(.pathChanged)
        sim.advance(1)
        sim.send(.recordHome(salt: SyncSim.salt))
        XCTAssertTrue(sim.sent.isEmpty)
        sim.advance(30)
        XCTAssertEqual(sim.sent.first?.at, start + 10)
        XCTAssertNotNil(sim.state.persisted.home)
        // The one run was the recording; the settle delay does not ask for another.
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        sim.advance(120)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
    }

    func testEveryNetworkNumberTheServicesGiveIsRecorded() throws {
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.asn = homeNetwork
        sim.asnSeenBy = ["ipinfo": 64501, "freeipapi": 64502]
        sim.send(.recordHome(salt: SyncSim.salt))
        sim.advance(10)
        XCTAssertTrue(sim.actions.contains(.homeRecorded(ipv6: false, networks: 3)))
        let home = try XCTUnwrap(sim.state.persisted.home)
        XCTAssertEqual(home.asns.count, 3)
        XCTAssertEqual(home.asns, home.asns.sorted())
        for number in [UInt32(64500), 64501, 64502] { XCTAssertTrue(home.knows(asn: number)) }
        XCTAssertFalse(home.knows(asn: 64510))
    }

    func testRecordingNeedsASaltFromTheCaller() {
        for salt in ["", "short", String(repeating: "x", count: 15), String(repeating: "x", count: 257)] {
            let sim = SyncSim()
            sim.send(.recordHome(salt: salt))
            sim.advance(30)
            XCTAssertTrue(sim.actions.contains(.homeRecordFailed(.badSalt)), salt)
            XCTAssertTrue(sim.sent.isEmpty, salt)
            XCTAssertNil(sim.state.persisted.home, salt)
        }
    }

    func testRecordingFailsRatherThanRememberTheWrongNetwork() {
        // A proxy is still routing part of the traffic.
        let split = SyncSim()
        split.exitSeenBy["amazon"] = otherExit
        split.send(.recordHome(salt: SyncSim.salt))
        split.advance(30)
        XCTAssertTrue(split.actions.contains(.homeRecordFailed(.splitRouting)))
        XCTAssertNil(split.state.persisted.home)

        // No network.
        let offline = SyncSim()
        offline.exit = nil
        offline.send(.recordHome(salt: SyncSim.salt))
        offline.advance(30)
        XCTAssertTrue(offline.actions.contains(.homeRecordFailed(.unavailable)))
        XCTAssertNil(offline.state.persisted.home)

        // The network changes while recording.
        let moving = SyncSim()
        moving.send(.recordHome(salt: SyncSim.salt))
        moving.advance(0.15)
        moving.send(.pathChanged)
        XCTAssertTrue(moving.actions.contains(.homeRecordFailed(.interrupted)))
        moving.advance(60)
        XCTAssertNil(moving.state.persisted.home)
        XCTAssertFalse(moving.actions.contains { if case .homeRecorded = $0 { return true } else { return false } })
    }

    func testRecordingWithoutNetworkNumbersOrIPv6() throws {
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.zones = [:]
        sim.listZones = nil
        sim.send(.recordHome(salt: SyncSim.salt))
        sim.advance(10)
        XCTAssertTrue(sim.actions.contains(.homeRecorded(ipv6: false, networks: 0)))
        let home = try XCTUnwrap(sim.state.persisted.home)
        XCTAssertNil(home.ipv6)
        XCTAssertTrue(home.asns.isEmpty)
    }

    func testForgettingTheHomeNetwork() {
        let sim = simAtHome()
        sim.send(.forgetHome)
        XCTAssertNil(sim.state.persisted.home)
        XCTAssertEqual(sim.lastStep.first, .persist)
        XCTAssertFalse(sim.state.hasHomeFingerprint)

        // Withdrawn while it is being recorded.
        let recording = SyncSim()
        recording.send(.recordHome(salt: SyncSim.salt))
        recording.advance(0.15)
        recording.send(.forgetHome)
        XCTAssertFalse(recording.state.isRunning)
        XCTAssertTrue(recording.actions.contains(.homeRecordFailed(.interrupted)))
        recording.advance(30)
        XCTAssertNil(recording.state.persisted.home)
    }

    func testWithoutAFingerprintTheRealZoneIsHome() {
        let sim = SyncSim()
        for service in sim.zones.keys { sim.zones[service] = sim.realZone }
        sim.listZones = [sim.realZone]
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
        // Whatever the network number says: without a recorded home there is nothing to compare it with.
        XCTAssertEqual(sim.asked.filter(isGeolocation).count, 4)
    }

    func testWithAFingerprintTheSameZoneAndNetworkIsHome() {
        let sim = simAtHome()
        // The provider handed out an address from another /24: the prefix no longer matches,
        // but it is the same network in the same zone.
        sim.exit = otherExit
        sim.exitV6 = nil
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.asked.filter(isGeolocation).count, 4)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
    }

    func testWithAFingerprintTheSameZoneOnAnotherNetworkIsCommitted() throws {
        let sim = simAtHome()
        // A VPN exit in the user's own zone.
        sim.exit = otherExit
        sim.exitV6 = nil
        sim.asn = 64510
        sim.send(.pathChanged)
        sim.advance(30)
        let zone = try XCTUnwrap(sim.commits.first)
        XCTAssertTrue(ZoneCatalog.equivalent(zone, sim.realZone))
        XCTAssertEqual(sim.outcomes, [.committed(zone)])
    }

    func testWithAFingerprintTheSameZoneAndAnUnknownNetworkIsHome() {
        // No service gives a network number: nothing shows this to be another network.
        let unknown = simAtHome()
        unknown.exit = otherExit
        unknown.exitV6 = nil
        unknown.asn = nil
        unknown.send(.pathChanged)
        unknown.advance(30)
        XCTAssertEqual(unknown.outcomes, [.homeNetwork])
        XCTAssertTrue(unknown.commits.isEmpty)

        // The home network was recorded without a network number: the same.
        let sim = SyncSim()
        sim.exit = homeAddress
        sim.zones = [:]
        sim.listZones = nil
        sim.recordHome()
        XCTAssertEqual(sim.state.persisted.home?.asns, [])
        sim.clear()
        sim.exit = otherExit
        sim.zones = ["geojs": sim.realZone, "ipinfo": sim.realZone, "ipwho": sim.realZone]
        sim.asn = 64510
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
    }

    func testInTheRealZoneEveryNetworkNumberIsHeardBeforeACommit() {
        // Two services place the exit on another network; the third, slower one knows it as the home network.
        let sim = simAtHome()
        sim.exit = otherExit
        sim.exitV6 = nil
        sim.asn = 64510
        sim.asnSeenBy["ipwho"] = homeNetwork
        sim.latency["ipwho"] = 3
        sim.send(.pathChanged)
        sim.advance(60)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
        var asked = sim.sent.first { $0.request.endpoint == "ipwho" }?.at ?? 0
        XCTAssertEqual(sim.finished[0].at - asked, 3, accuracy: 1e-6)

        // The third one never answers: the two that did are the evidence, once its deadline has passed.
        let silent = simAtHome()
        silent.exit = otherExit
        silent.exitV6 = nil
        silent.asn = 64510
        silent.replies["ipwho"] = .silence
        silent.send(.pathChanged)
        silent.advance(60)
        XCTAssertEqual(silent.commits.count, 1)
        asked = silent.sent.first { $0.request.endpoint == "ipwho" }?.at ?? 0
        XCTAssertEqual(silent.finished[0].at - asked, 8, accuracy: 1e-6)

        // Outside the real zone there is nothing to wait for.
        let away = simAtHome()
        connectVPN(away)
        away.latency["ipwho"] = 3
        away.send(.pathChanged)
        away.advance(60)
        XCTAssertEqual(away.commits, [losAngeles])
        asked = away.sent.first { $0.request.endpoint == "ipwho" }?.at ?? 0
        XCTAssertEqual(away.finished[0].at - asked, 0.1, accuracy: 1e-6)

        // The list service is heard as well: it alone knows this address as the home network.
        let listed = simAtHome()
        listed.exit = otherExit
        listed.exitV6 = nil
        listed.asn = 64510
        listed.asnSeenBy["freeipapi"] = homeNetwork
        listed.send(.pathChanged)
        listed.advance(60)
        XCTAssertEqual(listed.outcomes, [.homeNetwork])
        XCTAssertTrue(listed.commits.isEmpty)

        // And without a fingerprint the real zone is home whatever the numbers say.
        let plain = SyncSim()
        for service in plain.zones.keys { plain.zones[service] = plain.realZone }
        plain.listZones = nil
        plain.latency["ipwho"] = 3
        plain.send(.manual)
        plain.advance(60)
        XCTAssertEqual(plain.outcomes, [.homeNetwork])
        asked = plain.sent.first { $0.request.endpoint == "ipwho" }?.at ?? 0
        XCTAssertEqual(plain.finished[0].at - asked, 0.1, accuracy: 1e-6)
    }

    func testAFingerprintOfAnotherSchemeCountsAsNone() {
        let sim = simAtHome()
        sim.state.persisted.home?.scheme = HomeFingerprint.currentScheme + 1
        XCTAssertFalse(sim.state.hasHomeFingerprint)
        // In the home /24, in the real zone, with a network number that proves nothing now.
        sim.asn = 64510
        sim.send(.pathChanged)
        sim.advance(30)
        // Not recognised by its prefix, so the services are asked; the real zone alone makes it home.
        XCTAssertEqual(sim.asked.filter(isGeolocation).count, 4)
        XCTAssertEqual(sim.outcomes, [.homeNetwork])
        XCTAssertTrue(sim.commits.isEmpty)
    }

    func testInTheHomeNetworkTheDisguiseStaysAndPollingStops() {
        let sim = SyncSim()
        sim.managedAppRunning = true
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])

        // The VPN drops: the exit is now in the real zone.
        sim.exit = homeAddress
        for service in sim.zones.keys { sim.zones[service] = sim.realZone }
        sim.listZones = [sim.realZone]
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes.last, .homeNetwork)
        // The disguise is kept: no zone is handed to the engine, least of all the real one.
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertEqual(sim.state.lastCommitted?.zone, losAngeles)
        XCTAssertEqual(sim.state.status?.outcome.attention, .homeNetwork)
        XCTAssertFalse(SyncOutcome.homeNetwork.confirmsExit)

        // Polling has stopped although a managed app is running: no wake-up is asked for, and
        // nothing is started when the platform has the machine look at the clock anyway.
        let runs = sim.outcomes.count
        XCTAssertNil(sim.wakeAt)
        sim.advance(7200)
        sim.send(.tick)
        sim.advance(60)
        XCTAssertEqual(sim.outcomes.count, runs)
        XCTAssertNil(sim.wakeAt)

        // It is looked at again on a path change, a wake, a manual sync and an app launch.
        for event in [SyncEvent.pathChanged, .woke, .manual, .appLaunching] {
            let before = sim.outcomes.count
            sim.send(event)
            sim.advance(60)
            XCTAssertEqual(sim.outcomes.count, before + 1, "\(event)")
            XCTAssertEqual(sim.outcomes.last, .homeNetwork, "\(event)")
        }

        // The VPN is back: committed again, and polling resumes.
        connectVPN(sim, exit: otherExit)
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes.last, .committed(losAngeles))
        XCTAssertNotNil(sim.wakeAt)
        let before = sim.outcomes.count
        sim.advance(1300)
        XCTAssertEqual(sim.outcomes.count, before + 2)
    }

    // MARK: Failures

    func testOfflineKeepsThePreviousZone() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(30)
        sim.clear()

        sim.exit = nil
        sim.send(.pathChanged)
        sim.advance(60)
        // Every IPv4 echo endpoint is tried once; then the run gives up.
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon", "akamai", "ipify", "cloudflare-v4-literal", "cloudflare-trace"])
        XCTAssertEqual(sim.outcomes, [.unavailable])
        XCTAssertTrue(sim.commits.isEmpty)
        XCTAssertEqual(sim.state.lastCommitted?.zone, losAngeles)
        XCTAssertFalse(SyncOutcome.unavailable.confirmsExit)
        // Being offline is not held against the endpoints.
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
    }

    func testRefusedEndpointsAreLeftAloneForAnHour() {
        let sim = SyncSim()
        sim.replies["icanhazip-v4"] = .failure(.http(403))
        sim.replies["ipinfo"] = .failure(.http(429))
        sim.send(.manual)
        let refusedAt = sim.now + 0.1
        sim.advance(30)

        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertEqual(Set(sim.state.persisted.cooldowns.keys), ["icanhazip-v4", "ipinfo"])
        XCTAssertEqual(sim.state.persisted.cooldowns["icanhazip-v4"] ?? 0, refusedAt + 3600, accuracy: 1e-6)
        // The cool-down goes to disk in the step that set it.
        XCTAssertEqual(sim.persistCount, 2)
        XCTAssertTrue(sim.logs.contains("sync: icanhazip-v4 failed (http 403)"))
        XCTAssertTrue(sim.logs.contains("sync: ipinfo failed (http 429)"))

        // The services have recovered, but for an hour nobody asks them.
        sim.replies = [:]
        sim.clear()
        var exits = ["198.51.100.23", "203.0.113.50", "198.51.100.99"]
        while sim.now < refusedAt + 3500 {
            sim.exit = exits.removeFirst()
            exits.append(sim.exit ?? "")
            sim.send(.manual)
            sim.advance(1100)
        }
        XCTAssertGreaterThanOrEqual(sim.outcomes.count, 3)
        XCTAssertTrue(sim.outcomes.allSatisfy { $0 == .committed(losAngeles) })
        XCTAssertFalse(sim.asked.contains("icanhazip-v4"))
        XCTAssertFalse(sim.asked.contains("ipinfo"))
        XCTAssertEqual(sim.asked.first, "amazon")

        // After the hour they are asked again, and the entries are gone from the persisted part.
        sim.advance(refusedAt + 3601 - sim.now)
        sim.clear()
        sim.exit = "203.0.113.7"
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.asked.first, "icanhazip-v4")
        XCTAssertTrue(sim.asked.contains("ipinfo"))
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
        XCTAssertEqual(sim.persistCount, 1)
    }

    func testOtherFailuresDoNotCoolAnEndpointDown() {
        for failure in [SyncFailure.http(500), .http(404), .http(503), .timeout, .noRoute, .undecodable] {
            let sim = SyncSim()
            sim.replies["icanhazip-v4"] = .failure(failure)
            sim.replies["geojs"] = .failure(failure)
            sim.send(.manual)
            sim.advance(30)
            XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty, "\(failure)")
            XCTAssertEqual(sim.persistCount, 0, "\(failure)")
            XCTAssertEqual(sim.commits, [losAngeles], "\(failure)")
        }
    }

    func testCoolDownsSurviveARestart() throws {
        let sim = SyncSim()
        sim.replies["icanhazip-v4"] = .failure(.http(429))
        sim.send(.manual)
        sim.advance(30)
        let data = try StateCoding.encode(sim.state.persisted)

        let restarted = SyncSim()
        restarted.now = sim.now
        restarted.state = SyncState(persisted: try StateCoding.decode(SyncPersisted.self, from: data))
        restarted.send(.manual)
        restarted.advance(30)
        XCTAssertFalse(restarted.asked.contains("icanhazip-v4"))
        XCTAssertEqual(restarted.asked.first, "amazon")
    }

    func testTooFewGeolocationServicesIsUnavailableBeforeMoreIsAsked() {
        let sim = SyncSim()
        sim.replies["geojs"] = .failure(.http(429))
        sim.replies["ipwho"] = .failure(.http(403))
        sim.send(.manual)
        sim.advance(30)
        // Only one of the three gave an answer.
        XCTAssertEqual(sim.outcomes, [.uncertain])
        XCTAssertEqual(Set(sim.state.persisted.cooldowns.keys), ["geojs", "ipwho"])
        sim.clear()

        // With one single-zone service left, a changed exit cannot be located: the run stops
        // after the first echo, before the address is shown to anyone else.
        sim.exit = otherExit
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.outcomes, [.unavailable])
        XCTAssertTrue(sim.commits.isEmpty)
    }

    func testWithoutASecondEchoEndpointTheRunIsUnavailable() {
        let sim = SyncSim()
        sim.config.endpoints.removeAll { $0.decoder.role == .echo && $0.id != "amazon" }
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["amazon"])
        XCTAssertEqual(sim.outcomes, [.unavailable])

        // No endpoints at all, or no usable echo endpoint: nothing is asked.
        let empty = SyncSim()
        empty.config.endpoints = []
        empty.send(.manual)
        XCTAssertTrue(empty.sent.isEmpty)
        XCTAssertEqual(empty.outcomes, [.unavailable])
    }

    func testEndpointsRemovedDuringARun() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(1)
        XCTAssertEqual(sim.state.run?.phase, .recheckWait)
        // The list is edited while the run waits for its recheck: one single-zone service is left.
        sim.config.endpoints.removeAll { $0.id == "geojs" || $0.id == "ipinfo" }
        sim.advance(30)
        XCTAssertFalse(sim.asked.contains(where: isGeolocation))
        XCTAssertEqual(sim.outcomes, [.unavailable])

        // The endpoint that gave the address is gone: the one that confirmed it does the recheck.
        let other = SyncSim()
        other.send(.manual)
        other.advance(1)
        other.config.endpoints.removeAll { $0.id == "icanhazip-v4" }
        other.advance(30)
        XCTAssertEqual(Array(other.asked.prefix(3)), ["icanhazip-v4", "amazon", "amazon"])
        XCTAssertEqual(other.commits, [losAngeles])
    }

    func testAVeryLongListIsCutOff() {
        let sim = SyncSim()
        sim.exit = nil
        sim.config.endpoints = (0..<100).map {
            SyncEndpoint(id: "echo-\($0)", url: "https://echo\($0).example/", decoder: .plainAddress, family: .ipv4)
        }
        sim.send(.manual)
        sim.advance(60)
        XCTAssertEqual(sim.sent.count, 32)
        XCTAssertEqual(sim.outcomes, [.unavailable])
    }

    func testTheSecondEchoHasToComeFromAnotherHost() {
        let sim = SyncSim()
        sim.config.endpoints = [
            SyncEndpoint(id: "one", url: "https://echo.example/", decoder: .plainAddress, family: .ipv4),
            SyncEndpoint(id: "same", url: "https://echo.example/", decoder: .plainAddress, family: .ipv4),
            SyncEndpoint(id: "same-host", url: "https://Echo.Example/again?x=1", decoder: .plainAddress, family: .ipv4),
            SyncEndpoint(id: "same-host-too", url: "https://echo.example?again=1", decoder: .plainAddress, family: .ipv4),
            SyncEndpoint(id: "other", url: "https://echo.example.net/", decoder: .jsonIP, family: .ipv4),
        ] + SyncEndpoint.defaults.filter { $0.decoder.role != .echo }
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(Array(sim.asked.prefix(3)), ["one", "other", "one"])
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testWithoutTheRealZoneNothingIsAsked() {
        let sim = SyncSim()
        sim.realZone = ""
        sim.send(.manual)
        sim.advance(30)
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.outcomes, [.unavailable])
    }

    // MARK: Requests

    func testARequestWithoutAnAnswerTimesOut() {
        let sim = SyncSim()
        let start = sim.now
        sim.replies["icanhazip-v4"] = .silence
        sim.send(.manual)
        XCTAssertEqual(sim.sent[0].request.deadline, start + 8)
        // The machine asks to be woken at the deadline, and nothing happens before it.
        XCTAssertEqual(sim.wakeAt, start + 8)
        sim.advance(7.99)
        XCTAssertEqual(sim.sent.count, 1)
        sim.advance(0.02)
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "amazon"])
        XCTAssertEqual(sim.sent[1].at, start + 8)
        XCTAssertTrue(sim.logs.contains("sync: icanhazip-v4 failed (timeout)"))

        // The answer that comes after all is not waited for any more.
        let state = sim.state
        sim.send(.answer(requestID: 1, result: .body(Data("198.51.100.200\n".utf8))))
        XCTAssertEqual(sim.state, state)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testEveryRequestHasItsOwnDeadline() {
        let sim = SyncSim()
        sim.replies["geojs"] = .silence
        sim.replies["ipinfo"] = .silence
        sim.replies["freeipapi"] = .silence
        sim.send(.manual)
        sim.advance(30)
        // Only one of the three single-zone services answered: once the others have timed out, uncertain.
        XCTAssertEqual(sim.outcomes, [.uncertain])
        let asked = sim.sent.first { $0.request.endpoint == "geojs" }?.at ?? 0
        XCTAssertEqual(sim.finished[0].at, asked + 8)
        XCTAssertEqual(sim.logs.filter { $0.hasSuffix("failed (timeout)") }.count, 2)
    }

    func testStaleAnswersAreIgnored() {
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
        let tokyo = Data(SyncSim.zoneBody(.geojs, about: otherExit, zone: "Asia/Tokyo", asn: 64510).utf8)
        let echo = Data("192.0.2.9\n".utf8)

        // With no run in progress: an id of the finished run, an id never issued, nonsense ids.
        var state = sim.state
        for id in [1, 4, 7, 8, 500, 0, -1, Int.max] {
            sim.send(.answer(requestID: id, result: .body(tokyo)))
            sim.send(.answer(requestID: id, result: .failure(.http(403))))
            XCTAssertEqual(sim.state, state, "id \(id)")
        }

        // During the next run: ids of the previous run, and an id that is still to be issued.
        sim.exit = otherExit
        sim.send(.manual)
        sim.advance(1)
        XCTAssertTrue(sim.state.isRunning)
        state = sim.state
        for id in [1, 3, 7, sim.state.nextRequestID, sim.state.nextRequestID + 5] {
            sim.send(.answer(requestID: id, result: .body(echo)))
            sim.send(.answer(requestID: id, result: .failure(.http(429))))
            XCTAssertEqual(sim.state, state, "id \(id)")
        }
        // The same answer twice: the second one finds nothing waiting.
        sim.duplicateAnswers = true
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles, losAngeles])
        XCTAssertEqual(sim.outcomes.count, 2)
        XCTAssertTrue(sim.state.persisted.cooldowns.isEmpty)
    }

    func testAnswersToAnAbandonedRunAreIgnored() {
        let sim = SyncSim()
        // The first run is slow, and what it would learn is the old network.
        sim.defaultLatency = 3
        for service in sim.zones.keys { sim.zones[service] = "Asia/Tokyo" }
        sim.listZones = ["Asia/Tokyo"]
        sim.send(.manual)
        sim.advance(1)
        XCTAssertEqual(sim.sent.count, 1)

        // Its echo is still on the way when the network changes.
        sim.send(.pathChanged)
        sim.defaultLatency = 0.1
        connectVPN(sim, exit: otherExit)
        sim.advance(60)

        // The late answer met a machine that was not waiting for it.
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertTrue(sim.sent.filter { isGeolocation($0.request.endpoint) }.allSatisfy { $0.request.url.contains(otherExit) })
        XCTAssertEqual(sim.state.lastCommitted?.address, IPAddress(otherExit))
    }

    func testRequestIdentifiersAreNeverReused() {
        let sim = SyncSim()
        sim.managedAppRunning = true
        for exit in ["203.0.113.7", otherExit, "203.0.113.7", "192.0.2.9"] {
            sim.exit = exit
            sim.send(.pathChanged)
            sim.advance(40)
        }
        let ids = sim.sent.map(\.request.id)
        XCTAssertEqual(ids, Array(1...ids.count))
        XCTAssertGreaterThan(ids.count, 20)
    }

    // MARK: Privacy

    func testThePersistedPartHoldsNoAddress() throws {
        let sim = simAtHome()
        connectVPN(sim, v6: "2001:db8:bbbb::5")
        sim.replies["akamai"] = .failure(.http(429))
        sim.replies["icanhazip-v4"] = .failure(.http(403))
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
        XCTAssertNotNil(sim.state.lastCommitted)

        let text = String(decoding: try StateCoding.encode(sim.state.persisted), as: UTF8.self)
        // The salt, three digests and the cool-down deadlines. No address, no prefix, no network number.
        for secret in ["192.0.2", "203.0.113", "198.51.100", "2001:", "db8:", "aaaa:", "bbbb:", "64500", "64510", homeAddress, homeAddressV6] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(text.contains(SyncSim.salt))
        XCTAssertTrue(text.contains("\"icanhazip-v4\""))

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["cooldowns", "home"])
        let home = try XCTUnwrap(object["home"] as? [String: Any])
        XCTAssertEqual(home.keys.sorted(), ["asns", "ipv4", "ipv6", "salt", "scheme"])

        // Everything else is gone after a restart; the fingerprint and the cool-downs are back.
        let restored = SyncState(persisted: try StateCoding.decode(SyncPersisted.self, from: Data(text.utf8)))
        XCTAssertEqual(restored.persisted, sim.state.persisted)
        XCTAssertNil(restored.lastCommitted)
        XCTAssertNil(restored.status)
        XCTAssertFalse(restored.isRunning)
    }

    func testLogsAndStatusNeverShowAWholeAddress() {
        let secrets = ["192.0.2.", "203.0.113", "198.51.100", "2001:db8:aaaa", "2001:db8:bbbb", homeAddress, homeAddressV6]
        var lines: [String] = []
        func collect(_ sim: SyncSim) {
            lines += sim.logs
            if let status = sim.state.status {
                lines.append(status.summary)
                lines.append(status.exit ?? "")
                lines.append(String(describing: status))
            }
            lines.append(String(describing: sim.state))
            lines += sim.actions.map { String(describing: $0) }
        }

        // A commit, the home network, split routing, an IPv6 bypass, failures of every kind.
        let sim = simAtHome()
        connectVPN(sim, v6: "2001:db8:bbbb::5")
        sim.send(.pathChanged)
        sim.advance(30)
        collect(sim)
        sim.exitSeenBy["amazon"] = otherExit
        sim.exit = "203.0.113.200"
        sim.send(.manual)
        sim.advance(30)
        collect(sim)
        sim.exitSeenBy = [:]
        sim.exitV6 = "2001:db8:aaaa::2"
        sim.replies["icanhazip-v4"] = .failure(.http(403))
        sim.replies["geojs"] = .body("203.0.113.200")
        sim.send(.manual)
        sim.advance(30)
        collect(sim)
        sim.exit = "192.0.2.77"
        sim.send(.manual)
        sim.advance(30)
        collect(sim)
        // And a run that is under way, with the exit address in its state.
        sim.exit = "203.0.113.200"
        sim.exitV6 = nil
        sim.send(.manual)
        sim.advance(0.15)
        XCTAssertNotNil(sim.state.run?.first)
        collect(sim)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles), .splitRouting, .ipv6Bypass, .homeNetwork])

        XCTAssertGreaterThan(lines.count, 40)
        for line in lines {
            for secret in secrets {
                XCTAssertFalse(line.contains(secret), "\(secret) in: \(line)")
            }
        }
        // The exit does appear, in its truncated form.
        XCTAssertTrue(lines.contains("sync: committed America/Los_Angeles (exit 203.0.x.x)"))
        XCTAssertTrue(lines.contains("sync: home network (exit 192.0.x.x)"))
        XCTAssertTrue(lines.contains("home network (exit 192.0.x.x)"))
        XCTAssertTrue(lines.contains("192.0.x.x"))
    }

    func testPrintingARequestDoesNotShowItsAddress() {
        let request = SyncRequest(id: 4, endpoint: "geojs", url: "https://get.geojs.io/v1/ip/geo/203.0.113.7.json",
                                  family: .ipv4, deadline: 8)
        XCTAssertEqual("\(request)", "request 4 to geojs")
        for printed in [String(describing: request), String(reflecting: request), "\(SyncAction.request(request))", "\([request])"] {
            XCTAssertFalse(printed.contains("203"), printed)
        }
    }

    // MARK: The exit check for keep-warm

    func testOnlyANonHomeExitConfirms() {
        let app = "com.example.browser"
        XCTAssertEqual(Sync.exitChecked(app, by: .committed("Asia/Tokyo")), .exitChecked(bundleID: app, confirmed: true))
        XCTAssertEqual(Sync.exitChecked(app, by: .unchanged), .exitChecked(bundleID: app, confirmed: true))
        for outcome in [SyncOutcome.homeNetwork, .splitRouting, .ipv6Bypass, .unstable, .uncertain, .unavailable] {
            XCTAssertEqual(Sync.exitChecked(app, by: outcome), .exitChecked(bundleID: app, confirmed: false), "\(outcome)")
        }
    }

    func testAnExitCheckIsAnsweredByAFreshRun() {
        let app = "com.example.browser"
        let sim = SyncSim()
        sim.send(.exitCheckRequested(app))
        XCTAssertEqual(sim.sent.count, 1)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(sim.actions.filter { $0 == .exitChecked(bundleID: app, confirmed: true) }.count, 1)
        XCTAssertTrue(sim.actions.compactMap(\.engineEvent).contains(.exitChecked(bundleID: app, confirmed: true)))

        // Asked again later: a new run, one echo, the same exit as before.
        sim.clear()
        sim.send(.exitCheckRequested(app))
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertEqual(sim.outcomes, [.unchanged])
        XCTAssertEqual(sim.exitChecks, [true])

        // At home, offline, on two exits: not confirmed.
        let spoilers: [(SyncSim) -> Void] = [
            { sim in sim.exit = nil },
            { sim in sim.exit = "198.51.100.23"; sim.exitSeenBy["amazon"] = "192.0.2.9" },
            { sim in
                sim.exit = "198.51.100.23"
                for id in sim.zones.keys { sim.zones[id] = sim.realZone }
                sim.listZones = [sim.realZone]
            },
        ]
        for spoil in spoilers {
            let other = SyncSim()
            other.send(.manual)
            other.advance(30)
            other.clear()
            spoil(other)
            other.send(.exitCheckRequested(app))
            other.advance(60)
            XCTAssertEqual(other.outcomes.count, 1)
            XCTAssertEqual(other.exitChecks, [false], "\(other.outcomes)")
        }
    }

    func testAnExitCheckIsNotAnsweredByARunThatBeganBeforeIt() {
        let app = "com.example.browser"
        let sim = SyncSim()
        sim.send(.manual)
        sim.advance(1)
        XCTAssertTrue(sim.state.isRunning)

        sim.send(.exitCheckRequested(app))
        sim.advance(5)
        // The run that was under way has ended, and has not answered.
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertTrue(sim.exitChecks.isEmpty)

        // The next run is the fresh one.
        let ended = sim.finished[0].at
        sim.advance(30)
        XCTAssertEqual(sim.sent[7].at, ended + 15)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles), .unchanged])
        XCTAssertEqual(sim.exitChecks, [true])
    }

    func testAnExitCheckOutlivesARunThatIsAbandoned() {
        let app = "com.example.browser"
        // The run that was to answer is abandoned because the network changes.
        let sim = SyncSim()
        sim.send(.exitCheckRequested(app))
        sim.advance(1)
        XCTAssertTrue(sim.state.isRunning)
        sim.send(.pathChanged)
        XCTAssertTrue(sim.exitChecks.isEmpty)
        sim.advance(30)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(sim.exitChecks, [true])

        // The run that was to answer was recording the home network, and that is withdrawn.
        // Nothing else calls for a run, but the check is still owed one.
        let recording = SyncSim()
        recording.defaultLatency = 3
        recording.send(.pathChanged)
        recording.send(.recordHome(salt: SyncSim.salt))
        recording.send(.exitCheckRequested(app))
        recording.advance(11)
        XCTAssertTrue(recording.state.isRunning)
        recording.send(.forgetHome)
        XCTAssertFalse(recording.state.isRunning)
        XCTAssertTrue(recording.exitChecks.isEmpty)
        recording.defaultLatency = 0.1
        recording.advance(30)
        XCTAssertEqual(recording.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(recording.exitChecks, [true])
        XCTAssertNil(recording.state.persisted.home)
    }

    func testAnExitCheckWaitsForTheNetworkToSettle() {
        let sim = SyncSim()
        let start = sim.now
        sim.send(.toolStarted)
        sim.send(.exitCheckRequested("com.example.browser"))
        XCTAssertTrue(sim.sent.isEmpty)
        sim.advance(30)
        XCTAssertEqual(sim.sent.first?.at, start + 10)
        XCTAssertEqual(sim.exitChecks, [true])
    }

    func testAnExitCheckThatNoRunAnswersInTimeIsNotConfirmed() {
        let app = "com.example.browser"
        let sim = SyncSim()
        let start = sim.now
        sim.send(.pathChanged)
        sim.send(.exitCheckRequested(app))
        // The network does not hold still for more than a minute.
        for _ in 0..<20 {
            sim.advance(4)
            sim.send(.pathChanged)
        }
        XCTAssertEqual(sim.exitChecks, [false])
        let answered = sim.timeline.first { $0.action == .exitChecked(bundleID: app, confirmed: false) }?.at
        XCTAssertEqual(answered, start + 60)
        XCTAssertTrue(sim.sent.isEmpty)
        // Once given, the answer is not given again, not even by the run that comes in the end.
        sim.advance(120)
        XCTAssertEqual(sim.outcomes, [.committed(losAngeles)])
        XCTAssertEqual(sim.exitChecks, [false])
    }

    func testEachAppGetsOneAnswer() {
        let sim = SyncSim()
        sim.send(.pathChanged)
        sim.send(.exitCheckRequested("com.example.one"))
        sim.send(.exitCheckRequested("com.example.two"))
        sim.send(.exitCheckRequested("com.example.one"))
        sim.advance(30)
        let answers = sim.actions.compactMap { action -> String? in
            if case .exitChecked(let bundleID, let confirmed) = action { return "\(bundleID) \(confirmed)" }
            return nil
        }
        XCTAssertEqual(answers.sorted(), ["com.example.one true", "com.example.two true"])
        XCTAssertEqual(sim.outcomes.count, 1)
    }

    // MARK: The clock

    func testAClockSetBackDoesNotStopTheMachine() {
        let sim = SyncSim()
        sim.managedAppRunning = true
        sim.replies["ipinfo"] = .failure(.http(429))
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])

        // The wall clock goes back a day.
        sim.now -= 86_400
        let start = sim.now
        sim.exit = otherExit
        sim.send(.manual)
        sim.advance(60)
        // The run is not put off until the old time comes round again, and neither is the cool-down.
        XCTAssertEqual(sim.sent[7].at, start + 15)
        XCTAssertEqual(sim.commits, [losAngeles, losAngeles])
        XCTAssertLessThanOrEqual(sim.state.persisted.cooldowns["ipinfo"] ?? 0, start + 3600)
        // Polling goes on from the new time.
        let runs = sim.outcomes.count
        sim.advance(1300)
        XCTAssertEqual(sim.outcomes.count, runs + 2)
    }

    func testAClockSetBackDuringARun() {
        let sim = SyncSim()
        sim.replies["icanhazip-v4"] = .silence
        sim.send(.manual)
        sim.advance(1)
        sim.now -= 10_000
        let start = sim.now
        sim.send(.tick)
        // The request in flight gets a full timeout from the new time, not the old deadline.
        XCTAssertEqual(sim.wakeAt, start + 8)
        sim.advance(30)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testAClockSetBackWhileWaiting() {
        // Waiting for the network to settle.
        let settling = SyncSim()
        settling.send(.pathChanged)
        settling.advance(2)
        settling.now -= 5000
        var start = settling.now
        settling.send(.tick)
        XCTAssertEqual(settling.wakeAt, start + 10)
        settling.advance(30)
        XCTAssertEqual(settling.sent.first?.at, start + 10)
        XCTAssertEqual(settling.commits, [losAngeles])

        // Waiting for the pause before the recheck.
        let rechecking = SyncSim()
        rechecking.send(.manual)
        rechecking.advance(1)
        XCTAssertEqual(rechecking.state.run?.phase, .recheckWait)
        rechecking.now -= 5000
        start = rechecking.now
        rechecking.send(.tick)
        XCTAssertEqual(rechecking.wakeAt, start + 2.5)
        rechecking.advance(30)
        XCTAssertEqual(rechecking.sent[2].at, start + 2.5)
        XCTAssertEqual(rechecking.commits, [losAngeles])

        // Waiting to try again after an unstable run.
        let retrying = SyncSim()
        retrying.send(.manual)
        retrying.advance(1)
        retrying.exit = otherExit
        retrying.advance(5)
        XCTAssertEqual(retrying.outcomes, [.unstable])
        retrying.now -= 5000
        start = retrying.now
        retrying.send(.tick)
        XCTAssertEqual(retrying.wakeAt, start + 30)
        retrying.advance(60)
        XCTAssertEqual(retrying.sent[3].at, start + 30)
        XCTAssertEqual(retrying.commits, [losAngeles])

        // Waiting for an exit check to be answered.
        let checking = SyncSim()
        checking.send(.pathChanged)
        checking.send(.exitCheckRequested("com.example.browser"))
        checking.advance(2)
        checking.now -= 5000
        start = checking.now
        checking.send(.pathChanged)
        for _ in 0..<20 {
            checking.advance(4)
            checking.send(.pathChanged)
        }
        XCTAssertEqual(checking.exitChecks, [false])
        XCTAssertEqual(checking.timeline.first { $0.action == .exitChecked(bundleID: "com.example.browser", confirmed: false) }?.at, start + 60)
    }

    // MARK: No path yields the real zone

    /// Many scripted situations, most of them broken in some way. Whatever happens, a zone that
    /// leaves the machine must have been named by two geolocation answers about the current
    /// exit, and the real zone only leaves it when a recorded fingerprint shows the exit to be
    /// another network than home.
    func testNoPathYieldsTheRealZone() throws {
        enum Service: Equatable {
            case zone(String)
            case failure(SyncFailure)
            case silence
            case garbage
            case aboutAnotherAddress
        }

        let realZone = "Asia/Shanghai"
        let elsewhere = ["America/Los_Angeles", "Asia/Tokyo", "Europe/London"]
        let services = ["geojs", "ipinfo", "ipwho"]
        let kinds: [String: DecoderKind] = ["geojs": .geojs, "ipinfo": .ipinfo, "ipwho": .ipwhois]
        let exits: [String?] = [homeAddress, "192.0.2.199", otherExit, "203.0.113.7", "203.0.113.7", nil]
        let failures: [SyncFailure] = [.http(500), .http(403), .http(429), .timeout, .noRoute]
        let triggers: [SyncEvent] = [.pathChanged, .manual, .woke, .appLaunching, .toolStarted, .exitCheckRequested("com.example.app")]

        var dice = Dice(state: 20_261_128)
        var committedElsewhere = 0
        var committedRealZone = 0
        var seen: Set<String> = []

        for round in 0..<250 {
            let sim = SyncSim()
            sim.realZone = realZone
            let fingerprint = dice.chance(1, in: 2)
            if fingerprint {
                sim.exit = homeAddress
                sim.exitV6 = dice.chance(1, in: 2) ? homeAddressV6 : nil
                sim.asn = homeNetwork
                sim.zones = ["geojs": realZone, "ipinfo": realZone, "ipwho": realZone]
                sim.listZones = [realZone]
                sim.recordHome()
                XCTAssertTrue(sim.state.hasHomeFingerprint, "round \(round)")
            }
            sim.duplicateAnswers = dice.chance(1, in: 4)

            for episode in 0..<6 {
                // The network only changes while the machine is idle (see the end of the loop).
                XCTAssertFalse(sim.state.isRunning)
                sim.clear()

                // A network: an exit, what each echo endpoint sees, what each service says about it.
                let exit = dice.pick(exits)
                sim.exit = exit
                sim.exitV6 = dice.pick([nil, homeAddressV6, "2001:db8:bbbb::5"])
                sim.exitSeenBy = dice.chance(1, in: 8) ? [dice.pick(["icanhazip-v4", "amazon", "akamai"]): "192.0.2.9"] : [:]
                let asn: Int? = dice.pick([homeNetwork, 64510, 64510, nil])
                sim.asn = asn
                // Most of the time most services name one zone, and half the time that is the real one.
                let mood = dice.chance(1, in: 2) ? realZone : dice.pick(elsewhere)
                var script: [String: Service] = [:]
                sim.replies = [:]
                sim.queued = [:]
                sim.zones = [:]
                for id in services {
                    let service: Service
                    switch dice.below(12) {
                    case 0...6: service = .zone(mood)
                    case 7: service = .zone(dice.pick(elsewhere + [realZone, "Europe/Nowhere"]))
                    case 8: service = .failure(dice.pick(failures))
                    case 9: service = .silence
                    case 10: service = .garbage
                    default: service = .aboutAnotherAddress
                    }
                    script[id] = service
                    switch service {
                    case .zone(let zone): sim.zones[id] = zone
                    case .failure(let failure): sim.replies[id] = .failure(failure)
                    case .silence: sim.replies[id] = .silence
                    case .garbage: sim.replies[id] = .body(dice.pick(["", "{}", "<html>", "null", "{\"timezone\":\"\(realZone)\""]))
                    case .aboutAnotherAddress:
                        // A trap: a well-formed answer naming the real zone, about some other address.
                        sim.replies[id] = .body(SyncSim.zoneBody(kinds[id] ?? .geojs, about: "198.51.100.250", zone: realZone, asn: 64510))
                    }
                }
                let list: [String]?
                switch dice.below(6) {
                case 0: list = nil
                case 1: list = [dice.pick(elsewhere)]
                default: list = [mood, dice.pick(elsewhere)]
                }
                sim.listZones = list
                if dice.chance(1, in: 6) { sim.replies[dice.pick(["icanhazip-v4", "amazon"])] = .failure(dice.pick(failures)) }
                if dice.chance(1, in: 10) { sim.queued["icanhazip-v4"] = [nil, .body("192.0.2.9\n")] }
                sim.managedAppRunning = dice.chance(1, in: 2)

                // Things happen.
                sim.send(dice.pick(triggers))
                for _ in 0..<dice.below(6) {
                    sim.advance(Double(dice.below(40)) / 10)
                    switch dice.below(5) {
                    case 0: sim.send(.manual)
                    case 1: sim.send(.tick)
                    case 2: sim.send(.appLaunching)
                    case 3: sim.send(.exitCheckRequested("com.example.app"))
                    default:
                        // An answer nobody is waiting for, naming the real zone.
                        var id = dice.below(sim.state.nextRequestID + 20)
                        while sim.state.run?.requests[id] != nil { id += 1000 }
                        let forged = SyncSim.zoneBody(.geojs, about: exit ?? homeAddress, zone: realZone, asn: 64510)
                        sim.send(.answer(requestID: id, result: .body(Data(forged.utf8))))
                    }
                }
                sim.advance(400)
                // A run that began near the end is seen through, so that it is judged by this network.
                var waited = 0
                while sim.state.isRunning, waited < 100 {
                    sim.advance(10)
                    waited += 1
                }

                // What the services said about this exit, as far as it can count.
                let named = services.compactMap { id -> String? in
                    if case .zone(let zone)? = script[id], SyncSim.catalog.canonicalize(zone) != nil { return zone }
                    return nil
                }
                let label = "round \(round) episode \(episode): exit \(exit ?? "none"), \(script), list \(list ?? []), asn \(asn ?? 0), fingerprint \(fingerprint)"
                let atHome = fingerprint && (exit?.hasPrefix("192.0.2.") ?? false)

                for zone in sim.commits {
                    XCTAssertNotNil(exit, label)
                    XCTAssertEqual(SyncSim.catalog.validate(zone), zone, label)
                    XCTAssertGreaterThanOrEqual(named.filter { ZoneCatalog.equivalent($0, zone) }.count, 2, label)
                    if let list = list {
                        XCTAssertTrue(list.contains { ZoneCatalog.equivalent($0, zone) }, label)
                    }
                    XCTAssertFalse(atHome, label)
                    if ZoneCatalog.equivalent(zone, realZone) {
                        XCTAssertTrue(fingerprint, label)
                        XCTAssertNotNil(asn, label)
                        XCTAssertNotEqual(asn, homeNetwork, label)
                        committedRealZone += 1
                    } else {
                        committedElsewhere += 1
                    }
                }
                if atHome {
                    // Recognised by its prefix: never shown to a geolocation service.
                    XCTAssertFalse(sim.asked.contains(where: isGeolocation), label)
                }
                // A keep-warm launch is only ever confirmed by a run that ended on a non-home exit.
                var pending: [Bool] = []
                for action in sim.actions {
                    switch action {
                    case .exitChecked(_, let confirmed): pending.append(confirmed)
                    case .finished(let outcome):
                        for confirmed in pending where confirmed { XCTAssertTrue(outcome.confirmsExit, label) }
                        pending = []
                    default: break
                    }
                }
                XCTAssertFalse(pending.contains(true), label)
                for outcome in sim.outcomes { seen.insert(outcome.label.components(separatedBy: " ")[0]) }

                // And nothing of the network reached the persisted part or the log.
                let stored = String(decoding: try StateCoding.encode(sim.state.persisted), as: UTF8.self)
                for line in sim.logs + [stored, sim.state.status?.summary ?? ""] {
                    for secret in ["192.0.2.", "198.51.100", "203.0.113", "2001:db8:aaaa", "2001:db8:bbbb"] {
                        XCTAssertFalse(line.contains(secret), "\(secret) in \(line)")
                    }
                }
            }
        }

        // The scripts were not all of one kind.
        XCTAssertGreaterThan(committedElsewhere, 50)
        XCTAssertGreaterThan(committedRealZone, 5)
        XCTAssertEqual(seen, ["committed", "unchanged", "home", "split", "IPv6", "unstable", "uncertain", "unavailable"])
    }

    // MARK: Configuration and persistence

    func testTheTimingDefaultsAreThoseOfTheDesign() {
        let timing = SyncTiming()
        XCTAssertEqual(timing.settleDelay, 10)
        XCTAssertEqual(timing.minInterval, 15)
        XCTAssertEqual(timing.pollInterval, 600)
        XCTAssertEqual(timing.recheckDelay, 2.5)
        XCTAssertEqual(timing.endpointCooldown, 3600)
        XCTAssertEqual(SyncConfig().timing, timing)
        XCTAssertNil(SyncConfig().referenceSite)
    }

    func testOtherTimingsAreHonoured() {
        let sim = SyncSim()
        sim.config.timing.settleDelay = 3
        sim.config.timing.recheckDelay = 1
        sim.config.timing.requestTimeout = 2
        sim.replies["icanhazip-v4"] = .silence
        let start = sim.now
        sim.send(.pathChanged)
        sim.advance(30)
        XCTAssertEqual(sim.sent[0].at, start + 3)
        XCTAssertEqual(sim.sent[1].at, start + 5)
        XCTAssertEqual(Array(sim.asked.prefix(4)), ["icanhazip-v4", "amazon", "akamai", "amazon"])
        XCTAssertEqual(sim.sent[3].at - sim.sent[1].at, 0.1 + 1, accuracy: 1e-6)
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testTheDefaultEndpointsAreTheServicesTheRecordingFoundUsable() {
        // Name and address of every candidate as experiment S12 recorded them.
        let answered = [
            "akamai": "https://whatismyip.akamai.com/",
            "amazon": "https://checkip.amazonaws.com/",
            "cloudflare-trace": "https://www.cloudflare.com/cdn-cgi/trace",
            "cloudflare-v4-literal": "https://1.1.1.1/cdn-cgi/trace",
            "icanhazip-v4": "https://ipv4.icanhazip.com/",
            "ipify": "https://api.ipify.org/",
            "freeipapi": "https://free.freeipapi.com/api/json/{ip}",
            "geojs": "https://get.geojs.io/v1/ip/geo/{ip}.json",
            "ipinfo": "https://ipinfo.io/{ip}/json",
            "ipwho": "https://ipwho.is/{ip}",
        ]
        // Tried, but the runner had no IPv6: listed without evidence that they answer.
        let unanswered = [
            "cloudflare-v6-literal": "https://[2606:4700:4700::1111]/cdn-cgi/trace",
            "icanhazip-v6": "https://ipv6.icanhazip.com/",
            "ipify-v6": "https://api6.ipify.org/",
        ]
        let defaults = SyncEndpoint.defaults
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0.url) }), answered.merging(unanswered) { a, _ in a })
        XCTAssertEqual(defaults.filter { $0.family == .ipv6 }.map(\.id).sorted(), unanswered.keys.sorted())
        XCTAssertTrue(defaults.allSatisfy(\.isWellFormed))
        XCTAssertTrue(defaults.allSatisfy { $0.url.hasPrefix("https://") })
        // The two services that only answered with an error are not asked.
        XCTAssertFalse(defaults.contains { $0.url.contains("//ipapi.co") || $0.url.contains("reallyfreegeoip") })

        func ids(_ role: EndpointRole, _ family: IPFamily) -> [String] {
            defaults.filter { $0.role == role && $0.family == family }.map(\.id)
        }
        XCTAssertEqual(ids(.echo, .ipv4), ["icanhazip-v4", "amazon", "akamai", "ipify", "cloudflare-v4-literal", "cloudflare-trace"])
        XCTAssertEqual(ids(.echo, .ipv6), ["cloudflare-v6-literal", "icanhazip-v6", "ipify-v6"])
        XCTAssertEqual(ids(.zone, .ipv4), ["geojs", "ipinfo", "ipwho"])
        XCTAssertEqual(ids(.zoneList, .ipv4), ["freeipapi"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0.decoder) }), [
            "akamai": .plainAddress, "amazon": .plainAddress, "ipify": .plainAddress, "icanhazip-v4": .plainAddress,
            "cloudflare-trace": .cloudflareTrace, "cloudflare-v4-literal": .cloudflareTrace,
            "cloudflare-v6-literal": .cloudflareTrace, "icanhazip-v6": .plainAddress, "ipify-v6": .plainAddress,
            "geojs": .geojs, "ipinfo": .ipinfo, "ipwho": .ipwhois, "freeipapi": .freeipapi,
        ])
        XCTAssertEqual(SyncConfig().endpoints, defaults)
    }

    func testEndpointsThatAreNotPlainHTTPSAddressesAreSkipped() {
        func echo(_ id: String, _ url: String) -> SyncEndpoint {
            SyncEndpoint(id: id, url: url, decoder: .plainAddress, family: .ipv4)
        }
        func zone(_ id: String, _ url: String) -> SyncEndpoint {
            SyncEndpoint(id: id, url: url, decoder: .geojs, family: .ipv4)
        }
        let bad = [
            echo("plain-http", "http://echo.example/"), echo("no-scheme", "echo.example"), echo("empty", ""),
            echo("only-scheme", "https://"), echo("space", "https://echo.example/a b"), echo("newline", "https://echo.example/\n"),
            echo("unicode", "https://echo.example/é"), echo("placeholder", "https://echo.example/{ip}"),
            echo("brace", "https://echo.example/{"), echo("", "https://echo.example/"), echo("bad id", "https://echo.example/"),
            echo("reference", "https://echo.example/"), echo(String(repeating: "x", count: 65), "https://echo.example/"),
            echo("long", "https://echo.example/" + String(repeating: "a", count: 500)),
            zone("no-placeholder", "https://geo.example/json"), zone("two-placeholders", "https://geo.example/{ip}/{ip}"),
            zone("other-placeholder", "https://geo.example/{address}"), zone("half", "https://geo.example/{ip"),
            zone("geo-http", "http://geo.example/{ip}"),
        ]
        for endpoint in bad {
            XCTAssertFalse(endpoint.isWellFormed, "\(endpoint.id.debugDescription) \(endpoint.url.debugDescription)")
        }
        XCTAssertTrue(echo("fine", "https://echo.example/").isWellFormed)
        XCTAssertTrue(zone("fine.too_1", "https://geo.example/v1/{ip}?format=json").isWellFormed)

        // In a configuration they are passed over, and a repeated id counts once.
        let sim = SyncSim()
        sim.config.endpoints = bad + [echo("amazon", "https://echo.example/first"), echo("amazon", "https://echo.example/again")]
            + SyncEndpoint.defaults
        sim.send(.manual)
        sim.advance(30)
        XCTAssertEqual(sim.asked, ["amazon", "icanhazip-v4", "amazon", "geojs", "ipinfo", "ipwho", "freeipapi"])
        XCTAssertEqual(sim.sent[0].request.url, "https://echo.example/first")
        XCTAssertEqual(sim.commits, [losAngeles])
    }

    func testAConfigurationFromAnotherVersionStillLoads() throws {
        // Nothing but braces: the defaults.
        XCTAssertEqual(try StateCoding.decode(SyncConfig.self, from: Data("{}".utf8)), SyncConfig())

        // Fields this version does not know, a timing with one value, an endpoint with a decoder
        // from a later version and one that is not an endpoint at all.
        let text = """
        {"somethingNew": true, "referenceSite": "https://reference.example/cdn-cgi/trace",
         "timing": {"pollInterval": 300, "alsoNew": 1},
         "endpoints": [
           {"id": "mine", "url": "https://echo.example/", "decoder": "plainAddress", "family": "ipv4"},
           {"id": "later", "url": "https://geo.example/{ip}", "decoder": "someLaterFormat", "family": "ipv4"},
           {"id": "six", "url": "https://echo6.example/", "decoder": "cloudflareTrace", "family": "ipv6", "note": "x"},
           "not an endpoint", 7, {"id": "half"}
         ]}
        """
        let config = try StateCoding.decode(SyncConfig.self, from: Data(text.utf8))
        XCTAssertEqual(config.referenceSite, "https://reference.example/cdn-cgi/trace")
        XCTAssertEqual(config.timing.pollInterval, 300)
        XCTAssertEqual(config.timing.settleDelay, 10)
        XCTAssertEqual(config.endpoints, [
            SyncEndpoint(id: "mine", url: "https://echo.example/", decoder: .plainAddress, family: .ipv4),
            SyncEndpoint(id: "six", url: "https://echo6.example/", decoder: .cloudflareTrace, family: .ipv6),
        ])
        // An empty list is the user's choice and is kept.
        XCTAssertEqual(try StateCoding.decode(SyncConfig.self, from: Data(#"{"endpoints":[]}"#.utf8)).endpoints, [])

        var edited = SyncConfig()
        edited.referenceSite = "https://reference.example/cdn-cgi/trace"
        edited.timing.minInterval = 20
        edited.endpoints.removeLast()
        XCTAssertEqual(try StateCoding.decode(SyncConfig.self, from: try StateCoding.encode(edited)), edited)
    }

    func testAPersistedPartFromAnotherVersionStillLoads() throws {
        XCTAssertEqual(try StateCoding.decode(SyncPersisted.self, from: Data("{}".utf8)), SyncPersisted())

        let digest = String(repeating: "ab", count: 32)
        let text = #"{"later": [1, 2], "cooldowns": {"geojs": 1800000100.5}, "home": {"salt": "0123456789abcdef", "ipv4": "\#(digest)", "new": 1}}"#
        let persisted = try StateCoding.decode(SyncPersisted.self, from: Data(text.utf8))
        XCTAssertEqual(persisted.cooldowns, ["geojs": 1_800_000_100.5])
        XCTAssertEqual(persisted.home?.salt, "0123456789abcdef")
        XCTAssertEqual(persisted.home?.ipv4, digest)
        XCTAssertNil(persisted.home?.ipv6)
        XCTAssertEqual(persisted.home?.asns, [])
        XCTAssertEqual(persisted.home?.scheme, HomeFingerprint.currentScheme)
        XCTAssertTrue(SyncState(persisted: persisted).hasHomeFingerprint)

        // What cannot be a digest, or has no salt, loads but is not used.
        for home in [#"{"salt": "0123456789abcdef", "ipv4": "abc"}"#, #"{"salt": "", "ipv4": "\#(digest)"}"#,
                     #"{"salt": "0123456789abcdef", "ipv4": "\#(digest)", "scheme": 2}"#] {
            let odd = try StateCoding.decode(SyncPersisted.self, from: Data("{\"home\": \(home)}".utf8))
            XCTAssertNotNil(odd.home, home)
            XCTAssertFalse(SyncState(persisted: odd).hasHomeFingerprint, home)
        }

        // A fingerprint without its digest or its salt is not one.
        XCTAssertThrowsError(try StateCoding.decode(SyncPersisted.self, from: Data(#"{"home": {"salt": "0123456789abcdef"}}"#.utf8)))
        XCTAssertThrowsError(try StateCoding.decode(SyncPersisted.self, from: Data(#"{"home": {"ipv4": "\#(digest)"}}"#.utf8)))

        // Round trip, with a stable encoding.
        let sim = simAtHome()
        sim.replies["geojs"] = .failure(.http(403))
        connectVPN(sim)
        sim.send(.manual)
        sim.advance(30)
        let first = try StateCoding.encode(sim.state.persisted)
        XCTAssertEqual(try StateCoding.decode(SyncPersisted.self, from: first), sim.state.persisted)
        XCTAssertEqual(try StateCoding.encode(sim.state.persisted), first)
    }

    func testAFreshStateIsEmpty() {
        let state = SyncState()
        XCTAssertEqual(state.persisted, SyncPersisted())
        XCTAssertNil(state.status)
        XCTAssertFalse(state.isRunning)
        XCTAssertFalse(state.hasHomeFingerprint)
        // With nothing to do, the machine asks for nothing: no request, no wake-up.
        let sim = SyncSim()
        sim.send(.tick)
        XCTAssertTrue(sim.lastStep.isEmpty)
        sim.send(.answer(requestID: 1, result: .failure(.timeout)))
        XCTAssertTrue(sim.lastStep.isEmpty)
        XCTAssertEqual(sim.state, state)
    }
}

private extension SyncSim {
    /// The actions of the step in which an action matching `test` was returned.
    func lastStepContaining(_ test: (SyncAction) -> Bool) -> [SyncAction] {
        guard let hit = timeline.last(where: { test($0.action) }) else { return [] }
        return timeline.filter { $0.step == hit.step }.map(\.action)
    }
}
