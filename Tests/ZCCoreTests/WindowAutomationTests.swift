import XCTest
@testable import ZCCore

/// The window's share of "less to do by hand" (0.4.0): several apps added at once, the first
/// suggestions, the two switches, the checks that run by themselves, and what stays as it was:
/// only a real click reaches the helper.
final class WindowAutomationTests: XCTestCase {
    private typealias S = WindowSamples

    private func sample(_ name: String, _ language: Language = .en) -> (input: WindowInput03, ui: WindowUIState) {
        guard var made = S.sample(name) else {
            XCTFail("no sample \(name)")
            return (S.input(S.helper()), WindowUIState())
        }
        made.input.language = language
        return (made.input, made.ui)
    }

    private func t(_ key: StringKey, _ parameters: [String: String] = [:], _ language: Language = .en) -> String {
        Strings.text(key, language, parameters)
    }

    private func app(_ id: String, _ path: String) -> ProtectedApp { ProtectedApp(bundleID: id, bundlePath: path) }

    private var asSent: [ProtectedApp] {
        S.usualApps.map { ProtectedApp(bundleID: $0.bundleID, bundlePath: $0.bundlePath, includeForeignChildren: $0.includeForeignChildren) }
    }

    // MARK: - The catalogue of suggestions

    func testTheSuggestionsAreTheInstalledBrowsersChatAndAIApps() {
        let found = S.installed + [
            AppCandidate(bundleID: "ru.keepcoder.Telegram", name: "Telegram", path: "/Applications/Telegram.app"),
            // A second copy elsewhere, a copy where no app is protected, and apps nobody suggested.
            AppCandidate(bundleID: S.chrome, name: "Google Chrome", path: "/Users/sample/Applications/Google Chrome.app"),
            AppCandidate(bundleID: "com.brave.Browser", name: "Brave", path: "/Users/sample/Downloads/Brave Browser.app"),
            AppCandidate(bundleID: "com.example.editor", name: "Editor", path: "/Applications/Editor.app"),
        ]
        let suggested = AppCatalog.suggested(found, userHome: S.home)
        XCTAssertEqual(suggested.compactMap(\.bundleID),
                       [S.safari, S.chrome, S.edge, S.firefox, "com.tencent.xinWeChat", "ru.keepcoder.Telegram", S.slack, "com.openai.chat"],
                       "browsers, then chat, then AI apps; only what is installed where an app can be protected")
        XCTAssertEqual(suggested.first { $0.bundleID == S.chrome }?.path, "/Applications/Google Chrome.app")
        XCTAssertEqual(suggested.compactMap { $0.bundleID.flatMap(AppCatalog.suggestedKind) },
                       [.browser, .browser, .browser, .browser, .chat, .chat, .chat, .assistant])
        XCTAssertEqual(AppCatalog.suggested([], userHome: S.home), [])
        XCTAssertNil(AppCatalog.suggestedKind("com.example.editor"))
        XCTAssertEqual(AppCatalog.suggestedKind("COM.GOOGLE.CHROME"), .browser)
    }

    func testNothingTheHelperWouldRefuseIsEverSuggested() {
        // Every identifier of the catalogue is one the helper protects, and none is ZoneCloak's
        // or a VPN client's.
        let all = AppCatalog.suggestions.flatMap(\.bundleIDs)
        XCTAssertEqual(Set(all.map { $0.lowercased() }).count, all.count, "each once")
        for bundleID in all {
            XCTAssertTrue(CLIProtocol.isBundleIdentifier(bundleID), bundleID)
            XCTAssertTrue(HelperPolicy.isProtectable(bundleID), bundleID)
            XCTAssertFalse(bundleID.lowercased().hasPrefix(Service.ownBundlePrefix.lowercased()), bundleID)
            XCTAssertFalse(ClientCatalog.all.contains { $0.bundleIDs.contains { $0.lowercased() == bundleID.lowercased() } }, "a VPN client: \(bundleID)")
        }
        // And were one of them something the helper refuses, it would still not be offered.
        let odd = [AppCandidate(bundleID: S.clashVerge, name: "Clash Verge", path: "/Applications/Clash Verge.app"),
                   AppCandidate(bundleID: "app.zonecloak.ZoneCloak", name: "ZoneCloak", path: "/Applications/ZoneCloak.app"),
                   AppCandidate(bundleID: "com.apple.finder", name: "Finder", path: "/System/Library/CoreServices/Finder.app"),
                   AppCandidate(bundleID: nil, name: "Nameless", path: "/Applications/Nameless.app")]
        XCTAssertEqual(AppCatalog.suggested(odd, userHome: S.home), [])
        // The request the suggestions make passes the helper's own check of its fields.
        let made = sample("suggestions")
        var ui = made.ui
        guard case .adminRequest(let request)? = WindowModel.reduce(&ui, .protectPicked, input: made.input).first else { return XCTFail("a request") }
        XCTAssertNoThrow(try HelperRequest.admin(request, authorization: .absent).validate(catalog: S.zones, userHome: S.home))
    }

