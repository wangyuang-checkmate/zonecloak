import XCTest
@testable import ZCCore

final class PersistenceTests: XCTestCase {

    private func sampleState() -> EngineState {
        var state = EngineState()
        let key = ProcKey(pid: 4242, start: 1_800_000_000.25)
        state.ledger[key] = LedgerEntry(tz: "Asia/Tokyo", args: ["--restore-last-session"], launchedAt: 1_800_000_001, warm: true)
        state.ledger[ProcKey(pid: 7, start: 1_799_999_000)] = LedgerEntry(tz: nil, launchedAt: 1_799_999_001)
        state.intents["com.google.Chrome"] = Intent(createdAt: 1_800_000_100, bundlePath: "/Applications/Google Chrome.app",
                                                    source: .manual, phase: .terminating(since: 1_800_000_100),
                                                    victims: [key], urls: ["https://example.com/"], args: ["--x"], wentWaiting: false)
        state.intents["com.microsoft.Word"] = Intent(createdAt: 1_800_000_050, bundlePath: "/Applications/Microsoft Word.app",
                                                     source: .auto, phase: .waitingQuit, victims: [], wentWaiting: true)
        state.epochs = [EpochEntry(time: 1, event: .sessionSet("Asia/Tokyo")), EpochEntry(time: 2, event: .sessionUnset),
                        EpochEntry(time: 3, event: .systemZone(from: "Asia/Shanghai", to: "Asia/Tokyo"))]
        state.verify[VerifyKey(bundleID: "com.apple.Safari", appVersion: "27.2", osBuild: "26A434", injection: .explicitEnv)] = .fail
        state.verify[VerifyKey(bundleID: "com.google.Chrome", appVersion: "158", osBuild: "26A434", injection: .systemZone)] = .pass
        state.guardState.autoStarts["com.google.Chrome"] = [10, 20]
        state.guardState.paused = ["org.mozilla.firefox"]
        state.guardState.warmPaused = ["com.google.Chrome"]
        state.guardState.warmQuickQuits["com.google.Chrome"] = 1
        state.syncedZone = "America/Los_Angeles"
        state.autoProven = ["com.google.Chrome|26A434"]
        state.autoDemoted = ["com.apple.Safari|26A434"]
        state.cleanShutdown = false
        // Volatile fields must not influence what is written.
        state.seen = [key]
        state.warmDue["x"] = 5
        state.nextOpID = 99
        return state
    }

    func testRoundTripKeepsEverythingPersisted() throws {
        let state = sampleState()
        let data = try StateCoding.encode(state.persisted)
        let decoded = try StateCoding.decode(PersistedState.self, from: data)
        XCTAssertEqual(decoded, state.persisted)
        let restored = try XCTUnwrap(EngineState(persisted: decoded))
        XCTAssertEqual(restored.ledger, state.ledger)
        XCTAssertEqual(restored.intents, state.intents)
        XCTAssertEqual(restored.epochs, state.epochs)
        XCTAssertEqual(restored.verify, state.verify)
        XCTAssertEqual(restored.guardState, state.guardState)
        XCTAssertEqual(restored.syncedZone, state.syncedZone)
        XCTAssertEqual(restored.autoProven, state.autoProven)
        XCTAssertEqual(restored.autoDemoted, state.autoDemoted)
        XCTAssertEqual(restored.cleanShutdown, false)
    }

    func testVolatileFieldsStartFresh() throws {
        let restored = try XCTUnwrap(EngineState(persisted: sampleState().persisted))
        XCTAssertTrue(restored.seen.isEmpty)
        XCTAssertTrue(restored.pendingLaunches.isEmpty)
        XCTAssertTrue(restored.warmDue.isEmpty)
        XCTAssertTrue(restored.firstEnumerationPending)
        XCTAssertEqual(restored.nextOpID, 1)
    }

    func testEncodingIsStable() throws {
        let first = try StateCoding.encode(sampleState().persisted)
        let second = try StateCoding.encode(sampleState().persisted)
        XCTAssertEqual(first, second)
        let text = String(decoding: first, as: UTF8.self)
        XCTAssertTrue(text.contains("\"schemaVersion\" : 1"))
        // No raw IP addresses or environment dumps belong in this file; spot-check the shape instead.
        XCTAssertTrue(text.contains("\"ledger\""))
    }

