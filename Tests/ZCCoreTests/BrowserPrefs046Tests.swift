import XCTest
@testable import ZCCore

/// 0.4.6 (spec §2.5): the hidden `browser-prefs` subcommand of the app's binary, which the helper
/// runs as the user (`sudo -u <owner>`) for the file work in the user's home, and the Chrome
/// country reset it carries out. ZCCore holds the protocol (strict, bounded) and the edits of
/// Chrome's Local State; the app only reads and writes the file, the helper only runs it.
final class BrowserPrefs046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    /// A Local State as the spike found it (Q5): the country Chrome remembered, in three keys,
    /// among everything else, numbers and nested objects included.
    private let localState = #"{"browser":{"enabled_labs_experiments":[],"last_redirect_origin":""},"profile":{"info_cache":{"Default":{"name":"Person 1","avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"}}},"user_experience_metrics":{"low_entropy_source3":1234,"stability":{"exited_cleanly":true}},"variations_country":"jp","variations_permanent_consistency_country":["131.0.6778.86","jp"],"variations_safe_seed_session_consistency_country":"jp","x":1.5e3}"#

    // MARK: - The values

    func testCountryValuesAreTwoLettersOrAVersionWithTwoLetters() {
        XCTAssertEqual(ChromeCountryValue(json: .string("jp")), .code("jp"))
        XCTAssertEqual(ChromeCountryValue(json: .array([.string("131.0.6778.86"), .string("JP")])), .consistency(version: "131.0.6778.86", code: "JP"))
        XCTAssertNil(ChromeCountryValue(json: .string("jpn")))
        XCTAssertNil(ChromeCountryValue(json: .string("j1")))
        XCTAssertNil(ChromeCountryValue(json: .number("1")))
        XCTAssertNil(ChromeCountryValue(json: .array([.string("1.0 beta"), .string("jp")])))
        XCTAssertNil(ChromeCountryValue(json: .array([.string("131.0"), .string("jp"), .string("x")])))
        XCTAssertNil(ChromeCountryValue(json: .array([.string(String(repeating: "1", count: 40)), .string("jp")])))
        // Never shows the code.
        XCTAssertFalse(String(describing: ChromeCountryValue.code("jp")).contains("jp"))
        XCTAssertTrue(Mirror(reflecting: ChromeCountryValue.code("jp")).children.isEmpty)
    }

    // MARK: - Local State

    func testTheCountryIsReadFromLocalState() {
        let found = BrowserPrefs.chromeCountry(localState: bytes(localState))
        XCTAssertEqual(found?["variations_country"], .code("jp"))
        XCTAssertEqual(found?["variations_permanent_consistency_country"], .consistency(version: "131.0.6778.86", code: "jp"))
        XCTAssertEqual(found?.count, 3)
        XCTAssertEqual(BrowserPrefs.chromeCountry(localState: bytes("{}")), [:])
        XCTAssertNil(BrowserPrefs.chromeCountry(localState: bytes("{not json")))
        XCTAssertNil(BrowserPrefs.chromeCountry(localState: bytes("[1]")), "not an object")
        // A key of another shape: nothing is read (and nothing will be removed).
        XCTAssertNil(BrowserPrefs.chromeCountry(localState: bytes(#"{"variations_country":{"a":1}}"#)))
    }

    func testRemovingTakesOutOnlyTheThreeKeysAndKeepsEverythingElseByteForByte() throws {
        let result = try XCTUnwrap(BrowserPrefs.removingChromeCountry(localState: bytes(localState)))
        XCTAssertEqual(result.removed.count, 3)
        let text = String(decoding: result.edited, as: UTF8.self)
        XCTAssertFalse(text.contains("variations_"))
        // Numbers stay as written, nested objects and their order as they were.
        XCTAssertTrue(text.contains(#""x":1.5e3"#))
        XCTAssertTrue(text.contains(#""low_entropy_source3":1234"#))
        XCTAssertTrue(text.hasPrefix(#"{"browser":{"enabled_labs_experiments":[],"last_redirect_origin":""}"#))
        XCTAssertEqual(BrowserPrefs.chromeCountry(localState: result.edited), [:])
        // Nothing there: nothing removed, nothing to write.
        XCTAssertEqual(BrowserPrefs.removingChromeCountry(localState: result.edited)?.removed, [:])
    }

    func testStringsAreWrittenBackEscaped() throws {
        let odd = #"{"a":"quote \" backslash \\ tab \t newline \n ü 中 \u0001","variations_country":"us"}"#
        let result = try XCTUnwrap(BrowserPrefs.removingChromeCountry(localState: bytes(odd)))
        let back = try XCTUnwrap(StrictJSON.parse(result.edited))
        XCTAssertEqual(back["a"]?.string, "quote \" backslash \\ tab \t newline \n ü 中 \u{01}")
        XCTAssertNil(back["variations_country"])
    }

    /// Three-way: a key goes back only while it is absent; one Chrome wrote again since is
    /// Chrome's, and stays.
    func testRestoringPutsBackOnlyWhatIsStillAbsent() throws {
        let removed = try XCTUnwrap(BrowserPrefs.removingChromeCountry(localState: bytes(localState)))
        let back = try XCTUnwrap(BrowserPrefs.restoringChromeCountry(removed.removed, localState: removed.edited))
        XCTAssertEqual(Set(back.restored), Set(BrowserPrefs.chromeCountryKeys))
        XCTAssertEqual(BrowserPrefs.chromeCountry(localState: back.edited), removed.removed)

        // Chrome relaunched and wrote the country of the time again into one key.
        var relaunched = removed.edited
        relaunched.removeLast()
        relaunched += bytes(#","variations_country":"de"}"#)
        let partly = try XCTUnwrap(BrowserPrefs.restoringChromeCountry(removed.removed, localState: relaunched))
        XCTAssertEqual(Set(partly.restored), ["variations_permanent_consistency_country", "variations_safe_seed_session_consistency_country"])
        XCTAssertEqual(BrowserPrefs.chromeCountry(localState: partly.edited)?["variations_country"], .code("de"))
        // A key that is not one of the three is never written.
        XCTAssertNil(BrowserPrefs.restoringChromeCountry(["profile": .code("jp")], localState: removed.edited))
    }

    func testLocalStateIsBounded() {
        let big = [UInt8](repeating: 0x20, count: BrowserPrefs.maxLocalStateBytes + 1)
        XCTAssertNil(BrowserPrefs.chromeCountry(localState: big))
        XCTAssertNil(BrowserPrefs.removingChromeCountry(localState: big))
    }

    // MARK: - Chrome running

    func testChromeRunsWhenItsProgramIsInTheProcessTable() {
        XCTAssertTrue(BrowserPrefs.chromeRunning(processPaths: ["/sbin/launchd", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"]))
        XCTAssertTrue(BrowserPrefs.chromeRunning(processPaths: ["/Users/a/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"]))
        XCTAssertFalse(BrowserPrefs.chromeRunning(processPaths: ["/Applications/Safari.app/Contents/MacOS/Safari"]))
        // A path that cannot be read might be Chrome: the reset is refused then too.
        XCTAssertTrue(BrowserPrefs.chromeRunning(processPaths: [nil]))
        XCTAssertFalse(BrowserPrefs.chromeRunning(processPaths: []))
    }

    // MARK: - The protocol

    func testTheArgumentsNameTheSubcommandAndTheAction() {
        XCTAssertEqual(BrowserPrefsAction.readChromeCountry.arguments, ["browser-prefs", "chrome-country-read"])
        XCTAssertEqual(BrowserPrefsAction(arguments: ["browser-prefs", "chrome-country-remove"]), .removeChromeCountry)
        XCTAssertNil(BrowserPrefsAction(arguments: ["browser-prefs", "chrome-country-remove", "extra"]))
        XCTAssertNil(BrowserPrefsAction(arguments: ["browser-prefs", "rm"]))
    }

    func testARequestRoundTripsAndDecodesStrictly() throws {
        let request = BrowserPrefsRequest(action: .restoreChromeCountry, values: ["variations_country": .code("jp")])
        let data = request.encoded()
        XCTAssertLessThanOrEqual(data.count, BrowserPrefs.maxRequestBytes)
        XCTAssertEqual(BrowserPrefsRequest(decoding: data), request)
        // Unknown member, unknown action, a key that is not one of the three, a bad value, too long.
        XCTAssertNil(BrowserPrefsRequest(decoding: bytes(#"{"action":"chrome-country-read","values":{},"more":1}"#)))
        XCTAssertNil(BrowserPrefsRequest(decoding: bytes(#"{"action":"rm","values":{}}"#)))
        XCTAssertNil(BrowserPrefsRequest(decoding: bytes(#"{"action":"chrome-country-restore","values":{"profile":"jp"}}"#)))
        XCTAssertNil(BrowserPrefsRequest(decoding: bytes(#"{"action":"chrome-country-restore","values":{"variations_country":"jpn"}}"#)))
        XCTAssertNil(BrowserPrefsRequest(decoding: bytes(#"{"action":"chrome-country-read"}"#)), "values are always there")
        XCTAssertNil(BrowserPrefsRequest(decoding: [UInt8](repeating: 0x20, count: BrowserPrefs.maxRequestBytes + 1)))
    }

    func testAResponseRoundTripsAndDecodesStrictly() throws {
        let response = BrowserPrefsResponse(outcome: .done, values: ["variations_country": .code("jp"),
                                                                     "variations_permanent_consistency_country": .consistency(version: "1.2", code: "jp")],
                                            restored: [])
        XCTAssertEqual(BrowserPrefsResponse(decoding: response.encoded()), response)
        XCTAssertEqual(BrowserPrefsResponse(decoding: BrowserPrefsResponse(outcome: .noFile, values: [:], restored: []).encoded())?.outcome, .noFile)
        XCTAssertNil(BrowserPrefsResponse(decoding: bytes(#"{"outcome":"done","values":{},"restored":[],"path":"/Users/a"}"#)),
                     "nothing beyond the fields: a path would be a value")
        XCTAssertNil(BrowserPrefsResponse(decoding: bytes(#"{"outcome":"done","values":{},"restored":["profile"]}"#)))
        XCTAssertNil(BrowserPrefsResponse(decoding: bytes(#"{"outcome":"done","values":{"variations_country":"jp","variations_country":"de"},"restored":[]}"#)),
                     "a key twice")
        XCTAssertNil(BrowserPrefsResponse(decoding: [UInt8](repeating: 0x20, count: BrowserPrefs.maxResponseBytes + 1)))
        XCTAssertFalse(String(describing: response).contains("jp"))
        XCTAssertTrue(Mirror(reflecting: response).children.isEmpty)
    }

    // MARK: - The reset's record (root)

    func testTheOriginalsAreRecordedOnceAndNeverOverwritten() throws {
        let found: [String: ChromeCountryValue] = ["variations_country": .code("jp")]
        let entry = try XCTUnwrap(ChromeCountryReset.entryBeforeRemove(existing: nil, found: found, at: t0))
        XCTAssertEqual(entry.values, found)
        // A second reset after Chrome wrote another country: the first original stays, and a key
        // Chrome wrote for the first time since is no original (review of 0.4.6).
        let again = ChromeCountryReset.entryBeforeRemove(existing: entry, found: ["variations_country": .code("de"),
                                                                                   "variations_safe_seed_session_consistency_country": .code("de")], at: t0 + 5)
        XCTAssertEqual(again?.values["variations_country"], .code("jp"))
        XCTAssertNil(again?.values["variations_safe_seed_session_consistency_country"])
        XCTAssertEqual(again?.at, t0)
        // Nothing found and nothing on record: nothing to record (and nothing to remove).
        XCTAssertNil(ChromeCountryReset.entryBeforeRemove(existing: nil, found: [:], at: t0))
    }

    func testTheEntryRoundTripsInTheRecordAndKeepsWhatALaterVersionAdded() throws {
        var originals = HelperOriginals()
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(originals), as: UTF8.self).contains("browserCountry"))
        originals.browserCountry = ChromeCountryReset.entryBeforeRemove(existing: nil, found: ["variations_country": .code("jp")], at: t0)
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        let later = Data(#"{"ipv6Modes":{},"browserCountry":{"json":"{\"variations_country\":\"jp\"}","at":1800000000,"profile":"x"}}"#.utf8)
        let read = try JSONDecoder().decode(HelperOriginals.self, from: later)
        XCTAssertEqual(read.browserCountry?.values, ["variations_country": .code("jp")])
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("profile"))
        // A key that is not one of the three, or a value of another shape: unreadable, kept as read, never acted on.
        let odd = Data(#"{"ipv6Modes":{},"browserCountry":{"json":"{\"profile\":\"jp\"}","at":1800000000}}"#.utf8)
        let unread = try JSONDecoder().decode(HelperOriginals.self, from: odd)
        XCTAssertNil(unread.browserCountry)
        XCTAssertNotNil(unread.unknownItems["browserCountry"])
        XCTAssertFalse(String(describing: originals).contains("jp"))
    }

    func testTheRestoreIsThreeWay() throws {
        let entry = try XCTUnwrap(ChromeCountryReset.entryBeforeRemove(existing: nil, found: ["variations_country": .code("jp"),
                                                                                              "variations_permanent_consistency_country": .consistency(version: "1.2", code: "jp")], at: t0))
        // Still absent: both go back.
        let both = ChromeCountryReset.restore(entry: entry, current: [:])
        XCTAssertEqual(both, .putBack(entry.values))
        // Chrome wrote one again: that one is Chrome's.
        let one = ChromeCountryReset.restore(entry: entry, current: ["variations_country": .code("de")])
        XCTAssertEqual(one, .putBack(["variations_permanent_consistency_country": .consistency(version: "1.2", code: "jp")]))
        // All there again: nothing to write, the entry goes.
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: ["variations_country": .code("de"),
                                                                          "variations_permanent_consistency_country": .consistency(version: "2", code: "de")]),
                       .nothingLeft)
        // Not readable (or Chrome runs): kept on record, tried again.
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: nil), .unreadable)
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: [:], chromeRunning: true), .chromeRunning)
    }

    /// The reset itself: refused while Chrome runs; the record first, then the removal.
    func testTheResetDecision() {
        XCTAssertEqual(ChromeCountryReset.decide(chromeRunning: true), .refuse(.chromeRunning))
        XCTAssertEqual(ChromeCountryReset.decide(chromeRunning: nil), .refuse(.chromeRunning), "not known is not closed")
        XCTAssertEqual(ChromeCountryReset.decide(chromeRunning: false), .readRecordRemove)
    }
}
