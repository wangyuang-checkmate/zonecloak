import XCTest
@testable import ZCCore

/// Updates in the window (0.4.0): the section on the settings page, the card on the overview, the
/// question before a request that goes out without the VPN, and the one rule about the Terminal
/// command, asserted on what the window actually shows.
final class WindowUpdateTests: XCTestCase {
    private typealias S = WindowSamples
    private static let version = ReleaseVersion("0.4.1")!
    private static let digest = String(repeating: "5a", count: 32)
    /// Words that would tell the user to fetch or run something.
    private static let leads = ["curl", "http", "github", "install.sh", "bash", "sudo", "Terminal", "终端", "releases", "下载"]

    private func input(_ view: UpdateView, _ language: Language = .en, sample: String = "configured") -> WindowInput03 {
        guard var made = S.sample(sample)?.input else {
            XCTFail("no sample \(sample)")
            return S.input(S.helper())
        }
        made.language = language
        made.update = view
        return made
    }

    private func build(_ input: WindowInput03, _ page: WindowPage, pending: WindowAction? = nil) -> WindowContent {
        var ui = WindowUIState()
        ui.page = page
        ui.pending = pending
        return WindowModel.build(input, ui: ui)
    }

    /// The rows about updates on a page, as the window words them, and what can be pressed in them.
    private func shown(_ content: WindowContent, section id: String) -> (text: String, actions: [WindowAction])? {
        guard let section = content.sections.first(where: { $0.id == id }) else { return nil }
        let only = WindowContent(windowTitle: content.windowTitle, page: content.page, navigation: [], heading: "", subheading: nil,
                                 banners: [], sections: [section], message: nil, confirmation: nil)
        return (only.render().joined(separator: "\n"), only.controls.map(\.action))
    }

    private func note(_ content: WindowContent, _ id: String) -> NoteItem? {
        for case .note(let item) in content.allRows where item.id == id { return item }
        return nil
    }

    private func failed(_ kind: UpdateFailureKind, proven: ReleaseVersion? = nil) -> UpdateStatus {
        .failed(UpdateState.Failure(zipSHA256: WindowUpdateTests.digest, kind: kind, at: S.now - 60, provenVersion: proven))
    }

    private var everyFailure: [UpdateFailureKind] {
        UpdateRefusal.allCases.map { .refused($0) } + UpdateFailureWord.allCases.map { .swap($0) } + UpdateFailureWord.allCases.map { .swapNotBack($0) }
            + [.noResult, .unsettled]
    }

    // MARK: The one rule

    func testOnlyAnUpdateTheHelperProvedAndCouldNotPutInPlaceIsFollowedByACommand() throws {
        let command = "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.4.1/install.sh | bash"
        for kind in everyFailure {
            for proven in [nil, WindowUpdateTests.version] {
                for language in Language.allCases {
                    let made = input(UpdateView(status: failed(kind, proven: proven)), language)
                    let allowed = kind.provenSwapFailure && proven != nil
                    for (page, id, prefix) in [(WindowPage.settings, "settings.update", "settings.update"),
                                               (WindowPage.overview, "overview.update", "overview.update")] {
                        let content = build(made, page)
                        let part = try XCTUnwrap(shown(content, section: id), "\(kind) \(page)")
                        let copies = part.actions.filter { if case .copy = $0 { return true } else { return false } }
                        let opens = part.actions.filter { if case .openURL = $0 { return true } else { return false } }
                        XCTAssertTrue(opens.isEmpty, "\(kind) \(page): no address is ever offered here")
                        if allowed {
                            XCTAssertTrue(part.text.contains("| " + command), "\(kind) \(language) \(page):\n\(part.text)")
                            XCTAssertEqual(copies, [.copy(command)], "\(kind) \(page)")
                            XCTAssertEqual(content.control(prefix + ".copy")?.action, .copy(command))
                        } else {
                            // What is said of the failure names nothing to fetch or run …
                            let said = try XCTUnwrap(note(content, prefix + ".failure"), "\(kind) \(page)")
                            for lead in WindowUpdateTests.leads {
                                let words = ((said.title ?? "") + "\n" + said.text).lowercased()
                                XCTAssertFalse(words.contains(lead.lowercased()), "\(kind) \(language) \(page): \(lead)\n\(words)")
                            }
                            XCTAssertTrue(said.actions.isEmpty)
                            // … and nothing around it does: no command row, no button that copies one.
                            for lead in ["curl", "http", "install.sh", "bash", "sudo"] {
                                XCTAssertFalse(part.text.contains(lead), "\(kind) \(language) \(page): \(lead)\n\(part.text)")
                            }
                            let rows = content.sections.first { $0.id == id }?.rows ?? []
                            for case .text(let item) in rows { XCTFail("\(kind) \(page): a command row \(item.id)") }
                            XCTAssertTrue(copies.isEmpty, "\(kind) \(page)")
                            XCTAssertNil(content.control(prefix + ".copy"))
                        }
                    }
                    // The notification never carries a command, whatever failed.
                    if case .failed(let failure) = made.update.status {
                        let notice = UpdateText.notice(.failed(failure), repository: made.repository, language: language)
                        for lead in ["curl", "http", "github", "install.sh", "bash"] { XCTAssertFalse(notice.contains(lead), "\(kind): \(notice)") }
                        XCTAssertFalse(notice.contains("\n"))
                    }
                }
            }
        }
    }

