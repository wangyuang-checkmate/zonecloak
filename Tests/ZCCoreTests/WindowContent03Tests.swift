import XCTest
@testable import ZCCore

/// What holds for every page of the 0.3.0 window in every sample state and both languages, and for
/// the window's content as data.
final class WindowContent03Tests: XCTestCase {

    private func every(_ body: (String, WindowPage, Language, WindowContent) throws -> Void) rethrows {
        for name in WindowSamples.names {
            for language in Language.allCases {
                for page in WindowPage.allCases {
                    guard let made = WindowSamples.content(name, page: page, language: language) else {
                        XCTFail("no sample \(name)")
                        continue
                    }
                    try body(name, page, language, made)
                }
            }
        }
    }

    private func text(_ content: WindowContent) -> String { content.render().joined(separator: "\n") }

    func testEverySampleBuildsOnEveryPageInBothLanguages() {
        XCTAssertEqual(Set(WindowSamples.names).count, WindowSamples.names.count)
        XCTAssertNil(WindowSamples.sample("no such sample"))
        every { name, page, language, made in
            let place = "\(name) \(page) \(language)"
            XCTAssertEqual(made.page, page, place)
            XCTAssertEqual(made.navigation.map(\.page), WindowPage.allCases, place)
            XCTAssertEqual(made.navigation.filter(\.selected).map(\.page), [page], place)
            XCTAssertFalse(made.heading.isEmpty, place)
            XCTAssertFalse(made.sections.isEmpty, place)
            XCTAssertEqual(made.windowTitle, WindowSamples.title(name), "a made-up state says so in its title")

            let controls = made.controls.map(\.id)
            XCTAssertEqual(Set(controls).count, controls.count, "\(place): \(controls.sorted())")
            for id in controls { XCTAssertTrue(CLIProtocol.isControlIdentifier(id), "\(place): \(id)") }
            for control in made.controls { XCTAssertFalse(control.title.isEmpty, "\(place): \(control.id)") }
            let rows = made.sections.flatMap(\.rows).map(\.id) + made.sections.map(\.id) + made.banners.map(\.id)
            XCTAssertEqual(Set(rows).count, rows.count, "\(place): the views tell rows apart by these")

            let all = text(made)
            // No placeholder is left unfilled (a search field is written in braces by the text form).
            let unfilled = all.split(separator: "\n").filter { $0.contains("{") && !$0.hasPrefix("{") }
            XCTAssertEqual(unfilled, [], place)
            // The commands the window gives, as text to copy: the uninstaller on the settings page, and
            // the installer on the Overview of a copy that was never installed (field review INST-1),
            // when the build is a release that has one. Since 0.4.0 also the installer of an update the
            // helper proved and could not put in place, on the Overview's card (`UpdateText.failure`
            // decides that; WindowUpdateTests holds it to exactly that case).
            let input = WindowSamples.sample(name)?.input
            var provenUpdate = false
            if let input = input, case .failed(let failure) = input.update.status {
                provenUpdate = UpdateText.failure(failure, repository: input.repository, language: language).command != nil
            }
            let installer = page == .overview && (provenUpdate || (input.map { ProtectionHeadline($0) } == .notInstalled
                && input.flatMap { WindowModel.installCommand(repository: $0.repository, version: $0.version) } != nil))
            if page != .settings && !installer { XCTAssertFalse(all.contains("curl "), "\(place): \(all)") }
            if installer { XCTAssertTrue(all.contains("/install.sh | bash"), place) }
            XCTAssertFalse(all.contains(" --"), place)
        }
    }

