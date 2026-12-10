import XCTest
@testable import ZCCore

/// 0.4.6 (workstream A of the macOS layer): what the agent's probes read from the system tools'
/// output for the Leak Test's new lines, parsed here so that the parsing is tested without a Mac.
/// The names read stay in memory; only `NameLooks.count` of them and counts leave the probe.
final class Readings046Tests: XCTestCase {
    typealias R = Readings046

    // MARK: VPN configurations (`scutil --nc list`)

    func testTheVPNConfigurationsAreTheQuotedNames() {
        let output = """
        Available network connection services in the current set (*=enabled):
        * (Disconnected)   0A1B2C3D-0000-1111-2222-333344445555 VPN (com.wireguard.macos) "Home in Berlin"      [VPN:com.wireguard.macos]
        * (Connected)      0A1B2C3D-0000-1111-2222-333344445556 PPP --> L2TP       "Office \\"B\\""   [PPP:L2TP]
          (Disconnected)   0A1B2C3D-0000-1111-2222-333344445557 IPSec              "Plain"                  [IPSec]
        """
        XCTAssertEqual(R.vpnConfigurationNames(scutilNCList: output), ["Home in Berlin", "Office \\\"B\\\"", "Plain"])
        XCTAssertEqual(R.vpnConfigurationNames(scutilNCList: "Available network connection services in the current set (*=enabled):"), [])
        XCTAssertEqual(R.vpnConfigurationNames(scutilNCList: ""), [])
        // A line without a quoted name is no configuration.
        XCTAssertEqual(R.vpnConfigurationNames(scutilNCList: "header\n* (Disconnected) ABC VPN no quotes [VPN]"), [])
    }

    // MARK: Network locations (`networksetup -listlocations`)

    func testTheLocationsAreOnePerLine() {
        XCTAssertEqual(R.lines("Automatic\n  Zürich office \n\n"), ["Automatic", "Zürich office"])
        XCTAssertEqual(R.lines(""), [])
    }

    // MARK: The automatic proxy configuration's host

    func testThePACHostIsTheURLsHostOnly() {
        XCTAssertEqual(R.pacHost("http://wpad.example-office.de/proxy.pac"), "wpad.example-office.de")
        XCTAssertEqual(R.pacHost("https://User@pac.example.com:8443/x.pac?y=1"), "pac.example.com")
        XCTAssertNil(R.pacHost("file:///Library/proxy.pac"))
        XCTAssertNil(R.pacHost(""))
        XCTAssertNil(R.pacHost(nil))
    }

    // MARK: Printers (`lpstat -p`, `lpoptions -p`)

    func testThePrinterQueuesAreTheAddedOnesAndValid() {
        let output = """
        printer Office_Printer is idle.  enabled since Mon Dec  7 10:00:00 2026
        printer HP_LaserJet_Berlin disabled since Mon Dec  7 10:00:00 2026 -
        \tPaused
        printer Office_Printer is idle.  enabled since Mon Dec  7 10:00:00 2026
        """
        XCTAssertEqual(R.printerQueues(lpstatP: output), ["Office_Printer", "HP_LaserJet_Berlin"])
        // What could be read as an option, or is no queue name, is left out.
        XCTAssertEqual(R.printerQueues(lpstatP: "printer -x is idle.\nprinter slash/name is idle.\nprinter ok is idle.\nprinter\n"), ["ok"])
        XCTAssertEqual(R.printerQueues(lpstatP: "lpstat: No destinations added."), [])
        XCTAssertTrue(R.noPrinters(lpstatP: "lpstat: No destinations added."))
        XCTAssertFalse(R.noPrinters(lpstatP: "lpstat: Bad file descriptor"))
        XCTAssertTrue(R.isPrinterQueue("Brother_HL"))
        XCTAssertFalse(R.isPrinterQueue(""))
        XCTAssertFalse(R.isPrinterQueue(String(repeating: "a", count: 128)))
        XCTAssertFalse(R.isPrinterQueue("tab\there"))
    }

    func testThePrintersDescriptionAndLocationAreReadFromItsOptions() {
        let output = "copies=1 device-uri=ipp://10.0.0.5/ipp/print finishings=3 printer-info='Anna\\'s printer' "
            + "printer-is-accepting-jobs=true printer-location=\"Room 4, Lyon\" printer-make-and-model='Generic PostScript'"
        XCTAssertEqual(R.printerTexts(lpoptions: output), ["Anna's printer", "Room 4, Lyon"])
        XCTAssertEqual(R.printerTexts(lpoptions: "printer-info=Plain printer-location=Hall"), ["Plain", "Hall"])
        XCTAssertEqual(R.printerTexts(lpoptions: "copies=1 printer-type=0x1"), [])
        XCTAssertEqual(R.printerTexts(lpoptions: ""), [])
        // An empty value is no text.
        XCTAssertEqual(R.printerTexts(lpoptions: "printer-location='' printer-info=X"), ["X"])
    }