    // MARK: - The first suggestions

    func testWithNothingProtectedTheSuggestionsAreTickedAndOneClickProtectsThem() {
        var made = sample("fresh")
        made.ui.page = .apps
        let content = WindowModel.build(made.input, ui: made.ui)
        // The Apps page: the empty list says what it is for, and the Add Apps sheet holds the suggestions.
        XCTAssertEqual(content.sections.map(\.id), ["apps.protected", "apps.add"])
        XCTAssertEqual(content.sections.last?.sheet, true)
        XCTAssertEqual(content.control("apps.add.show")?.action, .showSheet("apps.add"))
        let picks = WindowModel.selection(made.input, ui: made.ui)
        XCTAssertEqual(picks.map(\.bundleID), [S.safari, S.chrome, S.edge, S.firefox, "com.tencent.xinWeChat", S.slack, "com.openai.chat"])
        for pick in picks {
            XCTAssertEqual(content.toggle("apps.suggest.\(pick.bundleID).pick")?.isOn, true, pick.bundleID)
        }
        XCTAssertEqual(content.control("apps.add.picked")?.title, "Add 7 Apps")
        XCTAssertEqual(content.control("apps.add.picked")?.enabled, true)
        // The Overview of a fresh install offers the same, with one button.
        var overviewUI = made.ui
        overviewUI.page = .overview
        let button = WindowModel.build(made.input, ui: overviewUI).control("apps.suggest.protect")
        XCTAssertEqual(button?.title, "Protect 7 Apps")
        XCTAssertEqual(button?.enabled, true)
        // A suggestion is shown once: not again among the apps to add.
        XCTAssertNil(content.control("apps.add.\(S.chrome).pick"))
        XCTAssertNotNil(content.control("apps.add.\(S.word).pick"))

        // One click: ONE request with all of them.
        var ui = made.ui
        let effects = WindowModel.reduce(&ui, .protectPicked, input: made.input)
        XCTAssertEqual(effects, [.adminRequest(.setProtected(picks.map { app($0.bundleID, $0.path) }))])
        XCTAssertTrue(ui.awaitingAdministrator)
        XCTAssertEqual(WindowModel.build(made.input, ui: ui).message?.text, t(.msgWorking), "no administrator is expected to be asked")
    }

