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
        XCTAssertEqual(ScutilParse.name(status: 0, output: "MacBook Pro\n", errors: "", key: "ComputerName"), .set("MacBook Pro"))
        // As scutil says it (configd scutil.tproj/prefs.c, get_HostName): on standard error, exit 1,
        // nothing on standard output.
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "HostName: not set\n", key: "HostName"), .notSet)
        XCTAssertEqual(ScutilParse.name(status: 1, output: "something else", errors: "", key: "HostName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 0, output: "", errors: "", key: "ComputerName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 0, output: "one\ntwo", errors: "", key: "ComputerName"), .unreadable)
    }

    /// Field review HELPER-SIP-2: with only standard output read, a Mac without a host name read as
    /// one whose names cannot be read, and the generic computer name was "cannot on this Mac".
    func testAHostNameNobodySetIsReadFromStandardError() {
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "HostName: not set\n", key: "HostName"), .notSet)
        // A line of something else before it (a framework's warning) does not hide it.
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "note: something\nHostName: not set\n", key: "HostName"), .notSet)
        // The words for another name, or other failures, are no answer.
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "ComputerName: not set\n", key: "HostName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "SCPreferencesGetHostName() failed: Permission denied\n",
                                        key: "HostName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: 1, output: "", errors: "", key: "HostName"), .unreadable)
        XCTAssertEqual(ScutilParse.name(status: -1, output: "", errors: "", key: "HostName"), .unreadable, "the tool did not start")
        // Exit 0 is a value, whatever standard error says.
        XCTAssertEqual(ScutilParse.name(status: 0, output: "anna-mbp\n", errors: "HostName: not set\n", key: "HostName"), .set("anna-mbp"))
    }

    func testTheGenericNameIsPlannedOnAMacWithoutAHostName() {
        let computer = ScutilParse.name(status: 0, output: "Anna's MacBook Pro\n", errors: "", key: "ComputerName")
        let local = ScutilParse.name(status: 0, output: "Annas-MacBook-Pro\n", errors: "", key: "LocalHostName")
        let host = ScutilParse.name(status: 1, output: "", errors: "HostName: not set\n", key: "HostName")
        let names = ScutilParse.names(computerName: computer, localHostName: local, hostName: host)
        XCTAssertEqual(names, FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: nil))
        let facts = FixFacts(uplinkHasIPv4: true, names: names, modelFamily: "MacBook Pro")
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.genericComputerName], exitCountry: nil), [])
        let steps = FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.computerName, .localHostName, .hostName], "a host name is set where there was none")
        XCTAssertEqual(HelperFixes.status(of: .genericComputerName, remaining: [], blockers: [], carriedOut: steps), .applied)

        // A host name that is set is taken along; one that cannot be read leaves the names unread.
        XCTAssertEqual(ScutilParse.names(computerName: computer, localHostName: local, hostName: .set("anna-mbp"))?.hostName, "anna-mbp")
        XCTAssertNil(ScutilParse.names(computerName: computer, localHostName: local, hostName: .unreadable))
        XCTAssertNil(ScutilParse.names(computerName: .notSet, localHostName: local, hostName: host))
        XCTAssertNil(ScutilParse.names(computerName: computer, localHostName: .unreadable, hostName: host))
        let unread = FixFacts(uplinkHasIPv4: true, names: nil, modelFamily: "MacBook Pro")
        XCTAssertEqual(FixPlan.blockers(current: unread, wanted: [.genericComputerName], exitCountry: nil),
                       [FixBlocker(fix: .genericComputerName, reason: .unreadable)])
    }

    // MARK: launchctl

    /// `sudo launchctl print system/com.apple.locationd`, cut down: the service's own lines one
    /// level in, its blocks a level further.
    private let locationdRunning = """
        system/com.apple.locationd = {
        \tactive count = 4
        \tpath = /System/Library/LaunchDaemons/com.apple.locationd.plist
        \ttype = LaunchDaemon
        \tstate = running

        \tprogram = /usr/libexec/locationd
        \targuments = {
        \t\t/usr/libexec/locationd
        \t}

        \tenvironment = {
        \t\tXPC_SERVICE_NAME => com.apple.locationd
        \t}

        \tdomain = system
        \tusername = _locationd
        \tminimum runtime = 10
        \truns = 1
        \tpid = 389
        \timmediate reason = ipc (mach)
        \tlast exit code = (never exited)

        \tendpoints = {
        \t\t"com.apple.locationd.registration" = {
        \t\t\tport = 0x4e03
        \t\t\tactive = 1
        \t\t}
        \t}

        \tproperties = keepalive | runatload | inferred program | system service
        }
        """

    func testLaunchdsPidOfARunningServiceIsRead() {
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: locationdRunning), .running(pid: 389))
        XCTAssertEqual(LaunchctlParse.program(locationdRunning), "/usr/libexec/locationd")
        // Spaces in place of tabs read the same.
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: locationdRunning.replacingOccurrences(of: "\t", with: "    ")),
                       .running(pid: 389))
    }

    func testAServiceWithoutAPidIsNotRunning() {
        let stopped = locationdRunning.replacingOccurrences(of: "\tstate = running", with: "\tstate = not running")
            .replacingOccurrences(of: "\tpid = 389\n", with: "")
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: stopped), .notRunning)
        let waiting = stopped.replacingOccurrences(of: "\tstate = not running", with: "\tstate = waiting")
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: waiting), .notRunning)
    }

    func testOnlyTheServicesOwnPidCounts() {
        // A pid inside one of its blocks is not the service's.
        let nested = locationdRunning.replacingOccurrences(of: "\tpid = 389\n", with: "")
            .replacingOccurrences(of: "\t\t\tport = 0x4e03", with: "\t\t\tpid = 77")
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: nested), .unknown, "running, and no pid of its own")
        // What follows the service's block is not the service's either.
        let after = locationdRunning.replacingOccurrences(of: "\tpid = 389\n", with: "") + "\nother = {\n\tpid = 55\n}\n"
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: after), .unknown)
    }

    func testAnythingElseFromLaunchctlIsNotKnown() {
        XCTAssertEqual(LaunchctlParse.service(status: 113, output: "Could not find service \"com.apple.locationd\" in domain for system"),
                       .unknown)
        XCTAssertEqual(LaunchctlParse.service(status: 1, output: locationdRunning), .unknown, "a failing exit")
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: ""), .unknown)
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: "pid = 389\nstate = running\n"), .unknown, "no block")
        for pid in ["0", "1", "-1", "abc", "389x", "99999999999"] {
            let odd = locationdRunning.replacingOccurrences(of: "\tpid = 389", with: "\tpid = \(pid)")
            XCTAssertEqual(LaunchctlParse.service(status: 0, output: odd), .unknown, pid)
        }
        // Two pids of its own: either could be meant.
        let two = locationdRunning.replacingOccurrences(of: "\truns = 1", with: "\tpid = 390")
        XCTAssertEqual(LaunchctlParse.service(status: 0, output: two), .unknown)
        XCTAssertNil(LaunchctlParse.program(locationdRunning.replacingOccurrences(of: "\tprogram = /usr/libexec/locationd", with: "\tprogram = locationd")))
        XCTAssertNil(LaunchctlParse.program("Could not find service"))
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
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: listing, hostID: "11111111-2222-3333-4444-555555555555"), listing[0])
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: listing, hostID: nil), listing[0])
        let two = listing + ["com.apple.locationd.99999999-2222-3333-4444-555555555555.plist"]
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: two, hostID: nil))
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: two, hostID: "AAAA"))
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": 1]), true)
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": 0]), false)
        XCTAssertEqual(SystemPrefsParse.locationServices(["LocationServicesEnabled": false]), false)
        XCTAssertNil(SystemPrefsParse.locationServices([:]))
        XCTAssertNil(SystemPrefsParse.locationServices(["LocationServicesEnabled": "yes"]))
    }

    /// Field review CI-2: the runners' disk images carry the files of the Macs they were made on,
    /// and without this Mac's identifier none of them could be chosen, on every run.
    func testAmongSeveralHostsFilesThisMacsIsChosenByItsIdentifier() {
        let mine: [UInt8] = [0x9F, 0x3C, 0x0B, 0x51, 0x7A, 0xD2, 0x4E, 0x11, 0x8C, 0x60, 0x02, 0xAB, 0xCD, 0xEF, 0x01, 0x23]
        let id = SystemPrefsParse.byHostIdentifier(hostUUID: mine)
        XCTAssertEqual(id, "9F3C0B51-7AD2-4E11-8C60-02ABCDEF0123")
        let several = ["com.apple.locationd.11111111-2222-3333-4444-555555555555.plist",
                       "com.apple.locationd.9F3C0B51-7AD2-4E11-8C60-02ABCDEF0123.plist",
                       "com.apple.locationd.0016cba1b2c3.plist",
                       "com.apple.locationd.notbackedup.plist"]
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: several, hostID: id), several[1])
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: several, hostID: "0016cba1b2c3"), several[2])
        // Without the identifier, or with one whose file is not there, several cannot be told apart.
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: several, hostID: nil))
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: several, hostID: ""))
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: several, hostID: "AAAAAAAA-2222-3333-4444-555555555555"))
        // The one file there is taken when this Mac's is not found (the fallback of before).
        XCTAssertEqual(SystemPrefsParse.locationdFile(listing: [several[0]], hostID: id), several[0])
        XCTAssertNil(SystemPrefsParse.locationdFile(listing: [], hostID: id))
    }

    /// As CF names ByHost files (CF-1153.18 CFPreferences.c): the UUID as CFUUIDCreateString writes
    /// it, and for the old "compatible" UUIDs only the Ethernet address, in lower case.
    func testTheByHostIdentifierIsMadeAsCoreFoundationMakesIt() {
        let plain: [UInt8] = [0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x33, 0x33, 0x44, 0x44, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55]
        XCTAssertEqual(SystemPrefsParse.byHostIdentifier(hostUUID: plain), "11111111-2222-3333-4444-555555555555")
        let lettered: [UInt8] = [0xAB, 0xCD, 0xEF, 0x01, 0x23, 0x45, 0x67, 0x89, 0xFE, 0xDC, 0xBA, 0x98, 0x76, 0x54, 0x32, 0x10]
        XCTAssertEqual(SystemPrefsParse.byHostIdentifier(hostUUID: lettered), "ABCDEF01-2345-6789-FEDC-BA9876543210", "upper case")
        let compatible: [UInt8] = [0, 0, 0, 0, 0, 0, 0x10, 0x00, 0x80, 0x00, 0x00, 0x16, 0xCB, 0xA1, 0xB2, 0xC3]
        XCTAssertEqual(SystemPrefsParse.byHostIdentifier(hostUUID: compatible), "0016cba1b2c3")
        // Only exactly that prefix makes the short form.
        let near: [UInt8] = [0, 0, 0, 0, 0, 0, 0x10, 0x00, 0x80, 0x01, 0x00, 0x16, 0xCB, 0xA1, 0xB2, 0xC3]
        XCTAssertEqual(SystemPrefsParse.byHostIdentifier(hostUUID: near), "00000000-0000-1000-8001-0016CBA1B2C3")
        XCTAssertNil(SystemPrefsParse.byHostIdentifier(hostUUID: []))
        XCTAssertNil(SystemPrefsParse.byHostIdentifier(hostUUID: Array(plain.prefix(15))))
        XCTAssertNil(SystemPrefsParse.byHostIdentifier(hostUUID: plain + [0]))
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

// MARK: - networksetup's DNS servers (0.4.4)

extension HelperParseTests {
    func testGetDNSServersReadsAListAutomaticOrNothing() {
        XCTAssertEqual(NetworkSetupParse.dnsSetting(getDNSServers: "192.0.2.53\n2001:DB8::53\n"), .manual(["192.0.2.53", "2001:db8::53"]))
        XCTAssertEqual(NetworkSetupParse.dnsSetting(getDNSServers: "There aren't any DNS Servers set on Wi-Fi.\n"), .automatic)
        XCTAssertEqual(NetworkSetupParse.dnsSetting(getDNSServers: "  There aren't any DNS Servers set on Anna's Wi-Fi.  "), .automatic)
        for output in ["** Error: The parameters were not valid.\n", "", "\n\n", "Wi-Fi is not a recognized network service.\n",
                       "192.0.2.53\n** Error: something\n", "There aren't any DNS Servers set on Wi-Fi.\n192.0.2.53\n", "fe80::1%en0\n"] {
            XCTAssertNil(NetworkSetupParse.dnsSetting(getDNSServers: output), output)
        }
        XCTAssertEqual(NetworkSetupParse.dnsReadArguments(service: "Wi-Fi"), ["-getdnsservers", "Wi-Fi"])
    }

    func testSetDNSServersSaysEmptyForAutomaticAndRefusesAnOddService() {
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .automatic, service: "Wi-Fi"), ["-setdnsservers", "Wi-Fi", "Empty"])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(["127.0.0.1"]), service: "Anna's Wi-Fi"),
                       ["-setdnsservers", "Anna's Wi-Fi", "127.0.0.1"])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(["192.0.2.53", "192.0.2.54", "::1"]), service: "Wi-Fi"),
                       ["-setdnsservers", "Wi-Fi", "192.0.2.53", "192.0.2.54", "::1"])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual([]), service: "Wi-Fi"), [])
        // A list of four set by hand is what a restore puts back: networksetup takes any number
        // (the fix's own targets are capped at `DNSFollow.maxServers` where they are chosen).
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(["192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"]), service: "Wi-Fi"),
                       ["-setdnsservers", "Wi-Fi", "192.0.2.1", "192.0.2.2", "192.0.2.3", "192.0.2.4"])
        XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .manual(["-rf"]), service: "Wi-Fi"), [], "only addresses")
        for service in ["", "-setv6off", "-"] {
            XCTAssertEqual(NetworkSetupParse.dnsArguments(setting: .automatic, service: service), [], service)
        }
    }
}
