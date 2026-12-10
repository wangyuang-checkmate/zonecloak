import Foundation

// "Mac's region follows the VPN" (0.4.5, `FixID.deviceRegionFollowsExit`): an opt-in fix of the
// helper's that needs System Integrity Protection off.
//
// Any app can read the region the Mac was made for: the I/O registry's "region-info" of
// IOPlatformExpertDevice ("CH/A"), which MobileGestalt and Apple's services go by. Nothing in user
// space can change it. ZoneCloak's own kernel extension (kext/ZoneCloakRegion, bundle identifier
// `DeviceRegion.bundleID`) attaches to that device, keeps the values it found, and changes them
// only when root asks it through its properties (`IORegistryEntrySetCFProperties`): "ZCRegion" and
// "ZCCountry" set them, "ZCRestore" puts back what it found; unloading it puts them back too.
//
// The helper, while the fix is wanted:
// 1. records the region read before anything and whether the kext was installed before
//    (`DeviceRegionEntry`, in `HelperOriginals.deviceRegion`, saved first);
// 2. copies the kext from the installed, root-owned app into /Library/Extensions and asks kmutil
//    to load it. The first load needs the user: Reduced Security with "allow user management of
//    kernel extensions" (Startup Security Utility), Allow in System Settings › Privacy & Security,
//    and a restart. What kmutil said is sorted into a `KextState` the window turns into steps;
//    the load is asked again at every start of the helper, when an administrator asks for the
//    fixes, and at most every `loadRetry` seconds while it waits;
// 3. once the kext is loaded, sets the region of the accepted exit's country (`target`), and
//    again whenever that country changes.
// Not wanted any more, protection off, `restore-all`: three-way, the values go back only while
// they are still the helper's (`decide`), and the kext is unloaded and removed unless it was
// there before.
//
// The region the Mac reports is the user's: no log line, description or mirror here shows one.

/// What the kext is, as far as the helper can tell. On the wire in `HelperStatus.regionKext`, a
/// field a 0.4.4 agent never receives (it is there only while the fix is wanted or on record, which
/// only a 0.4.5 agent can make it).
public enum KextState: String, Codable, CaseIterable, Sendable {
    /// The app has no kext: it was built with an SDK that had no Kernel.framework (`ci/package.sh`).
    case notBundled
    /// In the app, not in /Library/Extensions yet.
    case notInstalled
    /// In /Library/Extensions; not loaded, and kmutil has not been asked since the helper started.
    case installed
    /// kmutil: the user has not allowed it yet (System Settings › Privacy & Security).
    case needsApproval
    /// kmutil: allowed, and it loads after a restart.
    case needsRestart
    /// kmutil: the Mac's security policy allows no third-party kernel extension (Full Security, or
    /// user management of kernel extensions not allowed in Startup Security Utility).
    case policyForbids
    case loaded
    /// kmutil said something else: what it said is in the helper's log, by kind only.
    case failed

    /// The user has something to do before it can load.
    public var needsUser: Bool { self == .needsApproval || self == .needsRestart || self == .policyForbids }
}

