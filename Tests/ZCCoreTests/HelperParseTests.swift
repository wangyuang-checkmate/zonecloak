import XCTest
@testable import ZCCore

/// What the helper reads from the system's tools (WP2). The samples are what the tools printed on
/// the CI runners (macOS 26 and 27, round 1: E1 and H1), cut down.
final class HelperParseTests: XCTestCase {
    // MARK: systemsetup

    /// `sudo systemsetup -listtimezones` on test-mac27: one leading space per name.
    private let listed = """
        Time Zones:
         Africa/Abidjan
         America/New_York
         Asia/Calcutta
         Asia/Tokyo
         Europe/Kiev
         GMT
         Pacific/Wallis
        """

    func testTheListedZonesAreReadFromTheHeaderOn() {
        XCTAssertEqual(SystemsetupParse.listedZones(listed),
                       ["Africa/Abidjan", "America/New_York", "Asia/Calcutta", "Asia/Tokyo", "Europe/Kiev", "GMT", "Pacific/Wallis"])
        // Indented by four spaces (the simulation's form) reads the same.
        XCTAssertEqual(SystemsetupParse.listedZones("Time Zones:\n    Asia/Tokyo\n    GMT\n"), ["Asia/Tokyo", "GMT"])
    }

    func testWithoutRootSystemsetupListsNothing() {
        XCTAssertNil(SystemsetupParse.listedZones("You need administrator access to run this tool... exiting!"))
        XCTAssertNil(SystemsetupParse.listedZones(""))
        XCTAssertNil(SystemsetupParse.listedZones("Time Zones:\n"))
    }

    func testAZoneIsSetUnderTheNameSystemsetupLists() {
        let names = SystemsetupParse.listedZones(listed) ?? []
        // systemsetup takes Asia/Calcutta and refuses Asia/Kolkata (E1).
        XCTAssertEqual(SystemsetupParse.listedName(for: "Asia/Kolkata", listed: names), "Asia/Calcutta")
        XCTAssertEqual(SystemsetupParse.listedName(for: "Asia/Tokyo", listed: names), "Asia/Tokyo")
        XCTAssertEqual(SystemsetupParse.listedName(for: "Europe/Kyiv", listed: names), "Europe/Kiev")
        // A zone the tool does not list under any name: only the direct link can set it.
        XCTAssertNil(SystemsetupParse.listedName(for: "Europe/Berlin", listed: names))
        XCTAssertNil(SystemsetupParse.listedName(for: "Not/A_Zone", listed: names))
    }

    func testSystemsetupSucceededOnlyWhenItSaysItSetTheZone() {
        XCTAssertTrue(SystemsetupParse.setSucceeded(status: 0, output: "Set TimeZone: Asia/Tokyo\n2026-12-01 11:43:03.684 systemsetup[15277:43676] ### Error:-99 File:/AppleInternal/x.m Line:395"))
        XCTAssertFalse(SystemsetupParse.setSucceeded(status: 1, output: "Asia/Kolkata is not a valid timezone. The command 'listtimezones' will show a list of valid time zones."))
        XCTAssertFalse(SystemsetupParse.setSucceeded(status: 0, output: "You need administrator access to run this tool... exiting!"))
        XCTAssertFalse(SystemsetupParse.setSucceeded(status: -1, output: ""))
    }

    // MARK: The zone link

    func testTheLinkTextNamesTheZoneAfterZoneinfo() {
        XCTAssertEqual(ZoneLinkText.text(for: "Asia/Tokyo"), "/var/db/timezone/zoneinfo/Asia/Tokyo")
        XCTAssertEqual(ZoneLinkText.zone(of: "/var/db/timezone/zoneinfo/America/Los_Angeles"), "America/Los_Angeles")
        XCTAssertEqual(ZoneLinkText.zone(of: "/var/db/timezone/zoneinfo/UTC"), "UTC")
        XCTAssertNil(ZoneLinkText.zone(of: "/var/db/timezone/zoneinfo/"))
        XCTAssertNil(ZoneLinkText.zone(of: "/etc/somewhere"))
        XCTAssertNil(ZoneLinkText.zone(of: nil))
    }

