import Foundation

// The helper's self-test (0.3.0, spec v2 §1) and the text of its log.
//
// The self-test only reads: SIP, the names systemsetup lists (as root), who answers DNS on this
// Mac, whether the Preboot copy of the zone can be read and whether it is current, Location
// Services and the automatic time zone, and how the installed agent is signed. It writes nothing,
// changes no zone, applies no fix and runs nothing from the app bundle or a path a user can write
// (reading the bundle's signature with /usr/bin/codesign is no execution of it). Writers and fixes
// are verified on their first real use. Its result carries no zone, address or name: it can be
// printed, logged and sent to the agent.
//
// The log (root-only, 0600) is written through `HelperLogText.line`, which drops anything that
// looks like a zone name or an address, as a last guard behind the redacted descriptions.

public struct HelperSelfTest: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var sip: SIPState
    /// How many zone names `systemsetup -listtimezones` gives as root; `nil` when it gave none.
    public var listedZones: Int?
    /// The DNS server on this Mac is the client's code (`ClientIdentity`); `nil` when DNS is not
    /// answered on this Mac.
    public var resolverIsClient: Bool?
    /// The Preboot volume's copy of the zone against the link.
    public var preboot: PrebootState
    /// Location Services as the helper's fixes read them (`HelperFixes.locationReading`: locationd's
    /// preferences, else CoreLocation), so that the verdict says what the fix can work with; `nil`
    /// when neither could be read, which is when the fix cannot be carried out.
    public var locationServices: Bool?
    public var automaticZone: Bool?
    /// How the installed agent is signed: the hardened runtime, the forbidden entitlements it
    /// carries, and whether its cdhash is the pinned one. `nil` when it could not be read.
    public var agentRuntime: Bool?
    public var agentForbiddenEntitlements: [String]?
    public var agentMatchesPin: Bool?
    public var at: Timestamp

    public init(sip: SIPState, listedZones: Int?, resolverIsClient: Bool?, preboot: PrebootState, locationServices: Bool?,
                automaticZone: Bool?, agentRuntime: Bool?, agentForbiddenEntitlements: [String]?, agentMatchesPin: Bool?,
                at: Timestamp) {
        self.sip = sip
        self.listedZones = listedZones
        self.resolverIsClient = resolverIsClient
        self.preboot = preboot
        self.locationServices = locationServices
        self.automaticZone = automaticZone
        self.agentRuntime = agentRuntime
        self.agentForbiddenEntitlements = agentForbiddenEntitlements
        self.agentMatchesPin = agentMatchesPin
        self.at = at
    }

    /// What the self-test adds to "cannot be hidden on this Mac".
    public var cannotHide: [CannotHide] {
        var items: [CannotHide] = []
        if preboot == .stale { items.append(.prebootStale) }
        if locationServices == true { items.append(.locationServicesStillOn) }
        return items
    }

    /// The agent's build is fit to be pinned: hardened runtime, none of the forbidden
    /// entitlements, the pinned cdhash. `nil` when it could not be read.
    public var agentSound: Bool? {
        guard let runtime = agentRuntime, let forbidden = agentForbiddenEntitlements, let pin = agentMatchesPin else { return nil }
        return runtime && forbidden.isEmpty && pin
    }

    /// What each check found, as the window shows it (`SelfTestCheck`, `SelfTestVerdict`): words
    /// only, never a value. The helper sends them with its status; without them the window could
    /// only say that the self-test gave no result.
    /// - System Integrity Protection: on passes; off, or only partly on, is to know.
    /// - The zone list: names listed pass; none means the helper replaces the link itself.
    /// - DNS: no resolver on this Mac, or one that is the VPN client's, passes; another program
    ///   answering is to look at.
    /// - The Preboot copy: naming the zone of the link passes; stale or unreadable is to know.
    /// - Location Services and the automatic time zone: readable passes (whether they are on is
    ///   the lock's and the fixes' business); unreadable is to know. Location Services are read as
    ///   the fix reads them, so a pass here is a fix that can record its original.
    /// - The agent's signing: sound passes, unsound fails, unreadable is unknown.
    public var verdicts: [String: String] {
        var found: [SelfTestCheck: SelfTestVerdict] = [:]
        found[.systemIntegrity] = sip == .enabled ? .pass : .attention
        found[.zoneList] = (listedZones ?? 0) > 0 ? .pass : .attention
        found[.resolver] = resolverIsClient == false ? .attention : .pass
        found[.preboot] = preboot == .current ? .pass : .attention
        found[.locationServices] = locationServices == nil ? .attention : .pass
        found[.automaticZone] = automaticZone == nil ? .attention : .pass
        found[.agentSigning] = agentSound.map { $0 ? .pass : .fail } ?? .unknown
        return Dictionary(uniqueKeysWithValues: found.map { ($0.key.rawValue, $0.value.rawValue) })
    }

    /// Sorted keys, for the installer and CI.
    public func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public var description: String {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "yes" : "no" } ?? "unknown" }
        return "self-test: SIP \(sip.rawValue), \(listedZones.map(String.init) ?? "no") listed zones, resolver is the client "
            + "\(flag(resolverIsClient)), Preboot \(preboot.rawValue), Location Services \(flag(locationServices)), "
            + "automatic zone \(flag(automaticZone)), agent sound \(flag(agentSound))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum HelperLogText {
    /// A line as the log keeps it: one line, at most 512 bytes, with every word that looks like a
    /// zone name ("Region/City") or an address (IPv4, IPv6) replaced by "<redacted>".
    public static func line(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        var words: [String] = []
        for word in flat.split(separator: " ", omittingEmptySubsequences: false) {
            words.append(reveals(String(word)) ? "<redacted>" : String(word))
        }
        let joined = words.joined(separator: " ")
        guard joined.utf8.count > 512 else { return joined }
        return String(decoding: Array(joined.utf8.prefix(512)), as: UTF8.self)
    }

    /// Whether a word holds a zone name or an address, punctuation around it aside.
    static func reveals(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<>\"',;:.!?="))
        if trimmed.isEmpty { return false }
        for part in trimmed.split(whereSeparator: { "=,\"'[](){}<>".contains($0) }) {
            let piece = String(part)
            if ZoneCatalog.regions.contains(where: { piece.hasPrefix($0 + "/") || piece.contains("/" + $0 + "/") }) { return true }
            if piece.hasPrefix("Etc/") || piece.contains("/zoneinfo/") { return true }
            if IPAddress(piece) != nil { return true }
            // An address with a port or a scope: 192.0.2.1:443, fe80::1%en0.
            if let bare = piece.split(separator: "%").first, IPAddress(String(bare)) != nil { return true }
            if let colon = piece.lastIndex(of: ":"), IPAddress(String(piece[..<colon])) != nil { return true }
        }
        return false
    }
}
