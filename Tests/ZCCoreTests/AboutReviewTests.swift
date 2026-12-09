import XCTest
@testable import ZCCore

/// Review of 0.4.2 (UI, About and ownership text): what the About window offers has to match
/// what the window it hands over to offers.
final class AboutReviewTests: XCTestCase {
    /// The About window as `AppDelegate.aboutContent` builds it: the update button is enabled by
    /// `WindowModel.offersUpdateCheck` (it was `state.update.canCheck` alone).
    private func aboutAsTheAppBuildsIt(_ input: WindowInput03) -> AboutContent {
        AboutContent.build(language: input.language, version: input.version, build: nil, repository: input.repository,
                           canCheckForUpdates: WindowModel.offersUpdateCheck(input))
    }

    /// A release copy opened from Downloads and never installed (sample "notInstalled": the build
    /// states its repository, the updater exists and is idle, so `canCheck` is true). Its Settings
    /// page has no Update section and no "Check Now" (WindowModel.swift:1621-1627), yet About's
    /// "Check for Updates…" is enabled, and pressing it opens Settings and starts a check there
    /// that the page never shows (DESIGN: "状态也显示在设置页的‘更新’一节里").
    func testAboutsCheckForUpdatesIsOfferedOnlyWhereTheSettingsPageOffersItsCheck() throws {
        let input = try XCTUnwrap(WindowSamples.sample("notInstalled")).input
        XCTAssertNotNil(input.repository, "a release build states its repository")
        let about = aboutAsTheAppBuildsIt(input)

        var onSettings = WindowUIState()
        onSettings.page = .settings
        let settings = WindowModel.build(input, ui: onSettings)
        let settingsCheck = settings.control("settings.update.check")
        XCTAssertEqual(about.action("about.updates")?.enabled, settingsCheck?.enabled ?? false,
                       "About offers a check the Settings page it opens does not offer:\n" + settings.render().joined(separator: "\n"))

        var ui = WindowUIState()
        var effects: [WindowEffect] = []
        for action in AboutContent.windowActions(for: .checkForUpdates) { effects += WindowModel.reduce(&ui, action, input: input) }
        XCTAssertFalse(effects.contains { if case .update = $0 { return true } else { return false } },
                       "a check starts behind a Settings page that shows no Update section: \(effects)")
    }
}