    func testAnUpdateThatIsNotThePublishedBuildSaysSoAndOffersNothingAnywhere() throws {
        let refusals = UpdateRefusal.allCases.filter { $0.refusalClass == .provenance }
        XCTAssertEqual(Set(refusals), [.provenance, .subjectMismatch])
        for refusal in refusals {
            // Even with a version in the record (there is none after a refusal) nothing is offered.
            for proven in [nil, WindowUpdateTests.version] {
                for language in Language.allCases {
                    let made = input(UpdateView(status: failed(.refused(refusal), proven: proven)), language)
                    let sentence = language == .zhHans ? "此更新与已发布的版本不符，未安装" : "This update doesn't match the published build, so it wasn't installed"
                    for (page, id) in [(WindowPage.settings, "settings.update"), (WindowPage.overview, "overview.update")] {
                        let part = try XCTUnwrap(shown(build(made, page), section: id))
                        XCTAssertTrue(part.text.contains(sentence), "\(refusal) \(language) \(page):\n\(part.text)")
                    }
                    for page in WindowPage.allCases {
                        let content = build(made, page)
                        let all = content.render().joined(separator: "\n")
                        XCTAssertFalse(all.contains("/install.sh"), "\(refusal) \(language) \(page)")
                        for control in content.controls {
                            if case .openURL(let address) = control.action { XCTFail("\(page) \(control.id) leads to \(address)") }
                            if case .copy(let text) = control.action { XCTAssertFalse(text.contains("/install.sh"), "\(page) \(control.id)") }
                        }
                    }
                    XCTAssertNil(build(made, .settings).control("settings.releases"), "no way to the downloads while this stands")
                    XCTAssertNil(build(made, .settings).control("settings.update.install"))
                    XCTAssertNil(build(made, .overview).control("overview.update.install"))
                }
            }
        }
        // Without such a refusal the releases page is where it was.
        XCTAssertNotNil(build(input(UpdateView()), .settings).control("settings.releases"))
        XCTAssertNotNil(build(input(UpdateView(status: failed(.refused(.notNewer)))), .settings).control("settings.releases"))
        XCTAssertNotNil(build(input(UpdateView(status: failed(.swap(.interrupted), proven: WindowUpdateTests.version))), .settings)
            .control("settings.releases"))
    }