    /// The real zone (an exit the agent located that the helper refused may be the home network)
    /// and the client's node (users name nodes after places) are never on a page or in the menu,
    /// whatever the state; nor is anything like an address.
    func testNoPageAndNoMenuShowsTheRealZoneTheNodeOrAnAddress() {
        let forbidden = ["Kathmandu", "加德满都", "home relay", "JP Tokyo 01"]
        func check(_ shown: String, _ place: String) {
            for word in forbidden { XCTAssertFalse(shown.contains(word), "\(word) in \(place):\n\(shown)") }
            XCTAssertNil(shown.range(of: #"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, options: .regularExpression), place)
            XCTAssertNil(shown.range(of: #"[0-9a-fA-F]{1,4}:[0-9a-fA-F]{1,4}:[0-9a-fA-F]{0,4}"#, options: .regularExpression), place)
        }
        every { name, page, language, made in check(text(made), "\(name) \(page) \(language)") }
        for name in WindowSamples.names {
            for language in Language.allCases {
                check(MenuModel.render(WindowSamples.menu(name, language: language) ?? []).joined(separator: "\n"), "menu \(name)")
            }
        }
        // The samples do hold them: a test that looked for words nobody put in would prove nothing.
        guard case .confirmed(let measured)? = WindowSamples.sample("direct").map({ $0.input.protection.exit }) else {
            return XCTFail("the sample measured no zone")
        }
        XCTAssertEqual(measured, "Asia/Kathmandu")
        guard case .read(let state, _, _, _)? = WindowSamples.sample("configured")?.input.client?.status else { return XCTFail("no client") }
        XCTAssertEqual(state.globalNode, WindowSamples.nodeName)
    }

    func testNothingOnTheChinesePagesIsLeftInEnglish() {
        // Every control's title has Chinese in it, or is a name (of an app, or of a zone in the picker).
        let names: Set<String> = ["ZoneCloak", "Google Chrome", "Microsoft Edge", "Firefox", "Safari", "Microsoft Word", "Slack", "Notes",
                                  "Mail", "ChatGPT", "Terminal"]
        for name in ["configured", "fresh", "frozen", "frozenByAgent", "off", "needsRestart", "stoppedFollowing", "manualZone",
                     "locationServices", "fixes", "migrated", "checkFailed", "environmentFound"] {
            for page in WindowPage.allCases {
                guard let made = WindowSamples.content(name, page: page, language: .zhHans) else { return XCTFail(name) }
                for control in made.controls where !control.id.hasPrefix("zone.pick.") && !control.id.hasPrefix("apps.add.") {
                    let chinese = control.title.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
                    XCTAssertTrue(chinese || names.contains(control.title), "\(name) \(page): \(control.id) = \(control.title)")
                }
                XCTAssertTrue(made.heading.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }, made.heading)
            }
        }
    }

    // MARK: The content as data

    func testWhileAQuestionIsShowingOnlyItsButtonsCanBeUsed() throws {
        let asking = try XCTUnwrap(WindowSamples.content("confirm", language: .en))
        XCTAssertEqual(asking.controls.map(\.id), ["confirm.ok", "confirm.cancel"])
        XCTAssertNil(asking.control("nav.apps"))
        XCTAssertEqual(asking.control("confirm.ok")?.action, .confirm)
        XCTAssertEqual(asking.control("confirm.cancel")?.action, .dismissConfirmation)
        let plain = try XCTUnwrap(WindowSamples.content("needsRestart", language: .en))
        XCTAssertEqual(plain.control("nav.apps")?.action, .go(.apps))
        XCTAssertNil(plain.control("no.such.control"))
        let settings = try XCTUnwrap(WindowSamples.content("configured", page: .settings, language: .en))
        XCTAssertEqual(settings.control("settings.enabled")?.action, .setEnabled(false), "a switch that is on is switched off by a click")
    }

    func testThePageAsTextNamesEveryControlThatCanBePressed() {
        every { name, page, _, made in
            let shown = text(made)
            for control in made.controls {
                XCTAssertTrue(shown.contains(control.title), "\(name) \(page): \(control.id) \(control.title)")
            }
            XCTAssertTrue(shown.contains("# " + made.heading))
        }
    }

    func testADisabledControlIsListedAsOneThatCannotBeUsed() throws {
        let running = try XCTUnwrap(WindowSamples.content("checkRunning", language: .en))
        XCTAssertEqual(running.control("check.run")?.enabled, false)
        XCTAssertTrue(running.render().contains("[Run the Self-check —]"), "the text form marks it")
        let waiting = try XCTUnwrap(WindowSamples.content("waitingForAdmin", language: .en))
        XCTAssertTrue(waiting.render().contains("  (off) Also freeze programs it starts —"), "a switch is marked the same way")
        let silent = try XCTUnwrap(WindowSamples.content("frozenByAgent", page: .zone, language: .en))
        XCTAssertEqual(silent.control("zone.pick.Asia:Tokyo")?.enabled, false)
        XCTAssertTrue(silent.render().contains("( ) Tokyo  Asia/Tokyo · UTC+9 —"))
    }

    func testAnAppsSwitchIsOneOfItsControls() throws {
        let made = try XCTUnwrap(WindowSamples.content("configured", page: .apps, language: .en))
        let control = try XCTUnwrap(made.control("apps.protected.com.apple.Terminal.children"))
        XCTAssertEqual(control.action, .setFreezeChildren("com.apple.Terminal", false), "on: a click switches it off")
        XCTAssertEqual(made.control("apps.protected.com.google.Chrome.children")?.action, .setFreezeChildren("com.google.Chrome", true))
    }

    func testEachAppsSwitchSaysRightBelowItWhatItFreezes() throws {
        for language in [Language.en, .zhHans] {
            let made = try XCTUnwrap(WindowSamples.content("configured", page: .apps, language: language))
            var switches: [ToggleItem] = []
            let listed = made.sections.first { $0.id == "apps.protected" }?.rows ?? []
            for case .app(let app) in listed { switches += app.toggles }
            XCTAssertEqual(switches.count, 4)
            for item in switches {
                XCTAssertEqual(item.detail, Strings.text(.appsFreezeChildrenDetail, language), "\(language) \(item.id)")
            }
            // The list's footnote says one thing: what turning a switch off takes.
            let footnote = made.sections.first { $0.id == "apps.protected" }?.footnote
            XCTAssertEqual(footnote, Strings.text(.appsSwitchOffNeedsAdmin, language))
        }
        XCTAssertEqual(Strings.text(.appsSwitchOffNeedsAdmin, .en), "Turning a switch off needs an administrator's approval.")
        XCTAssertEqual(Strings.text(.appsSwitchOffNeedsAdmin, .zhHans), "关掉开关需要管理员批准。")
        // Each rule it states is the one `FreezeScope` applies.
        let detail = Strings.text(.appsFreezeChildrenDetail, .en)
        for part in ["Off:", "processes macOS counts as part of it", "cannot identify", "On:", "tools run in a terminal",
                     "never freezes macOS's own programs"] {
            XCTAssertTrue(detail.contains(part), part)
        }
        // A program an app starts shares its coalition and is frozen with the switch off
        // (`FreezeScope`): the text puts the terminal's tools under "Off", not as what "On" adds.
        let onPart = try XCTUnwrap(detail.range(of: "On:")).lowerBound
        XCTAssertLessThan(try XCTUnwrap(detail.range(of: "tools run in a terminal")).lowerBound, onPart)
        XCTAssertTrue(detail.contains("where macOS does not say which app they belong to"))
        let zh = Strings.text(.appsFreezeChildrenDetail, .zhHans)
        XCTAssertLessThan(try XCTUnwrap(zh.range(of: "终端")).lowerBound, try XCTUnwrap(zh.range(of: "开：")).lowerBound)
    }
}
