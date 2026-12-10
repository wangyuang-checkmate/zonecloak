import XCTest
@testable import ZCCore

final class FixPlanTests: XCTestCase {
    private let selected = FixFacts.CityKey(scope: .anyUser, name: "com.apple.preferences.timezone.selected_city")
    private let lastSelected = FixFacts.CityKey(scope: .currentUser, name: "com.apple.TimeZonePref.Last_Selected_City")

    /// A Mac before any fix: everything the fixes are about gives something away.
    private func leaky() -> FixFacts {
        var facts = leakyBefore045()
        // 0.4.5's readings, as they stand where nothing is to change (`LAN045Tests` has the rest).
        facts.ipconfigHideWiFiInfo = .flag(true)
        facts.timeServer = TimeServer.ours
        return facts
    }

    private func leakyBefore045() -> FixFacts {
        FixFacts(locationServices: true,
                 automaticZone: true,
                 cityKeys: [lastSelected: Data("31.23,121.47,Asia/Shanghai,CN,Shanghai".utf8), selected: Data("AppleMapID 1234".utf8)],
                 networkServices: [
                    .init(name: "Wi-Fi", physical: true, ipv6: .automatic),
                    .init(name: "Thunderbolt Bridge", physical: true, ipv6: .off),
                    .init(name: "USB 10/100/1000 LAN", physical: true, ipv6: .other("manual 2001:db8::5/64 via 2001:db8::1")),
                    .init(name: "Anna's iPhone", physical: false, ipv6: .automatic),
                 ],
                 uplinkHasIPv4: true,
                 names: .init(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: nil),
                 modelFamily: "MacBook Pro",
                 regionFormat: "zh-Hans_CN",
                 ipconfigVerbose: true)
    }

    private let all = Set(FixID.allCases)

    // MARK: - Each fix