    func testTheCommandIsMadeFromTheVersionTheHelperProvedAndOnlyForAPublishedBuild() {
        let helpers = ReleaseVersion("0.5.2")!
        let failure = UpdateState.Failure(zipSHA256: WindowUpdateTests.digest, kind: .swap(.appNotReplaced), at: 0, provenVersion: helpers)
        for language in Language.allCases {
            let told = UpdateText.failure(failure, repository: "example/zonecloak", language: language)
            XCTAssertEqual(told.command, "curl -fsSL https://github.com/example/zonecloak/releases/download/v0.5.2/install.sh | bash")
            XCTAssertEqual(told.text, Strings.text(.updFailedSwap, language, ["version": "0.5.2"]))
            // A build that does not say where it was published has no command to give.
            for repository in [nil, "", "example", "example/zone cloak", "example/zonecloak/x", "example/zonecloak;id"] as [String?] {
                let none = UpdateText.failure(failure, repository: repository, language: language)
                XCTAssertNil(none.command, repository ?? "nil")
                XCTAssertEqual(none.text, Strings.text(.updFailedSwapNoCommand, language))
            }
            // Not everything is back as it was: said as it is.
            var broken = failure
            broken.kind = .swap(.rollbackIncomplete)
            let worse = UpdateText.failure(broken, repository: "example/zonecloak", language: language)
            XCTAssertNotNil(worse.command)
            XCTAssertEqual(worse.text, Strings.text(.updFailedIncomplete, language, ["version": "0.5.2"]))
            XCTAssertEqual(UpdateText.failure(broken, repository: nil, language: language).text, Strings.text(.updFailedIncompleteNoCommand, language))
        }
    }

    func testEachClassOfRefusalHasItsOwnPlainSentence() {
        for language in Language.allCases {
            for refusal in UpdateRefusal.allCases {
                let failure = UpdateState.Failure(zipSHA256: WindowUpdateTests.digest, kind: .refused(refusal), at: 0)
                let told = UpdateText.failure(failure, repository: "example/zonecloak", language: language)
                var expected: StringKey
                switch refusal.refusalClass {
                case .provenance: expected = .updFailedProvenance
                case .notApplicable: expected = .updFailedNotApplicable
                case .local: expected = .updFailedLocal
                }
                // A build for a newer macOS is said as just that (`UpdateReviewTests`): the class's
                // sentence names the other two reasons only.
                if refusal == .systemTooOld { expected = .updFailedSystemTooOld }
                XCTAssertEqual(told.text, Strings.text(expected, language), "\(refusal)")
                XCTAssertNil(told.command, "\(refusal)")
                XCTAssertFalse(told.text.contains(refusal.rawValue), "the helper's word for it is not shown")
            }
        }
    }

    // MARK: The section

    func testTheSectionSaysEveryStatusInOneLineInBothLanguages() throws {
        let version = WindowUpdateTests.version
        let statuses: [(UpdateStatus, StringKey, [String: String])] = [
            (.neverChecked, .updNever, [:]),
            (.checking, .updChecking, [:]),
            (.upToDate(checkedAt: S.now - 2 * 3600), .updUpToDate, ["when": "2 hours ago"]),
            (.checkFailed(at: S.now - 5 * 60), .updCheckFailed, ["when": "5 minutes ago"]),
            (.available(version), .updAvailable, ["version": "0.4.1"]),
            (.needsNewerSystem(version), .updNeedsNewerSystem, ["version": "0.4.1"]),
            (.downloading(version), .updDownloading, ["version": "0.4.1"]),
            (.downloadFailed(version), .updDownloadFailed, ["version": "0.4.1"]),
            (.waitingForQuiet(version), .updWaitingQuiet, ["version": "0.4.1"]),
            (.installing(version), .updInstalling, ["version": "0.4.1"]),
            (.installed(version), .updInstalled, ["version": "0.4.1"]),
        ]
        for (status, key, parameters) in statuses {
            let english = Strings.text(key, .en, parameters)
            let part = try XCTUnwrap(shown(build(input(UpdateView(status: status)), .settings), section: "settings.update"))
            XCTAssertTrue(part.text.contains(english), "\(status):\n\(part.text)")
            XCTAssertEqual(part.text.components(separatedBy: english).count, 2, "\(status): said once")
            for language in Language.allCases {
                let line = UpdateText.status(status, now: S.now, repository: "example/zonecloak", language: language)
                XCTAssertFalse(line.isEmpty)
                XCTAssertFalse(line.contains("{"), "\(status) \(language): \(line)")
                XCTAssertFalse(line.contains("\n"))
                let made = try XCTUnwrap(shown(build(input(UpdateView(status: status), language), .settings), section: "settings.update"))
                XCTAssertTrue(made.text.contains(line), "\(status) \(language)")
            }
        }
        // Installing before the helper named the version: no gap where the version would stand.
        for language in Language.allCases {
            let line = UpdateText.status(.installing(nil), now: S.now, repository: nil, language: language)
            XCTAssertFalse(line.contains("  "), line)
            XCTAssertFalse(line.contains("{"), line)
        }
    }

