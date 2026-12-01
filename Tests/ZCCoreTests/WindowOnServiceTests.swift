import XCTest
@testable import ZCCore

/// What the buttons of the window say against what then happens to an app: the model on top of
/// the real service, in every state an app can be in.
final class WindowOnServiceTests: XCTestCase {
    private let word = WindowRig.word
    private let chrome = WindowRig.chrome

    // MARK: Which buttons a state has, what each does, and whether it asks first

    /// "page:button=action", with "?" where the click only opens a question. The two pop-ups of
    /// a rule are the same in every state and have a test of their own.
    private func buttons(_ rig: WindowRig) -> [String] {
        var found: [String] = []
        for page in [WindowPage.overview, .apps] {
            rig.ui.page = page
            for control in rig.content.controls where control.id.contains(word) {
                guard !control.id.contains(".mode.") && !control.id.contains(".enforce.") else { continue }
                let action = String(describing: control.action)
                XCTAssertTrue(action.contains(word), "\(control.id) is about another app: \(action)")
                let name = action.prefix { $0 != "(" }
                let asks = WindowModel.needsConfirmation(control.action, rig.input)
                found.append("\(page.rawValue):\(control.id.split(separator: ".").last ?? "")=\(name)\(asks ? "?" : "")")
            }
        }
        rig.ui.page = .overview
        return found
    }

    func testEveryStateOfAnAppHasTheButtonsThatDealWithItAndNoOthers() throws {
        let restart = ["overview:restart=relaunch?", "apps:restart=relaunch?", "apps:remove=removeRule"]
        let expected: [WindowRig.Stage: [String]] = [
            .notRunning: ["apps:launch=launch", "apps:remove=removeRule"],
            .active: ["apps:remove=removeRule"],
            .coldStart: restart,
            // While the tool is at it there is nothing to click.
            .terminating: ["apps:remove=removeRule"],
            .reopening: ["apps:remove=removeRule"],
            .launching: ["apps:remove=removeRule"],
            .launchOverdue: ["apps:launch=launch", "apps:remove=removeRule"],
            .waitingQuit: ["overview:cancel=cancelRelaunch", "apps:cancel=cancelRelaunch", "apps:remove=removeRule"],
            // The app is not running: reopening it loses nothing and is not asked about.
            .awaitingUser: ["overview:reopen=relaunch", "overview:leave=cancelRelaunch",
                            "apps:reopen=relaunch", "apps:leave=cancelRelaunch", "apps:remove=removeRule"],
            .paused: ["overview:restart=relaunch?", "overview:resume=resume",
                      "apps:restart=relaunch?", "apps:resume=resume", "apps:remove=removeRule"],
            .activePlusWrong: restart,
            // Instances somebody started in their own way are left alone; a start makes one of the tool's own.
            .onlyExternal: ["apps:launch=launch", "apps:remove=removeRule"],
            .staleNoRule: ["overview:restart=relaunch?", "apps:restart=relaunch?", "apps:add=addApp"],
            // With protection off no rule has a zone: nothing is offered that promises one.
            .protectionOffNotRunning: ["apps:remove=removeRule"],
            .protectionOffRunning: restart,
        ]
        for stage in WindowRig.Stage.allCases {
            let rig = try WindowRig.at(stage)
            XCTAssertEqual(buttons(rig), expected[stage], stage.rawValue)
        }
    }

    // MARK: What a click then does

