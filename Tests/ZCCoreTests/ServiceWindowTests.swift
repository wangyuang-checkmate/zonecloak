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

    // MARK: What the window is given to show

    private func manage(_ app: BundleID, enforce: String = "ask") {
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0)
    }

    /// One command sent the way the window sends it; the answer may come later.
    private func click(_ command: CLICommand) -> (code: Int32, text: String)? {
        var answered: (Int32, String)?
        service.perform(command) { code, text in answered = (code, text) }
        return answered.map { (code: $0.0, text: $0.1) }
    }

    func testAFreshToolIsShownAsOneThatDoesNothingYet() {
        boot()
        let input = service.windowInput()
        XCTAssertFalse(input.menu.zoneChosen)
        XCTAssertEqual(input.menu.activeZone, "Asia/Shanghai", "until a zone is chosen, this Mac's own")
        XCTAssertEqual(input.systemZone, "Asia/Shanghai")
        XCTAssertEqual(input.rules, [:])
        XCTAssertEqual(input.loginItem, .off)
        XCTAssertEqual(input.check, .never)
        XCTAssertEqual(input.version, "0.2.0")
        XCTAssertEqual(input.now, platform.clock)
        XCTAssertTrue(input.menu.features.contains(.window), "the menu offers the window")
    }

    func testRulesAndTheirAppsAreShownWithWhereTheAppsAre() {
        boot()
        manage(chrome)
        platform.coldStart(chrome)
        let input = service.windowInput(installedInApplications: false, releasesURL: "https://example.com/releases")
        XCTAssertTrue(input.menu.zoneChosen)
        XCTAssertEqual(input.menu.activeZone, "Asia/Tokyo")
        XCTAssertEqual(input.rules, [chrome: Rule(mode: .follow, enforce: .ask)])
        XCTAssertEqual(input.appPaths[chrome], "/Applications/Chrome.app")
        XCTAssertEqual(input.menu.rows.first { $0.bundleID == chrome }?.status, .needsRelaunch, "started outside the tool")
        XCTAssertFalse(input.installedInApplications)
        XCTAssertEqual(input.releasesURL, "https://example.com/releases")
        XCTAssertEqual(input.awaiting, [])
    }

    func testTheLoginItemIsShownAsTheSystemHasItNotAsTheSettingSays() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(service.windowInput().loginItem, .on)
        host.loginItemNeedsApproval = true
        XCTAssertEqual(service.windowInput().loginItem, .needsApproval)
        // Removed in System Settings behind the tool's back: the setting still says "on".
        host.loginItemNeedsApproval = false
        host.external[.loginItem] = nil
        XCTAssertEqual(service.windowInput().loginItem, .off)
    }

    func testAutomaticRestartsAreShownAsInForceOnlyWhereTheEngineWouldAct() {
        platform.osVersion = [27, 3, 0]
        boot()
        manage(chrome, enforce: "auto")
        manage(word, enforce: "ask")
        XCTAssertEqual(service.windowInput().autoState, [chrome: .needsProof],
                       "a system newer than what was tested: one clean restart by hand comes first; a rule that only says so has no such state")
        // A restart by hand that goes well is the proof.
        let key = platform.coldStart(chrome)
        XCTAssertNotNil(key)
        XCTAssertNil(click(.relaunch(app: chrome)), "answered when the app is back")
        platform.advance(10)
        XCTAssertEqual(service.windowInput().autoState, [chrome: .on])
    }

    func testOnATestedSystemAutomaticRestartsAreInForceAtOnce() {
        boot()
        manage(chrome, enforce: "auto")
        XCTAssertEqual(service.windowInput().autoState, [chrome: .on])
    }

    func testTheSelfCheckIsShownWhileItRunsAndWithItsLastResult() {
        boot()
        host.doctorAnswers = false
        XCTAssertNil(click(.doctor(session: false, browsers: true)))
        XCTAssertEqual(service.windowInput().check, .running)
        // Never coming back is not "running" for ever.
        platform.advance(Service.doctorLimit + 1)
        service.tick()
        guard case .failed(let why) = service.windowInput().check else { return XCTFail("\(service.windowInput().check)") }
        XCTAssertEqual(why, "the self-check cannot run right now")

        host.doctorAnswers = true
        var changes = 0
        service.onChange = { changes += 1 }
        let answer = click(.doctor(session: false, browsers: false))
        XCTAssertEqual(answer?.code, CLIExit.ok)
        guard case .finished(let report) = service.windowInput().check else { return XCTFail("\(service.windowInput().check)") }
        XCTAssertTrue(report.passed)
        XCTAssertGreaterThanOrEqual(changes, 2, "the window hears when the check starts and when it ends")
        // A check asked for at the command line shows in the window all the same.
        host.doctorReport.checks = [DoctorCheck(.launchZone, .fail)]
        XCTAssertEqual(ask(.doctor(session: false, browsers: false)).exitCode, CLIExit.error)
        guard case .finished(let second) = service.windowInput().check else { return XCTFail("no result") }
        XCTAssertFalse(second.passed)
    }

    func testTheEnvironmentCheckAnswersWithConclusionsAndShowsInTheWindow() throws {
        boot()
        host.environment = WindowSamples.environmentFound
        var changes = 0
        service.onChange = { changes += 1 }
        let text = ask(.environment(json: false))
        XCTAssertEqual(text.exitCode, CLIExit.ok, "the check ran: what it found is the answer, not a failure")
        XCTAssertTrue(text.output.hasPrefix("ZoneCloak 0.2.0 environment check · macOS 27.3 (26D5031c)\n"), text.output)
        XCTAssertTrue(text.output.contains("[Problem] " + Strings.text(.envDNSPhysical, .en)))
        XCTAssertFalse(text.output.contains("Asia/"), "conclusions only")
        guard case .finished(let facts) = service.windowInput().environment else {
            return XCTFail("\(service.windowInput().environment)")
        }
        XCTAssertEqual(facts, host.environment)
        XCTAssertTrue(text.output.contains(Strings.text(.envZoneNoTarget, .en)), "nothing to compare with before a zone is chosen")
        XCTAssertGreaterThanOrEqual(changes, 2, "the window hears when the check starts and when it ends")

        let json = ask(.environment(json: true))
        XCTAssertEqual(json.exitCode, CLIExit.ok)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["version"] as? String, "0.2.0")
        XCTAssertEqual((object["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, EnvironmentCheck.ids)
        XCTAssertEqual(host.environmentRuns, 2)
    }

    func testTheEnvironmentCheckComparesTheSystemZoneWithTheChosenOne() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, CLIExit.ok)
        host.environment = EnvironmentFacts(systemZone: "Asia/Shanghai")
        let shanghai = ask(.environment(json: false))
        XCTAssertTrue(shanghai.output.contains(Strings.text(.envZoneNotTarget, .en)), shanghai.output)
        host.environment = EnvironmentFacts(systemZone: "Asia/Tokyo")
        XCTAssertTrue(ask(.environment(json: false)).output.contains(Strings.text(.envZoneIsTarget, .en)))
    }

    /// What was found stays what it was; what it means follows the target. A zone chosen after
    /// the check changes the verdict at once, in the window and in the copied report.
    func testTheWindowJudgesAFinishedCheckAgainstTheTargetAsItIsNow() throws {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Shanghai")).exitCode, CLIExit.ok)
        host.environment = EnvironmentFacts(systemZone: "Asia/Shanghai")
        XCTAssertTrue(ask(.environment(json: false)).output.contains(Strings.text(.envZoneIsTarget, .en)))
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, CLIExit.ok)
        let input = service.windowInput()
        var ui = WindowUIState()
        ui.page = .check
        let page = WindowModel.build(input, candidates: [], zones: WindowSamples.zones, ui: ui, language: .en)
        guard case .check(let zone)? = page.sections.flatMap(\.rows).first(where: { $0.id == "check.env.zone" }) else {
            return XCTFail("no zone line")
        }
        XCTAssertEqual(zone.text, Strings.text(.envZoneNotTarget, .en))
        let copied = WindowModel.reduce(&ui, .copyEnvironmentReport, input: input, language: .en)
        guard case .copyTransient(let report)? = copied.first else { return XCTFail("\(copied)") }
        XCTAssertTrue(report.contains(Strings.text(.envZoneNotTarget, .en)))
        XCTAssertFalse(report.contains(Strings.text(.envZoneIsTarget, .en)))
    }

    func testAnEnvironmentCheckThatNeverComesBackIsNotRunningForEver() {
        boot()
        host.environmentAnswers = false
        XCTAssertNil(click(.environment(json: false)))
        XCTAssertEqual(service.windowInput().environment, .running)
        // A second request while one runs is answered by its own result; the window stays with the first.
        XCTAssertNil(click(.environment(json: false)))
        XCTAssertEqual(service.windowInput().environment, .running)
        platform.advance(Service.environmentLimit + 1)
        service.tick()
        XCTAssertEqual(service.windowInput().environment, .failed(Strings.text(.cliEnvironmentUnavailable, .en)))
        // An answer that comes after all is still what this Mac looks like.
        host.environmentCompletions.first?(EnvironmentFacts(systemZone: "Asia/Tokyo"))
        guard case .finished(let facts) = service.windowInput().environment else { return XCTFail("\(service.windowInput().environment)") }
        XCTAssertEqual(facts.systemZone, "Asia/Tokyo")
    }

    // MARK: What the window is told

    /// The host runs one check at a time and answers a second request at once, saying so.
    /// That answer is for whoever asked; the window stays with the check that runs.
    func testASecondSelfCheckWhileOneRunsLeavesTheWindowWithTheFirst() {
        boot()
        host.doctorAnswers = false
        XCTAssertNil(click(.doctor(session: false, browsers: true)))
        XCTAssertEqual(service.windowInput().check, .running)
        host.doctorAnswers = true
        let real = host.doctorReport
        host.doctorReport.checks = [DoctorCheck(.launchZone, .inconclusive, facts: ["self-check=already-running"])]
        XCTAssertEqual(click(.doctor(session: false, browsers: false))?.code, CLIExit.error, "the second is answered at once")
        XCTAssertEqual(service.windowInput().check, .running, "the first check is still running")
        // The first one never came back: that is still said.
        host.doctorReport = real
        platform.advance(Service.doctorLimit + 1)
        service.tick()
        guard case .failed = service.windowInput().check else { return XCTFail("\(service.windowInput().check)") }
        // And the next one counts again.
        XCTAssertEqual(click(.doctor(session: false, browsers: false))?.code, CLIExit.ok)
        guard case .finished(let report) = service.windowInput().check else { return XCTFail("no result") }
        XCTAssertTrue(report.passed)
    }

    func testNoAnswerGivenToTheWindowNamesACommand() {
        boot()
        manage(chrome)
        platform.coldStart(chrome)      // one app needs a restart: the hint that names a command at the command line
        var said: [String] = []
        func collect(_ command: CLICommand) {
            if let answer = click(command) { said.append(answer.text) } else { XCTFail("no answer at once to \(command)") }
        }
        collect(.setZone("Europe/Berlin"))
        collect(.setEnabled(true))
        collect(.setRule(app: word, mode: "real", enforce: "ask"))
        collect(.removeRule(app: word))
        collect(.open(app: chrome, urls: [], restart: false))      // runs in the wrong zone: refused
        collect(.open(app: word, urls: [], restart: false))        // no rule
        collect(.setStartAtLogin(true))
        collect(.cancel(app: chrome))
        collect(.resume(app: chrome))
        collect(.restore)
        XCTAssertEqual(said.count, 10)
        for text in said {
            XCTAssertFalse(text.contains("zonecloak "), text)
            XCTAssertFalse(text.contains(" --"), text)
            XCTAssertFalse(text.isEmpty)
        }
        XCTAssertTrue(said[0].contains("1 app(s) need a restart; see Overview."), said[0])
        XCTAssertTrue(said[4].contains("Restart it first."), said[4])
        XCTAssertTrue(said[5].contains("Add it under Apps first."), said[5])
        XCTAssertTrue(said[9].contains("switch it on again in Overview"), said[9])
        // The same things asked at the command line still name the command.
        boot()
        XCTAssertTrue(ask(.restore).output.contains("zonecloak enable"))
    }

    func testTheWindowsCommandsAreCheckedLikeAnyOther() {
        boot()
        let answer = click(.setRule(app: "not an identifier", mode: "follow", enforce: "ask"))
        XCTAssertEqual(answer?.code, CLIExit.usage)
        XCTAssertEqual(service.driver.config.rules, [:])
        XCTAssertEqual(click(.setZone("GMT+8"))?.code, CLIExit.usage)
        XCTAssertEqual(click(.setRule(app: "app.zonecloak.ZoneCloak", mode: "follow", enforce: "ask"))?.code, CLIExit.error,
                       "what the service refuses at the command line it refuses here")
    }

    func testACommandFromTheWindowThatTakesTimeIsAnsweredWhenItIsDone() {
        boot()
        manage(chrome)
        platform.coldStart(chrome)
        var answers: [(Int32, String)] = []
        service.perform(.relaunch(app: chrome)) { code, text in answers.append((code, text)) }
        XCTAssertTrue(answers.isEmpty, "the app has to quit and come back first")
        platform.advance(10)
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers.first?.0, CLIExit.ok)
        XCTAssertEqual(platform.instances(chrome).count, 1)
    }

    func testWhileTheToolIsLeavingTheWindowIsToldSoAndNothingIsDone() {
        boot()
        manage(chrome)
        platform.holdLaunches = true
        service.perform(.open(app: chrome, urls: [], restart: false)) { _, _ in }
        service.beginQuit(handover: false, completion: {})
        let answer = click(.setZone("Europe/Berlin"))
        XCTAssertEqual(answer?.code, CLIExit.error)
        XCTAssertEqual(answer?.text, "ZoneCloak is quitting; the request was not carried out")
        XCTAssertEqual(service.driver.config.manualZone, "Asia/Tokyo")
    }
}

