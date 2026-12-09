import Foundation
import XCTest
@testable import ZCCore

/// Review of "System DNS follows the VPN" (0.4.4): each test states what must hold. The looks are
/// driven the way `Sources/zonecloakd/SystemDNS.swift` drives them (reconcile, decide, keep the
/// originals and carry out the steps whose original is kept, or restore three-way and forget what
/// settled), with networksetup modelled as taking exactly the command `HelperFixes.command` gives.
final class DNSFollowReviewTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let wifiName = "Anna's Wi-Fi"

    private let tunnelPhysicalDNS = HelperEnvironment(conditions: [.dnsOutsideTunnel], dnsPaths: [.physical], automaticZone: false,
                                                      uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    private let tunnelLocalDNS = HelperEnvironment(conditions: [], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                                                   globalIPv6OutsideTunnel: false)
    private let tunnelTunnelDNS = HelperEnvironment(conditions: [], dnsPaths: [.tunnel], automaticZone: false, uplinkHasIPv4: true,
                                                    globalIPv6OutsideTunnel: false)
    private var noTunnel: HelperEnvironment {
        HelperEnvironment(conditions: [DaemonVPNPolicy.routeIsNoTunnel.first!], dnsPaths: [.physical], automaticZone: false,
                          uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    }

    private let rootResolver = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: true)
    private let signature = NetworkSignature(ipv4: ["PrimaryInterface": "utun4", "Router": "192.0.2.1"], ipv6: nil,
                                             dns: ["ServerAddresses": ["192.0.2.53"]], proxies: nil)

    /// The helper's side of the looks, as SystemDNS.swift has it.
    private struct Helper {
        var services: [FixFacts.NetworkService]
        var originals = HelperOriginals()
        var memory = DNSFollowMemory()
        /// Whether networksetup takes a write (false: it fails, as a timed-out tool does).
        var writesTake = true
        var applies = 0

        var wifi: DNSSetting? { services.first?.dns }

        mutating func look(now: Timestamp, environment: HelperEnvironment, globalDNS: [String], listeners: [ResolverListener],
                           fakeIP: Bool?, network: NetworkSignature) -> DNSFollowDecision {
            let physical = services.filter(\.physical)
            originals = DNSFollow.reconcile(originals: originals, services: physical).originals
            let input = DNSFollowInput(now: now, wanted: true, protectionEnabled: true, probation: false, stopping: false,
                                       environment: environment, globalDNS: globalDNS, listeners: listeners, daemonVPN: nil,
                                       fakeIPWord: fakeIP, services: physical, originals: originals.dnsServers,
                                       laterServices: Set(originals.dnsUnreadable.keys), network: network)
            let (decision, next) = DNSFollow.decide(input, memory: memory)
            memory = next
            let current = FixFacts(networkServices: services, uplinkHasIPv4: false)
            switch decision {
            case .apply:
                applies += 1
                let steps = DNSFollow.steps(decision, input: input)
                HelperFixes.keepOriginals(of: steps, facts: current, in: &originals, at: now)
                let kept = HelperFixes.originalsKept(for: steps, in: originals)
                var carried = 0
                for step in kept where write(step) { carried += 1 }
                memory.noteWrites(failed: steps.count - carried > 0, input: input)
            case .restore:
                let plan = DNSFollow.restorePlan(originals: originals, current: current)
                for step in plan.steps { _ = write(step) }
                let after = FixFacts(networkServices: services, uplinkHasIPv4: false)
                let remaining = HelperFixes.fixRecord(originals: originals, current: after)
                let settled = HelperFixes.settled(record: remaining, current: after, fixes: [.systemDNSFollowsVPN])
                DNSFollow.finishRestore(plan, settled: settled, originals: &originals)
            case .wait:
                break
            }
            return decision
        }

        /// networksetup -setdnsservers, as `carryOutDNSFollow` runs it: nothing without a command.
        mutating func write(_ step: FixStep) -> Bool {
            guard HelperFixes.command(for: step) != nil, writesTake, case .dnsServers(let name) = step.target,
                  let index = services.firstIndex(where: { $0.name == name }), let setting = DNSSetting(fixValue: step.value)
            else { return false }
            services[index].dns = setting.normalized
            return true
        }
    }

    private func wifiService(_ setting: DNSSetting) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    // MARK: - A list of servers set by hand comes back as the same list

    /// macOS takes any number of DNS servers by hand (four, two of each address family, is common).
    /// The fix records such a list as the original and writes over it, so it must also be able to
    /// put it back when the tunnel drops; otherwise the Mac stays on the client's resolver.
    func testAUsersListOfFourServersIsPutBackWhenTheTunnelDrops() {
        let users: DNSSetting = .manual(["192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"])
        var helper = Helper(services: [wifiService(users)])
        var now = t0
        var applied = false
        for _ in 0..<5 where !applied {
            let decision = helper.look(now: now, environment: tunnelPhysicalDNS, globalDNS: ["192.0.2.53"], listeners: [rootResolver],
                                       fakeIP: nil, network: signature)
            if case .apply = decision { applied = true }
            now += 10
        }
        XCTAssertTrue(applied, "the fix applies over a list of four servers")
        XCTAssertEqual(helper.wifi, .manual(["127.0.0.1"]), "the fix wrote the client's resolver")
        XCTAssertEqual(helper.originals.dnsServers[wifiName]?.original, users)

        let decision = helper.look(now: now, environment: noTunnel, globalDNS: ["192.0.2.53"], listeners: [rootResolver], fakeIP: nil,
                                   network: signature)
        XCTAssertEqual(decision, .restore(.tunnelDropped))
        XCTAssertEqual(helper.wifi, users, "after the drop the user's own four servers are back")
    }

    func testEveryOriginalTheFixRecordsHasACommandThatPutsItBack() {
        let users: DNSSetting = .manual(["192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"])
        let restore = FixStep(fix: .systemDNSFollowsVPN, target: .dnsServers(service: wifiName), original: .list(["127.0.0.1"]),
                              value: users.fixValue)
        XCTAssertNotNil(HelperFixes.command(for: restore))
    }

    // MARK: - The original survives a change of target

    /// The target moves from the client's resolver to the servers the system sends into the tunnel,
    /// which happen to be the user's own servers set by hand before the fix. The record must still
    /// hold the user's setting while the service holds the fix's value, and the drop must put the
    /// user's setting back, never the fix's own earlier value.
    func testWhenTheTargetBecomesTheUsersOwnServersTheUsersSettingIsStillPutBack() {
        let users: DNSSetting = .manual(["192.0.2.77"])
        var helper = Helper(services: [wifiService(users)])
        // 1. The client's resolver: applied over the user's own server.
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        helper.memory = memory
        let first = helper.look(now: t0, environment: tunnelPhysicalDNS, globalDNS: ["192.0.2.53"], listeners: [rootResolver],
                                fakeIP: nil, network: signature)
        XCTAssertEqual(first, .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(helper.wifi, .manual(["127.0.0.1"]))
        XCTAssertEqual(helper.originals.dnsServers[wifiName]?.original, users)

        // 2. The system's servers now go into the tunnel and are seen to answer there: the target
        //    is those servers, which are the user's own.
        let second = helper.look(now: t0 + 40, environment: tunnelTunnelDNS, globalDNS: ["192.0.2.77"], listeners: [rootResolver],
                                 fakeIP: true, network: signature)
        XCTAssertEqual(second, .apply(target: ["192.0.2.77"], source: .tunnelServers))
        if helper.wifi == .manual(["127.0.0.1"]) {
            XCTAssertEqual(helper.originals.dnsServers[wifiName]?.original, users,
                           "the service still holds the fix's value: its original must stay on record")
        }

        // 3. Whatever happens next, the drop puts the user's own server back.
        var now = t0 + 80
        for _ in 0..<5 {
            _ = helper.look(now: now, environment: tunnelTunnelDNS, globalDNS: ["192.0.2.77"], listeners: [rootResolver], fakeIP: true,
                            network: signature)
            now += 40
        }
        _ = helper.look(now: now, environment: noTunnel, globalDNS: ["192.0.2.53"], listeners: [rootResolver], fakeIP: nil,
                        network: signature)
        XCTAssertEqual(helper.wifi, users, "after the drop the service holds the user's server, not the fix's 127.0.0.1")
    }

    // MARK: - A failed write is not the user's change

    /// The fix moves the target; networksetup fails (a timeout). The service still holds the fix's
    /// earlier value, which is the fix's own, not a choice of the user's: it must not be marked as
    /// left to the user, and the drop must still put the original back.
    func testAFailedWriteOfANewTargetIsNotTakenForTheUsersChange() {
        var helper = Helper(services: [wifiService(.automatic)])
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        helper.memory = memory
        XCTAssertEqual(helper.look(now: t0, environment: tunnelPhysicalDNS, globalDNS: ["192.0.2.53"], listeners: [rootResolver],
                                   fakeIP: nil, network: signature), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(helper.wifi, .manual(["127.0.0.1"]))

        // The target moves to servers in the tunnel; that write fails.
        helper.writesTake = false
        XCTAssertEqual(helper.look(now: t0 + 40, environment: tunnelTunnelDNS, globalDNS: ["198.18.0.2"], listeners: [rootResolver],
                                   fakeIP: true, network: signature), .apply(target: ["198.18.0.2"], source: .tunnelServers))
        XCTAssertEqual(helper.wifi, .manual(["127.0.0.1"]), "the write did not take")
        helper.writesTake = true

        // The next look: still the fix's own value on the service.
        let physical = helper.services.filter(\.physical)
        let reconciled = DNSFollow.reconcile(originals: helper.originals, services: physical)
        XCTAssertEqual(reconciled.leftAlone, 0, "the fix's own earlier value is not a change of the user's")

        _ = helper.look(now: t0 + 80, environment: noTunnel, globalDNS: ["192.0.2.53"], listeners: [rootResolver], fakeIP: nil,
                        network: signature)
        XCTAssertEqual(helper.wifi, .automatic, "after the drop the service is back to none set by hand")
    }

    // MARK: - The user's own change stays the user's

    /// While the fix stands on the client's resolver, the user sets the Wi-Fi DNS by hand. The fix
    /// leaves it alone (`leftAlone`: "never written again"); with the tunnel up the whole time, the
    /// user's setting must not be written over later.
    func testAUsersChangeWhileTheFixStandsIsNotWrittenOverLaterWhileTheTunnelStaysUp() {
        var helper = Helper(services: [wifiService(.automatic)])
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        helper.memory = memory
        XCTAssertEqual(helper.look(now: t0, environment: tunnelPhysicalDNS, globalDNS: ["192.0.2.53"], listeners: [rootResolver],
                                   fakeIP: nil, network: signature), .apply(target: ["127.0.0.1"], source: .clientResolver))
        XCTAssertEqual(helper.look(now: t0 + 5, environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], listeners: [rootResolver],
                                   fakeIP: true, network: signature), .wait(.inEffect))

        // The user's own server, set by hand; the system now asks it (routed into the tunnel). The
        // agent's probe of it says real answers.
        helper.services[0].dns = .manual(["192.0.2.77"])
        var now = t0 + 10
        while now < t0 + 3600 {
            _ = helper.look(now: now, environment: tunnelTunnelDNS, globalDNS: ["192.0.2.77"], listeners: [rootResolver], fakeIP: false,
                            network: signature)
            XCTAssertEqual(helper.wifi, .manual(["192.0.2.77"]), "written over \(Int(now - t0)) s after the user's change")
            if helper.wifi != .manual(["192.0.2.77"]) { break }
            now += 10
        }
    }

    // MARK: - Never pointed at a resolver that is not known to answer, again and again

    /// A root resolver on 127.0.0.1 that never answers (no fake-IP word, no VPN daemon): pointing
    /// the Mac's DNS at it cuts name resolution off until the grace and the restore. That may happen
    /// once at most; it must not come back every hold period for as long as the tunnel is up.
    func testAResolverThatNeverAnswersIsNotPointedAtAgainAndAgain() {
        var helper = Helper(services: [wifiService(.automatic)])
        var now = t0
        var blackHoleSeconds: Timestamp = 0
        while now < t0 + 2400 {
            let pointed = helper.wifi == .manual(["127.0.0.1"])
            _ = helper.look(now: now, environment: pointed ? tunnelLocalDNS : tunnelPhysicalDNS,
                            globalDNS: pointed ? ["127.0.0.1"] : ["192.0.2.53"], listeners: [rootResolver], fakeIP: nil,
                            network: signature)
            if helper.wifi == .manual(["127.0.0.1"]) { blackHoleSeconds += 5 }
            now += 5
        }
        XCTAssertLessThanOrEqual(helper.applies, 1, "applied \(helper.applies) times to a resolver that never answered in 40 minutes")
        XCTAssertLessThanOrEqual(blackHoleSeconds, DNSFollow.verifyGrace + 5, "the DNS pointed at a silent resolver for \(Int(blackHoleSeconds)) s")
    }
    // MARK: - "Restored because the VPN dropped" only when it did

    /// The row says "The VPN stopped carrying all traffic, so the helper put the original DNS
    /// settings back" (`fnDNSFollowRestored`) whenever the fix stops being in effect while wanted.
    /// A restore because the resolver gave a real answer happens with the tunnel carrying all
    /// traffic: the row must not blame the VPN for it.
    func testTheRowSaysTheVPNDroppedOnlyWhenTheTunnelStoppedCarryingTheRoute() {
        var memory = DNSFollowMemory()
        memory.verifyingSince = t0 - 1
        let entry = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 100)
        let inEffect = DNSFollowInput(now: t0, wanted: true, protectionEnabled: true, probation: false, stopping: false,
                                      environment: tunnelLocalDNS, globalDNS: ["127.0.0.1"], listeners: [rootResolver], daemonVPN: nil,
                                      fakeIPWord: true, services: [wifiService(.manual(["127.0.0.1"]))], originals: [wifiName: entry],
                                      network: signature)
        let (first, afterFirst) = DNSFollow.decide(inEffect, memory: memory)
        XCTAssertEqual(first, .wait(.inEffect))
        var row = DNSFollowRowMemory()
        row.observe(DNSFollow.status(first, input: inEffect, memory: afterFirst))
        // The tunnel still carries the default route; the resolver now answers for real.
        var realAnswer = inEffect
        realAnswer.now = t0 + 10
        realAnswer.fakeIPWord = false
        XCTAssertTrue(DaemonVPNPolicy.tunnelCarriesRoute(realAnswer.environment.conditions))
        let (second, afterSecond) = DNSFollow.decide(realAnswer, memory: afterFirst)
        XCTAssertEqual(second, .restore(.notAnswering))
        row.observe(DNSFollow.status(second, input: realAnswer, memory: afterSecond))
        XCTAssertFalse(row.dropped, "the row would say the VPN stopped carrying all traffic while it carries it")
    }
}
