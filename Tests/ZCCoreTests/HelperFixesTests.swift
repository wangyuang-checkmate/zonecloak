import XCTest
@testable import ZCCore

/// The helper's share of the fixes (WP2): originals kept in the record before anything changes,
/// three-way restore from them, where each fix stands.
final class HelperFixesTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let cityA = Data("city A".utf8)
    private let cityB = Data("city B".utf8)

    private func key(_ name: String, _ scope: FixFacts.CityKey.Scope = .anyUser) -> FixFacts.CityKey {
        FixFacts.CityKey(scope: scope, name: name)
    }

    /// A Mac before any fix: Location Services on, two stored cities in the any-user domain, Wi-Fi
    /// with automatic IPv6, a personal name, ipconfig verbose on.
    private var mac: FixFacts {
        var facts = FixFacts(locationServices: true,
                             cityKeys: [key("com.apple.TimeZonePref.Last_Selected_City"): cityA,
                                        key("com.apple.preferences.timezone.selected_city"): cityB],
                             networkServices: [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: .automatic),
                                               FixFacts.NetworkService(name: "My VPN", physical: false, ipv6: .automatic)],
                             uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: "anna-mbp"),
                             modelFamily: "MacBook Pro", ipconfigVerbose: true)
        // 0.4.6 (review): the SMB server's names read, neither set, so that the names may change.
        facts.smbNames = FixFacts.SMBNames(netBIOSName: nil, serverDescription: nil)
        return facts
    }

    private let all: Set<FixID> = [.locationServicesOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName, .ipconfigVerboseOff]

    /// The Mac after the helper's steps took.
    private func applied(_ facts: FixFacts, _ steps: [FixStep]) -> FixFacts {
        var out = facts
        for step in steps {
            switch (step.target, step.value) {
            case (.locationServices, .flag(let on)): out.locationServices = on
            case (.cityKey(let key), .absent): out.cityKeys?[key] = nil
            case (.cityKey(let key), .blob(let data)): out.cityKeys?[key] = data
            case (.ipv6(let service), .ipv6(let mode)):
                out.networkServices = out.networkServices?.map { $0.name == service ? FixFacts.NetworkService(name: $0.name, physical: $0.physical, ipv6: mode) : $0 }
            case (.computerName, .text(let name)): out.names?.computerName = name
            case (.localHostName, .text(let name)): out.names?.localHostName = name
            case (.hostName, .text(let name)): out.names?.hostName = name
            case (.hostName, .absent): out.names?.hostName = nil
            case (.ipconfigVerbose, .flag(let on)): out.ipconfigVerbose = on
            default: XCTFail("unexpected step \(step)")
            }
        }
        return out
    }

    func testOriginalsAreKeptBeforeTheFirstChangeAndNeverOverwritten() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0))
        XCTAssertEqual(originals.locationServices?.value, true)
        XCTAssertEqual(originals.ipv6Modes["Wi-Fi"]?.value, "automatic")
        XCTAssertNil(originals.ipv6Modes["My VPN"], "not a physical service")
        XCTAssertEqual(originals.computerName?.value, "Anna's MacBook Pro")
        XCTAssertEqual(originals.localHostName?.value, "Annas-MacBook-Pro")
        XCTAssertEqual(originals.hostName?.value, "anna-mbp")
        XCTAssertEqual(originals.ipconfigVerbose?.value, true)
        let blob = HelperFixes.cityKeys(blob: originals.cityKeys!.value!)
        XCTAssertEqual(blob, ["com.apple.TimeZonePref.Last_Selected_City": cityA, "com.apple.preferences.timezone.selected_city": cityB])
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)

        // A later plan from the helper's own values records nothing over them.
        var later = applied(mac, steps)
        later.cityKeys?[key("com.apple.preferences.timezone.new.selected_city")] = Data("the system's".utf8)
        later.names?.computerName = "Someone Else"
        let again = FixPlan.plan(current: later, wanted: all, exitCountry: nil)
        XCTAssertFalse(HelperFixes.keepOriginals(of: again, facts: later, in: &originals, at: t0 + 10))
        XCTAssertEqual(originals.computerName?.value, "Anna's MacBook Pro")
        XCTAssertEqual(HelperFixes.cityKeys(blob: originals.cityKeys!.value!)?.count, 2)
    }

    func testAStepWhoseOriginalWasNotKeptIsNotCarriedOut() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        let none = HelperOriginals()
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: none), [])
        // The user's own stored cities and the region format are the agent's.
        let agents = [FixStep(fix: .cityKeysRemoved, target: .cityKey(key("x", .currentUser)), original: .blob(cityA), value: .absent),
                      FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_CN"), value: .text("zh_JP"))]
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: agents, facts: mac, in: &originals, at: t0)
        XCTAssertEqual(HelperFixes.originalsKept(for: agents, in: originals), [])
        XCTAssertNil(HelperFixes.command(for: agents[0]))
        XCTAssertNil(HelperFixes.command(for: agents[1]))
    }

    func testRestoringPutsBackWhatStillHoldsTheHelpersValue() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        var now = applied(mac, steps)
        // macOS numbered the generic name; somebody set IPv6 by hand since.
        now.names?.computerName = "MacBook Pro (2)"
        now.networkServices = [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: .linkLocal)]
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        let targets = Set(restore.steps.map(\.target))
        XCTAssertTrue(targets.contains(.locationServices))
        XCTAssertTrue(targets.contains(.computerName), "the numbered generic name is the helper's own")
        XCTAssertTrue(targets.contains(.localHostName))
        XCTAssertTrue(targets.contains(.hostName))
        XCTAssertTrue(targets.contains(.ipconfigVerbose))
        XCTAssertTrue(targets.contains(.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))))
        XCTAssertEqual(restore.conflicts.map(\.target), [.ipv6(service: "Wi-Fi")], "somebody's own choice is left")
        let back = applied(now, restore.steps)
        XCTAssertEqual(back.locationServices, true)
        XCTAssertEqual(back.names?.computerName, "Anna's MacBook Pro")
        XCTAssertEqual(back.cityKeys?[key("com.apple.preferences.timezone.selected_city")], cityB)
        XCTAssertEqual(back.ipconfigVerbose, true)

        HelperFixes.forget(restore.forget, remaining: record, in: &originals)
        XCTAssertNil(originals.locationServices)
        XCTAssertNil(originals.computerName)
        XCTAssertNil(originals.cityKeys, "every stored city is back")
        XCTAssertNotNil(originals.ipv6Modes["Wi-Fi"], "the conflict stays on record")
    }

    func testOnlyWhatReadsAsItsOriginalIsForgotten() {
        let steps = FixPlan.plan(current: mac, wanted: [.locationServicesOff, .ipconfigVerboseOff], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        let now = applied(mac, steps)
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        // Read again after the restore: ipconfig is back, Location Services' step did not take.
        var after = now
        after.ipconfigVerbose = true
        XCTAssertEqual(HelperFixes.settled(record: record, current: after), [.ipconfigVerbose])
        XCTAssertTrue(Set(FixPlan.restore(record: record, current: after).forget).contains(.locationServices),
                      "FixPlan lists it for after its step: the helper must not forget it before the step took")
        HelperFixes.forget(HelperFixes.settled(record: record, current: after), remaining: record, in: &originals)
        XCTAssertNil(originals.ipconfigVerbose)
        XCTAssertEqual(originals.locationServices?.value, true)
    }

    func testACityThatWasNotThereBeforeIsNoOriginal() {
        var before = mac
        before.cityKeys = [key("com.apple.TimeZonePref.Last_Selected_City"): cityA]
        let steps = FixPlan.plan(current: before, wanted: [.cityKeysRemoved], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        // The system wrote the city of the zone it was set to.
        now.cityKeys?[key("com.apple.preferences.timezone.selected_city")] = Data("the disguise's city".utf8)
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        XCTAssertEqual(record.entries.map(\.target), [.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))])
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.steps.map(\.value), [.blob(cityA)])
    }

    func testOnlyTheCitiesStillOnRecordKeepTheBlob() {
        let steps = FixPlan.plan(current: mac, wanted: [.cityKeysRemoved], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        let record = HelperFixes.fixRecord(originals: originals, current: applied(mac, steps))
        // One of the two put back: the blob stays for the other.
        HelperFixes.forget([.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))], remaining: record, in: &originals)
        XCTAssertNotNil(originals.cityKeys)
        HelperFixes.forget(record.entries.map(\.target), remaining: record, in: &originals)
        XCTAssertNil(originals.cityKeys)
    }

    func testEachStepBecomesOneCommandWithoutAShell() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        let commands = steps.compactMap(HelperFixes.command(for:))
        XCTAssertEqual(commands.count, steps.count)
        XCTAssertTrue(commands.contains(.locationServices(false)))
        XCTAssertTrue(commands.contains(.cityKey(name: "com.apple.TimeZonePref.Last_Selected_City", value: nil)))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/networksetup", arguments: ["-setv6off", "Wi-Fi"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/scutil", arguments: ["--set", "ComputerName", "MacBook Pro"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/scutil", arguments: ["--set", "LocalHostName", "MacBook-Pro"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/ipconfig", arguments: ["setverbose", "0"])))
        // A name is an argument of its own, whatever it holds.
        let odd = FixStep(fix: .genericComputerName, target: .computerName, original: .text("x"), value: .text("A; rm -rf / #"))
        XCTAssertEqual(HelperFixes.command(for: odd), .run(path: "/usr/sbin/scutil", arguments: ["--set", "ComputerName", "A; rm -rf / #"]))
        // Commands describe themselves without a value.
        XCTAssertFalse(commands.map(\.description).joined().contains("MacBook"))
        XCTAssertFalse(commands.map(\.description).joined().contains("Wi-Fi"))
    }

    // MARK: A host name nobody set (0.4.1)

    /// Without a HostName the kernel's host name comes from DHCP or the provider's reverse lookup,
    /// which can name the place. The fix sets the generic local name and records "there was none".
    func testAHostNameNobodySetIsSetToTheGenericNameAndRemovedAgainAtRestore() throws {
        var unset = mac
        unset.names?.hostName = nil
        let steps = FixPlan.plan(current: unset, wanted: [.genericComputerName], exitCountry: nil)
        let host = try XCTUnwrap(steps.first { $0.target == .hostName })
        XCTAssertEqual(host, FixStep(fix: .genericComputerName, target: .hostName, original: .absent, value: .text("MacBook-Pro")))
        XCTAssertEqual(HelperFixes.command(for: host), .run(path: "/usr/sbin/scutil", arguments: ["--set", "HostName", "MacBook-Pro"]))

        // Recorded as an original with no value, before anything changes, and so carried out.
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: unset, in: &originals, at: t0))
        XCTAssertNotNil(originals.hostName)
        XCTAssertNil(originals.hostName?.value)
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)

        // Restore: the generic name still there is removed again (`scutil --set HostName ""`).
        let now = applied(unset, steps)
        XCTAssertEqual(now.names?.hostName, "MacBook-Pro")
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        XCTAssertTrue(record.entries.contains { $0.target == .hostName && $0.original == .absent && $0.ours == .text("MacBook-Pro") })
        let restore = FixPlan.restore(record: record, current: now)
        let back = try XCTUnwrap(restore.steps.first { $0.target == .hostName })
        XCTAssertEqual(back.value, .absent)
        XCTAssertEqual(HelperFixes.command(for: back), .run(path: "/usr/sbin/scutil", arguments: ["--set", "HostName", ""]))
        // Read back as "not set": done, and the original is forgotten.
        let after = applied(now, restore.steps)
        XCTAssertNil(after.names?.hostName)
        let settled = HelperFixes.settled(record: record, current: after)
        XCTAssertTrue(settled.contains(.hostName))
        HelperFixes.forget(settled, remaining: record, in: &originals)
        XCTAssertNil(originals.hostName)
        // Applied again from there: nothing new is planned over the helper's own value.
        XCTAssertFalse(FixPlan.plan(current: now, wanted: [.genericComputerName], exitCountry: nil).contains { $0.target == .hostName })
    }

    func testAHostNameTheUserSetSinceIsLeftAloneAtRestore() {
        var unset = mac
        unset.names?.hostName = nil
        let steps = FixPlan.plan(current: unset, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: unset, in: &originals, at: t0)
        var now = applied(unset, steps)
        now.names?.hostName = "my-own-name"
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertFalse(restore.steps.contains { $0.target == .hostName })
        XCTAssertEqual(restore.conflicts.map(\.target), [.hostName])
        XCTAssertFalse(restore.forget.contains(.hostName))
        // Removed by somebody since: that is how it was, and it is only forgotten.
        now.names?.hostName = nil
        let gone = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertFalse(gone.steps.contains { $0.target == .hostName })
        XCTAssertTrue(gone.forget.contains(.hostName))
    }

    /// A 0.4.0 helper reads the record a 0.4.1 helper wrote (a downgrade, or the update's way
    /// back): the host name's original with no value is an entry without "value", which the
    /// decoding of 0.4.0 (unchanged) reads as "recorded, nothing to put back", and the schema of
    /// the record stays the same.
    func testARecordWithAHostNameOriginalOfNoValueDecodesAsBefore() throws {
        var record = HelperRecord()
        record.originals.keep(\.hostName, String?.none, at: t0)
        record.originals.keep(\.computerName, "Anna's MacBook Pro", at: t0)
        let data = try JSONEncoder().encode(record)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, HelperRecord.currentSchema)
        let originals = try XCTUnwrap(object["originals"] as? [String: Any])
        let host = try XCTUnwrap(originals["hostName"] as? [String: Any])
        XCTAssertNil(host["value"], "no value: absent from the entry, as a missing link or key always was")
        XCTAssertEqual(host["at"] as? Double, t0)
        let read = try JSONDecoder().decode(HelperRecord.self, from: data)
        XCTAssertNotNil(read.originals.hostName)
        XCTAssertNil(read.originals.hostName?.value)
        XCTAssertEqual(read.originals.computerName?.value, "Anna's MacBook Pro")
        // The entry as 0.4.0 wrote one for a host name that was set still reads the same.
        let old = try JSONDecoder().decode(HelperOriginals.self, from: Data(#"{"hostName":{"value":"anna-mbp","at":1800000000}}"#.utf8))
        XCTAssertEqual(old.hostName?.value, "anna-mbp")
        let none = try JSONDecoder().decode(HelperOriginals.self, from: Data(#"{"hostName":{"at":1800000000}}"#.utf8))
        XCTAssertNotNil(none.hostName)
        XCTAssertNil(none.hostName?.value)
    }

    // MARK: Where a fix stands

    func testAFixThatTookIsAppliedAndOneThatDidNotCannotOnThisMac() {
        let left = [FixStep(fix: .genericComputerName, target: .computerName, original: .text("a"), value: .text("b"))]
        XCTAssertEqual(HelperFixes.status(of: .genericComputerName, remaining: left, blockers: [], carriedOut: left), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.status(of: .ipconfigVerboseOff, remaining: left, blockers: [], carriedOut: []), .applied)
        XCTAssertEqual(HelperFixes.status(of: .ipv6OffOnPhysical, remaining: [],
                                          blockers: [FixBlocker(fix: .ipv6OffOnPhysical, reason: .ipv6OnlyNetwork)], carriedOut: []), .pending)
        XCTAssertEqual(HelperFixes.status(of: .cityKeysRemoved, remaining: [],
                                          blockers: [FixBlocker(fix: .cityKeysRemoved, reason: .unreadable)], carriedOut: []), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.status(of: .automaticZoneOff, remaining: [],
                                          blockers: [FixBlocker(fix: .automaticZoneOff, reason: .retired)], carriedOut: []), .notWanted)
        // Location Services the helper wrote wait for the agent's eyes; already off is applied.
        let written = [FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))]
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: written), .pending)
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: []), .applied)
    }

    func testLocationServicesAreJudgedByTheAgentsReadingWithinTenSeconds() {
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: false, now: t0 + 2), .applied)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: true, now: t0 + 5), .pending)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: nil, now: t0 + 10), .pending)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: true, now: t0 + 10.5), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: nil, now: t0 - 5), .cannotOnThisMac,
                       "a clock set back cannot place the write")
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: nil, agentReading: true, now: t0), .pending)
    }

    // MARK: Which fixes a run tries

    /// Field review HELPER-SIP-1: a fix found impossible once (its setting could not be read then)
    /// was skipped at every start for good.
    func testAtEveryStartEveryWantedFixIsTriedAgain() {
        let wanted = HelperFixes.helperFixes + [.regionFollowsExit]
        let failed: [FixID: FixStatus] = [.locationServicesOff: .cannotOnThisMac, .genericComputerName: .cannotOnThisMac,
                                          .cityKeysRemoved: .cannotOnThisMac, .ipv6OffOnPhysical: .cannotOnThisMac,
                                          .ipconfigVerboseOff: .applied]
        XCTAssertEqual(HelperFixes.tryable(scope: .start, wanted: wanted, status: failed), Set(HelperFixes.helperFixes),
                       "the region format is the agent's")
        XCTAssertEqual(HelperFixes.tryable(scope: .admin, wanted: wanted, status: failed), Set(HelperFixes.helperFixes))
        // The checks after a zone change and of the network never loop a fix that did not take.
        XCTAssertEqual(HelperFixes.tryable(scope: .cities, wanted: wanted, status: failed), [])
        XCTAssertEqual(HelperFixes.tryable(scope: .ipv6, wanted: wanted, status: failed), [])
        XCTAssertEqual(HelperFixes.tryable(scope: .cities, wanted: wanted, status: [:]), [.cityKeysRemoved])
        XCTAssertEqual(HelperFixes.tryable(scope: .ipv6, wanted: wanted, status: [.ipv6OffOnPhysical: .pending]), [.ipv6OffOnPhysical])
        // Only what is wanted.
        XCTAssertEqual(HelperFixes.tryable(scope: .start, wanted: [.ipconfigVerboseOff], status: failed), [.ipconfigVerboseOff])
        XCTAssertEqual(HelperFixes.tryable(scope: .cities, wanted: [.ipconfigVerboseOff], status: [:]), [])
        XCTAssertEqual(HelperFixes.tryable(scope: .start, wanted: [], status: failed), [])
        // What is no longer wanted goes back only at an administrator's word and at the start.
        XCTAssertEqual(HelperFixScope.allCases.filter(HelperFixes.takesBackUnwanted), [.admin, .start])
    }

    // MARK: Location Services read as the fix reads them

    func testLocationServicesAreReadFromTheFileElseFromCoreLocation() {
        XCTAssertEqual(HelperFixes.locationReading(file: true, coreLocation: false), true, "locationd's own file comes first")
        XCTAssertEqual(HelperFixes.locationReading(file: false, coreLocation: true), false)
        XCTAssertEqual(HelperFixes.locationReading(file: nil, coreLocation: true), true)
        XCTAssertEqual(HelperFixes.locationReading(file: nil, coreLocation: false), false)
        XCTAssertNil(HelperFixes.locationReading(file: nil, coreLocation: nil))
        // CoreLocation is not asked when the file gives the answer.
        var asked = 0
        func coreLocation() -> Bool? {
            asked += 1
            return true
        }
        _ = HelperFixes.locationReading(file: false, coreLocation: coreLocation())
        XCTAssertEqual(asked, 0)
        _ = HelperFixes.locationReading(file: nil, coreLocation: coreLocation())
        XCTAssertEqual(asked, 1)
    }

    /// Field review HELPER-SIP-1, CI-2: the file could not be read, so the fix was blocked as
    /// unreadable and never attempted. Read from CoreLocation, it is attempted, its original is on
    /// record first, and the restore can put it back.
    func testWithoutTheFileTheFixWorksFromCoreLocationAndCanBeTakenBack() {
        var mac = self.mac
        mac.locationServices = HelperFixes.locationReading(file: nil, coreLocation: true)
        let steps = FixPlan.plan(current: mac, wanted: [.locationServicesOff], exitCountry: nil)
        XCTAssertEqual(steps, [FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))])
        XCTAssertEqual(FixPlan.blockers(current: mac, wanted: [.locationServicesOff], exitCountry: nil), [])
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0))
        XCTAssertEqual(originals.locationServices?.value, true)
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)
        XCTAssertEqual(steps.compactMap(HelperFixes.command(for:)), [.locationServices(false)])
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: steps), .pending)

        // The restore reads them the same way and puts them back.
        var after = mac
        after.locationServices = HelperFixes.locationReading(file: nil, coreLocation: false)
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: after), current: after)
        XCTAssertEqual(restore.steps.compactMap(HelperFixes.command(for:)), [.locationServices(true)])

        // Neither reading: blocked, as before.
        var unread = self.mac
        unread.locationServices = HelperFixes.locationReading(file: nil, coreLocation: nil)
        let blockers = FixPlan.blockers(current: unread, wanted: [.locationServicesOff], exitCountry: nil)
        XCTAssertEqual(blockers, [FixBlocker(fix: .locationServicesOff, reason: .unreadable)])
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: blockers, carriedOut: []), .cannotOnThisMac)
    }

    /// Tried again at the start, a fix found impossible before must not read as applied only
    /// because locationd's file says off: on a Mac where 0.3.0 wrote it and locationd never read it
    /// (the refused restart), the file says off and Location Services are on.
    func testANewTryThatWritesNothingLeavesTheVerdictToTheAgent() {
        // The file reads off, so nothing is planned and nothing written.
        var mac = self.mac
        mac.locationServices = false
        let steps = FixPlan.plan(current: mac, wanted: [.locationServicesOff], exitCountry: nil)
        XCTAssertEqual(steps, [])
        let found = HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: [])
        XCTAssertEqual(found, .applied)
        func after(_ found: FixStatus, before: FixStatus?, did: LocationAttempt = .nothing) -> FixStatus {
            let verdict = HelperFixes.locationAfterRun(found, before: before, did: did)
            XCTAssertEqual(verdict.written, verdict.status == .pending && did != .nothing, "only a run that did something starts the agent's check")
            return verdict.status
        }
        XCTAssertEqual(after(found, before: .cannotOnThisMac), .cannotOnThisMac)
        XCTAssertEqual(after(found, before: .pending), .pending, "a check under way goes on")
        // Then the agent's reading decides: off is applied, on leaves it as it is.
        XCTAssertEqual(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: false, now: t0), .applied)
        XCTAssertNil(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: true, now: t0))
        // Applied before, or never tried: the file alone makes nothing applied (0.4.4, gap A); with
        // no agent reading it is pending, and the agent's reading of off makes it applied. A write
        // of this run goes to the agent's check.
        XCTAssertEqual(after(found, before: .applied), .pending)
        XCTAssertEqual(after(found, before: nil), .pending)
        XCTAssertEqual(HelperFixes.locationAfterRun(found, before: nil, did: .nothing, agentReading: false).status, .applied)
        XCTAssertEqual(after(.pending, before: .cannotOnThisMac, did: .wrote(.tookEffect)), .pending)
        XCTAssertEqual(after(.cannotOnThisMac, before: .applied), .cannotOnThisMac)
        // A write of this run is never applied by the file's word (review BRANCH-HELPER-1): made, the
        // agent decides; not made, it is impossible, though the file read again says off.
        XCTAssertEqual(after(.applied, before: .cannotOnThisMac, did: .wrote(.tookEffect)), .pending)
        XCTAssertEqual(after(.applied, before: nil, did: .wrote(.notUndone)), .cannotOnThisMac)
    }

    /// The self-test's verdict on Location Services says what the fix can work with.
    func testTheSelfTestJudgesTheReadingTheFixUses() {
        func selfTest(_ reading: Bool?) -> HelperSelfTest {
            HelperSelfTest(sip: .enabled, listedZones: 443, resolverIsClient: nil, preboot: .current, locationServices: reading,
                           automaticZone: false, agentRuntime: true, agentForbiddenEntitlements: [], agentMatchesPin: true, at: t0)
        }
        for (file, coreLocation) in [(Bool?.none, Bool?.some(true)), (nil, false), (true, nil), (false, true), (nil, nil)] {
            let reading = HelperFixes.locationReading(file: file, coreLocation: coreLocation)
            var facts = mac
            facts.locationServices = reading
            let blocked = !FixPlan.blockers(current: facts, wanted: [.locationServicesOff], exitCountry: nil).isEmpty
            let verdict = selfTest(reading).verdicts[SelfTestCheck.locationServices.rawValue]
            XCTAssertEqual(verdict, blocked ? SelfTestVerdict.attention.rawValue : SelfTestVerdict.pass.rawValue, "\(String(describing: file)) \(String(describing: coreLocation))")
        }
    }

    // MARK: Restarting locationd

    private let locationdUID: UInt32 = 205

    func testOnlyLocationdItselfIsKilled() {
        func may(pid: Int32 = 389, path: String? = "/usr/libexec/locationd", uid: UInt32? = 205, account: UInt32? = 205,
                 program: String? = "/usr/libexec/locationd") -> Bool {
            LocationdRestart.mayKill(pid: pid, path: path, uid: uid, accountUID: account, launchdProgram: program)
        }
        XCTAssertTrue(may())
        XCTAssertTrue(may(program: nil), "where it always lies, even when launchd does not say")
        XCTAssertTrue(may(path: "/usr/libexec/locationd2", program: "/usr/libexec/locationd2"), "where launchd says it runs it from")
        // Another program, another owner, or anything not known: left alone.
        XCTAssertFalse(may(path: "/usr/libexec/timed"))
        XCTAssertFalse(may(path: "/usr/libexec/timed", program: "/usr/libexec/locationd"))
        XCTAssertFalse(may(path: "/usr/libexec/locationd2", program: "locationd2"), "launchd's word must be a path")
        XCTAssertFalse(may(path: nil))
        XCTAssertFalse(may(uid: 0, account: 205))
        XCTAssertFalse(may(uid: 501))
        XCTAssertFalse(may(uid: nil))
        XCTAssertFalse(may(account: nil))
        XCTAssertFalse(may(uid: 0, account: 0), "never a process of root's")
        // Never launchd, nor what kill() reads as process groups.
        for pid: Int32 in [1, 0, -1, -389] { XCTAssertFalse(may(pid: pid), "\(pid)") }
    }

    /// `launchctl print` is no API (launchctl(1)); where it cannot be read, the process table says
    /// whether locationd runs, and only its own program run by its own account counts. (What might
    /// be locationd and cannot be told: HelperLocationRestartTests.)
    func testWithoutLaunchdsWordTheProcessTableNamesLocationd() {
        let locationd = LocationdRestart.Seen(pid: 389, uid: locationdUID, path: "/usr/libexec/locationd")
        let others = [LocationdRestart.Seen(pid: 501, uid: 501, path: "/Users/anna/locationd"),
                      LocationdRestart.Seen(pid: 91, uid: locationdUID, path: nil, zombie: true)]
        XCTAssertEqual(LocationdRestart.service(inTable: others + [locationd], accountUID: locationdUID), .running(pid: 389))
        XCTAssertEqual(LocationdRestart.service(inTable: others, accountUID: locationdUID), .notRunning, "a zombie runs nothing")
        XCTAssertEqual(LocationdRestart.service(inTable: [], accountUID: locationdUID), .notRunning)
        // Two cannot be told apart; nor can anything without locationd's account.
        let twin = LocationdRestart.Seen(pid: 390, uid: locationdUID, path: "/usr/libexec/locationd")
        XCTAssertEqual(LocationdRestart.service(inTable: [locationd, twin], accountUID: locationdUID), .unknown)
        XCTAssertEqual(LocationdRestart.service(inTable: [locationd], accountUID: nil), .unknown)
        XCTAssertEqual(LocationdRestart.service(inTable: [LocationdRestart.Seen(pid: 389, uid: 0, path: "/usr/libexec/locationd")],
                                                accountUID: 0), .unknown, "never root's")
        XCTAssertEqual(LocationdRestart.service(inTable: [LocationdRestart.Seen(pid: 1, uid: locationdUID, path: "/usr/libexec/locationd")],
                                                accountUID: locationdUID), .notRunning, "never launchd")
        // After the kill, the table's word works as launchd's does.
        XCTAssertTrue(LocationdRestart.isBack(killed: 389, now: LocationdRestart.service(inTable: others, accountUID: locationdUID)))
        XCTAssertFalse(LocationdRestart.isBack(killed: 389, now: LocationdRestart.service(inTable: [locationd], accountUID: locationdUID)))
    }

    func testLocationdIsBackWithAnotherPidOrNone() {
        XCTAssertTrue(LocationdRestart.isBack(killed: 389, now: .running(pid: 412)))
        XCTAssertTrue(LocationdRestart.isBack(killed: 389, now: .notRunning), "started again when something asks for it")
        XCTAssertFalse(LocationdRestart.isBack(killed: 389, now: .running(pid: 389)), "launchd has not seen it go yet")
        XCTAssertFalse(LocationdRestart.isBack(killed: 389, now: .unknown))
        // As launchctl shows it after the kill.
        let shown = LaunchctlParse.service(status: 0, output: "system/com.apple.locationd = {\n\tstate = running\n\tpid = 412\n}\n")
        XCTAssertTrue(LocationdRestart.isBack(killed: 389, now: shown))
    }

    /// Since macOS 14.4 kickstart -k of locationd is refused, and the helper took the write alone for
    /// success: a written setting takes effect only when locationd reads it.
    func testALocationStepTakesEffectOnlyOnceLocationdReadsIt() {
        XCTAssertEqual(LocationdRestart.Outcome.allCases.filter(\.takesEffect), [.restarted, .notRunning])
        for ahead in [false, true] {
            XCTAssertEqual(LocationdRestart.Outcome.allCases.filter { LocationWrite.finish(restart: $0, fileAhead: ahead) { true } == .tookEffect },
                           [.restarted, .notRunning])
        }
        for outcome in LocationdRestart.Outcome.allCases {
            let text = outcome.logText
            XCTAssertFalse(text.isEmpty)
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "no pid in the log: \(text)")
            XCTAssertEqual(HelperLogText.line(text), text)
        }
        XCTAssertEqual(LocationdRestart.target, "system/com.apple.locationd")
        XCTAssertGreaterThanOrEqual(LocationdRestart.wait / LocationdRestart.interval, 10)
    }

    func testAFreshHelperWantsEveryFixOfItsOwn() {
        let state = HelperFixState.initial
        XCTAssertEqual(state.wanted, HelperFixes.defaultFixes, "the opt-in fix waits for an administrator")
        XCTAssertFalse(state.isWanted(.regionFollowsExit), "the region format is the agent's")
        XCTAssertFalse(state.isWanted(.automaticZoneOff), "retired")
        XCTAssertEqual(Set(state.report.values), [.pending])
    }

    func testLocationServicesOffAsTheAgentReadsThemAreAppliedWhateverWasTriedBefore() {
        XCTAssertEqual(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: false, now: t0), .applied,
                       "turned off by hand through the window's one-click way")
        XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: t0, agentReading: true, now: t0 + 11), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: t0, agentReading: true, now: t0 + 3), .pending)
        // Nothing written and on: nothing to say (the lock keeps its reason).
        XCTAssertNil(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: true, now: t0))
        XCTAssertNil(HelperFixes.locationCheck(current: .applied, writtenAt: nil, agentReading: nil, now: t0))
    }

    func testACityThatComesBackAfterItWasRemovedIsNoted() {
        let step = FixStep(fix: .cityKeysRemoved, target: .cityKey(key("x")), original: .blob(cityA), value: .absent)
        XCTAssertTrue(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .applied, steps: [step]))
        // The first removal is no return.
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .pending, steps: [step]))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: nil, steps: [step]))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .applied, steps: []))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .ipconfigVerboseOff, before: .applied, steps: [step]))
    }

    func testTheStateKeepsOnlyWantedFixesAndReportsTheHelpersOwn() throws {
        var state = HelperFixState()
        state.setWanted([.ipconfigVerboseOff, .locationServicesOff, .ipconfigVerboseOff, .regionFollowsExit])
        XCTAssertEqual(state.wanted, [.locationServicesOff, .regionFollowsExit, .ipconfigVerboseOff])
        state.status[.ipconfigVerboseOff] = .applied
        state.locationWrittenAt = t0
        let report = state.report
        XCTAssertEqual(Set(report.keys), Set(HelperFixes.helperFixes).subtracting(HelperFixes.onWireOnlyWhenWanted),
                       "an opt-in fix nobody asked for is not on the wire, nor one newer than 0.4.4")
        XCTAssertEqual(report[.ipconfigVerboseOff], .applied)
        XCTAssertEqual(report[.locationServicesOff], .pending)
        XCTAssertEqual(report[.genericComputerName], .notWanted)
        XCTAssertNil(report[.regionFollowsExit], "the agent's fix is the agent's to report")

        let decoded = try JSONDecoder().decode(HelperFixState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        // What a newer helper wrote and this one does not know is left out.
        let newer = Data(#"{"wanted":["ipconfigVerboseOff","somethingNew"],"status":{"ipconfigVerboseOff":"applied","x":"y","genericComputerName":"applied"}}"#.utf8)
        let read = try JSONDecoder().decode(HelperFixState.self, from: newer)
        XCTAssertEqual(read.wanted, [.ipconfigVerboseOff])
        XCTAssertEqual(read.status, [.ipconfigVerboseOff: .applied])

        state.setWanted([])
        XCTAssertNil(state.locationWrittenAt)
        XCTAssertEqual(state.status, [:])
        XCTAssertFalse(state.locationNeverTook, "it had no status: nothing says that it never took")
        XCTAssertFalse("\(state)".contains("ipconfig"))
    }
}

// MARK: - System DNS follows the VPN (0.4.4)

extension HelperFixesTests {
    func testEachDNSStepBecomesOneNetworksetupCommandWithoutAShell() {
        let target = FixTarget.dnsServers(service: "Anna's Wi-Fi; rm -rf /")
        XCTAssertEqual(HelperFixes.command(for: FixStep(fix: .systemDNSFollowsVPN, target: target, original: .absent, value: .list(["127.0.0.1"]))),
                       .run(path: "/usr/sbin/networksetup", arguments: ["-setdnsservers", "Anna's Wi-Fi; rm -rf /", "127.0.0.1"]))
        XCTAssertEqual(HelperFixes.command(for: FixStep(fix: .systemDNSFollowsVPN, target: target, original: .list(["127.0.0.1"]), value: .absent)),
                       .run(path: "/usr/sbin/networksetup", arguments: ["-setdnsservers", "Anna's Wi-Fi; rm -rf /", "Empty"]))
        // A user's list of four comes back whole (review: it was recorded, written over, and had no
        // command to put it back).
        XCTAssertEqual(HelperFixes.command(for: FixStep(fix: .systemDNSFollowsVPN, target: target, original: .list(["127.0.0.1"]),
                                                        value: .list(["192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"]))),
                       .run(path: "/usr/sbin/networksetup",
                            arguments: ["-setdnsservers", "Anna's Wi-Fi; rm -rf /", "192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"]))
        // Nothing networksetup would take: no command, and the step counts as failed.
        for value in [FixValue.list([]), .list(["192.0.2.1", "nameserver"]), .flag(true), .text("x")] {
            XCTAssertNil(HelperFixes.command(for: FixStep(fix: .systemDNSFollowsVPN, target: target, original: .absent, value: value)), "\(value)")
        }
        XCTAssertNil(HelperFixes.command(for: FixStep(fix: .systemDNSFollowsVPN, target: .dnsServers(service: "-x"), original: .absent,
                                                      value: .absent)))
    }

    func testForgettingADNSTargetDropsItsEntryOnly() {
        var originals = HelperOriginals()
        originals.dnsServers = ["Wi-Fi": DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0),
                                "Ethernet": DNSFollowEntry(original: .automatic, ours: .manual(["127.0.0.1"]), at: t0)]
        HelperFixes.forget([.dnsServers(service: "Wi-Fi")], remaining: FixRecord(), in: &originals)
        XCTAssertEqual(Array(originals.dnsServers.keys), ["Ethernet"])
    }
}
