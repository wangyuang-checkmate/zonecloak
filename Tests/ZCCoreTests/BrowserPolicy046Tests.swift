import XCTest
@testable import ZCCore

/// 0.4.6 (spec §2.5 a): `FixID.browserWebRTCPolicy`, the WebRTC policies of Chrome and Firefox
/// written as the user by the helper, with the originals in the root record. The spike (Q6) saw
/// Chrome's two candidates and its STUN request go to none with `WebRtcIPHandling =
/// disable_non_proxied_udp`, and Firefox's two host candidates go to none with the Preferences
/// policy; both were put back. Edge was not tested and is not offered. The payloads are
/// `Adapters`'.
final class BrowserPolicy046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let chromeKey = BrowserPolicy.Key(domain: "com.google.Chrome", key: "WebRtcIPHandling")
    private let firefoxSwitch = BrowserPolicy.Key(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled")
    private let firefoxPreferences = BrowserPolicy.Key(domain: "org.mozilla.firefox", key: "Preferences")
    private let locked = PlistValue.dict(["Value": .bool(true), "Status": .string("locked")])

    private func facts(installed: Set<HardenedBrowser> = [.chrome, .firefox], mode: WebRTCMode = .strict,
                       values: [BrowserPolicy.Key: FixValue]? = nil, layers: FirefoxPolicyLayers? = FirefoxPolicyLayers()) -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true)
        let all: [BrowserPolicy.Key: FixValue] = [chromeKey: .absent, firefoxSwitch: .absent, firefoxPreferences: .absent]
        facts.browserPolicies = FixFacts.BrowserPolicies(installed: installed, firefoxLayers: layers, values: values ?? all, mode: mode)
        return facts
    }

    private func applied(_ facts: FixFacts, _ steps: [FixStep]) -> FixFacts {
        var out = facts
        for step in steps {
            guard case .browserPolicy(let domain, let key) = step.target else { XCTFail("\(step)"); continue }
            out.browserPolicies?.values[BrowserPolicy.Key(domain: domain, key: key)] = step.value
        }
        return out
    }

    // MARK: - The plan

    func testTheFixIsOptInOfZeroFourSix() {
        XCTAssertTrue(FixVersions.firstVersion(.browserWebRTCPolicy) == (0, 4, 6))
        XCTAssertTrue(HelperFixes.optInFixes.contains(.browserWebRTCPolicy))
        XCTAssertTrue(HelperFixes.helperFixes.contains(.browserWebRTCPolicy))
        XCTAssertFalse(HelperFixes.defaultFixes.contains(.browserWebRTCPolicy))
        XCTAssertTrue(HelperFixes.onWireOnlyWhenWanted.contains(.browserWebRTCPolicy))
        XCTAssertFalse(FixVersions.agentKnows(.browserWebRTCPolicy, agentVersion: "0.4.5"))
        XCTAssertTrue(FixVersions.helperKnows(.browserWebRTCPolicy, version: "0.4.6-dev"))
    }

    func testStrictWritesAdaptersPayloadForBothBrowsers() {
        let steps = FixPlan.plan(current: facts(), wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps, [
            FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling"),
                    original: .absent, value: .plist(.string("disable_non_proxied_udp"))),
            FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled"),
                    original: .absent, value: .plist(.bool(true))),
            FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "org.mozilla.firefox", key: "Preferences"),
                    original: .absent, value: .plist(.dict(["media.peerconnection.ice.default_address_only": locked,
                                                            "media.peerconnection.ice.no_host": locked,
                                                            "media.peerconnection.ice.proxy_only_if_behind_proxy": locked]))),
        ])
        XCTAssertEqual(FixPlan.blockers(current: facts(), wanted: [.browserWebRTCPolicy], exitCountry: nil), [])
        // Done: nothing more.
        XCTAssertEqual(FixPlan.plan(current: applied(facts(), steps), wanted: [.browserWebRTCPolicy], exitCountry: nil), [])
    }

    func testTheTunOptionAsInAdapters() {
        let steps = FixPlan.plan(current: facts(mode: .tun), wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps.first?.value, .plist(.string("default_public_interface_only")))
        XCTAssertEqual(steps.last?.value, .plist(.dict(["media.peerconnection.ice.default_address_only": locked,
                                                        "media.peerconnection.ice.no_host": locked])))
    }

    /// Firefox's Preferences policy is shared with whoever else sets one: the helper's entries are
    /// added to what is there, the rest kept.
    func testFirefoxPreferencesOfSomebodyElseAreKept() {
        var values: [BrowserPolicy.Key: FixValue] = [chromeKey: .absent, firefoxSwitch: .plist(.bool(true))]
        values[firefoxPreferences] = .plist(.dict(["browser.startup.homepage": .string("about:blank")]))
        let steps = FixPlan.plan(current: facts(installed: [.firefox], values: values), wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps.count, 1)
        guard case .plist(.dict(let dict))? = steps.first?.value else { return XCTFail("no dictionary") }
        XCTAssertEqual(dict["browser.startup.homepage"], .string("about:blank"))
        XCTAssertEqual(dict.count, 4)
    }

    func testOnlyInstalledBrowsersAndNeverEdge() {
        let steps = FixPlan.plan(current: facts(installed: [.chrome, .edge]), wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling")])
        XCTAssertEqual(FixPlan.plan(current: facts(installed: []), wanted: [.browserWebRTCPolicy], exitCountry: nil), [])
    }

    func testAFirefoxBlockedByAHigherLayerIsLeftAndSaysSo() {
        let layers = FirefoxPolicyLayers(system: [:], managed: ["Preferences": .dict([:])])
        let current = facts(layers: layers)
        let steps = FixPlan.plan(current: current, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling")])
        XCTAssertEqual(FixPlan.blockers(current: current, wanted: [.browserWebRTCPolicy], exitCountry: nil),
                       [FixBlocker(fix: .browserWebRTCPolicy, reason: .browserPolicyBlocked)])
    }

    func testUnreadIsUnreadable() {
        XCTAssertEqual(FixPlan.blockers(current: FixFacts(uplinkHasIPv4: true), wanted: [.browserWebRTCPolicy], exitCountry: nil),
                       [FixBlocker(fix: .browserWebRTCPolicy, reason: .unreadable)])
        // A key not read, the layers not read, a Preferences that is no dictionary.
        let noChrome = facts(values: [firefoxSwitch: .absent, firefoxPreferences: .absent])
        XCTAssertEqual(FixPlan.blockers(current: noChrome, wanted: [.browserWebRTCPolicy], exitCountry: nil).map(\.reason), [.unreadable])
        XCTAssertEqual(FixPlan.blockers(current: facts(layers: nil), wanted: [.browserWebRTCPolicy], exitCountry: nil).map(\.reason), [.unreadable])
        let odd = facts(values: [chromeKey: .absent, firefoxSwitch: .absent, firefoxPreferences: .plist(.string("x"))])
        XCTAssertEqual(FixPlan.blockers(current: odd, wanted: [.browserWebRTCPolicy], exitCountry: nil).map(\.reason), [.unreadable])
        XCTAssertEqual(FixPlan.plan(current: odd, wanted: [.browserWebRTCPolicy], exitCountry: nil).map(\.target),
                       [.browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling")])
    }

    // MARK: - Record before write, three-way restore

    func testOriginalsAreKeptAndTheRestoreIsThreeWayPerKey() {
        var values: [BrowserPolicy.Key: FixValue] = [chromeKey: .plist(.string("default")), firefoxSwitch: .absent]
        values[firefoxPreferences] = .absent
        let before = facts(values: values)
        let steps = FixPlan.plan(current: before, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0))
        XCTAssertEqual(originals.browserPolicies.count, 3)
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)
        XCTAssertFalse(HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0 + 1), "never twice")

        var now = applied(before, steps)
        // The user turned the Firefox switch off since: theirs.
        now.browserPolicies?.values[firefoxSwitch] = .plist(.bool(false))
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(Set(restore.steps.map(\.target)), [.browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling"),
                                                           .browserPolicy(domain: "org.mozilla.firefox", key: "Preferences")])
        XCTAssertEqual(restore.steps.first { $0.target == .browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling") }?.value,
                       .plist(.string("default")))
        XCTAssertEqual(restore.steps.first { $0.target == .browserPolicy(domain: "org.mozilla.firefox", key: "Preferences") }?.value, .absent)
        XCTAssertEqual(restore.conflicts.map(\.target), [.browserPolicy(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled")])
        HelperFixes.forget(restore.forget, remaining: record, in: &originals)
        XCTAssertEqual(originals.browserPolicies.map(\.key), ["EnterprisePoliciesEnabled"], "the conflict stays on record")
    }

    /// The mode changed (strict to TUN) while a write failed: the earlier value is still the
    /// helper's own.
    func testAnEarlierValueOfOursIsStillOurs() {
        let before = facts(installed: [.chrome])
        var originals = HelperOriginals()
        let strict = FixPlan.plan(current: before, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        HelperFixes.keepOriginals(of: strict, facts: before, in: &originals, at: t0)
        let now = applied(before, strict)
        var tun = now
        tun.browserPolicies?.mode = .tun
        let next = FixPlan.plan(current: tun, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(next.first?.original, .plist(.string("disable_non_proxied_udp")))
        XCTAssertTrue(HelperFixes.keepOriginals(of: next, facts: tun, in: &originals, at: t0 + 5))
        XCTAssertNil(originals.browserPolicies.first?.original, "the original stays")
        XCTAssertEqual(originals.browserPolicies.first?.ours, .string("default_public_interface_only"))
        // The write to TUN failed: strict is in place, and still the helper's.
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(restore.steps.map(\.value), [.absent])
        XCTAssertEqual(restore.conflicts, [])
    }

    // MARK: - The record

    func testTheEntriesRoundTripAndAnUnknownOneIsKeptUnread() throws {
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(HelperOriginals()), as: UTF8.self).contains("browserPolicies"))
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keepBrowserPolicy(domain: "org.mozilla.firefox", key: "Preferences", original: .dict(["a": .int(1)]),
                                                  ours: .dict(["a": .int(1), "b": .bool(true)]), at: t0))
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        // A domain or key the helper never writes, as a later version (or a forged record) might
        // name it: kept as read, never acted on.
        let odd = Data(#"{"ipv6Modes":{},"browserPolicies":[{"domain":"com.apple.Safari","key":"X","ours":{"bool":{"_0":true}},"at":1}]}"#.utf8)
        let read = try JSONDecoder().decode(HelperOriginals.self, from: odd)
        XCTAssertEqual(read.browserPolicies, [])
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("com.apple.Safari"))
        XCTAssertFalse(String(describing: originals).contains("mozilla"))
    }

    // MARK: - Commands, restart

    func testCommandsRunDefaultsAsTheUser() {
        let write = FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling"),
                            original: .absent, value: .plist(.string("disable_non_proxied_udp")))
        XCTAssertEqual(BrowserPolicy.command(for: write, owner: "anna"),
                       .run(path: "/usr/bin/sudo", arguments: ["-H", "-u", "anna", "/usr/bin/defaults", "write", "com.google.Chrome", "WebRtcIPHandling",
                                                               "<string>disable_non_proxied_udp</string>"]))
        let remove = FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "org.mozilla.firefox", key: "Preferences"),
                             original: .plist(.dict([:])), value: .absent)
        XCTAssertEqual(BrowserPolicy.command(for: remove, owner: "anna"),
                       .run(path: "/usr/bin/sudo", arguments: ["-H", "-u", "anna", "/usr/bin/defaults", "delete", "org.mozilla.firefox", "Preferences"]))
        // Never as anyone but a plain account name, never another domain or key.
        XCTAssertNil(BrowserPolicy.command(for: write, owner: "-root"))
        XCTAssertNil(BrowserPolicy.command(for: write, owner: "root"))
        XCTAssertNil(BrowserPolicy.command(for: write, owner: ""))
        XCTAssertNil(BrowserPolicy.command(for: FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "com.apple.Safari", key: "X"),
                                                        original: .absent, value: .plist(.bool(true))), owner: "anna"))
        XCTAssertNil(HelperFixes.command(for: write), "only with the owner")
    }

    func testThePlistTextOfAValue() {
        XCTAssertEqual(PlistText.xml(.dict(["b": .int(2), "a": .array([.bool(true), .bool(false), .string("<&>")])])),
                       "<dict><key>a</key><array><true/><false/><string>&lt;&amp;&gt;</string></array><key>b</key><integer>2</integer></dict>")
        XCTAssertEqual(PlistText.xml(.double(1.5)), "<real>1.5</real>")
    }

    func testBrowsersToRestartAfterTheSteps() {
        let steps = FixPlan.plan(current: facts(), wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(BrowserPolicy.restartNeeded(after: steps), ["com.google.Chrome", "org.mozilla.firefox"])
        XCTAssertEqual(BrowserPolicy.restartNeeded(after: []), [])
    }

    func testNoValueInDescriptions() {
        let value = FixValue.plist(.string("disable_non_proxied_udp"))
        XCTAssertFalse(value.description.contains("disable"))
        XCTAssertFalse(facts().description.contains("mozilla"))
        XCTAssertTrue(Mirror(reflecting: facts().browserPolicies!).children.isEmpty)
    }

    /// The window's words for it (cost text of spec §2.5 a).
    func testTheCostText() {
        XCTAssertTrue(Strings.text(.fnBrowserWebRTCOff, .zhHans).contains("由你的单位管理"))
        XCTAssertTrue(Strings.text(.fnBrowserWebRTCOff, .en).contains("TCP"))
    }
}
