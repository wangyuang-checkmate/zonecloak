import XCTest
@testable import ZCCore

/// The edges of the fix plan: names the system numbers, unknown and boundary inputs, the order of
/// what the macOS layer reports, and what a restore refuses to touch.
final class FixPlanAdversarialTests: XCTestCase {
    private func named(_ computer: String, _ local: String, host: String? = nil, family: String? = "MacBook Pro") -> FixFacts {
        FixFacts(uplinkHasIPv4: true, names: .init(computerName: computer, localHostName: local, hostName: host), modelFamily: family)
    }

    // MARK: - Names the system numbers

    func testAGenericNameTheSystemNumberedBecauseAnotherMacHasItNeedsNoStep() {
        // A generic name is the same on many Macs: macOS numbers it when another device on the
        // network has it already ("MacBook Pro (2)", "MacBook-Pro-2"). Setting it back would only
        // make the system number it again, at every check of the fixes, while the numbered name
        // gives away no more than the plain one.
        let host = "MacBook-Pro"
        XCTAssertEqual(FixPlan.plan(current: named("MacBook Pro (2)", "MacBook-Pro-2", host: host), wanted: [.genericComputerName],
                                    exitCountry: nil), [])
        XCTAssertEqual(FixPlan.plan(current: named("MacBook Pro (12)", "MacBook-Pro", host: host), wanted: [.genericComputerName],
                                    exitCountry: nil), [])
        XCTAssertEqual(FixPlan.blockers(current: named("MacBook Pro (2)", "MacBook-Pro-2"), wanted: [.genericComputerName], exitCountry: nil), [])
        // Only the system's own numbering of the generic name counts: anything else is renamed.
        for (computer, local) in [("MacBook Pro (Anna)", "MacBook-Pro-Anna"), ("MacBook Pro (02)", "MacBook-Pro-02"),
                                  ("MacBook Pro 2", "MacBook-Pro2"), ("MacBook Pro ()", "MacBook-Pro-"), ("Anna (2)", "Anna-2"),
                                  ("MacBook Air (2)", "MacBook-Air-2")] {
            XCTAssertEqual(FixPlan.plan(current: named(computer, local, host: host), wanted: [.genericComputerName], exitCountry: nil)
                            .map(\.target), [.computerName, .localHostName], computer)
        }
        // A host name is not numbered by the system: it is set to the plain local host name.
        XCTAssertEqual(FixPlan.plan(current: named("MacBook Pro (2)", "MacBook-Pro-2", host: "annas-mbp"), wanted: [.genericComputerName],
                                    exitCountry: nil),
                       [FixStep(fix: .genericComputerName, target: .hostName, original: .text("annas-mbp"), value: .text("MacBook-Pro"))])
    }

