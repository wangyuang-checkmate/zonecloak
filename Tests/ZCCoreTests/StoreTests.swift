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
