import Foundation

// Browser hardening (optional, off by default): the user-level policy keys the tool wants in each
// browser's preference domain.
//
// Everything here is a pure function of the user's choices, the experiment gates and what the
// caller read from the machine. The result is the desired outside state for `Manifest.plan`,
// which journals every write and restores exactly; nothing in this file writes anything itself.
//
// The payloads are fixed. Whether a key takes effect in a given browser version is not decided
// here: experiments S8 (Chrome, Edge) and S9 (Firefox) measure that, and their verdicts arrive
// as `PolicyGates`.

// MARK: - What the user chooses

/// What the tool asks a browser to do about WebRTC. The modes are named after the network setup
/// they are meant for; what the keys achieve in a given browser is measured, not assumed.
public enum WebRTCMode: String, Codable, CaseIterable, Sendable {
    /// No WebRTC key is written.
    case off
    /// For a system proxy, where UDP would bypass the proxy and show the real address. Some calls
    /// fail or degrade in this mode.
    case strict
    /// For a TUN device or a system-wide VPN: UDP is allowed again.
    case tun
}

/// The user's choice for one browser. An entry in the configuration means hardening is on for
/// that browser, and the default values are what switching it on gives.
public struct HardeningOptions: Equatable, Codable, Sendable {
    public var webrtc: WebRTCMode
    /// Off unless asked for: blocking contradicts an extension that spoofs the location.
    public var blockGeolocation: Bool

    public init(webrtc: WebRTCMode = .strict, blockGeolocation: Bool = false) {
        self.webrtc = webrtc
        self.blockGeolocation = blockGeolocation
    }

    // A file written by an older version lacks fields added later; they get the default instead of failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        webrtc = try container.decodeIfPresent(WebRTCMode.self, forKey: .webrtc) ?? .strict
        blockGeolocation = try container.decodeIfPresent(Bool.self, forKey: .blockGeolocation) ?? false
    }
}

// MARK: - Browsers and keys

/// The browsers the tool has policy keys for. Every other app gets nothing written.
public enum HardenedBrowser: String, CaseIterable, Sendable {
    case chrome
    case edge
    case firefox

    public var bundleID: BundleID {
        switch self {
        case .chrome: return "com.google.Chrome"
        case .edge: return "com.microsoft.edgemac"
        case .firefox: return "org.mozilla.firefox"
        }
    }

    /// The preference domain the policies go into. It is not always the bundle identifier.
    /// Edge's domain and key name come from second-hand sources; experiment S8 confirms them or
    /// takes Edge out.
    public var domain: String {
        switch self {
        case .chrome: return "com.google.Chrome"
        case .edge: return "com.microsoft.Edge"
        case .firefox: return "org.mozilla.firefox"
        }
    }

    /// Exact match only. Nothing is known here about the domains that other release channels or
    /// other Chromium browsers read, so they count as apps without keys.
    public init?(bundleID: BundleID) {
        guard let match = HardenedBrowser.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = match
    }
}

/// What a key is for. The settings page offers a feature only while a key for it may be written.
public enum HardeningFeature: String, CaseIterable, Sendable {
    case webrtc
    case geolocation
}

/// One key, or one entry of a dictionary-valued key, that the tool may write. Each can be switched
/// off on its own; the raw value is its name in experiment results.
public enum PolicyKey: String, CaseIterable, Sendable {
    case chromeWebRTC
    case chromeGeolocation
    case edgeWebRTC
    case edgeGeolocation
    case firefoxDefaultAddressOnly
    case firefoxNoHost
    case firefoxProxyOnly
    case firefoxGeolocation

    public var browser: HardenedBrowser {
        switch self {
        case .chromeWebRTC, .chromeGeolocation: return .chrome
        case .edgeWebRTC, .edgeGeolocation: return .edge
        case .firefoxDefaultAddressOnly, .firefoxNoHost, .firefoxProxyOnly, .firefoxGeolocation: return .firefox
        }
    }

    public var feature: HardeningFeature {
        switch self {
        case .chromeWebRTC, .edgeWebRTC, .firefoxDefaultAddressOnly, .firefoxNoHost, .firefoxProxyOnly: return .webrtc
        case .chromeGeolocation, .edgeGeolocation, .firefoxGeolocation: return .geolocation
        }
    }