/// The window's content as data: what holds for any page, whatever it shows.
final class WindowContentTests: XCTestCase {

    func testWhileAQuestionIsShowingOnlyItsButtonsCanBeUsed() throws {
        let asking = try XCTUnwrap(WindowSamples.content("confirm", language: .en))
        XCTAssertEqual(asking.controls.map(\.id), ["confirm.ok", "confirm.cancel"])
        XCTAssertNil(asking.control("overview.enabled"))
        XCTAssertNil(asking.control("nav.apps"))
        XCTAssertEqual(asking.control("confirm.ok")?.action, .confirm)
        let plain = try XCTUnwrap(WindowSamples.content("needsRestart", language: .en))
        XCTAssertEqual(plain.control("overview.enabled")?.action, .setEnabled(false), "a switch that is on is switched off by a click")
        XCTAssertEqual(plain.control("nav.apps")?.action, .go(.apps))
        XCTAssertNil(plain.control("no.such.control"))
    }

    func testThePageAsTextNamesEveryControlThatCanBePressed() throws {
        for name in WindowSamples.names {
            for language in Language.allCases {
                for page in WindowPage.allCases {
                    let content = try XCTUnwrap(WindowSamples.content(name, page: page, language: language))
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
                        XCTAssertTrue(text.contains(control.title), "\(name) \(page): \(control.id) \(control.title)")
                    }
                    XCTAssertTrue(text.contains("# " + content.heading))
                }
            }
        }
    }

    func testADisabledControlIsListedAsOneThatCannotBeUsed() throws {
        let running = try XCTUnwrap(WindowSamples.content("checkRunning", language: .en))
        XCTAssertEqual(running.control("check.run")?.enabled, false)
        XCTAssertTrue(running.render().contains("[Run the Self-check —]"), "the text form marks it")
    }
}
