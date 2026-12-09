import Foundation

// "System DNS follows the VPN" (0.4.4, U21 §2C): the helper's one opt-in fix.
//
// With a VPN client whose tunnel carries the default route, macOS can still send its DNS queries to
// the provider's server over Wi-Fi: the client sets the system's DNS on its own service, and the
// physical services keep the network's. The provider then sees every name the Mac looks up. While
// the fix is wanted, the helper points the DNS of each physical service at a server answered
// through the tunnel, and only for as long as that is safe:
//
// - the tunnel carries the default route (`DaemonVPNPolicy.tunnelCarriesRoute`), read by the helper;
// - the target answers through the tunnel: servers the system already sends into the tunnel with a
//   word that they answer there (the client's fake addresses, or root's own sight of a VPN daemon),
//   else a resolver on this Mac run by root (the client's code before any other);
// - the conditions held for `settle` seconds, and at most `maxAppliesPerMinute` applies a minute;
// - after a change the resolver has to be seen answering through the tunnel within `verifyGrace`
//   seconds; a real answer, or none in time, puts the settings back at once and holds off for
//   `hold` seconds or until the network or the resolvers change.
//
// The moment the tunnel stops carrying the route, the resolver goes, protection is turned off, the
// fix is not wanted any more or the helper stops, the recorded settings go back, three-way: a
// setting the user changed since is the user's, left as it is and forgotten. Nothing here is
// carried out: the helper reads, calls `decide`, records (`HelperOriginals.keepDNS`) and writes.
//
// networksetup lists, reads and writes the services of the current network location only, by
// name, and two locations can each have a "Wi-Fi". So each setting on record carries its location
// (`DNSFollowEntry.location`), and is read, put back or forgotten only while the Mac is in that
// location (`inLocation`). While one of another location is on record, or the location cannot be
// read, or a service on record is not listed (renamed or removed), nothing new is applied, and
// such a setting stays on record and is reported as not back.
//
// The addresses involved are the user's network's: no description or mirror here shows one, nor a
// service's name.