    /// Where the key lives. Firefox's two dictionary-valued policies are shared with whoever else
    /// sets policies, so the tool owns single entries of them, never the dictionary.
    public var target: OwnedTarget {
        func plain(_ key: String) -> OwnedTarget { .preference(domain: browser.domain, key: key, subkey: nil) }
        func entry(_ key: String, _ subkey: String) -> OwnedTarget { .preference(domain: browser.domain, key: key, subkey: subkey) }
        switch self {
        case .chromeWebRTC: return plain("WebRtcIPHandling")
        case .edgeWebRTC: return plain("WebRtcLocalhostIpHandling")
        case .chromeGeolocation, .edgeGeolocation: return plain("DefaultGeolocationSetting")
        case .firefoxDefaultAddressOnly: return entry(Adapters.firefoxPreferences, "media.peerconnection.ice.default_address_only")
        case .firefoxNoHost: return entry(Adapters.firefoxPreferences, "media.peerconnection.ice.no_host")
        case .firefoxProxyOnly: return entry(Adapters.firefoxPreferences, "media.peerconnection.ice.proxy_only_if_behind_proxy")
        case .firefoxGeolocation: return entry(Adapters.firefoxPermissions, "Location")
        }
    }

    /// The value these options ask for, or `nil` when they ask for nothing here. "Nothing" is
    /// never spelled as a neutral value: a key the tool does not want is a key it does not hold.
    func value(for options: HardeningOptions) -> PlistValue? {
        let locked = PlistValue.dict(["Value": .bool(true), "Status": .string("locked")])
        switch self {
        case .chromeWebRTC, .edgeWebRTC:
            switch options.webrtc {
            case .off: return nil
            case .strict: return .string("disable_non_proxied_udp")
            case .tun: return .string("default_public_interface_only")
            }
        case .chromeGeolocation, .edgeGeolocation:
            return options.blockGeolocation ? .int(2) : nil
        case .firefoxDefaultAddressOnly, .firefoxNoHost:
            return options.webrtc == .off ? nil : locked
        case .firefoxProxyOnly:
            return options.webrtc == .strict ? locked : nil
        case .firefoxGeolocation:
            return options.blockGeolocation ? .dict(["BlockNewRequests": .bool(true), "Locked": .bool(true)]) : nil
        }
    }
}

/// Per-key enable flags, set from experiment results. A key that failed its experiment is switched
/// off here and is then neither written nor offered; a key written earlier is taken back by the
/// next reconciliation. Every key is on until it is switched off.
public struct PolicyGates: Equatable, Codable, Sendable {
    /// The keys that must not be written.
    public var off: Set<PolicyKey>

    public init(off: Set<PolicyKey> = []) {
        self.off = off
    }

    public func allows(_ key: PolicyKey) -> Bool {
        !off.contains(key)
    }

    private enum CodingKeys: String, CodingKey {
        case off
    }

    // Stored as a sorted list of names so that the file is stable. A name this version does not
    // know is skipped, so results recorded for a newer version still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = try container.decodeIfPresent([String].self, forKey: .off) ?? []
        off = Set(names.compactMap(PolicyKey.init(rawValue:)))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(off.map(\.rawValue).sorted(), forKey: .off)
    }
}

// MARK: - Firefox pre-flight

/// The policy layers Firefox ranks above the user level, where the tool writes.
public enum PolicyLayer: String, CaseIterable, Sendable {
    case managed
    case system
}

/// What the caller found in those layers, read right before planning. Only the keys named in
/// `Adapters.firefoxLayerKeys` matter; a key that is not set is left out, never given a neutral value.
public struct FirefoxPolicyLayers: Equatable, Sendable {
    public var system: [String: PlistValue]
    public var managed: [String: PlistValue]

    public init(system: [String: PlistValue] = [:], managed: [String: PlistValue] = [:]) {
        self.system = system
        self.managed = managed
    }

