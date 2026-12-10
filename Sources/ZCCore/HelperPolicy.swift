import Foundation

// What the root helper of 0.3.0 accepts, and the record it keeps.
//
// The helper is the one part of ZoneCloak that changes the system (the system zone, and the
// reversible fixes: Location Services, the stored city, IPv6 on physical interfaces, the
// computer's names, the region format, ipconfig's verbose mode) and the one part that knows the
// real location: the zone link as it was before any change, and the home network's fingerprint.
// Both live in its record, which only root can read (0600).
//
// The agent cannot ask for a zone. It can only submit what it measured: the exit address, the
// zone two geolocation services agreed on, and what the VPN client said about the path of the
// echo. The helper decides, in this order (the first rule that applies gives the verdict):
//
//   1. disabled             protection is off: nothing changes
//   2. invalidAddress       no service on the internet can have seen this address
//   3. homeNetwork          the address is the home network's (fingerprint)
//   4. evidenceDirect       the client listed the echo as going out directly
//   5. invalidZone          not a zone this Mac has
//   6. homeZone             the zone the Mac was in before the helper, and nothing shows the
//                           address to be another network: neither the client (the echo went
//                           through a node) nor the fingerprint (it knows home addresses of the
//                           address's family, and this is none of them)
//   7. unchanged            the accepted zone already: nothing to do
//   8. originalNotRecorded  the Mac's own zone is not on record: a change could not be undone
//   9. manualZone           an administrator fixed the zone
//  10. followingStopped     too many region changes earlier, until an administrator resets it
//  11. tooManyRegionChanges this would be the second region change within an hour: following stops
//
// The checks of what the exit is (home, direct, possibly home) come before "unchanged": an exit
// that is or may be home must not read as confirmed because it happens to be in the accepted
// zone, and the lock takes "unchanged" as the helper's word that the exit is fine (`LockExit`).
// That holds when the accepted zone is the Mac's own (a node in the user's own city, or an
// administrator's choice): there an exit is fine with the client's word that the echo went
// through a node, or a fingerprint that tells it from home, as anywhere else (spec v2 §2.8).
// "Unchanged" comes before the checks that guard a change: nothing changes, so there is nothing
// to undo and the zone moves nowhere. The real-zone judgement (rule 6) is made here and not in the
// agent because 0.3.0 keeps the real zone from the agent altogether.
//
// Besides its submissions the agent reports, in every heartbeat, what it sees: its exit state,
// what the VPN client says (without a node's name), DNS, the apps it saw start, Location
// Services. The helper checks every field and composes the exit the lock goes by itself
// (`LockExit`). What changes the protected list or the system's settings needs an administrator's
// authorisation, which travels with the request and is never printed.
//
// Privacy: nothing here prints an address (not even the truncated form), a zone name, a stored
// city, a computer name or anything of the fingerprint. The reasons are for the helper's own log;
// the agent hears accepted or refused and never why, so that no program can find the real zone
// or the home address by trying one value after another.

// MARK: - The home network