    func testASuggestionCanBeUntickedAndOtherAppsTickedIn() {
        var made = sample("fresh")
        made.ui.page = .apps
        var ui = made.ui
        XCTAssertEqual(WindowModel.reduce(&ui, .pick(S.slack, path: "/Applications/Slack.app", false), input: made.input), [])
        XCTAssertEqual(WindowModel.reduce(&ui, .pick(S.safari, path: "/Applications/Safari.app", false), input: made.input), [])
        XCTAssertEqual(WindowModel.reduce(&ui, .pick(S.safari, path: "/Applications/Safari.app", true), input: made.input), [])
        XCTAssertEqual(WindowModel.reduce(&ui, .pick(S.word, path: "/Applications/Microsoft Word.app", true), input: made.input), [])
        XCTAssertEqual(WindowModel.reduce(&ui, .pick(S.word, path: "/Applications/Microsoft Word.app", true), input: made.input), [], "ticked once")
        let content = WindowModel.build(made.input, ui: ui)
        XCTAssertEqual(content.toggle("apps.suggest.\(S.slack).pick")?.isOn, false)
        XCTAssertEqual(content.toggle("apps.suggest.\(S.safari).pick")?.isOn, true)
        XCTAssertEqual(content.toggle("apps.add.\(S.word).pick")?.isOn, true)
        XCTAssertEqual(content.control("apps.add.picked")?.title, "Add 7 Apps")
        XCTAssertEqual(WindowModel.selection(made.input, ui: ui).map(\.bundleID),
                       [S.safari, S.chrome, S.edge, S.firefox, "com.tencent.xinWeChat", "com.openai.chat", S.word])
        // Everything unticked: nothing to send, and the button says so by being off.
        for pick in WindowModel.selection(made.input, ui: ui) { _ = WindowModel.reduce(&ui, .pick(pick.bundleID, path: pick.path, false), input: made.input) }
        XCTAssertEqual(WindowModel.build(made.input, ui: ui).control("apps.add.picked")?.enabled, false)
        XCTAssertEqual(WindowModel.build(made.input, ui: ui).control("apps.add.picked")?.title, "Add")
        XCTAssertEqual(WindowModel.reduce(&ui, .protectPicked, input: made.input), [])
        XCTAssertEqual(ui.message?.text, t(.appsPickNone))
    }

    func testOnceSomethingIsProtectedNothingIsTickedForTheUser() {
        let made = sample("configured")
        var ui = made.ui
        ui.page = .apps
        let content = WindowModel.build(made.input, ui: ui)
        XCTAssertEqual(content.sections.map(\.id), ["apps.protected", "apps.add"])
        XCTAssertEqual(WindowModel.selection(made.input, ui: ui), [])
        XCTAssertEqual(content.control("apps.add.picked")?.enabled, false, "nothing ticked: nothing to add")
        XCTAssertEqual(content.control("apps.add.picked")?.title, "Add")
        XCTAssertEqual(content.toggle("apps.add.\(S.slack).pick")?.isOn, false)
        // Neither while the helper has not said what is protected: an empty list is not known to be empty.
        for name in ["connecting", "notInstalled", "helperSilent"] {
            var other = sample(name)
            other.ui.page = .apps
            XCTAssertEqual(WindowModel.selection(other.input, ui: other.ui), [], name)
            XCTAssertFalse(WindowModel.build(other.input, ui: other.ui).allRows.contains { $0.id.hasPrefix("apps.suggest.") }, name)
        }
    }

    // MARK: - Several at once

    func testSeveralTickedAppsAreAddedInOneRequest() {
        let made = sample("multiSelect")
        let content = WindowModel.build(made.input, ui: made.ui)
        XCTAssertEqual(content.control("apps.add.picked")?.title, "Add 2 Apps")
        XCTAssertEqual(content.toggle("apps.add.\(S.word).pick")?.isOn, true)
        XCTAssertEqual(content.toggle("apps.add.com.tencent.xinWeChat.pick")?.isOn, true)
        var ui = made.ui
        let effects = WindowModel.reduce(&ui, .protectPicked, input: made.input)
        XCTAssertEqual(effects, [.adminRequest(.setProtected(asSent + [app(S.word, "/Applications/Microsoft Word.app"),
                                                                       app("com.tencent.xinWeChat", "/Applications/WeChat.app")]))])
        // The helper's own classification of exactly this request, against its record: free.
        var record = HelperRecord()
        record.protectedApps = S.usualApps
        guard case .adminRequest(let request)? = effects.first else { return XCTFail("a request") }
        XCTAssertEqual(HelperPolicy.classify(request, record: record, wantedFixes: []), .none)
        // No second request while the first is out.
        XCTAssertEqual(WindowModel.reduce(&ui, .protectPicked, input: made.input), [])
        // Done: the ticks are gone. Refused: they stay, to try again.
        var done = ui
        WindowModel.received(&done, .done, for: effects[0], language: .en)
        XCTAssertEqual(done.picked, [])
        XCTAssertFalse(done.awaitingAdministrator)
        var refused = ui
        WindowModel.received(&refused, .refused, for: effects[0], language: .en)
        XCTAssertEqual(refused.picked.count, 2)
    }

