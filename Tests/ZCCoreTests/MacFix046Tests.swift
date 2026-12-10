import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, after the review of the macOS layer: the decisions the helper's fixes needed that do not
/// need a Mac. The tunnel guard's confirmation is a measurement made after the apply (the agent
/// measures at once when the helper's status names a new apply, and proposes that exit again; the
/// helper counts only a proposal the agent sent once it had the apply in hand); an apply writes
/// nothing once a pause, "not wanted" or protection off came meanwhile; pf's references the helper
/// holds are released only while pf lists them; a vanished process never counts as Chrome; the stop
/// keeps within launchd's time; `admin` has the two administrative requests of 0.4.6.
final class MacFix046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let tokyo = "Asia/Tokyo"

    // MARK: 1. The helper counts only a proposal sent after the agent had the apply

    func testOnlyASubmissionTheAgentSentWithTheApplyInHandConfirmsIt() {
        var memory = TunnelGuardMemory()
        let unchanged = HelperVerdict.refuse(.unchanged)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged), "no apply waits")
        TunnelGuard.noteApplied(&memory, now: t0)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged), "nobody told the agent yet")
        // A heartbeat the agent sent before it heard of the apply.
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        // Its answer names the apply: a submission now may still have left before that answer came.
        TunnelGuard.noteNamed(&memory, sent: t0)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        // The next heartbeat went out once the agent had that answer: from here on it measured anew.
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: .accept(tokyo)))
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.homeZone)), "an echo got out through the block")
        // An exit that is this network's, or not seen through the tunnel, confirms nothing.
        for reason in [RefusalReason.homeNetwork, .evidenceDirect, .invalidAddress, .disabled] {
            XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: .refuse(reason)), reason.rawValue)
        }
        // Another apply: everything from the start.
        TunnelGuard.noteApplied(&memory, now: t0 + 40)
        XCTAssertFalse(memory.namedToAgent || memory.agentHasIt)
        // A status without the time (an agent that cannot read it) or with another apply's names nothing.
        TunnelGuard.noteNamed(&memory, sent: nil)
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        TunnelGuard.noteNamed(&memory, sent: t0)
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        TunnelGuard.noteNamed(&memory, sent: t0 + 40)
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        // Confirmed: nothing waits any more.
        TunnelGuard.noteConfirmed(&memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        XCTAssertFalse(memory.namedToAgent || memory.agentHasIt)
        // A failed or unwanted guard forgets it too.
        TunnelGuard.noteApplied(&memory, now: t0 + 100)
        TunnelGuard.noteNamed(&memory, sent: t0 + 100)
        TunnelGuard.noteHeartbeat(&memory)
        TunnelGuard.noteFailed(&memory, now: t0 + 190)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: unchanged))
        XCTAssertFalse(memory.namedToAgent || memory.agentHasIt)
    }

    func testTheApplyTimeIsOnTheWireOnlyForAnAgentThatReadsIt() throws {
        var status = WindowSamples.helper()
        status.tunnelGuardApplied = t0 + 0.5
        let data = try JSONEncoder().encode(status)
        XCTAssertEqual(try JSONDecoder().decode(HelperStatus.self, from: data), status)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tunnelGuardApplied"] as? Double, t0 + 0.5)
        XCTAssertFalse(HelperStatus.decodes045(data), "a 0.4.5 agent refuses a field it does not know")
        for version in [nil, "0.4.4", "0.4.5", "0.4.5-dev", "nonsense"] as [String?] {
            let sent = FixVersions.status(status, routerAnswers: nil, agentVersion: version, forAgent: true)
            XCTAssertNil(sent.tunnelGuardApplied, "\(version ?? "none")")
            XCTAssertTrue(HelperStatus.decodes045(try JSONEncoder().encode(sent)), "\(version ?? "none")")
        }
        XCTAssertEqual(FixVersions.status(status, routerAnswers: nil, agentVersion: "0.4.6-dev", forAgent: true).tunnelGuardApplied, t0 + 0.5)
        XCTAssertEqual(FixVersions.status(status, routerAnswers: nil, agentVersion: nil, forAgent: false).tunnelGuardApplied, t0 + 0.5)
        XCTAssertTrue(FixVersions.firstVersion(StatusField.tunnelGuardApplied) == (0, 4, 6))
        // Left out when nothing waits.
        let quiet = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(WindowSamples.helper())) as? [String: Any])
        XCTAssertNil(quiet["tunnelGuardApplied"])
        // Not a time: the status is unreadable, as every malformed field.
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"tunnelGuardApplied\":\(t0 + 0.5)",
                                                                              with: "\"tunnelGuardApplied\":\"soon\"")
        XCTAssertNotEqual(text, String(decoding: data, as: UTF8.self))
        XCTAssertThrowsError(try JSONDecoder().decode(HelperStatus.self, from: Data(text.utf8)))
    }

    // MARK: 1. The agent measures at once and proposes the exit again

    /// A machine that located its first exit (203.0.113.7, Tokyo) and proposed it, forty seconds ago.
    private func runningSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.advance(20)
        sim.clear()
        return sim
    }

    func testAFreshCheckMeasuresAtOnceKeepsTheExitConfirmedAndProposesItAgain() {
        let sim = runningSim()
        let asked = sim.now
        sim.send(.freshCheck)
        XCTAssertTrue(sim.state.freshProposalOwed)
        // Nothing is known to have moved: no freeze while it is measured.
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertEqual(sim.sent.map(\.at), [asked], "no settle delay and no interval: at once")
        sim.advance(5)
        // The same address as before, proposed again: the helper hears of a measurement made now.
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress("203.0.113.7")])
        XCTAssertFalse(sim.state.freshProposalOwed)
        XCTAssertTrue(sim.statuses.isEmpty, "confirmed throughout")
        // The next routine check proposes nothing: the address was proposed.
        sim.runCheck()
        XCTAssertEqual(sim.proposals.count, 1)
    }

    func testAFreshCheckAbandonsTheCheckUnderWay() {
        let sim = runningSim()
        sim.latency["icanhazip-v4"] = 3
        sim.send(.manualCheck)
        XCTAssertTrue(sim.state.isChecking)
        let asked = sim.now
        sim.send(.freshCheck)
        // What was asked before the apply is no measurement through it.
        XCTAssertFalse(sim.state.isChecking)
        sim.advance(20)
        XCTAssertEqual(sim.checkStarts.last, asked + 5, "after the minimum gap")
        XCTAssertEqual(sim.proposals.count, 1)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testAFreshProposalWaitsForRequestsToBeAllowedAgain() {
        let sim = runningSim()
        sim.pathClear = false
        sim.send(.tick)
        sim.send(.freshCheck)
        sim.advance(30)
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertTrue(sim.state.freshProposalOwed)
        sim.pathClear = true
        sim.send(.tick)
        sim.advance(30)
        // The check after the settle proposes the same address once more: the owed proposal.
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress("203.0.113.7")])
        XCTAssertFalse(sim.state.freshProposalOwed)
    }

    func testTheAgentMeasuresWhenTheHelperNamesANewApplyAndProposesTheExitAgain() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        sim.clear()
        let applied = sim.wall
        // The helper's memory of the guard, as it judges what reaches it (after the second review:
        // the agent's half and the helper's half together).
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: applied)
        sim.guardMemory = memory
        sim.status.tunnelGuardApplied = applied
        sim.advance(15)
        // Within a heartbeat and a check, long before the routine check and within the window.
        XCTAssertGreaterThan(sim.exitRequests, 0)
        XCTAssertEqual(sim.submissions.map(\.submission.ip), [IPAddress("203.0.113.7")])
        XCTAssertLessThan(sim.submissions.first.map(\.at) ?? .infinity, sim.mono)
        XCTAssertFalse(sim.heartbeats.contains { $0.report.exit != .confirmed(tokyo) }, "no freeze for it")
        // The order the helper sees: the heartbeat whose answer named the apply, one sent once the
        // agent had that answer, then the submission, which the helper counts.
        let actions = sim.actions
        let heartbeats = actions.indices.filter { if case .send(.heartbeat) = actions[$0] { return true } else { return false } }
        let submission = actions.firstIndex { if case .send(.submitExit) = $0 { return true } else { return false } } ?? -1
        XCTAssertGreaterThanOrEqual(heartbeats.filter { $0 < submission }.count, 2, "\(actions)")
        XCTAssertEqual(sim.guardCounted, [true])
        // The same apply named again and again: measured once.
        sim.clear()
        sim.advance(60)
        XCTAssertTrue(sim.submissions.isEmpty)
        // Another apply: measured again, and counted again.
        var next = TunnelGuardMemory()
        TunnelGuard.noteApplied(&next, now: applied + 100)
        sim.guardMemory = next
        sim.status.tunnelGuardApplied = applied + 100
        sim.advance(15)
        XCTAssertEqual(sim.submissions.count, 1)
        XCTAssertEqual(sim.guardCounted.last, true)
    }

    func testNoOldSubmissionIsSentAgainBeforeTheFreshMeasurement() throws {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(40)
        sim.clear()
        // The helper restarted and says unconfirmed, and it applied the guard: the agent would send
        // the exit it measured before again, which is no measurement through the guard.
        sim.composesExit = false
        sim.status.exit = .unconfirmed
        sim.status.tunnelGuardApplied = sim.wall
        sim.advance(15)
        let actions = sim.actions
        let firstRequest = try XCTUnwrap(actions.firstIndex { if case .exitRequest = $0 { return true } else { return false } })
        let firstSubmission = try XCTUnwrap(actions.firstIndex { if case .send(.submitExit) = $0 { return true } else { return false } })
        XCTAssertLessThan(firstRequest, firstSubmission)
    }

    // MARK: 2. An apply writes nothing once the guard is no longer to stand

    func testAnApplyWritesNothingOnceAPauseNotWantedOrProtectionOffCameMeanwhile() {
        let entry = TunnelGuardEntry(token: nil, interfaces: ["en0"], nodes: [], at: t0)
        XCTAssertTrue(TunnelGuard.mayWriteApply(entry: entry, wanted: true, protectionEnabled: true, laterVersion: false, now: t0))
        XCTAssertTrue(TunnelGuard.mayWriteApply(entry: nil, wanted: true, protectionEnabled: true, laterVersion: false, now: t0))
        var paused = entry
        paused.pausedUntil = t0 + 60
        XCTAssertFalse(TunnelGuard.mayWriteApply(entry: paused, wanted: true, protectionEnabled: true, laterVersion: false, now: t0))
        XCTAssertTrue(TunnelGuard.mayWriteApply(entry: paused, wanted: true, protectionEnabled: true, laterVersion: false, now: t0 + 60),
                      "a pause that ended")
        XCTAssertFalse(TunnelGuard.mayWriteApply(entry: entry, wanted: false, protectionEnabled: true, laterVersion: false, now: t0))
        XCTAssertFalse(TunnelGuard.mayWriteApply(entry: entry, wanted: true, protectionEnabled: false, laterVersion: false, now: t0))
        XCTAssertFalse(TunnelGuard.mayWriteApply(entry: nil, wanted: true, protectionEnabled: true, laterVersion: true, now: t0))
    }

    // MARK: 3. pf's references are given back only while pf lists them

    func testOnlyTheHelpersOwnListedReferencesAreReleased() {
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: nil, listed: ["11", "99"]), ["11"])
        // A reference pf handed out that was not on record yet (the stop came between).
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: nil, pending: "12", listed: ["12"]), ["12"])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: "12", listed: ["12", "11"]), ["11", "12"])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: "11", listed: ["11"]), ["11"], "once")
        // Not listed: given back already (or by a restart); another tool's reference is never ours.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: "12", listed: ["99"]), [])
        // pf's list not read: nothing is released blindly.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: "12", listed: nil), [])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: nil, pending: nil, listed: ["11"]), [])
    }

    // MARK: 4. A vanished process is never Chrome

    func testAProcessThatIsGoneNeverBlocksTheReset() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: nil, gone: true)], owner: 501), false,
                       "a path that could not be read because the process is gone (or a zombie)")
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: nil, gone: false)], owner: 501), true,
                       "a live process whose path cannot be read might be Chrome")
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: chrome, gone: true)], owner: 501), false)
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: chrome, gone: false), (uid: 501, path: nil, gone: true)],
                                                   owner: 501), true)
    }

    // MARK: 5. The stop keeps within launchd's time

    func testTheStopsTakeBackKeepsWithinItsBudget() throws {
        // launchd kills about 20 s after its SIGTERM: everything is over well before.
        XCTAssertLessThan(StopTakeBack.budget, 20)
        XCTAssertEqual(StopTakeBack.budget, 12)
        // An item reads, writes and reads again: each tool gets a third of what is left, five
        // seconds at most, one at least; with less left, the rest is skipped.
        XCTAssertEqual(StopTakeBack.timeout(elapsed: 0), 4)
        XCTAssertEqual(StopTakeBack.timeout(elapsed: -3), 4, "a clock read before the start counts from it")
        XCTAssertEqual(try XCTUnwrap(StopTakeBack.timeout(elapsed: 6)), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(StopTakeBack.timeout(elapsed: 9)), 1, accuracy: 1e-9)
        XCTAssertNil(StopTakeBack.timeout(elapsed: 9.5))
        XCTAssertNil(StopTakeBack.timeout(elapsed: 12))
        XCTAssertNil(StopTakeBack.timeout(elapsed: 100))
        XCTAssertNil(StopTakeBack.timeout(elapsed: .nan))
    }

    // MARK: 6. The undo list without the generic name

    func testWithoutTheGenericNameTheUndoListKeepsEverythingButTheSMBLines() {
        var originals = HelperOriginals()
        originals.smbNetBIOSName = HelperOriginals.Entry(value: "X", at: t0)
        originals.wifiPower["en1"] = HelperOriginals.Entry(value: true, at: t0)
        originals.tunnelGuard = TunnelGuardEntry(token: "7", interfaces: ["en0"], nodes: [], at: t0)
        XCTAssertEqual(UndoList.lines(originals: originals, generic: nil, owner: 501).map(\.kind), ["pf-anchor", "wifi-power"])
        XCTAssertEqual(UndoList.lines(originals: originals, generic: "Mac", owner: 501).map(\.kind), ["pf-anchor", "wifi-power", "smb"])
    }

    // MARK: 7. admin's two requests of 0.4.6

    func testAdminCanPauseTheTunnelGuardAndResetChromesCountry() throws {
        XCTAssertEqual(HelperAdminCommand.parse(["pause-tunnel-guard", "5"]), .pauseTunnelGuard(minutes: 5))
        XCTAssertEqual(HelperAdminCommand.parse(["pause-tunnel-guard", "0"]), .pauseTunnelGuard(minutes: 0))
        XCTAssertEqual(HelperAdminCommand.parse(["pause-tunnel-guard", "15"]), .pauseTunnelGuard(minutes: 15))
        XCTAssertEqual(HelperAdminCommand.parse(["reset-browser-country", "chrome"]), .resetBrowserCountry(.chrome))
        for arguments in [["pause-tunnel-guard"], ["pause-tunnel-guard", "16"], ["pause-tunnel-guard", "-1"], ["pause-tunnel-guard", "+5"],
                          ["pause-tunnel-guard", "five"], ["pause-tunnel-guard", "5", "6"], ["pause-tunnel-guard", "5.0"],
                          ["reset-browser-country"], ["reset-browser-country", "firefox"], ["reset-browser-country", "chrome", "now"]] {
            XCTAssertNil(HelperAdminCommand.parse(arguments), "\(arguments)")
        }
        XCTAssertTrue(HelperAdminCommand.pauseTunnelGuard(minutes: 0).changes)
        XCTAssertTrue(HelperAdminCommand.resetBrowserCountry(.chrome).changes)
        XCTAssertTrue(HelperAdminCommand.usage.contains("dev.lumen.helper admin pause-tunnel-guard <minutes>"))
        XCTAssertTrue(HelperAdminCommand.usage.contains("dev.lumen.helper admin reset-browser-country chrome"))
        XCTAssertEqual(HelperAdminCommand.pauseTunnelGuard(minutes: 5).description, "pause the tunnel guard (5 min)")
        XCTAssertEqual(HelperAdminCommand.pauseTunnelGuard(minutes: 0).description, "end the tunnel guard's pause")
        XCTAssertEqual(HelperAdminCommand.resetBrowserCountry(.chrome).description, "reset Chrome's remembered country")
        for command in [HelperAdminCommand.pauseTunnelGuard(minutes: 15), .pauseTunnelGuard(minutes: 0), .resetBrowserCountry(.chrome)] {
            let message = HelperAdminMessage(id: "4F1A-24", command: command)
            XCTAssertEqual(try JSONDecoder().decode(HelperAdminMessage.self, from: JSONEncoder().encode(message)), message)
        }
        for text in [#"{"command":"pauseTunnelGuard","minutes":16}"#, #"{"command":"pauseTunnelGuard","minutes":-1}"#,
                     #"{"command":"pauseTunnelGuard"}"#, #"{"command":"resetBrowserCountry","browser":"safari"}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(HelperAdminCommand.self, from: Data(text.utf8)), text)
        }
        // The request the agent's own path reaches, the same one.
        XCTAssertEqual(HelperAdminCommand.pauseTunnelGuard(minutes: 5).adminRequest, .pauseTunnelGuard(minutes: 5))
        XCTAssertEqual(HelperAdminCommand.resetBrowserCountry(.chrome).adminRequest, .resetBrowserCountry(.chrome))
        XCTAssertNil(HelperAdminCommand.restoreAll.adminRequest)
    }
}
