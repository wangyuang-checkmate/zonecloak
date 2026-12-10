import XCTest
@testable import ZCCore

/// The environment check: which facts lead to which conclusion, what the macOS layer's raw
/// material turns into, and that no report ever carries a zone, a city or an address.
final class EnvironmentTests: XCTestCase {
    private typealias Path = EnvironmentFacts.Path

    /// A Mac on which nothing is wrong, to vary one fact at a time.
    private let clean = WindowSamples.environmentClean

    private func line(_ id: String, _ facts: EnvironmentFacts, target: ZoneID? = "Asia/Tokyo",
                      file: StaticString = #filePath, line: UInt = #line) -> EnvironmentLine? {
        let found = EnvironmentCheck.assess(facts, target: target, language: .en).first { $0.id == id }
        XCTAssertNotNil(found, "no line \(id)", file: file, line: line)
        return found
    }

    private func expect(_ id: String, _ facts: EnvironmentFacts, _ verdict: EnvironmentVerdict, _ text: StringKey,
                        advice: StringKey? = nil, target: ZoneID? = "Asia/Tokyo", file: StaticString = #filePath, line: UInt = #line) {
        guard let found = self.line(id, facts, target: target, file: file, line: line) else { return }
        XCTAssertEqual(found.verdict, verdict, "\(id): \(found.text)", file: file, line: line)
        XCTAssertEqual(found.text, Strings.text(text, .en), file: file, line: line)
        XCTAssertEqual(found.advice, advice.map { Strings.text($0, .en) }, "\(id): advice", file: file, line: line)
    }

    private func with(_ change: (inout EnvironmentFacts) -> Void) -> EnvironmentFacts {
        var facts = clean
        change(&facts)
        return facts
    }

    // MARK: The lines

    func testEveryItemIsSaidOnceInItsOrderWhateverTheFacts() {
        for facts in [clean, WindowSamples.environmentFound, EnvironmentFacts()] {
            for language in Language.allCases {
                for target in [nil, "Asia/Tokyo"] as [ZoneID?] {
                    let lines = EnvironmentCheck.assess(facts, target: target, language: language)
                    // 0.4.4: a line of where the Mac really is whose reading could not be taken is
                    // left out; everything else is always said, and all in this order.
                    let shown = lines.map(\.id)
                    XCTAssertEqual(shown, EnvironmentCheck.ids.filter(shown.contains))
                    XCTAssertEqual(Set(shown).count, shown.count)
                    for id in EnvironmentCheck.ids where !EnvironmentCheck.placeIDs.contains(id) || id == "findMy" {
                        XCTAssertTrue(shown.contains(id), id)
                    }
                    // 0.4.6: the captive probe, printers, added roots and Bonjour are only said when
                    // there is something to say (spec §3); every other line of facts that were read is.
                    let onlyWhenThere: Set<String> = ["captive", "printers", "userRoots", "bonjour"]
                    if facts != EnvironmentFacts() {
                        XCTAssertEqual(shown.filter { !onlyWhenThere.contains($0) }, EnvironmentCheck.ids.filter { !onlyWhenThere.contains($0) })
                    }
                    if facts == WindowSamples.environmentFound { XCTAssertEqual(shown, EnvironmentCheck.ids) }
                    for item in lines {
                        XCTAssertFalse(item.text.isEmpty)
                        XCTAssertFalse(item.text.hasPrefix("env"), "a key, not a text: \(item.text)")
                    }
                }
            }
        }
        XCTAssertTrue(EnvironmentCheck.assess(clean, target: "Asia/Tokyo", language: .en).allSatisfy { $0.verdict == .good || $0.verdict == .info })
    }