    func testALinkHoldsAZoneUnderAnyOfItsNames() {
        XCTAssertTrue(ZoneLinkText.holds("/var/db/timezone/zoneinfo/Asia/Calcutta", zone: "Asia/Kolkata"))
        XCTAssertTrue(ZoneLinkText.holds("/var/db/timezone/zoneinfo/UTC", zone: "GMT"))
        XCTAssertFalse(ZoneLinkText.holds("/var/db/timezone/zoneinfo/Europe/Berlin", zone: "Europe/Stockholm"))
        XCTAssertFalse(ZoneLinkText.holds(nil, zone: "Asia/Tokyo"))
        XCTAssertFalse(ZoneLinkText.holds("/var/db/timezone/zoneinfo/Asia/Tokyo/../Shanghai", zone: "Asia/Shanghai"))
    }

    // MARK: Preboot

    func testThePrebootCopyIsComparedWithoutNamingAZone() {
        let link = "/var/db/timezone/zoneinfo/Asia/Tokyo"
        XCTAssertEqual(PrebootState.compare(link: link, preboot: "/var/db/timezone/zoneinfo/America/Los_Angeles"), .stale)
        XCTAssertEqual(PrebootState.compare(link: link, preboot: link), .current)
        XCTAssertEqual(PrebootState.compare(link: "/var/db/timezone/zoneinfo/Asia/Calcutta",
                                            preboot: "/var/db/timezone/zoneinfo/Asia/Kolkata"), .current)
        XCTAssertEqual(PrebootState.compare(link: link, preboot: nil), .unreadable)
        XCTAssertEqual(PrebootState.compare(link: nil, preboot: link), .unreadable)
        XCTAssertEqual(SystemPrefsParse.prebootLink(uuid: "8A1F-22\n"), "/System/Volumes/Preboot/8A1F-22/etc/localtime")
        XCTAssertNil(SystemPrefsParse.prebootLink(uuid: "../../etc"))
        XCTAssertNil(SystemPrefsParse.prebootLink(uuid: ""))
        XCTAssertNil(SystemPrefsParse.prebootLink(uuid: nil))
    }

    // MARK: networksetup

    func testDisabledServicesAreMarked() {
        let output = "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n*Thunderbolt Bridge\nAnna's iPhone\n"
        let services = NetworkSetupParse.services(output)
        XCTAssertEqual(services.map(\.name), ["Wi-Fi", "Thunderbolt Bridge", "Anna's iPhone"])
        XCTAssertEqual(services.map(\.enabled), [true, false, true])
    }

    func testEachServiceGetsItsDevice() {
        let output = """
            An asterisk (*) denotes that a network service is disabled.
            (1) Wi-Fi
            (Hardware Port: Wi-Fi, Device: en0)

            (2) Thunderbolt Bridge
            (Hardware Port: Thunderbolt Bridge, Device: bridge0)

            (3) My VPN
            (Hardware Port: com.example.vpn, Device: )

            (*) USB 10/100/1000 LAN
            (Hardware Port: USB 10/100/1000 LAN, Device: en7)
            """
        XCTAssertEqual(NetworkSetupParse.devices(output), ["Wi-Fi": "en0", "Thunderbolt Bridge": "bridge0", "USB 10/100/1000 LAN": "en7"])
    }

    func testTheIPv6ModeIsReadAndAModeSetByHandIsNotKnown() {
        XCTAssertEqual(NetworkSetupParse.ipv6Mode(getinfo: "DHCP Configuration\nIP address: 192.0.2.10\nIPv6: Automatic\nIPv6 IP address: none\n"),
                       .automatic)
        XCTAssertEqual(NetworkSetupParse.ipv6Mode(getinfo: "IPv6: Off\n"), .off)
        XCTAssertEqual(NetworkSetupParse.ipv6Mode(getinfo: "IPv6: Link-Local Only\n"), .linkLocal)
        XCTAssertNil(NetworkSetupParse.ipv6Mode(getinfo: "IPv6: Manual\nIPv6 IP address: 2001:db8::1\n"))
        XCTAssertNil(NetworkSetupParse.ipv6Mode(getinfo: "IP address: 192.0.2.10\n"))
    }

