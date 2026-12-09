import XCTest
@testable import ZCCore

/// The appearance setting (0.4.4): follow the system, light or dark. Kept in agent.json next to
/// the automation switches, chosen on the Settings page, carried out by the macOS layer.
final class Appearance044Tests: XCTestCase {
    private typealias S = WindowSamples

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    // MARK: On disk

    func testAnAgentFileWithoutAnAppearanceFollowsTheSystem() throws {
        XCTAssertEqual(DisplaySettings().appearance, .system)
        XCTAssertEqual(AgentState().display, DisplaySettings())
        // A file written by 0.4.3: no part for it at all.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: StateCoding.encode(AgentState())) as? [String: Any])
        object["display"] = nil
        let old = try StateCoding.decode(AgentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old.display.appearance, .system)
        func read(_ json: String) throws -> DisplaySettings { try JSONDecoder().decode(DisplaySettings.self, from: Data(json.utf8)) }
        XCTAssertEqual(try read("{}").appearance, .system)
        XCTAssertEqual(try read(#"{"appearance":7}"#).appearance, .system, "a value that cannot be read is the default")
        XCTAssertEqual(try read(#"{"appearance":"dark"}"#).appearance, .dark)
        XCTAssertEqual(try read(#"{"appearance":"light"}"#).appearance, .light)
    }

    func testAStateNeverGivenAnAppearanceIsWrittenAsBefore() throws {
        // Nothing chosen, nothing written: agent.json stays as 0.4.3 wrote it.
        let written = try object(try StateCoding.encode(AgentState()))
        XCTAssertNil(written["display"])
    }

    func testTheAppearanceIsKeptWithWhatALaterVersionWroteBesideIt() throws {
        var state = AgentState()
        state.display.appearance = .dark
        let file = try StateCoding.encode(state)
        XCTAssertEqual((try object(file)["display"] as? NSDictionary)?["appearance"] as? String, "dark")
        XCTAssertEqual(try StateCoding.decode(AgentState.self, from: file), state)

        let withLater = (try object(file).mutableCopy() as? NSMutableDictionary) ?? [:]
        let display = ((withLater["display"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? [:]
        display["laterContrast"] = ["level": 2, "on": true]
        withLater["display"] = display
        var read = try StateCoding.decode(AgentState.self, from: try JSONSerialization.data(withJSONObject: withLater))
        XCTAssertEqual(read.display.appearance, .dark)
        read.display.appearance = .light
        let written = try object(try StateCoding.encode(read))
        let back = try XCTUnwrap(written["display"] as? NSDictionary)
        XCTAssertEqual(back["appearance"] as? String, "light")
        XCTAssertEqual(back["laterContrast"] as? NSDictionary, ["level": 2, "on": true])
    }

    func testAnAppearanceALaterVersionNamedReadsAsSystemAndIsWrittenBackAsRead() throws {
        let read = try JSONDecoder().decode(DisplaySettings.self, from: Data(#"{"appearance":"highContrast"}"#.utf8))
        XCTAssertEqual(read.appearance, .system)
        let written = try object(try JSONEncoder().encode(read))
        XCTAssertEqual(written["appearance"] as? String, "highContrast")
        // Once the user chooses here, the choice is what is written.
        var chosen = read
        chosen.appearance = .dark
        XCTAssertEqual(try object(try JSONEncoder().encode(chosen))["appearance"] as? String, "dark")
    }

    // MARK: The Settings page

    private func choice(_ input: WindowInput03) throws -> ChoiceItem {
        var ui = WindowUIState()
        ui.page = .settings
        var found: ChoiceItem?
        for case .choice(let item) in WindowModel.build(input, ui: ui).allRows where item.id == "settings.appearance" { found = item }
        return try XCTUnwrap(found, "no Appearance row")
    }

    func testTheSettingsPageOffersSystemLightAndDarkWithTheOneInForce() throws {
        for appearance in AppearanceChoice.allCases {
            var input = S.input(S.helper())
            input.appearance = appearance
            let item = try choice(input)
            XCTAssertEqual(item.title, "Appearance")
            XCTAssertEqual(item.options.map(\.id), ["settings.appearance.system", "settings.appearance.light", "settings.appearance.dark"])
            XCTAssertEqual(item.options.map(\.title), ["System", "Light", "Dark"])
            XCTAssertEqual(item.options.map(\.action), [.setAppearance(.system), .setAppearance(.light), .setAppearance(.dark)])
            XCTAssertEqual(item.selected, "settings.appearance.\(appearance.rawValue)")
            XCTAssertTrue(item.enabled)
        }
        var zh = S.input(S.helper())
        zh.language = .zhHans
        let item = try choice(zh)
        XCTAssertEqual(item.title, "外观")
        XCTAssertEqual(item.options.map(\.title), ["跟随系统", "浅色", "深色"])
    }

    func testTheAppearanceCanBeChosenWithoutTheHelperAndWithoutAnInstall() throws {
        for name in ["helperSilent", "notInstalled", "connecting"] {
            let input = try XCTUnwrap(S.sample(name)?.input)
            XCTAssertTrue(try choice(input).enabled, name)
        }
    }

    func testChoosingAnotherAppearanceAsksTheAgentToKeepItAndNothingElse() {
        for now in AppearanceChoice.allCases {
            var input = S.input(S.helper())
            input.appearance = now
            for chosen in AppearanceChoice.allCases {
                var ui = WindowUIState()
                ui.page = .settings
                let effects = WindowModel.reduce(&ui, .setAppearance(chosen), input: input)
                XCTAssertEqual(effects, chosen == now ? [] : [.setAppearance(chosen)], "\(now) → \(chosen)")
                XCTAssertNil(ui.pending, "nothing to confirm")
                XCTAssertNil(ui.message)
            }
        }
    }

    func testChoosingAnAppearanceNeedsNoAdministratorAndCanBePressed() {
        for chosen in AppearanceChoice.allCases {
            XCTAssertFalse(WindowModel.needsAdministrator(.setAppearance(chosen)))
            XCTAssertFalse(WindowModel.needsRealClick(.setAppearance(chosen)))
        }
    }

    func testTheAgentsAnswerToAnAppearanceSaysNothing() {
        var ui = WindowUIState()
        WindowModel.received(&ui, .done, for: .setAppearance(.dark), language: .en, installCommand: true)
        XCTAssertNil(ui.message)
    }
}

/// What `AgentService` keeps of the appearance (0.4.4).
final class AgentServiceAppearanceTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-appearance-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func service() -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.4.4", language: .en,
                                   startedByLaunchd: true, seed: 3)
        service.start()
        return service
    }

    func testTheAgentKeepsTheAppearanceAndSaysSoOnce() {
        let agent = service()
        var changes = 0
        agent.onChange = { changes += 1 }
        agent.setAppearance(.dark)
        XCTAssertEqual(agent.state.display.appearance, .dark)
        XCTAssertEqual(store.loadAgentState(now: host.wall).display.appearance, .dark)
        XCTAssertEqual(changes, 1)
        agent.setAppearance(.dark)
        XCTAssertEqual(changes, 1, "nothing changed, nothing said")
        agent.setAppearance(.system)
        XCTAssertEqual(store.loadAgentState(now: host.wall).display.appearance, .system)
        XCTAssertEqual(changes, 2)
    }

    func testTheAgentKeepsWhatALaterVersionWroteBesideTheAppearance() throws {
        var state = AgentState()
        state.display = try JSONDecoder().decode(DisplaySettings.self, from: Data(#"{"appearance":"light","later":1}"#.utf8))
        try store.saveAgentState(state)
        let agent = service()
        agent.setAppearance(.dark)
        let kept = store.loadAgentState(now: host.wall).display
        XCTAssertEqual(kept.appearance, .dark)
        XCTAssertEqual(kept.unknownFields, ["later": .int(1)])
    }
}
