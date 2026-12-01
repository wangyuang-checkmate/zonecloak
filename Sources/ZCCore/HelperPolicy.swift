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
//   6. unchanged            the accepted zone already: nothing to do
//   7. originalNotRecorded  the Mac's own zone is not on record: a change could not be undone
//   8. homeZone             the zone the Mac was in before the helper, and nothing shows the
//                           address to be another network
//   9. manualZone           an administrator fixed the zone
//  10. followingStopped     too many region changes earlier, until an administrator resets it
//  11. tooManyRegionChanges this would be the second region change within an hour: following stops
//
// The home and direct checks come before "unchanged": an exit at home that happens to be in the
// accepted zone must not read as confirmed. "Unchanged" comes before the checks that guard a
// change: nothing changes, so there is nothing to undo and the zone moves nowhere. That holds
// when an administrator chose the Mac's own zone, too; otherwise an exit there could never be
// confirmed on a Mac whose router does not tell its address. The real-zone judgement (rule 8) is
// made here and not in the agent because 0.3.0 keeps the real zone from the agent altogether.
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
    /// The zone the Mac was in before the helper, and the fingerprint cannot show the address to
    /// be another network: the exit may well be home.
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

    public init() {}

    // A record from before a field existed lacks it: the field is "not recorded", never an error.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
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

    /// Drops an original once it has been put back: the next change records the Mac as it is then.
    public mutating func forget<Value: Codable & Equatable & Sendable>(_ item: WritableKeyPath<HelperOriginals, Entry<Value>?>) {
        self[keyPath: item] = nil
    }

    public mutating func forgetIPv6Mode(service: String) {
        ipv6Modes[service] = nil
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
    public static let currentSchema = 1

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

    public init() {}

    /// Following stopped after too many region changes; only an administrator resets it
    /// (`HelperPolicy.manual(nil, ...)`).
    public var stoppedFollowing: Bool { following == .stopped }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, originals, home, protectedApps, enabled, acceptedZone, following, followingSince, regionChanges
    }

    // Fields a file lacks get their defaults. A file from a newer helper is refused rather than
    // read: what it recorded may mean something this version does not know, and writing it back
    // would lose the originals.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? HelperRecord.currentSchema
        guard schemaVersion <= HelperRecord.currentSchema else { throw HelperRecordError.newerSchema(schemaVersion) }
        originals = try container.decodeIfPresent(HelperOriginals.self, forKey: .originals) ?? HelperOriginals()
        home = try container.decodeIfPresent(HomeFingerprint03.self, forKey: .home)
        protectedApps = try container.decodeIfPresent([AppWire].self, forKey: .protectedApps)?.map(\.app) ?? []
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        acceptedZone = try container.decodeIfPresent(ZoneID.self, forKey: .acceptedZone)
        // A state that cannot be read is taken as stopped: following resumes only when an
        // administrator says so, never by accident.
        if container.contains(.following) {
            following = (try? container.decode(Following.self, forKey: .following)) ?? .stopped
        }
        followingSince = try container.decodeIfPresent(Timestamp.self, forKey: .followingSince)
        regionChanges = (try container.decodeIfPresent([Timestamp].self, forKey: .regionChanges) ?? []).filter(\.isFinite)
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
    public static func consider(_ proposal: ExitProposalSubmission, record: inout HelperRecord, now: Timestamp,
                                catalog: ZoneCatalog) -> HelperVerdict {
        guard record.enabled else { return .refuse(.disabled) }
        guard isInternetAddress(proposal.ip) else { return .refuse(.invalidAddress) }
        if record.home?.matches(ip: proposal.ip) == true { return .refuse(.homeNetwork) }
        guard proposal.evidence != .direct else { return .refuse(.evidenceDirect) }
        guard let zone = catalog.canonicalize(proposal.zone) else { return .refuse(.invalidZone) }
        // The zone in effect, under whatever name: nothing would change.
        if let accepted = record.acceptedZone, ZoneCatalog.equivalent(accepted, zone) { return .refuse(.unchanged) }
        guard record.originals.zoneLink != nil else { return .refuse(.originalNotRecorded) }
        // An exit in the zone the Mac was in is home unless the fingerprint shows otherwise: it
        // knows home addresses of this family, and (rule 3) this address is none of them.
        if let own = record.originals.zone, ZoneCatalog.equivalent(own, zone), record.home?.knows(proposal.ip.family) != true {
            return .refuse(.homeZone)
        }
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
    /// administrator's own choice is no region change and is not counted. The caller has checked
    /// the authorisation.
    public static func manual(_ zone: ZoneID?, record: inout HelperRecord, now: Timestamp, catalog: ZoneCatalog) -> ManualOutcome {
        guard let wanted = zone else {
            guard record.following != .following else { return .following }
            record.following = .following
            record.followingSince = now
            record.regionChanges = []
            return .following
        }
        guard let canonical = catalog.canonicalize(wanted) else { return .refused(.invalidZone) }
        guard record.originals.zoneLink != nil else { return .refused(.originalNotRecorded) }
        record.acceptedZone = canonical
        record.following = .manual
        record.followingSince = now
        return .fixed(canonical)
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

    /// Whether `path` names an application bundle in /Applications or in the user's own
    /// ~/Applications: absolute, in plain form (no empty, "." or ".." component, so it cannot climb
    /// out of the folder), no control characters, at most `HelperChannel.maxPathBytes`, ending in
    /// a ".app" component. Compared byte by byte: "/Applications2" is not "/Applications". A home
    /// that is not a plain absolute path needs no check of its own: no plain path begins with a
    /// folder made from it.
    public static func isApplicationPath(_ path: String, userHome: String) -> Bool {
        guard path.utf8.count <= HelperChannel.maxPathBytes, isPlainAbsolutePath(path) else { return false }
        guard let name = path.utf8.split(separator: UInt8(ascii: "/")).last, name.count > 4,
              name.suffix(4).elementsEqual(".app".utf8) else { return false }
        return ["/Applications/", userHome + "/Applications/"].contains { path.utf8.starts(with: $0.utf8) }
    }

    private static func isPlainAbsolutePath(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard bytes.first == UInt8(ascii: "/"), !bytes.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return false }
        guard bytes.count > 1 else { return true }
        return bytes.dropFirst().split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.elementsEqual(".".utf8) && !part.elementsEqual("..".utf8)
        }
    }

    /// Whether an app may be on the protected list: never ZoneCloak itself, never a VPN client
    /// (freezing the client would cut the tunnel the protection is about). Bundle identifiers
    /// are compared without regard to case, as the system does.
    public static func isProtectable(_ bundleID: BundleID) -> Bool {
        let id = bundleID.lowercased()
        guard !id.hasPrefix(Service.ownBundlePrefix) else { return false }
        return !ClientCatalog.all.contains { client in client.bundleIDs.contains { $0.lowercased() == id } }
    }
}

