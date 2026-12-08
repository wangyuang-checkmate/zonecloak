import XCTest
@testable import ZCCore

/// The script of a preferred language without one stays what it was for every exit country
/// (security review 0.4.1): `FixPlan.regionScripts` is checked against ICU's likely subtags (CLDR),
/// the oracle the macOS layer's own reading goes by, over every ISO 639 language ICU knows and every
/// ISO 3166 region. Foundation's `Locale` on Linux is ICU's.
final class PreferredLanguagesScriptTests: XCTestCase {

    /// The script ICU gives a tag (its likely subtags); `nil` when it gives none.
    private static func oracle(_ tag: String) -> String? {
        let parts = Locale.Language(identifier: tag).maximalIdentifier.split(separator: "-")
        guard parts.count >= 2, parts[1].count == 4 else { return nil }
        // Arabic in its Nastaliq form, which newer CLDR gives for Punjabi in Pakistan, is the
        // Arabic script ("pa_Arab" is the locale): the table writes "Arab".
        return parts[1] == "Aran" ? "Arab" : String(parts[1])
    }

    private static let regions: [String] = Locale.Region.isoRegions.map(\.identifier)
        .filter { $0.count == 2 && $0.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 } }
        .sorted()

    /// The script the table gives `language` in `region`.
    private static func table(_ language: String, _ region: String) -> String? {
        FixPlan.scripts(of: language).map { $0.elsewhere[region] ?? $0.usual }
    }

    func testTheOracleIsThere() {
        XCTAssertGreaterThan(Self.regions.count, 240, "ISO 3166 regions")
        XCTAssertEqual(Self.oracle("zh-TW"), "Hant")
        XCTAssertEqual(Self.oracle("zh-GB"), "Hant")
        XCTAssertEqual(Self.oracle("zh-CN"), "Hans")
    }

    func testTheTableGivesICUsScriptForEveryLanguageInItAndEveryRegion() {
        for (language, scripts) in FixPlan.regionScripts {
            XCTAssertEqual(Self.oracle(language), scripts.usual, language)
            for region in Self.regions {
                XCTAssertEqual(Self.table(language, region), Self.oracle(language + "-" + region), "\(language)-\(region)")
            }
            for region in scripts.elsewhere.keys {
                XCTAssertTrue(Self.regions.contains(region), "\(language): \(region) is no ISO 3166 region")
            }
        }
    }

    func testNoLanguageWhoseScriptFollowsTheRegionIsMissingFromTheTable() {
        // ISO 639 as ICU lists it, the languages of ICU's locales, and those the review named.
        let named = ["zh", "sr", "uz", "pa", "az", "mn", "kk", "ms", "sd", "ha", "ku", "bs", "ff", "ks", "shi", "vai", "yue", "tg", "ky", "tk"]
        let known = Locale.LanguageCode.isoLanguageCodes.map(\.identifier)
            + Locale.availableIdentifiers.compactMap { $0.split(separator: "_").first.map(String.init) } + named
        let languages = Set(known).filter { (2...3).contains($0.count) && $0 != "und" }.sorted()
        XCTAssertGreaterThan(languages.count, 150)
        var missing: [String] = []
        for language in languages where FixPlan.regionScripts[language] == nil {
            let usual = Self.oracle(language)
            if let region = Self.regions.first(where: { Self.oracle(language + "-" + $0) != usual }) {
                missing.append("\(language)-\(region)")
            }
        }
        XCTAssertEqual(missing, [], "languages whose script follows the region, missing from FixPlan.regionScripts")
    }

    /// Every two- and three-letter code ICU reads (security review 0.4.1): ISO 639-2 codes ICU takes
    /// for a two-letter language ("zho" for "zh") and languages missing from ICU's list of ISO 639
    /// ("unr", Mundari) included. Swept over every region, on every core (about 15 s).
    func testNoLanguageCodeWhoseScriptFollowsTheRegionIsMissingFromTheTable() {
        let letters = (97...122).map { String(UnicodeScalar(UInt8($0))) }
        var codes: [String] = []
        for a in letters {
            for b in letters {
                codes.append(a + b)
                codes += letters.map { a + b + $0 }
            }
        }
        let regions = Self.regions
        let lock = NSLock()
        var missing: [String] = []
        var wrong: [String] = []
        DispatchQueue.concurrentPerform(iterations: codes.count) { index in
            let code = codes[index]
            guard code != "und" else { return }
            let usual = Self.oracle(code)
            if let scripts = FixPlan.scripts(of: code) {
                // In the table: the table's script in every region.
                let off = regions.filter { (scripts.elsewhere[$0] ?? scripts.usual) != Self.oracle(code + "-" + $0) }
                if !off.isEmpty || usual != scripts.usual { lock.withLock { wrong.append("\(code): \(off)") } }
            } else if let region = regions.first(where: { Self.oracle(code + "-" + $0) != usual }) {
                lock.withLock { missing.append("\(code)-\(region)") }
            }
        }
        XCTAssertEqual(missing.sorted(), [], "codes whose script follows the region, missing from FixPlan.regionScripts")
        // The bibliographic codes are in the table for readers that take them as their language;
        // this ICU does not (see `FixPlan.languageSynonyms`).
        XCTAssertEqual(wrong.filter { !Self.bibliographic.contains(String($0.prefix(3))) }.sorted(), [],
                       "codes the table gives another script than ICU")
    }

    /// The bibliographic codes in `FixPlan.languageSynonyms`, which this ICU does not read as their language.
    private static let bibliographic: Set<String> = ["chi", "may", "scc"]

    func testTheISO6392CodesOfTheTablesLanguagesKeepTheirScript() {
        XCTAssertEqual(FixPlan.preferredLanguages(["zho-CN"], country: "GB"), ["zho-Hans-GB"])
        XCTAssertEqual(FixPlan.preferredLanguages(["ZHO-tw"], country: "JP"), ["ZHO-Hant-JP"])
        XCTAssertEqual(FixPlan.preferredLanguages(["srp-RS"], country: "ME"), ["srp-Cyrl-ME"])
        XCTAssertEqual(FixPlan.preferredLanguages(["unr-IN"], country: "NP"), ["unr-Beng-NP"])
        XCTAssertEqual(FixPlan.preferredLanguages(["chi-CN"], country: "GB"), ["chi-Hans-GB"], "the bibliographic code too")
        XCTAssertEqual(FixPlan.preferredLanguages(["zho-CN"], country: "JP"), ["zho-JP"], "no script where none is needed")
        for (code, language) in FixPlan.languageSynonyms {
            XCTAssertEqual(code.count, 3, code)
            XCTAssertNotNil(FixPlan.regionScripts[language], "\(code): \(language) is in the table")
            if !Self.bibliographic.contains(code) {
                XCTAssertEqual(Locale.Language(identifier: code).maximalIdentifier.split(separator: "-").first.map(String.init), language,
                               "ICU reads \(code) as \(language)")
            }
        }
    }

    /// End to end: an entry without a script, from every region to every exit country, keeps the
    /// script ICU reads in it.
    func testAnEntryWithoutAScriptKeepsItsScriptForEveryExitCountry() {
        let codes = FixPlan.regionScripts.keys.sorted() + FixPlan.languageSynonyms.keys.filter { !Self.bibliographic.contains($0) }.sorted()
        for language in codes {
            // Every region where the script differs, and two where it is the usual one.
            let special = Set(FixPlan.scripts(of: language)?.elsewhere.keys.map { $0 } ?? [])
            let froms = Array(special) + Self.regions.filter { !special.contains($0) }.prefix(2)
            for from in froms {
                let entry = language + "-" + from
                let before = Self.oracle(entry)
                for to in Self.regions where FixPlan.countryCode(to) != nil {   // not "EU", "ZZ": no country
                    guard let out = FixPlan.preferredLanguages([entry], country: to).first else { return XCTFail(entry) }
                    XCTAssertEqual(Self.oracle(out), before, "\(entry) to \(to) became \(out)")
                    XCTAssertTrue(out.hasSuffix("-" + to), out)
                }
            }
        }
    }

    func testAScriptIsWrittenOutOnlyWhereTheNewRegionWouldImplyAnother() {
        XCTAssertEqual(FixPlan.preferredLanguages(["zh-CN"], country: "JP"), ["zh-JP"])
        XCTAssertEqual(FixPlan.preferredLanguages(["zh-CN"], country: "GB"), ["zh-Hans-GB"])
        XCTAssertEqual(FixPlan.preferredLanguages(["zh-GB"], country: "CN"), ["zh-Hant-CN"])
        XCTAssertEqual(FixPlan.preferredLanguages(["yue-HK"], country: "CN"), ["yue-Hant-CN"])
        XCTAssertEqual(FixPlan.preferredLanguages(["sr-RS"], country: "RU"), ["sr-Cyrl-RU"])
        XCTAssertEqual(FixPlan.preferredLanguages(["uz-UZ"], country: "CN"), ["uz-Latn-CN"])
        XCTAssertEqual(FixPlan.preferredLanguages(["pa-PK"], country: "JP"), ["pa-Arab-JP"])
        XCTAssertEqual(FixPlan.preferredLanguages(["sr-Latn-RS"], country: "RU"), ["sr-Latn-RU"], "a script named stays as named")
    }
}
