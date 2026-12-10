import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, workstream A (helper-side safety): the three new opt-in fixes and the gates that keep
/// 0.4.5 agents and helpers reading what they are sent.
final class Guard046Tests: XCTestCase {
    private typealias S = WindowSamples
    private let t0: Timestamp = 1_800_000_000
    private let newFixes: [FixID] = [.tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy]

    // MARK: Version gates

    func testTheNewFixesGoOnlyToHelpersAndAgentsThatKnowThem() {
        for fix in newFixes {
            XCTAssertTrue(FixVersions.firstVersion(fix) == (0, 4, 6), fix.rawValue)
            XCTAssertFalse(FixVersions.helperKnows(fix, version: "0.4.5"))
            XCTAssertTrue(FixVersions.helperKnows(fix, version: "0.4.6-dev"))
            XCTAssertTrue(FixVersions.helperKnows(fix, version: nil), "not known: a build of one's own")
            XCTAssertFalse(FixVersions.agentKnows(fix, agentVersion: "0.4.5"))
            XCTAssertFalse(FixVersions.agentKnows(fix, agentVersion: nil))
            XCTAssertTrue(FixVersions.agentKnows(fix, agentVersion: "0.4.6"))
        }
    }

    func testTheNewFixesAreOptInAndNeverTurnedOnForAnyone() throws {
        for fix in newFixes {
            XCTAssertTrue(HelperFixes.helperFixes.contains(fix), fix.rawValue)
            XCTAssertTrue(HelperFixes.optInFixes.contains(fix), fix.rawValue)
            XCTAssertFalse(HelperFixes.defaultFixes.contains(fix), fix.rawValue)
            XCTAssertFalse(HelperFixState.initial.isWanted(fix), fix.rawValue)
            XCTAssertTrue(HelperFixes.onWireOnlyWhenWanted.contains(fix), fix.rawValue)
            XCTAssertTrue(HelperFixes.turnOffable.contains(fix), fix.rawValue)
        }
        // The to-do of an updated Mac stays 0.4.5's: nothing of 0.4.6 is recommended.
        XCTAssertEqual(HelperFixes.recommendedNew, [.routerAddressQueriesBlocked, .neutralTimeServer, .localNetworkDetailsHidden])
        // The tunnel guard and Wi‑Fi off decide for themselves; the browsers' WebRTC policies are
        // planned and recorded by `FixPlan` (workstream B), like the other preference fixes.
        XCTAssertTrue(HelperFixes.liveFixes.isSuperset(of: [.tunnelOutsideBlocked, .wifiOffWhileProtected]),
                      "their status is their own decisions', never a plan's")
        XCTAssertFalse(HelperFixes.liveFixes.contains(.browserWebRTCPolicy))
        // A 0.4.5 fix state (no new fix in it) wants none of them and reports none of them.
        let updated = try JSONDecoder().decode(HelperFixState.self, from: Data("""
            {"wanted": ["locationServicesOff", "routerAddressQueriesBlocked"], "status": {}}
            """.utf8))
        XCTAssertTrue(Set(updated.report.keys).isDisjoint(with: newFixes))
        // Wanted: on the wire, pending until its own looks say otherwise.
        var state = HelperFixState.initial
        state.setWanted(HelperFixes.defaultFixes + [.tunnelOutsideBlocked])
        XCTAssertEqual(state.report[.tunnelOutsideBlocked], .pending)
    }

    func testA045AgentNeverGetsTheNewFixesAndKeepsThemWanted() throws {
        var fixes = S.usualFixes
        fixes[.tunnelOutsideBlocked] = .applied
        fixes[.wifiOffWhileProtected] = .pending
        let full = S.helper(fixes: fixes)
        for version in [nil, "0.4.5", "0.4.4", "nonsense"] as [String?] {
            let sent = FixVersions.status(full, routerAnswers: true, agentVersion: version, forAgent: true)
            XCTAssertTrue(Set(sent.fixes.keys).isDisjoint(with: newFixes), version ?? "none")
            XCTAssertTrue(HelperStatus.decodes045(try JSONEncoder().encode(sent)), version ?? "none")
        }
        // What 0.4.6 sends a 0.4.6 agent, a 0.4.5 decoder refuses: so it never gets it.
        let new = FixVersions.status(full, routerAnswers: true, agentVersion: "0.4.6", forAgent: true)
        XCTAssertEqual(new.fixes[.tunnelOutsideBlocked], .applied)
        XCTAssertFalse(HelperStatus.decodes045(try JSONEncoder().encode(new)))
        // A 0.4.5 agent's request for the fixes it saw keeps the 0.4.6 ones it could not see.
        let kept = FixVersions.keepingUnseen([.locationServicesOff], wanted: [.locationServicesOff, .tunnelOutsideBlocked],
                                             agentVersion: "0.4.5")
        XCTAssertEqual(kept, [.locationServicesOff, .tunnelOutsideBlocked])
    }

    func testA045StatusStillDecodes() throws {
        // What a 0.4.5 helper sends: 0.4.5's fields and fixes, nothing of 0.4.6's.
        var status = S.helper()
        status.regionKext = .loaded
        status.routerAnswers = false
        let data = try JSONEncoder().encode(status)
        XCTAssertTrue(HelperStatus.decodes045(data))
        let read = try JSONDecoder().decode(HelperStatus.self, from: data)
        XCTAssertEqual(read, status)
    }
}
