import Foundation
import XCTest
@testable import ZCCore

/// Review of the second round of fixes to "System DNS follows the VPN" (0.4.4): failing tests for
/// what is still wrong.
final class DNSFollowFix2ReviewTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let wifiName = "Wi-Fi"

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private func facts(_ services: [FixFacts.NetworkService]?) -> FixFacts {
        FixFacts(networkServices: services, uplinkHasIPv4: true)
    }

    /// A service left to the user whose DNS cannot be read now may hold the fix's value again
    /// (something put back what it had found since the last look, while the reading of that one
    /// service fails). Nothing then says it is the user's: forgetting it would leave the Mac on the
    /// client's resolver with nothing on record if it does hold the fix's value. Restore-all and
    /// uninstall (`DNSFollow.usersSettings`) and a restore of the fix's own looks that forgets the
    /// user's settings (`DNSFollow.finishRestore`, turned off or protection off) must keep it, as
    /// they keep an entry of the fix's own whose service cannot be read.
    func testAServiceLeftToTheUserThatCannotBeReadIsNotForgotten() {
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 600, leftAlone: true)

        // Wi-Fi listed, its DNS not read (`FixReading.networkServices`: a tool that timed out or
        // words it does not know read as `nil`).
        let unreadable = facts([wifi(nil)])
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: unreadable), [],
                       "restore-all forgets an entry whose service may hold the fix's value")

        // Every service unreadable (the list itself could not be read).
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts(nil)), [],
                       "restore-all forgets an entry when no service could be read")

        // The fix turned off while Wi-Fi's DNS cannot be read.
        let plan = DNSFollow.restorePlan(originals: originals, current: unreadable)
        for reason in DNSFollowRestoreReason.allCases {
            var after = originals
            DNSFollow.finishRestore(plan, settled: [], originals: &after, reason: reason)
            XCTAssertNotNil(after.dnsServers[wifiName], "forgotten on no reading, \(reason.rawValue)")
        }

        // For comparison: an entry of the fix's own whose service cannot be read stays on record.
        var own = HelperOriginals()
        own.dnsServers[wifiName] = DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0 - 600)
        let ownPlan = DNSFollow.restorePlan(originals: own, current: unreadable)
        XCTAssertEqual(ownPlan.unreadable, [.dnsServers(service: wifiName)])
        var ownAfter = own
        DNSFollow.finishRestore(ownPlan, settled: [], originals: &ownAfter, reason: .notWanted)
        XCTAssertNotNil(ownAfter.dnsServers[wifiName])
    }
}