/// What the helper knows about the networks this Mac has itself been on, so that an exit there is
/// recognised without the addresses being written down: salted SHA-256 digests of each public
/// IPv4 address a router reported (the whole address: a router reports exactly the one it has),
/// and of the /56 of each global IPv6 address of a physical interface (the least a provider
/// delegates to a household, so every address of the home network is inside it).
///
/// An IPv4 address has only 2^32 values: whoever has the digests and the salt can find it by
/// trying them all. The digests keep the address from being read in passing; the record that
/// holds them is root's alone.
public struct HomeFingerprint03: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public static let currentScheme = 1
    /// A salt shorter than this many bytes is refused: it would not be doing a salt's work.
    public static let minSaltBytes = 16
    /// Digests kept per address family, the most recent last: the networks a laptop is taken
    /// to, with a bound on the record.
    public static let maxPerFamily = 16

    /// How the digests were built. A fingerprint of another scheme cannot be compared with
    /// anything: it matches nothing and learns nothing.
    public private(set) var scheme: Int
    public private(set) var salt: String
    public private(set) var ipv4: [String]
    public private(set) var ipv6: [String]

    /// The salt is random text the caller makes: nothing in ZCCore draws random numbers.
    public init?(salt: String) {
        guard salt.utf8.count >= HomeFingerprint03.minSaltBytes else { return nil }
        scheme = HomeFingerprint03.currentScheme
        self.salt = salt
        ipv4 = []
        ipv6 = []
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scheme = try container.decodeIfPresent(Int.self, forKey: .scheme) ?? HomeFingerprint03.currentScheme
        salt = try container.decode(String.self, forKey: .salt)
        ipv4 = try container.decodeIfPresent([String].self, forKey: .ipv4) ?? []
        ipv6 = try container.decodeIfPresent([String].self, forKey: .ipv6) ?? []
    }

    public var isUsable: Bool {
        scheme == HomeFingerprint03.currentScheme && salt.utf8.count >= HomeFingerprint03.minSaltBytes
    }

    /// Adds a network: an IPv4 address as a whole, an IPv6 address by its /56. An address no
    /// service on the internet can see (a router behind another router reports a private one)
    /// is not learned: it would match no exit, and would make the fingerprint look as if it knew
    /// the home network of that family when it does not.
    public mutating func learn(_ address: IPAddress) {
        guard isUsable, HelperPolicy.isInternetAddress(address) else { return }
        let digest = HomeFingerprint03.digest(salt, address)
        switch address.family {
        case .ipv4: HomeFingerprint03.add(digest, to: &ipv4)
        case .ipv6: HomeFingerprint03.add(digest, to: &ipv6)
        }
    }

    /// Whether the address is one of the home networks': the same IPv4 address, or an IPv6
    /// address in the same /56.
    public func matches(ip address: IPAddress) -> Bool {
        guard isUsable else { return false }
        let digest = HomeFingerprint03.digest(salt, address)
        switch address.family {
        case .ipv4: return ipv4.contains(digest)
        case .ipv6: return ipv6.contains(digest)
        }
    }

    /// Whether a home network of this family is known at all. Only then can an address that does
    /// not match be taken for another network.
    ///
    /// Only an entry this scheme can have made counts: anything else (a file edited by hand, or
    /// damaged) matches no address, and must not make an exit in the Mac's own zone pass for
    /// another network.
    public func knows(_ family: IPFamily) -> Bool {
        guard isUsable else { return false }
        switch family {
        case .ipv4: return ipv4.contains(where: HomeFingerprint03.isDigest)
        case .ipv6: return ipv6.contains(where: HomeFingerprint03.isDigest)
        }
    }

    /// The form `digest` gives: 64 lowercase hexadecimal digits.
    static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// SHA-256 of the salt, a zero byte, a label naming the family and prefix length, a zero
    /// byte, and the address bytes that count (all four of IPv4, the first seven of IPv6).
    static func digest(_ salt: String, _ address: IPAddress) -> String {
        let label: String
        let value: [UInt8]
        switch address.family {
        case .ipv4:
            label = "ipv4/32"
            value = address.bytes
        case .ipv6:
            label = "ipv6/56"
            value = Array(address.bytes.prefix(7))
        }
        return SHA256.hex(Array(salt.utf8) + [0] + Array(label.utf8) + [0] + value)
    }

    private static func add(_ digest: String, to list: inout [String]) {
        list.removeAll { $0 == digest }
        list.append(digest)
        if list.count > maxPerFamily { list.removeFirst(list.count - maxPerFamily) }
    }

    public var description: String { "home fingerprint (\(ipv4.count) IPv4, \(ipv6.count) IPv6)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - What the agent submits

/// One exit measurement, as the agent submits it. It travels over the channel to the helper only:
/// the helper compares the address and keeps nothing of it.
public struct ExitProposalSubmission: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    /// What the VPN client's control interface said about the agent's echo connection.
    public enum Evidence: String, Codable, Sendable, CaseIterable {
        /// It listed the connection with a chain of nodes only.
        case throughNode
        /// Nothing could say: no readable control interface, or the connection was not listed.
        case unverified
        /// It listed the connection as going out directly.
        case direct
        /// A VPN with its own daemon has no list of connections: its daemon reported, as its own
        /// exit, the very address the echo saw. Counts as through a node only while the helper
        /// sees that daemon and a tunnel on the route itself (`DaemonVPNPolicy.vouchesForExit`).
        case daemonExit
    }

    public var ip: IPAddress
    /// The zone as the agent has it; the helper validates it.
    public var zone: String
    public var evidence: Evidence

    public init(ip: IPAddress, zone: String, evidence: Evidence) {
        self.ip = ip
        self.zone = zone
        self.evidence = evidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(["ip", "zone", "evidence"], in: container)
        // The error says nothing of the text: errors end up in logs.
        guard let ip = IPAddress(try container.decode(String.self, forKey: "ip")) else {
            throw DecodingError.dataCorruptedError(forKey: "ip", in: container, debugDescription: "not an address")
        }
        self.ip = ip
        zone = try container.decode(String.self, forKey: "zone")
        evidence = try container.decode(Evidence.self, forKey: "evidence")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        // The whole address, since the helper compares it with the home network. `IPAddress` is
        // not Codable so that it cannot end up in a file; this is the one place it is spelled out.
        try container.encode(ip.fullText, forKey: "ip")
        try container.encode(zone, forKey: "zone")
        try container.encode(evidence, forKey: "evidence")
    }

    public var description: String { "exit proposal (evidence: \(evidence.rawValue))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - What the agent reports

/// What the agent read of the VPN client's control interface, as it tells the helper: what the lock
/// and the fast thaw (`LockExit`) go by, and nothing that names a node. Node names are the user's
/// and often name a place; the agent keeps them, and says only whether the node changed.
public struct ClientSummary: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public enum Status: String, CaseIterable, Sendable {
        /// No control interface was found ("none" on the wire).
        case noInterface = "none"
        /// One was found but wants a secret that could not be read.
        case locked
        case read
        /// Several answered and disagree.
        case conflicting
    }

    public var status: Status
    /// What the client said, when it was read.
    public var mode: ClientMode?
    public var tunEnabled: Bool?
    public var globalEndsDirect: Bool
    /// A counter the agent moves on whenever the node at the end of the client's GLOBAL group
    /// changes: the same number is the same node, without its name.
    public var nodeEpoch: Int

    public init(status: Status, mode: ClientMode? = nil, tunEnabled: Bool? = nil, globalEndsDirect: Bool = false, nodeEpoch: Int) {
        self.status = status
        self.mode = mode
        self.tunEnabled = tunEnabled
        self.globalEndsDirect = globalEndsDirect
        self.nodeEpoch = nodeEpoch
    }

    /// The summary of what the agent observed; the node itself stays with the agent.
    public init(_ observation: ClientObservation, nodeEpoch: Int) {
        switch observation.status {
        case .noInterface: self.init(status: .noInterface, nodeEpoch: nodeEpoch)
        case .locked: self.init(status: .locked, nodeEpoch: nodeEpoch)
        case .conflicting: self.init(status: .conflicting, nodeEpoch: nodeEpoch)
        case .read(let state, _, _, _):
            self.init(status: .read, mode: state.mode, tunEnabled: state.tunEnabled, globalEndsDirect: state.globalEndsDirect,
                      nodeEpoch: nodeEpoch)
        }
    }

    /// The client was read and says that everything leaves through one node: global mode, its
    /// TUN on, GLOBAL not ending at DIRECT.
    public var isGlobalThroughTUN: Bool {
        status == .read && mode == .global && tunEnabled == true && !globalEndsDirect
    }

    /// A summary that says nothing it cannot know: a mode, a TUN state or a DIRECT ending only
    /// when the client was read (and then a mode always), and a counter that has not gone below zero.
    var isConsistent: Bool {
        guard nodeEpoch >= 0 else { return false }
        switch status {
        case .read: return mode != nil
        case .noInterface, .locked, .conflicting: return mode == nil && tunEnabled == nil && !globalEndsDirect
        }
    }

    public var description: String {
        guard status == .read else { return "client \(status.rawValue)" }
        let tun = tunEnabled.map { $0 ? "tun on" : "tun off" } ?? "tun unknown"
        return "client read (\(mode?.rawValue ?? "?"), \(tun)" + (globalEndsDirect ? ", global ends at direct)" : ")")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the agent tells the helper in every heartbeat (spec v2 §2.2): every five seconds, and at
/// once when the client's node, mode or TUN changes.
public struct AgentReport: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The agent's version, as its bundle states it.
    public var version: String
    /// The agent's own exit state (`ExitFollowState.exitState`). The zone of a confirmed exit is
    /// compared by the helper and never written anywhere.
    public var exit: ExitState
    /// What the client says; `nil` when the agent did not look.
    public var client: ClientSummary?
    /// Whether the agent's probe found DNS answered in the client's fake-IP range (spec v2 §2.5);
    /// `nil` when it has not probed.
    public var dnsFakeIP: Bool?
    /// Which DNS `dnsFakeIP` is a word on: `DNSProbe.digest` of the system's DNS servers while that
    /// probe ran (review LOCK-1). The helper takes the word only while the servers it reads itself
    /// give the same digest (`HelperLoop.probedFakeIP`). `nil` when the agent does not know them,
    /// and in the report of an agent from before the field existed: the word is then not taken.
    public var dnsServersDigest: String?
    /// Processes the agent saw start since its last report: hints only, which the helper checks
    /// against the process table before it acts on any of them.
    public var launchedPids: [Int32]
    /// Location Services as the agent reads them in the user's session (CLLocationManager);
    /// `nil` when it could not.
    public var locationServicesEnabled: Bool?

    public init(version: String, exit: ExitState, client: ClientSummary? = nil, dnsFakeIP: Bool? = nil, launchedPids: [Int32] = [],
                locationServicesEnabled: Bool? = nil, dnsServersDigest: String? = nil) {
        self.version = version
        self.exit = exit
        self.client = client
        self.dnsFakeIP = dnsFakeIP
        self.dnsServersDigest = dnsServersDigest
        self.launchedPids = launchedPids
        self.locationServicesEnabled = locationServicesEnabled
    }

    /// Every field: a plain version, a zone this Mac has for a confirmed exit, a client summary
    /// that does not contradict itself, a digest of the form one has, and at most
    /// `HelperChannel.maxLaunchedPids` processes, each above launchd and each once.
    public func validate(catalog: ZoneCatalog) throws {
        guard HelperRequest.isVersion(version) else { throw HelperMessageError.version }
        if case .confirmed(let zone) = exit, catalog.canonicalize(zone) == nil { throw HelperMessageError.zone }
        if let client = client, !client.isConsistent { throw HelperMessageError.client }
        if let digest = dnsServersDigest, !DNSProbe.isDigest(digest) { throw HelperMessageError.malformed }
        guard launchedPids.count <= HelperChannel.maxLaunchedPids, launchedPids.allSatisfy({ $0 > 1 }) else {
            throw HelperMessageError.pids
        }
        guard Set(launchedPids).count == launchedPids.count else { throw HelperMessageError.duplicate }
    }

    public var description: String {
        func known(_ value: Bool?, _ yes: String, _ no: String) -> String { value.map { $0 ? yes : no } ?? "unknown" }
        return "agent report (agent " + (HelperRequest.isVersion(version) ? version : "?") + ", exit \(exit), "
            + (client?.description ?? "client not looked for") + ", fake-IP DNS \(known(dnsFakeIP, "yes", "no")), "
            + "\(launchedPids.count) launched, location services \(known(locationServicesEnabled, "on", "off")))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - The verdict

/// Why the helper did not take a submission (or an administrator's zone). For the helper's own
/// log: the agent is never told.
public enum RefusalReason: String, CaseIterable, Codable, Sendable {
    /// Protection is switched off: the helper changes nothing.
    case disabled
    /// No service on the internet can have seen this address (private, shared, loopback,
    /// link-local, multicast or reserved): it is no measured exit.
    case invalidAddress
    /// The address is the home network's.
    case homeNetwork
    /// The VPN client listed the agent's echo as going out directly.
    case evidenceDirect
    /// Not a zone this Mac has, under any of its names.
    case invalidZone
    /// The accepted zone already: nothing to do.
    case unchanged
    /// The Mac's own zone link is not on record: a change made now could not be undone.
    case originalNotRecorded
    /// The zone the Mac was in before the helper, and neither the client (the echo went through a
    /// node) nor the fingerprint (it knows home addresses of the family, and this is none of
    /// them) shows the address to be another network: the exit may well be home.
    case homeZone
    /// An administrator fixed the zone: exits are not followed until that is cleared.
    case manualZone
    /// Following stopped after too many region changes, until an administrator resets it.
    case followingStopped
    /// This would be the second region change within the hour: following stops.
    case tooManyRegionChanges
}

public enum HelperVerdict: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The zone, in this Mac's spelling, is the accepted zone now.
    case accept(ZoneID)
    case refuse(RefusalReason)

    /// What the agent is told: whether the helper took the exit, never why not. "Unchanged" is
    /// refused like every other reason: it is decided after the home check, so answering it
    /// differently would tell the agent, for any address it submits with the zone in effect,
    /// whether that address is the home network's, as often as it likes and without a trace.
    /// The zone in effect is in the status, as it is in the system zone.
    public var reply: HelperReply {
        switch self {
        case .accept: return .accepted
        case .refuse: return .refused
        }
    }

    public var description: String {
        switch self {
        case .accept: return "accepted a new zone"
        case .refuse(.unchanged): return "unchanged"
        case .refuse(let reason): return "refused: \(reason.rawValue)"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - The record

/// The Mac as it was before the helper changed anything, item by item. An item is recorded
/// before its first change and never overwritten while the change stands: read again later, the
/// value is the helper's own, and putting that back would restore the disguise.
public struct HelperOriginals: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// One recorded original. `value` is `nil` when there was none (no such key, no link): that
    /// is an original too, and restoring it means removing what the helper put there.
    public struct Entry<Value: Codable & Equatable & Sendable>: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
        public var value: Value?
        /// When it was recorded.
        public var at: Timestamp

        public init(value: Value?, at: Timestamp) {
            self.value = value
            self.at = at
        }

        // The same whether or not there was a value: no zone link on record is a Mac in universal
        // time, and "none" in a log line would say so.
        public var description: String { "recorded" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// The target of /etc/localtime, verbatim.
    public var zoneLink: Entry<String>?
    /// "Set time zone automatically".
    public var automaticZone: Entry<Bool>?
    /// The stored "selected city" entries, as one opaque blob the macOS layer can write back.
    public var cityKeys: Entry<Data>?
    public var locationServices: Entry<Bool>?
    /// The IPv6 configuration of each network service, by the service's name.
    public var ipv6Modes: [String: Entry<String>] = [:]
    public var computerName: Entry<String>?
    public var localHostName: Entry<String>?
    public var hostName: Entry<String>?
    /// The region format (the locale identifier, such as "zh_CN").
    public var regionFormat: Entry<String>?
    public var ipconfigVerbose: Entry<Bool>?
    /// The DNS setting of each physical network service the system DNS fix changed (0.4.4,
    /// `DNSFollow`), by the service's name. The only place an address of the user's is kept: it is
    /// needed to put the setting back. Left out of the file when empty, so that a record without
    /// it is the same bytes as before; a 0.4.3 helper keeps it whole (`unknownItems`).
    public var dnsServers: [String: DNSFollowEntry] = [:]
    /// Entries under "dnsServers" this version cannot read (a later version's setting), exactly as
    /// read, by service: written back unchanged, never acted on, never logged. Their services are
    /// the later version's (`keepDNS` refuses them).
    public private(set) var dnsUnreadable: [String: JSONValue] = [:]
    /// The region the Mac reported before the region fix changed it, and whether the kernel
    /// extension was there before (0.4.5, `DeviceRegion`). Written only when present: a record
    /// without it is the same bytes as before, and a 0.4.4 helper keeps it whole (`unknownItems`).
    public var deviceRegion: DeviceRegionEntry?
    /// A "deviceRegion" this version cannot read, exactly as read: written back unchanged while
    /// `deviceRegion` is `nil`, never acted on.
    public private(set) var deviceRegionUnreadable: JSONValue?
    /// Items a later version recorded that this one does not know (0.4.1, U15.1 H), exactly as
    /// read: written back unchanged, never interpreted, never put back by this version. Should the
    /// Mac go back to the later version, it finds its originals where it left them.
    public var unknownItems: [String: JSONValue] = [:]
    // 0.4.5 (workstream B): each written only when present, so that a record without them is the
    // same bytes as before; a 0.4.4 helper keeps them whole (`unknownItems`).
    /// ipconfig's "HideWiFiInfo" before `ipconfigVerboseOff` set it; no value: the key was not set.
    public var ipconfigHideWiFiInfo: Entry<Bool>?
    /// The network time server before `neutralTimeServer` changed it.
    public var timeServer: Entry<String>?
    /// The pf anchor of `routerAddressQueriesBlocked` and the token pf was enabled with (`RouterBlock`).
    public var routerBlock: RouterBlockEntry?
    /// The pinned DHCP lease of `localNetworkDetailsHidden` (`LeasePin`): the service's setup before.
    public var leasePin: LeasePinEntry?
    // 0.4.6 (workstream A): each written only when present, so that a record without them is the
    // same bytes as before; a 0.4.5 helper keeps them whole (`unknownItems`) and never acts on them
    // (`StopTakeBack` takes them back before such a helper starts).
    /// The pf anchor of `tunnelOutsideBlocked`, the token pf was enabled with and a captive-login
    /// pause (`TunnelGuard`).
    public var tunnelGuard: TunnelGuardEntry?
    /// Whether each Wi‑Fi interface was powered before `wifiOffWhileProtected` turned it off
    /// (`WiFiPower`), by BSD name. Left out of the file when empty.
    public var wifiPower: [String: Entry<Bool>] = [:]
    // 0.4.6 (workstream B): each written only when present, as those of 0.4.5; a 0.4.5 helper
    // keeps them whole (`unknownItems`) and never acts on them.
    /// The SMB server's NetBIOS name and description before `genericComputerName` first changed a
    /// name (netbiosd changes them by itself then); no value: the key was not set.
    public var smbNetBIOSName: Entry<String>?
    public var smbServerDescription: Entry<String>?
    /// The computer name and the local host name as they read when the SMB originals were recorded
    /// (0.4.6, round 7; `SMBRecordingNames`): what netbiosd derived the recorded values from, and
    /// derives its own from again once the names are back. Every restore judges the SMB keys by
    /// them (`HelperFixes.fixRecord`). Written only when present; forgotten with the last SMB entry.
    public var smbNamesAtRecording: SMBRecordingNames?
    /// The keys of Chrome's Local State a Chrome country reset removed, as they were before the
    /// first one (`ChromeCountryReset`).
    public var browserCountry: BrowserCountryEntry?
    /// The browsers' WebRTC policies before `browserWebRTCPolicy` changed them, one entry per key
    /// (`BrowserPolicyEntry`); left out of the file when empty. Entries this version cannot read
    /// (a later version's, or a domain or key it never writes) are kept as read in
    /// `browserPoliciesUnreadable`, written back, never acted on.
    public var browserPolicies: [BrowserPolicyEntry] = []
    public private(set) var browserPoliciesUnreadable: [JSONValue] = []

    public init() {}

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case zoneLink, automaticZone, cityKeys, locationServices, ipv6Modes, computerName, localHostName, hostName, regionFormat
        case ipconfigVerbose, dnsServers, deviceRegion
        case ipconfigHideWiFiInfo, timeServer, routerBlock, leasePin
        case tunnelGuard, wifiPower
        case smbNetBIOSName, smbServerDescription, browserCountry, browserPolicies
        case smbNamesAtRecording
    }

    /// One entry under "browserPolicies" as read: this version's, or one it cannot read.
    private enum ReadBrowserPolicy: Decodable {
        case known(BrowserPolicyEntry)
        case unknown(JSONValue)

        init(from decoder: Decoder) throws {
            if let entry = try? BrowserPolicyEntry(from: decoder) {
                self = .known(entry)
            } else {
                self = .unknown(try JSONValue(from: decoder))
            }
        }
    }

    /// One entry under "dnsServers" as read: this version's, or one it cannot read.
    private enum ReadDNSEntry: Decodable {
        case known(DNSFollowEntry)
        case unknown(JSONValue)

        init(from decoder: Decoder) throws {
            if let entry = try? DNSFollowEntry(from: decoder) {
                self = .known(entry)
            } else {
                self = .unknown(try JSONValue(from: decoder))
            }
        }
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A record from before a field existed lacks it: the field is "not recorded", never an error.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unknownItems = UnknownKeys.read(from: decoder, known: HelperOriginals.knownKeys)
        zoneLink = try container.decodeIfPresent(Entry<String>.self, forKey: .zoneLink)
        automaticZone = try container.decodeIfPresent(Entry<Bool>.self, forKey: .automaticZone)
        cityKeys = try container.decodeIfPresent(Entry<Data>.self, forKey: .cityKeys)
        locationServices = try container.decodeIfPresent(Entry<Bool>.self, forKey: .locationServices)
        ipv6Modes = try container.decodeIfPresent([String: Entry<String>].self, forKey: .ipv6Modes) ?? [:]
        computerName = try container.decodeIfPresent(Entry<String>.self, forKey: .computerName)
        localHostName = try container.decodeIfPresent(Entry<String>.self, forKey: .localHostName)
        hostName = try container.decodeIfPresent(Entry<String>.self, forKey: .hostName)
        regionFormat = try container.decodeIfPresent(Entry<String>.self, forKey: .regionFormat)
        ipconfigVerbose = try container.decodeIfPresent(Entry<Bool>.self, forKey: .ipconfigVerbose)
        // One this version cannot read (a later version's shape) is kept, unread, as it was.
        if container.contains(.deviceRegion) {
            if let entry = try? container.decode(DeviceRegionEntry.self, forKey: .deviceRegion) {
                deviceRegion = entry
            } else if let raw = try? container.decode(JSONValue.self, forKey: .deviceRegion) {
                deviceRegionUnreadable = raw
            }
        }
        // 0.4.5: an item of these a later version wrote in a form this one cannot read is kept as
        // it was (`unknownItems`) and never acted on, never makes the file unreadable.
        ipconfigHideWiFiInfo = HelperOriginals.readLater(container, .ipconfigHideWiFiInfo, into: &unknownItems)
        timeServer = HelperOriginals.readLater(container, .timeServer, into: &unknownItems)
        routerBlock = HelperOriginals.readLater(container, .routerBlock, into: &unknownItems)
        leasePin = HelperOriginals.readLater(container, .leasePin, into: &unknownItems)
        tunnelGuard = HelperOriginals.readLater(container, .tunnelGuard, into: &unknownItems)
        wifiPower = HelperOriginals.readLater(container, .wifiPower, into: &unknownItems) ?? [:]
        smbNetBIOSName = HelperOriginals.readLater(container, .smbNetBIOSName, into: &unknownItems)
        smbServerDescription = HelperOriginals.readLater(container, .smbServerDescription, into: &unknownItems)
        smbNamesAtRecording = HelperOriginals.readLater(container, .smbNamesAtRecording, into: &unknownItems)
        browserCountry = HelperOriginals.readLater(container, .browserCountry, into: &unknownItems)
        // Each entry on its own; a list that is no list is a later version's item, kept whole.
        if container.contains(.browserPolicies) {
            if let items = try? container.decode([ReadBrowserPolicy].self, forKey: .browserPolicies) {
                for item in items {
                    switch item {
                    case .known(let entry): browserPolicies.append(entry)
                    case .unknown(let value): browserPoliciesUnreadable.append(value)
                    }
                }
            } else if let raw = try? container.decode(JSONValue.self, forKey: .browserPolicies) {
                unknownItems[CodingKeys.browserPolicies.rawValue] = raw
            }
        }
        // Each entry on its own: one this version cannot read never makes the others, or the
        // file, unreadable.
        for (service, item) in try container.decodeIfPresent([String: ReadDNSEntry].self, forKey: .dnsServers) ?? [:] {
            switch item {
            case .known(let entry): dnsServers[service] = entry
            case .unknown(let value): dnsUnreadable[service] = value
            }
        }
    }

    // As the synthesized form wrote it up to 0.4.0, and then what a later version recorded.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(zoneLink, forKey: .zoneLink)
        try container.encodeIfPresent(automaticZone, forKey: .automaticZone)
        try container.encodeIfPresent(cityKeys, forKey: .cityKeys)
        try container.encodeIfPresent(locationServices, forKey: .locationServices)
        try container.encode(ipv6Modes, forKey: .ipv6Modes)
        try container.encodeIfPresent(computerName, forKey: .computerName)
        try container.encodeIfPresent(localHostName, forKey: .localHostName)
        try container.encodeIfPresent(hostName, forKey: .hostName)
        try container.encodeIfPresent(regionFormat, forKey: .regionFormat)
        try container.encodeIfPresent(ipconfigVerbose, forKey: .ipconfigVerbose)
        if !dnsServers.isEmpty || !dnsUnreadable.isEmpty {
            var entries = container.nestedContainer(keyedBy: AnyCodingKey.self, forKey: .dnsServers)
            for (service, value) in dnsUnreadable where dnsServers[service] == nil { try entries.encode(value, forKey: AnyCodingKey(service)) }
            for (service, entry) in dnsServers { try entries.encode(entry, forKey: AnyCodingKey(service)) }
        }
        if let entry = deviceRegion {
            try container.encode(entry, forKey: .deviceRegion)
        } else if let raw = deviceRegionUnreadable {
            try container.encode(raw, forKey: .deviceRegion)
        }
        try container.encodeIfPresent(ipconfigHideWiFiInfo, forKey: .ipconfigHideWiFiInfo)
        try container.encodeIfPresent(timeServer, forKey: .timeServer)
        try container.encodeIfPresent(routerBlock, forKey: .routerBlock)
        try container.encodeIfPresent(leasePin, forKey: .leasePin)
        try container.encodeIfPresent(tunnelGuard, forKey: .tunnelGuard)
        if !wifiPower.isEmpty { try container.encode(wifiPower, forKey: .wifiPower) }
        try container.encodeIfPresent(smbNetBIOSName, forKey: .smbNetBIOSName)
        try container.encodeIfPresent(smbServerDescription, forKey: .smbServerDescription)
        try container.encodeIfPresent(smbNamesAtRecording, forKey: .smbNamesAtRecording)
        try container.encodeIfPresent(browserCountry, forKey: .browserCountry)
        if !browserPolicies.isEmpty || !browserPoliciesUnreadable.isEmpty {
            var list = container.nestedUnkeyedContainer(forKey: .browserPolicies)
            for entry in browserPolicies { try list.encode(entry) }
            for value in browserPoliciesUnreadable { try list.encode(value) }
        }
        // An item of these that could not be read is written back as it was, unless this version
        // recorded one of its own since.
        var later = unknownItems
        let written: [(CodingKeys, Bool)] = [(.ipconfigHideWiFiInfo, ipconfigHideWiFiInfo != nil), (.timeServer, timeServer != nil),
                                             (.routerBlock, routerBlock != nil), (.leasePin, leasePin != nil),
                                             (.tunnelGuard, tunnelGuard != nil), (.wifiPower, !wifiPower.isEmpty),
                                             (.smbNetBIOSName, smbNetBIOSName != nil), (.smbServerDescription, smbServerDescription != nil),
                                             (.smbNamesAtRecording, smbNamesAtRecording != nil),
                                             (.browserCountry, browserCountry != nil),
                                             (.browserPolicies, !browserPolicies.isEmpty || !browserPoliciesUnreadable.isEmpty)]
        for (key, present) in written where present { later[key.rawValue] = nil }
        try UnknownKeys.write(later, to: encoder, known: HelperOriginals.knownKeys.subtracting(later.keys))
    }

    /// One item of 0.4.5's, read on its own: one in a form this version cannot read goes, as read,
    /// into `unknown`, and reads as not recorded.
    private static func readLater<T: Decodable>(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys,
                                                into unknown: inout [String: JSONValue]) -> T? {
        guard container.contains(key) else { return nil }
        if let value = try? container.decode(T.self, forKey: key) { return value }
        if let raw = try? container.decode(JSONValue.self, forKey: key) { unknown[key.rawValue] = raw }
        return nil
    }

    /// Records `value` as the original of an item unless one is recorded already. Returns
    /// whether it was recorded now.
    @discardableResult
    public mutating func keep<Value: Codable & Equatable & Sendable>(_ item: WritableKeyPath<HelperOriginals, Entry<Value>?>,
                                                                     _ value: Value?, at time: Timestamp) -> Bool {
        guard self[keyPath: item] == nil else { return false }
        self[keyPath: item] = Entry(value: value, at: time)
        return true
    }

    /// The same for the IPv6 configuration of one network service.
    @discardableResult
    public mutating func keepIPv6Mode(_ mode: String?, service: String, at time: Timestamp) -> Bool {
        guard ipv6Modes[service] == nil else { return false }
        ipv6Modes[service] = Entry(value: mode, at: time)
        return true
    }

    /// The same for the power of one Wi‑Fi interface (0.4.6). Never while a later version's item of
    /// the same name is on record: its originals are its own.
    @discardableResult
    public mutating func keepWiFiPower(_ on: Bool, interface: String, at time: Timestamp) -> Bool {
        guard unknownItems["wifiPower"] == nil, wifiPower[interface] == nil else { return false }
        wifiPower[interface] = Entry(value: on, at: time)
        return true
    }

    /// Drops an original once it has been put back: the next change records the Mac as it is then.
    public mutating func forget<Value: Codable & Equatable & Sendable>(_ item: WritableKeyPath<HelperOriginals, Entry<Value>?>) {
        self[keyPath: item] = nil
    }

    public mutating func forgetIPv6Mode(service: String) {
        ipv6Modes[service] = nil
    }

    /// Records the DNS setting of one service before the system DNS fix changes it (0.4.4): the
    /// original only when there is no entry, never over one; with an entry, the value the fix sets
    /// now, the one it set before kept among the earlier ones (`DNSFollowEntry.earlierOurs`) until
    /// a reading shows the new one in place: a write that fails leaves the earlier one on the
    /// service, and that is still the fix's own. A change back to the original keeps the entry
    /// too: it goes only once a reading shows the original (`DNSFollow.reconcile`, a restore),
    /// never before the write. Never for a service whose entry is a later version's
    /// (`dnsUnreadable`), nor one the user changed while the fix stood (`leftAlone`), nor one of
    /// another network location than `location`, the one the original was read in
    /// (`DNSFollowEntry.location`); an entry recorded before the location was known takes it on.
    /// Returns whether the record changed (it is then saved before the write).
    @discardableResult
    public mutating func keepDNS(service: String, original: DNSSetting, ours: DNSSetting, at time: Timestamp,
                                 location: String? = nil) -> Bool {
        guard dnsUnreadable[service] == nil else { return false }
        let ours = ours.normalized
        guard var entry = dnsServers[service] else {
            let original = original.normalized
            guard original != ours else { return false }
            dnsServers[service] = DNSFollowEntry(original: original, ours: ours, at: time, location: location)
            return true
        }
        guard !entry.leftAlone else { return false }
        var located = false
        if entry.location == nil, let location = location {
            entry.location = location
            located = true
        }
        guard entry.location == location else { return false }
        guard entry.ours != ours else {
            if located { dnsServers[service] = entry }
            return located
        }
        // Each once, and none ever dropped: when writes fail, the value in place is the last one
        // that took, the oldest here. The list empties as soon as a reading shows `ours` (but for
        // the values on this Mac, `DNSFollow.reconcile`), and holds each value at most once, so it
        // never grows past the distinct targets of a run of failed writes.
        var earlier = entry.earlierOurs.filter { $0 != ours && $0 != entry.ours }
        earlier.append(entry.ours)
        entry.earlierOurs = earlier
        entry.ours = ours
        dnsServers[service] = entry
        return true
    }

    /// The entry of one browser policy key (0.4.6), `nil` when none is on record.
    public func browserPolicy(domain: String, key: String) -> BrowserPolicyEntry? {
        browserPolicies.first { $0.domain == domain && $0.key == key }
    }

    /// Records a browser policy key before `browserWebRTCPolicy` changes it (0.4.6): the original
    /// only when there is no entry, never over one; with an entry, the value the fix sets now, the
    /// one it set before kept among the earlier ones (a write that fails leaves that one in place,
    /// and it is still the fix's own). Only the keys the fix writes (`BrowserPolicy.knownKeys`).
    /// Returns whether the record changed (it is then saved before the write).
    @discardableResult
    public mutating func keepBrowserPolicy(domain: String, key: String, original: PlistValue?, ours: PlistValue,
                                           at time: Timestamp) -> Bool {
        guard BrowserPolicy.knownKeys.contains(BrowserPolicy.Key(domain: domain, key: key)) else { return false }
        // A key a later version holds is its own (review of 0.4.6), as `keepDNS` leaves a service
        // of `dnsUnreadable`: a second entry here would be the one a later version reads first.
        guard !browserPolicyIsLaterVersions(domain: domain, key: key) else { return false }
        guard let index = browserPolicies.firstIndex(where: { $0.domain == domain && $0.key == key }) else {
            guard original != ours else { return false }
            browserPolicies.append(BrowserPolicyEntry(domain: domain, key: key, original: original, ours: ours, at: time))
            return true
        }
        var entry = browserPolicies[index]
        guard entry.ours != ours else { return false }
        entry.earlierOurs = entry.earlierOurs.filter { $0 != ours && $0 != entry.ours } + [entry.ours]
        entry.ours = ours
        browserPolicies[index] = entry
        return true
    }

    /// Whether a later version's entry, which this version cannot read, names this key, or the
    /// whole list is a later version's (kept in `unknownItems`).
    func browserPolicyIsLaterVersions(domain: String, key: String) -> Bool {
        if unknownItems[CodingKeys.browserPolicies.rawValue] != nil { return true }
        return browserPoliciesUnreadable.contains { value in
            guard case .object(let fields) = value else { return false }
            return fields["domain"] == .string(domain) && fields["key"] == .string(key)
        }
    }

    public mutating func forgetBrowserPolicy(domain: String, key: String) {
        browserPolicies.removeAll { $0.domain == domain && $0.key == key }
    }

    public mutating func forgetDNS(service: String) {
        dnsServers[service] = nil
    }

    /// Forgets every DNS entry of this version's; a later version's stay.
    public mutating func forgetAllDNS() {
        dnsServers = [:]
    }

    /// Notes that the user changed this service's DNS while the fix stood: it is never written again
    /// (`HelperFixes.originalsKept`) and has nothing to put back (`HelperFixes.fixRecord`) until the
    /// next restore forgets it, or a reading shows a value of the fix's on it again
    /// (`DNSFollow.reconcile`): it is then the fix's again.
    public mutating func markDNSLeftAlone(service: String) {
        dnsServers[service]?.leftAlone = true
    }

    /// The zone the Mac was in before the helper: the real zone. Read from the recorded link the
    /// way the system zone is read everywhere else (what follows "/zoneinfo/"); `nil` when no
    /// link is on record or it has another form.
    public var zone: ZoneID? {
        guard let link = zoneLink?.value, let range = link.range(of: "/zoneinfo/") else { return nil }
        let name = String(link[range.upperBound...])
        return name.isEmpty ? nil : name
    }

    /// The names of the items on record, never their values.
    var recordedItems: [String] {
        var items: [String] = []
        if zoneLink != nil { items.append("zoneLink") }
        if automaticZone != nil { items.append("automaticZone") }
        if cityKeys != nil { items.append("cityKeys") }
        if locationServices != nil { items.append("locationServices") }
        if !ipv6Modes.isEmpty { items.append("ipv6Modes(\(ipv6Modes.count))") }
        if computerName != nil { items.append("computerName") }
        if localHostName != nil { items.append("localHostName") }
        if hostName != nil { items.append("hostName") }
        if regionFormat != nil { items.append("regionFormat") }
        if ipconfigVerbose != nil { items.append("ipconfigVerbose") }
        // One word for them all: a service's name is the user's, and how many says nothing more.
        if !dnsServers.isEmpty || !dnsUnreadable.isEmpty { items.append("systemDNS") }
        if deviceRegion != nil || deviceRegionUnreadable != nil { items.append("deviceRegion") }
        if ipconfigHideWiFiInfo != nil { items.append("ipconfigHideWiFiInfo") }
        if timeServer != nil { items.append("timeServer") }
        if routerBlock != nil { items.append("routerBlock") }
        if leasePin != nil { items.append("leasePin") }
        if tunnelGuard != nil { items.append("tunnelGuard") }
        // One word for them all: how many interfaces says nothing more.
        if !wifiPower.isEmpty { items.append("wifiPower") }
        // Counted, never named or shown: they are a later version's.
        if !unknownItems.isEmpty { items.append("unknown(\(unknownItems.count))") }
        return items
    }

    public var description: String {
        let items = recordedItems
        return "originals: " + (items.isEmpty ? "none" : items.joined(separator: ", "))
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum HelperRecordError: Error, Equatable, Sendable {
    /// Written by a newer helper: not interpreted, and not to be overwritten.
    case newerSchema(Int)
}

/// Everything the helper keeps, in one file only root can read or write (0600). Nothing of it
/// leaves the helper except through `HelperStatus`, which is built to carry none of the originals
/// and nothing of the fingerprint.
public struct HelperRecord: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// 2 added the owner, the Preboot original, the zone guard's history, the frozen processes and
    /// the confirmed pair. A helper of schema 1 must not read such a record: writing it back would
    /// lose the list of stopped processes, which would then never be continued.
    public static let currentSchema = 2

    public enum Following: String, Codable, Sendable, CaseIterable {
        /// Exits the agent measures are taken.
        case following
        /// More than one region change within an hour: no exit is taken until an administrator
        /// resets it.
        case stopped
        /// An administrator fixed the zone: no exit is taken until that is cleared.
        case manual
    }

    public var schemaVersion = HelperRecord.currentSchema
    public var originals = HelperOriginals()
    public var home: HomeFingerprint03?
    public var protectedApps: [ProtectedApp] = []
    /// Protection as a whole; switching it needs an administrator.
    public var enabled = true
    /// The zone the system is to be in, in this Mac's spelling. `nil` until one is accepted.
    public var acceptedZone: ZoneID?
    public var following: Following = .following
    /// When `following` last changed.
    public var followingSince: Timestamp?
    /// When the accepted zone moved from one exit region to another, as far as it still counts.
    public var regionChanges: [Timestamp] = []
    /// The user the helper serves and whose apps it freezes, as the installer recorded it (the
    /// uid that ran sudo), whoever is at the console.
    public var ownerUID: UInt32?
    /// The link text of the Preboot volume's copy of the zone before the helper's first change.
    /// For the report only ("cannot be hidden on this Mac"): the helper never writes that copy.
    public var prebootOriginal: HelperOriginals.Entry<String>?
    /// When the zone guard put the accepted zone back (`ZoneGuard`), since the accepted zone last
    /// changed or an administrator last acted.
    public var zoneGuardRewrites: [Timestamp] = []
    /// The processes the helper stopped, by pid and start time, so that a helper that restarts
    /// continues exactly those.
    public var frozen: [FrozenRecord] = []
    /// The client's node and the accepted zone the agent last confirmed the exit with, and when it
    /// first did (`LockExit`): what the fast thaw after a wake or a change of the network goes by.
    public var confirmedPair: ConfirmedPair?
    /// When following last resumed by itself after it had stopped, and how long it had waited
    /// (`HelperPolicy.resumeIfDue`, 0.4.0): a stop soon after waits longer. `nil` until it has.
    public var followResume: FollowResume?

    public init() {}

    /// Following stopped after too many region changes; an administrator resets it
    /// (`HelperPolicy.manual(nil, ...)`), or it resumes by itself (`HelperPolicy.resumeIfDue`).
    public var stoppedFollowing: Bool { following == .stopped }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, originals, home, protectedApps, enabled, acceptedZone, following, followingSince, regionChanges
        case ownerUID, prebootOriginal, zoneGuardRewrites, frozen, confirmedPair, followResume
    }

    // Fields a file lacks get their defaults. A file from a newer helper is refused rather than
    // read: what it recorded may mean something this version does not know, and writing it back
    // would lose the originals.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? HelperRecord.currentSchema
        guard schema <= HelperRecord.currentSchema else { throw HelperRecordError.newerSchema(schema) }
        // An older record, once read, is this version's: written back, it says so, and a helper of
        // the older schema will not read what it would lose.
        schemaVersion = HelperRecord.currentSchema
        originals = try container.decodeIfPresent(HelperOriginals.self, forKey: .originals) ?? HelperOriginals()
        home = try container.decodeIfPresent(HomeFingerprint03.self, forKey: .home)
        protectedApps = try container.decodeIfPresent([AppWire].self, forKey: .protectedApps)?.map(\.app) ?? []
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        acceptedZone = try container.decodeIfPresent(ZoneID.self, forKey: .acceptedZone)
        // A state that cannot be read is taken as stopped: following resumes only when an
        // administrator says so, never by accident.
        var followingUnreadable = false
        if container.contains(.following) {
            let read = try? container.decode(Following.self, forKey: .following)
            followingUnreadable = read == nil
            following = read ?? .stopped
        }
        followingSince = try container.decodeIfPresent(Timestamp.self, forKey: .followingSince)
        // Such a stop has no time it began: nothing resumes it by itself (`HelperPolicy.resumeIfDue`).
        if followingUnreadable { followingSince = nil }
        regionChanges = (try container.decodeIfPresent([Timestamp].self, forKey: .regionChanges) ?? []).filter(\.isFinite)
        // What a record of schema 1 lacks reads as nothing recorded.
        ownerUID = try container.decodeIfPresent(UInt32.self, forKey: .ownerUID)
        prebootOriginal = try container.decodeIfPresent(HelperOriginals.Entry<String>.self, forKey: .prebootOriginal)
        zoneGuardRewrites = (try container.decodeIfPresent([Timestamp].self, forKey: .zoneGuardRewrites) ?? []).filter(\.isFinite)
        frozen = try container.decodeIfPresent([FrozenRecord].self, forKey: .frozen) ?? []
        // A pair that cannot be read is no pair: without one the exit waits for the agent to
        // confirm it, which is the cautious way, and the rest of the record is still read.
        confirmedPair = (try? container.decodeIfPresent(ConfirmedPair.self, forKey: .confirmedPair)) ?? nil
        followResume = (try? container.decodeIfPresent(FollowResume.self, forKey: .followResume)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(originals, forKey: .originals)
        try container.encodeIfPresent(home, forKey: .home)
        try container.encode(protectedApps.map { AppWire($0) }, forKey: .protectedApps)
        try container.encode(enabled, forKey: .enabled)
        try container.encodeIfPresent(acceptedZone, forKey: .acceptedZone)
        try container.encode(following, forKey: .following)
        try container.encodeIfPresent(followingSince, forKey: .followingSince)
        try container.encode(regionChanges, forKey: .regionChanges)
        try container.encodeIfPresent(ownerUID, forKey: .ownerUID)
        try container.encodeIfPresent(prebootOriginal, forKey: .prebootOriginal)
        try container.encode(zoneGuardRewrites, forKey: .zoneGuardRewrites)
        try container.encode(frozen, forKey: .frozen)
        try container.encodeIfPresent(confirmedPair, forKey: .confirmedPair)
        try container.encodeIfPresent(followResume, forKey: .followResume)
    }

    /// The record from its file. Throws `HelperRecordError.newerSchema` for a newer helper's file:
    /// the caller then leaves the file alone and changes nothing.
    public static func decode(_ data: Data) throws -> HelperRecord {
        try StateCoding.decode(HelperRecord.self, from: data)
    }

    /// The file's content, in the format of every other file the tool writes.
    public func encoded() throws -> Data {
        try StateCoding.encode(self)
    }

    public var description: String {
        let parts = [
            "schema \(schemaVersion)",
            enabled ? "protection on" : "protection off",
            following.rawValue,
            acceptedZone == nil ? "no zone accepted" : "a zone accepted",
            "\(protectedApps.count) protected apps",
            home?.description ?? "no home fingerprint",
            originals.description,
            "\(regionChanges.count) region changes on record",
            ownerUID == nil ? "no owner" : "an owner",
            prebootOriginal == nil ? "no Preboot original" : "the Preboot original recorded",
            "\(zoneGuardRewrites.count) zone guard rewrites",
            "\(frozen.count) frozen processes",
            confirmedPair == nil ? "no confirmed pair" : "a confirmed pair",
        ]
        return "helper record (" + parts.joined(separator: "; ") + ")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - The policy

public enum HelperPolicy {
    /// At most `regionChangesPerWindow` region changes within this many seconds; one more stops
    /// following. Each change of the system zone can be seen by every running app (and leaves
    /// its trace in the link's ctime), and an exit that keeps changing region is one to pin to a
    /// node, not to follow.
    public static let regionChangeWindow: Double = 3600
    public static let regionChangesPerWindow = 1

    /// Takes or refuses one submission; the rules and their order are at the top of this file.
    /// `record` changes only when a zone is accepted, or when following stops.
    ///
    /// `daemonVouches` is the helper's own word on a VPN with its own daemon
    /// (`DaemonVPNPolicy.vouchesForExit`): without it, evidence `.daemonExit` shows nothing.
    public static func consider(_ proposal: ExitProposalSubmission, record: inout HelperRecord, now: Timestamp,
                                catalog: ZoneCatalog, daemonVouches: Bool = false) -> HelperVerdict {
        guard record.enabled else { return .refuse(.disabled) }
        guard isInternetAddress(proposal.ip) else { return .refuse(.invalidAddress) }
        if record.home?.matches(ip: proposal.ip) == true { return .refuse(.homeNetwork) }
        guard proposal.evidence != .direct else { return .refuse(.evidenceDirect) }
        guard let zone = catalog.canonicalize(proposal.zone) else { return .refuse(.invalidZone) }
        // An exit in the zone the Mac was in may well be home: taking it would put the real zone
        // back, and finding it "unchanged" (the accepted zone is the Mac's own) would let the
        // protected apps run on it. It is taken only when something shows another network: the
        // client listed the echo as going through a node, or the fingerprint knows home addresses
        // of the address's family and (rule 3) this one is none of them. (Every exit the agent
        // measures is IPv4; an IPv4 fingerprint says nothing about an IPv6 address.)
        let throughNode = proposal.evidence == .throughNode || (proposal.evidence == .daemonExit && daemonVouches)
        if let own = record.originals.zone, ZoneCatalog.equivalent(own, zone), !throughNode,
           record.home?.knows(proposal.ip.family) != true {
            return .refuse(.homeZone)
        }
        // The zone in effect, under whatever name: nothing would change.
        if let accepted = record.acceptedZone, ZoneCatalog.equivalent(accepted, zone) { return .refuse(.unchanged) }
        guard record.originals.zoneLink != nil else { return .refuse(.originalNotRecorded) }
        switch record.following {
        case .manual: return .refuse(.manualZone)
        case .stopped: return .refuse(.followingStopped)
        case .following: break
        }
        // The first zone ever accepted is no change of exit region. A change counts while it is
        // less than the window away from now, on either side: a clock stepped back a little (a
        // time server after a wake) must not let a second change through within the hour. One
        // recorded further "after now" than that cannot be placed: it no longer counts, rather
        // than holding every change back until the clock catches up with it.
        if record.acceptedZone != nil {
            let recent = record.regionChanges.filter { abs(now - $0) < regionChangeWindow }
            if recent.count >= regionChangesPerWindow {
                record.following = .stopped
                record.followingSince = now
                return .refuse(.tooManyRegionChanges)
            }
            record.regionChanges = recent + [now]
        }
        record.acceptedZone = zone
        // Another zone to guard: the guard's count starts again (`ZoneGuard`). The node the old
        // zone was confirmed with says nothing about the new one.
        record.zoneGuardRewrites = []
        record.confirmedPair = nil
        return .accept(zone)
    }

    public enum ManualOutcome: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        /// The zone, in this Mac's spelling, is the accepted zone and exits are not followed.
        case fixed(ZoneID)
        /// Exits are followed (again).
        case following
        case refused(RefusalReason)

        public var description: String {
            switch self {
            case .fixed: return "fixed a zone"
            case .following: return "following"
            case .refused(let reason): return "refused: \(reason.rawValue)"
            }
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// An administrator's zone. A zone makes it the accepted zone and suspends following; `nil`
    /// clears it and is also the reset after following stopped: following resumes and the region
    /// changes of the hour are forgiven, or the next change would stop it again. The
    /// administrator's own choice is no region change and is not counted. Either way it is an
    /// administrator's word, which ends the zone guard's alarm (`ZoneGuard`). A zone of their own
    /// drops the confirmed pair unless the pair names that zone. The caller has checked the
    /// authorisation.
    public static func manual(_ zone: ZoneID?, record: inout HelperRecord, now: Timestamp, catalog: ZoneCatalog) -> ManualOutcome {
        guard let wanted = zone else {
            // An administrator's word: the zone guard may put the accepted zone back again.
            record.zoneGuardRewrites = []
            guard record.following != .following else { return .following }
            record.following = .following
            record.followingSince = now
            record.regionChanges = []
            return .following
        }
        guard let canonical = catalog.canonicalize(wanted) else { return .refused(.invalidZone) }
        guard record.originals.zoneLink != nil else { return .refused(.originalNotRecorded) }
        if let pair = record.confirmedPair, !ZoneCatalog.equivalent(pair.zone, canonical) { record.confirmedPair = nil }
        record.acceptedZone = canonical
        record.following = .manual
        record.followingSince = now
        record.zoneGuardRewrites = []
        return .fixed(canonical)
    }

    /// What `restoreAll` does to the record. No zone is accepted any more, the region changes are
    /// forgiven and following starts again, the node the exit was confirmed with is forgotten, and
    /// the zone guard starts afresh (an administrator acted). The originals are not touched here:
    /// the helper puts them back one by one and forgets each once it is back
    /// (`HelperOriginals.forget`), so that one that could not be put back is still on record. The
    /// Preboot original is never put back (the helper does not write that copy) and stays for
    /// the report. Protection stays on or off as it was (`setEnabled` switches it), and the
    /// stopped processes are the executor's to continue and drop.
    public static func restoreAll(record: inout HelperRecord, now: Timestamp) {
        record.acceptedZone = nil
        record.regionChanges = []
        if record.following != .following {
            record.following = .following
            record.followingSince = now
        }
        record.confirmedPair = nil
        record.zoneGuardRewrites = []
    }

    /// Whether a service on the internet can have seen this address as the sender: not one of the
    /// ranges that never leave a network (private, shared address space, loopback, link-local,
    /// benchmarking, protocol assignments), nor multicast or reserved; for IPv6, global unicast
    /// (2000::/3). The documentation ranges pass: they are not routed, so no exit has one.
    public static func isInternetAddress(_ address: IPAddress) -> Bool {
        let b = address.bytes
        switch address.family {
        case .ipv4:
            switch b[0] {
            case 0, 10, 127: return false
            case 100 where b[1] & 0xC0 == 64: return false          // 100.64.0.0/10
            case 169 where b[1] == 254: return false                // 169.254.0.0/16
            case 172 where b[1] & 0xF0 == 16: return false          // 172.16.0.0/12
            case 192 where b[1] == 168: return false                // 192.168.0.0/16
            case 192 where b[1] == 0 && b[2] == 0: return false     // 192.0.0.0/24
            case 198 where b[1] & 0xFE == 18: return false          // 198.18.0.0/15
            case 224...255: return false                            // multicast, reserved, broadcast
            default: return true
            }
        case .ipv6:
            return b[0] & 0xE0 == 0x20
        }
    }

    /// Whether `path` names an application bundle in /Applications, in the user's own
    /// ~/Applications, or in one of Apple's own app folders (`FreezeScope.appleAppDirectories`:
    /// /System/Applications, where Mail and the like live, and the cryptex Safari runs from):
    /// absolute, in plain form (no empty, "." or ".." component, so it cannot climb out of the
    /// folder), no control characters, at most `HelperChannel.maxPathBytes`, ending in a ".app"
    /// component. Compared byte by byte: "/Applications2" is not "/Applications". A home that is
    /// not a plain absolute path needs no check of its own: no plain path begins with a folder made
    /// from it. Whether a copy in an Apple folder is root's is for the helper to check on the file.
    public static func isApplicationPath(_ path: String, userHome: String) -> Bool {
        guard path.utf8.count <= HelperChannel.maxPathBytes, isPlainAbsolutePath(path) else { return false }
        guard let name = path.utf8.split(separator: UInt8(ascii: "/")).last, name.count > 4,
              name.suffix(4).elementsEqual(".app".utf8) else { return false }
        let folders = ["/Applications/", userHome + "/Applications/"] + FreezeScope.appleAppDirectories.map { $0 + "/" }
        return folders.contains { path.utf8.starts(with: $0.utf8) }
    }

    /// The protected app with the real paths the helper resolved (`realpath`) when it was
    /// protected, or `nil` when they are not ones it may freeze by: the bundle must lie where an
    /// app may (`isApplicationPath`), and the executable inside that bundle, under its Contents. An
    /// executable that resolves elsewhere (a link to a program in /usr/local, say) would point the
    /// freeze at whatever runs that program. Resolved once, here, and never at freeze time.
    public static func resolved(_ app: ProtectedApp, bundle: String, executable: String, userHome: String) -> ProtectedApp? {
        let contents = bundle + "/Contents/"
        guard isApplicationPath(bundle, userHome: userHome), executable.utf8.count <= HelperChannel.maxPathBytes,
              isPlainAbsolutePath(executable), executable.utf8.count > contents.utf8.count,
              executable.utf8.starts(with: contents.utf8) else { return nil }
        var resolved = app
        resolved.resolvedBundlePath = bundle
        resolved.resolvedExecutable = executable
        return resolved
    }

    private static func isPlainAbsolutePath(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard bytes.first == UInt8(ascii: "/"), !bytes.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return false }
        guard bytes.count > 1 else { return true }
        return bytes.dropFirst().split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.elementsEqual(".".utf8) && !part.elementsEqual("..".utf8)
        }
    }

    /// Apps that are never frozen, wherever they are found. Finder, the Dock, the login window and
    /// the menu bar run the session. System Settings is where the user clears the reasons only
    /// they can clear (Location Services, Login Items): the window's one-click ways open it, and a
    /// frozen one would keep the lock from ever lifting.
    public static let neverProtected: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver", "com.apple.systempreferences",
    ]

    /// Whether an app may be on the protected list: never ZoneCloak itself, never a VPN client
    /// (freezing the client would cut the tunnel the protection is about), never one of
    /// `neverProtected`. Bundle identifiers are compared without regard to case, as the system does.
    public static func isProtectable(_ bundleID: BundleID) -> Bool {
        let id = bundleID.lowercased()
        guard !id.hasPrefix(Service.ownBundlePrefix), !neverProtected.contains(id) else { return false }
        return !ClientCatalog.all.contains { client in client.bundleIDs.contains { $0.lowercased() == id } }
    }
}

// MARK: - What the helper says about itself

/// Where one fix stands, for the window.
public enum FixStatus: String, CaseIterable, Codable, Sendable {
    /// Done, and still in place.
    case applied
    /// It cannot be done on this Mac (SIP refused the write, or it did not take): the window gives
    /// the one-click way to do it by hand.
    case cannotOnThisMac
    /// Not asked for, or no longer carried out.
    case notWanted
    /// Asked for and not done yet (it waits for its moment: the exit's country, a network with IPv4).
    case pending
}

/// What this Mac shows whatever the helper does, for the window's "cannot be hidden on this Mac".
/// A closed set without values: the window says what each one is, never which zone or city.
public enum CannotHide: String, CaseIterable, Codable, Sendable {
    /// Any app can see that a system helper is installed and running (its launch daemon, its process).
    case helperVisible
    /// The time zone link's change time tells apps when the zone last changed.
    case linkChangeTime
    /// The Preboot volume's copy of the zone still names an earlier zone (SIP keeps it from the helper).
    case prebootStale
    /// The unified log keeps the UTC offset of every earlier entry.
    case unifiedLogOffsets
    /// The stored city came back after it was removed.
    case cityKeysReturned
    /// Location Services could not be turned off on this Mac.
    case locationServicesStillOn
    /// A protected app's web content runs outside the coalition the helper could read: it keeps
    /// running while the app is frozen.
    case webContentNotFrozen

    /// Without repeats, in the order of the cases.
    public static func ordered<S: Sequence>(_ items: S) -> [CannotHide] where S.Element == CannotHide {
        let wanted = Set(items)
        return allCases.filter(wanted.contains)
    }
}

/// The answer to `HelperRequest.status`: what the agent's window shows. Built from the record by
/// copying what may leave the helper: never an original, the real zone, the fingerprint or
/// anything of it, and never the owner. The accepted zone is what the system zone is set to,
/// which every app can read anyway; the exit's zone is the window's only.
public struct HelperStatus: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var protocolVersion: Int
    public var enabled: Bool
    public var following: HelperRecord.Following
    public var followingSince: Timestamp?
    public var acceptedZone: ZoneID?
    public var protectedApps: [ProtectedApp]
    /// Whether a home network is known (one of either family). Without one, exits in the Mac's
    /// own zone are refused unless the client shows them going through a node, which the window
    /// has to be able to explain.
    public var homeKnown: Bool
    /// The lock as the helper decided it last: frozen or not, and why.
    public var lock: LockState
    /// The exit as the helper composed it (`LockExit`). Its zone is shown in the window only.
    public var exit: ExitState
    /// Each fix and where it stands.
    public var fixes: [FixID: FixStatus]
    /// What cannot be hidden on this Mac, in the order of the cases.
    public var cannotHide: [CannotHide]
    /// The verdicts of the helper's last read-only self-test, by check (`selfTestFields` says
    /// what a name and a verdict may be: short words, never a value); `nil` when it has none to
    /// give. The window's self-test page reads them.
    public var selfTest: [String: String]?
    /// Whether the session is ending (`HelperSessionState`): the lock is suspended then and names
    /// no reason, so it says nothing about where traffic leaves this Mac; no agent may take it for a
    /// clear path (review: agent-gate-open-during-session-ending). On the wire only when true.
    public var sessionEnding: Bool
    /// Whether the zone guard has stopped putting the accepted zone back for now: something set
    /// the zone back again and again (`ZoneGuard`, the alarm). The window says so and what to do
    /// (field review HELPER-SIP-3, LOCK-5). On the wire only when true.
    public var zoneGuardAlarm: Bool
    /// The helper proves updates against a test trust root that root put into its folder
    /// (`HelperUpdate.testTrustFile`, CI only) instead of the published one: the window says in
    /// red that this Mac should only be a test machine. On the wire only when true.
    public var testTrust: Bool
    /// Where the region fix's kernel extension stands (0.4.5, `DeviceRegion`), for the window's
    /// steps. On the wire only while the region fix is wanted or still on record: only a 0.4.5
    /// agent can make it so, and a 0.4.4 agent, which decodes the status strictly, never gets it.
    public var regionKext: KextState?
    /// Whether the physical network's router answered the helper's one NAT-PMP request for the
    /// public address (0.4.5, `NATPMP`): `nil` when not asked (the router block in effect, no
    /// router) or when the agent may not read the field (`FixVersions.agentReads`, `StatusField`).
    /// A word, never the address. On the wire only when set.
    public var routerAnswers: Bool?
    /// What the tunnel guard waits for (0.4.6, `TunnelGuard.waitReason`): `nil` while it is in
    /// effect or not wanted. A word from a closed set, never an interface or an address. On the
    /// wire only when set, and only for an agent that reads it (`StatusField.tunnelGuard`).
    public var tunnelGuard: TunnelGuardWait?
    /// What Wi‑Fi off waits for (0.4.6, `WiFiPower.waitReason`), as `tunnelGuard`.
    public var wifiPower: WiFiPowerWait?
    /// Whether a wired (not Wi‑Fi) network has an address and the default route now (0.4.6,
    /// `WiFiPower.blocker`): the window does not offer Wi‑Fi off without one. `nil` when not read.
    /// On the wire only when set, and only for an agent that reads it.
    public var wiredNetwork: Bool?
    /// When the tunnel guard's apply that waits for its confirmation was loaded (0.4.6,
    /// `TunnelGuardMemory.appliedAt`): the agent measures the exit at once when it sees a time it
    /// has not seen, and proposes it again (`ExitFollowEvent.freshCheck`), so that the helper hears
    /// of a measurement made through the guard. A time, never an address or an interface. On the
    /// wire only while an apply waits, and only for an agent that reads it
    /// (`StatusField.tunnelGuardApplied`).
    public var tunnelGuardApplied: Timestamp?

    /// The most checks a self-test reports, and the longest name of a check or a verdict.
    public static let maxSelfTestChecks = 16
    public static let maxSelfTestWord = 32

    public init(record: HelperRecord, lock: LockState, exit: ExitState, fixes: [FixID: FixStatus], cannotHide: [CannotHide],
                selfTest: [String: String]? = nil, sessionEnding: Bool = false, zoneGuardAlarm: Bool = false, testTrust: Bool = false,
                regionKext: KextState? = nil) {
        protocolVersion = HelperChannel.protocolVersion
        enabled = record.enabled
        following = record.following
        followingSince = record.followingSince
        acceptedZone = record.acceptedZone
        protectedApps = record.protectedApps
        homeKnown = record.home.map { $0.knows(.ipv4) || $0.knows(.ipv6) } ?? false
        self.lock = lock
        self.exit = exit
        self.fixes = fixes
        self.cannotHide = CannotHide.ordered(cannotHide)
        self.selfTest = selfTest.flatMap { HelperStatus.isSelfTest($0) ? $0 : nil }
        self.sessionEnding = sessionEnding
        self.zoneGuardAlarm = zoneGuardAlarm
        self.testTrust = testTrust
        self.regionKext = regionKext
    }

    /// A self-test's verdicts as the status may carry them: at most `maxSelfTestChecks`, each name
    /// and verdict a word of ASCII letters of at most `maxSelfTestWord`.
    static func isSelfTest(_ verdicts: [String: String]) -> Bool {
        func isWord(_ text: String) -> Bool {
            !text.isEmpty && text.utf8.count <= maxSelfTestWord
                && text.utf8.allSatisfy { ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }
        }
        return verdicts.count <= maxSelfTestChecks && verdicts.allSatisfy { isWord($0.key) && isWord($0.value) }
    }

    private static let fields = ["protocolVersion", "enabled", "following", "protectedApps", "homeKnown", "lock", "exit", "fixes",
                                 "cannotHide"]
    /// The optional fields 0.4.4 knew. A status with anything else is one a 0.4.4 agent refuses.
    static let optional044 = ["followingSince", "acceptedZone", "selfTest", "sessionEnding", "zoneGuardAlarm", "testTrust"]
    /// What 0.4.4's decoder accepts, for the tests that what the helper sends a 0.4.4 agent is one
    /// it reads: exactly its fields, and exactly its fixes (`FixVersions.firstVersion` 0.4.4 or
    /// before) with statuses it knows.
    static func decodes044(_ data: Data) -> Bool {
        struct Probe: Decodable {
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: WireKey.self)
                try WireKey.expect(HelperStatus.fields, optional: HelperStatus.optional044, in: container)
                for (name, status) in try container.decode([String: String].self, forKey: "fixes") {
                    guard let fix = FixID(rawValue: name), FixStatus(rawValue: status) != nil, FixVersions.firstVersion(fix) <= (0, 4, 4) else {
                        throw DecodingError.dataCorruptedError(forKey: "fixes", in: container, debugDescription: "unknown fix or status")
                    }
                }
            }
        }
        return (try? JSONDecoder().decode(Probe.self, from: data)) != nil
    }

    /// The optional fields 0.4.5 knew: 0.4.4's, the region fix's kernel extension and the router's
    /// answer. A status with anything else is one a 0.4.5 agent refuses.
    static let optional045 = optional044 + ["regionKext", "routerAnswers"]

    /// What 0.4.5's decoder accepts (0.4.6), for the tests that what the helper sends a 0.4.5 agent
    /// is one it reads: exactly its fields, and exactly its fixes (`FixVersions.firstVersion` 0.4.5
    /// or before) with statuses it knows.
    static func decodes045(_ data: Data) -> Bool {
        struct Probe: Decodable {
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: WireKey.self)
                try WireKey.expect(HelperStatus.fields, optional: HelperStatus.optional045, in: container)
                for (name, status) in try container.decode([String: String].self, forKey: "fixes") {
                    guard let fix = FixID(rawValue: name), FixStatus(rawValue: status) != nil, FixVersions.firstVersion(fix) <= (0, 4, 5) else {
                        throw DecodingError.dataCorruptedError(forKey: "fixes", in: container, debugDescription: "unknown fix or status")
                    }
                }
                if container.contains("regionKext") { _ = try container.decode(KextState.self, forKey: "regionKext") }
                if container.contains("routerAnswers") { _ = try container.decode(Bool.self, forKey: "routerAnswers") }
            }
        }
        return (try? JSONDecoder().decode(Probe.self, from: data)) != nil
    }

    /// The optional fields 0.4.6 knows: 0.4.5's and what the tunnel guard and Wi‑Fi off wait for,
    /// and whether a wired network is up.
    static let optional046 = optional045 + ["tunnelGuard", "wifiPower", "wiredNetwork", "tunnelGuardApplied"]

    // Exactly these fields; the optional ones are left out when there is nothing to say.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(HelperStatus.fields, optional: HelperStatus.optional046, in: container)
        protocolVersion = try container.decode(Int.self, forKey: "protocolVersion")
        enabled = try container.decode(Bool.self, forKey: "enabled")
        following = try container.decode(HelperRecord.Following.self, forKey: "following")
        followingSince = try container.decodeIfPresent(Timestamp.self, forKey: "followingSince")
        acceptedZone = try container.decodeIfPresent(ZoneID.self, forKey: "acceptedZone")
        protectedApps = try container.decode([AppWire].self, forKey: "protectedApps").map(\.app)
        homeKnown = try container.decode(Bool.self, forKey: "homeKnown")
        lock = try container.decode(LockState.self, forKey: "lock")
        exit = try container.decode(ExitWire.self, forKey: "exit").state
        var fixes: [FixID: FixStatus] = [:]
        for (name, status) in try container.decode([String: String].self, forKey: "fixes") {
            guard let fix = FixID(rawValue: name), let status = FixStatus(rawValue: status) else {
                throw DecodingError.dataCorruptedError(forKey: "fixes", in: container, debugDescription: "unknown fix or status")
            }
            fixes[fix] = status
        }
        self.fixes = fixes
        cannotHide = CannotHide.ordered(try container.decode([CannotHide].self, forKey: "cannotHide"))
        selfTest = try container.decodeIfPresent([String: String].self, forKey: "selfTest")
        if let verdicts = selfTest, !HelperStatus.isSelfTest(verdicts) {
            throw DecodingError.dataCorruptedError(forKey: "selfTest", in: container, debugDescription: "not a self-test's verdicts")
        }
        sessionEnding = try container.decodeIfPresent(Bool.self, forKey: "sessionEnding") ?? false
        zoneGuardAlarm = try container.decodeIfPresent(Bool.self, forKey: "zoneGuardAlarm") ?? false
        testTrust = try container.decodeIfPresent(Bool.self, forKey: "testTrust") ?? false
        regionKext = try container.decodeIfPresent(KextState.self, forKey: "regionKext")
        routerAnswers = try container.decodeIfPresent(Bool.self, forKey: "routerAnswers")
        tunnelGuard = try container.decodeIfPresent(TunnelGuardWait.self, forKey: "tunnelGuard")
        wifiPower = try container.decodeIfPresent(WiFiPowerWait.self, forKey: "wifiPower")
        wiredNetwork = try container.decodeIfPresent(Bool.self, forKey: "wiredNetwork")
        tunnelGuardApplied = try container.decodeIfPresent(Timestamp.self, forKey: "tunnelGuardApplied")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(protocolVersion, forKey: "protocolVersion")
        try container.encode(enabled, forKey: "enabled")
        try container.encode(following, forKey: "following")
        try container.encodeIfPresent(followingSince, forKey: "followingSince")
        try container.encodeIfPresent(acceptedZone, forKey: "acceptedZone")
        try container.encode(protectedApps.map { AppWire($0) }, forKey: "protectedApps")
        try container.encode(homeKnown, forKey: "homeKnown")
        try container.encode(lock, forKey: "lock")
        try container.encode(ExitWire(exit), forKey: "exit")
        try container.encode(Dictionary(uniqueKeysWithValues: fixes.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: "fixes")
        try container.encode(cannotHide, forKey: "cannotHide")
        try container.encodeIfPresent(selfTest, forKey: "selfTest")
        if sessionEnding { try container.encode(true, forKey: "sessionEnding") }
        if zoneGuardAlarm { try container.encode(true, forKey: "zoneGuardAlarm") }
        if testTrust { try container.encode(true, forKey: "testTrust") }
        try container.encodeIfPresent(regionKext, forKey: "regionKext")
        try container.encodeIfPresent(routerAnswers, forKey: "routerAnswers")
        try container.encodeIfPresent(tunnelGuard, forKey: "tunnelGuard")
        try container.encodeIfPresent(wifiPower, forKey: "wifiPower")
        try container.encodeIfPresent(wiredNetwork, forKey: "wiredNetwork")
        try container.encodeIfPresent(tunnelGuardApplied, forKey: "tunnelGuardApplied")
    }

    public var description: String {
        let applied = fixes.values.filter { $0 == .applied }.count
        let parts = [enabled ? "protection on" : "protection off", following.rawValue,
                     acceptedZone == nil ? "no zone accepted" : "a zone accepted",
                     "\(protectedApps.count) protected apps", homeKnown ? "home known" : "home not known",
                     lock.frozen ? "frozen (\(lock.reasons.map(\.rawValue).joined(separator: ", ")))" : "not frozen",
                     "exit \(exit)", "\(applied) of \(fixes.count) fixes applied",
                     "cannot hide: " + (cannotHide.isEmpty ? "nothing" : cannotHide.map(\.rawValue).joined(separator: ", "))]
            + (sessionEnding ? ["the session is ending"] : []) + (zoneGuardAlarm ? ["the zone guard waits"] : [])
            + (testTrust ? ["test trust in use"] : [])
        var words: [String] = parts
        if let kext = regionKext { words.append("region kext " + kext.rawValue) }
        if let answers = routerAnswers {
            words.append(answers ? "the router answers address requests" : "the router does not answer address requests")
        }
        if tunnelGuard != nil { words.append("the tunnel guard waits") }
        if tunnelGuardApplied != nil { words.append("the tunnel guard waits for its confirmation") }
        if wifiPower != nil { words.append("Wi-Fi off waits") }
        if let wired = wiredNetwork { words.append(wired ? "a wired network is up" : "no wired network") }
        return "helper status (" + words.joined(separator: "; ") + ")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - Messages

/// An administrator's authorisation, as the agent obtained it and passed it on: the 32 bytes of
/// an `AuthorizationExternalForm` (`kAuthorizationExternalFormLength`), which the helper turns back
/// into a reference and checks for the right `dev.lumen.helper.manage` before it acts on anything
/// of the request. Opaque here, and never printed or shown to a mirror: whoever holds it can act as
/// that administrator for as long as authd keeps it.
public struct AdminAuthorization: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// `kAuthorizationExternalFormLength`.
    public static let externalFormLength = 32

    public let externalForm: Data

    public init(externalForm: Data) {
        self.externalForm = externalForm
    }

    /// Exactly the length of an external form. Anything else (missing on the wire: empty) is no
    /// authorisation, and the answer is `needsAdmin`.
    public var isWellFormed: Bool { externalForm.count == AdminAuthorization.externalFormLength }

    public var description: String { "an authorization" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The requests that change what is protected or what the system is made to show. They reach the
/// helper only inside `HelperRequest.admin`, with an administrator's authorisation: no code path
/// gets at one of them without passing that authorisation's check.
public enum AdminRequest: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case setProtected([ProtectedApp])
    case setEnabled(Bool)
    /// `nil` clears the manual zone, and is the reset after following stopped.
    case manualZone(ZoneID?)
    case applyFixes([FixID])
    case restoreAll
    /// Forget these saved Wi‑Fi networks (0.4.5, `SavedWiFi`), by name. Always with an
    /// administrator; only names in the helper's own fresh list are removed. Sent only to a helper
    /// that knows it (`HelperVersionGate`): a 0.4.4 helper refuses an unknown request.
    case forgetWiFiNetworks([String])
    /// Let traffic outside the tunnel through for a while (0.4.6, `TunnelGuard`): for a network
    /// that wants a login page before anything else goes. The guard's anchor is flushed for that
    /// long, at most `TunnelGuard.maxPauseMinutes`; 0 ends a pause early. A pause loosens
    /// protection, so it always needs an administrator, ending one included: one request, one
    /// rule, and the helper does not have to tell an end from a start before the check. Sent only
    /// to a helper that knows it (`FixVersions.helperKnowsRequest`).
    case pauseTunnelGuard(minutes: Int)
    /// Remove the country a browser remembers (0.4.6, Chrome only): a one-shot change to the user's
    /// own data, so always with an administrator. The helper records the removed values first and
    /// refuses while the browser runs. Sent only to a helper that knows it.
    case resetBrowserCountry(CountryResetBrowser)

    /// Every field, as `HelperRequest.validate` describes it. The paths the helper resolves are
    /// the helper's to fill in: a list that comes with them is refused.
    func validate(catalog: ZoneCatalog, userHome: String) throws {
        switch self {
        case .setEnabled, .restoreAll:
            return
        case .setProtected(let apps):
            guard apps.count <= HelperChannel.maxProtectedApps else { throw HelperMessageError.tooMany }
            var bundleIDs: Set<String> = []
            var paths: Set<String> = []
            for app in apps {
                guard CLIProtocol.isBundleIdentifier(app.bundleID) else { throw HelperMessageError.bundleID }
                guard HelperPolicy.isProtectable(app.bundleID) else { throw HelperMessageError.notProtectable }
                guard HelperPolicy.isApplicationPath(app.bundlePath, userHome: userHome) else { throw HelperMessageError.path }
                guard app.resolvedBundlePath == nil, app.resolvedExecutable == nil else { throw HelperMessageError.path }
                guard bundleIDs.insert(app.bundleID.lowercased()).inserted, paths.insert(app.bundlePath).inserted else {
                    throw HelperMessageError.duplicate
                }
            }
        case .manualZone(let zone):
            if let zone = zone, catalog.canonicalize(zone) == nil { throw HelperMessageError.zone }
        case .applyFixes(let fixes):
            guard Set(fixes.map(\.rawValue)).count == fixes.count else { throw HelperMessageError.duplicate }
        case .forgetWiFiNetworks(let names):
            do {
                try SavedWiFi.validate(names)
            } catch SavedWiFiError.duplicate {
                throw HelperMessageError.duplicate
            } catch SavedWiFiError.tooMany {
                throw HelperMessageError.tooMany
            } catch {
                throw HelperMessageError.malformed
            }
        case .pauseTunnelGuard(let minutes):
            guard (0...TunnelGuard.maxPauseMinutes).contains(minutes) else { throw HelperMessageError.malformed }
        case .resetBrowserCountry:
            return
        }
    }

    var name: String {
        switch self {
        case .setProtected: return "setProtected"
        case .setEnabled: return "setEnabled"
        case .manualZone: return "manualZone"
        case .applyFixes: return "applyFixes"
        case .restoreAll: return "restoreAll"
        case .forgetWiFiNetworks: return "forgetWiFiNetworks"
        case .pauseTunnelGuard: return "pauseTunnelGuard"
        case .resetBrowserCountry: return "resetBrowserCountry"
        }
    }

    /// For the helper's log: what was asked, without a zone or a path.
    public var description: String {
        switch self {
        case .setProtected(let apps): return "set protected (\(apps.count) apps)"
        case .setEnabled(let on): return on ? "enable protection" : "disable protection"
        case .manualZone(let zone): return zone == nil ? "clear the manual zone" : "set a manual zone"
        case .applyFixes(let fixes): return "apply fixes (" + fixes.map(\.rawValue).joined(separator: ", ") + ")"
        case .restoreAll: return "restore all"
        case .forgetWiFiNetworks(let names): return "forget saved networks (\(names.count))"
        case .pauseTunnelGuard: return "pause the tunnel guard"
        case .resetBrowserCountry: return "reset a browser's remembered country"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The browsers whose remembered country the helper can reset (0.4.6): Chrome only. Firefox keeps
/// its region in a preference the user's profile owns, and no safe reset of it is established, so
/// it is not on the wire at all: an unknown name is a decoding error.
public enum CountryResetBrowser: String, Equatable, Sendable, Codable, CaseIterable {
    case chrome
}

/// Everything the agent can ask the helper, as a closed set. The channel's peer is checked by the
/// macOS layer (code signature and user); the administrative requests also carry an
/// administrator's authorisation, which the helper checks before anything else of them.
public enum HelperRequest: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    case status
    /// The agent's heartbeat: every five seconds, and at once when the client's node, mode or TUN
    /// changes.
    case heartbeat(AgentReport)
    case submitExit(ExitProposalSubmission)
    /// The user's session is ending (logout, restart, shut down: the agent saw
    /// `willPowerOffNotification`). The helper continues what it stopped and stops nothing, and
    /// does not count the agent as silent, for that session, until `sessionResumed`, a change of
    /// the console user or three minutes: a stopped app cannot answer the request to quit.
    case sessionEnding
    /// The session goes on after all (a logout was cancelled): the lock applies again.
    case sessionResumed
    /// Read-only by definition: it reads (csrutil status, the zones systemsetup lists, the
    /// resolver's owner, whether the Preboot copy can be read, Location Services and the automatic
    /// zone, the agent's code flags) and never writes, changes a zone, applies a fix or runs
    /// anything from the app bundle or a user-writable path. So it needs no administrator, and the
    /// agent may ask for it at any time.
    case selfTest
    /// A request that changes what is protected or what the system is made to show, with the
    /// administrator's authorisation for it.
    case admin(AdminRequest, authorization: AdminAuthorization)
    /// Install the update the agent downloaded (0.4.0). No administrator and no password: the
    /// helper installs only what it can prove itself (`HelperUpdate.judge`), so the request says
    /// nothing but where the two files are, and is answered with `HelperReply.update`.
    case installUpdate(UpdateSubmission)
    /// The saved Wi‑Fi networks (0.4.5, `SavedWiFi`), read as root, for the window's list of
    /// networks to forget. No administrator: the channel's peer is the authenticated agent of the
    /// console user, and the answer (`HelperReply.savedWiFi`) is never logged. Sent only to a
    /// helper that knows it (`HelperVersionGate`).
    case listSavedWiFi

    /// Requests that change what is protected or what the system is made to show.
    public var needsAdmin: Bool {
        switch self {
        case .admin: return true
        case .status, .heartbeat, .submitExit, .sessionEnding, .sessionResumed, .selfTest, .installUpdate, .listSavedWiFi: return false
        }
    }

    /// Every field, checked before anything is done with the request. The address and zone of a
    /// submission are checked here for their form; whether the helper takes them is the policy's
    /// question (`HelperPolicy.consider`). An administrative request's authorisation is checked
    /// first, for its form (`HelperMessageError.authorization`, which is answered with
    /// `needsAdmin`); the macOS layer then has authd check it. `userHome` is the home folder of
    /// the user the helper serves, for ~/Applications.
    public func validate(catalog: ZoneCatalog, userHome: String) throws {
        switch self {
        case .status, .sessionEnding, .sessionResumed, .selfTest, .listSavedWiFi:
            return
        case .heartbeat(let report):
            try report.validate(catalog: catalog)
        case .submitExit(let exit):
            guard HelperPolicy.isInternetAddress(exit.ip) else { throw HelperMessageError.address }
            guard catalog.canonicalize(exit.zone) != nil else { throw HelperMessageError.zone }
        case .admin(let request, let authorization):
            // Since 0.4.0 a request that can only add protection may come with no authorisation at
            // all: whether it needs one is the helper's to decide, on its record
            // (`HelperPolicy.admit`, which answers `needsAdmin` where it does). One that can never go
            // without (`AdminRequest.canBeFree`) is still stopped here, before its fields are read.
            guard authorization.isWellFormed || (authorization.isAbsent && request.canBeFree) else {
                throw HelperMessageError.authorization
            }
            try request.validate(catalog: catalog, userHome: userHome)
        case .installUpdate(let submission):
            guard submission.isWellFormed(userHome: userHome) else { throw HelperMessageError.path }
        }
    }

    /// A version as the agent's bundle states it: letters, digits, ".", "-" and "+" only, so that
    /// it can go into the helper's log as it is.
    static func isVersion(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= HelperChannel.maxVersionBytes else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar == "." || scalar == "-" || scalar == "+" || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }
    }

    private var name: String {
        switch self {
        case .status: return "status"
        case .heartbeat: return "heartbeat"
        case .submitExit: return "submitExit"
        case .sessionEnding: return "sessionEnding"
        case .sessionResumed: return "sessionResumed"
        case .selfTest: return "selfTest"
        case .admin(let request, _): return request.name
        case .installUpdate: return "installUpdate"
        case .listSavedWiFi: return "listSavedWiFiNetworks"
        }
    }

    // The wire form: {"request": <name>} plus exactly the fields of that request. Decoding is
    // strict: an unknown request, a missing or extra field, or a value of another JSON type is an
    // error, and nothing is guessed. Clearing the manual zone is said out loud ("zone": null). An
    // administrative request carries "authorization" (base64); one without it decodes with an
    // empty authorisation, which `validate` answers with `needsAdmin`.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(name, forKey: "request")
        switch self {
        case .status, .sessionEnding, .sessionResumed, .selfTest, .listSavedWiFi:
            break
        case .heartbeat(let report):
            try container.encode(ReportWire(report), forKey: "report")
        case .submitExit(let exit):
            try container.encode(exit, forKey: "exit")
        case .installUpdate(let submission):
            try container.encode(submission, forKey: "update")
        case .admin(let request, let authorization):
            if !authorization.externalForm.isEmpty {
                try container.encode(authorization.externalForm.base64EncodedString(), forKey: "authorization")
            }
            switch request {
            case .restoreAll:
                break
            case .setProtected(let apps):
                try container.encode(apps.map { AppWire($0) }, forKey: "apps")
            case .setEnabled(let on):
                try container.encode(on, forKey: "enabled")
            case .manualZone(let zone):
                if let zone = zone { try container.encode(zone, forKey: "zone") } else { try container.encodeNil(forKey: "zone") }
            case .applyFixes(let fixes):
                try container.encode(fixes.map(\.rawValue), forKey: "fixes")
            case .forgetWiFiNetworks(let names):
                try container.encode(names, forKey: "networks")
            case .pauseTunnelGuard(let minutes):
                try container.encode(minutes, forKey: "minutes")
            case .resetBrowserCountry(let browser):
                try container.encode(browser, forKey: "browser")
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        let name = try container.decode(String.self, forKey: "request")
        func fields(_ names: String...) throws {
            try WireKey.expect(["request"] + names, in: container)
        }
        // The fields of an administrative request, and its authorisation.
        func admin(_ names: String...) throws -> AdminAuthorization {
            try WireKey.expect(["request"] + names, optional: ["authorization"], in: container)
            guard let text = try container.decodeIfPresent(String.self, forKey: "authorization") else {
                return AdminAuthorization(externalForm: Data())
            }
            guard let data = Data(base64Encoded: text) else {
                throw DecodingError.dataCorruptedError(forKey: "authorization", in: container, debugDescription: "not base64")
            }
            return AdminAuthorization(externalForm: data)
        }
        switch name {
        case "status":
            try fields()
            self = .status
        case "heartbeat":
            try fields("report")
            self = .heartbeat(try container.decode(ReportWire.self, forKey: "report").report)
        case "submitExit":
            try fields("exit")
            self = .submitExit(try container.decode(ExitProposalSubmission.self, forKey: "exit"))
        case "sessionEnding":
            try fields()
            self = .sessionEnding
        case "sessionResumed":
            try fields()
            self = .sessionResumed
        case "selfTest":
            try fields()
            self = .selfTest
        case "listSavedWiFiNetworks":
            try fields()
            self = .listSavedWiFi
        case "forgetWiFiNetworks":
            let authorization = try admin("networks")
            self = .admin(.forgetWiFiNetworks(try container.decode([String].self, forKey: "networks")), authorization: authorization)
        case "pauseTunnelGuard":
            let authorization = try admin("minutes")
            self = .admin(.pauseTunnelGuard(minutes: try container.decode(Int.self, forKey: "minutes")), authorization: authorization)
        case "resetBrowserCountry":
            let authorization = try admin("browser")
            self = .admin(.resetBrowserCountry(try container.decode(CountryResetBrowser.self, forKey: "browser")), authorization: authorization)
        case "installUpdate":
            try fields("update")
            self = .installUpdate(try container.decode(UpdateSubmission.self, forKey: "update"))
        case "setProtected":
            let authorization = try admin("apps")
            self = .admin(.setProtected(try container.decode([AppWire].self, forKey: "apps").map(\.app)), authorization: authorization)
        case "setEnabled":
            let authorization = try admin("enabled")
            self = .admin(.setEnabled(try container.decode(Bool.self, forKey: "enabled")), authorization: authorization)
        case "manualZone":
            let authorization = try admin("zone")
            let zone = try container.decodeNil(forKey: "zone") ? nil : try container.decode(String.self, forKey: "zone")
            self = .admin(.manualZone(zone), authorization: authorization)
        case "applyFixes":
            let authorization = try admin("fixes")
            var fixes: [FixID] = []
            for text in try container.decode([String].self, forKey: "fixes") {
                guard let fix = FixID(rawValue: text) else {
                    throw DecodingError.dataCorruptedError(forKey: "fixes", in: container, debugDescription: "unknown fix")
                }
                fixes.append(fix)
            }
            self = .admin(.applyFixes(fixes), authorization: authorization)
        case "restoreAll":
            self = .admin(.restoreAll, authorization: try admin())
        default:
            throw DecodingError.dataCorruptedError(forKey: "request", in: container, debugDescription: "unknown request")
        }
    }

    /// For the helper's log: what was asked, without an address, a zone, a path or an authorisation.
    public var description: String {
        switch self {
        case .status: return "status"
        case .heartbeat(let report): return "heartbeat (agent " + (HelperRequest.isVersion(report.version) ? report.version : "?") + ")"
        case .submitExit(let exit): return "submit \(exit)"
        case .sessionEnding: return "session ending"
        case .sessionResumed: return "session resumed"
        case .selfTest: return "self-test"
        case .admin(let request, _): return request.description
        case .installUpdate: return "install update"
        case .listSavedWiFi: return "list saved networks"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the helper answers.
public enum HelperReply: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    /// Done. For `submitExit`: the helper took the exit, and its zone is the accepted zone now.
    case accepted
    /// Not done, and never why: malformed, invalid, or refused by the policy look the same.
    case refused
    /// An administrator's authorisation is needed for this request and none valid came with it.
    case needsAdmin
    case status(HelperStatus)
    /// The answer to `installUpdate`: accepted with the version, or refused with the class and
    /// kind of the refusal. The one refusal that says why: what it names is a closed set, and the
    /// agent's words to the user go by the class (`UpdateRefusalClass`).
    case update(UpdateReply)
    /// The answer to `listSavedWiFi` (0.4.5): the saved networks, most recently joined first.
    /// The names are the user's: the description counts them, and no log line of either side
    /// carries the reply.
    case savedWiFi([SavedWiFiNetwork])
    /// The answer to `forgetWiFiNetworks` (0.4.5): how many were removed and how many were not
    /// (not in the helper's list, or networksetup failed).
    case forgotten(removed: Int, failed: Int)

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        switch self {
        case .accepted: try container.encode("accepted", forKey: "reply")
        case .refused: try container.encode("refused", forKey: "reply")
        case .needsAdmin: try container.encode("needsAdmin", forKey: "reply")
        case .update(let reply):
            try container.encode("update", forKey: "reply")
            try container.encode(reply, forKey: "update")
        case .status(let status):
            try container.encode("status", forKey: "reply")
            try container.encode(status, forKey: "status")
        case .savedWiFi(let networks):
            try container.encode("savedWiFi", forKey: "reply")
            try container.encode(networks, forKey: "networks")
        case .forgotten(let removed, let failed):
            try container.encode("forgotten", forKey: "reply")
            try container.encode(removed, forKey: "removed")
            try container.encode(failed, forKey: "failed")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        switch try container.decode(String.self, forKey: "reply") {
        case "accepted":
            try WireKey.expect(["reply"], in: container)
            self = .accepted
        case "refused":
            try WireKey.expect(["reply"], in: container)
            self = .refused
        case "needsAdmin":
            try WireKey.expect(["reply"], in: container)
            self = .needsAdmin
        case "status":
            try WireKey.expect(["reply", "status"], in: container)
            self = .status(try container.decode(HelperStatus.self, forKey: "status"))
        case "update":
            try WireKey.expect(["reply", "update"], in: container)
            self = .update(try container.decode(UpdateReply.self, forKey: "update"))
        case "savedWiFi":
            try WireKey.expect(["reply", "networks"], in: container)
            let networks = try container.decode([SavedWiFiNetwork].self, forKey: "networks")
            guard networks.count <= SavedWiFi.maxNetworks, Set(networks.map(\.name)).count == networks.count else {
                throw DecodingError.dataCorruptedError(forKey: "networks", in: container, debugDescription: "not a list of networks")
            }
            self = .savedWiFi(networks)
        case "forgotten":
            try WireKey.expect(["reply", "removed", "failed"], in: container)
            let removed = try container.decode(Int.self, forKey: "removed")
            let failed = try container.decode(Int.self, forKey: "failed")
            guard (0...SavedWiFi.maxNetworks).contains(removed), (0...SavedWiFi.maxNetworks).contains(failed) else {
                throw DecodingError.dataCorruptedError(forKey: "removed", in: container, debugDescription: "not a count")
            }
            self = .forgotten(removed: removed, failed: failed)
        default:
            throw DecodingError.dataCorruptedError(forKey: "reply", in: container, debugDescription: "unknown reply")
        }
    }

    public var description: String {
        switch self {
        case .accepted: return "accepted"
        case .refused: return "refused"
        case .needsAdmin: return "needs an administrator"
        case .status(let status): return "\(status)"
        case .update(let reply): return "\(reply)"
        case .savedWiFi(let networks): return SavedWiFi.summary(networks)
        case .forgotten(let removed, let failed): return "\(removed) networks forgotten, \(failed) not"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum HelperMessageError: String, Error, CaseIterable, Sendable {
    /// More bytes than any real message has.
    case tooLarge
    /// Not a known message of exactly its shape.
    case malformed
    /// A heartbeat's version is not a plain version.
    case version
    /// A submission's address is not one the internet can see.
    case address
    /// Not a zone this Mac has.
    case zone
    case bundleID
    /// Not an application bundle in /Applications or the user's ~/Applications.
    case path
    /// ZoneCloak itself, a VPN client, or one of the apps that are never frozen.
    case notProtectable
    /// An app, a fix or a process named twice.
    case duplicate
    /// More protected apps than the list holds.
    case tooMany
    /// An administrative request without an authorisation of the form one has. Answered with
    /// `needsAdmin`, not `refused`.
    case authorization
    /// A client summary that says what it cannot know (a mode of a client that was not read) or a
    /// counter below zero.
    case client
    /// More launched processes than a report holds, or one at or below launchd.
    case pids

    /// What the agent is told for a request that does not get through: `needsAdmin` when only an
    /// administrator's authorisation is missing, `refused` for everything else.
    public var reply: HelperReply {
        self == .authorization ? .needsAdmin : .refused
    }
}

/// The channel between agent and helper: JSON over XPC, bounded in size, strict.
public enum HelperChannel {
    /// 2: the heartbeat carries the agent's report, the session requests and the administrative
    /// requests' authorisation are new, and the status carries the lock, the exit, the fixes and
    /// what cannot be hidden.
    public static let protocolVersion = 2
    /// No message is longer. The largest is the status of a full protected list: per app an
    /// identifier and three paths (as chosen, as resolved, the executable) of up to
    /// `maxPathBytes` each, which JSON can double ('"' and '\' are allowed in a path and escaped),
    /// about 210 KB in all. A status the helper cannot send would read as a helper that is gone.
    public static let maxMessageBytes = 256 * 1024
    public static let maxProtectedApps = 32
    /// A path longer than this is no application path (PATH_MAX is 1024).
    public static let maxPathBytes = 1024
    public static let maxVersionBytes = 64
    /// The most processes one report names as started: more than any five seconds see.
    public static let maxLaunchedPids = 64

    public static func encode(_ request: HelperRequest) throws -> Data {
        try encodeMessage(request)
    }

    public static func encode(_ reply: HelperReply) throws -> Data {
        try encodeMessage(reply)
    }

    /// A request as the helper reads it: the size first, then the shape, then every field.
    /// Errors carry no text of the message.
    public static func decodeRequest(_ data: Data, catalog: ZoneCatalog, userHome: String) throws -> HelperRequest {
        guard data.count <= maxMessageBytes else { throw HelperMessageError.tooLarge }
        let request: HelperRequest
        do {
            request = try JSONDecoder().decode(HelperRequest.self, from: data)
        } catch {
            throw HelperMessageError.malformed
        }
        try request.validate(catalog: catalog, userHome: userHome)
        return request
    }

    public static func decodeReply(_ data: Data) throws -> HelperReply {
        guard data.count <= maxMessageBytes else { throw HelperMessageError.tooLarge }
        do {
            return try JSONDecoder().decode(HelperReply.self, from: data)
        } catch {
            throw HelperMessageError.malformed
        }
    }

    private static func encodeMessage<Message: Encodable>(_ message: Message) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(message)
        guard data.count <= maxMessageBytes else { throw HelperMessageError.tooLarge }
        return data
    }
}

// MARK: - Shared with other 0.3.0 modules

// Defined here so that this module builds on its own. Module B (FreezeScope) defines the same
// `ProtectedApp`, module E (FixPlan) the same `FixID`: whoever puts the modules together keeps one
// of each. This file relies only on `ProtectedApp(bundleID:bundlePath:)`, its two properties and
// `Equatable`/`Sendable` (its wire and file form is `AppWire`, below), and on `FixID` having a
// `String` raw value named like its case.

// ProtectedApp is defined in FreezeScope.swift and FixID in FixPlan.swift.

// MARK: - Wire helpers

/// A key of any name, so that a decoder can see every field a message has, the unexpected ones too.
struct WireKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }

    init(stringLiteral value: String) {
        stringValue = value
    }

    /// Exactly these fields, no more, no fewer.
    static func expect(_ names: [String], in container: KeyedDecodingContainer<WireKey>) throws {
        try expect(names, optional: [], in: container)
    }

    /// All of `names`, and nothing beyond `names` and `optional`.
    static func expect(_ names: [String], optional: [String], in container: KeyedDecodingContainer<WireKey>) throws {
        let present = Set(container.allKeys.map(\.stringValue))
        guard Set(names).isSubset(of: present), present.isSubset(of: Set(names).union(optional)) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: container.codingPath,
                                                                    debugDescription: "unexpected or missing field"))
        }
    }
}

/// A protected app on the wire and in the record: its two fields, whether programs from
/// elsewhere that it starts are frozen with it (absent means no), and the paths the helper
/// resolved (absent until it has; a request that sets the list must not carry them).
private struct AppWire: Codable {
    var bundleID: String
    var bundlePath: String
    var includeForeignChildren: Bool
    var resolvedBundlePath: String?
    var resolvedExecutable: String?

    init(_ app: ProtectedApp) {
        bundleID = app.bundleID
        bundlePath = app.bundlePath
        includeForeignChildren = app.includeForeignChildren
        resolvedBundlePath = app.resolvedBundlePath
        resolvedExecutable = app.resolvedExecutable
    }

    var app: ProtectedApp {
        ProtectedApp(bundleID: bundleID, bundlePath: bundlePath, includeForeignChildren: includeForeignChildren,
                     resolvedBundlePath: resolvedBundlePath, resolvedExecutable: resolvedExecutable)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(["bundleID", "bundlePath"], optional: ["includeForeignChildren", "resolvedBundlePath", "resolvedExecutable"],
                           in: container)
        bundleID = try container.decode(String.self, forKey: "bundleID")
        bundlePath = try container.decode(String.self, forKey: "bundlePath")
        includeForeignChildren = try container.decodeIfPresent(Bool.self, forKey: "includeForeignChildren") ?? false
        resolvedBundlePath = try container.decodeIfPresent(String.self, forKey: "resolvedBundlePath")
        resolvedExecutable = try container.decodeIfPresent(String.self, forKey: "resolvedExecutable")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(bundleID, forKey: "bundleID")
        try container.encode(bundlePath, forKey: "bundlePath")
        if includeForeignChildren { try container.encode(true, forKey: "includeForeignChildren") }
        try container.encodeIfPresent(resolvedBundlePath, forKey: "resolvedBundlePath")
        try container.encodeIfPresent(resolvedExecutable, forKey: "resolvedExecutable")
    }
}

/// An exit state on the wire: {"state": <case>}, and the zone only for a confirmed exit.
private struct ExitWire: Codable {
    var state: ExitState

    init(_ state: ExitState) {
        self.state = state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        let name = try container.decode(String.self, forKey: "state")
        if name == "confirmed" {
            try WireKey.expect(["state", "zone"], in: container)
            state = .confirmed(try container.decode(String.self, forKey: "zone"))
            return
        }
        try WireKey.expect(["state"], in: container)
        switch name {
        case "unconfirmed": state = .unconfirmed
        case "direct": state = .direct
        case "unstable": state = .unstable
        case "stoppedFollowing": state = .stoppedFollowing
        default: throw DecodingError.dataCorruptedError(forKey: "state", in: container, debugDescription: "unknown exit state")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        switch state {
        case .confirmed(let zone):
            try container.encode("confirmed", forKey: "state")
            try container.encode(zone, forKey: "zone")
        case .unconfirmed: try container.encode("unconfirmed", forKey: "state")
        case .direct: try container.encode("direct", forKey: "state")
        case .unstable: try container.encode("unstable", forKey: "state")
        case .stoppedFollowing: try container.encode("stoppedFollowing", forKey: "state")
        }
    }
}

/// A client summary on the wire: its status, the counter and whether GLOBAL ends at DIRECT, and
/// the mode and TUN state when they are known.
private struct ClientWire: Codable {
    var summary: ClientSummary

    init(_ summary: ClientSummary) {
        self.summary = summary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(["status", "globalEndsDirect", "nodeEpoch"], optional: ["mode", "tunEnabled"], in: container)
        guard let status = ClientSummary.Status(rawValue: try container.decode(String.self, forKey: "status")) else {
            throw DecodingError.dataCorruptedError(forKey: "status", in: container, debugDescription: "unknown client status")
        }
        summary = ClientSummary(status: status, mode: try container.decodeIfPresent(ClientMode.self, forKey: "mode"),
                                tunEnabled: try container.decodeIfPresent(Bool.self, forKey: "tunEnabled"),
                                globalEndsDirect: try container.decode(Bool.self, forKey: "globalEndsDirect"),
                                nodeEpoch: try container.decode(Int.self, forKey: "nodeEpoch"))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(summary.status.rawValue, forKey: "status")
        try container.encodeIfPresent(summary.mode, forKey: "mode")
        try container.encodeIfPresent(summary.tunEnabled, forKey: "tunEnabled")
        try container.encode(summary.globalEndsDirect, forKey: "globalEndsDirect")
        try container.encode(summary.nodeEpoch, forKey: "nodeEpoch")
    }
}

/// An agent's report on the wire: the version, the exit and the launched processes always, the
/// rest when the agent knows it.
private struct ReportWire: Codable {
    var report: AgentReport

    init(_ report: AgentReport) {
        self.report = report
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        // "dnsServersDigest" came with 0.3.1: a report without it is an older agent's, and its DNS
        // word is one about servers not known.
        try WireKey.expect(["version", "exit", "launchedPids"],
                           optional: ["client", "dnsFakeIP", "dnsServersDigest", "locationServicesEnabled"], in: container)
        report = AgentReport(version: try container.decode(String.self, forKey: "version"),
                             exit: try container.decode(ExitWire.self, forKey: "exit").state,
                             client: try container.decodeIfPresent(ClientWire.self, forKey: "client")?.summary,
                             dnsFakeIP: try container.decodeIfPresent(Bool.self, forKey: "dnsFakeIP"),
                             launchedPids: try container.decode([Int32].self, forKey: "launchedPids"),
                             locationServicesEnabled: try container.decodeIfPresent(Bool.self, forKey: "locationServicesEnabled"),
                             dnsServersDigest: try container.decodeIfPresent(String.self, forKey: "dnsServersDigest"))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(report.version, forKey: "version")
        try container.encode(ExitWire(report.exit), forKey: "exit")
        try container.encodeIfPresent(report.client.map(ClientWire.init), forKey: "client")
        try container.encodeIfPresent(report.dnsFakeIP, forKey: "dnsFakeIP")
        try container.encodeIfPresent(report.dnsServersDigest, forKey: "dnsServersDigest")
        try container.encode(report.launchedPids, forKey: "launchedPids")
        try container.encodeIfPresent(report.locationServicesEnabled, forKey: "locationServicesEnabled")
    }
}
