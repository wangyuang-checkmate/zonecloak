import Foundation

// The environment check: what this Mac shows to other apps, judged around the VPN.
//
// The macOS layer collects `EnvironmentFacts` without sending anything out of this Mac: settings
// it can read, the list of listening sockets (or, where the system gives none, a connection on the
// loopback interface), and route lookups that only consult the routing table.
// The facts hold names (the system zone, the zone a stored city belongs to) and stay in memory.
// What leaves this file (the window, the command line, the copied report) is the assessment: one
// line per item saying what is the case and what to do about it, never a zone name, a city, a
// computer name or an address. Those are the very things the check is about keeping from other
// apps, and a report is made to be pasted somewhere else.

/// What the environment check looked at.
public struct EnvironmentFacts: Equatable, Sendable {
    /// Which kind of interface traffic to a destination would leave through, from a route lookup.
    public enum Path: String, Equatable, Sendable {
        /// A tunnel interface (utun, ipsec, ppp…): the VPN carries it.
        case tunnel
        /// Wi-Fi, Ethernet and the like: it leaves outside any VPN.
        case physical
        /// The loopback interface: a program on this Mac answers.
        case local
        /// There is no route: nothing of this kind leaves at all.
        case none
        /// An interface of another kind, or one that could not be told.
        case unknown
    }

    /// The proxy the system settings name for web traffic.
    public enum Proxy: Equatable, Sendable {
        case none
        /// A proxy on this Mac (a client in system-proxy mode). `listening`: something accepts
        /// connections on every port the settings name.
        case local(listening: Bool)
        /// A proxy on another machine.
        case remote
        /// Proxy auto-configuration: where traffic goes is decided address by address.
        case automatic
    }

    /// The macOS version and build, for the report's first line.
    public var os: String
    public var sip: SIPState
    /// The system zone as /etc/localtime names it; `nil` when the link is not in the standard form.
    public var systemZone: ZoneID?
    /// The zones the stored "selected city" entries of the system belong to, one per entry that
    /// exists. `nil` for an entry whose zone cannot be read.
    public var storedCityZones: [ZoneID?]
    /// `nil` when it could not be read.
    public var locationServices: Bool?
    /// `nil` when it could not be read: macOS keeps this switch in an undocumented place.
    public var automaticZone: Bool?
    /// `automaticZone` comes from where current systems keep the switch. When it does not, it is
    /// an older record, which is not taken for the setting (on the runners it said "on" while the
    /// switch was off).
    public var automaticZoneConfirmed: Bool
    public var proxy: Proxy
    public var ipv4: Path
    public var ipv6: Path
    /// One entry per DNS server the system uses: the interface queries to it leave through.
    public var dns: [Path]
    /// The system binds its DNS queries to one interface (it does so for servers the network
    /// handed out, not for servers set by hand), so they leave there whatever the routes say.
    public var dnsBound: Bool
    /// A DNS server lies in 198.18.0.0/15, the range proxy clients use for made-up answers.
    public var fakeIPDNS: Bool
    /// An interface that is not a tunnel (Wi-Fi, Ethernet, a PPPoE uplink…) has a global IPv6
    /// address, whose prefix names the provider. Any app can read it without going online.
    public var globalIPv6OutsideTunnel: Bool
    /// An interface that is not a tunnel has an IPv4 address that is not link-local. Without one
    /// the network is IPv6-only, whatever IPv4 routes a TUN adds: turning IPv6 off there cuts
    /// the Mac (and the VPN client's own way to its server) off.
    public var uplinkHasIPv4: Bool
    /// The computer's names (the one in Sharing, the local host name) look like they carry a
    /// person's name. `nil` when they could not be read.
    public var computerNameLooksPersonal: Bool?

    // Where the Mac really is (0.4.4): what an ordinary app of the user can read that points at
    // the real country. Each is `nil` when it could not be read here, and its line is left out.
    // Like the zone names above, the codes stay in memory: what leaves is the comparison.

    /// The country code the Wi‑Fi radio took from the networks around it (802.11d); "" when Wi‑Fi
    /// is off or there is no Wi‑Fi.
    public var wifiCountryCode: String?
    /// The region the Mac was made for, as the I/O registry's "region-info" names it ("LL/A").
    public var deviceRegion: String?
    /// Any app can read the router's hardware address (the ARP entry of the default gateway).
    public var routerMACReadable: Bool?
    /// The local network handed the Mac DNS servers or a search domain (DHCP), which any app can read.
    public var dhcpNamesISP: Bool?
    /// How many Wi‑Fi networks the Mac has saved that apps can read the names of.
    public var savedWiFiNetworks: Int?
    /// How many saved networks' names an app of the user's read (0.4.5: CoreWLAN's profiles with
    /// an SSID, and `networksetup -listpreferredwirelessnetworks`), the larger of the two; 0 when
    /// the names were hidden and only how many could be seen. Never a name.
    public var savedWiFiNamesReadable: Int?