    func testTheVPNLineGoesByTheRouteFirstAndTheProxySecond() {
        // A tunnel carries the traffic whatever the system proxy says: what follows the proxy
        // ends up in the same client.
        for proxy in [EnvironmentFacts.Proxy.none, .local(listening: true), .remote, .automatic] {
            expect("vpn", with { $0.ipv4 = .tunnel; $0.proxy = proxy }, .good, .envVPNTunnel)
        }
        expect("vpn", with { $0.ipv4 = .tunnel; $0.proxy = .local(listening: false) }, .good, .envVPNTunnel)
        // Without a tunnel, a proxy nobody listens on is said first: the client has gone.
        for route in [Path.physical, .unknown, .none, .local] {
            expect("vpn", with { $0.ipv4 = route; $0.proxy = .local(listening: false) }, .problem, .envVPNProxyNotListening,
                   advice: .envAdviceProxyNotListening)
        }
        expect("vpn", with { $0.ipv4 = .none; $0.proxy = .none }, .info, .envVPNOffline)
        expect("vpn", with { $0.ipv4 = .none; $0.proxy = .remote }, .info, .envVPNOffline)
        expect("vpn", with { $0.ipv4 = .physical; $0.proxy = .none }, .problem, .envVPNNone, advice: .envAdviceUseTUN)
        expect("vpn", with { $0.ipv4 = .unknown; $0.proxy = .none }, .attention, .envVPNUnknown)
        expect("vpn", with { $0.ipv4 = .local; $0.proxy = .none }, .attention, .envVPNUnknown)
        for route in [Path.physical, .unknown] {
            expect("vpn", with { $0.ipv4 = route; $0.proxy = .local(listening: true) }, .problem, .envVPNProxyOnly, advice: .envAdviceUseTUN)
            expect("vpn", with { $0.ipv4 = route; $0.proxy = .remote }, .problem, .envVPNProxyRemote, advice: .envAdviceUseTUN)
            expect("vpn", with { $0.ipv4 = route; $0.proxy = .automatic }, .attention, .envVPNAutomaticProxy, advice: .envAdviceUseTUN)
        }
    }

    func testIPv6IsJudgedByItsRouteAndByTheAddressAnyAppCanRead() {
        expect("ipv6", with { $0.ipv6 = .none }, .good, .envIPv6None)
        expect("ipv6", with { $0.ipv6 = .tunnel }, .good, .envIPv6Tunnel)
        expect("ipv6", with { $0.ipv6 = .physical }, .problem, .envIPv6Physical, advice: .envAdviceIPv6LinkLocal)
        expect("ipv6", with { $0.ipv6 = .unknown }, .attention, .envIPv6Unknown)
        expect("ipv6", with { $0.ipv6 = .local }, .attention, .envIPv6Unknown)
        // The address on Wi-Fi gives the provider away even when every route goes into the tunnel.
        expect("ipv6Address", with { $0.ipv6 = .tunnel; $0.globalIPv6OutsideTunnel = true }, .problem, .envIPv6AddressPresent,
               advice: .envAdviceIPv6LinkLocal)
        expect("ipv6Address", with { $0.globalIPv6OutsideTunnel = false }, .good, .envIPv6AddressAbsent)
    }

    func testOneDNSServerOutsideTheTunnelIsEnough() {
        expect("dns", with { $0.dns = [.tunnel, .physical] }, .problem, .envDNSPhysical, advice: .envAdviceDNS)
        expect("dns", with { $0.dns = [.local, .physical] }, .problem, .envDNSPhysical, advice: .envAdviceDNS)
        // A link-local server on Wi-Fi (a router's fe80:: address) is judged by its interface, in the probe.
        expect("dns", with { $0.dns = [] }, .attention, .envDNSUnknown)
        expect("dns", with { $0.dns = [.tunnel, .unknown] }, .attention, .envDNSUnknown)
        expect("dns", with { $0.dns = [.local] }, .attention, .envDNSLocal, advice: .envAdviceDNSLocal)
        expect("dns", with { $0.dns = [.tunnel, .local] }, .attention, .envDNSLocal, advice: .envAdviceDNSLocal)
        expect("dns", with { $0.ipv4 = .none; $0.ipv6 = .none; $0.dns = [.none, .none] }, .info, .envDNSNoRoute)
        // A server without a way to it while the Mac is online is one nothing can be said about.
        expect("dns", with { $0.dns = [.none, .none] }, .attention, .envDNSUnknown)
        expect("dns", with { $0.dns = [.tunnel, .none]; $0.fakeIPDNS = false }, .attention, .envDNSUnknown)
        expect("dns", with { $0.dns = [.tunnel]; $0.fakeIPDNS = false }, .good, .envDNSTunnel)
        expect("dns", with { $0.dns = [.tunnel]; $0.fakeIPDNS = true }, .good, .envDNSFakeIP)
    }

    func testTheSystemZoneIsComparedWithTheTargetAsZonesAreComparedEverywhere() {
        expect("zone", with { $0.systemZone = "Asia/Tokyo" }, .good, .envZoneIsTarget)
        // Two names of one zone are one zone.
        expect("zone", with { $0.systemZone = "Asia/Calcutta" }, .good, .envZoneIsTarget, target: "Asia/Kolkata")
        expect("zone", with { $0.systemZone = "Asia/Shanghai" }, .attention, .envZoneNotTarget, advice: .envAdviceSetSystemZone)
        expect("zone", with { $0.systemZone = "Asia/Shanghai" }, .info, .envZoneNoTarget, advice: .envAdviceChooseZone, target: nil)
        expect("zone", with { $0.systemZone = nil }, .attention, .envZoneLinkUnusual, advice: .envAdviceSetSystemZone)
    }

