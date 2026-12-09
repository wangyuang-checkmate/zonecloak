import XCTest
@testable import ZCCore

/// The preferred languages follow the exit with the region format (0.4.1, U15.1 G): the region
/// of each entry of `AppleLanguages` ("en-CN", "zh-Hans-CN") names the home country to every app
/// that asks for the user's languages, whatever the region format says.
final class PreferredLanguagesTests: XCTestCase {
    private let home = ["zh-Hans-CN", "en-CN", "en"]

    private func facts(region: String? = "zh-Hans_CN", languages: [String]?) -> FixFacts {
        FixFacts(cityKeys: [:], uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    // MARK: - The rewrite

    func testEachPreferredLanguageTakesTheExitCountryAsItsRegionKeepingLanguageScriptAndVariants() {
        let table: [(String, String)] = [
            ("zh-Hans-CN", "zh-Hans-JP"),
            ("en-CN", "en-JP"),
            ("zh-Hant-TW", "zh-Hant-JP"),
            ("es-419", "es-JP"),
            ("sr-Latn-RS", "sr-Latn-JP"),
            ("de-DE-1996", "de-JP-1996"),
            ("ca-ES-valencia", "ca-JP-valencia"),
            ("en-cn", "en-JP"),
            ("EN-CN", "EN-JP"),
            ("en-JP", "en-JP"),
            // Extensions and private use can name the home region on their own ("rg", "sd"), as
            // the region format's "@" keywords can: they go.
            ("en-CN-u-rg-cnzzzz", "en-JP"),
            ("en-u-rg-cnzzzz", "en"),
            ("en-CN-x-home", "en-JP"),
        ]
        for (entry, expected) in table {
            XCTAssertEqual(FixPlan.preferredLanguages([entry], country: "JP"), [expected], entry)
        }
        XCTAssertEqual(FixPlan.preferredLanguages(home, country: "jp"), ["zh-Hans-JP", "en-JP", "en"], "the country is spelled as a country")
    }

    func testAScriptTheOldRegionImpliedIsWrittenOutWhereTheNewRegionWouldImplyAnother() {
        // CLDR's likely subtags: Chinese is Traditional in Hong Kong, Macao and Taiwan and
        // Simplified elsewhere; without the script written out, "zh-JP" reads as Simplified.
        let table: [(String, String, String)] = [
            ("zh-HK", "JP", "zh-Hant-JP"),
            ("zh-TW", "JP", "zh-Hant-JP"),
            ("zh-MO", "US", "zh-Hant-US"),
            ("zh-CN", "TW", "zh-Hans-TW"),
            ("zh-CN", "JP", "zh-JP"),
            ("zh-TW", "HK", "zh-HK"),
            ("ZH-hk", "JP", "ZH-Hant-JP"),
            ("zh-HK-u-rg-hkzzzz", "JP", "zh-Hant-JP"),
            ("pa-PK", "JP", "pa-Arab-JP"),
            ("pa-IN", "JP", "pa-JP"),
            ("sr-ME", "DE", "sr-Latn-DE"),
            ("uz-AF", "JP", "uz-Arab-JP"),
            ("zh-Hant-HK", "JP", "zh-Hant-JP"),
            ("zh-Hans-HK", "JP", "zh-Hans-JP"),
            ("en-HK", "JP", "en-JP"),
        ]
        for (entry, country, expected) in table {
            XCTAssertEqual(FixPlan.preferredLanguages([entry], country: country), [expected], "\(entry) to \(country)")
        }
        XCTAssertEqual(FixPlan.preferredLanguages(["zh-HK", "zh-Hant-TW", "zh-CN"], country: "JP"), ["zh-Hant-JP", "zh-JP"],
                       "two that read as the same language are kept once")
    }

    func testAnEntryWithoutARegionGetsNone() {
        for entry in ["en", "zh-Hans", "de-1996", "ca-valencia", "yue"] {
            XCTAssertEqual(FixPlan.preferredLanguages([entry], country: "JP"), [entry], entry)
        }
    }

    func testAnEntryThatDoesNotParseIsLeftAsItIs() {
        let odd = ["", "e", "english-CN", "en_CN", "en--CN", "en-CN-", "-CN", "1n-CN", "en-C1", "en-CN-ab", "zh-yue-HK",
                   "en-ÇN", "en-CN\u{0}", "en CN", "en-CN-u", "en-CN-toolongvariant", String(repeating: "a", count: 3) + "-" + String(repeating: "b", count: 70)]
        for entry in odd {
            XCTAssertEqual(FixPlan.preferredLanguages([entry], country: "JP"), [entry], entry.debugDescription)
        }
    }

    func testEntriesThatBecomeTheSameAreKeptOnceInTheFirstPlace() {
        XCTAssertEqual(FixPlan.preferredLanguages(["en-CN", "zh-Hans-CN", "en-US", "en-jp", "zh-Hans-TW", "en"], country: "JP"),
                       ["en-JP", "zh-Hans-JP", "en"])
    }

    func testWithoutACountryTheLanguagesStayAsTheyAre() {
        for country in ["", "J", "JPN", "ZZ", "1P"] {
            XCTAssertEqual(FixPlan.preferredLanguages(home, country: country), home, country)
        }
    }

    // MARK: - The agent's fix

    func testTheLanguagesFollowTheExitWithTheRegionFormat() {
        let steps = AgentFixes.plan(facts: facts(languages: home), state: AgentFixState(), exitCountry: "JP")
        XCTAssertEqual(steps, [
            FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP")),
            FixStep(fix: .regionFollowsExit, target: .preferredLanguages, original: .list(home), value: .list(["zh-Hans-JP", "en-JP", "en"])),
        ])
        // Already as the exit has them: nothing.
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: ["zh-Hans-JP", "en"]), state: AgentFixState(),
                                       exitCountry: "JP"), [])
    }

    func testTheRegionFormatIsPlannedAsBeforeWhateverTheLanguages() {
        // Unreadable, absent or without regions: the region format's step alone, as in 0.4.0.
        let alone = [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP"))]
        for languages in [nil, [], ["en", "zh-Hans"]] as [[String]?] {
            XCTAssertEqual(AgentFixes.plan(facts: facts(languages: languages), state: AgentFixState(), exitCountry: "JP"), alone)
        }
        // A region format that cannot be read does not keep the languages from following.
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: nil, languages: ["en-CN"]), state: AgentFixState(), exitCountry: "JP"),
                       [FixStep(fix: .regionFollowsExit, target: .preferredLanguages, original: .list(["en-CN"]), value: .list(["en-JP"]))])
    }

    func testWithNoExitCountryTheLanguagesAreLeftAlone() {
        XCTAssertEqual(AgentFixes.plan(facts: facts(languages: home), state: AgentFixState(), exitCountry: nil), [])
        XCTAssertEqual(AgentFixes.plan(facts: facts(languages: home), state: AgentFixState(), exitCountry: "ZZ"), [])
    }

    func testTheLanguagesOriginalIsRecordedApartFromTheRegionFormats() throws {
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(languages: home), state: state, exitCountry: "JP")
        state.recordBeforeWrite(steps, at: 100)
        XCTAssertEqual(state.record.entries.map(\.target), [.regionFormat])
        XCTAssertEqual(state.languages.entries.map(\.target), [.preferredLanguages])
        XCTAssertEqual(state.languages.entry(for: .preferredLanguages)?.original, .list(home))
        // An agent of 0.4.0 decodes `record` as a whole and drops all of it over a target it does
        // not know, the region format's original with it, and writes back only the keys it knows:
        // the languages are in a file of their own (security review 0.4.1), not in agent.json.
        let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state)) as? [String: Any]
        let record = try JSONSerialization.data(withJSONObject: json?["record"] ?? [:])
        XCTAssertFalse(String(decoding: record, as: UTF8.self).contains("preferredLanguages"))
        XCTAssertNil(json?["languages"])
        XCTAssertNil(json?["languagesCountry"])
        XCTAssertEqual(state.languagesFile.record, state.languages)
        // A state written before 0.4.1 reads with nothing on record for the languages.
        let old = Data(#"{"record":{"entries":[]},"regionCountry":"JP","status":{"regionFollowsExit":"applied"}}"#.utf8)
        let read = try JSONDecoder().decode(AgentFixState.self, from: old)
        XCTAssertEqual(read.languages, FixRecord())
        XCTAssertNil(read.languagesCountry)
        XCTAssertEqual(read.regionCountry, "JP")
    }

    func testAStateFromBeforeTheLanguagesFollowedSetsThemOnceAndLeavesTheRegionFormatAlone() {
        // 0.4.0 set the region for Japan; the user picked another format by hand since.
        var state = AgentFixState()
        state.regionCountry = "JP"
        state.status[.regionFollowsExit] = .applied
        let now = facts(region: "en_GB", languages: home)
        let steps = AgentFixes.plan(facts: now, state: state, exitCountry: "JP")
        XCTAssertEqual(steps.map(\.target), [.preferredLanguages], "the format the user picked stays until the next country")
        state.recordBeforeWrite(steps, at: 100)
        state = AgentFixes.settle(state, steps: steps, applied: steps, facts: now, exitCountry: "JP")
        XCTAssertEqual(state.languagesCountry, "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .applied)
        // The user adds a language by hand: it stays until the next country, as the format does.
        let edited = facts(region: "en_GB", languages: ["zh-Hans-JP", "en-JP", "en", "fr-FR"])
        XCTAssertEqual(AgentFixes.plan(facts: edited, state: state, exitCountry: "JP"), [])
        XCTAssertEqual(AgentFixes.plan(facts: edited, state: state, exitCountry: "DE").map(\.value),
                       [.text("en_DE"), .list(["zh-Hans-DE", "en-DE", "en", "fr-DE"])])
    }

    func testALanguagesWriteThatDidNotTakeIsTriedAgain() {
        let now = facts(languages: home)
        let steps = AgentFixes.plan(facts: now, state: AgentFixState(), exitCountry: "JP")
        let state = AgentFixes.settle(AgentFixState(), steps: steps, applied: steps.filter { $0.target == .regionFormat }, facts: now,
                                      exitCountry: "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .cannotOnThisMac)
        XCTAssertNil(state.languagesCountry)
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "zh-Hans_JP", languages: home), state: state, exitCountry: "JP").map(\.target),
                       [.preferredLanguages])
    }

    func testTheLanguagesComeBackThreeWay() {
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(languages: home), state: state, exitCountry: "JP")
        state.recordBeforeWrite(steps, at: 100)
        let ours = ["zh-Hans-JP", "en-JP", "en"]

        // As the agent left them: put back, with the region format.
        let back = AgentFixes.restore(state, facts: facts(region: "zh-Hans_JP", languages: ours))
        XCTAssertEqual(back.steps, [
            FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_JP"), value: .text("zh-Hans_CN")),
            FixStep(fix: .regionFollowsExit, target: .preferredLanguages, original: .list(ours), value: .list(home)),
        ])
        XCTAssertEqual(Set(back.forget), [.regionFormat, .preferredLanguages])
        XCTAssertTrue(back.isClean)

        // The user changed them since: theirs stay, the change is reported and kept on record.
        let theirs = AgentFixes.restore(state, facts: facts(region: "zh-Hans_JP", languages: ["fr-FR", "en-JP"]))
        XCTAssertEqual(theirs.steps.map(\.target), [.regionFormat])
        XCTAssertEqual(theirs.conflicts.map(\.target), [.preferredLanguages])
        XCTAssertEqual(theirs.forget, [.regionFormat])

        // Back as they were by themselves: only forgotten. Unreadable: kept on record.
        XCTAssertEqual(AgentFixes.restore(state, facts: facts(region: "zh-Hans_CN", languages: home)).forget,
                       [.regionFormat, .preferredLanguages])
        XCTAssertEqual(AgentFixes.restore(state, facts: facts(region: "zh-Hans_JP", languages: nil)).unreadable, [.preferredLanguages])

        // Forgetting takes each from where it is kept.
        state.forget([.preferredLanguages])
        XCTAssertEqual(state.languages, FixRecord())
        XCTAssertFalse(state.nothingOnRecord)
        state.forget([.regionFormat])
        XCTAssertTrue(state.nothingOnRecord)
    }

    func testTheWindowSaysTheLanguagesRegionFollowsAndThatOpenAppsMayNeedARestart() {
        XCTAssertTrue(Strings.text(.regionNote, .en).contains("preferred languages"))
        XCTAssertTrue(Strings.text(.regionNote, .en).contains("may need a restart"))
        XCTAssertTrue(Strings.text(.regionNote, .zhHans).contains("首选语言"))
        XCTAssertTrue(Strings.text(.regionNote, .zhHans).contains("重新打开"))
        XCTAssertTrue(Strings.text(.fdRegion, .en).contains("preferred languages"))
        XCTAssertTrue(Strings.text(.fdRegion, .zhHans).contains("首选语言"))
    }

    func testNoLanguageIsPrinted() {
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(languages: home), state: state, exitCountry: "JP")
        state.recordBeforeWrite(steps, at: 100)
        let printed = "\(steps) \(state) \(state.languages) \(facts(languages: home)) \(FixValue.list(home))"
        for word in ["zh-Hans", "en-CN", "CN", "JP"] {
            XCTAssertFalse(printed.contains(word), word)
        }
    }
}