    func testIPv6ModesAreWrittenAndRecordedOnlyWhenTheyCanBePutBackExactly() {
        XCTAssertEqual(NetworkSetupParse.arguments(setting: .off, service: "Wi-Fi"), ["-setv6off", "Wi-Fi"])
        XCTAssertEqual(NetworkSetupParse.arguments(setting: .automatic, service: "Wi-Fi"), ["-setv6automatic", "Wi-Fi"])
        XCTAssertEqual(NetworkSetupParse.arguments(setting: .linkLocal, service: "Wi-Fi"), ["-setv6LinkLocal", "Wi-Fi"])
        XCTAssertNil(NetworkSetupParse.arguments(setting: .other("manual"), service: "Wi-Fi"))
        for mode in [FixFacts.IPv6Mode.off, .automatic, .linkLocal] {
            XCTAssertEqual(NetworkSetupParse.mode(recordText: NetworkSetupParse.recordText(mode)), mode)
        }
        XCTAssertNil(NetworkSetupParse.recordText(.other("manual")))
        XCTAssertNil(NetworkSetupParse.mode(recordText: "manual"))
    }

    // MARK: scutil

    func testScutilNamesAreSetNotSetOrUnreadable() {
        XCTAssertEqual(ScutilParse.name(status: 0, output: "MacBook Pro\n", key: "ComputerName"), .set("MacBook Pro"))
        XCTAssertEqual(ScutilParse.name(status: 1, output: "HostName: not set\n", key: "HostName"), .notSet)
        XCTAssertEqual(ScutilParse.name(status: 1, output: "something else", key: "HostName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 0, output: "", key: "ComputerName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 0, output: "one\ntwo", key: "ComputerName"), .unreadable)
    }

    // MARK: codesign

    /// `codesign -dvvv` of the hardened and the plain H1 client (test-mac27, h1/build/signatures.txt).
    private let hardened = """
        Executable=/Users/runner/work/_temp/zcspike-h1/v1/ZCSpikeH1.app/Contents/MacOS/zcspikeclient
        Identifier=zcspike.h1.client
        Format=app bundle with Mach-O thin (arm64)
        CodeDirectory v=20500 size=434 flags=0x10002(adhoc,runtime) hashes=7+3 location=embedded
        Hash type=sha256 size=32
        CandidateCDHash sha256=ff80dcf2e15f770a8d5b09688519d11d469e28a6
        CDHash=ff80dcf2e15f770a8d5b09688519d11d469e28a6
        Signature=adhoc
        designated => cdhash H"ff80dcf2e15f770a8d5b09688519d11d469e28a6"
        """
    private let plain = """
        CodeDirectory v=20400 size=426 flags=0x2(adhoc) hashes=7+3 location=embedded
        CDHash=f48a3786e2bfe3cdc05993b5bae8deda3b90b746
        """

    func testTheCDHashAndTheRuntimeFlagAreRead() {
        let facts = CodesignParse.facts(hardened)
        XCTAssertEqual(facts.cdhash, "ff80dcf2e15f770a8d5b09688519d11d469e28a6")
        XCTAssertEqual(facts.flags, ["adhoc", "runtime"])
        XCTAssertTrue(facts.runtime)
        let other = CodesignParse.facts(plain)
        XCTAssertEqual(other.cdhash, "f48a3786e2bfe3cdc05993b5bae8deda3b90b746")
        XCTAssertFalse(other.runtime)
        XCTAssertNil(CodesignParse.facts("code object is not signed at all").cdhash)
        XCTAssertNil(CodesignParse.facts("CDHash=XYZ").cdhash)
    }