    func testLocationServicesAreTurnedOffAndTheirStateBeforeIsTheOriginalToRecord() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.locationServicesOff], exitCountry: "JP"),
                       [FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))])
    }

    /// Spec v2 §1: no longer written (moot while Location Services are off); see FixPlanV2Tests.
    func testTheAutomaticZoneIsNoLongerTurnedOff() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.automaticZoneOff], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: leaky(), wanted: [.automaticZoneOff], exitCountry: "JP"),
                       [FixBlocker(fix: .automaticZoneOff, reason: .retired)])
    }

    func testIpconfigVerboseModeIsTurnedOff() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.ipconfigVerboseOff], exitCountry: "JP"),
                       [FixStep(fix: .ipconfigVerboseOff, target: .ipconfigVerbose, original: .flag(true), value: .flag(false))])
    }

    func testASwitchThatIsOffAlreadyNeedsNoStep() {
        var facts = leaky()
        facts.locationServices = false
        facts.automaticZone = false
        facts.ipconfigVerbose = false
        let wanted: Set<FixID> = [.locationServicesOff, .ipconfigVerboseOff]
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: wanted, exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: wanted, exitCountry: "JP"), [])
    }

    func testASettingThatCannotBeReadIsNotChangedSinceItsOriginalCouldNotBeRecorded() {
        let facts = FixFacts(uplinkHasIPv4: true)
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: all, exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: all, exitCountry: "JP"),
                       // The system DNS fix is `DNSFollow`'s to decide (0.4.4): never planned or blocked here.
                       // Nor the live fixes of 0.4.5 (`LeasePin`, `RouterBlock`, `DeviceRegion`).
                       FixID.allCases.filter { !HelperFixes.liveFixes.contains($0) }
                           .map { FixBlocker(fix: $0, reason: $0 == .automaticZoneOff ? .retired : .unreadable) })
    }

    func testEveryStoredCityIsRemovedAfterItsValueIsRecorded() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.cityKeysRemoved], exitCountry: "JP"), [
            FixStep(fix: .cityKeysRemoved, target: .cityKey(selected), original: .blob(Data("AppleMapID 1234".utf8)), value: .absent),
            FixStep(fix: .cityKeysRemoved, target: .cityKey(lastSelected),
                    original: .blob(Data("31.23,121.47,Asia/Shanghai,CN,Shanghai".utf8)), value: .absent),
        ])
        var none = leaky()
        none.cityKeys = [:]
        XCTAssertEqual(FixPlan.plan(current: none, wanted: [.cityKeysRemoved], exitCountry: "JP"), [])
    }

    func testTheKnownCityKeysAreTheThreeEntriesInBothDomains() {
        XCTAssertEqual(FixFacts.CityKey.known.count, 6)
        XCTAssertEqual(Set(FixFacts.CityKey.known.map(\.name)), [
            "com.apple.preferences.timezone.selected_city", "com.apple.preferences.timezone.new.selected_city",
            "com.apple.TimeZonePref.Last_Selected_City",
        ])
        XCTAssertEqual(Set(FixFacts.CityKey.known.map(\.scope)), [.anyUser, .currentUser])
    }

    func testIPv6IsTurnedOffOnPhysicalServicesOnly() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.ipv6OffOnPhysical], exitCountry: "JP"), [
            FixStep(fix: .ipv6OffOnPhysical, target: .ipv6(service: "USB 10/100/1000 LAN"),
                    original: .ipv6(.other("manual 2001:db8::5/64 via 2001:db8::1")), value: .ipv6(.off)),
            FixStep(fix: .ipv6OffOnPhysical, target: .ipv6(service: "Wi-Fi"), original: .ipv6(.automatic), value: .ipv6(.off)),
        ])
    }

    func testLinkLocalOnlyAlreadyKeepsIPv6OnTheLink() {
        var facts = leaky()
        facts.networkServices = [.init(name: "Wi-Fi", physical: true, ipv6: .linkLocal)]
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"), [])
    }

    func testIPv6StaysOnWhereTheNetworkHasNoIPv4() {
        var facts = leaky()
        facts.uplinkHasIPv4 = false
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"),
                       [FixBlocker(fix: .ipv6OffOnPhysical, reason: .ipv6OnlyNetwork)])
    }

    func testAServiceWhoseIPv6CannotBeReadIsLeftAndSaidWhileTheOthersAreFixed() {
        var facts = leaky()
        facts.networkServices = [.init(name: "Ethernet", physical: true, ipv6: nil), .init(name: "Wi-Fi", physical: true, ipv6: .automatic)]
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"),
                       [FixStep(fix: .ipv6OffOnPhysical, target: .ipv6(service: "Wi-Fi"), original: .ipv6(.automatic), value: .ipv6(.off))])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.ipv6OffOnPhysical], exitCountry: "JP"),
                       [FixBlocker(fix: .ipv6OffOnPhysical, reason: .unreadable)])
    }

    func testTheGenericNameIsTheModelFamilyOrElseMac() {
        XCTAssertEqual(FixPlan.genericName(modelFamily: "MacBook Pro"), "MacBook Pro")
        XCTAssertEqual(FixPlan.genericName(modelFamily: "iMac"), "iMac")
        XCTAssertEqual(FixPlan.genericName(modelFamily: "Mac mini"), "Mac mini")
        XCTAssertEqual(FixPlan.genericName(modelFamily: "  MacBook  Air "), "MacBook Air")
        // A model identifier, a name somebody typed, nothing: none of them is a family.
        for other in ["Mac15,3", "Anna's Mac", "Mac Anna", "MacBook Pro (14-inch, 2023)", "", nil] as [String?] {
            XCTAssertEqual(FixPlan.genericName(modelFamily: other), "Mac", other ?? "nil")
        }
    }

    func testTheLocalHostNameIsDerivedFromTheNameAsMacOSDoesIt() {
        XCTAssertEqual(FixPlan.localHostName(from: "MacBook Pro"), "MacBook-Pro")
        XCTAssertEqual(FixPlan.localHostName(from: "Mac mini"), "Mac-mini")
        XCTAssertEqual(FixPlan.localHostName(from: "Anna's MacBook Pro"), "Annas-MacBook-Pro")
        XCTAssertEqual(FixPlan.localHostName(from: "  two  spaces - and a dash "), "two-spaces-and-a-dash")
        XCTAssertEqual(FixPlan.localHostName(from: "!!!"), "Mac")
        XCTAssertEqual(FixPlan.localHostName(from: String(repeating: "a", count: 80)).count, 63)
    }

    func testTheComputerIsRenamedGenericallyAndAnUnsetHostNameIsSetToTheGenericName() {
        // Without a host name the kernel's comes from DHCP or a reverse lookup (0.4.1): it is set,
        // and "there was none" is its original.
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.genericComputerName], exitCountry: "JP"), [
            FixStep(fix: .genericComputerName, target: .computerName, original: .text("Anna's MacBook Pro"), value: .text("MacBook Pro")),
            FixStep(fix: .genericComputerName, target: .localHostName, original: .text("Annas-MacBook-Pro"), value: .text("MacBook-Pro")),
            FixStep(fix: .genericComputerName, target: .hostName, original: .absent, value: .text("MacBook-Pro")),
        ])
    }

    func testAHostNameThatIsSetIsMadeGenericToo() {
        var facts = leaky()
        facts.names = .init(computerName: "MacBook Pro", localHostName: "MacBook-Pro", hostName: "annas-mbp.example.org")
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: "JP"), [
            FixStep(fix: .genericComputerName, target: .hostName, original: .text("annas-mbp.example.org"), value: .text("MacBook-Pro")),
        ])
    }

    func testTheRegionFormatKeepsTheLanguageAndTakesTheExitCountry() {
        XCTAssertEqual(FixPlan.regionFormat(keeping: "zh-Hans_CN", country: "JP"), "zh-Hans_JP")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "zh_Hant_TW", country: "US"), "zh-Hant_US")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "en_US", country: "jp"), "en_JP")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "en", country: "DE"), "en_DE")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "es_419", country: "MX"), "es_MX")
        // Keywords can carry the home region ("rg") or currency: they go.
        XCTAssertEqual(FixPlan.regionFormat(keeping: "en_US@rg=cnzzzz;currency=CNY", country: "GB"), "en_GB")
        XCTAssertEqual(FixPlan.regionFormat(keeping: "en@rg=cnzzzz", country: "GB"), "en_GB")
        XCTAssertNil(FixPlan.regionFormat(keeping: "", country: "JP"))
        XCTAssertNil(FixPlan.regionFormat(keeping: "1234", country: "JP"))
        XCTAssertNil(FixPlan.regionFormat(keeping: "en_US", country: "Japan"))

        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.regionFollowsExit], exitCountry: "JP"),
                       [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP"))])
    }

    func testTheRegionWaitsForAnExitCountry() {
        for country in [nil, "", "JPN", "Japan", "J1", "ZZ", "eu"] as [String?] {
            XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [.regionFollowsExit], exitCountry: country), [], country ?? "nil")
            XCTAssertEqual(FixPlan.blockers(current: leaky(), wanted: [.regionFollowsExit], exitCountry: country),
                           [FixBlocker(fix: .regionFollowsExit, reason: .noExitCountry)], country ?? "nil")
        }
    }

    func testARegionFormatThatCannotBeUnderstoodIsLeftAsItIs() {
        var facts = leaky()
        facts.regionFormat = "??"
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.regionFollowsExit], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.regionFollowsExit], exitCountry: "JP"),
                       [FixBlocker(fix: .regionFollowsExit, reason: .unreadable)])
    }

    func testOnlyTheWantedFixesArePlannedInTheirOrder() {
        XCTAssertEqual(FixPlan.plan(current: leaky(), wanted: [], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: FixFacts(uplinkHasIPv4: false), wanted: [], exitCountry: nil), [])
        let steps = FixPlan.plan(current: leaky(), wanted: all, exitCountry: "JP")
        XCTAssertEqual(steps.map(\.fix), [
            .locationServicesOff, .cityKeysRemoved, .cityKeysRemoved, .ipv6OffOnPhysical, .ipv6OffOnPhysical,
            .genericComputerName, .genericComputerName, .genericComputerName, .regionFollowsExit, .ipconfigVerboseOff,
        ])
    }

    // MARK: - Applying, idempotence and taking back

    func testPlanningAgainAfterTheStepsFindsNothingToDo() {
        let steps = FixPlan.plan(current: leaky(), wanted: all, exitCountry: "JP")
        let fixed = leaky().after(steps)
        XCTAssertEqual(FixPlan.plan(current: fixed, wanted: all, exitCountry: "JP"), [])
        // Only the note that the automatic zone is no longer one of the fixes, and (0.4.6) that the
        // browsers' policies were not read by these facts.
        XCTAssertEqual(FixPlan.blockers(current: fixed, wanted: all, exitCountry: "JP"),
                       [FixBlocker(fix: .automaticZoneOff, reason: .retired), FixBlocker(fix: .browserWebRTCPolicy, reason: .unreadable)])
    }

    func testRestorePutsBackEverythingThatIsStillOurs() {
        let before = leaky()
        let steps = FixPlan.plan(current: before, wanted: all, exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)                 // before anything is changed
        let fixed = before.after(steps)

        let restore = FixPlan.restore(record: record, current: fixed)
        XCTAssertTrue(restore.isClean)
        XCTAssertEqual(restore.steps.count, steps.count)
        XCTAssertEqual(Set(restore.forget), Set(steps.map(\.target)))
        XCTAssertEqual(fixed.after(restore.steps), before)
        record.forget(restore.forget)
        XCTAssertEqual(record, FixRecord())
    }

    func testRestoreLeavesAndReportsWhatSomebodyChangedSince() {
        let steps = FixPlan.plan(current: leaky(), wanted: [.genericComputerName, .locationServicesOff], exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        var now = leaky().after(steps)
        now.names?.computerName = "Bob's Mac"

        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.conflicts, [FixConflict(fix: .genericComputerName, target: .computerName,
                                                       ours: .text("MacBook Pro"), found: .text("Bob's Mac"))])
        XCTAssertFalse(restore.steps.contains { $0.target == .computerName })
        XCTAssertFalse(restore.forget.contains(.computerName))
        XCTAssertEqual(Set(restore.steps.map(\.target)), [.locationServices, .localHostName, .hostName])
        XCTAssertFalse(restore.isClean)
        XCTAssertEqual(now.after(restore.steps).names?.computerName, "Bob's Mac")
    }

    func testRestoreForgetsWhatIsAlreadyBackWithoutAStep() {
        let steps = FixPlan.plan(current: leaky(), wanted: [.locationServicesOff], exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        var now = leaky().after(steps)
        now.locationServices = true                    // the user turned it back on
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.steps, [])
        XCTAssertEqual(restore.forget, [.locationServices])
        XCTAssertTrue(restore.isClean)
    }

    func testRestoreLeavesWhatCannotBeReadAndKeepsItOnRecord() {
        let steps = FixPlan.plan(current: leaky(), wanted: [.locationServicesOff, .ipv6OffOnPhysical], exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        var now = leaky().after(steps)
        now.locationServices = nil
        now.networkServices?.removeAll { $0.name == "Wi-Fi" }      // renamed or removed since
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.unreadable, [.locationServices, .ipv6(service: "Wi-Fi")])
        XCTAssertEqual(restore.steps.map(\.target), [.ipv6(service: "USB 10/100/1000 LAN")])
        XCTAssertEqual(restore.forget, [.ipv6(service: "USB 10/100/1000 LAN")])
        XCTAssertFalse(restore.isClean)
    }

    func testRestoringASecondTimeDoesNothing() {
        let steps = FixPlan.plan(current: leaky(), wanted: all, exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        var world = leaky().after(steps)
        let first = FixPlan.restore(record: record, current: world)
        world = world.after(first.steps)
        record.forget(first.forget)
        let second = FixPlan.restore(record: record, current: world)
        XCTAssertEqual(second, FixRestore())
    }

    func testRestoreCanTakeBackSomeFixesOnly() {
        let steps = FixPlan.plan(current: leaky(), wanted: all, exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        let restore = FixPlan.restore(record: record, current: leaky().after(steps), fixes: [.locationServicesOff, .regionFollowsExit])
        XCTAssertEqual(restore.steps, [
            FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(false), value: .flag(true)),
            FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_JP"), value: .text("zh-Hans_CN")),
        ])
        XCTAssertEqual(restore.forget, [.locationServices, .regionFormat])
    }

    func testChangingOurOwnValueKeepsTheFirstOriginal() {
        var record = FixRecord()
        let toJapan = FixPlan.plan(current: leaky(), wanted: [.regionFollowsExit], exitCountry: "JP")
        record.record(toJapan, at: 100)
        let inJapan = leaky().after(toJapan)
        // The exit moves on: the step starts from the helper's own value, which is no original.
        let toAmerica = FixPlan.plan(current: inJapan, wanted: [.regionFollowsExit], exitCountry: "US")
        XCTAssertEqual(toAmerica, [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_JP"), value: .text("zh-Hans_US"))])
        record.record(toAmerica, at: 200)
        XCTAssertEqual(record.entries, [FixRecordEntry(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"),
                                                       ours: .text("zh-Hans_US"), recordedAt: 100)])
        let restore = FixPlan.restore(record: record, current: inJapan.after(toAmerica))
        XCTAssertEqual(restore.steps.map(\.value), [.text("zh-Hans_CN")])
    }

    func testChangingAValueThatReplacedOursKeepsTheFirstOriginalToo() {
        // The system wrote a stored city again when the zone changed: a trace of the disguise,
        // which must not come back as the original.
        var record = FixRecord()
        let removal = FixPlan.plan(current: leaky(), wanted: [.cityKeysRemoved], exitCountry: "JP")
        record.record(removal, at: 100)
        var now = leaky().after(removal)
        now.cityKeys?[lastSelected] = Data("35.68,139.69,Asia/Tokyo,JP,Tokyo".utf8)
        let again = FixPlan.plan(current: now, wanted: [.cityKeysRemoved], exitCountry: "JP")
        XCTAssertEqual(again.map(\.original), [.blob(Data("35.68,139.69,Asia/Tokyo,JP,Tokyo".utf8))])
        record.record(again, at: 200)
        XCTAssertEqual(record.entry(for: .cityKey(lastSelected)),
                       FixRecordEntry(fix: .cityKeysRemoved, target: .cityKey(lastSelected),
                                      original: .blob(Data("31.23,121.47,Asia/Shanghai,CN,Shanghai".utf8)), ours: .absent, recordedAt: 100))
        // Taken back, the Mac is as it was before the first change.
        XCTAssertEqual(now.after(again).after(FixPlan.restore(record: record, current: now.after(again)).steps), leaky())
    }

    func testAStepBackToTheOriginalLeavesNothingOnRecord() {
        var facts = leaky()
        facts.regionFormat = "en_JP"
        var record = FixRecord()
        let toAmerica = FixPlan.plan(current: facts, wanted: [.regionFollowsExit], exitCountry: "US")
        record.record(toAmerica, at: 100)
        let back = FixPlan.plan(current: facts.after(toAmerica), wanted: [.regionFollowsExit], exitCountry: "JP")
        record.record(back, at: 200)
        XCTAssertEqual(record, FixRecord())
    }

    func testTheRecordKeepsTheOrderOfTheFixesWhateverTheOrderOfRecording() {
        var record = FixRecord()
        record.record(FixPlan.plan(current: leaky(), wanted: [.regionFollowsExit], exitCountry: "JP"), at: 100)
        record.record(FixPlan.plan(current: leaky(), wanted: [.locationServicesOff], exitCountry: "JP"), at: 200)
        XCTAssertEqual(record.entries.map(\.target), [.locationServices, .regionFormat])
    }

    func testTheRecordIsKeptAcrossEncoding() throws {
        var record = FixRecord()
        record.record(FixPlan.plan(current: leaky(), wanted: all, exitCountry: "JP"), at: 100)
        let decoded = try StateCoding.decode(FixRecord.self, from: try StateCoding.encode(record))
        XCTAssertEqual(decoded, record)
        // Every planned setting but the automatic zone, which is not planned any more (the host
        // name, unset before, among them since 0.4.1).
        XCTAssertEqual(decoded.entries.count, 10)
    }

    // MARK: - Privacy

    func testNothingPrintedCarriesTheNameTheRegionTheCityOrAnAddress() {
        let facts = leaky()
        let steps = FixPlan.plan(current: facts, wanted: all, exitCountry: "JP")
        var record = FixRecord()
        record.record(steps, at: 100)
        var changed = facts.after(steps)
        changed.names?.computerName = "Bob's Mac"
        let restore = FixPlan.restore(record: record, current: changed)
        var dumped = ""
        dump(facts, to: &dumped)
        dump(record, to: &dumped)
        dump(restore, to: &dumped)
        let printed = ["\(facts)", "\(steps)", "\(record)", "\(restore)", "\(record.entries)", "\(restore.conflicts)",
                       String(reflecting: facts), String(reflecting: steps), dumped].joined(separator: "\n")
        for word in ["Anna", "Bob", "zh-Hans", "_CN", "_JP", "Shanghai", "AppleMapID", "2001:db8", "iPhone", "USB 10"] {
            XCTAssertFalse(printed.contains(word), "\(word) in:\n\(printed)")
        }
    }
}

// MARK: - A tiny Mac

extension FixFacts {
    /// What the macOS layer would read after carrying the steps out.
    func after(_ steps: [FixStep]) -> FixFacts {
        var facts = self
        for step in steps {
            switch (step.target, step.value) {
            case (.locationServices, .flag(let on)): facts.locationServices = on
            case (.automaticZone, .flag(let on)): facts.automaticZone = on
            case (.ipconfigVerbose, .flag(let on)): facts.ipconfigVerbose = on
            case (.cityKey(let key), .absent): facts.cityKeys?[key] = nil
            case (.cityKey(let key), .blob(let data)): facts.cityKeys?[key] = data
            case (.ipv6(let service), .ipv6(let mode)):
                if let index = facts.networkServices?.firstIndex(where: { $0.name == service }) { facts.networkServices?[index].ipv6 = mode }
            case (.computerName, .text(let name)): facts.names?.computerName = name
            case (.localHostName, .text(let name)): facts.names?.localHostName = name
            case (.hostName, .text(let name)): facts.names?.hostName = name
            case (.hostName, .absent): facts.names?.hostName = nil
            case (.regionFormat, .text(let format)): facts.regionFormat = format
            default: XCTFail("no such setting: \(step)")
            }
        }
        return facts
    }
}

// MARK: - System DNS follows the VPN (0.4.4)

extension FixPlanTests {
    func testThePlanLeavesTheDNSFixToItsOwnDecision() {
        let facts = FixFacts(networkServices: [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: .off, dns: .automatic)],
                             uplinkHasIPv4: true)
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.systemDNSFollowsVPN], exitCountry: "JP"), [])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.systemDNSFollowsVPN], exitCountry: "JP"), [])
        // Its settings read as the macOS layer read them, through physical services only.
        XCTAssertEqual(facts.value(of: .dnsServers(service: "Wi-Fi")), .absent)
        XCTAssertNil(facts.value(of: .dnsServers(service: "My VPN")))
        let manual = FixFacts(networkServices: [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: nil, dns: .manual(["192.0.2.53"])),
                                                FixFacts.NetworkService(name: "My VPN", physical: false, ipv6: nil, dns: .manual(["198.18.0.2"]))],
                              uplinkHasIPv4: true)
        XCTAssertEqual(manual.value(of: .dnsServers(service: "Wi-Fi")), .list(["192.0.2.53"]))
        XCTAssertNil(manual.value(of: .dnsServers(service: "My VPN")), "not physical: never the fix's")
    }
}
