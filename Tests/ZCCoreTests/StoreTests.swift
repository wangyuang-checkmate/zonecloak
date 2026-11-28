import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

final class StoreTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private let now: Timestamp = 1_800_000_000

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-store-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root.appendingPathComponent("home", isDirectory: true))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try store.prepare()
    }

    override func tearDownWithError() throws {
        store.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) -> Int {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return Int(info.st_mode & 0o777)
    }

    private func request(_ command: CLICommand = .status(json: false), at time: Timestamp? = nil) -> CLIRequest {
        CLIRequest(id: UUID().uuidString, createdAt: time ?? now, command: command)
    }

    func testDefaultHome() {
        XCTAssertEqual(Store.defaultHome(environment: [:], homeDirectory: "/Users/someone").path,
                       "/Users/someone/Library/Application Support/ZoneCloak")
        XCTAssertEqual(Store.defaultHome(environment: ["ZC_HOME": "/tmp/zc"], homeDirectory: "/Users/someone").path, "/tmp/zc")
        // A relative override is ignored rather than resolved against whatever the current directory is.
        XCTAssertEqual(Store.defaultHome(environment: ["ZC_HOME": "zc"], homeDirectory: "/Users/someone").path,
                       "/Users/someone/Library/Application Support/ZoneCloak")
    }

    func testDirectoriesArePrivate() throws {
        for url in [store.home, store.inboxURL, store.outboxURL, store.canaryURL, store.logsURL] {
            XCTAssertEqual(mode(url), 0o700, url.lastPathComponent)
        }
        try store.prepare()     // idempotent
    }

    func testFilesArePrivateAndRoundTrip() throws {
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules["com.google.Chrome"] = Rule(mode: .fixed("Europe/Berlin"), enforce: .auto)
        config.rules["org.mozilla.firefox"] = Rule(mode: .real)
        try store.saveConfig(config)
        XCTAssertEqual(mode(store.configURL), 0o600)
        guard case .value(let loaded) = store.loadConfig(now: now) else { return XCTFail("config did not load") }
        XCTAssertEqual(loaded, config)

        var state = EngineState()
        state.ledger[ProcKey(pid: 7, start: 12.5)] = LedgerEntry(tz: "Asia/Tokyo", args: ["--x"], launchedAt: 13)
        state.syncedZone = "Asia/Seoul"
        try store.saveState(state)
        XCTAssertEqual(mode(store.stateURL), 0o600)
        guard case .value(let loadedState) = store.loadState(now: now) else { return XCTFail("state did not load") }
        XCTAssertEqual(loadedState.persisted, state.persisted)

        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .loginItem, prior: .bool(false), ours: .bool(true), writtenAt: 1)])
        try store.saveManifest(manifest)
        guard case .value(let loadedManifest) = store.loadManifest(now: now) else { return XCTFail("manifest did not load") }
        XCTAssertEqual(loadedManifest, manifest)
    }

    func testMissingFilesAreReportedAsMissing() {
        if case .missing = store.loadConfig(now: now) {} else { XCTFail("expected missing") }
        if case .missing = store.loadState(now: now) {} else { XCTFail("expected missing") }
        if case .missing = store.loadManifest(now: now) {} else { XCTFail("expected missing") }
    }

    func testUnreadableFileIsSetAsideNotOverwritten() throws {
        try Data("{ not json".utf8).write(to: store.configURL)
        if case .unreadable = store.loadConfig(now: now) {} else { XCTFail("expected unreadable") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.configURL.path))
        let aside = store.home.appendingPathComponent("config.json.unreadable-\(Int(now))")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{ not json")
    }

    func testFileFromANewerSchemaIsNotInterpreted() throws {
        var config = Config(manualZone: "Asia/Tokyo")
        config.schemaVersion = Config.currentSchema + 1
        try store.saveConfig(config)
        if case .unreadable = store.loadConfig(now: now) {} else { XCTFail("expected unreadable") }

        var persisted = PersistedState()
        persisted.schemaVersion = PersistedState.currentSchema + 1
        try StateCoding.encode(persisted).write(to: store.stateURL)
        if case .unreadable = store.loadState(now: now) {} else { XCTFail("expected unreadable") }
    }

    func testASymlinkIsNeverFollowed() throws {
        let outside = root.appendingPathComponent("outside.json")
        try StateCoding.encode(Config(manualZone: "Asia/Tokyo")).write(to: outside)
        XCTAssertEqual(symlink(outside.path, store.configURL.path), 0)
        if case .unreadable = store.loadConfig(now: now) {} else { XCTFail("a symlinked config must not be read") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "the link target is untouched")
    }

    func testAtomicWriteLeavesNoTemporaryFiles() throws {
        try store.saveConfig(Config(manualZone: "Asia/Tokyo"))
        try store.saveConfig(Config(manualZone: "Asia/Seoul"))
        let names = try FileManager.default.contentsOfDirectory(atPath: store.home.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".tmp") }, "\(names)")
    }

    func testLockIsExclusiveBetweenTwoStores() {
        let other = Store(home: store.home)
        XCTAssertTrue(store.acquireLock())
        XCTAssertTrue(store.acquireLock(), "taking it twice is harmless")
        XCTAssertTrue(store.holdsLock)
        XCTAssertFalse(other.acquireLock())
        store.releaseLock()
        XCTAssertFalse(store.holdsLock)
        XCTAssertTrue(other.acquireLock())
        other.releaseLock()
    }

    func testLockSaysWhoHoldsItAndCanBeWaitedFor() {
        let other = Store(home: store.home)
        XCTAssertFalse(store.isLocked())
        XCTAssertTrue(other.acquireLock(role: .restore))
        XCTAssertTrue(store.isLocked())
        XCTAssertEqual(store.lockHolder()?.role, .restore)
        XCTAssertEqual(store.lockHolder()?.pid, getpid())

        // A start that meets a momentary holder waits instead of giving up.
        var naps = 0
        let got = store.acquireLock(role: .app, waitingUpTo: 2, sleep: { _ in
            naps += 1
            if naps == 3 { other.releaseLock() }
        })
        XCTAssertTrue(got)
        XCTAssertEqual(naps, 3)
        XCTAssertEqual(other.lockHolder()?.role, .app)

        naps = 0
        XCTAssertFalse(other.acquireLock(role: .app, waitingUpTo: 0.5, sleep: { _ in naps += 1 }))
        XCTAssertGreaterThanOrEqual(naps, 5)
    }

    // MARK: Starting as the app

    /// Starts `starter` as the app would, as process `pid`, with the given processes alive.
    private func start(_ starter: Store, _ origin: Store.StartOrigin, as pid: Int32, alive: Set<Int32> = [],
                       nap: @escaping (Int) -> Void = { _ in }) -> (outcome: Store.StartOutcome, naps: Int) {
        var naps = 0
        let outcome = starter.beginAppStart(origin: origin, now: { self.now }, pid: pid, isAlive: { alive.contains($0) }, sleep: { _ in
            naps += 1
            nap(naps)
        })
        return (outcome, naps)
    }

    /// What somebody else left in the lock file.
    private func plantNote(_ text: String) throws {
        try Data(text.utf8).write(to: store.lockURL)
    }

    func testAPlainStartRunsWithAnEmptyInbox() {
        let result = start(store, .plain, as: 5000)
        XCTAssertEqual(result.outcome, .run)
        XCTAssertEqual(result.naps, 0)
        XCTAssertTrue(store.holdsLock)
        XCTAssertEqual(store.lockHolder()?.role, .app)
        XCTAssertEqual(store.lockHolder()?.pid, 5000)
    }

    func testAnInstanceStartedForAWaitingRequestRuns() throws {
        let waiting = request()
        try store.submit(waiting)
        XCTAssertEqual(start(store, .commandLine, as: 5000).outcome, .run)
        XCTAssertTrue(store.holdsLock)
        XCTAssertEqual(store.takeRequests(now: now).requests, [waiting], "the request is still there for the app to answer")
    }

    func testALateInstanceLeavesWhenNothingIsWaiting() throws {
        // Started for a command that another instance has answered since, or that gave up
        // waiting. The lock is free; the note is what the last app left behind.
        try plantNote("app 4242\n")
        let result = start(store, .commandLine, as: 5000)
        XCTAssertEqual(result.outcome, .nothingToAnswer)
        XCTAssertEqual(result.naps, 0)
        XCTAssertFalse(store.holdsLock)
        XCTAssertFalse(Store(home: store.home).isLocked(), "the state directory is left free")
    }

    func testAnInstanceLeftFromADoubleStartDoesNotOutliveAQuit() throws {
        // Two instances were started for one command. The first takes the lock and the request,
        // and quits a second later, well inside the time the other one used to wait.
        try store.submit(request())
        let first = Store(home: store.home)
        XCTAssertEqual(start(first, .commandLine, as: 4242).outcome, .run)
        XCTAssertEqual(first.takeRequests(now: now).requests.count, 1)
        let second = start(store, .commandLine, as: 5000, alive: [4242], nap: { naps in
            if naps == 10 { first.releaseLock() }
        })
        XCTAssertEqual(second.outcome, .appAlreadyRuns(pid: 4242))
        XCTAssertFalse(store.holdsLock)
        first.releaseLock()
        XCTAssertFalse(Store(home: store.home).isLocked(), "nobody is left holding the state directory")
    }

    func testAnInstanceThatOutwaitsAQuittingAppLeavesWhenNothingIsWaiting() {
        // The same, but the note cannot be believed (the process it names is gone), so the
        // second instance waits and does get the lock. It still has nothing to answer.
        let first = Store(home: store.home)
        XCTAssertEqual(start(first, .plain, as: 4242).outcome, .run)
        let second = start(store, .commandLine, as: 5000, alive: [], nap: { naps in
            if naps == 10 { first.releaseLock() }
        })
        XCTAssertEqual(second.outcome, .nothingToAnswer)
        XCTAssertEqual(second.naps, 10)
        XCTAssertFalse(store.holdsLock)
        XCTAssertFalse(Store(home: store.home).isLocked())
    }

    func testAStartLeavesAtOnceWhenALiveAppHoldsTheLock() {
        let running = Store(home: store.home)
        XCTAssertEqual(start(running, .plain, as: 4242).outcome, .run)
        for origin in [Store.StartOrigin.plain, .commandLine] {
            let result = start(store, origin, as: 5000, alive: [4242])
            XCTAssertEqual(result.outcome, .appAlreadyRuns(pid: 4242))
            XCTAssertEqual(result.naps, 1, "two looks, a tenth of a second apart")
            XCTAssertFalse(store.holdsLock)
        }
        XCTAssertTrue(running.holdsLock)
    }

    func testAStartWaitsOutAMomentaryHolder() throws {
        // A command line that only looks whether the app runs holds the lock for an instant
        // and writes nothing: the note is whatever was there before.
        for note in ["", "garbage", "app 4242\n", "app 5000\n", "restore 4242\n"] {
            let holder = Store(home: store.home)
            XCTAssertTrue(holder.acquireLock())
            try plantNote(note)
            let result = start(store, .plain, as: 5000, alive: [5000], nap: { naps in
                if naps == 3 { holder.releaseLock() }
            })
            XCTAssertEqual(result.outcome, .run, "note: \(note)")
            XCTAssertEqual(result.naps, 3, "note: \(note)")
            store.releaseLock()
        }
    }

    func testOneLookAtALiveAppIsNotEnough() throws {
        // The note still names an app that is alive, but the holder is somebody momentary:
        // by the second look the note has changed.
        let holder = Store(home: store.home)
        XCTAssertTrue(holder.acquireLock())
        try plantNote("app 4242\n")
        let result = start(store, .plain, as: 5000, alive: [4242], nap: { naps in
            if naps == 1 { try? self.plantNote("restore 7\n") }
            if naps == 3 { holder.releaseLock() }
        })
        XCTAssertEqual(result.outcome, .run)
        XCTAssertEqual(result.naps, 3)
    }

    func testAFreeLockIsTakenWhateverTheNoteSays() throws {
        try plantNote("app 4242\n")
        let result = start(store, .plain, as: 5000, alive: [4242])
        XCTAssertEqual(result.outcome, .run)
        XCTAssertEqual(result.naps, 0)
        XCTAssertEqual(store.lockHolder()?.pid, 5000)
    }

    func testAStartWaitsLongerForARestoreThatIsUnderWay() {
        // The command line restores while the app is not running, and that can take a while.
        let restoring = Store(home: store.home)
        XCTAssertTrue(restoring.acquireLock(role: .restore))
        let me = getpid()
        var result = start(store, .plain, as: 5000, alive: [me], nap: { naps in
            if naps == 100 { restoring.releaseLock() }
        })
        XCTAssertEqual(result.outcome, .run)
        XCTAssertEqual(result.naps, 100)
        store.releaseLock()

        XCTAssertTrue(restoring.acquireLock(role: .restore))
        result = start(store, .plain, as: 5000, alive: [me])
        XCTAssertEqual(result.outcome, .lockBusy)
        XCTAssertEqual(result.naps, 300, "thirty seconds, and no longer")
    }

    func testAStartGivesUpOnAHolderThatNeverLetsGo() throws {
        let holder = Store(home: store.home)
        XCTAssertTrue(holder.acquireLock())
        try plantNote("")
        let result = start(store, .commandLine, as: 5000)
        XCTAssertEqual(result.outcome, .lockBusy)
        XCTAssertEqual(result.naps, 30, "three seconds")
        XCTAssertFalse(store.holdsLock)
    }

    func testPendingRequestsAreSeenWithoutBeingTaken() throws {
        XCTAssertFalse(store.hasPendingRequest(now: now))
        try Data("{".utf8).write(to: store.inboxURL.appendingPathComponent(".\(UUID().uuidString).tmp"))
        try Data("junk".utf8).write(to: store.inboxURL.appendingPathComponent("notes.txt"))
        try Data("{}".utf8).write(to: store.inboxURL.appendingPathComponent("\(UUID().uuidString).json"))
        XCTAssertFalse(store.hasPendingRequest(now: now), "nothing in there is a request the app would take")

        let stale = request(at: now - 61)
        try store.submit(stale)
        XCTAssertFalse(store.hasPendingRequest(now: now), "whoever sent it has stopped waiting")

        let waiting = request()
        try store.submit(waiting)
        XCTAssertTrue(store.hasPendingRequest(now: now))
        XCTAssertTrue(store.hasPendingRequest(now: now), "looking does not take it")
        store.withdraw(id: waiting.id)
        XCTAssertFalse(store.hasPendingRequest(now: now))
    }

    func testAFifoPlantedAsAFileIsRefusedWithoutBlocking() throws {
        XCTAssertEqual(mkfifo(store.configURL.path, 0o600), 0)
        if case .unreadable = store.loadConfig(now: now) {} else { XCTFail("a FIFO is not a configuration file") }
        let id = UUID().uuidString
        XCTAssertEqual(mkfifo(store.inboxURL.appendingPathComponent(id + ".json").path, 0o600), 0)
        let taken = store.takeRequests(now: now)
        XCTAssertTrue(taken.requests.isEmpty)
        XCTAssertEqual(taken.rejected.map(\.id), [id], "whoever waits under that id can still be told")
    }

    func testRequestRoundTrip() throws {
        let first = request(.setEnabled(false), at: now - 2)
        let second = request(.open(app: "com.google.Chrome", urls: ["https://example.com/"], restart: true), at: now - 1)
        try store.submit(second)
        try store.submit(first)
        XCTAssertEqual(mode(store.inboxURL.appendingPathComponent(first.id + ".json")), 0o600)
        let taken = store.takeRequests(now: now)
        XCTAssertEqual(taken.requests, [first, second], "oldest first")
        XCTAssertTrue(taken.rejected.isEmpty)
        XCTAssertTrue(store.takeRequests(now: now).requests.isEmpty, "a request is taken once")

        XCTAssertNil(store.takeResponse(id: first.id))
        try store.respond(CLIResponse(id: first.id, exitCode: CLIExit.ok, output: "done"))
        XCTAssertEqual(store.takeResponse(id: first.id), CLIResponse(id: first.id, exitCode: 0, output: "done"))
        XCTAssertNil(store.takeResponse(id: first.id), "an answer is collected once")
    }

    func testJunkInTheInboxIsRemovedAndNeverInterpreted() throws {
        let inbox = store.inboxURL
        try Data("hello".utf8).write(to: inbox.appendingPathComponent("notes.txt"))
        try Data("{}".utf8).write(to: inbox.appendingPathComponent("x.json"))
        let big = UUID().uuidString
        try Data(repeating: 0x20, count: CLIProtocol.maxRequestBytes + 1).write(to: inbox.appendingPathComponent(big + ".json"))
        let malformed = UUID().uuidString
        try Data("{\"id\":1}".utf8).write(to: inbox.appendingPathComponent(malformed + ".json"))
        // The id inside must be the one in the file name.
        let other = request()
        try CLIProtocol.encode(other).write(to: inbox.appendingPathComponent(UUID().uuidString + ".json"))
        // A link to a valid request elsewhere is not a request.
        let real = request()
        let elsewhere = root.appendingPathComponent("elsewhere.json")
        try CLIProtocol.encode(real).write(to: elsewhere)
        XCTAssertEqual(symlink(elsewhere.path, inbox.appendingPathComponent(real.id + ".json").path), 0)
        // A directory with a request-like name.
        try FileManager.default.createDirectory(at: inbox.appendingPathComponent(UUID().uuidString + ".json"), withIntermediateDirectories: false)

        let good = request()
        try store.submit(good)

        let taken = store.takeRequests(now: now)
        XCTAssertEqual(taken.requests, [good])
        XCTAssertEqual(taken.rejected.count, 7, "\(taken.rejected)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: inbox.path)
        XCTAssertEqual(left.count, 1, "only the directory, which unlink cannot remove, may remain: \(left)")
    }

    func testStaleRequestIsDropped() throws {
        let old = request(at: now - 61)
        try store.submit(old)
        let taken = store.takeRequests(now: now)
        XCTAssertTrue(taken.requests.isEmpty)
        XCTAssertEqual(taken.rejected.map(\.reason), ["stale"])
    }

    func testAWritersFreshTemporaryFileIsLeftAlone() throws {
        let partial = store.inboxURL.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data("{".utf8).write(to: partial)
        _ = store.takeRequests(now: Date().timeIntervalSince1970)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        // Once it is older than any request may be, it is garbage.
        _ = store.takeRequests(now: Date().timeIntervalSince1970 + 3600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    func testResponseIdsAreValidated() {
        XCTAssertThrowsError(try store.respond(CLIResponse(id: "../../evil", exitCode: 0, output: "")))
        XCTAssertNil(store.takeResponse(id: "../../evil"))
        store.withdraw(id: "../../evil")
    }

    func testWithdrawAndSweep() throws {
        let pending = request()
        try store.submit(pending)
        store.withdraw(id: pending.id)
        XCTAssertTrue(store.takeRequests(now: now).requests.isEmpty)

        let id = UUID().uuidString
        try store.respond(CLIResponse(id: id, exitCode: 0, output: "late"))
        store.sweepOutbox(now: Date().timeIntervalSince1970 + 10)
        XCTAssertNotNil(FileManager.default.contents(atPath: store.outboxURL.appendingPathComponent(id + ".json").path))
        store.sweepOutbox(now: Date().timeIntervalSince1970 + 1000)
        XCTAssertNil(store.takeResponse(id: id))
    }
}
