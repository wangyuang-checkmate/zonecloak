import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6: the undo list the helper writes next to its record, for an uninstall that finds the
/// helper program gone. bash 3.2 reads it line by line, so every line kind is checked here: its
/// exact form, the round trip, and that nothing a shell could misread ever reaches the file.
final class UndoListTests: XCTestCase {
    private let at: Timestamp = 1_700_000_000

    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    func testAnEmptyRecordGivesTheHeaderAlone() {
        XCTAssertEqual(UndoList.render(originals: HelperOriginals()), "zonecloak-undo 1\n")
        XCTAssertEqual(try UndoList.parse("zonecloak-undo 1\n"), UndoList.Parsed(lines: [], unknown: 0))
    }

    func testThePFAnchorLine() throws {
        var originals = HelperOriginals()
        originals.tunnelGuard = TunnelGuardEntry(token: "17179869185", interfaces: ["en0"], nodes: [], at: at)
        XCTAssertEqual(UndoList.render(originals: originals), "zonecloak-undo 1\npf-anchor\tcom.apple/251.ZoneCloakTunnel\t17179869185\n")
        // No token kept: the anchor is still flushed, no token released.
        originals.tunnelGuard = TunnelGuardEntry(token: nil, interfaces: ["en0"], nodes: [], at: at)
        XCTAssertEqual(UndoList.render(originals: originals), "zonecloak-undo 1\npf-anchor\tcom.apple/251.ZoneCloakTunnel\t-\n")
        // An entry that holds nothing (restored, kept only for its pause): no line.
        originals.tunnelGuard = TunnelGuardEntry(token: nil, interfaces: [], nodes: [], at: at, pausedUntil: at)
        XCTAssertEqual(UndoList.render(originals: originals), "zonecloak-undo 1\n")
        // A later helper's guard: its form is unknown, but flushing our own anchor is always safe.
        originals.tunnelGuard = nil
        originals.unknownItems["tunnelGuard"] = .object(["token": .string("1")])
        XCTAssertEqual(UndoList.render(originals: originals), "zonecloak-undo 1\npf-anchor\tcom.apple/251.ZoneCloakTunnel\t-\n")
        for line in [UndoLine.pfAnchor(anchor: TunnelGuard.anchor, token: "42"), .pfAnchor(anchor: TunnelGuard.anchor, token: nil)] {
            XCTAssertEqual(try UndoList.parse(UndoList.render([line])), UndoList.Parsed(lines: [line], unknown: 0))
        }
    }