// MARK: - What the helper says about itself

/// The answer to `HelperRequest.status`. Built from the record by copying what may leave the
/// helper: never an original, the real zone, the fingerprint or anything of it. The accepted
/// zone is what the system zone is set to, which every app can read anyway.
public struct HelperStatus: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var protocolVersion: Int
    public var enabled: Bool
    public var following: HelperRecord.Following
    public var followingSince: Timestamp?
    public var acceptedZone: ZoneID?
    public var protectedApps: [ProtectedApp]
    /// Whether a home network is known (one of either family). Without one, exits in the Mac's
    /// own zone are refused, which the window has to be able to explain.
    public var homeKnown: Bool

    public init(record: HelperRecord) {
        protocolVersion = HelperChannel.protocolVersion
        enabled = record.enabled
        following = record.following
        followingSince = record.followingSince
        acceptedZone = record.acceptedZone
        protectedApps = record.protectedApps
        homeKnown = record.home.map { $0.knows(.ipv4) || $0.knows(.ipv6) } ?? false
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        protocolVersion = try container.decode(Int.self, forKey: "protocolVersion")
        enabled = try container.decode(Bool.self, forKey: "enabled")
        following = try container.decode(HelperRecord.Following.self, forKey: "following")
        followingSince = try container.decodeIfPresent(Timestamp.self, forKey: "followingSince")
        acceptedZone = try container.decodeIfPresent(ZoneID.self, forKey: "acceptedZone")
        protectedApps = try container.decode([AppWire].self, forKey: "protectedApps").map(\.app)
        homeKnown = try container.decode(Bool.self, forKey: "homeKnown")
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
    }

    public var description: String {
        let parts = [enabled ? "protection on" : "protection off", following.rawValue,
                     acceptedZone == nil ? "no zone accepted" : "a zone accepted",
                     "\(protectedApps.count) protected apps", homeKnown ? "home known" : "home not known"]
        return "helper status (" + parts.joined(separator: "; ") + ")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - Messages

/// Everything the agent can ask the helper, as a closed set. The channel's peer is checked by the
/// macOS layer (code signature and user); the administrative requests also need an
/// administrator's authorisation, which the macOS layer checks before handling them.
public enum HelperRequest: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    case status
    case heartbeat(agentVersion: String)
    case submitExit(ExitProposalSubmission)
    case setProtected([ProtectedApp])
    case setEnabled(Bool)
    /// `nil` clears the manual zone, and is the reset after following stopped.
    case manualZone(ZoneID?)
    case applyFixes([FixID])
    case restoreAll
    case selfTest

    /// Requests that change what is protected or what the system is made to show.
    public var needsAdmin: Bool {
        switch self {
        case .setProtected, .setEnabled, .manualZone, .applyFixes, .restoreAll: return true
        case .status, .heartbeat, .submitExit, .selfTest: return false
        }
    }

    /// Every field, checked before anything is done with the request. The address and zone of a
    /// submission are checked here for their form; whether the helper takes them is the policy's
    /// question (`HelperPolicy.consider`). `userHome` is the home folder of the user the helper
    /// serves, for ~/Applications.
    public func validate(catalog: ZoneCatalog, userHome: String) throws {
        switch self {
        case .status, .setEnabled, .restoreAll, .selfTest:
            return
        case .heartbeat(let version):
            guard HelperRequest.isVersion(version) else { throw HelperMessageError.version }
        case .submitExit(let exit):
            guard HelperPolicy.isInternetAddress(exit.ip) else { throw HelperMessageError.address }
            guard catalog.canonicalize(exit.zone) != nil else { throw HelperMessageError.zone }
        case .setProtected(let apps):
            guard apps.count <= HelperChannel.maxProtectedApps else { throw HelperMessageError.tooMany }
            var bundleIDs: Set<String> = []
            var paths: Set<String> = []
            for app in apps {
                guard CLIProtocol.isBundleIdentifier(app.bundleID) else { throw HelperMessageError.bundleID }
                guard HelperPolicy.isProtectable(app.bundleID) else { throw HelperMessageError.notProtectable }
                guard HelperPolicy.isApplicationPath(app.bundlePath, userHome: userHome) else { throw HelperMessageError.path }
                guard bundleIDs.insert(app.bundleID.lowercased()).inserted, paths.insert(app.bundlePath).inserted else {
                    throw HelperMessageError.duplicate
                }
            }
        case .manualZone(let zone):
            if let zone = zone, catalog.canonicalize(zone) == nil { throw HelperMessageError.zone }
        case .applyFixes(let fixes):
            guard Set(fixes.map(\.rawValue)).count == fixes.count else { throw HelperMessageError.duplicate }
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
        case .setProtected: return "setProtected"
        case .setEnabled: return "setEnabled"
        case .manualZone: return "manualZone"
        case .applyFixes: return "applyFixes"
        case .restoreAll: return "restoreAll"
        case .selfTest: return "selfTest"
        }
    }

    // The wire form: {"request": <name>} plus exactly the fields of that request. Decoding is
    // strict: an unknown request, a missing or extra field, or a value of another JSON type is an
    // error, and nothing is guessed. Clearing the manual zone is said out loud ("zone": null).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(name, forKey: "request")
        switch self {
        case .status, .restoreAll, .selfTest:
            break
        case .heartbeat(let version):
            try container.encode(version, forKey: "agentVersion")
        case .submitExit(let exit):
            try container.encode(exit, forKey: "exit")
        case .setProtected(let apps):
            try container.encode(apps.map { AppWire($0) }, forKey: "apps")
        case .setEnabled(let on):
            try container.encode(on, forKey: "enabled")
        case .manualZone(let zone):
            if let zone = zone { try container.encode(zone, forKey: "zone") } else { try container.encodeNil(forKey: "zone") }
        case .applyFixes(let fixes):
            try container.encode(fixes.map(\.rawValue), forKey: "fixes")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        let name = try container.decode(String.self, forKey: "request")
        func fields(_ names: String...) throws {
            try WireKey.expect(["request"] + names, in: container)
        }
        switch name {
        case "status":
            try fields()
            self = .status
        case "heartbeat":
            try fields("agentVersion")
            self = .heartbeat(agentVersion: try container.decode(String.self, forKey: "agentVersion"))
        case "submitExit":
            try fields("exit")
            self = .submitExit(try container.decode(ExitProposalSubmission.self, forKey: "exit"))
        case "setProtected":
            try fields("apps")
            self = .setProtected(try container.decode([AppWire].self, forKey: "apps").map(\.app))
        case "setEnabled":
            try fields("enabled")
            self = .setEnabled(try container.decode(Bool.self, forKey: "enabled"))
        case "manualZone":
            try fields("zone")
            self = .manualZone(try container.decodeNil(forKey: "zone") ? nil : try container.decode(String.self, forKey: "zone"))
        case "applyFixes":
            try fields("fixes")
            var fixes: [FixID] = []
            for text in try container.decode([String].self, forKey: "fixes") {
                guard let fix = FixID(rawValue: text) else {
                    throw DecodingError.dataCorruptedError(forKey: "fixes", in: container, debugDescription: "unknown fix")
                }
                fixes.append(fix)
            }
            self = .applyFixes(fixes)
        case "restoreAll":
            try fields()
            self = .restoreAll
        case "selfTest":
            try fields()
            self = .selfTest
        default:
            throw DecodingError.dataCorruptedError(forKey: "request", in: container, debugDescription: "unknown request")
        }
    }

    /// For the helper's log: what was asked, without an address, a zone or a path.
    public var description: String {
        switch self {
        case .status: return "status"
        case .heartbeat(let version): return "heartbeat (agent " + (HelperRequest.isVersion(version) ? version : "?") + ")"
        case .submitExit(let exit): return "submit \(exit)"
        case .setProtected(let apps): return "set protected (\(apps.count) apps)"
        case .setEnabled(let on): return on ? "enable protection" : "disable protection"
        case .manualZone(let zone): return zone == nil ? "clear the manual zone" : "set a manual zone"
        case .applyFixes(let fixes): return "apply fixes (" + fixes.map(\.rawValue).joined(separator: ", ") + ")"
        case .restoreAll: return "restore all"
        case .selfTest: return "self-test"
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

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        switch self {
        case .accepted: try container.encode("accepted", forKey: "reply")
        case .refused: try container.encode("refused", forKey: "reply")
        case .needsAdmin: try container.encode("needsAdmin", forKey: "reply")
        case .status(let status):
            try container.encode("status", forKey: "reply")
            try container.encode(status, forKey: "status")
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
    /// ZoneCloak itself, or a VPN client.
    case notProtectable
    /// An app or a fix named twice.
    case duplicate
    /// More protected apps than the list holds.
    case tooMany
}

/// The channel between agent and helper: JSON over XPC, bounded in size, strict.
public enum HelperChannel {
    public static let protocolVersion = 1
    /// No message is longer: the largest, a full protected list, is under half of it.
    public static let maxMessageBytes = 128 * 1024
    public static let maxProtectedApps = 32
    /// A path longer than this is no application path (PATH_MAX is 1024).
    public static let maxPathBytes = 1024
    public static let maxVersionBytes = 64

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
private struct WireKey: CodingKey, ExpressibleByStringLiteral {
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

/// A protected app on the wire and in the record: its two fields, and whether programs from
/// elsewhere that it starts are frozen with it (absent means no).
private struct AppWire: Codable {
    var bundleID: String
    var bundlePath: String
    var includeForeignChildren: Bool

    init(_ app: ProtectedApp) {
        bundleID = app.bundleID
        bundlePath = app.bundlePath
        includeForeignChildren = app.includeForeignChildren
    }

    var app: ProtectedApp {
        ProtectedApp(bundleID: bundleID, bundlePath: bundlePath, includeForeignChildren: includeForeignChildren)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(["bundleID", "bundlePath"], optional: ["includeForeignChildren"], in: container)
        bundleID = try container.decode(String.self, forKey: "bundleID")
        bundlePath = try container.decode(String.self, forKey: "bundlePath")
        includeForeignChildren = try container.decodeIfPresent(Bool.self, forKey: "includeForeignChildren") ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(bundleID, forKey: "bundleID")
        try container.encode(bundlePath, forKey: "bundlePath")
        if includeForeignChildren { try container.encode(true, forKey: "includeForeignChildren") }
    }
}
