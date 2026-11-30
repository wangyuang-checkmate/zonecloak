import XCTest
@testable import ZCCore

/// Findings of the review of the macOS layer, the scripts and the end-to-end scenarios before
/// the first prerelease. Each test models, with the fakes, what the app delegate, the self-check
/// or the uninstaller does on a Mac; each failed for the finding it is named after.
final class MacReviewTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let safari = "com.apple.Safari"
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-review-mac-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        platform.install(safari, name: "Safari")
        host = FakeHost()
        host.platform = platform
        replies = [:]
    }

    override func tearDownWithError() throws {
        store.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func boot() -> Service {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        made.start()
        return made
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

    private func manage(_ app: BundleID, zone: ZoneID = "Asia/Tokyo", enforce: String = "ask") {
        XCTAssertEqual(ask(.setZone(zone)).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0)
    }

    /// The app delegate's part, without AppKit (the same model ServiceHardeningTests uses).
    private final class Delegate {
        var gate = TerminationGate()
        var asked: [TerminationGate.Ending] = []
        let service: Service

        init(_ service: Service, _ host: FakeHost) {
            self.service = service
            host.onTerminate = { [unowned self] in self.asked.append(self.gate.finished()) }
        }

        func shouldTerminate() -> TerminationGate.Answer {
            if gate.mayTerminate { return .now }
            gate.beginDeciding()
            service.beginQuit(handover: false, completion: {})
            let answer = gate.decide(quitFinished: service.quitFinished)
            // As the app's delegate does: the system now waits for the reply inside its own call.
            if answer == .later { service.systemAwaitsReply = true }
            return answer
        }
    }

    // MARK: M1

    /// The system's question arrives in the middle of a look at the inbox (the case TerminationGate
    /// and DESIGN.md name) while a restart is under way. The answer is "later". AppKit then runs
    /// the run loop inside terminate(_:) until the reply comes (documented), so the look
    /// underneath cannot return. The service used to hold the end of the process back until
    /// that look was over, and neither side moved. Once "later" has been said, the end is not
    /// held back for the look.
    func testM1_askedByTheSystemInTheMiddleOfALookWithARestartUnderWayTheReplyComesWhileTheSystemWaits() throws {
        boot()
        manage(chrome)
        platform.quitDelay = 2
        platform.coldStart(chrome)
        service.perform(.relaunch(chrome))
        let delegate = Delegate(service, host)

        var answer: TerminationGate.Answer?
        var askedWhileTheSystemWaits: [TerminationGate.Ending] = []
        var restartedWhileTheSystemWaits = false
        var quitFinishedWhileTheSystemWaits = false
        host.whileMenuIsShown = { [platform, service, chrome] in
            // The run loop runs inside the handling of a request; the quit event is dispatched there.
            answer = delegate.shouldTerminate()
            guard answer == .later else { return }
            // What terminate(_:) does after "later": it runs the run loop and does not return
            // before reply(toApplicationShouldTerminate:) was called. Timers fire in there.
            for _ in 0..<90 {
                platform!.advance(1)
                service!.tick()
                if !delegate.asked.isEmpty { break }
            }
            askedWhileTheSystemWaits = delegate.asked
            restartedWhileTheSystemWaits = platform!.instances(chrome).count == 1 && platform!.launches.count == 1
            quitFinishedWhileTheSystemWaits = service!.quitFinished
        }
        try store.submit(CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .debugShowMenu(holdSeconds: 1)))
        service.pollInbox()

        XCTAssertEqual(answer, .later, "a restart is under way: the answer is \"later\"")
        XCTAssertTrue(restartedWhileTheSystemWaits, "the restart was finished while the system waited")
        XCTAssertTrue(quitFinishedWhileTheSystemWaits, "the service finished quitting while the system waited")
        XCTAssertEqual(askedWhileTheSystemWaits, [.reply],
                       "the reply has to come while the system waits inside terminate(_:): the look underneath cannot end before it")
    }

    // MARK: M2

    /// The self-check starts Safari itself (BrowserRun: NSWorkspace.open with the test zone in
    /// the environment, an ordinary LaunchServices start, not through the engine). Modelled here
    /// as what the engine sees of it: a cold start with a zone in its environment. Under an
    /// "auto" rule the engine took it for a start outside the tool, quit it and opened Safari
    /// again, and that second Safari stayed, although the self-check says it starts and quits
    /// nothing of the user's and leaves no browser running. The self-check now says which app
    /// it is running an instance of, and the engine leaves that instance alone.
    func testM2_theSelfChecksOwnSafariIsLeftAloneByTheEngineUnderAnAutoRule() {
        boot()
        manage(safari, zone: "America/New_York", enforce: "auto")
        XCTAssertTrue(platform.instances(safari).isEmpty, "Safari is not running: the self-check only looks at it then")
        // DoctorRunner.browserChecks says so, then BrowserRun.start: Safari, test zone Asia/Tokyo.
        platform.underCheck = [safari]
        let own = platform.coldStart(safari, tz: "Asia/Tokyo")
        platform.advance(20)
        XCTAssertFalse(platform.terminated.contains(own), "the engine asked the self-check's own Safari to quit")
        XCTAssertEqual(platform.launches.count, 0, "the engine opened Safari for the user, who never had it open")
        // The check is over and its Safari would not quit (measured: Safari 27 now and then does
        // not). It is listed as running in the wrong zone, and still not quit for the user.
        platform.underCheck = []
        service.driver.send(.procsChanged)
        platform.advance(20)
        XCTAssertFalse(platform.terminated.contains(own), "an instance that outlasts the check is not repaired afterwards either")
        XCTAssertEqual(platform.launches.count, 0)
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == safari }?.status, .needsRelaunch)
    }

    /// The control: the same start without a self-check is what automatic repair is for.
    func testM2_withoutASelfCheckTheSameStartIsRepaired() {
        boot()
        manage(safari, zone: "America/New_York", enforce: "auto")
        let cold = platform.coldStart(safari, tz: "Asia/Tokyo")
        platform.advance(20)
        XCTAssertTrue(platform.terminated.contains(cold))
        XCTAssertEqual(platform.launches.count, 1)
    }

    // MARK: M3

    /// uninstall.sh runs "zonecloak restore --wait" and stops on exit 6 with "deal with the items
    /// above and run this again". After a journal that could not be read at start, the loss is
    /// said once; running it again then finds nothing left to undo and answers cleanly.
    func testM3_afterAJournalThatWasResetTheLossIsSaidOnce() throws {
        try Data("not json".utf8).write(to: root.appendingPathComponent("manifest.json"))
        boot()
        let first = ask(.restore)
        XCTAssertEqual(first.exitCode, CLIExit.conflicts, "said once: what the journal knew is lost")
        platform.advance(60)
        let second = ask(.restore)
        XCTAssertEqual(second.exitCode, CLIExit.ok,
                       "nothing is left to undo and nothing can be dealt with; the uninstaller stops on this answer every time: \(second.output)")
    }
}
