import Foundation
import XCTest
@testable import ZCCore

/// What "About ZoneCloak" says and offers (0.4.2): the window, its ways in (the app menu, the
/// status menu, Settings) and the command the gallery uses to take its picture.
final class AboutTests: XCTestCase {
    private func about(_ language: Language = .en, version: String = "0.4.2", build: String? = "412",
                       repository: String? = "owner/zonecloak", canCheck: Bool = true) -> AboutContent {
        AboutContent.build(language: language, version: version, build: build, repository: repository, canCheckForUpdates: canCheck)
    }

    // MARK: What it says

    func testItSaysWhoMadeItAndUnderWhichLicenceInEnglish() {
        let content = about(.en)
        XCTAssertEqual(content.windowTitle, "About ZoneCloak")
        XCTAssertEqual(content.name, "ZoneCloak")
        XCTAssertEqual(content.version, "Version 0.4.2 (412)")
        XCTAssertEqual(content.tagline, "Keeps your Mac's time zone in step with your VPN.")
        XCTAssertEqual(content.copyright, "© 2026 Wang Yu'ang")
        XCTAssertEqual(content.license, "MIT License")
        // One footer line, the name said once (0.4.3: no "Designed and developed by").
        XCTAssertEqual(content.footer, "© 2026 Wang Yu'ang · MIT License")
        XCTAssertEqual(content.render().filter { $0.contains("Yu'ang") }, ["© 2026 Wang Yu'ang · MIT License"])
        XCTAssertEqual(content.noticesTitle, "Third-Party Notices")
    }

    func testItSaysWhoMadeItAndUnderWhichLicenceInChinese() {
        let content = about(.zhHans)
        XCTAssertEqual(content.windowTitle, "关于 ZoneCloak")
        XCTAssertEqual(content.name, "ZoneCloak")
        // Half-width brackets around the build number, as in a version (r6-6 §4.2).
        XCTAssertEqual(content.version, "版本 0.4.2 (412)")
        XCTAssertEqual(content.tagline, "让 Mac 的时区始终与 VPN 出口一致。")
        XCTAssertEqual(content.copyright, "© 2026 王宇昂")
        XCTAssertEqual(content.license, "MIT 许可证")
        XCTAssertEqual(content.footer, "© 2026 王宇昂 · MIT 许可证")
        XCTAssertEqual(content.render().filter { $0.contains("王宇昂") }, ["© 2026 王宇昂 · MIT 许可证"])
        XCTAssertEqual(content.noticesTitle, "第三方声明")
    }

    /// The build number is said only when there is one that adds something.
    func testTheBuildNumberIsLeftOutWhenThereIsNoneToSay() {
        XCTAssertEqual(about(build: nil).version, "Version 0.4.2")
        XCTAssertEqual(about(build: "").version, "Version 0.4.2")
        XCTAssertEqual(about(build: "  ").version, "Version 0.4.2")
        XCTAssertEqual(about(version: "0.4.2", build: "0.4.2").version, "Version 0.4.2")
        XCTAssertEqual(about(.zhHans, build: nil).version, "版本 0.4.2")
        XCTAssertEqual(about(version: "0.4.2-dev", build: "7").version, "Version 0.4.2-dev (7)")
    }

    /// The website is the repository the build states, and nothing else: no repository, no website.
    func testTheWebsiteIsTheStatedRepositoryOrNothing() {
        let content = about(repository: "owner/zonecloak")
        XCTAssertEqual(content.website, "https://github.com/owner/zonecloak")
        XCTAssertEqual(content.action("about.website")?.kind, .openURL("https://github.com/owner/zonecloak"))
        for repository in [nil, "", "owner", "owner/", "/name", "owner/name/extra", "own er/name", "owner/..", "a/b?c=d"] as [String?] {
            let without = about(repository: repository)
            XCTAssertNil(without.website, "\(String(describing: repository))")
            XCTAssertNil(without.action("about.website"), "\(String(describing: repository))")
            XCTAssertNotNil(without.action("about.license"), "the other buttons stay")
        }
    }

