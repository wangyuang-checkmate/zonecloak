import XCTest
@testable import ZCCore

/// Adversarial review of wip041/privacy (U15.1 B and E): behaviours the branch gets wrong.
final class Review041PrivacyTests: XCTestCase {
    private typealias S = WindowSamples

    private func t(_ key: StringKey) -> String { Strings.text(key, .en) }

    private func ipv6Line(_ input: WindowInput03) -> CheckLine? {
        var ui = WindowUIState()
        ui.page = .overview
        let content = WindowModel.build(input, ui: ui)
        let rows = content.sections.first { $0.id == "overview.fixes" }?.allRows ?? []
        return rows.compactMap { row -> CheckLine? in
            if case .check(let item) = row, item.id == "overview.fixes.ipv6OffOnPhysical" { return item }
            return nil
        }.first
    }

    /// U15.1 B: "IPv6-only ... → still Waiting". On an IPv6-only network the helper keeps the fix
    /// pending (`ipv6OnlyNetwork`); with a VPN that carries IPv6 the lock names no IPv6 reason.
    /// The Mac does hold a public IPv6 address of its own (the window's own environment check says
    /// so), and it is not turned off: the row must not call that "Not needed now" nor say the
    /// network gives the Mac no public IPv6 address.
    func testTheIPv6RowStillWaitsOnAnIPv6OnlyNetworkWhereTheMacHoldsAPublicAddress() throws {
        var input = S.input(S.helper(fixes: [.ipv6OffOnPhysical: .pending]))
        input.environment = .finished(EnvironmentFacts(ipv4: .tunnel, ipv6: .tunnel, dns: [.tunnel],
                                                       globalIPv6OutsideTunnel: true, uplinkHasIPv4: false))
        let line = try XCTUnwrap(ipv6Line(input))
        XCTAssertNotEqual(line.markText, t(.fsNotNeeded), "the fix is not done and is needed: the address is there")
        XCTAssertNotEqual(line.detail, t(.fnIPv6NotNeeded), "the network does give the Mac a public IPv6 address")
        XCTAssertNotEqual(line.mark, .done)
    }

    /// U15.1 E: a DNS server on this Mac is `.local` whatever interface the resolver is bound to
    /// (`EnvironmentParse.dnsPath`, the 0.3.1 field fix: "0.3.1 read 'bound to Wi-Fi' and judged the
    /// server to be outside the tunnel"), and the helper's lock is clear of DNS reasons. The update
    /// gate must not say "DNS answered outside the VPN" there, or automatic checks never run and
    /// the window shows a false wait note.
    func testALoopbackResolverTheHelperVouchesForCountsWhateverInterfaceTheResolverIsBoundTo() {
        XCTAssertEqual(EnvironmentParse.dnsPath(server: "127.0.0.1", boundInterface: .physical, route: { .physical }), .local,
                       "the repository's own classification")
        var record = HelperRecord()
        record.enabled = true
        let helper = HelperStatus(record: record, lock: LockState(frozen: false, reasons: [], since: 0),
                                  exit: .confirmed("Asia/Tokyo"), fixes: [:], cannotHide: [], sessionEnding: false)
        XCTAssertTrue(UpdateDNSGate.throughTunnel(servers: ["127.0.0.1"], bound: .physical, route: { _ in .physical },
                                                  helper: helper, helperReachable: true))
    }

    /// U15.1 G: "keeping language and script". A Chinese entry without a script subtag takes its
    /// script from its region (CLDR likely subtags: zh-HK, zh-TW and zh-MO are Traditional, zh-JP
    /// is Simplified). macOS lists Traditional Chinese (Hong Kong) as "zh-HK"; rewritten to "zh-JP"
    /// the user's apps switch to Simplified Chinese, while the window says the languages stay.
    func testAChineseEntryWhoseRegionImpliesTraditionalScriptKeepsTraditionalScript() {
        for entry in ["zh-HK", "zh-TW", "zh-MO"] {
            let out = FixPlan.preferredLanguages([entry], country: "JP")
            XCTAssertEqual(out.count, 1, entry)
            let tag = out.first ?? ""
            XCTAssertTrue(tag == entry || tag.contains("-Hant"), "\(entry) became \(tag): another script than the user's")
        }
    }
}
