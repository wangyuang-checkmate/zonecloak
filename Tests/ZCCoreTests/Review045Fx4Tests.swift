import Foundation
import XCTest
@testable import ZCCore

/// 0.4.5's second review, fixed: an agent's fix request never takes back a fix its status could
/// not show (WIRE-1), and the router block and the region fix make no change while the helper is
/// on an update's probation (PROBATION-1).
final class Review045Fx4Tests: XCTestCase {
    private typealias S = WindowSamples

    // MARK: WIRE-1

    /// The helper gives an agent the status its last heartbeat's version decodes; before the first
    /// heartbeat after a restart that is the status of 0.4.4, without the router block and the time
    /// server. A 0.4.5 agent that got it (a self-test's answer, the status after an admin request)
    /// builds its next applyFixes from it; the helper keeps the fixes that agent could not see.
    func testAFixRequestBuiltFromAStatusBeforeTheFirstHeartbeatKeepsTheNewFixes() throws {
        let full = S.helper()
        let sent = FixVersions.status(full, routerAnswers: nil, agentVersion: nil, forAgent: true)
        var ui = WindowUIState()
        let effects = WindowModel.reduce(&ui, .applyFix(.systemDNSFollowsVPN), input: S.input(sent))
        guard case .adminRequest(.applyFixes(let asked))? = effects.first else { return XCTFail("a request") }
        // What the window asks for: the fixes it saw, and the one turned on.
        XCTAssertFalse(asked.contains(.routerAddressQueriesBlocked))
        let wanted = FixID.allCases.filter { full.fixes[$0] != nil }
        let kept = FixVersions.keepingUnseen(asked, wanted: wanted, agentVersion: nil)
        XCTAssertTrue(kept.contains(.routerAddressQueriesBlocked), "the router block stays wanted")
        XCTAssertTrue(kept.contains(.neutralTimeServer), "the time server stays wanted")
        XCTAssertTrue(kept.contains(.systemDNSFollowsVPN), "the fix asked for is turned on")
        XCTAssertEqual(Set(kept), Set(wanted).union([.systemDNSFollowsVPN]))
    }

    /// The same for an agent that said 0.4.4 in its heartbeat, and for one whose word is no
    /// version: a fix newer than what it said is kept, whatever it asks.
    func testAnAgentOlderThanAFixKeepsItWanted() {
        let wanted: [FixID] = [.locationServicesOff, .routerAddressQueriesBlocked, .neutralTimeServer, .deviceRegionFollowsExit]
        for version in ["0.4.4", "0.4.4-dev", "garbage"] as [String?] {
            let kept = FixVersions.keepingUnseen([.locationServicesOff], wanted: wanted, agentVersion: version)
            XCTAssertEqual(Set(kept), Set(wanted), "\(version ?? "nil")")
        }
        // A fix of 0.4.4 or before is in every agent's status: asked without, it is taken back.
        XCTAssertEqual(FixVersions.keepingUnseen([.routerAddressQueriesBlocked], wanted: wanted, agentVersion: "0.4.4"),
                       [.routerAddressQueriesBlocked, .neutralTimeServer, .deviceRegionFollowsExit])
    }

    /// An agent that saw a fix (it said 0.4.5 or later) takes it back by leaving it out; and a fix
    /// that is not wanted is never added.
    func testAnAgentThatSawAFixCanTakeItBack() {
        let wanted: [FixID] = [.locationServicesOff, .routerAddressQueriesBlocked, .neutralTimeServer]
        for version in ["0.4.5", "0.4.5-dev", "0.5.0", "1.0.0"] {
            XCTAssertEqual(FixVersions.keepingUnseen([.locationServicesOff], wanted: wanted, agentVersion: version), [.locationServicesOff])
        }
        XCTAssertEqual(FixVersions.keepingUnseen([], wanted: [.locationServicesOff], agentVersion: nil), [])
    }

    /// The request keeps its own form (order, a name twice): what it asks is judged as asked.
    func testTheRequestIsKeptAsAskedAndTheUnseenFixesFollowIt() {
        let kept = FixVersions.keepingUnseen([.genericComputerName, .locationServicesOff, .locationServicesOff],
                                             wanted: [.locationServicesOff, .neutralTimeServer], agentVersion: nil)
        XCTAssertEqual(kept, [.genericComputerName, .locationServicesOff, .locationServicesOff, .neutralTimeServer])
    }

    /// A request that differs from what is wanted only by fixes the agent could not see is the
    /// same choice again: once they are kept, it needs no administrator.
    func testARequestThatOnlyMissesUnseenFixesIsTheSameChoice() {
        let wanted: [FixID] = [.locationServicesOff, .cityKeysRemoved, .routerAddressQueriesBlocked, .neutralTimeServer]
        let asked: [FixID] = [.locationServicesOff, .cityKeysRemoved]
        XCTAssertEqual(HelperPolicy.classify(.applyFixes(asked), record: HelperRecord(), wantedFixes: wanted), .administrator)
        let kept = FixVersions.keepingUnseen(asked, wanted: wanted, agentVersion: nil)
        XCTAssertEqual(HelperPolicy.classify(.applyFixes(kept), record: HelperRecord(), wantedFixes: wanted), .none)
    }

