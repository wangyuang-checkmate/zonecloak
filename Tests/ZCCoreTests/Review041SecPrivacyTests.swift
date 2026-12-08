import XCTest
@testable import ZCCore

/// Security review of 0.4.1 (55b8814..HEAD), lens: privacy, network, fixes and their restore.
/// Each test here fails on the reviewed HEAD.
final class Review041SecPrivacyTests: XCTestCase {
    private func facts(region: String? = "zh-Hans_CN", languages: [String]?) -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    // MARK: - The languages' restore drops a language the user added

    /// `AgentFixes.restore` is promised to be three-way: "the user's own changes since stay". The
    /// user adds a language while the exit is in one country; the exit moves on; the agent rewrites
    /// the list (the added language included, its region following too) and the record keeps the
    /// list of before the first change as the original. The uninstaller's restore then finds the
    /// agent's own last write, takes it for untouched, and writes the old list back: the language
    /// the user added is gone from their Mac.
    func testRestoreKeepsALanguageTheUserAddedBeforeTheExitMovedOn() throws {
        let home = ["zh-Hans-CN", "en-CN"]
        var state = AgentFixState()

        // Exit in Japan: the list follows.
        let first = facts(languages: home)
        let toJapan = AgentFixes.plan(facts: first, state: state, exitCountry: "JP")
        state.recordBeforeWrite(toJapan, at: 100)
        state = AgentFixes.settle(state, steps: toJapan, applied: toJapan, facts: first, exitCountry: "JP")
        XCTAssertEqual(state.languagesCountry, "JP")

        // The user adds French in System Settings.
        let edited = facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en-JP", "fr-FR"])
        XCTAssertEqual(AgentFixes.plan(facts: edited, state: state, exitCountry: "JP"), [], "theirs stays while the country does")

        // The exit moves to Germany: the agent rewrites the list the user has now.
        let toGermany = AgentFixes.plan(facts: edited, state: state, exitCountry: "DE")
        let languageStep = try XCTUnwrap(toGermany.first { $0.target == .preferredLanguages })
        XCTAssertEqual(languageStep.value, .list(["zh-Hans-DE", "en-DE", "fr-DE"]))
        state.recordBeforeWrite(toGermany, at: 200)
        state = AgentFixes.settle(state, steps: toGermany, applied: toGermany, facts: edited, exitCountry: "DE")

        // Uninstall: the restore.
        let now = facts(region: "zh-Hans_DE", languages: ["zh-Hans-DE", "en-DE", "fr-DE"])
        let back = AgentFixes.restore(state, facts: now)
        if let step = back.steps.first(where: { $0.target == .preferredLanguages }), case .list(let written) = step.value {
            XCTAssertTrue(written.contains { $0.lowercased().hasPrefix("fr") },
                          "the restore writes \(written): the language the user added is removed")
        }
    }

    // MARK: - A rollback to 0.4.0 loses the languages' original for good

    /// 0.4.0's `AgentFixState` as released (55b8814, Sources/ZCCore/AgentFixes.swift): its
    /// `encode(to:)` writes `record`, `regionCountry` and `status`, nothing else, and its
    /// `init(from:)` reads only those. `record` is carried through unchanged here: 0.4.1 keeps
    /// the languages out of it.
    private struct AgentFixState040: Codable {
        var record: JSONValue?
        var regionCountry: String?
        var status: [String: String]?
    }