    func testAStoredCityIsComparedWithTheZoneAppsAreMeantToSee() {
        // Finding none proves little: macOS may keep it somewhere not looked at.
        expect("city", with { $0.storedCityZones = [] }, .info, .envCityNone)
        expect("city", with { $0.storedCityZones = ["Asia/Tokyo"] }, .good, .envCitySame)
        expect("city", with { $0.systemZone = "Asia/Kolkata"; $0.storedCityZones = ["Asia/Calcutta"] }, .good, .envCitySame,
               target: "Asia/Kolkata")
        expect("city", with { $0.storedCityZones = ["Asia/Tokyo", "Asia/Shanghai"] }, .problem, .envCityOther, advice: .envAdviceCity)
        // An entry whose zone cannot be read does not hide one that gives the place away.
        expect("city", with { $0.storedCityZones = [nil, "Asia/Shanghai"] }, .problem, .envCityOther, advice: .envAdviceCity)
        // An entry kept as a map identifier cannot be read: the advice does not promise it will turn fine.
        expect("city", with { $0.storedCityZones = [nil] }, .attention, .envCityUnreadable, advice: .envAdviceCityUnreadable)
        expect("city", with { $0.storedCityZones = [nil, nil, "Asia/Tokyo"] }, .attention, .envCityUnreadable,
               advice: .envAdviceCityUnreadable)
        // The state 0.2 leaves a Mac in: the system zone and the stored city still the real
        // ones, a target chosen. Apps started by ZoneCloak get the target and can read the city.
        expect("city", with { $0.systemZone = "Asia/Shanghai"; $0.storedCityZones = ["Asia/Shanghai"] }, .problem, .envCityOther,
               advice: .envAdviceCity)
        // With no target, the system zone is what apps are meant to see.
        expect("city", with { $0.systemZone = "Asia/Shanghai"; $0.storedCityZones = ["Asia/Shanghai"] }, .good, .envCitySame, target: nil)
        expect("city", with { $0.systemZone = nil; $0.storedCityZones = ["Asia/Tokyo"] }, .attention, .envCityUnreadable,
               advice: .envAdviceCityUnreadable, target: nil)
    }

    func testAnIPv6OnlyNetworkIsNeitherOfflineNorToldToTurnIPv6Off() {
        let only = with { $0.ipv4 = .none; $0.ipv6 = .physical; $0.globalIPv6OutsideTunnel = true; $0.dns = [.physical] }
        expect("vpn", only, .problem, .envVPNNone, advice: .envAdviceUseTUN)
        expect("ipv6", only, .problem, .envIPv6Physical, advice: .envAdviceIPv6Tunnel)
        expect("ipv6Address", only, .problem, .envIPv6AddressPresent, advice: .envAdviceIPv6OnlyNetwork)
        expect("vpn", with { $0.ipv4 = .none; $0.ipv6 = .tunnel }, .good, .envVPNTunnel)
        expect("vpn", with { $0.ipv4 = .none; $0.ipv6 = .none }, .info, .envVPNOffline)
        // Where IPv4 works, turning IPv6 off is the advice.
        expect("ipv6", with { $0.ipv4 = .tunnel; $0.ipv6 = .physical }, .problem, .envIPv6Physical, advice: .envAdviceIPv6LinkLocal)
        // A TUN's IPv4 routes on an IPv6-only uplink do not make it a network with IPv4: turning
        // IPv6 off would cut the client's own way to its server.
        let tunOnIPv6Only = with { $0.ipv4 = .tunnel; $0.ipv6 = .physical; $0.globalIPv6OutsideTunnel = true; $0.uplinkHasIPv4 = false }
        expect("vpn", tunOnIPv6Only, .good, .envVPNTunnel)
        expect("ipv6", tunOnIPv6Only, .problem, .envIPv6Physical, advice: .envAdviceIPv6Tunnel)
        expect("ipv6Address", tunOnIPv6Only, .problem, .envIPv6AddressPresent, advice: .envAdviceIPv6OnlyNetwork)
    }

