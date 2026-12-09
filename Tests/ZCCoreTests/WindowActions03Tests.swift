import XCTest
@testable import ZCCore

/// What a click in the 0.3.0 window does: to the window itself, and outside it.
final class WindowActions03Tests: XCTestCase {
    private typealias S = WindowSamples

    private func sample(_ name: String = "configured") -> (input: WindowInput03, ui: WindowUIState) {
        guard let made = S.sample(name) else {
            XCTFail("no sample \(name)")
            return (S.input(S.helper()), WindowUIState())
        }
        return (made.input, made.ui)
    }

    /// One click (and the "yes" it asks for, if any): the effects, and the window's state afterwards.
    private func click(_ action: WindowAction, in name: String = "configured", confirm: Bool = true) -> (effects: [WindowEffect], ui: WindowUIState) {
        let made = sample(name)
        var ui = made.ui
        var effects = WindowModel.reduce(&ui, action, input: made.input)
        if confirm && ui.pending != nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
        return (effects, ui)
    }

    private var asSent: [ProtectedApp] {
        S.usualApps.map { ProtectedApp(bundleID: $0.bundleID, bundlePath: $0.bundlePath, includeForeignChildren: $0.includeForeignChildren) }
    }

    // MARK: What needs an administrator

    func testEveryAdministratorsChangeIsOneRequestWithTheWholeList() {
        XCTAssertEqual(click(.setEnabled(false)).effects, [.adminRequest(.setEnabled(false))])
        XCTAssertEqual(click(.setEnabled(true), in: "off").effects, [.adminRequest(.setEnabled(true))])
        XCTAssertEqual(click(.protect(S.slack, path: "/Applications/Slack.app")).effects,
                       [.adminRequest(.setProtected(asSent + [ProtectedApp(bundleID: S.slack, bundlePath: "/Applications/Slack.app")]))],
                       "the list as the helper takes it: what it resolved is its own to fill in")
        XCTAssertEqual(click(.unprotect(S.safari)).effects, [.adminRequest(.setProtected(asSent.filter { $0.bundleID != S.safari }))])
        var children = asSent
        children[0].includeForeignChildren = true
        XCTAssertEqual(click(.setFreezeChildren(S.chrome, true)).effects, [.adminRequest(.setProtected(children))])
        XCTAssertEqual(click(.setManualZone("Europe/Berlin")).effects, [.adminRequest(.manualZone("Europe/Berlin"))])
        XCTAssertEqual(click(.setManualZone("Europe/Kiev")).effects, [.adminRequest(.manualZone("Europe/Kyiv"))],
                       "in this Mac's spelling")
        XCTAssertEqual(click(.followExit, in: "stoppedFollowing").effects, [.adminRequest(.manualZone(nil))])
        // Every fix wanted so far stays wanted; the region format is the agent's, the automatic zone no longer done.
        XCTAssertEqual(click(.applyFix(.genericComputerName), in: "fixes").effects,
                       [.adminRequest(.applyFixes([.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical,
                                                   .ipconfigVerboseOff]))])
        XCTAssertEqual(click(.applyFix(.regionFollowsExit), in: "fixes").effects, [])
        XCTAssertEqual(click(.applyFix(.automaticZoneOff), in: "fixes").effects, [])
    }

    func testWhatTheHelperWouldRefuseIsNotSent() {
        for (action, name) in [(WindowAction.protect(S.clashVerge, path: "/Applications/Clash Verge.app"), "configured"),
                               (.protect("com.example.portable", path: "/Users/sample/Downloads/Portable Tool.app"), "configured"),
                               (.protect(S.slack, path: "/Applications/Slack.app"), "manyApps")] {
            let outcome = click(action, in: name)
            XCTAssertEqual(outcome.effects, [], "\(action)")
            XCTAssertEqual(outcome.ui.message?.tone, .problem, "\(action)")
            XCTAssertFalse(outcome.ui.awaitingAdministrator)
        }
        // An app already on the list is not a mistake: it is protected already, and the window says so.
        let again = click(.protect(S.chrome, path: "/Applications/Google Chrome.app"), in: "configured")
        XCTAssertEqual(again.effects, [])
        XCTAssertEqual(again.ui.message?.tone, .attention)
        XCTAssertEqual(again.ui.message?.text, Strings.text(.appsAlreadyProtected, .en, ["app": "Google Chrome"]))
        XCTAssertFalse(again.ui.awaitingAdministrator)
        XCTAssertEqual(click(.unprotect("com.example.never")).effects, [])
        XCTAssertEqual(click(.setFreezeChildren("com.example.never", true)).effects, [])
        XCTAssertEqual(click(.setManualZone("Mars/Olympus")).effects, [], "a zone this Mac does not know")
    }

