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

    func testTheOverviewsStatusSectionIsTheHeroAndNothingElseIs() {
        for name in ["configured", "frozen", "fresh", "off", "notInstalled", "agentJobMissing", "migrated", "updateAvailable"] {
            let overview = content(name)
            XCTAssertEqual(overview.sections.first?.id, "overview.status", name)
            XCTAssertEqual(overview.sections.first?.hero, true, name)
            XCTAssertEqual(overview.sections.filter(\.hero).count, 1, name)
        }
        for page in [WindowPage.apps, .zone, .check, .settings] {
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
            let named = made.sections.flatMap(\.rows).contains { $0.id == "overview.exit.zone" }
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
            "[Overview] | Apps | Time Zone | Self-check | Settings", "# Overview", "",
            "~ Protected · VPN exit: Tokyo · UTC+9", "+ Protected",
        ])
        XCTAssertTrue(content("frozen").render().contains("~ Frozen"))
        // Pages without a hero print no status line.
        XCTAssertFalse(content("configured", .apps).render().contains { $0.hasPrefix("~ ") })
    }

    // MARK: Zones next to their local time

    func testValuesThatNameAZoneCarryIt() {
        let overview = content("configured")
        for case .value(let item) in overview.sections.flatMap(\.rows) {
            XCTAssertEqual(item.zone, item.id == "overview.exit.zone" ? "Asia/Tokyo" : nil, item.id)
        }
        let zone = content("manualZone", .zone)
        for case .value(let item) in zone.sections.flatMap(\.rows) {
            XCTAssertEqual(item.zone, item.id == "zone.accepted" ? "Europe/Berlin" : nil, item.id)
        }
    }

    func testAZoneRowNamesItsZone() {
        for case .zone(let item) in content("configured", .zone).sections.flatMap(\.rows) {
            guard case .setManualZone(let zone) = item.action else { return XCTFail(item.id) }
            XCTAssertEqual(item.zone, zone)
        }
    }

    // MARK: The menu

    func testTheMenuNamesTheZoneTheOverviewNames() throws {
        let configured = try XCTUnwrap(S.menu("configured", language: .en))
        XCTAssertEqual(MenuModel.render(configured).prefix(3), ["ZoneCloak: protected", "VPN exit: Tokyo · UTC+9", "---"])
        XCTAssertEqual(configured[1].kind, .note)
        let zh = try XCTUnwrap(S.menu("configured", language: .zhHans))
        XCTAssertEqual(MenuModel.render(zh)[1], "VPN 出口：东京 · UTC+9")
        for name in ["frozen", "fresh", "connecting", "notInstalled", "direct"] {
            let lines = MenuModel.render(try XCTUnwrap(S.menu(name, language: .en)))
            XCTAssertFalse(lines.contains { $0.hasPrefix("VPN exit:") }, name)
        }
    }

    func testTheMenuHeaderCarriesTheEmblem() {
        guard let made = S.sample("frozen") else { return XCTFail("no sample") }
        XCTAssertEqual(MenuModel.summary(made.input).emblem, .frozen)
        XCTAssertEqual(MenuModel.summary(made.input), WindowModel.build(made.input, ui: WindowUIState()).status)
    }
}
