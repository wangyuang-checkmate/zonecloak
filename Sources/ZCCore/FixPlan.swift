import Foundation

// The reversible privacy fixes of 0.3.0, as data.
//
// The helper (root) carries the fixes out; this file only decides. From what the helper read
// (`FixFacts`) and the fixes wanted, `FixPlan.plan` gives the steps: for each setting, the value
// found, which has to be on record before anything is changed (so that a helper that dies halfway
// can still undo what it did), and the value to set. Taking a fix back is three-way, as for the
// tool's other outside changes (`Manifest`): a setting is put back only while it still holds the
// helper's value. One that somebody changed since is theirs now: it is left as it is and reported.
//
// The facts are exactly what the fixes are about: the computer's name, the region format (whose
// region is the home country), the stored cities, manual IPv6 configurations. None of it may get
// into a log, so every type here describes itself without values, and shows nothing more to a
// mirror.

// Defined here so that this file builds on its own: module D (HelperPolicy) defines the same
// `FixID` for its messages; whoever puts the modules together keeps one.
/// The reversible fixes the helper can apply.
public enum FixID: String, CaseIterable, Codable, Sendable {
    /// Location Services off: apps cannot ask where the Mac is (Find My cannot either).
    case locationServicesOff
    /// "Set time zone automatically" off. No longer carried out (spec v2 §1): the switch needs
    /// Location Services, so it is moot once they are off, and its store (timed's) is the write
    /// whose effect with SIP on is least known. Kept so that records an earlier build wrote still
    /// read and can be taken back; a wish for it is answered with `FixBlockReason.retired`.
    case automaticZoneOff
    /// The stored "selected city" entries removed: any app can read them, with no permission.
    case cityKeysRemoved
    /// IPv6 off on Wi-Fi, Ethernet and the like: the provider's prefix and IPv6 traffic around
    /// the tunnel are gone with it.
    case ipv6OffOnPhysical
    /// A computer name that names the model, not the owner, and the host names that go with it.
    case genericComputerName
    /// The region format of the exit's country, in the user's own language.
    case regionFollowsExit
    /// ipconfig's verbose mode off: with it on, ipconfig stops hiding the name of the Wi-Fi
    /// network, which can tell where the Mac is.
    case ipconfigVerboseOff
    /// The physical services' DNS points at a server answered through the tunnel, only while the
    /// tunnel carries the default route and that server answers (0.4.4, `DNSFollow`): DNS queries
    /// no longer go to the provider. Opt-in (`HelperFixes.optInFixes`): never wanted by default,
    /// and on the wire only when wanted. Its steps come from `DNSFollow`, never from `FixPlan.plan`.
    case systemDNSFollowsVPN
    /// The region the Mac reports (I/O registry "region-info") is the accepted exit's, set by
    /// ZoneCloak's kernel extension (0.4.5, `DeviceRegion`). Opt-in, needs SIP off; on the wire
    /// only when wanted, and offered only to a helper that knows it (`HelperVersionGate`). Its
    /// steps come from `DeviceRegion.decide`, never from `FixPlan.plan`.
    case deviceRegionFollowsExit

    // 0.4.5, the local network (workstream B). Each is on the wire only when wanted
    // (`HelperFixes.onWireOnlyWhenWanted`) and sent only to a helper that knows it (`FixVersions`).

    /// The primary physical service's DHCP lease pinned as a manual configuration of the very same
    /// address, mask and router (`LeasePin`): DHCP's record (options 6, 15 and the rest) is no
    /// longer readable on this Mac. Opt-in: it can cut the Mac off where a network does not like it.
    case localNetworkDetailsHidden
    /// A pf anchor drops NAT-PMP, PCP and SSDP datagrams on the physical interfaces (`RouterBlock`):
    /// no app can ask the router for the public (provider's) address. On for a fresh install.
    case routerAddressQueriesBlocked
    /// The network time server is Apple's neutral one when it named a region (`TimeServer`). On for
    /// a fresh install.
    case neutralTimeServer

    // 0.4.6 (spec §2, §4). Each is opt-in (`HelperFixes.optInFixes`): never wanted by default, not
    // offered by the overview's to-do of an updated Mac, on the wire only when wanted and sent only
    // to a helper that knows it (`FixVersions.firstVersion` 0.4.6). None is planned by `FixPlan.plan`.

    /// While the tunnel carries the default route, the physical interfaces send only to the VPN
    /// node(s), DHCP and IPv6 neighbour discovery; everything else on them is dropped by a pf anchor
    /// of its own (`TunnelGuard`), revoked the moment the tunnel is gone. Opt-in: it cuts printing,
    /// casting and DNS on the local network while it stands.
    case tunnelOutsideBlocked
    /// Wi‑Fi off while protection is on, and only while a wired network carries the default route
    /// (`WiFiPower`): the Wi‑Fi country code the Mac picks up from nearby access points is the one
    /// thing about Wi‑Fi no setting hides. Opt-in: it takes Wi‑Fi away.
    case wifiOffWhileProtected
    /// The browsers' WebRTC policies (Chrome's `WebRtcIPHandling`, Firefox's enterprise policy)
    /// written as the user, through the helper (workstream B). Opt-in: the browser says it is
    /// managed, and some calls fall back to TCP or fail.
    case browserWebRTCPolicy
}

