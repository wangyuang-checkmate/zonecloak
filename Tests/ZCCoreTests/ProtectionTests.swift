import XCTest
@testable import ZCCore

/// What the window shows about the protection (spec v2 §4): built from the helper's status (or its
/// silence) and the agent's own view; facts and advice as enums, no words.
final class ProtectionTests: XCTestCase {

    private func helper(frozen: Bool = false, reasons: [LockReason] = [], enabled: Bool = true,
                        following: HelperRecord.Following = .following, exit: ExitState = .confirmed("Asia/Tokyo"),
                        fixes: [FixID: FixStatus] = [:], cannotHide: [CannotHide] = []) -> HelperStatus {
        var record = HelperRecord()
        record.acceptedZone = "Asia/Tokyo"
        record.enabled = enabled
        record.following = following
        return HelperStatus(record: record, lock: LockState(frozen: frozen, reasons: reasons, since: 100), exit: exit, fixes: fixes,
                            cannotHide: cannotHide)
    }

    private func read(_ mode: ClientMode = .global, tun: Bool? = true, endsDirect: Bool = false) -> ClientObservation {
        ClientObservation(running: ["clash-verge-rev"],
                          status: .read(ClientState(mode: mode, tunEnabled: tun, globalNode: "Tokyo 01", globalEndsDirect: endsDirect),
                                        core: .mihomo, clientID: "clash-verge-rev", source: .socket))
    }

    private func snapshot(_ status: HelperStatus?, client: ClientObservation? = nil, exit: ExitFollowStatus = .confirmed("Asia/Tokyo"),
                          dnsFakeIP: Bool? = true, silent: Double? = nil, job: LaunchPolicy.JobStanding? = .isTheJob,
                          restart: [BundleID] = []) -> ProtectionSnapshot {
        ProtectionSnapshot(helper: status, client: client ?? read(), exit: exit, dnsFakeIP: dnsFakeIP, helperSilentFor: silent,
                           agentJob: job, appsToRestart: restart)
    }

    // MARK: - Protected, frozen, off

    func testEverythingClearIsProtected() {
        let view = snapshot(helper())
        XCTAssertTrue(view.helperReachable)
        XCTAssertTrue(view.isProtected)
        XCTAssertFalse(view.frozen)
        XCTAssertFalse(view.agentFreezes)
        XCTAssertEqual(view.reasons, [])
        XCTAssertEqual(view.whatToDo, [])
        XCTAssertEqual(view.helperExit, .confirmed("Asia/Tokyo"))
        // The unified log keeps the offsets of earlier entries on every Mac: the window says so always.
        XCTAssertEqual(view.cannotHide, [.unifiedLogOffsets])
    }

    func testAFrozenLockListsItsReasonsKindByKind() {
        let view = snapshot(helper(frozen: true, reasons: [.wakeUnverified, .dnsUnknown, .noTunnel, .exitUnconfirmed, .locationServicesOn]))
        XCTAssertTrue(view.frozen)
        XCTAssertFalse(view.isProtected)
        XCTAssertEqual(view.reasons, [
            .init(kind: .network, reasons: [.noTunnel, .dnsUnknown]),
            .init(kind: .exit, reasons: [.exitUnconfirmed]),
            .init(kind: .systemSetting, reasons: [.locationServicesOn]),
            .init(kind: .power, reasons: [.wakeUnverified]),
        ])
        // Frozen with nothing holding: the thaw delay runs.
        let thawing = snapshot(helper(frozen: true))
        XCTAssertTrue(thawing.frozen)
        XCTAssertEqual(thawing.reasons, [])
        XCTAssertFalse(thawing.isProtected)
    }

    func testProtectionSwitchedOffFreezesNothingAndAdvisesNothingAboutTheLock() {
        let view = snapshot(helper(enabled: false), client: read(.rule, tun: false), exit: .unstable)
        XCTAssertFalse(view.enabled)
        XCTAssertFalse(view.frozen)
        XCTAssertFalse(view.isProtected)
        XCTAssertEqual(view.whatToDo, [])
    }

    // MARK: - The helper's silence

