import XCTest
@testable import ZCCore

/// The agent's fake-IP word and the DNS servers it is a word on (review LOCK-1): how the report
/// carries them across the channel, what the helper makes of a report without them, and the two
/// halves together around a change of the network.
final class DNSWordBindingTests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "America/Los_Angeles", "UTC"])
    private let userHome = "/Users/someone"
    private let t0: Timestamp = 1_800_000_000

    private func decode(_ text: String) -> Result<HelperRequest, HelperMessageError> {
        do {
            return .success(try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome))
        } catch let error as HelperMessageError {
            return .failure(error)
        } catch {
            return .failure(.malformed)
        }
    }

    private func heartbeat(_ fields: String) -> String {
        #"{"request":"heartbeat","report":{"version":"0.3.1","exit":{"state":"unconfirmed"},"launchedPids":[]"# + fields + "}}"
    }

    // MARK: - The channel

    func testTheReportCarriesTheDigestAcrossTheChannel() throws {
        let digest = DNSProbe.digest(servers: ["127.0.0.1"])
        let report = AgentReport(version: "0.3.1", exit: .unconfirmed, dnsFakeIP: true, dnsServersDigest: digest)
        let data = try HelperChannel.encode(.heartbeat(report))
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"report":{"dnsFakeIP":true,"dnsServersDigest":""# + digest
                       + #"","exit":{"state":"unconfirmed"},"launchedPids":[],"version":"0.3.1"},"request":"heartbeat"}"#)
        XCTAssertEqual(try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome), .heartbeat(report))
        // No address is in it: the digest is all the helper is told about the servers.
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("127.0.0.1"))
        // Without a word there is nothing to say about servers.
        let bare = try HelperChannel.encode(.heartbeat(AgentReport(version: "0.3.1", exit: .unconfirmed)))
        XCTAssertFalse(String(decoding: bare, as: UTF8.self).contains("dnsServersDigest"))
    }

    /// A report without the field is one of an agent from before it existed: it is read as before,
    /// and its DNS word is one about servers not known.
    func testAReportWithoutTheDigestIsReadAndItsWordIsNotTaken() throws {
        guard case .success(.heartbeat(let report)) = decode(heartbeat(#","dnsFakeIP":true,"locationServicesEnabled":false"#)) else {
            return XCTFail("a report of the form before 0.3.1 must still be read")
        }
        XCTAssertEqual(report.dnsFakeIP, true)
        XCTAssertNil(report.dnsServersDigest)
        XCTAssertNil(HelperLoop.probedFakeIP(report: report, dnsServers: ["127.0.0.1"]))
        XCTAssertNil(HelperLoop.probedFakeIP(report: report, dnsServers: []))
    }

    func testOnlyADigestOfItsFormIsTaken() {
        let digest = DNSProbe.digest(servers: ["127.0.0.1"])
        guard case .success = decode(heartbeat(#","dnsFakeIP":true,"dnsServersDigest":""# + digest + "\"")) else { return XCTFail("a digest") }
        // A digest without a word is read; there is nothing it could be about.
        guard case .success(.heartbeat(let alone)) = decode(heartbeat(#","dnsServersDigest":""# + digest + "\"")) else {
            return XCTFail("a digest alone")
        }
        XCTAssertNil(HelperLoop.probedFakeIP(report: alone, dnsServers: ["127.0.0.1"]))
        // "null" is none, as for the report's other fields that may be missing: the word is not taken.
        guard case .success(.heartbeat(let none)) = decode(heartbeat(#","dnsFakeIP":true,"dnsServersDigest":null"#)) else {
            return XCTFail("null")
        }
        XCTAssertNil(none.dnsServersDigest)
        XCTAssertNil(HelperLoop.probedFakeIP(report: none, dnsServers: ["127.0.0.1"]))
        // Anything else in its place is no report: a list of addresses, a shorter or longer text,
        // capitals, another type.
        for value in [#"["127.0.0.1"]"#, #""127.0.0.1""#, "\"\"", "\"" + digest.dropLast() + "\"", "\"" + digest + "0\"",
                      "\"" + digest.uppercased() + "\"", "\"" + String(repeating: "z", count: 64) + "\"", "true", "7"] {
            guard case .failure(let error) = decode(heartbeat(#","dnsFakeIP":true,"dnsServersDigest":"# + value)) else {
                XCTFail("taken: \(value)")
                continue
            }
            XCTAssertEqual(error, .malformed, value)
        }
        XCTAssertThrowsError(try AgentReport(version: "0.3.1", exit: .unconfirmed, dnsFakeIP: true, dnsServersDigest: "127.0.0.1")
            .validate(catalog: catalog))
        XCTAssertNoThrow(try AgentReport(version: "0.3.1", exit: .unconfirmed, dnsFakeIP: true, dnsServersDigest: digest).validate(catalog: catalog))
    }

    func testTheReportsDescriptionShowsNothingOfTheServers() {
        let digest = DNSProbe.digest(servers: ["192.0.2.53"])
        let report = AgentReport(version: "0.3.1", exit: .unconfirmed, dnsFakeIP: true, dnsServersDigest: digest)
        for text in ["\(report)", String(reflecting: report), "\(HelperRequest.heartbeat(report))"] {
            XCTAssertFalse(text.contains(digest), text)
            XCTAssertFalse(text.contains("192.0.2"), text)
        }
    }

    // MARK: - The service hands the probe's reading on

    /// What the host's probe gives (`AgentHost.probeDNS`: the word and the servers it ran under)
    /// reaches the helper in the next report, both parts of it.
    func testTheServiceReportsTheProbesWordWithItsServers() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-agent-dns-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = Store(home: home)
        try store.prepare()
        XCTAssertTrue(store.acquireLock())
        defer { store.releaseLock() }
        let host = FakeAgentHost()
        host.store = store
        func reports() -> [AgentReport] {
            host.sent.compactMap { if case .heartbeat(let report) = $0 { return report } else { return nil } }
        }
        let agent = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                 startedByLaunchd: true, seed: 3)
        agent.start()
        let local = DNSProbe.digest(servers: ["127.0.0.1"])
        XCTAssertEqual(reports().last?.dnsFakeIP, true)
        XCTAssertEqual(reports().last?.dnsServersDigest, local)
        XCTAssertEqual(agent.agent.dnsProbedUnder, local)
        // After a change the probe runs under other servers and finds real answers.
        let router = DNSProbe.digest(servers: ["192.0.2.1"])
        host.dnsReading = DNSProbe.Reading(fakeIP: false, servers: router)
        host.sent = []
        agent.notice(.networkChanged)
        XCTAssertEqual(reports().last?.dnsFakeIP, false)
        XCTAssertEqual(reports().last?.dnsServersDigest, router)
        XCTAssertFalse(reports().contains { $0.dnsFakeIP == true }, "no report after the change carries the word from before it")
        // A probe that did not complete: no word, no servers.
        host.dnsReading = .unknown
        host.sent = []
        agent.notice(.woke)
        XCTAssertNil(agent.agent.dnsFakeIP)
        XCTAssertNil(reports().last?.dnsFakeIP)
        XCTAssertNil(reports().last?.dnsServersDigest)
    }

    // MARK: - Agent and helper around a change of the network

    private var record: HelperRecord {
        var record = HelperRecord()
        record.ownerUID = 501
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/America/Los_Angeles", at: t0 - 1000)
        record.acceptedZone = "Asia/Tokyo"
        return record
    }

    /// The helper's decision on a report of the agent's, on a Mac where everything but DNS is in
    /// order: the system DNS is a server on this Mac, and `owner` is what root saw behind port 53.
    private func decide(_ report: AgentReport, dnsServers: [String], owner: Bool?) -> HelperLoopOutcome {
        var confirmed = report
        confirmed.exit = .confirmed("Asia/Tokyo")
        var nodes = NodeEpochGuard()
        nodes.observe(confirmed)
        let local = HelperEnvironment(conditions: [.dnsUnknown], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                                      globalIPv6OutsideTunnel: false)
        return HelperLoop.decide(HelperLoopInput(
            record: record, previous: LockState(frozen: false, since: t0 - 100), report: confirmed, reportAt: 100, nodeGuard: nodes,
            lastSubmission: ExitProposalSubmission(ip: IPAddress("203.0.113.5")!, zone: "Asia/Tokyo", evidence: .throughNode),
            lastVerdict: .accept("Asia/Tokyo"), environment: local, resolverOwnerIsClient: owner,
            linkText: "/var/db/timezone/zoneinfo/Asia/Tokyo", locationServicesFile: false, agentRegistered: true, power: .awake,
            transition: false, session: HelperSessionState(), lastChange: t0 - 1, writtenZone: "Asia/Tokyo", now: t0, mono: 103,
            dnsServers: dnsServers))
    }

    /// The reviewer's scenario, with the agent that sends the reports: DNS went through the tunnel
    /// and was answered with fake addresses; the system DNS is switched to a plain forwarder on this
    /// Mac. Whichever of the two hears of the change first, no report makes the forwarder the
    /// client's: not the one from before the change, and none the agent sends after it.
    func testNoReportAroundAChangeMakesAForwarderOnThisMacTheClients() {
        let sim = AgentSim()
        sim.advance(5)
        guard let before = sim.heartbeats.last?.report else { return XCTFail("no report") }
        XCTAssertEqual(before.dnsFakeIP, true)
        // The helper reads the new facts first and decides on the agent's last report.
        let early = decide(before, dnsServers: ["127.0.0.1"], owner: false)
        XCTAssertTrue(early.lock.frozen, "the word is one on the DNS before the change")
        XCTAssertTrue(early.lock.reasons.contains(.dnsUnknown))
        // The agent hears of the change, forgets, and probes the forwarder: real answers.
        sim.dnsServers = ["127.0.0.1"]
        sim.dnsAnswer = false
        sim.clear()
        sim.send(.networkChanged)
        sim.advance(5)
        XCTAssertFalse(sim.heartbeats.isEmpty)
        for beat in sim.heartbeats {
            XCTAssertTrue(decide(beat.report, dnsServers: ["127.0.0.1"], owner: false).lock.frozen, "report at \(beat.at)")
            XCTAssertTrue(decide(beat.report, dnsServers: ["127.0.0.1"], owner: nil).lock.frozen, "report at \(beat.at)")
        }
    }

    /// The other way round: the system DNS is switched to the client's own server on this Mac,
    /// which answers with fake addresses. The lock holds until the agent has probed that server, and
    /// lifts on that report: nothing stays frozen for want of a step.
    func testAClientsServerOnThisMacCountsOnceTheAgentHasProbedIt() {
        let sim = AgentSim { $0.dnsServers = ["192.0.2.53"]; $0.dnsAnswer = false }
        sim.advance(5)
        guard let before = sim.heartbeats.last?.report else { return XCTFail("no report") }
        XCTAssertTrue(decide(before, dnsServers: ["127.0.0.1"], owner: true).lock.frozen)
        sim.dnsServers = ["127.0.0.1"]
        sim.dnsAnswer = true
        sim.clear()
        sim.send(.networkChanged)
        sim.advance(1)
        guard let after = sim.heartbeats.last?.report else { return XCTFail("no report after the change") }
        for owner in [true, false, nil] as [Bool?] {
            XCTAssertFalse(decide(after, dnsServers: ["127.0.0.1"], owner: owner).lock.frozen, "owner \(String(describing: owner))")
        }
        // While the helper still holds its reading from before the change, the same report is a word
        // on other servers than the helper knows: frozen until it has read them (it reads at once on
        // a change of the network).
        XCTAssertTrue(decide(after, dnsServers: ["192.0.2.53"], owner: nil).lock.frozen)
    }
}