    func testHowLongAgoIsSaidWithoutATimeOfDay() {
        func ago(_ seconds: Double, _ language: Language = .en) -> String { UpdateText.ago(S.now - seconds, now: S.now, language: language) }
        XCTAssertEqual(ago(0), "just now")
        XCTAssertEqual(ago(59), "just now")
        XCTAssertEqual(ago(-500), "just now", "the clock was set back")
        XCTAssertEqual(ago(60), "1 minute ago")
        XCTAssertEqual(ago(3599), "59 minutes ago")
        XCTAssertEqual(ago(3600), "1 hour ago")
        XCTAssertEqual(ago(86_399), "23 hours ago")
        XCTAssertEqual(ago(86_400), "1 day ago")
        XCTAssertEqual(ago(40 * 86_400), "40 days ago")
        XCTAssertEqual(ago(.infinity), "just now")
        XCTAssertEqual(ago(7200, .zhHans), "2 小时前")
        XCTAssertEqual(ago(0, .zhHans), "刚刚")
    }

    func testTheThreeModesAreOneChoice() throws {
        for mode in UpdateMode.allCases {
            let made = input(UpdateView(mode: mode))
            let content = build(made, .settings)
            var choice: ChoiceItem?
            for case .choice(let item) in content.allRows where item.id == "settings.update.mode" { choice = item }
            let item = try XCTUnwrap(choice)
            XCTAssertEqual(item.options.map(\.id), ["settings.update.mode.automatic", "settings.update.mode.notify", "settings.update.mode.off"])
            XCTAssertEqual(item.options.map(\.action), [.setUpdateMode(.automatic), .setUpdateMode(.notify), .setUpdateMode(.off)])
            XCTAssertEqual(item.selected, "settings.update.mode.\(mode.rawValue)")
            for other in UpdateMode.allCases {
                var ui = WindowUIState()
                let effects = WindowModel.reduce(&ui, .setUpdateMode(other), input: made)
                XCTAssertEqual(effects, other == mode ? [] : [.setUpdateMode(other)], "\(mode) → \(other)")
                XCTAssertNil(ui.pending)
                XCTAssertFalse(WindowModel.needsAdministrator(.setUpdateMode(other)), "the user's own choice: no password")
            }
        }
        XCTAssertFalse(WindowModel.needsAdministrator(.checkForUpdates))
        XCTAssertFalse(WindowModel.needsAdministrator(.installUpdate))
    }

    func testTheButtonsAreThereWhenTheyCanDoSomething() {
        let version = WindowUpdateTests.version
        func controls(_ view: UpdateView) -> (check: WindowContent.Control?, install: WindowContent.Control?) {
            let content = build(input(view), .settings)
            return (content.control("settings.update.check"), content.control("settings.update.install"))
        }
        XCTAssertEqual(controls(UpdateView()).check?.enabled, true)
        XCTAssertEqual(controls(UpdateView()).check?.action, .checkForUpdates)
        XCTAssertNil(controls(UpdateView()).install)
        XCTAssertEqual(controls(UpdateView(status: .checking, canCheck: false)).check?.enabled, false)
        XCTAssertEqual(controls(UpdateView(status: .installing(version), canCheck: false)).check?.enabled, false)
        for status in [UpdateStatus.available(version), .downloadFailed(version)] {
            XCTAssertEqual(controls(UpdateView(mode: .notify, status: status)).install?.action, .installUpdate, "\(status)")
        }
        for status in [UpdateStatus.waitingForQuiet(version), .needsNewerSystem(version), .installed(version), .downloading(version),
                       .upToDate(checkedAt: 0), .neverChecked] {
            XCTAssertNil(controls(UpdateView(status: status)).install, "\(status)")
        }
    }