    // 0.4.5 (workstream B): what the local network shows, judged. Each `nil` when not read; the
    // values they were drawn from stay where they were read.
    /// What the physical networks' DHCP handed out, judged (`LocalNetwork.exposure`).
    public var dhcpExposure: DHCPExposure?
    /// The helper keeps the network's lease by hand (`FixID.localNetworkDetailsHidden` applied).
    public var localDetailsHidden: Bool?
    /// With the lease kept by hand, DNS still goes to the servers the network handed out (the
    /// router did not answer DNS): the line says so.
    public var pinnedDNSFromNetwork: Bool?
    /// The current Wi‑Fi network sees the interface's hardware address (no private address).
    /// `nil` without Wi‑Fi or not joined.
    public var wifiHardwareAddress: Bool?
    /// The router answered the helper's NAT-PMP request for the public address (`HelperStatus.routerAnswers`).
    public var routerAnswersPublicAddress: Bool?
    /// The helper blocks such requests (`FixID.routerAddressQueriesBlocked` applied).
    public var routerQueriesBlocked: Bool?
    /// The country macOS worked out for where the Mac is (countryd's cache, from Location Services
    /// and the Wi‑Fi networks nearby; 0.4.5): two letters as any app reads them, "" when the cache
    /// names none, `nil` when it cannot be read. Compared with the VPN location only, never shown.
    public var estimatedCountry: String?

    // 0.4.6 (workstream B): each `nil` when not read, and its line is then left out.
    /// A router advertisement (an IPv6 default router with a lifetime above 0, or advertised DNS)
    /// holds for a physical service whose IPv6 is on (spec §2.3): with it, the advertised DNS
    /// server and search domain are readable by any app, and the IPv6 fix applies
    /// (`FixPlan.ipv6Decision`'s `raPresent`). `false`: none seen.
    public var ipv6RouterAdvertised: Bool?
    /// The helper's IPv6 fix is applied (`FixID.ipv6OffOnPhysical`, from its status; `addHelper`).
    public var ipv6OffApplied: Bool?
    /// A Wi‑Fi interface is on. macOS sends its captive probe around the VPN only on Wi‑Fi (0.4.6
    /// spike Q1: on Ethernet captiveagent did nothing), so its line is shown only then.
    public var wifiOn: Bool?
    /// How many of the network locations' names, the VPN configurations' names and the automatic
    /// proxy configuration's host look like a place or a person (`NameLooks`, spike Q10). A count
    /// only: the names stay where they were read.
    public var namesPlaceOrPerson: Int?
    /// How many printers any app can list (spike Q11), and how many of them have a name, a
    /// location or a description that looks like a place or a person (`NameLooks`).
    public var printers: Int?
    public var printersPlaceOrPerson: Int?
    /// How many root certificates in the admin and user trust settings are not in the system's
    /// (spike Q12): the user, or someone, added them.
    public var userAddedRoots: Int?
    /// A process of the user's could browse Bonjour without being asked (spike Q13).
    public var bonjourBrowsable: Bool?
    /// The country Chrome remembers (`BrowserPrefs.rememberedCountry`) and Firefox's search region
    /// (`BrowserPrefs.firefoxSearchRegion`): two letters as read, in memory only, compared with
    /// the VPN location's country like the Wi‑Fi country; never shown, logged or sent.
    public var chromeCountry: String?
    public var firefoxSearchRegion: String?

    public init(os: String = "", sip: SIPState = .unknown, systemZone: ZoneID? = nil, storedCityZones: [ZoneID?] = [],
                locationServices: Bool? = nil, automaticZone: Bool? = nil, automaticZoneConfirmed: Bool = false, proxy: Proxy = .none,
                ipv4: Path = .unknown, ipv6: Path = .unknown, dns: [Path] = [], dnsBound: Bool = false, fakeIPDNS: Bool = false,
                globalIPv6OutsideTunnel: Bool = false, uplinkHasIPv4: Bool = true, computerNameLooksPersonal: Bool? = nil,
                wifiCountryCode: String? = nil, deviceRegion: String? = nil,
                routerMACReadable: Bool? = nil, dhcpNamesISP: Bool? = nil, savedWiFiNetworks: Int? = nil,
                savedWiFiNamesReadable: Int? = nil) {
        self.os = os
        self.sip = sip
        self.systemZone = systemZone
        self.storedCityZones = storedCityZones
        self.locationServices = locationServices
        self.automaticZone = automaticZone
        self.automaticZoneConfirmed = automaticZoneConfirmed
        self.proxy = proxy
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.dns = dns
        self.dnsBound = dnsBound
        self.fakeIPDNS = fakeIPDNS
        self.globalIPv6OutsideTunnel = globalIPv6OutsideTunnel
        self.uplinkHasIPv4 = uplinkHasIPv4
        self.computerNameLooksPersonal = computerNameLooksPersonal
        self.wifiCountryCode = wifiCountryCode
        self.deviceRegion = deviceRegion
        self.routerMACReadable = routerMACReadable
        self.dhcpNamesISP = dhcpNamesISP
        self.savedWiFiNetworks = savedWiFiNetworks
        self.savedWiFiNamesReadable = savedWiFiNamesReadable
    }
}

public enum EnvironmentVerdict: String, Codable, Sendable, CaseIterable {
    /// Nothing to do.
    case good
    /// Worth knowing; not a leak in itself.
    case info
    /// Something other apps can see, or that cannot be judged from here.
    case attention
    /// Other apps can learn the real location, or protection does not work as intended.
    case problem
}