    /// Collects exactly the keys the pre-flight looks at, through whatever reads one key of one
    /// layer of a preference domain.
    public init(read: (_ layer: PolicyLayer, _ domain: String, _ key: String) -> PlistValue?) {
        func found(_ layer: PolicyLayer) -> [String: PlistValue] {
            var out: [String: PlistValue] = [:]
            for key in Adapters.firefoxLayerKeys {
                out[key] = read(layer, HardenedBrowser.firefox.domain, key)
            }
            return out
        }
        self.init(system: found(.system), managed: found(.managed))
    }
}

/// Why the user-level Firefox policies of the tool would not be read on this Mac.
public enum FirefoxBlock: Equatable, Sendable {
    /// A higher layer has a policy of this name. Firefox then discards the whole user-level
    /// policy of that name, not just the entries that collide.
    case policyTaken(policy: String, layer: PolicyLayer)
    /// DisableMacOSUserPolicies is set at this layer (to anything but a plain `false`).
    case userPoliciesDisabled(layer: PolicyLayer)
    /// EnterprisePoliciesEnabled is set at system level and is not `true`. A system-level `false`
    /// overrides the user-level switch; any other value is not understood here and counts the same.
    case policiesDisabledBySystem
}

/// The verdict of the pre-flight: whether the tool may write user-level Firefox policies at all.
public enum FirefoxPreflight: Equatable, Sendable {
    case available
    /// Nothing is written for Firefox. Carries the first of the reasons found.
    case unavailable(FirefoxBlock)
}

// MARK: - Input and results

/// Everything the adapters decide from.
public struct HardeningInput: Equatable, Sendable {
    /// The user's choice per app. An app without an entry is not hardened.
    public var options: [BundleID: HardeningOptions]
    /// Which keys the experiments have switched off.
    public var gates: PolicyGates
    /// What the Firefox policy layers above the user level hold at this moment.
    public var firefoxLayers: FirefoxPolicyLayers

    // No defaults on purpose: leaving out the gates or the pre-flight must not read as "all clear".
    public init(options: [BundleID: HardeningOptions], gates: PolicyGates, firefoxLayers: FirefoxPolicyLayers) {
        self.options = options
        self.gates = gates
        self.firefoxLayers = firefoxLayers
    }
}

/// Whether the tool can do anything about an app beyond its time zone, and if not, why not.
public enum HardeningSupport: Equatable, Sendable {
    /// The tool has keys for this browser and may write them on this Mac.
    case full
    case none(Reason)

    public enum Reason: Equatable, Sendable {
        /// Safari, other Chromium browsers, Electron and native apps: there is no key to write.
        /// The time zone is handled as for any app; WebRTC is out of reach.
        case notControllable
        /// Every key of this browser is switched off by experiment results.
        case withheld
        /// Firefox on this Mac: a policy layer above the user level stands in the way.
        case blocked(FirefoxBlock)
    }
}

/// What the wanted WebRTC keys of one browser amount to. With a key switched off this can fall
/// short of what was chosen, and the display has to say what is asked for, not what was meant.
public enum WebRTCCoverage: Equatable, Sendable {
    /// Exactly the payload of this mode; for `.off`, no WebRTC key at all.
    case whole(WebRTCMode)
    /// Some keys of the chosen mode, and what is left is not a mode of its own.
    case partial
}

/// What the settings page and the self-check report say about one app.
public struct HardeningStatus: Equatable, Sendable {
    public var bundleID: BundleID
    public var support: HardeningSupport
    /// The features that can be switched on for this app right now.
    public var offers: Set<HardeningFeature>
    /// The user's choice, or `nil` while hardening is off for this app.
    public var options: HardeningOptions?
    /// What the wanted WebRTC keys amount to, which is not always what was chosen.
    public var webrtc: WebRTCCoverage
    /// Whether the key that blocks geolocation requests is wanted.
    public var blocksGeolocation: Bool
    /// The targets the tool wants to hold for this app, in the order they are listed.
    public var wanted: [OwnedTarget]

    public init(bundleID: BundleID, support: HardeningSupport, offers: Set<HardeningFeature> = [],
                options: HardeningOptions? = nil, webrtc: WebRTCCoverage = .whole(.off), blocksGeolocation: Bool = false,
                wanted: [OwnedTarget] = []) {
        self.bundleID = bundleID
        self.support = support
        self.offers = offers
        self.options = options
        self.webrtc = webrtc
        self.blocksGeolocation = blocksGeolocation
        self.wanted = wanted
    }