    func testABuildWithoutAChannelSaysSoAndOffersNoControls() throws {
        for language in Language.allCases {
            let part = try XCTUnwrap(shown(build(input(UpdateView(status: .unavailable, canCheck: false), language), .settings), section: "settings.update"))
            XCTAssertTrue(part.text.contains(Strings.text(.updNoRepository, language)))
            XCTAssertTrue(part.actions.isEmpty)
        }
    }

    func testACopyThatIsNotInstalledHasNoUpdates() {
        let made = input(UpdateView(mode: .notify, status: .available(WindowUpdateTests.version)), sample: "notInstalled")
        XCTAssertFalse(build(made, .settings).sections.contains { $0.id == "settings.update" }, "there is no helper to install with")
        XCTAssertFalse(build(made, .overview).sections.contains { $0.id == "overview.update" })
    }

    func testWithoutTheVPNTheSectionSaysWhyNothingHappensByItself() throws {
        for language in Language.allCases {
            let note = Strings.text(.updNoTunnelNote, language)
            let outside = try XCTUnwrap(shown(build(input(UpdateView(tunnel: false), language), .settings), section: "settings.update"))
            XCTAssertTrue(outside.text.contains(note))
            let through = try XCTUnwrap(shown(build(input(UpdateView(tunnel: true), language), .settings), section: "settings.update"))
            XCTAssertFalse(through.text.contains(note))
            let off = try XCTUnwrap(shown(build(input(UpdateView(mode: .off, tunnel: false), language), .settings), section: "settings.update"))
            XCTAssertFalse(off.text.contains(note), "nothing happens by itself anyway")
        }
    }

    func testWithDNSOutsideTheVPNTheSectionSaysWhatItWaitsFor() throws {
        for language in Language.allCases {
            let note = Strings.text(.updNoDNSTunnelNote, language)
            let outside = try XCTUnwrap(shown(build(input(UpdateView(tunnel: true, dnsThroughTunnel: false), language), .settings),
                                              section: "settings.update"))
            XCTAssertTrue(outside.text.contains(note))
            XCTAssertFalse(outside.text.contains(Strings.text(.updNoTunnelNote, language)))
            // No route: the route is what it waits for first.
            let neither = try XCTUnwrap(shown(build(input(UpdateView(tunnel: false, dnsThroughTunnel: false), language), .settings),
                                              section: "settings.update"))
            XCTAssertTrue(neither.text.contains(Strings.text(.updNoTunnelNote, language)))
            XCTAssertFalse(neither.text.contains(note))
            let off = try XCTUnwrap(shown(build(input(UpdateView(mode: .off, tunnel: true, dnsThroughTunnel: false), language), .settings),
                                          section: "settings.update"))
            XCTAssertFalse(off.text.contains(note), "nothing happens by itself anyway")
        }
    }

    func testCheckNowWithDNSOutsideTheVPNIsAskedFirstAndSaysWhy() throws {
        for language in Language.allCases {
            let outside = input(UpdateView(tunnel: true, dnsThroughTunnel: false), language)
            var ui = WindowUIState()
            ui.page = .settings
            XCTAssertEqual(WindowModel.reduce(&ui, .checkForUpdates, input: outside), [], "nothing leaves before the answer")
            let question = try XCTUnwrap(WindowModel.build(outside, ui: ui).confirmation)
            XCTAssertEqual(question.text, Strings.text(.updConfirmDNSOffVPNText, language))
            XCTAssertEqual(WindowModel.reduce(&ui, .confirm, input: outside), [.update(.check, offTunnelConfirmed: true)])
            // The download is asked about the same way.
            let available = input(UpdateView(mode: .notify, status: .available(WindowUpdateTests.version), tunnel: true,
                                             dnsThroughTunnel: false), language)
            var install = WindowUIState()
            XCTAssertEqual(WindowModel.reduce(&install, .installUpdate, input: available), [])
            XCTAssertEqual(try XCTUnwrap(WindowModel.build(available, ui: install).confirmation).text,
                           Strings.text(.updConfirmDNSOffVPNText, language))
        }
    }

    // MARK: The card