    /// Apple's configd binds the resolver of servers the network handed out to that network's
    /// interface; the system's queries then leave there whatever the routes of a TUN say.
    func testDNSBoundToWiFiGoesAroundTheTunnel() {
        expect("dns", with { $0.ipv4 = .tunnel; $0.dns = [.physical]; $0.dnsBound = true }, .problem, .envDNSBound, advice: .envAdviceDNS)
        expect("dns", with { $0.ipv4 = .physical; $0.dns = [.physical]; $0.dnsBound = true }, .problem, .envDNSPhysical, advice: .envAdviceUseTUN)
        // Bound to the tunnel (a Network Extension VPN hands out its own DNS): fine.
        expect("dns", with { $0.ipv4 = .tunnel; $0.dns = [.tunnel]; $0.dnsBound = true; $0.fakeIPDNS = false }, .good, .envDNSTunnel)
    }

    func testTheFirstResolverAndItsBindingAreReadFromScutil() throws {
        // As the runners print it (macOS 27.0.1).
        let runner = """
        DNS configuration

        resolver #1
          nameserver[0] : 192.168.64.1
          if_index : 7 (en0)
          flags    : Request A records
          reach    : 0x00020002 (Reachable,Directly Reachable Address)

        resolver #2
          domain   : local
          options  : mdns
          timeout  : 5

        DNS configuration (for scoped queries)

        resolver #1
          nameserver[0] : 192.168.64.1
          if_index : 7 (en0)
          flags    : Scoped, Request A records
        """
        let bound = try XCTUnwrap(EnvironmentParse.defaultResolver(scutilDNS: runner))
        XCTAssertEqual(bound.servers, ["192.168.64.1"])
        XCTAssertEqual(bound.boundInterface, "en0")
        // Servers set by hand: no binding. A link-local server keeps its scope.
        let byHand = """
        DNS configuration

        resolver #1
          nameserver[0] : 198.18.0.2
          nameserver[1] : fe80::1%en0
          flags    : Request A records
          reach    : 0x00000002 (Reachable)

        resolver #2
          domain   : local
        """
        let unbound = try XCTUnwrap(EnvironmentParse.defaultResolver(scutilDNS: byHand))
        XCTAssertEqual(unbound.servers, ["198.18.0.2", "fe80::1%en0"])
        XCTAssertNil(unbound.boundInterface)
        XCTAssertNil(EnvironmentParse.defaultResolver(scutilDNS: ""))
        XCTAssertNil(EnvironmentParse.defaultResolver(scutilDNS: "No DNS configuration available\n"))
        let tunnel = try XCTUnwrap(EnvironmentParse.defaultResolver(scutilDNS: "DNS configuration\n\nresolver #1\n  nameserver[0] : 198.18.0.2\n  if_index : 23 (utun4)\n"))
        XCTAssertEqual(tunnel.boundInterface, "utun4")
    }

    func testTheDNSAdviceFitsWhetherThereIsATunnel() {
        expect("dns", with { $0.ipv4 = .tunnel; $0.dns = [.physical] }, .problem, .envDNSPhysical, advice: .envAdviceDNS)
        // Without a tunnel there is nothing for DNS to go through yet.
        expect("dns", with { $0.ipv4 = .physical; $0.dns = [.physical] }, .problem, .envDNSPhysical, advice: .envAdviceUseTUN)
        XCTAssertFalse(Strings.text(.envAdviceDNS, .en).localizedCaseInsensitiveContains("hijacking or fake-IP mode"),
                       "neither switch moves the system's DNS server into the tunnel")
    }

    func testLocationServicesAndTheAutomaticZone() {
        expect("location", with { $0.locationServices = true }, .attention, .envLocationOn, advice: .envAdviceLocation)
        expect("location", with { $0.locationServices = false }, .good, .envLocationOff)
        expect("location", with { $0.locationServices = nil }, .attention, .envLocationUnknown, advice: .envAdviceLocation)
        // With Location Services off, the switch has nothing to act on, whatever it says.
        for automatic in [true, false, nil] as [Bool?] {
            expect("automaticZone", with { $0.locationServices = false; $0.automaticZone = automatic }, .good, .envAutomaticZoneMoot)
        }
        for location in [true, nil] as [Bool?] {
            expect("automaticZone", with { $0.locationServices = location; $0.automaticZone = true; $0.automaticZoneConfirmed = true },
                   .problem, .envAutomaticZoneOn, advice: .envAdviceAutomaticZone)
            // The older record is not taken either way: on the runners it said "on" while the switch was off.
            expect("automaticZone", with { $0.locationServices = location; $0.automaticZone = true; $0.automaticZoneConfirmed = false },
                   .attention, .envAutomaticZoneOldRecord, advice: .envAdviceAutomaticZone)
            expect("automaticZone", with { $0.locationServices = location; $0.automaticZone = false; $0.automaticZoneConfirmed = true },
                   .good, .envAutomaticZoneOff)
            // An old record saying "off" is not taken for the setting.
            expect("automaticZone", with { $0.locationServices = location; $0.automaticZone = false; $0.automaticZoneConfirmed = false },
                   .attention, .envAutomaticZoneOldRecord, advice: .envAdviceAutomaticZone)
            expect("automaticZone", with { $0.locationServices = location; $0.automaticZone = nil }, .attention, .envAutomaticZoneUnknown,
                   advice: .envAdviceAutomaticZone)
        }
    }

