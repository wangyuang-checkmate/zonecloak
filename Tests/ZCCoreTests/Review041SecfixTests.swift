import XCTest
@testable import ZCCore

/// Adversarial review of the 0.4.1 security-review fixes (branch wip041/secfix, 0017586).
final class Review041SecfixTests: XCTestCase {

    private func facts(region: String? = "zh-Hans_CN", languages: [String]?) -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    /// One follow of the agent, every step taken.
    private func follow(_ state: inout AgentFixState, languages: [String], to country: String, at now: Timestamp) -> [String] {
        let now0 = facts(languages: languages)
        let steps = AgentFixes.plan(facts: now0, state: state, exitCountry: country)
        state.recordBeforeWrite(steps, at: now)
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: now0, exitCountry: country)
        guard case .list(let written)? = steps.first(where: { $0.target == .preferredLanguages })?.value else { return languages }
        return written
    }

    // MARK: - Finding A: the rebase does not recognise an entry whose script an earlier exit wrote out

    /// The agent writes each new list from the list as it is (`FixPlan.plan`), not from the
    /// original: "zh-CN" for Britain becomes "zh-Hans-GB" (CLDR reads "zh-GB" as Traditional), and
    /// from that, for Japan, "zh-Hans-JP". The rebase maps an entry back only when it equals
    /// `languageTag(original, previousCountry)`, which for Japan is "zh-JP": "zh-Hans-JP" is taken
    /// for the user's own entry, and the exit's country becomes part of the "original".
    func testTheRebaseMapsBackAnEntryWhoseScriptAnEarlierExitWroteOut() {
        var state = AgentFixState()
        var list = ["zh-CN", "en-CN"]
        list = follow(&state, languages: list, to: "GB", at: 100)
        XCTAssertEqual(list, ["zh-Hans-GB", "en-GB"])
        list = follow(&state, languages: list, to: "JP", at: 200)
        XCTAssertEqual(list, ["zh-Hans-JP", "en-JP"])
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(["zh-CN", "en-CN"]))
        // The user adds French; the exit moves to Germany.
        list = follow(&state, languages: list + ["fr-FR"], to: "DE", at: 300)
        XCTAssertEqual(list, ["zh-Hans-DE", "en-DE", "fr-DE"])
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(["zh-CN", "en-CN", "fr-FR"]),
                       "the original as the user would have it now: their Chinese, not the Japanese exit's")
        // The restore then puts back a Japanese region the user never chose.
        let back = AgentFixes.restore(state, facts: facts(region: "zh-Hans_DE", languages: list))
        guard case .list(let restored)? = back.steps.first(where: { $0.target == .preferredLanguages })?.value else {
            return XCTFail("the languages are taken back")
        }
        XCTAssertFalse(restored.contains { $0.hasSuffix("-JP") }, "no trace of an exit's country is restored: \(restored)")
        XCTAssertTrue(restored.contains("zh-CN"), "\(restored)")
    }

    /// The same for Serbian through Montenegro (Latin there) and a Punjabi through Pakistan.
    func testTheRebaseMapsBackScriptsWrittenOutForSerbianAndPunjabiToo() {
        for (home, via) in [("sr-RS", "ME"), ("pa-IN", "PK")] {
            var state = AgentFixState()
            var list = [home]
            list = follow(&state, languages: list, to: via, at: 100)
            list = follow(&state, languages: list, to: "JP", at: 200)
            list = follow(&state, languages: list + ["fr-FR"], to: "DE", at: 300)
            XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list([home, "fr-FR"]), home)
        }
    }

    // MARK: - Finding B: a region format a later version holds reads as done

    /// A later version's entry holds the region format (security review 0.4.1, finding 5): this
    /// version never changes it, so it stays set for the later version's country while the exit
    /// moves. The overview's "region follows the exit" must not read as done then.
    func testARegionFormatALaterVersionHoldsIsNotReportedAsFollowingTheExit() throws {
        let later =
            #"{"entries":[{"fix":"regionFollowsExit","target":{"regionFormat":{}},"original":{"localeV2":{"_0":"zh_CN@rg=cnzzzz"}},"ours":{"localeV2":{"_0":"zh_DE"}},"recordedAt":100}]}"#
        var state = AgentFixState()
        state.record = try JSONDecoder().decode(FixRecord.self, from: Data(later.utf8))
        state.regionCountry = "DE"
        let now = facts(region: "zh_DE", languages: nil)
        let steps = AgentFixes.plan(facts: now, state: state, exitCountry: "JP")
        XCTAssertFalse(steps.contains { $0.target == .regionFormat })
        let next = AgentFixes.settle(state, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        XCTAssertNotEqual(next.status[.regionFollowsExit], .applied,
                          "the region format still reads DE while the exit is JP: not done")
    }

    // MARK: - Finding C: the script table misses language codes ICU reads the same way

    /// ICU's likely subtags (CLDR) for a tag; `nil` when it gives no script.
    private static func oracle(_ tag: String) -> String? {
        let parts = Locale.Language(identifier: tag).maximalIdentifier.split(separator: "-")
        guard parts.count >= 2, parts[1].count == 4 else { return nil }
        return parts[1] == "Aran" ? "Arab" : String(parts[1])
    }

    /// Found by sweeping every two- and three-letter code against every ISO 3166 region with ICU
    /// on Linux: the ISO 639-2 codes ICU takes as the two-letter ones ("zho" is Chinese, "srp"
    /// Serbian, ...), and Mundari ("unr": Bengali script, Devanagari in Nepal), whose script
    /// follows the region but which `FixPlan.regionScripts` does not list.
    func testATagWithoutAScriptKeepsItsScriptForEveryLanguageCodeICUReads() {
        let cases: [(String, String, String)] = [
            ("zho-CN", "GB", "Hans"), ("zho-TW", "JP", "Hant"), ("srp-RS", "ME", "Cyrl"), ("uzb-UZ", "CN", "Latn"),
            ("pan-IN", "PK", "Guru"), ("aze-AZ", "IR", "Latn"), ("mon-MN", "CN", "Cyrl"), ("kaz-KZ", "CN", "Cyrl"),
            ("unr-IN", "NP", "Beng"),
        ]
        for (entry, to, script) in cases {
            XCTAssertEqual(Self.oracle(entry), script, entry)
            let out = FixPlan.preferredLanguages([entry], country: to)
            XCTAssertEqual(out.first.flatMap(Self.oracle), script, "\(entry) for \(to) became \(out)")
        }
    }
}