    /// The wanted keys by name, as they appear in reports.
    public var keys: [String] { wanted.map(\.displayName) }
}

/// One target the tool may have written, with every value it may have put there.
public struct KnownWrite: Equatable, Sendable {
    public var target: OwnedTarget
    public var values: [PlistValue]
    /// `true` for a value that anybody who uses the same mechanism sets too, and that their
    /// settings then depend on. Finding it does not show that the tool wrote it, and deleting it
    /// switches off more than the tool's own keys.
    public var sharedSwitch: Bool

    public init(target: OwnedTarget, values: [PlistValue], sharedSwitch: Bool = false) {
        self.target = target
        self.values = values
        self.sharedSwitch = sharedSwitch
    }
}

// MARK: - The adapters

/// From choices to keys, one fixed payload per browser. Chrome and Edge take plain keys; Firefox
/// takes entries of two dictionary-valued policies behind one switch; every other app takes nothing.
public enum Adapters {

    // The names Firefox's policies go by. The pre-flight and the targets must agree on them.
    static let firefoxPreferences = "Preferences"
    static let firefoxPermissions = "Permissions"
    static let firefoxEnabledKey = "EnterprisePoliciesEnabled"
    static let firefoxDisableUserKey = "DisableMacOSUserPolicies"

    /// Firefox reads no policy at all unless this is `true`, so it is wanted together with any
    /// other Firefox key and with none of them alone.
    public static let firefoxSwitch = OwnedTarget.preference(domain: HardenedBrowser.firefox.domain, key: firefoxEnabledKey, subkey: nil)

    /// The top-level keys the caller reads from each higher Firefox policy layer for the pre-flight.
    public static let firefoxLayerKeys = [firefoxDisableUserKey, firefoxEnabledKey, firefoxPermissions, firefoxPreferences]

    // MARK: Desired state

    /// The outside state the tool wants for these choices: the union over every hardened browser.
    /// A browser that is switched off, gated off or blocked contributes nothing, and
    /// `Manifest.plan` then restores whatever the tool had written for it.
    public static func desired(for input: HardeningInput) -> [OwnedTarget: PlistValue] {
        var out: [OwnedTarget: PlistValue] = [:]
        for browser in HardenedBrowser.allCases {
            for write in writes(for: browser, input) {
                out[write.target] = write.value
            }
        }
        return out
    }

    /// Target and value of everything wanted for one browser, in the order it is listed.
    static func writes(for browser: HardenedBrowser, _ input: HardeningInput) -> [(target: OwnedTarget, value: PlistValue)] {
        guard let options = input.options[browser.bundleID] else { return [] }
        if browser == .firefox, firefoxPreflight(input.firefoxLayers) != .available { return [] }
        var out: [(target: OwnedTarget, value: PlistValue)] = []
        for key in PolicyKey.allCases where key.browser == browser && input.gates.allows(key) {
            if let value = key.value(for: options) { out.append((key.target, value)) }
        }
        if browser == .firefox, !out.isEmpty { out.insert((firefoxSwitch, .bool(true)), at: 0) }
        return out
    }

    // MARK: Firefox pre-flight

    /// Every reason why Firefox would not read the tool's user-level policies, the most general first.
    ///
    /// The two switches are only taken as permitting when they are absent or the plain boolean
    /// that permits: a value of another type cannot be read for certain here, and uncertainty
    /// must not count as permission to write.
    public static func firefoxBlocks(_ layers: FirefoxPolicyLayers) -> [FirefoxBlock] {
        let found: [(layer: PolicyLayer, values: [String: PlistValue])] = [(.managed, layers.managed), (.system, layers.system)]
        var blocks: [FirefoxBlock] = []
        for (layer, values) in found {
            if let value = values[firefoxDisableUserKey], value != .bool(false) {
                blocks.append(.userPoliciesDisabled(layer: layer))
            }
        }
        if let value = layers.system[firefoxEnabledKey], value != .bool(true) {
            blocks.append(.policiesDisabledBySystem)
        }
        for (layer, values) in found {
            for policy in [firefoxPreferences, firefoxPermissions] where values[policy] != nil {
                blocks.append(.policyTaken(policy: policy, layer: layer))
            }
        }
        return blocks
    }