    func testTheOverviewHasACardOnlyForWhatTheUserIsToDecideOrKnow() throws {
        let version = WindowUpdateTests.version
        func card(_ view: UpdateView, _ language: Language = .en) -> (text: String, actions: [WindowAction])? {
            shown(build(input(view, language), .overview), section: "overview.update")
        }
        for language in Language.allCases {
            let offered = try XCTUnwrap(card(UpdateView(mode: .notify, status: .available(version)), language))
            XCTAssertTrue(offered.text.contains(Strings.text(.updCardAvailableTitle, language, ["version": "0.4.1"])))
            XCTAssertTrue(offered.text.contains(Strings.text(.updCardAvailableText, language)))
            XCTAssertEqual(offered.actions, [.installUpdate])
            let failure = try XCTUnwrap(card(UpdateView(status: failed(.refused(.signature))), language))
            XCTAssertTrue(failure.text.contains(Strings.text(.updCardFailedTitle, language)))
            XCTAssertTrue(failure.text.contains(Strings.text(.updFailedLocal, language)))
            XCTAssertTrue(failure.actions.isEmpty)
        }
        XCTAssertNotNil(card(UpdateView(mode: .off, status: .available(version))), "found by a check the user made by hand")
        XCTAssertNil(card(UpdateView(mode: .automatic, status: .available(version))), "automatic installs it without a word")
        for status in [UpdateStatus.neverChecked, .checking, .upToDate(checkedAt: 0), .checkFailed(at: 0), .needsNewerSystem(version),
                       .downloading(version), .downloadFailed(version), .waitingForQuiet(version), .installing(version), .installed(version),
                       .unavailable] {
            for mode in UpdateMode.allCases { XCTAssertNil(card(UpdateView(mode: mode, status: status)), "\(mode) \(status)") }
        }
        // The card comes right after the header and the Issues (none here), before Connection.
        let ids = build(input(UpdateView(mode: .notify, status: .available(version))), .overview).sections.map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), ["overview.update", "overview.connection"])
    }

    // MARK: Without the VPN: asked first

    func testCheckNowWithoutTheVPNIsAskedFirst() throws {
        for language in Language.allCases {
            let outside = input(UpdateView(tunnel: false), language)
            var ui = WindowUIState()
            ui.page = .settings
            XCTAssertEqual(WindowModel.reduce(&ui, .checkForUpdates, input: outside), [], "nothing leaves before the answer")
            XCTAssertEqual(ui.pending, .checkForUpdates)
            let question = try XCTUnwrap(WindowModel.build(outside, ui: ui).confirmation)
            XCTAssertEqual(question.title, Strings.text(.updConfirmCheckTitle, language))
            XCTAssertEqual(question.text, Strings.text(.updConfirmOffVPNText, language))
            XCTAssertEqual(question.confirm.title, Strings.text(.updConfirmContinue, language))
            XCTAssertEqual(question.confirm.action, .confirm)
            // No:
            var no = ui
            XCTAssertEqual(WindowModel.reduce(&no, .dismissConfirmation, input: outside), [])
            XCTAssertNil(no.pending)
            // Yes:
            XCTAssertEqual(WindowModel.reduce(&ui, .confirm, input: outside), [.update(.check, offTunnelConfirmed: true)])
            XCTAssertNil(ui.pending)
            // The VPN came up while the question stood: the yes is not needed, and not passed on.
            var late = WindowUIState()
            _ = WindowModel.reduce(&late, .checkForUpdates, input: outside)
            XCTAssertEqual(WindowModel.reduce(&late, .confirm, input: input(UpdateView(tunnel: true), language)),
                           [.update(.check, offTunnelConfirmed: false)])
        }
        // Through the VPN nothing is asked.
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .checkForUpdates, input: input(UpdateView(tunnel: true))), [.update(.check, offTunnelConfirmed: false)])
        XCTAssertNil(ui.pending)
        // Nothing to press: nothing asked, nothing done.
        for tunnel in [true, false] {
            XCTAssertEqual(WindowModel.reduce(&ui, .checkForUpdates, input: input(UpdateView(tunnel: tunnel, canCheck: false))), [])
            XCTAssertNil(ui.pending)
        }
    }

    func testInstallAsksOnlyWhenTheDownloadWouldLeaveWithoutTheVPN() throws {
        let version = WindowUpdateTests.version
        var ui = WindowUIState()
        let outside = input(UpdateView(mode: .notify, status: .available(version), tunnel: false))
        XCTAssertEqual(WindowModel.reduce(&ui, .installUpdate, input: outside), [])
        XCTAssertEqual(ui.pending, .installUpdate)
        let question = try XCTUnwrap(WindowModel.build(outside, ui: ui).confirmation)
        XCTAssertEqual(question.title, Strings.text(.updConfirmInstallTitle, .en))
        XCTAssertEqual(WindowModel.reduce(&ui, .confirm, input: outside), [.update(.install, offTunnelConfirmed: true)])
        // Here already: installing asks nothing of the network.
        let here = input(UpdateView(mode: .notify, status: .available(version), tunnel: false, downloaded: true))
        XCTAssertEqual(WindowModel.reduce(&ui, .installUpdate, input: here), [.update(.install, offTunnelConfirmed: false)])
        XCTAssertNil(ui.pending)
        let through = input(UpdateView(mode: .notify, status: .available(version)))
        XCTAssertEqual(WindowModel.reduce(&ui, .installUpdate, input: through), [.update(.install, offTunnelConfirmed: false)])
        // Nothing to install: the action does nothing.
        for tunnel in [true, false] {
            XCTAssertEqual(WindowModel.reduce(&ui, .installUpdate, input: input(UpdateView(status: .upToDate(checkedAt: 0), tunnel: tunnel))), [])
            XCTAssertNil(ui.pending)
        }
    }

    func testWhatTheUpdaterAnsweredIsSaidOnlyWhenNothingWasStarted() {
        for language in Language.allCases {
            let effect = WindowEffect.update(.check, offTunnelConfirmed: false)
            var ui = WindowUIState()
            WindowModel.received(&ui, WindowModel.updateAnswer(.started, language: language), for: effect, language: language)
            XCTAssertNil(ui.message, "the status line shows what is under way")
            let said: [(UpdateRequestAnswer, StringKey)] = [(.busy, .updMsgBusy), (.nothingToInstall, .updMsgNothingToInstall),
                                                            (.noChannel, .updNoRepository), (.needsConfirmation, .updMsgRouteChanged)]
            for (answer, key) in said {
                ui.message = nil
                WindowModel.received(&ui, WindowModel.updateAnswer(answer, language: language), for: effect, language: language)
                XCTAssertEqual(ui.message?.text, Strings.text(key, language), "\(answer)")
            }
            ui.message = nil
            WindowModel.received(&ui, .done, for: .setUpdateMode(.off), language: language)
            XCTAssertNil(ui.message)
        }
    }

    // MARK: The samples

    func testTheSamplesShowWhatTheyAreNamedFor() throws {
        func text(_ name: String, _ language: Language = .zhHans) throws -> String {
            let content = try XCTUnwrap(S.content(name, language: language), name)
            var lines = content.render()
            if let question = content.confirmation { lines += [question.title, question.text] }
            return lines.joined(separator: "\n")
        }
        XCTAssertTrue(try text("updateUpToDate").contains("已是最新版本 · 2 小时前检查"))
        XCTAssertTrue(try text("updateAvailable").contains("有新版本 0.4.1"))
        XCTAssertTrue(try text("updateWaiting").contains("0.4.1 已下载"))
        XCTAssertTrue(try text("updateInstalling").contains("正在安装 0.4.1"))
        XCTAssertTrue(try text("updateInstalled").contains("已更新到 0.4.1"))
        XCTAssertTrue(try text("updateFailedSwap").contains("| curl -fsSL https://github.com/example/zonecloak/releases/download/v0.4.1/install.sh | bash"))
        XCTAssertTrue(try text("updateRefused").contains("此更新与已发布的版本不符，未安装"))
        XCTAssertFalse(try text("updateRefused").contains("curl"))
        XCTAssertTrue(try text("updateOffVPN").contains("不经 VPN 检查更新？"))
        XCTAssertTrue(try text("updateOffVPN", .en).contains("GitHub will see your real IP address"))
        for name in S.names where name.hasPrefix("update") { XCTAssertNotNil(S.sample(name), name) }
    }
}