    // MARK: PROBATION-1: the router block

    private let fresh = RouterBlockReading(pfEnabled: false, anchorInterfaces: [], tokens: [], mainReachesAnchor: true)

    /// A helper on an update's probation loads no rules and takes no reference of pf's.
    func testTheRouterBlockWaitsDuringAnUpdatesProbation() {
        let decision = RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: fresh, entry: nil, laterVersion: false, holding: false,
                                          probation: true)
        XCTAssertEqual(decision, .wait(.probation))
        XCTAssertEqual(RouterBlock.status(decision, wanted: true, failures: 0), .pending)
        // Probation over: applied as before.
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: fresh, entry: nil, laterVersion: false, holding: false,
                                          probation: false), .apply(interfaces: ["en0"], enable: true))
        // Rules on record whose reference a restart of the Mac took: not loaded again either.
        let entry = RouterBlockEntry(token: "1234567890", interfaces: ["en0"], at: 1)
        let restarted = RouterBlockReading(pfEnabled: false, anchorInterfaces: [], tokens: [], mainReachesAnchor: true)
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: restarted, entry: entry, laterVersion: false,
                                          holding: false, probation: true), .wait(.probation))
    }

    /// What is in place stays in effect, and taking it back is still allowed.
    func testTheRouterBlockInEffectStaysAndARestoreStillRunsDuringProbation() {
        let entry = RouterBlockEntry(token: "1234567890", interfaces: ["en0"], at: 1)
        let loaded = RouterBlockReading(pfEnabled: true, anchorInterfaces: ["en0"], tokens: ["1234567890"], mainReachesAnchor: true)
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: loaded, entry: entry, laterVersion: false,
                                          holding: false, probation: true), .inEffect)
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: ["en0"], reading: loaded, entry: entry, laterVersion: false,
                                          holding: false, probation: true), .restore)
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: nil, reading: loaded, entry: nil, laterVersion: false,
                                          holding: false, probation: true), .restore)
    }

    // MARK: PROBATION-1: the region fix

    private func region(wanted: Bool = true, protection: Bool = true, installed: Bool = true, loaded: Bool = true,
                        current: String? = "CH/A", entry: DeviceRegionEntry? = nil, probation: Bool) -> DeviceRegionInput {
        DeviceRegionInput(now: 1_000, wanted: wanted, protectionEnabled: protection, bundled: true, installed: installed, loaded: loaded,
                          readable: true, current: current, exitCountry: "JP", entry: entry, probation: probation)
    }

    /// No install, no load, no set, and nothing new recorded while the update is not confirmed.
    func testTheRegionFixChangesNothingDuringAnUpdatesProbation() {
        let memory = DeviceRegionMemory()
        for input in [region(installed: false, loaded: false, probation: true), region(loaded: false, probation: true),
                      region(probation: true)] {
            let plan = DeviceRegion.decide(input, memory: memory)
            XCTAssertEqual(plan.steps, [], "\(input)")
            XCTAssertNil(plan.record, "\(input)")
            XCTAssertEqual(plan.status, .pending, "\(input)")
        }
        // An entry on record: still no set.
        let entry = DeviceRegionEntry(original: "CH/A", kextInstalledBefore: false, at: 1)
        XCTAssertEqual(DeviceRegion.decide(region(entry: entry, probation: true), memory: memory).steps, [])
        // Probation over: the same looks install, load and set as before.
        XCTAssertEqual(DeviceRegion.decide(region(installed: false, loaded: false, probation: false), memory: memory).steps, [.install])
        XCTAssertEqual(DeviceRegion.decide(region(loaded: false, probation: false), memory: memory).steps, [.load])
        XCTAssertEqual(DeviceRegion.decide(region(probation: false), memory: memory).steps.count, 1)
    }

    /// What is set stays applied; putting the values back and taking the kext out still run.
    func testTheRegionFixStillGivesBackDuringProbation() {
        var entry = DeviceRegionEntry(original: "CH/A", kextInstalledBefore: false, at: 1)
        entry.ours = "J/A"
        let memory = DeviceRegionMemory()
        XCTAssertEqual(DeviceRegion.decide(region(current: "J/A", entry: entry, probation: true), memory: memory).status, .applied)
        XCTAssertEqual(DeviceRegion.decide(region(protection: false, current: "J/A", entry: entry, probation: true), memory: memory).steps,
                       [.restoreValues])
        XCTAssertEqual(DeviceRegion.decide(region(wanted: false, current: "J/A", entry: entry, probation: true), memory: memory).steps,
                       [.restoreValues, .remove])
    }
}
