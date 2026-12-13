import XCTest
@testable import ZCCore

/// The Apps, Time Zone, Privacy Check and Settings pages of 0.4.3: one-line rows, sheets, folded
/// results, and the text form that CI reads.
final class WindowPages043Tests: XCTestCase {
    private typealias S = WindowSamples

    private func sample(_ name: String, _ language: Language = .en) -> WindowInput03 {
        var input = S.sample(name)?.input ?? S.input(S.helper())
        input.language = language
        return input
    }

    private func build(_ input: WindowInput03, _ page: WindowPage, sheet: String? = nil, pending: WindowAction? = nil) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        ui.sheet = sheet
        ui.pending = pending
        return WindowModel.build(input, ui: ui)
    }

    private func t(_ key: StringKey, _ parameters: [String: String] = [:], _ language: Language = .en) -> String {
        Strings.text(key, language, parameters)
    }

    private func section(_ content: WindowContent, _ id: String) -> WindowSection? { content.sections.first { $0.id == id } }

    private func checks(_ rows: [WindowRow]) -> [CheckLine] {
        rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
    }

    // MARK: The status header

    /// The header draws the clock or a button, not both (`StatusHeaderView`): a button lifted
    /// there from an Issue would be on no row at all (seen on macOS 27 with "Reopen Google
    /// Chrome, Slack", whose only button had gone).
    func testTheHeaderNeverHasBothAClockAndAButton() {
        for name in S.names {
            for language in [Language.en, .zhHans] {
                for page in WindowPage.allCases {
                    guard let header = S.content(name, page: page, language: language)?.header else { continue }
                    XCTAssertFalse(header.clock != nil && header.action != nil, "\(name) \(page) \(language)")
                }
            }
        }
    }

    func testAnIssueOnAVerifiedLocationKeepsItsButton() {
        let content = build(sample("needsRestart"), .overview)
        XCTAssertNil(content.header?.clock)
        guard case .restartApps(let apps)? = content.header?.action?.action else {
            return XCTFail("the header has no Reopen button: \(String(describing: content.header))")
        }
        XCTAssertEqual(apps.count, 2)
        XCTAssertNotNil(content.controls.first { $0.id == content.header?.action?.id }, "pressable by name")
    }

    // MARK: Words that say what is on the page (pre-release review, 0.4.3)

    private func headerSubtitle(_ name: String, _ language: Language = .en) -> String {
        build(sample(name, language), .overview).header?.subtitle ?? ""
    }

    private func location(_ content: WindowContent) -> String? {
        for section in content.sections {
            for case .value(let value) in section.rows where value.id == "overview.exit.location" { return value.value }
        }
        return nil
    }

    func testAPauseWithNoIssueListedPointsToNothingBelow() {
        for language in [Language.en, .zhHans] {
            let alone = headerSubtitle("notAccepted", language)
            XCTAssertFalse(alone.contains(t(.hlFrozenText, [:], language)), "no Issue is listed under it: \(alone)")
            XCTAssertTrue(alone.hasSuffix(t(.hlFrozenSelf, [:], language)), alone)
            XCTAssertTrue(headerSubtitle("frozen", language).hasSuffix(t(.hlFrozenText, [:], language)), "an Issue is listed")
        }
    }

    func testTheLocationWaitsForWhatIsActuallyThere() {
        XCTAssertEqual(location(build(sample("connecting"), .overview)), t(.exWaitingHelper), "the page lists no Issue while connecting")
        XCTAssertEqual(location(build(sample("frozen"), .overview)), t(.exNotChecked), "an Issue is listed")
        XCTAssertEqual(location(build(sample("helperSilent"), .overview)), t(.exNotChecked), "the header names the problem")
    }

    func testRestartAdviceForOneAppSpeaksOfOne() {
        var one = S.input(S.helper(apps: S.usualApps), restart: [S.chrome])
        one.language = .en
        var two = sample("needsRestart")
        two.language = .en
        func issueText(_ input: WindowInput03) -> String? {
            guard let issues = section(build(input, .overview), "overview.issues") else { return nil }
            for case .note(let note) in issues.rows where note.id.hasPrefix("overview.todo.") { return note.text }
            return nil
        }
        XCTAssertEqual(issueText(one), t(.adRestartText_one))
        XCTAssertEqual(issueText(two), t(.adRestartText_other))
        one.language = .zhHans
        XCTAssertEqual(issueText(one), t(.adRestartText_one, [:], .zhHans))
    }

    func testAFixThatIsNotNeededIsNotCountedAsApplied() {
        let content = build(sample("ipv6NotNeeded"), .overview)
        guard let fixes = section(content, "overview.fixes"), case .summary(let summary)? = fixes.rows.first else {
            return XCTFail("no Privacy Fixes summary")
        }
        let lines = checks(summary.rows)
        let notNeeded = lines.filter { $0.markText == t(.fsNotNeeded) }
        XCTAssertEqual(notNeeded.count, 1, "the sample has the IPv6 line that is not needed")
        let done = lines.filter { $0.mark == .done && $0.markText != t(.fsNotNeeded) }.count
        // The opt-in fixes, off, are offered and not counted either (0.4.4's DNS follow and 0.4.5's
        // lease pin and region fix; the sample has the other two new fixes of 0.4.5 applied; 0.4.6's
        // tunnel guard and Wi‑Fi off).
        let offered = ["overview.fixes.systemDNSFollowsVPN", "overview.fixes.localNetworkDetailsHidden",
                       "overview.fixes.deviceRegionFollowsExit", "overview.fixes.tunnelOutsideBlocked", "overview.fixes.wifiOffWhileProtected"]
        let off = lines.filter { offered.contains($0.id) && $0.mark == .skipped }.count
        XCTAssertEqual(off, 5)
        XCTAssertEqual(summary.value, t(.fixesSummary, ["done": String(done), "total": String(lines.count - 1 - off)]))
    }

    func testTheWordsTheReviewFlagged() {
        for key in [StringKey.exNotAccepted, .whyNotTaken, .dvNotTakenText] {
            XCTAssertFalse(t(key).lowercased().contains("accept"), "\(key): \(t(key))")
            XCTAssertFalse(t(key, [:], .zhHans).contains("接受"), "\(key): \(t(key, [:], .zhHans))")
        }
        XCTAssertFalse(t(.ntfRunningBody).contains("continue"))
        XCTAssertFalse(t(.ntfRunningBody, [:], .zhHans).contains("继续"))
        XCTAssertTrue(t(.updAbout).contains("Nothing that identifies your Mac is sent"), "as the Chinese says")
        XCTAssertFalse(t(.rExitUnconfirmed).contains("network changed"), "the cause may be a start or a wake too")
        XCTAssertEqual(t(.btnOpenLocation, [:], .zhHans), "前往定位服务", "打开 is the switch's verb: it read as turn it on")
        XCTAssertEqual(t(.clLocked), "Can't be read (locked)")
    }

    // MARK: Sheets

    func testASheetOpensClosesAndIsGoneWhenThePageChanges() {
        let input = sample("configured")
        var ui = WindowUIState()
        ui.page = .apps
        XCTAssertNil(WindowModel.build(input, ui: ui).sheet)
        XCTAssertEqual(WindowModel.reduce(&ui, .showSheet("apps.add"), input: input), [], "nothing is sent")
        let open = WindowModel.build(input, ui: ui)
        XCTAssertEqual(open.sheet, "apps.add")
        XCTAssertTrue(open.render().contains("## Add Apps (sheet, open)"))
        _ = WindowModel.reduce(&ui, .showSheet(nil), input: input)
        XCTAssertNil(WindowModel.build(input, ui: ui).sheet)
        XCTAssertTrue(WindowModel.build(input, ui: ui).render().contains("## Add Apps (sheet)"))
        // Staying on the page keeps it; another page closes it.
        _ = WindowModel.reduce(&ui, .showSheet("apps.add"), input: input)
        _ = WindowModel.reduce(&ui, .go(.apps), input: input)
        XCTAssertEqual(ui.sheet, "apps.add")
        _ = WindowModel.reduce(&ui, .go(.zone), input: input)
        XCTAssertNil(ui.sheet)
        // A sheet the page does not have is not shown.
        XCTAssertNil(build(input, .zone, sheet: "apps.add").sheet)
        XCTAssertNil(build(input, .apps, sheet: "apps.protected").sheet, "a section that is not a sheet")
        // Closing the window forgets it.
        ui.sheet = "apps.add"
        WindowModel.closed(&ui)
        XCTAssertNil(ui.sheet)
    }

    func testAddingWhatIsTickedClosesTheSheetAndClearsTheSearch() {
        let made = S.sample("multiSelect")!
        var ui = made.ui
        ui.sheet = "apps.add"
        ui.appQuery = "Wo"
        let effects = WindowModel.reduce(&ui, .protectPicked, input: made.input)
        XCTAssertEqual(effects.count, 1)
        XCTAssertNil(ui.sheet)
        XCTAssertEqual(ui.appQuery, "")
    }

    func testTheSheetsAreSectionsThatAreAlwaysThereSoTheirControlsCanBePressed() {
        let apps = build(sample("configured"), .apps)
        XCTAssertEqual(apps.sections.map(\.id), ["apps.protected", "apps.add"])
        XCTAssertEqual(apps.sections.map(\.sheet), [false, true])
        XCTAssertEqual(apps.control("apps.add.show")?.action, .showSheet("apps.add"))
        XCTAssertEqual(apps.control("apps.add.cancel")?.action, .showSheet(nil))
        XCTAssertEqual(apps.control("apps.other")?.action, .pickOtherApp)
        let settings = build(sample("configured"), .settings)
        XCTAssertEqual(section(settings, "settings.uninstall")?.sheet, true)
        XCTAssertEqual(settings.control("settings.uninstall.show")?.action, .showSheet("settings.uninstall"))
        XCTAssertEqual(settings.control("settings.uninstall.done")?.action, .showSheet(nil))
        XCTAssertNotNil(settings.control("settings.uninstall.copy"))
        // `apps.other` is refused, disabled, without the helper (ci/ui.sh presses it).
        for name in ["notInstalled", "connecting", "helperSilent"] {
            XCTAssertEqual(build(sample(name), .apps).control("apps.other")?.enabled, false, name)
        }
        XCTAssertEqual(apps.control("apps.other")?.enabled, true)
    }

    // MARK: Apps

    func testEachAppSaysHowItStandsInAWord() {
        func states(_ name: String) -> [String: String] {
            var found: [String: String] = [:]
            for case .app(let item) in section(build(sample(name), .apps), "apps.protected")?.rows ?? [] { found[item.name] = item.status }
            return found
        }
        XCTAssertEqual(states("configured"), ["Firefox": "Not open", "Google Chrome": "Running", "Safari": "Running", "Terminal": "Not open"])
        XCTAssertEqual(Set(states("frozen").values), ["Paused"])
        XCTAssertEqual(Set(states("configured").keys), Set(states("frozen").keys))
        let zh = build(sample("frozen", .zhHans), .apps)
        for case .app(let item) in section(zh, "apps.protected")?.rows ?? [] { XCTAssertEqual(item.status, "已暂停") }
    }

    func testTheHelperProcessesSwitchIsInTheInfoAndMarkedWhenOn() throws {
        let made = build(sample("configured"), .apps)
        var terminal: AppItem?
        var chrome: AppItem?
        for case .app(let item) in made.allRows {
            if item.id == "apps.protected.com.apple.Terminal" { terminal = item }
            if item.id == "apps.protected.com.google.Chrome" { chrome = item }
        }
        XCTAssertEqual(terminal?.marker, "+ helper processes")
        XCTAssertNil(chrome?.marker)
        XCTAssertEqual(terminal?.toggles.first?.placement, .info)
        XCTAssertEqual(terminal?.toggles.first?.id, "apps.protected.com.apple.Terminal.children", "the identifier stays")
        let lines = made.render()
        XCTAssertTrue(lines.contains("Terminal  + helper processes: Not open"))
        XCTAssertTrue(lines.contains("    (on) Include helper processes"), "drawn in the ⓘ, under the app")
    }

    func testRemovingIsTheListFooterAndEveryAppHasItsRemoval() throws {
        let made = build(sample("configured"), .apps)
        guard case .listFooter(let footer)? = section(made, "apps.protected")?.rows.last else { return XCTFail("no footer") }
        XCTAssertEqual(footer.id, "apps.protected.footer")
        XCTAssertEqual(footer.add?.id, "apps.add.show")
        XCTAssertEqual(footer.remove.map(\.rowID), ["apps.protected.org.mozilla.firefox", "apps.protected.com.google.Chrome",
                                                    "apps.protected.com.apple.Safari", "apps.protected.com.apple.Terminal"])
        XCTAssertEqual(footer.remove.map(\.action.id), footer.remove.map { $0.rowID + ".remove" })
        XCTAssertEqual(made.control("apps.protected.com.apple.Safari.remove")?.action, .unprotect("com.apple.Safari"))
        XCTAssertTrue(made.render().contains("− apps.protected.com.apple.Safari: [Remove…]"))
        // The rows carry no remove button of their own: one control per identifier.
        for case .app(let item) in section(made, "apps.protected")?.rows ?? [] { XCTAssertTrue(item.actions.isEmpty, item.id) }
    }

    func testAnEmptyListSaysWhatItIsForWithTheWayToAdd() throws {
        let fresh = build(sample("fresh"), .apps)
        let rows = section(fresh, "apps.protected")?.rows ?? []
        guard case .note(let empty)? = rows.first, rows.count == 1 else { return XCTFail("\(rows)") }
        XCTAssertEqual(empty.id, "apps.none")
        XCTAssertEqual(empty.title, t(.hlNothingTitle))
        XCTAssertEqual(empty.actions.map(\.id), ["apps.add.show"])
        XCTAssertEqual(empty.actions.first?.style, .prominent)
        XCTAssertNil(section(fresh, "apps.protected")?.footnote, "nothing to remove")
        // Not while the helper has not said what is protected, nor in a copy that is not installed.
        for name in ["connecting", "notInstalled"] {
            XCTAssertFalse(build(sample(name), .apps).allRows.contains { $0.id == "apps.none" }, name)
        }
    }

    func testTheAddButtonCountsWhatIsTicked() {
        let ticked = S.sample("multiSelect")!
        XCTAssertEqual(WindowModel.build(ticked.input, ui: ticked.ui).control("apps.add.picked")?.title, "Add 2 Apps")
        var zh = ticked.input
        zh.language = .zhHans
        XCTAssertEqual(WindowModel.build(zh, ui: ticked.ui).control("apps.add.picked")?.title, "添加 2 个 App")
        var one = ticked
        _ = WindowModel.reduce(&one.ui, .pick(S.word, path: "/Applications/Microsoft Word.app", false), input: one.input)
        XCTAssertEqual(WindowModel.build(one.input, ui: one.ui).control("apps.add.picked")?.title, "Add 1 App")
        XCTAssertEqual(Strings.count(.btnProtectApps_one, .btnProtectApps_other, 1, .en), "Protect 1 App")
        XCTAssertEqual(Strings.count(.btnProtectApps_one, .btnProtectApps_other, 3, .zhHans), "保护 3 个 App")
    }

    func testTheRestartQuestionSaysItOrTheyByHowManyApps() throws {
        let one = build(S.input(S.helper(), restart: [S.chrome]), .apps, pending: .restartApps([S.chrome]))
        XCTAssertEqual(one.confirmation?.title, "Restart Google Chrome?")
        XCTAssertEqual(one.confirmation?.text, t(.confirmRestartDetail_one))
        XCTAssertEqual(one.confirmation?.confirm.style, .prominent)
        let two = build(S.input(S.helper(), restart: [S.chrome, S.safari]), .apps, pending: .restartApps([S.chrome, S.safari]))
        XCTAssertEqual(two.confirmation?.text, t(.confirmRestartDetail_other))
        let zh = build({ var input = S.input(S.helper(), restart: [S.chrome]); input.language = .zhHans; return input }(), .apps,
                       pending: .restartApps([S.chrome]))
        XCTAssertEqual(zh.confirmation?.title, "重新打开 Google Chrome？")
        XCTAssertTrue(zh.confirmation?.text.hasPrefix("这个 App") == true)
    }

    // MARK: Time Zone

    func testTheZoneIsACityWithItsIdentifierAndOffsetUnderIt() {
        let made = build(sample("configured"), .zone)
        var accepted: ValueItem?
        for case .value(let item) in made.allRows where item.id == "zone.accepted" { accepted = item }
        XCTAssertEqual(accepted?.value, "Tokyo")
        XCTAssertEqual(accepted?.detail, "Asia/Tokyo · GMT+9")
        XCTAssertEqual(accepted?.zone, "Asia/Tokyo")
        XCTAssertTrue(made.render().contains("  Asia/Tokyo · GMT+9"))
        let page = Page(input: sample("configured"), ui: WindowUIState())
        XCTAssertEqual(page.zoneIDLine("UTC"), "UTC")
        XCTAssertEqual(page.zoneIDLine("Asia/Kolkata"), "Asia/Kolkata · GMT+5:30")
        XCTAssertEqual(page.zoneIDLine("America/New_York"), "America/New_York · GMT-5")
        // The picker's rows carry the same line, and the chosen one its check mark.
        for case .zone(let item) in build(sample("manualZone"), .zone).allRows {
            XCTAssertEqual(item.detail, item.zone.map(page.zoneIDLine), item.id)
            XCTAssertEqual(item.selected, item.id == "zone.pick.Europe:Berlin")
        }
        XCTAssertEqual(section(made, "zone.manual")?.footnote, t(.zoneFootnote))
        XCTAssertEqual(section(made, "zone.manual")?.title, t(.zoneManualTitle))
    }

    func testResumeFollowingIsBesideTheModeOrUnderThePause() {
        func how(_ name: String) -> ValueItem? {
            for case .value(let item) in build(sample(name), .zone).allRows where item.id == "zone.how" { return item }
            return nil
        }
        XCTAssertNil(how("configured")?.action)
        XCTAssertEqual(how("manualZone")?.action?.id, "zone.follow")
        XCTAssertEqual(how("manualZone")?.action?.action, .followExit)
        XCTAssertNil(how("stoppedFollowing")?.action, "the pause has its own line, with the button")
        let stopped = build(sample("stoppedFollowing"), .zone)
        let resumes = stopped.allRows.compactMap { row -> NoteItem? in
            if case .note(let note) = row, note.id == "zone.resumes" { return note }
            return nil
        }.first
        XCTAssertEqual(resumes?.text, t(.zoneResumesBySelf))
        XCTAssertEqual(resumes?.actions.map(\.id), ["zone.follow"])
        XCTAssertEqual(stopped.controls.filter { $0.id == "zone.follow" }.count, 1)
    }

    // MARK: Privacy Check

    func testTheLeakTestListsWhatWantsALookFirstAndFoldsWhatPassed() throws {
        let made = build(sample("environmentFound"), .check)
        let rows = section(made, "check.env")?.rows ?? []
        guard case .note(let summary)? = rows.first else { return XCTFail("no summary") }
        XCTAssertEqual(summary.id, "check.env.summary")
        XCTAssertEqual(summary.tone, .problem)
        XCTAssertEqual(summary.actions.map(\.id), ["check.env.copy", "check.env.run"])
        XCTAssertEqual(summary.actions.map(\.style), [.borderless, .prominent])
        let shown = checks(rows)
        let order: [CheckLine.Mark] = [.fail, .attention, .info]
        XCTAssertEqual(shown.map(\.mark), shown.map(\.mark).sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! })
        XCTAssertFalse(shown.contains { $0.mark == .pass })
        XCTAssertTrue(shown.filter { $0.mark != .info }.allSatisfy(\.expandable))
        guard case .summary(let passed)? = rows.last else { return XCTFail("no passed row") }
        XCTAssertEqual(passed.id, "check.env.passed")
        XCTAssertEqual(passed.label, "1 check passed")
        XCTAssertTrue(checks(passed.rows).allSatisfy { $0.mark == .pass })
        XCTAssertEqual(section(made, "check.env")?.footnote, t(.checkCaption))
        // The words of the states (CI reads them): Passed, Info, Warning, Issue.
        let lines = made.render()
        for word in ["[Issue] ", "[Warning] ", "[Info] ", "  [Passed] "] {
            XCTAssertTrue(lines.contains { $0.hasPrefix(word) }, word)
        }
        XCTAssertTrue(lines.contains("1 check passed ›"), "an empty value is not printed")
        // The short title is a title: no "Subject:" left in it.
        for line in shown + checks(passed.rows) { XCTAssertFalse(line.text.contains(": "), line.text) }
    }

    func testTheLeakTestBeforeItsFirstRunAndWhileItRuns() {
        let never = build(sample("configured"), .check)
        guard case .note(let empty)? = section(never, "check.env")?.rows.first else { return XCTFail("no note") }
        XCTAssertEqual(empty.id, "check.env.empty")
        XCTAssertEqual(empty.actions.map(\.id), ["check.env.run"])
        XCTAssertNil(never.control("check.env.copy"), "no report before a check")
        let running = build(sample("environmentRunning"), .check)
        XCTAssertEqual(running.control("check.env.run")?.enabled, false)
    }

    func testTheSummarySaysWhatWasFoundAndWhenItRan() throws {
        var input = sample("environmentFound")
        input.environmentAt = input.now - 2 * 3600
        let made = build(input, .check)
        guard case .note(let summary)? = section(made, "check.env")?.rows.first else { return XCTFail("no summary") }
        XCTAssertEqual(summary.title, "4 issues, 14 warnings")
        XCTAssertEqual(summary.text, "Last run 2 hours ago")
        input.language = .zhHans
        guard case .note(let zh)? = section(build(input, .check), "check.env")?.rows.first else { return XCTFail("no summary") }
        XCTAssertEqual(zh.title, "发现 4 项问题，14 项需留意")
        XCTAssertEqual(zh.text, "2 小时前检查")
        // Without a time, the summary is the line.
        input.environmentAt = nil
        input.language = .en
        guard case .note(let bare)? = section(build(input, .check), "check.env")?.rows.first else { return XCTFail("no summary") }
        XCTAssertNil(bare.title)
        XCTAssertEqual(bare.text, "4 issues, 14 warnings")
        // A clean result.
        guard case .note(let clean)? = section(build(sample("environmentClean"), .check), "check.env")?.rows.first else {
            return XCTFail("no summary")
        }
        XCTAssertEqual(clean.tone, .good)
    }

    func testTheReportKeepsTheWholeTextWhateverTheWindowShortens() throws {
        let input = sample("environmentFound")
        var ui = WindowUIState()
        ui.page = .check
        guard case .copyTransient(let report)? = WindowModel.reduce(&ui, .copyEnvironmentReport, input: input).first else {
            return XCTFail("no report")
        }
        XCTAssertTrue(report.contains("leak test"))
        XCTAssertTrue(report.contains("[Issue] " + t(.envIPv6Physical)))
    }

    func testEveryLeakTestFindingHasAShortTitleInBothLanguages() {
        for key in StringKey.allCases where key.rawValue.hasPrefix("env") || key == .dvEnvTunnel || key == .dvEnvDNSOwned {
            guard let title = EnvironmentCheck.titleKey(key) else { continue }
            for language in Language.allCases {
                let text = Strings.text(title, language)
                XCTAssertFalse(text.isEmpty, title.rawValue)
                XCTAssertLessThanOrEqual(text.count, 48, "\(title.rawValue): \(text)")
                XCTAssertFalse(text.hasSuffix(".") || text.hasSuffix("。"), "a title, not a sentence: \(text)")
            }
        }
    }

    func testWhatCannotBeHiddenIsOneFoldedRowAtTheBottom() {
        for name in ["configured", "checkFailed", "environmentFound"] {
            let made = build(sample(name), .check)
            XCTAssertEqual(made.sections.last?.id, "check.cannothide", name)
            XCTAssertNil(made.sections.last?.title)
            guard case .summary(let row)? = made.sections.last?.rows.first else { return XCTFail(name) }
            XCTAssertFalse(row.expanded)
            XCTAssertEqual(row.value, Strings.count(.chCount_one, .chCount_other, row.rows.count, .en))
            XCTAssertTrue(checks(row.rows).allSatisfy { $0.mark == .info && $0.markText == "Info" })
        }
    }

    func testDiagnosticsFollowTheSamePattern() {
        let failed = build(sample("checkFailed"), .check)
        XCTAssertEqual(failed.control("check.run")?.title, "Run Diagnostics")
        XCTAssertEqual(section(failed, "check.selftest")?.title, "Helper Diagnostics")
        let words = checks(section(failed, "check.selftest")?.rows ?? []).map(\.markText)
        XCTAssertEqual(words, ["Issue", "Warning", "Warning", "Unknown"])
        let zh = build(sample("checkFailed", .zhHans), .check)
        XCTAssertEqual(checks(section(zh, "check.selftest")?.rows ?? []).map(\.markText), ["问题", "留意", "留意", "未知"])
    }

    // MARK: Settings

    func testSettingsIsProtectionRegionUpdateAboutAndQuit() {
        let made = build(sample("configured"), .settings)
        XCTAssertEqual(made.sections.map(\.id),
                       ["settings.protection", "settings.region", "settings.update", "settings.display", "settings.about", "settings.quit", "settings.uninstall"])
        XCTAssertEqual(made.control("settings.quit")?.title, "Quit ZoneCloak…")
        XCTAssertEqual(made.control("settings.uninstall.show")?.title, "Uninstall ZoneCloak…")
        XCTAssertEqual(made.control("settings.about.show")?.action, .showAbout)
        XCTAssertNotNil(made.control("settings.releases"))
        // The update mode's explanation is its ⓘ, not a note under it.
        var info: String?
        for case .choice(let item) in made.allRows where item.id == "settings.update.mode" { info = item.info }
        XCTAssertEqual(info, t(.updAbout))
        XCTAssertFalse(made.allRows.contains { $0.id == "settings.update.about" })
        XCTAssertTrue(made.render().contains("  (i) " + t(.updAbout)))
    }

    func testOnlyTurningProtectionOffIsDestructive() {
        let input = sample("configured")
        XCTAssertEqual(build(input, .settings, pending: .setEnabled(false)).confirmation?.confirm.style, .destructive)
        XCTAssertEqual(build(input, .settings, pending: .quit).confirmation?.confirm.style, .destructive)
        XCTAssertEqual(build(S.input(S.helper(), restart: [S.chrome]), .apps, pending: .restartApps([S.chrome])).confirmation?.confirm.style,
                       .prominent)
        XCTAssertEqual(build(input, .zone, pending: .setManualZone("Europe/Berlin")).confirmation?.confirm.style, .prominent)
    }

    // MARK: The text form of the new kinds of row

    func testTheNewRowsPrintAsCIReadsThem() {
        let toggle = ToggleItem(id: "x", title: "Switch", isOn: true, turnOn: .dismissMessage, turnOff: .dismissMessage, placement: .info)
        let app = AppItem(id: "a", bundleID: "com.example.a", name: "A", path: "/Applications/A.app", status: "Running", tone: .attention,
                          detail: "Still on the old time zone", toggles: [toggle], info: "One sentence.", marker: "+ helper processes")
        let value = ValueItem(id: "v", label: "Time zone", value: "Tokyo", detail: "Asia/Tokyo · GMT+9")
        let choice = ChoiceItem(id: "c", title: "Mode", options: [], selected: "", info: "Why.")
        let line = CheckLine(id: "l", mark: .fail, markText: "Issue", text: "Title", detail: "First.\nSecond.", expandable: true)
        let content = WindowContent(page: .settings, navigation: [], heading: "H", sections: [
            WindowSection(id: "s", title: "S", rows: [.app(app), .value(value), .choice(choice), .check(line)]),
            WindowSection(id: "sheet", title: "Sheet", rows: [], sheet: true),
        ], sheet: "sheet")
        let lines = content.render()
        for wanted in ["A  + helper processes: Running", "  Still on the old time zone", "  (i) One sentence.", "    (on) Switch",
                       "Time zone: Tokyo", "  Asia/Tokyo · GMT+9", "  (i) Why.", "[Issue] Title", "  First.", "  Second.",
                       "## Sheet (sheet, open)"] {
            XCTAssertTrue(lines.contains(wanted), "\(wanted)\n\(lines.joined(separator: "\n"))")
        }
    }
}
