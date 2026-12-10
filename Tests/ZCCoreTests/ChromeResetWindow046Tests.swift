import XCTest
@testable import ZCCore

/// 0.4.6 (spec §2.5 b and c, the window's part): the Leak Test's browser-country line offers to
/// reset the country Chrome remembers, with an administrator, only to a helper that knows the
/// request, and only while Chrome is seen closed (the agent reads that, `chromeRunning`); the
/// helper checks again. The two requests of 0.4.6 that the window sends (the reset and the
/// tunnel guard's pause) are an administrator's, so `debug press` never sends them.
final class ChromeResetWindow046Tests: XCTestCase {
    private typealias S = WindowSamples
    private let reset = WindowAction.resetBrowserCountry(.chrome)

    private func input(chrome: String? = "CN", firefox: String? = nil, exit: String? = "JP", chromeRunning: Bool? = false,
                       version: String? = "0.4.6", language: Language = .en) -> WindowInput03 {
        var facts = S.environmentFound
        facts.chromeCountry = chrome
        facts.firefoxSearchRegion = firefox
        var made = S.input(S.helper(fixes: S.usualFixes))
        made.environment = .finished(facts)
        made.exitCountry = exit
        made.chromeRunning = chromeRunning
        made.helperVersion = version
        made.language = language
        return made
    }

    private func line(_ input: WindowInput03) -> CheckLine? {
        var ui = WindowUIState()
        ui.page = .check
        return WindowModel.build(input, ui: ui).allRows.compactMap { row -> CheckLine? in
            if case .check(let line) = row, line.id == "check.env.browserCountry" { return line }
            return nil
        }.first
    }

    func testTheLineOffersTheResetWhileChromeIsClosed() throws {
        let found = try XCTUnwrap(line(input()))
        XCTAssertEqual(found.mark, .attention)
        let action = try XCTUnwrap(found.action)
        XCTAssertEqual(action.id, "check.env.browserCountry.reset")
        XCTAssertEqual(action.action, reset)
        XCTAssertEqual(action.title, "Reset Chrome's Country…")
        XCTAssertTrue(action.enabled)
        XCTAssertFalse(found.detail?.contains(Strings.text(.envChromeQuitFirst, .en)) == true)
        let zh = try XCTUnwrap(line(input(language: .zhHans)))
        XCTAssertEqual(zh.action?.title, "重置 Chrome 记着的国家…")
    }

    func testWhileChromeRunsOrMayRunTheButtonWaitsAndSaysWhy() throws {
        for running in [true, nil] as [Bool?] {
            let found = try XCTUnwrap(line(input(chromeRunning: running)))
            XCTAssertEqual(found.action?.enabled, false, "\(String(describing: running))")
            XCTAssertTrue(found.detail?.contains(Strings.text(.envChromeQuitFirst, .en)) == true)
        }
    }

    func testNoResetWhereItCannotHelpOrTheHelperDoesNotKnowIt() throws {
        // Chrome remembers the VPN location's country: only Firefox's differs.
        XCTAssertNil(try XCTUnwrap(line(input(chrome: "JP", firefox: "CN"))).action)
        // Chrome remembers nothing.
        XCTAssertNil(try XCTUnwrap(line(input(chrome: nil, firefox: "CN"))).action)
        // All is as the VPN location: a good line.
        XCTAssertNil(try XCTUnwrap(line(input(chrome: "JP"))).action)
        // No VPN location to compare with: the line is information, and nothing is reset.
        XCTAssertNil(try XCTUnwrap(line(input(exit: nil))).action)
        // A 0.4.5 helper would refuse the request as malformed.
        XCTAssertNil(try XCTUnwrap(line(input(version: "0.4.5"))).action)
    }

    func testTheResetIsAnAdministratorsRequestSentOnlyWhileChromeIsClosed() {
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, reset, input: input()), [.adminRequest(.resetBrowserCountry(.chrome))])
        XCTAssertTrue(ui.awaitingAdministrator)
        for refused in [input(chromeRunning: true), input(chromeRunning: nil), input(version: "0.4.5")] {
            var other = WindowUIState()
            XCTAssertEqual(WindowModel.reduce(&other, reset, input: refused), [])
            XCTAssertFalse(other.awaitingAdministrator)
        }
        // The helper's answer is the usual one.
        var answered = ui
        WindowModel.received(&answered, .done, for: .adminRequest(.resetBrowserCountry(.chrome)), language: .en)
        XCTAssertFalse(answered.awaitingAdministrator)
    }

    func testOnlyARealClickSendsEitherOf046sRequests() {
        XCTAssertTrue(WindowModel.needsAdministrator(reset))
        XCTAssertTrue(WindowModel.needsRealClick(reset))
        XCTAssertTrue(WindowModel.needsAdministrator(.pauseTunnelGuard(minutes: TunnelGuard.pauseMinutes)))
        XCTAssertTrue(WindowModel.needsAdministrator(.pauseTunnelGuard(minutes: 0)))
        XCTAssertTrue(WindowModel.needsRealClick(.pauseTunnelGuard(minutes: 0)))
    }

    func testTheTextsAreInBothLanguagesAndNameNoCountry() {
        for key in [StringKey.btnResetChromeCountry, .envChromeQuitFirst] {
            for language in [Language.en, .zhHans] {
                let text = Strings.text(key, language)
                XCTAssertFalse(text.isEmpty)
                XCTAssertTrue(text.contains("Chrome"))
            }
            XCTAssertNotEqual(Strings.text(key, .en), Strings.text(key, .zhHans))
        }
    }
}
