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
    /// When the original was recorded.
    public var at: Timestamp
    /// The user changed the setting while the fix stood (`DNSFollow.reconcile`): it is the user's
    /// now, never written again and never put back; the next restore forgets it.
    public var leftAlone: Bool
    /// Fields a later version added, exactly as read: written back, never interpreted or logged.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(original: DNSSetting, ours: DNSSetting, at: Timestamp, leftAlone: Bool = false) {
        self.original = original
        self.ours = ours
        self.at = at
        self.leftAlone = leftAlone
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case original, ours, at, leftAlone
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original = try container.decode(DNSSetting.self, forKey: .original)
        ours = try container.decode(DNSSetting.self, forKey: .ours)
        at = try container.decode(Timestamp.self, forKey: .at)
        leftAlone = try container.decodeIfPresent(Bool.self, forKey: .leftAlone) ?? false
        unknownFields = UnknownKeys.read(from: decoder, known: DNSFollowEntry.knownKeys)
    }

    // "leftAlone" only when it holds: an entry is otherwise the same bytes whoever wrote it.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(original, forKey: .original)
        try container.encode(ours, forKey: .ours)
        try container.encode(at, forKey: .at)
        if leftAlone { try container.encode(true, forKey: .leftAlone) }
        try UnknownKeys.write(unknownFields, to: encoder, known: DNSFollowEntry.knownKeys)
    }

    public var description: String { "DNS entry (was \(original), ours \(ours)\(leftAlone ? ", left alone" : ""))" }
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

    public init(now: Timestamp, wanted: Bool, protectionEnabled: Bool, probation: Bool, stopping: Bool, environment: HelperEnvironment,
                globalDNS: [String]?, listeners: [ResolverListener], daemonVPN: DaemonVPNHelperFacts?, fakeIPWord: Bool?,
                services: [FixFacts.NetworkService], originals: [String: DNSFollowEntry], laterServices: Set<String> = [],
                network: NetworkSignature?) {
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
    /// Nothing is applied before this, unless the network or the resolvers change.
    public var holdUntil: Timestamp?
    public var holdNetwork: NetworkSignature?
    /// The addresses resolvers on this Mac listened on when the hold began.
    public var holdListeners: [String]?
    /// The fix was in effect at least once since it was last wanted.
    public var seenInEffect = false
    /// Failed writes in a row.
    public var failures = 0

    public init() {}

    /// Call after carrying out the steps of an apply. `DNSFollow.failuresBeforeCannot` failures in a
    /// row are cannot-on-this-Mac and hold off; one that takes ends the count.
    public mutating func noteWrites(failed: Bool, input: DNSFollowInput) {
        guard failed else {
            failures = 0
            return
        }
        failures += 1
        if failures >= DNSFollow.failuresBeforeCannot { startHold(input) }
    }

    mutating func startHold(_ input: DNSFollowInput) {
        holdUntil = input.now + DNSFollow.hold
        holdNetwork = input.network
        holdListeners = DNSFollow.listenerAddresses(input.listeners)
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

/// The window's memory of the row (`ProtectionAgent`): "restored" only after the fix was seen in
/// effect and stopped being in effect while still wanted.
public struct DNSFollowRowMemory: Equatable, Sendable {
    private var seenApplied = false
    public private(set) var dropped = false

    public init() {}

    public mutating func observe(_ status: FixStatus?) {
        switch status {
        case .applied?:
            seenApplied = true
            dropped = false
        case .pending?:
            dropped = seenApplied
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
    /// The first version whose helper knows the fix.
    static let firstVersion = (0, 4, 4)

    // MARK: Decision

    /// What to do now. The memory comes back updated; the caller keeps it for the next look.
    public static func decide(_ input: DNSFollowInput, memory: DNSFollowMemory) -> (DNSFollowDecision, DNSFollowMemory) {
        var memory = memory
        memory.applies = memory.applies.filter { input.now - $0 < window }
        let entries = !input.originals.isEmpty

        func stand(_ reason: DNSFollowRestoreReason, otherwise wait: DNSFollowWaitReason) -> (DNSFollowDecision, DNSFollowMemory) {
            memory.readySince = nil
            memory.verifyingSince = nil
            return (entries ? .restore(reason) : .wait(wait), memory)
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
            let otherListeners = memory.holdListeners.map { $0 != listenerAddresses(input.listeners) } ?? false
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
                memory.startHold(input)
                return (entries ? .restore(.notAnswering) : .wait(.holding), memory)
            case nil:
                let since = memory.verifyingSince ?? input.now
                memory.verifyingSince = since
                if input.now - since > verifyGrace {
                    memory.startHold(input)
                    return (entries ? .restore(.notAnswering) : .wait(.holding), memory)
                }
                return (.wait(.verifying), memory)
            }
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

    /// The addresses resolvers on this Mac listen on, sorted, once each.
    static func listenerAddresses(_ listeners: [ResolverListener]) -> [String] {
        Array(Set(listeners.filter { onThisMac($0.address) }.map(\.address))).sorted()
    }

    /// The fix's own writes change the DNS servers alone: that is no other network.
    private static func sameNetwork(_ a: NetworkSignature, _ b: NetworkSignature) -> Bool {
        var a = a, b = b
        a.dnsServers = []
        b.dnsServers = []
        return a == b
    }

    /// The physical services the fix may write: readable, not a later version's.
    private static func usableServices(_ input: DNSFollowInput) -> [FixFacts.NetworkService] {
        input.services.filter { $0.physical && $0.dns != nil && !input.laterServices.contains($0.name) }
            .sorted { $0.name < $1.name }
    }

    private static func plannedServices(_ target: [String], _ input: DNSFollowInput) -> [FixFacts.NetworkService] {
        usableServices(input).filter { service in
            input.originals[service.name]?.leftAlone != true && service.dns?.normalized != .manual(target)
        }
    }

    // MARK: Originals and restore

    /// Marks the entries whose service now holds neither the fix's value nor the original: the
    /// user's choice, never written again (`leftAlone`). Returns how many were marked now.
    public static func reconcile(originals: HelperOriginals, services: [FixFacts.NetworkService])
        -> (originals: HelperOriginals, leftAlone: Int) {
        var out = originals
        var marked = 0
        for (name, entry) in originals.dnsServers where !entry.leftAlone {
            guard let found = services.first(where: { $0.name == name && $0.physical })?.dns?.normalized else { continue }
            if found != entry.ours.normalized && found != entry.original.normalized {
                out.markDNSLeftAlone(service: name)
                marked += 1
            }
        }
        return (out, marked)
    }

    /// The steps that put the recorded settings back, three-way (`FixPlan.restore`). Entries the
    /// user changed while the fix stood are not in it: `finishRestore` forgets them.
    public static func restorePlan(originals: HelperOriginals, current: FixFacts) -> FixRestore {
        var mine = HelperOriginals()
        mine.dnsServers = originals.dnsServers.filter { !$0.value.leftAlone }
        let record = HelperFixes.fixRecord(originals: mine, current: current)
        return FixPlan.restore(record: record, current: current, fixes: [.systemDNSFollowsVPN])
    }

    /// Call after the steps of `plan` with the targets read again as their originals
    /// (`HelperFixes.settled`). Forgets those, and every setting that is the user's now (changed
    /// since, or left alone while the fix stood); an unreadable one stays on record. Returns how
    /// many were the user's, for the log.
    @discardableResult
    public static func finishRestore(_ plan: FixRestore, settled: [FixTarget], originals: inout HelperOriginals) -> Int {
        var users = 0
        for target in settled {
            if case .dnsServers(let service) = target { originals.forgetDNS(service: service) }
        }
        for conflict in plan.conflicts {
            if case .dnsServers(let service) = conflict.target {
                originals.forgetDNS(service: service)
                users += 1
            }
        }
        for (service, entry) in originals.dnsServers where entry.leftAlone {
            originals.forgetDNS(service: service)
            users += 1
        }
        return users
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
