import Foundation

// "Pin the lease" (0.4.5, `FixID.localNetworkDetailsHidden`, opt-in).
//
// What DHCP handed the Mac (the DNS servers of option 6, the domain of option 15, the lease, the
// server) stays in `State:/Network/Service/<id>/DHCP` for as long as the lease is held, and any
// app can read it there or with `ipconfig getoption`, no permission asked. Setting DNS by hand does
// not remove it, and a removed key is published again by ipconfigd. What does remove it: the
// service configured by hand. So while the fix is wanted, once the primary physical service
// (Ethernet or Wi-Fi, never the tunnel) holds a lease, the helper records how it was set up and
// sets it up by hand with the very address, mask and router of the lease (`networksetup
// -setmanual`): the Mac keeps its address, the network sees nothing new, and ipconfigd stops its
// DHCP for the service, record and all.
//
// - DNS of the pinned service: the router itself when it answers a DNS query, else the servers
//   DHCP gave (they then stay readable in the settings: the window says so and points at the VPN
//   DNS fix). While the system DNS fix (`DNSFollow`) has the service, the DNS is its own; when
//   its original is "automatic" the two hand the original over as they go (`dnsOfPin`,
//   `restorePlan`), and servers the user set by hand stay its original, untouched.
// - Renewal: before half the lease time has passed (`renewAfter`), the service goes back to DHCP,
//   the lease is waited for (`renewLimit`) and pinned again. The record is readable during that
//   moment.
// - Back to DHCP at once on any sign of another network: the link down, another router hardware
//   address (an entry that has none recorded is never compared against nothing), the router gone.
//   The router is asked on every look while pinned; one that does not answer for `verifyLimit`
//   means another network (the Mac woke elsewhere, the link up again). One that does not answer
//   within `verifyLimit` after a pin puts the service back to DHCP, and that network is not pinned
//   again until the Mac is on another one. A wake is looked at at once, its checks timed afresh.
// - The lease's age: a lease more than half used is not pinned (the Mac's DHCP renews it first),
//   and the renewal is timed from when the lease was granted, so a pin never outlives its lease.
// - Never left by hand: not wanted, protection off, the helper stopping (synchronously, before
//   the system DNS fix's own restore), restore-all and the uninstaller put DHCP back, three-way: the
//   service is put back only while it is set up as the helper set it. A DNS that cannot be read
//   does not keep it set up by hand: only the DNS waits for the next reading.
// - The record names the service by its ID as well as its name: a service the user renames while
//   pinned is still found (by its ID; for an entry without one, as the one service on its device
//   set up as the pin), and the entry follows its new name.
//
// The addresses are the user's network's: no description here shows one, nor a service's name.

/// The service's IPv4 setup as networksetup sets it.
public enum LeasePinMethod: Equatable, Sendable {
    case dhcp
    case manual(address: String, mask: String, router: String)
    /// BOOTP, manual with DHCP router, off, or anything else: never touched.
    case other
}

/// A DHCP lease as the dynamic store holds it.
public struct LeasePinLease: Equatable, Sendable, CustomReflectable {
    public var address: String
    public var mask: String
    public var router: String
    /// Option 6, in order.
    public var dnsServers: [String]
    /// Option 51, in seconds; `nil` when it could not be read (then the ceiling is used).
    public var seconds: UInt32?
    /// When the lease was granted (the DHCP dictionary's `LeaseStartTime`); `nil` when not known.
    /// In memory only.
    public var start: Timestamp?