    func testTheButtonsAreWebsiteLicencePrivacyAndUpdatesInThatOrder() {
        let content = about(.en)
        XCTAssertEqual(content.actions.map(\.id), ["about.website", "about.license", "about.privacy", "about.updates"])
        XCTAssertEqual(content.actions.map(\.title), ["Website", "License", "Privacy", "Check for Updates…"])
        XCTAssertEqual(content.actions.map(\.kind), [.openURL("https://github.com/owner/zonecloak"), .viewLicense, .showPrivacy, .checkForUpdates])
        XCTAssertEqual(about(.zhHans).actions.map(\.title), ["网站", "许可证", "隐私", "检查更新…"])
        // The row of links is "Website · License · Privacy"; Check for Updates stays a command of
        // the window (the menu and Settings show it), not a link (0.4.3).
        XCTAssertEqual(content.actions.filter { $0.placement == .link }.map(\.id), ["about.website", "about.license", "about.privacy"])
        XCTAssertEqual(content.action("about.updates")?.placement, .command)
    }

    /// A build that cannot check (no update channel, or a check under way) shows the button greyed.
    func testCheckForUpdatesIsGreyedWhenNoCheckCanStart() {
        XCTAssertEqual(about(canCheck: true).action("about.updates")?.enabled, true)
        XCTAssertEqual(about(canCheck: false).action("about.updates")?.enabled, false)
        XCTAssertEqual(about(canCheck: false).action("about.license")?.enabled, true)
    }

    /// "Check for Updates" is the existing check of the Settings page, with its question when the
    /// request would go out without the VPN: the main window opens on Settings and checks there.
    func testCheckForUpdatesIsTheSettingsPagesOwnCheck() {
        XCTAssertEqual(AboutContent.windowActions(for: .checkForUpdates), [.go(.settings), .checkForUpdates])
        XCTAssertEqual(AboutContent.windowActions(for: .viewLicense), [])
        XCTAssertEqual(AboutContent.windowActions(for: .showPrivacy), [])
        XCTAssertEqual(AboutContent.windowActions(for: .openURL("https://github.com/owner/zonecloak")), [])

        // Through the VPN the check starts at once; outside it, the window asks first.
        var input = WindowSamples.sample("configured")!.input
        input.update.canCheck = true
        input.update.tunnel = true
        input.update.dnsThroughTunnel = true
        var ui = WindowUIState()
        var effects: [WindowEffect] = []
        for action in AboutContent.windowActions(for: .checkForUpdates) { effects += WindowModel.reduce(&ui, action, input: input) }
        XCTAssertEqual(ui.page, .settings)
        XCTAssertTrue(effects.contains(.update(.check, offTunnelConfirmed: false)), "\(effects)")
        input.update.tunnel = false
        ui = WindowUIState()
        effects = []
        for action in AboutContent.windowActions(for: .checkForUpdates) { effects += WindowModel.reduce(&ui, action, input: input) }
        XCTAssertFalse(effects.contains { if case .update = $0 { return true }; return false }, "nothing goes out unasked")
        XCTAssertEqual(ui.pending, .checkForUpdates, "the question is open in the window")
    }

    /// The privacy summary says what goes out and where, in both languages, and promises nothing
    /// the code does not keep (see `docs/DESIGN.md`, "关于 ZoneCloak").
    func testThePrivacySummarySaysWhatLeavesTheMac() {
        let en = about(.en).privacy.joined(separator: "\n")
        for word in ["no analytics", "IP services", "only while", "GitHub", "nothing that identifies this Mac", "DNS", "on this Mac"] {
            XCTAssertTrue(en.contains(word), "English privacy text lacks '\(word)':\n\(en)")
        }
        let zh = about(.zhHans).privacy.joined(separator: "\n")
        for word in ["统计", "IP 服务", "GitHub", "DNS", "本机"] {
            XCTAssertTrue(zh.contains(word), "Chinese privacy text lacks '\(word)':\n\(zh)")
        }
        XCTAssertEqual(about(.en).privacy.count, about(.zhHans).privacy.count)
        XCTAssertEqual(about(.en).privacyTitle, "Privacy")
        XCTAssertEqual(about(.zhHans).privacyTitle, "隐私")
    }

