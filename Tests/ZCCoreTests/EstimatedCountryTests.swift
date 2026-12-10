import XCTest
@testable import ZCCore

/// The country macOS worked out (0.4.5): countryd's cache, readable by any app (spike P6), compared
/// with the VPN location's country like the Wi‑Fi country code, and never shown.
final class EstimatedCountryTests: XCTestCase {
    private func lines(_ estimated: String?, exit: String?) -> [EnvironmentLine] {
        var facts = EnvironmentFacts()
        facts.estimatedCountry = estimated
        return EnvironmentCheck.assess(facts, target: nil, exitCountry: exit, language: .en).filter { $0.id == "estimatedCountry" }
    }

    func testAnotherCountryIsAWarningTheSameIsGoodAndNoneIsNoLine() {
        XCTAssertEqual(lines("CN", exit: "JP").map(\.verdict), [.attention])
        XCTAssertEqual(lines("jp", exit: "JP").map(\.verdict), [.good])
        XCTAssertEqual(lines("CN", exit: nil).map(\.verdict), [.info])
        XCTAssertEqual(lines("", exit: "JP"), [])
        XCTAssertEqual(lines(nil, exit: "JP"), [])
        XCTAssertEqual(lines("XYZ", exit: "JP"), [], "no country code: no line")
    }

    func testItComesRightAfterTheWiFiCountryAndNamesNoCountry() {
        XCTAssertEqual(Array(EnvironmentCheck.placeIDs.prefix(2)), ["wifiCountry", "estimatedCountry"])
        for line in lines("CN", exit: "JP") + lines("CN", exit: nil) {
            for text in [line.text, line.title ?? "", line.advice ?? ""] {
                XCTAssertFalse(text.contains("CN") || text.contains("China") || text.contains("JP"), text)
            }
        }
    }
}

final class EstimatedCountryCacheTests: XCTestCase {
    func testTheCacheIsReadForATwoLetterCountryUnderACountryKey() {
        XCTAssertEqual(EnvironmentCheck.estimatedCountry(cache: ["CountryCode": "cn", "Timestamp": 1]), "CN")
        XCTAssertEqual(EnvironmentCheck.estimatedCountry(cache: ["cache": ["lastCountry": ["code": "JP"]]]), "JP",
                       "nested under a key that names a country")
        XCTAssertEqual(EnvironmentCheck.estimatedCountry(cache: ["countries": ["DE", "FR"]]), "DE")
        XCTAssertNil(EnvironmentCheck.estimatedCountry(cache: ["Locale": "en", "Version": "US"]), "not under a country key")
        XCTAssertNil(EnvironmentCheck.estimatedCountry(cache: ["CountryCode": "China"]))
        XCTAssertNil(EnvironmentCheck.estimatedCountry(cache: [String: Any]()))
    }
}
