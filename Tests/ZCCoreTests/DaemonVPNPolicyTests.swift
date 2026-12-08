import XCTest
@testable import ZCCore

/// A VPN with its own daemon, on the helper's side (0.4.0): the DNS rule, the evidence rule, and
/// where a DNS server on this Mac is said to send its queries.
final class DaemonVPNPolicyTests: XCTestCase {
    private typealias T = DaemonVPNTests

    private let t0: Timestamp = 1_800_000_000
    /// The daemon's own DNS address on this Mac in these tests.
    private let server = "127.0.0.1"

    private func socket(_ address: String = "127.0.0.1", uid: UInt32 = 0, udp: Bool = true, daemon: Bool = true,
                        client: Bool = false) -> ResolverListener {
        ResolverListener(pid: 300, uid: uid, address: address, udp: udp, isClientCode: client, isDaemonVPN: daemon)
    }

    private func process(_ path: String?, uid: UInt32 = 0, pid: Int32 = 300) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: 1, uid: uid, executablePath: path, name: "mullvad-daemon", startTime: 100)
    }

    // MARK: Who answers DNS on this Mac

    func testTheResolverOwnerRuleTable() {
        typealias Row = (name: String, resolvers: [String], listeners: [ResolverListener], expected: Bool?)
        let rows: [Row] = [
            ("the daemon holds the only socket", [server], [socket()], true),
            ("the daemon holds UDP and TCP", [server], [socket(), socket(udp: false)], true),
            ("a wildcard socket of the daemon takes the queries", [server], [socket("0.0.0.0")], true),
            ("no DNS server on this Mac", ["192.0.2.53"], [socket()], nil),
            ("no DNS server at all", [], [socket()], nil),
            ("one server on this Mac and one elsewhere", [server, "192.0.2.53"], [socket()], false),
            ("nobody listens", [server], [], false),
            ("only a TCP socket", [server], [socket(udp: false)], false),
            ("the socket is on another address of this Mac", ["127.0.0.2"], [socket("127.0.0.1")], false),
            ("another program holds port 53 too", [server], [socket(), socket("0.0.0.0", daemon: false)], false),
            ("another program holds it alone", [server], [socket(daemon: false)], false),
            ("a Clash-type client holds it", [server], [socket(daemon: false, client: true)], false),
            ("the daemon's program run by a user", [server], [socket(uid: 501)], false),
            ("two servers on this Mac, one without a socket", [server, "127.0.0.2"], [socket()], false),
            ("two servers on this Mac, each with the daemon's socket", [server, "127.0.0.2"], [socket(), socket("127.0.0.2")], true),
            ("the IPv6 loopback, held by the daemon", ["::1"], [socket("::1")], true),
            ("the IPv6 loopback, an IPv4 wildcard does not take it", ["::1"], [socket("0.0.0.0")], false),
        ]
        for row in rows {
            XCTAssertEqual(ClientIdentity.resolverOwnerIsDaemonVPN(resolvers: row.resolvers, listeners: row.listeners), row.expected,
                           row.name)
        }
    }

    func testTheHelperFactsComeFromTheProcessTableAndTheSockets() {
        let installed = T.stat()
        // Root's daemon from the catalogued bundle.
        var facts = DaemonVPNHelperFacts(table: [process("/usr/libexec/other"), process(T.daemonPath)], resolvers: [server],
                                         listeners: [socket()], stat: installed)
        XCTAssertEqual(facts, DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: true))
        // The same program run by a user is not root's daemon.
        facts = DaemonVPNHelperFacts(table: [process(T.daemonPath, uid: 501)], resolvers: [server], listeners: [socket()], stat: installed)
        XCTAssertFalse(facts.daemonRuns)
        // A program of the same name elsewhere.
        facts = DaemonVPNHelperFacts(table: [process("/Users/Shared/Mullvad VPN.app/Contents/Resources/mullvad-daemon")],
                                     resolvers: [server], listeners: [socket()], stat: installed)
        XCTAssertFalse(facts.daemonRuns)
        // The bundle is one a user could have replaced.
        let replaceable = T.stat([T.bundle: FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)])
        facts = DaemonVPNHelperFacts(table: [process(T.daemonPath)], resolvers: [server], listeners: [socket()], stat: replaceable)
        XCTAssertFalse(facts.daemonRuns)
        // No path, no process, no server on this Mac.
        facts = DaemonVPNHelperFacts(table: [process(nil)], resolvers: ["192.0.2.53"], listeners: [], stat: installed)
        XCTAssertEqual(facts, DaemonVPNHelperFacts(daemonRuns: false, resolverOwnerIsDaemon: nil))
        // The table is asked about each path once, however many processes share it.
        var asked = 0
        let counting: (String) -> FileOwnership? = { path in
            if path == T.daemonPath { asked += 1 }
            return installed(path)
        }
        _ = DaemonVPNHelperFacts(table: (0 ..< 50).map { process("/usr/bin/tool", pid: Int32(400 + $0)) } + [process(T.daemonPath)],
                                 resolvers: [], listeners: [], stat: counting)
        XCTAssertEqual(asked, 1)
    }

    // MARK: The DNS rule

    func testTheRouteIsATunnelExactlyWhenTheEnvironmentCheckSaysSo() {
        // Every pair of paths the check knows: the rule's own list of conditions agrees with what
        // the check says of the IPv4 route.
        let paths: [EnvironmentFacts.Path] = [.tunnel, .physical, .local, .none, .unknown]
        let proxies: [EnvironmentFacts.Proxy] = [.none, .local(listening: true), .local(listening: false), .remote, .automatic]
        for path in paths {
            for proxy in proxies {
                let conditions = EnvironmentCheck.conditions(EnvironmentFacts(proxy: proxy, ipv4: path, ipv6: .none, dns: [.local]))
                XCTAssertEqual(DaemonVPNPolicy.tunnelCarriesRoute(conditions), path == .tunnel, "\(path) with proxy \(proxy)")
            }
        }
        XCTAssertFalse(DaemonVPNPolicy.tunnelCarriesRoute(HelperEnvironment.unknown.conditions))
        XCTAssertTrue(DaemonVPNPolicy.tunnelCarriesRoute([.dnsUnknown, .ipv6OutsideTunnel]), "DNS and IPv6 are other questions")
    }

    func testTheDNSRuleTable() {
        typealias Row = (name: String, facts: DaemonVPNHelperFacts?, conditions: Set<LeakCondition>, expected: Bool)
        let owned = DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: true)
        let rows: [Row] = [
            ("the daemon answers and the route is a tunnel", owned, [.dnsUnknown], true),
            ("nobody looked", nil, [.dnsUnknown], false),
            ("another owner of port 53", DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: false), [.dnsUnknown], false),
            ("no DNS server on this Mac", DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: nil), [.dnsUnknown], false),
            ("the daemon answers but nothing leaves by a tunnel", owned, [.noTunnel, .dnsUnknown], false),
            ("the daemon answers and the route is not known", owned, [.routeUnknown, .dnsUnknown], false),
            ("the daemon answers and the Mac is offline", owned, [.offline], false),
            ("the daemon answers behind a proxy only", owned, [.proxyOnly], false),
            ("its socket, but no root daemon in the process table", DaemonVPNHelperFacts(daemonRuns: false, resolverOwnerIsDaemon: true),
             [.dnsUnknown], false),
        ]
        for row in rows {
            XCTAssertEqual(DaemonVPNPolicy.dnsGoesThroughDaemon(row.facts, conditions: row.conditions), row.expected, row.name)
        }
        // The agent's reading of the client can only take the rule back: the daemon answers on its
        // loopback address while disconnected and while blocking, and the route can be another
        // VPN's tunnel. What the agent read says whether this one's tunnel is up.
        typealias Word = (name: String, client: ClientSummary?, expected: Bool)
        let words: [Word] = [
            ("no report", nil, true),
            ("read: connected, its tunnel carries the route", ClientSummary(status: .read, mode: .global, tunEnabled: true, nodeEpoch: 1), true),
            ("read: connected, interface not named", ClientSummary(status: .read, mode: .global, tunEnabled: nil, nodeEpoch: 1), true),
            ("read: not connected, blocking or on its way", ClientSummary(status: .read, mode: .global, tunEnabled: false, nodeEpoch: 1),
             false),
            ("not read", ClientSummary(status: .noInterface, nodeEpoch: 1), true),
        ]
        for word in words {
            XCTAssertEqual(DaemonVPNPolicy.dnsGoesThroughDaemon(owned, conditions: [.dnsUnknown], client: word.client), word.expected, word.name)
            XCTAssertFalse(DaemonVPNPolicy.dnsGoesThroughDaemon(owned, conditions: [.noTunnel], client: word.client), word.name)
        }
    }

    // MARK: The lock

    private var record: HelperRecord {
        var record = HelperRecord()
        record.ownerUID = 501
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/America/Los_Angeles", at: t0 - 1000)
        record.acceptedZone = "Asia/Tokyo"
        return record
    }

    /// The Mac of the field report: the route in the daemon's tunnel, the only DNS server on this
    /// Mac, and the agent's probe answered with a real address (never fake-IP).
    private func decide(daemon: DaemonVPNHelperFacts?, route: EnvironmentFacts.Path = .tunnel, owner: Bool? = false,
                        fakeIP: Bool? = false) -> HelperLoopOutcome {
        let servers = [server]
        let report = AgentReport(version: "0.4.0", exit: .confirmed("Asia/Tokyo"),
                                 client: ClientSummary(status: .read, mode: .global, tunEnabled: true, nodeEpoch: 7),
                                 dnsFakeIP: fakeIP, locationServicesEnabled: false,
                                 dnsServersDigest: fakeIP == nil ? nil : DNSProbe.digest(servers: servers))
        var nodes = NodeEpochGuard()
        nodes.observe(report)
        let facts = EnvironmentFacts(automaticZone: false, automaticZoneConfirmed: true, ipv4: route, ipv6: .none, dns: [.local])
        return HelperLoop.decide(HelperLoopInput(
            record: record, previous: LockState(frozen: false, since: t0 - 100), report: report, reportAt: 100, nodeGuard: nodes,
            lastSubmission: ExitProposalSubmission(ip: IPAddress("203.0.113.5")!, zone: "Asia/Tokyo", evidence: .unverified),
            lastVerdict: .accept("Asia/Tokyo"), environment: HelperEnvironment(facts: facts), resolverOwnerIsClient: owner,
            linkText: "/var/db/timezone/zoneinfo/Asia/Tokyo", locationServicesFile: nil, agentRegistered: true, power: .awake,
            transition: false, session: HelperSessionState(), lastChange: nil, writtenZone: "Asia/Tokyo", now: t0, mono: 101,
            dnsServers: servers, daemonVPN: daemon))
    }

    func testWithoutTheRuleALocalResolverThatAnswersWithRealAddressesFreezesForGood() {
        // 0.3.1 on a Mac with this kind of VPN: the probe can never come back fake-IP.
        let outcome = decide(daemon: nil)
        XCTAssertTrue(outcome.lock.frozen)
        XCTAssertEqual(outcome.lock.reasons, [.dnsUnknown])
        // And without a probe yet it is no better.
        XCTAssertEqual(decide(daemon: nil, owner: nil, fakeIP: nil).lock.reasons, [.dnsUnknown])
    }

    func testTheDaemonBehindPort53WithTheRouteInATunnelIsDNSThroughTheVPN() {
        let owned = DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: true)
        let outcome = decide(daemon: owned)
        XCTAssertFalse(outcome.lock.frozen, "\(outcome)")
        XCTAssertEqual(outcome.inputs.localResolverIsClient, true)
        // Whatever the probe said, and before it said anything.
        XCTAssertFalse(decide(daemon: owned, owner: nil, fakeIP: nil).lock.frozen)
    }

    func testTheRuleHoldsOnlyWithBothOfItsHalves() {
        // Another program behind port 53.
        var outcome = decide(daemon: DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: false))
        XCTAssertEqual(outcome.lock.reasons, [.dnsUnknown])
        // The daemon answers, and the route leaves by the physical interface: not connected.
        outcome = decide(daemon: DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: true), route: .physical)
        XCTAssertTrue(outcome.lock.frozen)
        XCTAssertTrue(outcome.lock.reasons.contains(.noTunnel))
        XCTAssertTrue(outcome.lock.reasons.contains(.dnsUnknown), "\(outcome.lock.reasons)")
    }

    func testAClashTypeClientIsJudgedAsBefore() {
        // Facts about a daemon VPN that is not behind port 53 change nothing: the probe decides.
        let none = DaemonVPNHelperFacts(daemonRuns: false, resolverOwnerIsDaemon: false)
        XCTAssertFalse(decide(daemon: none, owner: true, fakeIP: true).lock.frozen)
        XCTAssertEqual(decide(daemon: none, owner: true, fakeIP: false).lock.reasons, [.dnsUnknown])
        XCTAssertEqual(decide(daemon: none, owner: false, fakeIP: nil).lock.reasons, [.dnsUnknown])
        for facts in [nil, none] as [DaemonVPNHelperFacts?] {
            for owner in [nil, true, false] as [Bool?] {
                for fakeIP in [nil, true, false] as [Bool?] {
                    XCTAssertEqual(decide(daemon: facts, owner: owner, fakeIP: fakeIP).inputs.localResolverIsClient,
                                   HelperLoop.resolverIsClient(owner: owner, fakeIP: fakeIP))
                }
            }
        }
    }

    // MARK: Where a DNS server on this Mac sends its queries

    func testAServerOnThisMacIsLocalWhateverTheResolverIsBoundTo() {
        var asked = 0
        let route: () -> EnvironmentFacts.Path = {
            asked += 1
            return .tunnel
        }
        // 0.3.1 read the binding to the physical interface and judged the daemon's own address to
        // be outside the tunnel.
        for address in ["127.0.0.1", "127.42.7.9", "::1", "127.0.0.1%lo0"] {
            XCTAssertEqual(EnvironmentParse.dnsPath(server: address, boundInterface: .physical, route: route), .local, address)
            XCTAssertEqual(EnvironmentParse.dnsPath(server: address, boundInterface: nil, route: route), .local, address)
        }
        XCTAssertEqual(asked, 0, "no route is looked up for an address of this Mac")
        // Any other server: the binding when there is one, else the route.
        XCTAssertEqual(EnvironmentParse.dnsPath(server: "192.0.2.53", boundInterface: .physical, route: route), .physical)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(EnvironmentParse.dnsPath(server: "192.0.2.53", boundInterface: nil, route: route), .tunnel)
        XCTAssertEqual(asked, 1)
        // And with that, the conditions name no DNS outside the tunnel for the daemon's server.
        let facts = EnvironmentFacts(ipv4: .tunnel, ipv6: .none,
                                     dns: [EnvironmentParse.dnsPath(server: "127.0.0.1", boundInterface: .physical, route: route)],
                                     dnsBound: true)
        XCTAssertFalse(EnvironmentCheck.conditions(facts).contains(.dnsOutsideTunnel))
    }

    // MARK: The evidence rule

    private func consider(_ evidence: ExitProposalSubmission.Evidence, zone: String, vouches: Bool) -> HelperVerdict {
        var record = self.record
        record.acceptedZone = nil
        return HelperPolicy.consider(ExitProposalSubmission(ip: IPAddress("203.0.113.9")!, zone: zone, evidence: evidence),
                                     record: &record, now: t0, catalog: ExitFollowSim.catalog, daemonVouches: vouches)
    }

    func testAnExitInTheMacsOwnZoneIsTakenOnTheDaemonsWordOnlyWhenTheHelperStandsBehindIt() {
        let own = "America/Los_Angeles"
        XCTAssertEqual(consider(.daemonExit, zone: own, vouches: true), .accept(own))
        // The agent's word alone shows nothing.
        XCTAssertEqual(consider(.daemonExit, zone: own, vouches: false), .refuse(.homeZone))
        // Without the default: the helpers of before pass nothing and get what they got.
        var record = self.record
        record.acceptedZone = nil
        let submission = ExitProposalSubmission(ip: IPAddress("203.0.113.9")!, zone: own, evidence: .daemonExit)
        XCTAssertEqual(HelperPolicy.consider(submission, record: &record, now: t0, catalog: ExitFollowSim.catalog), .refuse(.homeZone))
        // The helper's word does not stand in for evidence the agent does not have.
        XCTAssertEqual(consider(.unverified, zone: own, vouches: true), .refuse(.homeZone))
        XCTAssertEqual(consider(.direct, zone: own, vouches: true), .refuse(.evidenceDirect))
        // The other evidence is what it was.
        XCTAssertEqual(consider(.throughNode, zone: own, vouches: false), .accept(own))
    }

    func testAnExitInAnotherZoneNeedsNoEvidence() {
        for evidence in [ExitProposalSubmission.Evidence.daemonExit, .unverified, .throughNode] {
            for vouches in [true, false] {
                XCTAssertEqual(consider(evidence, zone: "Asia/Tokyo", vouches: vouches), .accept("Asia/Tokyo"))
            }
        }
    }

    func testTheHelperVouchesOnlyOnItsOwnFacts() {
        func environment(_ path: EnvironmentFacts.Path) -> HelperEnvironment {
            HelperEnvironment(facts: EnvironmentFacts(ipv4: path, ipv6: .none, dns: [.local]))
        }
        let runs = DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: nil)
        XCTAssertTrue(DaemonVPNPolicy.vouchesForExit(runs, environment: environment(.tunnel)))
        // Port 53 is another question: a custom DNS setting does not take the daemon's word away.
        XCTAssertTrue(DaemonVPNPolicy.vouchesForExit(DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: false),
                                                     environment: environment(.tunnel)))
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(runs, environment: environment(.physical)))
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(runs, environment: environment(.unknown)))
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(runs, environment: nil), "a route nobody read is no tunnel")
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(runs, environment: .unknown))
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(DaemonVPNHelperFacts(daemonRuns: false, resolverOwnerIsDaemon: true),
                                                      environment: environment(.tunnel)))
        XCTAssertFalse(DaemonVPNPolicy.vouchesForExit(nil, environment: environment(.tunnel)))
    }

    func testTheNewEvidenceGoesOverTheWire() throws {
        let submission = ExitProposalSubmission(ip: IPAddress("203.0.113.9")!, zone: "Asia/Tokyo", evidence: .daemonExit)
        let data = try HelperChannel.encode(HelperRequest.submitExit(submission))
        let back = try HelperChannel.decodeRequest(data, catalog: ExitFollowSim.catalog, userHome: "/Users/someone")
        XCTAssertEqual(back, .submitExit(submission))
        XCTAssertEqual(ExitProposalSubmission.Evidence.daemonExit.rawValue, "daemonExit")
    }
}
