import Foundation
import XCTest
@testable import ZCCore

/// The fixes to the review of "System DNS follows the VPN" (0.4.4), beyond the reviewer's own tests
/// (`DNSFollowReviewTests`): each states a rule the fix keeps so that the Mac's DNS never points at
/// a resolver that goes away with nothing on record to put it back.
final class DNSFollowFixTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let wifiName = "Anna's Wi-Fi"
    private let ethernetName = "Thunderbolt Ethernet"

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private func ethernet(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: ethernetName, physical: true, ipv6: .automatic, dns: setting)
    }

    private let tunnel = HelperEnvironment(conditions: [.dnsOutsideTunnel], dnsPaths: [.physical], automaticZone: false,
                                           uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    private let tunnelLocalDNS = HelperEnvironment(conditions: [], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                                                   globalIPv6OutsideTunnel: false)
    private let tunnelTunnelDNS = HelperEnvironment(conditions: [], dnsPaths: [.tunnel], automaticZone: false, uplinkHasIPv4: true,
                                                    globalIPv6OutsideTunnel: false)
    private let noTunnel = HelperEnvironment(conditions: [.noTunnel], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                             globalIPv6OutsideTunnel: false)

    private let rootClient = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false)

    private func network(router: String = "192.0.2.1", dns: [String] = ["192.0.2.53"]) -> NetworkSignature {
        NetworkSignature(ipv4: ["PrimaryInterface": "utun4", "Router": router], ipv6: nil, dns: ["ServerAddresses": dns], proxies: nil)
    }

    private func input(now: Timestamp? = nil, wanted: Bool = true, enabled: Bool = true, stopping: Bool = false,
                       environment: HelperEnvironment? = nil, globalDNS: [String]? = ["192.0.2.53"], listeners: [ResolverListener]? = nil,
                       fakeIP: Bool? = nil, services: [FixFacts.NetworkService]? = nil, originals: [String: DNSFollowEntry] = [:],
                       network: NetworkSignature? = nil) -> DNSFollowInput {
        DNSFollowInput(now: now ?? t0, wanted: wanted, protectionEnabled: enabled, probation: false, stopping: stopping,
                       environment: environment ?? tunnel, globalDNS: globalDNS, listeners: listeners ?? [rootClient], daemonVPN: nil,
                       fakeIPWord: fakeIP, services: services ?? [wifi(.automatic)], originals: originals, network: network ?? self.network())
    }

    private var settled: DNSFollowMemory {
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        return memory
    }

    // MARK: - Finding 1: a list longer than a target is put back, and nothing is written that could not be

    func testAnOriginalOfAnyLengthHasACommandAndOnlyTheTargetIsCapped() {
        let five = ["192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4", "2001:db8::1"]
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(five), service: wifiName), ["-setdnsservers", wifiName] + five)
        // Still none for what is no list of addresses, or a service networksetup could take for an option.
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual([]), service: wifiName), [])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(["192.0.2.1", "nameserver"]), service: wifiName), [])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(five), service: "-x"), [])
        // The target the fix writes is never longer than `maxServers`.
        let made = input(environment: tunnelTunnelDNS, globalDNS: five.map { $0.replacingOccurrences(of: "192.0.2.", with: "198.18.0.") },
                         fakeIP: true)
        XCTAssertEqual(DNSFollow.chooseTarget(made)?.target.count, DNSFollow.maxServers)
    }

    func testNoServiceIsWrittenWhoseSettingCouldNotBePutBack() {
        // Defence in depth: whatever the parser lets through, a service whose present setting (or
        // recorded original) has no command that puts it back is never written.
        let odd = FixFacts.NetworkService(name: "-odd", physical: true, ipv6: .automatic, dns: .automatic)
        let empty = FixFacts.NetworkService(name: ethernetName, physical: true, ipv6: .automatic, dns: .manual([]))
        let made = input(services: [wifi(.automatic), odd, empty])
        let (decision, _) = DNSFollow.decide(made, memory: settled)
        XCTAssertEqual(decision, .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(DNSFollow.steps(decision, input: made).map(\.target), [.dnsServers(service: wifiName)])
        // An entry whose original could not be put back is not written over again either.
        var unrestorable = DNSFollowEntry(original: .manual([]), ours: .manual(["127.0.0.1"]), at: t0 - 100)
        unrestorable.leftAlone = false
        let withEntry = input(services: [wifi(.manual(["198.18.0.9"]))], originals: [wifiName: unrestorable])
        XCTAssertEqual(DNSFollow.steps(.apply(target: ["127.0.0.1"], source: .clientResolver), input: withEntry), [])
        // Only such services: nothing the fix may change on this Mac.
        let only = input(services: [odd, empty])
        XCTAssertEqual(DNSFollow.decide(only, memory: settled).0, .wait(.noPhysicalService))
    }

    // MARK: - Finding 2: an entry goes only once a reading shows the original again

    func testAChangeOfTargetBackToTheOriginalKeepsTheEntryUntilTheServiceReadsAsTheOriginal() {
        let users: DNSSetting = .manual(["192.0.2.77"])
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keepDNS(service: wifiName, original: users, ours: .manual(["127.0.0.1"]), at: t0))
        // The new target is the user's own server: the entry stays, with the fix's earlier value.
        XCTAssertTrue(originals.keepDNS(service: wifiName, original: .manual(["127.0.0.1"]), ours: users, at: t0 + 10))
        XCTAssertEqual(originals.dnsServers[wifiName]?.original, users)
        XCTAssertEqual(originals.dnsServers[wifiName]?.ours, users)
        // The write has not taken yet: the service holds the fix's earlier value; it goes back to the user's.
        let stillOurs = [wifi(.manual(["127.0.0.1"]))]
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: stillOurs).leftAlone, 0)
        let plan = DNSFollow.restorePlan(originals: originals, current: FixFacts(networkServices: stillOurs, uplinkHasIPv4: true))
        XCTAssertEqual(plan.steps, [FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .list(["127.0.0.1"]),
                                            value: users.fixValue)])
        // Read back as the user's own: nothing of the fix's is left, and the entry goes.
        let back = DNSFollow.reconcile(originals: originals, services: [wifi(users)])
        XCTAssertEqual(back.leftAlone, 0)
        XCTAssertNil(back.originals.dnsServers[wifiName])
    }

    // MARK: - Finding 3: every value the fix wrote is its own until the latest is read back

    func testEveryValueTheFixWroteCountsAsItsOwnUntilTheLatestIsReadBack() throws {
        var originals = HelperOriginals()
        originals.keepDNS(service: wifiName, original: .automatic, ours: .manual(["127.0.0.1"]), at: t0)
        originals.keepDNS(service: wifiName, original: .manual(["127.0.0.1"]), ours: .manual(["198.18.0.2"]), at: t0 + 10)
        originals.keepDNS(service: wifiName, original: .manual(["198.18.0.2"]), ours: .manual(["198.18.0.3"]), at: t0 + 20)
        XCTAssertEqual(originals.dnsServers[wifiName]?.earlierOurs, [.manual(["127.0.0.1"]), .manual(["198.18.0.2"])])
        for held in ["127.0.0.1", "198.18.0.2", "198.18.0.3"] {
            let services = [wifi(.manual([held]))]
            XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: services).leftAlone, 0, held)
            let current = FixFacts(networkServices: services, uplinkHasIPv4: true)
            let plan = DNSFollow.restorePlan(originals: originals, current: current)
            XCTAssertEqual(plan.conflicts, [], held)
            XCTAssertEqual(plan.steps.map(\.value), [.absent], "\(held) goes back to none set by hand")
            XCTAssertEqual(HelperFixes.fixRecord(originals: originals, current: current).entry(for: .dnsServers(service: wifiName))?.ours,
                           .list([held]), "restore-all sees it as the fix's own too")
        }
        // The latest read back: the earlier values are no longer in place, and are no longer the
        // fix's, but for the resolver on this Mac: software that puts back what it found can put
        // it back, and it goes with its client (round 2 of the review).
        let taken = DNSFollow.reconcile(originals: originals, services: [wifi(.manual(["198.18.0.3"]))]).originals
        XCTAssertEqual(taken.dnsServers[wifiName]?.earlierOurs, [.manual(["127.0.0.1"])])
        XCTAssertEqual(DNSFollow.reconcile(originals: taken, services: [wifi(.manual(["127.0.0.1"]))]).leftAlone, 0)
        XCTAssertEqual(DNSFollow.reconcile(originals: taken, services: [wifi(.manual(["198.18.0.2"]))]).leftAlone, 1)
        // The earlier values are kept on disk, and an entry without them is the same bytes as before.
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        let plain = try JSONEncoder().encode(DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("earlier"))
        XCTAssertFalse(String(describing: originals.dnsServers[wifiName]!).contains("198.18"))
    }

    // MARK: - Finding 4: the user's change stays the user's while the fix is wanted

    func testTheUsersSettingIsForgottenOnlyWhenTheFixIsTurnedOffOrProtectionGoesOff() {
        let left = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 100, leftAlone: true)
        let ours = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 100)
        let services = [wifi(.manual(["192.0.2.77"])), ethernet(.manual(["192.0.2.99"]))]
        let current = FixFacts(networkServices: services, uplinkHasIPv4: true)
        for reason in DNSFollowRestoreReason.allCases {
            var originals = HelperOriginals()
            originals.dnsServers = [wifiName: left, ethernetName: ours]
            let plan = DNSFollow.restorePlan(originals: originals, current: current)
            XCTAssertEqual(plan.conflicts.map(\.target), [.dnsServers(service: ethernetName)])
            XCTAssertEqual(DNSFollow.finishRestore(plan, settled: [], originals: &originals, reason: reason), 2, reason.rawValue)
            switch reason {
            case .notWanted, .protectionOff:
                XCTAssertTrue(originals.dnsServers.isEmpty, reason.rawValue)
            case .helperStopping, .tunnelDropped, .resolverGone, .notAnswering:
                XCTAssertEqual(originals.dnsServers[wifiName]?.leftAlone, true, reason.rawValue)
                XCTAssertEqual(originals.dnsServers[ethernetName]?.leftAlone, true, "changed by the user since: the user's, \(reason.rawValue)")
            }
        }
        // A restore that does not say why keeps them too.
        var originals = HelperOriginals()
        originals.dnsServers = [wifiName: left]
        DNSFollow.finishRestore(FixRestore(), settled: [], originals: &originals)
        XCTAssertEqual(originals.dnsServers[wifiName]?.leftAlone, true)
    }

    func testOnlyTheUsersSettingsOnRecordGoWhenTheFixIsTurnedOffAndStayOtherwise() {
        let left = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 100, leftAlone: true)
        let services = [wifi(.manual(["192.0.2.77"]))]
        // Turned off, or protection off: a restore, to forget them.
        XCTAssertEqual(DNSFollow.decide(input(wanted: false, services: services, originals: [wifiName: left]), memory: settled).0,
                       .restore(.notWanted))
        XCTAssertEqual(DNSFollow.decide(input(enabled: false, services: services, originals: [wifiName: left]), memory: settled).0,
                       .restore(.protectionOff))
        // The tunnel drops, or the helper stops: nothing to put back, and nothing forgotten.
        XCTAssertEqual(DNSFollow.decide(input(environment: noTunnel, services: services, originals: [wifiName: left]), memory: settled).0,
                       .wait(.noTunnel))
        XCTAssertEqual(DNSFollow.decide(input(stopping: true, services: services, originals: [wifiName: left]), memory: settled).0,
                       .wait(.notWanted))
        // After a restart of the helper (a fresh memory) the user's setting is still never written.
        let restarted = input(services: services, originals: [wifiName: left])
        XCTAssertEqual(DNSFollow.steps(.apply(target: ["127.0.0.1"], source: .clientResolver), input: restarted), [])
    }

    // MARK: - Finding 5: a resolver that did not answer is not pointed at again on the same network

    func testAfterNoAnswerNothingIsAppliedAgainUntilTheNetworkOrTheResolversChange() {
        var memory = settled
        memory.verifyingSince = t0 - 20
        let entry = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 30)
        let pointed = input(environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], services: [wifi(.manual(["127.0.0.1"]))],
                            originals: [wifiName: entry], network: network(dns: ["127.0.0.1"]))
        let (restored, held) = DNSFollow.decide(pointed, memory: memory)
        XCTAssertEqual(restored, .restore(.notAnswering))
        memory = held
        // A day on the same network with the same resolver: never again.
        var at = t0 + 10
        while at < t0 + 86_400 {
            let (decision, next) = DNSFollow.decide(input(now: at), memory: memory)
            XCTAssertEqual(decision, .wait(.holding), "\(Int(at - t0)) s after the restore")
            memory = next
            at += 3_600
        }
        // The client started again (another process on the same address), or another network: one more try.
        let restartedClient = ResolverListener(pid: 301, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false)
        XCTAssertEqual(DNSFollow.decide(input(now: at, listeners: [restartedClient]), memory: memory).0, .wait(.settling))
        XCTAssertEqual(DNSFollow.decide(input(now: at, network: network(router: "192.0.2.254")), memory: memory).0, .wait(.settling))
        // Turning the fix off and on again is a new start too.
        let (_, off) = DNSFollow.decide(input(now: at, wanted: false), memory: memory)
        XCTAssertEqual(DNSFollow.decide(input(now: at + 1), memory: off).0, .wait(.settling))
    }

    func testFailedWritesHoldForAWhileOnly() {
        var memory = settled
        let made = input()
        for _ in 0..<DNSFollow.failuresBeforeCannot { memory.noteWrites(failed: true, input: made) }
        XCTAssertEqual(DNSFollow.decide(input(now: t0 + DNSFollow.hold - 1), memory: memory).0, .wait(.holding))
        XCTAssertEqual(DNSFollow.decide(input(now: t0 + DNSFollow.hold), memory: memory).0, .wait(.settling))
    }

    // MARK: - Finding 7: "the VPN dropped" only when the helper says the tunnel stopped carrying the route

    func testTheRowSaysTheVPNDroppedOnlyWhileTheHelpersLockNamesTheRoute() {
        let carried = LockState(frozen: true, reasons: [.dnsUnknown], since: t0)
        for reason in [LockReason.offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown] {
            var row = DNSFollowRowMemory()
            row.observe(.applied, lock: LockState(frozen: false, since: t0))
            row.observe(.pending, lock: LockState(frozen: true, reasons: [reason, .exitUnconfirmed], since: t0))
            XCTAssertTrue(row.dropped, reason.rawValue)
            // The VPN is back and the fix settles: waiting again, not "restored".
            row.observe(.pending, lock: carried)
            XCTAssertFalse(row.dropped, reason.rawValue)
        }
        var row = DNSFollowRowMemory()
        row.observe(.applied, lock: nil)
        row.observe(.pending, lock: carried)
        XCTAssertFalse(row.dropped, "restored with the tunnel carrying the route: not the VPN's doing")
        row.observe(.pending, lock: nil)
        XCTAssertFalse(row.dropped, "no word on the route")
        // Never in effect: waiting, whatever the route.
        var fresh = DNSFollowRowMemory()
        fresh.observe(.pending, lock: LockState(frozen: true, reasons: [.noTunnel], since: t0))
        XCTAssertFalse(fresh.dropped)
    }

    // MARK: - Risk 7: the stop's restore ends within launchd's limit

    func testTheStopsRestoreEndsWellWithinLaunchdsLimit() {
        // launchd sends SIGKILL 20 s after SIGTERM to a job without ExitTimeOut (the helper's has none).
        XCTAssertLessThanOrEqual(DNSFollow.stopBudget + 5, 20)
        XCTAssertLessThan(DNSFollow.stopLockWait, DNSFollow.stopBudget)
        let start = Date(timeIntervalSince1970: t0)
        let deadline = start.addingTimeInterval(DNSFollow.stopBudget)
        XCTAssertEqual(DNSFollow.timeLimit(5, deadline: nil, now: start), 5)
        XCTAssertEqual(DNSFollow.timeLimit(5, deadline: deadline, now: start), 5)
        XCTAssertEqual(DNSFollow.timeLimit(5, deadline: deadline, now: deadline.addingTimeInterval(-2)), 2)
        XCTAssertNil(DNSFollow.timeLimit(5, deadline: deadline, now: deadline.addingTimeInterval(-0.1)), "too little left to run a tool")
        XCTAssertNil(DNSFollow.timeLimit(5, deadline: deadline, now: deadline.addingTimeInterval(1)))
    }
}
