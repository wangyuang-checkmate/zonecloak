import Foundation
import XCTest
@testable import ZCCore

/// The third round of fixes to "System DNS follows the VPN" (0.4.4), beyond the verifier's own
/// test (`DNSFollowFix2ReviewTests`): networksetup reads and writes the services of the current
/// network location only, so each entry belongs to the location it was recorded in, and a reading
/// of a service of the same name in another location says nothing about it. A service missing
/// from the current location's list (renamed, removed) keeps its entry and stops new applies.
final class DNSFollowFix3Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let dns = FixID.systemDNSFollowsVPN
    private let wifiName = "Wi-Fi"
    private let ethernetName = "Ethernet"
    /// Network locations' IDs (the current set of the network preferences), as SCPreferences gives them.
    private let home = "6F0A1B2C-0000-4000-8000-000000000001"
    private let work = "6F0A1B2C-0000-4000-8000-000000000002"
    private let ours: DNSSetting = .manual(["127.0.0.1"])

    private func wifi(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: wifiName, physical: true, ipv6: .automatic, dns: setting)
    }

    private func ethernet(_ setting: DNSSetting?) -> FixFacts.NetworkService {
        FixFacts.NetworkService(name: ethernetName, physical: true, ipv6: .automatic, dns: setting)
    }

    private func facts(_ services: [FixFacts.NetworkService]?, in location: String?) -> FixFacts {
        FixFacts(networkServices: services, uplinkHasIPv4: true, networkLocation: location)
    }

    /// The tunnel carries the default route, the client's resolver on this Mac (root's) answers.
    private let tunnel = HelperEnvironment(conditions: [.dnsOutsideTunnel], dnsPaths: [.physical], automaticZone: false,
                                           uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    private let noTunnel = HelperEnvironment(conditions: [.noTunnel], dnsPaths: [.physical], automaticZone: false, uplinkHasIPv4: true,
                                             globalIPv6OutsideTunnel: false)
    private let rootClient = ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: true)

    private func input(wanted: Bool = true, enabled: Bool = true, stopping: Bool = false, environment: HelperEnvironment? = nil,
                       services: [FixFacts.NetworkService], originals: [String: DNSFollowEntry], location: String?) -> DNSFollowInput {
        DNSFollowInput(now: t0, wanted: wanted, protectionEnabled: enabled, probation: false, stopping: stopping,
                       environment: environment ?? tunnel, globalDNS: ["192.0.2.53"], listeners: [rootClient], daemonVPN: nil,
                       fakeIPWord: nil, services: services, originals: originals, network: nil, location: location)
    }

    /// Conditions that have held long enough, nothing applied yet.
    private var settled: DNSFollowMemory {
        var memory = DNSFollowMemory()
        memory.readySince = t0 - 60
        return memory
    }

    private func entry(in location: String?, original: DNSSetting = .automatic, leftAlone: Bool = false) -> DNSFollowEntry {
        DNSFollowEntry(original: original, ours: ours, at: t0 - 600, leftAlone: leftAlone, location: location)
    }

    // MARK: - The record

    func testAnEntryRecordsItsLocationOnlyWhenKnownAndReadsOneWithout() throws {
        let with = DNSFollowEntry(original: .automatic, ours: ours, at: t0, location: home)
        let data = try JSONEncoder().encode(with)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["location"] as? String, home)
        XCTAssertEqual(try JSONDecoder().decode(DNSFollowEntry.self, from: data), with)
        // Without one, the same bytes as before the field existed, and such an entry reads back.
        let without = DNSFollowEntry(original: .automatic, ours: ours, at: t0)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(without)) as? [String: Any])
        XCTAssertNil(plain["location"])
        XCTAssertEqual(Set(plain.keys), ["original", "ours", "at"])
        let old = #"{"original": {"mode": "automatic"}, "ours": {"mode": "manual", "servers": ["127.0.0.1"]}, "at": 1800000000}"#
        XCTAssertNil(try JSONDecoder().decode(DNSFollowEntry.self, from: Data(old.utf8)).location)
        // Whole records keep it, and no description or mirror shows it.
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = with
        let back = try JSONDecoder().decode(HelperOriginals.self, from: JSONEncoder().encode(originals))
        XCTAssertEqual(back.dnsServers[wifiName]?.location, home)
        XCTAssertFalse(with.description.contains(home))
        XCTAssertFalse(String(describing: with).contains(home))
        XCTAssertFalse(String(reflecting: with).contains(home))
        XCTAssertFalse(facts([wifi(.automatic)], in: home).description.contains(home))
        XCTAssertFalse(input(services: [], originals: [:], location: home).description.contains(home))
    }

    func testTheOriginalIsRecordedWithTheLocationItWasReadIn() {
        var originals = HelperOriginals()
        let step = FixStep(fix: dns, target: .dnsServers(service: wifiName), original: .absent, value: .list(["127.0.0.1"]))
        XCTAssertTrue(HelperFixes.keepOriginals(of: [step], facts: facts([wifi(.automatic)], in: home), in: &originals, at: t0))
        XCTAssertEqual(originals.dnsServers[wifiName]?.location, home)
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: originals, recordSaved: true, location: home), [step])
        // An entry recorded before the location was known takes the location of its next write.
        var legacy = HelperOriginals()
        legacy.dnsServers[wifiName] = entry(in: nil)
        legacy.keepDNS(service: wifiName, original: ours, ours: .manual(["198.18.0.2"]), at: t0, location: home)
        XCTAssertEqual(legacy.dnsServers[wifiName]?.location, home)
        // Never written in a location the entry is not of, nor where the location is not known.
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: originals, recordSaved: true, location: work), [])
        XCTAssertEqual(DNSFollow.stepsToWrite([step], originals: originals, recordSaved: true, location: nil), [])
        var other = originals
        XCTAssertFalse(other.keepDNS(service: wifiName, original: .automatic, ours: .manual(["198.18.0.2"]), at: t0, location: work),
                       "another location's entry taken over")
        XCTAssertEqual(other, originals)
    }

    // MARK: - Major: another network location

    /// The finding's scenario. Home's Wi-Fi was pointed at the client's resolver; the user switches
    /// to Work, whose service is also named Wi-Fi and reads automatic (the original). Nothing is
    /// written in Work, nothing is forgotten, and once the user is back at Home the drop puts
    /// Home's Wi-Fi back and forgets the entry only on Home's reading.
    func testAnEntryOfAnotherLocationIsNeverForgottenWrittenOrSettledByThisLocationsReading() {
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = entry(in: home)
        let atWork = [wifi(.automatic)]

        // The reading at Work says nothing about Home's Wi-Fi.
        let reconciled = DNSFollow.reconcile(originals: originals, services: atWork, location: work)
        XCTAssertEqual(reconciled.originals, originals, "a reading of Work's Wi-Fi changed Home's entry")
        for found in [DNSSetting.manual(["192.0.2.77"]), ours] {
            XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: [wifi(found)], location: work).originals, originals)
        }
        var mixed = originals
        mixed.dnsServers[wifiName]?.leftAlone = true
        XCTAssertEqual(DNSFollow.reconcile(originals: mixed, services: [wifi(ours)], location: work).originals, mixed,
                       "a reading at Work made Home's setting the fix's again")

        // No apply at Work, however long the conditions hold.
        let (decision, _) = DNSFollow.decide(input(services: atWork, originals: originals.dnsServers, location: work), memory: settled)
        XCTAssertEqual(decision, .wait(.otherLocation))
        // Home's setting left to the user does not make Work's Wi-Fi one the fix leaves out.
        XCTAssertEqual(DNSFollow.decide(input(services: atWork, originals: mixed.dnsServers, location: work), memory: settled).0,
                       .wait(.otherLocation))

        // The tunnel drops at Work: nothing to put back here, nothing forgotten.
        XCTAssertEqual(DNSFollow.decide(input(environment: noTunnel, services: atWork, originals: originals.dnsServers, location: work),
                                        memory: settled).0, .wait(.noTunnel))
        for found in [DNSSetting.automatic, ours, .manual(["192.0.2.77"])] {
            let current = facts([wifi(found)], in: work)
            let plan = DNSFollow.restorePlan(originals: originals, current: current)
            XCTAssertEqual(plan.steps, [], "\(found)")
            XCTAssertEqual(plan.forget, [], "\(found)")
            XCTAssertEqual(plan.conflicts, [], "\(found)")
            XCTAssertEqual(plan.unreadable, [.dnsServers(service: wifiName)], "\(found)")
            let record = HelperFixes.fixRecord(originals: originals, current: current)
            XCTAssertEqual(HelperFixes.settled(record: record, current: current, fixes: [dns]), [])
            XCTAssertEqual(HelperFixes.notBack(record: record, current: current, fixes: [dns], locationRestartOwed: false),
                           [.dnsServers(service: wifiName)], "restore-all and uninstall say Home's Wi-Fi is not back")
            XCTAssertEqual(DNSFollow.usersSettings(originals: mixed, current: current), [])
            for reason in DNSFollowRestoreReason.allCases {
                var after = originals
                DNSFollow.finishRestore(plan, settled: [], originals: &after, reason: reason)
                XCTAssertEqual(after, originals, "\(found) \(reason.rawValue)")
                var afterMixed = mixed
                DNSFollow.finishRestore(DNSFollow.restorePlan(originals: mixed, current: current), settled: [], originals: &afterMixed,
                                        reason: reason)
                XCTAssertEqual(afterMixed, mixed, "Home's setting left to the user forgotten at Work, \(found) \(reason.rawValue)")
            }
        }
        // Turned off, protection off or the helper stopping at Work: nothing to restore here.
        for (wanted, enabled, stopping) in [(false, true, false), (true, false, false), (true, true, true)] {
            let (stand, _) = DNSFollow.decide(input(wanted: wanted, enabled: enabled, stopping: stopping, services: atWork,
                                                    originals: mixed.dnsServers, location: work), memory: settled)
            if case .restore = stand { XCTFail("a restore at Work for Home's entry only: \(stand)") }
        }

        // Back at Home with the VPN gone: Home's Wi-Fi still holds the fix's value, and goes back.
        let atHome = [wifi(ours)]
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: atHome, location: home).originals, originals)
        XCTAssertEqual(DNSFollow.decide(input(environment: noTunnel, services: atHome, originals: originals.dnsServers, location: home),
                                        memory: settled).0, .restore(.tunnelDropped))
        let plan = DNSFollow.restorePlan(originals: originals, current: facts(atHome, in: home))
        XCTAssertEqual(plan.steps.map(\.value), [.absent])
        let after = facts([wifi(.automatic)], in: home)
        let settledTargets = HelperFixes.settled(record: HelperFixes.fixRecord(originals: originals, current: after), current: after,
                                                 fixes: [dns])
        XCTAssertEqual(settledTargets, [.dnsServers(service: wifiName)])
        var done = originals
        DNSFollow.finishRestore(plan, settled: settledTargets, originals: &done, reason: .tunnelDropped)
        XCTAssertTrue(done.dnsServers.isEmpty)
        // Read at Work after the writes (the user switched while they ran): nothing settles.
        let afterAtWork = facts([wifi(.automatic)], in: work)
        XCTAssertEqual(HelperFixes.settled(record: HelperFixes.fixRecord(originals: originals, current: afterAtWork),
                                           current: afterAtWork, fixes: [dns]), [])
    }

    /// Where the current location cannot be read, nothing new is applied, and an entry of a known
    /// location is neither written nor forgotten. An entry with no location (recorded before this
    /// version knew it) counts as the current location's.
    func testAnUnreadableLocationAppliesNothingAndSettlesNoEntryOfAKnownLocation() {
        let (fresh, _) = DNSFollow.decide(input(services: [wifi(.automatic)], originals: [:], location: nil), memory: settled)
        XCTAssertEqual(fresh, .wait(.otherLocation))
        let (known, _) = DNSFollow.decide(input(services: [wifi(.automatic)], originals: [:], location: home), memory: settled)
        XCTAssertEqual(known, .apply(target: ["127.0.0.1"], source: .clientResolver))

        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = entry(in: home)
        let current = facts([wifi(.automatic)], in: nil)
        XCTAssertEqual(DNSFollow.restorePlan(originals: originals, current: current).unreadable, [.dnsServers(service: wifiName)])
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: [wifi(.automatic)], location: nil).originals, originals)

        var legacy = HelperOriginals()
        legacy.dnsServers[wifiName] = entry(in: nil)
        XCTAssertEqual(DNSFollow.restorePlan(originals: legacy, current: facts([wifi(ours)], in: work)).steps.map(\.value), [.absent])
        XCTAssertEqual(DNSFollow.decide(input(services: [wifi(ours)], originals: legacy.dnsServers, location: work), memory: settled).0,
                       .wait(.verifying), "an entry with no location blocked the fix")
        XCTAssertEqual(DNSFollow.restorePlan(originals: legacy, current: facts([wifi(.automatic)], in: work)).forget,
                       [.dnsServers(service: wifiName)])
        XCTAssertEqual(DNSFollow.reconcile(originals: legacy, services: [wifi(.manual(["192.0.2.77"]))], location: work).leftAlone, 1)
    }

    /// Only a reading of the entry's own location forgets an entry whose service reads as its
    /// original; the fix writing the original itself (its target became the original) counts too.
    func testAnEntryIsForgottenOnItsOriginalOnlyInItsOwnLocation() {
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = DNSFollowEntry(original: .manual(["198.18.0.2"]), ours: .manual(["198.18.0.2"]), at: t0,
                                                        location: home)
        let services = [wifi(.manual(["198.18.0.2"]))]
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: services, location: work).originals, originals)
        XCTAssertTrue(DNSFollow.reconcile(originals: originals, services: services, location: home).originals.dnsServers.isEmpty)
        var plain = HelperOriginals()
        plain.dnsServers[wifiName] = entry(in: home)
        XCTAssertEqual(DNSFollow.restorePlan(originals: plain, current: facts([wifi(.automatic)], in: work)).forget, [])
        XCTAssertEqual(DNSFollow.restorePlan(originals: plain, current: facts([wifi(.automatic)], in: home)).forget,
                       [.dnsServers(service: wifiName)])
    }

    // MARK: - Major: a service missing from the current location (renamed or removed)

    /// Wi-Fi was renamed while the fix stood: the entry under the old name cannot be read. It stays
    /// on record, nothing new is applied (the renamed service is never recorded with the fix's own
    /// value as its original), and restore-all and uninstall say it is not back.
    func testAServiceMissingFromTheListKeepsItsEntryAndStopsNewApplies() {
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = entry(in: home)
        let renamed = FixFacts.NetworkService(name: "Wi-Fi 2", physical: true, ipv6: .automatic, dns: ours)
        let services = [renamed, ethernet(.automatic)]
        let (decision, memory) = DNSFollow.decide(input(services: services, originals: originals.dnsServers, location: home),
                                                  memory: settled)
        XCTAssertEqual(decision, .wait(.serviceMissing))
        XCTAssertNil(memory.readySince)
        XCTAssertEqual(DNSFollow.status(decision, input: input(services: services, originals: originals.dnsServers, location: home),
                                        memory: memory), .pending)
        let current = facts(services, in: home)
        let plan = DNSFollow.restorePlan(originals: originals, current: current)
        XCTAssertEqual(plan.unreadable, [.dnsServers(service: wifiName)])
        let record = HelperFixes.fixRecord(originals: originals, current: current)
        XCTAssertEqual(HelperFixes.notBack(record: record, current: current, fixes: [dns], locationRestartOwed: false),
                       [.dnsServers(service: wifiName)])
        for reason in DNSFollowRestoreReason.allCases {
            var after = originals
            DNSFollow.finishRestore(plan, settled: [], originals: &after, reason: reason)
            XCTAssertEqual(after, originals, reason.rawValue)
        }
        XCTAssertEqual(DNSFollow.reconcile(originals: originals, services: services, location: home).originals, originals)
        // Renamed back: the entry is read again, and the drop puts it back.
        let back = [wifi(ours), ethernet(.automatic)]
        XCTAssertEqual(DNSFollow.decide(input(environment: noTunnel, services: back, originals: originals.dnsServers, location: home),
                                        memory: settled).0, .restore(.tunnelDropped))
        XCTAssertEqual(DNSFollow.restorePlan(originals: originals, current: facts(back, in: home)).steps.map(\.value), [.absent])
    }

    // MARK: - Minor: no reading is no word that a setting is the user's

    /// A setting left to the user is forgotten by a restore that forgets the user's settings only
    /// when the plan's own reading showed it holding no value of the fix's: not when it had no
    /// reading, and not when it was not in the plan at all.
    func testASettingLeftToTheUserIsForgottenOnlyOnAReadingThatShowsItIsTheUsers() {
        var originals = HelperOriginals()
        originals.dnsServers[wifiName] = entry(in: home, leftAlone: true)
        // Read, holding the user's own value: the user's, forgotten when the fix is turned off.
        let users = DNSFollow.restorePlan(originals: originals, current: facts([wifi(.manual(["192.0.2.77"]))], in: home))
        XCTAssertEqual(users.usersOwn, [.dnsServers(service: wifiName)])
        var forgotten = originals
        XCTAssertEqual(DNSFollow.finishRestore(users, settled: [], originals: &forgotten, reason: .notWanted), 1)
        XCTAssertTrue(forgotten.dnsServers.isEmpty)
        // No plan that read it (an empty one): kept whatever the reason.
        for reason in DNSFollowRestoreReason.allCases {
            var kept = originals
            DNSFollow.finishRestore(FixRestore(), settled: [], originals: &kept, reason: reason)
            XCTAssertEqual(kept, originals, reason.rawValue)
        }
        // Unreadable: listed as such, so that it stays on record and restore-all says it is not back.
        let unreadable = facts([wifi(nil)], in: home)
        let plan = DNSFollow.restorePlan(originals: originals, current: unreadable)
        XCTAssertEqual(plan.unreadable, [.dnsServers(service: wifiName)])
        XCTAssertEqual(plan.usersOwn, [])
        let record = HelperFixes.fixRecord(originals: originals, current: unreadable)
        XCTAssertEqual(HelperFixes.notBack(record: record, current: unreadable, fixes: [dns], locationRestartOwed: false),
                       [.dnsServers(service: wifiName)])
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts([], in: home)), [], "a missing service")
        XCTAssertEqual(DNSFollow.usersSettings(originals: originals, current: facts([wifi(.manual(["192.0.2.77"]))], in: home)),
                       [wifiName])
    }
}
