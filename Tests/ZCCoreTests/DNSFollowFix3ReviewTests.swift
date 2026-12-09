import Foundation
import XCTest
@testable import ZCCore

/// Review of the third round of "System DNS follows the VPN" (0.4.4): the network-location rule.
///
/// `Helper.takeBack` (Sources/zonecloakd/Fixes.swift), used by restore-all, uninstall and turning
/// the fix off through `runFixes`, builds its record once, from the first reading
/// (`HelperFixes.fixRecord(originals:current:)`, line 173), so `FixRecord.unreadableHere` is
/// computed for the location of that reading. It then skips a DNS step when the location changed
/// before it (line 188), reads the facts again whenever any other step was made (line 204, in
/// whatever location the Mac is in now), and forgets what `HelperFixes.settled` gives for that
/// first record against the new reading (line 212). The new reading is of another location's
/// services, and the record built for the old one does not know it: a service of the same name
/// there that reads as the original settles the entry, and the service the step was skipped for is
/// left on the client's resolver with nothing on record. `Helper.restoreFixes` then builds the
/// record again and finds nothing to report, so the uninstall succeeds.
final class DNSFollowFix3ReviewTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let home = "6F0A1B2C-0000-4000-8000-000000000001"
    private let work = "6F0A1B2C-0000-4000-8000-000000000002"
    private let ours: DNSSetting = .manual(["127.0.0.1"])

    private func service(_ name: String, _ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: name, physical: true, ipv6: .automatic, dns: setting)
    }

    private func facts(_ services: [FixFacts.NetworkService], in location: String?) -> FixFacts {
        FixFacts(networkServices: services, uplinkHasIPv4: true, networkLocation: location)
    }

    /// Restore-all (or uninstall) at Home, both services on the client's resolver. Ethernet's step is
    /// made; the user switches to Work; Wi-Fi's step is skipped for the change of location, and as a
    /// step was made, the facts are read again, at Work, whose Wi-Fi and Ethernet read automatic.
    /// Home's Wi-Fi still holds 127.0.0.1: its entry must stay on record and be reported as not back.
    func testATakeBackReadAgainInAnotherLocationForgetsNothingOfTheLocationItWasPlannedIn() {
        var originals = HelperOriginals()
        for name in ["Ethernet", "Wi-Fi"] {
            originals.dnsServers[name] = DNSFollowEntry(original: .automatic, ours: ours, at: t0 - 600, location: home)
        }
        let atHome = facts([service("Ethernet", ours), service("Wi-Fi", ours)], in: home)

        // Fixes.swift:173: the record of the first reading, and its plan.
        let record = HelperFixes.fixRecord(originals: originals, current: atHome)
        let plan = FixPlan.restore(record: record, current: atHome, fixes: [dns])
        XCTAssertEqual(plan.steps.map(\.target), [.dnsServers(service: "Ethernet"), .dnsServers(service: "Wi-Fi")])

        // Ethernet written at Home; the switch; Wi-Fi skipped (Fixes.swift:188); read again at Work
        // (Fixes.swift:204), and also the case of a reading during the switch (location not known).
        for location in [work, nil] as [String?] {
            let again = facts([service("Ethernet", .automatic), service("Wi-Fi", .automatic)], in: location)

            // Fixes.swift:212: what takeBack forgets.
            let back = HelperFixes.settled(record: record, current: again, fixes: [dns], locationRestartOwed: false)
            XCTAssertFalse(back.contains(.dnsServers(service: "Wi-Fi")),
                           "Home's Wi-Fi, still on 127.0.0.1, settled on a reading of another location (\(location ?? "unknown"))")
            var after = originals
            HelperFixes.forget(back, remaining: record, in: &after)
            XCTAssertNotNil(after.dnsServers["Wi-Fi"], "Home's Wi-Fi forgotten while it holds the client's resolver")

            // Fixes.swift:137 and 159: what restore-all and the uninstall then report as not back.
            let remaining = HelperFixes.fixRecord(originals: after, current: again)
            let notBack = HelperFixes.notBack(record: remaining, current: again, fixes: [dns], locationRestartOwed: false)
            XCTAssertTrue(notBack.contains(.dnsServers(service: "Wi-Fi")),
                          "the uninstall would succeed and delete the record while Home's Wi-Fi is on the client's resolver")
        }
    }
}
