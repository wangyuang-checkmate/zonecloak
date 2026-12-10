import XCTest
@testable import ZCCore

/// What spec v2 §1 changed in the fixes: the automatic time zone is no longer written, and IPv6
/// is turned off only while it can give something away and the network does not depend on it.
final class FixPlanV2Tests: XCTestCase {

    private func facts(automaticZone: Bool? = true) -> FixFacts {
        FixFacts(locationServices: true, automaticZone: automaticZone, cityKeys: [:],
                 networkServices: [.init(name: "Wi-Fi", physical: true, ipv6: .automatic)], uplinkHasIPv4: true,
                 names: .init(computerName: "MacBook Pro", localHostName: "MacBook-Pro", hostName: nil), modelFamily: "MacBook Pro",
                 regionFormat: "zh_CN", ipconfigVerbose: false)
    }

    // MARK: - The automatic time zone

    /// Its store (timed's) is the write whose effect with SIP on is least known, and the switch
    /// is moot once Location Services are off. The case stays, so that records written by an
    /// earlier build still read and can still be taken back.
    func testTheAutomaticZoneIsNeverPlannedAndAWishForItIsAnsweredWithANote() {
        for automaticZone in [true, false, nil] as [Bool?] {
            let current = facts(automaticZone: automaticZone)
            XCTAssertEqual(FixPlan.plan(current: current, wanted: [.automaticZoneOff], exitCountry: "JP"), [], "\(String(describing: automaticZone))")
            XCTAssertEqual(FixPlan.blockers(current: current, wanted: [.automaticZoneOff], exitCountry: "JP"),
                           [FixBlocker(fix: .automaticZoneOff, reason: .retired)])
        }
        // Wanted with others: the others are planned as before, the automatic zone is not.
        let steps = FixPlan.plan(current: facts(), wanted: Set(FixID.allCases), exitCountry: "JP")
        XCTAssertFalse(steps.contains { $0.fix == .automaticZoneOff || $0.target == .automaticZone })
        XCTAssertTrue(steps.contains { $0.fix == .locationServicesOff })
        XCTAssertTrue(FixPlan.blockers(current: facts(), wanted: Set(FixID.allCases), exitCountry: "JP")
                        .contains(FixBlocker(fix: .automaticZoneOff, reason: .retired)))
        // Not wanted: no note.
        XCTAssertFalse(FixPlan.blockers(current: facts(), wanted: [.locationServicesOff], exitCountry: "JP")
                        .contains { $0.reason == .retired })
    }

    func testTheFixStaysInTheListSoThatOldRecordsStillReadAndAreTakenBack() throws {
        XCTAssertTrue(FixID.allCases.contains(.automaticZoneOff))
        XCTAssertEqual(FixID(rawValue: "automaticZoneOff"), .automaticZoneOff)
        // A record an earlier build wrote when it turned the switch off.
        var record = FixRecord()
        record.record([FixStep(fix: .automaticZoneOff, target: .automaticZone, original: .flag(true), value: .flag(false))], at: 100)
        let read = try JSONDecoder().decode(FixRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(read, record)
        let restore = FixPlan.restore(record: read, current: facts(automaticZone: false))
        XCTAssertEqual(restore.steps, [FixStep(fix: .automaticZoneOff, target: .automaticZone, original: .flag(false), value: .flag(true))])
        XCTAssertEqual(restore.forget, [.automaticZone])
        // An administrator may still name it in a request: it is a known fix, only never planned.
        XCTAssertNoThrow(try HelperRequest.admin(.applyFixes([.automaticZoneOff]), authorization: AdminAuthorization(externalForm: Data(count: 32)))
                            .validate(catalog: ZoneCatalog(names: ["Asia/Tokyo"]), userHome: "/Users/alice"))
    }

    // MARK: - IPv6

    func testIPv6IsTurnedOffOnlyWhileAGlobalAddressCouldLeakAndTheNetworkHasIPv4() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: true, raPresent: false, uplinkHasIPv4: true, applied: false), .apply)
        // Today's user network has no IPv6 at all: the fix is dormant there.
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: false, uplinkHasIPv4: true, applied: false), .leave)
        // A network without IPv4: turning IPv6 off would cut the Mac, and the VPN client's own
        // way to its server, off.
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: true, raPresent: false, uplinkHasIPv4: false, applied: false), .leave)
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: false, uplinkHasIPv4: false, applied: false), .leave)
    }

    func testIPv6IsPutBackAtOnceOnANetworkWithoutIPv4() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: true, raPresent: false, uplinkHasIPv4: false, applied: true), .restore)
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: false, uplinkHasIPv4: false, applied: true), .restore)
    }

    /// With the fix applied no physical interface can hold a global IPv6 address: putting IPv6
    /// back because none is seen would only turn it off again when one appears, each time a change
    /// the network and the VPN client see.
    func testIPv6StaysOffWhileTheNetworkHasIPv4() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: false, raPresent: false, uplinkHasIPv4: true, applied: true), .leave)
    }

    /// A global address seen while the fix is applied is on a service that came since (a dock's
    /// Ethernet, a phone's tethering): left alone, it carries traffic around the tunnel and the
    /// protected apps stay frozen while the fix says "applied" (review HR-3).
    func testAServiceThatCameSinceGetsTheFixToo() {
        XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: true, raPresent: false, uplinkHasIPv4: true, applied: true), .apply)
    }

    /// A day of networks: whatever comes, the fix is applied only on networks that have IPv4 and
    /// give a global IPv6 address, put back on the first network without IPv4, and never flips
    /// on a network that does not change.
    func testOverAnyRunOfNetworksTheDecisionNeverFlipsOnTheSameNetwork() {
        var random = ChaosRandom(seed: 61_001)
        var applied = false
        var changes = 0
        for _ in 0..<5_000 {
            let hasIPv4 = random.chance(0.8)
            // While applied, no global IPv6 address can be seen on a physical interface.
            let globalIPv6 = applied ? false : random.chance(0.4)
            let decision = FixPlan.ipv6Decision(hasGlobalIPv6: globalIPv6, raPresent: false, uplinkHasIPv4: hasIPv4, applied: applied)
            switch decision {
            case .apply:
                XCTAssertTrue(hasIPv4 && globalIPv6 && !applied)
                applied = true
                changes += 1
            case .restore:
                XCTAssertTrue(!hasIPv4 && applied)
                applied = false
                changes += 1
            case .leave:
                XCTAssertFalse(applied && !hasIPv4)
                XCTAssertFalse(!applied && hasIPv4 && globalIPv6)
            }
            // The same network a moment later: nothing to do.
            let again = FixPlan.ipv6Decision(hasGlobalIPv6: applied ? false : globalIPv6, raPresent: false, uplinkHasIPv4: hasIPv4, applied: applied)
            XCTAssertEqual(again, .leave)
        }
        XCTAssertGreaterThan(changes, 500)
    }
}