/// One conclusion of the environment check: what is the case and, where something can be done,
/// what to do.
public struct EnvironmentLine: Equatable, Codable, Sendable {
    /// Stable: the window's control identifiers and the tests use it.
    public var id: String
    public var verdict: EnvironmentVerdict
    public var text: String
    public var advice: String?
    /// A short title for the window's Privacy Check (0.4.3): "IPv6 bypasses the VPN". Not part
    /// of the report or of its JSON, which keep the full text.
    public var title: String?

    public init(id: String, verdict: EnvironmentVerdict, text: String, advice: String? = nil, title: String? = nil) {
        self.id = id
        self.verdict = verdict
        self.text = text
        self.advice = advice
        self.title = title
    }

    private enum CodingKeys: String, CodingKey {
        case id, verdict, text, advice
    }
}

/// The environment check as the window shows it: not run in this session, under way, or what it found.
public enum EnvironmentState: Equatable, Sendable {
    case never
    case running
    /// The facts stay in memory (they hold names); the window turns them into conclusions,
    /// against the zone that is the target when it shows them (it may have changed since).
    case finished(EnvironmentFacts)
    case failed(String)
}

public enum EnvironmentCheck {
    /// The items, in the order they are shown: what decides whether other apps see the real
    /// address first, then the zone, then what the system keeps about the place, then (0.4.4)
    /// what else points at where the Mac really is (`placeIDs`). An item whose reading could not
    /// be taken is left out; the others keep this order.
    public static let ids = ["vpn", "ipv6", "ipv6Address", "dns", "zone", "city", "location", "automaticZone", "computerName", "sip"]
        + placeIDs

    /// Where the Mac really is (0.4.4): none of them is a `LeakCondition`, and none pauses an app.
    /// The window shows them as a group of their own; Find My, which is advice, is always last.
    public static let placeIDs = ["wifiCountry", "estimatedCountry", "deviceRegion", "routerMAC", "dhcp", "savedWiFi", "findMy"]
        .flatMap { $0 == "findMy" ? EnvironmentCheck.lanIDs + EnvironmentCheck.names046IDs + [$0] : [$0] }
    /// 0.4.5 (workstream B): the Wi‑Fi address and the router's answer, before Find My.
    public static let lanIDs = ["wifiAddress", "routerPublic"]

