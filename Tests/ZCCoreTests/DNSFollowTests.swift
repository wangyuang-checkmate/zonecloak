import Foundation
import XCTest
@testable import ZCCore

/// "System DNS follows the VPN" (0.4.4, U21 §2C): an opt-in fix of the helper's. It is never on by
/// default, appears on the wire only when wanted, and while wanted it points the physical services'
/// DNS at a server answered through the tunnel only while the tunnel carries the default route and
/// that server answers; the moment either ends, the recorded settings go back, three-way.
final class DNSFollowTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    /// A service name as users choose them: it may name a person, and nothing may print it.
    private let wifiName = "Anna's Wi-Fi"
    private let ethernetName = "Thunderbolt Ethernet"

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private func ethernet(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: ethernetName, physical: true, ipv6: .automatic, dns: setting)
    }

    private let vpnService = FixFacts.NetworkService(name: "My VPN", physical: false, ipv6: .automatic, dns: .manual(["198.18.0.2"]))

    /// The tunnel carries the default route; the system's DNS is the provider's, bound to Wi-Fi.
    private let tunnel = HelperEnvironment(conditions: [.dnsOutsideTunnel], dnsPaths: [.physical], automaticZone: false,
                                           uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    /// The same with the system's DNS on this Mac.
    private let tunnelLocalDNS = HelperEnvironment(conditions: [], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                                                   globalIPv6OutsideTunnel: false)
    /// The same with the system's DNS routed into the tunnel.
    private let tunnelTunnelDNS = HelperEnvironment(conditions: [], dnsPaths: [.tunnel], automaticZone: false, uplinkHasIPv4: true,
                                                    globalIPv6OutsideTunnel: false)

    private let rootClient = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false)
    private let rootClientTCP = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: false, isClientCode: false)

    private func network(router: String = "192.0.2.1", dns: [String] = ["192.0.2.53"]) -> NetworkSignature {
        NetworkSignature(ipv4: ["PrimaryInterface": "utun4", "Router": router], ipv6: nil, dns: ["ServerAddresses": dns], proxies: nil)
    }

    private func entry(_ original: DNSSetting, ours: DNSSetting = .manual(["127.0.0.1"]), leftAlone: Bool = false) -> DNSFollowEntry {
        DNSFollowEntry(original: original, ours: ours, at: t0 - 100, leftAlone: leftAlone)
    }

    private func input(now: Timestamp? = nil, wanted: Bool = true, enabled: Bool = true, probation: Bool = false, stopping: Bool = false,
                       environment: HelperEnvironment? = nil, globalDNS: [String]? = ["192.0.2.53"], listeners: [ResolverListener]? = nil,
                       daemonVPN: DaemonVPNHelperFacts? = nil, fakeIP: Bool? = nil, services: [FixFacts.NetworkService]? = nil,
                       originals: [String: DNSFollowEntry] = [:], laterServices: Set<String> = [],
                       network: NetworkSignature? = nil) -> DNSFollowInput {
        DNSFollowInput(now: now ?? t0, wanted: wanted, protectionEnabled: enabled, probation: probation, stopping: stopping,
                       environment: environment ?? tunnel, globalDNS: globalDNS, listeners: listeners ?? [rootClient], daemonVPN: daemonVPN,
                       fakeIPWord: fakeIP, services: services ?? [wifi(.automatic), vpnService], originals: originals,
                       laterServices: laterServices, network: network ?? self.network())
    }

    /// A memory whose conditions have held for long enough, with nothing applied yet.
    private var settled: DNSFollowMemory {
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        return memory
    }

    // MARK: - Opt-in and wire

    func testTheFixIsNotWantedOnAFreshInstall() {
        let state = HelperFixState.initial
        XCTAssertFalse(state.isWanted(dns))
        XCTAssertEqual(state.wanted, HelperFixes.defaultFixes)
        // 0.4.5: the lease pin and the region fix are opt-in too (`LeasePinTests`).
        // 0.4.6: its three new fixes are opt-in too (`Guard046Tests`).
        XCTAssertEqual(HelperFixes.optInFixes, [dns, .localNetworkDetailsHidden, .deviceRegionFollowsExit, .tunnelOutsideBlocked,
                                                .wifiOffWhileProtected, .browserWebRTCPolicy])
        XCTAssertTrue(HelperFixes.helperFixes.contains(dns), "restore and take-back go over every fix of the helper's")
        XCTAssertFalse(HelperFixes.defaultFixes.contains(dns))
        XCTAssertNil(state.report[dns])
    }

    func testAStateFromAnEarlierVersionDoesNotGainTheFix() throws {
        let text = """
            {"wanted": ["locationServicesOff", "cityKeysRemoved", "ipv6OffOnPhysical", "genericComputerName", "ipconfigVerboseOff"],
             "status": {"locationServicesOff": "applied", "ipv6OffOnPhysical": "pending"},
             "cityKeysReturned": false, "locationRestartOwed": false, "locationNeverTook": false}
            """
        let state = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        XCTAssertFalse(state.isWanted(dns))
        XCTAssertNil(state.report[dns])
        // 0.4.5: nor any fix that is new since; only an administrator turns them on.
        XCTAssertEqual(HelperFixes.tryable(scope: .start, wanted: state.wanted, status: state.status),
                       Set(HelperFixes.defaultFixes).subtracting(HelperFixes.recommendedNew))
        for fix in HelperFixes.recommendedNew { XCTAssertFalse(state.isWanted(fix)) }
    }

    func testAnUnwantedOptInFixIsLeftOutOfTheReportSoOlderAgentsStillDecode() throws {
        let state = HelperFixState.initial
        let status = HelperStatus(record: HelperRecord(), lock: LockState.fresh(at: t0), exit: .unconfirmed, fixes: state.report, cannotHide: [])
        let data = try JSONEncoder().encode(status)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("systemDNSFollowsVPN"))
        // Every fix named on the wire is one an agent of 0.4.3 knows.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fixes = try XCTUnwrap(object["fixes"] as? [String: String])
        let earlier = Set(FixID.allCases.filter { $0 != dns }.map(\.rawValue))
        XCTAssertTrue(Set(fixes.keys).isSubset(of: earlier), "\(fixes.keys.sorted())")
        XCTAssertEqual(Set(fixes.keys), Set(HelperFixes.defaultFixes.map(\.rawValue)))
        XCTAssertEqual(try JSONDecoder().decode(HelperStatus.self, from: data), status)
    }

    func testAWantedOptInFixIsReportedWithItsStatus() throws {
        var state = HelperFixState.initial
        state.setWanted(HelperFixes.defaultFixes + [dns])
        XCTAssertEqual(state.report[dns], .pending)
        state.status[dns] = .applied
        XCTAssertEqual(state.report[dns], .applied)
        let status = HelperStatus(record: HelperRecord(), lock: LockState.fresh(at: t0), exit: .unconfirmed, fixes: state.report, cannotHide: [])
        let back = try JSONDecoder().decode(HelperStatus.self, from: try JSONEncoder().encode(status))
        XCTAssertEqual(back.fixes[dns], .applied)
        // Turned off again: off the wire again.
        state.setWanted(HelperFixes.defaultFixes)
        XCTAssertNil(state.report[dns])
    }

    func testARunOfTheOtherFixesNeverSetsWhereTheDNSFixStands() {
        var state = HelperFixState()
        state.setWanted(HelperFixes.defaultFixes + [dns])
        state.status[dns] = .pending
        let tried = HelperFixes.tryable(scope: .admin, wanted: state.wanted, status: state.status)
        XCTAssertTrue(tried.contains(dns))
        let run = HelperFixRun(tried: tried, planned: tried, statusBefore: state.status, steps: [], remaining: [], blockers: [],
                               carriedOut: [], location: .nothing, ipv6OnRecord: false, agentReading: false)
        _ = state.take(run, now: t0)
        XCTAssertEqual(state.status[dns], .pending, "only DNSFollow.status says where it stands")
        XCTAssertEqual(state.status[.ipconfigVerboseOff], .applied)
        // Its own scope looks at it alone, and never takes back what is not wanted.
        XCTAssertEqual(HelperFixes.tryable(scope: .dnsFollow, wanted: state.wanted, status: state.status), [dns])
        XCTAssertEqual(HelperFixes.tryable(scope: .dnsFollow, wanted: state.wanted, status: [dns: .cannotOnThisMac]), [])
        XCTAssertFalse(HelperFixes.takesBackUnwanted(.dnsFollow))
    }

    // MARK: - The decision

    func testNothingChangesWhileTheTunnelDoesNotCarryTheDefaultRoute() {
        XCTAssertEqual(DaemonVPNPolicy.routeIsNoTunnel.count, 6)
        for condition in DaemonVPNPolicy.routeIsNoTunnel {
            let environment = HelperEnvironment(conditions: [condition], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                                globalIPv6OutsideTunnel: false)
            let made = input(environment: environment)
            let (decision, memory) = DNSFollow.decide(made, memory: settled)
            XCTAssertEqual(decision, .wait(.noTunnel), condition.rawValue)
            XCTAssertNil(memory.readySince, "the conditions must hold anew")
            XCTAssertEqual(DNSFollow.steps(decision, input: made), [])
            XCTAssertEqual(DNSFollow.status(decision, input: made, memory: memory), .pending)
        }
    }

    func testTheTunnelDroppingRestoresAtOnceWithoutDebounce() {
        var busy = settled
        busy.applies = [t0 - 1, t0 - 2]
        busy.verifyingSince = t0 - 1
        busy.holdUntil = t0 + 300
        busy.holdNetwork = network()
        busy.holdListeners = ["127.0.0.1"]
        for condition in DaemonVPNPolicy.routeIsNoTunnel {
            let environment = HelperEnvironment(conditions: [condition], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                                globalIPv6OutsideTunnel: false)
            let made = input(environment: environment, services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
            let (decision, memory) = DNSFollow.decide(made, memory: busy)
            XCTAssertEqual(decision, .restore(.tunnelDropped), condition.rawValue)
            XCTAssertNil(memory.readySince)
            XCTAssertNil(memory.verifyingSince)
            XCTAssertEqual(DNSFollow.steps(decision, input: made), [], "a restore's steps are FixPlan.restore's")
        }
    }

    func testAStaleEnvironmentRestores() {
        let made = input(environment: .unknown, services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(made, memory: settled).0, .restore(.tunnelDropped))
    }

    func testNoRootLoopbackResolverMeansNoChange() {
        let cases: [[ResolverListener]] = [
            [],
            [rootClientTCP],
            [ResolverListener(pid: 300, uid: 0, address: "192.0.2.10", udp: true, isClientCode: true)],
        ]
        for listeners in cases {
            let made = input(listeners: listeners)
            let (decision, _) = DNSFollow.decide(made, memory: settled)
            XCTAssertEqual(decision, .wait(.noResolver), "\(listeners.count)")
            XCTAssertEqual(DNSFollow.steps(decision, input: made), [])
        }
        // With settings of the fix's on record, the resolver gone takes them back.
        let gone = input(listeners: [], services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(gone, memory: settled).0, .restore(.resolverGone))
    }

    func testALoopbackResolverOfAnotherUserIsNeverTheTarget() {
        let user = ResolverListener(pid: 900, uid: 501, address: "127.0.0.1", udp: true, isClientCode: true)
        let userTCP = ResolverListener(pid: 900, uid: 501, address: "0.0.0.0", udp: false, isClientCode: false)
        for listeners in [[user], [rootClient, user], [rootClient, userTCP]] {
            let made = input(listeners: listeners)
            let (decision, _) = DNSFollow.decide(made, memory: settled)
            XCTAssertEqual(decision, .wait(.resolverNotRoot), "\(listeners.map(\.uid))")
            XCTAssertNil(DNSFollow.chooseTarget(made))
        }
        let taken = input(listeners: [user], services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(taken, memory: settled).0, .restore(.resolverGone))
    }

    func testTheClientsLoopbackResolverIsTheTargetAndAWildcardListenerMeansLoopback() {
        func target(_ listeners: [ResolverListener]) -> DNSFollowDecision {
            DNSFollow.decide(input(listeners: listeners), memory: settled).0
        }
        XCTAssertEqual(target([rootClient]), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "0.0.0.0", udp: true, isClientCode: true)]),
                       .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "::", udp: true, isClientCode: true)]),
                       .apply(target: ["::1"], source: .clientResolver))
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "::1", udp: true, isClientCode: false)]),
                       .apply(target: ["::1"], source: .clientResolver))
        // Another loopback address: queries must go where something listens.
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "127.0.0.53", udp: true, isClientCode: false)]),
                       .apply(target: ["127.0.0.53"], source: .clientResolver))
        // The client's own code comes before another root program.
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "127.0.0.53", udp: true, isClientCode: false),
                               ResolverListener(pid: 2, uid: 0, address: "::1", udp: true, isClientCode: true)]),
                       .apply(target: ["::1"], source: .clientResolver))
        XCTAssertEqual(target([ResolverListener(pid: 1, uid: 0, address: "::1", udp: true, isClientCode: false),
                               ResolverListener(pid: 2, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false)]),
                       .apply(target: ["127.0.0.1"], source: .clientResolver))
    }

    func testTunnelRoutedServersThatAnswerComeBeforeALoopbackResolver() {
        let routed = input(environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2", "198.18.0.3"], fakeIP: true)
        XCTAssertEqual(DNSFollow.decide(routed, memory: settled).0, .apply(target: ["198.18.0.2", "198.18.0.3"], source: .tunnelServers))
        // No word that they answer through the tunnel, one server outside it, or one on this Mac: the loopback resolver.
        for made in [input(environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2"], fakeIP: nil),
                     input(environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2"], fakeIP: false),
                     input(environment: HelperEnvironment(conditions: [], dnsPaths: [.tunnel, .physical], automaticZone: false,
                                                          uplinkHasIPv4: true, globalIPv6OutsideTunnel: false),
                           globalDNS: ["198.18.0.2", "192.0.2.53"], fakeIP: true),
                     input(environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2", "127.0.0.1"], fakeIP: true)] {
            XCTAssertEqual(DNSFollow.decide(made, memory: settled).0, .apply(target: ["127.0.0.1"], source: .clientResolver))
        }
        // At most three servers.
        let many = input(environment: HelperEnvironment(conditions: [], dnsPaths: [.tunnel, .tunnel, .tunnel, .tunnel], automaticZone: false,
                                                        uplinkHasIPv4: true, globalIPv6OutsideTunnel: false),
                         globalDNS: ["198.18.0.2", "198.18.0.3", "198.18.0.4", "198.18.0.5"], fakeIP: true)
        XCTAssertEqual(DNSFollow.chooseTarget(many)?.target, ["198.18.0.2", "198.18.0.3", "198.18.0.4"])
        // These answer through the tunnel by construction: once the services hold them, in effect.
        let held = input(environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2"], fakeIP: true,
                         services: [wifi(.manual(["198.18.0.2"]))], originals: [wifiName: entry(.automatic, ours: .manual(["198.18.0.2"]))])
        XCTAssertEqual(DNSFollow.decide(held, memory: settled).0, .wait(.inEffect))
    }

    func testItAppliesOnlyAfterTheConditionsHeldForFiveSeconds() {
        var memory = DNSFollowMemory()
        func step(_ at: Timestamp, _ environment: HelperEnvironment? = nil) -> DNSFollowDecision {
            let (decision, next) = DNSFollow.decide(input(now: at, environment: environment), memory: memory)
            memory = next
            return decision
        }
        XCTAssertEqual(step(t0), .wait(.settling))
        XCTAssertEqual(step(t0 + 4.9), .wait(.settling))
        XCTAssertEqual(step(t0 + 5), .apply(target: ["127.0.0.1"], source: .clientResolver))
        // Interrupted, they must hold anew.
        memory = DNSFollowMemory()
        XCTAssertEqual(step(t0), .wait(.settling))
        XCTAssertEqual(step(t0 + 3, .unknown), .wait(.noTunnel))
        XCTAssertEqual(step(t0 + 4), .wait(.settling))
        XCTAssertEqual(step(t0 + 8.9), .wait(.settling))
        XCTAssertEqual(step(t0 + 9), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(DNSFollow.settle, 5)
    }

    func testAtMostTwoAppliesInAMinute() {
        var memory = settled
        func step(_ at: Timestamp) -> DNSFollowDecision {
            let (decision, next) = DNSFollow.decide(input(now: at), memory: memory)
            memory = next
            return decision
        }
        // The writes do not take (the services read as before): each look would apply again.
        XCTAssertEqual(step(t0), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(step(t0 + 10), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(step(t0 + 20), .wait(.rateLimited))
        XCTAssertEqual(step(t0 + 59), .wait(.rateLimited))
        XCTAssertEqual(step(t0 + 61), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(DNSFollow.maxAppliesPerMinute, 2)
        XCTAssertEqual(DNSFollow.window, 60)
    }

    func testAFakeIPWordUnderTheNewServersPutsItInEffect() {
        var memory = settled
        memory.verifyingSince = t0 - 3
        let made = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: true,
                         services: [wifi(.manual(["127.0.0.1"])), ethernet(.manual(["127.0.0.1"]))],
                         originals: [wifiName: entry(.automatic), ethernetName: entry(.manual(["192.0.2.53"]))])
        let (decision, next) = DNSFollow.decide(made, memory: memory)
        XCTAssertEqual(decision, .wait(.inEffect))
        XCTAssertNil(next.verifyingSince)
        XCTAssertTrue(next.seenInEffect)
        XCTAssertEqual(DNSFollow.status(decision, input: made, memory: next), .applied)
        // A VPN with its own daemon answers with real addresses: root's own sight of it counts.
        let daemon = ResolverListener(pid: 77, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false, isDaemonVPN: true)
        let byDaemon = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], listeners: [daemon],
                             daemonVPN: DaemonVPNHelperFacts(daemonRuns: true, resolverOwnerIsDaemon: true), fakeIP: false,
                             services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(byDaemon, memory: memory).0, .wait(.inEffect))
    }

    func testAWordProbedUnderEarlierServersIsNoWord() {
        // The agent probed the provider's server; the system now asks the loopback resolver.
        let report = AgentReport(version: "0.4.4", exit: .confirmed("Asia/Tokyo"),
                                 client: ClientSummary(status: .read, mode: .global, tunEnabled: true, nodeEpoch: 1),
                                 dnsFakeIP: true, locationServicesEnabled: false,
                                 dnsServersDigest: DNSProbe.digest(servers: ["192.0.2.53"]))
        let word = HelperLoop.probedFakeIP(report: report, dnsServers: ["127.0.0.1"])
        XCTAssertNil(word)
        var memory = settled
        memory.verifyingSince = t0 - 3
        let made = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: word, services: [wifi(.manual(["127.0.0.1"]))],
                         originals: [wifiName: entry(.automatic)])
        let (decision, next) = DNSFollow.decide(made, memory: memory)
        XCTAssertEqual(decision, .wait(.verifying))
        XCTAssertEqual(DNSFollow.status(decision, input: made, memory: next), .pending)
    }

    func testNoWordWithinTheGraceRestoresAndHoldsUntilTheNetworkChanges() {
        var memory = settled
        let before = input(now: t0)
        let (applied, afterApply) = DNSFollow.decide(before, memory: memory)
        XCTAssertEqual(applied, .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(afterApply.verifyingSince, t0)
        memory = afterApply
        func held(_ at: Timestamp) -> DNSFollowInput {
            input(now: at, environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: nil, services: [wifi(.manual(["127.0.0.1"]))],
                  originals: [wifiName: entry(.automatic)], network: network(dns: ["127.0.0.1"]))
        }
        XCTAssertEqual(DNSFollow.decide(held(t0 + 10), memory: memory).0, .wait(.verifying))
        XCTAssertEqual(DNSFollow.decide(held(t0 + 15), memory: memory).0, .wait(.verifying))
        let (restored, afterRestore) = DNSFollow.decide(held(t0 + 16), memory: memory)
        XCTAssertEqual(restored, .restore(.notAnswering))
        XCTAssertEqual(afterRestore.holdUntil, .infinity, "no end in time: only a change ends it")
        memory = afterRestore
        // Put back: the system asks the provider again. Nothing is applied while the hold lasts.
        func back(_ at: Timestamp, router: String = "192.0.2.1") -> DNSFollowInput {
            input(now: at, network: network(router: router, dns: ["192.0.2.53"]))
        }
        for at in [t0 + 20, t0 + 300, t0 + 600, t0 + 16 + DNSFollow.hold, t0 + 86_400] {
            let (decision, next) = DNSFollow.decide(back(at), memory: memory)
            XCTAssertEqual(decision, .wait(.holding), "\(at - t0)")
            memory = next
        }
        // Another network ends it; its time alone does not (review: a silent resolver pointed at
        // again every hold period).
        XCTAssertEqual(DNSFollow.decide(back(t0 + 601, router: "192.0.2.254"), memory: memory).0, .wait(.settling))
        XCTAssertEqual(DNSFollow.verifyGrace, 15)
        XCTAssertEqual(DNSFollow.hold, 600)
    }

    func testARealAnswerRestoresAtOnceAndHolds() {
        var memory = settled
        memory.verifyingSince = t0 - 1
        let made = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: false, services: [wifi(.manual(["127.0.0.1"]))],
                         originals: [wifiName: entry(.automatic)])
        let (decision, next) = DNSFollow.decide(made, memory: memory)
        XCTAssertEqual(decision, .restore(.notAnswering))
        XCTAssertEqual(next.holdUntil, .infinity)
        XCTAssertEqual(next.holdListeners, DNSFollow.listenerKeys([rootClient]))
        XCTAssertNotNil(next.holdNetwork)
        // Nothing of the fix's on record (the user set the loopback server himself): nothing to put back.
        let own = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: false, services: [wifi(.manual(["127.0.0.1"]))])
        XCTAssertEqual(DNSFollow.decide(own, memory: settled).0, .wait(.holding))
    }

    func testTheHoldEndsWhenTheListenersOrTheNetworkChange() {
        var memory = settled
        memory.holdUntil = t0 + 500
        memory.holdNetwork = network()
        memory.holdListeners = DNSFollow.listenerKeys([rootClient])
        XCTAssertEqual(DNSFollow.decide(input(), memory: memory).0, .wait(.holding))
        // The fix's own writes change the DNS servers alone: that is no other network.
        XCTAssertEqual(DNSFollow.decide(input(network: network(dns: ["127.0.0.1"])), memory: memory).0, .wait(.holding))
        let other = ResolverListener(pid: 301, uid: 0, address: "::1", udp: true, isClientCode: true)
        XCTAssertEqual(DNSFollow.decide(input(listeners: [rootClient, other]), memory: memory).0, .wait(.settling))
        XCTAssertEqual(DNSFollow.decide(input(network: network(router: "192.0.2.9")), memory: memory).0, .wait(.settling))
    }

    func testProtectionOffRestores() {
        let off = input(enabled: false, services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(off, memory: settled).0, .restore(.protectionOff))
        XCTAssertEqual(DNSFollow.decide(input(enabled: false), memory: settled).0, .wait(.protectionOff))
    }

    func testNothingNewIsAppliedDuringUpdateProbationButADropStillRestores() {
        XCTAssertEqual(DNSFollow.decide(input(probation: true), memory: settled).0, .wait(.probation))
        let dropped = input(probation: true, environment: .unknown, services: [wifi(.manual(["127.0.0.1"]))],
                            originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(dropped, memory: settled).0, .restore(.tunnelDropped))
        var verifying = settled
        verifying.verifyingSince = t0 - 1
        let real = input(probation: true, environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: false,
                         services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(real, memory: verifying).0, .restore(.notAnswering))
    }

    func testStoppingTheHelperRestores() {
        let stopping = input(stopping: true, environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: true,
                             services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        XCTAssertEqual(DNSFollow.decide(stopping, memory: settled).0, .restore(.helperStopping))
        XCTAssertEqual(DNSFollow.decide(input(stopping: true), memory: settled).0, .wait(.notWanted))
        // Not wanted any more: put back.
        let unwanted = input(wanted: false, services: [wifi(.manual(["127.0.0.1"]))], originals: [wifiName: entry(.automatic)])
        let (decision, memory) = DNSFollow.decide(unwanted, memory: settled)
        XCTAssertEqual(decision, .restore(.notWanted))
        XCTAssertNil(DNSFollow.status(decision, input: unwanted, memory: memory), "reported only when wanted")
    }

    func testNoPhysicalServiceIsCannotOnThisMac() {
        for services in [[], [vpnService], [wifi(nil)]] as [[FixFacts.NetworkService]] {
            let made = input(services: services)
            let (decision, memory) = DNSFollow.decide(made, memory: settled)
            XCTAssertEqual(decision, .wait(.noPhysicalService), "\(services.count)")
            XCTAssertEqual(DNSFollow.status(decision, input: made, memory: memory), .cannotOnThisMac)
        }
    }

    func testRepeatedFailedWritesAreCannotOnThisMac() {
        var memory = settled
        let made = input()
        for _ in 1..<DNSFollow.failuresBeforeCannot { memory.noteWrites(failed: true, input: made) }
        XCTAssertEqual(DNSFollow.status(.wait(.settling), input: made, memory: memory), .pending)
        memory.noteWrites(failed: true, input: made)
        XCTAssertEqual(DNSFollow.status(.wait(.settling), input: made, memory: memory), .cannotOnThisMac)
        // No more tries on this network for now.
        XCTAssertEqual(DNSFollow.decide(made, memory: memory).0, .wait(.holding))
        // A write that takes ends it.
        memory.noteWrites(failed: false, input: made)
        XCTAssertEqual(DNSFollow.status(.wait(.settling), input: made, memory: memory), .pending)
        XCTAssertEqual(DNSFollow.failuresBeforeCannot, 3)
    }

    func testAServiceThatAlreadyHoldsTheTargetGetsNoEntry() {
        let made = input(services: [wifi(.manual(["127.0.0.1"])), ethernet(.automatic), vpnService])
        let (decision, _) = DNSFollow.decide(made, memory: settled)
        XCTAssertEqual(decision, .apply(target: ["127.0.0.1"], source: .clientResolver))
        let steps = DNSFollow.steps(decision, input: made)
        XCTAssertEqual(steps, [FixStep(fix: dns, target: .dnsServers(service: ethernetName), original: .absent, value: .list(["127.0.0.1"]))])
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: FixFacts(networkServices: made.services, uplinkHasIPv4: true),
                                                in: &originals, at: t0))
        XCTAssertEqual(Array(originals.dnsServers.keys), [ethernetName])
    }

    // MARK: - Originals and restore

    func testTheOriginalIsKeptBeforeTheFirstChangeAndNeverOverwrittenWhenTheTargetChanges() {
        var originals = HelperOriginals()
        let facts = FixFacts(networkServices: [wifi(.automatic)], uplinkHasIPv4: true)
        let first = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .absent, value: .list(["127.0.0.1"]))
        XCTAssertTrue(HelperFixes.keepOriginals(of: [first], facts: facts, in: &originals, at: t0))
        XCTAssertEqual(HelperFixes.originalsKept(for: [first], in: originals), [first])
        let second = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .list(["127.0.0.1"]), value: .list(["198.18.0.2"]))
        XCTAssertTrue(HelperFixes.keepOriginals(of: [second], facts: facts, in: &originals, at: t0 + 60))
        XCTAssertEqual(originals.dnsServers[wifiName]?.original, .automatic)
        XCTAssertEqual(originals.dnsServers[wifiName]?.ours, .manual(["198.18.0.2"]))
        XCTAssertEqual(originals.dnsServers[wifiName]?.at, t0)
        // Again the same: nothing new to save.
        XCTAssertFalse(HelperFixes.keepOriginals(of: [second], facts: facts, in: &originals, at: t0 + 90))
    }

    func testRestoringPutsBackAutomaticAsAutomaticAndAListAsTheSameList() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.automatic), ethernetName: entry(.manual(["192.0.2.53", "192.0.2.54"]))]
        let current = FixFacts(networkServices: [wifi(.manual(["127.0.0.1"])), ethernet(.manual(["127.0.0.1"]))], uplinkHasIPv4: true)
        let plan = DNSFollow.restorePlan(originals: originals, current: current)
        XCTAssertEqual(plan.conflicts, [])
        XCTAssertEqual(Set(plan.steps.map(\.target)), [.dnsServers(service: wifiName), .dnsServers(service: ethernetName)])
        let commands = plan.steps.compactMap(HelperFixes.command(for:))
        XCTAssertEqual(Set(commands.map { "\($0)" }).count, 1)
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/networksetup", arguments: ["-setdnsservers", wifiName, "Empty"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/networksetup",
                                             arguments: ["-setdnsservers", ethernetName, "192.0.2.53", "192.0.2.54"])))
        // Read again after the steps: back as they were, and forgotten.
        let after = FixFacts(networkServices: [wifi(.automatic), ethernet(.manual(["192.0.2.53", "192.0.2.54"]))], uplinkHasIPv4: true)
        let settledTargets = HelperFixes.settled(record: HelperFixes.fixRecord(originals: originals, current: after), current: after,
                                                 fixes: [dns])
        XCTAssertEqual(DNSFollow.finishRestore(plan, settled: settledTargets, originals: &originals), 0)
        XCTAssertTrue(originals.dnsServers.isEmpty)
    }

    func testAValueChangedByTheUserWhileInEffectIsLeftAloneAndNeverWrittenAgain() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.automatic), ethernetName: entry(.automatic)]
        let services = [wifi(.manual(["192.0.2.77"])), ethernet(.manual(["127.0.0.1"]))]
        let (reconciled, marked) = DNSFollow.reconcile(originals: originals, services: services)
        XCTAssertEqual(marked, 1)
        XCTAssertEqual(reconciled.dnsServers[wifiName]?.leftAlone, true)
        XCTAssertEqual(reconciled.dnsServers[ethernetName]?.leftAlone, false)
        XCTAssertEqual(DNSFollow.reconcile(originals: reconciled, services: services).leftAlone, 0, "counted once")
        var memory = settled
        memory.verifyingSince = t0 - 2
        let made = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], fakeIP: true, services: services,
                         originals: reconciled.dnsServers)
        let (decision, _) = DNSFollow.decide(made, memory: memory)
        XCTAssertEqual(decision, .wait(.inEffect), "the user's choice counts as done")
        // Never written again, even when the fix applies anew.
        let again = input(services: services, originals: reconciled.dnsServers)
        XCTAssertEqual(DNSFollow.steps(.apply(target: ["127.0.0.1"], source: .clientResolver), input: again), [])
        let step = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .list(["192.0.2.77"]), value: .list(["127.0.0.1"]))
        XCTAssertEqual(HelperFixes.originalsKept(for: [step], in: reconciled), [])
        XCTAssertNil(HelperFixes.fixRecord(originals: reconciled, current: FixFacts(networkServices: services, uplinkHasIPv4: true))
            .entry(for: .dnsServers(service: wifiName)), "nothing to put back")
    }

    func testRestoringLeavesAValueTheUserChangedAndCountsIt() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.automatic, leftAlone: true), ethernetName: entry(.automatic)]
        let current = FixFacts(networkServices: [wifi(.manual(["192.0.2.77"])), ethernet(.manual(["192.0.2.99"]))], uplinkHasIPv4: true)
        let plan = DNSFollow.restorePlan(originals: originals, current: current)
        XCTAssertEqual(plan.steps, [])
        XCTAssertEqual(plan.conflicts.map(\.target), [.dnsServers(service: ethernetName)])
        // Turned off: the user's own now, forgotten. (While the fix stays wanted they are kept as
        // the user's instead: DNSFollowFixTests.testTheUsersSettingIsForgottenOnlyWhenTheFixIsTurnedOffOrProtectionGoesOff.)
        let kept = DNSFollow.finishRestore(plan, settled: [], originals: &originals, reason: .notWanted)
        XCTAssertEqual(kept, 2)
        XCTAssertTrue(originals.dnsServers.isEmpty, "the user's own now: forgotten")
    }

    func testAValueThatReadsAsTheOriginalIsForgottenWithoutACommand() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.manual(["192.0.2.53"]))]
        let current = FixFacts(networkServices: [wifi(.manual(["192.0.2.53"]))], uplinkHasIPv4: true)
        let plan = DNSFollow.restorePlan(originals: originals, current: current)
        XCTAssertEqual(plan.steps, [])
        XCTAssertEqual(plan.forget, [.dnsServers(service: wifiName)])
        let record = HelperFixes.fixRecord(originals: originals, current: current)
        XCTAssertEqual(DNSFollow.finishRestore(plan, settled: HelperFixes.settled(record: record, current: current, fixes: [dns]),
                                               originals: &originals), 0)
        XCTAssertTrue(originals.dnsServers.isEmpty)
    }

    func testAnUnreadableServiceIsNotTouchedAndItsRecordIsKept() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.automatic)]
        for services in [[wifi(nil)], []] as [[FixFacts.NetworkService]] {
            let current = FixFacts(networkServices: services, uplinkHasIPv4: true)
            let plan = DNSFollow.restorePlan(originals: originals, current: current)
            XCTAssertEqual(plan.steps, [])
            XCTAssertEqual(plan.unreadable, [.dnsServers(service: wifiName)])
            var kept = originals
            _ = DNSFollow.finishRestore(plan, settled: [], originals: &kept)
            XCTAssertEqual(kept.dnsServers[wifiName], originals.dnsServers[wifiName])
        }
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testOriginalsWithDNSEntriesSurviveARoundTripKeepingUnknownFields() throws {
        let text = """
            {"ipv6Modes": {}, "computerName": {"value": "Anna's MacBook Pro", "at": 1800000000},
             "dnsServers": {"Anna's Wi-Fi": {"original": {"mode": "automatic"}, "ours": {"mode": "manual", "servers": ["127.0.0.1"]},
                                             "at": 1800000000, "leftAlone": true, "laterNote": {"x": [1, 2]}},
                            "Ethernet": {"original": {"mode": "manual", "servers": ["192.0.2.53", "192.0.2.54"]},
                                         "ours": {"mode": "manual", "servers": ["127.0.0.1"]}, "at": 1800000001}},
             "laterItem": {"value": 3}}
            """
        let originals = try JSONDecoder().decode(HelperOriginals.self, from: Data(text.utf8))
        XCTAssertEqual(originals.dnsServers[wifiName]?.original, .automatic)
        XCTAssertEqual(originals.dnsServers[wifiName]?.leftAlone, true)
        XCTAssertEqual(originals.dnsServers["Ethernet"]?.original, .manual(["192.0.2.53", "192.0.2.54"]))
        XCTAssertEqual(originals.dnsServers["Ethernet"]?.leftAlone, false)
        XCTAssertEqual(originals.dnsServers[wifiName]?.unknownFields["laterNote"], .object(["x": .array([.int(1), .int(2)])]))
        let written = try object(try JSONEncoder().encode(originals))
        XCTAssertEqual(written, try object(Data(text.utf8)))
        // No DNS entry: no key, as before 0.4.4.
        var none = originals
        none.dnsServers = [:]
        XCTAssertNil(try object(try JSONEncoder().encode(none))["dnsServers"])
        XCTAssertNil(try object(try JSONEncoder().encode(HelperOriginals()))["dnsServers"])
    }

    func testAnEarlierHelpersFileKeepsTheDNSKeyItCannotRead() throws {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.manual(["192.0.2.53"]))]
        let data = try JSONEncoder().encode(originals)
        let top = try object(data)
        // The keys a 0.4.3 helper knows, and the one it does not.
        let earlier: Set<String> = ["zoneLink", "automaticZone", "cityKeys", "locationServices", "ipv6Modes", "computerName",
                                    "localHostName", "hostName", "regionFormat", "ipconfigVerbose"]
        XCTAssertEqual(Set(top.allKeys.compactMap { $0 as? String }).subtracting(earlier), ["dnsServers"])
        // A helper that does not know the key keeps it whole (`unknownItems`), under any name.
        var renamed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        renamed["dnsServersOfALaterVersion"] = renamed.removeValue(forKey: "dnsServers")
        let renamedData = try JSONSerialization.data(withJSONObject: renamed)
        let read = try JSONDecoder().decode(HelperOriginals.self, from: renamedData)
        XCTAssertTrue(read.dnsServers.isEmpty)
        XCTAssertNotNil(read.unknownItems["dnsServersOfALaterVersion"])
        XCTAssertEqual(try object(try JSONEncoder().encode(read)), try object(renamedData))
    }

    func testAnEntryWithAnUnknownSettingIsKeptVerbatimAndNeverActedOn() throws {
        let text = """
            {"ipv6Modes": {},
             "dnsServers": {"Anna's Wi-Fi": {"original": {"mode": "dhcpOverride", "servers": ["192.0.2.53"]},
                                             "ours": {"mode": "manual", "servers": ["127.0.0.1"]}, "at": 1800000000},
                            "Thunderbolt Ethernet": {"original": {"mode": "manual", "servers": ["192.0.2.53"], "searchDomains": ["x"]},
                                                     "ours": {"mode": "manual", "servers": ["127.0.0.1"]}, "at": 1800000000},
                            "Ethernet": {"original": {"mode": "automatic"}, "ours": {"mode": "manual", "servers": ["127.0.0.1"]},
                                         "at": 1800000001}}}
            """
        var originals = try JSONDecoder().decode(HelperOriginals.self, from: Data(text.utf8))
        XCTAssertEqual(Array(originals.dnsServers.keys), ["Ethernet"])
        XCTAssertEqual(Set(originals.dnsUnreadable.keys), [wifiName, ethernetName])
        XCTAssertEqual(try object(try JSONEncoder().encode(originals)), try object(Data(text.utf8)))
        // Never planned, recorded over, put back or forgotten.
        let services = [wifi(.manual(["127.0.0.1"])), ethernet(.automatic)]
        let current = FixFacts(networkServices: services, uplinkHasIPv4: true)
        XCTAssertNil(HelperFixes.fixRecord(originals: originals, current: current).entry(for: .dnsServers(service: wifiName)))
        let step = FixStep(fix: dns, target: .dnsServers(service: ethernetName), original: .absent, value: .list(["127.0.0.1"]))
        XCTAssertFalse(HelperFixes.keepOriginals(of: [step], facts: current, in: &originals, at: t0))
        XCTAssertEqual(HelperFixes.originalsKept(for: [step], in: originals), [])
        let made = input(services: services, laterServices: Set(originals.dnsUnreadable.keys))
        XCTAssertEqual(DNSFollow.steps(.apply(target: ["127.0.0.1"], source: .clientResolver), input: made), [])
        originals.forgetAllDNS()
        XCTAssertEqual(Set(originals.dnsUnreadable.keys), [wifiName, ethernetName])
        XCTAssertFalse(originals.description.contains(wifiName))
    }

    func testNoDescriptionOrMirrorOfTheRecordNamesAnAddressOrAService() {
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: entry(.manual(["192.0.2.53"]), ours: .manual(["127.0.0.1"]))]
        let target = FixTarget.dnsServers(service: wifiName)
        let step = FixStep(fix: dns, target: target, original: .list(["192.0.2.53"]), value: .list(["127.0.0.1"]))
        let conflict = FixConflict(fix: dns, target: target, ours: .list(["127.0.0.1"]), found: .list(["192.0.2.77"]))
        let entry = originals.dnsServers[wifiName]!
        let made = input(globalDNS: ["192.0.2.53"], services: [wifi(.manual(["192.0.2.53"]))], originals: originals.dnsServers)
        var texts = [String(describing: originals), String(describing: entry), String(describing: target), String(describing: step),
                     String(describing: conflict), String(describing: entry.original), String(describing: made),
                     String(describing: DNSFollowDecision.apply(target: ["127.0.0.1"], source: .clientResolver)),
                     String(describing: FixFacts.NetworkService(name: wifiName, physical: true, ipv6: nil, dns: .manual(["192.0.2.53"]))),
                     String(describing: HelperFixes.fixRecord(originals: originals, current: FixFacts(uplinkHasIPv4: true))),
                     String(describing: HelperFixes.command(for: step))]
        for value in [originals, entry, target, step, conflict, made] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            texts.append(dumped)
        }
        for text in texts {
            for secret in ["192.0.2", "127.0.0.1", wifiName, "Anna"] {
                XCTAssertFalse(text.contains(secret), "\(secret) in: \(text)")
            }
        }
        XCTAssertEqual(target.description, "DNS of a network service")
        XCTAssertTrue(originals.description.contains("systemDNS"))
    }

    // MARK: - The window's memory of the row

    func testTheRowSaysRestoredOnlyAfterTheFixWasSeenInEffect() {
        // The helper's lock with the tunnel gone (the reason the helper restores on as a drop).
        let gone = LockState(frozen: true, reasons: [.noTunnel], since: t0)
        var row = DNSFollowRowMemory()
        row.observe(.pending, lock: gone)
        XCTAssertFalse(row.dropped, "waiting, never in effect")
        row.observe(.applied, lock: gone)
        XCTAssertFalse(row.dropped)
        row.observe(.pending, lock: gone)
        XCTAssertTrue(row.dropped)
        row.observe(.pending, lock: gone)
        XCTAssertTrue(row.dropped)
        row.observe(.applied, lock: gone)
        XCTAssertFalse(row.dropped)
        row.observe(nil, lock: gone)
        XCTAssertFalse(row.dropped)
        row.observe(.pending, lock: gone)
        XCTAssertFalse(row.dropped, "turned off and on again: waiting")
        row.observe(.applied, lock: gone)
        row.observe(.cannotOnThisMac, lock: gone)
        row.observe(.pending, lock: gone)
        XCTAssertFalse(row.dropped)
    }

    func testOnlyAHelperThatKnowsTheFixIsOfferedIt() {
        XCTAssertFalse(DNSFollow.helperKnowsFix(version: "0.4.3"))
        XCTAssertFalse(DNSFollow.helperKnowsFix(version: "0.3.1"))
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: "0.4.4"))
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: "0.4.4-dev"))
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: "0.5.0"))
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: nil), "not known: a build of one's own")
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: "dev"))
    }

    func testNormalisingKeepsOrderAndDropsWhatIsNoAddress() {
        XCTAssertEqual(DNSFollow.normalized([" 192.0.2.53 ", "", "FE80::1", "192.0.2.53", "nameserver", "2001:DB8::0:1", "fe80::1%en0"]),
                       ["192.0.2.53", "fe80::1", "2001:db8::1"])
    }
}