    func testAHelperSilentForFifteenSecondsIsTakenForGoneAndTheAgentFreezes() {
        for silence in [15, 60, .infinity, .nan] as [Double] {
            let view = snapshot(helper(), silent: silence)
            XCTAssertFalse(view.helperReachable, "\(silence)")
            XCTAssertTrue(view.agentFreezes)
            XCTAssertTrue(view.frozen)
            XCTAssertFalse(view.isProtected)
            XCTAssertEqual(view.whatToDo, [.enableHelperInLoginItems])
            XCTAssertNil(view.helperExit)
            XCTAssertEqual(view.reasons, [], "the helper's reasons are not known any more")
        }
        // Never heard at all.
        XCTAssertTrue(snapshot(nil, silent: 20).agentFreezes)
        XCTAssertTrue(snapshot(nil, silent: nil).agentFreezes)
        // A few seconds late: still the helper's word.
        let late = snapshot(helper(frozen: true, reasons: [.noTunnel]), silent: 14.9)
        XCTAssertTrue(late.helperReachable)
        XCTAssertFalse(late.agentFreezes)
        XCTAssertEqual(late.reasons, [.init(kind: .network, reasons: [.noTunnel])])
        // Not heard yet, and not for long (the agent just started): nothing frozen by the agent yet.
        let starting = snapshot(nil, silent: 3)
        XCTAssertFalse(starting.helperReachable)
        XCTAssertFalse(starting.agentFreezes)
        XCTAssertFalse(starting.frozen)
        XCTAssertFalse(starting.isProtected)
        XCTAssertEqual(starting.whatToDo, [])
    }

    /// A copy opened from the download was never installed: no helper, no agent login item. It
    /// says so and freezes nothing; installing is the one thing to do (field review INST-1).
    func testACopyThatWasNeverInstalledSaysSoAndFreezesNothing() {
        let view = ProtectionSnapshot(helper: nil, client: read(), exit: .unconfirmed, dnsFakeIP: nil, helperSilentFor: 60,
                                      agentJob: .switchedOff, helperInstalled: false)
        XCTAssertEqual(view.helperInstalled, false)
        XCTAssertFalse(view.agentFreezes)
        XCTAssertFalse(view.frozen)
        XCTAssertFalse(view.isProtected)
        XCTAssertFalse(view.pathClear)
        XCTAssertEqual(view.whatToDo, [.install], "no Login Items to point to: they do not exist")
        // Even with a list the agent kept from before.
        XCTAssertFalse(ProtectionSnapshot(helper: helper(), client: read(), exit: .unconfirmed, dnsFakeIP: true, helperSilentFor: 60,
                                          agentHoldsApps: true, helperInstalled: false).agentFreezes)
        // Not known (an agent that cannot tell): as before.
        XCTAssertEqual(ProtectionSnapshot(helper: nil, client: read(), exit: .unconfirmed, dnsFakeIP: nil, helperSilentFor: 60).whatToDo,
                       [.enableHelperInLoginItems])
    }

    /// The agent stands in for a silent helper only with apps to freeze: with none, the window does
    /// not say that apps are frozen (field review W5).
    func testTheAgentStandsInOnlyWithAppsToFreeze() {
        let holding = ProtectionSnapshot(helper: helper(), client: read(), exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true,
                                         helperSilentFor: 30, agentHoldsApps: true)
        XCTAssertTrue(holding.agentFreezes)
        XCTAssertTrue(holding.frozen)
        let empty = ProtectionSnapshot(helper: nil, client: read(), exit: .unconfirmed, dnsFakeIP: true, helperSilentFor: 30,
                                       agentHoldsApps: false)
        XCTAssertFalse(empty.agentFreezes)
        XCTAssertFalse(empty.frozen)
        XCTAssertTrue(empty.helperLongSilent)
        XCTAssertEqual(empty.whatToDo, [.enableHelperInLoginItems])
    }

    /// The window offers a check only where the agent would send one (`ProtectionAgent.pathClear`).
    func testTheMeasuringPathIsClearOnlyOnTheHelpersWord() {
        XCTAssertTrue(snapshot(helper()).pathClear)
        XCTAssertTrue(snapshot(helper(frozen: true, reasons: [.exitUnconfirmed, .locationServicesOn])).pathClear, "no network reason")
        for reason in [LockReason.dnsUnknown, .noTunnel, .ipv6OutsideTunnel, .routeUnknown] {
            XCTAssertFalse(snapshot(helper(frozen: true, reasons: [reason])).pathClear, "\(reason)")
        }
        XCTAssertFalse(snapshot(helper(enabled: false)).pathClear)
        XCTAssertFalse(snapshot(helper(), silent: 20).pathClear)
        XCTAssertFalse(snapshot(nil, silent: 3).pathClear)
        var ending = helper()
        ending.sessionEnding = true
        XCTAssertTrue(snapshot(ending).sessionEnding)
        XCTAssertFalse(snapshot(ending).pathClear)
        XCTAssertFalse(snapshot(ending, silent: 20).sessionEnding, "a helper that does not answer has no word on the session")
    }