    func testNewerSchemaIsNotInterpreted() {
        var persisted = sampleState().persisted
        persisted.schemaVersion = PersistedState.currentSchema + 1
        XCTAssertNil(EngineState(persisted: persisted))
    }

    func testConfigRoundTrip() throws {
        var config = Config(manualZone: "Asia/Tokyo")
        config.carrier = .system
        config.homeZone = "Asia/Shanghai"
        config.syncEnabled = true
        config.liveFollow = ["com.apple.Notes"]
        config.rules["com.google.Chrome"] = Rule(mode: .follow, enforce: .auto, keepWarm: true)
        config.rules["com.apple.Calendar"] = Rule(mode: .real)
        config.rules["com.microsoft.Word"] = Rule(mode: .fixed("Europe/London"))
        config.timing.repairWindow = 3
        let data = try StateCoding.encode(config)
        XCTAssertEqual(try StateCoding.decode(Config.self, from: data), config)
    }

    func testEmptyStateRoundTrip() throws {
        let data = try StateCoding.encode(EngineState().persisted)
        let decoded = try StateCoding.decode(PersistedState.self, from: data)
        XCTAssertEqual(EngineState(persisted: decoded)?.persisted, EngineState().persisted)
    }

    // MARK: Files written by other versions

    func testAnOlderConfigWithoutNewerFieldsStillLoads() throws {
        let old = #"{"manualZone":"Asia/Tokyo","rules":{"com.google.Chrome":{"mode":"follow"},"com.apple.Notes":{"mode":"Europe/Berlin","enforce":"auto"}}}"#
        let config = try StateCoding.decode(Config.self, from: Data(old.utf8))
        XCTAssertEqual(config.manualZone, "Asia/Tokyo")
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.carrier, .none)
        XCTAssertFalse(config.startAtLogin)
        XCTAssertEqual(config.timing, Timing())
        XCTAssertEqual(config.rules["com.google.Chrome"], Rule(mode: .follow, enforce: .ask, keepWarm: false))
        XCTAssertEqual(config.rules["com.apple.Notes"], Rule(mode: .fixed("Europe/Berlin"), enforce: .auto))
    }

    func testAConfigWithUnknownFieldsFromANewerVersionStillLoads() throws {
        let newer = #"{"manualZone":"Asia/Tokyo","somethingNew":{"a":1},"timing":{"quitTimeout":5,"alsoNew":2}}"#
        let config = try StateCoding.decode(Config.self, from: Data(newer.utf8))
        XCTAssertEqual(config.timing.quitTimeout, 5)
        XCTAssertEqual(config.timing.reopenDelay, Timing().reopenDelay)
    }

    func testAConfigWithoutAZoneIsNotAccepted() {
        XCTAssertThrowsError(try StateCoding.decode(Config.self, from: Data("{}".utf8)))
    }

    func testRuleModesAreStoredAsPlainText() throws {
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules["a.b"] = Rule(mode: .follow)
        config.rules["c.d"] = Rule(mode: .real)
        config.rules["e.f"] = Rule(mode: .fixed("America/New_York"))
        let text = String(decoding: try StateCoding.encode(config), as: UTF8.self)
        XCTAssertTrue(text.contains("\"mode\" : \"follow\""), text)
        XCTAssertTrue(text.contains("\"mode\" : \"real\""))
        XCTAssertTrue(text.contains("\"mode\" : \"America\\/New_York\"") || text.contains("\"mode\" : \"America/New_York\""))
        XCTAssertEqual(try StateCoding.decode(Config.self, from: Data(text.utf8)), config)
    }

    func testAnOlderStateWithoutNewerFieldsStillLoads() throws {
        let persisted = try StateCoding.decode(PersistedState.self, from: Data(#"{"syncedZone":"Asia/Seoul","guardState":{}}"#.utf8))
        XCTAssertEqual(persisted.schemaVersion, PersistedState.currentSchema)
        XCTAssertEqual(persisted.syncedZone, "Asia/Seoul")
        XCTAssertTrue(persisted.cleanShutdown)
        XCTAssertNotNil(EngineState(persisted: persisted))
    }
}
