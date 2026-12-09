import Foundation
import XCTest
@testable import ZCCore

/// The second round of fixes to "System DNS follows the VPN" (0.4.4), beyond the verifier's own
/// tests (`DNSFollowFixReviewTests`): a value of the fix's on a service is the fix's to put back,
/// whatever was read on that service before, and nothing is written whose original is not on disk.
final class DNSFollowFix2Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let wifiName = "Wi-Fi"

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private let noTunnel = HelperEnvironment(conditions: [.noTunnel], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                             globalIPv6OutsideTunnel: false)

    private func input(wanted: Bool = true, services: [FixFacts.NetworkService], originals: [String: DNSFollowEntry]) -> DNSFollowInput {
        DNSFollowInput(now: t0, wanted: wanted, protectionEnabled: true, probation: false, stopping: false, environment: noTunnel,
                       globalDNS: ["127.0.0.1"], listeners: [], daemonVPN: nil, fakeIPWord: nil, services: services,
                       originals: originals, network: nil)
    }

    private func facts(_ services: [FixFacts.NetworkService]) -> FixFacts {
        FixFacts(networkServices: services, uplinkHasIPv4: true)
    }

    // MARK: - Major: a service left to the user that holds the fix's value again

    /// A reading that shows a value of the fix's on a service left to the user makes it the fix's
    /// again, and the fix may write and record it again from then on.
    func testAReadingOfTheFixsValueMakesAServiceLeftToTheUserTheFixsAgain() {
        let ours: DNSSetting = .manual(["127.0.0.1"])
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = DNSFollowEntry(original: .automatic, ours: ours, at: t0 - 600, leftAlone: true)
        // Still someone else's: left alone, never written.
        let others = DNSFollow.reconcile(originals: originals, services: [wifi(.manual(["192.0.2.77"]))])
        XCTAssertEqual(others.originals, originals)
        XCTAssertEqual(others.leftAlone, 0, "already left alone: not counted again")
        // The original read back on it: still the user's doing, left alone.
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: [wifi(.automatic)]).originals, originals)
        // The fix's own value: the fix's again.
        var back = DNSFollow.reconcile(originals: originals, services: [wifi(.manual(["127.0.0.1"]))]).originals
        XCTAssertEqual(back.dnsServers[wifiName], DNSFollowEntry(original: .automatic, ours: ours, at: t0 - 600))
        XCTAssertEqual(HelperFixes.originalsKept(for: [FixStep(fix: dns, target: .dnsServers(service: wifiName), original: ours.fixValue,
                                                               value: .list(["198.18.0.1"]))], in: back).count, 1)
        XCTAssertTrue(back.keepDNS(service: wifiName, original: ours, ours: .manual(["198.18.0.1"]), at: t0))
        XCTAssertEqual(back.dnsServers[wifiName]?.original, .automatic, "the original is never overwritten")
    }

    /// Where no reading has been taken in yet (restore-all, uninstall, or a caller that did not
    /// reconcile), an entry left to the user whose service holds a value of the fix's is still the
    /// fix's to put back: restore-all puts it back, the restore puts it back, a restore that forgets
    /// the user's settings keeps it, and the drop restores.
    func testAServiceLeftToTheUserThatHoldsTheFixsValueIsNeverForgottenOrLeftOnIt() {
        let ours: DNSSetting = .manual(["127.0.0.1"])
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = DNSFollowEntry(original: .automatic, ours: ours, at: t0 - 600, leftAlone: true)
        let holding = [wifi(ours)]
        let step = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: ours.fixValue, value: .absent)
        // Restore-all and uninstall (`Helper.restoreFixes`, `takeBack`) go by the record.
        let record = HelperFixes.fixRecord(originals: originals, current: facts(holding))
        XCTAssertEqual(FixPlan.restore(record: record, current: facts(holding), fixes: [dns]).steps, [step])
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts(holding)), [],
                       "restore-all forgets the only record of Wi-Fi's original")
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts([wifi(.manual(["192.0.2.77"]))])), [wifiName])
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts([wifi(.automatic)])), [wifiName])
        // The restore of the fix's looks.
        let plan = DNSFollow.restorePlan(originals: originals, current: facts(holding))
        XCTAssertEqual(plan.steps, [step])
        for reason in DNSFollowRestoreReason.allCases {
            var after = originals
            DNSFollow.finishRestore(plan, settled: [], originals: &after, reason: reason)
            XCTAssertEqual(after.dnsServers[wifiName]?.leftAlone, false, "a failed write forgets Wi-Fi's original, \(reason.rawValue)")
        }
        // The drop.
        let services = [wifi(ours)]
        XCTAssertEqual(DNSFollow.decide(input(services: services, originals: originals.dnsServers), memory: DNSFollowMemory()).0,
                       .restore(.tunnelDropped))
        XCTAssertEqual(DNSFollow.decide(input(services: [wifi(.manual(["192.0.2.77"]))], originals: originals.dnsServers),
                                        memory: DNSFollowMemory()).0, .wait(.noTunnel), "the user's own setting: nothing to put back")
    }

    /// The fix pointed Wi-Fi at the client's resolver on this Mac, then at the tunnel's servers,
    /// and that was read back. A client that restores what it found when it started puts the
    /// resolver on this Mac back, and that resolver goes with the client: it stays the fix's own to
    /// put back. An earlier value elsewhere (a server in the tunnel) is no longer the fix's.
    func testAValueOnThisMacTheFixWroteStaysItsOwnAfterALaterOneIsReadBack() {
        var originals = HelperOriginals()
        originals.keepDNS(service: wifiName, original: .automatic, ours: .manual(["127.0.0.1"]), at: t0)
        originals.keepDNS(service: wifiName, original: .manual(["127.0.0.1"]), ours: .manual(["198.18.0.2"]), at: t0 + 10)
        originals.keepDNS(service: wifiName, original: .manual(["198.18.0.2"]), ours: .manual(["::1"]), at: t0 + 20)
        originals.keepDNS(service: wifiName, original: .manual(["::1"]), ours: .manual(["198.18.0.3"]), at: t0 + 30)
        let taken = DNSFollow.reconcile(originals: originals, services: [wifi(.manual(["198.18.0.3"]))]).originals
        XCTAssertEqual(taken.dnsServers[wifiName]?.earlierOurs, [.manual(["127.0.0.1"]), .manual(["::1"])])
        for local in ["127.0.0.1", "::1"] {
            let services = [wifi(.manual([local]))]
            XCTAssertEqual(DNSFollow.reconcile(originals: taken, services: services).leftAlone, 0, local)
            XCTAssertEqual(DNSFollow.restorePlan(originals: taken, current: facts(services)).steps.map(\.value), [.absent], local)
        }
        XCTAssertEqual(DNSFollow.reconcile(originals: taken, services: [wifi(.manual(["198.18.0.2"]))]).leftAlone, 1)
    }

    // MARK: - Minor: earlier values are never dropped

    func testNoEarlierValueIsDroppedHoweverOftenTheTargetChangesAndEachIsKeptOnce() {
        var originals = HelperOriginals()
        originals.keepDNS(service: wifiName, original: .automatic, ours: .manual(["127.0.0.1"]), at: t0)
        for change in 1...40 {
            originals.keepDNS(service: wifiName, original: .manual(["127.0.0.1"]), ours: .manual(["198.18.0.\(change)"]),
                              at: t0 + Timestamp(change))
        }
        XCTAssertEqual(originals.dnsServers[wifiName]?.earlierOurs.first, .manual(["127.0.0.1"]))
        XCTAssertEqual(originals.dnsServers[wifiName]?.earlierOurs.count, 40)
        // Back and forth between two targets: each value once.
        for change in 1...6 {
            originals.keepDNS(service: wifiName, original: .automatic, ours: .manual([change % 2 == 0 ? "198.18.0.1" : "198.18.0.2"]),
                              at: t0 + 100 + Timestamp(change))
        }
        let earlier = originals.dnsServers[wifiName]?.earlierOurs ?? []
        XCTAssertEqual(earlier.indices.filter { earlier[..<$0].contains(earlier[$0]) }, [], "a value kept twice")
        XCTAssertEqual(earlier.count, 40)
        XCTAssertEqual(earlier.first, .manual(["127.0.0.1"]))
    }

    // MARK: - Minor: nothing is written whose original is not on disk

    func testNoStepIsWrittenWhenTheRecordCouldNotBeSaved() {
        var originals = HelperOriginals()
        let step = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .absent, value: .list(["127.0.0.1"]))
        XCTAssertTrue(HelperFixes.keepOriginals(of: [step], facts: facts([wifi(.automatic)]), in: &originals, at: t0))
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: originals, recordSaved: true), [step])
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: originals, recordSaved: false), [], "written with nothing on disk")
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: HelperOriginals(), recordSaved: true), [], "written with no original")
    }
}