    func testForbiddenEntitlementsAreFound() {
        let xml = """
            Executable=/Applications/ZoneCloak.app/Contents/MacOS/zonecloak
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>com.apple.security.cs.disable-library-validation</key><true/>
            <key>com.apple.security.get-task-allow</key><false/>
            <key>com.apple.security.network.client</key><true/>
            </dict></plist>
            """
        XCTAssertEqual(CodesignParse.forbidden(entitlementsOutput: Data(xml.utf8)), ["com.apple.security.cs.disable-library-validation"])
        // An ad-hoc build without entitlements prints no list: none.
        XCTAssertEqual(CodesignParse.forbidden(entitlementsOutput: Data()), [])
        XCTAssertEqual(CodesignParse.forbidden(entitlementsOutput: Data("Executable=/x\n".utf8)), [])
        XCTAssertNil(CodesignParse.forbidden(entitlementsOutput: Data("code object is not signed at all\n".utf8)))
        XCTAssertNil(CodesignParse.forbidden(entitlementsOutput: Data("<plist>broken".utf8)))
    }

    func testOnlyFortyHexDigitsArePins() {
        XCTAssertTrue(CodesignParse.isCDHash("ff80dcf2e15f770a8d5b09688519d11d469e28a6"))
        XCTAssertFalse(CodesignParse.isCDHash("FF80DCF2E15F770A8D5B09688519D11D469E28A6"))
        XCTAssertFalse(CodesignParse.isCDHash("ff80dcf2e15f770a8d5b09688519d11d469e28a"))
        XCTAssertFalse(CodesignParse.isCDHash("ff80dcf2e15f770a8d5b09688519d11d469e28a6\""))
    }

    // MARK: The model and the preferences root reads

    func testTheModelNameComesFromItsLine() {
        let output = "Hardware:\n\n    Hardware Overview:\n\n      Model Name: MacBook Pro\n      Model Identifier: Mac15,3\n"
        XCTAssertEqual(SystemProfilerParse.modelName(output), "MacBook Pro")
        XCTAssertEqual(FixPlan.genericName(modelFamily: SystemProfilerParse.modelName(output)), "MacBook Pro")
        XCTAssertNil(SystemProfilerParse.modelName("Model Identifier: Mac15,3"))
    }

    func testLocationdsFileIsTheHostsOwn() {
        let listing = ["com.apple.locationd.11111111-2222-3333-4444-555555555555.plist", "com.apple.other.plist"]
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: listing, hostUUID: "11111111-2222-3333-4444-555555555555"), listing[0])
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: listing, hostUUID: nil), listing[0])
        let two = listing + ["com.apple.locationd.99999999-2222-3333-4444-555555555555.plist"]
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: two, hostUUID: nil))
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: two, hostUUID: "AAAA"))
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": 1]), true)
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": 0]), false)
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": false]), false)
        XCTAssertNil(SystemPrefsParse.locationServices([:]))
        XCTAssertNil(SystemPrefsParse.locationServices(["LocationServicesEnabled": "yes"]))
    }

    func testIPConfigurationsVerboseSwitchIsOffUnlessSet() {
        XCTAssertEqual(SystemPrefsParse.ipconfigVerbose(nil), false)
        XCTAssertEqual(SystemPrefsParse.ipconfigVerbose(true), true)
        XCTAssertEqual(SystemPrefsParse.ipconfigVerbose(NSNumber(value: 0)), false)
        XCTAssertNil(SystemPrefsParse.ipconfigVerbose("1"))
    }

    // MARK: Names

    func testTheHelpersNamesGiveNothingAway() {
        for name in [HelperNames.label, HelperNames.right, HelperNames.binary, HelperNames.plist, HelperNames.dataDirectory,
                     HelperNames.publicDirectory, HelperNames.agentLabel, HelperNames.xpcProtocolName] {
            let lower = name.lowercased()
            for word in HelperNames.revealing {
                XCTAssertFalse(lower.contains(word), "\(name) contains \(word)")
            }
        }
        XCTAssertTrue(HelperNames.recordFile.hasPrefix(HelperNames.dataDirectory + "/"))
        XCTAssertTrue(HelperNames.helperPinFile.hasPrefix(HelperNames.publicDirectory + "/"))
        XCTAssertEqual(HelperNames.machService, HelperNames.label)
        XCTAssertTrue(HelperNames.right.hasPrefix(HelperNames.label + "."))
    }
}
