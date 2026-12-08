import XCTest
@testable import ZCCore

/// The fixes for the 0.4.1 security review (Review041SecLaunchTests, Review041SecPrivacyTests):
/// the languages' record in a file of its own, the rebase of their original, the script table,
/// a later version's entries in a record, and the update gate's word of a helper that has
/// decided nothing yet.
final class SecurityFix041Tests: XCTestCase {
    private var home: URL!
    private var store: Store!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-secfix-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private let homeList = ["zh-Hans-CN", "en-CN", "en"]

    private func facts(region: String? = "zh-Hans_CN", languages: [String]?) -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    private func object(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: url)) as? [String: Any])
    }

    /// The state after 0.4.1 set the region format and the languages for Japan.
    private func followedToJapan() -> AgentState {
        var state = AgentState()
        let now = facts(languages: homeList)
        let steps = AgentFixes.plan(facts: now, state: state.fixes, exitCountry: "JP")
        state.fixes.recordBeforeWrite(steps, at: 100)
        state.fixes = AgentFixes.settle(state.fixes, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        return state
    }

    // MARK: - The languages' record in a file of its own

    func testTheLanguagesRecordIsWrittenToLanguagesJSONOnlyAndOnlyTheOwnerCanReadIt() throws {
        try store.saveAgentState(followedToJapan())
        let agent = try object(store.agentStateURL)
        let fixes = try XCTUnwrap(agent["fixes"] as? [String: Any])
        XCTAssertEqual(Set(fixes.keys), ["record", "regionCountry", "status"], "agent.json's fixes as 0.4.0 wrote them")
        let languages = try object(store.agentLanguagesURL)
        XCTAssertEqual(languages["country"] as? String, "JP")
        XCTAssertNotNil(languages["record"])
        let mode = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: store.agentLanguagesURL.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o077, 0, "the user's own languages: nobody else reads them")
        // And it reads back as it was.
        XCTAssertEqual(store.loadAgentState(now: 200).fixes, followedToJapan().fixes)
    }

    func testAnAgentJSONThatA040AgentRewroteStillRestoresTheLanguagesAndTheFileGoesOnceTheyAreBack() throws {
        try store.saveAgentState(followedToJapan())
        // 0.4.0 writes agent.json back with the keys it knows: here, with nothing but those.
        let agent = try object(store.agentStateURL)
        var fixes = try XCTUnwrap(agent["fixes"] as? [String: Any])
        fixes = fixes.filter { ["record", "regionCountry", "status"].contains($0.key) }
        var rewritten = agent
        rewritten["fixes"] = fixes
        try JSONSerialization.data(withJSONObject: rewritten).write(to: store.agentStateURL)

        var state = store.loadAgentState(now: 300)
        XCTAssertEqual(state.fixes.languagesCountry, "JP")
        let host = RestoreHost(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en-JP", "en"])
        let result = AgentService.restore(store: store, state: &state, host: host, language: .en, now: 300)
        XCTAssertTrue(result.clean)
        XCTAssertEqual(host.languages, homeList)
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.agentLanguagesURL.path), "nothing left to keep: the file goes")
    }

    func testLanguagesTheUserChangedSinceAreKeptOnRecordInTheirFileAfterTheRestore() throws {
        try store.saveAgentState(followedToJapan())
        var state = store.loadAgentState(now: 300)
        let host = RestoreHost(region: "zh-Hans_JP", languages: ["fr-FR"])
        _ = AgentService.restore(store: store, state: &state, host: host, language: .en, now: 300)
        XCTAssertEqual(host.languages, ["fr-FR"])
        XCTAssertEqual(store.loadAgentState(now: 400).fixes.languages.entries.map(\.target), [.preferredLanguages])
    }

    func testWhatADevelopmentBuildLeftInAgentJSONReadsAndMovesToLanguagesJSON() throws {
        var state = followedToJapan()
        try store.saveAgentState(state)
        try FileManager.default.removeItem(at: store.agentLanguagesURL)
        // As a development build of 0.4.1 wrote it: the languages under keys of agent.json.
        var agent = try object(store.agentStateURL)
        var fixes = try XCTUnwrap(agent["fixes"] as? [String: Any])
        fixes["languages"] = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state.fixes.languages))
        fixes["languagesCountry"] = "JP"
        agent["fixes"] = fixes
        try JSONSerialization.data(withJSONObject: agent).write(to: store.agentStateURL)

        state = store.loadAgentState(now: 300)
        XCTAssertEqual(state.fixes.languages.entry(for: .preferredLanguages)?.original, .list(homeList))
        XCTAssertEqual(state.fixes.languagesCountry, "JP")
        try store.saveAgentState(state)
        let written = try XCTUnwrap(try object(store.agentStateURL)["fixes"] as? [String: Any])
        XCTAssertNil(written["languages"], "never written back to agent.json, nor kept there as a later version's")
        XCTAssertNil(written["languagesCountry"])
        XCTAssertEqual(try object(store.agentLanguagesURL)["country"] as? String, "JP")
    }

    func testLanguagesJSONWinsOverWhatADevelopmentBuildLeftInAgentJSON() throws {
        try store.saveAgentState(followedToJapan())
        var agent = try object(store.agentStateURL)
        var fixes = try XCTUnwrap(agent["fixes"] as? [String: Any])
        fixes["languagesCountry"] = "DE"
        agent["fixes"] = fixes
        try JSONSerialization.data(withJSONObject: agent).write(to: store.agentStateURL)
        XCTAssertEqual(store.loadAgentState(now: 300).fixes.languagesCountry, "JP")
    }

    func testAnUnreadableLanguagesFileIsSetAsideAndNotOverwritten() throws {
        try Data("not json".utf8).write(to: store.agentLanguagesURL)
        let state = store.loadAgentState(now: 500)
        XCTAssertTrue(state.fixes.languages.entries.isEmpty)
        XCTAssertNil(state.fixes.languagesCountry)
        let aside = store.agentLanguagesURL.path + ".unreadable-500"
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: aside)), Data("not json".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.agentLanguagesURL.path))
    }

    func testWhatALaterVersionWroteIntoLanguagesJSONIsKeptExactlyAsRead() throws {
        let later = """
            {"record": {"entries": [], "laterRecordField": 1}, "country": "JP", "laterField": {"a": [1, "b"]}}
            """
        try Data(later.utf8).write(to: store.agentLanguagesURL)
        var state = store.loadAgentState(now: 600)
        XCTAssertEqual(state.fixes.languagesCountry, "JP")
        state.migrationNotes = []
        try store.saveAgentState(state)
        let written = try object(store.agentLanguagesURL)
        XCTAssertEqual(written["laterField"] as? NSDictionary, ["a": [1, "b"]] as NSDictionary)
        XCTAssertEqual((written["record"] as? [String: Any])?["laterRecordField"] as? Int, 1)
        // A restore that takes everything of this version's back keeps the later version's.
        state.fixes = state.fixes.afreshKeepingLaterVersions
        try store.saveAgentState(state)
        XCTAssertEqual(try object(store.agentLanguagesURL)["laterField"] as? NSDictionary, ["a": [1, "b"]] as NSDictionary)
    }

    func testWithNothingToKeepThereIsNoLanguagesFile() throws {
        var state = AgentState()
        state.migrationNotes = [.chosenZoneReplaced]
        try store.saveAgentState(state)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.agentLanguagesURL.path))
    }

    // MARK: - Defence in depth: a list already for the exit's country is no original

    func testAListAlreadyForTheExitsCountryWithNothingOnRecordIsNotRecordedAsAnOriginal() {
        // Only the spelling would change: a list the agent may have written itself, its record gone.
        let ours = ["zh-hans-jp", "en-JP", "en-jp", "en"]
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: ours), state: AgentFixState(), exitCountry: "JP")
                       .filter { $0.target == .preferredLanguages }, [])
        // An extension that could name the home goes: that list is the user's, and is recorded.
        let theirs = ["en-JP-u-rg-cnzzzz"]
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: theirs), state: AgentFixState(), exitCountry: "JP")
                       .map(\.value), [.list(["en-JP"])])
        // Another country: recorded as before.
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: ours), state: AgentFixState(), exitCountry: "DE")
                       .first { $0.target == .preferredLanguages }?.value, .list(["zh-hans-DE", "en-DE", "en"]))
    }

    func testWithARecordAListAlreadyForTheCountryIsStillPlannedAsBefore() {
        var state = AgentFixState()
        state.languages.record([FixStep(fix: .regionFollowsExit, target: .preferredLanguages, original: .list(homeList),
                                        value: .list(["zh-Hans-DE", "en-DE", "en"]))], at: 1)
        state.languagesCountry = "DE"
        let steps = AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en-jp", "en"]), state: state, exitCountry: "JP")
        XCTAssertEqual(steps.first { $0.target == .preferredLanguages }?.value, .list(["zh-Hans-JP", "en-JP", "en"]))
    }

    // MARK: - The rebase of the languages' original

    func testTheRebaseMapsTheAgentsEntriesBackAndKeepsTheUsersOwn() {
        XCTAssertEqual(FixPlan.languagesRebased(["zh-Hans-JP", "en-JP", "fr-FR", "en"], original: homeList, previousCountry: "JP"),
                       ["zh-Hans-CN", "en-CN", "fr-FR", "en"])
        // The user removed one and reordered: their order, without it.
        XCTAssertEqual(FixPlan.languagesRebased(["en", "zh-Hans-JP"], original: homeList, previousCountry: "JP"), ["en", "zh-Hans-CN"])
        // Several originals that came out the same all come back.
        XCTAssertEqual(FixPlan.languagesRebased(["en-JP", "de-AT"], original: ["en-CN", "en-US"], previousCountry: "JP"),
                       ["en-CN", "en-US", "de-AT"])
        // A script written out maps back to the tag without it; an extension dropped comes back.
        XCTAssertEqual(FixPlan.languagesRebased(["zh-Hant-JP", "en-JP"], original: ["zh-TW", "en-CN-u-rg-cnzzzz"], previousCountry: "JP"),
                       ["zh-TW", "en-CN-u-rg-cnzzzz"])
        // No previous country: nothing was written, the list now is the original.
        XCTAssertEqual(FixPlan.languagesRebased(["en-JP", "fr-FR"], original: ["en-CN"], previousCountry: nil), ["en-JP", "fr-FR"])
    }

    /// The agent writes each list from the one before it, so a script an earlier exit wrote out
    /// stays at the next ("zh-CN" for Britain is "zh-Hans-GB", for Japan then "zh-Hans-JP"): the
    /// rebase compares with every script written out (review of the security fixes 0.4.1).
    func testTheRebaseMapsBackAnEntryWhoseScriptIsWrittenOutOrNot() {
        XCTAssertEqual(FixPlan.languagesRebased(["zh-Hans-JP", "en-JP", "fr-FR"], original: ["zh-CN", "en-CN"], previousCountry: "JP"),
                       ["zh-CN", "en-CN", "fr-FR"])
        XCTAssertEqual(FixPlan.languagesRebased(["zh-Hant-TW"], original: ["zh-HK"], previousCountry: "TW"), ["zh-HK"])
        XCTAssertEqual(FixPlan.languagesRebased(["zh-TW"], original: ["zh-Hant-HK"], previousCountry: "TW"), ["zh-Hant-HK"])
        XCTAssertEqual(FixPlan.languagesRebased(["sr-Cyrl-JP", "pa-Guru-JP", "zho-Hans-JP"], original: ["sr-RS", "pa-IN", "zho-CN"],
                                                previousCountry: "JP"),
                       ["sr-RS", "pa-IN", "zho-CN"])
        // Another script is another language as read: the user's own.
        XCTAssertEqual(FixPlan.languagesRebased(["zh-Hant-JP"], original: ["zh-CN"], previousCountry: "JP"), ["zh-Hant-JP"])
        XCTAssertEqual(FixPlan.languagesRebased(["sr-Latn-JP"], original: ["sr-RS"], previousCountry: "JP"), ["sr-Latn-JP"])
    }

    func testTheScriptIsWrittenOutOnlyForComparing() {
        XCTAssertEqual(FixPlan.scriptWrittenOut("zh-JP"), "zh-hans-jp")
        XCTAssertEqual(FixPlan.scriptWrittenOut("zh-GB"), "zh-hant-gb")
        XCTAssertEqual(FixPlan.scriptWrittenOut("ZH-Hans-JP"), "zh-hans-jp")
        XCTAssertEqual(FixPlan.scriptWrittenOut("zh-419"), "zh-hans-419")
        XCTAssertEqual(FixPlan.scriptWrittenOut("zh"), "zh")
        XCTAssertEqual(FixPlan.scriptWrittenOut("en-JP"), "en-jp", "a language whose script does not follow the region")
    }

    func testAWriteThatDidNotTakeKeepsTheFirstOriginalAtTheNextCountry() {
        var state = AgentFixState()
        // Japan, written.
        let first = facts(languages: homeList)
        let toJapan = AgentFixes.plan(facts: first, state: state, exitCountry: "JP")
        state.recordBeforeWrite(toJapan, at: 100)
        state = AgentFixes.settle(state, steps: toJapan, applied: toJapan, facts: first, exitCountry: "JP")
        // Germany, the write refused: the list stays Japan's.
        let atJapan = facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en-JP", "en"])
        let toGermany = AgentFixes.plan(facts: atJapan, state: state, exitCountry: "DE")
        state.recordBeforeWrite(toGermany, at: 200)
        state = AgentFixes.settle(state, steps: toGermany, applied: toGermany.filter { $0.target != .preferredLanguages }, facts: atJapan,
                                  exitCountry: "DE")
        XCTAssertEqual(state.languagesCountry, "JP")
        // Tried again: the original is still the user's.
        let again = AgentFixes.plan(facts: atJapan, state: state, exitCountry: "DE")
        state.recordBeforeWrite(again, at: 300)
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(homeList))
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.ours, .list(["zh-Hans-DE", "en-DE", "en"]))
    }

    func testALanguageTheUserAddedComesBackWithTheRestOnRestoreAndOneTheyRemovedDoesNot() {
        var state = AgentFixState()
        let first = facts(languages: homeList)
        let toJapan = AgentFixes.plan(facts: first, state: state, exitCountry: "JP")
        state.recordBeforeWrite(toJapan, at: 100)
        state = AgentFixes.settle(state, steps: toJapan, applied: toJapan, facts: first, exitCountry: "JP")
        // The user drops English and adds French.
        let edited = facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "fr-FR"])
        let toGermany = AgentFixes.plan(facts: edited, state: state, exitCountry: "DE")
        state.recordBeforeWrite(toGermany, at: 200)
        state = AgentFixes.settle(state, steps: toGermany, applied: toGermany, facts: edited, exitCountry: "DE")
        let back = AgentFixes.restore(state, facts: facts(region: "zh-Hans_DE", languages: ["zh-Hans-DE", "fr-DE"]))
        XCTAssertEqual(back.steps.first { $0.target == .preferredLanguages }?.value, .list(["zh-Hans-CN", "fr-FR"]))
    }

    // MARK: - A later version's entry of a target this version knows

    private let laterRegionEntry =
        #"{"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"localeV2":{"_0":"zh_CN@rg=cnzzzz"}},"ours":{"localeV2":{"_0":"zh_DE"}},"recordedAt":100}]}"#

    func testATargetALaterVersionHoldsIsNeverPlannedNorTakenBack() throws {
        var state = AgentFixState()
        state.record = try JSONDecoder().decode(FixRecord.self, from: Data(laterRegionEntry.utf8))
        XCTAssertEqual(state.record.laterTargets, [.regionFormat])
        let steps = AgentFixes.plan(facts: facts(region: "zh_DE", languages: nil), state: state, exitCountry: "JP")
        XCTAssertFalse(steps.contains { $0.target == .regionFormat }, "the region format is the later version's")
        // Even an entry of this version's for it (a development build wrote one) is not taken back.
        var withOurs = try JSONDecoder().decode(FixRecord.self, from: Data(#"""
            {"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"text":{"_0":"zh_CN"}},"ours":{"text":{"_0":"zh_JP"}},"recordedAt":5},
            {"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"localeV2":{"_0":"x"}},"ours":{"localeV2":{"_0":"y"}},"recordedAt":6}]}
            """#.utf8))
        XCTAssertEqual(withOurs.entries.count, 1)
        let back = FixPlan.restore(record: withOurs, current: facts(region: "zh_JP", languages: nil))
        XCTAssertEqual(back.steps, [])
        XCTAssertEqual(back.forget, [])
        withOurs.record([FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_JP"), value: .text("zh_DE"))], at: 7)
        XCTAssertEqual(withOurs.entries.first?.ours, .text("zh_JP"), "nothing recorded over it")
    }

    func testTheLanguagesHeldByALaterVersionInTheirFileAreNeverPlannedNorTakenBack() throws {
        let later = #"""
            {"record":{"entries":[{"fix":"regionFollowsExit","target":{"preferredLanguages":{}},"original":{"tagged":{"_0":[]}},"ours":{"list":{"_0":["en-DE"]}},"recordedAt":1}]},"country":"DE"}
            """#
        try Data(later.utf8).write(to: store.agentLanguagesURL)
        var state = store.loadAgentState(now: 700)
        XCTAssertEqual(state.fixes.languages.laterTargets, [.preferredLanguages])
        let steps = AgentFixes.plan(facts: facts(languages: ["en-DE"]), state: state.fixes, exitCountry: "JP")
        XCTAssertEqual(steps.map(\.target), [.regionFormat])
        state.fixes.recordBeforeWrite(steps, at: 800)
        state.fixes = AgentFixes.settle(state.fixes, steps: steps, applied: steps, facts: facts(languages: ["en-DE"]), exitCountry: "JP")
        XCTAssertEqual(state.fixes.languagesCountry, "DE", "the country the later version set them for stays its own")
        XCTAssertEqual(state.fixes.status[.regionFollowsExit], .cannotOnThisMac, "they read DE while the exit is JP: not done")
        XCTAssertTrue(AgentFixes.restore(state.fixes, facts: facts(region: "zh-Hans_JP", languages: ["en-DE"])).steps
                        .allSatisfy { $0.target != .preferredLanguages })
        try store.saveAgentState(state)
        let written = try object(store.agentLanguagesURL)
        let entries = try XCTUnwrap((written["record"] as? [String: Any])?["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1, "the later version's entry, and no second one")
        XCTAssertEqual(written["country"] as? String, "DE")
        // A restore that took everything of this version's back keeps them as they are.
        XCTAssertEqual(state.fixes.afreshKeepingLaterVersions.languagesFile, state.fixes.languagesFile)
    }

    func testTheCountryOfARegionFormatALaterVersionHoldsStaysItsOwn() throws {
        var state = AgentFixState()
        state.record = try JSONDecoder().decode(FixRecord.self, from: Data(laterRegionEntry.utf8))
        state.regionCountry = "DE"
        let now = facts(region: "zh_DE", languages: nil)
        let steps = AgentFixes.plan(facts: now, state: state, exitCountry: "JP")
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        XCTAssertEqual(state.regionCountry, "DE")
        XCTAssertEqual(state.afreshKeepingLaterVersions.regionCountry, "DE")
        XCTAssertNil(AgentFixState().afreshKeepingLaterVersions.regionCountry)
        XCTAssertEqual(state.status[.regionFollowsExit], .cannotOnThisMac)
        // Back at the country that version set it for, it follows the exit again.
        let back = facts(region: "zh_DE", languages: nil)
        state = AgentFixes.settle(state, steps: AgentFixes.plan(facts: back, state: state, exitCountry: "DE"), applied: [],
                                  facts: back, exitCountry: "DE")
        XCTAssertEqual(state.status[.regionFollowsExit], .applied)
    }

    func testFieldsALaterVersionAddedToAKnownEntryStayWhenTheEntryIsRecordedAgain() throws {
        let later = #"{"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"text":{"_0":"zh_CN"}},"ours":{"text":{"_0":"zh_JP"}},"recordedAt":100,"calendar":"chinese"}]}"#
        var record = try JSONDecoder().decode(FixRecord.self, from: Data(later.utf8))
        record.record([FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_JP"), value: .text("zh_DE"))], at: 200)
        let entry = try XCTUnwrap(((try JSONSerialization.jsonObject(with: try JSONEncoder().encode(record)) as? [String: Any])?["entries"]
                                   as? [[String: Any]])?.first)
        XCTAssertEqual(entry["calendar"] as? String, "chinese")
        XCTAssertEqual(record.entries.first?.original, .text("zh_CN"))
        XCTAssertEqual(record.entries.first?.ours, .text("zh_DE"))
    }

    func testAnEntryOf040ReadsAndWritesByteForByteAsBefore() throws {
        let entry = FixRecordEntry(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_CN"), ours: .text("zh_JP"), recordedAt: 100)
        // As the synthesized form of 0.4.0 wrote it.
        struct Entry040: Encodable {
            var fix: FixID, target: FixTarget, original: FixValue, ours: FixValue, recordedAt: Timestamp
        }
        let old = Entry040(fix: entry.fix, target: entry.target, original: entry.original, ours: entry.ours, recordedAt: entry.recordedAt)
        XCTAssertEqual(try StateCoding.encode(entry), try StateCoding.encode(old))
        XCTAssertEqual(try StateCoding.decode(FixRecordEntry.self, from: try StateCoding.encode(old)), entry)
    }

    // MARK: - The update gate and a helper that has decided

    func testAHelperThatHasDecidedVouchesForALocalResolverAsBefore() {
        var record = HelperRecord()
        record.enabled = true
        let locks = [LockState(frozen: false, since: 1), LockState(frozen: true, since: 1, clearSince: 2)]
        for lock in locks {
            let status = HelperStatus(record: record, lock: lock, exit: .unconfirmed, fixes: [:], cannotHide: [])
            XCTAssertTrue(UpdateDNSGate.throughTunnel(servers: ["127.0.0.1"], bound: nil, route: { _ in .local }, helper: status,
                                                      helperReachable: true), "\(lock)")
        }
        let frozen = HelperStatus(record: record, lock: LockState(frozen: true, reasons: [.dnsOutsideTunnel], since: 1), exit: .unconfirmed,
                                  fixes: [:], cannotHide: [])
        XCTAssertFalse(UpdateDNSGate.throughTunnel(servers: ["127.0.0.1"], bound: nil, route: { _ in .local }, helper: frozen,
                                                   helperReachable: true))
        XCTAssertTrue(LockState.fresh(at: 9).undecided)
        XCTAssertFalse(LockState(frozen: true, reasons: [.noTunnel], since: 1).undecided)
    }
}

/// The agent's own settings for `AgentService.restore`, without an agent.
private final class RestoreHost: AgentRestoreHost {
    var region: String?
    var languages: [String]?

    init(region: String?, languages: [String]?) {
        self.region = region
        self.languages = languages
    }

    func readAgentFixFacts() -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    func applyAgentFix(_ step: FixStep) -> Bool {
        switch (step.target, step.value) {
        case (.regionFormat, .text(let value)): region = value
        case (.preferredLanguages, .list(let value)): languages = value
        default: return false
        }
        return true
    }

    func read(_ target: OwnedTarget) -> PlistValue? { nil }
    func apply(_ op: ManifestOp) -> Bool { false }
}