    func testARequestWaitsForItsAnswerAndNoSecondOneStartsMeanwhile() {
        var (input, ui) = sample()
        let first = WindowModel.reduce(&ui, .unprotect(S.safari), input: input)
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(ui.awaitingAdministrator)
        XCTAssertEqual(WindowModel.build(input, ui: ui).message?.text, Strings.text(.msgWaitingAdmin, .en))
        XCTAssertEqual(WindowModel.reduce(&ui, .unprotect(S.chrome), input: input), [], "it would be built from a list the first changes")
        XCTAssertEqual(WindowModel.reduce(&ui, .setEnabled(true), input: input), [])
        // Looking about and the agent's own things go on.
        XCTAssertEqual(WindowModel.reduce(&ui, .checkExitNow, input: input), [.checkExit])
        _ = WindowModel.reduce(&ui, .go(.zone), input: input)
        XCTAssertEqual(ui.page, .zone)
        // Closing the window does not end it: the dialog stays, and its answer is still to come.
        WindowModel.closed(&ui)
        XCTAssertTrue(ui.awaitingAdministrator)
        WindowModel.received(&ui, .done, for: first[0], language: .en)
        XCTAssertFalse(ui.awaitingAdministrator)
        XCTAssertEqual(ui.message?.text, Strings.text(.msgProtectedChanged, .en))
        input.language = .en
        XCTAssertEqual(WindowModel.reduce(&ui, .unprotect(S.chrome), input: input).count, 1, "and the next one can start")
    }

    func testEveryAnswerIsSaidInTheWindowsWords() {
        func said(_ answer: WindowAnswer, _ request: AdminRequest) -> WindowUIState.Message? {
            var ui = WindowUIState()
            ui.awaitingAdministrator = true
            WindowModel.received(&ui, answer, for: .adminRequest(request), language: .en)
            XCTAssertFalse(ui.awaitingAdministrator)
            return ui.message
        }
        func t(_ key: StringKey) -> String { Strings.text(key, .en) }
        XCTAssertEqual(said(.done, .setEnabled(true))?.text, t(.msgProtectionOn))
        XCTAssertEqual(said(.done, .setEnabled(false))?.text, t(.msgProtectionOff))
        XCTAssertEqual(said(.done, .manualZone("Asia/Tokyo"))?.text, t(.msgManualSet))
        XCTAssertEqual(said(.done, .manualZone(nil))?.text, t(.msgFollowing))
        XCTAssertEqual(said(.done, .applyFixes([.cityKeysRemoved]))?.text, t(.msgFixApplied))
        XCTAssertEqual(said(.done, .restoreAll)?.text, t(.msgDone))
        XCTAssertEqual(said(.refused, .setEnabled(false))?.text, t(.msgRefused))
        XCTAssertEqual(said(.refused, .setEnabled(false))?.tone, .problem)
        XCTAssertEqual(said(.notAuthorized, .setEnabled(false))?.text, t(.msgNotAuthorized))
        XCTAssertEqual(said(.unreachable, .setEnabled(false))?.text, t(.msgUnreachable))
        // The helper never says why it refused; the window says no more either.
        XCTAssertFalse(t(.msgRefused).lowercased().contains("because"))

        var ui = WindowUIState()
        WindowModel.received(&ui, .done, for: .relaunch([S.chrome]), language: .en)
        XCTAssertNil(ui.message, "a restart that worked shows in the apps themselves")
        WindowModel.received(&ui, .text(exitCode: CLIExit.error, output: "  could not restart  \n"), for: .relaunch([S.chrome]), language: .en)
        XCTAssertEqual(ui.message, WindowUIState.Message(text: "could not restart", tone: .problem))
        // The helper takes no part in a restart: an app that did not quit is what stopped it, and the
        // window says that, not that the helper refused (field review W4).
        for answer in [WindowAnswer.refused, .unreachable] {
            ui.message = nil
            WindowModel.received(&ui, answer, for: .relaunch([S.chrome]), language: .en)
            XCTAssertEqual(ui.message, WindowUIState.Message(text: t(.msgRestartNotDone), tone: .attention), "\(answer)")
        }
        ui.message = nil
        WindowModel.received(&ui, .text(exitCode: CLIExit.ok, output: "fine"), for: .service(.environment(json: false)), language: .en)
        XCTAssertNil(ui.message, "the environment check has a page of its own for its result")
        WindowModel.received(&ui, .unreachable, for: .runSelfTest, language: .en)
        XCTAssertEqual(ui.message?.text, t(.msgUnreachable))
    }

