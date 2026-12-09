import XCTest
@testable import ZCCore

/// The status summary of the redesigned window (0.4.2): the hero card at the top of the Overview,
/// the status pill in the sidebar and the zone line of the menu, built from what the Overview
/// already says. Nothing in it is new information; it is said shorter, in one place.
final class WindowStatusSummaryTests: XCTestCase {
    private typealias S = WindowSamples

    private func content(_ name: String, _ page: WindowPage? = nil, _ language: Language = .en,
                         file: StaticString = #filePath, line: UInt = #line) -> WindowContent {
        guard let made = S.content(name, page: page ?? .overview, language: language) else {
            XCTFail("no sample \(name)", file: file, line: line)
            return WindowModel.build(S.input(S.helper()), ui: WindowUIState())
        }
        return made
    }

    private func t(_ key: StringKey, _ language: Language = .en) -> String { Strings.text(key, language) }

    // MARK: The hero

    /// 0.4.3: the Overview's status is its header, above every section; no section is a hero.
    func testTheOverviewsStatusIsItsHeaderAndNoOtherPageHasOne() {
        let kinds: [String: StatusHeader.Kind] = [
            "configured": .protected, "frozen": .paused, "fresh": .attention, "off": .off, "notInstalled": .problem,
            "agentJobMissing": .attention, "migrated": .protected, "updateAvailable": .protected, "connecting": .connecting,
            "thawing": .connecting, "frozenByAgent": .paused, "helperSilent": .problem, "needsRestart": .attention,
        ]
        for (name, kind) in kinds {
            let overview = content(name)
            XCTAssertEqual(overview.header?.kind, kind, name)
            XCTAssertTrue(overview.sections.allSatisfy { !$0.hero }, name)
        }
        for page in [WindowPage.apps, .zone, .check, .settings] {
            XCTAssertNil(content("configured", page).header, "\(page)")
            XCTAssertTrue(content("configured", page).sections.allSatisfy { !$0.hero }, "\(page)")
        }
    }

    func testTheEmblemAndPillOfEachHeadline() {
        let expected: [(String, StatusSummary.Emblem, StringKey)] = [
            ("configured", .protected, .pillProtected),
            ("needsRestart", .protected, .pillProtected),
            ("frozen", .frozen, .pillFrozen),
            ("frozenByAgent", .frozen, .pillFrozen),
            ("thawing", .working, .pillResuming),
            ("connecting", .working, .pillConnecting),
            ("off", .off, .pillOff),
            ("fresh", .attention, .pillNoApps),
            ("sessionEnding", .attention, .pillEnding),
            ("notInstalled", .problem, .pillNotInstalled),
            ("helperSilent", .problem, .pillNoHelper),
        ]
        for (name, emblem, key) in expected {
            for language in Language.allCases {
                let status = content(name, .overview, language).status
                XCTAssertEqual(status?.emblem, emblem, name)
                XCTAssertEqual(status?.label, t(key, language), "\(name) \(language)")
            }
        }
    }

    func testEveryPageCarriesTheSameStatusForTheSidebar() {
        for name in ["configured", "frozen", "off"] {
            let overview = content(name).status
            XCTAssertNotNil(overview, name)
            for page in WindowPage.allCases {
                XCTAssertEqual(content(name, page).status, overview, "\(name) \(page)")
            }
        }
    }

    func testTheZoneIsNamedOnlyWhereTheExitSectionNamesIt() {
        let configured = try? XCTUnwrap(content("configured").status?.zone)
        XCTAssertEqual(configured?.zone, "Asia/Tokyo")
        XCTAssertEqual(configured?.city, "Tokyo")
        XCTAssertEqual(configured?.offset, "UTC+9")
        XCTAssertEqual(configured?.caption, t(.exitTitle))
        XCTAssertEqual(content("configured", .overview, .zhHans).status?.zone?.city, "东京")
        XCTAssertEqual(content("configured", .overview, .zhHans).status?.zone?.caption, t(.exitTitle, .zhHans))

        // An administrator's zone is said to be one.
        let manual = content("manualZone").status?.zone
        XCTAssertEqual(manual?.zone, "Europe/Berlin")
        XCTAssertEqual(manual?.caption, t(.heroZoneManual))

        // No confirmed exit, no zone: the same rule as the exit section's "Exit zone" row.
        for name in ["frozen", "fresh", "connecting", "notInstalled", "helperSilent", "notAccepted", "direct", "unstable",
                     "exitNotTaken"] {
            let made = content(name)
            let named = made.allRows.contains { $0.id == "overview.exit.zone" }
            XCTAssertEqual(made.status?.zone != nil, named, name)
            XCTAssertNil(made.status?.zone, name)
        }
    }

    func testAZoneThatIsItsOwnOffsetIsWrittenOnce() {
        let input = S.input(S.helper(accepted: "UTC", exit: .confirmed("UTC")), exit: .confirmed("UTC"))
        let zone = WindowModel.build(input, ui: WindowUIState()).status?.zone
        XCTAssertEqual(zone?.zone, "UTC")
        XCTAssertEqual(zone?.line, zone?.city)
    }

    func testTheHeroIsPrintedWithItsStatusLine() {
        let lines = content("configured").render()
        XCTAssertEqual(Array(lines.prefix(5)), [
            "[Overview] | Apps | Time Zone | Privacy Check | Settings", "# Overview", "",
            "~ protected: Protected  @ Tokyo (Asia/Tokyo)", "  All traffic goes through the VPN, and your Mac's time zone matches your VPN location.",
        ])
        XCTAssertTrue(content("frozen").render().contains("~ paused: Protected Apps Are Paused"))
        // Pages without a hero print no status line.
        XCTAssertFalse(content("configured", .apps).render().contains { $0.hasPrefix("~ ") })
    }

    // MARK: Zones next to their local time

    func testValuesThatNameAZoneCarryIt() {
        let overview = content("configured")
        for case .value(let item) in overview.allRows {
            XCTAssertEqual(item.zone, ["overview.exit.zone", "overview.exit.location"].contains(item.id) ? "Asia/Tokyo" : nil, item.id)
        }
        let zone = content("manualZone", .zone)
        for case .value(let item) in zone.allRows {
            XCTAssertEqual(item.zone, item.id == "zone.accepted" ? "Europe/Berlin" : nil, item.id)
        }
    }

    func testAZoneRowNamesItsZone() {
        for case .zone(let item) in content("configured", .zone).allRows {
            guard case .setManualZone(let zone) = item.action else { return XCTFail(item.id) }
            XCTAssertEqual(item.zone, zone)
        }
    }

    // MARK: The menu

    func testTheMenuHeaderStaysAPlainLineWithNoZone() throws {
        // The header is the menu's first item, as before; the zone stays the window's only
        // (MenuModel03Tests.testTheMenuNeverNamesAZone).
        let configured = try XCTUnwrap(S.menu("configured", language: .en))
        XCTAssertEqual(MenuModel.render(configured).prefix(2), ["Protected", "---"])
        XCTAssertEqual(configured.first?.kind, .header)
        XCTAssertNil(configured.first?.command, "a section header (0.4.3)")
    }
}
