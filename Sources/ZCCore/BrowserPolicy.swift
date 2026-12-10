import Foundation

// 0.4.6 (workstream B): the WebRTC policies of Chrome and Firefox as a helper fix
// (`FixID.browserWebRTCPolicy`). Until 0.4.5 the agent wrote them as the user through `Manifest`
// and `Adapters`; the helper now plans them like its other fixes: the originals in the root
// record before the first write, the restore three-way, key by key. The payloads stay Adapters':
// the spike (0.4.6 Q6) saw Chrome's two candidates and its STUN request go to none with
// `WebRtcIPHandling = disable_non_proxied_udp`, and Firefox's two host candidates go to none with
// the Preferences policy; both were put back afterwards. Edge was not tested and is never planned.

/// The browser side of `browserWebRTCPolicy`: which keys, what to set, how to write it.
public enum BrowserPolicy {

    /// One top-level key of a browser's user-level preference domain.
    public struct Key: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
        public var domain: String
        public var key: String

        public init(domain: String, key: String) {
            self.domain = domain
            self.key = key
        }

        public var description: String { "a browser policy key" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// The browsers the fix writes for, in the order planned. Edge is left out: the spike could
    /// not test it, and its key names come from second-hand sources (`HardenedBrowser.domain`).
    public static let browsers: [HardenedBrowser] = [.chrome, .firefox]

    static let chromeWebRTC = Key(domain: HardenedBrowser.chrome.domain, key: "WebRtcIPHandling")
    static let firefoxSwitch = Key(domain: HardenedBrowser.firefox.domain, key: Adapters.firefoxEnabledKey)
    static let firefoxPreferences = Key(domain: HardenedBrowser.firefox.domain, key: Adapters.firefoxPreferences)

    /// Every key the fix may plan, record or write; the facts read exactly these. A record entry
    /// that names another one (a later version's, or a forged record) is never acted on.
    public static let knownKeys: Set<Key> = [chromeWebRTC, firefoxSwitch, firefoxPreferences]

    /// The keys to read for the facts, in the order planned.
    public static let keysToRead: [Key] = [chromeWebRTC, firefoxSwitch, firefoxPreferences]

    /// What the fix wants now: the steps (as `FixPlan` takes them) and why a browser is left.
    public struct Planned: Equatable, Sendable {
        public var steps: [FixStep] = []
        public var blockers: [FixBlockReason] = []
    }

    /// The steps for the browsers installed, with Adapters' payload for the mode. A browser
    /// whose keys were not read (or read as something the fix cannot add to, such as a Firefox
    /// Preferences policy that is no dictionary) is left and the fix says so (`.unreadable`); a
    /// Firefox a higher policy layer keeps from reading the user's policies is left too
    /// (`.browserPolicyBlocked`, `Adapters.firefoxPreflight`). The mode `.off` asks for nothing.
    ///
    /// Firefox's Preferences policy is one dictionary shared with whoever else sets one: the
    /// fix's entries are added to what is there, the rest kept, and the whole dictionary is the
    /// value written and recorded.
    public static func plan(_ facts: FixFacts.BrowserPolicies) -> Planned {
        var planned = Planned()
        func blocked(_ reason: FixBlockReason) {
            if !planned.blockers.contains(reason) { planned.blockers.append(reason) }
        }
        func readable(_ key: Key) -> FixValue? {
            guard let found = facts.values[key] else { return nil }
            switch found {
            case .absent, .plist: return found
            default: return nil
            }
        }
        func change(_ key: Key, from original: FixValue, to value: PlistValue) {
            guard original != .plist(value) else { return }
            planned.steps.append(FixStep(fix: .browserWebRTCPolicy, target: .browserPolicy(domain: key.domain, key: key.key),
                                         original: original, value: .plist(value)))
        }
        guard facts.mode != .off else { return planned }
        for browser in browsers where facts.installed.contains(browser) {
            let payload = Adapters.webrtcPayload(browser, facts.mode)
            switch browser {
            case .chrome:
                guard let value = payload[.preference(domain: chromeWebRTC.domain, key: chromeWebRTC.key, subkey: nil)] else { continue }
                guard let found = readable(chromeWebRTC) else { blocked(.unreadable); continue }
                change(chromeWebRTC, from: found, to: value)
            case .firefox:
                guard let layers = facts.firefoxLayers else { blocked(.unreadable); continue }
                guard Adapters.firefoxPreflight(layers) == .available else { blocked(.browserPolicyBlocked); continue }
                guard let switchFound = readable(firefoxSwitch), let preferencesFound = readable(firefoxPreferences) else {
                    blocked(.unreadable); continue
                }
                var entries: [String: PlistValue]
                switch preferencesFound {
                case .absent: entries = [:]
                case .plist(.dict(let found)): entries = found
                default: blocked(.unreadable); continue
                }
                var added = false
                for (target, value) in payload {
                    guard case .preference(let domain, let key, let subkey?) = target,
                          domain == firefoxPreferences.domain, key == firefoxPreferences.key else { continue }
                    entries[subkey] = value
                    added = true
                }
                guard added else { continue }
                change(firefoxSwitch, from: switchFound, to: .bool(true))
                change(firefoxPreferences, from: preferencesFound, to: .dict(entries))
            case .edge:
                continue
            }
        }
        return planned
    }

    /// What one step takes: `defaults` run as the console user (`sudo -H -u`, HOME the user's: the
    /// helper's own environment has none), since the keys live in that user's preferences and
    /// cfprefsd caches them per user. `nil` for an owner that is no
    /// plain account name (root, one that starts with a dash, an empty one) and for a key the fix
    /// does not write. The value goes as property list text (`PlistText`), which `defaults write`
    /// takes for a value. [需核实: an XML fragment as the value argument on all three macOS
    /// versions; the 0.4.6 spike wrote the same payloads through the agent's `CFPreferences`]
    public static func command(for step: FixStep, owner: String) -> FixCommand? {
        guard case .browserPolicy(let domain, let key) = step.target, knownKeys.contains(Key(domain: domain, key: key)),
              isAccountName(owner) else { return nil }
        let prefix = ["-H", "-u", owner, "/usr/bin/defaults"]
        switch step.value {
        case .absent:
            return .run(path: "/usr/bin/sudo", arguments: prefix + ["delete", domain, key])
        case .plist(let value):
            return .run(path: "/usr/bin/sudo", arguments: prefix + ["write", domain, key, PlistText.xml(value)])
        default:
            return nil
        }
    }

    /// A short account name as macOS makes them: a letter or underscore first, then letters,
    /// digits, underscores, dots and dashes; never root.
    static func isAccountName(_ name: String) -> Bool {
        guard name != "root", (1...255).contains(name.utf8.count), let first = name.unicodeScalars.first else { return false }
        func plain(_ scalar: Unicode.Scalar) -> Bool { scalar.isASCII && (scalar.properties.isAlphabetic || scalar == "_") }
        guard plain(first) else { return false }
        return name.unicodeScalars.allSatisfy { plain($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-" }
    }

    /// Firefox's Preferences policy taken back entry by entry (review of 0.4.6): it is one
    /// dictionary shared with whoever else sets one, so the fix owns only the entries it set
    /// (those of `ours`, or of an earlier value of its own, that differ from the original), as
    /// Adapters owns them. Somebody else's entry added or changed since is no reason to leave the
    /// fix's locked WebRTC entries in Firefox: the original and the value of the fix as
    /// `FixPlan.restore` takes them are worked out from what is there now. Each entry of the fix's
    /// that still holds its value goes back to the original's (or goes, where the original had
    /// none), the rest stays as found; with every entry of the fix's back as it was, the key is
    /// back (forgotten); with none of them holding the fix's value and one changed, it is the
    /// user's (`nil`: the recorded values, a conflict). `nil` too for any other key, and for a
    /// value found or recorded that is no dictionary.
    static func sharedEntries(_ entry: BrowserPolicyEntry, found: FixValue?) -> (original: FixValue, ours: FixValue)? {
        guard Key(domain: entry.domain, key: entry.key) == firefoxPreferences, case .plist(.dict(let now))? = found,
              case .dict(let ours) = entry.ours else { return nil }
        let base: [String: PlistValue]
        switch entry.original {
        case nil: base = [:]
        case .dict(let entries)?: base = entries
        default: return nil
        }
        let earlier = entry.earlierOurs.compactMap { value -> [String: PlistValue]? in
            if case .dict(let entries) = value { return entries } else { return nil }
        }
        let set = [ours] + earlier
        let owned = Set(set.flatMap { values in values.keys.filter { values[$0] != base[$0] } })
        let holding = owned.filter { name in
            guard let value = now[name], value != base[name] else { return false }
            return set.contains { $0[name] == value }
        }
        if !holding.isEmpty {
            var back = now
            for name in holding { back[name] = base[name] }
            let original: FixValue = entry.original == nil && back.isEmpty ? .absent : .plist(.dict(back))
            return (original, .plist(.dict(now)))
        }
        if owned.allSatisfy({ now[$0] == base[$0] }) { return (found ?? .absent, .plist(entry.ours)) }
        return nil
    }

    /// The browsers to restart for the steps to take effect (they read policies at launch), in
    /// the order of `browsers`.
    public static func restartNeeded(after steps: [FixStep]) -> [BundleID] {
        let domains = Set(steps.compactMap { step -> String? in
            if case .browserPolicy(let domain, _) = step.target { return domain }
            return nil
        })
        return browsers.filter { domains.contains($0.domain) }.map(\.bundleID)
    }
}

/// The record entry of one browser policy key (0.4.6, `HelperOriginals.browserPolicies`): the
/// value before the fix first changed it (`nil`: there was none), the value it sets now, the ones
/// it set before (a write that failed can leave one in place: still the fix's own), and when.
/// Read strictly: a domain or key the fix never writes makes the entry unreadable, and it is kept
/// as read instead (`HelperOriginals.browserPoliciesUnreadable`).
public struct BrowserPolicyEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var domain: String
    public var key: String
    public var original: PlistValue?
    public var ours: PlistValue
    public var earlierOurs: [PlistValue] = []
    public var at: Timestamp
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(domain: String, key: String, original: PlistValue?, ours: PlistValue, at: Timestamp) {
        self.domain = domain
        self.key = key
        self.original = original
        self.ours = ours
        self.at = at
    }

    /// Whether a value found is one the fix set: the one now, or an earlier one.
    public func holdsOurs(_ value: PlistValue) -> Bool { value == ours || earlierOurs.contains(value) }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case domain, key, original, ours, earlierOurs, at
    }

    private static let knownFields = Set(CodingKeys.allCases.map(\.rawValue))

    private struct Unreadable: Error {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        domain = try container.decode(String.self, forKey: .domain)
        key = try container.decode(String.self, forKey: .key)
        guard BrowserPolicy.knownKeys.contains(BrowserPolicy.Key(domain: domain, key: key)) else { throw Unreadable() }
        original = try container.decodeIfPresent(PlistValue.self, forKey: .original)
        ours = try container.decode(PlistValue.self, forKey: .ours)
        earlierOurs = try container.decodeIfPresent([PlistValue].self, forKey: .earlierOurs) ?? []
        at = try container.decode(Timestamp.self, forKey: .at)
        unknownFields = UnknownKeys.read(from: decoder, known: BrowserPolicyEntry.knownFields)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(domain, forKey: .domain)
        try container.encode(key, forKey: .key)
        try container.encodeIfPresent(original, forKey: .original)
        try container.encode(ours, forKey: .ours)
        if !earlierOurs.isEmpty { try container.encode(earlierOurs, forKey: .earlierOurs) }
        try container.encode(at, forKey: .at)
        try UnknownKeys.write(unknownFields, to: encoder, known: BrowserPolicyEntry.knownFields)
    }

    public var description: String { "browser policy entry (original \(original == nil ? "none" : "recorded"))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// A property list value as the XML text `defaults write` takes for a value: dictionary keys
/// sorted, so the same value is always the same text; strings escaped where XML needs it.
public enum PlistText {
    public static func xml(_ value: PlistValue) -> String {
        switch value {
        case .string(let text): return "<string>\(escaped(text))</string>"
        case .int(let number): return "<integer>\(number)</integer>"
        case .bool(let on): return on ? "<true/>" : "<false/>"
        case .double(let number): return "<real>\(number)</real>"
        case .array(let items): return "<array>" + items.map(xml).joined() + "</array>"
        case .dict(let entries):
            return "<dict>" + entries.keys.sorted().map { "<key>\(escaped($0))</key>" + xml(entries[$0]!) }.joined() + "</dict>"
        }
    }

    static func escaped(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(character)
            }
        }
        return out
    }
}
