import XCTest
@testable import ZCCore

/// The service and the main window: what the window is told to do, and what it is given to show.
final class ServiceWindowTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let word = FakePlatform.word
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-window-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        replies = [:]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func boot(language: Language = .en) -> Service {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.2.0", language: language)
        platform.driver = made.driver
        service = made
        made.start()
        return made
    }

    private func ask(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        XCTAssertEqual(replies[id]?.count, 1, "answered at once, and once", file: file, line: line)
        return replies[id]?.first ?? CLIResponse(id: id, exitCode: -1, output: "")
    }

    // MARK: The commands that reach the window

    func testShowAsksTheHostForTheWindowAndSaysNothing() {
        boot()
        host.windowFacts = #"{"window":1}"#
        let plain = ask(.showWindow(page: nil))
        XCTAssertEqual(plain.exitCode, CLIExit.ok)
        XCTAssertEqual(plain.output, "", "the public command prints nothing: the window is the answer")
        let paged = ask(.showWindow(page: "check"))
        XCTAssertEqual(paged.output, "")
        XCTAssertEqual(host.windowRequests, [WindowRequest(), WindowRequest(page: .check)])
    }

    func testTheTestCommandCarriesItsOptionsAndReturnsTheFacts() {
        boot()
        host.windowFacts = #"{"window":7,"policy":"regular"}"#
        let shown = ask(.debugWindow(page: "apps", sample: "configured", language: "zh", dark: true, close: false))
        XCTAssertEqual(shown.exitCode, CLIExit.ok)
        XCTAssertEqual(shown.output, #"{"window":7,"policy":"regular"}"#)
        _ = ask(.debugWindow(page: nil, sample: nil, language: nil, dark: false, close: true))
        XCTAssertEqual(host.windowRequests, [
            WindowRequest(page: .apps, sample: "configured", language: .zhHans, dark: true, close: false, wantsFacts: true),
            WindowRequest(close: true, wantsFacts: true),
        ])
    }

    func testAWindowThatNeverComesUpIsNotWaitedForForEver() {
        boot()
        host.windowAnswers = false
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: .showWindow(page: nil))) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        XCTAssertNil(replies[id])
        platform.advance(Service.windowLimit - 1)
        service.tick()
        XCTAssertNil(replies[id])
        platform.advance(2)
        service.tick()
        XCTAssertEqual(replies[id]?.count, 1)
        XCTAssertEqual(replies[id]?.first?.exitCode, CLIExit.timeout)
    }

    func testDumpReturnsTheTextOfThePage() {
        boot()
        host.windowLines = "Overview\n[ ] Protection"
        let dumped = ask(.debugDump(page: "overview", sample: nil, language: "en"))
        XCTAssertEqual(dumped.exitCode, CLIExit.ok)
        XCTAssertEqual(dumped.output, "Overview\n[ ] Protection")
        XCTAssertEqual(host.windowRequests, [WindowRequest(page: .overview, language: .en)])
    }

    func testPressSaysWhetherTheControlWasThere() {
        boot()
        host.controls = ["overview.switch"]
        let pressed = ask(.debugPress(control: "overview.switch"))
        XCTAssertEqual(pressed.exitCode, CLIExit.ok)
        XCTAssertEqual(pressed.output, "pressed")
        let missing = ask(.debugPress(control: "apps.add"))
        XCTAssertEqual(missing.exitCode, CLIExit.error)
        XCTAssertEqual(missing.output, "no control 'apps.add' on this page")
        XCTAssertEqual(host.pressed, ["overview.switch"])
    }
}

/// The window's content as data: what holds for any page, whatever it shows.
final class WindowContentTests: XCTestCase {

    func testEveryControlHasAnIdentifierOfItsOwnThatTheCommandLineCanName() {
        for language in [Language.en, .zhHans] {
            for page in WindowPage.allCases {
                for confirming in [false, true] {
                    let content = WindowSamples.kitchenSink(page: page, language: language, confirming: confirming)
                    let ids = content.controls.map(\.id)
                    XCTAssertEqual(Set(ids).count, ids.count, "\(page) \(language): \(ids)")
                    for id in ids { XCTAssertTrue(CLIProtocol.isControlIdentifier(id), id) }
                    for control in content.controls { XCTAssertFalse(control.title.isEmpty, control.id) }
                }
            }
        }
    }

    func testWhileAQuestionIsShowingOnlyItsButtonsCanBeUsed() {
        let asking = WindowSamples.kitchenSink(page: .overview, language: .en, confirming: true)
        XCTAssertEqual(asking.controls.map(\.id), ["confirm.ok", "confirm.cancel"])
        XCTAssertNil(asking.control("overview.switch"))
        XCTAssertEqual(asking.control("confirm.ok")?.action, .confirm)
        let plain = WindowSamples.kitchenSink(page: .overview, language: .en)
        XCTAssertEqual(plain.control("overview.switch")?.action, .setEnabled(false), "a switch that is on is switched off by a click")
        XCTAssertEqual(plain.control("nav.apps")?.action, .go(.apps))
    }

    func testThePageAsTextNamesEveryControlThatCanBePressed() {
        for language in [Language.en, .zhHans] {
            for page in WindowPage.allCases {
                let content = WindowSamples.kitchenSink(page: page, language: language, confirming: page == .apps)
                let text = content.render().joined(separator: "\n")
                // Of a pop-up menu the text shows the option that is in force.
                var folded = Set<String>()
                for row in content.sections.flatMap(\.rows) {
                    var choices: [ChoiceItem] = []
                    if case .choice(let item) = row { choices = [item] }
                    if case .app(let item) = row { choices = [item.mode, item.enforce].compactMap { $0 } }
                    for choice in choices { folded.formUnion(choice.options.map(\.id).filter { $0 != choice.selected }) }
                }
                for control in content.controls where !folded.contains(control.id) {
                    XCTAssertTrue(text.contains(control.title), "\(page): \(control.id) \(control.title)")
                }
                XCTAssertTrue(text.contains("# " + content.heading))
            }
        }
    }

    func testRowsOfASectionHaveIdentifiersOfTheirOwn() {
        for page in WindowPage.allCases {
            let content = WindowSamples.kitchenSink(page: page, language: .en)
            let rows = content.sections.flatMap(\.rows).map(\.id) + content.sections.map(\.id)
            XCTAssertEqual(Set(rows).count, rows.count, "\(page): the views tell rows apart by these")
        }
    }
}
