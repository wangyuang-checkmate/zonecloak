import XCTest
@testable import ZCCore

/// 0.4.5, workstream A: the version gate, the region fix's table and decisions, its record and
/// status field on the wire, the saved Wi‑Fi requests, and the window's part of both.
final class WorkA045Tests: XCTestCase {
    private typealias S = WindowSamples
    private let region = FixID.deviceRegionFollowsExit

    // MARK: Which helper knows what

    func testTheVersionGateGoesByTheFirstVersionOfEachFeature() {
        XCTAssertFalse(HelperVersionGate.helperKnows(.deviceRegionFollowsExit, version: "0.4.4"))
        XCTAssertFalse(HelperVersionGate.helperKnows(.listSavedWiFi, version: "0.4.4"))
        XCTAssertFalse(HelperVersionGate.helperKnows(.forgetWiFiNetworks, version: "0.3.1"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.deviceRegionFollowsExit, version: "0.4.5"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.deviceRegionFollowsExit, version: "0.4.5-dev"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.listSavedWiFi, version: "0.5.0"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.forgetWiFiNetworks, version: "1.0"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.systemDNSFollowsVPN, version: "0.4.4"))
        XCTAssertFalse(HelperVersionGate.helperKnows(.systemDNSFollowsVPN, version: "0.4.3"))
        XCTAssertTrue(HelperVersionGate.helperKnows(.deviceRegionFollowsExit, version: nil), "not known: a build of one's own")
        XCTAssertTrue(HelperVersionGate.helperKnows(.deviceRegionFollowsExit, version: "dev"))
        XCTAssertTrue(HelperVersionGate.helperKnows(fix: .locationServicesOff, version: "0.3.0"), "every helper knows the first fixes")
        XCTAssertFalse(HelperVersionGate.helperKnows(fix: region, version: "0.4.4"))
        // The 0.4.4 gate is the same as before.
        XCTAssertFalse(DNSFollow.helperKnowsFix(version: "0.4.3"))
        XCTAssertTrue(DNSFollow.helperKnowsFix(version: "0.4.4"))
    }

    // MARK: The region fix's table

    func testTheExitCountryGivesItsRegionCodeAndTheUnitedStatesForAnyOther() throws {
        let japan = try XCTUnwrap(DeviceRegion.target(forCountry: "JP"))
        XCTAssertEqual(japan, DeviceRegionTarget(region: "J/A", country: "JPN", known: true))
        XCTAssertEqual(DeviceRegion.target(forCountry: "us")?.region, "LL/A")
        XCTAssertEqual(DeviceRegion.target(forCountry: "HK")?.region, "ZP/A")
        XCTAssertEqual(DeviceRegion.target(forCountry: "CN")?.country, "CHN")
        XCTAssertEqual(DeviceRegion.target(forCountry: "ZW"), DeviceRegionTarget(region: "LL/A", country: "USA", known: false))
        XCTAssertNil(DeviceRegion.target(forCountry: nil))
        XCTAssertNil(DeviceRegion.target(forCountry: "Japan"))
        XCTAssertNil(DeviceRegion.target(forCountry: "J1"))
        // Nothing the description says names the region.
        XCTAssertFalse("\(japan)".contains("J/A"))
        XCTAssertFalse("\(japan)".contains("JPN"))
    }

