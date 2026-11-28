import XCTest
@testable import ZCCore

final class ServiceTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    /// Every answer given, by request id.
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let word = FakePlatform.word
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Calcutta", "Europe/Berlin",
                                              "America/New_York", "Europe/Kyiv", "Europe/Kiev"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-service-\(UUID().uuidString)", isDirectory: true)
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
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: language)
        platform.driver = made.driver
        service = made
        made.start()
        return made
    }

    /// Sends one command. The answer may come at once or later; `answer(_:)` reads it.
    @discardableResult
    private func send(_ command: CLICommand) -> String {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        return id
    }

    private func answer(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse? {
        let given = replies[id] ?? []
        XCTAssertLessThanOrEqual(given.count, 1, "a request is answered once", file: file, line: line)
        XCTAssertTrue(given.allSatisfy { $0.id == id }, "an answer carries the id of its request", file: file, line: line)
        return given.first
    }

    /// Sends a command that answers at once.
    private func ask(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse {
        let id = send(command)
        guard let response = answer(id, file: file, line: line) else {
            XCTFail("no immediate answer to \(command)", file: file, line: line)
            return CLIResponse(id: id, exitCode: -1, output: "")
        }
        return response
    }

    private func manage(_ app: BundleID, zone: String = "Asia/Tokyo", enforce: String = "ask") {
        XCTAssertEqual(ask(.setZone(zone)).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0)
    }

    private func savedConfig() -> Config? {
        if case .value(let config) = store.loadConfig(now: platform.clock) { return config }
        return nil
    }

    private func savedState() -> PersistedState? {
        guard let data = FileManager.default.contents(atPath: store.stateURL.path) else { return nil }
        return try? StateCoding.decode(PersistedState.self, from: data)
    }

    // MARK: First run and settings

    func testFirstRunChangesNothing() {
        boot()
        XCTAssertEqual(service.driver.config.manualZone, "Asia/Shanghai", "until a zone is chosen, the zone is the system's own")
        XCTAssertTrue(host.applied.isEmpty)
        XCTAssertTrue(platform.launches.isEmpty)
        let status = ask(.status(json: false))
        XCTAssertEqual(status.exitCode, 0)
        XCTAssertTrue(status.output.contains("No apps selected yet"), status.output)
        XCTAssertTrue(status.output.contains("not protected after login"), status.output)
    }

    func testVersion() {
        boot()
        XCTAssertEqual(ask(.version).output, "0.1.0")
    }

    func testZoneIsCheckedAgainstWhatThisSystemOffers() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(savedConfig()?.manualZone, "Asia/Tokyo")
        let unknown = ask(.setZone("Asia/Seoul"))
        XCTAssertEqual(unknown.exitCode, CLIExit.error)
        XCTAssertEqual(savedConfig()?.manualZone, "Asia/Tokyo")
        // Another name of a zone becomes the name this system offers.
        XCTAssertEqual(ask(.setZone("Asia/Kolkata")).exitCode, 0)
        XCTAssertEqual(savedConfig()?.manualZone, "Asia/Calcutta")
    }

    func testRulesNeedAnInstalledOrdinaryApp() {
        boot()
        XCTAssertEqual(ask(.setRule(app: "com.example.Missing", mode: "follow", enforce: "ask")).exitCode, CLIExit.error)
        XCTAssertEqual(ask(.setRule(app: "app.zonecloak.ZoneCloak", mode: "follow", enforce: "ask")).exitCode, CLIExit.error)
        XCTAssertEqual(ask(.setRule(app: "app.zonecloak.ZCProbe", mode: "follow", enforce: "ask")).exitCode, CLIExit.error)
        let finder = ask(.setRule(app: FakePlatform.finder, mode: "follow", enforce: "auto"))
        XCTAssertEqual(finder.exitCode, CLIExit.error, "the session's own components are never quit by this tool")
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "Europe/Nowhere", enforce: "ask")).exitCode, CLIExit.error)
        XCTAssertEqual(savedConfig()?.rules ?? [:], [:])

        let set = ask(.setRule(app: chrome, mode: "Europe/Berlin", enforce: "auto"))
        XCTAssertEqual(set.exitCode, 0)
        XCTAssertEqual(set.output, "rule: Chrome → Europe/Berlin (auto)")
        XCTAssertEqual(savedConfig()?.rules[chrome], Rule(mode: .fixed("Europe/Berlin"), enforce: .auto))
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "real", enforce: "ask")).exitCode, 0)
        XCTAssertEqual(savedConfig()?.rules[chrome], Rule(mode: .real, enforce: .ask))

        XCTAssertEqual(ask(.removeRule(app: chrome)).exitCode, 0)
        XCTAssertEqual(ask(.removeRule(app: chrome)).exitCode, CLIExit.error)
        XCTAssertEqual(savedConfig()?.rules ?? [:], [:])
    }

    func testSettingARuleForARunningAppSaysThatItNeedsARestart() {
        boot()
        platform.coldStart(chrome)
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        let set = ask(.setRule(app: chrome, mode: "follow", enforce: "ask"))
        XCTAssertTrue(set.output.contains("1 app(s) need a restart"), set.output)
        XCTAssertTrue(platform.terminated.isEmpty, "a change of rules never restarts anything by itself")
    }

    func testMasterSwitch() {
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setEnabled(false)).output, "Off")
        XCTAssertEqual(savedConfig()?.enabled, false)
        XCTAssertEqual(ask(.setEnabled(true)).output, "On")
    }

    func testAHandEditedConfigurationIsCleanedUpOnLoad() throws {
        var config = Config(manualZone: "GMT+8")
        config.rules[chrome] = Rule(mode: .fixed("../../etc/passwd"))
        config.rules[word] = Rule(mode: .fixed("Asia/Kolkata"))
        config.rules["app.zonecloak.ZCProbe"] = Rule(mode: .follow)
        config.rules["not a bundle id"] = Rule(mode: .follow)
        config.homeZone = ":/etc/localtime"
        try store.saveConfig(config)
        boot()
        XCTAssertEqual(service.driver.config.manualZone, "Asia/Shanghai")
        XCTAssertEqual(service.driver.config.rules, [word: Rule(mode: .fixed("Asia/Calcutta"))])
        XCTAssertNil(service.driver.config.homeZone)
    }

    func testUnreadableFilesAreReportedOnce() throws {
        try Data("{".utf8).write(to: store.configURL)
        try Data("[]".utf8).write(to: store.stateURL)
        boot()
        XCTAssertEqual(service.notices.count, 2)
        let status = ask(.status(json: false)).output
        XCTAssertTrue(status.contains("config.json could not be read"), status)
        XCTAssertTrue(status.contains("state.json could not be read"), status)
    }

    // MARK: Opening and restarting

    func testOpenStartsAManagedAppWithItsZone() {
        boot()
        XCTAssertEqual(ask(.open(app: chrome, urls: [], restart: false)).exitCode, CLIExit.error, "no rule yet")
        manage(chrome)
        let started = ask(.open(app: chrome, urls: ["https://example.com/"], restart: false))
        XCTAssertEqual(started.exitCode, 0)
        XCTAssertEqual(started.output, "started Chrome (Asia/Tokyo)")
        XCTAssertEqual(platform.launches.last?.environment, ["TZ": "Asia/Tokyo", "__XPC_TZ": "Asia/Tokyo"])
        XCTAssertEqual(platform.launches.last?.urls, ["https://example.com/"])

        let handed = ask(.open(app: chrome, urls: ["https://example.org/"], restart: false))
        XCTAssertEqual(handed.exitCode, 0)
        XCTAssertEqual(handed.output, "handed to Chrome (Asia/Tokyo)")
    }

    func testOpenRefusesToHandAnythingToAnInstanceInTheWrongZone() {
        boot()
        manage(chrome)
        platform.coldStart(chrome)
        let before = platform.launches.count
        let refused = ask(.open(app: chrome, urls: ["https://example.com/"], restart: false))
        XCTAssertEqual(refused.exitCode, CLIExit.refused)
        XCTAssertTrue(refused.output.contains("--restart"), refused.output)
        XCTAssertEqual(platform.launches.count, before)
        XCTAssertTrue(platform.terminated.isEmpty)
    }

    func testARestartSaysWhenTheWindowsDoNotComeBackByThemselves() {
        boot()
        platform.install("org.mozilla.firefox", name: "Firefox")
        platform.install("com.apple.Safari", name: "Safari")
        for (app, hinted) in [(chrome, false), ("org.mozilla.firefox", true), ("com.apple.Safari", true), (word, false)] {
            manage(app)
            platform.coldStart(app)
            let id = send(.relaunch(app: app))
            platform.advance(10)
            let done = answer(id)
            XCTAssertEqual(done?.exitCode, 0, app)
            XCTAssertEqual(done?.output.contains("History menu") ?? false, hinted, "\(app): \(done?.output ?? "")")
        }
    }

    func testAPlainRestartThatDoesNotQuitSaysNothingAboutAddresses() {
        boot()
        manage(word)
        platform.refusesQuit = [word]
        platform.coldStart(word)
        let id = send(.relaunch(app: word))
        platform.advance(21)
        let late = answer(id)
        XCTAssertEqual(late?.exitCode, CLIExit.didNotQuit)
        XCTAssertEqual(late?.output, "Word did not quit within 20 s. It reopens by itself once it quits.")
    }

    func testOpenWithRestartQuitsReopensAndHandsOver() {
        boot()
        manage(chrome)
        let old = platform.coldStart(chrome)
        let id = send(.open(app: chrome, urls: ["https://example.com/"], restart: true))
        XCTAssertNil(answer(id), "the answer comes when the app is back")
        XCTAssertEqual(platform.terminated, [old])
        XCTAssertEqual(ask(.open(app: chrome, urls: [], restart: false)).exitCode, CLIExit.refused, "busy with the first request")
        platform.advance(10)
        let done = answer(id)
        XCTAssertEqual(done?.exitCode, 0)
        XCTAssertEqual(done?.output, "restarted Chrome (Asia/Tokyo)")
        XCTAssertEqual(platform.launches.last?.urls, ["https://example.com/"])
        XCTAssertEqual(platform.instances(chrome).count, 1)
    }

    func testRestartOfAnAppThatWillNotQuitAnswersWithItsOwnExitCode() {
        boot()
        manage(word)
        platform.refusesQuit = [word]
        let old = platform.coldStart(word)
        let id = send(.open(app: word, urls: ["https://example.com/"], restart: true))
        platform.advance(19)
        XCTAssertNil(answer(id))
        platform.advance(2)
        let late = answer(id)
        XCTAssertEqual(late?.exitCode, CLIExit.didNotQuit)
        XCTAssertTrue(late?.output.contains("did not quit within 20 s") ?? false, late?.output ?? "")
        XCTAssertTrue(late?.output.contains("addresses given now were dropped") ?? false, late?.output ?? "")
        // The promise stands: once the user quits it, it comes back — without the address.
        platform.quit(old)
        platform.advance(10)
        XCTAssertEqual(platform.instances(word).count, 1)
        XCTAssertEqual(platform.launches.last?.urls, [])
        XCTAssertEqual(replies[id]?.count, 1)
    }

    func testRelaunchAnswersForEveryOutcome() {
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.relaunch(app: chrome)).output, "Chrome does not need a restart")
        let old = platform.coldStart(chrome)
        let id = send(.relaunch(app: chrome))
        platform.advance(10)
        XCTAssertEqual(answer(id)?.exitCode, 0)
        XCTAssertFalse(platform.instances(chrome).contains { $0.key == old })

        // A launch that fails.
        let second = platform.instances(chrome)[0].key
        platform.quit(second)
        platform.coldStart(chrome)
        platform.nextLaunchError = "cannot be opened"
        let failing = send(.relaunch(app: chrome))
        platform.advance(10)
        XCTAssertEqual(answer(failing)?.exitCode, CLIExit.error)
        XCTAssertEqual(answer(failing)?.output, "Chrome did not start")
        XCTAssertFalse(answer(failing)?.output.contains("cannot be opened") ?? true, "system error texts are logged, not passed on")
    }

    func testALaunchStuckBehindADialogIsAnsweredBeforeTheCallerGivesUp() {
        boot()
        manage(chrome)
        platform.holdLaunches = true
        let id = send(.open(app: chrome, urls: [], restart: false))
        platform.advance(59)
        XCTAssertNil(answer(id))
        platform.advance(2)
        XCTAssertEqual(answer(id)?.exitCode, CLIExit.error)
        XCTAssertTrue(answer(id)?.output.contains("a system dialog may be waiting") ?? false)
        XCTAssertLessThan(service.driver.config.timing.launchTimeout + 10, CLIClient.timeout(for: .open(app: chrome, urls: [], restart: false)))
    }

    func testRelaunchAllCancelAndResume() {
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setRule(app: word, mode: "follow", enforce: "ask")).exitCode, 0)
        XCTAssertEqual(ask(.relaunchAll).output, "no app needs a restart")
        platform.refusesQuit = [word]
        platform.coldStart(chrome)
        let stubborn = platform.coldStart(word)
        let all = ask(.relaunchAll)
        XCTAssertEqual(all.output, "restarting: Chrome, Word")
        platform.advance(25)
        XCTAssertEqual(platform.instances(chrome).count, 1)
        XCTAssertEqual(ask(.cancel(app: chrome)).output, "nothing to cancel for Chrome")
        XCTAssertEqual(ask(.cancel(app: word)).output, "cancelled: Word will not be reopened when it quits")
        platform.quit(stubborn)
        platform.advance(10)
        XCTAssertTrue(platform.instances(word).isEmpty)
        XCTAssertEqual(ask(.resume(app: chrome)).output, "Chrome is not paused")
    }

    // MARK: Status

    func testStatusInBothForms() throws {
        boot()
        manage(chrome)
        _ = ask(.open(app: chrome, urls: [], restart: false))
        platform.coldStart(word)
        XCTAssertEqual(ask(.setRule(app: word, mode: "follow", enforce: "ask")).exitCode, 0)
        let text = ask(.status(json: false)).output
        XCTAssertTrue(text.contains("On    Asia/Tokyo UTC+9 · manual"), text)
        XCTAssertTrue(text.contains("Chrome    active · injected"), text)
        XCTAssertTrue(text.contains("Word    needs restart    [Restart]"), text)
        XCTAssertTrue(text.contains("1 app(s) need a restart: zonecloak relaunch --all"), text)

        let json = ask(.status(json: true)).output
        let snapshot = try JSONDecoder().decode(StatusSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.version, "0.1.0")
        XCTAssertEqual(snapshot.activeZone, "Asia/Tokyo")
        XCTAssertEqual(snapshot.apps.map(\.state), ["active", "needsRelaunch"])
        XCTAssertEqual(snapshot.apps.first?.evidence, "injected")
    }

    func testChineseAnswers() {
        boot(language: .zhHans)
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).output, "时区已设为 Asia/Tokyo")
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).output, "规则：Chrome → 跟随（只提示）")
        XCTAssertEqual(ask(.open(app: chrome, urls: [], restart: false)).output, "已启动 Chrome（Asia/Tokyo）")
    }

    // MARK: Changes outside the tool's own files

    func testStartAtLoginIsJournalledAndUndone() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).output, "start at login: on")
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        XCTAssertEqual(service.manifest.entry(for: .loginItem)?.prior, nil)
        if case .value(let onDisk) = store.loadManifest(now: platform.clock) {
            XCTAssertEqual(onDisk.entries.map(\.target), [.loginItem])
        } else {
            XCTFail("the journal is on disk")
        }
        XCTAssertFalse(ask(.status(json: false)).output.contains("not protected after login"))

        XCTAssertEqual(ask(.setStartAtLogin(false)).output, "start at login: off")
        XCTAssertNil(host.external[.loginItem])
        XCTAssertTrue(service.manifest.entries.isEmpty)
    }

    func testStartAtLoginThatNeedsApprovalOrFails() {
        boot()
        host.loginItemNeedsApproval = true
        XCTAssertTrue(ask(.setStartAtLogin(true)).output.contains("needs your approval"))
        XCTAssertTrue(ask(.status(json: false)).output.contains("not protected after login"))
        host.loginItemNeedsApproval = false
        XCTAssertEqual(ask(.setStartAtLogin(false)).exitCode, 0)
        host.failingTargets = [.loginItem]
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, CLIExit.error)
        XCTAssertNil(host.external[.loginItem])
    }

    func testRestoreUndoesEverythingAndSwitchesOff() {
        boot()
        manage(chrome)
        _ = ask(.setStartAtLogin(true))
        _ = ask(.open(app: chrome, urls: [], restart: false))
        let restored = ask(.restore)
        XCTAssertEqual(restored.exitCode, 0)
        XCTAssertTrue(restored.output.contains("1 change(s) undone"), restored.output)
        XCTAssertTrue(restored.output.contains("still running with the disguised zone until they are quit: Chrome"), restored.output)
        XCTAssertNil(host.external[.loginItem])
        XCTAssertEqual(savedConfig()?.enabled, false)
        XCTAssertEqual(savedConfig()?.startAtLogin, false)
        XCTAssertNotNil(savedConfig()?.rules[chrome], "rules are kept for the next time")
        XCTAssertTrue(platform.terminated.isEmpty, "restoring never quits an app")
    }

    func testRestoreLeavesWhatSomebodyElseChangedAndSaysSo() {
        boot()
        _ = ask(.setStartAtLogin(true))
        host.external[.loginItem] = .string("changed by something else")
        let restored = ask(.restore)
        XCTAssertEqual(restored.exitCode, CLIExit.conflicts)
        XCTAssertTrue(restored.output.contains("left alone (changed by someone else since): login item"), restored.output)
        XCTAssertEqual(host.external[.loginItem], .string("changed by something else"))
    }

    func testAForgedManifestEntryIsNeverActedOn() throws {
        // manifest.json is writable by any process of the user; only targets this code can write are honoured.
        var forged = Manifest()
        let target = OwnedTarget.preference(domain: "com.apple.loginwindow", key: "LoginHook", subkey: nil)
        forged.record([ManifestEntry(target: target, prior: .string("/tmp/evil.sh"), ours: .string("x"), writtenAt: 1)])
        try store.saveManifest(forged)
        boot()
        host.external[target] = .string("x")
        let restored = ask(.restore)
        XCTAssertEqual(restored.exitCode, CLIExit.conflicts)
        XCTAssertTrue(host.applied.isEmpty)
        XCTAssertEqual(host.external[target], .string("x"))
    }

    // MARK: Self-check

    func testDoctorAnswersWithTheReport() {
        boot()
        _ = ask(.setStartAtLogin(true))
        let report = ask(.doctor(session: true, browsers: false))
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertEqual(host.doctorRuns, [DoctorOptions(session: true, browsers: false)])
        XCTAssertTrue(report.output.contains("ZoneCloak 0.1.0 self-check"), report.output)
        XCTAssertTrue(report.output.contains("External settings currently written by this tool: login item"), report.output)

        host.doctorReport.checks = [DoctorCheck(.launchZone, .fail, facts: ["libc=not-target"])]
        XCTAssertEqual(ask(.doctor(session: false, browsers: false)).exitCode, CLIExit.error)
    }

    func testADoctorThatNeverComesBackIsStillAnswered() {
        boot()
        host.doctorAnswers = false
        let id = send(.doctor(session: false, browsers: false))
        platform.advance(Service.doctorLimit - 1)
        service.tick()
        XCTAssertNil(answer(id))
        platform.advance(2)
        service.tick()
        XCTAssertEqual(answer(id)?.exitCode, CLIExit.timeout)
        XCTAssertLessThan(Service.doctorLimit, CLIClient.timeout(for: .doctor(session: false, browsers: false)))
    }

    // MARK: Quitting

    func testQuitFinishesARestartUnderWayThenLeavesCleanly() {
        boot()
        manage(chrome)
        platform.coldStart(chrome)
        let restart = send(.relaunch(app: chrome))
        let quit = send(.quit(handover: false))
        XCTAssertNil(answer(quit), "the app the tool is restarting comes back first")
        XCTAssertEqual(host.terminated, 0)
        XCTAssertEqual(ask(.setEnabled(false)).exitCode, CLIExit.error, "nothing new is taken on while leaving")
        platform.advance(10)
        XCTAssertEqual(answer(restart)?.exitCode, 0)
        XCTAssertEqual(answer(quit)?.exitCode, 0)
        XCTAssertEqual(host.terminated, 1)
        XCTAssertEqual(platform.instances(chrome).count, 1)
        XCTAssertEqual(savedState()?.cleanShutdown, true)
        XCTAssertEqual(savedConfig()?.enabled, true, "the refused command changed nothing")
    }

    func testQuitDoesNotWaitForEver() {
        boot()
        manage(chrome)
        platform.holdLaunches = true
        _ = send(.open(app: chrome, urls: [], restart: false))
        let quit = send(.quit(handover: false))
        platform.advance(Service.quitDrain + 1)
        XCTAssertEqual(answer(quit)?.exitCode, 0)
        XCTAssertEqual(host.terminated, 1)
    }

    func testHandoverKeepsPromisesForTheNextVersion() {
        boot()
        manage(word)
        platform.refusesQuit = [word]
        platform.coldStart(word)
        let restart = send(.relaunch(app: word))
        platform.advance(25)
        XCTAssertEqual(answer(restart)?.exitCode, CLIExit.didNotQuit)
        let quit = send(.quit(handover: true))
        XCTAssertEqual(answer(quit)?.exitCode, 0, "waiting for the user is not a restart in flight")
        XCTAssertEqual(host.terminated, 1)
        XCTAssertEqual(savedState()?.cleanShutdown, false, "the next version takes over by the rules for a tool that died")
        XCTAssertEqual(savedState()?.intents[word]?.phase, .waitingQuit)
    }

    func testEverybodyWaitingIsAnsweredWhenTheToolQuits() {
        boot()
        host.doctorAnswers = false
        let doctor = send(.doctor(session: false, browsers: false))
        let quit = send(.quit(handover: false))
        XCTAssertEqual(answer(quit)?.exitCode, 0)
        XCTAssertEqual(answer(doctor)?.exitCode, CLIExit.error)
        XCTAssertEqual(answer(doctor)?.output, "ZoneCloak is quitting; the request was not carried out")
        XCTAssertFalse(service.hasWaiters)
    }

    func testLogoutDropsPromisesWithoutWaiting() {
        boot()
        manage(word)
        platform.refusesQuit = [word]
        platform.coldStart(word)
        let restart = send(.relaunch(app: word))
        service.quitForLogout()
        XCTAssertEqual(answer(restart)?.exitCode, CLIExit.error)
        XCTAssertEqual(savedState()?.intents ?? [:], [:])
        XCTAssertEqual(savedState()?.cleanShutdown, true)
    }

    // MARK: The inbox

    func testARequestFileIsAnsweredInTheOutbox() throws {
        boot()
        let request = CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .setZone("Asia/Tokyo"))
        try store.submit(request)
        service.pollInbox()
        XCTAssertEqual(store.takeResponse(id: request.id), CLIResponse(id: request.id, exitCode: 0, output: "zone set to Asia/Tokyo"))
    }

    func testAnInvalidRequestFileIsAnsweredToo() throws {
        boot()
        let id = UUID().uuidString
        try Data(#"{"id":"\#(id)","createdAt":\#(platform.clock),"command":"writePreference","domain":"x"}"#.utf8)
            .write(to: store.inboxURL.appendingPathComponent(id + ".json"))
        let stale = CLIRequest(id: UUID().uuidString, createdAt: platform.clock - 600, command: .status(json: false))
        try store.submit(stale)
        service.pollInbox()
        XCTAssertEqual(store.takeResponse(id: id)?.exitCode, CLIExit.usage)
        XCTAssertEqual(store.takeResponse(id: stale.id)?.exitCode, CLIExit.usage, "nobody is left waiting for a timeout")
        XCTAssertTrue(host.applied.isEmpty)
    }

    func testRequestsThatWaitedForTheAppToStartAreServed() throws {
        let request = CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .status(json: false))
        try store.submit(request)
        platform.clock += 5
        boot()
        XCTAssertEqual(store.takeResponse(id: request.id)?.exitCode, 0)
    }

    // MARK: The menu

    func testMenuClicksGoThroughTheSamePaths() {
        boot()
        manage(chrome)
        let old = platform.coldStart(chrome)
        service.perform(.relaunch(chrome))
        platform.advance(10)
        XCTAssertFalse(platform.instances(chrome).contains { $0.key == old })
        service.perform(.toggleStartAtLogin)
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        service.perform(.toggleEnabled)
        XCTAssertEqual(savedConfig()?.enabled, false)
        var message = ""
        service.onMessage = { message = $0 }
        service.perform(.restoreAll)
        XCTAssertTrue(message.contains("change(s) undone"), message)
        XCTAssertNil(host.external[.loginItem])
        let items = MenuModel.render(MenuModel.build(service.menuInput(), language: .en))
        XCTAssertFalse(items.contains("Scope"), "nothing is offered that has nothing behind it in this build")
        XCTAssertTrue(items.contains("Self-Check…"))
        XCTAssertTrue(items.contains("start at login: off"))
    }
}
