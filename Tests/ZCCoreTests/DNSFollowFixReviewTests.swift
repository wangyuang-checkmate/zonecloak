import Foundation
import XCTest
@testable import ZCCore

/// The verifier's review of the fixes to "System DNS follows the VPN" (0.4.4). Each test is a
/// concrete run in which the Mac's DNS is left on the fix's own resolver after that resolver went,
/// with nothing on record that puts it back. They fail on the branch as reviewed.
final class DNSFollowFixReviewTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let wifiName = "Wi-Fi"

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private let noTunnel = HelperEnvironment(conditions: [.noTunnel], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                             globalIPv6OutsideTunnel: false)
    private let rootClient = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false)

    private func dropped(_ services: [FixFacts.NetworkService], _ originals: HelperOriginals) -> DNSFollowInput {
        DNSFollowInput(now: t0, wanted: true, protectionEnabled: true, probation: false, stopping: false, environment: noTunnel,
                       globalDNS: ["127.0.0.1"], listeners: [], daemonVPN: nil, fakeIPWord: nil, services: services,
                       originals: originals.dnsServers, network: nil)
    }

    /// The fix pointed Wi-Fi (none set by hand) at the client's resolver. Something else then
    /// changed Wi-Fi's DNS and later put back what it had found, the fix's 127.0.0.1: a VPN client
    /// that sets the system DNS around its own TUN session and restores it on exit does exactly
    /// that, and so does a user who tries a server and undoes it. The reading in between marked the
    /// entry `leftAlone`, and `reconcile` never looks at such an entry again. When the tunnel drops
    /// and the client's resolver goes, `decide` sees nothing of the fix's to put back (only a
    /// `leftAlone` entry) and waits; `restorePlan` leaves the entry out. Wi-Fi keeps 127.0.0.1, a
    /// resolver that is gone: no DNS at all. Turning the fix off then forgets the entry
    /// (`forgetsUsersSettings`), and uninstalling does too (`Helper.restoreFixes`): nothing on
    /// record any more.
    func testAServiceLeftToTheUserThatHoldsTheFixsValueAgainIsPutBackWhenTheTunnelDrops() {
        let ours: DNSSetting = .manual(["127.0.0.1"])
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keepDNS(service: wifiName, original: .automatic, ours: ours, at: t0 - 600))
        // Someone else's value for a while: the user's, left alone.
        let other = DNSFollow.reconcile(originals: originals, services: [wifi(.manual(["198.18.0.2"]))])
        XCTAssertEqual(other.leftAlone, 1)
        // Then the fix's own value is back on the service.
        let back = DNSFollow.reconcile(originals: other.originals, services: [wifi(ours)]).originals
        // The tunnel drops: the client's resolver goes with it, and Wi-Fi must not stay on it.
        let services = [wifi(ours)]
        let (decision, _) = DNSFollow.decide(dropped(services, back), memory: DNSFollowMemory())
        XCTAssertEqual(decision, .restore(.tunnelDropped), "Wi-Fi holds the fix's resolver and nothing puts it back")
        let plan = DNSFollow.restorePlan(originals: back, current: FixFacts(networkServices: services, uplinkHasIPv4: true))
        XCTAssertEqual(plan.steps, [FixStep(fix: dns, target: .dnsServers(service: wifiName), original: ours.fixValue, value: .absent)],
                       "the restore leaves Wi-Fi on 127.0.0.1")
        // Turned off: whatever happens, the entry is not forgotten while Wi-Fi holds the fix's value.
        var off = back
        let offPlan = DNSFollow.restorePlan(originals: off, current: FixFacts(networkServices: services, uplinkHasIPv4: true))
        DNSFollow.finishRestore(offPlan, settled: [], originals: &off, reason: .notWanted)
        XCTAssertNotNil(off.dnsServers[wifiName], "turning the fix off forgets the only record of Wi-Fi's original")
    }

    /// `keepDNS` keeps the fix's earlier values only up to `maxEarlierDNS` (8), dropping the oldest,
    /// on the ground that the latest are the ones a failed write leaves in place. The reverse is
    /// true: when writes fail, the value in place is the last one that took, which is the oldest.
    /// Wi-Fi holds the fix's 127.0.0.1 (read back, so no earlier values). Then the target changes
    /// nine times (servers of the tunnel that change with each reconnect of the client) and every
    /// write fails (`noteWrites` only holds off for `hold` seconds, then the fix tries again).
    /// After the ninth, 127.0.0.1 is no longer among the fix's values: the reading is taken for the
    /// user's own change, marked `leftAlone`, never put back at the drop, and forgotten when the fix
    /// is turned off.
    func testTheValueInPlaceStaysTheFixsOwnHoweverOftenTheTargetChangesWhileWritesFail() {
        let inPlace: DNSSetting = .manual(["127.0.0.1"])
        var originals = HelperOriginals()
        originals.keepDNS(service: wifiName, original: .automatic, ours: inPlace, at: t0)
        originals = DNSFollow.reconcile(originals: originals, services: [wifi(inPlace)]).originals
        for change in 1...9 {
            XCTAssertTrue(originals.keepDNS(service: wifiName, original: inPlace, ours: .manual(["198.18.0.\(change)"]),
                                            at: t0 + Timestamp(change) * 700))
            // The write failed: Wi-Fi still reads the fix's 127.0.0.1.
            let reconciled = DNSFollow.reconcile(originals: originals, services: [wifi(inPlace)])
            XCTAssertEqual(reconciled.leftAlone, 0, "after target change \(change), the fix's own value is taken for the user's")
            originals = reconciled.originals
        }
        let current = FixFacts(networkServices: [wifi(inPlace)], uplinkHasIPv4: true)
        XCTAssertEqual(DNSFollow.restorePlan(originals: originals, current: current).steps.map(\.value), [.absent],
                       "at the drop Wi-Fi stays on 127.0.0.1")
    }
}