    /// The languages' original is kept under a key of its own so that a 0.4.0 agent does not drop
    /// the region format's with it. But the 0.4.0 agent (the one that runs after a rollback: the
    /// update result "is read by the old agent after a rollback", `UpdateFailure(resultWord:)`)
    /// writes `fixes` back with its own three keys at its next save: the languages' original is
    /// gone. AppleLanguages keeps the exit's regions, 0.4.0's restore does not know them, and a
    /// later 0.4.1 records the rewritten list as the original: the user's own list never comes back.
    func testTheLanguagesOriginalSurvivesAnAgentOf040ReadingAndSavingTheState() throws {
        let home = ["zh-Hans-CN", "en-CN"]
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(languages: home), state: state, exitCountry: "JP")
        state.recordBeforeWrite(steps, at: 100)
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: facts(languages: home), exitCountry: "JP")
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(home))

        // 0.4.1 saves its state (adapted with the fix: through the state directory, where the
        // languages are kept in a file of their own that 0.4.0 neither reads nor writes).
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zc-secpriv-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(home: directory)
        try store.prepare()
        var whole = AgentState()
        whole.fixes = state
        try store.saveAgentState(whole)

        // The 0.4.0 agent reads the state and saves it again.
        var file = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: store.agentStateURL)) as? [String: Any])
        let written = try JSONSerialization.data(withJSONObject: file["fixes"] ?? [:])
        let old = try JSONDecoder().decode(AgentFixState040.self, from: written)
        let savedByOld = try JSONEncoder().encode(old)
        file["fixes"] = try JSONSerialization.jsonObject(with: savedByOld)
        try JSONSerialization.data(withJSONObject: file).write(to: store.agentStateURL)

        // 0.4.1 again (the next update), or its restore.
        let again = store.loadAgentState(now: 300).fixes
        let back = AgentFixes.restore(again, facts: facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en-JP"]))
        XCTAssertTrue(back.steps.contains { $0.target == .preferredLanguages && $0.value == .list(home) },
                      "the user's own languages are no longer on record anywhere: nothing puts them back")
    }

    // MARK: - A script the new region implies is not always written out

    /// `FixPlan.preferredLanguages` promises "language, script and variants kept" and writes out a
    /// script "where the new region would imply another one" (CLDR's likely subtags, as the doc
    /// comment says). `regionScripts` lists only some of the regions where CLDR gives another
    /// script, so the script of a tag without one changes for common exits: ICU (CLDR) maximizes
    /// zh-GB, zh-AU, zh-TH, zh-VN, zh-PH, zh-ID to Hant; sr-RU, sr-TR, sr-RO to Latn; uz-CN to Cyrl.
    /// A user of Simplified Chinese whose list holds "zh-CN" and whose exit is in the UK gets
    /// "zh-GB": Traditional Chinese, while the window says "your language stays".
    func testTheScriptOfATagWithoutOneIsKeptForEveryExitCountry() {
        let table: [(String, String, String)] = [
            ("zh-CN", "GB", "zh-Hans-GB"),
            ("zh-CN", "AU", "zh-Hans-AU"),
            ("zh-SG", "TH", "zh-Hans-TH"),
            ("zh-CN", "VN", "zh-Hans-VN"),
            ("sr-RS", "RU", "sr-Cyrl-RU"),
            ("sr-RS", "TR", "sr-Cyrl-TR"),
            ("uz-UZ", "CN", "uz-Latn-CN"),
        ]
        for (entry, country, expected) in table {
            XCTAssertEqual(FixPlan.preferredLanguages([entry], country: country), [expected], "\(entry) to \(country)")
        }
        // The same by the oracle the comment names (ICU's likely subtags), where it is available.
        func script(_ tag: String) -> String? {
            let parts = Locale.Language(identifier: tag).maximalIdentifier.split(separator: "-")
            return parts.count >= 2 && parts[1].count == 4 ? String(parts[1]) : nil
        }
        for (entry, country, _) in table {
            guard let before = script(entry), let out = FixPlan.preferredLanguages([entry], country: country).first,
                  let after = script(out) else { continue }
            XCTAssertEqual(after, before, "\(entry) to \(country) became \(out)")
        }
    }

    // MARK: - The update DNS gate takes a helper that has decided nothing yet as a clear word

    /// `UpdateDNSGate` lets a DNS server on this Mac count as "through the tunnel" on the helper's
    /// word: its lock names neither `.dnsUnknown` nor `.dnsOutsideTunnel`. A helper that has just
    /// started holds `LockState.fresh` (frozen, no reason, no clear period): nothing has been
    /// checked yet, as `WindowInput03` itself says ("no reason to say that everything is in order
    /// again"). The gate reads that empty list as a clear word, so the updater's lookup of its
    /// host goes to a local resolver nobody has looked at (a forwarder to the network's DNS),
    /// outside the VPN, without asking.
    func testAHelperThatHasCheckedNothingYetDoesNotVouchForALocalResolver() {
        var record = HelperRecord()
        record.enabled = true
        let justStarted = HelperStatus(record: record, lock: LockState.fresh(at: 1_000), exit: .unconfirmed, fixes: [:],
                                       cannotHide: [])
        XCTAssertTrue(justStarted.lock.frozen && justStarted.lock.reasons.isEmpty && justStarted.lock.clearSince == nil)
        XCTAssertFalse(UpdateDNSGate.throughTunnel(servers: ["127.0.0.1"], bound: nil, route: { _ in .local },
                                                   helper: justStarted, helperReachable: true),
                       "nothing has been checked: the local resolver is not known to answer through the tunnel")
    }
}