    /// Whether writing user-level Firefox policies makes sense on this Mac. One blocked policy
    /// name is enough to leave Firefox alone entirely.
    public static func firefoxPreflight(_ layers: FirefoxPolicyLayers) -> FirefoxPreflight {
        firefoxBlocks(layers).first.map { .unavailable($0) } ?? .available
    }

    // MARK: Uninstall fallback

    /// Everything any version of the tool may have written, for the uninstall path that has to
    /// work without the manifest: a value found outside may be deleted only if it is listed here.
    ///
    /// Written out rather than derived from `PolicyKey`, and append-only: a value an earlier
    /// release wrote stays in this list after the payload changes, or its keys would be left behind.
    public static let everWritten: [KnownWrite] = {
        let modes: [PlistValue] = [.string("disable_non_proxied_udp"), .string("default_public_interface_only")]
        let locked: [PlistValue] = [.dict(["Value": .bool(true), "Status": .string("locked")])]
        func known(_ domain: String, _ key: String, entry: String? = nil, _ values: [PlistValue]) -> KnownWrite {
            KnownWrite(target: .preference(domain: domain, key: key, subkey: entry), values: values)
        }
        return [
            known("com.google.Chrome", "WebRtcIPHandling", modes),
            known("com.google.Chrome", "DefaultGeolocationSetting", [.int(2)]),
            known("com.microsoft.Edge", "WebRtcLocalhostIpHandling", modes),
            known("com.microsoft.Edge", "DefaultGeolocationSetting", [.int(2)]),
            KnownWrite(target: .preference(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled", subkey: nil),
                       values: [.bool(true)], sharedSwitch: true),
            known("org.mozilla.firefox", "Preferences", entry: "media.peerconnection.ice.default_address_only", locked),
            known("org.mozilla.firefox", "Preferences", entry: "media.peerconnection.ice.no_host", locked),
            known("org.mozilla.firefox", "Preferences", entry: "media.peerconnection.ice.proxy_only_if_behind_proxy", locked),
            known("org.mozilla.firefox", "Permissions", entry: "Location", [.dict(["BlockNewRequests": .bool(true), "Locked": .bool(true)])]),
        ]
    }()

    /// Whether the tool may ever hold this target. A preference found in the manifest that is not
    /// one of these was not journalled by this code and must not be acted on.
    public static func mayHold(_ target: OwnedTarget) -> Bool {
        everWritten.contains { $0.target == target }
    }

    /// Whether a value found at a target is one the tool may have written there. Without the
    /// manifest that is all that can be known about who wrote it.
    public static func mayBeOurs(_ target: OwnedTarget, _ value: PlistValue) -> Bool {
        everWritten.contains { $0.target == target && $0.values.contains(value) }
    }

    // MARK: Display

    /// What there is to say about one app: for the three browsers what is offered, chosen and
    /// wanted, for every other app that it is out of reach.
    public static func status(of bundleID: BundleID, _ input: HardeningInput) -> HardeningStatus {
        let options = input.options[bundleID]
        guard let browser = HardenedBrowser(bundleID: bundleID) else {
            return HardeningStatus(bundleID: bundleID, support: .none(.notControllable), options: options)
        }
        let offers = Set(PolicyKey.allCases.filter { $0.browser == browser && input.gates.allows($0) }.map(\.feature))
        if offers.isEmpty {
            return HardeningStatus(bundleID: bundleID, support: .none(.withheld), options: options)
        }
        if browser == .firefox, case .unavailable(let block) = firefoxPreflight(input.firefoxLayers) {
            return HardeningStatus(bundleID: bundleID, support: .none(.blocked(block)), options: options)
        }
        let wanted = writes(for: browser, input).map(\.target)
        let blocks = PolicyKey.allCases.contains { $0.browser == browser && $0.feature == .geolocation && wanted.contains($0.target) }
        return HardeningStatus(bundleID: bundleID, support: .full, offers: offers, options: options,
                               webrtc: coverage(browser, options, input.gates), blocksGeolocation: blocks, wanted: wanted)
    }

    /// The WebRTC keys of a browser for one mode, with their values. Without gates this is the
    /// mode as designed; with them, what is left of it.
    static func webrtcPayload(_ browser: HardenedBrowser, _ mode: WebRTCMode, gates: PolicyGates? = nil) -> [OwnedTarget: PlistValue] {
        var out: [OwnedTarget: PlistValue] = [:]
        for key in PolicyKey.allCases where key.browser == browser && key.feature == .webrtc && gates?.allows(key) != false {
            out[key.target] = key.value(for: HardeningOptions(webrtc: mode))
        }
        return out
    }

    /// Names a mode only when exactly its payload, keys and values, is wanted.
    static func coverage(_ browser: HardenedBrowser, _ options: HardeningOptions?, _ gates: PolicyGates) -> WebRTCCoverage {
        let left = webrtcPayload(browser, options?.webrtc ?? .off, gates: gates)
        for mode in WebRTCMode.allCases where webrtcPayload(browser, mode) == left {
            return .whole(mode)
        }
        return .partial
    }

    /// The support level in words, with its reason.
    public static func supportText(_ support: HardeningSupport, _ language: Language) -> String {
        switch support {
        case .full: return Strings.text(.hardeningSupported, language)
        case .none(.notControllable): return Strings.text(.hardeningNotControllable, language)
        case .none(.withheld): return Strings.text(.hardeningWithheld, language)
        case .none(.blocked(let block)):
            return Strings.text(.hardeningUnavailable, language, ["reason": blockText(block, language)])
        }
    }

    static func blockText(_ block: FirefoxBlock, _ language: Language) -> String {
        func name(_ layer: PolicyLayer) -> String {
            Strings.text(layer == .system ? .policyLayerSystem : .policyLayerManaged, language)
        }
        switch block {
        case .policyTaken(let policy, let layer):
            return Strings.text(.firefoxPolicyTaken, language, ["layer": name(layer), "policy": policy])
        case .userPoliciesDisabled(let layer):
            return Strings.text(.firefoxUserPoliciesDisabled, language, ["layer": name(layer)])
        case .policiesDisabledBySystem:
            return Strings.text(.firefoxPoliciesDisabled, language)
        }
    }

    /// What is asked of an app, in a few words: why nothing can be done, "off", or the features in use.
    /// It describes the keys the tool wants, not what the browser was measured to do with them.
    public static func stateText(_ status: HardeningStatus, _ language: Language) -> String {
        guard status.support == .full else { return supportText(status.support, language) }
        var parts: [String] = []
        switch status.webrtc {
        case .whole(.off): break
        case .whole(.strict): parts.append(Strings.text(.hardeningWebRTCStrict, language))
        case .whole(.tun): parts.append(Strings.text(.hardeningWebRTCTun, language))
        case .partial: parts.append(Strings.text(.hardeningWebRTCPartial, language))
        }
        if status.blocksGeolocation {
            parts.append(Strings.text(.hardeningBlockLocation, language))
        }
        return parts.isEmpty ? Strings.text(.hardeningOff, language) : parts.joined(separator: " · ")
    }

    /// One line per app, in the form the status menu uses for its rows.
    public static func describe(_ status: HardeningStatus, name: String, language: Language) -> String {
        "\(name)    \(stateText(status, language))"
    }

    // MARK: Restart

    /// The browser whose policies a target belongs to, if any.
    public static func browser(owning target: OwnedTarget) -> HardenedBrowser? {
        guard case .preference(let domain, _, _) = target else { return nil }
        return HardenedBrowser.allCases.first { $0.domain == domain }
    }

    /// The apps that have to be restarted before these operations take effect. All three
    /// browsers read their policies when they start, so every write and every restore counts.
    public static func restartNeeded(after ops: [ManifestOp]) -> [BundleID] {
        let touched = ops.compactMap { browser(owning: $0.target) }
        return HardenedBrowser.allCases.filter(touched.contains).map(\.bundleID)
    }

    /// The sentence that tells the user so, or `nil` when no app needs a restart.
    public static func restartNotice(apps: [String], language: Language) -> String? {
        apps.isEmpty ? nil : Strings.text(.hardeningRestart, language, ["apps": apps.joined(separator: ", ")])
    }
}