    /// The located exit was submitted again and the helper still did not take it: a step, not a
    /// silent freeze (field review W3). Submitted once, the helper may simply not have answered.
    func testAnExitTheHelperKeepsRefusingHasAStep() {
        let refused = helper(frozen: true, reasons: [.exitUnconfirmed], exit: .unconfirmed)
        func view(_ status: HelperStatus, notTaken: Bool) -> ProtectionSnapshot {
            ProtectionSnapshot(helper: status, client: read(), exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: nil,
                               exitNotTaken: notTaken)
        }
        XCTAssertEqual(view(refused, notTaken: true).whatToDo, [.exitNotTaken])
        XCTAssertEqual(view(refused, notTaken: false).whatToDo, [])
        XCTAssertEqual(view(helper(enabled: false), notTaken: true).whatToDo, [], "nothing about the exit while protection is off")
        // Between choosing another node and following again.
        XCTAssertEqual(Advice.chooseAnotherNode.rank + 1, Advice.exitNotTaken.rank)
        XCTAssertEqual(Advice.exitNotTaken.rank + 1, Advice.followAgain.rank)
    }

    func testAHelperThatLastSaidProtectionWasOffIsNotStandedInForByTheAgent() {
        let view = snapshot(helper(enabled: false), silent: 30)
        XCTAssertFalse(view.agentFreezes)
        XCTAssertFalse(view.frozen)
        XCTAssertEqual(view.whatToDo, [.enableHelperInLoginItems])
    }

    // MARK: - What to do

    func testEachReasonOnlyTheUserCanClearHasItsAdvice() {
        let cases: [([LockReason], Advice)] = [
            ([.locationServicesOn], .turnOffLocationServices),
            ([.automaticZoneOn], .turnOffLocationServices),
            ([.clientNotGlobal], .switchClientToGlobal),
            ([.clientTunOff], .turnOnTUN),
            ([.noTunnel], .turnOnTUN),
            ([.proxyOnly], .turnOnTUN),
            ([.automaticProxy], .turnOnTUN),
            ([.exitDirect], .connectVPN),
            ([.proxyNotListening], .connectVPN),
            ([.dnsOutsideTunnel], .routeDNSThroughVPN),
            ([.ipv6OutsideTunnel], .routeIPv6ThroughVPN),
            ([.dnsUnknown], .enableFakeIP),
            ([.ipv6Unknown], .routeIPv6ThroughVPN),
            ([.routeUnknown], .turnOnTUN),
            ([.locationServicesUnreadable], .turnOffLocationServices),
            ([.automaticZoneUnreadable], .turnOffLocationServices),
            ([.exitUnstable], .pinOneNode),
            ([.exitStoppedFollowing], .followAgain),
            ([.agentSilent], .enableAgentInLoginItems),
            ([.agentNotRegistered], .reinstall),
        ]
        for (reasons, advice) in cases {
            XCTAssertEqual(snapshot(helper(frozen: true, reasons: reasons), dnsFakeIP: false).whatToDo, [advice], "\(reasons)")
        }
        // Reasons the helper clears itself, or that pass by themselves, have none.
        for reason in [LockReason.offline, .zoneMismatch, .zoneChanging, .exitUnconfirmed, .sleeping, .wakeUnverified] {
            XCTAssertEqual(snapshot(helper(frozen: true, reasons: [reason])).whatToDo, [], "\(reason)")
        }
        // A zone the system keeps setting back has a step (field review HELPER-SIP-3).
        var guarded = helper(frozen: true, reasons: [.zoneMismatch])
        guarded.zoneGuardAlarm = true
        XCTAssertEqual(snapshot(guarded).whatToDo, [.stopZoneChanges])
    }

    /// Every reason that can last has a step, whatever the probe said (field review W1, LOCK-1):
    /// a frozen Overview with nothing to do is a dead end.
    func testNoLastingReasonLeavesTheOverviewWithNothingToDo() {
        let passing: Set<LockReason> = [.offline, .zoneMismatch, .zoneChanging, .exitUnconfirmed, .sleeping, .wakeUnverified]
        for reason in LockReason.allCases where !passing.contains(reason) {
            for fakeIP in [true, false, nil] as [Bool?] {
                XCTAssertFalse(snapshot(helper(frozen: true, reasons: [reason]), dnsFakeIP: fakeIP).whatToDo.isEmpty, "\(reason) \(String(describing: fakeIP))")
            }
        }
    }