    /// The conclusions. `target` is the zone the user wants apps to see (ZoneCloak's zone), `nil`
    /// while none is chosen. `exitCountry` is the VPN location's country as the agent confirmed it
    /// (two letters); without one, what points at another country cannot be judged a difference.
    /// `regionFix` is where the region fix stands (0.4.5, `FixID.deviceRegionFollowsExit`).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func assess(_ facts: EnvironmentFacts, target: ZoneID?, exitCountry: String? = nil, regionFix: FixStatus? = nil,
                              language: Language) -> [EnvironmentLine] {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        func line(_ id: String, _ verdict: EnvironmentVerdict, _ text: StringKey, _ advice: StringKey? = nil) -> EnvironmentLine {
            EnvironmentLine(id: id, verdict: verdict, text: t(text), advice: advice.map(t), title: titleKey(text).map(t))
        }
        var lines: [EnvironmentLine] = []

        // Does the VPN carry the traffic? Judged from where traffic to the internet goes (over
        // IPv4, or over IPv6 on a network that has no IPv4 at all) and from the proxy the system
        // names. With a tunnel, the system proxy changes nothing that matters here: what follows
        // it ends up in the same client, through the tunnel.
        let primary = facts.ipv4 == .none ? facts.ipv6 : facts.ipv4
        // Whether the network itself has IPv4: a TUN's IPv4 routes do not say so.
        let ipv4Works = facts.ipv4 != .none && facts.uplinkHasIPv4
        switch (primary, facts.proxy) {
        case (.tunnel, _):
            lines.append(line("vpn", .good, .envVPNTunnel))
        case (_, .local(listening: false)):
            lines.append(line("vpn", .problem, .envVPNProxyNotListening, .envAdviceProxyNotListening))
        case (.none, _):
            lines.append(line("vpn", .info, .envVPNOffline))
        case (.physical, .none):
            lines.append(line("vpn", .problem, .envVPNNone, .envAdviceUseTUN))
        case (.unknown, .none), (.local, .none):
            lines.append(line("vpn", .attention, .envVPNUnknown))
        case (_, .local(listening: true)):
            lines.append(line("vpn", .problem, .envVPNProxyOnly, .envAdviceUseTUN))
        case (_, .remote):
            lines.append(line("vpn", .problem, .envVPNProxyRemote, .envAdviceUseTUN))
        case (_, .automatic):
            lines.append(line("vpn", .attention, .envVPNAutomaticProxy, .envAdviceUseTUN))
        }

        // Turning IPv6 off is only advice where IPv4 works: on an IPv6-only network it would cut
        // the Mac off.
        switch facts.ipv6 {
        case .none: lines.append(line("ipv6", .good, .envIPv6None))
        case .tunnel: lines.append(line("ipv6", .good, .envIPv6Tunnel))
        case .physical:
            lines.append(line("ipv6", .problem, .envIPv6Physical, ipv4Works ? .envAdviceIPv6LinkLocal : .envAdviceIPv6Tunnel))
        case .local, .unknown: lines.append(line("ipv6", .attention, .envIPv6Unknown))
        }

        lines.append(facts.globalIPv6OutsideTunnel
            ? line("ipv6Address", .problem, .envIPv6AddressPresent, ipv4Works ? .envAdviceIPv6LinkLocal : .envAdviceIPv6OnlyNetwork)
            : line("ipv6Address", .good, .envIPv6AddressAbsent))

        if facts.dns.contains(.physical) {
            // Without a tunnel there is nothing for DNS to go through yet. With one, queries that
            // the system binds to Wi-Fi go around it whatever the routes say.
            let text: StringKey = facts.dnsBound && primary == .tunnel ? .envDNSBound : .envDNSPhysical
            lines.append(line("dns", .problem, text, primary == .tunnel ? .envAdviceDNS : .envAdviceUseTUN))
        } else if facts.dns.isEmpty || facts.dns.contains(.unknown) || (facts.dns.contains(.none) && primary != .none) {
            // A server without a way to it while the Mac is online is one nothing can be said about.
            lines.append(line("dns", .attention, .envDNSUnknown))
        } else if facts.dns.contains(.local) {
            lines.append(line("dns", .attention, .envDNSLocal, .envAdviceDNSLocal))
        } else if facts.dns.allSatisfy({ $0 == .none }) {
            lines.append(line("dns", .info, .envDNSNoRoute))
        } else {
            // Every server is reached through the tunnel.
            lines.append(facts.fakeIPDNS ? line("dns", .good, .envDNSFakeIP) : line("dns", .good, .envDNSTunnel))
        }

        if let system = facts.systemZone {
            if let target = target {
                lines.append(Planner.same(system, target)
                    ? line("zone", .good, .envZoneIsTarget)
                    : line("zone", .attention, .envZoneNotTarget, .envAdviceSetSystemZone))
            } else {
                lines.append(line("zone", .info, .envZoneNoTarget, .envAdviceChooseZone))
            }
        } else {
            lines.append(line("zone", .attention, .envZoneLinkUnusual, .envAdviceSetSystemZone))
        }

        // The stored city is compared with the zone apps are meant to see: the target once one is
        // chosen (an app started by ZoneCloak gets it, and can read the city all the same),
        // otherwise the system zone. Finding no entry proves little: the places it is looked
        // for are those macOS has used so far.
        let meant = target ?? facts.systemZone
        if facts.storedCityZones.isEmpty {
            lines.append(line("city", .info, .envCityNone))
        } else if facts.storedCityZones.contains(where: { zone in
            guard let zone = zone, let meant = meant else { return false }
            return !Planner.same(zone, meant)
        }) {
            lines.append(line("city", .problem, .envCityOther, .envAdviceCity))
        } else if facts.storedCityZones.contains(where: { $0 == nil }) || meant == nil {
            // Current systems keep the place as an Apple Maps identifier, which cannot be read
            // here: this line cannot become fine, and the advice says so.
            lines.append(line("city", .attention, .envCityUnreadable, .envAdviceCityUnreadable))
        } else {
            lines.append(line("city", .good, .envCitySame))
        }

        switch facts.locationServices {
        case true?: lines.append(line("location", .attention, .envLocationOn, .envAdviceLocation))
        case false?: lines.append(line("location", .good, .envLocationOff))
        case nil: lines.append(line("location", .attention, .envLocationUnknown, .envAdviceLocation))
        }

        // Without Location Services there is no location for the switch to act on.
        if facts.locationServices == false {
            lines.append(line("automaticZone", .good, .envAutomaticZoneMoot))
        } else {
            // Only the place current systems keep the switch counts. The older record is not
            // taken either way: on macOS 15, 26 and 27 it said "on" while the switch was off.
            switch (facts.automaticZone, facts.automaticZoneConfirmed) {
            case (true?, true):
                lines.append(line("automaticZone", .problem, .envAutomaticZoneOn, .envAdviceAutomaticZone))
            case (false?, true):
                lines.append(line("automaticZone", .good, .envAutomaticZoneOff))
            case (_?, false):
                lines.append(line("automaticZone", .attention, .envAutomaticZoneOldRecord, .envAdviceAutomaticZone))
            case (nil, _):
                lines.append(line("automaticZone", .attention, .envAutomaticZoneUnknown, .envAdviceAutomaticZone))
            }
        }

        switch facts.computerNameLooksPersonal {
        case true?: lines.append(line("computerName", .attention, .envComputerNamePersonal, .envAdviceComputerName))
        case false?: lines.append(line("computerName", .good, .envComputerNameGeneric))
        case nil: lines.append(line("computerName", .attention, .envComputerNameUnknown, .envAdviceComputerName))
        }

        switch facts.sip {
        case .enabled: lines.append(line("sip", .info, .envSIPOn))
        case .disabled: lines.append(line("sip", .info, .envSIPOff))
        case .unknown: lines.append(line("sip", .info, .envSIPUnknown))
        }
        lines += place(facts, exitCountry: exitCountry, regionFix: regionFix, language: language, line: line)
        return lines
    }

    /// The lines of where the Mac really is (0.4.4), compared with the VPN location's country.
    // swiftlint:disable:next cyclomatic_complexity
    private static func place(_ facts: EnvironmentFacts, exitCountry: String?, regionFix: FixStatus?, language: Language,
                              line: (String, EnvironmentVerdict, StringKey, StringKey?) -> EnvironmentLine) -> [EnvironmentLine] {
        var lines: [EnvironmentLine] = []
        let exit = FixPlan.countryCode(exitCountry)

        // Nearby networks announce a country (802.11d). Apple may go by it; nothing here changes it.
        if let raw = facts.wifiCountryCode {
            if raw.isEmpty {
                lines.append(line("wifiCountry", .good, .envWiFiCountryOff, nil))
            } else if let code = FixPlan.countryCode(raw) {
                if let exit = exit {
                    lines.append(code == exit ? line("wifiCountry", .good, .envWiFiCountrySame, nil)
                                              : line("wifiCountry", .attention, .envWiFiCountryOther, .envAdviceWiFiCountry))
                } else {
                    lines.append(line("wifiCountry", .info, .envWiFiCountryNoExit, .envAdviceWiFiCountry))
                }
            }
        }

        // The country macOS worked out (0.4.5, 0.4.5 spike P6: countryd's cache is 0444, any app
        // reads it). It goes by Location Services and the Wi‑Fi networks nearby, not by the VPN.
        if let raw = facts.estimatedCountry, let code = FixPlan.countryCode(raw) {
            if let exit = exit {
                lines.append(code == exit ? line("estimatedCountry", .good, .envEstimatedCountrySame, nil)
                                          : line("estimatedCountry", .attention, .envEstimatedCountryOther, .envAdviceEstimatedCountry))
            } else {
                lines.append(line("estimatedCountry", .info, .envEstimatedCountryNoExit, .envAdviceEstimatedCountry))
            }
        }

        // The region the Mac reports. Since 0.4.5 the region fix can make it the exit's; without it,
        // it is never more than worth knowing.
        let fixApplied = regionFix == .applied
        if let made = facts.deviceRegion.flatMap(EnvironmentParse.country(ofRegionInfo:)) {
            if let exit = exit {
                if made == exit {
                    lines.append(line("deviceRegion", .good, fixApplied ? .envDeviceRegionFollows : .envDeviceRegionSame, nil))
                } else if fixApplied, made == DeviceRegion.fallbackCountry, DeviceRegion.target(forCountry: exit)?.known == false {
                    // The exit's country has no region code: the helper set the fallback's.
                    lines.append(line("deviceRegion", .info, .envDeviceRegionFallback, nil))
                } else {
                    lines.append(line("deviceRegion", .info, .envDeviceRegionOther, .envAdviceDeviceRegion))
                }
            } else {
                lines.append(line("deviceRegion", .info, .envDeviceRegionNoExit, .envAdviceDeviceRegion))
            }
        }

        switch facts.routerMACReadable {
        case true?: lines.append(line("routerMAC", .info, .envRouterMACReadable, .envAdviceRouterMAC))
        case false?: lines.append(line("routerMAC", .good, .envRouterMACHidden, nil))
        case nil: break
        }
        if let judged = lanDHCP(facts, line: line) {
            lines.append(judged)
        } else {
            switch facts.dhcpNamesISP {
            case true?: lines.append(line("dhcp", .info, .envDHCPNamesNetwork, .envAdviceDHCP))
            case false?: lines.append(line("dhcp", .good, .envDHCPClean, nil))
            case nil: break
            }
        }
        // Saved networks: how many names an app can read (0.4.5), never which.
        if let names = facts.savedWiFiNamesReadable, names > 0 {
            lines.append(EnvironmentLine(id: "savedWiFi", verdict: .attention,
                                         text: Strings.count(.envSavedWiFiNames_one, .envSavedWiFiNames_other, names, language),
                                         advice: Strings.text(.envAdviceSavedWiFi, language),
                                         title: Strings.count(.ltSavedWiFiNames_one, .ltSavedWiFiNames_other, names, language)))
        } else if let saved = facts.savedWiFiNetworks {
            if saved <= 0 {
                lines.append(line("savedWiFi", .good, .envSavedWiFiNone, nil))
            } else if facts.savedWiFiNamesReadable == 0 {
                lines.append(line("savedWiFi", .info, .envSavedWiFiCountOnly, .envAdviceSavedWiFi))
            } else {
                lines.append(line("savedWiFi", .info, .envSavedWiFiSome, .envAdviceSavedWiFi))
            }
        }
        lines += lanLines(facts, line: line)
        lines += names046Lines(facts, exit: exit, language: language, line: line)
        // Advice that needs no reading: Find My may show where the iPhone is.
        lines.append(line("findMy", .info, .envFindMy, .envAdviceFindMy))
        return lines
    }

    /// The short title of a conclusion, by the key of its text (0.4.3).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func titleKey(_ text: StringKey) -> StringKey? {
        switch text {
        case .envVPNTunnel, .dvEnvTunnel: return .ltVPNTunnel
        case .envVPNProxyNotListening: return .ltVPNProxyNotListening
        case .envVPNOffline: return .ltVPNOffline
        case .envVPNNone: return .ltVPNNone
        case .envVPNUnknown: return .ltVPNUnknown
        case .envVPNProxyOnly: return .ltVPNProxyOnly
        case .envVPNProxyRemote: return .ltVPNProxyRemote
        case .envVPNAutomaticProxy: return .ltVPNAutomaticProxy
        case .envIPv6None: return .ltIPv6None
        case .envIPv6Tunnel: return .ltIPv6Tunnel
        case .envIPv6Physical: return .ltIPv6Physical
        case .envIPv6Unknown: return .ltIPv6Unknown
        case .envIPv6AddressPresent: return .ltIPv6AddressPresent
        case .envIPv6AddressAbsent: return .ltIPv6AddressAbsent
        case .envDNSBound: return .ltDNSBound
        case .envDNSPhysical: return .ltDNSPhysical
        case .envDNSUnknown: return .ltDNSUnknown
        case .envDNSLocal: return .ltDNSLocal
        case .envDNSNoRoute: return .ltDNSNoRoute
        case .envDNSFakeIP: return .ltDNSFakeIP
        case .envDNSTunnel, .dvEnvDNSOwned: return .ltDNSTunnel
        case .envZoneIsTarget: return .ltZoneIsTarget
        case .envZoneNotTarget: return .ltZoneNotTarget
        case .envZoneNoTarget: return .ltZoneNoTarget
        case .envZoneLinkUnusual: return .ltZoneLinkUnusual
        case .envCityNone: return .ltCityNone
        case .envCityOther: return .ltCityOther
        case .envCityUnreadable: return .ltCityUnreadable
        case .envCitySame: return .ltCitySame
        case .envLocationOn: return .ltLocationOn
        case .envLocationOff: return .ltLocationOff
        case .envLocationUnknown: return .ltLocationUnknown
        case .envAutomaticZoneMoot: return .ltAutomaticZoneMoot
        case .envAutomaticZoneOn: return .ltAutomaticZoneOn
        case .envAutomaticZoneOff: return .ltAutomaticZoneOff
        case .envAutomaticZoneOldRecord: return .ltAutomaticZoneOldRecord
        case .envAutomaticZoneUnknown: return .ltAutomaticZoneUnknown
        case .envComputerNamePersonal: return .ltComputerNamePersonal
        case .envComputerNameGeneric: return .ltComputerNameGeneric
        case .envComputerNameUnknown: return .ltComputerNameUnknown
        case .envSIPOn: return .ltSIPOn
        case .envSIPOff: return .ltSIPOff
        case .envSIPUnknown: return .ltSIPUnknown
        default: return placeTitleKey(text)
        }
    }

    /// The short titles of the lines of where the Mac really is (0.4.4).
    // swiftlint:disable:next cyclomatic_complexity
    static func placeTitleKey(_ text: StringKey) -> StringKey? {
        switch text {
        case .envWiFiCountryOther: return .ltWiFiCountryOther
        case .envWiFiCountrySame: return .ltWiFiCountrySame
        case .envWiFiCountryOff: return .ltWiFiCountryOff
        case .envWiFiCountryNoExit: return .ltWiFiCountryNoExit
        case .envDeviceRegionOther: return .ltDeviceRegionOther
        case .envDeviceRegionSame: return .ltDeviceRegionSame
        case .envDeviceRegionNoExit: return .ltDeviceRegionNoExit
        case .envRouterMACReadable: return .ltRouterMACReadable
        case .envRouterMACHidden: return .ltRouterMACHidden
        case .envDHCPNamesNetwork: return .ltDHCPNamesNetwork
        case .envDHCPClean: return .ltDHCPClean
        case .envSavedWiFiSome: return .ltSavedWiFiSome
        case .envSavedWiFiNone: return .ltSavedWiFiNone
        case .envSavedWiFiCountOnly: return .ltSavedWiFiCountOnly
        case .envDeviceRegionFollows: return .ltDeviceRegionFollows
        case .envDeviceRegionFallback: return .ltDeviceRegionFallback
        case .envFindMy: return .ltFindMy
        default: return lanTitleKey(text)
        }
    }

    /// The word a verdict is written with in a text report.
    public static func word(_ verdict: EnvironmentVerdict, _ language: Language) -> String {
        switch verdict {
        case .good: return Strings.text(.envVerdictGood, language)
        case .info: return Strings.text(.envVerdictInfo, language)
        case .attention: return Strings.text(.envVerdictAttention, language)
        case .problem: return Strings.text(.envVerdictProblem, language)
        }
    }

    /// The report as text: what the window copies and the command line prints. Conclusions only.
    public static func render(_ lines: [EnvironmentLine], version: String, os: String, language: Language) -> String {
        var out = [Strings.text(.envReportTitle, language, ["version": version, "os": os]),
                   Strings.text(.envReportPrivacy, language)]
        for line in lines {
            out.append("[\(word(line.verdict, language))] \(line.text)")
            // The advice under its line, indented; a system path stays on a line of its own.
            if let advice = line.advice { out += advice.split(separator: "\n").map { "    " + $0 } }
        }
        return out.joined(separator: "\n")
    }

    /// The report for scripts: the same conclusions.
    public static func json(_ lines: [EnvironmentLine], version: String, os: String) -> String {
        struct Report: Encodable {
            let version: String
            let os: String
            let items: [EnvironmentLine]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let report = Report(version: version, os: os, items: lines)
        return (try? encoder.encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// The parts of reading the environment that do not need a Mac: turning what the system hands
/// over (interface names, proxy entries, the socket list, stored preferences) into facts.
public enum EnvironmentParse {
    /// One proxy entry of the system settings (web, secure web, SOCKS).
    public struct ProxyEntry: Equatable, Sendable {
        public var host: String
        public var port: Int

        public init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    /// What kind of interface a name stands for. macOS names tunnels utun (the VPN and proxy
    /// clients, Network Extension tunnels) and ipsec (the built-in IKEv2 and IPsec types); Wi-Fi
    /// and Ethernet are en, bridges (Thunderbolt) bridge. ppp is left unknown on purpose: it is
    /// the built-in L2TP VPN, but also a PPPoE uplink the Mac dials itself.
    public static func path(ofInterface name: String?) -> EnvironmentFacts.Path {
        guard let name = name, !name.isEmpty else { return .unknown }
        func starts(_ prefixes: [String]) -> Bool {
            prefixes.contains { prefix in
                let number = name.dropFirst(prefix.count)
                return name.hasPrefix(prefix) && !number.isEmpty && number.allSatisfy(\.isNumber)
            }
        }
        if starts(["utun", "ipsec", "tun", "tap", "wg"]) { return .tunnel }
        if starts(["en", "bridge"]) { return .physical }
        if starts(["lo"]) { return .local }
        return .unknown
    }

    /// Addresses on this Mac itself.
    public static func isLoopback(_ host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == "localhost" { return true }
        guard let address = IPAddress(host) else { return false }
        switch address.family {
        case .ipv4: return address.bytes.first == 127
        case .ipv6: return address.bytes == [UInt8](repeating: 0, count: 15) + [1]
        }
    }

    /// The range proxy clients answer DNS queries from in fake-IP mode (198.18.0.0/15).
    public static func isFakeIP(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv4 else { return false }
        return address.bytes[0] == 198 && (address.bytes[1] & 0xFE) == 18
    }

    /// A link-local address (169.254.0.0/16, fe80::/10). A route that would leave from one does
    /// not reach the internet: macOS keeps such routes through its own tunnel interfaces.
    public static func isLinkLocal(_ text: String) -> Bool {
        guard let address = IPAddress(text) else { return false }
        switch address.family {
        case .ipv4: return address.bytes[0] == 169 && address.bytes[1] == 254
        case .ipv6: return address.bytes[0] == 0xFE && (address.bytes[1] & 0xC0) == 0x80
        }
    }

    /// An IPv4 address an uplink can use: not loopback, not link-local, not unspecified.
    public static func isRoutableIPv4(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv4 else { return false }
        return address.bytes[0] != 127 && address.bytes[0] != 0 && !(address.bytes[0] == 169 && address.bytes[1] == 254)
    }

    /// A global unicast IPv6 address (2000::/3): one the provider hands out, routable on the internet.
    public static func isGlobalIPv6(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv6 else { return false }
        return (address.bytes[0] & 0xE0) == 0x20
    }

    /// The system proxy, from its enabled entries. `automatic`: auto-configuration (a script or
    /// discovery) is on, which decides on its own. `isListening` is only asked about entries on
    /// this Mac.
    public static func proxy(entries: [ProxyEntry], automatic: Bool, isListening: (ProxyEntry) -> Bool) -> EnvironmentFacts.Proxy {
        if automatic { return .automatic }
        let named = entries.map { ProxyEntry(host: $0.host.trimmingCharacters(in: .whitespaces), port: $0.port) }.filter { !$0.host.isEmpty }
        if named.isEmpty { return .none }
        guard named.allSatisfy({ isLoopback($0.host) }) else { return .remote }
        return .local(listening: named.allSatisfy(isListening))
    }

    /// The first resolver of `scutil --dns` (the one queries go to unless a domain says otherwise):
    /// its servers, and the interface its queries are bound to when there is one ("if_index :
    /// 7 (en0)"). Apple's configd binds the resolver to the interface of the service whose
    /// network handed the servers out, and not when they were set by hand. `nil` when the output
    /// has no such resolver.
    public static func defaultResolver(scutilDNS output: String) -> (servers: [String], boundInterface: String?)? {
        var servers: [String] = []
        var bound: String?
        var inside = false
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !inside {
                if line == "resolver #1" { inside = true }
                continue
            }
            if line.isEmpty || line.hasPrefix("resolver #") || line.hasPrefix("DNS configuration") { break }
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0].hasPrefix("nameserver[") {
                servers.append(parts[1])
            } else if parts[0] == "if_index" {
                // "7 (en0)"
                if let open = parts[1].firstIndex(of: "("), let close = parts[1].lastIndex(of: ")"), open < close {
                    let name = String(parts[1][parts[1].index(after: open)..<close])
                    if !name.isEmpty { bound = name }
                }
            }
        }
        return inside ? (servers, bound) : nil
    }

    /// Whether `netstat` printed a socket list at all (its header line). On macOS 27.0.1 it
    /// printed nothing, which must not be read as "nothing listens".
    public static func isSocketList(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("Proto ") }
    }

    /// The TCP ports something listens on for connections from this Mac, from the output of
    /// `netstat -an -p tcp`: sockets in LISTEN on the loopback address or on all addresses.
    /// A socket bound to one other address does not take connections to 127.0.0.1.
    public static func listeningPorts(netstat output: String) -> Set<Int> {
        var ports: Set<Int> = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 6, fields[0].hasPrefix("tcp"), fields.last == "LISTEN" else { continue }
            let local = fields[3]
            guard let dot = local.lastIndex(of: "."), let port = Int(local[local.index(after: dot)...]) else { continue }
            let host = String(local[..<dot])
            if host == "*" || isLoopback(host) { ports.insert(port) }
        }
        return ports
    }

    /// The zone of the dictionary macOS keeps as `com.apple.preferences.timezone.selected_city`.
    public static func cityZone(selectedCity: [String: Any]) -> ZoneID? {
        guard let name = selectedCity["TimeZoneName"] as? String, looksLikeZone(name) else { return nil }
        return name
    }

    /// The zone in the array macOS has kept as `com.apple.TimeZonePref.Last_Selected_City`:
    /// latitude, longitude, a number, the zone, the country code, the city and more. The
    /// position is not relied on: the first element that names a zone is taken.
    public static func cityZone(lastSelectedCity: [Any]) -> ZoneID? {
        for element in lastSelectedCity {
            if let text = element as? String, looksLikeZone(text) { return text }
        }
        return nil
    }

    /// "Region/City" or deeper ("America/Argentina/Salta"): what zone names look like, unlike
    /// coordinates, country codes and city names.
    static func looksLikeZone(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return text == "UTC" || text == "GMT" }
        return parts.allSatisfy { part in
            guard let first = part.first, first.isLetter, first.isUppercase else { return false }
            return part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "+" }
        }
    }

    /// The country the Mac was made for, from the I/O registry's "region-info" ("LL/A", "CH/A"):
    /// the code before the slash, through the table the region fix sets from
    /// (`DeviceRegion.regionCountries`, 0.4.5). `nil` for a code the table does not know.
    public static func country(ofRegionInfo raw: String) -> String? {
        DeviceRegion.country(ofRegion: raw)
    }

    /// Whether a computer name looks like it names a person: it has the possessive macOS puts
    /// in the default name ("Anna's MacBook Pro", "张三的 MacBook Air"), or one of its words
    /// begins with the account's short name, its full name or a word of the full name
    /// ("Annas-MacBook-Pro" is what becomes of the first as a local host name).
    public static func nameLooksPersonal(_ name: String, userName: String, fullName: String) -> Bool {
        let lowered = name.lowercased()
        if lowered.contains("'s") || lowered.contains("’s") || name.contains("的") { return true }
        func isCJK(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value >= 0x2E80 } }
        let tokens = lowered.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        var words = fullName.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "." }).map(String.init)
        words.append(fullName.lowercased().filter { !$0.isWhitespace })
        words.append(userName.lowercased())
        // Words of the default names, and account names that are not a person's.
        let generic: Set<String> = ["mac", "macbook", "imac", "pro", "air", "mini", "studio", "neo", "user", "admin", "home", "apple"]
        return words.contains { word in
            if isCJK(word) { return word.count >= 2 && lowered.contains(word) }
            // Short pieces ("li", "al") begin far too many ordinary words.
            return word.count >= 3 && !generic.contains(word) && tokens.contains { $0.hasPrefix(word) }
        }
    }
}