/// The DNS setting of one network service.
public enum DNSSetting: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// None set by hand: the network's (DHCP's, the router's).
    case automatic
    /// Servers set by hand, in order.
    case manual([String])

    /// As a record entry's value: none set by hand reads as `absent`, as networksetup's "Empty" does.
    public var fixValue: FixValue {
        switch self {
        case .automatic: return .absent
        case .manual(let servers): return .list(servers)
        }
    }

    public init?(fixValue: FixValue) {
        switch fixValue {
        case .absent: self = .automatic
        case .list(let servers) where !servers.isEmpty: self = .manual(servers)
        default: return nil
        }
    }

    /// The same with each address in canonical form, once (`DNSFollow.normalized`).
    public var normalized: DNSSetting {
        switch self {
        case .automatic: return .automatic
        case .manual(let servers): return .manual(DNSFollow.normalized(servers))
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case mode, servers
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // Strict: a mode this version does not know, or a field it does not know, is a later version's
    // setting, which this version could not put back as it was. The entry holding it is then kept
    // verbatim and never acted on (`HelperOriginals.dnsUnreadable`).
    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: AnyCodingKey.self).allKeys.map(\.stringValue)
        guard keys.allSatisfy(DNSSetting.knownKeys.contains) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown field of a DNS setting"))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .mode) {
        case "automatic" where !container.contains(.servers):
            self = .automatic
        case "manual":
            let servers = try container.decode([String].self, forKey: .servers)
            guard !servers.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .servers, in: container, debugDescription: "no servers")
            }
            self = .manual(servers)
        default:
            throw DecodingError.dataCorruptedError(forKey: .mode, in: container, debugDescription: "unknown DNS mode")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .automatic:
            try container.encode("automatic", forKey: .mode)
        case .manual(let servers):
            try container.encode("manual", forKey: .mode)
            try container.encode(servers, forKey: .servers)
        }
    }

    /// Counted, never listed.
    public var description: String {
        switch self {
        case .automatic: return "automatic"
        case .manual(let servers): return "<\(servers.count) entries>"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the helper recorded of one service before the fix first changed its DNS.
public struct DNSFollowEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The setting before the fix's first change: what a restore puts back. Never overwritten.
    public var original: DNSSetting
    /// What the fix set last.
    public var ours: DNSSetting
    /// What the fix set before `ours`, oldest first, each once, for as long as no reading has shown
    /// `ours` in place: a write that failed or has not ended leaves one of these on the service, and
    /// it is the fix's own, never the user's (`DNSFollow.reconcile`, `HelperFixes.fixRecord`).
    /// Never cut short. Once the service reads as `ours`, only those that point at a resolver on
    /// this Mac stay (`DNSFollow.pointsAtThisMac`): software that puts back what it found (a client
    /// that sets the system DNS around its own session) can put one of them back, and that
    /// resolver goes with the client.
    public var earlierOurs: [DNSSetting] = []
    /// When the original was recorded.
    public var at: Timestamp
    /// The user changed the setting while the fix stood (`DNSFollow.reconcile`): it is the user's
    /// now, never written again and never put back; the next restore that forgets the user's
    /// settings forgets it. Only while the service holds no value of the fix's: one that holds one
    /// again is the fix's again (`reconcile`), and while it does, nothing forgets it
    /// (`HelperFixes.fixRecord`, `DNSFollow.finishRestore`, `DNSFollow.usersSettings`).
    public var leftAlone: Bool
    /// The network location the service belongs to (macOS: the ID of the current set of the
    /// network preferences when the original was read; never its name, never logged). networksetup
    /// reads and writes the services of the current location only, by name, and another location
    /// can have a service of the same name: a reading there says nothing about this entry, and a
    /// write there would land on another service (`DNSFollow.inLocation`). `nil`: recorded before
    /// this version knew it, which counts as the current location's.
    public var location: String?
    /// Fields a later version added, exactly as read: written back, never interpreted or logged.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(original: DNSSetting, ours: DNSSetting, at: Timestamp, leftAlone: Bool = false, location: String? = nil) {
        self.original = original
        self.ours = ours
        self.at = at
        self.leftAlone = leftAlone
        self.location = location
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case original, ours, earlierOurs, at, leftAlone, location
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original = try container.decode(DNSSetting.self, forKey: .original)
        ours = try container.decode(DNSSetting.self, forKey: .ours)
        earlierOurs = try container.decodeIfPresent([DNSSetting].self, forKey: .earlierOurs) ?? []
        at = try container.decode(Timestamp.self, forKey: .at)
        leftAlone = try container.decodeIfPresent(Bool.self, forKey: .leftAlone) ?? false
        location = try container.decodeIfPresent(String.self, forKey: .location)
        unknownFields = UnknownKeys.read(from: decoder, known: DNSFollowEntry.knownKeys)
    }

    // "leftAlone" only when it holds, "earlierOurs" only when there are any, "location" only when
    // known: an entry is otherwise the same bytes whoever wrote it.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(original, forKey: .original)
        try container.encode(ours, forKey: .ours)
        if !earlierOurs.isEmpty { try container.encode(earlierOurs, forKey: .earlierOurs) }
        try container.encode(at, forKey: .at)
        if leftAlone { try container.encode(true, forKey: .leftAlone) }
        try container.encodeIfPresent(location, forKey: .location)
        try UnknownKeys.write(unknownFields, to: encoder, known: DNSFollowEntry.knownKeys)
    }

    public var description: String {
        "DNS entry (was \(original), ours \(ours)" + (earlierOurs.isEmpty ? "" : ", \(earlierOurs.count) earlier")
            + (leftAlone ? ", left alone" : "") + ")"
    }

    /// Every value the fix has written that may still be in place: the earlier ones and `ours`.
    public var allOurs: [DNSSetting] { earlierOurs + [ours] }

    /// Whether a service that reads `found` holds a value of the fix's.
    func holdsOurs(_ found: DNSSetting) -> Bool {
        let found = found.normalized
        return allOurs.contains { $0.normalized == found }
    }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Where the target servers come from.
public enum DNSFollowSource: String, Equatable, Sendable, CaseIterable {
    /// The servers the system already sends into the tunnel, with a word that they answer there.
    case tunnelServers
    /// A resolver on this Mac run by root (the client's own before any other).
    case clientResolver
}

/// Why the fix's settings go back.
public enum DNSFollowRestoreReason: String, Equatable, Sendable, CaseIterable {
    case notWanted
    case protectionOff
    case helperStopping
    /// The tunnel no longer carries the default route, or the environment reading is stale.
    case tunnelDropped
    /// No resolver of root's on this Mac to point at any more.
    case resolverGone
    /// The resolver answered with real addresses, or not within `DNSFollow.verifyGrace`.
    case notAnswering

    /// Whether the settings the user changed while the fix stood (`leftAlone`) are forgotten with
    /// this restore: only when the fix is turned off or protection is (the user's own word that the
    /// fix is to start afresh), never while the fix stays wanted. A drop of the tunnel, a resolver
    /// that went or did not answer, and a stop of the helper (a restart, an update, a reboot) keep
    /// them the user's: forgotten then, the next apply would write over the user's own choice.
    public var forgetsUsersSettings: Bool { self == .notWanted || self == .protectionOff }
}