    func testWhatIsTickedStaysInSightAndWhatCannotBeProtectedIsNotTicked() {
        let made = sample("multiSelect")
        var ui = made.ui
        _ = WindowModel.reduce(&ui, .setQuery(.app, "notes"), input: made.input)
        let content = WindowModel.build(made.input, ui: ui)
        XCTAssertNotNil(content.toggle("apps.add.\(S.word).pick"), "ticked: shown whatever is typed")
        XCTAssertNotNil(content.toggle("apps.add.com.apple.Notes.pick"))
        XCTAssertNil(content.toggle("apps.add.\(S.slack).pick"))
        // An app on the list already, a VPN client, a copy in Downloads: a word, and no tick.
        for (id, path) in [(S.chrome, "/Applications/Google Chrome.app"), (S.clashVerge, "/Applications/Clash Verge.app"),
                           ("com.example.portable", "/Users/sample/Downloads/Portable Tool.app")] {
            var other = made.ui
            XCTAssertEqual(WindowModel.reduce(&other, .pick(id, path: path, true), input: made.input), [])
            XCTAssertEqual(other.picked, made.ui.picked, id)
            XCTAssertEqual(other.message?.tone, .problem, id)
        }
        // An app that got on the list meanwhile is no longer part of what is sent.
        var input = made.input
        input.helper = S.helper(apps: S.usualApps + [S.app(S.word, "/Applications/Microsoft Word.app")])
        XCTAssertEqual(WindowModel.selection(input, ui: made.ui).map(\.bundleID), ["com.tencent.xinWeChat"])
    }

