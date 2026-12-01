import XCTest
@testable import ZCCore

/// The pages of the window as `WindowModel` builds them.
final class WindowModelTests: XCTestCase {
    private let chrome = WindowSamples.chrome
    private let safari = WindowSamples.safari
    private let firefox = WindowSamples.firefox

    private func content(_ sample: String, _ page: WindowPage? = nil, _ language: Language = .en,
                         file: StaticString = #filePath, line: UInt = #line) -> WindowContent {
        guard let made = WindowSamples.content(sample, page: page, language: language) else {
            XCTFail("no sample \(sample)", file: file, line: line)
            return WindowContent(page: .overview, navigation: [], heading: "", sections: [])
        }
        return made
    }

    private func text(_ content: WindowContent) -> String { content.render().joined(separator: "\n") }

    private func row(_ content: WindowContent, _ id: String) -> WindowRow? {
        content.sections.flatMap(\.rows).first { $0.id == id }
    }

    private func app(_ content: WindowContent, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> AppItem? {
        guard case .app(let item)? = row(content, id) else {
            XCTFail("no app row \(id)", file: file, line: line)
            return nil
        }
        return item
    }

    // MARK: What holds for every page in every state

    func testEverySampleBuildsOnEveryPageInBothLanguages() {
        XCTAssertEqual(Set(WindowSamples.names).count, WindowSamples.names.count)
        for name in WindowSamples.names {
            XCTAssertNotNil(WindowSamples.sample(name), name)
            for language in Language.allCases {
                for page in WindowPage.allCases {
                    let made = content(name, page, language)
                    let where_ = "\(name) \(page) \(language)"
                    XCTAssertEqual(made.page, page, where_)
                    XCTAssertEqual(made.navigation.map(\.page), WindowPage.allCases, where_)
                    XCTAssertEqual(made.navigation.filter(\.selected).map(\.page), [page], where_)
                    XCTAssertFalse(made.heading.isEmpty, where_)
                    XCTAssertFalse(made.sections.isEmpty, where_)

                    let controls = made.controls.map(\.id)
                    XCTAssertEqual(Set(controls).count, controls.count, "\(where_): \(controls.sorted())")
                    for id in controls { XCTAssertTrue(CLIProtocol.isControlIdentifier(id), "\(where_): \(id)") }
                    for control in made.controls { XCTAssertFalse(control.title.isEmpty, "\(where_): \(control.id)") }
                    let rows = made.sections.flatMap(\.rows).map(\.id) + made.sections.map(\.id) + made.banners.map(\.id)
                    XCTAssertEqual(Set(rows).count, rows.count, "\(where_): the views tell rows apart by these")

                    // Nobody is sent to a terminal from the window.
                    let all = text(made)
                    XCTAssertFalse(all.contains("zonecloak "), "\(where_): \(all)")
                    XCTAssertFalse(all.contains(" --"), "\(where_): \(all)")
                    // No placeholder is left unfilled (a search field is written in braces by the text form).
                    let unfilled = all.split(separator: "\n").filter { $0.contains("{") && !$0.hasPrefix("{") }
                    XCTAssertEqual(unfilled, [], where_)
                }
            }
        }
        XCTAssertNil(WindowSamples.sample("no such sample"))
    }

    func testNothingAboutThePagesIsLeftInTheOtherLanguage() {
        // The Chinese pages: every heading, title and button has Chinese in it, or is a name.
        let allowed: Set<String> = ["ZoneCloak", "Google Chrome", "Microsoft Edge", "Firefox", "Safari", "Microsoft Word", "Slack",
                                    "Notes", "Mail", "ChatGPT", "Terminal"]
        for name in ["fresh", "configured", "needsRestart", "checkPassed", "loginNeedsApproval"] {
            for page in WindowPage.allCases {
                let made = content(name, page, .zhHans)
                for control in made.controls where !control.id.hasPrefix("zone.pick.") && !control.id.hasPrefix("apps.add.") {
                    let hasChinese = control.title.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
                    XCTAssertTrue(hasChinese || allowed.contains(control.title), "\(name) \(page): \(control.id) = \(control.title)")
                }
            }
        }
    }

    // MARK: Overview

    func testAFreshToolShowsTheFirstStepsAndNothingTwice() {
        let made = content("fresh")
        XCTAssertEqual(made.sections.map(\.id), ["overview.status", "overview.steps"])
        XCTAssertEqual(made.navigation.first?.badge, nil, "nothing is waiting: the steps are not an alarm")
        XCTAssertEqual(made.control("overview.steps.zone.go")?.action, .go(.zone))
        XCTAssertEqual(made.control("overview.steps.apps.go")?.action, .go(.apps))
        XCTAssertEqual(made.control("overview.steps.login.on")?.action, .setStartAtLogin(true))
        XCTAssertEqual(made.control("overview.steps.check.go")?.action, .go(.check))
        XCTAssertEqual(made.control("overview.zone.change")?.title, "Choose…")
        XCTAssertNil(made.control("overview.attention.login.on"), "starting at login is one of the steps here")
        XCTAssertTrue(text(made).contains("Not chosen yet"))
        XCTAssertEqual(made.control("overview.enabled")?.action, .setEnabled(false))
    }

    func testAStepThatIsDoneHasNoButton() throws {
        var sample = try XCTUnwrap(WindowSamples.sample("fresh"))
        sample.input.menu.zoneChosen = true
        sample.input.loginItem = .needsApproval
        sample.input.check = .finished(DoctorReport(toolVersion: "0.2.0", osVersion: "27.0.1", osBuild: "x", architecture: "arm64",
                                                    sip: .enabled, aboveTested: false, checks: []))
        let made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertNil(made.control("overview.steps.zone.go"))
        XCTAssertNil(made.control("overview.steps.check.go"))
        XCTAssertNotNil(made.control("overview.steps.apps.go"))
        XCTAssertEqual(made.control("overview.steps.login.settings")?.action, .openLoginItemsSettings,
                       "a login item that waits for approval is dealt with in System Settings")
        let lines = made.render()
        XCTAssertTrue(lines.contains("[Done] Choose the target zone"))
        XCTAssertTrue(lines.contains("[Done] Run the self-check once"))
    }

    func testOnceAZoneAndAnAppAreThereTheStepsGoAndTheLoginItemIsAskedForByItself() throws {
        var sample = try XCTUnwrap(WindowSamples.sample("configured"))
        XCTAssertFalse(content("configured").sections.contains { $0.id == "overview.steps" })
        XCTAssertFalse(content("configured").sections.contains { $0.id == "overview.attention" }, "nothing to do: no such section")
        sample.input.loginItem = .off
        var made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertEqual(made.control("overview.attention.login.on")?.action, .setStartAtLogin(true))
        XCTAssertEqual(made.navigation.first?.badge, "1")
        sample.input.loginItem = .needsApproval
        made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertEqual(made.control("overview.attention.login.settings")?.action, .openLoginItemsSettings)
        XCTAssertNil(made.control("overview.attention.login.on"))
    }

    func testEveryThingThatNeedsDoingHasItsButton() {
        let restart = content("needsRestart")
        XCTAssertEqual(restart.control("overview.attention.\(chrome).restart")?.action, .relaunch(chrome))
        XCTAssertEqual(restart.control("overview.attention.\(WindowSamples.slack).restart")?.action, .relaunch(WindowSamples.slack))
        XCTAssertEqual(restart.control("overview.restartAll")?.action, .relaunchAll)
        XCTAssertEqual(restart.control("overview.restartAll")?.title, "Restart all that need it (2)")
        XCTAssertEqual(restart.navigation.first?.badge, "2")
        XCTAssertNil(content("confirm").control("overview.restartAll"), "one app: its own button is enough")

        let waiting = content("waitingQuit")
        XCTAssertEqual(waiting.control("overview.attention.\(chrome).cancel")?.action, .cancelRelaunch(chrome))
        XCTAssertNil(waiting.control("overview.attention.\(chrome).restart"))

        let paused = content("paused", .overview)
        XCTAssertEqual(paused.control("overview.attention.\(chrome).resume")?.action, .resume(chrome))
        XCTAssertEqual(paused.control("overview.attention.\(chrome).restart")?.action, .relaunch(chrome))
        XCTAssertEqual(paused.control("overview.attention.\(WindowSamples.edge).restart")?.action, .relaunch(WindowSamples.edge),
                       "one instance is right and another is not: the restart is about that other one")
    }

    func testAnAppTheToolQuitAndNeverReopenedIsAQuestionNotARestart() {
        let made = content("question")
        XCTAssertEqual(made.control("overview.attention.\(chrome).reopen")?.action, .relaunch(chrome))
        XCTAssertEqual(made.control("overview.attention.\(chrome).leave")?.action, .cancelRelaunch(chrome))
        XCTAssertNil(made.control("overview.attention.\(chrome).restart"), "it is not running: there is nothing to restart")
        XCTAssertTrue(text(made).contains("ZoneCloak quit Google Chrome and has not reopened it"))
        XCTAssertEqual(app(made, "overview.apps.\(chrome)")?.status, "quit by ZoneCloak, not reopened yet")
        let page = content("question", .apps)
        XCTAssertEqual(app(page, "apps.row.\(chrome)")?.actions.map(\.id),
                       ["apps.row.\(chrome).reopen", "apps.row.\(chrome).leave", "apps.row.\(chrome).remove"])
    }

    func testAZoneThatIsItsOwnOffsetIsWrittenOnce() throws {
        // A Mac set to universal time (every hosted runner is): "UTC · UTC" says nothing twice.
        var sample = try XCTUnwrap(WindowSamples.sample("configured"))
        sample.input.systemZone = "UTC"
        var made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(made.render().contains("This Mac's zone: UTC"), made.render().joined(separator: "\n"))
        sample.input.systemZone = "Asia/Shanghai"
        made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(made.render().contains("This Mac's zone: Asia/Shanghai · UTC+8"))
    }

    func testTheSwitchSaysWhatItIsAndWhatAClickDoes() {
        XCTAssertEqual(content("off").control("overview.enabled")?.action, .setEnabled(true))
        XCTAssertTrue(text(content("off")).contains("(off) Protection is off"))
        XCTAssertTrue(text(content("configured", nil, .zhHans)).contains("(on) 保护已开启"))
    }

    func testNoticesAndAWrongPlaceAreSaidAboveTheOverview() {
        let made = content("notices")
        XCTAssertEqual(made.banners.map(\.id), ["banner.location", "banner.notice.0", "banner.limits"])
        XCTAssertTrue(made.banners[0].text.contains("Applications folder"))
        XCTAssertEqual(content("notices", .apps).banners, [], "the overview is where they are said")
        XCTAssertEqual(content("configured").banners.map(\.id), ["banner.limits"])
    }

    /// What version 0.2 cannot do is said on every overview, with the check of what to do
    /// meanwhile one click away.
    func testTheLimitsOfThisVersionAreSaidOnTheOverview() throws {
        for language in Language.allCases {
            let made = content("configured", nil, language)
            let banner = try XCTUnwrap(made.banners.first { $0.id == "banner.limits" })
            XCTAssertEqual(banner.tone, .attention)
            XCTAssertEqual(banner.text, Strings.text(.wLimitsBanner, language))
            XCTAssertEqual(made.control("banner.limits.check")?.action, .runEnvironmentCheck)
        }
        XCTAssertTrue(Strings.text(.wLimitsBanner, .en).contains("an app can tell that its zone was changed"))
        XCTAssertTrue(Strings.text(.wLimitsBanner, .zhHans).contains("应用自己也能看出时区被改过"))
    }

    // MARK: Apps

    func testWhatAStateOfAnAppCallsForIsWhatItsRowOffers() throws {
        let sample = try XCTUnwrap(WindowSamples.sample("configured"))
        func buttons(_ status: AppStatus, pending: Int = 0) -> [String] {
            var input = sample.input
            input.menu.rows = [AppRow(bundleID: chrome, status: status, pendingInstances: pending, target: "Asia/Tokyo")]
            input.rules = [chrome: Rule(mode: .follow)]
            var ui = sample.ui
            ui.page = .apps
            let made = WindowModel.build(input, candidates: sample.candidates, zones: WindowSamples.zones, ui: ui, language: .en)
            return (app(made, "apps.row.\(chrome)")?.actions ?? []).map { "\($0.title)=\($0.action)" }
        }
        let remove = "Remove=removeRule(\"\(chrome)\")"
        XCTAssertEqual(buttons(.notRunning), ["Start with this zone=launch(\"\(chrome)\")", remove])
        XCTAssertEqual(buttons(.active(.verified)), [remove])
        XCTAssertEqual(buttons(.active(.injected), pending: 1), ["Restart=relaunch(\"\(chrome)\")", remove])
        XCTAssertEqual(buttons(.needsRelaunch), ["Restart=relaunch(\"\(chrome)\")", remove])
        XCTAssertEqual(buttons(.paused), ["Restart=relaunch(\"\(chrome)\")", "Resume=resume(\"\(chrome)\")", remove])
        XCTAssertEqual(buttons(.waitingQuit), ["Cancel=cancelRelaunch(\"\(chrome)\")", remove])
        XCTAssertEqual(buttons(.relaunching), [remove])
        XCTAssertEqual(buttons(.ineffective), [remove])
    }

    func testTheRuleOfAnAppIsShownAndCanBeChangedInItsRow() throws {
        let made = content("configured", .apps)
        let chromeRow = try XCTUnwrap(app(made, "apps.row.\(chrome)"))
        XCTAssertEqual(chromeRow.mode?.selected, "apps.row.\(chrome).mode.follow")
        XCTAssertEqual(chromeRow.mode?.options.map(\.title),
                       ["Follow the target zone (Asia/Tokyo)", "Keep the real zone (Asia/Shanghai)", "Always another zone…"])
        XCTAssertEqual(made.control("apps.row.\(chrome).mode.real")?.action, .setMode(chrome, "real"))
        XCTAssertEqual(made.control("apps.row.\(chrome).mode.other")?.action, .chooseFixedZone(chrome))
        XCTAssertEqual(made.control("apps.row.\(chrome).enforce.auto")?.action, .setEnforce(chrome, auto: true))
        XCTAssertEqual(chromeRow.enforce?.selected, "apps.row.\(chrome).enforce.ask")

        let firefoxRow = try XCTUnwrap(app(made, "apps.row.\(firefox)"))
        XCTAssertEqual(firefoxRow.mode?.selected, "apps.row.\(firefox).mode.fixed")
        XCTAssertEqual(made.control("apps.row.\(firefox).mode.fixed")?.title, "Always Europe/Berlin · UTC+1")
        XCTAssertEqual(made.control("apps.row.\(firefox).mode.fixed")?.action, .setMode(firefox, "Europe/Berlin"))
        XCTAssertEqual(try XCTUnwrap(app(made, "apps.row.\(WindowSamples.word)")).mode?.selected, "apps.row.\(WindowSamples.word).mode.real")
        XCTAssertEqual(try XCTUnwrap(app(made, "apps.row.\(safari)")).enforce?.selected, "apps.row.\(safari).enforce.auto")
        XCTAssertNil(try XCTUnwrap(app(made, "apps.row.\(safari)")).enforceNote, "in force: nothing to explain")
    }

    func testAutomaticRestartsThatAreNotInForceSayWhy() throws {
        let made = content("paused")
        XCTAssertTrue(try XCTUnwrap(app(made, "apps.row.\(safari)")?.enforceNote).contains("newer than what was tested"))
        XCTAssertTrue(try XCTUnwrap(app(made, "apps.row.\(WindowSamples.edge)")?.enforceNote).contains("did not work last time"))
        XCTAssertNil(app(made, "apps.row.\(chrome)")?.enforceNote, "its rule only says so anyway")
    }

    func testAppsAreOfferedForARuleWithoutThoseThatHaveOneOrCannot() throws {
        let made = content("configured", .apps)
        let offered = made.sections.first { $0.id == "apps.add" }?.rows.compactMap { row -> String? in
            if case .app(let item) = row { return item.name } else { return nil }
        }
        XCTAssertEqual(offered, ["Microsoft Edge", "Slack", "ChatGPT", "Mail", "Notes", "Terminal", "微信"],
                       "no Finder, not the tool itself, nothing that has a rule")
        XCTAssertEqual(made.control("apps.add.\(WindowSamples.edge).add")?.action, .addApp(WindowSamples.edge))
        XCTAssertEqual(made.control("apps.other")?.action, .pickOtherApp)

        var sample = try XCTUnwrap(WindowSamples.sample("fresh"))
        sample.ui.page = .apps
        var page = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(text(page).contains("3 more; type a name to find them."), "eleven can be managed, eight are listed")
        XCTAssertTrue(text(page).contains("No managed apps yet."))
        sample.ui.appQuery = "wechat"
        page = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertNotNil(page.control("apps.add.com.tencent.xinWeChat.add"))
        XCTAssertNil(page.control("apps.add.\(chrome).add"))
        sample.ui.appQuery = "no such app"
        page = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(text(page).contains("No app matches."))
        XCTAssertNotNil(page.control("apps.other"))
    }

    func testAnAppWhoseRuleWasRemovedWhileItRanCanStillBeRestarted() throws {
        var sample = try XCTUnwrap(WindowSamples.sample("configured"))
        sample.input.rules[chrome] = nil
        sample.input.menu.rows[0] = AppRow(bundleID: chrome, status: .stale)
        sample.ui.page = .apps
        let made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        let item = try XCTUnwrap(app(made, "apps.row.\(chrome)"))
        XCTAssertNil(item.mode)
        XCTAssertEqual(item.actions.map(\.action), [.relaunch(chrome)])
        XCTAssertNotNil(made.control("apps.add.\(chrome).add"), "and it can be given a rule again")
    }

    // MARK: Zone

    func testTheZonePageOffersCommonZonesAndMarksTheOneInForce() {
        let made = content("configured", .zone)
        XCTAssertEqual(made.control("zone.pick.Asia:Tokyo")?.action, .setZone("Asia/Tokyo"))
        guard case .zone(let tokyo)? = row(made, "zone.pick.Asia:Tokyo"), case .zone(let berlin)? = row(made, "zone.pick.Europe:Berlin") else {
            return XCTFail("no zone rows")
        }
        XCTAssertTrue(tokyo.selected)
        XCTAssertFalse(berlin.selected)
        XCTAssertEqual(tokyo.detail, "Asia/Tokyo · UTC+9")
        XCTAssertEqual(content("configured", .zone, .zhHans).control("zone.pick.Asia:Tokyo")?.title, "东京")
        guard case .zone(let none)? = row(content("fresh", .zone), "zone.pick.Asia:Shanghai") else { return XCTFail("no zone rows") }
        XCTAssertFalse(none.selected, "nothing is chosen yet, although this Mac's zone is what is used")
    }

    func testSearchingFindsPlacesAndZonesTypedInFull() throws {
        let found = content("zoneSearch")
        XCTAssertEqual(found.control("zone.pick.America:Toronto")?.title, "Toronto")
        XCTAssertNil(found.control("zone.pick.Europe:Berlin"))
        var sample = try XCTUnwrap(WindowSamples.sample("zoneSearch"))
        sample.ui.zoneQuery = "Europe/Kyiv"
        var made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertEqual(made.control("zone.pick.Europe:Kyiv")?.action, .setZone("Europe/Kyiv"))
        sample.ui.zoneQuery = "Europe/Kiev"
        made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertEqual(made.control("zone.pick.Europe:Kyiv")?.action, .setZone("Europe/Kyiv"), "an older name of a zone this Mac has")
        sample.ui.zoneQuery = "atlantis"
        made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(text(made).contains("Nothing found for “atlantis”."))
        sample.ui.zoneQuery = "东京"
        made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertEqual(made.control("zone.pick.Asia:Tokyo")?.title, "东京", "a hit is shown as it was typed")
    }

    func testWhileTheZoneOfOneAppIsChosenAClickSetsThatAppsRule() {
        let made = content("pickingZone")
        XCTAssertEqual(made.banners.map(\.id), ["banner.picking"])
        XCTAssertTrue(made.banners[0].text.contains("Firefox"))
        XCTAssertEqual(made.control("zone.cancel")?.action, .cancelChoosingZone)
        XCTAssertEqual(made.control("zone.pick.Asia:Tokyo")?.action, .setMode(firefox, "Asia/Tokyo"))
        guard case .zone(let berlin)? = row(made, "zone.pick.Europe:Berlin"), case .zone(let tokyo)? = row(made, "zone.pick.Asia:Tokyo") else {
            return XCTFail("no zone rows")
        }
        XCTAssertTrue(berlin.selected, "the zone the app is fixed to now")
        XCTAssertFalse(tokyo.selected, "not the target zone: this is about one app")
        XCTAssertNil(made.subheading)
        XCTAssertFalse(made.sections.contains { $0.id == "zone.current" })
    }

    // MARK: Self-check

    func testTheSelfCheckPageFollowsTheCheck() {
        let idle = content("configured", .check)
        XCTAssertEqual(idle.control("check.run")?.action, .runCheck)
        XCTAssertEqual(idle.control("check.run")?.enabled, true)
        XCTAssertEqual(idle.control("check.browsers")?.action, .setCheckOption(.browsers, true))
        XCTAssertEqual(idle.sections.map(\.id), ["check.env", "check.run"])

        let running = content("checkRunning")
        XCTAssertEqual(running.control("check.run")?.enabled, false)
        XCTAssertEqual(running.control("check.browsers")?.enabled, false)
        XCTAssertEqual(running.control("check.browsers")?.action, .setCheckOption(.browsers, false), "it was switched on")
        XCTAssertNotNil(row(running, "check.progress"))

        let passed = content("checkPassed")
        XCTAssertEqual(passed.sections.map(\.id), ["check.env", "check.run", "check.result", "check.report"])
        XCTAssertEqual(passed.control("check.copy")?.action, .copyReport)
        XCTAssertTrue(text(passed).contains("+ The core mechanism works on this Mac."))
        XCTAssertTrue(text(passed).contains("newer than the newest one tested (27.0.1)"))
        XCTAssertTrue(text(passed).contains("[PASS] Chrome: every channel of the verify page shows the target zone"))
        XCTAssertNil(row(passed, "check.progress"))

        let failed = content("checkFailed")
        let lines = failed.render()
        XCTAssertTrue(lines.contains("!! Some checks did not pass; see below."))
        XCTAssertTrue(lines.contains("[FAIL] web content process (WKWebView) follows the zone given at launch"))
        XCTAssertTrue(lines.contains("[INCONCLUSIVE] the environment of a process the tool started can be read back"))
        XCTAssertTrue(lines.contains("[SKIPPED] Firefox: every channel of the verify page shows the target zone"))
        XCTAssertTrue(lines.contains("  webkit=real"))
    }

    // MARK: The environment check

    func testTheEnvironmentCheckSitsAtTheTopOfTheCheckPage() throws {
        let idle = content("configured", .check)
        XCTAssertEqual(idle.sections.first?.id, "check.env")
        XCTAssertEqual(idle.control("check.env.run")?.action, .runEnvironmentCheck)
        XCTAssertEqual(idle.control("check.env.run")?.enabled, true)
        XCTAssertNil(idle.control("check.env.copy"), "nothing to copy before a check")

        let running = content("environmentRunning")
        XCTAssertEqual(running.control("check.env.run")?.enabled, false)
        XCTAssertNotNil(row(running, "check.env.progress"))
        XCTAssertEqual(content("environmentRunning", .overview).control("banner.limits.check")?.enabled, false)

        for language in Language.allCases {
            let found = content("environmentFound", nil, language)
            XCTAssertEqual(found.control("check.env.copy")?.action, .copyEnvironmentReport)
            guard case .note(let summary)? = row(found, "check.env.summary") else { return XCTFail("no summary") }
            XCTAssertEqual(summary.tone, .problem)
            let assessed = EnvironmentCheck.assess(WindowSamples.environmentFound, target: "Asia/Tokyo", language: language)
            let problems = assessed.filter { $0.verdict == .problem }.count
            let attention = assessed.filter { $0.verdict == .attention }.count
            XCTAssertEqual([problems, attention], [4, 4], "IPv6 twice, DNS and the city; the zone, Location Services, the switch, the name")
            XCTAssertEqual(summary.text, Strings.text(.wEnvFound, language, ["problems": String(problems), "attention": String(attention)]))
            for line in assessed {
                guard case .check(let shown)? = row(found, "check.env.\(line.id)") else { return XCTFail("no line \(line.id)") }
                XCTAssertEqual(shown.text, line.text)
                XCTAssertEqual(shown.detail, line.advice.map { "→ " + $0 })
                XCTAssertEqual(shown.markText, EnvironmentCheck.word(line.verdict, language))
                let marks: [EnvironmentVerdict: CheckLine.Mark] = [.good: .pass, .info: .info, .attention: .attention, .problem: .fail]
                XCTAssertEqual(shown.mark, marks[line.verdict])
            }
        }
        let clean = content("environmentClean")
        guard case .note(let summary)? = row(clean, "check.env.summary") else { return XCTFail("no summary") }
        XCTAssertEqual(summary.tone, .good)
        XCTAssertEqual(summary.text, Strings.text(.wEnvNothingFound, .en))

        var failed = try XCTUnwrap(WindowSamples.sample("configured"))
        failed.input.environment = .failed("no answer")
        failed.ui.page = .check
        let made = WindowModel.build(failed.input, candidates: [], zones: WindowSamples.zones, ui: failed.ui, language: .en)
        guard case .note(let why)? = row(made, "check.env.summary") else { return XCTFail("no summary") }
        XCTAssertEqual(why.tone, .problem)
        XCTAssertEqual(why.text, Strings.text(.wEnvUnavailable, .en, ["reason": "no answer"]))
    }

    func testTheEnvironmentCheckRunsFromTheOverviewAndShowsOnTheCheckPage() throws {
        let input = try XCTUnwrap(WindowSamples.sample("configured")).input
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .runEnvironmentCheck, input: input, language: .en), [.service(.environment(json: false))])
        XCTAssertEqual(ui.page, .check)
        // While one runs, the click only shows where its result will be.
        var running = input
        running.environment = .running
        var again = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&again, .runEnvironmentCheck, input: running, language: .en), [])
        XCTAssertEqual(again.page, .check)
        // The answer of the command is the page itself, not a message.
        var quiet = WindowUIState()
        WindowModel.received(&quiet, exitCode: CLIExit.ok, output: "ZoneCloak …", for: .environment(json: false))
        XCTAssertNil(quiet.message)
    }

    func testTheCopiedEnvironmentReportIsTheOneShownForAMoment() throws {
        let sample = try XCTUnwrap(WindowSamples.sample("environmentFound"))
        for language in Language.allCases {
            var ui = sample.ui
            let lines = EnvironmentCheck.assess(WindowSamples.environmentFound, target: "Asia/Tokyo", language: language)
            let report = EnvironmentCheck.render(lines, version: sample.input.version, os: WindowSamples.environmentFound.os, language: language)
            XCTAssertEqual(WindowModel.reduce(&ui, .copyEnvironmentReport, input: sample.input, language: language), [.copyTransient(report)])
            XCTAssertEqual(ui.message?.text, Strings.text(.wReportCopied, language))
        }
        var ui = WindowUIState()
        let none = try XCTUnwrap(WindowSamples.sample("configured")).input
        XCTAssertEqual(WindowModel.reduce(&ui, .copyEnvironmentReport, input: none, language: .en), [])
    }

    func testWhatIsShownAsTheReportIsWhatIsCopied() throws {
        let sample = try XCTUnwrap(WindowSamples.sample("checkPassed"))
        guard case .finished(let report) = sample.input.check else { return XCTFail("no report") }
        for language in Language.allCases {
            guard case .text(let shown)? = row(content("checkPassed", nil, language), "check.report.text") else { return XCTFail("no text") }
            XCTAssertEqual(shown.text, report.render(language))
            var ui = sample.ui
            // A report goes onto the clipboard for a moment only.
            XCTAssertEqual(WindowModel.reduce(&ui, .copyReport, input: sample.input, language: language),
                           [.copyTransient(report.render(language))])
        }
    }

    func testACheckThatCouldNotRunSaysSo() throws {
        var sample = try XCTUnwrap(WindowSamples.sample("checkRunning"))
        sample.input.check = .failed("the self-check cannot run right now")
        let made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertTrue(text(made).contains("!! The self-check did not finish: the self-check cannot run right now"))
        XCTAssertEqual(made.control("check.run")?.enabled, true)
        XCTAssertNil(made.control("check.copy"))
    }

    // MARK: Settings

    func testTheLoginItemIsShownAsTheSystemHasIt() throws {
        XCTAssertEqual(content("configured", .settings).control("settings.login")?.action, .setStartAtLogin(false))
        XCTAssertEqual(content("fresh", .settings).control("settings.login")?.action, .setStartAtLogin(true))
        let waiting = content("loginNeedsApproval")
        XCTAssertEqual(waiting.control("settings.login")?.action, .setStartAtLogin(false), "it is registered: a click takes it back")
        XCTAssertEqual(waiting.control("settings.login.settings")?.action, .openLoginItemsSettings)
        XCTAssertNil(content("configured", .settings).control("settings.login.settings"))
        XCTAssertEqual(content("configured", .settings).control("settings.releases")?.action, .openURL("https://example.com/zonecloak/releases"))
        var sample = try XCTUnwrap(WindowSamples.sample("configured"))
        sample.input.releasesURL = nil
        sample.ui.page = .settings
        let made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: sample.ui, language: .en)
        XCTAssertNil(made.control("settings.releases"), "a build that does not say where it is published offers no link")
        XCTAssertTrue(text(made).contains("Version: 0.2.0"))
    }

    func testTheReleasesPageIsNamedOnlyByAPlainRepositoryName() {
        XCTAssertEqual(WindowModel.releasesAddress(repository: "example/zonecloak"), "https://github.com/example/zonecloak/releases")
        XCTAssertEqual(WindowModel.releasesAddress(repository: "Some-One_1/repo.name"), "https://github.com/Some-One_1/repo.name/releases")
        for bad in ["", "zonecloak", "a/b/c", "/zonecloak", "example/", "example/zone cloak", "example/zonecloak?x=1", "example/../x",
                    "example/zonecloak#frag", "https://evil.example/x", "example/zonecloak\n", "exämple/zonecloak", "@REPO@"] {
            XCTAssertNil(WindowModel.releasesAddress(repository: bad), bad)
        }
        XCTAssertNil(WindowModel.releasesAddress(repository: nil))
    }

    // MARK: Questions and messages

    func testAQuestionCoversThePage() {
        let made = content("confirm")
        XCTAssertEqual(made.controls.map(\.id), ["confirm.ok", "confirm.cancel"])
        XCTAssertEqual(made.confirmation?.title, "Restart Google Chrome?")
        XCTAssertEqual(made.control("confirm.ok")?.action, .confirm)
        XCTAssertEqual(made.control("confirm.cancel")?.action, .dismissConfirmation)
        XCTAssertNil(content("needsRestart").confirmation)
    }

    func testWhatWasAnsweredIsShownAtTheBottomUntilDismissed() {
        let made = content("longNames")
        XCTAssertEqual(made.message?.tone, .problem)
        XCTAssertEqual(made.control("message.dismiss")?.action, .dismissMessage)
        XCTAssertNil(content("configured").message)
    }

    /// Not a check: prints every sample as text to the directory named by ZC_WINDOW_DUMP, to read them.
    func testWriteDumps() throws {
        guard let directory = ProcessInfo.processInfo.environment["ZC_WINDOW_DUMP"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for language in Language.allCases {
            var out = ""
            for name in WindowSamples.names {
                guard let made = WindowSamples.sample(name) else { continue }
                let pages = ["fresh", "configured"].contains(name) ? WindowPage.allCases : [made.ui.page]
                for page in pages {
                    out += "\n\n################ \(name) / \(page)\n" + text(content(name, page, language))
                }
            }
            try Data(out.utf8).write(to: url.appendingPathComponent("window-\(language.rawValue).txt"))
        }
    }
}
