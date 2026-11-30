import XCTest
@testable import ZCCore

/// What a user sees of a cancel, in every stage of a restart.
///
/// A cancel is answered from the phase of the promise, which alone decides it; the engine makes
/// no report for a cancel it does not act on, and nobody waits for one (finding L3 of the
/// lifecycle review was that such a report is missing; the independent check showed that the
/// answers are right without it, and wrote these tests). They drive the real `Service` and
/// `EngineDriver` against the fake platform, so that every request reaches the planner the way
/// the product sends it: the command line through `Service.handle`, the menu through
/// `Service.perform`.
final class ServiceCancelTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]
    /// Every report the engine made, in order.
    private var reports: [AppReport] = []

    private let word = FakePlatform.word
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-cancel-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        replies = [:]
        reports = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func boot() {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        // Listen in on the reports without taking them away from the service's waiters.
        let inner = made.driver.onReport
        made.driver.onReport = { [weak self] report in
            self?.reports.append(report)
            inner?(report)
        }
        made.start()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: word, mode: "follow", enforce: "ask")).exitCode, 0)
    }

    @discardableResult
    private func send(_ command: CLICommand) -> String {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        return id
    }

    private func ask(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse {
        let id = send(command)
        guard let response = replies[id]?.first else {
            XCTFail("no immediate answer to \(command)", file: file, line: line)
            return CLIResponse(id: id, exitCode: -1, output: "")
        }
        return response
    }

    private var phase: IntentPhase? { service.driver.state.intents[word]?.phase }

    private func kinds() -> [AppReport.Kind] { reports.filter { $0.bundleID == word }.map(\.kind) }

    private func rowStatus() -> AppStatus? { service.driver.rows().first { $0.bundleID == word }?.status }

    private enum Stage: String, CaseIterable {
        case none, terminating, waitingQuit, reopening, launching, launchingOverdue, awaitingUser
    }

    /// Brings Word to one stage of a restart that was asked for from the menu (so no command waits for it).
    private func bring(to stage: Stage) {
        boot()
        switch stage {
        case .none:
            break
        case .terminating:
            platform.quitDelay = 5
            platform.coldStart(word)
            service.perform(.relaunch(word))
        case .waitingQuit:
            platform.refusesQuit = [word]
            platform.coldStart(word)
            service.perform(.relaunch(word))
            platform.advance(21)
        case .reopening:
            platform.coldStart(word)
            service.perform(.relaunch(word))
            platform.advance(1)
        case .launching, .launchingOverdue:
            platform.holdLaunches = true
            platform.coldStart(word)
            service.perform(.relaunch(word))
            platform.advance(5)
            if stage == .launchingOverdue { platform.advance(service.driver.config.timing.launchTimeout + 5) }
        case .awaitingUser:
            platform.nextLaunchError = "cannot be opened"
            platform.coldStart(word)
            service.perform(.relaunch(word))
            platform.advance(10)
        }
    }

    private func name(_ phase: IntentPhase?) -> String {
        switch phase {
        case nil: return "none"
        case .terminating?: return "terminating"
        case .waitingQuit?: return "waitingQuit"
        case .reopening?: return "reopening"
        case .launching?: return "launching"
        case .awaitingUser?: return "awaitingUser"
        }
    }

    // MARK: The command line: is its answer to `cancel` ever different from what the engine does?

    func testTheCommandLinesAnswerToCancelMatchesWhatTheEngineDoesInEveryStage() {
        for stage in Stage.allCases {
            try? setUpWithError()
            bring(to: stage)
            let before = phase
            let expected: [Stage: String] = [.none: "none", .terminating: "terminating", .waitingQuit: "waitingQuit",
                                             .reopening: "reopening", .launching: "launching", .launchingOverdue: "launching",
                                             .awaitingUser: "awaitingUser"]
            XCTAssertEqual(name(before), expected[stage], "precondition for \(stage.rawValue)")
            let launchesBefore = platform.launches.count
            let terminatedBefore = platform.terminated.count

            reports = []
            let answer = ask(.cancel(app: word))
            let said = kinds()
            let after = phase

            XCTAssertEqual(answer.exitCode, 0, stage.rawValue)
            XCTAssertEqual(platform.launches.count, launchesBefore, "a cancel starts nothing: \(stage.rawValue)")
            XCTAssertEqual(platform.terminated.count, terminatedBefore, "a cancel quits nothing: \(stage.rawValue)")
            if answer.output.hasPrefix("cancelled") || answer.output.hasPrefix("Word stays closed") {
                // Two sentences for the same thing: an app that is still running "will not be
                // reopened when it quits"; one the tool quit and never reopened "stays closed".
                XCTAssertEqual(answer.output.hasPrefix("Word stays closed"), stage == .awaitingUser, stage.rawValue)
                XCTAssertNil(after, "said cancelled, so the promise is gone: \(stage.rawValue)")
                XCTAssertTrue(said.contains(.abandoned(.cancelled)), stage.rawValue)
            } else {
                XCTAssertEqual(answer.output, "nothing to cancel for Word", stage.rawValue)
                XCTAssertEqual(after, before, "said nothing to cancel, so nothing changed: \(stage.rawValue)")
                XCTAssertFalse(said.contains(.abandoned(.cancelled)), stage.rawValue)
            }

            // Whatever the answer was: an app the tool quit and did not let go of comes back.
            switch stage {
            case .terminating, .reopening:
                platform.advance(15)
            case .launching, .launchingOverdue:
                platform.holdLaunches = false
                platform.completeHeldLaunches()
                platform.advance(1)
            case .none, .waitingQuit, .awaitingUser:
                continue
            }
            XCTAssertEqual(platform.instances(word).count, 1, "the restart went on and Word is back: \(stage.rawValue)")
            XCTAssertEqual(rowStatus(), .active(.injected), stage.rawValue)
            XCTAssertNil(phase, stage.rawValue)
        }
    }

    // MARK: The menu: a click on a "Cancel" that the menu still shows although the stage has moved on

    func testAClickOnAStaleCancelWhileTheAppIsBeingReopened() throws {
        bring(to: .waitingQuit)
        // The menu as it was built while Word was being waited for.
        let items = MenuModel.build(service.menuInput(), language: .en)
        let row = try XCTUnwrap(items.first { $0.kind == .appRow && $0.title.hasPrefix("Word") })
        XCTAssertEqual(row.trailingCommand, .cancelRelaunch(word), "the row offers to cancel")
        // Word quits while the menu is still open; the reopen is three seconds away.
        let old = try XCTUnwrap(platform.instances(word).first).key
        platform.quit(old)
        XCTAssertEqual(name(phase), "reopening")

        reports = []
        service.perform(try XCTUnwrap(row.trailingCommand))
        XCTAssertEqual(kinds(), [], "a cancel that is not acted on is not reported")
        XCTAssertEqual(name(phase), "reopening", "the reopen is not given up: the tool asked this app to quit")

        platform.advance(10)
        XCTAssertEqual(platform.instances(word).count, 1, "Word is reopened")
        XCTAssertEqual(rowStatus(), .active(.injected))
        XCTAssertEqual(platform.launches.count, 1)
    }

    func testAClickOnAStaleCancelAfterThePromiseIsGone() throws {
        bring(to: .waitingQuit)
        let items = MenuModel.build(service.menuInput(), language: .en)
        let row = try XCTUnwrap(items.first { $0.kind == .appRow && $0.title.hasPrefix("Word") })
        // Ten minutes pass with the menu open: the promise lapses.
        platform.advance(service.driver.config.timing.intentExpiry + 1)
        XCTAssertNil(phase)
        XCTAssertTrue(kinds().contains(.abandoned(.expired)), "the lapse itself is said")

        reports = []
        service.perform(try XCTUnwrap(row.trailingCommand))
        XCTAssertNil(phase)
        XCTAssertEqual(platform.instances(word).count, 1, "Word was never quit and is not touched")
        XCTAssertTrue(platform.launches.isEmpty)
    }

    // MARK: Whoever waits for a restart must not be answered by somebody else's cancel

    func testACancelFromTheMenuDoesNotAnswerACommandThatWaitsForTheRestart() {
        boot()
        platform.quitDelay = 5
        platform.coldStart(word)
        let waiting = send(.relaunch(app: word))
        XCTAssertEqual(name(phase), "terminating")
        XCTAssertNil(replies[waiting], "the answer comes when Word is back")

        reports = []
        service.perform(.cancelRelaunch(word))
        XCTAssertNil(replies[waiting], "a cancel that changes nothing must not answer the restart")

        platform.advance(15)
        let done = replies[waiting]?.first
        XCTAssertEqual(replies[waiting]?.count, 1)
        XCTAssertEqual(done?.exitCode, 0)
        XCTAssertEqual(done?.output, "restarted Word (Asia/Tokyo)")
        XCTAssertEqual(platform.instances(word).count, 1)
    }

    // MARK: The question after a crash: the answers the design names are answered, also after it lapsed

    func testAfterTheQuestionLapsedTheAnswersTheDesignNamesAreStillAnswered() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        let t = sim.world.now
        sim.state.intents[Sim.word] = Intent(createdAt: t - 300, bundlePath: Sim.path(Sim.word), source: .manual,
                                             phase: .reopening(at: t - 297), victims: [ProcKey(pid: 77, start: t - 5000)])
        sim.state.cleanShutdown = false
        sim.start(afterCrash: true)
        XCTAssertEqual(sim.state.intents[Sim.word]?.phase, .awaitingUser)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch, "the question is the row with its restart button")

        sim.clearActions()
        sim.advance(sim.config.timing.intentExpiry + 1)
        let lapse = sim.reports.filter { $0.bundleID == Sim.word }.map(\.kind)
        XCTAssertEqual(lapse, [.abandoned(.expired)], "the lapse is said once")
        XCTAssertNil(sim.state.intents[Sim.word])

        // "Clicking restart or starting the app yourself both count as an answer" (design, section 3).
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        let restart = sim.reports.filter { $0.bundleID == Sim.word }.map(\.kind)
        XCTAssertEqual(restart, [.nothingToRestart])

        sim.clearActions()
        sim.send(.userLaunch(bundleID: Sim.word, bundlePath: Sim.path(Sim.word), urls: [], args: []))
        let start = sim.reports.filter { $0.bundleID == Sim.word }.map(\.kind)
        XCTAssertEqual(start, [.launched])
        XCTAssertEqual(sim.launches.count, 1)

        // The event the reviewer's test sends has no sender in the product; shown here for the record.
        sim.clearActions()
        for p in sim.instances(Sim.word) { sim.exit(p.key) }
        sim.clearActions()
        sim.send(.userResolveIntent(bundleID: Sim.word, reopen: true))
    }
}