    func testDNSAndIPv6AdviceWaitsForTheTunnel() {
        // The VPN dropped: connecting it is the advice, not the DNS that follows from it.
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.noTunnel, .dnsOutsideTunnel, .ipv6OutsideTunnel])).whatToDo, [.turnOnTUN])
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.exitDirect, .dnsOutsideTunnel])).whatToDo, [.connectVPN])
        // The tunnel carries the traffic but DNS and IPv6 do not go with it.
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsOutsideTunnel, .ipv6OutsideTunnel])).whatToDo,
                       [.routeDNSThroughVPN, .routeIPv6ThroughVPN])
    }

    func testADNSServerOnThisMacAlwaysHasAStep() {
        // It answered for real: fake-IP in the client is the step.
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: false).whatToDo, [.enableFakeIP])
        // Not probed yet, or fake answers next to another server: DNS into the tunnel always works
        // (field review VC-1, LOCK-1: with fake-IP it used to say nothing at all).
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: nil).whatToDo, [.routeDNSThroughVPN])
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: true).whatToDo, [.routeDNSThroughVPN])
        // The VPN is down: connecting it comes first.
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.noTunnel, .dnsUnknown]), dnsFakeIP: false).whatToDo, [.turnOnTUN])
    }

    func testTheAgentsOwnReadingAddsAdviceTheHelperHasNotHeardOfYet() {
        XCTAssertEqual(snapshot(helper(), client: read(.rule)).whatToDo, [.switchClientToGlobal])
        XCTAssertEqual(snapshot(helper(), client: read(.global, endsDirect: true)).whatToDo, [.switchClientToGlobal])
        XCTAssertEqual(snapshot(helper(), client: read(.global, tun: false)).whatToDo, [.turnOnTUN])
        XCTAssertEqual(snapshot(helper(), client: read(.global, tun: nil)).whatToDo, [], "a client that does not say is no reason")
        XCTAssertEqual(snapshot(helper(), exit: .unstable).whatToDo, [.pinOneNode])
        // The exit could not be located (the services disagree, or cannot be reached through this
        // node): another node. A zone set by hand would not thaw anything (field review LOCK-3).
        XCTAssertEqual(snapshot(helper(), exit: .failed(.noAgreement)).whatToDo, [.chooseAnotherNode])
        XCTAssertEqual(snapshot(helper(), exit: .failed(.unreachable)).whatToDo, [.chooseAnotherNode])
        // Moved during one check: the next check settles it. Check after check, it is a group that
        // spreads its connections over several nodes: one node is the step (field review LOCK-4).
        XCTAssertEqual(snapshot(helper(), exit: .failed(.exitMoved)).whatToDo, [], "the next check settles it")
        XCTAssertEqual(ProtectionSnapshot(helper: helper(), client: read(), exit: .failed(.exitMoved), dnsFakeIP: true, helperSilentFor: nil,
                                          agentJob: .isTheJob, exitKeepsMoving: true).whatToDo, [.pinOneNode])
        XCTAssertEqual(snapshot(helper(), exit: .stoppedFollowing).whatToDo, [.followAgain])
        XCTAssertEqual(snapshot(helper(following: .stopped)).whatToDo, [.followAgain])
        XCTAssertEqual(snapshot(helper(), job: .switchedOff).whatToDo, [.enableAgentInLoginItems])
        XCTAssertEqual(snapshot(helper(), job: nil).whatToDo, [])
        // While the helper is gone too.
        XCTAssertEqual(snapshot(nil, client: read(.rule, tun: false), silent: 40).whatToDo,
                       [.enableHelperInLoginItems, .turnOnTUN, .switchClientToGlobal])
    }

    func testTheAdviceComesMostPressingFirstAndEachOnce() {
        let view = snapshot(helper(frozen: true, reasons: [.noTunnel, .dnsUnknown, .clientNotGlobal, .clientTunOff, .exitUnstable,
                                                          .locationServicesOn, .automaticZoneOn, .agentSilent, .agentNotRegistered]),
                            client: read(.rule, tun: false), exit: .unstable, dnsFakeIP: false, job: .switchedOff,
                            restart: ["org.mozilla.firefox", "com.tinyspeck.slackmacgap", "org.mozilla.firefox"])
        // DNS on this Mac waits for the tunnel, as DNS outside it does.
        XCTAssertEqual(view.whatToDo, [.enableAgentInLoginItems, .reinstall, .turnOnTUN, .switchClientToGlobal, .pinOneNode,
                                       .turnOffLocationServices, .restartApps(["com.tinyspeck.slackmacgap", "org.mozilla.firefox"])])
    }

    func testTheAdviceAboutLaunchdsJobGoesByWhereItWasMeasuredToStand() {
        // 0.4.1 (U15.1 A): up to 0.4.0 it went by how the agent was started, and asked for the
        // switch in Login Items of a job that was switched on.
        let expected: [LaunchPolicy.JobStanding: [Advice]] = [
            .isTheJob: [], .handingOver: [], .unknown: [],
            .switchedOff: [.enableAgentInLoginItems],
            .notLoaded: [.agentJobNotRunning], .refused: [.agentJobNotRunning],
            .noJobFile: [.restoreAgentJob],
        ]
        XCTAssertEqual(Set(expected.keys), Set(LaunchPolicy.JobStanding.allCases), "every standing has its advice")
        for (standing, advice) in expected {
            XCTAssertEqual(snapshot(helper(), job: standing).whatToDo, advice, "\(standing)")
        }
        XCTAssertEqual(snapshot(helper(), job: nil).whatToDo, [], "not looked at: nothing said")
        // Not installed: installing is the one thing to do, whatever the job.
        for standing in LaunchPolicy.JobStanding.allCases {
            XCTAssertEqual(ProtectionSnapshot(helper: nil, client: read(), exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: nil,
                                              agentJob: standing, helperInstalled: false).whatToDo, [.install], "\(standing)")
        }
    }

    func testTheHelperSayingTheAgentIsSilentStillAsksForTheSwitchInLoginItems() {
        for standing in [nil] + LaunchPolicy.JobStanding.allCases.map(Optional.some) {
            let view = snapshot(helper(frozen: true, reasons: [.agentSilent]), job: standing)
            XCTAssertTrue(view.whatToDo.contains(.enableAgentInLoginItems), "\(String(describing: standing))")
            XCTAssertEqual(view.whatToDo.filter { $0 == .enableAgentInLoginItems }.count, 1)
        }
    }

    func testTheJobsOwnAdviceComesRightAfterTheSwitchAndBeforeAReinstall() {
        let reasons: [LockReason] = [.agentSilent, .agentNotRegistered, .clientTunOff]
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: reasons), job: .refused).whatToDo,
                       [.enableAgentInLoginItems, .agentJobNotRunning, .reinstall, .turnOnTUN])
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: reasons), job: .noJobFile).whatToDo,
                       [.enableAgentInLoginItems, .restoreAgentJob, .reinstall, .turnOnTUN])
        XCTAssertEqual(snapshot(nil, silent: 40, job: .notLoaded).whatToDo, [.enableHelperInLoginItems, .agentJobNotRunning])
    }

    func testAppsToRestartAreListedEvenWhileEverythingIsFine() {
        XCTAssertEqual(snapshot(helper(), restart: ["org.mozilla.firefox"]).whatToDo, [.restartApps(["org.mozilla.firefox"])])
        XCTAssertEqual(snapshot(helper(enabled: false), restart: ["org.mozilla.firefox"]).whatToDo, [.restartApps(["org.mozilla.firefox"])])
    }

    // MARK: - What cannot be hidden, and the fixes

    func testWhatCannotBeHiddenIsTheHelpersListAndTheLogsOffsets() {
        let view = snapshot(helper(cannotHide: [.prebootStale, .helperVisible, .locationServicesStillOn]))
        XCTAssertEqual(view.cannotHide, [.helperVisible, .prebootStale, .unifiedLogOffsets, .locationServicesStillOn])
        // The last list the helper gave stays true while it is silent.
        XCTAssertEqual(snapshot(helper(cannotHide: [.linkChangeTime]), silent: 60).cannotHide, [.linkChangeTime, .unifiedLogOffsets])
        XCTAssertEqual(snapshot(helper(fixes: [.cityKeysRemoved: .applied])).fixes, [.cityKeysRemoved: .applied])
    }

    // MARK: - Printing

    func testNothingPrintedNamesAZoneANodeOrAnApp() {
        let view = snapshot(helper(frozen: true, reasons: [.exitUnstable]), client: read(.rule), exit: .confirmed("Asia/Tokyo"),
                            restart: ["org.mozilla.firefox"])
        for value in [view as Any, Advice.restartApps(["org.mozilla.firefox"]), view.whatToDo] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                for secret in ["Tokyo", "mozilla", "firefox"] {
                    XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
                }
            }
        }
        XCTAssertEqual(String(describing: Advice.restartApps(["a.b", "c.d"])), "restart 2 apps")
        XCTAssertTrue(String(describing: view).hasPrefix("protection (frozen; helper answers; reasons [exitUnstable]"), String(describing: view))
    }
}
