import XCTest
@testable import ZCCore

/// Check Now visibly does something (0.4.4): from the click until that check (or the one it merged
/// into) has its answer, the agent shows a check by hand; the window says "Checking…" in the VPN
/// location row with its button held, the menu has a disabled "Checking…" item; the answer is
/// told once per click, past the per-kind limit; and a click that cannot start a check says why
/// and opens the Overview instead of vanishing.
final class ManualCheckTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"

    // MARK: ExitFollow

    /// A machine that has located its first exit and is idle.
    private func idleSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertFalse(sim.state.isChecking)
        XCTAssertFalse(sim.state.manualCheckRunning, "a check nobody asked for is no check by hand")
        sim.clear()
        return sim
    }

    func testAClickIsACheckByHandFromTheClickUntilTheCheckConcludes() {
        let sim = idleSim()
        sim.send(.manualCheck)
        XCTAssertTrue(sim.state.isChecking)
        XCTAssertTrue(sim.state.manualCheckRunning)
        sim.runCheck()
        XCTAssertFalse(sim.state.isChecking)
        XCTAssertFalse(sim.state.manualCheckRunning)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testAClickMergedIntoARunningCheckIsACheckByHandUntilThatCheckConcludes() {
        let sim = idleSim()
        var waited = 0.0
        while !sim.state.isChecking, waited < 300 {
            sim.advance(0.01)
            waited += 0.01
        }
        XCTAssertTrue(sim.state.isChecking, "a routine check began")
        XCTAssertFalse(sim.state.manualCheckRunning)
        let starts = sim.checkStarts.count
        sim.send(.manualCheck)
        XCTAssertTrue(sim.state.manualCheckRunning, "the click merged into the check under way")
        sim.runCheck()
        XCTAssertFalse(sim.state.manualCheckRunning)
        XCTAssertEqual(sim.checkStarts.count, starts, "no second check for it")
    }

    func testAClickWaitingForItsTurnIsACheckByHandAlready() {
        let sim = idleSim()
        sim.send(.manualCheck)
        sim.runCheck()
        // Within the minimum gap after that check: this one waits its turn, and shows meanwhile.
        sim.send(.manualCheck)
        XCTAssertFalse(sim.state.isChecking)
        XCTAssertTrue(sim.state.manualCheckRunning)
        sim.runCheck()
        XCTAssertFalse(sim.state.manualCheckRunning)
    }

    func testAClickBeforeANetworkChangeIsAnsweredByTheCheckAfterTheSettle() {
        let sim = idleSim()
        sim.send(.manualCheck)
        sim.send(.networkChanged)
        XCTAssertFalse(sim.state.isChecking, "the check under way was abandoned")
        XCTAssertTrue(sim.state.manualCheckRunning, "the check after the settle answers the click")
        sim.runCheck()
        XCTAssertFalse(sim.state.manualCheckRunning)
    }

    func testAClickWhileRequestsAreStoppedIsNoCheckByHand() {
        let sim = idleSim()
        sim.pathClear = false
        sim.send(.tick)
        sim.send(.manualCheck)
        XCTAssertFalse(sim.state.manualCheckRunning)
        XCTAssertFalse(sim.state.isChecking)
    }

    func testRequestsStoppingEndTheCheckByHand() {
        let sim = idleSim()
        sim.send(.manualCheck)
        XCTAssertTrue(sim.state.manualCheckRunning)
        sim.pathClear = false
        sim.send(.tick)
        XCTAssertFalse(sim.state.manualCheckRunning)
    }

    // MARK: The agent

    private func confirmedAgent() -> AgentSim {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        XCTAssertEqual(sim.status.exit, .confirmed(tokyo))
        sim.clear()
        return sim
    }

    func testTheAgentShowsACheckByHandFromTheClickUntilItsAnswer() {
        let sim = confirmedAgent()
        XCTAssertFalse(sim.agent.manualCheck.running)
        sim.send(.manualCheck)
        XCTAssertTrue(sim.agent.manualCheck.running)
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).manualCheck.running, "the window and the menu are built from the snapshot")
        XCTAssertTrue(sim.actions.contains(.changed), "redrawn at the click")
        sim.clear()
        sim.advance(30)
        XCTAssertFalse(sim.agent.manualCheck.running)
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
        XCTAssertTrue(sim.actions.contains(.changed), "redrawn at the answer")
    }

    func testClicksMergedIntoOneCheckGetOneAnswer() {
        let sim = confirmedAgent()
        sim.send(.manualCheck)
        sim.advance(0.05)
        sim.send(.manualCheck)
        XCTAssertTrue(sim.agent.manualCheck.running)
        sim.advance(30)
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
    }

    /// The user chooses a node in London. Seen once, so soon after Tokyo, the exit is unstable.
    private func londonSeenOnce(_ sim: AgentSim) {
        sim.chooseANodeInLondon()
        var settled = 0.0
        while sim.agent.exit.status != .unstable || sim.agent.exit.manualCheckRunning, settled < 60 {
            sim.advance(0.5)
            settled += 0.5
        }
        XCTAssertEqual(sim.agent.exit.status, .unstable)
    }

    func testTheAnswerToANewExitWaitsForTheHelpersWord() {
        let sim = confirmedAgent()
        // Check Now sees London a second time: the check proposes the new exit, and the click is
        // answered only once the helper has taken it.
        londonSeenOnce(sim)
        sim.send(.manualCheck)
        var waited = 0.0
        while sim.agent.manualCheck.answered == 0, waited < 120 {
            XCTAssertTrue(sim.agent.manualCheck.running)
            sim.advance(0.01)
            waited += 0.01
        }
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
        XCTAssertFalse(sim.agent.manualCheck.running)
        XCTAssertEqual(sim.agent.exit.status, .confirmed(london))
        XCTAssertEqual(sim.agent.helper?.exit, .confirmed(london), "answered with the helper's word on the new exit, not before it")
    }

    func testAClickTheAgentCannotMeasureForSaysWhyAndShowsNoCheck() {
        let sim = confirmedAgent()
        sim.status.lock = LockState(frozen: true, reasons: [.noTunnel], since: AgentSim.start)
        sim.advance(6)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).pathClear)
        sim.send(.manualCheck)
        XCTAssertFalse(sim.agent.manualCheck.running)
        XCTAssertEqual(sim.agent.manualCheck.answered, 0)
        XCTAssertEqual(sim.agent.manualCheck.cannotNow, 1)
        XCTAssertEqual(sim.agent.manualCheck.cannotNowBecause, .path(.noTunnel))
    }

    func testAHelperThatGoesSilentStillEndsTheCheckByHand() {
        let sim = confirmedAgent()
        londonSeenOnce(sim)
        sim.helperAnswers = false
        sim.send(.manualCheck)
        sim.advance(60)
        XCTAssertFalse(sim.agent.manualCheck.running, "no check by hand is shown for ever")
    }

    // MARK: Why a check cannot start

    func testWhyACheckCannotStartIsSaidInTheWindowsOwnWords() {
        func input(_ helper: HelperStatus?, client: ClientObservation? = WindowSamples.client(), silent: Double? = nil,
                   installed: Bool? = true) -> WindowInput03 {
            WindowSamples.input(helper, client: client, silent: silent, installed: installed)
        }
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper())), .started)
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper(), silent: 60)), .cannotNow(.helperSilent))
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper(enabled: false))), .cannotNow(.protectionOff))
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper(sessionEnding: true))), .cannotNow(.sessionEnding))
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper(frozen: true, reasons: [.noTunnel]))), .cannotNow(.path(.noTunnel)))
        XCTAssertEqual(MenuModel.checkNowOutcome(input(WindowSamples.helper(), client: WindowSamples.client(.rule))),
                       .cannotNow(.clientNotGlobal))
        XCTAssertEqual(MenuModel.checkNowOutcome(input(nil, installed: false)), .cannotNow(.notInstalled))
        XCTAssertEqual(CheckNowBlock.path(.noTunnel).reasonKey, .rNoTunnel)
        XCTAssertEqual(CheckNowBlock.clientNotGlobal.reasonKey, .rClientNotGlobal)
        XCTAssertEqual(CheckNowBlock.helperSilent.reasonKey, .exHelperSilent)
    }

    func testACheckNowThatCannotStartOpensTheOverviewWithTheReason() {
        var made = WindowSamples.input(WindowSamples.helper(frozen: true, reasons: [.noTunnel]))
        made.language = .en
        var ui = WindowUIState()
        ui.page = .settings
        let effects = WindowModel.reduce(&ui, .checkExitNow, input: made)
        XCTAssertEqual(effects, [.checkExit], "the agent still hears of it, and says why itself")
        XCTAssertEqual(ui.page, .overview)
        XCTAssertEqual(ui.message?.text, "Can't check now: " + Strings.text(.rNoTunnel, .en))
        // One that can start changes nothing on the screen but what the agent then shows.
        var calm = WindowUIState()
        calm.page = .settings
        XCTAssertEqual(WindowModel.reduce(&calm, .checkExitNow, input: WindowSamples.input(WindowSamples.helper())), [.checkExit])
        XCTAssertEqual(calm.page, .settings)
        XCTAssertNil(calm.message)
    }

    // MARK: The window and the menu

    private func value(_ content: WindowContent, _ id: String) -> ValueItem? {
        for case .value(let item) in content.allRows where item.id == id { return item }
        return nil
    }

    func testWhileACheckByHandRunsTheVPNLocationRowSaysCheckingAndItsButtonWaits() throws {
        for language in [Language.en, .zhHans] {
            var sample = try XCTUnwrap(WindowSamples.sample("checkingNow"))
            sample.input.language = language
            let content = WindowModel.build(sample.input, ui: sample.ui)
            let row = try XCTUnwrap(value(content, "overview.exit.location"))
            XCTAssertEqual(row.value, language == .en ? "Checking…" : "正在检查…")
            XCTAssertEqual(row.action?.id, "overview.exit.check", "the same control")
            XCTAssertEqual(row.action?.enabled, false)
            XCTAssertNil(row.zone, "no city or time beside a check under way")
        }
        // Without a check by hand: the city, and the button.
        let calm = WindowModel.build(WindowSamples.input(WindowSamples.helper()), ui: WindowUIState())
        let row = try XCTUnwrap(value(calm, "overview.exit.location"))
        XCTAssertNotEqual(row.value, "Checking…")
        XCTAssertEqual(row.action?.enabled, true)
    }

    func testWhileACheckByHandRunsTheMenuHasADisabledCheckingItem() throws {
        let items = try XCTUnwrap(WindowSamples.menu("checkingNow", language: .en))
        XCTAssertFalse(items.contains { $0.command == .checkNow })
        let checking = try XCTUnwrap(items.first { $0.title == "Checking…" })
        XCTAssertNil(checking.command, "drawn disabled")
        XCTAssertEqual(WindowSamples.menuStatus("checkingNow", language: .en)?.state, .connecting, "the busy glyph")
        let calm = try XCTUnwrap(WindowSamples.menu("configured", language: .en))
        XCTAssertTrue(calm.contains { $0.command == .checkNow })
    }

    func testAPausedMenuStaysPausedDuringACheckByHand() {
        var made = WindowSamples.input(WindowSamples.helper(frozen: true, reasons: [.exitUnconfirmed]), exit: .unconfirmed)
        made.protection.manualCheck.running = true
        XCTAssertEqual(MenuModel.statusState(made), .paused)
    }

    // MARK: The notification

    private func facts(answered: Int, verdict: ManualCheckVerdict?, enabled: Bool = true, front: Bool = false,
                       headline: ProtectionHeadline = .protected, now: Timestamp) -> NotificationFacts {
        var made = NotificationFacts(headline: headline, enabled: enabled, windowFrontmost: front, language: .en, now: now)
        made.manualAnswered = answered
        made.manualVerdict = verdict
        return made
    }

    func testEachAnswerToCheckNowIsToldOnceEvenWithinTheLimitForItsKind() throws {
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&state, facts(answered: 0, verdict: nil, now: 100)))
        let first = try XCTUnwrap(NotificationPolicy.step(&state, facts(answered: 1, verdict: .verified, now: 110)))
        XCTAssertEqual(first.id, NotificationPolicy.ID.manualCheck)
        XCTAssertEqual(first.body, "Your VPN location is verified, and the system time zone matches it.")
        XCTAssertNil(NotificationPolicy.step(&state, facts(answered: 1, verdict: .verified, now: 111)), "once per answer")
        // A second click a minute later: well within the 600 s per kind, told all the same.
        let second = try XCTUnwrap(NotificationPolicy.step(&state, facts(answered: 2, verdict: .notVerified(.exNoAgreement), now: 170)))
        XCTAssertEqual(second.body, "Couldn't verify your VPN location: IP location services disagree")
        XCTAssertLessThan(170 - 110, NotificationPolicy.sameKindEvery)
    }

    func testAnswersToCheckNowAreNotHeldByTheHourlyLimitNorCountedInIt() throws {
        var state = NotificationState()
        // As many notifications as the hour allows were posted already: the hourly limit is reached.
        state.posted = (0..<NotificationPolicy.perHour).map { 1000 + Double($0) }
        XCTAssertNil(NotificationPolicy.step(&state, facts(answered: 0, verdict: nil, now: 1010), event: .updateFailed), "the limit holds")
        XCTAssertNotNil(NotificationPolicy.step(&state, facts(answered: 1, verdict: .verified, now: 1020)))
        XCTAssertEqual(state.posted.count, NotificationPolicy.perHour, "the answer the user asked for takes nothing from the budget")
    }

    func testAnAnswerToCheckNowIsQuietWhenNotificationsAreOffTheWindowIsInFrontOrTheSessionEnds() {
        for (enabled, front, headline) in [(false, false, ProtectionHeadline.protected), (true, true, .protected), (true, false, .sessionEnding)] {
            var state = NotificationState()
            XCTAssertNil(NotificationPolicy.step(&state, facts(answered: 1, verdict: .verified, enabled: enabled, front: front, headline: headline,
                                                               now: 100)))
            // And it is not told later, when the facts allow: the window shows it.
            XCTAssertNil(NotificationPolicy.step(&state, facts(answered: 1, verdict: .verified, now: 200)))
        }
    }

    func testTheAnswerToCheckNowNamesNoZoneCityOrValue() {
        let input = WindowSamples.input(WindowSamples.helper())
        for language in [Language.en, .zhHans] {
            var made = input
            made.language = language
            made.protection.manualCheck.answered = 1
            var state = NotificationState()
            let told = NotificationPolicy.step(&state, NotificationFacts(made, windowFrontmost: false, now: 50))
            XCTAssertEqual(told?.body, Strings.text(.ntfManualVerified, language))
            for word in ["Tokyo", "东京", "Asia/", "GMT", "203.0.113", "JP"] {
                XCTAssertFalse((told?.title ?? "").contains(word) || (told?.body ?? "").contains(word), word)
            }
        }
    }

    func testTheAnswerSaysWhyTheLocationIsNotVerifiedInTheWindowsWords() {
        var made = WindowSamples.input(WindowSamples.helper(exit: .unconfirmed), exit: .failed(.noAgreement))
        made.protection.manualCheck.answered = 1
        let facts = NotificationFacts(made, windowFrontmost: false, now: 50)
        XCTAssertEqual(facts.manualVerdict, .notVerified(.exNoAgreement))
        var direct = WindowSamples.input(WindowSamples.helper(frozen: true, reasons: [.noTunnel], exit: .unconfirmed), exit: .unconfirmed)
        direct.protection.manualCheck.answered = 1
        XCTAssertEqual(NotificationFacts(direct, windowFrontmost: false, now: 50).manualVerdict, .notVerified(.rNoTunnel))
    }

    func testTheManualCheckNotificationIsAKnownKind() {
        XCTAssertTrue(NotificationPolicy.ID.all.contains(NotificationPolicy.ID.manualCheck))
        XCTAssertEqual(Set(NotificationPolicy.ID.all).count, NotificationPolicy.ID.all.count)
    }
}
