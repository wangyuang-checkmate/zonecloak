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
                          dnsFakeIP: Bool? = true, silent: Double? = nil, loginItem: Bool? = true,
                          restart: [BundleID] = []) -> ProtectionSnapshot {
        ProtectionSnapshot(helper: status, client: client ?? read(), exit: exit, dnsFakeIP: dnsFakeIP, helperSilentFor: silent,
                           agentIsLoginItem: loginItem, appsToRestart: restart)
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
            ([.exitUnstable], .pinOneNode),
            ([.exitStoppedFollowing], .followAgain),
            ([.agentSilent], .enableAgentInLoginItems),
            ([.agentNotRegistered], .reinstall),
        ]
        for (reasons, advice) in cases {
            XCTAssertEqual(snapshot(helper(frozen: true, reasons: reasons), dnsFakeIP: false).whatToDo, [advice], "\(reasons)")
        }
        // Reasons the helper clears itself, or that pass by themselves, have none.
        for reason in [LockReason.offline, .routeUnknown, .zoneMismatch, .zoneChanging, .exitUnconfirmed,
                       .sleeping, .wakeUnverified, .locationServicesUnreadable, .automaticZoneUnreadable] {
            XCTAssertEqual(snapshot(helper(frozen: true, reasons: [reason])).whatToDo, [], "\(reason)")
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

    func testFakeIPIsAdvisedOnlyWhenTheProbeDidNotFindIt() {
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: false).whatToDo, [.enableFakeIP])
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: nil).whatToDo, [.enableFakeIP])
        XCTAssertEqual(snapshot(helper(frozen: true, reasons: [.dnsUnknown]), dnsFakeIP: true).whatToDo, [])
    }

    func testTheAgentsOwnReadingAddsAdviceTheHelperHasNotHeardOfYet() {
        XCTAssertEqual(snapshot(helper(), client: read(.rule)).whatToDo, [.switchClientToGlobal])
        XCTAssertEqual(snapshot(helper(), client: read(.global, endsDirect: true)).whatToDo, [.switchClientToGlobal])
        XCTAssertEqual(snapshot(helper(), client: read(.global, tun: false)).whatToDo, [.turnOnTUN])
        XCTAssertEqual(snapshot(helper(), client: read(.global, tun: nil)).whatToDo, [], "a client that does not say is no reason")
        XCTAssertEqual(snapshot(helper(), exit: .unstable).whatToDo, [.pinOneNode])
        // The services did not agree on the exit's zone: another node, or a zone set by hand.
        XCTAssertEqual(snapshot(helper(), exit: .failed(.noAgreement)).whatToDo, [.chooseAnotherNode])
        XCTAssertEqual(snapshot(helper(), exit: .failed(.unreachable)).whatToDo, [])
        XCTAssertEqual(snapshot(helper(), exit: .stoppedFollowing).whatToDo, [.followAgain])
        XCTAssertEqual(snapshot(helper(following: .stopped)).whatToDo, [.followAgain])
        XCTAssertEqual(snapshot(helper(), loginItem: false).whatToDo, [.enableAgentInLoginItems])
        XCTAssertEqual(snapshot(helper(), loginItem: nil).whatToDo, [])
        // While the helper is gone too.
        XCTAssertEqual(snapshot(nil, client: read(.rule, tun: false), silent: 40).whatToDo,
                       [.enableHelperInLoginItems, .turnOnTUN, .switchClientToGlobal])
    }

    func testTheAdviceComesMostPressingFirstAndEachOnce() {
        let view = snapshot(helper(frozen: true, reasons: [.noTunnel, .dnsUnknown, .clientNotGlobal, .clientTunOff, .exitUnstable,
                                                          .locationServicesOn, .automaticZoneOn, .agentSilent, .agentNotRegistered]),
                            client: read(.rule, tun: false), exit: .unstable, dnsFakeIP: false, loginItem: false,
                            restart: ["org.mozilla.firefox", "com.tinyspeck.slackmacgap", "org.mozilla.firefox"])
        XCTAssertEqual(view.whatToDo, [.enableAgentInLoginItems, .reinstall, .turnOnTUN, .switchClientToGlobal, .enableFakeIP, .pinOneNode,
                                       .turnOffLocationServices, .restartApps(["com.tinyspeck.slackmacgap", "org.mozilla.firefox"])])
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