/// What the region is set to for an exit country: the region code ("J/A") and the three-letter
/// country ("JPN"). `known` is false when the exit's country has no code in the table: the United
/// States' is used, and the window says so.
public struct DeviceRegionTarget: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var region: String
    public var country: String
    public var known: Bool

    public init(region: String, country: String, known: Bool) {
        self.region = region
        self.country = country
        self.known = known
    }

    public var description: String { known ? "the exit's region" : "the fallback region" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The record of the fix, in the helper's root-only record: the region-info read before the first
/// change, the region the helper set last, and whether the kext was in /Library/Extensions before
/// ZoneCloak put it there. Kept until everything is back.
public struct DeviceRegionEntry: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The region-info read before anything was changed ("CH/A"); `nil` when the Mac had none.
    public var original: String?
    /// What the helper set last; `nil` before the first set.
    public var ours: String?
    /// The kext was in /Library/Extensions before the helper installed it: it is left there.
    public var kextInstalledBefore: Bool
    public var at: Timestamp
    /// Fields a later version added, exactly as read.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(original: String?, ours: String? = nil, kextInstalledBefore: Bool, at: Timestamp) {
        self.original = original
        self.ours = ours
        self.kextInstalledBefore = kextInstalledBefore
        self.at = at
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case original, ours, kextInstalledBefore, at
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original = try container.decodeIfPresent(String.self, forKey: .original)
        ours = try container.decodeIfPresent(String.self, forKey: .ours)
        kextInstalledBefore = try container.decode(Bool.self, forKey: .kextInstalledBefore)
        at = try container.decode(Timestamp.self, forKey: .at)
        unknownFields = UnknownKeys.read(from: decoder, known: DeviceRegionEntry.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(original, forKey: .original)
        try container.encodeIfPresent(ours, forKey: .ours)
        try container.encode(kextInstalledBefore, forKey: .kextInstalledBefore)
        try container.encode(at, forKey: .at)
        try UnknownKeys.write(unknownFields, to: encoder, known: DeviceRegionEntry.knownKeys)
    }

    /// The helper's value is in place: `current` is what it set, and not the original (a region
    /// set to the Mac's own is nothing to put back).
    public func holdsOurs(_ current: String?) -> Bool {
        guard let ours = ours, let current = current else { return false }
        return DeviceRegion.normalized(current) == ours && ours != original.map(DeviceRegion.normalized)
    }

    public var description: String {
        "region record (" + (ours == nil ? "nothing set" : "set") + (kextInstalledBefore ? ", kext there before" : "") + ")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the helper read for one decision.
public struct DeviceRegionInput: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var now: Timestamp
    public var wanted: Bool
    public var protectionEnabled: Bool
    /// The installed app (root-owned) has the kext, and its signature verifies.
    public var bundled: Bool
    /// /Library/Extensions has it.
    public var installed: Bool
    /// It is loaded (its service is in the registry).
    public var loaded: Bool
    /// The region-info could be read (the platform device was found): `current` is what it holds.
    public var readable: Bool
    /// The region-info now; `nil` when the Mac has none.
    public var current: String?
    /// The country of the zone the helper accepted (two capital letters); `nil` when none is
    /// accepted or it names no country.
    public var exitCountry: String?
    public var entry: DeviceRegionEntry?
    /// The helper started under an update that is not confirmed yet (`HelperUpdate.onProbation`):
    /// nothing is installed, loaded, set or newly recorded; values go back and the kext comes out
    /// as before (`DeviceRegion.decide`).
    public var probation: Bool

    public init(now: Timestamp, wanted: Bool, protectionEnabled: Bool, bundled: Bool, installed: Bool, loaded: Bool, readable: Bool,
                current: String?, exitCountry: String?, entry: DeviceRegionEntry?, probation: Bool = false) {
        self.probation = probation
        self.now = now
        self.wanted = wanted
        self.protectionEnabled = protectionEnabled
        self.bundled = bundled
        self.installed = installed
        self.loaded = loaded
        self.readable = readable
        self.current = current
        self.exitCountry = exitCountry
        self.entry = entry
    }

    public var description: String {
        "region input (wanted \(wanted), protection \(protectionEnabled), bundled \(bundled), installed \(installed), loaded \(loaded), "
            + "readable \(readable), exit country \(exitCountry == nil ? "none" : "known"), "
            + (entry == nil ? "nothing on record" : "on record") + (probation ? ", on probation" : "") + ")"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One step of the fix, carried out by the helper in the order given; the first that fails ends
/// the pass, and the next look decides again.
public enum DeviceRegionStep: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Copy the kext from the app into /Library/Extensions (ditto, root:wheel, verified), then load.
    case install
    /// Ask kmutil to load it.
    case load
    /// Have the kext set this region and country.
    case set(DeviceRegionTarget)
    /// Have the kext put back the values it found.
    case restoreValues
    /// Unload it and remove the copy from /Library/Extensions.
    case remove
    /// Everything is back: the record entry goes.
    case forget

    public var description: String {
        switch self {
        case .install: return "install the kext"
        case .load: return "load the kext"
        case .set(let target): return "set \(target)"
        case .restoreValues: return "put the region back"
        case .remove: return "remove the kext"
        case .forget: return "forget the record"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What `DeviceRegion.decide` keeps between looks, in memory only.
public struct DeviceRegionMemory: Equatable, Sendable, CustomStringConvertible {
    /// What the last load said; `nil` before one was tried since the start.
    public var lastLoad: KextState?
    public var lastLoadAt: Timestamp?
    /// A load is asked for at once (the start, an administrator's word).
    public var loadDue = true
    /// Sets that did not read back, in a row.
    public var failures = 0

    public init() {}

    /// Takes in what kmutil said.
    public mutating func noteLoad(_ state: KextState, at now: Timestamp) {
        lastLoad = state
        lastLoadAt = now
        loadDue = false
    }

    /// Takes in whether a set read back as written.
    public mutating func noteSet(readBack: Bool) {
        failures = readBack ? 0 : failures + 1
    }

    public var description: String {
        "region memory (last load \(lastLoad?.rawValue ?? "none"), \(failures) failed sets)"
    }
}

/// The decision of one look.
public struct DeviceRegionPlan: Equatable, Sendable, CustomStringConvertible {
    public var steps: [DeviceRegionStep]
    /// The record entry to save before any step (`nil`: the record stays as it is).
    public var record: DeviceRegionEntry?
    /// Where the fix stands for the status; `nil` while it is not wanted (left out of the report).
    public var status: FixStatus?
    /// What the window is told of the kext; `nil` while the fix is neither wanted nor on record.
    public var kext: KextState?

    public init(steps: [DeviceRegionStep] = [], record: DeviceRegionEntry? = nil, status: FixStatus?, kext: KextState?) {
        self.steps = steps
        self.record = record
        self.status = status
        self.kext = kext
    }

    public var description: String {
        "region plan: " + (steps.isEmpty ? "nothing to do" : steps.map(\.description).joined(separator: ", "))
            + ", status \(status?.rawValue ?? "none"), kext \(kext?.rawValue ?? "none")" + (record == nil ? "" : ", record first")
    }
}

public enum DeviceRegion {
    public static let bundleID = "dev.lumen.region"
    /// The kext's class in the registry: the service the helper sets properties on.
    public static let serviceClass = "dev_lumen_region_ZoneCloakRegion"
    public static let kextName = "ZoneCloakRegion.kext"
    /// Where the helper installs it.
    public static let installedPath = "/Library/Extensions/" + kextName
    /// Where the app carries it (`ci/package.sh`).
    public static let bundledPath = HelperNames.appBundle + "/Contents/Library/Extensions/" + kextName
    /// The keys the kext takes (kext/ZoneCloakRegion/ZoneCloakRegion.cpp).
    public static let regionKey = "ZCRegion"
    public static let countryKey = "ZCCountry"
    public static let restoreKey = "ZCRestore"
    /// How long a load that waits for the user is left before kmutil is asked again.
    public static let loadRetry: Timestamp = 600
    public static let failuresBeforeCannot = 3
    /// Used for an exit country the table has no code for.
    public static let fallbackCountry = "US"

    // MARK: The table

    /// Apple's region codes (the suffix of a part number: "MK183LL/A") and the country each stands
    /// for. One country per code, so that the leak test reads back the country the fix set
    /// (`EnvironmentParse.country(ofRegionInfo:)` uses this table). The first five are certain;
    /// the others follow Apple's part numbers as published and are [unverified] on real Macs.
    public static let regionCountries: [String: String] = [
        "CH": "CN", "LL": "US", "J": "JP", "B": "GB", "ZP": "HK",
        // [unverified]
        "TA": "TW", "ZA": "SG", "KH": "KR", "X": "AU", "C": "CA", "D": "DE", "F": "FR", "T": "IT", "Y": "ES", "N": "NL",
        "HN": "IN", "TH": "TH", "RU": "RU", "BZ": "BR", "E": "MX", "PL": "PL", "TU": "TR", "AE": "AE", "KS": "SE", "DK": "DK",
    ]

    /// The three letters of each country of the table (ISO 3166-1 alpha-3), for "country-of-origin".
    static let alpha3: [String: String] = [
        "CN": "CHN", "US": "USA", "JP": "JPN", "GB": "GBR", "HK": "HKG", "TW": "TWN", "SG": "SGP", "KR": "KOR", "AU": "AUS",
        "CA": "CAN", "DE": "DEU", "FR": "FRA", "IT": "ITA", "ES": "ESP", "NL": "NLD", "IN": "IND", "TH": "THA", "RU": "RUS",
        "BR": "BRA", "MX": "MEX", "PL": "POL", "TR": "TUR", "AE": "ARE", "SE": "SWE", "DK": "DNK",
    ]

    /// The code of each country of the table ("JP" → "J/A").
    static let countryRegions: [String: String] = Dictionary(uniqueKeysWithValues: regionCountries.map { ($0.value, $0.key + "/A") })

    /// The region and country to set for the exit's country; the United States' for a country
    /// the table has no code for (`known` false). `nil` when `country` is not a country code.
    public static func target(forCountry country: String?) -> DeviceRegionTarget? {
        guard let code = FixPlan.countryCode(country) else { return nil }
        if let region = countryRegions[code], let three = alpha3[code] {
            return DeviceRegionTarget(region: region, country: three, known: true)
        }
        return DeviceRegionTarget(region: "LL/A", country: "USA", known: false)
    }

    /// The country a region-info names ("CH/A" → "CN"), through the table; `nil` for a code it
    /// does not know or a value of another form.
    public static func country(ofRegion raw: String) -> String? {
        let parts = normalized(raw).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return regionCountries[String(parts[0])]
    }

    /// As the registry may pad or case it: trimmed, capitals.
    public static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// What the kext takes as "ZCRegion": one to three capital letters, "/A".
    public static func isRegionCode(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 3, scalars.count <= 5, scalars.suffix(2).map(String.init).joined() == "/A" else { return false }
        return scalars.dropLast(2).allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    /// What the kext takes as "ZCCountry": three capital letters.
    public static func isCountryCode3(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        return scalars.count == 3 && scalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    /// region-info as the registry holds it: 32 bytes, the code and zeros.
    public static func regionBytes(_ code: String) -> [UInt8] {
        let bytes = Array(code.utf8.prefix(31))
        return bytes + [UInt8](repeating: 0, count: 32 - bytes.count)
    }

    /// The text of region-info as read: up to the first zero byte, trimmed; `nil` when empty.
    public static func regionText(_ bytes: [UInt8]) -> String? {
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: The exit's country

    /// zone.tab (/usr/share/zoneinfo/zone.tab): each line "CC<TAB>coordinates<TAB>Zone[<TAB>comment]",
    /// "#" for comments. The zone → country of each line; a malformed line is skipped.
    public static func zoneCountries(zoneTab text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3, let country = FixPlan.countryCode(String(fields[0])) else { continue }
            let zone = String(fields[2]).trimmingCharacters(in: .whitespaces)
            guard !zone.isEmpty, found[zone] == nil else { continue }
            found[zone] = country
        }
        return found
    }

    /// The country of the accepted zone: by its own line, else by a zone that is the same one
    /// (`ZoneCatalog.equivalent`, a link such as "Asia/Calcutta"). `nil` when none names it.
    public static func country(ofZone zone: ZoneID?, table: [String: String]) -> String? {
        guard let zone = zone else { return nil }
        if let country = table[zone] { return country }
        return table.keys.sorted().first { ZoneCatalog.equivalent($0, zone) }.flatMap { table[$0] }
    }

    // MARK: kmutil

    /// What `kmutil load -p <path>` came to, from its exit status and what it said
    /// [unverified: the messages' words are taken from what kmutil is known to say and are checked
    /// on the runners (ci/z3.sh records them); a message these words do not cover is `failed`].
    /// A restart is looked for first (an allowed kext that waits for one is also "approved"), then
    /// the security policy, then the approval.
    public static func loadOutcome(status: Int32, output: String) -> KextState {
        if status == 0 { return .loaded }
        let said = output.lowercased()
        let restart = ["reboot", "restart"]
        let policy = ["security policy", "reduced security", "kext loading is disabled", "not allowed to load third party",
                      "third-party kernel extensions are not allowed", "user management of kernel extensions", "system policy does not allow",
                      "secure boot"]
        let approval = ["not approved", "approve", "approval", "privacy & security", "security & privacy"]
        if restart.contains(where: said.contains) { return .needsRestart }
        if policy.contains(where: said.contains) { return .policyForbids }
        if approval.contains(where: said.contains) { return .needsApproval }
        if said.contains("already loaded") { return .loaded }
        return .failed
    }

    /// Whether `kmutil showloaded --bundle-identifier dev.lumen.region` lists it: a line that names
    /// the identifier (the header names none).
    public static func showsLoaded(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains { $0 == Substring(bundleID) }
        }
    }

    // MARK: The decision

    /// One look: what to do, what to record first, and where the fix stands.
    public static func decide(_ input: DeviceRegionInput, memory: DeviceRegionMemory) -> DeviceRegionPlan {
        guard input.wanted else { return takeBack(input) }
        let plan = decideWanted(input, memory: memory)
        guard input.probation else { return plan }
        // An update's probation (review PROBATION-1): the helper makes no change of its own. Were
        // the update rolled back, the older helper would not know a kext it installed or a region
        // it set. What gives back (the values while protection is off) still runs; the plan's
        // status stays as decided (pending until the look after probation does the rest).
        var held = plan
        held.steps = plan.steps.filter { $0 == .restoreValues }
        held.record = nil
        return held
    }

    /// `decide` for a fix that is wanted, probation aside.
    static func decideWanted(_ input: DeviceRegionInput, memory: DeviceRegionMemory) -> DeviceRegionPlan {
        // Wanted. Without the kext in the app and none installed, there is nothing it could do.
        guard input.installed || input.bundled else {
            return DeviceRegionPlan(steps: [], status: .cannotOnThisMac, kext: .notBundled)
        }
        // Record before anything is changed: the region as it is now, and whether the kext was
        // there before. Not without a reading: a value not read is no original.
        guard input.readable else {
            return DeviceRegionPlan(status: .pending, kext: knownState(input, memory))
        }
        var record: DeviceRegionEntry? = nil
        var entry = input.entry
        if entry == nil {
            entry = DeviceRegionEntry(original: input.current.map(normalized), kextInstalledBefore: input.installed, at: input.now)
            record = entry
        }
        guard input.installed else {
            return DeviceRegionPlan(steps: [.install], record: record, status: .pending, kext: .notInstalled)
        }
        guard input.loaded else {
            let state = memory.lastLoad ?? .installed
            let due = memory.loadDue || memory.lastLoadAt.map { input.now - $0 >= loadRetry || input.now < $0 } ?? true
            let status: FixStatus = state == .policyForbids ? .cannotOnThisMac : .pending
            return DeviceRegionPlan(steps: due ? [.load] : [], record: record, status: status, kext: state == .loaded ? .installed : state)
        }
        // Loaded. Protection off: the values go back (three-way), the kext stays.
        guard input.protectionEnabled else {
            let steps: [DeviceRegionStep] = entry?.holdsOurs(input.current) == true ? [.restoreValues] : []
            return DeviceRegionPlan(steps: steps, record: record, status: .pending, kext: .loaded)
        }
        guard let target = target(forCountry: input.exitCountry) else {
            // No exit accepted: what is set stays until there is one.
            let status: FixStatus = entry?.holdsOurs(input.current) == true ? .applied : .pending
            return DeviceRegionPlan(steps: [], record: record, status: status, kext: .loaded)
        }
        if input.current.map(normalized) == target.region {
            return DeviceRegionPlan(steps: [], record: record, status: .applied, kext: .loaded)
        }
        if memory.failures >= failuresBeforeCannot {
            return DeviceRegionPlan(steps: [], record: record, status: .cannotOnThisMac, kext: .loaded)
        }
        var updated = entry ?? DeviceRegionEntry(original: input.current.map(normalized), kextInstalledBefore: true, at: input.now)
        updated.ours = target.region
        return DeviceRegionPlan(steps: [.set(target)], record: updated, status: .pending, kext: .loaded)
    }

    /// Not wanted (turned off, `restore-all`): the values back while they are the helper's, the kext
    /// out unless it was there before, then the record goes. A value somebody else set is theirs:
    /// left as it is (the kext's own stop leaves it too), and the record goes once the kext is out.
    static func takeBack(_ input: DeviceRegionInput) -> DeviceRegionPlan {
        guard let entry = input.entry else { return DeviceRegionPlan(status: nil, kext: nil) }
        var steps: [DeviceRegionStep] = []
        if input.loaded, input.readable, entry.holdsOurs(input.current) { steps.append(.restoreValues) }
        if input.installed || input.loaded, !entry.kextInstalledBefore { steps.append(.remove) }
        // Unreadable while loaded: the values cannot be told, so nothing is forgotten.
        if steps.isEmpty && (input.readable || !input.loaded) { steps.append(.forget) }
        let state: KextState = input.loaded ? .loaded : (input.installed ? .installed : .notInstalled)
        return DeviceRegionPlan(steps: steps, status: nil, kext: state)
    }

    /// The kext as known without a reading of the region.
    static func knownState(_ input: DeviceRegionInput, _ memory: DeviceRegionMemory) -> KextState {
        if input.loaded { return .loaded }
        if !input.installed { return input.bundled ? .notInstalled : .notBundled }
        return memory.lastLoad == .loaded ? .installed : memory.lastLoad ?? .installed
    }

    /// Whether the record has a value of the helper's still in place, or the kext installed by it:
    /// something a restore has to do.
    public static func notBack(_ input: DeviceRegionInput) -> Bool {
        guard let entry = input.entry else { return false }
        return (input.loaded && (!input.readable || entry.holdsOurs(input.current))) || ((input.installed || input.loaded) && !entry.kextInstalledBefore)
    }
}
