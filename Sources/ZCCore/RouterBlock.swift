import Foundation

// "Apps can't ask your router for your public address" (0.4.5, `FixID.routerAddressQueriesBlocked`).
//
// Any app can learn the router's public (provider's) address without leaving a trace in the
// window: `DNSServiceNATPortMappingCreate(0, 0, 0)` has mDNSResponder ask the router by NAT-PMP,
// an app can send the NAT-PMP or PCP request itself (UDP 5351) and UPnP's search (SSDP, UDP 1900)
// finds the router's control address. The VPN does not carry these: they go to the router on the
// local network. While the fix is wanted, the helper keeps a pf anchor that drops them on the
// physical interfaces:
//
//     block drop out quick on <if> proto udp from any to any port { 1900, 5350, 5351 }
//
// under "com.apple/250.ZoneCloak" (/etc/pf.conf loads `anchor "com.apple/*"`), and has pf enabled
// with a reference of its own (`pfctl -E`, whose token is kept in the root record and given back
// with `pfctl -X`): pf stays on while anyone holds a reference, and goes off when the last one is
// given back, whoever enabled it first. Neither the rules nor the reference survive a restart of
// the Mac, so the helper looks at every start, at every change of the network and every minute,
// and loads again what is missing. Taking the fix back flushes the anchor and gives the token back.
// Rules in the anchor block only while pf's main ruleset evaluates `com.apple/*`: when another
// tool has loaded a main ruleset without it, the fix is not in effect (pending, then cannot).
//
// What it costs: SSDP is dropped to every address, the multicast search included (that search is
// how an app finds the router's control point), so while the fix is on, apps on this Mac cannot
// find TVs, speakers, media servers or some printers by UPnP discovery. Bonjour (5353) is not
// touched. The window's rows say so.
//
// What is left: an app that already knows the router's UPnP control address (it found it on an
// earlier network, or guesses it) can still ask over TCP; the router's own settings (UPnP and
// NAT-PMP off) close that too. The window says so.
//
// Nothing here is carried out: the helper reads, calls `decide`, records and runs pfctl.