/// Why nothing is written now.
public enum DNSFollowWaitReason: String, Equatable, Sendable, CaseIterable {
    case notWanted
    /// An update's probation: nothing new is applied.
    case probation
    case protectionOff
    case noTunnel
    case noResolver
    /// A resolver on this Mac is another user's: queries could reach that user's program.
    case resolverNotRoot
    /// No physical service whose DNS could be read.
    case noPhysicalService
    /// A setting on record belongs to another network location, or the current location could not
    /// be read: nothing new is applied until the Mac is back in that location and the setting has
    /// gone back (`DNSFollow.inLocation`).
    case otherLocation
    /// A setting on record is of a service the current location does not list (renamed or
    /// removed): it stays on record, and nothing new is applied while it does.
    case serviceMissing
    /// The conditions have not held for `DNSFollow.settle` seconds yet.
    case settling
    case rateLimited
    /// After a restore for want of an answer, or repeated failed writes.
    case holding
    /// The target is in place; the word that it answers through the tunnel has not come yet.
    case verifying
    /// In place and answering through the tunnel.
    case inEffect
}

public enum DNSFollowDecision: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Point the physical services at `target` (`DNSFollow.steps`).
    case apply(target: [String], source: DNSFollowSource)
    /// Put the recorded settings back (`DNSFollow.restorePlan`).
    case restore(DNSFollowRestoreReason)
    case wait(DNSFollowWaitReason)

    /// Labels only: never an address.
    public var description: String {
        switch self {
        case .apply(let target, let source): return "apply (\(target.count) server(s), \(source.rawValue))"
        case .restore(let reason): return "restore (\(reason.rawValue))"
        case .wait(let reason): return "wait (\(reason.rawValue))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the helper read for one decision.
public struct DNSFollowInput: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var now: Timestamp
    /// The fix is among the wanted ones (`HelperFixState.isWanted`).
    public var wanted: Bool
    /// `HelperRecord.enabled`.
    public var protectionEnabled: Bool
    /// An update's probation is running.
    public var probation: Bool
    /// The helper is stopping (any mode): everything goes back.
    public var stopping: Bool
    /// `.unknown` when not read or too old.
    public var environment: HelperEnvironment
    /// The system's DNS servers (State:/Network/Global/DNS), `nil` when not read.
    public var globalDNS: [String]?
    /// The sockets on port 53 of this Mac.
    public var listeners: [ResolverListener]
    public var daemonVPN: DaemonVPNHelperFacts?
    /// The agent's fake-IP word on the DNS in effect (`HelperLoop.probedFakeIP`).
    public var fakeIPWord: Bool?
    /// Every network service with its DNS setting (`nil` where it could not be read).
    public var services: [FixFacts.NetworkService]
    /// `HelperOriginals.dnsServers`.
    public var originals: [String: DNSFollowEntry]
    /// The services a later version's entry holds (`HelperOriginals.dnsUnreadable`): never written.
    public var laterServices: Set<String>
    /// The network now, `nil` when not read.
    public var network: NetworkSignature?
    /// The network location `services` were read in (`FixFacts.networkLocation`); `nil` when it
    /// could not be read, or changed while they were read: nothing new is applied then. The
    /// default, an empty ID, is one location like any other (where locations are not told apart).
    public var location: String?

    public init(now: Timestamp, wanted: Bool, protectionEnabled: Bool, probation: Bool, stopping: Bool, environment: HelperEnvironment,
                globalDNS: [String]?, listeners: [ResolverListener], daemonVPN: DaemonVPNHelperFacts?, fakeIPWord: Bool?,
                services: [FixFacts.NetworkService], originals: [String: DNSFollowEntry], laterServices: Set<String> = [],
                network: NetworkSignature?, location: String? = "") {
        self.now = now
        self.wanted = wanted
        self.protectionEnabled = protectionEnabled
        self.probation = probation
        self.stopping = stopping
        self.environment = environment
        self.globalDNS = globalDNS
        self.listeners = listeners
        self.daemonVPN = daemonVPN
        self.fakeIPWord = fakeIPWord
        self.services = services
        self.originals = originals
        self.laterServices = laterServices
        self.network = network
        self.location = location
    }

    public var description: String {
        "DNS follow input (wanted \(wanted), enabled \(protectionEnabled), \(services.count) service(s), \(originals.count) entr(ies))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the decision keeps between looks, in the helper's memory only (a restart starts afresh:
/// the conditions settle anew).
public struct DNSFollowMemory: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Since when the conditions for applying have held without a break.
    public var readySince: Timestamp?
    /// When each apply of the last `DNSFollow.window` seconds was decided.
    public var applies: [Timestamp] = []
    /// Since when the target has been in place without a word that it answers.
    public var verifyingSince: Timestamp?
    /// Nothing is applied before this, unless the network or the resolvers change. Infinite after a
    /// target that did not answer: only another network or other resolvers end that hold (or the
    /// fix turned off and on), never time alone; a resolver that never answers is pointed at once
    /// per network and resolver, not once every hold period.
    public var holdUntil: Timestamp?
    public var holdNetwork: NetworkSignature?
    /// The resolvers on this Mac when the hold began, address and process (`DNSFollow.listenerKeys`):
    /// a client that starts again is another process, and ends the hold.
    public var holdListeners: [String]?
    /// The fix was in effect at least once since it was last wanted.
    public var seenInEffect = false
    /// Failed writes in a row.
    public var failures = 0

    public init() {}

    /// Call after carrying out the steps of an apply. `DNSFollow.failuresBeforeCannot` failures in a
    /// row are cannot-on-this-Mac and hold off for `DNSFollow.hold` seconds (a write that does not
    /// take points nothing anywhere: trying again later costs nothing); one that takes ends the count.
    public mutating func noteWrites(failed: Bool, input: DNSFollowInput) {
        guard failed else {
            failures = 0
            return
        }
        failures += 1
        if failures >= DNSFollow.failuresBeforeCannot { startHold(input) }
    }

    /// `untilChange`: no end in time (a target that did not answer).
    mutating func startHold(_ input: DNSFollowInput, untilChange: Bool = false) {
        holdUntil = untilChange ? .infinity : input.now + DNSFollow.hold
        holdNetwork = input.network
        holdListeners = DNSFollow.listenerKeys(input.listeners)
        readySince = nil
        verifyingSince = nil
    }

    mutating func endHold() {
        holdUntil = nil
        holdNetwork = nil
        holdListeners = nil
    }

    public var description: String {
        "DNS follow memory (\(applies.count) recent apply(ies), verifying \(verifyingSince != nil), holding \(holdUntil != nil), "
            + "\(failures) failure(s))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The window's memory of the row (`ProtectionAgent`): "restored because the VPN stopped carrying
/// all traffic" (`fnDNSFollowRestored`) only after the fix was seen in effect, stopped being in
/// effect while still wanted, and the helper's own lock in the same status names a reason of the
/// route (offline, no tunnel, a proxy only, the route not known): the conditions the helper
/// restores on as `tunnelDropped` (`DaemonVPNPolicy.routeIsNoTunnel`). Any other restore (the
/// resolver answered for real or not at all) happens with the tunnel carrying the route, and the
/// row says "waiting". The status carries no new field for it: a 0.4.3 agent decodes it strictly.
public struct DNSFollowRowMemory: Equatable, Sendable {
    private var seenApplied = false
    public private(set) var dropped = false

    /// The lock's reasons that say the tunnel does not carry the default route.
    static let routeReasons = Set(DaemonVPNPolicy.routeIsNoTunnel.map(LockReason.init))

    public init() {}

    /// `lock` is the helper's lock from the same status (`HelperStatus.lock`); `nil`: not known,
    /// and then no drop is said.
    public mutating func observe(_ status: FixStatus?, lock: LockState? = nil) {
        switch status {
        case .applied?:
            seenApplied = true
            dropped = false
        case .pending?:
            let routeGone = lock.map { !DNSFollowRowMemory.routeReasons.isDisjoint(with: $0.reasons) } ?? false
            dropped = seenApplied && routeGone
        default:
            seenApplied = false
            dropped = false
        }
    }
}

public enum DNSFollow {
    /// How long the conditions must hold before an apply.
    public static let settle: Timestamp = 5
    public static let maxAppliesPerMinute = 2
    public static let window: Timestamp = 60
    /// How long a target in place may go without a word that it answers through the tunnel.
    public static let verifyGrace: Timestamp = 15
    /// How long nothing is applied after a restore for want of an answer.
    public static let hold: Timestamp = 600
    /// What networksetup is given at most.
    public static let maxServers = 3
    public static let failuresBeforeCannot = 3
    /// The most the restore at the helper's stop takes in all (`Helper.restoreDNSFollowOnStop`):
    /// launchd kills a job 20 s after SIGTERM unless its ExitTimeOut says otherwise, and the
    /// helper's job sets none; the apps are let go on before it.
    public static let stopBudget: Double = 12
    /// Of that, the most the stop waits for a write under way to end (`dnsWriteLock`).
    public static let stopLockWait: Double = 5

    /// The time limit for one tool: `timeout`, cut to what is left before `deadline`; `nil` when
    /// too little is left to run one (under half a second).
    public static func timeLimit(_ timeout: Double, deadline: Date?, now: Date = Date()) -> Double? {
        guard let deadline = deadline else { return timeout }
        let left = deadline.timeIntervalSince(now)
        guard left >= 0.5 else { return nil }
        return min(timeout, left)
    }
    /// The first version whose helper knows the fix.
    static let firstVersion = (0, 4, 4)

    // MARK: Decision

    /// What to do now. The memory comes back updated; the caller keeps it for the next look.
    public static func decide(_ input: DNSFollowInput, memory: DNSFollowMemory) -> (DNSFollowDecision, DNSFollowMemory) {
        var memory = memory
        memory.applies = memory.applies.filter { input.now - $0 < window }
        // Only the settings of the current network location can be read or put back here
        // (`inLocation`): those of another stay on record, untouched, until the Mac is back there.
        let here = input.originals.filter { inLocation($0.value, input.location) }
        // Something of the fix's to put back. The settings left to the user (`leftAlone`) have
        // nothing to put back: they count only for a restore that forgets them (turned off,
        // protection off), so that it happens and forgets them. Unless the service holds a value
        // of the fix's again (`reconcile` makes it the fix's again; this holds without it too).
        let entries = here.contains { name, entry in
            !entry.leftAlone || input.services.contains { $0.name == name && $0.physical && $0.dns.map(entry.holdsOurs) == true }
        }

        func stand(_ reason: DNSFollowRestoreReason, otherwise wait: DNSFollowWaitReason) -> (DNSFollowDecision, DNSFollowMemory) {
            memory.readySince = nil
            memory.verifyingSince = nil
            let restore = entries || (reason.forgetsUsersSettings && !here.isEmpty)
            return (restore ? .restore(reason) : .wait(wait), memory)
        }

        if input.stopping { return stand(.helperStopping, otherwise: .notWanted) }
        guard input.wanted else {
            memory.seenInEffect = false
            memory.failures = 0
            memory.endHold()
            return stand(.notWanted, otherwise: .notWanted)
        }
        guard input.protectionEnabled else { return stand(.protectionOff, otherwise: .protectionOff) }
        // A drop restores at once: no debounce, no hold, no probation.
        guard DaemonVPNPolicy.tunnelCarriesRoute(input.environment.conditions) else { return stand(.tunnelDropped, otherwise: .noTunnel) }
        guard let choice = chooseTarget(input) else {
            return stand(.resolverGone, otherwise: anotherUsersResolver(input.listeners) ? .resolverNotRoot : .noResolver)
        }
        guard !usableServices(input).isEmpty else {
            memory.readySince = nil
            return (.wait(.noPhysicalService), memory)
        }

        if let until = memory.holdUntil {
            let otherNetwork: Bool
            if let then = memory.holdNetwork, let now = input.network {
                otherNetwork = !sameNetwork(then, now)
            } else {
                otherNetwork = false
            }
            let otherListeners = memory.holdListeners.map { $0 != listenerKeys(input.listeners) } ?? false
            if input.now >= until || otherNetwork || otherListeners {
                // Ended: the conditions settle anew.
                memory.endHold()
                memory.failures = 0
                memory.readySince = nil
            } else {
                memory.verifyingSince = nil
                return (entries ? .restore(.notAnswering) : .wait(.holding), memory)
            }
        }

        // The target in place on every service the fix may write: does it answer through the tunnel?
        if plannedServices(choice.target, input).isEmpty {
            switch answering(choice, input) {
            case true?:
                memory.verifyingSince = nil
                memory.seenInEffect = true
                return (.wait(.inEffect), memory)
            case false?:
                memory.startHold(input, untilChange: true)
                return (entries ? .restore(.notAnswering) : .wait(.holding), memory)
            case nil:
                let since = memory.verifyingSince ?? input.now
                memory.verifyingSince = since
                if input.now - since > verifyGrace {
                    memory.startHold(input, untilChange: true)
                    return (entries ? .restore(.notAnswering) : .wait(.holding), memory)
                }
                return (.wait(.verifying), memory)
            }
        }

        // Nothing new is applied while a setting on record is another location's, or the location
        // is not known (a new entry would not know its own), nor while a service on record is not
        // listed here (renamed or removed: its setting cannot be put back, and a renamed service
        // holding the fix's value would be recorded with that value as its original). When in
        // doubt, nothing is written.
        if input.location == nil || here.count < input.originals.count {
            memory.readySince = nil
            memory.verifyingSince = nil
            return (.wait(.otherLocation), memory)
        }
        let listed = Set(input.services.filter(\.physical).map(\.name))
        if input.originals.keys.contains(where: { !listed.contains($0) }) {
            memory.readySince = nil
            memory.verifyingSince = nil
            return (.wait(.serviceMissing), memory)
        }

        guard !input.probation else {
            memory.readySince = nil
            return (.wait(.probation), memory)
        }
        guard let since = memory.readySince else {
            memory.readySince = input.now
            return (.wait(.settling), memory)
        }
        guard input.now - since >= settle else { return (.wait(.settling), memory) }
        guard memory.applies.count < maxAppliesPerMinute else { return (.wait(.rateLimited), memory) }
        memory.applies.append(input.now)
        memory.verifyingSince = input.now
        return (.apply(target: choice.target, source: choice.source), memory)
    }

    /// The steps of an apply: each physical service whose DNS could be read and does not hold the
    /// target yet, in the order of their names; none for a service the user changed while the fix
    /// stood, nor one a later version's entry holds. A restore's steps are `restorePlan`'s.
    public static func steps(_ decision: DNSFollowDecision, input: DNSFollowInput) -> [FixStep] {
        guard case .apply(let target, _) = decision else { return [] }
        return plannedServices(target, input).map { service in
            FixStep(fix: .systemDNSFollowsVPN, target: .dnsServers(service: service.name), original: service.dns?.fixValue ?? .absent,
                    value: .list(target))
        }
    }

    /// Where the fix stands, for `HelperFixState.status`; `nil` when it is not wanted (it is then
    /// left out of the report).
    public static func status(_ decision: DNSFollowDecision, input: DNSFollowInput, memory: DNSFollowMemory) -> FixStatus? {
        guard input.wanted else { return nil }
        if memory.failures >= failuresBeforeCannot { return .cannotOnThisMac }
        switch decision {
        case .wait(.noPhysicalService): return .cannotOnThisMac
        case .wait(.inEffect): return .applied
        default: return .pending
        }
    }

    // MARK: Target

    /// The servers to point the services at, and where they come from; `nil` when there is none to
    /// trust. First the servers the system already sends into the tunnel (every path into the
    /// tunnel, none on this Mac) with a word that they answer there; else a resolver on this Mac
    /// that root runs, listening on UDP, and only while every resolver on this Mac is root's.
    public static func chooseTarget(_ input: DNSFollowInput) -> (target: [String], source: DNSFollowSource)? {
        let servers = normalized(input.globalDNS ?? [])
        let paths = input.environment.dnsPaths
        if !servers.isEmpty, !paths.isEmpty, paths.allSatisfy({ $0 == .tunnel }),
           !servers.contains(where: EnvironmentParse.isLoopback),
           daemonAnswers(input) || input.fakeIPWord == true {
            return (Array(servers.prefix(maxServers)), .tunnelServers)
        }
        let local = input.listeners.filter { onThisMac($0.address) }
        guard local.allSatisfy({ $0.uid == 0 }) else { return nil }
        let udp = local.filter(\.udp)
        let preferred = udp.filter { $0.isClientCode || $0.isDaemonVPN }
        let candidates = (preferred.isEmpty ? udp : preferred).compactMap { listener -> IPAddress? in
            guard let address = IPAddress(listener.address) else { return nil }
            if address.bytes.allSatisfy({ $0 == 0 }) { return IPAddress(address.family == .ipv4 ? "127.0.0.1" : "::1") }
            return address
        }
        if let first = candidates.first(where: { $0.fullText == "127.0.0.1" }) { return ([first.fullText], .clientResolver) }
        let v4 = candidates.filter { $0.family == .ipv4 }.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
        if let first = v4.first { return ([first.fullText], .clientResolver) }
        let v6 = candidates.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
        return v6.first.map { ([$0.fullText], .clientResolver) }
    }

    /// Whether the target answers through the tunnel: servers in the tunnel do by construction; a
    /// resolver on this Mac only once the system asks it (its DNS is the target) and either root
    /// sees a VPN daemon answer, or the agent's fake-IP word under it says so. `nil`: no word yet.
    static func answering(_ choice: (target: [String], source: DNSFollowSource), _ input: DNSFollowInput) -> Bool? {
        switch choice.source {
        case .tunnelServers:
            return true
        case .clientResolver:
            guard normalized(input.globalDNS ?? []) == choice.target else { return nil }
            return daemonAnswers(input) ? true : input.fakeIPWord
        }
    }

    private static func daemonAnswers(_ input: DNSFollowInput) -> Bool {
        DaemonVPNPolicy.dnsGoesThroughDaemon(input.daemonVPN, conditions: input.environment.conditions)
    }

    /// A loopback or wildcard address: a socket there takes queries sent to this Mac.
    private static func onThisMac(_ text: String) -> Bool {
        if EnvironmentParse.isLoopback(text) { return true }
        guard let address = IPAddress(text) else { return false }
        return address.bytes.allSatisfy { $0 == 0 }
    }

    private static func anotherUsersResolver(_ listeners: [ResolverListener]) -> Bool {
        listeners.contains { onThisMac($0.address) && $0.uid != 0 }
    }

    /// The resolvers on this Mac as a hold compares them: address and process, sorted, once each.
    /// Never logged (the process is the user's).
    static func listenerKeys(_ listeners: [ResolverListener]) -> [String] {
        Array(Set(listeners.filter { onThisMac($0.address) }.map { "\($0.address) \($0.pid)" })).sorted()
    }

    /// The fix's own writes change the DNS servers alone: that is no other network.
    private static func sameNetwork(_ a: NetworkSignature, _ b: NetworkSignature) -> Bool {
        var a = a, b = b
        a.dnsServers = []
        b.dnsServers = []
        return a == b
    }

    /// The physical services the fix may write: readable, not a later version's, and only where
    /// what a restore would put back (the recorded original, else the setting found) has a command
    /// that puts it back (`NetworkSetupParse.dnsArguments`). A setting that could not be put back
    /// is never written over.
    private static func usableServices(_ input: DNSFollowInput) -> [FixFacts.NetworkService] {
        input.services.filter { service in
            guard service.physical, let found = service.dns, !input.laterServices.contains(service.name) else { return false }
            let back = entryHere(service.name, input)?.original ?? found
            return !NetworkSetupParse.dnsArguments(setting: back, service: service.name).isEmpty
        }
        .sorted { $0.name < $1.name }
    }

    private static func plannedServices(_ target: [String], _ input: DNSFollowInput) -> [FixFacts.NetworkService] {
        usableServices(input).filter { service in
            entryHere(service.name, input)?.leftAlone != true && service.dns?.normalized != .manual(target)
        }
    }

    /// The entry on record for a service of the location the input was read in; one of another
    /// location is another service's.
    private static func entryHere(_ service: String, _ input: DNSFollowInput) -> DNSFollowEntry? {
        input.originals[service].flatMap { inLocation($0, input.location) ? $0 : nil }
    }

    // MARK: Originals and restore

    /// Takes in what the services read now, before each decision:
    /// - one left to the user (`leftAlone`) that holds a value the fix wrote again (something put
    ///   back what it had found, or the user undid a change): the fix's again, put back three-way
    ///   by the next restore; then as below;
    /// - one that holds the fix's last value: the write took, and the earlier values it wrote are
    ///   no longer in place (forgotten), but for those that point at a resolver on this Mac
    ///   (`pointsAtThisMac`: software can put one back, and it goes with its client); when that
    ///   last value is the original itself (the target became the user's own servers), nothing of
    ///   the fix's is left, and the entry goes: only a reading that shows the original removes an
    ///   entry;
    /// - one that holds neither a value the fix wrote (the last or an earlier one, whose write may
    ///   have failed) nor the original: the user's choice, never written again (`leftAlone`).
    /// Only the entries of `location`, the network location the services were read in
    /// (`inLocation`; `nil`: not known, and only the entries with no location are taken in): a
    /// service of the same name in another location is another service, and its reading is never
    /// one of the entry's.
    /// Returns how many were marked now; the caller saves `originals` whenever they changed.
    public static func reconcile(originals: HelperOriginals, services: [FixFacts.NetworkService], location: String? = nil)
        -> (originals: HelperOriginals, leftAlone: Int) {
        var out = originals
        var marked = 0
        for (name, var entry) in originals.dnsServers {
            // A reading in another location is of another service of the same name.
            guard inLocation(entry, location) else { continue }
            guard let found = services.first(where: { $0.name == name && $0.physical })?.dns?.normalized else { continue }
            if entry.leftAlone {
                guard entry.holdsOurs(found) else { continue }
                entry.leftAlone = false
                out.dnsServers[name] = entry
            }
            if found == entry.ours.normalized {
                if entry.original.normalized == found {
                    out.forgetDNS(service: name)
                } else {
                    let kept = entry.earlierOurs.filter(pointsAtThisMac)
                    if kept != entry.earlierOurs { out.dnsServers[name]?.earlierOurs = kept }
                }
            } else if !entry.holdsOurs(found) && found != entry.original.normalized {
                out.markDNSLeftAlone(service: name)
                marked += 1
            }
        }
        return (out, marked)
    }

    /// The steps that put the recorded settings back, three-way (`FixPlan.restore`). Entries the
    /// user changed while the fix stood are not in it, unless their service holds a value of the
    /// fix's again or cannot be read (`HelperFixes.fixRecord`); those read holding no value of the
    /// fix's are listed as the user's own (`FixRestore.usersOwn`, which `finishRestore` forgets
    /// when the restore forgets the user's settings). Entries of another network location than
    /// `current`'s are unreadable: never written, never forgotten.
    public static func restorePlan(originals: HelperOriginals, current: FixFacts) -> FixRestore {
        var mine = HelperOriginals()
        mine.dnsServers = originals.dnsServers
        let record = HelperFixes.fixRecord(originals: mine, current: current)
        var plan = FixPlan.restore(record: record, current: current, fixes: [.systemDNSFollowsVPN])
        plan.usersOwn = originals.dnsServers.filter { service, entry in
            guard entry.leftAlone, inLocation(entry, current.networkLocation),
                  let found = current.value(of: .dnsServers(service: service)).flatMap(DNSSetting.init(fixValue:)) else { return false }
            return !entry.holdsOurs(found)
        }
        .map { FixTarget.dnsServers(service: $0.key) }
        .sorted { $0.order < $1.order }
        return plan
    }

    /// Call after the steps of `plan` with the targets read again as their originals
    /// (`HelperFixes.settled`, from a reading made after the writes). Forgets those. The settings
    /// that are the user's (changed since the plan's reading, or left alone while the fix stood)
    /// are forgotten only by a restore whose `reason` forgets them (`forgetsUsersSettings`: the fix
    /// turned off, protection off); any other restore, and one that does not say why, keeps them
    /// the user's (`leftAlone`), never written while the fix stays wanted. An unreadable one stays
    /// on record. One left to the user that the plan puts back (its service held a value of the
    /// fix's at the plan's reading) is the fix's again: never forgotten unless settled. One left to
    /// the user is forgotten only when the plan's own reading showed it holding no value of the
    /// fix's (`FixRestore.usersOwn`): one with no such reading (unreadable, of another network
    /// location, not in the plan at all) may hold one, and stays on record. Returns how many were
    /// the user's, for the log.
    @discardableResult
    public static func finishRestore(_ plan: FixRestore, settled: [FixTarget], originals: inout HelperOriginals,
                                     reason: DNSFollowRestoreReason? = nil) -> Int {
        let forgetUsers = reason?.forgetsUsersSettings ?? false
        var users = 0
        for target in settled {
            if case .dnsServers(let service) = target { originals.forgetDNS(service: service) }
        }
        for conflict in plan.conflicts {
            guard case .dnsServers(let service) = conflict.target, originals.dnsServers[service] != nil else { continue }
            if forgetUsers { originals.forgetDNS(service: service) } else { originals.markDNSLeftAlone(service: service) }
            users += 1
        }
        for (service, entry) in originals.dnsServers where entry.leftAlone {
            let target = FixTarget.dnsServers(service: service)
            if plan.conflicts.contains(where: { $0.target == target }) { continue }
            if plan.steps.contains(where: { $0.target == target }) {
                originals.dnsServers[service]?.leftAlone = false
                continue
            }
            guard plan.usersOwn.contains(target) else { continue }
            if forgetUsers { originals.forgetDNS(service: service) }
            users += 1
        }
        return users
    }

    /// The services left to the user (`leftAlone`) that hold no value of the fix's now: theirs,
    /// nothing to put back, and what a restore of everything (restore-all, uninstall) forgets. One
    /// that holds a value of the fix's is the fix's to put back, and stays on record until it reads
    /// as its original; so does one that cannot be read (it may hold one), or one of another
    /// network location than `current`'s (`inLocation`). In the order of their names.
    public static func usersSettings(originals: HelperOriginals, current: FixFacts) -> [String] {
        originals.dnsServers.filter { service, entry in
            guard entry.leftAlone, inLocation(entry, current.networkLocation),
                  let found = current.value(of: .dnsServers(service: service)).flatMap(DNSSetting.init(fixValue:)) else { return false }
            return !entry.holdsOurs(found)
        }
        .map(\.key).sorted()
    }

    /// The steps of an apply that may be written: only those whose original is on record
    /// (`HelperFixes.originalsKept`), and none when the record holding them could not be saved: a
    /// write the helper could not undo after an unclean exit is never made.
    public static func stepsToWrite(_ steps: [FixStep], originals: HelperOriginals, recordSaved: Bool) -> [FixStep] {
        guard recordSaved else { return [] }
        return HelperFixes.originalsKept(for: steps, in: originals)
    }

    /// The same, in the network location `location` the steps were planned in: only steps whose
    /// entry is of that very location, and none where it is not known. `decide` applies nothing
    /// then already; this keeps a write from ever landing on another location's service of the
    /// same name.
    public static func stepsToWrite(_ steps: [FixStep], originals: HelperOriginals, recordSaved: Bool, location: String?) -> [FixStep] {
        guard let location = location else { return [] }
        return stepsToWrite(steps, originals: originals, recordSaved: recordSaved).filter { step in
            guard case .dnsServers(let service) = step.target else { return false }
            return originals.dnsServers[service]?.location == location
        }
    }

    /// Whether an entry belongs to the network location `location` (`nil`: not known): an entry of
    /// its own location, or one with no location (recorded before this version knew it), which
    /// counts as the current location's whatever that is. Only such an entry's service is read,
    /// written or forgotten here.
    public static func inLocation(_ entry: DNSFollowEntry, _ location: String?) -> Bool {
        entry.location == nil || entry.location == location
    }

    /// Whether a setting points at a resolver on this Mac (a loopback or wildcard address): one
    /// that goes with the process that runs it.
    static func pointsAtThisMac(_ setting: DNSSetting) -> Bool {
        guard case .manual(let servers) = setting else { return false }
        return servers.contains(where: onThisMac)
    }

    // MARK: Text

    /// Each address in canonical form (lower case, RFC 5952), once, in order; what is no address
    /// (an empty line, a word, an address with a zone) is dropped.
    public static func normalized(_ servers: [String]) -> [String] {
        var out: [String] = []
        for server in servers {
            guard let address = IPAddress(server.trimmingCharacters(in: .whitespaces)) else { continue }
            let text = address.fullText
            if !out.contains(text) { out.append(text) }
        }
        return out
    }

    /// Whether a helper of this version knows the fix: 0.4.4 and later. Not known (`nil`) or not a
    /// version number (a build of one's own): taken as one that does.
    public static func helperKnowsFix(version: String?) -> Bool {
        guard let version = version else { return true }
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = core.split(separator: ".").map { Int($0) }
        guard parts.count >= 3, let major = parts[0], let minor = parts[1], let patch = parts[2] else { return true }
        return (major, minor, patch) >= firstVersion
    }
}
