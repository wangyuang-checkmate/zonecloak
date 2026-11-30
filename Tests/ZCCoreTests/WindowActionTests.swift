import XCTest
@testable import ZCCore

/// What a click in the window does: to the window itself, and outside it.
final class WindowActionTests: XCTestCase {
    private let chrome = WindowSamples.chrome
    private let safari = WindowSamples.safari
    private let firefox = WindowSamples.firefox

    private func sample(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> WindowSamples.Sample {
        guard let made = WindowSamples.sample(name) else {
            XCTFail("no sample \(name)", file: file, line: line)
            return WindowSamples.Sample(input: WindowInput(menu: MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 0, following: false),
                                                           systemZone: "Asia/Tokyo"), ui: WindowUIState(), candidates: [])
        }
        return made
    }

    /// One click in the "configured" state: the effects, and the window's own state afterwards.
    private func click(_ action: WindowAction, in name: String = "configured", ui start: WindowUIState? = nil) -> (effects: [WindowEffect], ui: WindowUIState) {
        let made = sample(name)
        var ui = start ?? made.ui
        let effects = WindowModel.reduce(&ui, action, input: made.input, language: .en)
        return (effects, ui)
    }

    // MARK: Commands

    func testEveryChangeGoesToTheServiceAsTheCommandLineWouldSendIt() {
        XCTAssertEqual(click(.setEnabled(false)).effects, [.service(.setEnabled(false))])
        XCTAssertEqual(click(.setZone("Europe/Berlin")).effects, [.service(.setZone("Europe/Berlin"))])
        XCTAssertEqual(click(.addApp(WindowSamples.slack)).effects, [.service(.setRule(app: WindowSamples.slack, mode: "follow", enforce: "ask"))],
                       "a new rule follows the target zone and only says so: nothing restarts by itself unasked")
        XCTAssertEqual(click(.removeRule(chrome)).effects, [.service(.removeRule(app: chrome))])
        XCTAssertEqual(click(.launch(firefox)).effects, [.service(.open(app: firefox, urls: [], restart: false))])
        XCTAssertEqual(click(.cancelRelaunch(chrome)).effects, [.service(.cancel(app: chrome))])
        XCTAssertEqual(click(.resume(chrome)).effects, [.service(.resume(app: chrome))])
        XCTAssertEqual(click(.setStartAtLogin(true)).effects, [.service(.setStartAtLogin(true))])
        XCTAssertEqual(click(.openLoginItemsSettings).effects, [.openLoginItemsSettings])
        XCTAssertEqual(click(.openURL("https://example.com/")).effects, [.openURL("https://example.com/")])
        XCTAssertEqual(click(.copy("text")).effects, [.copy("text")])
        XCTAssertEqual(click(.pickOtherApp).effects, [.pickApp])
    }

    func testChangingOneHalfOfARuleKeepsTheOther() {
        // Safari: follow, restart by itself. Firefox: always Berlin, only say so.
        XCTAssertEqual(click(.setMode(safari, "real")).effects, [.service(.setRule(app: safari, mode: "real", enforce: "auto"))])
        XCTAssertEqual(click(.setEnforce(safari, auto: false)).effects, [.service(.setRule(app: safari, mode: "follow", enforce: "ask"))])
        XCTAssertEqual(click(.setEnforce(firefox, auto: true)).effects, [.service(.setRule(app: firefox, mode: "Europe/Berlin", enforce: "auto"))])
        XCTAssertEqual(click(.setMode(firefox, "follow")).effects, [.service(.setRule(app: firefox, mode: "follow", enforce: "ask"))])
    }

    func testEveryCommandTheWindowSendsIsOneTheProtocolAccepts() throws {
        let actions: [WindowAction] = [
            .setEnabled(true), .setZone("Asia/Tokyo"), .addApp(chrome), .setMode(chrome, "real"), .setMode(chrome, "Europe/Berlin"),
            .setEnforce(chrome, auto: true), .removeRule(chrome), .launch(chrome), .cancelRelaunch(chrome), .resume(chrome),
            .runCheck, .setStartAtLogin(false),
        ]
        for action in actions {
            for effect in click(action).effects {
                guard case .service(let command) = effect else { continue }
                XCTAssertNoThrow(try CLIProtocol.encode(CLIRequest(id: "0F8FAD5B-D9CB-469F-A165-70867728950E", createdAt: 1, command: command)),
                                 "\(action)")
            }
        }
    }

