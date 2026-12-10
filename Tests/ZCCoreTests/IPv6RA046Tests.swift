import XCTest
@testable import ZCCore

/// 0.4.6 (spec §2.3): IPv6 is turned off on the physical services also when the network only
/// advertises a router or DNS by router advertisement, with no global address yet. The spike
/// (Q4) found that an advertisement with a router lifetime above 0 puts its DNS server and search
/// domain where any app reads them (`scutil --dns`, `ipconfig getra`), and that with IPv6 off
/// nothing is read, a resent advertisement included.
final class IPv6RA046Tests: XCTestCase {

    // MARK: - The decision

    func testAnAdvertisedRouterOrDNSAloneAppliesTheFixWhereTheNetworkHasIPv4() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: true, uplinkHasIPv4: true, applied: false), .apply)
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: true, raPresent: true, uplinkHasIPv4: true, applied: false), .apply)
    }

    func testWithoutIPv4AnAdvertisementChangesNothing() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: true, uplinkHasIPv4: false, applied: false), .leave)
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: true, uplinkHasIPv4: false, applied: true), .restore)
    }

    /// Once applied, IPv6 off means nothing advertised is read any more: that must not turn it on.
    func testOnceAppliedNoAdvertisementSeenLeavesItOff() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: false, uplinkHasIPv4: true, applied: true), .leave)
        // An advertisement seen while applied is on a service that came since: applied there too.
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: true, uplinkHasIPv4: true, applied: true), .apply)
    }

    func testTheWholeTable() {
        for global in [false, true] {
            for ra in [false, true] {
                for ipv4 in [false, true] {
                    for applied in [false, true] {
                        let decision = FixPlan.ipv6Decision(hasGlobalIPv6: global, raPresent: ra, uplinkHasIPv4: ipv4, applied: applied)
                        let expected: FixPlan.IPv6Decision = !ipv4 ? (applied ? .restore : .leave) : ((global || ra) ? .apply : .leave)
                        XCTAssertEqual(decision, expected, "global \(global) ra \(ra) ipv4 \(ipv4) applied \(applied)")
                    }
                }
            }
        }
    }

    // MARK: - The facts

    /// Per service: `nil` is unreadable, never "something advertised".
    func testFixFactsSayWhetherAPhysicalServiceWithIPv6OnHasAnAdvertisement() {
        var facts = FixFacts(networkServices: [
            .init(name: "Wi-Fi", physical: true, ipv6: .automatic, ipv6RouterAdvertised: false),
            .init(name: "Thunderbolt Bridge", physical: false, ipv6: .automatic, ipv6RouterAdvertised: true),
        ], uplinkHasIPv4: true)
        XCTAssertFalse(facts.ipv6RouterAdvertisedOnPhysical, "a service that is not physical does not count")
        facts.networkServices?[0].ipv6RouterAdvertised = true
        XCTAssertTrue(facts.ipv6RouterAdvertisedOnPhysical)
        facts.networkServices?[0].ipv6 = .off
        XCTAssertFalse(facts.ipv6RouterAdvertisedOnPhysical, "with IPv6 off there nothing is read")
        facts.networkServices?[0].ipv6 = .automatic
        facts.networkServices?[0].ipv6RouterAdvertised = nil
        XCTAssertFalse(facts.ipv6RouterAdvertisedOnPhysical)
    }

    /// The helper decides from its reading of the environment, as for the global address.
    func testTheHelpersEnvironmentCarriesTheAdvertisement() {
        var facts = EnvironmentFacts(uplinkHasIPv4: true)
        XCTAssertFalse(HelperEnvironment(facts: facts).ipv6RouterAdvertisedOutsideTunnel)
        facts.ipv6RouterAdvertised = true
        XCTAssertTrue(HelperEnvironment(facts: facts).ipv6RouterAdvertisedOutsideTunnel)
        XCTAssertFalse(HelperEnvironment.unknown.ipv6RouterAdvertisedOutsideTunnel)
    }

    /// The window's "nothing to wait for" for IPv6 needs no advertisement either.
    func testTheWindowDoesNotCallIPv6NotNeededWhileARouterAdvertises() {
        var facts = EnvironmentFacts(uplinkHasIPv4: true)
        XCTAssertTrue(Page.ipv6NotNeeded(facts))
        facts.ipv6RouterAdvertised = true
        XCTAssertFalse(Page.ipv6NotNeeded(facts))
        facts.ipv6RouterAdvertised = nil
        facts.globalIPv6OutsideTunnel = true
        XCTAssertFalse(Page.ipv6NotNeeded(facts))
    }

    /// Nothing about a service's advertisement gets into a description.
    func testNoValueInDescriptions() {
        let service = FixFacts.NetworkService(name: "Anna's iPhone", physical: true, ipv6: .automatic, ipv6RouterAdvertised: true)
        XCTAssertFalse(service.description.contains("Anna"))
        XCTAssertTrue(Mirror(reflecting: service).children.isEmpty)
    }
}