    // MARK: Trust settings (`security dump-trust-settings [-d]`)

    func testTheTrustedCertificatesAreCounted() {
        let some = """
        Number of trusted certs = 2
        Cert 0: Some Root CA
           Number of trust settings : 1
        Cert 1: Another
           Number of trust settings : 0
        """
        XCTAssertEqual(R.trustedCertificates(dumpTrustSettings: some, status: 0), 2)
        XCTAssertEqual(R.trustedCertificates(dumpTrustSettings: "SecTrustSettingsCopyCertificates: No Trust Settings were found.", status: 1), 0)
        XCTAssertNil(R.trustedCertificates(dumpTrustSettings: "something else", status: 1))
        XCTAssertNil(R.trustedCertificates(dumpTrustSettings: "", status: -1))
        XCTAssertEqual(R.addedRoots(user: 1, admin: 2), 3)
        XCTAssertEqual(R.addedRoots(user: nil, admin: 2), 2)
        XCTAssertEqual(R.addedRoots(user: 0, admin: nil), 0)
        XCTAssertNil(R.addedRoots(user: nil, admin: nil))
    }

    // MARK: Firefox's default profile (profiles.ini)

    func testFirefoxsDefaultProfileIsTheInstallsThenTheMarkedOne() {
        let installs = """
        [Install4F96D1932A9F858E]
        Default=Profiles/abcd1234.default-release
        Locked=1

        [Profile1]
        Name=default
        IsRelative=1
        Path=Profiles/zzzz.default
        Default=1

        [Profile0]
        Name=default-release
        IsRelative=1
        Path=Profiles/abcd1234.default-release
        """
        XCTAssertEqual(R.firefoxProfile(profilesINI: installs), "Profiles/abcd1234.default-release")
        let marked = """
        [General]
        StartWithLastProfile=1

        [Profile0]
        Name=one
        IsRelative=1
        Path=Profiles/one

        [Profile1]
        Name=two
        IsRelative=1
        Path=Profiles/two
        Default=1
        """
        XCTAssertEqual(R.firefoxProfile(profilesINI: marked), "Profiles/two")
        let only = "[Profile0]\r\nName=x\r\nIsRelative=1\r\nPath=Profiles/x.default\r\n"
        XCTAssertEqual(R.firefoxProfile(profilesINI: only), "Profiles/x.default")
        // Not relative, or leading out of the Firefox folder: not read.
        XCTAssertNil(R.firefoxProfile(profilesINI: "[Profile0]\nIsRelative=0\nPath=/Users/x/ff\nDefault=1\n"))
        XCTAssertNil(R.firefoxProfile(profilesINI: "[Profile0]\nIsRelative=1\nPath=../../x\nDefault=1\n"))
        XCTAssertNil(R.firefoxProfile(profilesINI: "[Install1]\nDefault=/abs\n"))
        XCTAssertNil(R.firefoxProfile(profilesINI: ""))
        // Two profiles, none marked: not guessed.
        XCTAssertNil(R.firefoxProfile(profilesINI: "[Profile0]\nPath=a\nIsRelative=1\n[Profile1]\nPath=b\nIsRelative=1\n"))
    }

    // MARK: Router advertisements (the dynamic store's IPv6 and DNS of each physical service)

    func testARouterOrAnIPv6DNSServerOnAPhysicalServiceIsAnAdvertisement() {
        typealias S = Readings046.IPv6Service
        let router = S(physical: true, ipv6On: true, router: "fe80::1", dnsServers: ["192.168.1.1"])
        let dns = S(physical: true, ipv6On: true, router: nil, dnsServers: ["192.168.1.1", "fd00::53"])
        let none = S(physical: true, ipv6On: true, router: nil, dnsServers: ["192.168.1.1"])
        let off = S(physical: true, ipv6On: false, router: "fe80::1", dnsServers: ["fd00::53"])
        let tunnel = S(physical: false, ipv6On: true, router: "fe80::1", dnsServers: ["fd00::53"])
        let unspecified = S(physical: true, ipv6On: true, router: "::", dnsServers: [])
        XCTAssertEqual(R.routerAdvertised([router]), true)
        XCTAssertEqual(R.routerAdvertised([none, dns]), true)
        XCTAssertEqual(R.routerAdvertised([none]), false)
        XCTAssertEqual(R.routerAdvertised([off, tunnel, unspecified]), false)
        XCTAssertEqual(R.routerAdvertised([]), false)
    }

    func testNothingReadLeavesNoValueInADescription() {
        let service = Readings046.IPv6Service(physical: true, ipv6On: true, router: "fe80::1", dnsServers: ["fd00::53"])
        XCTAssertFalse(String(describing: service).contains("fe80"))
        XCTAssertFalse(String(reflecting: service).contains("fd00"))
    }
}
