import XCTest
@testable import ZCCore

/// Security review of 0.4.1, lens "Login Items, launchd and the update path": what a Mac that goes
/// back to 0.4.0 (an update rolled back, the 0.4.0 install command run by hand) and then forward to
/// 0.4.1 again keeps of what 0.4.1 recorded, and how a record of a later version's fix survives
/// 0.4.1.
final class Review041SecLaunchTests: XCTestCase {

    // MARK: - 0.4.0's agent state codec, as released (55b8814, Sources/ZCCore/AgentFixes.swift)

    /// `AgentFixState` exactly as 0.4.0 decodes and encodes it: three keys, nothing else kept.
    private struct AgentFixState040: Codable {
        var record = FixRecord()
        var regionCountry: String?
        var status: [FixID: FixStatus] = [:]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            record = (try? container.decodeIfPresent(FixRecord.self, forKey: .record)) ?? FixRecord()
            record.entries.removeAll { if case .cityKey = $0.target { return true } else { return false } }
            regionCountry = (try? container.decodeIfPresent(String.self, forKey: .regionCountry)).flatMap { FixPlan.countryCode($0) }
            var statuses: [FixID: FixStatus] = [:]
            if let names = try? container.decodeIfPresent([String: String].self, forKey: .status) {
                for (name, value) in names {
                    guard let fix = FixID(rawValue: name), AgentFixes.fixes.contains(fix), let state = FixStatus(rawValue: value) else { continue }
                    statuses[fix] = state
                }
            }
            status = statuses
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(record, forKey: .record)
            try container.encodeIfPresent(regionCountry, forKey: .regionCountry)
            try container.encode(Dictionary(uniqueKeysWithValues: status.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: .status)
        }

        private enum CodingKeys: String, CodingKey {
            case record, regionCountry, status
        }
    }

    private let home = ["zh-Hans-CN", "en-CN", "en"]