    // MARK: Questions first

    func testWhatLosesSomethingIsAskedAboutFirst() {
        for action in [WindowAction.relaunch(chrome), .relaunchAll, .restoreAll, .quit] {
            let first = click(action, in: "needsRestart")
            XCTAssertEqual(first.effects, [], "\(action)")
            XCTAssertEqual(first.ui.pending, action, "\(action)")
            let yes = click(.confirm, in: "needsRestart", ui: first.ui)
            XCTAssertNil(yes.ui.pending)
            XCTAssertEqual(yes.effects.count, 1, "\(action)")
            let no = click(.dismissConfirmation, in: "needsRestart", ui: first.ui)
            XCTAssertNil(no.ui.pending)
            XCTAssertEqual(no.effects, [], "\(action)")
        }
        var ui = sample("needsRestart").ui
        _ = WindowModel.reduce(&ui, .relaunch(chrome), input: sample("needsRestart").input, language: .en)
        XCTAssertEqual(WindowModel.reduce(&ui, .confirm, input: sample("needsRestart").input, language: .en), [.service(.relaunch(app: chrome))])
        XCTAssertEqual(click(.confirm, in: "confirm").effects, [.service(.relaunch(app: chrome))])
        XCTAssertEqual(click(.confirm).effects, [], "with no question open there is nothing to say yes to")
        var after = click(.restoreAll)
        after = click(.confirm, ui: after.ui)
        XCTAssertEqual(after.effects, [.service(.restore)])
        after = click(.confirm, ui: click(.quit).ui)
        XCTAssertEqual(after.effects, [.service(.quit(handover: false))])
        after = click(.confirm, in: "needsRestart", ui: click(.relaunchAll, in: "needsRestart").ui)
        XCTAssertEqual(after.effects, [.service(.relaunchAll)])
    }

    func testReopeningAnAppThatIsNotRunningIsNotAskedAbout() {
        // The tool quit it and never reopened it, or it simply is not running: nothing is lost.
        XCTAssertEqual(click(.relaunch(chrome), in: "question").effects, [.service(.relaunch(app: chrome))])
        XCTAssertEqual(click(.relaunch(firefox)).effects, [.service(.relaunch(app: firefox))])
        XCTAssertNil(click(.relaunch(chrome), in: "question").ui.pending)
    }

    func testWhileAQuestionIsOpenNothingElseIsTaken() {
        let open = sample("confirm").ui
        for action in [WindowAction.go(.apps), .setEnabled(false), .removeRule(chrome), .quit, .setZone("Europe/Berlin")] {
            let tried = click(action, in: "confirm", ui: open)
            XCTAssertEqual(tried.effects, [], "\(action)")
            XCTAssertEqual(tried.ui, open, "\(action)")
        }
    }

    func testQuestionsSayWhatWillHappenInWords() throws {
        func question(_ action: WindowAction, _ name: String = "needsRestart") throws -> ConfirmationItem {
            var made = sample(name)
            made.ui.pending = action
            return try XCTUnwrap(WindowModel.build(made.input, candidates: made.candidates, zones: WindowSamples.zones, ui: made.ui, language: .en).confirmation)
        }
        XCTAssertEqual(try question(.relaunch(chrome)).title, "Restart Google Chrome?")
        XCTAssertEqual(try question(.relaunchAll).title, "Restart Google Chrome, Slack?")
        XCTAssertTrue(try question(.relaunchAll).text.contains("may be lost"))
        XCTAssertEqual(try question(.restoreAll).confirm.title, "Restore Everything")
        XCTAssertEqual(try question(.restoreAll).confirm.style, .destructive)
        XCTAssertEqual(try question(.quit).title, "Quit ZoneCloak?")
        XCTAssertEqual(try question(.quit).confirm.title, "Quit")
        XCTAssertEqual(try question(.quit).cancel.title, "Cancel")
    }

    // MARK: Moving about

