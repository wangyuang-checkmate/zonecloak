import Foundation

// "Block traffic outside the tunnel" (0.4.6, `FixID.tunnelOutsideBlocked`, spec §2.1).
//
// With a TUN client up and carrying the default route, the spike still saw mDNSResponder's DNS
// (UDP 53) and NetBIOS (UDP 137) leave on the physical interface: a process can bind to an
// interface, and the system's own services do. While the fix is wanted and the tunnel carries the
// default route, a pf anchor of its own lets the physical interfaces send only to the VPN node(s),
// DHCP and IPv6 neighbour discovery, and drops everything else on them:
//
//     pass out quick on <if> inet proto udp from any port 68 to any port 67
//     pass out quick on <if> inet6 proto udp from any port 546 to any port 547
//     pass out quick on <if> inet6 proto ipv6-icmp icmp6-type { 133, 134, 135, 136 }
//     pass out quick on <if> inet  from any to <node4>      (one per node)
//     pass out quick on <if> inet6 from any to <node6>      (one per node)
//     block drop out quick on <if> all
//
// under "com.apple/251.ZoneCloakTunnel", evaluated after the router block's
// "com.apple/250.ZoneCloak" (whose `quick` drops stay first). Only outbound: inbound to a Mac that
// cannot answer is moot, and the scope stays minimal. ARP is layer 2: pf never sees it. The helper
// enables pf with a reference of its own (`pfctl -E`, the token in the root record,
// `HelperOriginals.tunnelGuard`) and gives it back with `pfctl -X <token>` on restore; never another
// tool's token. Flushing this anchor never touches the router block's, and the other way round
// (spike Q2L: the router anchor survives the node anchor's flush).
//
// The guard is dangerous in a way the router block is not: rules that outlive the tunnel cut the
// Mac off. So it is revoked the moment anything it stands on goes (the tunnel no longer carries the
// default route, no node is found, DNS would need a physical resolver, a captive-login pause, the
// helper stops for any reason), and three insurances stand behind it, all decided here and carried
// out by the helper:
//
// 1. Confirm-or-revoke: after each apply the agent has `confirmWindow` to report an exit confirmed
//    through the tunnel; without it the guard is revoked, a failure counted and the guard held for
//    `hold`; after `failuresBeforeCannot` failures it is "cannot on this Mac".
// 2. A watchdog on a queue of its own flushes the anchor when the core queue has not ticked for
//    `watchdogLimit` (`watchdogShouldFlush`).
// 3. The route-socket event that reports the tunnel gone is the one that revokes it.
//
// A pf state created before the block survives it (spike: statesBeforeFlush 1, statesAfterFlush 1).
// After an apply, the helper kills the states of the physical interfaces' own addresses to anything
// that is not a node, pair by pair (`statesToKill`, `pfctl -k <local> -k <remote>`): never a wider
// form, which would kill the tunnel's own state too. [需核实: the printed form of `pfctl -s states`
// on macOS 15, 26 and 27; if it cannot be read, connections opened before the block finish on their
// own.]
//
// Nothing here is carried out and nothing prints a value: no address, interface or token.