/// What about the network lets traffic or lookups leave outside the VPN, as a closed set: the
/// conditions 0.3.0's lock freezes protected apps on. The environment check's report says the
/// same things in words; a test keeps the two in agreement.
public enum LeakCondition: String, CaseIterable, Codable, Sendable {
    /// No route to the internet at all.
    case offline
    /// Traffic leaves over Wi-Fi or Ethernet and no proxy is set.
    case noTunnel
    /// Only a system proxy, no tunnel: whatever ignores it leaves directly.
    case proxyOnly
    /// The system proxy points at this Mac, where nothing listens (the client is gone).
    case proxyNotListening
    /// The system proxy is configured automatically: it decides connection by connection.
    case automaticProxy
    /// The interface traffic leaves through cannot be told.
    case routeUnknown
    /// IPv6 traffic leaves outside the tunnel.
    case ipv6OutsideTunnel
    /// The interface IPv6 traffic leaves through cannot be told.
    case ipv6Unknown
    /// A DNS server is reached outside the tunnel (by its route, or bound to Wi-Fi by the system).
    case dnsOutsideTunnel
    /// Where DNS queries go cannot be told (no servers read, an interface of unknown kind, a
    /// server with no way to it while the Mac is online, or a resolver on this Mac).
    case dnsUnknown
}

