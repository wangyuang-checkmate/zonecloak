import XCTest
@testable import ZCCore

/// The pages of the 0.3.0 window as `WindowModel` builds them: what each says in each state, and
/// which control does what.
final class WindowPages03Tests: XCTestCase {
    private typealias S = WindowSamples

    private func build(_ input: WindowInput03, _ page: WindowPage, pending: WindowAction? = nil, waiting: Bool = false) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        ui.pending = pending
        ui.awaitingAdministrator = waiting
        return WindowModel.build(input, ui: ui)
    }

    private func sample(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> WindowInput03 {
        guard let made = S.sample(name) else {
            XCTFail("no sample \(name)", file: file, line: line)
            return S.input(S.helper())
        }
        return made.input
    }

    private func rows(_ content: WindowContent, _ section: String) -> [WindowRow] {
        content.sections.first { $0.id == section }?.rows ?? []
    }

    /// The fixes behind the Overview's "Privacy Fixes" summary row.
    private func fixRows(_ content: WindowContent) -> [WindowRow] {
        for case .summary(let item) in rows(content, "overview.fixes") { return item.rows }
        return []
    }

    private func value(_ content: WindowContent, _ id: String) -> String? {
        for case .value(let item) in content.allRows where item.id == id { return item.value }
        return nil
    }

    private func note(_ content: WindowContent, _ id: String) -> NoteItem? {
        for case .note(let item) in content.allRows + content.banners.map({ .note($0) }) where item.id == id { return item }
        return nil
    }

    private func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, .en, parameters) }

    // MARK: The headline

    func testTheHeadlineOfEachSample() {
        let expected: [String: ProtectionHeadline] = [
            "configured": .protected, "fresh": .nothingProtected, "frozen": .frozen, "thawing": .thawing,
            "frozenByAgent": .frozenByAgent, "connecting": .connecting, "off": .off, "needsRestart": .protected,
            "unstable": .frozen, "stoppedFollowing": .frozen, "manualZone": .protected, "direct": .frozen, "notAccepted": .frozen,
            "locationServices": .frozen, "clientLocked": .frozen, "notInstalled": .notInstalled, "helperSilent": .helperSilent,
            "sessionEnding": .sessionEnding, "exitNotTaken": .frozen,
        ]
        for (name, headline) in expected {
            XCTAssertEqual(ProtectionHeadline(sample(name)), headline, name)
        }
    }

    func testTheHeadlineGoesBySwitchThenHelperThenListThenLock() {
        // Off, as the helper last said, whatever else holds: an empty list, a lock, a silence.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(enabled: false, frozen: true, reasons: [.noTunnel]), silent: 60)), .off)
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(enabled: false, apps: []))), .off, "switching it on comes first")
        // Nothing to freeze: no claim that apps are frozen or protected.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(apps: [], frozen: true, reasons: [.noTunnel]))), .nothingProtected)
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(apps: []), silent: 60)), .nothingProtected)
        // Silent for the limit: the agent freezes; before that, the last word stands.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(), silent: ProtectionSnapshot.helperSilenceLimit)), .frozenByAgent)
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(), silent: ProtectionSnapshot.helperSilenceLimit - 1)), .protected)
        // Never heard from: waiting, then frozen by the agent (it keeps the list the helper last gave, or none).
        XCTAssertEqual(ProtectionHeadline(S.input(nil, silent: 2)), .connecting)
        XCTAssertEqual(ProtectionHeadline(S.input(nil, silent: 20)), .frozenByAgent)
        // Frozen with nothing wrong any more: the thaw delay.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(frozen: true))), .thawing)
        XCTAssertTrue(ProtectionHeadline.thawing.appsStopped)
        XCTAssertFalse(ProtectionHeadline.nothingProtected.appsStopped)
    }

    /// The 0.3.1 headlines (field review INST-1, W5, LOCK-6): never "frozen" for apps nothing freezes.
    func testWhatIsSaidWhenThereIsNoHelperOrTheSessionEnds() {
        // Never installed, whatever else the agent saw: the list it kept, a long silence.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(), silent: 60, installed: false)), .notInstalled)
        XCTAssertEqual(ProtectionHeadline(S.input(nil, silent: 2, installed: false)), .notInstalled)
        // Installed, silent for the limit, and nothing to freeze in its place: the helper is silent.
        XCTAssertEqual(ProtectionHeadline(S.input(nil, silent: 20, holdsApps: false)), .helperSilent)
        XCTAssertEqual(ProtectionHeadline(S.input(nil, silent: 2, holdsApps: false)), .connecting, "not silent for long yet")
        // The session is ending: the lock is suspended, whatever it shows.
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(frozen: true, reasons: [.noTunnel], sessionEnding: true))), .sessionEnding)
        XCTAssertEqual(ProtectionHeadline(S.input(S.helper(enabled: false, sessionEnding: true))), .off)
        for headline in [ProtectionHeadline.notInstalled, .helperSilent, .sessionEnding, .connecting] {
            XCTAssertFalse(headline.appsStopped, "\(headline)")
        }
        // The menu has a line of its own for each.
        let lines = ProtectionHeadline.allCases.map { Strings.text(MenuModel.headlineKey($0), .en) }
        XCTAssertEqual(Set(lines).count, lines.count)
    }

    /// A copy that was never installed shows the install command and one way to run it: no
    /// Login Items (there is no helper to allow), no frozen apps, no fixes (field review INST-1).
    func testACopyThatWasNeverInstalledShowsTheInstallCommand() throws {
        let page = build(sample("notInstalled"), .overview)
        let header = try XCTUnwrap(page.header)
        XCTAssertEqual(header.title, t(.hlNotInstalledTitle))
        XCTAssertEqual(header.kind, .problem)
        XCTAssertNil(header.action, "the buttons are those of the card, once")
        XCTAssertEqual(page.sections.map(\.id), ["overview.install"], "one card: no Issues, no Connection, no fixes")
        XCTAssertEqual(page.sections.first?.title, t(.adInstallTitle))
        XCTAssertEqual(page.control("overview.todo.install.terminal")?.action, .openApp(path: WindowModel.terminalPath))
        let command = "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.3.0/install.sh | bash"
        XCTAssertEqual(WindowModel.installCommand(repository: "example/zonecloak", version: "0.3.0"), command)
        let rows = page.allRows
        XCTAssertTrue(rows.contains { if case .text(let item) = $0 { return item.id == "overview.status.command" && item.text == command }
                                      return false })
        let install = Page(input: sample("notInstalled"), ui: WindowUIState()).advice(.install)
        XCTAssertEqual(install.actions.map(\.action), [.copy(command), .openApp(path: WindowModel.terminalPath),
                                                        .openURL("https://github.com/example/zonecloak/releases")])
        XCTAssertEqual(install.actions.map(\.style), [.normal, .prominent, .borderless], "Terminal is the step; the releases page a link")
        let text = page.render().joined(separator: "\n")
        for absent in [t(.adHelperTitle), t(.hlAgentTitle), t(.hlFrozenTitle), "Login Items"] {
            XCTAssertFalse(text.contains(absent), absent)
        }
        // A development build has no release to point to: no command, no broken link.
        XCTAssertNil(WindowModel.installCommand(repository: "example/zonecloak", version: "0.3.1-dev"))
        XCTAssertNil(WindowModel.installCommand(repository: nil, version: "0.3.0"))
    }

    /// A frozen Overview always has a way out: switching protection off (an administrator's word).
    func testAFrozenOverviewOffersToSwitchProtectionOff() throws {
        for name in ["frozen", "unstable", "direct", "notAccepted", "locationServices", "clientLocked", "exitNotTaken"] {
            let page = build(sample(name), .overview)
            XCTAssertEqual(page.control("overview.status.off")?.action, .setEnabled(false), name)
            // The last row of the Issues, quiet: no longer in the header.
            guard case .actions(let id, let items)? = rows(page, "overview.issues").last else { XCTFail(name); continue }
            XCTAssertEqual(id, "overview.issues.off", name)
            XCTAssertEqual(items.map(\.id), ["overview.status.off"], name)
            XCTAssertEqual(items.map(\.style), [.borderless], name)
            XCTAssertEqual(items.first?.title, "Turn Off Protection…")
            XCTAssertNotEqual(page.header?.action?.id, "overview.status.off", name)
        }
        // Not while protected: there is nothing to escape from.
        XCTAssertNil(build(sample("configured"), .overview).control("overview.status.off"))
        // A question first: it loses the protection.
        var ui = WindowUIState()
        _ = WindowModel.reduce(&ui, .setEnabled(false), input: sample("frozen"))
        XCTAssertNotNil(ui.pending)
    }

    /// The exit's state says when nothing is being checked, and why (field review CI-4).
    func testAnExitNotBeingCheckedSaysSo() {
        let frozen = build(sample("frozen"), .overview)
        XCTAssertEqual(value(frozen, "overview.exit.state"), t(.exNotChecked))
        XCTAssertNil(frozen.control("overview.exit.check"), "Check Now is hidden while it cannot run")
        XCTAssertEqual(value(build(sample("exitNotTaken"), .overview), "overview.exit.state"), t(.exNotAccepted))
    }

    /// The located exit, refused again, has its step; its button checks again after another node
    /// was chosen (field review W3).
    func testAnExitTheHelperKeepsRefusingHasItsStep() {
        let input = sample("exitNotTaken")
        XCTAssertEqual(input.protection.whatToDo, [.exitNotTaken])
        let made = Page(input: input, ui: WindowUIState()).advice(.exitNotTaken)
        XCTAssertEqual(made.id, "overview.todo.nottaken")
        XCTAssertEqual(made.title, t(.adNotTakenTitle))
        XCTAssertEqual(made.text, t(.rExitUnconfirmed), "the why is the reason it speaks for")
        XCTAssertEqual(made.info, t(.adNotTakenText, ["client": "Clash Verge Rev"]))
        XCTAssertEqual(build(input, .overview).control("overview.exit.check")?.enabled, true)
    }

    /// A helper that has just started holds its lock frozen with no reason and no clear period:
    /// nothing has been checked yet. That is not "everything is in order again".
    func testAHelperThatHasJustStartedIsNotSaidToBeThawing() {
        var record = HelperRecord()
        record.protectedApps = S.usualApps
        record.acceptedZone = "Asia/Tokyo"
        let started = HelperStatus(record: record, lock: LockState.fresh(at: S.now), exit: .unconfirmed, fixes: S.usualFixes,
                                   cannotHide: [])
        var input = S.input(started, exit: .unconfirmed)
        input.language = .en
        XCTAssertEqual(ProtectionHeadline(input), .frozen)
        XCTAssertTrue(ProtectionHeadline(input).appsStopped)
        XCTAssertNotEqual(build(input, .overview).header?.title, t(.hlThawingTitle))
        // The menu says frozen, and gives no "Why:" with nothing after it.
        let lines = MenuModel.render(MenuModel.build(input))
        XCTAssertEqual(lines.first, Strings.text(.menuHeadFrozen, .en))
        XCTAssertFalse(lines.contains { $0.hasPrefix("Why") }, "\(lines)")
        XCTAssertEqual(MenuModel.statusMark(input), " Paused")
        XCTAssertEqual(MenuModel.statusState(input), .paused)
    }

    // MARK: Overview

    func testTheOverviewSaysFirstHowTheProtectionStands() throws {
        // Protected: the header with the clock of the verified VPN location, then Connection and
        // the fixes only.
        let protected = build(sample("configured"), .overview)
        XCTAssertEqual(protected.header?.kind, .protected)
        XCTAssertEqual(protected.header?.title, t(.hlProtectedTitle))
        XCTAssertEqual(protected.header?.clock, StatusHeader.Clock(zone: "Asia/Tokyo", city: "Tokyo"))
        XCTAssertNil(protected.header?.action)
        XCTAssertEqual(protected.sections.map(\.id), ["overview.connection", "overview.fixes"], "nothing wrong: no Issues")

        let off = build(sample("off"), .overview)
        XCTAssertEqual(off.header?.kind, .off)
        XCTAssertEqual(off.header?.title, t(.hlOffTitle))
        XCTAssertEqual(off.header?.action?.id, "overview.status.on")
        XCTAssertEqual(off.header?.action?.title, "Turn On", "no password is asked: no ellipsis")
        XCTAssertEqual(off.control("overview.status.on")?.action, .setEnabled(true))
        XCTAssertNil(off.control("overview.exit.check"), "no Check Now while off")
        XCTAssertNil(off.header?.clock)

        // Nothing protected yet: the suggestions on the Overview itself, no Issues.
        let fresh = build(sample("fresh"), .overview)
        XCTAssertEqual(fresh.header?.title, t(.hlChooseAppsTitle))
        XCTAssertEqual(fresh.sections.map(\.id), ["overview.suggest", "overview.connection", "overview.fixes"])
        XCTAssertEqual(fresh.control("apps.suggest.protect")?.action, .protectPicked)
        XCTAssertNil(fresh.control("overview.status.apps"), "the suggestions are the way")
        // With nothing to suggest, the way to the Apps page.
        var bare = sample("fresh")
        bare.installed = []
        XCTAssertEqual(build(bare, .overview).header?.action?.action, .go(.apps))
        XCTAssertEqual(build(bare, .overview).control("overview.status.apps")?.action, .go(.apps))

        let agent = build(sample("frozenByAgent"), .overview)
        XCTAssertEqual(agent.header?.kind, .paused)
        XCTAssertNil(agent.allRows.first { $0.id.hasPrefix("overview.reasons") }, "the helper's reasons are not current while it is silent")

        // The helper silent with nothing to pause: the header is the advice.
        let silent = build(sample("helperSilent"), .overview)
        XCTAssertEqual(silent.header?.kind, .problem)
        XCTAssertEqual(silent.header?.title, "Allow ZoneCloak in Login Items")
        XCTAssertEqual(silent.header?.action?.id, "overview.todo.helper.settings")
        XCTAssertEqual(silent.header?.action?.action, .openSettings(.loginItems))
        XCTAssertNotNil(silent.header?.info, "the path in System Settings is behind the ⓘ")
        XCTAssertNil(note(silent, "overview.todo.helper"), "said once, in the header")
    }

    /// One list of Issues: a reason a fix speaks for is not said again; one no fix speaks for is
    /// said in the paused header (the lock's own words), or as a row of its own by kind.
    func testTheReasonsNoFixSpeaksForAreSaidOnce() throws {
        let made = build(sample("frozen"), .overview)
        XCTAssertEqual(made.sections.first?.id, "overview.issues")
        XCTAssertEqual(made.sections.first?.title, "Issues")
        XCTAssertNil(made.allRows.first { $0.id.hasPrefix("overview.reasons") }, "TUN covers no tunnel and DNS; the exit is in the header")
        XCTAssertEqual(made.header?.subtitle, t(.rExitUnconfirmed) + " " + t(.hlFrozenText))
        XCTAssertNil(made.header?.action, "the fixes are listed below it")
        XCTAssertEqual(note(made, "overview.todo.tun")?.text, t(.rClientTunOff), "the why of the fix")
        let zh = try XCTUnwrap(WindowSamples.content("frozen", language: .zhHans))
        XCTAssertEqual(zh.header?.subtitle, Strings.text(.rExitUnconfirmed, .zhHans) + Strings.text(.hlFrozenText, .zhHans),
                       "Chinese sentences follow each other without a space")
        // Not paused (the session is ending): what no fix speaks for is a row, by kind.
        let ending = build(S.input(S.helper(frozen: true, reasons: [.noTunnel, .sleeping, .wakeUnverified], sessionEnding: true)), .overview)
        let groups = rows(ending, "overview.issues").compactMap { row -> NoteItem? in
            if case .note(let item) = row, item.id.hasPrefix("overview.reasons") { return item }
            return nil
        }
        XCTAssertEqual(groups.map(\.id), ["overview.reasons.power"])
        XCTAssertEqual(groups.map(\.title), [t(.kindPower)])
        XCTAssertEqual(groups.first?.text, t(.rSleeping) + " " + t(.rWakeUnverified))
    }

    func testEveryReasonAndEveryKindHasItsOwnSentence() {
        let reasons = LockReason.allCases.map(Page.reasonKey)
        XCTAssertEqual(Set(reasons).count, LockReason.allCases.count)
        let kinds = LockReasonKind.allCases.map(Page.kindKey)
        XCTAssertEqual(Set(kinds).count, LockReasonKind.allCases.count)
        for language in Language.allCases {
            XCTAssertEqual(Set(reasons.map { Strings.text($0, language) }).count, reasons.count, "no two reasons read the same")
            XCTAssertEqual(Set(kinds.map { Strings.text($0, language) }).count, kinds.count)
        }
    }

    /// Each piece of advice in words, with the one click that deals with it where there is one.
    func testEveryAdviceHasItsWordsAndItsOneClick() throws {
        let input = sample("configured")
        let page = Page(input: input, ui: WindowUIState())
        let client = WindowAction.openApp(path: "/Applications/Clash Verge.app")
        let expected: [(Advice, String, [WindowAction])] = [
            (.install, "install", [.copy("curl -fsSL https://github.com/example/zonecloak/releases/download/v0.3.0/install.sh | bash"),
                                   .openApp(path: "/System/Applications/Utilities/Terminal.app"),
                                   .openURL("https://github.com/example/zonecloak/releases")]),
            (.exitNotTaken, "nottaken", [client, .checkExitNow]),
            (.stopZoneChanges, "zoneguard", []),
            (.enableHelperInLoginItems, "helper", [.openSettings(.loginItems)]),
            (.enableAgentInLoginItems, "agent", [.openSettings(.loginItems)]),
            (.agentJobNotRunning, "agentjob", [.openSettings(.loginItems), .checkAgentJob]),
            // 0.4.2: one click puts it back; the install command stays as the way round.
            (.restoreAgentJob, "agentjobmissing", [.restoreAgentJob]),
            (.reinstall, "reinstall", [.openURL("https://github.com/example/zonecloak/releases")]),
            (.connectVPN, "connect", [client]),
            (.turnOnTUN, "tun", [client]),
            (.switchClientToGlobal, "global", [client]),
            (.enableFakeIP, "fakeip", [client]),
            (.routeDNSThroughVPN, "dns", [client]),
            (.routeIPv6ThroughVPN, "ipv6", [client]),
            (.pinOneNode, "node", [client]),
            (.chooseAnotherNode, "another", [client, .checkExitNow]),
            (.followAgain, "follow", [.followExit]),
            (.turnOffLocationServices, "location", [.openSettings(.locationServices)]),
            (.restartApps([S.chrome, S.slack]), "restart", [.restartApps([S.chrome, S.slack])]),
        ]
        XCTAssertEqual(Set(expected.map(\.1)).count, expected.count)
        var titles: Set<String> = []
        for (advice, key, actions) in expected {
            let made = page.advice(advice)
            XCTAssertEqual(made.id, "overview.todo.\(key)")
            XCTAssertEqual(made.actions.map(\.action), actions, key)
            XCTAssertEqual(made.tone, .attention)
            XCTAssertFalse(made.text.isEmpty)
            titles.insert(try XCTUnwrap(made.title))
        }
        // No two pieces of advice read the same, but for the two Login Items switches: the user
        // sees one name for ZoneCloak in System Settings (r6-6 §4.4).
        XCTAssertEqual(t(.adHelperTitle), t(.adAgentTitle))
        XCTAssertEqual(titles.count, expected.count - 1, "no two pieces of advice read the same")
        XCTAssertEqual(page.advice(.restartApps([S.chrome, S.slack])).title, "Restart Google Chrome, Slack")
        // What only the client can change names it when it was recognised, and says "your client" otherwise.
        XCTAssertTrue(try XCTUnwrap(page.advice(.turnOnTUN).info).hasPrefix("In Clash Verge Rev, "))
        var unknown = input
        unknown.client = nil
        XCTAssertTrue(try XCTUnwrap(Page(input: unknown, ui: WindowUIState()).advice(.turnOnTUN).info).hasPrefix("In your VPN client, "))
        XCTAssertEqual(Page(input: unknown, ui: WindowUIState()).advice(.connectVPN).title, "Connect VPN Client")
        XCTAssertTrue(try XCTUnwrap(Page(input: unknown, ui: WindowUIState()).advice(.enableFakeIP).info).hasPrefix("Your VPN client "),
                      "a sentence starts with a capital")
        XCTAssertEqual(Page(input: unknown, ui: WindowUIState()).advice(.turnOnTUN).actions, [], "nothing to open")
        // The job put back (0.4.2): its button first and prominent, with an id `debug press` can name.
        let restore = page.advice(.restoreAgentJob)
        XCTAssertEqual(restore.actions.map(\.id), ["overview.todo.agentjobmissing.restore"])
        XCTAssertEqual(restore.actions.map(\.style), [.prominent])
        XCTAssertEqual(restore.title, "Background Item Missing")
        XCTAssertEqual(restore.actions.first?.title, "Restore")
        // The way round, folded into the row's Details.
        XCTAssertEqual(restore.details?.id, "overview.todo.agentjobmissing.details")
        guard case .actions(_, let other)? = restore.details?.rows.first else { return XCTFail("no Details") }
        XCTAssertEqual(other.map(\.id), ["overview.todo.agentjobmissing.copy"])
        XCTAssertEqual(other.first?.title, "Copy Install Command")
        XCTAssertFalse(restore.actions.contains { $0.action == .openApp(path: WindowModel.terminalPath) }, "no Terminal")
        // A build with no install command to copy: the releases page in its place.
        var devBuild = input
        devBuild.version = "0.4.2-dev"
        let dev = Page(input: devBuild, ui: WindowUIState()).advice(.restoreAgentJob)
        XCTAssertEqual(dev.actions.map(\.action), [.restoreAgentJob])
        XCTAssertEqual(dev.details?.rows.flatMap { row -> [WindowAction] in
            if case .actions(_, let items) = row { return items.map(\.action) }
            return []
        }, [.openURL("https://github.com/example/zonecloak/releases")])
        var chinese = input
        chinese.language = .zhHans
        let zh = Page(input: chinese, ui: WindowUIState()).advice(.restoreAgentJob)
        XCTAssertEqual(zh.title, "后台项目缺失")
        XCTAssertEqual(zh.actions.first?.title, "恢复")
        // Without a known releases page, reinstalling is said, not linked.
        unknown.repository = nil
        XCTAssertEqual(Page(input: unknown, ui: WindowUIState()).advice(.reinstall).actions, [])
    }

    /// A core nobody's app started is believed (a mihomo started by hand that the system proxy
    /// points at) while a recognised client runs beside it with its own TUN on. The advice is about
    /// that core: it must not name the client that runs beside it, nor offer to open it.
    func testAdviceAboutACoreOfNoKnownClientDoesNotNameTheClientRunningBesideIt() throws {
        let said = ClientState(mode: .rule, tunEnabled: false, globalNode: nil)
        let helper = S.helper(frozen: true, reasons: [.clientNotGlobal, .clientTunOff, .exitUnconfirmed], exit: .unconfirmed)
        func input(_ status: ClientObservation.Status, _ language: Language = .en) -> WindowInput03 {
            var made = S.input(helper, client: ClientObservation(running: ["hiddify"], status: status), exit: .unconfirmed)
            made.installed.append(AppCandidate(bundleID: "app.hiddify.com", name: "Hiddify", path: "/Applications/Hiddify.app", isRunning: true))
            made.language = language
            return made
        }
        let hiddify = WindowAction.openApp(path: "/Applications/Hiddify.app")
        let ofTheClient: [Advice] = [.turnOnTUN, .switchClientToGlobal, .connectVPN, .enableFakeIP, .routeDNSThroughVPN, .routeIPv6ThroughVPN,
                                     .pinOneNode, .chooseAnotherNode, .exitNotTaken]

        let byHand = ClientObservation.Status.read(said, core: .mihomo, clientID: nil, source: .commandLine)
        for advice in ofTheClient {
            let made = Page(input: input(byHand), ui: WindowUIState()).advice(advice)
            let info = try XCTUnwrap(made.info)
            XCTAssertTrue(info.contains("your VPN client") || info.contains("Your VPN client"), info)
            for said in [made.title ?? "", made.text, info] { XCTAssertFalse(said.contains("Hiddify"), said) }
            XCTAssertFalse(made.actions.map(\.action).contains(hiddify), "\(advice): the button would open the wrong program")
            let chinese = Page(input: input(byHand, .zhHans), ui: WindowUIState()).advice(advice)
            let zhInfo = try XCTUnwrap(chinese.info)
            XCTAssertTrue(zhInfo.contains("VPN 客户端"), zhInfo)
            for said in [chinese.title ?? "", chinese.text, zhInfo] { XCTAssertFalse(said.contains("Hiddify"), said) }
        }
        // The overview as a whole: the step is there, and the section about the client names the
        // core by its kind, as for any core nobody's app started.
        let overview = build(input(byHand), .overview)
        XCTAssertTrue(try XCTUnwrap(note(overview, "overview.todo.tun")?.info).contains("go through your VPN client"))
        XCTAssertTrue(try XCTUnwrap(note(overview, "overview.todo.global")?.info).hasPrefix("In your VPN client, "))
        XCTAssertEqual(value(overview, "overview.client.name"), "mihomo")
        XCTAssertFalse(overview.render().joined(separator: "\n").contains("Hiddify"), "nothing on the page is about Hiddify")

        // An answer that is the client's own names it and opens it, as before.
        let own = ClientObservation.Status.read(said, core: .singbox, clientID: "hiddify", source: .settingsFile)
        XCTAssertTrue(try XCTUnwrap(Page(input: input(own), ui: WindowUIState()).advice(.turnOnTUN).info).contains("go through Hiddify"))
        XCTAssertEqual(Page(input: input(own), ui: WindowUIState()).advice(.turnOnTUN).actions.map(\.action), [hiddify])
        // So does a client that runs while nothing was read: it is all there is to name.
        for status in [ClientObservation.Status.noInterface, .locked, .conflicting] {
            let page = Page(input: input(status), ui: WindowUIState())
            XCTAssertEqual(page.advice(.connectVPN).title, "Connect Hiddify", "\(status)")
            XCTAssertEqual(page.advice(.connectVPN).actions.map(\.action), [hiddify], "\(status)")
            XCTAssertEqual(value(build(input(status), .overview), "overview.client.name"), "Hiddify", "\(status)")
        }
    }

    /// A client with its TUN off whose answer keeps the apps frozen while a tunnel holds the route:
    /// it is believed because the system proxy points at it beside another VPN
    /// (`ClientProbe.examine`). Turning that system proxy off is a way out as well, and the advice
    /// says so; where no tunnel holds the route it is none, and the advice does not.
    func testBesideAnotherVPNTheTUNAdviceAlsoOffersTurningTheSystemProxyOff() {
        func advice(_ reasons: [LockReason], _ language: Language = .en) -> NoteItem {
            var made = S.input(S.helper(frozen: true, reasons: reasons, exit: .unconfirmed), client: S.client(.rule, tun: false),
                               exit: .unconfirmed)
            made.language = language
            return Page(input: made, ui: WindowUIState()).advice(.turnOnTUN)
        }
        let name = ["client": "Clash Verge Rev"]
        let beside: [[LockReason]] = [[.clientTunOff], [.clientNotGlobal, .clientTunOff, .exitUnconfirmed], [.dnsOutsideTunnel, .clientTunOff],
                                      [.ipv6OutsideTunnel, .ipv6Unknown, .dnsUnknown, .clientTunOff, .zoneMismatch]]
        for reasons in beside {
            XCTAssertEqual(advice(reasons).info, t(.adTUNBesideText, name), "\(reasons)")
            XCTAssertEqual(advice(reasons, .zhHans).info, Strings.text(.adTUNBesideText, .zhHans, name), "\(reasons)")
            XCTAssertEqual(advice(reasons).title, t(.adTUNTitle), "the step is still called by its first way out")
            XCTAssertEqual(advice(reasons).actions.map(\.action), [.openApp(path: "/Applications/Clash Verge.app")])
        }
        // No tunnel holds the route (or it cannot be told): without the client's TUN nothing
        // carries the other apps, so there is one way out. The same without a word from the client.
        let plain: [[LockReason]] = [[.noTunnel, .clientTunOff], [.proxyOnly, .clientTunOff], [.proxyNotListening, .clientTunOff],
                                     [.automaticProxy, .clientTunOff], [.routeUnknown, .clientTunOff], [.offline, .clientTunOff],
                                     [.noTunnel, .dnsOutsideTunnel, .clientTunOff, .exitUnconfirmed], [.noTunnel], [.proxyOnly],
                                     [.clientNotGlobal], []]
        for reasons in plain {
            XCTAssertEqual(advice(reasons).info, t(.adTUNText, name), "\(reasons)")
            XCTAssertEqual(advice(reasons, .zhHans).info, Strings.text(.adTUNText, .zhHans, name), "\(reasons)")
        }
        // What the two texts say, in both languages.
        XCTAssertTrue(t(.adTUNBesideText, name).contains("turn off the system proxy that points to it"))
        XCTAssertTrue(t(.adTUNBesideText, name).contains("Turn on its TUN mode"))
        XCTAssertTrue(Strings.text(.adTUNBesideText, .zhHans, name).contains("关闭指向它的系统代理"))
        XCTAssertTrue(Strings.text(.adTUNBesideText, .zhHans, name).contains("打开它的 TUN 模式"))
        for language in Language.allCases {
            XCTAssertFalse(Strings.text(.adTUNText, language, name).contains(language == .en ? "system proxy" : "系统代理"))
        }
    }

    /// The reasons that say no tunnel holds the route are the leak conditions about the route:
    /// one of them holds exactly when the route to the internet is no tunnel.
    func testTheReasonsThatSayNoTunnelHoldsTheRouteAreTheRoutesConditions() {
        let paths: [EnvironmentFacts.Path] = [.tunnel, .physical, .local, .none, .unknown]
        let proxies: [EnvironmentFacts.Proxy] = [.none, .local(listening: true), .local(listening: false), .remote, .automatic]
        for ipv4 in paths {
            for ipv6 in paths {
                for proxy in proxies {
                    for dns in [[], [.tunnel], [.physical], [.local], [.unknown]] as [[EnvironmentFacts.Path]] {
                        let facts = EnvironmentFacts(proxy: proxy, ipv4: ipv4, ipv6: ipv6, dns: dns)
                        let reasons = Set(EnvironmentCheck.conditions(facts).map(LockReason.init))
                        let routed = (ipv4 == .none ? ipv6 : ipv4) == .tunnel
                        XCTAssertEqual(reasons.isDisjoint(with: Page.routeIsNoTunnel), routed, "\(ipv4) \(ipv6) \(proxy) \(dns)")
                    }
                }
            }
        }
        XCTAssertTrue(Page.routeIsNoTunnel.allSatisfy { $0.kind == .network })
    }

    /// Each sample opens on a page that shows what the sample is about.
    func testTheLoginItemSampleOpensWhereTheLoginItemIsSpokenOf() throws {
        XCTAssertEqual(WindowSamples.page("loginNeedsApproval"), .overview)
        let made = try XCTUnwrap(WindowSamples.content("loginNeedsApproval", language: .en))
        XCTAssertEqual(made.control("overview.todo.agent.settings")?.action, .openSettings(.loginItems))
    }

    /// 0.4.2: the job really missing, on the Overview, with the button `debug press` names (ci/z3.sh z3_job_file).
    func testTheMissingJobSampleHasTheRestoreButton() throws {
        XCTAssertTrue(WindowSamples.names.contains("agentJobMissing"))
        XCTAssertEqual(WindowSamples.page("agentJobMissing"), .overview)
        let made = try XCTUnwrap(WindowSamples.content("agentJobMissing", language: .en))
        let button = try XCTUnwrap(made.control("overview.todo.agentjobmissing.restore"))
        XCTAssertEqual(button.action, .restoreAgentJob)
        XCTAssertTrue(button.enabled)
        let text = made.render().joined(separator: "\n")
        // As ci/z3.sh greps it: the Issue, and its button lifted into the orange header.
        XCTAssertTrue(text.contains("! Background Item Missing"), text)
        XCTAssertTrue(text.contains("[Restore]"), text)
        XCTAssertEqual(made.header?.kind, .attention)
        XCTAssertEqual(made.header?.title, "Protected · 1 Issue")
        XCTAssertEqual(made.header?.action?.id, "overview.todo.agentjobmissing.restore")
        XCTAssertEqual(made.control("overview.todo.agentjobmissing.copy")?.title, "Copy Install Command", "in the row's Details")
        // The other samples of the job say nothing of a missing one.
        for name in ["agentJobOff", "agentJobNotLoaded", "agentJobHandingOver", "configured"] {
            let other = try XCTUnwrap(WindowSamples.content(name, language: .en)).render().joined(separator: "\n")
            XCTAssertFalse(other.contains("Background Item Missing"), name)
        }
    }

    /// A copy that could never put the job back (not /Applications/ZoneCloak.app) is not offered
    /// the button its click could only refuse: the install command, or the releases page.
    func testACopyThatCannotPutTheJobBackIsOfferedTheInstallCommandInstead() throws {
        XCTAssertTrue(WindowSamples.names.contains("agentJobMissingElsewhere"))
        XCTAssertEqual(WindowSamples.page("agentJobMissingElsewhere"), .overview)
        let made = try XCTUnwrap(WindowSamples.content("agentJobMissingElsewhere", language: .en))
        XCTAssertNil(made.control("overview.todo.agentjobmissing.restore"))
        let copy = try XCTUnwrap(made.control("overview.todo.agentjobmissing.copy"))
        guard case .copy(let command) = copy.action else { return XCTFail("\(copy.action)") }
        XCTAssertTrue(command.hasSuffix("/install.sh | bash"), command)
        let text = made.render().joined(separator: "\n")
        XCTAssertTrue(text.contains("! Background Item Missing"), text)
        XCTAssertFalse(text.contains("[Restore]"), text)
        XCTAssertFalse(text.contains("One click puts it back"), text)
        // A build with no install command: the releases page, and words that name no command.
        var input = sample("agentJobMissingElsewhere")
        input.version = "0.4.2-dev"
        let dev = WindowModel.build(input, ui: WindowUIState())
        XCTAssertNil(dev.control("overview.todo.agentjobmissing.restore"))
        XCTAssertNil(dev.control("overview.todo.agentjobmissing.copy"))
        XCTAssertNotNil(dev.control("overview.todo.agentjobmissing.releases"))
        XCTAssertFalse(dev.render().joined(separator: "\n").contains("install command"))
    }

    func testTheExitZoneIsNamedOnlyOnceTheHelperConfirmedIt() {
        // Confirmed by the helper: named.
        XCTAssertEqual(value(build(sample("configured"), .overview), "overview.exit.location"), "Tokyo · GMT+9")
        XCTAssertEqual(value(build(sample("configured"), .overview), "overview.exit.zone"), "Asia/Tokyo · GMT+9")
        XCTAssertEqual(value(build(sample("configured"), .overview), "overview.exit.state"), t(.exConfirmed))
        // Located by the agent, not accepted by the helper: it may be the real zone. Not named.
        for name in ["notAccepted", "direct"] {
            let made = build(sample(name), .overview)
            XCTAssertNil(value(made, "overview.exit.zone"), name)
            XCTAssertFalse(made.render().joined(separator: "\n").contains("Tokyo"), name)
        }
        XCTAssertEqual(value(build(sample("notAccepted"), .overview), "overview.exit.state"), t(.exNotAccepted))
        XCTAssertEqual(value(build(sample("direct"), .overview), "overview.exit.state"), t(.exDirect))
        // The helper does not answer: whatever the agent measured stays unnamed.
        let silent = build(sample("frozenByAgent"), .overview)
        XCTAssertNil(value(silent, "overview.exit.zone"))
        XCTAssertEqual(value(silent, "overview.exit.state"), t(.exHelperSilent))
        // Set by hand: the zone the administrator chose is the system's anyway.
        let manual = build(sample("manualZone"), .overview)
        XCTAssertEqual(value(manual, "overview.exit.zone"), "Europe/Berlin · GMT+1")
        XCTAssertEqual(value(manual, "overview.exit.state"), t(.exManual))
        XCTAssertEqual(value(manual, "overview.zone.mode"), "Manual: Berlin", "never a bare \"Automatic\"")
        XCTAssertEqual(value(build(sample("configured"), .overview), "overview.zone.mode"), "Follows VPN location")
        XCTAssertEqual(value(build(sample("stoppedFollowing"), .overview), "overview.zone.mode"), "Following paused")
        XCTAssertNil(manual.header?.clock, "the clock is for a verified VPN location")
    }

    func testTheExitsStateInEveryCase() {
        func state(_ helperExit: ExitState, agent: ExitFollowStatus) -> String? {
            value(build(S.input(S.helper(exit: helperExit), exit: agent), .overview), "overview.exit.state")
        }
        XCTAssertEqual(state(.unconfirmed, agent: .unconfirmed), t(.exChecking))
        XCTAssertEqual(state(.unconfirmed, agent: .failed(.unreachable)), t(.exUnreachable))
        XCTAssertEqual(state(.unconfirmed, agent: .failed(.noAgreement)), t(.exNoAgreement))
        XCTAssertEqual(state(.unconfirmed, agent: .failed(.exitMoved)), t(.exMoved))
        XCTAssertEqual(state(.unconfirmed, agent: .confirmed("Asia/Tokyo")), t(.exNotAccepted))
        XCTAssertEqual(state(.unstable, agent: .unstable), t(.exUnstable))
        XCTAssertEqual(state(.stoppedFollowing, agent: .confirmed("Asia/Tokyo")), t(.exStopped), "the helper's stop wins")
        XCTAssertEqual(state(.direct, agent: .direct), t(.exDirect))
    }

    /// What the client said about the echo belongs to a measured exit only.
    func testTheEvidenceIsShownBesideAMeasuredExitOnly() {
        XCTAssertEqual(value(build(sample("configured"), .overview), "overview.exit.evidence"), t(.evThroughNode))
        XCTAssertEqual(value(build(sample("direct"), .overview), "overview.exit.evidence"), t(.evUnverified))
        for name in ["frozen", "unstable", "stoppedFollowing", "manualZone", "fresh", "connecting"] {
            XCTAssertNil(value(build(sample(name), .overview), "overview.exit.evidence"), name)
        }
        var direct = sample("configured")
        direct.exitEvidence = .direct
        XCTAssertEqual(value(build(direct, .overview), "overview.exit.evidence"), t(.evDirect))
    }

    /// Check Now works whenever the agent would let a check go out: also with a zone set by hand, where
    /// protected apps still wait for a measured exit (field review W1). Not after following stopped,
    /// and not while the path to the exit is not clear (the agent would not send the request).
    func testACheckByHandWheneverTheAgentWouldSendOne() {
        XCTAssertEqual(build(sample("configured"), .overview).control("overview.exit.check")?.enabled, true)
        XCTAssertEqual(build(sample("configured"), .overview).control("overview.exit.check")?.action, .checkExitNow)
        XCTAssertNil(build(sample("stoppedFollowing"), .overview).control("overview.exit.check"))
        XCTAssertEqual(build(sample("manualZone"), .overview).control("overview.exit.check")?.enabled, true)
        // Before the helper answers, the agent measures nothing (ProtectionAgent.pathClear): no button
        // that does nothing, hidden rather than greyed out (r6-6 §3.1).
        XCTAssertNil(build(sample("connecting"), .overview).control("overview.exit.check"))
        XCTAssertNil(build(sample("frozen"), .overview).control("overview.exit.check"), "the path is not clear")
        XCTAssertNil(build(sample("off"), .overview).control("overview.exit.check"), "protection is off")
        // On the row of the VPN location, borderless.
        guard case .value(let location)? = build(sample("configured"), .overview).allRows.first(where: { $0.id == "overview.exit.location" })
        else { return XCTFail("no VPN location row") }
        XCTAssertEqual(location.action?.id, "overview.exit.check")
        XCTAssertEqual(location.action?.style, .borderless)
    }

    func testTheClientIsDescribedWithoutItsNode() {
        func interface(_ observation: ClientObservation?, fake: Bool? = true) -> (String?, String?, String?) {
            let made = build(S.input(S.helper(), client: observation, dnsFakeIP: fake), .overview)
            return (value(made, "overview.client.name"), value(made, "overview.client.interface"), value(made, "overview.client.fakeip"))
        }
        func read(_ mode: StringKey, _ tun: StringKey) -> String { t(.clRead, ["mode": t(mode), "tun": t(tun)]) }
        XCTAssertEqual(interface(S.client()).1, "Global · TUN On")
        XCTAssertEqual(interface(S.client(.rule, tun: false)).1, read(.modeRule, .tunOff))
        XCTAssertEqual(interface(S.client(.direct, tun: nil)).1, read(.modeDirect, .tunUnsaid))
        let endsDirect = ClientObservation(running: [], status: .read(ClientState(mode: .global, tunEnabled: true, globalNode: nil,
                                                                                  globalEndsDirect: true),
                                                                      core: .mihomo, clientID: nil, source: .commandLine))
        XCTAssertEqual(interface(endsDirect).1, read(.modeGlobalDirect, .tunOn))
        XCTAssertEqual(interface(endsDirect).0, "mihomo", "a core nobody's app started is named by its kind")
        XCTAssertEqual(interface(ClientObservation(running: ["surge"], status: .locked)).1, t(.clLocked))
        XCTAssertEqual(interface(ClientObservation(running: ["surge"], status: .locked)).0, "Surge")
        XCTAssertEqual(interface(ClientObservation(running: [], status: .noInterface)).0, t(.clNone))
        XCTAssertEqual(interface(ClientObservation(running: [], status: .noInterface)).1, t(.clNoInterface))
        XCTAssertEqual(interface(ClientObservation(running: ["loon"], status: .conflicting)).1, t(.clConflicting))
        XCTAssertEqual(interface(nil).1, t(.clNotRead))
        XCTAssertEqual(interface(S.client(), fake: true).2, t(.fakeYes))
        XCTAssertEqual(interface(S.client(), fake: false).2, t(.fakeNo))
        XCTAssertEqual(interface(S.client(), fake: nil).2, t(.fakeUnknown))
    }

    func testEachFixSaysWhereItStandsAndWhatCanBeDoneAboutIt() throws {
        let made = build(sample("fixes"), .overview)
        var lines: [String: CheckLine] = [:]
        for case .check(let line) in fixRows(made) { lines[line.id] = line }
        XCTAssertEqual(fixRows(made).map(\.id), [
            "overview.fixes.locationServicesOff", "overview.fixes.cityKeysRemoved", "overview.fixes.genericComputerName",
            "overview.fixes.ipv6OffOnPhysical", "overview.fixes.regionFollowsExit", "overview.fixes.ipconfigVerboseOff",
            // The opt-in fixes, off: offered, not counted. The two new fixes of 0.4.5 that fresh
            // installs get are off here too (an updated Mac): offered, not counted either.
            "overview.fixes.systemDNSFollowsVPN", "overview.fixes.localNetworkDetailsHidden",
            "overview.fixes.routerAddressQueriesBlocked", "overview.fixes.neutralTimeServer",
            "overview.fixes.deviceRegionFollowsExit",
            // 0.4.6's opt-in fixes, off (`Window046Tests`).
            "overview.fixes.tunnelOutsideBlocked", "overview.fixes.wifiOffWhileProtected",
            "overview.fixes.automaticZoneOff",
        ])
        XCTAssertEqual(lines["overview.fixes.routerAddressQueriesBlocked"]?.mark, .skipped)
        XCTAssertEqual(lines["overview.fixes.neutralTimeServer"]?.action?.action, .applyFix(.neutralTimeServer))
        XCTAssertEqual(lines["overview.fixes.systemDNSFollowsVPN"]?.mark, .skipped)
        XCTAssertEqual(lines["overview.fixes.locationServicesOff"]?.mark, .done)
        XCTAssertEqual(lines["overview.fixes.genericComputerName"]?.mark, .skipped)
        XCTAssertEqual(lines["overview.fixes.genericComputerName"]?.action?.action, .applyFix(.genericComputerName))
        XCTAssertEqual(lines["overview.fixes.ipv6OffOnPhysical"]?.mark, .attention)
        XCTAssertEqual(lines["overview.fixes.ipv6OffOnPhysical"]?.detail, t(.fhIPv6), "what to do by hand")
        XCTAssertEqual(lines["overview.fixes.regionFollowsExit"]?.detail, t(.fpRegion))
        XCTAssertEqual(lines["overview.fixes.ipconfigVerboseOff"]?.detail, t(.fpPending))
        XCTAssertEqual(lines["overview.fixes.automaticZoneOff"]?.mark, .done, "an earlier version's change, taken back at uninstall")
        // One summary row; open because one could not be applied here.
        guard case .summary(let summary)? = rows(made, "overview.fixes").first else { return XCTFail("no summary row") }
        XCTAssertEqual(summary.id, "overview.fixes.summary")
        XCTAssertEqual(summary.label, "Privacy Fixes")
        XCTAssertEqual(summary.value, "3 of 7 applied")
        XCTAssertTrue(summary.expanded)
        XCTAssertEqual(summary.tone, .attention)
        guard case .summary(let calm)? = rows(build(sample("configured"), .overview), "overview.fixes").first else { return XCTFail() }
        XCTAssertFalse(calm.expanded, "closed while nothing failed")
        XCTAssertEqual(calm.value, "7 of 8 applied")
        let zh = try XCTUnwrap(WindowSamples.content("configured", language: .zhHans))
        guard case .summary(let chinese)? = zh.sections.first(where: { $0.id == "overview.fixes" })?.rows.first else { return XCTFail() }
        XCTAssertEqual(chinese.value, "已启用 7 项（共 8 项）")

        // Location Services that could not be turned off: the way to do it by hand is one click.
        let location = build(sample("locationServices"), .overview)
        let line = try XCTUnwrap(fixRows(location).compactMap { row -> CheckLine? in
            if case .check(let item) = row, item.id == "overview.fixes.locationServicesOff" { return item }
            return nil
        }.first)
        XCTAssertEqual(line.action?.action, .openSettings(.locationServices))

        // The agent's own fix and the retired one are never offered to the helper.
        var off = sample("configured")
        off.agentFixes = [.regionFollowsExit: .notWanted]
        off.protection = ProtectionSnapshot(helper: S.helper(fixes: [.automaticZoneOff: .notWanted]), client: S.client(),
                                            exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: nil)
        let none = build(off, .overview)
        XCTAssertNil(none.control("overview.fixes.regionFollowsExit.apply"))
        let region = fixRows(none).compactMap { row -> CheckLine? in
            if case .check(let item) = row, item.id == "overview.fixes.regionFollowsExit" { return item }
            return nil
        }.first
        XCTAssertEqual(region?.mark, .skipped)
        XCTAssertNil(region?.detail, "no administrator applies the agent's own fix: nothing says one does")
        XCTAssertFalse(fixRows(none).contains { $0.id == "overview.fixes.automaticZoneOff" }, "a retired fix nobody wants is not listed")
    }

    private func ipv6Line(_ input: WindowInput03) -> CheckLine? {
        fixRows(build(input, .overview)).compactMap { row -> CheckLine? in
            if case .check(let item) = row, item.id == "overview.fixes.ipv6OffOnPhysical" { return item }
            return nil
        }.first
    }

    /// The helper's word with a fresh environment check that found IPv4 and no public IPv6 address
    /// outside the tunnel.
    private func checked(_ input: WindowInput03, ipv4Uplink: Bool = true, globalIPv6: Bool = false, age: Double = 60) -> WindowInput03 {
        var input = input
        input.environment = .finished(EnvironmentFacts(ipv4: .tunnel, ipv6: globalIPv6 ? .tunnel : .none, dns: [.tunnel],
                                                       globalIPv6OutsideTunnel: globalIPv6, uplinkHasIPv4: ipv4Uplink))
        input.environmentAt = input.now - age
        return input
    }

    func testIPv6WithNoPublicAddressToTurnOffIsShownAsNotNeeded() throws {
        // The helper answers, protection is on, its lock names nothing about IPv6, and the
        // environment check just found IPv4 and no public IPv6 address of the Mac's own: there is
        // nothing to do.
        let input = checked(S.input(S.helper(fixes: [.ipv6OffOnPhysical: .pending])))
        let line = try XCTUnwrap(ipv6Line(input))
        XCTAssertEqual(line.mark, .done, "drawn as a green check")
        XCTAssertEqual(line.markText, t(.fsNotNeeded))
        XCTAssertEqual(line.detail, t(.fnIPv6NotNeeded))
        XCTAssertEqual(t(.fsNotNeeded), "Not Needed")
        XCTAssertEqual(Strings.text(.fsNotNeeded, .zhHans), "暂不需要")
        // The sample made for it has it so.
        XCTAssertEqual(ipv6Line(sample("ipv6NotNeeded"))?.markText, t(.fsNotNeeded))
    }

    func testIPv6WaitsWhereTheMacHoldsAPublicAddressOrNoCheckSaysOtherwise() throws {
        let pending = S.input(S.helper(fixes: [.ipv6OffOnPhysical: .pending]))
        // An IPv6-only network whose VPN carries IPv6: the lock names no IPv6 reason, but the Mac
        // holds the provider's address, and it cannot be turned off there.
        for input in [checked(pending, ipv4Uplink: false, globalIPv6: true), checked(pending, ipv4Uplink: false),
                      checked(pending, globalIPv6: true)] {
            let line = try XCTUnwrap(ipv6Line(input))
            XCTAssertEqual(line.mark, .todo)
            XCTAssertEqual(line.markText, t(.fsPending))
            XCTAssertEqual(line.detail, t(.fpIPv6))
        }
        // No check, one that runs, one that failed, an old one, or one from a clock that went back:
        // the helper's `pending` alone does not tell "nothing to turn off" from "IPv6-only".
        var never = pending
        never.environment = .never
        var running = checked(pending)
        running.environment = .running
        var failed = checked(pending)
        failed.environment = .failed("no")
        var noTime = checked(pending)
        noTime.environmentAt = nil
        for input in [never, running, failed, noTime, checked(pending, age: WindowModel.checkFreshFor + 1), checked(pending, age: -5),
                      sample("configured")] {
            XCTAssertEqual(ipv6Line(input)?.markText, t(.fsPending))
        }
    }

    func testIPv6StillWaitsWhereItCouldLeaveOrCannotBeTold() throws {
        // An IPv6-only network (the lock says IPv6 goes around the tunnel), a reading that cannot be
        // told, the helper silent, protection off: the fix truly waits, and the line says so.
        for reason in [LockReason.ipv6OutsideTunnel, .ipv6Unknown] {
            let input = checked(S.input(S.helper(frozen: true, reasons: [reason], fixes: [.ipv6OffOnPhysical: .pending])))
            let line = try XCTUnwrap(ipv6Line(input), "\(reason)")
            XCTAssertEqual(line.mark, .todo, "\(reason)")
            XCTAssertEqual(line.markText, t(.fsPending), "\(reason)")
            XCTAssertEqual(line.detail, t(.fpIPv6), "\(reason)")
        }
        let off = checked(S.input(S.helper(enabled: false, fixes: [.ipv6OffOnPhysical: .pending])))
        XCTAssertEqual(ipv6Line(off)?.markText, t(.fsPending), "protection off")
        let silent = checked(S.input(S.helper(fixes: [.ipv6OffOnPhysical: .pending]), silent: 60))
        XCTAssertNotEqual(ipv6Line(silent)?.markText, t(.fsNotNeeded), "the helper does not answer")
        // Other fixes waiting are unchanged.
        let region = S.input(S.helper(), agentFixes: [.regionFollowsExit: .pending])
        let regionLine = fixRows(build(region, .overview)).compactMap { row -> CheckLine? in
            if case .check(let item) = row, item.id == "overview.fixes.regionFollowsExit" { return item }
            return nil
        }.first
        XCTAssertEqual(regionLine?.markText, t(.fsPending))
    }

    func testAFixBothCarryOutIsNotCalledDoneOnTheAgentsWordAlone() {
        var input = S.input(nil, silent: 2, agentFixes: [.cityKeysRemoved: .applied, .regionFollowsExit: .applied])
        XCTAssertNil(input.fixes[.cityKeysRemoved], "the helper's part is not known")
        XCTAssertEqual(input.fixes[.regionFollowsExit], .applied, "the agent's alone")
        input = S.input(S.helper(fixes: [.cityKeysRemoved: .applied]), agentFixes: [.cityKeysRemoved: .pending])
        XCTAssertEqual(input.fixes[.cityKeysRemoved], .pending)
        input = S.input(S.helper(fixes: [.cityKeysRemoved: .pending]), agentFixes: [.cityKeysRemoved: .cannotOnThisMac])
        XCTAssertEqual(input.fixes[.cityKeysRemoved], .cannotOnThisMac)
        // The helper was not asked for its part: the city it keeps for every user is still there.
        // Not done, and the window offers to apply it; the same the other way round.
        input = S.input(S.helper(fixes: [.cityKeysRemoved: .notWanted]), agentFixes: [.cityKeysRemoved: .applied])
        XCTAssertEqual(input.fixes[.cityKeysRemoved], .notWanted)
        let offered = build(input, .overview)
        XCTAssertEqual(offered.control("overview.fixes.cityKeysRemoved.apply")?.action, .applyFix(.cityKeysRemoved))
        XCTAssertFalse(offered.render().contains(t(.fdCity)), "not said to be done")
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(.cityKeysRemoved), input: input), [.adminRequest(.applyFixes([.cityKeysRemoved]))],
                       "the helper is asked for its part")
        input = S.input(S.helper(fixes: [.cityKeysRemoved: .applied]), agentFixes: [.cityKeysRemoved: .notWanted])
        XCTAssertEqual(input.fixes[.cityKeysRemoved], .notWanted)
        input = S.input(S.helper(fixes: [.cityKeysRemoved: .applied]), agentFixes: [.cityKeysRemoved: .applied])
        XCTAssertEqual(input.fixes[.cityKeysRemoved], .applied, "both parts done")
        for a in FixStatus.allCases {
            for b in FixStatus.allCases {
                XCTAssertEqual(WindowInput03.lessFinished(a, b), WindowInput03.lessFinished(b, a), "\(a) \(b)")
            }
        }
    }

    func testTheNotesAboutTheMoveFromVersion02FollowTheStatusUntilRead() {
        let made = build(sample("migrated"), .overview)
        // One line above the header, its notes behind "Review…" (a sheet), put away with Done.
        XCTAssertEqual(made.banners.map(\.id), ["overview.migration"])
        XCTAssertEqual(made.banners.first?.text, "ZoneCloak 0.3 changed how apps are protected.")
        XCTAssertEqual(made.banners.first?.details?.id, "overview.migration.review")
        XCTAssertEqual(made.banners.first?.details?.title, "Review…")
        XCTAssertFalse(made.sections.contains { $0.id == "overview.migration" }, "no card that holds only a button")
        XCTAssertEqual(made.control("overview.migration.dismiss")?.action, .dismissMigrationNotes)
        XCTAssertEqual(made.control("overview.migration.dismiss")?.title, "Done")
        let text = made.render().joined(separator: "\n")
        XCTAssertTrue(text.contains("Firefox had its own time zone."))
        XCTAssertTrue(text.contains("Microsoft Word was kept on your real time zone."))
        XCTAssertTrue(text.contains("Clash Verge is a VPN client"))
        XCTAssertTrue(text.contains("Portable Tool is installed outside the Applications folders"))
        XCTAssertTrue(build(sample("configured"), .overview).banners.isEmpty)
        // Every note has words of its own.
        let page = Page(input: sample("configured"), ui: WindowUIState())
        let notes: [MigrationNote] = [.scopeDropped(.session), .wasSwitchedOff, .chosenZoneReplaced, .ownZoneDropped(S.chrome),
                                      .realZoneDropped(S.chrome), .notProtected(S.chrome, .notInstalled),
                                      .notProtected(S.chrome, .outsideApplications), .notProtected(S.chrome, .vpnClient),
                                      .notProtected(S.chrome, .listFull), .unusableRulesDropped(count: 3)]
        XCTAssertEqual(Set(notes.map(page.migrationText)).count, notes.count)
        XCTAssertEqual(page.migrationText(.unusableRulesDropped(count: 3)), "Rules dropped because they couldn't be used: 3.")
    }

    func testTheOverviewBadgeCountsWhatIsToDo() {
        XCTAssertNil(build(sample("configured"), .apps).navigation.first?.badge)
        XCTAssertEqual(build(sample("frozen"), .apps).navigation.first?.badge, "1")
        XCTAssertEqual(build(sample("frozenByAgent"), .overview).navigation.first?.badge, "1")
    }

    // MARK: Apps

    func testTheProtectedListIsTheHelpersInTheOrderOfTheirNames() {
        let made = build(sample("configured"), .apps)
        XCTAssertEqual(rows(made, "apps.protected").map(\.id), [
            "apps.protected.org.mozilla.firefox", "apps.protected.com.google.Chrome", "apps.protected.com.apple.Safari",
            "apps.protected.com.apple.Terminal", "apps.protected.footer",
        ])
        let many = build(sample("manyApps"), .apps)
        let names = rows(many, "apps.protected").compactMap { row -> String? in
            if case .app(let item) = row { return item.name }
            return nil
        }
        XCTAssertEqual(Array(names.prefix(3)), ["Example App 1", "Example App 2", "Example App 3"], "numbers by their value")
        XCTAssertEqual(names.count, HelperChannel.maxProtectedApps)
    }

    func testOnlyAppsTheHelperWouldTakeAreOffered() {
        var input = sample("configured")
        input.installed += [
            AppCandidate(bundleID: "com.example.home", name: "Home Copy", path: "/Users/sample/Applications/Home Copy.app"),
            AppCandidate(bundleID: "com.example.elsewhere", name: "Elsewhere", path: "/opt/Elsewhere.app"),
            AppCandidate(bundleID: "com.apple.systempreferences", name: "System Settings", path: "/System/Applications/System Settings.app"),
            AppCandidate(bundleID: nil, name: "No Identifier", path: "/Applications/No Identifier.app"),
        ]
        var ui = WindowUIState()
        ui.page = .apps
        ui.appQuery = ""
        let offered = Set(rows(WindowModel.build(input, ui: ui), "apps.add").compactMap { row -> String? in
            if case .app(let item) = row { return item.bundleID }
            return nil
        })
        ui.appQuery = "e"
        let more = Set(rows(WindowModel.build(input, ui: ui), "apps.add").compactMap { row -> String? in
            if case .app(let item) = row { return item.bundleID }
            return nil
        })
        let all = offered.union(more)
        XCTAssertTrue(all.contains(S.edge))
        XCTAssertTrue(all.contains("com.example.home"), "the user's own Applications folder")
        XCTAssertTrue(all.contains("com.apple.mail"), "Apple's own apps")
        for refused in [S.clashVerge, "com.apple.finder", "app.zonecloak.ZoneCloak", "com.example.portable", "com.example.elsewhere",
                        "com.apple.systempreferences", S.chrome, S.safari] {
            XCTAssertFalse(all.contains(refused), refused)
        }
        XCTAssertTrue(WindowModel.protectable(bundleID: S.slack, path: "/Applications/Slack.app", userHome: S.home))
        XCTAssertFalse(WindowModel.protectable(bundleID: S.slack, path: "/Applications2/Slack.app", userHome: S.home))
        XCTAssertFalse(WindowModel.protectable(bundleID: "bad id", path: "/Applications/Bad.app", userHome: S.home))
        XCTAssertFalse(WindowModel.protectable(bundleID: S.clashVerge, path: "/Applications/Clash Verge.app", userHome: S.home))
    }

    func testAFullListTakesNoMoreApps() {
        let made = build(sample("manyApps"), .apps)
        XCTAssertNotNil(note(made, "apps.full"))
        XCTAssertEqual(made.control("apps.add.com.google.Chrome.pick")?.enabled, false)
        XCTAssertEqual(made.control("apps.add.show")?.enabled, false)
        XCTAssertEqual(made.control("apps.other")?.enabled, false)
        XCTAssertEqual(made.control("apps.protected.com.example.app0.remove")?.enabled, true, "removing still works")
        XCTAssertNil(note(build(sample("configured"), .apps), "apps.full"))
    }

    func testNothingCanBeChangedWhileTheHelperDoesNotAnswer() {
        for name in ["frozenByAgent", "connecting"] {
            let input = sample(name)
            for page in WindowPage.allCases {
                let made = build(input, page)
                for control in made.controls where WindowModel.needsAdministrator(control.action) {
                    XCTAssertFalse(control.enabled, "\(name) \(page): \(control.id)")
                }
            }
            XCTAssertNotNil(note(build(input, .apps), "apps.unavailable"), name)
            XCTAssertNotNil(note(build(input, .zone), "zone.unavailable"), name)
            XCTAssertNotNil(note(build(input, .settings), "settings.unavailable"), name)
            XCTAssertEqual(build(input, .check).control("check.run")?.enabled, false, "the self-test asks the helper too")
        }
        XCTAssertEqual(note(build(sample("connecting"), .apps), "apps.unavailable")?.text, t(.appsNotYet))
        XCTAssertEqual(note(build(sample("frozenByAgent"), .apps), "apps.unavailable")?.text, t(.appsUnavailable))
        // The last list the helper gave is still shown.
        XCTAssertTrue(rows(build(sample("frozenByAgent"), .apps), "apps.protected").contains { $0.id == "apps.protected.com.google.Chrome" })
    }

    func testWhileAnAdministratorIsAskedNoOtherRequestCanStart() {
        let made = build(sample("configured"), .apps, waiting: true)
        for control in made.controls where WindowModel.needsAdministrator(control.action) {
            XCTAssertFalse(control.enabled, control.id)
        }
        XCTAssertEqual(made.message?.text, t(.msgWaitingAdmin))
        XCTAssertEqual(made.message?.tone, .busy)
        XCTAssertEqual(made.message?.dismiss.enabled, false, "the wait ends with the answer, not with a click")
        XCTAssertEqual(made.control("nav.overview")?.enabled, true, "the window can still be looked at")
    }

    func testAnAppThatKeepsItsOldZoneSaysSoAndOffersTheRestart() {
        let made = build(sample("needsRestart"), .apps)
        guard case .app(let chrome)? = rows(made, "apps.protected").first(where: { $0.id == "apps.protected.com.google.Chrome" }) else {
            return XCTFail("no row")
        }
        // How it stands stays the trailing word; what wants doing is the second line, with Restart.
        XCTAssertEqual(chrome.status, t(.wRunning))
        XCTAssertEqual(chrome.detail, t(.appsRestartStatus))
        XCTAssertEqual(chrome.tone, .attention)
        XCTAssertEqual(chrome.actions.map(\.action), [.restartApps([S.chrome])])
        XCTAssertEqual(chrome.actions.map(\.style), [.borderless])
        guard case .app(let safari)? = rows(made, "apps.protected").first(where: { $0.id == "apps.protected.com.apple.Safari" }) else {
            return XCTFail("no row")
        }
        XCTAssertNil(safari.detail)
        XCTAssertEqual(safari.tone, .neutral)
        XCTAssertEqual(safari.actions, [])
        // Removing is "−" under the list, for each row.
        guard case .listFooter(let footer)? = rows(made, "apps.protected").last else { return XCTFail("no footer") }
        XCTAssertEqual(footer.remove.first { $0.rowID == "apps.protected.com.apple.Safari" }?.action.action, .unprotect(S.safari))
        XCTAssertEqual(footer.remove.first { $0.rowID == "apps.protected.com.google.Chrome" }?.action.action, .unprotect(S.chrome))
        XCTAssertEqual(footer.add?.action, .showSheet("apps.add"))
    }

    /// A stopped app cannot answer a request to quit: no restart is offered or sent while the
    /// protected apps are frozen.
    func testAFrozenAppIsNotAskedToQuit() {
        let frozen = S.input(S.helper(frozen: true, reasons: [.noTunnel]), restart: [S.chrome])
        XCTAssertEqual(build(frozen, .overview).control("overview.todo.restart.restart")?.enabled, false)
        XCTAssertEqual(build(frozen, .apps).control("apps.protected.com.google.Chrome.restart")?.enabled, false)
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .restartApps([S.chrome]), input: frozen), [])
        _ = WindowModel.reduce(&ui, .confirm, input: frozen)
        XCTAssertEqual(ui.message?.text, t(.msgRestartWhileFrozen))
        let agent = S.input(S.helper(), silent: 40, restart: [S.chrome])
        XCTAssertEqual(build(agent, .overview).control("overview.todo.restart.restart")?.enabled, false, "frozen by ZoneCloak itself")
        let running = S.input(S.helper(), restart: [S.chrome])
        XCTAssertEqual(build(running, .overview).control("overview.todo.restart.restart")?.enabled, true)
    }

    func testProtectionOffIsSaidOnTheAppsPageWithTheWayToSwitchItOn() {
        let made = build(sample("off"), .apps)
        XCTAssertEqual(made.banners.first?.id, "banner.off")
        XCTAssertEqual(made.control("banner.off.on")?.action, .setEnabled(true))
        XCTAssertTrue(build(sample("configured"), .apps).banners.isEmpty)
    }

    // MARK: Zone

    func testTheZonePageSaysHowTheZoneIsChosen() {
        let following = build(sample("configured"), .zone)
        XCTAssertEqual(value(following, "zone.accepted"), "Tokyo")
        var detail: String?
        for case .value(let item) in following.allRows where item.id == "zone.accepted" { detail = item.detail }
        XCTAssertEqual(detail, "Asia/Tokyo · GMT+9")
        XCTAssertEqual(value(following, "zone.how"), t(.zoneFollowing))
        XCTAssertNil(following.control("zone.follow"), "following already")
        let stopped = build(sample("stoppedFollowing"), .zone)
        XCTAssertEqual(value(stopped, "zone.how"), t(.zoneStopped))
        XCTAssertEqual(stopped.control("zone.follow")?.action, .followExit)
        let manual = build(sample("manualZone"), .zone)
        XCTAssertEqual(value(manual, "zone.how"), t(.zoneManual))
        XCTAssertEqual(manual.control("zone.follow")?.action, .followExit)
        // Nothing accepted yet: the system zone is still the real one, and it is not shown.
        let fresh = build(sample("fresh"), .zone)
        XCTAssertEqual(value(fresh, "zone.accepted"), t(.zoneNoneYet))
    }

    func testOnlyAZoneSetByHandIsMarkedInThePicker() {
        func selected(_ content: WindowContent) -> [String] {
            content.allRows.compactMap { row -> String? in
                if case .zone(let item) = row, item.selected { return item.id }
                return nil
            }
        }
        XCTAssertEqual(selected(build(sample("manualZone"), .zone)), ["zone.pick.Europe:Berlin"])
        XCTAssertEqual(selected(build(sample("configured"), .zone)), [], "the followed zone was not picked here")
        XCTAssertEqual(build(sample("configured"), .zone).control("zone.pick.Asia:Tokyo")?.action, .setManualZone("Asia/Tokyo"))
    }

    func testTheZoneSearchFindsPlacesAndFullNames() {
        var ui = WindowUIState()
        ui.page = .zone
        ui.zoneQuery = "Toronto"
        XCTAssertNotNil(WindowModel.build(sample("configured"), ui: ui).control("zone.pick.America:Toronto"))
        ui.zoneQuery = "Europe/Kyiv"
        XCTAssertNotNil(WindowModel.build(sample("configured"), ui: ui).control("zone.pick.Europe:Kyiv"))
        ui.zoneQuery = "Atlantis"
        let none = WindowModel.build(sample("configured"), ui: ui)
        XCTAssertEqual(note(none, "zone.none")?.text, t(.wNoZoneMatch, ["query": "Atlantis"]))
    }

    // MARK: Check

    /// What was found stays what it was; what it means follows the zone the helper set, as it is
    /// when the page is shown: in the window and in the copied report.
    func testTheEnvironmentCheckIsJudgedAgainstTheZoneTheHelperSet() throws {
        var input = sample("configured")
        input.environment = .finished(EnvironmentFacts(systemZone: "Asia/Tokyo"))
        func zoneLine(_ input: WindowInput03) -> String? {
            for case .check(let line) in build(input, .check).allRows where line.id == "check.env.zone" { return line.detail }
            return nil
        }
        // The title is short; what it means is the line's explanation.
        XCTAssertTrue(zoneLine(input)?.lowercased().hasPrefix(t(.envZoneIsTarget).components(separatedBy: ": ")[1].lowercased()) == true,
                      zoneLine(input) ?? "")
        var titles: [String] = []
        for case .check(let line) in build(input, .check).allRows where line.id == "check.env.zone" { titles.append(line.text) }
        XCTAssertEqual(titles, [t(.ltZoneIsTarget)])
        input.helper?.acceptedZone = "Europe/Berlin"
        XCTAssertTrue(zoneLine(input)?.lowercased().hasPrefix(t(.envZoneNotTarget).components(separatedBy: ": ")[1].lowercased()) == true,
                      zoneLine(input) ?? "")
        var ui = WindowUIState()
        let copied = WindowModel.reduce(&ui, .copyEnvironmentReport, input: input)
        guard case .copyTransient(let report)? = copied.first else { return XCTFail("\(copied)") }
        XCTAssertTrue(report.contains(t(.envZoneNotTarget)))
        input.helper?.acceptedZone = nil
        XCTAssertTrue(zoneLine(input)?.lowercased().hasPrefix(t(.envZoneNoTarget).components(separatedBy: ": ")[1].lowercased()) == true,
                      zoneLine(input) ?? "")
    }

    func testTheSelfTestInEachState() throws {
        let never = build(sample("configured"), .check)
        XCTAssertEqual(never.control("check.run")?.action, .runSelfTest)
        XCTAssertEqual(never.control("check.run")?.enabled, true)
        XCTAssertNil(note(never, "check.selftest.summary"))
        // Before the first run: what it is, with the button.
        XCTAssertEqual(note(never, "check.selftest.about")?.text, t(.stAbout))
        XCTAssertEqual(note(never, "check.selftest.about")?.actions.map(\.id), ["check.run"])

        let running = build(sample("checkRunning"), .check)
        XCTAssertEqual(running.control("check.run")?.enabled, false)
        XCTAssertEqual(note(running, "check.selftest.summary")?.tone, .busy)

        let passed = build(sample("checkPassed"), .check)
        XCTAssertEqual(note(passed, "check.selftest.summary")?.text, t(.stPassed))
        XCTAssertEqual(note(passed, "check.selftest.summary")?.tone, .good)
        // Everything passed: one row, "7 checks passed", folded, with the lines inside.
        XCTAssertFalse(rows(passed, "check.selftest").contains { if case .check = $0 { return true }; return false })
        guard case .summary(let folded)? = rows(passed, "check.selftest").last else { return XCTFail("no passed row") }
        XCTAssertEqual(folded.id, "check.selftest.passed")
        XCTAssertEqual(folded.label, "7 checks passed")
        XCTAssertEqual(folded.tone, .good)
        XCTAssertFalse(folded.expanded)
        let lines = folded.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
        XCTAssertEqual(lines.map(\.id), SelfTestCheck.allCases.map { "check.selftest.\($0.rawValue)" })
        XCTAssertTrue(lines.allSatisfy { $0.mark == .pass && $0.detail == nil })

        let failed = build(sample("checkFailed"), .check)
        XCTAssertEqual(note(failed, "check.selftest.summary")?.text, "1 issue, 3 warnings")
        XCTAssertEqual(note(failed, "check.selftest.summary")?.tone, .problem)
        // What wants a look comes first, the worst first, one line each with its explanation behind a chevron.
        let shown = rows(failed, "check.selftest").compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
        XCTAssertEqual(shown.map(\.mark), [.fail, .attention, .attention, .unknown])
        XCTAssertTrue(shown.allSatisfy(\.expandable))
        var marks: [String: CheckLine] = [:]
        for case .check(let line) in failed.allRows where line.id.hasPrefix("check.selftest.") { marks[line.id] = line }
        XCTAssertEqual(marks["check.selftest.systemIntegrity"]?.mark, .attention)
        XCTAssertEqual(marks["check.selftest.resolver"]?.mark, .fail)
        XCTAssertEqual(marks["check.selftest.resolver"]?.detail, t(.sdResolver))
        XCTAssertEqual(marks["check.selftest.locationServices"]?.mark, .unknown)
        XCTAssertNil(marks["check.selftest.zoneList"]?.detail)

        var gone = sample("configured")
        gone.selfTest = .failed
        XCTAssertEqual(note(build(gone, .check), "check.selftest.summary")?.text, t(.stFailed))
        // A check the helper did not run is not listed.
        gone.selfTest = .finished(SelfTestReport(results: [.zoneList: .pass]))
        XCTAssertEqual(build(gone, .check).allRows.filter {
            if case .check(let line) = $0 { return line.id.hasPrefix("check.selftest.") }
            return false
        }.count, 1)
        // With a time, the summary says when it ran, under what it found.
        gone.selfTestAt = gone.now - 7200
        gone.selfTest = .finished(S.failedSelfTest)
        XCTAssertEqual(note(build(gone, .check), "check.selftest.summary")?.title, "1 issue, 3 warnings")
        XCTAssertEqual(note(build(gone, .check), "check.selftest.summary")?.text, t(.checkLastRun, ["when": "2 hours ago"]))
        XCTAssertFalse(SelfTestReport(results: [:]).passed, "nothing checked is not a pass")
    }

    func testWhatCannotBeHiddenIsListedWithTheOneThingThatCanBeDone() {
        let made = build(sample("locationServices"), .check)
        // One folded row at the bottom of the page, with how many, and the lines inside it.
        XCTAssertEqual(made.sections.last?.id, "check.cannothide")
        guard case .summary(let folded)? = rows(made, "check.cannothide").first, rows(made, "check.cannothide").count == 1 else {
            return XCTFail("not one folded row")
        }
        XCTAssertEqual(folded.id, "check.cannothide.summary")
        XCTAssertEqual(folded.label, t(.chTitle))
        XCTAssertEqual(folded.value, "7 items")
        XCTAssertFalse(folded.expanded)
        // 0.4.6: the window's own lines of what no fix covers follow the helper's (`Detection046Tests`).
        XCTAssertEqual(folded.rows.map(\.id), ["check.cannothide.helperVisible", "check.cannothide.linkChangeTime",
                                                "check.cannothide.unifiedLogOffsets", "check.cannothide.locationServicesStillOn",
                                                "check.cannothide.captiveProbe", "check.cannothide.wifiCountry",
                                                "check.cannothide.systemTraits"])
        XCTAssertEqual(made.control("check.cannothide.locationServicesStillOn.settings")?.action, .openSettings(.locationServices))
        let keys = CannotHide.allCases.map(Page.cannotHideKey)
        XCTAssertEqual(Set(keys.map { t($0) }).count, CannotHide.allCases.count)
    }

    // MARK: Settings

    func testTheSwitchAndWhatItSays() {
        let on = build(sample("configured"), .settings)
        XCTAssertEqual(on.control("settings.enabled")?.action, .setEnabled(false))
        let off = build(sample("off"), .settings)
        XCTAssertEqual(off.control("settings.enabled")?.action, .setEnabled(true))
        // One line, no caption: the question before switching off says what is lost.
        for made in [on, off] {
            for case .toggle(let item) in made.allRows where item.id == "settings.enabled" {
                XCTAssertNil(item.detail)
                XCTAssertEqual(item.title, t(.protectionToggle))
            }
        }
        let asked = build(sample("configured"), .settings, pending: .setEnabled(false))
        XCTAssertEqual(asked.confirmation?.confirm.style, .destructive, "Turn Off Protection is the one destructive question")
        // The other two switches of the agent: a caption under the automatic restart only.
        var captions: [String: String?] = [:]
        for case .toggle(let item) in on.allRows where item.id.hasPrefix("settings.") { captions[item.id] = item.detail }
        XCTAssertEqual(captions, ["settings.enabled": nil, "settings.notify": nil, "settings.autorestart": t(.autoRestartCaption)])
    }

    func testTheRegionFormatNoteSaysWhatChangesAndHowItStands() {
        let made = build(sample("configured"), .settings)
        XCTAssertNil(note(made, "settings.region.about"), "the value row carries the ⓘ")
        XCTAssertTrue(t(.regionNote).contains("first day of the week"))
        XCTAssertTrue(Strings.text(.regionNote, .zhHans).contains("每周第一天"))
        // Set: the country it was set for, by name, in the window's language.
        XCTAssertEqual(value(made, "settings.region.now"), "Japan")
        var zh = sample("configured")
        zh.language = .zhHans
        XCTAssertEqual(value(build(zh, .settings), "settings.region.now"), "日本")
        var info: String?
        for case .value(let item) in made.allRows where item.id == "settings.region.now" { info = item.info }
        XCTAssertEqual(info, t(.regionNote))
        XCTAssertEqual(made.sections.first { $0.id == "settings.region" }?.footnote, t(.regionCaption))
        // Without the country, how it stands.
        var unnamed = sample("configured")
        unnamed.regionCountry = nil
        XCTAssertEqual(value(build(unnamed, .settings), "settings.region.now"), t(.fsApplied))
        unnamed.regionCountry = "J1"
        XCTAssertEqual(value(build(unnamed, .settings), "settings.region.now"), t(.fsApplied), "only a country code is named")
        var waiting = sample("configured")
        waiting.agentFixes[.regionFollowsExit] = .pending
        XCTAssertEqual(value(build(waiting, .settings), "settings.region.now"), t(.fsPending), "named only once set")
        var unknown = sample("configured")
        unknown.agentFixes = [:]
        XCTAssertNil(value(build(unknown, .settings), "settings.region.now"))
    }

    func testTheUninstallCommandIsTheReleasesOwnAndCanBeCopied() throws {
        let made = build(sample("configured"), .settings)
        let command = "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.3.0/uninstall.sh | bash"
        XCTAssertTrue(made.render().contains("| " + command))
        XCTAssertEqual(made.control("settings.uninstall.copy")?.action, .copy(command))
        XCTAssertEqual(made.control("settings.releases")?.action, .openURL("https://github.com/example/zonecloak/releases"))

        // Only a release, from a repository named plainly, has one.
        XCTAssertNil(WindowModel.uninstallCommand(repository: "example/zonecloak", version: "0.3.0-dev"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: "example/zonecloak", version: "0.3"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: "example/zonecloak", version: "0.3.0; rm -rf ~"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: "example/zone cloak", version: "0.3.0"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: "../x", version: "0.3.0"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: "x/y|bash", version: "0.3.0"))
        XCTAssertNil(WindowModel.uninstallCommand(repository: nil, version: "0.3.0"))
        XCTAssertEqual(WindowModel.uninstallCommand(repository: "a-b/c.d_e", version: "10.20.30"),
                       "curl -fsSL https://github.com/a-b/c.d_e/releases/download/v10.20.30/uninstall.sh | bash")

        var dev = sample("configured")
        dev.version = "0.3.0-dev"
        let elsewhere = build(dev, .settings)
        XCTAssertEqual(note(elsewhere, "settings.uninstall.about")?.text, t(.uninstallElsewhere))
        XCTAssertNil(elsewhere.control("settings.uninstall.copy"))
        XCTAssertFalse(elsewhere.render().joined().contains("curl"))
    }

    /// The releases page is opened in a browser and is part of the uninstall command, which is
    /// piped into a shell: nothing but the two plain names of the repository may get into it.
    func testTheReleasesPageIsNamedOnlyByAPlainRepositoryName() {
        XCTAssertEqual(WindowModel.releasesAddress(repository: "example/zonecloak"), "https://github.com/example/zonecloak/releases")
        XCTAssertEqual(WindowModel.releasesAddress(repository: "Some-One_1/repo.name"), "https://github.com/Some-One_1/repo.name/releases")
        for bad in ["", "zonecloak", "a/b/c", "/zonecloak", "example/", "example/zone cloak", "example/zonecloak?x=1", "example/../x",
                    "example/zonecloak#frag", "https://evil.example/x", "example/zonecloak\n", "exämple/zonecloak", "@REPO@",
                    "example/$(id)", "example/`id`", "example/a;b"] {
            XCTAssertNil(WindowModel.releasesAddress(repository: bad), bad)
            XCTAssertNil(WindowModel.uninstallCommand(repository: bad, version: "0.3.0"), bad)
        }
        XCTAssertNil(WindowModel.releasesAddress(repository: nil))
    }

    /// A zone that is its own offset ("UTC", as on every hosted runner) is written once.
    func testAZoneThatIsItsOwnOffsetIsWrittenOnce() {
        let page = Page(input: sample("configured"), ui: WindowUIState())
        XCTAssertEqual(page.zoneLine("UTC"), "UTC")
        XCTAssertEqual(page.zoneLine("Asia/Shanghai"), "Asia/Shanghai · UTC+8")
        XCTAssertEqual(page.zoneLine("Europe/London"), "Europe/London · UTC")
    }

    func testWhatWasAnsweredIsShownAtTheBottomUntilDismissed() throws {
        let made = try XCTUnwrap(WindowSamples.content("longNames", language: .en))
        XCTAssertEqual(made.message?.tone, .problem)
        XCTAssertEqual(made.control("message.dismiss")?.action, .dismissMessage)
        XCTAssertEqual(made.control("message.dismiss")?.enabled, true)
        XCTAssertNil(WindowSamples.content("configured", language: .en)?.message)
    }

    func testQuittingAsksAndSaysThatOnlyTheSwitchStopsTheProtection() {
        let made = build(sample("configured"), .settings, pending: .quit)
        XCTAssertEqual(made.confirmation?.title, t(.wConfirmQuitTitle))
        XCTAssertEqual(made.confirmation?.text, t(.confirmQuitText3))
        XCTAssertEqual(made.confirmation?.confirm.style, .prominent, "only Turn Off Protection is destructive")
        XCTAssertEqual(made.confirmation?.confirm.title, t(.menuQuit))
        XCTAssertTrue(t(.confirmQuitText3).contains("reopens automatically"))
        XCTAssertTrue(t(.confirmQuitText3).contains("turn it off in Settings"))
        XCTAssertTrue(t(.quitAbout).contains("To stop protection, turn it off above"))
        XCTAssertEqual(build(sample("configured"), .settings).control("settings.quit")?.title, "Quit ZoneCloak…")
    }
}