/// What the helper read of the settings the fixes change. `nil` is "could not be read", which is
/// never taken for any value: a setting whose original cannot be recorded is not changed.
public struct FixFacts: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// One stored "selected city" entry of the global preferences.
    public struct CityKey: Hashable, Codable, Sendable, CustomStringConvertible {
        /// The global preferences of every user, or of the user the helper serves.
        public enum Scope: String, Codable, Sendable, CaseIterable {
            case anyUser
            case currentUser
        }

        public var scope: Scope
        public var name: String

        public init(scope: Scope, name: String) {
            self.scope = scope
            self.name = name
        }

        /// The entries macOS 15, 26 and 27 were found to keep (the environment check reads the
        /// same): the dictionary, its encoded new form, and the older array with coordinates, zone
        /// and city, each in both scopes.
        public static let names = [
            "com.apple.preferences.timezone.selected_city",
            "com.apple.preferences.timezone.new.selected_city",
            "com.apple.TimeZonePref.Last_Selected_City",
        ]

        public static let known: [CityKey] = Scope.allCases.flatMap { scope in names.map { CityKey(scope: scope, name: $0) } }

        /// The name of the entry, which is the same on every Mac; never its value.
        public var description: String { "\(scope.rawValue) \(name)" }
    }

    /// How a network service gets IPv6.
    public enum IPv6Mode: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
        case off
        case automatic
        /// Link-local addresses only: no global address, no way to the internet.
        case linkLocal
        /// Set by hand (address, prefix, router) or another method, kept as the macOS layer
        /// wrote it down so that it can be put back exactly. It can hold an address.
        case other(String)

        public var description: String {
            switch self {
            case .off: return "off"
            case .automatic: return "automatic"
            case .linkLocal: return "link-local"
            case .other: return "other"
            }
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// One network service, as `networksetup` names it.
    public struct NetworkService: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        /// The service's name, which the user chose and may hold a person's name ("Anna's iPhone").
        public var name: String
        /// Wi-Fi, Ethernet, Thunderbolt Ethernet and the like: traffic that leaves through it
        /// leaves outside the VPN.
        public var physical: Bool
        /// `nil` when it could not be read.
        public var ipv6: IPv6Mode?
        /// Its DNS setting (0.4.4): servers set by hand, or none (the network's). `nil` when not
        /// read (the DNS fix neither wanted nor on record) or not readable.
        public var dns: DNSSetting?
        /// A router advertisement holds for it (0.4.6, spec §2.3): an IPv6 default router with a
        /// lifetime above 0, or advertised DNS (RDNSS, DNSSL), as `ipconfig getra <if>` or the
        /// service's IPv6 and DNS state show it; the macOS layer maps that to a switch. `nil` when
        /// not read or not readable, which is never taken for one: it applies nothing.
        public var ipv6RouterAdvertised: Bool?

        public init(name: String, physical: Bool, ipv6: IPv6Mode?, dns: DNSSetting? = nil, ipv6RouterAdvertised: Bool? = nil) {
            self.name = name
            self.physical = physical
            self.ipv6 = ipv6
            self.dns = dns
            self.ipv6RouterAdvertised = ipv6RouterAdvertised
        }

        public var description: String {
            "network service (\(physical ? "physical" : "not physical"), IPv6 \(ipv6?.description ?? "unreadable"))"
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// The computer's names, as System Settings and `scutil` know them.
    public struct Names: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        /// The name in Sharing, shown to the network, AirDrop and apps.
        public var computerName: String
        /// The Bonjour name ("<name>.local").
        public var localHostName: String
        /// `nil` when none is set, which is usual: the system then answers with the local host name.
        public var hostName: String?

        public init(computerName: String, localHostName: String, hostName: String?) {
            self.computerName = computerName
            self.localHostName = localHostName
            self.hostName = hostName
        }

        public var description: String { "computer names (host name \(hostName == nil ? "not set" : "set"))" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// The SMB server's names (0.4.6, spec §2.4), from
    /// /Library/Preferences/SystemConfiguration/com.apple.smb.server.plist, which any app reads
    /// (0.4.6 spike Q7): the NetBIOS name Windows networks see, and the description file sharing
    /// shows. `nil`: the key is not set. netbiosd sets both from a new computer name or local
    /// host name by itself, within 10 s, and does not set them back when the name goes back.
    public struct SMBNames: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var netBIOSName: String?
        public var serverDescription: String?

        public init(netBIOSName: String?, serverDescription: String?) {
            self.netBIOSName = netBIOSName
            self.serverDescription = serverDescription
        }

        public var description: String {
            "SMB names (NetBIOS name \(netBIOSName == nil ? "not set" : "set"), description \(serverDescription == nil ? "not set" : "set"))"
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    public var locationServices: Bool?
    public var automaticZone: Bool?
    /// The stored city entries that exist, each with its value as the macOS layer read it (opaque
    /// here); an entry that is not listed does not exist.
    public var cityKeys: [CityKey: Data]?
    public var networkServices: [NetworkService]?
    /// Whether the network the Mac is on has IPv4 (`EnvironmentFacts.uplinkHasIPv4`). It has no
    /// default: a value left out must not read as "IPv4 works", which lets IPv6 go.
    public var uplinkHasIPv4: Bool
    public var names: Names?
    /// The family of the model, as Apple names it ("MacBook Pro", "iMac", "Mac mini"), for the
    /// generic name. `nil` when not known.
    public var modelFamily: String?
    /// The region format: the locale identifier of the user's global preferences ("zh_CN").
    public var regionFormat: String?
    public var ipconfigVerbose: Bool?
    /// The user's preferred languages (`AppleLanguages` of the user's global preferences), in
    /// order: BCP 47 tags whose region ("en-CN") names the home country too (0.4.1). `nil` when
    /// not read, or not set: an array the system has not written is not made up.
    public var preferredLanguages: [String]?
    /// The network location `networkServices` were read in (0.4.4, the system DNS fix): macOS's
    /// current set of the network preferences, by ID (never its name). `nil` when not read, not
    /// readable, or changed while the services were read. An entry of the system DNS fix is read
    /// and put back only in its own location (`DNSFollowEntry.location`, `HelperFixes.fixRecord`).
    public var networkLocation: String?
    /// ipconfig's "HideWiFiInfo" switch (0.4.5, with `ipconfigVerboseOff`): `.absent` when the key
    /// is not set, `.flag` when it is, `nil` when the preferences could not be read.
    public var ipconfigHideWiFiInfo: FixValue?
    /// The network time servers' file (0.4.5, `neutralTimeServer`) as `TimeServer.reading` gives it
    /// (`TimeServer.ours` while the fix stands); `nil` when
    /// not read or not readable.
    public var timeServer: String?
    /// Each Wi‑Fi interface and whether it is powered (0.4.6, `networksetup -getairportpower`), by
    /// BSD name; empty when the Mac has none, `nil` when not read. An interface not listed is not
    /// known now: its original stays on record (`FixPlan.restore`, unreadable).
    public var wifiPower: [String: Bool]?
    /// Whether a wired (not Wi‑Fi) physical service has an IPv4 address and the default route now
    /// (0.4.6): Wi‑Fi is turned off only then. `nil` when not read.
    public var wiredUplink: Bool?
    /// The SMB server's names (0.4.6, `genericComputerName`); `nil` when not read or not readable.
    public var smbNames: SMBNames?
    /// The browsers' WebRTC policies (0.4.6, `browserWebRTCPolicy`); `nil` when not read.
    public var browserPolicies: BrowserPolicies?

    /// What the WebRTC fix is about (0.4.6): which of the browsers it writes for are installed,
    /// what Firefox's policy layers above the user's hold (`FirefoxPolicyLayers`, `nil`: not
    /// read), the user-level values of the keys it writes (`.absent` or `.plist`; a key not
    /// listed was not read), and the mode asked for, which is no reading: strict, or the "I use a
    /// TUN" option (`WebRTCMode.tun`), as Adapters has them.
    public struct BrowserPolicies: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var installed: Set<HardenedBrowser>
        public var firefoxLayers: FirefoxPolicyLayers?
        public var values: [BrowserPolicy.Key: FixValue]
        public var mode: WebRTCMode

        public init(installed: Set<HardenedBrowser>, firefoxLayers: FirefoxPolicyLayers?, values: [BrowserPolicy.Key: FixValue],
                    mode: WebRTCMode = .strict) {
            self.installed = installed
            self.firefoxLayers = firefoxLayers
            self.values = values
            self.mode = mode
        }

        public var description: String {
            "browser policies (\(installed.count) browser(s), \(values.count) key(s) read, mode \(mode.rawValue))"
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    public init(locationServices: Bool? = nil, automaticZone: Bool? = nil, cityKeys: [CityKey: Data]? = nil,
                networkServices: [NetworkService]? = nil, uplinkHasIPv4: Bool, names: Names? = nil,
                modelFamily: String? = nil, regionFormat: String? = nil, ipconfigVerbose: Bool? = nil,
                preferredLanguages: [String]? = nil, networkLocation: String? = nil) {
        self.locationServices = locationServices
        self.automaticZone = automaticZone
        self.cityKeys = cityKeys
        self.networkServices = networkServices
        self.uplinkHasIPv4 = uplinkHasIPv4
        self.names = names
        self.modelFamily = modelFamily
        self.regionFormat = regionFormat
        self.ipconfigVerbose = ipconfigVerbose
        self.preferredLanguages = preferredLanguages
        self.networkLocation = networkLocation
    }

    /// A physical service with IPv6 on (neither off nor link-local only) has a router
    /// advertisement (`NetworkService.ipv6RouterAdvertised`, 0.4.6): the `raPresent` of
    /// `FixPlan.ipv6Decision` as these facts read it. Unread services count for nothing.
    public var ipv6RouterAdvertisedOnPhysical: Bool {
        (networkServices ?? []).contains { service in
            service.physical && service.ipv6RouterAdvertised == true && service.ipv6 != .off && service.ipv6 != .linkLocal
        }
    }

    /// What one setting holds now, `nil` when that is not known (not read, or a network service
    /// of that name is not there any more).
    public func value(of target: FixTarget) -> FixValue? {
        switch target {
        case .locationServices: return locationServices.map(FixValue.flag)
        case .automaticZone: return automaticZone.map(FixValue.flag)
        case .cityKey(let key): return cityKeys.map { keys in keys[key].map(FixValue.blob) ?? .absent }
        case .ipv6(let service): return networkServices?.first { $0.name == service }?.ipv6.map(FixValue.ipv6)
        case .computerName: return names.map { .text($0.computerName) }
        case .localHostName: return names.map { .text($0.localHostName) }
        case .hostName: return names.map { $0.hostName.map(FixValue.text) ?? .absent }
        case .regionFormat: return regionFormat.map(FixValue.text)
        case .preferredLanguages: return preferredLanguages.map(FixValue.list)
        case .ipconfigVerbose: return ipconfigVerbose.map(FixValue.flag)
        // Physical services only: the others are never the fix's.
        case .dnsServers(let service): return networkServices?.first { $0.name == service && $0.physical }?.dns?.fixValue
        case .ipconfigHideWiFiInfo: return ipconfigHideWiFiInfo
        case .timeServer: return timeServer.map(FixValue.text)
        case .wifiPower(let interface): return wifiPower.flatMap { power in power[interface].map(FixValue.flag) }
        case .smbNetBIOSName: return smbNames.map { $0.netBIOSName.map(FixValue.text) ?? .absent }
        case .smbServerDescription: return smbNames.map { $0.serverDescription.map(FixValue.text) ?? .absent }
        case .browserPolicy(let domain, let key): return browserPolicies?.values[BrowserPolicy.Key(domain: domain, key: key)]
        }
    }

    public var description: String {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "on" : "off" } ?? "unreadable" }
        let cities = cityKeys.map { "\($0.count)" } ?? "unreadable"
        let services = networkServices.map { "\($0.filter(\.physical).count) physical of \($0.count)" } ?? "unreadable"
        return "fix facts: Location Services \(flag(locationServices)), automatic zone \(flag(automaticZone)), "
            + "stored cities \(cities), network services \(services), IPv4 \(uplinkHasIPv4 ? "yes" : "no"), "
            + "names \(names == nil ? "unreadable" : "read"), region format \(regionFormat == nil ? "unreadable" : "read"), "
            + "ipconfig verbose \(flag(ipconfigVerbose)), preferred languages \(preferredLanguages.map { "\($0.count)" } ?? "unread")"
            + ", Wi-Fi \(wifiPower.map { "\($0.values.filter { $0 }.count) on of \($0.count)" } ?? "unread"), wired \(flag(wiredUplink))"
            + ", SMB names \(smbNames == nil ? "unread" : "read")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One setting a fix changes.
public enum FixTarget: Hashable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    case locationServices
    case automaticZone
    case cityKey(FixFacts.CityKey)
    case ipv6(service: String)
    case computerName
    case localHostName
    case hostName
    case regionFormat
    /// The user's preferred languages (0.4.1): the agent's, kept on record apart from the others
    /// (`AgentFixState.languages`), so that a record an older build reads never holds it.
    case preferredLanguages
    case ipconfigVerbose
    /// The DNS servers of one network service (0.4.4, `systemDNSFollowsVPN`). An earlier helper
    /// keeps a record entry for it as a later version's (`FixRecord.laterTargets`).
    case dnsServers(service: String)
    /// ipconfig's "HideWiFiInfo" (0.4.5, `ipconfigVerboseOff`).
    case ipconfigHideWiFiInfo
    /// The network time server (0.4.5, `neutralTimeServer`).
    case timeServer
    /// Whether one Wi‑Fi interface is powered (0.4.6, `wifiOffWhileProtected`, `WiFiPower`), by
    /// its BSD name. A 0.4.5 helper keeps the record item whole (`HelperOriginals.unknownItems`).
    case wifiPower(interface: String)
    /// The SMB server's NetBIOS name and its description (0.4.6, `genericComputerName`): after
    /// the names in every plan and every restore, since netbiosd follows the names.
    case smbNetBIOSName
    case smbServerDescription
    /// One user-level preference key of a browser's domain (0.4.6, `browserWebRTCPolicy`): only
    /// those `BrowserPolicy.knownKeys` names are ever planned, recorded or written.
    case browserPolicy(domain: String, key: String)

    /// A network service is not named: its name is the user's and may name a person.
    public var description: String {
        switch self {
        case .locationServices: return "Location Services"
        case .automaticZone: return "automatic time zone"
        case .cityKey(let key): return "stored city \(key)"
        case .ipv6: return "IPv6 of a network service"
        case .computerName: return "computer name"
        case .localHostName: return "local host name"
        case .hostName: return "host name"
        case .regionFormat: return "region format"
        case .preferredLanguages: return "preferred languages"
        case .ipconfigVerbose: return "ipconfig verbose mode"
        case .dnsServers: return "DNS of a network service"
        case .ipconfigHideWiFiInfo: return "ipconfig Wi-Fi redaction"
        case .timeServer: return "network time server"
        case .wifiPower: return "Wi-Fi power of an interface"
        case .smbNetBIOSName: return "SMB NetBIOS name"
        case .smbServerDescription: return "SMB server description"
        case .browserPolicy: return "a browser policy"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }

    /// A stable order, the order of the fixes, so that plans and the record do not depend on the
    /// order of a dictionary.
    var order: String {
        switch self {
        case .locationServices: return "0"
        case .automaticZone: return "1"
        case .cityKey(let key): return "2/\(key.scope == .anyUser ? 0 : 1)/\(key.name)"
        case .ipv6(let service): return "3/\(service)"
        case .dnsServers(let service): return "3d/\(service)"
        case .computerName: return "4/0"
        case .localHostName: return "4/1"
        case .hostName: return "4/2"
        case .smbNetBIOSName: return "4/3"
        case .smbServerDescription: return "4/4"
        case .browserPolicy(let domain, let key): return "8/\(domain)/\(key)"
        case .regionFormat: return "5"
        case .preferredLanguages: return "5/1"
        case .ipconfigVerbose: return "6"
        case .ipconfigHideWiFiInfo: return "6/1"
        case .timeServer: return "7"
        case .wifiPower(let interface): return "8/\(interface)"
        }
    }
}

/// A value of a setting.
public enum FixValue: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// There is none: the entry does not exist, the name is not set. Setting it removes it.
    case absent
    case flag(Bool)
    case text(String)
    /// A value as the macOS layer read it, to be written back as it was (a stored city).
    case blob(Data)
    case ipv6(FixFacts.IPv6Mode)
    /// A list of words in order (the preferred languages).
    case list([String])
    /// A property list value of a browser's policy (0.4.6, `browserWebRTCPolicy`), as `defaults`
    /// reads and writes it. Chosen over a `.blob` of a binary property list: it compares as a
    /// value (a dictionary's order does not matter) and needs no property list encoder on Linux.
    case plist(PlistValue)

    /// Switches are said; names, regions and cities never are.
    public var description: String {
        switch self {
        case .absent: return "absent"
        case .flag(let on): return on ? "on" : "off"
        case .text: return "<text>"
        case .blob(let data): return "<\(data.count) bytes>"
        case .ipv6(let mode): return "IPv6 \(mode)"
        case .list(let words): return "<\(words.count) entries>"
        case .plist: return "<property list value>"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One change to make.
public struct FixStep: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var fix: FixID
    public var target: FixTarget
    /// What the setting holds before this step. In a step of `FixPlan.plan` this is the original
    /// the record must hold before the change is made (`FixRecord.record` keeps the one recorded
    /// at the first change while it stands); in a step of `FixPlan.restore` it is the helper's
    /// value being taken back.
    public var original: FixValue
    /// What to set.
    public var value: FixValue

    public init(fix: FixID, target: FixTarget, original: FixValue, value: FixValue) {
        self.fix = fix
        self.target = target
        self.original = original
        self.value = value
    }

    public var description: String { "\(fix.rawValue): \(target) \(original) -> \(value)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why a wanted fix is not planned, or only in part.
public enum FixBlockReason: String, Codable, Sendable, CaseIterable {
    /// The setting could not be read, or read but not understood: its original cannot be
    /// recorded, so it is not changed.
    case unreadable
    /// The network has no IPv4: without IPv6 the Mac, and the VPN client's own way to its
    /// server, would be cut off.
    case ipv6OnlyNetwork
    /// The exit's country is not known, or not a country.
    case noExitCountry
    /// The fix is no longer one the helper carries out (the automatic time zone, `FixID`): the
    /// wish is noted and nothing is planned for it.
    case retired
    /// No wired network carries the default route (0.4.6, `wifiOffWhileProtected`): turning Wi‑Fi
    /// off would cut the Mac off, so it is not (`WiFiPower.blocker`).
    case noWiredNetwork
    /// A policy layer above the user's keeps Firefox from reading the WebRTC policies (0.4.6,
    /// `Adapters.firefoxPreflight`): nothing is written for it.
    case browserPolicyBlocked
}

public struct FixBlocker: Equatable, Sendable, CustomStringConvertible {
    public var fix: FixID
    public var reason: FixBlockReason

    public init(fix: FixID, reason: FixBlockReason) {
        self.fix = fix
        self.reason = reason
    }

    public var description: String { "\(fix.rawValue): \(reason.rawValue)" }
}

/// One setting the helper changed: what it was before, and what the helper put there.
public struct FixRecordEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var fix: FixID
    public var target: FixTarget
    public var original: FixValue
    public var ours: FixValue
    /// When the original was recorded.
    public var recordedAt: Timestamp
    /// Fields a later version added to an entry this version can read, exactly as read (security
    /// review 0.4.1): written back with the entry, never interpreted, never logged.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(fix: FixID, target: FixTarget, original: FixValue, ours: FixValue, recordedAt: Timestamp) {
        self.fix = fix
        self.target = target
        self.original = original
        self.ours = ours
        self.recordedAt = recordedAt
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case fix, target, original, ours, recordedAt
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fix = try container.decode(FixID.self, forKey: .fix)
        target = try container.decode(FixTarget.self, forKey: .target)
        original = try container.decode(FixValue.self, forKey: .original)
        ours = try container.decode(FixValue.self, forKey: .ours)
        recordedAt = try container.decode(Timestamp.self, forKey: .recordedAt)
        unknownFields = UnknownKeys.read(from: decoder, known: FixRecordEntry.knownKeys)
    }

    // As the synthesized form wrote it up to 0.4.0, then what a later version added.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fix, forKey: .fix)
        try container.encode(target, forKey: .target)
        try container.encode(original, forKey: .original)
        try container.encode(ours, forKey: .ours)
        try container.encode(recordedAt, forKey: .recordedAt)
        try UnknownKeys.write(unknownFields, to: encoder, known: FixRecordEntry.knownKeys)
    }

    public var description: String { "\(fix.rawValue): \(target) was \(original), ours \(ours)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The helper's record of its fixes: written before each change, read to take the changes back.
/// It holds the originals, so it is kept where only root can read it.
public struct FixRecord: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// In the order of the fixes.
    public var entries: [FixRecordEntry] = []
    /// Entries this version cannot read, exactly as read, in the order read (0.4.1, U15.1 H): a
    /// later version's fix, or a target or value it added. Written back after `entries`, unchanged;
    /// never planned, never taken back, never counted as this version's. Should the Mac go back to
    /// the later version, it finds its originals where it left them, and an entry this version
    /// does not know never costs it the ones it does (the region format's).
    public private(set) var unknownEntries: [JSONValue] = []
    /// Fields of the record a later version wrote, exactly as read.
    public private(set) var unknownFields: [String: JSONValue] = [:]
    /// The targets of `unknownEntries` that this version knows (security review 0.4.1): an entry
    /// a later version wrote for a setting this version changes too, which it cannot read (a value
    /// of a kind it added, say). Such a setting is the later version's: this version never plans,
    /// records or takes it back while that entry is on record, and never writes a second entry
    /// for it, which a later version would read first (`entry(for:)`) and take its original from.
    /// Should the Mac go back to the later version, its entry is the only one.
    public private(set) var laterTargets: Set<FixTarget> = []
    /// Targets that no reading of the facts at hand says anything about (0.4.4: a system DNS
    /// setting of another network location, or of one not known, `HelperFixes.fixRecord`): taken
    /// back as unreadable whatever the facts read, so never written, never forgotten, and listed
    /// as not back. In memory only: never written to the file.
    public internal(set) var unreadableHere: Set<FixTarget> = []
    /// The network location the system DNS settings were sorted by when this record was built
    /// (`HelperFixes.fixRecord`; `nil` inside: the location could not be read), or `nil` when
    /// none was. Paired with facts read in another location, or in none known, the record says
    /// nothing about a DNS setting: a service of the same name there is another service. In
    /// memory only.
    public internal(set) var dnsLocation: String?? = nil

    public init() {}

    /// Whether `current` was read in another network location than the one this record sorted
    /// the system DNS settings by, or with the location read now and not then or the other way
    /// round: then nothing it reads is about them (the safe side: kept on record, not back).
    func readElsewhere(_ target: FixTarget, current: FixFacts) -> Bool {
        guard case .dnsServers = target, let built = dnsLocation else { return false }
        return built != current.networkLocation
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case entries
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    /// One entry as read: this version's, or one it cannot read (with its target when that is one
    /// this version knows).
    private enum ReadEntry: Decodable {
        case known(FixRecordEntry)
        case unknown(JSONValue, FixTarget?)

        private struct TargetOnly: Decodable {
            var target: FixTarget
        }

        init(from decoder: Decoder) throws {
            if let entry = try? FixRecordEntry(from: decoder) {
                self = .known(entry)
            } else {
                self = .unknown(try JSONValue(from: decoder), (try? TargetOnly(from: decoder))?.target)
            }
        }
    }

    // Each entry is read on its own: one this version cannot read is kept as it was and never
    // makes the others unreadable.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        for item in try container.decodeIfPresent([ReadEntry].self, forKey: .entries) ?? [] {
            switch item {
            case .known(let entry): entries.append(entry)
            case .unknown(let value, let target):
                unknownEntries.append(value)
                if let target = target { laterTargets.insert(target) }
            }
        }
        unknownFields = UnknownKeys.read(from: decoder, known: FixRecord.knownKeys)
    }

    // As the synthesized form wrote it up to 0.4.0, then what a later version recorded.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var list = container.nestedUnkeyedContainer(forKey: .entries)
        for entry in entries { try list.encode(entry) }
        for value in unknownEntries { try list.encode(value) }
        try UnknownKeys.write(unknownFields, to: encoder, known: FixRecord.knownKeys)
    }

    /// The same record with none of this version's entries: what a later version wrote stays.
    public var withoutKnownEntries: FixRecord {
        var out = self
        out.entries = []
        return out
    }

    public func entry(for target: FixTarget) -> FixRecordEntry? {
        entries.first { $0.target == target }
    }

    /// Whether `target` is a later version's here (`laterTargets`).
    public func isLaterVersions(_ target: FixTarget) -> Bool {
        laterTargets.contains(target)
    }

    /// Call with the steps of a plan BEFORE carrying them out.
    ///
    /// The original on record is the value before the helper's first change, and a later step
    /// keeps it, whatever value that step starts from. From the helper's own value (the exit moved
    /// on and the region follows it) that is plain: the value replaced is no original, and putting
    /// it back would restore the disguise. From any other value too: what replaced the helper's
    /// value while its change stood may be the system's doing (a stored city written again when
    /// the helper changed the zone, the helper's own value spelled anew), which would bring a trace
    /// of the disguise, or the disguise itself, back as an original. Taking the fixes back gives
    /// the Mac back as it was before ZoneCloak, as the helper's other originals do. A step back to
    /// the original leaves nothing of the helper's, so nothing stays on record. What a later
    /// version added to the entry stays with it.
    ///
    /// A step of a target a later version holds (`laterTargets`) is not recorded: the planners
    /// never give one (`AgentFixes.plan`), and its original is the later version's entry.
    public mutating func record(_ steps: [FixStep], at now: Timestamp) {
        for step in steps where !laterTargets.contains(step.target) {
            var entry = FixRecordEntry(fix: step.fix, target: step.target, original: step.original, ours: step.value, recordedAt: now)
            if let existing = self.entry(for: step.target) {
                entry.original = existing.original
                entry.recordedAt = existing.recordedAt
                entry.unknownFields = existing.unknownFields
            }
            entries.removeAll { $0.target == step.target }
            if entry.ours != entry.original { entries.append(entry) }
        }
        entries.sort { $0.target.order < $1.target.order }
    }

    /// Puts `original` on record for `target` in place of the one there, as recorded `now`; what a
    /// later version added to the entry stays. Only for an original worked out anew from the one
    /// on record (`AgentFixState.recordBeforeWrite`); nothing when there is no entry.
    mutating func rebase(_ target: FixTarget, original: FixValue, at now: Timestamp) {
        guard let index = entries.firstIndex(where: { $0.target == target }), !laterTargets.contains(target) else { return }
        entries[index].original = original
        entries[index].recordedAt = now
    }

    /// Call with `FixRestore.forget` after the steps of the restore have succeeded.
    public mutating func forget(_ targets: [FixTarget]) {
        entries.removeAll { targets.contains($0.target) }
    }

    public var description: String {
        "fix record: \(entries.count) setting(s)" + (entries.isEmpty ? "" : " (" + entries.map(\.fix.rawValue).joined(separator: ", ") + ")")
            // Counted, never named: they are a later version's.
            + (unknownEntries.isEmpty ? "" : ", \(unknownEntries.count) of a later version")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// A setting the helper changed whose value is now neither the helper's nor the original.
public struct FixConflict: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var fix: FixID
    public var target: FixTarget
    public var ours: FixValue
    public var found: FixValue

    public init(fix: FixID, target: FixTarget, ours: FixValue, found: FixValue) {
        self.fix = fix
        self.target = target
        self.ours = ours
        self.found = found
    }

    public var description: String { "\(fix.rawValue): \(target) changed since (ours \(ours), found \(found))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What taking fixes back takes.
public struct FixRestore: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Put the originals back: set each target to the step's value.
    public var steps: [FixStep] = []
    /// Drop these from the record once the steps have succeeded (also those already back as they were).
    public var forget: [FixTarget] = []
    /// Changed by somebody since: left as they are, kept on record, reported.
    public var conflicts: [FixConflict] = []
    /// Could not be read: left as they are and kept on record, to be tried again.
    public var unreadable: [FixTarget] = []
    /// The system DNS fix's settings left to the user (`DNSFollowEntry.leftAlone`) whose reading
    /// for this plan showed no value of the fix's (`DNSFollow.restorePlan`): the user's, and the
    /// only ones a restore that forgets the user's settings forgets (`DNSFollow.finishRestore`).
    public var usersOwn: [FixTarget] = []

    public init() {}

    public var isClean: Bool { conflicts.isEmpty && unreadable.isEmpty }

    public var description: String {
        "restore: \(steps.count) step(s), \(forget.count) to forget, \(conflicts.count) conflict(s), \(unreadable.count) unreadable"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum FixPlan {
    /// The steps that bring the wanted fixes about, in the order of the fixes. A setting that
    /// already has the fixed value needs none (planning again after the steps gives nothing), and
    /// one that cannot be read gets none (see `blockers`).
    public static func plan(current: FixFacts, wanted: Set<FixID>, exitCountry: String?) -> [FixStep] {
        evaluate(current, wanted, exitCountry).steps
    }

    /// The wanted fixes that cannot be carried out, or only in part, and why.
    public static func blockers(current: FixFacts, wanted: Set<FixID>, exitCountry: String?) -> [FixBlocker] {
        evaluate(current, wanted, exitCountry).blockers
    }

    /// What to do about IPv6 on the physical network services now (`ipv6OffOnPhysical`).
    public enum IPv6Decision: String, Equatable, Sendable, CaseIterable {
        /// Turn it off: plan the fix.
        case apply
        /// Put back what the fix turned off, at once: restore its record entries.
        case restore
        /// Change nothing.
        case leave
    }

    /// Whether the IPv6 fix is to be applied or taken back on the network the Mac is on now
    /// (spec v2 §1). Turning IPv6 off is a setting of each network service, and it stays when the
    /// Mac moves to another network: on one without IPv4 (a hotel, a carrier, a conference) it
    /// would cut the Mac off, and the VPN client's own way to its server with it. So it is applied
    /// only while a physical interface holds a global IPv6 address, which could carry traffic and
    /// the provider's prefix around the tunnel, and the uplink has IPv4; and it is put back as
    /// soon as the uplink has no IPv4. Once applied it is not taken back for want of a global
    /// address, since with IPv6 off none can appear: that would turn it on and off again with every
    /// look, each time a change the network and the VPN client see. A global address seen while it
    /// is applied is on a service that came since (a dock's Ethernet, a phone's tethering): it is
    /// applied there too, service by service (review HR-3).
    ///
    /// 0.4.6 (`raPresent`): a router advertisement on a physical service with IPv6 on, of a
    /// default router (lifetime above 0) or of DNS (RDNSS, DNSSL), counts as a global address
    /// does. The 0.4.6 spike (Q4) found that such an advertisement puts its DNS server and search
    /// domain where any app reads them (`scutil --dns`, the service's DNS state, `ipconfig getra`),
    /// with or without a global address; with IPv6 off nothing of it is read, a resent advertisement
    /// included. So, as for the address, none seen while the fix is applied never takes it back.
    public static func ipv6Decision(hasGlobalIPv6: Bool, raPresent: Bool, uplinkHasIPv4: Bool, applied: Bool) -> IPv6Decision {
        guard uplinkHasIPv4 else { return applied ? .restore : .leave }
        return hasGlobalIPv6 || raPresent ? .apply : .leave
    }

    /// The steps that take the recorded fixes back (all of them, or those in `fixes`): three-way,
    /// as `Manifest` does. A setting that still holds the helper's value gets its original back; one
    /// that already holds the original is only forgotten; anything else is somebody's choice since,
    /// which is never overwritten.
    /// A target a later version holds in the record (`FixRecord.laterTargets`) is not taken back:
    /// its original is in the later version's entry, which this version cannot read.
    public static func restore(record: FixRecord, current: FixFacts, fixes: Set<FixID>? = nil) -> FixRestore {
        var out = FixRestore()
        for entry in record.entries where (fixes?.contains(entry.fix) ?? true) && !record.isLaterVersions(entry.target) {
            guard !record.unreadableHere.contains(entry.target), !record.readElsewhere(entry.target, current: current),
                  let found = current.value(of: entry.target) else {
                out.unreadable.append(entry.target)
                continue
            }
            if found == entry.original {
                out.forget.append(entry.target)
            } else if found == entry.ours {
                out.steps.append(FixStep(fix: entry.fix, target: entry.target, original: found, value: entry.original))
                out.forget.append(entry.target)
            } else {
                out.conflicts.append(FixConflict(fix: entry.fix, target: entry.target, ours: entry.ours, found: found))
            }
        }
        return out
    }

    private static func evaluate(_ current: FixFacts, _ wanted: Set<FixID>, _ exitCountry: String?)
        -> (steps: [FixStep], blockers: [FixBlocker]) {
        var steps: [FixStep] = []
        var blockers: [FixBlocker] = []
        func block(_ fix: FixID, _ reason: FixBlockReason) {
            let blocker = FixBlocker(fix: fix, reason: reason)
            if !blockers.contains(blocker) { blockers.append(blocker) }
        }
        func change(_ fix: FixID, _ target: FixTarget, from original: FixValue, to value: FixValue) {
            if original != value { steps.append(FixStep(fix: fix, target: target, original: original, value: value)) }
        }

        for fix in FixID.allCases where wanted.contains(fix) {
            switch fix {
            case .locationServicesOff:
                guard let on = current.locationServices else { block(fix, .unreadable); continue }
                change(fix, .locationServices, from: .flag(on), to: .flag(false))

            case .automaticZoneOff:
                // Never planned any more, whatever the switch reads: see `FixID.automaticZoneOff`.
                // Taking back what an earlier build changed still works through the record.
                block(fix, .retired)

            case .cityKeysRemoved:
                guard let keys = current.cityKeys else { block(fix, .unreadable); continue }
                for (key, value) in keys.sorted(by: { FixTarget.cityKey($0.key).order < FixTarget.cityKey($1.key).order }) {
                    change(fix, .cityKey(key), from: .blob(value), to: .absent)
                }

            case .ipv6OffOnPhysical:
                // On a network without IPv4 this would cut the Mac off, the VPN client's own way
                // to its server included.
                guard current.uplinkHasIPv4 else { block(fix, .ipv6OnlyNetwork); continue }
                guard let services = current.networkServices else { block(fix, .unreadable); continue }
                for service in services.filter(\.physical).sorted(by: { $0.name < $1.name }) {
                    guard let mode = service.ipv6 else { block(fix, .unreadable); continue }
                    // Link-local only has no global address and no way out either: that is the
                    // user's own fix (the environment check advised it), and it is left alone.
                    if mode == .off || mode == .linkLocal { continue }
                    change(fix, .ipv6(service: service.name), from: .ipv6(mode), to: .ipv6(.off))
                }

            case .genericComputerName:
                guard let names = current.names else { block(fix, .unreadable); continue }
                let name = genericName(modelFamily: current.modelFamily)
                let local = localHostName(from: name)
                // A generic name is the same on many Macs, so another device on the network may
                // have it already: macOS then numbers it ("MacBook Pro (2)", "MacBook-Pro-2").
                // The numbered name gives away no more; setting it back would only have it
                // numbered again, at every check of the fixes.
                if !isNumbered(names.computerName, name, open: " (", close: ")") {
                    change(fix, .computerName, from: .text(names.computerName), to: .text(name))
                }
                if !isNumbered(names.localHostName, local, open: "-", close: "") {
                    change(fix, .localHostName, from: .text(names.localHostName), to: .text(local))
                }
                // A host name nobody set is set too (0.4.1): without one the kernel's host name
                // comes from DHCP or the provider's reverse lookup of the address, which can name
                // the place. Its original is "none" (`.absent`), and the restore removes it again
                // (`scutil --set HostName ""`) unless somebody set one since.
                change(fix, .hostName, from: names.hostName.map(FixValue.text) ?? .absent, to: .text(local))
                // 0.4.6: the SMB server's names, after the names (netbiosd follows those). A key
                // that is not set is not created: netbiosd makes what it needs of the generic name.
                // One that holds a generic value already, the helper's or what netbiosd derived
                // from the generic name (`isSMBOurs`), is left as it is. Not readable: the names
                // go on without them.
                if let smb = current.smbNames {
                    if let found = smb.netBIOSName, !isSMBOurs(found, generic: name) {
                        change(fix, .smbNetBIOSName, from: .text(found), to: .text(netBIOSName(fromGeneric: name)))
                    }
                    if let found = smb.serverDescription, !isSMBOurs(found, generic: name) {
                        change(fix, .smbServerDescription, from: .text(found), to: .text(name))
                    }
                }

            case .regionFollowsExit:
                guard let country = countryCode(exitCountry) else { block(fix, .noExitCountry); continue }
                if let found = current.regionFormat, let format = regionFormat(keeping: found, country: country) {
                    change(fix, .regionFormat, from: .text(found), to: .text(format))
                } else {
                    block(fix, .unreadable)
                }
                // The preferred languages' regions follow too (0.4.1), on their own: a region
                // format that cannot be read does not keep them, and languages that cannot be read
                // keep nothing back (they stay as they are).
                if let languages = current.preferredLanguages {
                    change(fix, .preferredLanguages, from: .list(languages), to: .list(preferredLanguages(languages, country: country)))
                }

            case .ipconfigVerboseOff:
                guard let on = current.ipconfigVerbose else { block(fix, .unreadable); continue }
                change(fix, .ipconfigVerbose, from: .flag(on), to: .flag(false))
                // 0.4.5: the Wi-Fi redaction of `ipconfig getsummary` fixed on, whatever Verbose
                // says. Not read (a reading of 0.4.4's), or read as neither absent nor a switch: not
                // changed, and verbose mode off goes on without it.
                switch current.ipconfigHideWiFiInfo {
                case let found? where found == .absent || found == .flag(true) || found == .flag(false):
                    change(fix, .ipconfigHideWiFiInfo, from: found, to: .flag(true))
                default:
                    break
                }

            case .neutralTimeServer:
                guard let server = current.timeServer else { block(fix, .unreadable); continue }
                // Only a server that names a region is replaced; one set by hand that names none
                // (a company's, say) is the user's and stays.
                if TimeServer.isRegional(server) {
                    change(fix, .timeServer, from: .text(server), to: .text(TimeServer.ours))
                }

            case .localNetworkDetailsHidden, .routerAddressQueriesBlocked:
                // Live fixes of their own (`LeasePin`, `RouterBlock`): never planned here.
                continue

            case .systemDNSFollowsVPN:
                // Its moment and its target are `DNSFollow.decide`'s: the tunnel, the resolver
                // answering, the debounce. Never planned here.
                continue

            case .deviceRegionFollowsExit:
                // The kext, the exit's country and the record are `DeviceRegion.decide`'s.
                continue

            case .tunnelOutsideBlocked, .wifiOffWhileProtected:
                // Live fixes of 0.4.6 (`TunnelGuard`, `WiFiPower`): their moment depends on the
                // tunnel and on protection, never on a plan.
                continue
            case .browserWebRTCPolicy:
                guard let browsers = current.browserPolicies else { block(fix, .unreadable); continue }
                let planned = BrowserPolicy.plan(browsers)
                for step in planned.steps { change(fix, step.target, from: step.original, to: step.value) }
                for reason in planned.blockers { block(fix, reason) }
            }
        }
        return (steps, blockers)
    }

    // MARK: The generic name

    /// The name a Mac of this family gets: the family itself ("MacBook Pro"), as on a Mac nobody
    /// has named. Only Apple's words for its models are taken, so that whatever the caller hands
    /// over (a model identifier such as "Mac15,3", a name somebody typed) cannot become the name;
    /// anything else gives "Mac", which is generic too.
    public static func genericName(modelFamily: String?) -> String {
        guard let family = modelFamily else { return fallbackName }
        let words = family.split(separator: " ").map(String.init)
        guard let first = words.first, familyHeads.contains(first), words.count <= 3,
              words.dropFirst().allSatisfy(familyWords.contains) else { return fallbackName }
        return words.joined(separator: " ")
    }

    /// Whether `found` is `name` as macOS numbers a name that another device on the network uses:
    /// "MacBook Pro (2)", "MacBook-Pro-2". Nothing else after the name counts, not even a number
    /// with a leading zero.
    static func isNumbered(_ found: String, _ name: String, open: String, close: String) -> Bool {
        let found = Array(found.unicodeScalars)
        let head = Array((name + open).unicodeScalars)
        let tail = Array(close.unicodeScalars)
        guard found.count > head.count + tail.count, found.starts(with: head), found.suffix(tail.count).elementsEqual(tail) else {
            return false
        }
        let number = found[head.count..<(found.count - tail.count)]
        return number.count <= 4 && number.first != "0" && number.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// The NetBIOS form of a generic name (0.4.6): its local host name (`localHostName(from:)`)
    /// in upper case, cut to the 15 characters NetBIOS allows, no hyphen at either end: "MacBook
    /// Pro" is "MACBOOK-PRO". Only the letters A to Z, the ten numerals and hyphens.
    public static func netBIOSName(fromGeneric name: String) -> String {
        var form = String(localHostName(from: name).uppercased().prefix(15))
        while form.hasSuffix("-") { form.removeLast() }
        return form.isEmpty ? fallbackName.uppercased() : form
    }

    /// The values of the SMB keys that count as the helper's own for a generic name (0.4.6): the
    /// name itself (the description), its NetBIOS form, and the forms netbiosd may have derived
    /// from it, the local host name cut to 15 characters as it is, in upper and in lower case
    /// [需核实: the exact form netbiosd derives; the spike saw the keys follow, not their
    /// spelling]. Taking the fix back puts the original back over any of them.
    public static func smbOurs(generic name: String) -> Set<String> {
        let local = String(localHostName(from: name).prefix(15))
        return [name, netBIOSName(fromGeneric: name), local, local.uppercased(), local.lowercased()]
    }

    /// Whether `value` of an SMB key is the helper's own for `generic` (`smbOurs`), or such a value
    /// numbered as macOS numbers a name another device uses ("MacBook Pro (2)", "MACBOOK-PRO-2").
    public static func isSMBOurs(_ value: String, generic: String) -> Bool {
        let ours = smbOurs(generic: generic)
        if ours.contains(value) { return true }
        if isNumbered(value, generic, open: " (", close: ")") { return true }
        if ours.contains(where: { isNumbered(value, $0, open: "-", close: "") }) { return true }
        // netbiosd's own spelling of the name (z3 on macOS 27: a long name with an apostrophe
        // settled on none of the forms above), numbered or not.
        return netbiosdDerives(unnumbered(value), from: generic)
    }

    /// The shortest value taken for a name cut at NetBIOS's 15 characters: a cut may drop a
    /// separator or a character NetBIOS does not hold at its end.
    static let netbiosdCutAtLeast = 12

    /// Whether `value` reads as netbiosd's spelling of `name` (0.4.6) [需核实: the exact spelling;
    /// z3 records only a label of its shape]: at most 15 characters, the name's ASCII letters and
    /// digits in order from its start in either case, separators of any kind between them, and
    /// either all of the name or a cut of at least `netbiosdCutAtLeast` characters.
    public static func netbiosdDerives(_ value: String, from name: String) -> Bool {
        let length = value.count
        guard length > 0, length <= 15 else { return false }
        func fold(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter { isASCIILetter($0) || ($0.value >= 48 && $0.value <= 57) })).uppercased()
        }
        let found = fold(value), whole = fold(name)
        guard !found.isEmpty, whole.hasPrefix(found) else { return false }
        return found == whole || length >= netbiosdCutAtLeast
    }

    /// `value` without a number macOS appends to a name another device uses ("-2", " (2)"), as
    /// `isNumbered` reads one; `value` itself when there is none.
    static func unnumbered(_ value: String) -> String {
        for (open, close) in [(" (", ")"), ("-", "")] {
            guard value.hasSuffix(close), let range = value.range(of: open, options: .backwards) else { continue }
            let head = String(value[..<range.lowerBound])
            if !head.isEmpty, isNumbered(value, head, open: open, close: close) { return head }
        }
        return value
    }

    static let fallbackName = "Mac"
    static let familyHeads: Set<String> = ["Mac", "MacBook", "iMac"]
    static let familyWords: Set<String> = ["Pro", "Air", "mini", "Studio", "Neo"]

    /// The local host name macOS makes of a computer name: spaces become hyphens, what a host name
    /// cannot hold is dropped ("Anna's MacBook Pro" becomes "Annas-MacBook-Pro"), at most 63
    /// characters.
    public static func localHostName(from name: String) -> String {
        var out = String.UnicodeScalarView()
        var hyphen = true                       // no hyphen at the start
        for scalar in name.unicodeScalars {
            if isASCIILetter(scalar) || (scalar.value >= 48 && scalar.value <= 57) {
                out.append(scalar)
                hyphen = false
            } else if scalar == " " || scalar == "-" {
                if !hyphen { out.append("-") }
                hyphen = true
            }
        }
        var result = String(String(out).prefix(63))
        while result.hasSuffix("-") { result.removeLast() }
        return result.isEmpty ? fallbackName : result
    }

    // MARK: The region format

    /// A country code as the exit's geolocation gives it ("jp" or "JP"): two letters, upper case.
    /// Codes some databases use for no country (unknown, the European Union, Asia/Pacific) are
    /// none.
    public static func countryCode(_ raw: String?) -> String? {
        guard let raw = raw, raw.unicodeScalars.count == 2, raw.unicodeScalars.allSatisfy(isASCIILetter) else { return nil }
        let code = raw.uppercased()
        return notCountries.contains(code) ? nil : code
    }

    static let notCountries: Set<String> = ["ZZ", "XX", "EU", "AP"]

    /// The region format for the exit's country in the user's language: "<language>_<COUNTRY>",
    /// the script kept with the language ("zh-Hans_CN" becomes "zh-Hans_JP"). Keywords after "@"
    /// go: one can name the home region on its own ("rg"), others its currency. `nil` when the
    /// current format names no language.
    public static func regionFormat(keeping current: String, country: String) -> String? {
        guard let country = countryCode(country) else { return nil }
        let base = current.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        // Empty parts are kept: in "_CN" the first part, the language, is missing, and the region
        // must not be taken for one ("cn").
        let subtags = base.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init)
        guard let language = subtags.first, (2...3).contains(language.unicodeScalars.count),
              language.unicodeScalars.allSatisfy(isASCIILetter) else { return nil }
        var kept = language.lowercased()
        if subtags.count > 1, subtags[1].unicodeScalars.count == 4, subtags[1].unicodeScalars.allSatisfy(isASCIILetter) {
            kept += "-" + subtags[1].prefix(1).uppercased() + subtags[1].dropFirst().lowercased()
        }
        return kept + "_" + country
    }

    // MARK: The preferred languages

    /// The preferred languages with the exit's country as the region of each (0.4.1): language,
    /// script and variants kept ("zh-Hans-CN" becomes "zh-Hans-JP", "es-419" "es-JP"), a script the
    /// old region implied written out ("zh-TW" becomes "zh-Hant-JP", `impliedScript`); an entry
    /// with no region gets none ("en" stays "en"); extensions and private use go, since one can name
    /// the home region on its own ("en-u-rg-cnzzzz"), as the region format's "@" keywords can. An
    /// entry that does not read as a plain BCP 47 tag stays as it is. Entries that come out the
    /// same are kept once, in the first place. Without a country, the list as it is.
    public static func preferredLanguages(_ languages: [String], country: String) -> [String] {
        guard let country = countryCode(country) else { return languages }
        var out: [String] = []
        var seen: Set<String> = []
        for entry in languages {
            let next = languageTag(entry, country: country) ?? entry
            if seen.insert(next.lowercased()).inserted { out.append(next) }
        }
        return out
    }

    /// One entry with `country` as its region; `nil` when it does not parse, or holds nothing to
    /// change (no region and no extension).
    static func languageTag(_ entry: String, country: String) -> String? {
        let scalars = entry.unicodeScalars
        guard (2...64).contains(scalars.count) else { return nil }
        let subtags = entry.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard subtags.allSatisfy({ (1...8).contains($0.unicodeScalars.count) && $0.unicodeScalars.allSatisfy(isASCIIAlphanumeric) }) else {
            return nil
        }
        func letters(_ s: String) -> Bool { s.unicodeScalars.allSatisfy(isASCIILetter) }
        func digits(_ s: String) -> Bool { s.unicodeScalars.allSatisfy(isASCIIDigit) }
        let language = subtags[0]
        guard (2...3).contains(language.count), letters(language) else { return nil }
        var kept = [language]
        var index = 1
        if index < subtags.count, subtags[index].count == 4, letters(subtags[index]) {
            kept.append(subtags[index])
            index += 1
        }
        var hasRegion = false
        if index < subtags.count {
            let region = subtags[index]
            if (region.count == 2 && letters(region)) || (region.count == 3 && digits(region)) {
                // A tag without a script takes it from its region: written out where the new
                // region would imply another one, so that the language is read as before.
                if kept.count == 1, let script = impliedScript(language: language, from: region, to: country) {
                    kept.append(script)
                }
                kept.append(country)
                hasRegion = true
                index += 1
            }
        }
        // Variants: 5 to 8 letters or digits, or 4 that begin with a digit.
        while index < subtags.count, subtags[index].count > 1 {
            let variant = subtags[index]
            guard (5...8).contains(variant.count) || (variant.count == 4 && variant.unicodeScalars.first.map(isASCIIDigit) == true) else {
                return nil
            }
            kept.append(variant)
            index += 1
        }
        // What is left starts with a singleton (an extension, or "x" for private use), which
        // needs something after it.
        let extended = index < subtags.count
        if extended, index + 1 >= subtags.count { return nil }
        guard hasRegion || extended else { return nil }
        return kept.joined(separator: "-")
    }

    /// Whether `languages` reads as written for `country` already: every entry with a region has
    /// that country, and none has an extension to drop. Only the spelling could change (the case
    /// of a subtag, an entry twice).
    public static func languagesAlreadyFor(_ languages: [String], country: String) -> Bool {
        languages.allSatisfy { entry in languageTag(entry, country: country).map { $0.lowercased() == entry.lowercased() } ?? true }
    }

    /// The preferred languages the user would have now without the agent's change (security
    /// review 0.4.1), for an original on record that the user's own changes since have made stale:
    /// `languages` (the list now) with each entry the agent wrote for `previousCountry` mapped back
    /// to the entries of `original` it came from (every one of them, in their order: several can
    /// come out the same, "en-CN" and "en-US" both as "en-JP"), and every other entry, the user's
    /// own, exactly as it is ("fr-FR" added stays "fr-FR"). Entries that come out the same are kept
    /// once, in the first place. Without a previous country nothing was written, and the list now
    /// is the original.
    public static func languagesRebased(_ languages: [String], original: [String], previousCountry: String?) -> [String] {
        let previous = countryCode(previousCountry)
        var out: [String] = []
        var seen: Set<String> = []
        func keep(_ entry: String) {
            if seen.insert(entry.lowercased()).inserted { out.append(entry) }
        }
        for entry in languages {
            // Compared with each script written out: the agent writes each list from the one before
            // it, so a script an earlier exit wrote out stays ("zh-CN" for Britain is "zh-Hans-GB",
            // and from that, for Japan, "zh-Hans-JP", where `languageTag` of "zh-CN" gives "zh-JP").
            let written = scriptWrittenOut(entry)
            let sources = previous.map { country in
                original.filter { scriptWrittenOut(languageTag($0, country: country) ?? $0) == written }
            } ?? []
            if sources.isEmpty { keep(entry) } else { sources.forEach(keep) }
        }
        return out
    }

    /// `tag` lowercased, with the script its region implies written out when it names none and its
    /// language's script follows the region ("zh-JP" reads "zh-hans-jp", "zh-GB" "zh-hant-gb"), for
    /// comparing two tags that are read the same; any other tag lowercased as it is.
    static func scriptWrittenOut(_ tag: String) -> String {
        var subtags = tag.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard subtags.count >= 2, let scripts = scripts(of: subtags[0]) else { return subtags.joined(separator: "-") }
        let region = subtags[1]
        let isRegion = (region.count == 2 && region.unicodeScalars.allSatisfy(isASCIILetter))
            || (region.count == 3 && region.unicodeScalars.allSatisfy(isASCIIDigit))
        if isRegion { subtags.insert((scripts.elsewhere[region.uppercased()] ?? scripts.usual).lowercased(), at: 1) }
        return subtags.joined(separator: "-")
    }

    /// Languages whose script, in a tag that names none, follows the region (CLDR's likely
    /// subtags): the script of each, and the regions where it is another one. "zh-HK" is
    /// Traditional Chinese and "zh-JP" Simplified, so "zh-HK" becomes "zh-Hant-JP", not "zh-JP"
    /// (review 0.4.1); "zh-CN" becomes "zh-Hans-GB", since CLDR reads "zh-GB" as Traditional
    /// (security review 0.4.1).
    ///
    /// Every language whose likely script depends on the region, with every ISO 3166 region where
    /// it does, as ICU's likely subtags give them (derived with ICU on Linux, over all ISO 639
    /// languages it knows and all ISO 3166 regions; `PreferredLanguagesScriptTests` sweeps every
    /// pair against ICU, so a language or a region left out fails there). "und" (no language) is
    /// left out; the ISO 639-2 codes ICU takes for these languages are in `languageSynonyms`.
    /// Punjabi in Pakistan is written "Arab": newer CLDR gives "Aran" (Arabic in its
    /// Nastaliq form, ISO 15924), a form of the same script, whose locale data is "pa_Arab"
    /// [unverified: which of the two macOS's CLDR gives].
    static let regionScripts: [String: (usual: String, elsewhere: [String: String])] = [
        "az": ("Latn", ["IQ": "Arab", "IR": "Arab", "RU": "Cyrl"]),
        "ha": ("Latn", ["CM": "Arab", "SD": "Arab"]),
        "kk": ("Cyrl", ["AF": "Arab", "CN": "Arab", "IR": "Arab", "MN": "Arab"]),
        "ku": ("Latn", ["LB": "Arab"]),
        "ky": ("Cyrl", ["CN": "Arab", "TR": "Latn"]),
        "man": ("Latn", ["GN": "Nkoo"]),
        "mn": ("Cyrl", ["CN": "Mong"]),
        "ms": ("Latn", ["CC": "Arab"]),
        "pa": ("Guru", ["PK": "Arab"]),
        "sd": ("Arab", ["IN": "Deva"]),
        "sr": ("Cyrl", ["ME": "Latn", "RO": "Latn", "RU": "Latn", "TR": "Latn"]),
        "tg": ("Cyrl", ["PK": "Arab"]),
        "ug": ("Arab", ["KZ": "Cyrl", "MN": "Cyrl"]),
        "unr": ("Beng", ["NP": "Deva"]),
        "uz": ("Latn", ["AF": "Arab", "CN": "Cyrl"]),
        "yue": ("Hant", ["CN": "Hans"]),
        "zh": ("Hans", ["AU": "Hant", "BN": "Hant", "GB": "Hant", "GF": "Hant", "HK": "Hant", "ID": "Hant", "MO": "Hant",
                        "PA": "Hant", "PF": "Hant", "PH": "Hant", "SR": "Hant", "TH": "Hant", "TW": "Hant", "VN": "Hant"]),
    ]

    /// Three-letter codes (ISO 639-2) of the languages in `regionScripts`, which ICU reads as the
    /// two-letter ones (security review 0.4.1): "zho-CN" is "zh-CN". Found by sweeping every two-
    /// and three-letter code against every ISO 3166 region with ICU on Linux
    /// (`PreferredLanguagesScriptTests`). Also the bibliographic codes CLDR lists as aliases of
    /// these languages ("chi", "may", "scc"), which this ICU does not take as them but another
    /// reader may [unverified: whether macOS's CLDR reads them so]: writing out their script where
    /// the region would imply another changes nothing for a reader that does not know them.
    static let languageSynonyms: [String: String] = [
        "aze": "az", "hau": "ha", "kaz": "kk", "kir": "ky", "kur": "ku", "mon": "mn", "msa": "ms", "pan": "pa",
        "snd": "sd", "srp": "sr", "tgk": "tg", "uig": "ug", "uzb": "uz", "zho": "zh",
        "chi": "zh", "may": "ms", "scc": "sr",
    ]

    /// The scripts of `language` (any case) by region, through its two-letter code where it has one.
    static func scripts(of language: String) -> (usual: String, elsewhere: [String: String])? {
        let code = language.lowercased()
        return regionScripts[languageSynonyms[code] ?? code]
    }

    /// The script `language` without one has in region `from`, when in region `to` it would have
    /// another; `nil` when they are the same or the language's script does not follow the region.
    static func impliedScript(language: String, from: String, to: String) -> String? {
        guard let scripts = scripts(of: language) else { return nil }
        let before = scripts.elsewhere[from.uppercased()] ?? scripts.usual
        let after = scripts.elsewhere[to.uppercased()] ?? scripts.usual
        return before == after ? nil : before
    }

    private static func isASCIIDigit(_ s: Unicode.Scalar) -> Bool { s.value >= 48 && s.value <= 57 }

    private static func isASCIIAlphanumeric(_ s: Unicode.Scalar) -> Bool { isASCIILetter(s) || isASCIIDigit(s) }

    private static func isASCIILetter(_ s: Unicode.Scalar) -> Bool {
        (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }
}
