import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6 §2.2: "Turn off Wi‑Fi while protected" (`FixID.wifiOffWhileProtected`, `WiFiPower`).
final class WiFiPowerTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    private func facts(_ power: [String: Bool]?, wired: Bool? = true) -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.wifiPower = power
        facts.wiredUplink = wired
        return facts
    }

    private func decide(wanted: Bool = true, protection: Bool = true, _ facts: FixFacts, onRecord: Bool = false, probation: Bool = false,
                        laterVersion: Bool = false) -> WiFiPowerDecision {
        WiFiPower.decide(WiFiPowerInput(wanted: wanted, protectionEnabled: protection, facts: facts, onRecord: onRecord,
                                        laterVersion: laterVersion, probation: probation))
    }

    func testWiFiIsReadFromNetworksetup() {
        XCTAssertEqual(WiFiPower.power(airportPower: "Wi-Fi Power (en0): On\n"), true)
        XCTAssertEqual(WiFiPower.power(airportPower: "Wi-Fi Power (en1): Off"), false)
        XCTAssertNil(WiFiPower.power(airportPower: "en3 is not a Wi-Fi interface.\n** Error: Error obtaining wireless information."))
        let ports = """
            Hardware Port: Ethernet
            Device: en0
            Ethernet Address: 00:00:00:00:00:01

            Hardware Port: Wi-Fi
            Device: en1
            Ethernet Address: 00:00:00:00:00:02

            Hardware Port: Thunderbolt Bridge
            Device: bridge0
            """
        XCTAssertEqual(WiFiPower.interfaces(hardwarePorts: ports), ["en1"])
        XCTAssertEqual(WiFiPower.arguments(interface: "en1", on: false), ["-setairportpower", "en1", "off"])
        XCTAssertEqual(WiFiPower.arguments(interface: "en1", on: true), ["-setairportpower", "en1", "on"])
        XCTAssertNil(WiFiPower.arguments(interface: "en1; reboot", on: false))
    }

    func testWiFiGoesOffOnlyWhileProtectedAndWired() {
        XCTAssertEqual(decide(facts(["en1": true])), .apply(interfaces: ["en1"]))
        XCTAssertEqual(WiFiPower.steps(facts(["en1": true, "en2": false])),
                       [FixStep(fix: .wifiOffWhileProtected, target: .wifiPower(interface: "en1"), original: .flag(true), value: .flag(false))])
        // Never cut the Mac off: no wired network, no change, and the window says why.
        XCTAssertEqual(decide(facts(["en1": true], wired: false)), .wait(.noWiredNetwork))
        XCTAssertEqual(decide(facts(["en1": true], wired: nil)), .wait(.noWiredNetwork))
        XCTAssertEqual(WiFiPower.blocker(facts(["en1": true], wired: false)), .noWiredNetwork)
        XCTAssertNil(WiFiPower.blocker(facts(["en1": true])))
        XCTAssertEqual(WiFiPower.blocker(facts(nil)), .unreadable)
        XCTAssertEqual(decide(facts([:])), .wait(.noWiFi), "a runner without Wi‑Fi: only on the user's Mac")
        XCTAssertEqual(decide(facts(nil)), .wait(.unreadable))
        XCTAssertEqual(decide(facts(["en1": true]), probation: true), .wait(.probation))
        XCTAssertEqual(decide(facts(["en1": true]), laterVersion: true), .wait(.laterVersion))
        // Off already: in effect.
        let effect = decide(facts(["en1": false]), onRecord: true)
        XCTAssertEqual(effect, .inEffect)
        XCTAssertEqual(WiFiPower.status(effect, wanted: true, failures: 0), .applied)
        XCTAssertEqual(WiFiPower.status(.wait(.noWiredNetwork), wanted: true, failures: 0), .pending)
        XCTAssertEqual(WiFiPower.status(.wait(.noWiredNetwork), wanted: true, failures: 3), .cannotOnThisMac)
        XCTAssertNil(WiFiPower.status(.wait(.notWanted), wanted: false, failures: 0))
        // Protection off, the fix off: back to the original (three-way), or nothing to do.
        XCTAssertEqual(decide(protection: false, facts(["en1": false]), onRecord: true), .restore(.protectionOff))
        XCTAssertEqual(decide(wanted: false, facts(["en1": false]), onRecord: true), .restore(.notWanted))
        XCTAssertEqual(decide(protection: false, facts(["en1": true])), .wait(.protectionOff))
        XCTAssertEqual(decide(wanted: false, facts(["en1": true])), .wait(.notWanted))
        XCTAssertEqual(WiFiPower.waitReason(.wait(.protectionOff)), .protectionOff)
        XCTAssertNil(WiFiPower.waitReason(.inEffect))
    }

    func testWiFiIsNeverTurnedOnByItselfWhenTheWiredNetworkGoes() {
        // Applied, then the cable goes: Wi‑Fi stays off (turning it on would show the country code
        // the user asked to hide), the row says what to do.
        let lost = decide(facts(["en1": false], wired: false), onRecord: true)
        XCTAssertEqual(lost, .wait(.wiredLost))
        XCTAssertEqual(WiFiPower.status(lost, wanted: true, failures: 0), .pending)
        XCTAssertEqual(WiFiPower.waitReason(lost), .wiredLost)
        // The user turned it on meanwhile, still no cable: not turned off again (that would cut the Mac off).
        XCTAssertEqual(decide(facts(["en1": true], wired: false), onRecord: true), .wait(.wiredLost))
    }

    func testTheOriginalIsRecordedPerInterfaceBeforeTheWriteAndPutBackThreeWay() throws {
        var originals = HelperOriginals()
        let before = facts(["en1": true, "en2": false])
        let steps = WiFiPower.steps(before)
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), [], "nothing written before the original is on record")
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0))
        XCTAssertEqual(originals.wifiPower["en1"]?.value, true)
        XCTAssertNil(originals.wifiPower["en2"])
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)
        XCTAssertEqual(HelperFixes.command(for: steps[0]), .run(path: "/usr/sbin/networksetup", arguments: ["-setairportpower", "en1", "off"]))
        // Never overwritten while it stands: read again later, the value is ours.
        XCTAssertFalse(HelperFixes.keepOriginals(of: [FixStep(fix: .wifiOffWhileProtected, target: .wifiPower(interface: "en1"),
                                                              original: .flag(false), value: .flag(false))],
                                                 facts: before, in: &originals, at: t0 + 5))
        // Still off (ours): put back on.
        let off = facts(["en1": false, "en2": false])
        let record = HelperFixes.fixRecord(originals: originals, current: off)
        let restore = FixPlan.restore(record: record, current: off, fixes: [.wifiOffWhileProtected])
        XCTAssertEqual(restore.steps, [FixStep(fix: .wifiOffWhileProtected, target: .wifiPower(interface: "en1"), original: .flag(false),
                                               value: .flag(true))])
        XCTAssertEqual(HelperFixes.command(for: restore.steps[0]),
                       .run(path: "/usr/sbin/networksetup", arguments: ["-setairportpower", "en1", "on"]))
        // The user turned it on meanwhile: theirs, left, and forgotten.
        let on = facts(["en1": true, "en2": false])
        let theirs = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: on), current: on,
                                     fixes: [.wifiOffWhileProtected])
        XCTAssertEqual(theirs.steps, [])
        XCTAssertEqual(theirs.forget, [.wifiPower(interface: "en1")])
        HelperFixes.forget(theirs.forget, remaining: record, in: &originals)
        XCTAssertTrue(originals.wifiPower.isEmpty)
        // An interface that cannot be read now: kept on record, tried again.
        let unread = FixPlan.restore(record: record, current: facts(nil), fixes: [.wifiOffWhileProtected])
        XCTAssertEqual(unread.unreadable, [.wifiPower(interface: "en1")])
        XCTAssertEqual(FixTarget.wifiPower(interface: "en1").description, "Wi-Fi power of an interface")
    }

    func testTheWiFiOriginalsAreWrittenOnlyWhenPresentAndA045ReaderKeepsThem() throws {
        let empty = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(HelperOriginals())) as? [String: Any])
        XCTAssertNil(empty["wifiPower"])
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keepWiFiPower(true, interface: "en1", at: t0))
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        XCTAssertTrue(originals.recordedItems.contains("wifiPower"))
        XCTAssertNotNil(try JSONDecoder().decode(Reader045.self, from: data).unknown["wifiPower"])
        // A later version's form: kept as read, never acted on.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["wifiPower"] = ["en1": "a later shape"]
        var later = try JSONDecoder().decode(HelperOriginals.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(later.wifiPower.isEmpty)
        XCTAssertNotNil(later.unknownItems["wifiPower"])
        XCTAssertFalse(later.keepWiFiPower(true, interface: "en1", at: t0), "the later version's item is its own")
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(later)) as? [String: Any])
        XCTAssertEqual(again["wifiPower"] as? [String: String], ["en1": "a later shape"])
        XCTAssertFalse("\(originals)".contains("en1"))
        var described = facts(["en1": true])
        described.wiredUplink = true
        XCTAssertFalse("\(described)".contains("en1"))
    }
}
