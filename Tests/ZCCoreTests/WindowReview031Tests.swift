import XCTest
@testable import ZCCore

/// The second review of 0.3.1, the window's part: each test failed for the finding it is named after.
final class WindowReview031Tests: XCTestCase {
    private typealias S = WindowSamples

    private func sample(_ name: String, _ language: Language = .en, file: StaticString = #filePath, line: UInt = #line) -> WindowInput03 {
        guard var made = S.sample(name)?.input else {
            XCTFail("no sample \(name)", file: file, line: line)
            return S.input(S.helper())
        }
        made.language = language
        return made
    }

    private func build(_ input: WindowInput03, _ page: WindowPage, pending: WindowAction? = nil) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        ui.pending = pending
        return WindowModel.build(input, ui: ui)
    }

    private func note(_ content: WindowContent, _ id: String) -> NoteItem? {
        for case .note(let item) in content.allRows where item.id == id { return item }
        return nil
    }

    private func text(_ content: WindowContent) -> String {
        var lines = content.render()
        if let question = content.confirmation { lines += [question.title, question.text] }
        return lines.joined(separator: "\n")
    }

    /// What picking an app through "Other…" says, and whether anything is asked of the helper.
    private func pick(_ app: BundleID, _ path: String, _ language: Language = .en) -> (effects: [WindowEffect], message: WindowUIState.Message?) {
        var ui = WindowUIState()
        ui.page = .apps
        let effects = WindowModel.reduce(&ui, .protect(app, path: path), input: sample("configured", language))
        return (effects, ui.message)
    }

    // MARK: WINDOW-1: "protected already" is said of the listed copy only

    /// Chrome is protected as the copy in /Applications. A second copy in the user's own
    /// Applications folder has the same identifier and is never frozen: the freeze goes by the
    /// listed bundle's paths, and the helper takes one entry per identifier.
    func testAnotherCopyOfAProtectedAppIsNotCalledProtected() {
        let listed = "/Applications/Google Chrome.app"
        let other = S.home + "/Applications/Google Chrome.app"
        // The premise: of the two copies, only the listed one is stopped.
        let table = [
            ProcessEntry(pid: 501, ppid: 1, uid: 501, executablePath: listed + "/Contents/MacOS/Google Chrome", name: "Google Chrome",
                         startTime: 100),
            ProcessEntry(pid: 777, ppid: 1, uid: 501, executablePath: other + "/Contents/MacOS/Google Chrome", name: "Google Chrome",
                         startTime: 200),
        ]
        let plan = FreezeScope.plan(table, apps: sample("configured").protectedApps, consoleUID: 501, excludedPathPrefixes: [],
                                    excludedNames: [])
        XCTAssertEqual(Set(plan.records.map(\.pid)), [501])

        for language in Language.allCases {
            let picked = pick(S.chrome, other, language)
            XCTAssertEqual(picked.effects, [], "one entry per app: nothing the helper would refuse is sent")
            XCTAssertNotEqual(picked.message?.text, Strings.text(.appsAlreadyProtected, language, ["app": "Google Chrome"]),
                              "\(language): a copy that is never frozen is called protected")
            XCTAssertEqual(picked.message?.text,
                           Strings.text(.appsOtherCopyProtected, language, ["app": "Google Chrome", "path": listed]), "\(language)")
            XCTAssertEqual(picked.message?.tone, .problem, "it was not protected: no good news")
            XCTAssertTrue(picked.message?.text.contains(listed) == true, "which copy is the protected one")
        }
        // In both languages: this copy is not protected, and one copy per app is all the list takes.
        let english = Strings.template(.appsOtherCopyProtected, .en)
        XCTAssertTrue(english.contains("isn't protected") && english.contains("one copy"), english)
        let chinese = Strings.template(.appsOtherCopyProtected, .zhHans)
        XCTAssertTrue(chinese.contains("未受保护") && chinese.contains("一个副本"), chinese)
    }

    /// The path rule comes first: a copy in Downloads or on a mounted disk image cannot be
    /// protected, whether its identifier is on the list or not, and the window says that.
    func testACopyOutsideTheApplicationsFoldersCannotBeProtectedListedOrNot() {
        for path in [S.home + "/Downloads/Google Chrome.app", "/Volumes/Google Chrome/Google Chrome.app",
                     "/private/var/folders/xy/T/AppTranslocation/1234/d/Google Chrome.app", "/applications/Google Chrome.app"] {
            for language in Language.allCases {
                let picked = pick(S.chrome, path, language)
                XCTAssertEqual(picked.effects, [], path)
                XCTAssertEqual(picked.message?.text, Strings.text(.appsCannotProtect, language, ["app": "Google Chrome"]), "\(path) \(language)")
                XCTAssertEqual(picked.message?.tone, .problem, path)
            }
        }
    }

    /// The listed copy picked again is protected already: by the path the user gave, by the path
    /// the helper resolved it to, and however the letters are cased (the freeze does not tell
    /// "Chrome.app" from "chrome.app" either).
    func testTheListedCopyPickedAgainIsProtectedAlready() {
        let safariResolved = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        XCTAssertEqual(sample("configured").protectedApps.first { $0.bundleID == S.safari }?.resolvedBundlePath, safariResolved)
        for (app, name, path) in [(S.chrome, "Google Chrome", "/Applications/Google Chrome.app"),
                                  (S.chrome, "Google Chrome", "/Applications/google chrome.app"),
                                  ("COM.GOOGLE.CHROME", "Google Chrome", "/Applications/Google Chrome.app"),
                                  (S.safari, "Safari", "/Applications/Safari.app"),
                                  (S.safari, "Safari", safariResolved)] {
            for language in Language.allCases {
                let picked = pick(app, path, language)
                XCTAssertEqual(picked.effects, [], path)
                XCTAssertEqual(picked.message?.text, Strings.text(.appsAlreadyProtected, language, ["app": name]), "\(path) \(language)")
                XCTAssertEqual(picked.message?.tone, .attention, path)
            }
        }
        // Safari in another of the allowed places is another copy.
        XCTAssertEqual(pick(S.safari, "/System/Applications/Safari.app").message?.text,
                       Strings.text(.appsOtherCopyProtected, .en, ["app": "Safari", "path": "/Applications/Safari.app"]))
    }

    func testTheSameCopyIsToldByItsPathsAsTheFreezeTellsIt() {
        let app = ProtectedApp(bundleID: "com.example.a", bundlePath: "/Applications/A.app", resolvedBundlePath: "/Applications/Real/A.app")
        XCTAssertTrue(WindowModel.isListedCopy("/Applications/A.app", of: app))
        XCTAssertTrue(WindowModel.isListedCopy("/Applications/a.APP", of: app))
        XCTAssertTrue(WindowModel.isListedCopy("/Applications/Real/A.app", of: app))
        XCTAssertTrue(WindowModel.isListedCopy("/Applications//Real/./A.app/", of: app), "the same place written otherwise")
        XCTAssertFalse(WindowModel.isListedCopy("/Applications/A 2.app", of: app))
        XCTAssertFalse(WindowModel.isListedCopy("/Applications/Real/../A2.app", of: app))
        XCTAssertFalse(WindowModel.isListedCopy("/Users/sample/Applications/A.app", of: app))
        XCTAssertFalse(WindowModel.isListedCopy("", of: app))
        // No resolved path yet (a list the agent kept): the path the user gave is all there is.
        let plain = ProtectedApp(bundleID: "com.example.a", bundlePath: "/Applications/A.app")
        XCTAssertTrue(WindowModel.isListedCopy("/Applications/A.app", of: plain))
        XCTAssertFalse(WindowModel.isListedCopy("/Applications/Real/A.app", of: plain))
    }

    // MARK: WINDOW-2: a zone set by hand is not taken as a confirmed exit

    /// The lock counts a zone set by hand only together with an exit the agent located, and the
    /// helper refuses an unverified exit in this Mac's own zone before it looks at the manual zone.
    /// The question before "Set by Hand" says so, as the Zone page does.
    func testTheQuestionBeforeSettingTheZoneByHandPromisesNoThaw() throws {
        // What the lock does with an administrator's zone and no located exit.
        var record = HelperRecord()
        record.acceptedZone = "Europe/Berlin"
        record.following = .manual
        let report = AgentReport(version: "0.3.1", exit: .unconfirmed, client: nil, dnsFakeIP: true, launchedPids: [],
                                 locationServicesEnabled: false)
        XCTAssertEqual(LockExit.compose(agent: report, lastSubmission: nil, lastVerdict: nil, record: record, confirmedPair: nil,
                                        lastChange: nil, now: S.now), .unconfirmed)

        // 0.4.3: one short paragraph: the zone stops following, and the apps still wait for a verified location.
        let said: [Language: (still: String, stops: String)] = [
            .en: ("still run only once your VPN location is verified", "stop following your VPN location"),
            .zhHans: ("仍需出口确认后才会运行", "不再跟随 VPN 出口"),
        ]
        for language in Language.allCases {
            let input = sample("configured", language)
            var ui = WindowUIState()
            ui.page = .zone
            XCTAssertEqual(WindowModel.reduce(&ui, .setManualZone("Europe/Berlin"), input: input), [])
            let question = try XCTUnwrap(WindowModel.build(input, ui: ui).confirmation)
            XCTAssertEqual(question.text, Strings.text(.confirmManualText, language))
            XCTAssertFalse(question.text.contains("takes it as confirmed") || question.text.contains("当作已确认"), question.text)
            let words = try XCTUnwrap(said[language])
            for word in [words.still, words.stops] {
                XCTAssertTrue(question.text.contains(word), "\(language): \(word) is not in: \(question.text)")
            }
            // The Set Manually list's footnote says the same about the apps.
            let footnote = WindowModel.build(input, ui: ui).sections.first { $0.id == "zone.manual" }?.footnote ?? ""
            XCTAssertEqual(footnote, Strings.text(.zoneFootnote, language))
        }
        XCTAssertTrue(Strings.text(.adAnotherText, .en).contains("Setting the time zone manually won't resume your apps"))
        XCTAssertTrue(Strings.text(.adAnotherText, .zhHans).contains("手动设定时区不会让 App 恢复运行"))
    }

    /// No text of the window, the menu or the command line says that a zone set by hand is taken
    /// as confirmed, counts as the exit, or lets the protected apps run.
    func testNoTextSaysAZoneSetByHandIsTakenAsConfirmedOrLetsTheAppsRun() {
        let claims = [" as confirmed", "takes it as", " as verified", " as the exit", "lets the protected apps run",
                      "当作已确认", "视为已确认", "算作已确认", "当作已核实", "视为已核实", "当作出口"]
        var texts: [(String, String)] = []
        for language in Language.allCases {
            for key in StringKey.allCases { texts.append((key.rawValue, Strings.template(key, language))) }
            for key in AgentTextKey.allCases { texts.append((key.rawValue, AgentText.text(key, language))) }
        }
        for (key, text) in texts {
            for claim in claims { XCTAssertFalse(text.contains(claim), "\(key): \(text)") }
        }
        // Wherever a text speaks of setting the zone by hand and of the apps running, it says "only" or "not".
        for language in Language.allCases {
            for key in StringKey.allCases {
                let text = Strings.template(key, language)
                let byHand = language == .en ? text.contains("by hand") && text.contains("zone") : text.contains("手动") && text.contains("时区")
                let appsRun = language == .en ? text.contains("apps") && text.contains("run") : text.contains("应用") && text.contains("运行")
                guard byHand && appsRun else { continue }
                let guarded = language == .en ? text.contains("run only once a measured exit is verified")
                    : text.contains("只在测得的出口核实后运行")
                XCTAssertTrue(guarded, "\(key.rawValue): \(text)")
            }
        }
        // And as shown: the Zone page with a zone set by hand, the question, the menu.
        for language in Language.allCases {
            let input = sample("manualZone", language)
            let shown = WindowPage.allCases.map { text(build(input, $0)) } + [text(build(input, .zone, pending: .setManualZone("Asia/Tokyo")))]
                + [MenuModel.render(MenuModel.build(input)).joined(separator: "\n")]
            for page in shown {
                for claim in claims { XCTAssertFalse(page.contains(claim), page) }
            }
        }
    }

    // MARK: WINDOW-5: a copy that is not installed says so on every page

    /// No page waits for a helper that does not exist: Apps, Time Zone, the self-check and
    /// Settings say once that this copy is not installed and point to the Overview.
    func testEveryPageOfACopyThatIsNotInstalledSaysSoOnce() throws {
        for language in Language.allCases {
            let input = sample("notInstalled", language)
            XCTAssertEqual(ProtectionHeadline(input), .notInstalled)
            let expected = Strings.text(.pageNotInstalled, language)
            for (page, id) in [(WindowPage.apps, "apps.unavailable"), (.zone, "zone.unavailable"), (.check, "check.selftest.unavailable"),
                               (.settings, "settings.unavailable")] {
                let made = build(input, page)
                let item = try XCTUnwrap(note(made, id), "\(page) \(language)")
                XCTAssertEqual(item.text, expected, "\(page) \(language)")
                XCTAssertEqual(item.tone, .attention)
                XCTAssertEqual(item.actions.map(\.action), [.go(.overview)], "one click to where the install command is")
                let all = text(made)
                XCTAssertEqual(all.components(separatedBy: expected).count, 2, "\(page) \(language): said once\n\(all)")
                for waiting in ["has not answered yet", "does not answer", "还没有应答", "没有应答"] {
                    XCTAssertFalse(all.contains(waiting), "\(page) \(language): \(waiting)\n\(all)")
                }
                // Nothing that needs the helper can be used.
                for control in made.controls where WindowModel.needsAdministrator(control.action) || control.action == .runSelfTest {
                    XCTAssertFalse(control.enabled, "\(page) \(language): \(control.id)")
                }
            }
            XCTAssertTrue(expected.contains(Strings.text(.wNavOverview, language)), expected)
        }
        // The Overview is where the command is: it has no such note, and no button to itself.
        let overview = build(sample("notInstalled"), .overview)
        XCTAssertFalse(text(overview).contains(Strings.text(.pageNotInstalled, .en)))
        // A copy whose helper merely has not answered yet still says that.
        XCTAssertEqual(note(build(sample("connecting"), .apps), "apps.unavailable")?.text, Strings.text(.appsNotYet, .en))
        XCTAssertEqual(note(build(sample("connecting"), .zone), "zone.unavailable")?.text, Strings.text(.zoneUnknown, .en))
        XCTAssertEqual(note(build(sample("connecting"), .settings), "settings.unavailable")?.text, Strings.text(.settingsNotYet, .en))
        XCTAssertNil(note(build(sample("connecting"), .check), "check.selftest.unavailable"))
    }

    /// Settings of a copy that is not installed: no switch that reads "on" with the helper
    /// freezing apps, no region that follows the exit, nothing to uninstall, and no launchd job
    /// that would start it again.
    func testTheSettingsOfACopyThatIsNotInstalledPromiseNothing() throws {
        for language in Language.allCases {
            let input = sample("notInstalled", language)
            let made = build(input, .settings)
            XCTAssertEqual(made.sections.map(\.id), ["settings.protection", "settings.display", "settings.about", "settings.quit"], "\(language)")
            XCTAssertNil(made.control("settings.enabled"), "a switch for a protection that does not exist")
            XCTAssertNil(made.control("settings.uninstall.copy"))
            XCTAssertEqual(made.control("settings.quit")?.action, .quit)
            XCTAssertNil(made.sections.first { $0.id == "settings.quit" }?.footnote)
            XCTAssertNil(made.control("settings.uninstall.show"))
            let all = text(made)
            for absent in [Strings.text(.protectionToggle, language), Strings.text(.quitAbout, language),
                           Strings.text(.uninstallText, language), Strings.text(.uninstallElsewhere, language),
                           Strings.text(.regionNote, language), "curl ", "uninstall.sh", "starts ZoneCloak again", "重新启动"] {
                XCTAssertFalse(all.contains(absent), "\(language): \(absent)\n\(all)")
            }
            // The version and the way to the releases page stay.
            XCTAssertTrue(all.contains(input.version))
            XCTAssertNotNil(made.control("settings.releases"))
        }
        // Installed, the page is as it was (with the updates of 0.4.0, which only an installed copy has).
        let installed = build(sample("configured"), .settings)
        XCTAssertEqual(installed.sections.map(\.id),
                       ["settings.protection", "settings.region", "settings.update", "settings.display", "settings.about", "settings.quit", "settings.uninstall"])
        XCTAssertNotNil(installed.control("settings.enabled"))
        XCTAssertEqual(installed.sections.first { $0.id == "settings.quit" }?.footnote, Strings.text(.quitAbout, .en))
        XCTAssertEqual(installed.sections.last?.sheet, true, "the uninstall command is in a sheet")
    }

    /// The self-check of a copy that is not installed: the environment check works without the
    /// helper; there is no self-test to run, and nothing ZoneCloak changed that could not be hidden.
    func testTheSelfCheckOfACopyThatIsNotInstalledOffersOnlyWhatWorks() {
        for language in Language.allCases {
            let made = build(sample("notInstalled", language), .check)
            XCTAssertEqual(made.sections.map(\.id), ["check.env", "check.selftest"], "\(language)")
            XCTAssertEqual(made.control("check.env.run")?.enabled, true)
            XCTAssertNil(made.control("check.run"))
            XCTAssertFalse(text(made).contains(Strings.text(.chUnifiedLog, language)))
        }
        XCTAssertEqual(build(sample("configured"), .check).sections.map(\.id), ["check.env", "check.selftest", "check.cannothide"])
    }

    /// The pin file went while the helper still answers (the connection that is open goes on): the
    /// Overview says "not installed", and as long as there is a helper to ask, the switch that
    /// lets frozen apps run and the uninstall command stay where they are.
    func testWhileAHelperStillAnswersItsSwitchAndTheUninstallCommandStay() {
        var input = S.input(S.helper(frozen: true, reasons: [.noTunnel], exit: .unconfirmed), exit: .unconfirmed, installed: false)
        input.language = .en
        XCTAssertEqual(ProtectionHeadline(input), .notInstalled)
        XCTAssertTrue(input.helperAnswers)
        let settings = build(input, .settings)
        XCTAssertEqual(settings.control("settings.enabled")?.enabled, true, "the way out of a freeze the helper holds")
        XCTAssertNotNil(settings.control("settings.uninstall.copy"))
        XCTAssertEqual(build(input, .settings, pending: .quit).confirmation?.text, Strings.text(.confirmQuitText3, .en))
        XCTAssertEqual(build(input, .check).sections.map(\.id), ["check.env", "check.selftest", "check.cannothide"])
        XCTAssertNil(note(build(input, .apps), "apps.unavailable"))
        // Once it answers no more, the pages are those of a copy that is not installed.
        var gone = S.input(S.helper(), exit: .unconfirmed, silent: 60, installed: false)
        gone.language = .en
        XCTAssertNil(build(gone, .settings).control("settings.enabled"))
        XCTAssertEqual(note(build(gone, .apps), "apps.unavailable")?.text, Strings.text(.pageNotInstalled, .en))
        XCTAssertEqual(note(build(gone, .zone), "zone.unavailable")?.text, Strings.text(.pageNotInstalled, .en))
    }

    /// Quitting a copy that is not installed: no launchd job starts it again, and nothing freezes.
    func testTheQuitQuestionOfACopyThatIsNotInstalledDoesNotSayItStartsAgain() throws {
        for language in Language.allCases {
            let input = sample("notInstalled", language)
            let question = try XCTUnwrap(build(input, .settings, pending: .quit).confirmation)
            XCTAssertEqual(question.title, Strings.text(.wConfirmQuitTitle, language))
            XCTAssertEqual(question.text, Strings.text(.confirmQuitNotInstalled, language))
            XCTAssertEqual(question.confirm.style, .prominent, "quitting is not destructive: only Turn Off Protection is")
            let fromMenu = MenuModel.quitQuestion(input)
            XCTAssertEqual(fromMenu.text, question.text, "the menu asks what the window asks")
            XCTAssertEqual(fromMenu.title, question.title)
            for wrong in ["starts ZoneCloak again", "starts it again", "within seconds", "may freeze", "重新启动", "几秒内", "可能会被冻结"] {
                XCTAssertFalse(question.text.contains(wrong), "\(language): \(question.text)")
            }
            XCTAssertNotEqual(question.text, Strings.text(.confirmQuitText3, language))

            // Installed, in whatever state: the system starts it again, and the question says so.
            for name in ["configured", "connecting", "helperSilent", "frozenByAgent", "off"] {
                let installed = sample(name, language)
                XCTAssertEqual(build(installed, .settings, pending: .quit).confirmation?.text, Strings.text(.confirmQuitText3, language), name)
                XCTAssertEqual(MenuModel.quitQuestion(installed).text, Strings.text(.confirmQuitText3, language), name)
            }
        }
        // Whether it is installed is not known (`nil`): as for an installed copy.
        var unknown = S.input(nil, exit: .unconfirmed, silent: 3, evidence: nil, installed: nil)
        unknown.language = .en
        XCTAssertEqual(MenuModel.quitQuestion(unknown).text, Strings.text(.confirmQuitText3, .en))
    }

    // MARK: WINDOW-6 and the text of WINDOW-4: the install advice

    private func notInstalled(version: String, repository: String?, _ language: Language) -> WindowInput03 {
        var input = sample("notInstalled", language)
        input.version = version
        input.repository = repository
        return input
    }

    /// A release shows its install command, and the texts point at it. A build that has none to
    /// show (a -dev build, or one that does not say where it was published) does not speak of a
    /// command below or of copying one.
    func testTheInstallTextsSpeakOfACommandOnlyWhereOneIsShown() throws {
        let pointing = ["command below", "Copy the install command", "下面的安装命令", "拷贝安装命令", "以下命令", "Run the install command"]
        for language in Language.allCases {
            // A release: the command, a way to copy it, Terminal, the releases page.
            let release = notInstalled(version: "0.3.1", repository: "example/zonecloak", language)
            let command = "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.3.1/install.sh | bash"
            let shown = build(release, .overview)
            XCTAssertTrue(shown.render().contains("| " + command))
            XCTAssertEqual(shown.header?.subtitle, Strings.text(.hlNotInstalledText, language))
            let advice = try XCTUnwrap(note(shown, "overview.todo.install"))
            XCTAssertEqual(advice.text, Strings.text(.installCardText, language))
            XCTAssertEqual(advice.info, Strings.text(.adInstallText, language))
            XCTAssertEqual(shown.controls.filter { $0.id.hasPrefix("overview.todo.install.") }.map(\.action),
                           [.copy(command), .openApp(path: WindowModel.terminalPath), .openURL("https://github.com/example/zonecloak/releases")])
            XCTAssertTrue(pointing.contains { text(shown).contains($0) }, "\(language): the texts say where the command is")

            // No command to show: no text points at one.
            for (version, repository, actions) in [("0.3.1-dev", "example/zonecloak" as String?,
                                                    [WindowAction.openURL("https://github.com/example/zonecloak/releases")]),
                                                   ("0.3.1", nil, []), ("0.3.1-dev", nil, [])] {
                let place = "\(version) \(repository ?? "no repository") \(language)"
                let made = build(notInstalled(version: version, repository: repository, language), .overview)
                let all = text(made)
                XCTAssertFalse(all.contains("curl "), place)
                XCTAssertFalse(made.allRows.contains { $0.id == "overview.status.command" }, place)
                for word in pointing { XCTAssertFalse(all.contains(word), "\(place): \(word)\n\(all)") }
                XCTAssertEqual(made.header?.title, Strings.text(.hlNotInstalledTitle, language), place)
                XCTAssertEqual(made.header?.subtitle, Strings.text(.hlNotInstalledTextNoCommand, language), place)
                let install = try XCTUnwrap(note(made, "overview.todo.install"), place)
                XCTAssertEqual(install.text, Strings.text(.installCardTextNoCommand, language), place)
                XCTAssertEqual(install.info, Strings.text(.adInstallTextNoCommand, language), place)
                XCTAssertEqual(made.controls.filter { $0.id.hasPrefix("overview.todo.install.") }.map(\.action), actions, place)
                XCTAssertNil(made.control("overview.todo.install.copy"), place)
                XCTAssertNil(made.control("overview.todo.install.terminal"), "nothing to paste there")
            }
        }
        // What a build without a command is told to do instead.
        XCTAssertTrue(Strings.text(.adInstallTextNoCommand, .en).contains("install.sh"))
        XCTAssertTrue(Strings.text(.adInstallTextNoCommand, .zhHans).contains("install.sh"))
    }

    /// What the texts say happens after the installation is what the app does: this copy quits by
    /// itself and the installed ZoneCloak opens its window. Quitting it by hand is not asked for,
    /// and nothing says the window of this copy "opens by itself".
    func testTheInstallTextsSayThisCopyHandsOverByItself() {
        let handsOver: [Language: [String]] = [.en: ["this copy quits", "the installed one opens", "Terminal"],
                                               .zhHans: ["自动退出", "已安装的 ZoneCloak", "终端"]]
        for language in Language.allCases {
            // What comes after the installation is behind the card's ⓘ (0.4.3): the header and the
            // card's one line say what to do.
            for key in [StringKey.adInstallText, .adInstallTextNoCommand] {
                let said = Strings.text(key, language)
                for word in handsOver[language] ?? [] { XCTAssertTrue(said.contains(word), "\(key.rawValue) \(language): \(word)\n\(said)") }
            }
            for key in [StringKey.hlNotInstalledText, .hlNotInstalledTextNoCommand, .adInstallText, .adInstallTextNoCommand] {
                let said = Strings.text(key, language)
                for old in ["You can quit this copy afterwards", "the window opens by itself once it is installed", "可以随后退出",
                            "装好之后窗口会自己打开"] {
                    XCTAssertFalse(said.contains(old), "\(key.rawValue) \(language): \(said)")
                }
            }
            // Without sudo, said where the command is run.
            XCTAssertTrue(Strings.text(.adInstallText, language).contains("sudo"))
        }
    }
}