    func testStartingFromTheWindowGivesTheAppItsZone() throws {
        let rig = try WindowRig.at(.notRunning)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).launch")
        rig.platform.advance(1)
        XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"])
        XCTAssertEqual(rig.ui.message?.tone, .good, rig.ui.message?.text ?? "")
    }

    func testARestartIsAskedAboutAndThenGivesTheAppItsZone() throws {
        for stage in [WindowRig.Stage.coldStart, .paused] {
            let rig = try WindowRig.at(stage)
            rig.ui.page = .apps
            rig.press("apps.row.\(word).restart")
            XCTAssertNotNil(rig.content.confirmation, stage.rawValue)
            XCTAssertEqual(rig.wordZones, [nil], "\(stage.rawValue): nothing is quit before the answer")
            rig.press("confirm.ok")
            rig.platform.advance(10)
            XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"], stage.rawValue)
            XCTAssertEqual(rig.ui.message?.tone, .good, rig.ui.message?.text ?? "")
        }
    }

    func testAQuestionThatIsCancelledQuitsNothing() throws {
        let rig = try WindowRig.at(.coldStart)
        rig.press("overview.attention.\(word).restart")
        rig.press("confirm.cancel")
        rig.platform.advance(10)
        XCTAssertEqual(rig.wordZones, [nil])
        XCTAssertTrue(rig.answers.isEmpty)
    }

    /// One instance in the right zone, one in the wrong one: the wrong one goes, the right one
    /// stays, and that is what was asked for.
    func testRestartingTheWrongOneOfTwoIsNotReportedAsAProblem() throws {
        let rig = try WindowRig.at(.activePlusWrong)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).restart")
        rig.press("confirm.ok")
        rig.platform.advance(10)
        XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"], "the wrong one is gone, the right one stayed")
        XCTAssertEqual(rig.ui.message?.tone, .good, rig.ui.message?.text ?? "")
        XCTAssertEqual(rig.answers.last?.code, CLIExit.ok)
    }

    func testAnAppThatLostItsZoneGetsTheRealOneBackByARestart() throws {
        for stage in [WindowRig.Stage.staleNoRule, .protectionOffRunning] {
            let rig = try WindowRig.at(stage)
            XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"], stage.rawValue)
            rig.ui.page = .apps
            rig.press("apps.row.\(word).restart")
            rig.press("confirm.ok")
            rig.platform.advance(10)
            XCTAssertEqual(rig.wordZones, [nil], "\(stage.rawValue): restarted without a zone")
        }
    }

    func testCancelStopsWaitingAndLeavesTheAppAlone() throws {
        let rig = try WindowRig.at(.waitingQuit)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).cancel")
        XCTAssertNil(rig.service.driver.state.intents[word])
        XCTAssertEqual(rig.wordZones, [nil], "it was never quit")
        XCTAssertEqual(rig.ui.message?.tone, .good)
    }

    func testAnAppTheToolQuitAndCouldNotReopenIsAQuestionWithTwoAnswers() throws {
        var rig = try WindowRig.at(.awaitingUser)
        XCTAssertEqual(rig.input.awaiting, [word], "the service says which apps wait for an answer")
        XCTAssertEqual(rig.wordZones, [])
        rig.press("overview.attention.\(word).reopen")
        XCTAssertNil(rig.content.confirmation, "nothing is running that could lose anything")
        rig.platform.advance(10)
        XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"])
        XCTAssertEqual(rig.input.awaiting, [])

        rig = try WindowRig.at(.awaitingUser)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).leave")
        rig.platform.advance(10)
        XCTAssertEqual(rig.wordZones, [], "it stays closed")
        XCTAssertEqual(rig.input.awaiting, [])
        XCTAssertEqual(rig.ui.message?.text, "Word stays closed; ZoneCloak will not reopen it.")
    }

    func testResumeTurnsAutomaticRestartsBackOn() throws {
        let rig = try WindowRig.at(.paused)
        XCTAssertTrue(rig.service.driver.state.guardState.paused.contains(word))
        rig.ui.page = .apps
        rig.press("apps.row.\(word).resume")
        XCTAssertFalse(rig.service.driver.state.guardState.paused.contains(word))
    }

    func testRemoveTakesTheRuleAway() throws {
        let rig = try WindowRig.at(.notRunning)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).remove")
        XCTAssertNil(rig.service.driver.config.rules[word])
        XCTAssertNotNil(rig.content.control("apps.add.\(word).add"), "and the app can be added again")
    }

    func testEachOptionOfTheTwoPopUpsSetsWhatItSays() throws {
        let rig = try WindowRig()
        XCTAssertEqual(rig.cli(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(rig.cli(.setRule(app: word, mode: "real", enforce: "auto")).exitCode, 0)
        rig.ui.page = .apps
        let base = "apps.row.\(word)"
        func rule() -> Rule? { rig.service.driver.config.rules[word] }
        XCTAssertEqual(rig.content.control(base + ".mode.follow")?.title, "Follow the target zone (Asia/Tokyo)")
        rig.press(base + ".mode.follow")
        XCTAssertEqual(rule(), Rule(mode: .follow, enforce: .auto))
        XCTAssertEqual(rig.content.control(base + ".enforce.ask")?.title, "Only say so")
        rig.press(base + ".enforce.ask")
        XCTAssertEqual(rule(), Rule(mode: .follow, enforce: .ask))
        XCTAssertEqual(rig.content.control(base + ".mode.real")?.title, "Keep the real zone (Asia/Shanghai)")
        rig.press(base + ".mode.real")
        XCTAssertEqual(rule(), Rule(mode: .real, enforce: .ask))
        XCTAssertEqual(rig.content.control(base + ".enforce.auto")?.title, "Restart it once")
        rig.press(base + ".enforce.auto")
        XCTAssertEqual(rule(), Rule(mode: .real, enforce: .auto))
        // A zone of its own, by way of the zone page.
        rig.press(base + ".mode.other")
        XCTAssertEqual(rig.ui.page, .zone)
        rig.press("zone.pick.Europe:Berlin")
        XCTAssertEqual(rule(), Rule(mode: .fixed("Europe/Berlin"), enforce: .auto))
        XCTAssertEqual(rig.ui.page, .apps)
        XCTAssertEqual(rig.service.driver.config.manualZone, "Asia/Tokyo", "the target zone is not what was chosen")
    }

    func testRestartAllRestartsEveryAppThatNeedsItAfterOneQuestion() throws {
        let rig = try WindowRig.managed()
        XCTAssertEqual(rig.cli(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        rig.platform.coldStart(word)
        XCTAssertNil(rig.content.control("overview.restartAll"), "one app has its own button")
        rig.platform.coldStart(chrome)
        XCTAssertEqual(rig.content.control("overview.restartAll")?.title, "Restart all that need it (2)")
        rig.press("overview.restartAll")
        let question = try XCTUnwrap(rig.content.confirmation)
        XCTAssertTrue(question.title.contains("Chrome") && question.title.contains("Word"), question.title)
        XCTAssertEqual(rig.platform.terminated.count, 0)
        rig.press("confirm.ok")
        rig.platform.advance(10)
        XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"])
        XCTAssertEqual(rig.platform.instances(chrome).map(\.env), [.readable(tz: "Asia/Tokyo", hasTZFILE: false)])
    }

    // MARK: Protection off

    /// With protection off no rule has a zone. A button "Start with this zone" under "Follow the
    /// target zone (Asia/Tokyo)" would start the app in the real zone.
    func testWithProtectionOffNothingPromisesAZone() throws {
        let rig = try WindowRig.at(.protectionOffNotRunning)
        rig.ui.page = .apps
        XCTAssertNil(rig.content.control("apps.row.\(word).launch"))
        let menu = MenuModel.build(rig.service.menuInput(), language: .en)
        XCTAssertFalse(menu.contains { $0.trailingCommand == .launch(word) }, "the menu does not offer it either")
        // The page says why, and has the switch.
        XCTAssertTrue(rig.text.contains("Protection is off"), rig.text)
        rig.press("apps.protection.on")
        XCTAssertTrue(rig.service.driver.config.enabled)
        XCTAssertNotNil(rig.content.control("apps.row.\(word).launch"))
        XCTAssertFalse(rig.text.contains("Protection is off"), rig.text)
    }

    func testAnAppThatKeptItsZoneAfterProtectionWentOffIsNotCalledUnmanaged() throws {
        let rig = try WindowRig.at(.protectionOffRunning)
        XCTAssertFalse(rig.text.contains("no longer managed"), rig.text)
        XCTAssertTrue(rig.text.contains("Protection is off, yet it still runs with the zone it was given"), rig.text)
        let other = try WindowRig.at(.staleNoRule)
        XCTAssertTrue(other.text.contains("no longer managed"), other.text)
    }

    // MARK: What the pages promise

    /// An app that was added in the window and is then started from the Dock runs in the real
    /// zone until it is restarted. The pages say so where they say what the tool does.
    func testThePagesSayThatOnlyStartsByTheToolCarryTheZone() throws {
        let rig = try WindowRig()
        rig.ui.page = .zone
        rig.press("zone.pick.Asia:Tokyo")
        rig.ui.page = .apps
        rig.press("apps.add.\(word).add")
        XCTAssertEqual(rig.service.driver.config.rules[word], Rule(mode: .follow, enforce: .ask), "the rule the window makes")
        rig.platform.coldStart(word)            // the Dock
        rig.platform.advance(300)
        XCTAssertEqual(rig.wordZones, [nil], "nothing restarts it by itself with that rule")
        rig.ui.page = .overview
        XCTAssertFalse(rig.text.contains("Managed apps are started with the target zone."), "not without saying by whom")
        for language in Language.allCases {
            let real = language == .zhHans ? "真实时区" : "real zone"
            for key in [StringKey.wSwitchOnDetail, .wAppsSub, .wRuleFootnote] {
                let text = Strings.text(key, language)
                XCTAssertTrue(text.contains("ZoneCloak"), "\(key) \(language): who starts the app is said: \(text)")
                XCTAssertTrue(text.contains(real), "\(key) \(language): and what a start from elsewhere means: \(text)")
            }
        }
        for language in Language.allCases {
            XCTAssertTrue(Strings.text(.wZoneSub, language).contains("ZoneCloak"), "\(language)")
            // The page of the apps points at the choice that decides what happens to such a start.
            XCTAssertTrue(Strings.text(.wAppsSub, language).contains(Strings.text(.wEnforceTitle, language)), "\(language)")
        }
        // And the app is pointed out, with the button that puts it right.
        XCTAssertNotNil(rig.content.control("overview.attention.\(word).restart"))
    }

    // MARK: The self-check

    /// The app's runner answers a second request at once ("already running"). That answer is
    /// for whoever asked; the page stays with the check that is under way.
    func testASecondCheckDoesNotReplaceTheOneThatIsStillRunning() throws {
        let rig = try WindowRig()
        rig.host.doctorAnswers = false
        rig.ui.page = .check
        rig.press("check.run")
        XCTAssertEqual(rig.input.check, .running)
        rig.host.doctorAnswers = true
        rig.host.doctorReport = DoctorReport(toolVersion: "0.2.0", osVersion: "26.7.2", osBuild: "x", architecture: "arm64", sip: .enabled,
                                             aboveTested: false,
                                             checks: [DoctorCheck(.launchZone, .inconclusive, facts: ["self-check=already-running"])])
        let second = rig.cli(.doctor(session: false, browsers: false))      // the menu's item, or the command line
        XCTAssertTrue(second.output.contains("already-running"), "whoever asked is told: \(second.output)")
        XCTAssertEqual(rig.input.check, .running, "the first check has not come back")
        XCTAssertFalse(rig.text.contains("Some checks did not pass"), rig.text)
        XCTAssertEqual(rig.content.control("check.run")?.enabled, false)
    }

    // MARK: Quitting and restoring

    func testQuitAsksAndThenQuitsAndRestoresNothing() throws {
        let rig = try WindowRig.managed()
        rig.ui.page = .settings
        rig.press("settings.quit")
        XCTAssertEqual(rig.content.confirmation?.title, "Quit ZoneCloak?")
        XCTAssertEqual(rig.host.terminated, 0)
        rig.press("confirm.ok")
        XCTAssertEqual(rig.host.terminated, 1)
        XCTAssertTrue(rig.service.driver.config.enabled, "quitting is not restoring")
    }

    func testRestoreAsksAndThenSwitchesProtectionOffAndStaysOpen() throws {
        let rig = try WindowRig.managed()
        XCTAssertEqual(rig.cli(.setStartAtLogin(true)).exitCode, 0)
        rig.ui.page = .settings
        rig.press("settings.restore")
        XCTAssertEqual(rig.content.confirmation?.title, "Restore everything?")
        XCTAssertTrue(rig.service.driver.config.enabled)
        rig.press("confirm.ok")
        XCTAssertFalse(rig.service.driver.config.enabled)
        XCTAssertEqual(rig.input.loginItem, .off)
        XCTAssertEqual(rig.host.terminated, 0, "restoring is not quitting")
        XCTAssertNotNil(rig.service.driver.config.rules[word], "the rules are kept")
    }

    /// A quit that waits for a restart to finish takes seconds; the window says that it was taken.
    func testAQuitThatWaitsForARestartSaysSo() throws {
        let rig = try WindowRig.managed()
        rig.platform.quitDelay = 15
        rig.platform.coldStart(word)
        rig.ui.page = .apps
        rig.press("apps.row.\(word).restart")
        rig.press("confirm.ok")
        rig.ui.page = .settings
        rig.press("settings.quit")
        rig.press("confirm.ok")
        XCTAssertEqual(rig.host.terminated, 0, "it waits for the restart")
        XCTAssertEqual(rig.ui.message?.text, "ZoneCloak is quitting…")
        XCTAssertEqual(rig.ui.message?.tone, .busy)
        rig.platform.advance(40)
        XCTAssertEqual(rig.host.terminated, 1)
        XCTAssertEqual(rig.wordZones, ["Asia/Tokyo"], "the restart was finished first")
    }

    // MARK: Where things lead

    func testTheOverviewsButtonsLeadWhereTheySay() throws {
        let rig = try WindowRig.managed()
        rig.press("overview.zone.change")
        XCTAssertEqual(rig.ui.page, .zone)
        rig.ui.page = .overview
        rig.press("overview.apps.manage")
        XCTAssertEqual(rig.ui.page, .apps)
    }

    // MARK: What the service tells the window

    func testAppsWithARuleAreShownWithWhereTheyAreAlsoWhenTheyDoNotRun() throws {
        let rig = try WindowRig.at(.notRunning)
        // The engine's picture of the world need not include an app that is not running.
        rig.platform.pathsLeftOut = [word]
        rig.service.driver.refresh()
        XCTAssertNil(rig.service.driver.world.appPaths[word])
        XCTAssertEqual(rig.input.appPaths[word], rig.platform.installed[word], "its icon and name still have a place to come from")
        XCTAssertNotNil(rig.input.appPaths[word])
    }

    func testAnAppThatWouldNotQuitWhenAskedIsShownAsNoLongerRestartedByItself() throws {
        let rig = try WindowRig.managed(enforce: "auto")
        XCTAssertEqual(rig.input.autoState, [word: .on])
        rig.platform.refusesQuit = [word]
        rig.platform.coldStart(word)
        rig.platform.advance(30)
        XCTAssertEqual(rig.input.autoState, [word: .demoted])
        rig.ui.page = .apps
        XCTAssertTrue(rig.text.contains("Asking it to quit did not work last time"), rig.text)
    }

    // MARK: Answers in the window's own words

    func testChangesAreAnsweredInTheWordsOfThePage() throws {
        let rig = try WindowRig()
        rig.ui.page = .zone
        rig.press("zone.pick.Asia:Tokyo")
        rig.ui.page = .apps
        rig.press("apps.add.\(word).add")
        XCTAssertEqual(rig.ui.message?.text, "Word: Follow the target zone (Asia/Tokyo); when started outside ZoneCloak: Only say so")
        rig.press("apps.row.\(word).enforce.auto")
        XCTAssertEqual(rig.ui.message?.text, "Word: Follow the target zone (Asia/Tokyo); when started outside ZoneCloak: Restart it once")
        rig.press("apps.row.\(word).mode.real")
        XCTAssertEqual(rig.ui.message?.text, "Word: Keep the real zone (Asia/Shanghai); when started outside ZoneCloak: Restart it once")
        rig.ui.page = .overview
        rig.press("overview.enabled")
        XCTAssertEqual(rig.ui.message?.text, "Protection is off")
        rig.press("overview.enabled")
        XCTAssertEqual(rig.ui.message?.text, "Protection is on")
        // The command line keeps its own words.
        XCTAssertEqual(rig.cli(.setEnabled(false)).output, "Off")
        XCTAssertEqual(rig.cli(.setRule(app: word, mode: "follow", enforce: "ask")).output, "rule: Word → follow (ask)")
    }
}