extension EnvironmentCheck {
    /// The conditions that hold, from the same facts the report is made of. An empty set means
    /// traffic, IPv6 and DNS all go into the tunnel as far as this Mac can tell.
    public static func conditions(_ facts: EnvironmentFacts) -> Set<LeakCondition> {
        var found: Set<LeakCondition> = []
        let primary = facts.ipv4 == .none ? facts.ipv6 : facts.ipv4
        switch (primary, facts.proxy) {
        case (.tunnel, _): break
        case (_, .local(listening: false)): found.insert(.proxyNotListening)
        case (.none, _): found.insert(.offline)
        case (.physical, .none): found.insert(.noTunnel)
        case (.unknown, .none), (.local, .none): found.insert(.routeUnknown)
        case (_, .local(listening: true)), (_, .remote): found.insert(.proxyOnly)
        case (_, .automatic): found.insert(.automaticProxy)
        }
        switch facts.ipv6 {
        case .physical: found.insert(.ipv6OutsideTunnel)
        case .local, .unknown: found.insert(.ipv6Unknown)
        case .none, .tunnel: break
        }
        if facts.dns.contains(.physical) {
            found.insert(.dnsOutsideTunnel)
        } else if facts.dns.isEmpty || facts.dns.contains(.unknown) || facts.dns.contains(.local)
                    || (facts.dns.contains(.none) && primary != .none) {
            found.insert(.dnsUnknown)
        }
        return found
    }
}