    /// `debug press` refuses what needs an administrator: the list here and the effects must agree.
    func testNeedsAdministratorNamesExactlyTheControlsThatAskTheHelper() {
        for name in WindowSamples.names {
            for page in WindowPage.allCases {
                guard var made = S.sample(name) else { return XCTFail(name) }
                made.ui.page = page
                let content = WindowModel.build(made.input, ui: made.ui)
                for control in content.controls where control.enabled {
                    var ui = made.ui
                    var effects = WindowModel.reduce(&ui, control.action, input: made.input)
                    if ui.pending != nil, made.ui.pending == nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
                    let asks = effects.contains { if case .adminRequest = $0 { return true } else { return false } }
                    XCTAssertEqual(WindowModel.needsAdministrator(control.action, pending: made.ui.pending), asks,
                                   "\(name) \(page): \(control.id)")
                }
            }
        }
        XCTAssertTrue(WindowModel.needsAdministrator(.confirm, pending: .setEnabled(false)), "a yes counts as what it answers")
        XCTAssertFalse(WindowModel.needsAdministrator(.confirm, pending: .restartApps([S.chrome])))
        XCTAssertFalse(WindowModel.needsAdministrator(.confirm, pending: nil))
    }

    /// Every request a control can send is one the helper's own decoder takes: it travels as the
    /// helper reads it, and passes every check of its fields.
    func testEveryRequestTheWindowSendsIsOneTheHelperAccepts() throws {
        var sent = 0
        for name in WindowSamples.names {
            for page in WindowPage.allCases {
                guard var made = S.sample(name) else { return XCTFail(name) }
                made.ui.page = page
                let content = WindowModel.build(made.input, ui: made.ui)
                for control in content.controls where control.enabled {
                    var ui = made.ui
                    var effects = WindowModel.reduce(&ui, control.action, input: made.input)
                    if ui.pending != nil, made.ui.pending == nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
                    for case .adminRequest(let request) in effects {
                        let wire = HelperRequest.admin(request, authorization: AdminAuthorization(externalForm: Data(repeating: 7, count: 32)))
                        let data = try HelperChannel.encode(wire)
                        let back = try HelperChannel.decodeRequest(data, catalog: S.zones, userHome: S.home)
                        XCTAssertEqual(back, wire, "\(name) \(page): \(control.id)")
                        sent += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(sent, 50, "the samples reach the requests")
    }

    /// Every command the window hands to the agent "as the command line would" is one the
    /// command line's protocol takes, and comes back from it unchanged.
    func testEveryCommandTheWindowSendsIsOneTheProtocolAccepts() throws {
        var sent: Set<String> = []
        for name in WindowSamples.names {
            for page in WindowPage.allCases {
                guard var made = S.sample(name) else { return XCTFail(name) }
                made.ui.page = page
                let content = WindowModel.build(made.input, ui: made.ui)
                for control in content.controls where control.enabled {
                    var ui = made.ui
                    var effects = WindowModel.reduce(&ui, control.action, input: made.input)
                    if ui.pending != nil, made.ui.pending == nil { effects += WindowModel.reduce(&ui, .confirm, input: made.input) }
                    for case .service(let command) in effects {
                        let request = CLIRequest(id: "0F8FAD5B-D9CB-469F-A165-70867728950E", createdAt: S.now, command: command)
                        let data = try CLIProtocol.encode(request)
                        XCTAssertEqual(try CLIProtocol.decode(data, now: S.now).command, command, "\(name) \(page): \(control.id)")
                        sent.insert("\(command)")
                    }
                }
            }
        }
        XCTAssertEqual(sent.count, 2, "the environment check and quitting: \(sent)")
    }

    // MARK: Questions

    func testWhatLosesSomethingAsksFirst() {
        for action in [WindowAction.restartApps([S.chrome]), .setEnabled(false), .setManualZone("Europe/Berlin"), .quit] {
            var (input, ui) = sample()
            input.language = .en
            XCTAssertEqual(WindowModel.reduce(&ui, action, input: input), [], "\(action)")
            XCTAssertEqual(ui.pending, action)
            XCTAssertNotNil(WindowModel.build(input, ui: ui).confirmation, "\(action)")
            // While it is open nothing else is taken.
            XCTAssertEqual(WindowModel.reduce(&ui, .checkExitNow, input: input), [])
            XCTAssertEqual(WindowModel.reduce(&ui, .dismissConfirmation, input: input), [])
            XCTAssertNil(ui.pending)
        }
        for action in [WindowAction.setEnabled(true), .followExit, .unprotect(S.chrome), .protect(S.slack, path: "/Applications/Slack.app")] {
            var (input, ui) = sample()
            if case .setEnabled = action { input = sample("off").input }
            if case .followExit = action { input = sample("stoppedFollowing").input }
            XCTAssertFalse(WindowModel.reduce(&ui, action, input: input).isEmpty, "\(action): the administrator's dialog asks")
            XCTAssertNil(ui.pending)
        }
        XCTAssertEqual(click(.restartApps([S.chrome, S.slack]), in: "needsRestart").effects, [.relaunch([S.chrome, S.slack])])
        XCTAssertEqual(click(.restartApps([])).effects, [])
    }

    func testTheQuestionsSayWhatHappens() throws {
        let made = try XCTUnwrap(WindowSamples.content("confirm", language: .en))
        XCTAssertEqual(made.confirmation?.title, "Restart Google Chrome?")
        var (input, ui) = sample()
        ui.pending = .setManualZone("Europe/Berlin")
        XCTAssertEqual(WindowModel.build(input, ui: ui).confirmation?.title, "Set the time zone to Berlin by hand?")
        ui.pending = .setEnabled(false)
        XCTAssertEqual(WindowModel.build(input, ui: ui).confirmation?.confirm.style, .destructive)
        input.language = .zhHans
        ui.pending = .setManualZone("Europe/Berlin")
        XCTAssertEqual(WindowModel.build(input, ui: ui).confirmation?.title, "手动把时区设为 柏林？")
    }

    // MARK: The agent's own things, and outside the window

    func testTheAgentsOwnThingsAndWhatIsOpened() {
        XCTAssertEqual(click(.checkExitNow).effects, [.checkExit])
        XCTAssertEqual(click(.runSelfTest).effects, [.runSelfTest])
        XCTAssertEqual(click(.runSelfTest, in: "checkRunning").effects, [], "one at a time")
        XCTAssertEqual(click(.runSelfTest, in: "connecting").effects, [], "it asks the helper")
        XCTAssertEqual(click(.dismissMigrationNotes, in: "migrated").effects, [.dismissMigrationNotes])
        XCTAssertEqual(click(.openSettings(.loginItems)).effects, [.openSettings(.loginItems)])
        // "Check Again" on launchd's job (0.4.1): the agent looks at it now.
        XCTAssertEqual(click(.checkAgentJob).effects, [.checkAgentJob])
        XCTAssertEqual(click(.checkAgentJob, in: "checkRunning").effects, [.checkAgentJob], "nothing of the helper's to wait for")
        // "Restore Background Job" (0.4.2): the agent puts the job's file back and has launchd load it.
        XCTAssertEqual(click(.restoreAgentJob, in: "agentJobMissing").effects, [.restoreAgentJob])
        XCTAssertFalse(WindowModel.needsAdministrator(.restoreAgentJob), "the user's own file: no administrator")
        // As every control that needs no administrator and runs no program of another's: the user's
        // own file, which any program of the user could write itself (`WindowModel.needsRealClick`).
        XCTAssertFalse(WindowModel.needsRealClick(.restoreAgentJob), "`debug press` can use it, as any program of the user could write the file")
        var ui = WindowUIState()
        WindowModel.received(&ui, .jobRestore(.loaded), for: .restoreAgentJob, language: .en)
        XCTAssertEqual(ui.message?.tone, .good)
        XCTAssertEqual(ui.message?.text, "ZoneCloak's background job is back.")
        WindowModel.received(&ui, .jobRestore(.loaded), for: .restoreAgentJob, language: .zhHans)
        XCTAssertEqual(ui.message?.text, "后台任务已恢复。")
        // The file is back and launchd was not asked: the job is switched off in Login Items.
        WindowModel.received(&ui, .jobRestore(.switchedOff), for: .restoreAgentJob, language: .en)
        XCTAssertEqual(ui.message?.tone, .attention)
        XCTAssertEqual(ui.message?.text,
                       "The background job's file is back, but ZoneCloak is switched off in Login Items. Turn on ZoneCloak under Allow in the Background.")
        // The file is back and launchd did not load it (or its switch could not be read): not "back".
        for loading in [AgentJobRestore.Loading.notLoaded, .switchUnread] {
            WindowModel.received(&ui, .jobRestore(loading), for: .restoreAgentJob, language: .en)
            XCTAssertEqual(ui.message?.tone, .attention)
            XCTAssertEqual(ui.message?.text, "The background job's file is back, but the job does not run yet. Log out and back in to start it.")
        }
        // Not put back: the install command where the build has one, the published installer where it has none.
        WindowModel.received(&ui, .jobRestore(nil), for: .restoreAgentJob, language: .en)
        XCTAssertEqual(ui.message?.tone, .attention)
        XCTAssertEqual(ui.message?.text,
                       "The background job could not be put back. Copy the install command and run it in Terminal; it puts the job back.")
        WindowModel.received(&ui, .jobRestore(nil), for: .restoreAgentJob, language: .en, installCommand: false)
        XCTAssertEqual(ui.message?.tone, .attention)
        XCTAssertFalse(ui.message?.text.contains("install command") ?? true, ui.message?.text ?? "")
        XCTAssertEqual(ui.message?.text,
                       "The background job could not be put back. Install ZoneCloak again: run the install.sh published with this build in Terminal, or install a release with the command on the releases page.")
        // An answer that says nothing of launchd is no restore.
        WindowModel.received(&ui, .done, for: .restoreAgentJob, language: .en)
        XCTAssertNotEqual(ui.message?.tone, .good)
        XCTAssertEqual(click(.openSettings(.locationServices)).effects, [.openSettings(.locationServices)])
        XCTAssertEqual(click(.openApp(path: "/Applications/Clash Verge.app")).effects, [.openApp(path: "/Applications/Clash Verge.app")])
        XCTAssertEqual(click(.openURL("https://example.com/")).effects, [.openURL("https://example.com/")])
        XCTAssertEqual(click(.copy("text")).effects, [.copy("text")])
        XCTAssertEqual(click(.pickOtherApp).effects, [.pickApp])
        let quit = click(.quit)
        XCTAssertEqual(quit.effects, [.service(.quit(handover: false))])
        XCTAssertEqual(quit.ui.message?.tone, .busy)
    }

    func testTheEnvironmentCheckRunsFromAnyPageAndShowsOnTheCheckPage() {
        let outcome = click(.runEnvironmentCheck)
        XCTAssertEqual(outcome.effects, [.service(.environment(json: false))])
        XCTAssertEqual(outcome.ui.page, .check)
        XCTAssertEqual(click(.runEnvironmentCheck, in: "environmentRunning").effects, [])
        XCTAssertEqual(click(.copyEnvironmentReport).effects, [], "nothing found yet")
        guard case .copyTransient? = click(.copyEnvironmentReport, in: "environmentFound").effects.first else { return XCTFail() }
    }

    func testSearchingAndMovingAbout() {
        var (input, ui) = sample()
        _ = WindowModel.reduce(&ui, .setQuery(.app, "sla"), input: input)
        XCTAssertEqual(ui.appQuery, "sla")
        _ = WindowModel.reduce(&ui, .protect(S.slack, path: "/Applications/Slack.app"), input: input)
        XCTAssertEqual(ui.appQuery, "", "a choice made empties the search")
        ui = WindowUIState()
        _ = WindowModel.reduce(&ui, .setQuery(.zone, "ber"), input: input)
        XCTAssertEqual(ui.zoneQuery, "ber")
        _ = WindowModel.reduce(&ui, .setManualZone("Europe/Berlin"), input: input)
        _ = WindowModel.reduce(&ui, .confirm, input: input)
        XCTAssertEqual(ui.zoneQuery, "")
        ui.message = WindowUIState.Message(text: "x", tone: .good)
        input.language = .en
        _ = WindowModel.reduce(&ui, .dismissMessage, input: input)
        XCTAssertNil(ui.message)
        ui.pending = .quit
        WindowModel.closed(&ui)
        XCTAssertNil(ui.pending, "closing the window says no")
    }

    func testNothingIsAskedOfAHelperThatDoesNotAnswer() {
        for name in ["frozenByAgent", "connecting"] {
            for action in [WindowAction.setEnabled(false), .unprotect(S.chrome), .followExit, .applyFix(.genericComputerName)] {
                let outcome = click(action, in: name)
                XCTAssertEqual(outcome.effects, [], "\(name) \(action)")
                XCTAssertFalse(outcome.ui.awaitingAdministrator)
            }
            XCTAssertEqual(click(.setEnabled(false), in: name).ui.message?.text, Strings.text(.msgHelperSilent, .en))
        }
    }
}