/// What the root record keeps of the fix (`HelperOriginals.tunnelGuard`).
public struct TunnelGuardEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The token `pfctl -E` gave the helper's reference; `nil` while none is known.
    public var token: String?
    /// The interfaces the anchor's rules name, sorted.
    public var interfaces: [String]
    /// The nodes the rules let through, sorted.
    public var nodes: [IPAddress]
    public var at: Timestamp
    /// Until when a captive-login pause holds the guard off (`AdminRequest.pauseTunnelGuard`): kept
    /// here so that it outlives a restart of the helper. `nil`: no pause.
    public var pausedUntil: Timestamp?
    /// Fields a later version added, exactly as read: written back, never interpreted or logged.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(token: String?, interfaces: [String], nodes: [IPAddress], at: Timestamp, pausedUntil: Timestamp? = nil) {
        self.token = token
        self.interfaces = interfaces
        self.nodes = TunnelGuard.sorted(nodes)
        self.at = at
        self.pausedUntil = pausedUntil
    }

    /// Whether anything of the rules or of pf's reference may stand: what a restore takes back.
    /// An entry that holds only a pause holds none.
    public var holdsRules: Bool { token != nil || !interfaces.isEmpty || !nodes.isEmpty }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case token, interfaces, nodes, at, pausedUntil
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decodeIfPresent(String.self, forKey: .token)
        interfaces = try container.decode([String].self, forKey: .interfaces)
        let texts = try container.decode([String].self, forKey: .nodes)
        at = try container.decode(Timestamp.self, forKey: .at)
        pausedUntil = try container.decodeIfPresent(Timestamp.self, forKey: .pausedUntil)
        // A token, an interface or a node this version would not have written is not one it can
        // hand to pfctl: the entry is a later version's, kept as read (`HelperOriginals.readLater`).
        let parsed = texts.compactMap(IPAddress.init)
        guard token.map(RouterBlock.isToken) ?? true, interfaces.allSatisfy(RouterBlock.isInterfaceName), parsed.count == texts.count,
              at.isFinite, pausedUntil.map(\.isFinite) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: .nodes, in: container, debugDescription: "not this version's")
        }
        nodes = TunnelGuard.sorted(parsed)
        unknownFields = UnknownKeys.read(from: decoder, known: TunnelGuardEntry.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(token, forKey: .token)
        try container.encode(interfaces, forKey: .interfaces)
        try container.encode(nodes.map(\.fullText), forKey: .nodes)
        try container.encode(at, forKey: .at)
        try container.encodeIfPresent(pausedUntil, forKey: .pausedUntil)
        try UnknownKeys.write(unknownFields, to: encoder, known: TunnelGuardEntry.knownKeys)
    }

    public var description: String {
        "tunnel guard (\(interfaces.count) interface(s), \(nodes.count) node(s), token \(token == nil ? "not known" : "kept")"
            + (pausedUntil == nil ? ")" : ", paused)")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the anchor holds, as `TunnelGuard.loaded` reads it back.
public struct TunnelGuardLoaded: Equatable, Sendable, CustomReflectable {
    /// The interfaces with the guard's closing block, sorted.
    public var interfaces: [String]
    public var nodes: Set<IPAddress>

    public init(interfaces: [String], nodes: Set<IPAddress>) {
        self.interfaces = interfaces.sorted()
        self.nodes = nodes
    }

    public var isEmpty: Bool { interfaces.isEmpty && nodes.isEmpty }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What pf holds now, as the helper read it. `nil` fields could not be read.
public struct TunnelGuardReading: Equatable, Sendable, CustomReflectable {
    /// `pfctl -s info`: pf is enabled (`RouterBlock.enabled`).
    public var pfEnabled: Bool?
    /// `pfctl -a <anchor> -s rules`, read back (`TunnelGuard.loaded`).
    public var loaded: TunnelGuardLoaded?
    /// `pfctl -s References` (`RouterBlock.tokens`).
    public var tokens: Set<String>?
    /// Whether pf's main ruleset evaluates `com.apple/*` (as `RouterBlockReading.mainReachesAnchor`).
    public var mainReachesAnchor: Bool?

    public init(pfEnabled: Bool?, loaded: TunnelGuardLoaded?, tokens: Set<String>?, mainReachesAnchor: Bool?) {
        self.pfEnabled = pfEnabled
        self.loaded = loaded
        self.tokens = tokens
        self.mainReachesAnchor = mainReachesAnchor
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One row of the routing table, as the helper read it (`TunnelGuard.routes(netstat:)`).
public struct TunnelGuardRoute: Equatable, Sendable, CustomReflectable {
    public var destination: IPAddress
    /// A host route (RTF_HOST, a /32 or /128).
    public var host: Bool
    /// The gateway when it is an address; `nil` for a link or an interface.
    public var gateway: IPAddress?
    public var interface: String
    /// Added by a program (RTF_STATIC): a VPN client's route to its server is.
    public var isStatic: Bool
    /// Cloned by the kernel for a destination in use (RTF_WASCLONED): traffic that went out on
    /// that interface, never a node.
    public var cloned: Bool

    public init(destination: IPAddress, host: Bool, gateway: IPAddress?, interface: String, isStatic: Bool, cloned: Bool) {
        self.destination = destination
        self.host = host
        self.gateway = gateway
        self.interface = interface
        self.isStatic = isStatic
        self.cloned = cloned
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Where traffic to one of the system's resolvers leaves.
public enum TunnelGuardResolverPath: String, Equatable, Sendable, CaseIterable {
    /// A resolver on this Mac (a client's DNS on 127.0.0.1): unaffected by the block.
    case loopback
    /// Routed into a tunnel interface.
    case throughTunnel
    /// Routed out of a physical interface: the block would cut name resolution.
    case physical
    case unknown
}

/// Whether the agent confirmed the exit through the tunnel since the last apply.
public enum TunnelGuardConfirmation: String, Equatable, Sendable, CaseIterable {
    /// No apply waits for a confirmation.
    case notWaiting
    case waiting
    case confirmed
    /// `TunnelGuard.confirmWindow` passed without one: revoke.
    case failed
}

/// What a decision keeps between looks, in the helper's memory only: the rules never outlive the
/// helper, so a fresh start begins with a fresh apply and a fresh window. Turning the fix off
/// starts afresh too (`TunnelGuard.noteNotWanted`): it is how the user tries again after the
/// guard could not work on this Mac.
public struct TunnelGuardMemory: Equatable, Sendable {
    /// Since when an apply waits for the agent's confirmation.
    public var appliedAt: Timestamp?
    /// Applies the agent did not confirm, in a row.
    public var failures = 0
    /// Nothing is applied before this (`TunnelGuard.hold` after a failure).
    public var holdUntil: Timestamp?
    /// A status naming the apply under way (`HelperStatus.tunnelGuardApplied`) went to the agent
    /// as the answer to one of its requests (`noteNamed`).
    public var namedToAgent = false
    /// A heartbeat came after that answer (`noteHeartbeat`): the agent sends its next heartbeat
    /// only once it has the answer to the one before, so it had the apply in hand.
    public var agentHasIt = false

    public init() {}
}

/// What the helper read for one decision.
public struct TunnelGuardInput: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var now: Timestamp
    public var wanted: Bool
    /// Protection is on (the helper's `enabled`): turned off, the guard is taken back like every
    /// other change (spec §0), and waits for it to be on again.
    public var protectionEnabled: Bool
    /// The tunnel carries the default route (the helper loop's facts); `nil` when not known.
    public var tunnelCarriesDefault: Bool?
    /// The physical interfaces now; `nil` when not read.
    public var interfaces: [String]?
    /// The VPN nodes (`TunnelGuard.nodes`); `nil` when not read.
    public var nodes: [IPAddress]?
    /// No system resolver depends on a physical interface (`TunnelGuard.dnsSafe`); `nil` when not known.
    public var dnsSafe: Bool?
    public var reading: TunnelGuardReading
    /// The record's entry (`HelperOriginals.tunnelGuard`).
    public var entry: TunnelGuardEntry?
    /// The record holds a later version's entry: nothing is touched.
    public var laterVersion: Bool
    /// An earlier apply was not confirmed and the hold has not ended (`TunnelGuard.holding`).
    public var holding: Bool
    /// An update's probation (`HelperUpdate.onProbation`): nothing new is loaded or enabled.
    public var probation: Bool
    /// The helper is stopping (any stop, any reason): the rules must not outlive its watch.
    public var stopping: Bool
    public var confirmation: TunnelGuardConfirmation
    /// The agent reads the apply the helper names (`FixVersions.agentReads(.tunnelGuardApplied)`
    /// for the version of its last heartbeat; 0.4.6, after the second review of the macOS layer).
    /// An agent that does not (0.4.5 during an update's version skew, or none that said its
    /// version yet) never measures for an apply, so nothing could confirm one: the guard waits
    /// for it instead of counting windows nobody could confirm towards "cannot on this Mac".
    public var agentReadsApply: Bool

    public init(now: Timestamp, wanted: Bool, protectionEnabled: Bool, tunnelCarriesDefault: Bool?, interfaces: [String]?, nodes: [IPAddress]?, dnsSafe: Bool?,
                reading: TunnelGuardReading, entry: TunnelGuardEntry?, laterVersion: Bool = false, holding: Bool = false,
                probation: Bool = false, stopping: Bool = false, confirmation: TunnelGuardConfirmation = .notWaiting,
                agentReadsApply: Bool = true) {
        self.now = now
        self.wanted = wanted
        self.protectionEnabled = protectionEnabled
        self.tunnelCarriesDefault = tunnelCarriesDefault
        self.interfaces = interfaces
        self.nodes = nodes
        self.dnsSafe = dnsSafe
        self.reading = reading
        self.entry = entry
        self.laterVersion = laterVersion
        self.holding = holding
        self.probation = probation
        self.stopping = stopping
        self.confirmation = confirmation
        self.agentReadsApply = agentReadsApply
    }

    public var description: String {
        "tunnel guard input (wanted \(wanted), protection \(protectionEnabled ? "on" : "off"), tunnel \(tunnelCarriesDefault.map { $0 ? "yes" : "no" } ?? "unknown"), "
            + "\(nodes?.count ?? 0) node(s), entry \(entry == nil ? "none" : "kept"))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why the guard is taken back.
public enum TunnelGuardRestoreReason: String, Equatable, Sendable, CaseIterable {
    case notWanted
    /// Protection was turned off.
    case protectionOff
    case stopping
    /// The tunnel no longer carries the default route, or that cannot be told.
    case tunnelDown
    case noInterface
    case noNode
    case dnsOnPhysical
    case paused
    /// The agent did not confirm the exit through the tunnel within `confirmWindow`.
    case notConfirmed
    /// The agent cannot read the apply it would measure for (`TunnelGuardInput.agentReadsApply`):
    /// rules that would have to be loaded again, or whose window ran out, are taken back; no
    /// failure is counted.
    case agentCannotConfirm
}

/// What the guard waits for. The status says pending (or cannot); the window says which
/// (`HelperStatus.tunnelGuard`).
public enum TunnelGuardWait: String, Equatable, Codable, Sendable, CaseIterable {
    case notWanted
    /// Protection is off.
    case protectionOff
    /// The tunnel does not carry the default route.
    case noTunnel
    /// No host route of a VPN node was found: blocking would cut the tunnel itself.
    case noNode
    /// A system resolver is reached through a physical interface.
    case dnsOnPhysical
    case noInterface
    /// Something could not be read.
    case unreadable
    /// pf's main ruleset does not reach `com.apple/*` (Mullvad's lockdown, another tool).
    case mainRulesMissAnchor
    /// A captive-login pause (`AdminRequest.pauseTunnelGuard`).
    case paused
    case probation
    case holding
    case laterVersion
    /// The agent cannot read the apply it would measure for (an agent before 0.4.6, or none
    /// that said its version yet): nothing could confirm an apply.
    case agentCannotConfirm
}

public enum TunnelGuardDecision: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Record (`TunnelGuard.entryBeforeApply`), load the rules for these interfaces and nodes, take
    /// a reference when the one on record is not listed or pf is off (`enable`), kill the states
    /// opened before (`statesToKill`) and start the confirmation window (`noteApplied`).
    case apply(interfaces: [String], nodes: [IPAddress], enable: Bool)
    /// Flush the anchor and give the token back; then keep only a pause (`entryAfterRestore`).
    case restore(TunnelGuardRestoreReason)
    case inEffect
    case wait(TunnelGuardWait)

    public var description: String {
        switch self {
        case .apply(let interfaces, let nodes, let enable):
            return "apply (\(interfaces.count) interface(s), \(nodes.count) node(s)" + (enable ? ", enable pf)" : ")")
        case .restore(let reason): return "restore (\(reason.rawValue))"
        case .inEffect: return "in effect"
        case .wait(let reason): return "wait (\(reason.rawValue))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One pf state of the physical side: from one of this Mac's addresses to a remote one.
public struct TunnelGuardState: Equatable, Hashable, Sendable, CustomReflectable {
    public var local: IPAddress
    public var remote: IPAddress

    public init(local: IPAddress, remote: IPAddress) {
        self.local = local
        self.remote = remote
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum TunnelGuard {
    public static let anchor = "com.apple/251.ZoneCloakTunnel"
    /// How long the agent has after an apply to report an exit confirmed through the tunnel.
    public static let confirmWindow: Timestamp = 90
    /// How long after an unconfirmed apply nothing is applied.
    public static let hold: Timestamp = 600
    public static let failuresBeforeCannot = 3
    /// How long the core queue may go without a tick before the watchdog flushes the anchor.
    public static let watchdogLimit: Timestamp = 120
    /// The captive-login pause the window offers, and the longest one taken.
    public static let pauseMinutes = 5
    public static let maxPauseMinutes = 15

    // MARK: Rules

    /// Addresses in a stable order: IPv4 first, then by their bytes.
    static func sorted<S: Sequence>(_ nodes: S) -> [IPAddress] where S.Element == IPAddress {
        Array(Set(nodes)).sorted { lhs, rhs in
            if lhs.family != rhs.family { return lhs.family == .ipv4 }
            return lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
        }
    }

    /// The anchor's rules (`pfctl -a anchor -f -` reads them); `nil` when no interface is one the
    /// rules may hold or there is no node: never a block without a way to the node.
    public static func rules(interfaces names: [String], nodes: [IPAddress]) -> String? {
        let valid = RouterBlock.interfaces(names)
        let through = sorted(nodes)
        guard !valid.isEmpty, !through.isEmpty else { return nil }
        var out = ""
        for name in valid {
            out += "pass out quick on \(name) inet proto udp from any port 68 to any port 67\n"
            out += "pass out quick on \(name) inet6 proto udp from any port 546 to any port 547\n"
            out += "pass out quick on \(name) inet6 proto ipv6-icmp icmp6-type { 133, 134, 135, 136 }\n"
            for node in through {
                out += "pass out quick on \(name) \(node.family == .ipv4 ? "inet" : "inet6") from any to \(node.fullText)\n"
            }
            out += "block drop out quick on \(name) all\n"
        }
        return out
    }

    /// What the anchor holds, from `pfctl -a anchor -s rules`. pfctl prints the rules in its own
    /// form ("port = 68", "keep state", "flags S/SA", icmp6 types by name) [需核实: the exact form on
    /// 15, 26 and 27], so only the shape is read: every line is one of the guard's (a pass on an
    /// interface for DHCP, neighbour discovery or a node given as an address, or the closing block),
    /// and every interface with a pass has its block. Anything else is unreadable (`nil`), and the
    /// rules are loaded again.
    public static func loaded(rules output: String) -> TunnelGuardLoaded? {
        var blocked: Set<String> = []
        var passing: Set<String> = []
        var nodes: Set<IPAddress> = []
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ").map(String.init)
            guard !words.isEmpty else { continue }
            if words.count >= 7, Array(words.prefix(5)) == ["block", "drop", "out", "quick", "on"], RouterBlock.isInterfaceName(words[5]),
               words[6] == "all" {
                blocked.insert(words[5])
                continue
            }
            guard words.count >= 7, Array(words.prefix(4)) == ["pass", "out", "quick", "on"], RouterBlock.isInterfaceName(words[4]),
                  words[5] == "inet" || words[5] == "inet6" else { return nil }
            passing.insert(words[4])
            if words.contains("udp") || words.contains("ipv6-icmp") || words.contains("icmp6") { continue }
            guard let to = words.firstIndex(of: "to"), to + 1 < words.count else { return nil }
            var target = words[to + 1]
            if let slash = target.firstIndex(of: "/") {
                let length = target[target.index(after: slash)...]
                guard length == "32" || length == "128" else { return nil }
                target = String(target[..<slash])
            }
            guard let node = IPAddress(target) else { return nil }
            nodes.insert(node)
        }
        guard passing.isSubset(of: blocked) else { return nil }
        return TunnelGuardLoaded(interfaces: Array(blocked), nodes: nodes)
    }

    // MARK: Nodes

    /// The VPN client's server address(es): host routes a program added (static, never cloned)
    /// whose interface is a physical one and whose gateway is that interface's router. The router
    /// itself is none. `physical`: each physical interface with its router(s).
    public static func nodes(routes: [TunnelGuardRoute], physical: [String: Set<IPAddress>]) -> [IPAddress] {
        let routers = physical.values.reduce(into: Set<IPAddress>()) { $0.formUnion($1) }
        let found = routes.filter { route in
            guard route.host, route.isStatic, !route.cloned, let gateway = route.gateway,
                  physical[route.interface]?.contains(gateway) == true, !routers.contains(route.destination) else { return false }
            return !isLocalOnly(route.destination)
        }
        return sorted(found.map(\.destination))
    }

    /// Loopback, link-local or multicast: never a node.
    static func isLocalOnly(_ address: IPAddress) -> Bool {
        let b = address.bytes
        switch address.family {
        case .ipv4: return b[0] == 127 || (b[0] == 169 && b[1] == 254) || b[0] >= 224 || b.allSatisfy { $0 == 0 }
        case .ipv6: return b[0] == 0xff || (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b.dropLast().allSatisfy { $0 == 0 }
        }
    }

    /// The routing table's rows from `netstat -rn` (both families) [需核实: the columns on 15, 26
    /// and 27]: destination, gateway, flags, interface. Rows that do not read (headers, network
    /// shorthands such as "192.168.1", "default", a gateway "link#6") are left out or have no
    /// gateway. A scope ("%en0") is dropped from an address.
    public static func routes(netstat output: String) -> [TunnelGuardRoute] {
        func address(_ text: String) -> (IPAddress, Int?)? {
            var text = text
            var length: Int?
            if let slash = text.firstIndex(of: "/") {
                length = Int(text[text.index(after: slash)...])
                text = String(text[..<slash])
            }
            if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
            return IPAddress(text).map { ($0, length) }
        }
        var out: [TunnelGuardRoute] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 4, let (destination, length) = address(fields[0]) else { continue }
            let flags = fields[2]
            guard flags.allSatisfy({ $0.isLetter || $0.isNumber }), RouterBlock.isInterfaceName(fields[3]) else { continue }
            let full = destination.family == .ipv4 ? 32 : 128
            let host = flags.contains("H") || length == full
            out.append(TunnelGuardRoute(destination: destination, host: host, gateway: address(fields[1])?.0, interface: fields[3],
                                        isStatic: flags.contains("S"), cloned: flags.contains("W")))
        }
        return out
    }

    // MARK: DNS

    /// Where one resolver of the system's is reached: on this Mac, into a tunnel interface, out of
    /// a physical one, or not known (`RouteQuery` gave no interface).
    public static func resolverPath(_ address: IPAddress, route: RouteQuery.Answer, physical: Set<String>) -> TunnelGuardResolverPath {
        let b = address.bytes
        if (address.family == .ipv4 && b[0] == 127) || (address.family == .ipv6 && b.dropLast().allSatisfy { $0 == 0 } && b.last == 1) {
            return .loopback
        }
        guard case .interface(let name?) = route else { return .unknown }
        if physical.contains(name) { return .physical }
        let tunnels = ["utun", "ipsec", "ppp", "tun", "tap", "wg"]
        let letters = String(name.prefix { $0.isLetter })
        return tunnels.contains(letters) ? .throughTunnel : .unknown
    }

    /// Whether the block leaves name resolution alone: every resolver is on this Mac or behind
    /// the tunnel. No resolver at all is nothing to break. `nil` when one cannot be told.
    public static func dnsSafe(_ paths: [TunnelGuardResolverPath]?) -> Bool? {
        guard let paths = paths else { return nil }
        if paths.contains(.physical) { return false }
        if paths.contains(.unknown) { return nil }
        return true
    }

    // MARK: Decide

    /// What to do now. Taking back is never held up (not by probation, a hold or a failure). A
    /// later version's entry is never touched: nothing is applied over it and its token is never
    /// released. But rules that stand in the anchor (its name is ZoneCloak's alone) are flushed
    /// when this version would take its own back (the tunnel gone, a stop, not wanted): they must
    /// never outlive a helper's watch, and the helper that loaded them is gone. The helper's
    /// restore then has no entry of this version's (`entry` is `nil`): it releases no token and
    /// leaves the later item in `HelperOriginals.unknownItems`.
    public static func decide(_ input: TunnelGuardInput) -> TunnelGuardDecision {
        if input.laterVersion {
            var own = input
            (own.laterVersion, own.entry, own.confirmation) = (false, nil, .notWaiting)
            if input.reading.loaded.map({ !$0.isEmpty }) == true, case .restore(let reason) = decide(own) { return .restore(reason) }
            return .wait(.laterVersion)
        }
        // Ours to take back: what the record holds, or rules left in the anchor (its name is
        // ZoneCloak's alone) by a helper that died before it recorded them.
        let stands = input.entry?.holdsRules == true || input.reading.loaded.map { !$0.isEmpty } == true
        func back(_ reason: TunnelGuardRestoreReason, otherwise wait: TunnelGuardWait) -> TunnelGuardDecision {
            stands ? .restore(reason) : .wait(wait)
        }
        if input.stopping { return back(.stopping, otherwise: .notWanted) }
        guard input.wanted else { return back(.notWanted, otherwise: .notWanted) }
        guard input.protectionEnabled else { return back(.protectionOff, otherwise: .protectionOff) }
        if let until = input.entry?.pausedUntil, until > input.now { return back(.paused, otherwise: .paused) }
        // Only rules that stand can fail their confirmation: an apply taken back meanwhile for
        // another reason (the user's pause, the tunnel, a node) failed nothing, and a guard that
        // comes back after a pause must not read as held. The helper counts a failure
        // (`noteFailed`) for `.restore(.notConfirmed)` alone.
        // A window nobody could confirm in (the agent cannot read the apply) failed nothing.
        if input.confirmation == .failed && stands { return .restore(input.agentReadsApply ? .notConfirmed : .agentCannotConfirm) }
        // The tunnel gone while an apply still waits for its confirmation: taken back at once
        // (insurance 3), and counted as unconfirmed (insurance 1), since the block may be what cut
        // the tunnel. Otherwise the guard would be loaded again as soon as the tunnel is back, cut
        // it again, and never be counted out.
        if input.tunnelCarriesDefault != true && stands && input.confirmation == .waiting { return .restore(.notConfirmed) }
        guard let tunnel = input.tunnelCarriesDefault else { return back(.tunnelDown, otherwise: .unreadable) }
        guard tunnel else { return back(.tunnelDown, otherwise: .noTunnel) }
        guard let names = input.interfaces else { return back(.noInterface, otherwise: .unreadable) }
        let wantedInterfaces = RouterBlock.interfaces(names)
        guard !wantedInterfaces.isEmpty else { return back(.noInterface, otherwise: .noInterface) }
        let nodes = sorted(input.nodes ?? [])
        guard !nodes.isEmpty else { return back(.noNode, otherwise: .noNode) }
        guard let safe = input.dnsSafe else { return back(.dnsOnPhysical, otherwise: .unreadable) }
        guard safe else { return back(.dnsOnPhysical, otherwise: .dnsOnPhysical) }
        let reading = input.reading
        guard let enabled = reading.pfEnabled, let loaded = reading.loaded, let tokens = reading.tokens else { return .wait(.unreadable) }
        // Rules nobody evaluates are not in effect (as `RouterBlock.decide`).
        if reading.mainReachesAnchor == false { return .wait(input.holding ? .holding : .mainRulesMissAnchor) }
        let referenced = input.entry?.token.map(tokens.contains) ?? false
        if referenced && enabled && loaded.interfaces == wantedInterfaces && loaded.nodes == Set(nodes)
            && input.entry?.interfaces == wantedInterfaces && input.entry?.nodes == nodes {
            return .inEffect
        }
        guard !input.holding else { return .wait(.holding) }
        guard !input.probation else { return .wait(.probation) }
        // Nothing is loaded that no measurement could confirm; rules that would have to be loaded
        // again are not left standing for the nodes they were loaded for.
        guard input.agentReadsApply else { return back(.agentCannotConfirm, otherwise: .agentCannotConfirm) }
        return .apply(interfaces: wantedInterfaces, nodes: nodes, enable: !referenced || !enabled)
    }

    /// Where the fix stands, `nil` when it is not wanted: applied only while in effect. Cannot on
    /// this Mac only after `failuresBeforeCannot` unconfirmed applies: the hold after one or two
    /// is a wait, and the guard is tried again when it ends (unlike the router block's, which
    /// holds only after its failures are counted out).
    public static func status(_ decision: TunnelGuardDecision, wanted: Bool, failures: Int) -> FixStatus? {
        guard wanted else { return nil }
        if decision == .inEffect { return .applied }
        if failures >= failuresBeforeCannot { return .cannotOnThisMac }
        return .pending
    }

    /// What the window is told the guard waits for (`HelperStatus.tunnelGuard`); `nil` while it is
    /// in effect, not wanted, or being applied or taken back.
    public static func waitReason(_ decision: TunnelGuardDecision) -> TunnelGuardWait? {
        switch decision {
        case .wait(.notWanted): return nil
        case .wait(let reason): return reason
        case .restore(.paused): return .paused
        case .restore(.protectionOff): return .protectionOff
        case .restore(.tunnelDown): return .noTunnel
        case .restore(.noNode): return .noNode
        case .restore(.dnsOnPhysical): return .dnsOnPhysical
        case .restore(.noInterface): return .noInterface
        case .restore(.notConfirmed): return .holding
        case .restore(.agentCannotConfirm): return .agentCannotConfirm
        case .restore(.notWanted), .restore(.stopping), .apply, .inEffect: return nil
        }
    }

    /// The entry to record before an apply's first write: the token on record while pf still lists
    /// it (the reference goes on), none otherwise (a restart of the Mac took it). A pause is over.
    public static func entryBeforeApply(_ entry: TunnelGuardEntry?, interfaces: [String], nodes: [IPAddress], tokens: Set<String>?,
                                        now: Timestamp) -> TunnelGuardEntry {
        let kept = entry?.token.flatMap { tokens?.contains($0) == true ? $0 : nil }
        var out = TunnelGuardEntry(token: kept, interfaces: interfaces, nodes: nodes, at: entry?.at ?? now)
        if let entry = entry { out.unknownFields = entry.unknownFields }
        return out
    }

    /// The entry once a restore gave the reference on record back (`released`), or a reading after
    /// it no longer lists it (`listedAfter`, `tokenGone`) (0.4.6, round 4): the token leaves the
    /// record at once, whatever the anchor reads (the flush failed, or the stop's time ran out
    /// before the reading after it). The releases are noted in memory only: a token left on record
    /// would be released again at the next start, and pf may have handed that value to another
    /// tool by then. The interfaces and nodes stay (`holdsRules`): the next start still flushes.
    /// Anything else (no entry, no token, the token neither given back nor gone, or not read):
    /// unchanged.
    public static func entryAfterRelease(_ entry: TunnelGuardEntry?, released: Set<String>, listedAfter: Set<String>? = nil)
        -> TunnelGuardEntry? {
        guard var out = entry, let token = out.token, tokenGone(token, listedAfter: listedAfter, released: released) else { return entry }
        out.token = nil
        return out
    }

    /// The entry once the anchor is flushed and the token given back: only a pause that has not
    /// ended stays on record (it outlives a restart of the helper); nothing otherwise.
    public static func entryAfterRestore(_ entry: TunnelGuardEntry?, now: Timestamp) -> TunnelGuardEntry? {
        guard let entry = entry, let until = entry.pausedUntil, until > now else { return nil }
        var out = TunnelGuardEntry(token: nil, interfaces: [], nodes: [], at: entry.at, pausedUntil: until)
        out.unknownFields = entry.unknownFields
        return out
    }

    // MARK: Captive login

    /// The end of a pause of `minutes` (1 to `maxPauseMinutes`); `nil` for 0 (the pause ends now)
    /// and for anything out of range.
    public static func pausedUntil(minutes: Int, now: Timestamp) -> Timestamp? {
        guard (1...maxPauseMinutes).contains(minutes), now.isFinite else { return nil }
        return now + Timestamp(minutes * 60)
    }

    /// The entry with a pause until `until` (`nil`: the pause ends), recorded before the anchor is
    /// flushed for it; `nil` when nothing is left to record.
    public static func entryPaused(_ entry: TunnelGuardEntry?, until: Timestamp?, now: Timestamp) -> TunnelGuardEntry? {
        var out = entry ?? TunnelGuardEntry(token: nil, interfaces: [], nodes: [], at: now)
        out.pausedUntil = until
        return out.holdsRules || until != nil ? out : nil
    }

    // MARK: Insurance

    public static func confirmation(_ memory: TunnelGuardMemory, exitConfirmedAt: Timestamp?, now: Timestamp) -> TunnelGuardConfirmation {
        guard let applied = memory.appliedAt else { return .notWaiting }
        if let confirmed = exitConfirmedAt, confirmed >= applied { return .confirmed }
        return now - applied >= confirmWindow ? .failed : .waiting
    }

    /// An apply's rules are loaded: its confirmation window starts, and nothing the agent did
    /// before counts for it (`submissionConfirms`).
    public static func noteApplied(_ memory: inout TunnelGuardMemory, now: Timestamp) {
        memory.appliedAt = now
        memory.namedToAgent = false
        memory.agentHasIt = false
    }

    // MARK: A measurement made after the apply (0.4.6, after the review of the macOS layer)
    //
    // What confirms an apply is an exit the agent MEASURED after it: an echo whose request went
    // out after the rules were loaded and came back through the tunnel (with the guard loaded,
    // nothing else gets out on a physical interface but to a node). The agent's heartbeat carries
    // only its persisted exit state, which a check that sees the same address leaves as it was:
    // a "confirmed" in a heartbeat may be a measurement from before the block, so it never counts.
    //
    // Without a change to what the agent sends (old helpers decode its requests strictly):
    // - the helper names the apply waiting for its confirmation in its status
    //   (`HelperStatus.tunnelGuardApplied`, 0.4.6: only to an agent that reads it);
    // - the agent, when it first sees an apply time, drops the check under way, measures at once
    //   and proposes the exit it locates even when it proposed that address before
    //   (`ExitFollowEvent.freshCheck`), and sends no earlier submission again meanwhile; it sends
    //   a heartbeat in the same step, right behind the check's requests (after the second review:
    //   the next routine heartbeat is seconds away, and the check's submission would beat it);
    // - the helper counts a submission only once the agent had the apply in hand when it sent it:
    //   a heartbeat came after a heartbeat's answer that named the apply. Only a heartbeat's
    //   answer names it (`statusAnswer`, after the third review: a `.status` or `.selfTest`
    //   answer runs beside the heartbeats, and a heartbeat sent before such an answer reached the
    //   agent could arrive after it went out), and the agent measures afresh only for a
    //   heartbeat's answer. The agent sends its next heartbeat only once it has the answer to the
    //   one before, and its requests reach the helper in the order they were sent. Its verdict
    //   must not say the exit is this network's.
    //
    // What remains: an answer the helper sent that the agent gave up on (its five-second limit)
    // is taken as one it had. A submission sent before the agent saw the apply would then count,
    // within the window only (a failure path). [需核实: that XPC delivers one connection's
    // messages in order, as the inference needs]

    /// A heartbeat came: when the answer to the one before named the apply, the agent has it.
    public static func noteHeartbeat(_ memory: inout TunnelGuardMemory) {
        if memory.namedToAgent, memory.appliedAt != nil { memory.agentHasIt = true }
    }

    /// A heartbeat's answer went to the agent (`statusAnswer`), with this apply time
    /// (`HelperStatus.tunnelGuardApplied` as sent: `nil` for an agent that cannot read it). Only
    /// the apply that waits now is named.
    public static func noteNamed(_ memory: inout TunnelGuardMemory, sent: Timestamp?) {
        guard let applied = memory.appliedAt, let sent = sent, sent == applied else { return }
        memory.namedToAgent = true
    }

    /// The status the helper sends as the answer to one of the agent's requests (0.4.6, after the
    /// third review of the macOS layer): only a heartbeat's answer names the apply that waits
    /// (`HelperStatus.tunnelGuardApplied`), and it is noted as named (`noteNamed`). Every other
    /// answer (`.status`, `.selfTest`) leaves it out: those run beside the heartbeats, so a
    /// heartbeat that reaches the helper after one of them went out may have been sent before the
    /// agent had it. Heartbeats are serialized (the next goes out only once the answer to the one
    /// before came back), so a heartbeat that comes after a heartbeat's answer named the apply was
    /// sent with the apply in hand, and every request the agent sent before it came before it.
    public static func statusAnswer(_ status: HelperStatus, to request: HelperRequest, _ memory: inout TunnelGuardMemory) -> HelperStatus {
        switch request {
        case .heartbeat:
            noteNamed(&memory, sent: status.tunnelGuardApplied)
            return status
        case .status, .selfTest, .submitExit, .sessionEnding, .sessionResumed, .admin, .installUpdate, .listSavedWiFi:
            var out = status
            out.tunnelGuardApplied = nil
            return out
        }
    }

    /// At every look of the helper's, before anything else (0.4.6, after the third review of the
    /// macOS layer): a fix that is not wanted forgets what failed before, also when nothing of it
    /// is on record to take back (the look then ends early), so that turning it on again tries
    /// afresh rather than waiting out a hold.
    public static func noteLook(_ memory: inout TunnelGuardMemory, wanted: Bool) {
        if !wanted { noteNotWanted(&memory) }
    }

    /// Whether a verdict leaves the exit one that went out through the tunnel: not this network's
    /// (`homeNetwork`), not seen leaving directly (`evidenceDirect`), an address a service on the
    /// internet saw (`invalidAddress`), with protection on (`disabled`: the guard is taken back
    /// anyway). Every other refusal is about the zone, not the path ("unchanged" above all: the
    /// same exit as before, measured again).
    public static func verdictShowsTunnel(_ verdict: HelperVerdict) -> Bool {
        switch verdict {
        case .accept: return true
        case .refuse(.homeNetwork), .refuse(.evidenceDirect), .refuse(.invalidAddress), .refuse(.disabled): return false
        case .refuse(.invalidZone), .refuse(.unchanged), .refuse(.originalNotRecorded), .refuse(.homeZone), .refuse(.manualZone),
             .refuse(.followingStopped), .refuse(.tooManyRegionChanges):
            return true
        }
    }

    /// Whether a submission the helper just considered confirms the apply that waits: the agent
    /// had the apply in hand when it sent it (`noteNamed`, then `noteHeartbeat`), and its verdict
    /// shows the exit through the tunnel.
    public static func submissionConfirms(_ memory: TunnelGuardMemory, verdict: HelperVerdict) -> Bool {
        memory.appliedAt != nil && memory.agentHasIt && verdictShowsTunnel(verdict)
    }

    /// Whether an apply decided a moment ago may still write its entry: re-checked where the entry
    /// is written, since a pause, "not wanted" or protection off may have come while the facts
    /// were read. A later version's item is never written over.
    public static func mayWriteApply(entry: TunnelGuardEntry?, wanted: Bool, protectionEnabled: Bool, laterVersion: Bool,
                                     now: Timestamp) -> Bool {
        guard wanted, protectionEnabled, !laterVersion else { return false }
        if let until = entry?.pausedUntil, until > now { return false }
        return true
    }

    /// pf's references to give back at a restore or a stop: the one on record and the one `pfctl
    /// -E` returned that is not on record yet, each only while pf lists it (one not listed was given
    /// back already, or a restart of the Mac took it; a token pf hands out again later would be
    /// another tool's). Not read: none, never blindly.
    ///
    /// `earlier`: the references of earlier applies that a newer one replaced on record and that
    /// were not given back yet (0.4.6, after the third review: each stays visible until it is
    /// released; round 4: all of them, not only the last, since two replacements may come without
    /// a release between them), offered in sorted order after the other two.
    /// `released`: those a restore gave back already whose entry the record still holds (its
    /// reading of pf comes after the release): never released again, since pf may hand the same
    /// value to another tool in between.
    public static func tokensToRelease(recorded: String?, pending: String?, earlier: Set<String> = [], listed: Set<String>?,
                                       released: Set<String> = []) -> [String] {
        guard let listed = listed else { return [] }
        var out: [String] = []
        for token in [recorded, pending].compactMap({ $0 }) + earlier.sorted()
        where listed.contains(token) && !released.contains(token) && !out.contains(token) {
            out.append(token)
        }
        return out
    }

    /// Whether the reference on record is gone once a restore is over: given back by it
    /// (`released`, whatever pf lists afterwards: a value it lists again is another tool's), or not
    /// listed by a reading made after it. Not read: not gone.
    public static func tokenGone(_ recorded: String?, listedAfter: Set<String>?, released: Set<String>) -> Bool {
        guard let token = recorded else { return true }
        if released.contains(token) { return true }
        return listedAfter.map { !$0.contains(token) } ?? false
    }

    public static func noteConfirmed(_ memory: inout TunnelGuardMemory) {
        memory.appliedAt = nil
        memory.namedToAgent = false
        memory.agentHasIt = false
        memory.failures = 0
        memory.holdUntil = nil
    }

    /// What a decision leaves in the helper's memory: `.restore(.notConfirmed)` counts a failure
    /// (`noteFailed`); `.restore(.agentCannotConfirm)` ends the window without one, since the agent
    /// could not have measured for it. Nothing else changes it.
    public static func noteDecided(_ decision: TunnelGuardDecision, _ memory: inout TunnelGuardMemory, now: Timestamp) {
        switch decision {
        case .restore(.notConfirmed):
            noteFailed(&memory, now: now)
        case .restore(.agentCannotConfirm):
            memory.appliedAt = nil
            memory.namedToAgent = false
            memory.agentHasIt = false
        case .apply, .restore, .inEffect, .wait:
            break
        }
    }

    public static func noteFailed(_ memory: inout TunnelGuardMemory, now: Timestamp) {
        memory.appliedAt = nil
        memory.namedToAgent = false
        memory.agentHasIt = false
        memory.failures += 1
        memory.holdUntil = now + hold
    }

    /// Whether nothing is applied now: for `hold` after an unconfirmed apply, and for good after
    /// `failuresBeforeCannot` of them in a row, which the status calls "cannot on this Mac". Each
    /// try cuts what goes outside the tunnel, and may cut the tunnel itself, for up to
    /// `confirmWindow`: a block that could not be confirmed three times is not tried every `hold`
    /// for ever. It ends with a confirmed apply, with the fix turned off (`noteNotWanted`) or with
    /// a restart of the helper.
    public static func holding(_ memory: TunnelGuardMemory, now: Timestamp) -> Bool {
        if memory.failures >= failuresBeforeCannot { return true }
        return memory.holdUntil.map { now < $0 } ?? false
    }

    /// The fix is not wanted: whatever failed before is forgotten, and turning it on again tries
    /// afresh.
    public static func noteNotWanted(_ memory: inout TunnelGuardMemory) {
        memory = TunnelGuardMemory()
    }

    // MARK: pf's writes under the write lock

    /// How long pf's writes under the write lock may take together (0.4.6, after the second
    /// review of the macOS layer): an apply's `pfctl -E` and load, a restore's flush, its reading of
    /// the references and its releases. The stop waits `stopLockWait` for the lock, longer than
    /// that plus two tools' kills (`ToolLimit.killGrace`; round 6: an apply's load killed at its
    /// limit, then the gate re-check's flush killed at its own, `recheckFlush`): no pfctl started
    /// under the lock can still commit once the stop has flushed and exited, and two restores
    /// never release the same reference. Still within the stop's budget (`StopTakeBack.budget`);
    /// the wait ends as soon as the lock is free.
    public static let lockedSection: Double = 2
    public static let stopLockWait: Double = 7

    /// The stop's own reading of pf's references and each of its releases (0.4.6, after the third
    /// review): a fixed time of their own, never what is left of the take-back's budget, which
    /// the thaw and the lease and DNS restores before them may have spent. A reference not given
    /// back there may be on no record (one `pfctl -E` returned that is not on record yet).
    public static let stopTool: Double = 2

    public static func stopToolLimit() -> ToolLimit { .fixed(stopTool) }

    /// The limit of each pf tool run under the write lock, from the moment it was taken.
    public static func lockedLimit(clock: @escaping () -> Double) -> ToolLimit {
        .until(clock() + lockedSection, longest: lockedSection, shortest: lockedShortest, clock: clock)
    }

    static let lockedShortest: Double = 0.25

    /// The fixed time of an apply's flush when its gate re-check finds the stop under way (0.4.6,
    /// round 5): it runs whether the load went through or not (a load killed at its limit may have
    /// committed), and never on what is left of the section. The load leaves it free
    /// (`lockedLoadTime`), so the locked writes still end within `lockedSection`, and with the
    /// load's kill and the flush's own within the stop's wait for the lock
    /// (`lockedSection + recheckFlush + 2 * ToolLimit.killGrace < stopLockWait`, round 6).
    public static let recheckFlush: Double = 0.5

    /// The load's time under the write lock: what is left of the section (`left`, from
    /// `lockedLimit`) less `recheckFlush`; `nil` when too little is left to start it.
    public static func lockedLoadTime(_ left: Double?) -> Double? {
        guard let left = left, left.isFinite else { return nil }
        let time = left - recheckFlush
        return time >= lockedShortest ? time : nil
    }

    /// Whether the watchdog (on its own queue) flushes the anchor: the core queue's last tick is
    /// `watchdogLimit` old, or not a time at all.
    public static func watchdogShouldFlush(lastTick: Timestamp, now: Timestamp) -> Bool {
        guard lastTick.isFinite, now.isFinite else { return true }
        return now - lastTick >= watchdogLimit
    }

    // MARK: States opened before the block

    /// pf's states, from `pfctl -s states` ("ALL tcp 192.168.1.20:50001 -> 198.51.100.9:443 …";
    /// IPv6 as "2001:db8::1[443]") [需核实: the form on 15, 26 and 27]. Outbound ("->") only; lines
    /// that do not read are left out.
    public static func states(_ output: String) -> [TunnelGuardState] {
        func address(_ text: String) -> IPAddress? {
            if let bracket = text.firstIndex(of: "[") { return IPAddress(String(text[..<bracket])) }
            guard let colon = text.lastIndex(of: ":") else { return IPAddress(text) }
            return IPAddress(String(text[..<colon]))
        }
        var out: [TunnelGuardState] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count >= 5, words[3] == "->", let local = address(words[2]), let remote = address(words[4]) else { continue }
            out.append(TunnelGuardState(local: local, remote: remote))
        }
        return out
    }

    /// The states to kill after an apply: from one of the physical interfaces' own addresses to
    /// anything that is not a node, each pair once, in the order read. The tunnel's own state (to a
    /// node) is never among them.
    public static func statesToKill(_ states: [TunnelGuardState], local: Set<IPAddress>, nodes: Set<IPAddress>) -> [TunnelGuardState] {
        var seen: Set<TunnelGuardState> = []
        return states.filter { local.contains($0.local) && !nodes.contains($0.remote) && seen.insert($0).inserted }
    }

    /// `pfctl -k <local> -k <remote>`: the states from that address to that address only.
    public static func killArguments(_ state: TunnelGuardState) -> [String] {
        ["-k", state.local.fullText, "-k", state.remote.fullText]
    }
}
