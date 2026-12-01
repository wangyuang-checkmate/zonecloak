import XCTest
@testable import ZCCore

/// What the pages make of each state of an app, state by state. The inputs are written out by
/// hand so that states the engine reaches rarely are covered like the common ones.
final class WindowModelTableTests: XCTestCase {
    private let zones = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin"])

    private func input(rows: [AppRow], rules: [BundleID] = [], awaiting: Set<BundleID> = [], enabled: Bool = true,
                       check: CheckState = .never) -> WindowInput {
        var names: [BundleID: String] = [:]
        for row in rows { names[row.bundleID] = row.bundleID.split(separator: ".").last.map(String.init) ?? row.bundleID }
        var made: [BundleID: Rule] = [:]
        for app in rules { made[app] = Rule(mode: .follow, enforce: .ask) }
        let menu = MenuInput(enabled: enabled, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false, rows: rows,
                             appNames: names, features: .standard, startAtLogin: true, zoneChosen: true, awaiting: awaiting)
        return WindowInput(menu: menu, systemZone: "Asia/Shanghai", rules: made, awaiting: awaiting, loginItem: .on, check: check,
                           version: "0.2.0", now: 1_800_000_000)
    }

    private func build(_ input: WindowInput, _ page: WindowPage, pending: WindowAction? = nil) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        ui.pending = pending
        return WindowModel.build(input, candidates: [], zones: zones, ui: ui, language: .en)
    }

    private func appRow(_ content: WindowContent, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> AppItem? {
        for case .app(let item) in content.sections.flatMap(\.rows) where item.id == id { return item }
        XCTFail("no app row \(id) in \(content.render())", file: file, line: line)
        return nil
    }

    private let everyStatus: [(name: String, row: AppRow)] = [
        ("notRunning", AppRow(bundleID: "test.a.Not", status: .notRunning)),
        ("active", AppRow(bundleID: "test.a.Active", status: .active(.injected))),
        ("activeAndMore", AppRow(bundleID: "test.a.More", status: .active(.injected), pendingInstances: 1)),
        ("ineffective", AppRow(bundleID: "test.a.Ineffective", status: .ineffective)),
        ("needsRelaunch", AppRow(bundleID: "test.a.Needs", status: .needsRelaunch)),
        ("waitingQuit", AppRow(bundleID: "test.a.Waiting", status: .waitingQuit)),
        ("relaunching", AppRow(bundleID: "test.a.Relaunching", status: .relaunching)),
        ("paused", AppRow(bundleID: "test.a.Paused", status: .paused)),
        ("stale", AppRow(bundleID: "test.a.Stale", status: .stale)),
        ("unmanaged", AppRow(bundleID: "test.a.Unmanaged", status: .unmanaged)),
    ]

    func testTheColourOfARowSaysHowTheAppStands() throws {
        let expected: [String: Tone] = [
            "notRunning": .neutral, "active": .good, "activeAndMore": .attention, "ineffective": .problem, "needsRelaunch": .attention,
            "waitingQuit": .busy, "relaunching": .busy, "paused": .attention, "stale": .attention, "unmanaged": .neutral,
        ]
        let rows = everyStatus.map(\.row)
        let made = build(input(rows: rows, rules: rows.map(\.bundleID)), .apps)
        for (name, row) in everyStatus {
            XCTAssertEqual(appRow(made, "apps.row.\(row.bundleID)")?.tone, expected[name], name)
        }
        // An app that waits for an answer wants attention, whatever the engine calls its row.
        let asked = build(input(rows: [rows[4]], rules: [rows[4].bundleID], awaiting: [rows[4].bundleID]), .apps)
        XCTAssertEqual(appRow(asked, "apps.row.\(rows[4].bundleID)")?.tone, .attention)
    }

    func testTheNoteUnderARowIsTheOneForItsState() throws {
        func t(_ key: StringKey) -> String { Strings.text(key, .en) }
        let expected: [String: String?] = [
            "notRunning": nil, "active": t(.wEvidenceInjected), "activeAndMore": t(.wEvidenceInjected), "ineffective": t(.wIneffectiveText),
            "needsRelaunch": t(.wNeedsRestartText), "waitingQuit": t(.wWaitingText), "relaunching": nil, "paused": t(.wPausedText),
            // With its rule still there an app can only be stale because protection is off.
            "stale": t(.wStaleOffText), "unmanaged": nil,
        ]
        let rows = everyStatus.map(\.row)
        let made = build(input(rows: rows, rules: rows.map(\.bundleID)), .apps)
        for (name, row) in everyStatus {
            XCTAssertEqual(appRow(made, "apps.row.\(row.bundleID)")?.detail, expected[name] ?? nil, name)
        }
        let texts = Set(expected.values.compactMap { $0 })
        XCTAssertEqual(texts.count, 6, "no two states share a sentence")
        // Without a rule it is the rule that went.
        let gone = build(input(rows: [everyStatus[8].row]), .apps)
        XCTAssertEqual(appRow(gone, "apps.row.test.a.Stale")?.detail, t(.wStaleText))
    }

    /// The words after "active" are explained where they stand.
    func testEachKindOfEvidenceIsExplainedUnderTheRow() throws {
        let kinds: [(Evidence, StringKey)] = [(.verified, .wEvidenceVerified), (.injected, .wEvidenceInjected),
                                              (.presumed, .wEvidencePresumed), (.native, .wEvidenceNative)]
        var seen = Set<String>()
        for (evidence, key) in kinds {
            let made = build(input(rows: [AppRow(bundleID: "test.a.App", status: .active(evidence))], rules: ["test.a.App"]), .apps)
            let detail = try XCTUnwrap(appRow(made, "apps.row.test.a.App")?.detail)
            XCTAssertEqual(detail, Strings.text(key, .en))
            seen.insert(detail)
        }
        XCTAssertEqual(seen.count, 4)
        // Instances somebody started in their own way are said to be left alone.
        let outside = build(input(rows: [AppRow(bundleID: "test.a.App", status: .notRunning, externalInstances: 2)], rules: ["test.a.App"]), .apps)
        XCTAssertEqual(appRow(outside, "apps.row.test.a.App")?.detail, Strings.text(.wExternalText, .en))
    }

    func testARestartOfAnythingThatRunsIsAskedAboutFirst() {
        for (name, row) in everyStatus {
            let made = input(rows: [row], rules: [row.bundleID])
            XCTAssertEqual(WindowModel.needsConfirmation(.relaunch(row.bundleID), made), name != "notRunning", name)
        }
        // The tool quit it itself: there is nothing left that could be lost.
        let asked = input(rows: [everyStatus[4].row], rules: [everyStatus[4].row.bundleID], awaiting: [everyStatus[4].row.bundleID])
        XCTAssertFalse(WindowModel.needsConfirmation(.relaunch(everyStatus[4].row.bundleID), asked))
        // An app the engine has no row for is not running.
        XCTAssertFalse(WindowModel.needsConfirmation(.relaunch("test.a.Nowhere"), input(rows: [])))
    }

    func testRestartAllCountsAndNamesWhatTheEngineRestartsForIt() throws {
        let rows = everyStatus.map(\.row)
        let made = input(rows: rows, rules: rows.map(\.bundleID).filter { $0 != "test.a.Stale" })
        let overview = build(made, .overview)
        // Needs a restart, paused, and the one with a further instance. Not the stale one: the
        // engine leaves an app without a rule to its own button.
        XCTAssertEqual(overview.control("overview.restartAll")?.title, "Restart all that need it (3)")
        let question = try XCTUnwrap(build(made, .overview, pending: .relaunchAll).confirmation)
        XCTAssertEqual(question.title, Strings.text(.confirmRestartMessage, .en, ["apps": "More, Needs, Paused"]))
    }

    func testEveryNoteOnTheOverviewLeadsToWhatDealsWithIt() throws {
        let rows = everyStatus.map(\.row)
        let made = build(input(rows: rows, rules: rows.map(\.bundleID).filter { $0 != "test.a.Stale" }), .overview)
        let base = "overview.attention.test.a."
        XCTAssertEqual(made.control(base + "Needs.restart")?.action, .relaunch("test.a.Needs"))
        XCTAssertEqual(made.control(base + "Stale.restart")?.action, .relaunch("test.a.Stale"))
        XCTAssertEqual(made.control(base + "More.restart")?.action, .relaunch("test.a.More"))
        XCTAssertEqual(made.control(base + "Paused.restart")?.action, .relaunch("test.a.Paused"))
        XCTAssertEqual(made.control(base + "Paused.resume")?.action, .resume("test.a.Paused"))
        XCTAssertEqual(made.control(base + "Waiting.cancel")?.action, .cancelRelaunch("test.a.Waiting"))
        XCTAssertEqual(made.control(base + "Ineffective.check")?.action, .go(.check), "the self-check is what tells why")
        for quiet in ["Not", "Active", "Relaunching", "Unmanaged"] {
            XCTAssertFalse(made.controls.contains { $0.id.hasPrefix(base + quiet + ".") }, quiet)
        }
        XCTAssertEqual(made.control("overview.zone.change")?.action, .go(.zone))
        XCTAssertEqual(made.control("overview.apps.manage")?.action, .go(.apps))
    }

    func testTheTwoAnswersToAnAppThatWasNotReopenedAreNotMixedUp() throws {
        let app = "test.a.Needs"
        let made = input(rows: [AppRow(bundleID: app, status: .needsRelaunch)], rules: [app], awaiting: [app])
        for (page, base) in [(WindowPage.overview, "overview.attention.\(app)"), (.apps, "apps.row.\(app)")] {
            let content = build(made, page)
            XCTAssertEqual(content.control(base + ".reopen")?.title, "Reopen")
            XCTAssertEqual(content.control(base + ".reopen")?.action, .relaunch(app))
            XCTAssertEqual(content.control(base + ".leave")?.title, "Leave It Closed")
            XCTAssertEqual(content.control(base + ".leave")?.action, .cancelRelaunch(app))
        }
    }

    func testARuleTheEngineSaysNothingAboutIsListedAsNotRunning() throws {
        let made = build(input(rows: [], rules: ["test.a.Quiet"]), .apps)
        XCTAssertEqual(appRow(made, "apps.row.test.a.Quiet")?.status, "not running")
        XCTAssertNotNil(made.control("apps.row.test.a.Quiet.launch"))
    }

    func testWithoutARuleOnlyAnAppThatStillCarriesAZoneIsListed() throws {
        let rows = [AppRow(bundleID: "test.a.Stale", status: .stale), AppRow(bundleID: "test.a.Unmanaged", status: .unmanaged),
                    AppRow(bundleID: "test.a.Other", status: .notRunning)]
        let made = build(input(rows: rows), .apps)
        let listed = made.sections.first { $0.id == "apps.managed" }?.rows.map(\.id)
        XCTAssertEqual(listed, ["apps.row.test.a.Stale"])
    }

    func testTheTwoOptionsOfTheSelfCheckAreSeparateAndRestWhileItRuns() throws {
        let idle = build(input(rows: []), .check)
        XCTAssertEqual(idle.control("check.session")?.action, .setCheckOption(.session, true))
        XCTAssertEqual(idle.control("check.browsers")?.action, .setCheckOption(.browsers, true))
        XCTAssertEqual(idle.control("check.session")?.enabled, true)
        let running = build(input(rows: [], check: .running), .check)
        for id in ["check.session", "check.browsers", "check.run"] {
            XCTAssertEqual(running.control(id)?.enabled, false, id)
        }
    }

    func testTheButtonsOfTheSettingsPageAreWhatTheySay() throws {
        let made = build(input(rows: []), .settings)
        XCTAssertEqual(made.control("settings.quit")?.title, "Quit ZoneCloak…")
        XCTAssertEqual(made.control("settings.quit")?.action, .quit)
        XCTAssertEqual(made.control("settings.restore")?.title, "Restore Everything…")
        XCTAssertEqual(made.control("settings.restore")?.action, .restoreAll)
    }
}

