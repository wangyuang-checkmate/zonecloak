import XCTest
@testable import ZCCore

/// Review of P-B (0.4.4): the appearance setting and the lines of where the Mac really is.
final class Review044PBTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// ci/smoke.sh runs `zonecloak environment --json` on every runner and asserts that the ids
    /// of its items are exactly its list (`assert got == ids, got`). On a runner the macOS probe
    /// (`EnvironmentProbe.collect`) fills none of the 0.4.4 readings, so the report the CLI prints
    /// is what `assess` makes of facts without them; since P-B it always ends with "findMy", and
    /// the smoke step "the environment check judged this runner" fails on every macOS.
    func testTheSmokeStepsListOfIdsIsWhatTheCLIPrintsOnARunner() throws {
        let smoke = try String(contentsOf: root.appendingPathComponent("ci/smoke.sh"), encoding: .utf8)
        let line = try XCTUnwrap(smoke.split(separator: "\n").first { $0.hasPrefix("ids = [") }, "the smoke step's list")
        let expected = line.split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        XCTAssertEqual(expected.count, 10)

        // As the probe reads a runner: no VPN, nothing of the 0.4.4 kind read.
        let facts = EnvironmentFacts(os: "27.0.1 (24A1)", sip: .enabled, systemZone: "America/Los_Angeles",
                                     storedCityZones: ["America/Los_Angeles"], locationServices: true, automaticZone: true,
                                     ipv4: .physical, ipv6: .physical, dns: [.physical], dnsBound: true,
                                     globalIPv6OutsideTunnel: false, computerNameLooksPersonal: false)
        let lines = EnvironmentCheck.assess(facts, target: nil, exitCountry: nil, language: .en)
        let json = EnvironmentCheck.json(lines, version: "0.4.4", os: facts.os)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let got = (object["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        XCTAssertEqual(got, expected, "ci/smoke.sh asserts got == ids")
    }

    /// Every other Chinese text of ZoneCloak calls Wi‑Fi "无线局域网", which is also the name of
    /// the pane in System Settings on a Mac in Chinese. The new Chinese texts say "Wi‑Fi", and the
    /// path of the saved networks' advice names a pane ("“系统设置”>“Wi‑Fi”") that a Mac in
    /// Chinese does not have.
    func testTheChineseTextsCallWiFiAsTheRestOfZoneCloakAndSystemSettingsDo() {
        let older = StringKey.allCases.prefix { $0 != .appearanceTitle }
        let olderZh = older.map { Strings.text($0, .zhHans) }
        XCTAssertFalse(olderZh.contains { $0.contains("Wi‑Fi") || $0.contains("Wi-Fi") }, "the convention before 0.4.4")
        XCTAssertTrue(olderZh.contains { $0.contains("“无线局域网”") }, "System Settings names the pane so")

        let placeKeys = StringKey.allCases.drop { $0 != .appearanceTitle }
        for key in placeKeys {
            let zh = Strings.text(key, .zhHans)
            XCTAssertFalse(zh.contains("Wi‑Fi") || zh.contains("Wi-Fi"), "\(key.rawValue): \(zh)")
        }
        XCTAssertTrue(Strings.text(.envAdviceSavedWiFi, .zhHans).contains("“系统设置”>“无线局域网”"),
                      Strings.text(.envAdviceSavedWiFi, .zhHans))
    }
}
