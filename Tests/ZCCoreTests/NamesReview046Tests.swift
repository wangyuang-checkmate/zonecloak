import XCTest
@testable import ZCCore

/// The adversarial review of 0.4.6 workstream B (names, browsers, detection): each test shows a
/// concrete wrong outcome of the first implementation, and holds the fix.
final class NamesReview046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let chromeKey = BrowserPolicy.Key(domain: "com.google.Chrome", key: "WebRtcIPHandling")
    private let firefoxSwitch = BrowserPolicy.Key(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled")
    private let firefoxPreferences = BrowserPolicy.Key(domain: "org.mozilla.firefox", key: "Preferences")
    private let locked = PlistValue.dict(["Value": .bool(true), "Status": .string("locked")])

    private func firefox(_ preferences: FixValue, switch on: FixValue = .absent) -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.browserPolicies = FixFacts.BrowserPolicies(installed: [.firefox], firefoxLayers: FirefoxPolicyLayers(),
                                                         values: [firefoxSwitch: on, firefoxPreferences: preferences])
        return facts
    }

    private var preferencesTarget: FixTarget { .browserPolicy(domain: firefoxPreferences.domain, key: firefoxPreferences.key) }

    // MARK: - Firefox's Preferences policy is shared: taken back entry by entry

    /// Firefox's Preferences policy is one dictionary shared with whoever else sets one (Adapters
    /// owns it entry by entry for this reason). An entry somebody else added or changed after the
    /// fix wrote its own must not keep the fix's locked WebRTC entries in Firefox for good: the
    /// first implementation called the whole key a conflict, and restore-all then forgot it.
    func testAnotherEntryChangedSinceStillTakesTheFixsEntriesOut() {
        let before = firefox(.plist(.dict(["browser.startup.homepage": .string("about:blank")])))
        let steps = FixPlan.plan(current: before, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0))
        guard case .plist(.dict(var written))? = steps.first(where: { $0.target == preferencesTarget })?.value else {
            return XCTFail("no Preferences step")
        }
        // Somebody changed the homepage entry and added another one since.
        written["browser.startup.homepage"] = .string("https://example.invalid")
        written["browser.shell.checkDefaultBrowser"] = .bool(false)
        var now = before
        now.browserPolicies?.values[firefoxSwitch] = .plist(.bool(true))
        now.browserPolicies?.values[firefoxPreferences] = .plist(.dict(written))

        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.conflicts.map(\.target), [], "the fix's entries still hold its values: they are its to take out")
        let step = restore.steps.first { $0.target == preferencesTarget }
        XCTAssertEqual(step?.value, .plist(.dict(["browser.startup.homepage": .string("https://example.invalid"),
                                                  "browser.shell.checkDefaultBrowser": .bool(false)])),
                       "only the fix's entries go; what somebody else set stays")

        // Once written, the key is back: forgotten, and no second step.
        var after = now
        after.browserPolicies?.values[firefoxPreferences] = step?.value
        after.browserPolicies?.values[firefoxSwitch] = .absent
        let again = HelperFixes.fixRecord(originals: originals, current: after)
        XCTAssertEqual(FixPlan.restore(record: again, current: after).steps, [])
        XCTAssertEqual(Set(HelperFixes.settled(record: again, current: after)),
                       [preferencesTarget, .browserPolicy(domain: firefoxSwitch.domain, key: firefoxSwitch.key)])
    }

    /// An entry of the fix's own that the user changed since is theirs: left, the fix's other
    /// entries go. None of the fix's left at all: the key is the user's, a conflict as before.
    func testAnEntryOfTheFixsTheUserChangedIsTheirs() {
        let before = firefox(.absent)
        let steps = FixPlan.plan(current: before, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        guard case .plist(.dict(var written))? = steps.first(where: { $0.target == preferencesTarget })?.value else {
            return XCTFail("no Preferences step")
        }
        let users = PlistValue.dict(["Value": .bool(false), "Status": .string("default")])
        written["media.peerconnection.ice.no_host"] = users
        var now = before
        now.browserPolicies?.values[firefoxPreferences] = .plist(.dict(written))
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(restore.steps.first { $0.target == preferencesTarget }?.value,
                       .plist(.dict(["media.peerconnection.ice.no_host": users])))

        // Every entry of the fix's changed by the user: theirs, a conflict.
        let all = PlistValue.dict(["media.peerconnection.ice.default_address_only": users, "media.peerconnection.ice.no_host": users,
                                   "media.peerconnection.ice.proxy_only_if_behind_proxy": users])
        now.browserPolicies?.values[firefoxPreferences] = .plist(all)
        let theirs = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(theirs.conflicts.map(\.target), [preferencesTarget])
        XCTAssertFalse(theirs.steps.contains { $0.target == preferencesTarget })
    }

    /// Just as the fix left it: the restore is the original, as before (none: the key goes).
    func testUntouchedPreferencesGoBackAsTheyWere() {
        let before = firefox(.absent)
        let steps = FixPlan.plan(current: before, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = before
        for step in steps {
            guard case .browserPolicy(let domain, let key) = step.target else { continue }
            now.browserPolicies?.values[BrowserPolicy.Key(domain: domain, key: key)] = step.value
        }
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(restore.steps.first { $0.target == preferencesTarget }?.value, .absent)
        XCTAssertEqual(restore.conflicts, [])
    }

    // MARK: - A later version's entry of a key is the later version's

    /// An entry a later version wrote for a key this version writes too, which it cannot read (a
    /// value of a kind it added, say): the key is the later version's, as for the DNS settings
    /// (`dnsUnreadable`) and the fix record (`laterTargets`). The first implementation recorded a
    /// second entry for it, with the later version's value as the "original", and wrote over it;
    /// back on the later version, the entry it reads first is that one.
    func testAKeyALaterVersionHoldsIsNeverRecordedOrWritten() throws {
        let later = Data(#"{"ipv6Modes":{},"browserPolicies":[{"domain":"com.google.Chrome","key":"WebRtcIPHandling","#
                         .utf8) + Data(#""ours":{"date":{"_0":1}},"at":1}]}"#.utf8)
        var originals = try JSONDecoder().decode(HelperOriginals.self, from: later)
        XCTAssertEqual(originals.browserPolicies, [])
        var facts = FixFacts(uplinkHasIPv4: true)
        facts.browserPolicies = FixFacts.BrowserPolicies(installed: [.chrome], firefoxLayers: FirefoxPolicyLayers(),
                                                         values: [chromeKey: .plist(.string("default"))])
        let steps = FixPlan.plan(current: facts, wanted: [.browserWebRTCPolicy], exitCountry: nil)
        XCTAssertEqual(steps.count, 1)
        XCTAssertFalse(HelperFixes.keepOriginals(of: steps, facts: facts, in: &originals, at: t0), "nothing recorded over it")
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), [], "and nothing written")
        let text = String(decoding: try JSONEncoder().encode(originals), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "WebRtcIPHandling").count, 2, "one entry for the key: the later version's")
    }

    // MARK: - The SMB names before the first name change

    /// netbiosd sets the SMB server's NetBIOS name and description from a new computer name or
    /// local host name by itself (0.4.6 spike Q7), so the originals of both are the values before
    /// the first change of a name (spec §2.4: "read both before the first write"). With them
    /// unreadable then, the first implementation changed the names all the same: netbiosd then
    /// put names derived from the generic one there, which count as the helper's own and are
    /// never recorded, so no restore ever gave the user's Windows network name back.
    func testNoNameChangesWhileTheSMBNamesCannotBeRecorded() {
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = nil
        let steps = FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: facts, in: &originals, at: t0)
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals).map(\.target), [.hostName],
                       "neither name is changed before the SMB names are on record")

        // Readable at the next look: recorded with the names, and the names go.
        facts.smbNames = FixFacts.SMBNames(netBIOSName: "ANNAS-MBP", serverDescription: "Anna's MacBook Pro")
        let next = FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil)
        HelperFixes.keepOriginals(of: next, facts: facts, in: &originals, at: t0 + 60)
        XCTAssertEqual(originals.smbNetBIOSName?.value, "ANNAS-MBP")
        XCTAssertEqual(HelperFixes.originalsKept(for: next, in: originals).map(\.target), next.map(\.target))
    }

    // MARK: - The advertised DNS is readable while a service with IPv6 on has it

    /// `ipv6RouterAdvertised` is about physical services whose IPv6 is on: true means the
    /// advertised DNS server and search domain are readable right now (spec §2.3: attention "when
    /// an RA with DNS is seen on a physical service and IPv6 is not off there"). The IPv6 fix
    /// applied on the services it found does not cover one that came since (a dock's Ethernet):
    /// the first implementation said "passed, nothing of it is read" then.
    func testAnAdvertisementSeenWhileTheFixIsAppliedIsStillAttention() {
        var facts = WindowSamples.environmentClean.withoutPlaceReadings
        facts.ipv6RouterAdvertised = true
        facts.ipv6OffApplied = true
        let line = EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: .en).first { $0.id == "raDNS" }
        XCTAssertEqual(line?.verdict, .attention)
        XCTAssertEqual(line?.text, Strings.text(.envRADNSReadable, .en))
        // Nothing seen with the fix applied: off, as before.
        facts.ipv6RouterAdvertised = false
        XCTAssertEqual(EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: .en)
            .first { $0.id == "raDNS" }?.verdict, .good)
    }

    // MARK: - The Chrome country reset's originals are the keys before the first reset

    /// After the first reset every one of the three keys is gone; one Chrome writes at a later
    /// start is the country of that time (spike Q5: the VPN location's, on 15 and 27 also in a key
    /// that was not there before), never an original. The first implementation added such a key
    /// at a second reset, and the restore then created it, with the VPN location's country, in a
    /// Local State that never had it.
    func testAKeyAbsentAtTheFirstResetIsNeverPutThereByTheRestore() throws {
        let first = try XCTUnwrap(ChromeCountryReset.entryBeforeRemove(existing: nil, found: ["variations_country": .code("jp")], at: t0))
        let second = try XCTUnwrap(ChromeCountryReset.entryBeforeRemove(existing: first,
                                                                         found: ["variations_country": .code("de"),
                                                                                 "variations_safe_seed_session_consistency_country": .code("de")],
                                                                         at: t0 + 600))
        XCTAssertEqual(second, first, "nothing of a later reading is recorded")
        XCTAssertEqual(ChromeCountryReset.restore(entry: second, current: [:]), .putBack(["variations_country": .code("jp")]))
    }
}
