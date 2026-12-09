import XCTest
@testable import ZCCore

/// 0.4.1 (U15.1 H): what a later version wrote into the helper's originals, the helper's fix state
/// and the agent's state file survives this version reading and writing the file. Nothing of it is
/// interpreted; what this version knows reads and behaves as before.
final class UnknownKeysTests: XCTestCase {

    private func object(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? NSDictionary, file: file, line: line)
    }

    private func object(_ text: String) throws -> NSDictionary { try object(Data(text.utf8)) }

    /// Values of every JSON kind, nested, the way a later version might write them.
    private let laterOriginal = """
        {"value": {"Wi-Fi": ["192.0.2.53", "2001:db8::53"], "Ethernet": null}, "at": 1700000000.25,
         "count": 3, "big": 9007199254740993, "negative": -12, "on": true, "note": "x"}
        """

    // MARK: HelperOriginals

    func testTheHelpersOriginalsKeepWhatALaterVersionRecordedExactlyAsRead() throws {
        let text = """
            {"hostName": {"value": "Studio", "at": 10}, "ipv6Modes": {}, "dnsServers": \(laterOriginal), "laterFlag": false}
            """
        let originals = try StateCoding.decode(HelperOriginals.self, from: Data(text.utf8))
        XCTAssertEqual(originals.hostName, HelperOriginals.Entry(value: "Studio", at: 10))
        let written = try object(try StateCoding.encode(originals))
        XCTAssertEqual(written["dnsServers"] as? NSDictionary, try object(laterOriginal))
        XCTAssertEqual(written["laterFlag"] as? Bool, false)
        XCTAssertEqual(written["hostName"] as? NSDictionary, try object(#"{"value": "Studio", "at": 10}"#))
        // Read again by the later version: the same file as it wrote it.
        XCTAssertEqual(written, try object(text))
    }

    func testWhatALaterVersionRecordedOutlivesChangesToTheOriginalsThisVersionKnows() throws {
        var originals = try StateCoding.decode(HelperOriginals.self, from: Data(#"{"dnsServers": \#(laterOriginal)}"#.utf8))
        originals.keep(\.hostName, nil, at: 20)
        originals.keepIPv6Mode("Automatic", service: "Wi-Fi", at: 20)
        originals.forget(\.hostName)
        originals.forgetIPv6Mode(service: "Wi-Fi")
        let written = try object(try StateCoding.encode(originals))
        XCTAssertEqual(written["dnsServers"] as? NSDictionary, try object(laterOriginal))
    }

    func testOriginalsShapedBy040ReadAndWriteAsBefore() throws {
        let text = """
            {"zoneLink": {"value": "/var/db/timezone/zoneinfo/Asia/Tokyo", "at": 1}, "automaticZone": {"value": true, "at": 1},
             "cityKeys": {"value": "AQI=", "at": 1}, "locationServices": {"value": true, "at": 1},
             "ipv6Modes": {"Wi-Fi": {"value": "Automatic", "at": 1}}, "computerName": {"value": "Studio", "at": 1},
             "localHostName": {"value": "Studio", "at": 1}, "hostName": {"at": 1}, "regionFormat": {"value": "en_US", "at": 1},
             "ipconfigVerbose": {"value": false, "at": 1}}
            """
        let originals = try StateCoding.decode(HelperOriginals.self, from: Data(text.utf8))
        var expected = HelperOriginals()
        expected.zoneLink = .init(value: "/var/db/timezone/zoneinfo/Asia/Tokyo", at: 1)
        expected.automaticZone = .init(value: true, at: 1)
        expected.cityKeys = .init(value: Data([1, 2]), at: 1)
        expected.locationServices = .init(value: true, at: 1)
        expected.ipv6Modes = ["Wi-Fi": .init(value: "Automatic", at: 1)]
        expected.computerName = .init(value: "Studio", at: 1)
        expected.localHostName = .init(value: "Studio", at: 1)
        expected.hostName = .init(value: nil, at: 1)
        expected.regionFormat = .init(value: "en_US", at: 1)
        expected.ipconfigVerbose = .init(value: false, at: 1)
        XCTAssertEqual(originals, expected)
        // Written as 0.4.0 wrote it: nothing added.
        XCTAssertEqual(try StateCoding.encode(originals), try StateCoding.encode(expected))
        XCTAssertEqual(Set(try object(try StateCoding.encode(originals)).allKeys as? [String] ?? []),
                       ["zoneLink", "automaticZone", "cityKeys", "locationServices", "ipv6Modes", "computerName", "localHostName",
                        "hostName", "regionFormat", "ipconfigVerbose"])
    }

    func testTheHelpersRecordCarriesALaterOriginalThroughAReadAndAWrite() throws {
        var record = HelperRecord()
        record.originals.keep(\.computerName, "Studio", at: 5)
        let plain = try object(try record.encoded())
        let originals = (plain["originals"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
        originals?["dnsServers"] = try object(laterOriginal)
        let withLater = (plain.mutableCopy() as? NSMutableDictionary) ?? [:]
        withLater["originals"] = originals
        let file = try JSONSerialization.data(withJSONObject: withLater)
        var read = try HelperRecord.decode(file)
        XCTAssertEqual(read.schemaVersion, 2, "the record's schema stays what 0.4.0 reads")
        read.originals.forget(\.computerName)
        let written = try object(try read.encoded())
        XCTAssertEqual((written["originals"] as? NSDictionary)?["dnsServers"] as? NSDictionary, try object(laterOriginal))
        XCTAssertNil((written["originals"] as? NSDictionary)?["computerName"])
    }

    // MARK: HelperFixState

    func testTheHelpersFixStateKeepsFixesALaterVersionKnowsExactlyAsRead() throws {
        let text = """
            {"wanted": ["locationServicesOff", "dnsThroughTunnel", "genericComputerName"],
             "status": {"locationServicesOff": "applied", "dnsThroughTunnel": "applied", "genericComputerName": "pending"},
             "cityKeysReturned": false, "locationRestartOwed": false, "locationNeverTook": false,
             "dnsRestoreOwed": true, "dnsServersSeen": ["192.0.2.53"]}
            """
        let state = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        // What this version knows, as before: it never interprets the later fix.
        XCTAssertEqual(state.wanted, [.locationServicesOff, .genericComputerName])
        XCTAssertEqual(state.status, [.locationServicesOff: .applied, .genericComputerName: .pending])
        // The fixes of 0.4.5 are on the wire only when wanted (an agent of 0.4.4 decodes the report
        // strictly), and nothing here wants them.
        XCTAssertEqual(Set(state.report.keys), Set(HelperFixes.defaultFixes).subtracting(HelperFixes.onWireOnlyWhenWanted))
        let written = try object(try JSONEncoder().encode(state))
        XCTAssertEqual(written["wanted"] as? [String], ["locationServicesOff", "genericComputerName", "dnsThroughTunnel"])
        XCTAssertEqual((written["status"] as? NSDictionary)?["dnsThroughTunnel"] as? String, "applied")
        XCTAssertEqual(written["dnsRestoreOwed"] as? Bool, true)
        XCTAssertEqual(written["dnsServersSeen"] as? [String], ["192.0.2.53"])
    }

    func testALaterFixOutlivesAChangeOfTheFixesThisVersionKnows() throws {
        let text = """
            {"wanted": ["dnsThroughTunnel", "ipv6OffOnPhysical"], "status": {"dnsThroughTunnel": "applied", "ipv6OffOnPhysical": "applied"}}
            """
        var state = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        // A restore here wants none of the fixes it knows; the later one is not its to take back.
        state.setWanted([])
        XCTAssertEqual(state.wanted, [])
        XCTAssertEqual(state.status, [:])
        let written = try object(try JSONEncoder().encode(state))
        XCTAssertEqual(written["wanted"] as? [String], ["dnsThroughTunnel"])
        XCTAssertEqual(written["status"] as? NSDictionary, ["dnsThroughTunnel": "applied"])
    }

    func testAFixStateShapedBy040ReadsAndWritesAsBefore() throws {
        var expected = HelperFixState.initial
        expected.status = [.locationServicesOff: .applied, .ipv6OffOnPhysical: .cannotOnThisMac]
        expected.locationWrittenAt = 12
        expected.cityKeysReturned = true
        let file = try JSONEncoder().encode(expected)
        let read = try JSONDecoder().decode(HelperFixState.self, from: file)
        XCTAssertEqual(read, expected)
        XCTAssertEqual(try object(try JSONEncoder().encode(read)), try object(file))
        // A status of a fix that is not wanted is dropped, as before.
        let stray = try JSONDecoder().decode(HelperFixState.self, from: Data(#"{"wanted": [], "status": {"ipv6OffOnPhysical": "applied"}}"#.utf8))
        XCTAssertEqual(stray.status, [:])
        XCTAssertEqual((try object(try JSONEncoder().encode(stray)))["status"] as? NSDictionary, [:])
    }

    // MARK: The agent's state file

    func testTheAgentsStateFileKeepsWhatALaterVersionWroteExactlyAsRead() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-unknown-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = Store(home: home)
        try store.prepare()
        var state = AgentState()
        state.migrationNotes = [.chosenZoneReplaced]
        try store.saveAgentState(state)
        let saved = try object(try Data(contentsOf: store.agentStateURL))
        let withLater = (saved.mutableCopy() as? NSMutableDictionary) ?? [:]
        withLater["dnsFix"] = try object(laterOriginal)
        withLater["laterList"] = [1, 2.5, "three", NSNull()]
        try JSONSerialization.data(withJSONObject: withLater).write(to: store.agentStateURL)
        var read = store.loadAgentState(now: 100)
        XCTAssertEqual(read.migrationNotes, [.chosenZoneReplaced], "what this version knows reads as before")
        read.migrationNotes = []
        try store.saveAgentState(read)
        let written = try object(try Data(contentsOf: store.agentStateURL))
        XCTAssertEqual(written["dnsFix"] as? NSDictionary, try object(laterOriginal))
        XCTAssertEqual(written["laterList"] as? NSArray, [1, 2.5, "three", NSNull()])
        XCTAssertEqual(written["migrationNotes"] as? NSArray, [])
    }

    func testAnAgentStateShapedBy040ReadsAndWritesAsBefore() throws {
        var state = AgentState()
        state.migrationNotes = [.chosenZoneReplaced]
        state.zoneChangedAt = 7
        state.acceptedZoneDigest = AgentState.digest("Asia/Tokyo")
        let file = try StateCoding.encode(state)
        let read = try StateCoding.decode(AgentState.self, from: file)
        XCTAssertEqual(read, state)
        XCTAssertEqual(try StateCoding.encode(read), file, "written byte for byte as 0.4.0 wrote it")
    }

    func testTheAgentsProtectionAndAutomationPartsKeepWhatALaterVersionWroteExactlyAsRead() throws {
        var state = AgentState()
        state.protection.enabled = true
        state.automation = AutomationSettings(notifications: false, restartApps: true)
        let file = try StateCoding.encode(state)
        let withLater = (try object(file).mutableCopy() as? NSMutableDictionary) ?? [:]
        let protection = ((withLater["protection"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? [:]
        protection["laterGuard"] = try object(laterOriginal)
        withLater["protection"] = protection
        let automation = ((withLater["automation"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? [:]
        automation["laterSwitch"] = false
        withLater["automation"] = automation
        var read = try StateCoding.decode(AgentState.self, from: try JSONSerialization.data(withJSONObject: withLater))
        XCTAssertEqual(read.protection.enabled, true)
        XCTAssertEqual(read.automation.notifications, false)
        read.automation.restartApps = false
        let written = try object(try StateCoding.encode(read))
        XCTAssertEqual((written["protection"] as? NSDictionary)?["laterGuard"] as? NSDictionary, try object(laterOriginal))
        XCTAssertEqual((written["automation"] as? NSDictionary)?["laterSwitch"] as? Bool, false)
        XCTAssertEqual((written["automation"] as? NSDictionary)?["restartApps"] as? Bool, false)
    }

    /// The uninstaller's restore took back every fix this version knows and starts its fix state
    /// afresh: what a later version recorded (its fix's original, its status, its fields) stays.
    func testStartingTheAgentsFixesAfreshKeepsWhatALaterVersionRecorded() throws {
        var state = AgentFixState()
        state.record.entries = [FixRecordEntry(fix: .regionFollowsExit, target: .regionFormat, original: .text("en_US"),
                                               ours: .text("ja_JP"), recordedAt: 10)]
        state.status = [.regionFollowsExit: .applied]
        state.regionCountry = "JP"
        let withLater = (try object(try StateCoding.encode(state)).mutableCopy() as? NSMutableDictionary) ?? [:]
        let record = ((withLater["record"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? [:]
        let later: NSDictionary = ["fix": "dnsFollowsTunnel", "target": ["dnsServers": ["service": "Wi-Fi"]],
                                   "original": ["text": ["_0": "192.0.2.53"]], "ours": ["text": ["_0": "198.51.100.53"]],
                                   "recordedAt": 11]
        record["entries"] = ((record["entries"] as? NSArray) ?? []).adding(later)
        record["laterNote"] = "kept"
        withLater["record"] = record
        let status = ((withLater["status"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? [:]
        status["dnsFollowsTunnel"] = "applied"
        withLater["status"] = status
        withLater["laterField"] = 3
        let read = try StateCoding.decode(AgentFixState.self, from: try JSONSerialization.data(withJSONObject: withLater))
        XCTAssertEqual(read.record.entries.count, 1)
        XCTAssertEqual(read.record.entry(for: .regionFormat)?.original, .text("en_US"))
        XCTAssertEqual(AgentFixes.restore(read, facts: FixFacts(uplinkHasIPv4: true, regionFormat: "ja_JP")).steps.map(\.target),
                       [.regionFormat], "a later version's fix is never taken back by this one")

        var afresh = read
        afresh.record.forget([.regionFormat])
        afresh = afresh.afreshKeepingLaterVersions
        XCTAssertNil(afresh.regionCountry)
        XCTAssertTrue(afresh.status.isEmpty)
        XCTAssertTrue(afresh.record.entries.isEmpty)
        let written = try object(try StateCoding.encode(afresh))
        XCTAssertEqual((written["record"] as? NSDictionary)?["entries"] as? NSArray, [later])
        XCTAssertEqual((written["record"] as? NSDictionary)?["laterNote"] as? String, "kept")
        XCTAssertEqual(written["status"] as? NSDictionary, ["dnsFollowsTunnel": "applied"])
        XCTAssertEqual(written["laterField"] as? Int, 3)
    }

    func testAnAgentFixStateShapedBy040ReadsAndWritesAsBefore() throws {
        var state = AgentFixState()
        state.record.entries = [FixRecordEntry(fix: .regionFollowsExit, target: .regionFormat, original: .text("en_US"),
                                               ours: .text("ja_JP"), recordedAt: 10)]
        state.status = [.regionFollowsExit: .applied, .cityKeysRemoved: .cannotOnThisMac]
        state.regionCountry = "JP"
        let file = try StateCoding.encode(state)
        let read = try StateCoding.decode(AgentFixState.self, from: file)
        XCTAssertEqual(read, state)
        XCTAssertEqual(try StateCoding.encode(read), file)
        XCTAssertEqual(try object(file), try object("""
            {"record": {"entries": [{"fix": "regionFollowsExit", "target": {"regionFormat": {}}, "original": {"text": {"_0": "en_US"}},
             "ours": {"text": {"_0": "ja_JP"}}, "recordedAt": 10}]}, "regionCountry": "JP",
             "status": {"regionFollowsExit": "applied", "cityKeysRemoved": "cannotOnThisMac"}}
            """), "the shape 0.4.0 wrote")
    }

    // MARK: JSONValue

    func testEveryKindOfJSONValueRoundTrips() throws {
        let text = #"{"a": [null, true, false, 0, -1, 18446744073709551615, 1.5, "s", {"b": []}], "c": {}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: try JSONEncoder().encode(value)), value)
        XCTAssertEqual(try object(try JSONEncoder().encode(value)), try object(text))
        guard case .object(let fields) = value, case .array(let items)? = fields["a"] else { return XCTFail("\(value)") }
        XCTAssertEqual(items[3], .int(0))
        XCTAssertEqual(items[5], .uint(UInt64.max))
        XCTAssertEqual(items[6], .double(1.5))
        XCTAssertEqual(items[1], .bool(true))
    }
}