    func testTheComputerNameAndSIP() {
        expect("computerName", with { $0.computerNameLooksPersonal = true }, .attention, .envComputerNamePersonal,
               advice: .envAdviceComputerName)
        expect("computerName", with { $0.computerNameLooksPersonal = false }, .good, .envComputerNameGeneric)
        expect("computerName", with { $0.computerNameLooksPersonal = nil }, .attention, .envComputerNameUnknown,
               advice: .envAdviceComputerName)
        expect("sip", with { $0.sip = .enabled }, .info, .envSIPOn)
        expect("sip", with { $0.sip = .disabled }, .info, .envSIPOff)
        expect("sip", with { $0.sip = .unknown }, .info, .envSIPUnknown)
    }

    // MARK: The report

    func testTheReportSaysWhatWasFoundAndWhatToDo() throws {
        let lines = EnvironmentCheck.assess(WindowSamples.environmentFound, target: "Asia/Tokyo", language: .en)
        let text = EnvironmentCheck.render(lines, version: "0.2.1", os: "27.3 (26D5031c)", language: .en)
        let rows = text.components(separatedBy: "\n")
        XCTAssertEqual(rows[0], "ZoneCloak 0.2.1 leak test · macOS 27.3 (26D5031c)")
        XCTAssertEqual(rows[1], Strings.text(.envReportPrivacy, .en))
        XCTAssertTrue(rows.contains("[Issue] " + Strings.text(.envIPv6Physical, .en)))
        XCTAssertTrue(text.contains(Strings.text(.envAdviceIPv6LinkLocal, .en).split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")))
        XCTAssertTrue(rows.contains("[Passed] " + Strings.text(.envVPNTunnel, .en)))
        XCTAssertTrue(rows.contains("[Info] " + Strings.text(.envSIPOn, .en)))
        XCTAssertTrue(rows.contains("[Warning] " + Strings.text(.envLocationOn, .en)))
        let zh = EnvironmentCheck.render(EnvironmentCheck.assess(WindowSamples.environmentFound, target: "Asia/Tokyo", language: .zhHans),
                                         version: "0.2.1", os: "27.3", language: .zhHans)
        XCTAssertTrue(zh.hasPrefix("ZoneCloak 0.2.1 泄漏检测 · macOS 27.3\n"))
        XCTAssertTrue(zh.contains("[问题] " + Strings.text(.envDNSPhysical, .zhHans)))

        let data = try XCTUnwrap(EnvironmentCheck.json(lines, version: "0.2.1", os: "27.3").data(using: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? String, "0.2.1")
        XCTAssertEqual(object["os"] as? String, "27.3")
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["id"] as? String }, EnvironmentCheck.ids)
        XCTAssertEqual(items.first { $0["id"] as? String == "ipv6" }?["verdict"] as? String, "problem")
        XCTAssertNil(items.first { $0["id"] as? String == "vpn" }?["advice"], "no advice where there is nothing to do")
    }

    /// The point of the check is to keep names and addresses from other apps; a report is made
    /// to be pasted elsewhere. Distinctive zones are used so that any of them would show.
    func testNoReportCarriesAZoneACityOrAnAddress() throws {
        let facts = EnvironmentFacts(os: "27.3 (26D5031c)", sip: .enabled, systemZone: "America/Argentina/Salta",
                                     storedCityZones: ["Asia/Kathmandu", nil], locationServices: true, automaticZone: true,
                                     proxy: .local(listening: false), ipv4: .physical, ipv6: .physical, dns: [.physical, .local],
                                     fakeIPDNS: true, globalIPv6OutsideTunnel: true, computerNameLooksPersonal: true)
        let forbidden = ["Salta", "Argentina", "Kathmandu", "Chatham", "Asia/", "America/", "Pacific/"]
        for language in Language.allCases {
            for target in ["Pacific/Chatham", nil] as [ZoneID?] {
                let lines = EnvironmentCheck.assess(facts, target: target, language: language)
                let outputs = [EnvironmentCheck.render(lines, version: "0.2.1", os: facts.os, language: language),
                               EnvironmentCheck.json(lines, version: "0.2.1", os: facts.os)]
                for output in outputs {
                    for word in forbidden { XCTAssertFalse(output.contains(word), "\(word) in:\n\(output)") }
                    // Nothing that looks like an IPv4 address (the OS build has no dots in it).
                    XCTAssertNil(output.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression), output)
                    XCTAssertNil(output.range(of: #"[0-9a-fA-F]{1,4}:[0-9a-fA-F]{0,4}:"#, options: .regularExpression), output)
                }
            }
        }
        // The window's page says the same conclusions and nothing more.
        var input = try XCTUnwrap(WindowSamples.sample("environmentFound")).input
        input.environment = .finished(facts)
        input.helper?.acceptedZone = "Pacific/Chatham"
        var ui = WindowUIState()
        ui.page = .check
        let page = WindowModel.build(input, ui: ui)
        let section = try XCTUnwrap(page.sections.first { $0.id == "check.env" })
        let shown = WindowContent(page: .check, navigation: [], heading: "", sections: [section]).render().joined(separator: "\n")
        for word in forbidden { XCTAssertFalse(shown.contains(word), "\(word) in:\n\(shown)") }
    }

    // MARK: Reading the raw material

    func testInterfaceNamesTellTheKindOfInterface() {
        for name in ["utun0", "utun12", "ipsec0", "tun3", "tap1", "wg0"] {
            XCTAssertEqual(EnvironmentParse.path(ofInterface: name), .tunnel, name)
        }
        // ppp is the built-in L2TP VPN, but also a PPPoE uplink the Mac dials itself: not a tunnel by its name.
        XCTAssertEqual(EnvironmentParse.path(ofInterface: "ppp0"), .unknown)
        for name in ["en0", "en12", "bridge0", "bridge100"] {
            XCTAssertEqual(EnvironmentParse.path(ofInterface: name), .physical, name)
        }
        XCTAssertEqual(EnvironmentParse.path(ofInterface: "lo0"), .local)
        for name in ["awdl0", "llw0", "anpi0", "gif0", "stf0", "utunX", "enx", "vmenet0", "", "en", "utun"] {
            XCTAssertEqual(EnvironmentParse.path(ofInterface: name), .unknown, name)
        }
        XCTAssertEqual(EnvironmentParse.path(ofInterface: nil), .unknown)
    }

    func testAddressesOnThisMacInTheFakeRangeAndOnTheInternet() {
        for host in ["127.0.0.1", "127.1.2.3", "::1", "localhost", "LOCALHOST"] {
            XCTAssertTrue(EnvironmentParse.isLoopback(host), host)
        }
        for host in ["192.168.1.1", "::2", "proxy.local", "128.0.0.1", ""] {
            XCTAssertFalse(EnvironmentParse.isLoopback(host), host)
        }
        for address in ["198.18.0.2", "198.19.255.255", "198.18.0.1"] {
            XCTAssertTrue(EnvironmentParse.isFakeIP(address), address)
        }
        for address in ["198.17.255.255", "198.20.0.1", "10.0.0.1", "2001:db8::1", "x"] {
            XCTAssertFalse(EnvironmentParse.isFakeIP(address), address)
        }
        for address in ["192.168.1.5", "10.0.0.2", "100.64.1.1", "198.18.0.1"] {
            XCTAssertTrue(EnvironmentParse.isRoutableIPv4(address), address)
        }
        for address in ["127.0.0.1", "169.254.3.4", "0.0.0.0", "fe80::1", "2001:db8::1", "x"] {
            XCTAssertFalse(EnvironmentParse.isRoutableIPv4(address), address)
        }
        for address in ["fe80::1", "febf::1", "169.254.10.20"] {
            XCTAssertTrue(EnvironmentParse.isLinkLocal(address), address)
        }
        for address in ["fec0::1", "2001:db8::1", "169.253.0.1", "192.168.1.1", "10.0.0.1", "x"] {
            XCTAssertFalse(EnvironmentParse.isLinkLocal(address), address)
        }
        for address in ["2408:8000::1", "2001:db8::1", "3fff:ffff::1", "2a00:1450:4001::200e"] {
            XCTAssertTrue(EnvironmentParse.isGlobalIPv6(address), address)
        }
        for address in ["fe80::1", "fd00::1", "fc00::5", "::1", "4000::1", "ff02::1", "198.18.0.1", ""] {
            XCTAssertFalse(EnvironmentParse.isGlobalIPv6(address), address)
        }
    }

    func testTheSystemProxyIsReadFromItsEnabledEntries() {
        typealias Entry = EnvironmentParse.ProxyEntry
        func proxy(_ entries: [Entry], automatic: Bool = false, open ports: Set<Int> = []) -> (EnvironmentFacts.Proxy, [Entry]) {
            var asked: [Entry] = []
            let found = EnvironmentParse.proxy(entries: entries, automatic: automatic) { entry in
                asked.append(entry)
                return ports.contains(entry.port)
            }
            return (found, asked)
        }
        XCTAssertEqual(proxy([]).0, .none)
        XCTAssertEqual(proxy([Entry(host: " ", port: 7890)]).0, .none)
        XCTAssertEqual(proxy([Entry(host: "127.0.0.1", port: 7890)], automatic: true, open: [7890]).0, .automatic,
                       "auto-configuration decides on its own")
        XCTAssertEqual(proxy([Entry(host: "127.0.0.1", port: 7890), Entry(host: " localhost", port: 7891)], open: [7890, 7891]).0,
                       .local(listening: true))
        XCTAssertEqual(proxy([Entry(host: "127.0.0.1", port: 7890), Entry(host: "::1", port: 7891)], open: [7890]).0,
                       .local(listening: false))
        let remote = proxy([Entry(host: "127.0.0.1", port: 7890), Entry(host: "192.168.1.2", port: 8080)], open: [7890])
        XCTAssertEqual(remote.0, .remote)
        XCTAssertEqual(remote.1, [], "nothing is looked at for a proxy on another machine")
        XCTAssertEqual(proxy([Entry(host: "proxy.example", port: 3128)]).0, .remote)
    }

    func testAnEmptyAnswerFromNetstatIsNotASocketList() {
        XCTAssertTrue(EnvironmentParse.isSocketList("Active Internet connections (including servers)\nProto Recv-Q Send-Q  Local Address\n"))
        XCTAssertFalse(EnvironmentParse.isSocketList(""), "macOS 27.0.1 printed nothing at all")
        XCTAssertFalse(EnvironmentParse.isSocketList("netstat: sysctl: net.inet.tcp.pcblist_n: Operation not permitted\n"))
    }

    func testListeningPortsAreThoseThatTakeConnectionsFromThisMac() {
        let netstat = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
        tcp4       0      0  127.0.0.1.7890         *.*                    LISTEN
        tcp46      0      0  *.7891                 *.*                    LISTEN
        tcp6       0      0  ::1.7892               *.*                    LISTEN
        tcp4       0      0  192.168.1.5.7893       *.*                    LISTEN
        tcp4       0      0  127.0.0.1.7894         127.0.0.1.50123        ESTABLISHED
        tcp4       0      0  10.0.0.2.51000         203.0.113.9.443        ESTABLISHED
        udp4       0      0  *.5353                 *.*
        garbage
        """
        XCTAssertEqual(EnvironmentParse.listeningPorts(netstat: netstat), [7890, 7891, 7892])
        XCTAssertEqual(EnvironmentParse.listeningPorts(netstat: ""), [])
    }

    func testTheZoneOfAStoredCityIsFoundWhereverItSits() {
        XCTAssertEqual(EnvironmentParse.cityZone(selectedCity: ["TimeZoneName": "Asia/Tokyo", "Name": "Tokyo", "Latitude": 35.68]),
                       "Asia/Tokyo")
        XCTAssertNil(EnvironmentParse.cityZone(selectedCity: ["Name": "Tokyo"]))
        XCTAssertNil(EnvironmentParse.cityZone(selectedCity: ["TimeZoneName": "Tokyo"]))
        XCTAssertNil(EnvironmentParse.cityZone(selectedCity: ["TimeZoneName": 7]))
        XCTAssertEqual(EnvironmentParse.cityZone(lastSelectedCity: ["35.6895", "139.6917", "0", "Asia/Tokyo", "JP", "Tokyo", "Japan"]),
                       "Asia/Tokyo")
        XCTAssertEqual(EnvironmentParse.cityZone(lastSelectedCity: [NSNumber(value: -24.78), "America/Argentina/Salta", "AR"]),
                       "America/Argentina/Salta")
        XCTAssertNil(EnvironmentParse.cityZone(lastSelectedCity: ["35.6895", "JP", "Tokyo"]))
        XCTAssertNil(EnvironmentParse.cityZone(lastSelectedCity: []))
        for zone in ["Etc/GMT+8", "America/Port-au-Prince", "America/North_Dakota/New_Salem", "UTC", "Europe/Kyiv"] {
            XCTAssertTrue(EnvironmentParse.looksLikeZone(zone), zone)
        }
        for text in ["Tokyo", "JP", "+35.6895", "asia/tokyo", "Asia/", "/Tokyo", "Asia//Tokyo", "Asia/Tok yo"] {
            XCTAssertFalse(EnvironmentParse.looksLikeZone(text), text)
        }
    }

    func testAComputerNameWithSomebodysNameInItIsNoticed() {
        func personal(_ name: String, user: String = "anna", full: String = "Anna Smith") -> Bool {
            EnvironmentParse.nameLooksPersonal(name, userName: user, fullName: full)
        }
        XCTAssertTrue(personal("Anna's MacBook Pro"))
        XCTAssertTrue(personal("Anna’s MacBook Air", user: "x", full: ""))
        XCTAssertTrue(personal("张三的MacBook Pro", user: "zs", full: "张三"))
        XCTAssertTrue(personal("张三-Mac", user: "zs", full: "张三"))
        XCTAssertTrue(personal("Annas-MacBook-Pro"), "what the local host name makes of the first")
        XCTAssertTrue(personal("smith-mbp"))
        XCTAssertTrue(personal("annasmith-mini"))
        XCTAssertFalse(personal("MacBook Pro"))
        XCTAssertFalse(personal("MacBook-Pro.local"))
        XCTAssertFalse(personal("Mac mini", user: "li", full: "Li Wei"), "short pieces are not looked for")
        XCTAssertFalse(personal("MacBook Pro", user: "mac", full: "Mac"), "words of the default names do not count")
        XCTAssertFalse(personal("Studio", user: "admin", full: ""))
        XCTAssertFalse(personal("", user: "anna", full: "Anna Smith"))
    }
}

/// The lock of 0.3.0 and the report must never disagree about the network: over every
/// combination of the facts that decide it, a condition holds exactly when the report's VPN,
/// IPv6 or DNS line is not fine.
final class LeakConditionTests: XCTestCase {
    func testTheConditionsAndTheReportAgreeOnEveryCombination() {
        typealias Path = EnvironmentFacts.Path
        let paths: [Path] = [.tunnel, .physical, .local, .none, .unknown]
        let proxies: [EnvironmentFacts.Proxy] = [.none, .local(listening: true), .local(listening: false), .remote, .automatic]
        let dnsSets: [[Path]] = [[], [.tunnel], [.physical], [.tunnel, .physical], [.local], [.none], [.unknown], [.tunnel, .none]]
        var combinations = 0
        for ipv4 in paths {
            for ipv6 in paths {
                for proxy in proxies {
                    for dns in dnsSets {
                        for bound in [false, true] {
                            let facts = EnvironmentFacts(proxy: proxy, ipv4: ipv4, ipv6: ipv6, dns: dns, dnsBound: bound)
                            let lines = EnvironmentCheck.assess(facts, target: nil, language: .en)
                            func fine(_ id: String) -> Bool {
                                guard let line = lines.first(where: { $0.id == id }) else { return false }
                                return line.verdict == .good || line.verdict == .info
                            }
                            let conditions = EnvironmentCheck.conditions(facts)
                            let network: Set<LeakCondition> = [.noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown]
                            XCTAssertEqual(conditions.isDisjoint(with: network), fine("vpn"), "vpn: \(facts)")
                            // Offline is said as a note, and is a condition of its own (nothing can be checked then).
                            XCTAssertEqual(conditions.contains(.offline),
                                           lines.first { $0.id == "vpn" }?.text == Strings.text(.envVPNOffline, .en), "offline: \(facts)")
                            XCTAssertEqual(!conditions.contains(.ipv6OutsideTunnel) && !conditions.contains(.ipv6Unknown), fine("ipv6"),
                                           "ipv6: \(facts)")
                            XCTAssertEqual(!conditions.contains(.dnsOutsideTunnel) && !conditions.contains(.dnsUnknown), fine("dns"),
                                           "dns: \(facts)")
                            combinations += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(combinations, 5 * 5 * 5 * 8 * 2)
    }

    func testAMacThatSendsEverythingIntoTheTunnelHasNoCondition() {
        XCTAssertEqual(EnvironmentCheck.conditions(WindowSamples.environmentClean), [])
        XCTAssertEqual(EnvironmentCheck.conditions(WindowSamples.environmentFound), [.ipv6OutsideTunnel, .dnsOutsideTunnel])
        XCTAssertEqual(EnvironmentCheck.conditions(EnvironmentFacts(proxy: .none, ipv4: .none, ipv6: .none, dns: [.none])), [.offline])
    }
}