    public init(address: String, mask: String, router: String, dnsServers: [String], seconds: UInt32?, start: Timestamp? = nil) {
        self.address = address
        self.mask = mask
        self.router = router
        self.dnsServers = dnsServers
        self.seconds = seconds
        self.start = start
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One network service as read for a look.
public struct LeasePinService: Equatable, Sendable, CustomReflectable {
    /// networksetup's name for it (the user's to change).
    public var name: String
    public var device: String
    public var method: LeasePinMethod?
    /// The DHCP client ID set on it (`networksetup -getinfo`'s "Client ID"); networksetup -setdhcp
    /// clears it unless given again.
    public var clientID: String?
    public var linkActive: Bool
    /// The lease, while DHCP holds one for it.
    public var lease: LeasePinLease?
    /// A digest of the router's hardware address (ARP), `nil` when not in the table.
    public var routerKey: String?
    public var dns: DNSSetting?
    /// The service's ID in the network preferences (`SCNetworkServiceGetServiceID`): unlike its
    /// name, it stays the same when the user renames the service. `nil` when not read.
    public var id: String?

    public init(name: String, device: String, method: LeasePinMethod?, clientID: String? = nil, linkActive: Bool,
                lease: LeasePinLease? = nil, routerKey: String? = nil, dns: DNSSetting?, id: String? = nil) {
        self.name = name
        self.device = device
        self.method = method
        self.clientID = clientID
        self.linkActive = linkActive
        self.lease = lease
        self.routerKey = routerKey
        self.dns = dns
        self.id = id
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// A service of the current set as listed for a look, before it is read: its ID, name and device.
public struct LeasePinListing: Equatable, Sendable, CustomReflectable {
    public var id: String
    public var name: String
    public var device: String

    public init(id: String, name: String, device: String) {
        self.id = id
        self.name = name
        self.device = device
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the root record keeps of a pinned service (`HelperOriginals.leasePin`).
public struct LeasePinEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        /// Set up by hand with the lease's values.
        case pinned
        /// Put back to DHCP for a renewal; pinned again once the lease is back.
        case renewing
    }

    /// The service's name, as networksetup takes it; follows a rename (`LeasePin.following`).
    public var service: String
    /// The service's ID (`LeasePinService.id`), by which it is found after a rename; `nil` in an
    /// entry recorded without one (it is learnt once the service is found by its name).
    public var serviceID: String?
    public var device: String
    /// The network location the service is of (`DNSFollowEntry.location`).
    public var location: String?
    public var phase: Phase
    /// What the helper set up.
    public var address: String
    public var mask: String
    public var router: String
    /// The DHCP client ID to give back with DHCP.
    public var clientID: String?
    /// The service's DNS before the pin, when the pin's DNS is the helper's to put back
    /// (`dnsOurs`); `nil` with it: the DNS was never the helper's.
    public var dnsOriginal: DNSSetting?
    public var dnsOurs: DNSSetting?
    /// The system DNS fix's entry (its service's name then) whose original the pin replaced with
    /// its DNS (`dnsOfPin`'s hand-over); `nil` when there was none. It stays as it is across a
    /// rename of the service: the DNS fix keeps its entry under the old name, and the original is
    /// handed back to that entry, and to no other (`followKey`).
    public var dnsHandedOverAs: String?
    /// A digest of the router's hardware address when pinned.
    public var routerKey: String?
    public var pinnedAt: Timestamp
    public var renewAt: Timestamp
    public var renewingSince: Timestamp?
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(service: String, device: String, location: String?, phase: Phase, address: String, mask: String, router: String,
                clientID: String?, dnsOriginal: DNSSetting?, dnsOurs: DNSSetting?, routerKey: String?, pinnedAt: Timestamp,
                renewAt: Timestamp, renewingSince: Timestamp? = nil, serviceID: String? = nil) {
        self.service = service
        self.serviceID = serviceID
        self.device = device
        self.location = location
        self.phase = phase
        self.address = address
        self.mask = mask
        self.router = router
        self.clientID = clientID
        self.dnsOriginal = dnsOriginal
        self.dnsOurs = dnsOurs
        self.routerKey = routerKey
        self.pinnedAt = pinnedAt
        self.renewAt = renewAt
        self.renewingSince = renewingSince
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case service, device, location, phase, address, mask, router, clientID, dnsOriginal, dnsOurs, routerKey, pinnedAt, renewAt
        case renewingSince, serviceID, dnsHandedOverAs
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A phase, an address or a DNS setting this version cannot read makes the entry a later
    // version's: kept as read (`HelperOriginals.unknownItems`), never acted on.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        service = try container.decode(String.self, forKey: .service)
        // Read leniently: an entry without it (recorded before it was kept), or with one this
        // version cannot use, is found by its name as before.
        serviceID = ((try? container.decodeIfPresent(String.self, forKey: .serviceID)) ?? nil).flatMap { LeasePin.isServiceID($0) ? $0 : nil }
        device = try container.decode(String.self, forKey: .device)
        location = try container.decodeIfPresent(String.self, forKey: .location)
        phase = try container.decode(Phase.self, forKey: .phase)
        address = try container.decode(String.self, forKey: .address)
        mask = try container.decode(String.self, forKey: .mask)
        router = try container.decode(String.self, forKey: .router)
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID)
        dnsOriginal = try container.decodeIfPresent(DNSSetting.self, forKey: .dnsOriginal)
        dnsOurs = try container.decodeIfPresent(DNSSetting.self, forKey: .dnsOurs)
        routerKey = try container.decodeIfPresent(String.self, forKey: .routerKey)
        pinnedAt = try container.decode(Timestamp.self, forKey: .pinnedAt)
        renewAt = try container.decode(Timestamp.self, forKey: .renewAt)
        renewingSince = try container.decodeIfPresent(Timestamp.self, forKey: .renewingSince)
        dnsHandedOverAs = try container.decodeIfPresent(String.self, forKey: .dnsHandedOverAs)
        guard LeasePin.isIPv4(address), LeasePin.isIPv4(mask), LeasePin.isIPv4(router), RouterBlock.isInterfaceName(device) else {
            throw DecodingError.dataCorruptedError(forKey: .address, in: container, debugDescription: "not this version's")
        }
        unknownFields = UnknownKeys.read(from: decoder, known: LeasePinEntry.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(service, forKey: .service)
        try container.encode(device, forKey: .device)
        try container.encodeIfPresent(location, forKey: .location)
        try container.encode(phase, forKey: .phase)
        try container.encode(address, forKey: .address)
        try container.encode(mask, forKey: .mask)
        try container.encode(router, forKey: .router)
        try container.encodeIfPresent(clientID, forKey: .clientID)
        try container.encodeIfPresent(dnsOriginal, forKey: .dnsOriginal)
        try container.encodeIfPresent(dnsOurs, forKey: .dnsOurs)
        try container.encodeIfPresent(routerKey, forKey: .routerKey)
        try container.encode(pinnedAt, forKey: .pinnedAt)
        try container.encode(renewAt, forKey: .renewAt)
        try container.encodeIfPresent(renewingSince, forKey: .renewingSince)
        try container.encodeIfPresent(serviceID, forKey: .serviceID)
        try container.encodeIfPresent(dnsHandedOverAs, forKey: .dnsHandedOverAs)
        try UnknownKeys.write(unknownFields, to: encoder, known: LeasePinEntry.knownKeys)
    }

    /// The name of the system DNS fix's entry the pin's DNS is handed back to, and looked at for
    /// it: the one it was handed over to, else the service's own.
    public var followKey: String { dnsHandedOverAs ?? service }

    /// The setup the helper made, as networksetup reads it.
    public var pinnedMethod: LeasePinMethod { .manual(address: address, mask: mask, router: router) }

    public var description: String { "lease pin (\(phase.rawValue), DNS \(dnsOurs == nil ? "not ours" : "ours"))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the system DNS fix holds of the same service, as the pin goes by it.
public struct LeasePinFollow: Equatable, Sendable {
    /// The DNS fix has an entry for the service that is its own to put back (not left to the
    /// user) in the service's location: it owns the service's DNS.
    public var active: Bool
    /// That entry's original.
    public var original: DNSSetting?

    public init(active: Bool, original: DNSSetting?) {
        self.active = active
        self.original = original
    }

    public static let none = LeasePinFollow(active: false, original: nil)
}

/// What the helper read for one decision.
public struct LeasePinInput: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var now: Timestamp
    public var wanted: Bool
    public var protectionEnabled: Bool
    public var probation: Bool
    public var stopping: Bool
    /// The network location the services were read in; `nil` when not known.
    public var location: String?
    /// The record's entry (`HelperOriginals.leasePin`).
    public var entry: LeasePinEntry?
    /// The record holds a later version's entry: nothing is touched.
    public var laterVersion: Bool
    /// The primary physical service now (the first physical one in the service order with an
    /// IPv4 address), `nil` when there is none.
    public var candidate: LeasePinService?
    /// The service the entry names, as read now; `nil` when it is not listed.
    public var pinned: LeasePinService?
    /// Whether the router answered the check made for this look (made on every look while pinned,
    /// `nil` when none was made).
    public var routerAnswers: Bool?

    public init(now: Timestamp, wanted: Bool, protectionEnabled: Bool, probation: Bool = false, stopping: Bool = false,
                location: String?, entry: LeasePinEntry?, laterVersion: Bool = false, candidate: LeasePinService?,
                pinned: LeasePinService?, routerAnswers: Bool? = nil) {
        self.now = now
        self.wanted = wanted
        self.protectionEnabled = protectionEnabled
        self.probation = probation
        self.stopping = stopping
        self.location = location
        self.entry = entry
        self.laterVersion = laterVersion
        self.candidate = candidate
        self.pinned = pinned
        self.routerAnswers = routerAnswers
    }

    public var description: String {
        "lease pin input (wanted \(wanted), enabled \(protectionEnabled), entry \(entry?.phase.rawValue ?? "none"), "
            + "candidate \(candidate == nil ? "none" : "read"))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What a decision keeps between looks, in the helper's memory only.
public struct LeasePinMemory: Equatable, Sendable {
    /// Since when a pin waits for the router to answer.
    public var verifyingSince: Timestamp?
    /// Since when the router of a pin in effect has not been seen (no answer, or no check and no
    /// hardware address read): `verifyLimit` of it is another network.
    public var routerMissingSince: Timestamp?
    /// Networks not pinned again (the router did not answer after a pin), by `LeasePin.networkKey`.
    public var held: Set<String> = []
    /// Pins whose writes failed, in a row.
    public var failures = 0

    public init() {}
}

public enum LeasePinRestoreReason: String, Equatable, Sendable, CaseIterable {
    case notWanted
    case protectionOff
    case helperStopping
    /// The link went down, the router's hardware address changed (or one appeared where none was
    /// recorded), or the router was gone for `LeasePin.verifyLimit`.
    case networkChanged
    /// The router did not answer within `LeasePin.verifyLimit` after the pin.
    case routerSilent
    /// The service is no longer set up as the helper set it: the user's now. Only the record goes.
    case changedSince
    /// A renewal's lease did not come in `LeasePin.renewLimit`: the service stays on DHCP.
    case noLeaseOnRenewal
}

public enum LeasePinWait: String, Equatable, Sendable, CaseIterable {
    case notWanted
    case protectionOff
    case probation
    /// No physical service with an IPv4 address.
    case noService
    /// The service is not on DHCP (set up by hand, BOOTP), or has no lease yet.
    case noLease
    /// The lease is too short to pin (`LeasePin.minimumLease`), or more than half of it is used.
    case leaseTooShort
    /// The network location is not known, or the entry is another location's.
    case otherLocation
    /// The entry's service is not found (removed; or renamed, and neither its ID nor the pin's
    /// setup on its device finds it: `LeasePin.listedIndex`, `fallbackIndex`): kept on record.
    case serviceMissing
    case laterVersion
    /// This network's router did not answer after a pin: not pinned again here.
    case holding
    /// Pinned; the router's answer has not come yet.
    case verifying
    /// Back on DHCP for a renewal; the lease has not come yet.
    case renewing
    /// Pinned and in effect, but the router was not seen on this look: looked at again soon, and
    /// back to DHCP once it has been gone for `LeasePin.verifyLimit`. In memory and the log only;
    /// its status is the pin's (`applied`).
    case routerAway
    case inEffect
}

/// The DNS part of a pin.
public enum LeasePinDNS: Equatable, Sendable {
    /// Nothing is written: the DNS is the user's (set by hand), or the system DNS fix's.
    case leave
    /// Write this setting.
    case set(DNSSetting)
}

public enum LeasePinDecision: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Record `entry` (saved first), then set the service up by hand, then the DNS. `handOver`: the
    /// system DNS fix's original for the service becomes this (the pin's DNS), its old one is the
    /// pin's `dnsOriginal`.
    case pin(entry: LeasePinEntry, dns: LeasePinDNS, handOver: DNSSetting?)
    /// Put the service back to DHCP for a renewal (the entry's phase is `renewing`, saved first).
    case renew(entry: LeasePinEntry)
    /// In effect; the entry is recorded as given (the router's hardware address learnt once it
    /// answered after the pin), nothing is written.
    case keep(entry: LeasePinEntry)
    /// Put back what the entry says (`LeasePin.restorePlan`).
    case restore(LeasePinRestoreReason)
    case wait(LeasePinWait)

    public var description: String {
        switch self {
        case .pin(_, let dns, let handOver):
            return "pin (DNS " + (dns == .leave ? "left" : "set") + (handOver == nil ? ")" : ", handed over)")
        case .renew: return "renew"
        case .keep: return "in effect (router noted)"
        case .restore(let reason): return "restore (\(reason.rawValue))"
        case .wait(let reason): return "wait (\(reason.rawValue))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What putting a pinned service back takes.
public struct LeasePinRestore: Equatable, Sendable {
    /// Back to DHCP (with the client ID); `false` when the service is not set up as the helper set
    /// it (the user's, or on DHCP already).
    public var setDHCP: Bool
    public var clientID: String?
    /// The DNS to write back, `nil`: none.
    public var dns: DNSSetting?
    /// The system DNS fix owns the DNS and its original is the pin's: it takes the pin's original
    /// over (`DNSFollowEntry.original` becomes this), and nothing is written.
    public var handBack: DNSSetting?
    /// The service, or its setup (method), could not be read: nothing is written, and the entry
    /// stays on record.
    public var unreadable: Bool
    /// Only the service's DNS could not be read: the service still goes back to DHCP when it is
    /// set up as the helper set it (the pin's DNS works on either setup), no DNS is written, and
    /// the entry stays on record until the DNS is read again (`settled`).
    public var dnsUnread: Bool
    /// Settings found changed by somebody since (left as they are).
    public var conflicts: Int

    public init(setDHCP: Bool = false, clientID: String? = nil, dns: DNSSetting? = nil, handBack: DNSSetting? = nil,
                unreadable: Bool = false, dnsUnread: Bool = false, conflicts: Int = 0) {
        self.setDHCP = setDHCP
        self.clientID = clientID
        self.dns = dns
        self.handBack = handBack
        self.unreadable = unreadable
        self.dnsUnread = dnsUnread
        self.conflicts = conflicts
    }
}

public enum LeasePin {
    /// A lease shorter than this is not pinned: renewing it would put the record back every few
    /// minutes.
    public static let minimumLease: Timestamp = 600
    /// The earliest and the latest a renewal comes after a pin.
    public static let renewFloor: Timestamp = 300
    public static let renewCeiling: Timestamp = 43_200
    /// How long a renewal waits for the lease.
    public static let renewLimit: Timestamp = 30
    /// How long the router has to answer after a pin.
    public static let verifyLimit: Timestamp = 10
    /// How long the router has to answer the DNS query made before a pin.
    public static let dnsQueryLimit: Double = 2
    public static let failuresBeforeCannot = 3
    /// The most the stop spends putting the service back (`Helper.stop`, before the DNS fix's).
    public static let stopBudget: Double = 5

    /// When a lease pinned at `at` is renewed: at half its time (DHCP's T1) counted from when it
    /// was granted (`leaseStart`; the pin's moment when not known or not sensible), no later than
    /// the ceiling after the pin, no earlier than the floor after it, and never later than seven
    /// eighths of the lease (T2). An unknown or infinite lease: the ceiling.
    public static func renewAt(pinnedAt at: Timestamp, leaseSeconds: UInt32?, leaseStart: Timestamp? = nil) -> Timestamp {
        guard let seconds = leaseSeconds, seconds != UInt32.max else { return at + renewCeiling }
        let lease = Timestamp(seconds)
        let base = leaseStart.flatMap { start in start <= at && at - start <= lease ? start : nil } ?? at
        let due = max(min(base + lease / 2, at + renewCeiling), at + renewFloor)
        return max(at, min(due, base + lease * 7 / 8))
    }

    /// Whether more than half of the lease is used (by when it was granted, where known): such a
    /// lease is not pinned; the Mac's own DHCP renews it first, and the next look pins the new one.
    public static func moreThanHalfUsed(_ lease: LeasePinLease, now: Timestamp) -> Bool {
        guard let start = lease.start, let seconds = lease.seconds, seconds != UInt32.max, start <= now else { return false }
        return (now - start) * 2 > Timestamp(seconds)
    }

    /// The network a service is on, as the hold knows it: the router's hardware address where it
    /// is known, its address on that interface otherwise. Kept in memory only.
    public static func networkKey(_ service: LeasePinService) -> String? {
        if let key = service.routerKey { return "mac:" + key }
        guard let lease = service.lease else { return nil }
        return "ip:\(service.device) \(lease.router)"
    }

    /// The DNS of a pin: the router when it answers DNS, else the servers DHCP gave (in order, at
    /// most three), else the router all the same (a service set up by hand has no DNS of the
    /// network's).
    public static func pinDNS(lease: LeasePinLease, routerAnswersDNS: Bool) -> DNSSetting {
        let given = DNSFollow.normalized(lease.dnsServers).filter(isIPv4)
        if routerAnswersDNS || given.isEmpty { return .manual([lease.router]) }
        return .manual(Array(given.prefix(DNSFollow.maxServers)))
    }

    /// What a new pin records and writes of the DNS, with the system DNS fix as it stands:
    /// - the DNS fix owns the service's DNS and its original is "automatic": the pin writes
    ///   nothing; the DNS fix's original becomes the pin's DNS (`handOver`), which is what the
    ///   service must have once the DNS fix puts its setting back while the service is pinned
    ///   ("automatic" on a manual setup would be no DNS at all); the pin keeps the DNS fix's old
    ///   original, to hand back when it unpins (`restorePlan`'s `handBack`);
    /// - the DNS fix owns it and its original is servers the user set by hand: they work on the
    ///   manual setup and are the user's: nothing is written, recorded or handed over, and the DNS
    ///   fix keeps them as its original;
    /// - the DNS is the network's (none set by hand): the pin writes its DNS, its original is
    ///   "automatic";
    /// - servers set by hand: they work as they are, and are the user's: nothing is written or
    ///   recorded.
    public static func dnsOfPin(current: DNSSetting?, follow: LeasePinFollow, pinDNS: DNSSetting)
        -> (original: DNSSetting?, ours: DNSSetting?, write: LeasePinDNS, handOver: DNSSetting?) {
        if follow.active, let original = follow.original {
            guard original.normalized == .automatic else { return (nil, nil, .leave, nil) }
            return (original, pinDNS, .leave, pinDNS)
        }
        switch current {
        case .automatic?: return (.automatic, pinDNS, .set(pinDNS), nil)
        case .manual?: return (nil, nil, .leave, nil)
        // Not readable: `decide` does not pin then; nothing is written or recorded.
        case nil: return (nil, nil, .leave, nil)
        }
    }

    // MARK: Decision

    public static func decide(_ input: LeasePinInput, memory: LeasePinMemory) -> (LeasePinDecision, LeasePinMemory) {
        var memory = memory
        guard !input.laterVersion else { return (.wait(.laterVersion), memory) }
        if let entry = input.entry {
            return decideWithEntry(entry, input, &memory)
        }
        memory.verifyingSince = nil
        memory.routerMissingSince = nil
        guard !input.stopping, input.wanted else {
            memory.held = []
            memory.failures = 0
            return (.wait(.notWanted), memory)
        }
        guard input.protectionEnabled else { return (.wait(.protectionOff), memory) }
        guard !input.probation else { return (.wait(.probation), memory) }
        guard input.location != nil else { return (.wait(.otherLocation), memory) }
        guard let service = input.candidate else { return (.wait(.noService), memory) }
        // A network the hold was made for: until the Mac is on another one.
        let key = networkKey(service)
        if let key = key, memory.held.contains(key) { return (.wait(.holding), memory) }
        if !memory.held.isEmpty, key != nil { memory.held = memory.held.filter { $0 == key } }
        guard memory.failures < failuresBeforeCannot else { return (.wait(.holding), memory) }
        // A DNS setting that cannot be read is not pinned: were it the network's, the pin would
        // leave the service with none.
        guard service.linkActive, service.method == .dhcp, service.dns != nil, let lease = service.lease, isIPv4(lease.address),
              isIPv4(lease.mask), isIPv4(lease.router), RouterBlock.isInterfaceName(service.device) else { return (.wait(.noLease), memory) }
        if let seconds = lease.seconds, Timestamp(seconds) < minimumLease { return (.wait(.leaseTooShort), memory) }
        if moreThanHalfUsed(lease, now: input.now) { return (.wait(.leaseTooShort), memory) }
        return (.pin(entry: newEntry(service, lease, input), dns: .leave, handOver: nil), memory)
    }

    /// The entry a first pin records (its DNS filled in by `withDNS` once the router was asked).
    static func newEntry(_ service: LeasePinService, _ lease: LeasePinLease, _ input: LeasePinInput) -> LeasePinEntry {
        LeasePinEntry(service: service.name, device: service.device, location: input.location, phase: .pinned, address: lease.address,
                      mask: lease.mask, router: lease.router, clientID: service.clientID, dnsOriginal: nil, dnsOurs: nil,
                      routerKey: service.routerKey, pinnedAt: input.now,
                      renewAt: renewAt(pinnedAt: input.now, leaseSeconds: lease.seconds, leaseStart: lease.start),
                      serviceID: service.id.flatMap { isServiceID($0) ? $0 : nil })
    }

    /// A pin decided by `decide` completed with its DNS, once the router was asked whether it
    /// answers DNS (one query, `dnsQueryLimit`): what to record, write and hand over.
    public static func withDNS(_ decision: LeasePinDecision, service: LeasePinService?, routerAnswersDNS: Bool,
                               follow: LeasePinFollow) -> LeasePinDecision {
        guard case .pin(var entry, _, _) = decision, let service = service, let lease = service.lease else { return decision }
        // A renewal's pin keeps what the first one recorded of the DNS: the original is from
        // before the first pin. Only DNS the network gives again (none set by hand) is written.
        if entry.dnsOurs != nil || entry.dnsOriginal != nil {
            if service.dns == .automatic, let ours = entry.dnsOurs, !follow.active { return .pin(entry: entry, dns: .set(ours), handOver: nil) }
            return .pin(entry: entry, dns: .leave, handOver: nil)
        }
        let chosen = pinDNS(lease: lease, routerAnswersDNS: routerAnswersDNS)
        let dns = dnsOfPin(current: service.dns, follow: follow, pinDNS: chosen)
        entry.dnsOriginal = dns.original
        entry.dnsOurs = dns.ours
        if dns.handOver != nil { entry.dnsHandedOverAs = entry.service }
        return .pin(entry: entry, dns: dns.write, handOver: dns.handOver)
    }

    private static func decideWithEntry(_ entry: LeasePinEntry, _ input: LeasePinInput, _ memory: inout LeasePinMemory)
        -> (LeasePinDecision, LeasePinMemory) {
        // Another location's entry: its service is not one networksetup reaches from here.
        guard entry.location == nil || entry.location == input.location, input.location != nil || entry.location == nil else {
            memory.verifyingSince = nil
            memory.routerMissingSince = nil
            return (.wait(.otherLocation), memory)
        }
        func back(_ reason: LeasePinRestoreReason) -> (LeasePinDecision, LeasePinMemory) {
            memory.verifyingSince = nil
            memory.routerMissingSince = nil
            return (.restore(reason), memory)
        }
        if input.stopping { return back(.helperStopping) }
        guard input.wanted else { return back(.notWanted) }
        guard input.protectionEnabled else { return back(.protectionOff) }
        guard let service = input.pinned else {
            memory.verifyingSince = nil
            memory.routerMissingSince = nil
            return (.wait(.serviceMissing), memory)
        }
        switch entry.phase {
        case .pinned:
            guard let method = service.method else { return (.wait(.inEffect), memory) }
            guard method == entry.pinnedMethod else { return back(.changedSince) }
            // A link down (the moment after a wake, before Wi-Fi has joined again) gets the grace a
            // router gone gets: back to DHCP once down for `verifyLimit`.
            guard service.linkActive else {
                let since = memory.routerMissingSince ?? input.now
                memory.routerMissingSince = since
                if input.now - since >= verifyLimit || input.now < since { return back(.networkChanged) }
                return (.wait(.routerAway), memory)
            }
            // Router hardware addresses are compared only where both are known. An entry with none
            // recorded learns it when the router answers after the pin; past that check, a router
            // seen where none was recorded is not known to be the same one.
            if let then = entry.routerKey {
                if let now = service.routerKey, now != then { return back(.networkChanged) }
            } else if service.routerKey != nil, memory.verifyingSince == nil {
                return back(.networkChanged)
            }
            if let since = memory.verifyingSince {
                if input.routerAnswers == true {
                    memory.verifyingSince = nil
                    memory.routerMissingSince = nil
                    memory.failures = 0
                    if entry.routerKey == nil, let key = service.routerKey {
                        var keyed = entry
                        keyed.routerKey = key
                        return (.keep(entry: keyed), memory)
                    }
                } else if input.now - since >= verifyLimit {
                    memory.held.insert(networkKey(service) ?? "ip:\(entry.device) \(entry.router)")
                    return back(.routerSilent)
                } else {
                    return (.wait(.verifying), memory)
                }
            }
            // On every look: the router must still be there. Gone (no answer; or no check made and
            // no hardware address read) for `verifyLimit`: another network, back to DHCP.
            if input.routerAnswers == false || (input.routerAnswers == nil && service.routerKey == nil) {
                let since = memory.routerMissingSince ?? input.now
                memory.routerMissingSince = since
                if input.now - since >= verifyLimit || input.now < since { return back(.networkChanged) }
                return (.wait(.routerAway), memory)
            }
            memory.routerMissingSince = nil
            guard input.now < entry.renewAt else {
                var renewing = entry
                renewing.phase = .renewing
                renewing.renewingSince = input.now
                return (.renew(entry: renewing), memory)
            }
            return (.wait(.inEffect), memory)
        case .renewing:
            memory.routerMissingSince = nil
            // A lease more than half used (an old one published again) or a DNS setting that
            // cannot be read: waited on, within `renewLimit`.
            if service.linkActive, service.method == .dhcp, service.dns != nil, let lease = service.lease, isIPv4(lease.address),
               isIPv4(lease.mask), isIPv4(lease.router), !moreThanHalfUsed(lease, now: input.now) {
                // The same network: pinned again with the new lease's values (the address may
                // have changed). Another network: back, and the next look pins it afresh.
                if let now = service.routerKey, let then = entry.routerKey, now != then { return back(.networkChanged) }
                if lease.router != entry.router { return back(.networkChanged) }
                if let seconds = lease.seconds, Timestamp(seconds) < minimumLease { return back(.noLeaseOnRenewal) }
                var next = entry
                next.phase = .pinned
                next.renewingSince = nil
                next.address = lease.address
                next.mask = lease.mask
                next.router = lease.router
                next.routerKey = service.routerKey ?? entry.routerKey
                next.pinnedAt = input.now
                next.renewAt = renewAt(pinnedAt: input.now, leaseSeconds: lease.seconds, leaseStart: lease.start)
                return (.pin(entry: next, dns: .leave, handOver: nil), memory)
            }
            let since = entry.renewingSince ?? entry.renewAt
            if input.now - since >= renewLimit || input.now < since { return back(.noLeaseOnRenewal) }
            return (.wait(.renewing), memory)
        }
    }

    /// Call after a pin's writes: the router's answer is then waited for (`verifyLimit`), and a
    /// write that failed counts towards `failuresBeforeCannot`.
    public static func notePin(_ memory: inout LeasePinMemory, written: Bool, now: Timestamp) {
        if written {
            memory.verifyingSince = now
        } else {
            memory.failures += 1
            memory.verifyingSince = nil
        }
    }

    /// Call when the Mac woke (before the look made at once): the time asleep does not count
    /// against the router. A pin being verified gets its full time again, and a router missing
    /// since before the sleep is timed from the first look after it.
    public static func noteWake(_ memory: inout LeasePinMemory, now: Timestamp) {
        if memory.verifyingSince != nil { memory.verifyingSince = now }
        memory.routerMissingSince = nil
    }

    // MARK: Finding the pinned service

    /// Whether a text can be a network service's ID as the record keeps it (it also goes into a
    /// dynamic-store key, so no "/").
    public static func isServiceID(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 128 else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))) || scalar == "-" || scalar == "_" || scalar == "."
        }
    }

    /// The listed service the entry is of: the one with its ID (a rename keeps it), else the one
    /// with its name. `nil`: neither is listed (then `fallbackIndex`).
    public static func listedIndex(of entry: LeasePinEntry, in services: [LeasePinListing]) -> Int? {
        if let id = entry.serviceID, let index = services.firstIndex(where: { $0.id == id }) { return index }
        return services.firstIndex(where: { $0.name == entry.service })
    }

    /// When neither the entry's ID nor its name is listed (renamed, and recorded without an ID):
    /// among the services read on the entry's device, the one set up exactly as the helper set it,
    /// when there is exactly one. Two such: neither is known to be the pin's.
    public static func fallbackIndex(of entry: LeasePinEntry, in read: [LeasePinService]) -> Int? {
        let matches = read.indices.filter { read[$0].device == entry.device && read[$0].method == entry.pinnedMethod }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The entry with the name and the ID of the service found for it now, so the writes reach it
    /// under the name the user gave it since and the next look finds it by ID; `nil` when nothing
    /// changed (or nothing was found).
    public static func following(_ entry: LeasePinEntry, found: LeasePinService?) -> LeasePinEntry? {
        guard let found = found, !found.name.isEmpty else { return nil }
        var next = entry
        next.service = found.name
        if let id = found.id, isServiceID(id) { next.serviceID = id }
        return next == entry ? nil : next
    }

    // MARK: Restore

    /// What putting the entry back takes, three-way: the service goes back to DHCP only while it
    /// is set up as the helper set it, and its DNS only while it holds the pin's DNS. While the
    /// system DNS fix owns the service's DNS and holds the pin's DNS as its original, the pin's
    /// original is handed back to it (`handBack`) and nothing is written: its own restore writes
    /// it. `service`: the service as read now, `nil` when not listed or not readable. Only a
    /// service or a method that cannot be read stops the restore (`unreadable`); a DNS that cannot
    /// be read only leaves the DNS out (`dnsUnread`).
    public static func restorePlan(entry: LeasePinEntry, service: LeasePinService?, follow: LeasePinFollow) -> LeasePinRestore {
        guard let service = service, let method = service.method else { return LeasePinRestore(unreadable: true) }
        var out = LeasePinRestore(clientID: entry.clientID)
        switch method {
        case entry.pinnedMethod: out.setDHCP = true
        case .dhcp: break
        default: out.conflicts += 1
        }
        guard let ours = entry.dnsOurs else { return out }
        if follow.active, let original = follow.original, original.normalized == ours.normalized {
            out.handBack = entry.dnsOriginal ?? .automatic
            return out
        }
        guard let found = service.dns else {
            out.dnsUnread = true
            return out
        }
        if found.normalized == ours.normalized {
            out.dns = entry.dnsOriginal ?? .automatic
        } else if found.normalized != (entry.dnsOriginal ?? .automatic).normalized {
            out.conflicts += 1
        }
        return out
    }

    /// What of a restore follows `-setdhcp`, by the service read again after it: the DNS is
    /// written (`plan.dns`) and the original handed back to the system DNS fix (`plan.handBack`)
    /// only once the service reads as DHCP. A service still set up by hand (the write failed or
    /// was not made in time, or the user's own setup) has no DNS of the network's: it keeps the
    /// pin's DNS, which works on it, and the DNS fix keeps the pin's DNS as its original.
    public static func dnsStep(_ plan: LeasePinRestore, after service: LeasePinService?)
        -> (dhcpBack: Bool, dns: DNSSetting?, handBack: DNSSetting?) {
        guard service?.method == .dhcp else { return (false, nil, nil) }
        return (true, plan.dns, plan.handBack)
    }

    /// Whether the entry may be forgotten after a restore's writes, by a reading made after them:
    /// the service no longer set up as the helper set it, and its DNS no longer the pin's (or
    /// handed back, or never the helper's). The user's own setup (not DHCP) is left as it is
    /// (`dnsStep`), but the record stays while the service still holds the pin's DNS, or while the
    /// system DNS fix holds the pin's DNS as its original (`followHoldsOurs`): a later return to
    /// DHCP, restoring everything or the uninstaller then still puts the DNS from before the pin
    /// back. One not readable stays on record.
    public static func settled(entry: LeasePinEntry, after service: LeasePinService?, handedBack: Bool,
                               followHoldsOurs: Bool = false) -> Bool {
        guard let service = service, let method = service.method else { return false }
        guard method != entry.pinnedMethod else { return false }
        guard method == .dhcp else {
            guard let ours = entry.dnsOurs else { return true }
            if followHoldsOurs { return false }
            guard let found = service.dns else { return false }
            return found.normalized != ours.normalized
        }
        guard let ours = entry.dnsOurs, !handedBack else { return true }
        // A DNS-fix entry still holding the pin's DNS as its original (under the service's old name
        // after a rename): kept, so that the original can still be handed back to it.
        if followHoldsOurs { return false }
        guard let found = service.dns else { return false }
        return found.normalized != ours.normalized || ours.normalized == (entry.dnsOriginal ?? .automatic).normalized
    }

    /// Whether the system DNS fix still holds the pin's DNS as the original of the entry the pin
    /// handed it over to (`follow` read for `entry.followKey`): the record then stays, so that the
    /// DNS from before the pin can be handed back (`settled`'s `followHoldsOurs`). Only that entry:
    /// another service's entry whose original is the same servers by coincidence, or one the DNS
    /// fix leaves to the user (`active` false), is never the pin's to hand anything back to.
    public static func followHoldsOurs(entry: LeasePinEntry, follow: LeasePinFollow) -> Bool {
        guard let ours = entry.dnsOurs, follow.active, let original = follow.original else { return false }
        return original.normalized == ours.normalized
    }

    /// Where the fix stands, `nil` when it is not wanted.
    public static func status(_ decision: LeasePinDecision, wanted: Bool, memory: LeasePinMemory) -> FixStatus? {
        guard wanted else { return nil }
        if memory.failures >= failuresBeforeCannot { return .cannotOnThisMac }
        switch decision {
        case .wait(.inEffect), .wait(.routerAway), .keep: return .applied
        case .wait(.holding), .restore(.routerSilent): return .cannotOnThisMac
        default: return .pending
        }
    }

    // MARK: Commands

    /// networksetup's arguments that set the service up by hand with the entry's values.
    public static func manualArguments(_ entry: LeasePinEntry) -> [String]? {
        guard isIPv4(entry.address), isIPv4(entry.mask), isIPv4(entry.router), !entry.service.isEmpty, !entry.service.hasPrefix("-") else {
            return nil
        }
        return ["-setmanual", entry.service, entry.address, entry.mask, entry.router]
    }

    /// The arguments that put the service back to DHCP, with its client ID.
    public static func dhcpArguments(service: String, clientID: String?) -> [String]? {
        guard !service.isEmpty, !service.hasPrefix("-") else { return nil }
        if let id = clientID, !id.isEmpty, !id.hasPrefix("-"), id.utf8.count <= 255 { return ["-setdhcp", service, id] }
        return ["-setdhcp", service]
    }

    /// The method `networksetup -getinfo` names ("DHCP Configuration", "Manual Configuration"
    /// with "IP address:", "Subnet mask:", "Router:"), and the client ID; `nil` method when it
    /// cannot be read.
    public static func parseInfo(_ output: String) -> (method: LeasePinMethod?, clientID: String?) {
        var fields: [String: String] = [:]
        var head: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if head == nil, line.hasSuffix("Configuration") { head = line }
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, fields[parts[0]] == nil { fields[parts[0]] = parts[1] }
        }
        let clientID = fields["Client ID"].flatMap { $0.isEmpty ? nil : $0 }
        switch head {
        case "DHCP Configuration"?: return (.dhcp, clientID)
        case "Manual Configuration"?:
            guard let address = fields["IP address"], let mask = fields["Subnet mask"], let router = fields["Router"],
                  isIPv4(address), isIPv4(mask), isIPv4(router) else { return (.other, clientID) }
            return (.manual(address: address, mask: mask, router: router), clientID)
        case nil: return (nil, clientID)
        default: return (.other, clientID)
        }
    }

    /// A dotted IPv4 address in its usual form.
    public static func isIPv4(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv4 else { return false }
        return address.fullText == text
    }
}