    func testEveryRegionCodeOfTheTableStandsForOneCountryThatReadsBack() {
        let countries = Array(DeviceRegion.regionCountries.values)
        XCTAssertEqual(Set(countries).count, countries.count, "one code per country, so that the leak test reads the fix's country back")
        for (code, country) in DeviceRegion.regionCountries {
            let target = DeviceRegion.target(forCountry: country)
            XCTAssertEqual(target?.region, code + "/A")
            XCTAssertEqual(target?.known, true)
            XCTAssertTrue(DeviceRegion.isRegionCode(code + "/A"), code)
            XCTAssertTrue(DeviceRegion.isCountryCode3(target?.country ?? ""), country)
            XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: code + "/A"), country)
        }
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: " ch/a "), "CN")
        XCTAssertNil(EnvironmentParse.country(ofRegionInfo: "QQ/A"))
        XCTAssertNil(EnvironmentParse.country(ofRegionInfo: "LL"))
    }

    func testOnlyACodeOfTheKextsFormIsTaken() {
        for good in ["LL/A", "J/A", "ZP/A", "ABC/A"] { XCTAssertTrue(DeviceRegion.isRegionCode(good), good) }
        for bad in ["", "/A", "LL/B", "ll/A", "ABCD/A", "L L/A", "LL/A\n", "日/A"] { XCTAssertFalse(DeviceRegion.isRegionCode(bad), bad) }
        XCTAssertTrue(DeviceRegion.isCountryCode3("USA"))
        for bad in ["US", "usa", "USAA", "U1A"] { XCTAssertFalse(DeviceRegion.isCountryCode3(bad), bad) }
    }

    func testTheRegistryValueIs32BytesAndReadsBackAsText() {
        let bytes = DeviceRegion.regionBytes("J/A")
        XCTAssertEqual(bytes.count, 32)
        XCTAssertEqual(Array(bytes.prefix(3)), Array("J/A".utf8))
        XCTAssertTrue(bytes.dropFirst(3).allSatisfy { $0 == 0 })
        XCTAssertEqual(DeviceRegion.regionText(bytes), "J/A")
        XCTAssertNil(DeviceRegion.regionText([0, 0, 0]))
        XCTAssertNil(DeviceRegion.regionText([]))
    }

    func testTheExitCountryComesFromTheAcceptedZoneThroughZoneTab() {
        let tab = """
            # tzdb timezone descriptions
            JP\t+353916+1394441\tAsia/Tokyo
            IN\t+2232+08822\tAsia/Kolkata
            US\t+404251-0740023\tAmerica/New_York\tEastern (most areas)
            bad line
            XX1\t+0\tNowhere/Zone
            """
        let table = DeviceRegion.zoneCountries(zoneTab: tab)
        XCTAssertEqual(table["Asia/Tokyo"], "JP")
        XCTAssertEqual(table["America/New_York"], "US")
        XCTAssertNil(table["Nowhere/Zone"])
        XCTAssertEqual(DeviceRegion.country(ofZone: "Asia/Tokyo", table: table), "JP")
        XCTAssertEqual(DeviceRegion.country(ofZone: "Asia/Calcutta", table: table), "IN", "a link names the same zone")
        XCTAssertNil(DeviceRegion.country(ofZone: "Europe/Paris", table: table))
        XCTAssertNil(DeviceRegion.country(ofZone: nil, table: table))
    }

    func testWhatKmutilSaidIsSortedIntoWhatTheUserHasToDo() {
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 0, output: ""), .loaded)
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 1, output: "Error: Extension with identifier dev.lumen.region is not approved to load. Please approve using System Settings > Privacy & Security"), .needsApproval)
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 1, output: "The extension has been approved and will load after a reboot."), .needsRestart)
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 71, output: "Third-party kernel extensions are not allowed to load: the system security policy is Full Security."), .policyForbids)
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 1, output: "Kext dev.lumen.region is already loaded"), .loaded)
        XCTAssertEqual(DeviceRegion.loadOutcome(status: 1, output: "Something else entirely"), .failed)
        XCTAssertTrue(DeviceRegion.showsLoaded("Index Refs Address Size Wired Name (Version) UUID <Linked Against>\n  210    0 0 0 0 dev.lumen.region (0.4.5) X <8 5 3>"))
        XCTAssertFalse(DeviceRegion.showsLoaded("No variant specified, falling back to release\nIndex Refs Address Size Wired Name (Version)"))
        XCTAssertFalse(DeviceRegion.showsLoaded("dev.lumen.regionx (1)"))
    }

    // MARK: The decision

    private func input(wanted: Bool = true, protection: Bool = true, bundled: Bool = true, installed: Bool = true, loaded: Bool = true,
                       readable: Bool = true, current: String? = "CH/A", exit: String? = "JP", entry: DeviceRegionEntry? = nil,
                       now: Timestamp = 1_000) -> DeviceRegionInput {
        DeviceRegionInput(now: now, wanted: wanted, protectionEnabled: protection, bundled: bundled, installed: installed, loaded: loaded,
                          readable: readable, current: current, exitCountry: exit, entry: entry)
    }

    func testTheFirstLookRecordsTheRegionBeforeAnythingAndInstallsTheKext() throws {
        let plan = DeviceRegion.decide(input(installed: false, loaded: false), memory: DeviceRegionMemory())
        XCTAssertEqual(plan.steps, [.install])
        let record = try XCTUnwrap(plan.record)
        XCTAssertEqual(record.original, "CH/A")
        XCTAssertFalse(record.kextInstalledBefore)
        XCTAssertNil(record.ours)
        XCTAssertEqual(plan.status, .pending)
        XCTAssertEqual(plan.kext, .notInstalled)
        // Nothing is recorded from a value not read.
        let blind = DeviceRegion.decide(input(installed: false, loaded: false, readable: false), memory: DeviceRegionMemory())
        XCTAssertNil(blind.record)
        XCTAssertEqual(blind.steps, [])
        XCTAssertEqual(blind.status, .pending)
    }

    func testWithoutTheKextInTheAppTheFixCannotBeDoneHere() {
        let plan = DeviceRegion.decide(input(bundled: false, installed: false, loaded: false), memory: DeviceRegionMemory())
        XCTAssertEqual(plan.steps, [])
        XCTAssertEqual(plan.status, .cannotOnThisMac)
        XCTAssertEqual(plan.kext, .notBundled)
    }

    func testAnInstalledKextIsLoadedAtOnceAndThenOnlyEveryTenMinutes() {
        let entry = DeviceRegionEntry(original: "CH/A", kextInstalledBefore: false, at: 1)
        var memory = DeviceRegionMemory()
        XCTAssertEqual(DeviceRegion.decide(input(loaded: false, entry: entry), memory: memory).steps, [.load])
        memory.noteLoad(.needsApproval, at: 1_000)
        let waiting = DeviceRegion.decide(input(loaded: false, entry: entry, now: 1_100), memory: memory)
        XCTAssertEqual(waiting.steps, [])
        XCTAssertEqual(waiting.status, .pending)
        XCTAssertEqual(waiting.kext, .needsApproval)
        XCTAssertEqual(DeviceRegion.decide(input(loaded: false, entry: entry, now: 1_600), memory: memory).steps, [.load])
        // The clock went back: asked again rather than never.
        XCTAssertEqual(DeviceRegion.decide(input(loaded: false, entry: entry, now: 10), memory: memory).steps, [.load])
        memory.noteLoad(.policyForbids, at: 1_000)
        let forbidden = DeviceRegion.decide(input(loaded: false, entry: entry, now: 1_100), memory: memory)
        XCTAssertEqual(forbidden.status, .cannotOnThisMac)
        XCTAssertEqual(forbidden.kext, .policyForbids)
    }

    func testOnceLoadedTheExitsRegionIsSetAndRecordedAsTheHelpers() throws {
        let entry = DeviceRegionEntry(original: "CH/A", kextInstalledBefore: false, at: 1)
        let plan = DeviceRegion.decide(input(entry: entry), memory: DeviceRegionMemory())
        XCTAssertEqual(plan.steps, [.set(DeviceRegionTarget(region: "J/A", country: "JPN", known: true))])
        XCTAssertEqual(try XCTUnwrap(plan.record).ours, "J/A")
        XCTAssertEqual(try XCTUnwrap(plan.record).original, "CH/A", "the original stays the first one")
        XCTAssertEqual(plan.status, .pending)
        var set = entry
        set.ours = "J/A"
        let applied = DeviceRegion.decide(input(current: "J/A", entry: set), memory: DeviceRegionMemory())
        XCTAssertEqual(applied.steps, [])
        XCTAssertEqual(applied.status, .applied)
        XCTAssertEqual(applied.kext, .loaded)
        // The exit's country changes: set again.
        XCTAssertEqual(DeviceRegion.decide(input(current: "J/A", exit: "GB", entry: set), memory: DeviceRegionMemory()).steps,
                       [.set(DeviceRegionTarget(region: "B/A", country: "GBR", known: true))])
        // No exit accepted: what is set stays.
        let none = DeviceRegion.decide(input(current: "J/A", exit: nil, entry: set), memory: DeviceRegionMemory())
        XCTAssertEqual(none.steps, [])
        XCTAssertEqual(none.status, .applied)
    }

    func testSetsThatDoNotTakeEndAsCannotOnThisMac() {
        let entry = DeviceRegionEntry(original: "CH/A", ours: "J/A", kextInstalledBefore: false, at: 1)
        var memory = DeviceRegionMemory()
        for _ in 0..<DeviceRegion.failuresBeforeCannot { memory.noteSet(readBack: false) }
        let plan = DeviceRegion.decide(input(current: "CH/A", entry: entry), memory: memory)
        XCTAssertEqual(plan.steps, [])
        XCTAssertEqual(plan.status, .cannotOnThisMac)
        memory.noteSet(readBack: true)
        XCTAssertEqual(memory.failures, 0)
    }

    func testProtectionOffPutsTheValuesBackOnlyWhileTheyAreTheHelpers() {
        let entry = DeviceRegionEntry(original: "CH/A", ours: "J/A", kextInstalledBefore: false, at: 1)
        XCTAssertEqual(DeviceRegion.decide(input(protection: false, current: "J/A", entry: entry), memory: DeviceRegionMemory()).steps,
                       [.restoreValues])
        // Somebody else set another one: theirs.
        XCTAssertEqual(DeviceRegion.decide(input(protection: false, current: "B/A", entry: entry), memory: DeviceRegionMemory()).steps, [])
    }

    func testTurnedOffTheValuesGoBackTheKextGoesAndThenTheRecord() {
        let entry = DeviceRegionEntry(original: "CH/A", ours: "J/A", kextInstalledBefore: false, at: 1)
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, current: "J/A", entry: entry), memory: DeviceRegionMemory()).steps,
                       [.restoreValues, .remove])
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, current: "CH/A", entry: entry), memory: DeviceRegionMemory()).steps,
                       [.remove])
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, installed: false, loaded: false, entry: entry),
                                           memory: DeviceRegionMemory()).steps, [.forget])
        // A kext that was there before ZoneCloak stays.
        let theirs = DeviceRegionEntry(original: "CH/A", ours: "J/A", kextInstalledBefore: true, at: 1)
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, current: "J/A", entry: theirs), memory: DeviceRegionMemory()).steps,
                       [.restoreValues])
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, current: "CH/A", entry: theirs), memory: DeviceRegionMemory()).steps,
                       [.forget])
        // Loaded and unreadable: nothing can be told, nothing is forgotten.
        XCTAssertEqual(DeviceRegion.decide(input(wanted: false, readable: false, entry: theirs), memory: DeviceRegionMemory()).steps, [])
        // Nothing on record: nothing to do, and nothing to report.
        let nothing = DeviceRegion.decide(input(wanted: false), memory: DeviceRegionMemory())
        XCTAssertEqual(nothing.steps, [])
        XCTAssertNil(nothing.status)
        XCTAssertNil(nothing.kext)
        XCTAssertTrue(DeviceRegion.notBack(input(wanted: false, current: "J/A", entry: entry)))
        XCTAssertFalse(DeviceRegion.notBack(input(wanted: false, installed: false, loaded: false, entry: entry)))
    }

    // MARK: The record

    func testTheRecordKeepsWhatALaterVersionAddsAndNamesNoRegion() throws {
        let text = #"{"original":"CH/A","ours":"J/A","kextInstalledBefore":false,"at":5,"later":{"x":1}}"#
        let entry = try JSONDecoder().decode(DeviceRegionEntry.self, from: Data(text.utf8))
        XCTAssertEqual(entry.original, "CH/A")
        XCTAssertTrue(entry.holdsOurs("j/a"))
        XCTAssertFalse(entry.holdsOurs("CH/A"))
        let again = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        XCTAssertTrue(again.contains("\"later\""), again)
        XCTAssertFalse("\(entry)".contains("CH"))
        XCTAssertFalse("\(entry)".contains("J/A"))
    }

    func testTheOriginalsCarryTheRegionOnlyWhenRecorded() throws {
        var originals = HelperOriginals()
        let before = try JSONEncoder().encode(originals)
        XCTAssertFalse(String(decoding: before, as: UTF8.self).contains("deviceRegion"), "the same bytes as 0.4.4 without it")
        originals.deviceRegion = DeviceRegionEntry(original: "CH/A", ours: "J/A", kextInstalledBefore: false, at: 3)
        let data = try JSONEncoder().encode(originals)
        let back = try JSONDecoder().decode(HelperOriginals.self, from: data)
        XCTAssertEqual(back.deviceRegion, originals.deviceRegion)
        XCTAssertTrue(back.unknownItems.isEmpty)
        XCTAssertTrue("\(originals)".contains("deviceRegion"))
        XCTAssertFalse("\(originals)".contains("CH/A"))
        // A shape this version cannot read is kept as it was.
        let odd = #"{"ipv6Modes":{},"deviceRegion":{"v":2}}"#
        let kept = try JSONDecoder().decode(HelperOriginals.self, from: Data(odd.utf8))
        XCTAssertNil(kept.deviceRegion)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(kept), as: UTF8.self).contains(#""v":2"#))
    }

    // MARK: The status on the wire

    func testTheKextFieldIsOnTheWireOnlyWhenSetAndA044AgentReadsAStatusWithoutIt() throws {
        // What the helper sends a 0.4.4 agent (`FixVersions.status`, `forAgent`).
        let plain = FixVersions.status(S.helper(), routerAnswers: nil, agentVersion: "0.4.4", forAgent: true)
        let data = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("regionKext"))
        XCTAssertTrue(HelperStatus.decodes044(data), "the status the helper sends a 0.4.4 agent is one it reads")
        XCTAssertFalse(HelperStatus.decodes044(try JSONEncoder().encode(S.helper())), "unfiltered, it names fixes 0.4.4 does not know")
        var withKext = S.helper(fixes: S.usualFixes.merging([region: .pending]) { $1 })
        withKext.regionKext = .needsApproval
        let wire = try JSONEncoder().encode(withKext)
        XCTAssertEqual(try JSONDecoder().decode(HelperStatus.self, from: wire).regionKext, .needsApproval)
        XCTAssertFalse(HelperStatus.decodes044(wire), "only a 0.4.5 agent can make the helper report it")
        XCTAssertTrue("\(withKext)".contains("region kext needsApproval"))
        // An unknown kext state is refused, as every value of the status is.
        let bad = String(decoding: wire, as: UTF8.self).replacingOccurrences(of: "needsApproval", with: "sleeping")
        XCTAssertThrowsError(try JSONDecoder().decode(HelperStatus.self, from: Data(bad.utf8)))
    }

    func testTheRegionFixIsOptInAndReportedOnlyWhileWanted() {
        XCTAssertTrue(HelperFixes.optInFixes.contains(region))
        XCTAssertTrue(HelperFixes.helperFixes.contains(region))
        XCTAssertFalse(HelperFixes.defaultFixes.contains(region))
        XCTAssertFalse(HelperFixState.initial.isWanted(region))
        XCTAssertNil(HelperFixState.initial.report[region])
        XCTAssertEqual(FixPlan.plan(current: FixFacts(uplinkHasIPv4: true), wanted: [region], exitCountry: "JP"), [])
    }

    // MARK: Saved Wi‑Fi on the wire

    func testTheRequestsAreStrictAndNeverPrintAName() throws {
        let list = try JSONEncoder().encode(HelperRequest.listSavedWiFi)
        XCTAssertEqual(String(decoding: list, as: UTF8.self), #"{"request":"listSavedWiFiNetworks"}"#)
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: list), .listSavedWiFi)
        XCTAssertFalse(HelperRequest.listSavedWiFi.needsAdmin)
        XCTAssertThrowsError(try JSONDecoder().decode(HelperRequest.self, from: Data(#"{"request":"listSavedWiFiNetworks","x":1}"#.utf8)))

        let auth = AdminAuthorization(externalForm: Data(repeating: 1, count: 32))
        let forget = HelperRequest.admin(.forgetWiFiNetworks(["Cafe Hotspot", "家里"]), authorization: auth)
        let data = try JSONEncoder().encode(forget)
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: data), forget)
        XCTAssertFalse("\(forget)".contains("Cafe"))
        XCTAssertEqual("\(forget)", "forget saved networks (2)")
        XCTAssertFalse(AdminRequest.forgetWiFiNetworks(["a"]).canBeFree, "always an administrator")
        XCTAssertNoThrow(try forget.validate(catalog: ZoneCatalog(names: []), userHome: "/Users/u"))
        // Without an authorisation it never goes through.
        let bare = HelperRequest.admin(.forgetWiFiNetworks(["a"]), authorization: AdminAuthorization(externalForm: Data()))
        XCTAssertThrowsError(try bare.validate(catalog: ZoneCatalog(names: []), userHome: "/Users/u"))
    }

    func testANameToForgetIsANetworkName() {
        let catalog = ZoneCatalog(names: [])
        let auth = AdminAuthorization(externalForm: Data(repeating: 1, count: 32))
        func check(_ names: [String]) -> HelperMessageError? {
            do {
                try HelperRequest.admin(.forgetWiFiNetworks(names), authorization: auth).validate(catalog: catalog, userHome: "/Users/u")
                return nil
            } catch {
                return error as? HelperMessageError
            }
        }
        XCTAssertNil(check(["Home"]))
        XCTAssertNil(check([String(repeating: "x", count: 32)]))
        XCTAssertEqual(check([String(repeating: "x", count: 33)]), .malformed)
        XCTAssertEqual(check(["家家家家家家家家家家家"]), .malformed, "33 bytes of UTF‑8")
        XCTAssertEqual(check(["Home", "Home"]), .duplicate)
        XCTAssertEqual(check(["Ho\nme"]), .malformed)
        XCTAssertEqual(check(["Ho\u{7F}me"]), .malformed)
        XCTAssertEqual(check(["\u{85}"]), .malformed)
        XCTAssertEqual(check([""]), .malformed)
        XCTAssertEqual(check([]), .malformed)
        XCTAssertEqual(check((0...SavedWiFi.maxNetworks).map { "n\($0)" }), .tooMany)
    }

    func testTheRepliesCarryTheListAndTheCountsAndPrintOnlyCounts() throws {
        let networks = [SavedWiFiNetwork(name: "Cafe Hotspot", lastJoined: 100), SavedWiFiNetwork(name: "Home")]
        let reply = HelperReply.savedWiFi(networks)
        let data = try JSONEncoder().encode(reply)
        XCTAssertEqual(try JSONDecoder().decode(HelperReply.self, from: data), reply)
        XCTAssertEqual("\(reply)", "2 saved networks")
        XCTAssertFalse("\(networks[0])".contains("Cafe"))
        let forgotten = HelperReply.forgotten(removed: 2, failed: 1)
        XCTAssertEqual(try JSONDecoder().decode(HelperReply.self, from: try JSONEncoder().encode(forgotten)), forgotten)
        for bad in [#"{"reply":"savedWiFi","networks":[{"name":"a"},{"name":"a"}]}"#,
                    #"{"reply":"savedWiFi","networks":[{"name":""}]}"#,
                    #"{"reply":"savedWiFi","networks":[{"name":"a","ssid":"b"}]}"#,
                    #"{"reply":"forgotten","removed":-1,"failed":0}"#,
                    #"{"reply":"forgotten","removed":1}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(HelperReply.self, from: Data(bad.utf8)), bad)
        }
    }

    // MARK: Saved Wi‑Fi: reading

    func testTheKnownNetworksFileIsReadDefensivelyMostRecentFirst() throws {
        let plist: [String: Any] = [
            "wifi.network.ssid.Home": ["SSID": Data("Home".utf8), "JoinedByUserAt": Date(timeIntervalSince1970: 200)],
            "wifi.network.ssid.Cafe": ["SSID": Data("Cafe".utf8), "JoinedBySystemAt": Date(timeIntervalSince1970: 500),
                                       "JoinedByUserAt": Date(timeIntervalSince1970: 100)],
            "wifi.network.ssid.Old": ["SSID": Data("Old".utf8)],
            "wifi.network.ssid.Bad": ["SSID": Data("Ba\nd".utf8)],
            "wifi.network.ssid.Long": ["SSID": Data(String(repeating: "x", count: 40).utf8)],
            "wifi.network.ssid.NoData": ["Other": 1],
            "something": "not a dictionary",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let networks = SavedWiFi.parseKnownNetworks(data)
        XCTAssertEqual(networks.map(\.name), ["Cafe", "Home", "NoData", "Old"])
        XCTAssertEqual(networks.first?.lastJoined, 500)
        XCTAssertEqual(SavedWiFi.parseKnownNetworks(Data("not a plist".utf8)), [])
        XCTAssertEqual(SavedWiFi.parseKnownNetworks(try PropertyListSerialization.data(fromPropertyList: ["a"], format: .xml, options: 0)), [])
    }

    func testTheWiFiDeviceAndTheListAUserCanReadAreFound() {
        let ports = """
            Hardware Port: Ethernet
            Device: en0
            Ethernet Address: 00:00:00:00:00:00

            Hardware Port: Wi-Fi
            Device: en1
            Ethernet Address: 00:00:00:00:00:01
            """
        XCTAssertEqual(SavedWiFi.wifiDevice(hardwarePorts: ports), "en1")
        XCTAssertNil(SavedWiFi.wifiDevice(hardwarePorts: "Hardware Port: Ethernet\nDevice: en0\n"))
        XCTAssertNil(SavedWiFi.wifiDevice(hardwarePorts: "Hardware Port: Wi-Fi\nDevice: en0; rm -rf /\n"))
        let preferred = "Preferred networks on en1:\n\tHome\n\tCafe\n\tHome\n"
        XCTAssertEqual(SavedWiFi.parsePreferred(preferred), ["Home", "Cafe"])
        XCTAssertEqual(SavedWiFi.parsePreferred("en0 is not a Wi-Fi interface.\n** Error: Error obtaining wireless information.\n"), [])
    }

    func testAllButTheMostRecentAreTickedAndOnlyKnownNamesAreForgotten() {
        let networks = [SavedWiFiNetwork(name: "A", lastJoined: 10), SavedWiFiNetwork(name: "B", lastJoined: 30), SavedWiFiNetwork(name: "C")]
        XCTAssertEqual(SavedWiFi.preselected(networks), ["A", "C"])
        XCTAssertEqual(SavedWiFi.preselected([SavedWiFiNetwork(name: "A"), SavedWiFiNetwork(name: "B")]), [], "no date: none is ticked")
        let plan = SavedWiFi.toForget(["A", "Z", "C"], known: networks)
        XCTAssertEqual(plan.remove, ["A", "C"])
        XCTAssertEqual(plan.unknown, 1)
    }

    // MARK: The leak test

    private func line(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", regionFix: FixStatus? = nil) -> EnvironmentLine? {
        EnvironmentCheck.assess(facts, target: nil, exitCountry: exit, regionFix: regionFix, language: .en).first { $0.id == id }
    }

    func testTheRegionLineSaysTheMacReportsTheVPNsRegionOnceTheFixHasSetIt() {
        var facts = EnvironmentFacts()
        facts.deviceRegion = "J/A"
        XCTAssertEqual(line("deviceRegion", facts, regionFix: .applied)?.text, Strings.text(.envDeviceRegionFollows, .en))
        XCTAssertEqual(line("deviceRegion", facts, regionFix: .applied)?.title, "Your Mac reports the region of your VPN location")
        XCTAssertEqual(line("deviceRegion", facts, regionFix: .applied)?.verdict, .good)
        XCTAssertEqual(line("deviceRegion", facts)?.text, Strings.text(.envDeviceRegionSame, .en))
        facts.deviceRegion = "LL/A"
        // A country with no code: the United States', said as such.
        XCTAssertEqual(line("deviceRegion", facts, exit: "ZW", regionFix: .applied)?.text, Strings.text(.envDeviceRegionFallback, .en))
        XCTAssertEqual(line("deviceRegion", facts, exit: "JP", regionFix: .applied)?.text, Strings.text(.envDeviceRegionOther, .en))
        XCTAssertEqual(line("deviceRegion", facts, exit: "ZW")?.advice, Strings.text(.envAdviceDeviceRegion, .en))
    }

    func testTheSavedNetworksLineCountsNamesAndNeverNamesOne() throws {
        var facts = EnvironmentFacts()
        facts.savedWiFiNetworks = 5
        facts.savedWiFiNamesReadable = 3
        let names = try XCTUnwrap(line("savedWiFi", facts))
        XCTAssertEqual(names.verdict, .attention)
        XCTAssertEqual(names.title, "Apps can read 3 network names")
        XCTAssertTrue(names.text.contains("3"))
        facts.savedWiFiNamesReadable = 1
        XCTAssertEqual(line("savedWiFi", facts)?.title, "Apps can read 1 network name")
        facts.savedWiFiNamesReadable = 0
        XCTAssertEqual(line("savedWiFi", facts)?.verdict, .info)
        XCTAssertEqual(line("savedWiFi", facts)?.title, "Apps can only see how many")
        facts.savedWiFiNetworks = 0
        XCTAssertEqual(line("savedWiFi", facts)?.verdict, .good)
        XCTAssertEqual(Strings.text(.ltSavedWiFiNames_other, .zhHans, ["count": "3"]), "App 能读到 3 个网络名称")
    }

    // MARK: The window: the region fix

    private func windowInput(_ status: FixStatus?, kext: KextState? = nil, version: String? = "0.4.5") -> WindowInput03 {
        var fixes = S.usualFixes
        fixes[region] = status
        var helper = S.helper(fixes: fixes)
        helper.regionKext = kext
        var made = S.input(helper)
        made.helperVersion = version
        made.language = .en
        return made
    }

    private func fixRow(_ input: WindowInput03) -> CheckLine? {
        var ui = WindowUIState()
        ui.page = .overview
        let content = WindowModel.build(input, ui: ui)
        guard let section = content.sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else { return nil }
        return item.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row, line.id == "overview.fixes.deviceRegionFollowsExit" { return line }
            return nil
        }.first
    }

    private func t(_ key: StringKey) -> String { Strings.text(key, .en) }

    /// 0.4.6: the region fix is withdrawn (`HelperFixes.withdrawnFixes`). No row offers it, the
    /// window never asks for it, and a helper of 0.4.5 that still has it shows the row with
    /// "Turn Off…" only.
    func testTheWithdrawnRegionFixIsNeverOfferedAndAHelperThatHasItCanTurnItOff() throws {
        XCTAssertNil(fixRow(windowInput(nil)), "off: no row, nothing to turn on")
        XCTAssertNil(fixRow(windowInput(nil, version: "0.4.4")))
        XCTAssertNil(fixRow(windowInput(.notWanted)))
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(region), input: windowInput(nil)), [], "never asked for")
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(region), input: windowInput(.pending)), [])
        // A helper that has it (0.4.5): the row, to turn it off; the set goes without it.
        let on = try XCTUnwrap(fixRow(windowInput(.pending, kext: .failed)))
        XCTAssertEqual(on.text, "Mac's region follows the VPN")
        XCTAssertEqual(on.action?.action, .unapplyFix(region))
        var offUI = WindowUIState()
        guard case .adminRequest(.applyFixes(let kept))? = WindowModel.reduce(&offUI, .unapplyFix(region), input: windowInput(.applied)).first
        else { return XCTFail() }
        XCTAssertFalse(kept.contains(region))
        XCTAssertTrue(offUI.fixTurningOff)
        // Turning on another fix never adds it, and keeps it only while the helper has it.
        guard case .adminRequest(.applyFixes(let others))? = WindowModel.reduce(&ui, .applyFix(.systemDNSFollowsVPN), input: windowInput(nil)).first
        else { return XCTFail() }
        XCTAssertFalse(others.contains(region))
    }

    /// A helper of 0.4.6 never wants the region fix: not when asked (an agent of 0.4.5 still can),
    /// and not when its state file, written by 0.4.5, names it. The fix's own looks then take back
    /// what it changed (`testTurnedOffTheValuesGoBackTheKextGoesAndThenTheRecord`).
    func testTheHelperNeverWantsTheWithdrawnRegionFix() throws {
        XCTAssertEqual(HelperFixes.withdrawnFixes, [region])
        var state = HelperFixState.initial
        state.setWanted(HelperFixes.defaultFixes + [region])
        XCTAssertFalse(state.isWanted(region))
        XCTAssertEqual(Set(state.wanted), Set(HelperFixes.defaultFixes))
        XCTAssertNil(state.report[region], "off the wire: never wanted")
        let file = #"{"wanted":["locationServicesOff","deviceRegionFollowsExit"],"status":{"locationServicesOff":"applied","deviceRegionFollowsExit":"pending"}}"#
        let read = try JSONDecoder().decode(HelperFixState.self, from: Data(file.utf8))
        XCTAssertEqual(read.wanted, [.locationServicesOff])
        XCTAssertNil(read.status[region])
        XCTAssertNil(read.report[region])
        let written = String(decoding: try JSONEncoder().encode(read), as: UTF8.self)
        XCTAssertFalse(written.contains("deviceRegionFollowsExit"), "not kept as a fix of a later version either: \(written)")
        // Not wanted, on record and installed: the kext comes out, then the record goes.
        let entry = DeviceRegionEntry(original: "CH/A", kextInstalledBefore: false, at: 1)
        let input = DeviceRegionInput(now: 10, wanted: read.isWanted(region), protectionEnabled: true, bundled: true, installed: true,
                                      loaded: false, readable: true, current: "CH/A", exitCountry: "JP", entry: entry)
        XCTAssertEqual(DeviceRegion.decide(input, memory: DeviceRegionMemory()).steps, [.remove])
    }

    func testTheRowSaysWhatToDoForEachStateOfTheKext() throws {
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.pending, kext: .needsApproval))).detail, t(.fkNeedsApproval))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.pending, kext: .needsApproval))).mark, .attention)
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.pending, kext: .needsRestart))).detail, t(.fkNeedsRestart))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.cannotOnThisMac, kext: .policyForbids))).detail, t(.fkPolicyForbids))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.cannotOnThisMac, kext: .notBundled))).detail, t(.fkNotBundled))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.cannotOnThisMac, kext: .loaded))).detail, t(.fhDeviceRegion))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.pending, kext: .loaded))).detail, t(.fpDeviceRegion))
        XCTAssertEqual(try XCTUnwrap(fixRow(windowInput(.pending, kext: .installed))).detail, t(.fkInstalling))
        let applied = try XCTUnwrap(fixRow(windowInput(.applied, kext: .loaded)))
        XCTAssertEqual(applied.mark, .done)
        XCTAssertEqual(applied.detail, t(.fdDeviceRegion))
        XCTAssertEqual(applied.action?.action, .unapplyFix(region))
        XCTAssertTrue(t(.fkPolicyForbids).contains("Startup Security Utility"))
        XCTAssertTrue(Strings.text(.fkPolicyForbids, .zhHans).contains("启动安全性实用工具"))
    }

    private func checkLine(_ input: WindowInput03, _ id: String) -> CheckLine? {
        var ui = WindowUIState()
        ui.page = .check
        return WindowModel.build(input, ui: ui).allRows.compactMap { row -> CheckLine? in
            if case .check(let line) = row, line.id == id { return line }
            return nil
        }.first
    }

    func testTheLeakTestOffersNothingOnTheRegionLineAndTheStepsWhileAHelperHasIt() throws {
        var facts = S.environmentFound
        facts.deviceRegion = "CH/A"
        var made = windowInput(nil)
        made.environment = .finished(facts)
        made.exitCountry = "JP"
        let off = try XCTUnwrap(checkLine(made, "check.env.deviceRegion"))
        XCTAssertNil(off.action, "withdrawn in 0.4.6: nothing to turn on")
        XCTAssertFalse(off.detail?.contains(t(.fnDeviceRegionOff)) == true)
        XCTAssertFalse(off.detail?.contains("Turn on") == true, off.detail ?? "")
        var waiting = windowInput(.pending, kext: .needsApproval)
        waiting.environment = .finished(facts)
        waiting.exitCountry = "JP"
        let steps = try XCTUnwrap(checkLine(waiting, "check.env.deviceRegion"))
        XCTAssertNil(steps.action)
        XCTAssertTrue(steps.detail?.contains(t(.fkNeedsApproval)) == true)
        var old = windowInput(nil, version: "0.4.4")
        old.environment = .finished(facts)
        old.exitCountry = "JP"
        XCTAssertNil(try XCTUnwrap(checkLine(old, "check.env.deviceRegion")).action)
    }

    // MARK: The window: forgetting saved networks

    func testForgettingNetworksListsThemTicksAllButTheLatestAndAsksFirst() throws {
        var facts = S.environmentFound
        facts.savedWiFiNetworks = 3
        facts.savedWiFiNamesReadable = 3
        var made = windowInput(nil)
        made.environment = .finished(facts)
        let leak = try XCTUnwrap(checkLine(made, "check.env.savedWiFi"))
        XCTAssertEqual(leak.action?.action, .openSavedWiFi)
        XCTAssertEqual(leak.action?.title, "Forget Networks…")
        XCTAssertFalse(WindowModel.needsAdministrator(.openSavedWiFi), "listing needs no administrator")

        var ui = WindowUIState()
        ui.page = .check
        XCTAssertEqual(WindowModel.reduce(&ui, .openSavedWiFi, input: made), [.listSavedWiFi])
        XCTAssertEqual(ui.sheet, "check.savedwifi")
        XCTAssertEqual(WindowModel.build(made, ui: ui).sheet, "check.savedwifi")
        let networks = [SavedWiFiNetwork(name: "Old Office", lastJoined: 10), SavedWiFiNetwork(name: "Home", lastJoined: 90),
                        SavedWiFiNetwork(name: "Airport Free", lastJoined: 50)]
        WindowModel.received(&ui, .savedWiFi(networks), for: .listSavedWiFi, language: .en)
        XCTAssertEqual(ui.savedWiFiPicked, ["Old Office", "Airport Free"])

        // The names are in the sheet, and nowhere in the text form or the controls' ids.
        let content = WindowModel.build(made, ui: ui)
        let sheet = try XCTUnwrap(content.sections.first { $0.id == "check.savedwifi" })
        let toggles = sheet.rows.compactMap { row -> ToggleItem? in
            if case .toggle(let item) = row { return item }
            return nil
        }
        XCTAssertEqual(toggles.map(\.title), ["Home", "Airport Free", "Old Office"])
        XCTAssertEqual(toggles.map(\.isOn), [false, true, true])
        let dump = content.render().joined(separator: "\n")
        for name in ["Home", "Airport", "Office"] {
            XCTAssertFalse(dump.contains(name), dump)
            XCTAssertFalse(content.controls.contains { $0.id.contains(name) || $0.title.contains(name) })
        }
        XCTAssertTrue(dump.contains("(off) Network 1"), dump)
        XCTAssertTrue(dump.contains("(on) Network 2"), dump)

        // Untick one, then forget: a question first, then an administrator's request.
        _ = WindowModel.reduce(&ui, .pickSavedWiFi(2, false), input: made)
        XCTAssertEqual(ui.savedWiFiPicked, ["Airport Free"])
        XCTAssertEqual(WindowModel.reduce(&ui, .forgetSavedWiFi, input: made), [])
        let question = try XCTUnwrap(WindowModel.build(made, ui: ui).confirmation)
        XCTAssertEqual(question.title, "Forget 1 Network?")
        XCTAssertTrue(question.text.contains("can't be undone"))
        XCTAssertTrue(question.text.contains("iCloud Keychain"))
        XCTAssertTrue(question.text.contains("Keep the network you're on"))
        XCTAssertTrue(WindowModel.needsAdministrator(.confirm, pending: ui.pending))
        XCTAssertEqual(WindowModel.reduce(&ui, .confirm, input: made), [.adminRequest(.forgetWiFiNetworks(["Airport Free"]))])
        WindowModel.received(&ui, .forgotten(removed: 1, failed: 0), for: .adminRequest(.forgetWiFiNetworks(["Airport Free"])), language: .en)
        XCTAssertNil(ui.sheet)
        XCTAssertNil(ui.savedWiFi)
        XCTAssertTrue(ui.savedWiFiPicked.isEmpty)
        XCTAssertEqual(ui.message?.text, "1 networks forgotten.")
    }

    func testTheListGoesWithItsSheetAndAFailedListSaysSo() {
        var made = windowInput(nil)
        made.environment = .finished(S.environmentFound)
        var ui = WindowUIState()
        _ = WindowModel.reduce(&ui, .openSavedWiFi, input: made)
        WindowModel.received(&ui, .unreachable, for: .listSavedWiFi, language: .en)
        XCTAssertEqual(ui.savedWiFi, .failed)
        _ = WindowModel.reduce(&ui, .showSheet(nil), input: made)
        XCTAssertNil(ui.savedWiFi)
        // A late answer after the sheet closed is not kept.
        WindowModel.received(&ui, .savedWiFi([SavedWiFiNetwork(name: "Home")]), for: .listSavedWiFi, language: .en)
        XCTAssertNil(ui.savedWiFi)
        // Closing the window forgets the list.
        _ = WindowModel.reduce(&ui, .openSavedWiFi, input: made)
        WindowModel.closed(&ui)
        XCTAssertNil(ui.savedWiFi)
        // A 0.4.4 helper has no list to give: no button, and the action does nothing.
        var old = windowInput(nil, version: "0.4.4")
        var facts = S.environmentFound
        facts.savedWiFiNamesReadable = 2
        old.environment = .finished(facts)
        var oldUI = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&oldUI, .openSavedWiFi, input: old), [])
        XCTAssertNil(checkLine(old, "check.env.savedWiFi")?.action)
    }
}