/// What closing the window does to what was being looked at, and how a made-up state is marked.
final class WindowClosingTests: XCTestCase {
    func testClosingTheWindowAnswersAnOpenQuestionWithNo() {
        var ui = WindowUIState()
        ui.page = .settings
        ui.pending = .quit
        ui.message = WindowUIState.Message(text: "zone set to Asia/Tokyo", tone: .good)
        WindowModel.closed(&ui)
        XCTAssertNil(ui.pending, "the question is not the first thing shown days later")
        XCTAssertNil(ui.message)
        XCTAssertEqual(ui.page, .settings, "the page is where it was")
    }

    func testClosingTheWindowEndsTheChoiceOfAZoneForOneApp() {
        var ui = WindowUIState()
        ui.page = .zone
        ui.fixedZoneFor = "com.google.Chrome"
        ui.zoneQuery = "ber"
        WindowModel.closed(&ui)
        XCTAssertNil(ui.fixedZoneFor, "a click on a zone next time sets the target zone, as the page then says")
        XCTAssertEqual(ui.page, .apps)
        XCTAssertEqual(ui.zoneQuery, "")
    }

    func testAMadeUpStateIsNamedAsOneInTheTitleOfTheWindow() throws {
        for name in WindowSamples.names {
            let made = try XCTUnwrap(WindowSamples.content(name, language: .zhHans))
            XCTAssertEqual(made.windowTitle, "ZoneCloak — sample: \(name)")
        }
        let real = WindowModel.build(WindowInput(menu: MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false),
                                                 systemZone: "Asia/Tokyo"),
                                     candidates: [], zones: WindowSamples.zones, ui: WindowUIState(), language: .en)
        XCTAssertEqual(real.windowTitle, "ZoneCloak")
    }
}