/// What the root record keeps of the fix (`HelperOriginals.routerBlock`).
public struct RouterBlockEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The token `pfctl -E` gave the helper's reference; `nil` while none is known (recorded before
    /// the anchor was loaded, and pf not enabled yet, or the answer could not be read).
    public var token: String?
    /// The interfaces the anchor's rules name, sorted.
    public var interfaces: [String]
    public var at: Timestamp
    /// Fields a later version added, exactly as read: written back, never interpreted or logged.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(token: String?, interfaces: [String], at: Timestamp) {
        self.token = token
        self.interfaces = interfaces
        self.at = at
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case token, interfaces, at
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decodeIfPresent(String.self, forKey: .token)
        interfaces = try container.decode([String].self, forKey: .interfaces)
        at = try container.decode(Timestamp.self, forKey: .at)
        // A token or an interface this version would not have written is not one it can hand to
        // pfctl: the entry is a later version's, kept as read.
        guard token.map(RouterBlock.isToken) ?? true, interfaces.allSatisfy(RouterBlock.isInterfaceName) else {
            throw DecodingError.dataCorruptedError(forKey: .interfaces, in: container, debugDescription: "not this version's")
        }
        unknownFields = UnknownKeys.read(from: decoder, known: RouterBlockEntry.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(token, forKey: .token)
        try container.encode(interfaces, forKey: .interfaces)
        try container.encode(at, forKey: .at)
        try UnknownKeys.write(unknownFields, to: encoder, known: RouterBlockEntry.knownKeys)
    }

    public var description: String { "router block (\(interfaces.count) interface(s), token \(token == nil ? "not known" : "kept"))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What pf holds now, as the helper read it. `nil` fields could not be read.
public struct RouterBlockReading: Equatable, Sendable {
    /// `pfctl -s info`: pf is enabled.
    public var pfEnabled: Bool?
    /// The interfaces the anchor's rules name now (`pfctl -a <anchor> -s rules`), sorted.
    public var anchorInterfaces: [String]?
    /// The tokens pf lists (`pfctl -s References`).
    public var tokens: Set<String>?
    /// Whether pf's main ruleset evaluates the `com.apple/*` anchors (`pfctl -s rules` lists
    /// `anchor "com.apple/*"`, loaded from /etc/pf.conf at boot). `false` after another tool loaded
    /// a main ruleset without it: the anchor's rules are still listed, and block nothing.
    public var mainReachesAnchor: Bool?

    public init(pfEnabled: Bool?, anchorInterfaces: [String]?, tokens: Set<String>?, mainReachesAnchor: Bool? = nil) {
        self.pfEnabled = pfEnabled
        self.anchorInterfaces = anchorInterfaces
        self.tokens = tokens
        self.mainReachesAnchor = mainReachesAnchor
    }
}

public enum RouterBlockDecision: Equatable, Sendable, CustomStringConvertible {
    /// Record, load the anchor's rules for these interfaces, and take a reference when the one on
    /// record is not listed or pf is off (`enable`). A token on record that pf no longer lists is
    /// dropped from the record (a restart of the Mac took it), never given back
    /// (`RouterBlock.entryBeforeApply`).
    case apply(interfaces: [String], enable: Bool)
    /// Flush the anchor and give the token back.
    case restore
    /// In place.
    case inEffect
    case wait(RouterBlockWait)

    public var description: String {
        switch self {
        case .apply(let interfaces, let enable): return "apply (\(interfaces.count) interface(s)" + (enable ? ", enable pf)" : ")")
        case .restore: return "restore"
        case .inEffect: return "in effect"
        case .wait(let reason): return "wait (\(reason.rawValue))"
        }
    }
}

public enum RouterBlockWait: String, Equatable, Sendable, CaseIterable {
    case notWanted
    /// No physical interface (none is up, or none has a name the rules may hold).
    case noInterface
    /// pf could not be read.
    case unreadable
    /// The record holds a later version's entry.
    case laterVersion
    /// After `RouterBlock.failuresBeforeCannot` applies that did not take.
    case holding
    /// pf's main ruleset does not reach `com.apple/*` (`RouterBlockReading.mainReachesAnchor`):
    /// rules in the anchor would block nothing. Counted as a failed apply by the helper. Internal:
    /// the status says pending, or cannot once it has failed often enough.
    case mainRulesMissAnchor
    /// An update's probation (`RouterBlock.decide`): nothing is loaded or enabled until it ends.
    /// Internal, like the others: the status says pending.
    case probation
}

public enum RouterBlock {
    public static let anchor = "com.apple/250.ZoneCloak"
    /// SSDP (UPnP's search), NAT-PMP's announcements and NAT-PMP / PCP requests.
    public static let ports = [1900, 5350, 5351]
    public static let failuresBeforeCannot = 3
    /// How long after a failed apply nothing is tried (unless the interfaces change).
    public static let hold: Timestamp = 600

    /// A BSD interface name the rules may hold: lower-case letters then digits ("en0", "bridge100").
    public static func isInterfaceName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (2...15).contains(scalars.count) else { return false }
        let letters = scalars.prefix { $0.value >= 97 && $0.value <= 122 }
        let digits = scalars.dropFirst(letters.count)
        return !letters.isEmpty && !digits.isEmpty && digits.count <= 5 && digits.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// A token as pfctl prints it: decimal digits.
    public static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 20 && text.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    /// The interfaces the rules name: each valid name once, sorted.
    public static func interfaces(_ names: [String]) -> [String] {
        Array(Set(names.filter(isInterfaceName))).sorted()
    }

    /// The anchor's rules for `interfaces` (`pfctl -a anchor -f -` reads them); `nil` when none of
    /// them is a name the rules may hold.
    public static func rules(interfaces names: [String]) -> String? {
        let valid = interfaces(names)
        guard !valid.isEmpty else { return nil }
        let list = ports.map(String.init).joined(separator: ", ")
        return valid.map { "block drop out quick on \($0) proto udp from any to any port { \(list) }\n" }.joined()
    }

    /// The token in pfctl -E's answer ("Token : 1234567890"); `nil` when there is none.
    public static func token(enableOutput: String) -> String? {
        for line in enableOutput.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "token", isToken(parts[1]) { return parts[1] }
        }
        return nil
    }

    /// Whether `pfctl -s info` says pf is enabled ("Status: Enabled …"); `nil` when it says neither.
    public static func enabled(info: String) -> Bool? {
        for line in info.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Status: Enabled") { return true }
            if text.hasPrefix("Status: Disabled") { return false }
        }
        return nil
    }

    /// The interfaces the anchor's rules name, as `pfctl -a anchor -s rules` lists them: every
    /// rule that is one of ours ("block drop out quick on <if> proto udp … port …"). A rule of
    /// another shape in the anchor makes it unreadable (`nil`): it is loaded again.
    public static func anchorInterfaces(rules output: String) -> [String]? {
        var found: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 7, Array(words.prefix(4)) == ["block", "drop", "out", "quick"], words[4] == "on",
                  isInterfaceName(words[5]), words[6] == "proto" else { return nil }
            found.append(words[5])
        }
        return interfaces(found)
    }

    /// The tokens `pfctl -s References` lists: every field of a line that is a token.
    public static func tokens(references output: String) -> Set<String> {
        var out: Set<String> = []
        for line in output.split(whereSeparator: \.isNewline) {
            for field in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) where isToken(String(field)) && field.count >= 6 {
                out.insert(String(field))
            }
        }
        return out
    }

    /// What to do now. `interfaces`: the physical interfaces now (`nil`: not read). `entry`: the
    /// record's. `laterVersion`: the record holds an entry of a later version (never touched).
    /// `holding`: an earlier apply failed too often and the hold has not ended. `probation`: the
    /// helper started under an update that is not confirmed yet (`HelperUpdate.onProbation`): it
    /// makes no change of its own (no rules loaded, no reference of pf's taken; were the update
    /// rolled back, the older helper would not know them), while what is in effect stays and a
    /// restore still runs. The helper looks again when probation ends.
    public static func decide(wanted: Bool, interfaces names: [String]?, reading: RouterBlockReading, entry: RouterBlockEntry?,
                              laterVersion: Bool, holding: Bool, probation: Bool = false) -> RouterBlockDecision {
        guard !laterVersion else { return .wait(.laterVersion) }
        guard wanted else {
            // Ours to take back: what the record holds, or rules left in the anchor (its name is
            // ZoneCloak's alone) by a helper that died before it recorded them.
            if entry != nil { return .restore }
            if let loaded = reading.anchorInterfaces, !loaded.isEmpty { return .restore }
            return .wait(.notWanted)
        }
        guard let names = names else { return .wait(.unreadable) }
        let wantedInterfaces = interfaces(names)
        guard !wantedInterfaces.isEmpty else { return .wait(.noInterface) }
        guard let enabled = reading.pfEnabled, let loaded = reading.anchorInterfaces, let tokens = reading.tokens else {
            return .wait(.unreadable)
        }
        let referenced = entry?.token.map(tokens.contains) ?? false
        // Rules nobody evaluates are not in effect, however intact they are (and loading them is
        // no apply). What is loaded stays, to be in effect again once the main ruleset reaches it.
        if reading.mainReachesAnchor == false { return .wait(holding ? .holding : .mainRulesMissAnchor) }
        if referenced && enabled && loaded == wantedInterfaces && entry?.interfaces == wantedInterfaces { return .inEffect }
        guard !holding else { return .wait(.holding) }
        guard !probation else { return .wait(.probation) }
        return .apply(interfaces: wantedInterfaces, enable: !referenced || !enabled)
    }

    /// Where the fix stands, `nil` when it is not wanted.
    public static func status(_ decision: RouterBlockDecision, wanted: Bool, failures: Int) -> FixStatus? {
        guard wanted else { return nil }
        // In place is in place, whatever failed before it (the main ruleset reaches it again).
        if decision == .inEffect { return .applied }
        if failures >= failuresBeforeCannot { return .cannotOnThisMac }
        switch decision {
        case .wait(.holding): return .cannotOnThisMac
        default: return .pending
        }
    }

    /// The entry to record before an apply's first write: the token on record while pf still lists
    /// it (the reference goes on), none otherwise (a restart of the Mac took it).
    public static func entryBeforeApply(_ entry: RouterBlockEntry?, interfaces: [String], tokens: Set<String>?, now: Timestamp)
        -> RouterBlockEntry {
        let kept = entry?.token.flatMap { tokens?.contains($0) == true ? $0 : nil }
        var out = RouterBlockEntry(token: kept, interfaces: interfaces, at: entry?.at ?? now)
        if let entry = entry { out.unknownFields = entry.unknownFields }
        return out
    }
}

/// NAT-PMP's external-address request (RFC 6886 §3.2), as the helper sends it once to the
/// physical router for the leak test while `routerAddressQueriesBlocked` is not in effect: whether
/// the router answers with an address, never the address (it is the user's).
public enum NATPMP {
    public static let port: UInt16 = 5351
    /// Version 0, opcode 0.
    public static let request: [UInt8] = [0, 0]
    public static let timeout: Double = 2

    public enum Answer: String, Equatable, Sendable, CaseIterable {
        /// A success with a public address: any app can learn it.
        case gaveAddress
        /// An answer that gives none (an error code, an address of zeros).
        case refused
        /// No answer, or none that reads as NAT-PMP.
        case none
    }

    /// Reads the router's datagram: version 0, opcode 128, result code, seconds since epoch, the
    /// address. The address is looked at only to tell a real one from zeros.
    public static func answer(_ bytes: [UInt8]) -> Answer {
        guard bytes.count >= 12, bytes[0] == 0, bytes[1] == 128 else { return .none }
        let result = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        guard result == 0, bytes[8..<12].contains(where: { $0 != 0 }) else { return .refused }
        return .gaveAddress
    }
}