    private func facts(region: String, languages: [String]) -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    /// 0.4.1 has set the region format and the preferred languages for the exit's country.
    private func stateAfter041() -> AgentFixState {
        var state = AgentFixState()
        let now = facts(region: "zh-Hans_CN", languages: home)
        let steps = AgentFixes.plan(facts: now, state: state, exitCountry: "JP")
        XCTAssertEqual(Set(steps.map(\.target)), [.regionFormat, .preferredLanguages])
        state.recordBeforeWrite(steps, at: 100)
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        XCTAssertEqual(state.languagesCountry, "JP")
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(home))
        return state
    }

    /// One run of a 0.4.0 agent over agent.json's fixes: read, then written back (it saves its
    /// state at every step). Through the state directory as 0.4.1 writes it (adapted with the fix,
    /// which keeps the languages in a file of their own that 0.4.0 neither reads nor writes): 0.4.1
    /// saves, 0.4.0 rewrites agent.json's `fixes` with its own codec, 0.4.1 loads again.
    private func throughAgent040(_ state: AgentFixState) throws -> AgentFixState {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-sec040-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = Store(home: home)
        try store.prepare()
        var whole = AgentState()
        whole.fixes = state
        try store.saveAgentState(whole)
        let file = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: store.agentStateURL)) as? [String: Any])
        let written041 = try JSONSerialization.data(withJSONObject: file["fixes"] ?? [:])
        let read040 = try JSONDecoder().decode(AgentFixState040.self, from: written041)
        let written040 = try JSONEncoder().encode(read040)
        var rewritten = file
        rewritten["fixes"] = try JSONSerialization.jsonObject(with: written040)
        try JSONSerialization.data(withJSONObject: rewritten).write(to: store.agentStateURL)
        return store.loadAgentState(now: 300).fixes
    }

    // MARK: - Finding: the preferred languages' original does not survive a 0.4.0 agent

    /// 0.4.1 keeps the languages' original under keys of its own (`languages`, `languagesCountry`)
    /// so that a 0.4.0 agent "ignores a key it does not know" (AgentFixes.swift, top comment). It
    /// ignores it on reading, and drops it on writing: 0.4.0 encodes `record`, `regionCountry` and
    /// `status` and nothing else. Back on 0.4.1, nothing is on record for the languages.
    func testThePreferredLanguagesOriginalSurvivesA040AgentRewritingTheState() throws {
        let back = try throughAgent040(stateAfter041())
        XCTAssertEqual(back.languages.entry(for: .preferredLanguages)?.original, .list(home),
                       "the user's own preferred languages (with the home region) are no longer on record")
        XCTAssertEqual(back.languagesCountry, "JP")
    }

    /// What it costs the user: after 0.4.0 ran once and the Mac came forward to 0.4.1 again (0.4.0's
    /// auto-updater offers 0.4.1 again), the restore that the uninstaller asks for never puts the
    /// home region back into the preferred languages: 0.4.1 records its own rewritten list as the
    /// "original" (or nothing, when the country is the same), and the restore has nothing to do.
    func testAfterA040RunTheUninstallersRestoreStillPutsTheUsersLanguagesBack() throws {
        var state = try throughAgent040(stateAfter041())
        // 0.4.1 again, the exit still in Japan: what it finds is what it wrote before.
        let ours = FixPlan.preferredLanguages(home, country: "JP")
        let now = facts(region: "zh-Hans_JP", languages: ours)
        let steps = AgentFixes.plan(facts: now, state: state, exitCountry: "JP")
        state.recordBeforeWrite(steps, at: 200)
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        // The uninstaller's restore.
        let restore = AgentFixes.restore(state, facts: now)
        let languagesBack = restore.steps.first { $0.target == .preferredLanguages }
        XCTAssertEqual(languagesBack?.value, .list(home),
                       "the preferred languages stay on the exit's region for good: the original is lost")
    }

    // MARK: - Finding: a later version's entry of a target 0.4.1 knows is doubled, or loses fields

    /// A later version records the region format with a value kind 0.4.1 cannot read: kept as an
    /// unknown entry, as `FixRecord` promises. 0.4.1 then records the same target again (another
    /// exit country) with what it reads now as the "original" (the later version's value), and
    /// writes its entry first. The file holds two entries for one target; the later version reads
    /// both and takes the first (`entry(for:)`), which is 0.4.1's: its restore puts back its own
    /// change, not the user's format.
    func testAnEntryOfALaterVersionAndOneOf041ForTheSameTargetAreNotBothKept() throws {
        let later = #"{"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"localeV2":{"_0":"zh_CN@rg=cnzzzz"}},"ours":{"localeV2":{"_0":"zh_DE"}},"recordedAt":100}]}"#
        var record = try JSONDecoder().decode(FixRecord.self, from: Data(later.utf8))
        XCTAssertEqual(record.entries.count, 0)
        XCTAssertEqual(record.unknownEntries.count, 1)
        // 0.4.1, exit now in Japan, reads the format the later version left ("zh_DE").
        record.record([FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_DE"), value: .text("zh_JP"))], at: 200)
        let written = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(record)) as? [String: Any]
        let entries = written?["entries"] as? [[String: Any]] ?? []
        let regionEntries = entries.filter { ($0["target"] as? [String: Any])?["regionFormat"] != nil }
        XCTAssertEqual(regionEntries.count, 1, "two entries for the region format in one record")
        // Whichever one stays, it must be the one holding the user's original, i.e. the later
        // version's, which comes first in what a later version reads.
        let first = regionEntries.first?["original"] as? [String: Any]
        XCTAssertNotNil(first?["localeV2"], "the first region-format entry is 0.4.1's, whose original is the later version's change")
    }

    /// A field a later version adds to an entry of a target 0.4.1 knows: the entry reads as 0.4.1's
    /// own and the field is gone at the next write, against UnknownKeys.swift's "never dropped".
    func testAFieldALaterVersionAddedToAKnownEntryIsWrittenBack() throws {
        let later = #"{"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"text":{"_0":"zh_CN"}},"ours":{"text":{"_0":"zh_JP"}},"recordedAt":100,"calendar":"chinese"}]}"#
        let record = try JSONDecoder().decode(FixRecord.self, from: Data(later.utf8))
        let written = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertTrue(written.contains("calendar"), "a later version's field of a known entry is dropped")
    }
}
