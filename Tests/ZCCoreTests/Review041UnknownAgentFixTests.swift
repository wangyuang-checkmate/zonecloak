import XCTest
@testable import ZCCore

/// Adversarial review of 0.4.1 H: the agent's state file keeps what a later version wrote. The
/// agent's own originals (the region format, and in 0.4.1 G the language list with it) live in
/// `fixes.record`: a later version's agent fix recorded there must not cost this version the
/// originals it knows, nor be dropped itself.
final class Review041UnknownAgentFixTests: XCTestCase {

    /// agent.json as this version writes it, with the region format's original on record, and then
    /// with an entry of a fix a later version added next to it.
    private func laterAgentState(withLaterFix: Bool = true) throws -> Data {
        var state = AgentState()
        state.fixes.record.entries = [FixRecordEntry(fix: .regionFollowsExit, target: .regionFormat, original: .text("en_US"),
                                                     ours: .text("ja_JP"), recordedAt: 10)]
        state.fixes.status = [.regionFollowsExit: .applied]
        state.fixes.regionCountry = "JP"
        let data = try StateCoding.encode(state)
        guard withLaterFix else { return data }
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var fixes = try XCTUnwrap(object["fixes"] as? [String: Any])
        var record = try XCTUnwrap(fixes["record"] as? [String: Any])
        var entries = try XCTUnwrap(record["entries"] as? [Any])
        entries.append([
            "fix": "dnsFollowsTunnel",
            "target": ["dnsServers": ["service": "Wi-Fi"]],
            "original": ["text": ["_0": "192.0.2.53"]],
            "ours": ["text": ["_0": "198.51.100.53"]],
            "recordedAt": 11,
        ] as [String: Any])
        record["entries"] = entries
        fixes["record"] = record
        var status = try XCTUnwrap(fixes["status"] as? [String: Any])
        status["dnsFollowsTunnel"] = "applied"
        fixes["status"] = status
        object["fixes"] = fixes
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    func testALaterVersionsAgentFixOnRecordDoesNotCostTheRegionFormatsOriginal() throws {
        // As this version writes it, the original reads back (the file is made right).
        let own = try StateCoding.decode(AgentState.self, from: try laterAgentState(withLaterFix: false))
        XCTAssertEqual(own.fixes.record.entry(for: .regionFormat)?.original, .text("en_US"))
        let state = try StateCoding.decode(AgentState.self, from: try laterAgentState())
        XCTAssertEqual(state.fixes.record.entry(for: .regionFormat)?.original, .text("en_US"),
                       "the original this version knows is still there to put back")
    }

    func testALaterVersionsAgentFixOnRecordIsWrittenBackAsRead() throws {
        let state = try StateCoding.decode(AgentState.self, from: try laterAgentState())
        let written = try StateCoding.encode(state)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        let fixes = try XCTUnwrap(object["fixes"] as? [String: Any])
        let entries = try XCTUnwrap((fixes["record"] as? [String: Any])?["entries"] as? [[String: Any]])
        XCTAssertTrue(entries.contains { $0["fix"] as? String == "dnsFollowsTunnel" }, "\(entries)")
        XCTAssertEqual((fixes["status"] as? [String: String])?["dnsFollowsTunnel"], "applied")
    }
}