    func testMoreTicksThanTheListHoldsAreNotSent() {
        var made = sample("configured")
        made.ui.page = .apps
        let room = HelperChannel.maxProtectedApps - S.usualApps.count
        var found = made.input.installed
        for index in 0...room {
            found.append(AppCandidate(bundleID: "com.example.n\(index)", name: "N\(index)", path: "/Applications/N\(index).app"))
            made.ui.picked.append(AppPick(bundleID: "com.example.n\(index)", path: "/Applications/N\(index).app"))
        }
        made.input.installed = found
        let content = WindowModel.build(made.input, ui: made.ui)
        XCTAssertEqual(content.control("apps.add.picked")?.enabled, false)
        var ui = made.ui
        XCTAssertEqual(WindowModel.reduce(&ui, .protectPicked, input: made.input), [])
        XCTAssertEqual(ui.message?.text, t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]))
        // One fewer fits.
        ui.picked.removeLast()
        guard case .adminRequest(.setProtected(let apps))? = WindowModel.reduce(&ui, .protectPicked, input: made.input).first else {
            return XCTFail("a request")
        }
        XCTAssertEqual(apps.count, HelperChannel.maxProtectedApps)
    }

    // MARK: - Only a real click reaches the helper

    func testDebugPressStillRefusesEveryControlThatChangesProtection() {
        XCTAssertTrue(WindowModel.needsAdministrator(.protectPicked))
        XCTAssertTrue(WindowModel.needsAdministrator(.protect(S.slack, path: "/Applications/Slack.app")), "free of a password, not of the click")
        XCTAssertTrue(WindowModel.needsAdministrator(.setEnabled(true)))
        XCTAssertTrue(WindowModel.needsAdministrator(.applyFix(.locationServicesOff)))
        XCTAssertTrue(WindowModel.needsAdministrator(.followExit))
        // Ticking, and the agent's own switches, send the helper nothing.
        for action in [WindowAction.pick(S.slack, path: "/Applications/Slack.app", true), .setNotifications(false), .setAutoRestart(false)] {
            XCTAssertFalse(WindowModel.needsAdministrator(action), "\(action)")
        }
        // Whatever a control sends the helper, `needsAdministrator` names it: in every sample, on
        // every page, the new ones included.
        var requests = 0
        for name in S.names {
            for page in WindowPage.allCases {
                guard var made = S.sample(name) else { return XCTFail(name) }
                made.ui.page = page
                for control in WindowModel.build(made.input, ui: made.ui).controls where control.enabled {
                    var ui = made.ui
                    var effects = WindowModel.reduce(&ui, control.action, input: made.input)
                    if ui.pending != nil, made.ui.pending == nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
                    for effect in effects {
                        guard case .adminRequest = effect else { continue }
                        requests += 1
                        XCTAssertTrue(WindowModel.needsAdministrator(control.action, pending: made.ui.pending), "\(name) \(page): \(control.id)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(requests, 50)
    }

    func testTheWindowSaysWorkingOnlyForWhatTheHelperCarriesOutFreely() {
        let made = sample("configured")
        func waiting(_ action: WindowAction, in name: String = "configured") -> String? {
            let made = sample(name)
            var ui = made.ui
            var effects = WindowModel.reduce(&ui, action, input: made.input)
            if ui.pending != nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
            XCTAssertEqual(effects.count, 1, "\(action)")
            return WindowModel.build(made.input, ui: ui).message?.text
        }
        XCTAssertEqual(waiting(.protect(S.slack, path: "/Applications/Slack.app")), t(.msgWorking))
        XCTAssertEqual(waiting(.setFreezeChildren(S.chrome, true)), t(.msgWorking))
        XCTAssertEqual(waiting(.setEnabled(true), in: "off"), t(.msgWorking))
        XCTAssertEqual(waiting(.applyFix(.locationServicesOff)), t(.msgWorking), "a fix chosen before, asked for again")
        XCTAssertEqual(waiting(.unprotect(S.safari)), t(.msgWaitingAdmin))
        XCTAssertEqual(waiting(.setFreezeChildren("com.apple.Terminal", false)), t(.msgWaitingAdmin))
        XCTAssertEqual(waiting(.setEnabled(false)), t(.msgWaitingAdmin))
        XCTAssertEqual(waiting(.followExit, in: "stoppedFollowing"), t(.msgWaitingAdmin))
        XCTAssertEqual(waiting(.setManualZone("Europe/Berlin")), t(.msgWaitingAdmin))
        XCTAssertEqual(waiting(.applyFix(.genericComputerName), in: "fresh"), t(.msgWaitingAdmin), "a fix not chosen before")
        // The window's guess is the helper's rule, on the same list.
        var record = HelperRecord()
        record.protectedApps = made.input.protectedApps
        for request in [AdminRequest.setProtected(asSent), .setProtected(Array(asSent.dropLast())), .setEnabled(true), .setEnabled(false),
                        .manualZone(nil), .restoreAll] {
            XCTAssertEqual(WindowModel.expectsNoPassword(request, input: made.input),
                           HelperPolicy.classify(request, record: record, wantedFixes: []) == .none, "\(request)")
        }
    }

    // MARK: - The two switches

    func testTheTwoSwitchesAreTheAgentsOwn() {
        let made = sample("configured")
        var ui = made.ui
        ui.page = .settings
        let content = WindowModel.build(made.input, ui: ui)
        XCTAssertEqual(content.toggle("settings.notify")?.isOn, true, "on unless switched off")
        XCTAssertEqual(content.toggle("settings.autorestart")?.isOn, true)
        XCTAssertEqual(content.toggle("settings.notify")?.title, "Notifications")
        XCTAssertEqual(WindowModel.reduce(&ui, .setNotifications(false), input: made.input),
                       [.setAutomation(AutomationSettings(notifications: false, restartApps: true))])
        XCTAssertEqual(WindowModel.reduce(&ui, .setAutoRestart(false), input: made.input),
                       [.setAutomation(AutomationSettings(notifications: true, restartApps: false))])
        XCTAssertEqual(WindowModel.reduce(&ui, .setAutoRestart(true), input: made.input), [], "as it is already")
        XCTAssertFalse(ui.awaitingAdministrator)
        XCTAssertNil(ui.pending, "no question, no administrator")

        let off = sample("automationOff", .zhHans)
        let shown = WindowModel.build(off.input, ui: off.ui)
        XCTAssertEqual(shown.toggle("settings.notify")?.isOn, false)
        XCTAssertEqual(shown.toggle("settings.notify")?.title, "发送通知")
        XCTAssertEqual(shown.toggle("settings.autorestart")?.title, "时区变化后自动重新打开 App")
        XCTAssertEqual(shown.toggle("settings.autorestart")?.isOn, false)
        var offUI = off.ui
        XCTAssertEqual(WindowModel.reduce(&offUI, .setNotifications(true), input: off.input),
                       [.setAutomation(AutomationSettings(notifications: true, restartApps: false))], "the other switch stays as it is")
        // They work while the helper is silent, and are not there in a copy that is not installed.
        var silent = sample("helperSilent")
        silent.ui.page = .settings
        XCTAssertEqual(WindowModel.build(silent.input, ui: silent.ui).toggle("settings.notify")?.enabled, true)
        var none = sample("notInstalled")
        none.ui.page = .settings
        XCTAssertNil(WindowModel.build(none.input, ui: none.ui).toggle("settings.notify"))
        // An answer to it shows nothing.
        var after = WindowUIState()
        WindowModel.received(&after, .done, for: .setAutomation(AutomationSettings()), language: .en)
        XCTAssertNil(after.message)
    }

    // MARK: - The checks that run by themselves

    func testTheOverviewRunsTheEnvironmentCheckOnlyWhileIPv6WaitsWithoutAReason() {
        let environment: WindowEffect = .service(.environment(json: false))
        var input = sample("ipv6NotNeeded").input
        input.environment = .never
        input.environmentAt = nil
        XCTAssertEqual(input.fixes[.ipv6OffOnPhysical], .pending)
        XCTAssertEqual(WindowModel.pageOpened(.overview, input: input), [environment], "IPv6 waits, no check yet")
        var ui = WindowUIState()
        ui.page = .apps
        XCTAssertEqual(WindowModel.reduce(&ui, .go(.overview), input: input), [environment], "going to the overview")

        let fresh = sample("ipv6NotNeeded").input
        XCTAssertEqual(WindowModel.pageOpened(.overview, input: fresh), [], "a fresh check says enough")
        var stale = fresh
        stale.environmentAt = fresh.now - WindowModel.checkFreshFor - 1
        XCTAssertEqual(WindowModel.pageOpened(.overview, input: stale), [environment], "an old check is asked again")
        var running = input
        running.environment = .running
        XCTAssertEqual(WindowModel.pageOpened(.overview, input: running), [], "one at a time")
        for name in S.names {
            guard let other = S.sample(name)?.input, other.fixes[.ipv6OffOnPhysical] != .pending else { continue }
            XCTAssertEqual(WindowModel.pageOpened(.overview, input: other), [], "nothing waits: \(name)")
        }
        for name in S.names {
            guard let other = S.sample(name)?.input, !(other.protection.enabled && other.protection.helperReachable) else { continue }
            XCTAssertEqual(WindowModel.pageOpened(.overview, input: other), [], "protection off, or no helper: \(name)")
        }
    }

    func testOpeningTheCheckPageRunsWhatHasNoFreshResult() {
        let environment: WindowEffect = .service(.environment(json: false))
        var input = sample("configured").input
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .go(.check), input: input), [.runSelfTest, environment], "never run: both")
        XCTAssertEqual(WindowModel.reduce(&ui, .go(.check), input: input), [], "staying on the page runs nothing")
        XCTAssertEqual(WindowModel.reduce(&ui, .go(.apps), input: input), [])
        XCTAssertEqual(WindowModel.pageOpened(.check, input: input), [.runSelfTest, environment], "shown on the page without a click")
        for page in WindowPage.allCases where page != .check && page != .overview { XCTAssertEqual(WindowModel.pageOpened(page, input: input), [], page.rawValue) }

        let facts = try? XCTUnwrap(S.sample("environmentFound")?.input.environment)
        input.selfTest = .finished(S.passedSelfTest)
        input.environment = facts ?? .never
        guard case .finished = input.environment else { return XCTFail("the sample has a finished check") }
        let rows: [(selfTestAt: Timestamp?, environmentAt: Timestamp?, effects: [WindowEffect], line: UInt)] = [
            (S.now - 1, S.now - 1, [], #line),
            (S.now - 599, S.now - 599, [], #line),
            (S.now - 600, S.now - 599, [.runSelfTest], #line),
            (S.now - 599, S.now - 600, [environment], #line),
            (S.now - 5_000, S.now - 5_000, [.runSelfTest, environment], #line),
            // A result without a time, or with one after now, is not known to be fresh.
            (nil, S.now - 1, [.runSelfTest], #line),
            (S.now - 1, nil, [environment], #line),
            (S.now + 50, S.now - 1, [.runSelfTest], #line),
            (.nan, S.now - 1, [.runSelfTest], #line),
        ]
        for row in rows {
            input.selfTestAt = row.selfTestAt
            input.environmentAt = row.environmentAt
            XCTAssertEqual(WindowModel.pageOpened(.check, input: input), row.effects, line: row.line)
        }
        // What runs is not started again, and a failed self-test is tried again.
        input.selfTestAt = S.now - 1
        input.environmentAt = S.now - 1
        input.selfTest = .running
        input.environment = .running
        XCTAssertEqual(WindowModel.pageOpened(.check, input: input), [])
        input.selfTest = .failed
        XCTAssertEqual(WindowModel.pageOpened(.check, input: input), [.runSelfTest])
        // The self-test needs the helper; the environment check does not.
        let silent = sample("helperSilent").input
        XCTAssertEqual(WindowModel.pageOpened(.check, input: silent), [environment])
        // The buttons stay.
        input.selfTest = .finished(S.passedSelfTest)
        input.environment = facts ?? .never
        var checkUI = WindowUIState()
        checkUI.page = .check
        let content = WindowModel.build(input, ui: checkUI)
        XCTAssertTrue(content.controls.contains { $0.action == .runSelfTest })
        XCTAssertTrue(content.controls.contains { $0.action == .runEnvironmentCheck })
    }

    // MARK: - Following that resumes by itself

    func testTheZonePageSaysThatFollowingResumesByItself() {
        for language in Language.allCases {
            let made = sample("stoppedFollowingZone", language)
            let content = WindowModel.build(made.input, ui: made.ui)
            let lines = content.render().joined(separator: "\n")
            XCTAssertTrue(lines.contains(t(.zoneResumesBySelf, [:], language)), lines)
            XCTAssertNotNil(content.control("zone.follow"), "the button stays, for at once")
            XCTAssertTrue(WindowModel.needsAdministrator(.followExit))
        }
        let following = sample("configured")
        var ui = following.ui
        ui.page = .zone
        XCTAssertFalse(WindowModel.build(following.input, ui: ui).render().joined().contains(t(.zoneResumesBySelf)))
    }

    // MARK: - As rendered

    func testTheNewStatesRenderInBothLanguages() {
        let expected: [(String, Language, [String])] = [
            ("suggestions", .en, ["We found these browsers, chat apps and AI apps", "[Add 6 Apps]", "Safari", "Browser", "Chat", "AI app"]),
            ("suggestions", .zhHans, ["已为你勾选这台 Mac 上的浏览器", "[添加 6 个 App]", "浏览器", "聊天", "AI App"]),
            ("multiSelect", .en, ["[Add 2 Apps]", "Microsoft Word", "(on) Select"]),
            ("multiSelect", .zhHans, ["[添加 2 个 App]", "微信", "(on) 选择"]),
            ("automationOff", .en, ["(off) Notifications", "(off) Restart apps automatically after the time zone changes"]),
            ("automationOff", .zhHans, ["(off) 发送通知", "(off) 时区变化后自动重新打开 App"]),
        ]
        for (name, language, wanted) in expected {
            let made = sample(name, language)
            let lines = WindowModel.build(made.input, ui: made.ui).render().joined(separator: "\n")
            for text in wanted { XCTAssertTrue(lines.contains(text), "\(name) \(language): \(text)\n\(lines)") }
            XCTAssertFalse(lines.contains(S.realZone), name)
        }
    }
}

private extension WindowContent {
    /// A switch by its identifier: one of a page's own, or one of an app's row.
    func toggle(_ id: String) -> ToggleItem? {
        for row in sections.flatMap(\.rows) {
            switch row {
            case .toggle(let item) where item.id == id: return item
            case .app(let item):
                if let found = item.toggles.first(where: { $0.id == id }) { return found }
            default: break
            }
        }
        return nil
    }
}