    func testRestoreLeavesANameTheSystemNumberedSinceAndReportsIt() {
        // Restore puts back only what still holds exactly the helper's value: a name numbered
        // since is reported, never overwritten (it is generic either way).
        let before = named("Anna's MacBook Pro", "Annas-MacBook-Pro", host: "annas-mbp")
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var record = FixRecord()
        record.record(steps, at: 100)
        var now = before.after(steps)
        now.names = .init(computerName: "MacBook Pro (2)", localHostName: "MacBook-Pro-2", hostName: "MacBook-Pro")
        XCTAssertEqual(FixPlan.plan(current: now, wanted: [.genericComputerName], exitCountry: nil), [])
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.steps, [FixStep(fix: .genericComputerName, target: .hostName, original: .text("MacBook-Pro"),
                                               value: .text("annas-mbp"))], "the host name is never numbered: it is the helper's")
        XCTAssertEqual(restore.conflicts.map(\.target), [.computerName, .localHostName])
        XCTAssertEqual(restore.forget, [.hostName])
    }

    // MARK: - Unknown and boundary inputs

    func testAnIPv6OnlyNetworkIsSaidEvenWhenTheServicesCannotBeRead() {
        // The network decides first: on a network without IPv4 nothing is to be done whatever the
        // services say, and "unreadable" would send the user looking in the wrong place.
        let facts = FixFacts(networkServices: nil, uplinkHasIPv4: false)
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: nil),
                       [FixBlocker(fix: .ipv6OffOnPhysical, reason: .ipv6OnlyNetwork)])
    }

    func testTheLocalHostNameIsCutAtSixtyThreeCharactersWithoutAHyphenAtTheEnd() {
        XCTAssertEqual(FixPlan.localHostName(from: String(repeating: "a", count: 63) + " b"), String(repeating: "a", count: 63))
        XCTAssertEqual(FixPlan.localHostName(from: String(repeating: "a", count: 62) + " b"), String(repeating: "a", count: 62))
        XCTAssertEqual(FixPlan.localHostName(from: String(repeating: "a", count: 61) + " b"), String(repeating: "a", count: 61) + "-b")
        XCTAssertEqual(FixPlan.localHostName(from: "-Mac  mini-"), "Mac-mini")
    }

    func testACountryCodeIsTwoLettersOfAnyCaseAndACountry() {
        XCTAssertEqual(FixPlan.countryCode("jP"), "JP")
        for raw in ["J", "JPN", "J ", " JP", "ＪＰ", "Zz", "xX", "eu", "Ap", "1A"] as [String?] + [nil] {
            XCTAssertNil(FixPlan.countryCode(raw), raw ?? "nil")
        }
    }

    func testARegionFormatInAnyOfItsSpellingsKeepsItsLanguageAndScript() {
        XCTAssertEqual(FixPlan.regionFormat(keeping: "zh-Hans-CN", country: "JP"), "zh-Hans_JP")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "ZH_hans_cn@calendar=chinese", country: "jp"), "zh-Hans_JP")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "en-US-u-rg-cnzzzz", country: "GB"), "en_GB")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "yue_Hant_HK", country: "TW"), "yue-Hant_TW")
        for format in ["C", "POSIX", "@rg=cnzzzz", "_CN", "e1_US"] {
            XCTAssertNil(FixPlan.regionFormat(keeping: format, country: "JP"), format)
        }
        // A format that already names the country but carries the home region in a keyword is changed.
        var facts = FixFacts(uplinkHasIPv4: true, regionFormat: "en_JP@rg=cnzzzz")
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.regionFollowsExit], exitCountry: "JP"),
                       [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("en_JP@rg=cnzzzz"), value: .text("en_JP"))])
        facts.regionFormat = "en_JP"
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.regionFollowsExit], exitCountry: "jp"), [])
    }

    // MARK: - Determinism

    func testThePlanDoesNotDependOnTheOrderTheMacOSLayerListsThingsIn() {
        let services: [FixFacts.NetworkService] = [
            .init(name: "Wi-Fi", physical: true, ipv6: .automatic), .init(name: "Ethernet", physical: true, ipv6: .other("manual")),
            .init(name: "USB LAN", physical: true, ipv6: .automatic), .init(name: "VPN", physical: false, ipv6: .automatic),
        ]
        var keys: [FixFacts.CityKey: Data] = [:]
        for (index, key) in FixFacts.CityKey.known.enumerated() { keys[key] = Data([UInt8(index)]) }
        let one = FixFacts(cityKeys: keys, networkServices: services, uplinkHasIPv4: true)
        let other = FixFacts(cityKeys: keys, networkServices: services.reversed(), uplinkHasIPv4: true)
        let wanted: Set<FixID> = [.cityKeysRemoved, .ipv6OffOnPhysical]
        XCTAssertEqual(FixPlan.plan(current: one, wanted: wanted, exitCountry: nil), FixPlan.plan(current: other, wanted: wanted, exitCountry: nil))
        // And recorded in either order, the record is the same.
        let steps = FixPlan.plan(current: one, wanted: wanted, exitCountry: nil)
        var forward = FixRecord()
        forward.record(steps, at: 1)
        var backward = FixRecord()
        backward.record(steps.reversed(), at: 1)
        XCTAssertEqual(forward, backward)
        XCTAssertEqual(forward.entries.map(\.target), steps.map(\.target))
    }

    // MARK: - Privacy of what is printed

    func testABlockerAConflictAndARestoreSayNothingOfTheValues() {
        var record = FixRecord()
        let facts = FixFacts(uplinkHasIPv4: true, names: .init(computerName: "Anna's Mac", localHostName: "Annas-Mac", hostName: "anna.example.org"),
                             regionFormat: "zh-Hans_CN")
        let steps = FixPlan.plan(current: facts, wanted: [.genericComputerName, .regionFollowsExit], exitCountry: "JP")
        record.record(steps, at: 1)
        var changed = facts.after(steps)
        changed.names?.computerName = "Anna's other Mac"
        changed.regionFormat = "zh-Hant_TW"
        let restore = FixPlan.restore(record: record, current: changed)
        var dumped = ""
        dump(restore, to: &dumped)
        dump(record.entries, to: &dumped)
        dump(FixPlan.blockers(current: FixFacts(uplinkHasIPv4: true, regionFormat: "??"), wanted: [.regionFollowsExit], exitCountry: "TW"), to: &dumped)
        let printed = [dumped, "\(restore)", "\(restore.conflicts)", String(reflecting: restore.conflicts), "\(record.entries)",
                       String(reflecting: changed.names), "\(changed.names as Any)"].joined(separator: "\n")
        for word in ["Anna", "anna", "example.org", "zh-Han", "_CN", "_TW", "_JP"] {
            XCTAssertFalse(printed.contains(word), "\(word) in:\n\(printed)")
        }
    }
}