    func testGoingToAPageAndTyping() {
        XCTAssertEqual(click(.go(.settings)).ui.page, .settings)
        XCTAssertEqual(click(.go(.settings)).effects, [])
        XCTAssertEqual(click(.setQuery(.zone, "tok")).ui.zoneQuery, "tok")
        XCTAssertEqual(click(.setQuery(.app, "sla")).ui.appQuery, "sla")
        XCTAssertEqual(click(.setQuery(.app, "sla")).ui.zoneQuery, "")
        var typed = sample("configured").ui
        typed.zoneQuery = "berl"
        typed.appQuery = "sla"
        XCTAssertEqual(click(.setZone("Europe/Berlin"), ui: typed).ui.zoneQuery, "", "the choice is made: the list is the usual one again")
        XCTAssertEqual(click(.addApp(WindowSamples.slack), ui: typed).ui.appQuery, "")
    }

    func testChoosingTheZoneOfOneAppGoesThroughTheZonePageAndBack() {
        let started = click(.chooseFixedZone(firefox))
        XCTAssertEqual(started.effects, [])
        XCTAssertEqual(started.ui.page, .zone)
        XCTAssertEqual(started.ui.fixedZoneFor, firefox)

        let chosen = click(.setMode(firefox, "Asia/Seoul"), ui: started.ui)
        XCTAssertEqual(chosen.effects, [.service(.setRule(app: firefox, mode: "Asia/Seoul", enforce: "ask"))])
        XCTAssertEqual(chosen.ui.page, .apps)
        XCTAssertNil(chosen.ui.fixedZoneFor)

        let cancelled = click(.cancelChoosingZone, ui: started.ui)
        XCTAssertEqual(cancelled.effects, [])
        XCTAssertEqual(cancelled.ui.page, .apps)
        XCTAssertNil(cancelled.ui.fixedZoneFor)

        // Leaving the page any other way ends it too: the next visit to the zone page is about the target zone.
        XCTAssertNil(click(.go(.overview), ui: started.ui).ui.fixedZoneFor)
        XCTAssertEqual(click(.go(.zone), ui: started.ui).ui.fixedZoneFor, firefox, "still on the page: still choosing")
        // A rule changed in the row itself does not move the window anywhere.
        XCTAssertEqual(click(.setMode(firefox, "real")).ui.page, .overview)
    }

    // MARK: The self-check

    func testTheSelfCheckRunsWithTheOptionsThatAreSwitchedOn() {
        XCTAssertEqual(click(.runCheck).effects, [.service(.doctor(session: false, browsers: false))])
        var ui = click(.setCheckOption(.browsers, true)).ui
        XCTAssertTrue(ui.checkBrowsers)
        XCTAssertFalse(ui.checkSession)
        XCTAssertEqual(click(.runCheck, ui: ui).effects, [.service(.doctor(session: false, browsers: true))])
        ui = click(.setCheckOption(.session, true), ui: ui).ui
        XCTAssertEqual(click(.runCheck, ui: ui).effects, [.service(.doctor(session: true, browsers: true))])
        XCTAssertEqual(click(.runCheck, in: "checkRunning").effects, [], "one at a time")
        XCTAssertEqual(click(.copyReport).effects, [], "nothing to copy before a check has run")
        let copied = click(.copyReport, in: "checkPassed")
        XCTAssertEqual(copied.effects.count, 1)
        XCTAssertEqual(copied.ui.message?.tone, .good, "copying shows nothing by itself: say that it happened")
    }

    // MARK: Answers

    func testWhatTheServiceAnswersIsShownAndGoesAwayWhenDismissed() {
        var ui = WindowUIState()
        WindowModel.received(&ui, exitCode: 0, output: "rule: Google Chrome → follow (ask)\n", for: .setRule(app: chrome, mode: "follow", enforce: "ask"))
        XCTAssertEqual(ui.message, WindowUIState.Message(text: "rule: Google Chrome → follow (ask)", tone: .good))
        WindowModel.received(&ui, exitCode: CLIExit.didNotQuit, output: "Google Chrome did not quit", for: .relaunch(app: chrome))
        XCTAssertEqual(ui.message?.tone, .problem)
        XCTAssertEqual(click(.dismissMessage, ui: ui).ui.message, nil)

        // An empty answer changes nothing, and neither does the self-check (it has its page) or a quit.
        let before = ui
        WindowModel.received(&ui, exitCode: 0, output: "  \n", for: .setEnabled(true))
        XCTAssertEqual(ui, before)
        WindowModel.received(&ui, exitCode: 1, output: "report…", for: .doctor(session: false, browsers: false))
        XCTAssertEqual(ui, before)
        WindowModel.received(&ui, exitCode: 0, output: "quitting", for: .quit(handover: false))
        XCTAssertEqual(ui, before)
    }
}
