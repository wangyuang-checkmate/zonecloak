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
        FixPlan.regionScripts[language].map { $0.elsewhere[region] ?? $0.usual }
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

    /// End to end: an entry without a script, from every region to every exit country, keeps the
    /// script ICU reads in it.
    func testAnEntryWithoutAScriptKeepsItsScriptForEveryExitCountry() {
        for language in FixPlan.regionScripts.keys.sorted() {
            // Every region where the script differs, and two where it is the usual one.
            let special = Set(FixPlan.regionScripts[language]?.elsewhere.keys.map { $0 } ?? [])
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