    /// No third-party code is bundled (Package.swift has no dependencies): the acknowledgements
    /// name the data that is, and say so.
    func testTheAcknowledgementsNameTheEmbeddedDataAndNoCode() {
        let en = about(.en).acknowledgements
        for word in ["Sigstore", "Fulcio", "Rekor", "Unicode CLDR", "Unicode License", "no third-party code"] {
            XCTAssertTrue(en.contains(word), "lacks '\(word)': \(en)")
        }
        let zh = about(.zhHans).acknowledgements
        for word in ["Sigstore", "Fulcio", "Rekor", "Unicode CLDR", "第三方代码"] {
            XCTAssertTrue(zh.contains(word), "lacks '\(word)': \(zh)")
        }
    }

    func testTheLicenceSheetHasATitleAndAWayOut() {
        XCTAssertEqual(about(.en).licenseTitle, "MIT License")
        XCTAssertEqual(about(.en).done, "Done")
        XCTAssertEqual(about(.zhHans).done, "完成")
        XCTAssertFalse(about(.en).licenseMissing.isEmpty)
        XCTAssertFalse(about(.zhHans).licenseMissing.isEmpty)
    }

    func testTheTextReadsAsOneBlock() {
        let lines = about(.en).render()
        XCTAssertEqual(lines.first, "# About ZoneCloak")
        XCTAssertTrue(lines.contains("ZoneCloak"))
        XCTAssertTrue(lines.contains("Version 0.4.2 (412)"))
        XCTAssertTrue(lines.contains("[Website] about.website → https://github.com/owner/zonecloak"))
        XCTAssertTrue(lines.contains("[Check for Updates…] about.updates (command)"))
        XCTAssertTrue(about(canCheck: false).render().contains("[Check for Updates…] about.updates (disabled) (command)"))
    }

    // MARK: The ways in

    func testTheStatusMenuOffersAboutBelowTheWindow() {
        let input = WindowSamples.sample("configured")!.input
        let items = MenuModel.build(input)
        let open = items.firstIndex { $0.command == .openWindow && $0.kind == .action }
        let about = items.firstIndex { $0.command == .showAbout }
        XCTAssertNotNil(open)
        // Below the window and Settings (0.4.3); no ellipsis: nothing more is asked.
        XCTAssertEqual(about, open.map { $0 + 2 }, "\(MenuModel.render(items))")
        XCTAssertEqual(about.map { items[$0].title }, "About ZoneCloak")
        var zh = input
        zh.language = .zhHans
        XCTAssertTrue(MenuModel.build(zh).contains { $0.command == .showAbout && $0.title == "关于 ZoneCloak" })
    }

    func testTheAppMenusItemNamesTheAppWithoutAnEllipsis() {
        XCTAssertEqual(Strings.text(.abAppMenuItem, .en), "About ZoneCloak")
        XCTAssertEqual(Strings.text(.abAppMenuItem, .zhHans), "关于 ZoneCloak")
    }

