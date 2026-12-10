import XCTest
@testable import ZCCore

/// 0.4.6 workstream H: the pure parts of what the root helper reads and records for the new
/// fixes (`HelperExec046`, and the SMB rule for a Mac updated from 0.4.5). The helper only runs
/// the tools; what their answers mean is decided here.
final class HelperExec046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    // MARK: - `defaults read <file> <key>`

    func testADefaultsReadOfAStringIsItsTextWithoutTheLastNewline() {
        XCTAssertEqual(HelperExec046.defaultsString(status: 0, output: "MACBOOK-PRO\n", errors: ""), .text("MACBOOK-PRO"))
        XCTAssertEqual(HelperExec046.defaultsString(status: 0, output: "Anna's MacBook Pro\n", errors: ""), .text("Anna's MacBook Pro"))
        // Only one newline is the tool's: one inside the value is the value's.
        XCTAssertEqual(HelperExec046.defaultsString(status: 0, output: "a\nb\n", errors: ""), .text("a\nb"))
        XCTAssertEqual(HelperExec046.defaultsString(status: 0, output: "", errors: ""), .text(""))
    }

    func testAKeyOrDomainThatDoesNotExistIsAbsentAndAnythingElseUnreadable() {
        let missingKey = "2026-01-01 defaults[1:2] \nThe domain/default pair of (/Library/Preferences/SystemConfiguration/com.apple.smb.server, NetBIOSName) does not exist\n"
        XCTAssertEqual(HelperExec046.defaultsString(status: 1, output: "", errors: missingKey), .absent)
        let missingDomain = "Domain /Library/Preferences/SystemConfiguration/com.apple.smb.server does not exist\n"
        XCTAssertEqual(HelperExec046.defaultsString(status: 1, output: "", errors: missingDomain), .absent)
        XCTAssertNil(HelperExec046.defaultsString(status: 1, output: "", errors: "Could not read\n"))
        XCTAssertNil(HelperExec046.defaultsString(status: -1, output: "", errors: ""), "a tool that did not start")
        XCTAssertNil(HelperExec046.defaultsString(status: 0, output: "{\n    a = 1;\n}\n", errors: ""), "a dictionary is no name")
    }

    func testTheSMBNamesAreReadOnlyWhenBothKeysRead() {
        XCTAssertEqual(HelperExec046.smbNames(netBIOSName: .text("X"), serverDescription: .absent),
                       FixFacts.SMBNames(netBIOSName: "X", serverDescription: nil))
        XCTAssertNil(HelperExec046.smbNames(netBIOSName: nil, serverDescription: .text("Y")))
        XCTAssertNil(HelperExec046.smbNames(netBIOSName: .text("X"), serverDescription: nil))
    }

    // MARK: - The wired uplink (Wi-Fi off)

    func testAWiredUplinkIsAPhysicalServiceThatIsNoWiFiWithAnAddressAndARouter() {
        typealias S = HelperExec046.UplinkService
        let ethernet = S(device: "en5", physical: true, wifi: false, ipv4Addresses: 1, router: true)
        let wifi = S(device: "en0", physical: true, wifi: true, ipv4Addresses: 1, router: true)
        XCTAssertEqual(HelperExec046.wiredUplink([wifi, ethernet]), true)
        XCTAssertEqual(HelperExec046.wiredUplink([wifi]), false)
        XCTAssertEqual(HelperExec046.wiredUplink([]), false)
        XCTAssertNil(HelperExec046.wiredUplink(nil))
        // No router: no way to the internet over it; no address: not up.
        XCTAssertEqual(HelperExec046.wiredUplink([S(device: "en5", physical: true, wifi: false, ipv4Addresses: 1, router: false)]), false)
        XCTAssertEqual(HelperExec046.wiredUplink([S(device: "en5", physical: true, wifi: false, ipv4Addresses: 0, router: true)]), false)
        // A tunnel or a bridge is no wired network.
        XCTAssertEqual(HelperExec046.wiredUplink([S(device: "utun4", physical: false, wifi: false, ipv4Addresses: 1, router: true)]), false)
        XCTAssertFalse(String(describing: ethernet).contains("en5"))
    }

    func testTheWiFiPowerOfEachInterfaceThatReads() {
        let ports = "Hardware Port: Ethernet\nDevice: en5\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 00:11:22:33:44:55\n"
        let power = HelperExec046.wifiPower(hardwarePorts: ports) { interface in
            interface == "en0" ? "Wi-Fi Power (en0): On\n" : nil
        }
        XCTAssertEqual(power, ["en0": true])
        // An interface whose power does not read is left out: its original stays on record.
        XCTAssertEqual(HelperExec046.wifiPower(hardwarePorts: ports) { _ in "Error" }, [:])
        XCTAssertNil(HelperExec046.wifiPower(hardwarePorts: nil) { _ in nil })
        XCTAssertEqual(HelperExec046.wifiPower(hardwarePorts: "Hardware Port: Ethernet\nDevice: en5\n") { _ in nil }, [:])
    }

    // MARK: - Router advertisements (IPv6 off)

    func testARouterOrAnIPv6DNSServerOfTheServiceIsAnAdvertisement() {
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: "fe80::1", dnsServers: ["192.168.1.1"]), true)
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: nil, dnsServers: ["192.168.1.1", "fd00::53"]), true)
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: nil, dnsServers: ["192.168.1.1"]), false)
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: nil, dnsServers: nil), false)
        // The unspecified address, or a word that is no address, is no router.
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: "::", dnsServers: nil), false)
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: "router", dnsServers: nil), false)
        // A scoped link-local DNS server ("fe80::1%en0") counts.
        XCTAssertEqual(HelperExec046.routerAdvertised(storeRead: true, ipv6Router: nil, dnsServers: ["fe80::1%en0"]), true)
        XCTAssertNil(HelperExec046.routerAdvertised(storeRead: false, ipv6Router: "fe80::1", dnsServers: nil), "not read is never one")
    }

    // MARK: - The tunnel guard's routers

    func testEachPhysicalInterfaceWithItsRouters() {
        let routers = HelperExec046.routers([("en0", "192.168.1.1"), ("en0", "fe80::1%en0"), ("en5", nil), ("en5", "not an address"),
                                             ("bad name!", "10.0.0.1")])
        XCTAssertEqual(routers["en0"], [IPAddress("192.168.1.1")!, IPAddress("fe80::1")!])
        XCTAssertEqual(routers["en5"], [])
        XCTAssertNil(routers["bad name!"])
    }

    func testTheResolversFromTheirText() {
        XCTAssertEqual(HelperExec046.resolverAddress("1.1.1.1"), IPAddress("1.1.1.1"))
        XCTAssertEqual(HelperExec046.resolverAddress("fe80::1%en0"), IPAddress("fe80::1"))
        XCTAssertNil(HelperExec046.resolverAddress("dns.example"))
    }

    // MARK: - The undo list file

    func testTheUndoFileIsWrittenOnlyWithALine() {
        var originals = HelperOriginals()
        XCTAssertNil(HelperExec046.undoText(originals: originals, generic: "MacBook Pro", owner: 501))
        originals.wifiPower["en0"] = .init(value: true, at: t0)
        let text = HelperExec046.undoText(originals: originals, generic: "MacBook Pro", owner: 501)
        XCTAssertEqual(text, UndoList.render(originals: originals, generic: "MacBook Pro", owner: 501))
        XCTAssertTrue(text?.hasPrefix(UndoList.header + "\n") == true)
        // An entry without a value has nothing to put back: no line, no file.
        var none = HelperOriginals()
        none.wifiPower["en0"] = .init(value: nil, at: t0)
        XCTAssertNil(HelperExec046.undoText(originals: none, generic: nil, owner: nil))
    }

    // MARK: - The SMB names of a Mac updated from 0.4.5

    private func updatedMac(netBIOS: String?, description: String?) -> (FixFacts, HelperOriginals) {
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "MacBook Pro", localHostName: "MacBook-Pro", hostName: "MacBook-Pro"),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
        var originals = HelperOriginals()
        originals.computerName = .init(value: "Anna's MacBook Pro", at: t0)
        originals.localHostName = .init(value: "Annas-MacBook-Pro", at: t0)
        return (facts, originals)
    }

    /// 0.4.5 changed the names; netbiosd followed with names derived from the generic one, and the
    /// SMB keys' originals were lost then. What is there now and counts as ours cannot be known
    /// (after the first z3 run on macOS 27: recorded as absent, every stop's take-back deleted
    /// both keys): nothing is recorded, and no restore touches the keys
    /// (`MacFix046R3Tests.testAMacUpdatedWithTheGenericNamesRecordsNoSMBOriginalAndTheTakeBackLeavesTheKeys`).
    func testAfterAnUpdateTheGenericSMBValuesAreNotRecorded() {
        var (facts, originals) = updatedMac(netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        XCTAssertTrue(FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil).isEmpty)
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &originals, at: t0 + 100))
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertNil(originals.smbServerDescription)
        let record = HelperFixes.fixRecord(originals: originals, current: facts)
        let plan = FixPlan.restore(record: record, current: facts, fixes: [.genericComputerName])
        XCTAssertTrue(plan.steps.filter { [.smbNetBIOSName, .smbServerDescription].contains($0.target) }.isEmpty)
    }

    func testAfterAnUpdateAValueThatIsNotOursIsItsOwnOriginal() {
        var (facts, originals) = updatedMac(netBIOS: "OFFICE-PC", description: nil)
        XCTAssertTrue(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &originals, at: t0 + 100))
        XCTAssertEqual(originals.smbNetBIOSName?.value, "OFFICE-PC")
        // Once on record, never again.
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &originals, at: t0 + 200))
        XCTAssertNil(originals.smbServerDescription, "not set while a name of the fix's stands: not knowable, not recorded")
    }

    func testOnlyAfterAnUpdateAndOnlyWhatIsReadAndOurs() {
        // No name of 0.4.5's on record: a fresh Mac records with its first name change instead.
        var (facts, _) = updatedMac(netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        var fresh = HelperOriginals()
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &fresh, at: t0))
        XCTAssertNil(fresh.smbNetBIOSName)
        // Not readable: nothing.
        var (_, originals) = updatedMac(netBIOS: nil, description: nil)
        facts.smbNames = nil
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &originals, at: t0))
        XCTAssertNil(originals.smbNetBIOSName)
    }

    func testAfterAnUpdateALaterVersionsItemIsItsOwn() throws {
        let (facts, _) = updatedMac(netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        let data = Data(#"{"ipv6Modes":{},"computerName":{"value":"A","at":1},"smbNetBIOSName":[1,2,3]}"#.utf8)
        var originals = try JSONDecoder().decode(HelperOriginals.self, from: data)
        XCTAssertNotNil(originals.unknownItems["smbNetBIOSName"])
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &originals, at: t0))
        XCTAssertNil(originals.smbNetBIOSName, "a later version's item is its own")
        XCTAssertNil(originals.smbServerDescription, "the generic name's: not knowable")
        // A value of the user's next to it is recorded.
        var mixed = facts
        mixed.smbNames?.serverDescription = "Office"
        XCTAssertTrue(HelperFixes.keepSMBOriginalsAfterUpdate(mixed, in: &originals, at: t0))
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertEqual(originals.smbServerDescription?.value, "Office")
    }

    // MARK: - Browser policies as the user

    func testThePolicyCommandsSetTheUsersHome() {
        let write = FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling"),
                            original: .absent, value: .plist(.string("disable_non_proxied_udp")))
        guard case .run(let path, let arguments)? = BrowserPolicy.command(for: write, owner: "anna") else {
            return XCTFail("no command")
        }
        XCTAssertEqual(path, "/usr/bin/sudo")
        XCTAssertEqual(Array(arguments.prefix(4)), ["-H", "-u", "anna", "/usr/bin/defaults"])
    }

    func testTheExportArgumentsReadAWholeDomainAsTheUser() {
        XCTAssertEqual(HelperExec046.exportArguments(domain: "com.google.Chrome", owner: "anna"),
                       ["-H", "-u", "anna", "/usr/bin/defaults", "export", "com.google.Chrome", "-"])
        XCTAssertNil(HelperExec046.exportArguments(domain: "com.google.Chrome", owner: "root"))
        XCTAssertNil(HelperExec046.exportArguments(domain: "com.apple.Safari", owner: "anna"), "only the domains the fix writes")
    }

    func testThePolicyValuesFromADomain() {
        let chrome: [String: PlistValue] = ["WebRtcIPHandling": .string("default"), "Other": .int(1)]
        let values = HelperExec046.policyValues(domains: ["com.google.Chrome": chrome, "org.mozilla.firefox": nil])
        XCTAssertEqual(values[BrowserPolicy.Key(domain: "com.google.Chrome", key: "WebRtcIPHandling")], .plist(.string("default")))
        XCTAssertNil(values[BrowserPolicy.Key(domain: "org.mozilla.firefox", key: "Preferences")], "not read: not listed")
        let empty = HelperExec046.policyValues(domains: ["com.google.Chrome": [:]])
        XCTAssertEqual(empty[BrowserPolicy.Key(domain: "com.google.Chrome", key: "WebRtcIPHandling")], .absent)
    }

    // MARK: - The browser-prefs subcommand as the user

    func testTheSubcommandRunsAsTheOwnerWithTheUsersHome() {
        XCTAssertEqual(HelperExec046.browserPrefsArguments(action: .readChromeCountry, owner: "anna"),
                       ["-H", "-u", "anna", HelperNames.appExecutable, "browser-prefs", "chrome-country-read"])
        XCTAssertNil(HelperExec046.browserPrefsArguments(action: .readChromeCountry, owner: "root"))
        XCTAssertNil(HelperExec046.browserPrefsArguments(action: .removeChromeCountry, owner: "-u"), "never an option")
    }

    func testTheSubcommandsAnswerIsReadWithinItsBound() {
        let answer = BrowserPrefsResponse(outcome: .done, values: [:], restored: [])
        let text = String(decoding: answer.encoded(), as: UTF8.self)
        XCTAssertEqual(HelperExec046.browserPrefsResponse(output: text), answer)
        XCTAssertEqual(HelperExec046.browserPrefsResponse(output: text + "\n"), answer, "one newline after it")
        XCTAssertNil(HelperExec046.browserPrefsResponse(output: ""))
        XCTAssertNil(HelperExec046.browserPrefsResponse(output: text + String(repeating: " ", count: BrowserPrefs.maxResponseBytes)))
        XCTAssertNil(HelperExec046.browserPrefsResponse(output: "garbage"))
    }

    func testChromeRunsOnlyAsTheOwnersOwnProcess() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: chrome, gone: false)], owner: 501), true)
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 502, path: chrome, gone: false), (uid: 501, path: "/bin/zsh", gone: false)], owner: 501), false,
                       "another user's Chrome writes another Local State")
        XCTAssertNil(HelperExec046.chromeRunning(processes: nil, owner: 501), "no process table: not known")
        XCTAssertEqual(HelperExec046.chromeRunning(processes: [(uid: 501, path: nil, gone: false)], owner: 501),
                       BrowserPrefs.chromeRunning(processPaths: [nil]), "a path that cannot be read counts as BrowserPrefs says")
    }
}
