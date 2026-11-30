import XCTest
@testable import ZCCore

final class AppCatalogTests: XCTestCase {
    private func app(_ id: String?, _ name: String, _ path: String? = nil, agent: Bool = false, running: Bool = false) -> AppCandidate {
        AppCandidate(bundleID: id, name: name, path: path ?? "/Applications/\(name).app", isAgent: agent, isRunning: running)
    }

    func testWhatCannotHaveARuleIsNotOffered() {
        XCTAssertTrue(AppCatalog.manageable(app("com.google.Chrome", "Google Chrome")))
        XCTAssertFalse(AppCatalog.manageable(app(nil, "No Identifier")))
        XCTAssertFalse(AppCatalog.manageable(app("not an identifier", "Odd")))
        XCTAssertFalse(AppCatalog.manageable(app("app.zonecloak.ZoneCloak", "ZoneCloak")), "the tool does not manage itself")
        XCTAssertFalse(AppCatalog.manageable(app("app.zonecloak.ZCProbe", "ZCProbe")))
        XCTAssertFalse(AppCatalog.manageable(app("com.apple.finder", "Finder", "/System/Library/CoreServices/Finder.app")),
                       "the apps that run the session are not restarted by the tool")
        XCTAssertTrue(AppCatalog.manageable(app("com.apple.Safari", "Safari", "/System/Applications/Safari.app")))
    }

    func testBrowsersComeFirstThenWhatRunsThenTheRestByName() {
        let found = [
            app("com.tinyspeck.slackmacgap", "Slack"),
            app("com.apple.Safari", "Safari"),
            app("com.microsoft.Word", "Microsoft Word", running: true),
            app("org.mozilla.firefox", "Firefox"),
            app("com.example.helper", "Aardvark Helper", agent: true, running: true),
            app("com.google.Chrome", "Google Chrome"),
            app("com.apple.Notes", "Notes"),
        ]
        XCTAssertEqual(AppCatalog.catalogue(found, rules: []).map(\.name),
                       ["Google Chrome", "Firefox", "Safari", "Microsoft Word", "Notes", "Slack", "Aardvark Helper"])
    }

    func testAnAppThatHasARuleIsNotOfferedAgain() {
        let found = [app("com.google.Chrome", "Google Chrome"), app("org.mozilla.firefox", "Firefox")]
        XCTAssertEqual(AppCatalog.catalogue(found, rules: ["com.google.Chrome"]).map(\.name), ["Firefox"])
    }

    func testSeveralCopiesOfAnAppAreOneEntryAndTheInstalledOneWins() {
        let found = [
            app("com.google.Chrome", "Google Chrome", "/Users/someone/Downloads/Google Chrome.app", running: true),
            app("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app"),
        ]
        let offered = AppCatalog.catalogue(found, rules: [])
        XCTAssertEqual(offered.count, 1)
        XCTAssertEqual(offered.first?.path, "/Applications/Google Chrome.app")
        XCTAssertEqual(offered.first?.isRunning, true, "one copy of it runs")
        XCTAssertEqual(AppCatalog.catalogue(found.reversed(), rules: []), offered, "whatever order they were found in")
    }

    func testTypingNarrowsByNameOrIdentifierWhateverTheCase() {
        let offered = AppCatalog.catalogue([app("com.google.Chrome", "Google Chrome"), app("org.mozilla.firefox", "Firefox"),
                                            app("com.microsoft.edgemac", "Microsoft Edge"), app("com.tencent.xinWeChat", "微信")], rules: [])
        XCTAssertEqual(AppCatalog.filter(offered, query: "").count, 4)
        XCTAssertEqual(AppCatalog.filter(offered, query: "  ").count, 4)
        XCTAssertEqual(AppCatalog.filter(offered, query: "fire").map(\.name), ["Firefox"])
        XCTAssertEqual(AppCatalog.filter(offered, query: "MOZILLA").map(\.name), ["Firefox"])
        XCTAssertEqual(AppCatalog.filter(offered, query: "微").map(\.name), ["微信"])
        XCTAssertEqual(AppCatalog.filter(offered, query: "wechat").map(\.name), ["微信"], "the identifier is searched too")
        XCTAssertEqual(AppCatalog.filter(offered, query: "nothing like it"), [])
    }
}