    func testSettingsHasAnAboutButtonNextToTheVersion() throws {
        for name in ["configured", "notInstalled"] {
            guard let sample = WindowSamples.sample(name) else { continue }
            var input = sample.input
            input.repository = nil
            var onSettings = WindowUIState()
            onSettings.page = .settings
            let content = WindowModel.build(input, ui: onSettings)
            let control = try XCTUnwrap(content.control("settings.about.show"), name)
            XCTAssertEqual(control.action, .showAbout)
            XCTAssertEqual(control.title, "About ZoneCloak")
            XCTAssertTrue(content.render().contains { $0.contains(input.version) }, "the version row stays")
        }
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .showAbout, input: WindowSamples.sample("configured")!.input), [.showAbout])
        XCTAssertFalse(WindowModel.needsAdministrator(.showAbout))
        XCTAssertFalse(WindowModel.needsRealClick(.showAbout))
    }

    // MARK: The command for the gallery

    func testTheAboutCommandCarriesALanguageAndAnAppearanceOnly() throws {
        let id = "00000000-0000-0000-0000-000000000001"
        for command: CLICommand in [.debugAbout(language: nil, dark: false, close: false), .debugAbout(language: "zh", dark: true, close: false),
                                    .debugAbout(language: "en", dark: false, close: true)] {
            let data = try CLIProtocol.encode(CLIRequest(id: id, createdAt: 1000, command: command))
            XCTAssertEqual(try CLIProtocol.decode(data, now: 1000).command, command)
        }
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: 1000, command: .debugAbout(language: "fr", dark: false, close: false)))) {
            XCTAssertEqual($0 as? ProtocolError, .invalid("language"))
        }
        let stray = #"{"id":"\#(id)","createdAt":1000,"command":"debugAbout","dark":false,"close":false,"page":"apps"}"#
        XCTAssertThrowsError(try CLIProtocol.decode(Data(stray.utf8), now: 1000))
        let missing = #"{"id":"\#(id)","createdAt":1000,"command":"debugAbout","dark":false}"#
        XCTAssertThrowsError(try CLIProtocol.decode(Data(missing.utf8), now: 1000))
    }

    func testTheCommandLineSaysDebugAbout() {
        func parsed(_ arguments: String...) -> CLICommand? {
            if case .success(let invocation) = CLIArguments.parse(arguments) { return invocation.command }
            return nil
        }
        XCTAssertEqual(parsed("debug", "about"), .debugAbout(language: nil, dark: false, close: false))
        XCTAssertEqual(parsed("debug", "about", "--lang", "zh", "--dark"), .debugAbout(language: "zh", dark: true, close: false))
        XCTAssertEqual(parsed("debug", "about", "--close"), .debugAbout(language: nil, dark: false, close: true))
        XCTAssertNil(parsed("debug", "about", "--lang", "fr"))
        XCTAssertNil(parsed("debug", "about", "--page", "apps"))
        XCTAssertNil(parsed("debug", "about", "--sample", "configured"))
        XCTAssertNil(parsed("debug", "about", "--dark", "--dark"))
        XCTAssertNil(parsed("debug", "about", "extra"))
    }

    /// The agent hands the command to the app as a request for the About window, with the facts
    /// of what is on the screen as the answer, as `debug window` does.
    func testTheAgentShowsTheAboutWindowForTheCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-about-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = Store(home: home)
        try store.prepare()
        XCTAssertTrue(store.acquireLock())
        defer { store.releaseLock() }
        let host = FakeAgentHost()
        host.store = store
        let agent = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.4.2", language: .en,
                                 startedByLaunchd: true, seed: 3)
        agent.start()
        var answers: [CLIResponse] = []
        for command: CLICommand in [.debugAbout(language: "zh", dark: true, close: false), .debugAbout(language: nil, dark: false, close: true)] {
            agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000001", createdAt: host.wall, command: command)) { answers.append($0) }
        }
        XCTAssertEqual(answers.map(\.exitCode), [CLIExit.ok, CLIExit.ok])
        XCTAssertEqual(answers.first?.output, "{}")
        XCTAssertEqual(host.windowRequests, [
            WindowRequest(language: .zhHans, dark: true, wantsFacts: true, about: true),
            WindowRequest(close: true, wantsFacts: true, about: true),
        ])
    }

    func testTheRequestForTheAboutWindowSaysSo() {
        XCTAssertFalse(WindowRequest().about)
        let request = WindowRequest(language: .zhHans, dark: true, wantsFacts: true, about: true)
        XCTAssertTrue(request.about)
        XCTAssertNotEqual(request, WindowRequest(language: .zhHans, dark: true, wantsFacts: true))
    }
}