    func testTheWiFiPowerLine() throws {
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keepWiFiPower(true, interface: "en1", at: at))
        XCTAssertTrue(originals.keepWiFiPower(false, interface: "en0", at: at))
        // One line per interface, in order; ours is always off.
        XCTAssertEqual(UndoList.render(originals: originals),
                       "zonecloak-undo 1\nwifi-power\ten0\toff\toff\nwifi-power\ten1\ton\toff\n")
        let lines = [UndoLine.wifiPower(interface: "en0", original: false, ours: false), .wifiPower(interface: "en1", original: true, ours: false)]
        XCTAssertEqual(try UndoList.parse(UndoList.render(originals: originals)), UndoList.Parsed(lines: lines, unknown: 0))
        // A later helper's Wi-Fi item: not ours to read, so not listed.
        var later = HelperOriginals()
        later.unknownItems["wifiPower"] = .object([:])
        XCTAssertEqual(UndoList.render(originals: later), "zonecloak-undo 1\n")
    }

    func testTheSMBLine() throws {
        let netBIOS = UndoLine.smb(key: .netBIOSName, original: "OFFICE-MAC", ours: ["MAC", "MAC-2"])
        let description = UndoLine.smb(key: .serverDescription, original: nil, ours: ["Mac"])
        XCTAssertEqual(UndoList.render([netBIOS, description]), "zonecloak-undo 1\n"
                       + "smb\tNetBIOSName\t\(b64("OFFICE-MAC"))\t\(b64("MAC")),\(b64("MAC-2"))\n"
                       + "smb\tServerDescription\t-\t\(b64("Mac"))\n")
        XCTAssertEqual(try UndoList.parse(UndoList.render([netBIOS, description])), UndoList.Parsed(lines: [netBIOS, description], unknown: 0))
        // Nothing counts as ours: nothing could be put back, no line.
        XCTAssertEqual(UndoList.render([.smb(key: .netBIOSName, original: "X", ours: [])]), "zonecloak-undo 1\n")
    }

    func testTheUserDefaultsLine() throws {
        let line = UndoLine.defaultsUser(uid: 501, domain: "com.google.Chrome", key: "WebRtcIPHandlingPolicy",
                                         original: nil, ours: ["disable_non_proxied_udp"])
        XCTAssertEqual(UndoList.render([line]), "zonecloak-undo 1\n"
                       + "defaults-user\t501\tcom.google.Chrome\tWebRtcIPHandlingPolicy\t-\t\(b64("disable_non_proxied_udp"))\n")
        let kept = UndoLine.defaultsUser(uid: 501, domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled", original: "a b\tc\n", ours: ["1"])
        XCTAssertEqual(try UndoList.parse(UndoList.render([line, kept])), UndoList.Parsed(lines: [line, kept], unknown: 0))
        // The shell runs `defaults` with the domain and key as they are: anything but a plain
        // identifier is left out, as is root's own domain (the shell's user step is for a user).
        for bad in [UndoLine.defaultsUser(uid: 501, domain: "com.google.Chrome; rm", key: "K", original: nil, ours: ["x"]),
                    .defaultsUser(uid: 501, domain: "com.google.Chrome", key: "K\tL", original: nil, ours: ["x"]),
                    .defaultsUser(uid: 501, domain: "-", key: "K", original: nil, ours: ["x"]),
                    .defaultsUser(uid: 0, domain: "com.google.Chrome", key: "K", original: nil, ours: ["x"]),
                    .defaultsUser(uid: -1, domain: "com.google.Chrome", key: "K", original: nil, ours: ["x"])] {
            XCTAssertEqual(UndoList.render([bad]), "zonecloak-undo 1\n")
        }
    }

    func testTheChromeCountryLine() throws {
        let line = UndoLine.chromeCountry(key: "variations_country", original: #""de""#)
        XCTAssertEqual(UndoList.render([line]), "zonecloak-undo 1\nchrome-country\tvariations_country\t\(b64(#""de""#))\n")
        XCTAssertEqual(try UndoList.parse(UndoList.render([line])), UndoList.Parsed(lines: [line], unknown: 0))
        XCTAssertEqual(UndoList.render([.chromeCountry(key: "variations country", original: "1")]), "zonecloak-undo 1\n")
    }

    func testAnythingAShellCouldMisreadIsLeftOut() {
        for bad in [UndoLine.pfAnchor(anchor: "com.apple/251 x", token: nil),
                    .pfAnchor(anchor: "-", token: nil),
                    .pfAnchor(anchor: TunnelGuard.anchor, token: "12 34"),
                    .pfAnchor(anchor: TunnelGuard.anchor, token: "-1"),
                    .wifiPower(interface: "en0;x", original: true, ours: false),
                    .wifiPower(interface: "", original: true, ours: false),
                    // An empty value would be an empty field, which reads as a missing one.
                    .smb(key: .serverDescription, original: "", ours: ["x"]),
                    .defaultsUser(uid: 501, domain: "d", key: "k", original: nil, ours: ["x", ""]),
                    .chromeCountry(key: "variations_country", original: "")] {
            XCTAssertEqual(UndoList.render([bad]), "zonecloak-undo 1\n", "\(bad)")
        }
        // Values are base64: a TAB, a newline or a space in one never splits a line.
        let line = UndoLine.smb(key: .serverDescription, original: "a\tb\nc d", ours: ["e\nf"])
        let text = UndoList.render([line])
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertFalse(text.split(separator: "\n").dropFirst().contains { $0.contains(" ") })
    }

    func testParsingCountsWhatItDoesNotKnowAndRefusesAnotherHeader() throws {
        let text = "zonecloak-undo 1\nwifi-power\ten0\ton\toff\nprinter\tx\nwifi-power\ten0\tmaybe\toff\nsmb\tNetBIOSName\t***\t-\n\n"
        XCTAssertEqual(try UndoList.parse(text), UndoList.Parsed(lines: [.wifiPower(interface: "en0", original: true, ours: false)], unknown: 3))
        XCTAssertThrowsError(try UndoList.parse("zonecloak-undo 2\n"))
        XCTAssertThrowsError(try UndoList.parse(""))
        XCTAssertThrowsError(try UndoList.parse("wifi-power\ten0\ton\toff\n"))
    }

    func testNoValueReachesADescription() {
        let line = UndoLine.smb(key: .netBIOSName, original: "OFFICE-MAC", ours: ["MAC"])
        XCTAssertEqual("\(line)", "undo line (smb)")
        XCTAssertTrue(Mirror(reflecting: line).children.isEmpty)
        XCTAssertEqual("\(UndoLine.chromeCountry(key: "variations_country", original: #""de""#))", "undo line (chrome-country)")
    }
}
