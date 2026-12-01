import Foundation

// What the root helper reads from the system's own tools, turned into facts (0.3.0, spec v2 §3).
// The helper runs each tool with an argument array and a timeout; everything that can be decided
// about the output is decided here, where tests can feed it what the tools printed on the runners.
// A shape that is not recognised gives "not known", never a guess: a setting that cannot be read is
// not changed (FixPlan), and a zone that cannot be read is not taken for any zone.

// MARK: - The zone link

public enum ZoneLinkText {
    /// Where the link must point: a link into /usr/share/zoneinfo makes Foundation report GMT
    /// (E3-D), so the system's own copy is the only valid target.
    public static let directory = "/var/db/timezone/zoneinfo/"

    /// The link text for a zone name ("Asia/Tokyo", or "GMT"/"UTC").
    public static func text(for name: String) -> String { directory + name }

    /// The zone a link text names: what follows "/zoneinfo/", as everywhere else the system zone
    /// is read. `nil` for any other form, and for an empty name.
    public static func zone(of text: String?) -> ZoneID? {
        guard let text = text, let range = text.range(of: "/zoneinfo/") else { return nil }
        let name = String(text[range.upperBound...])
        return name.isEmpty ? nil : name
    }

    /// Whether a link already holds this zone, under whichever of its names: the helper never
    /// writes such a link again (each write gives it a new change time any app can read).
    public static func holds(_ text: String?, zone: ZoneID) -> Bool {
        guard let name = self.zone(of: text), ZoneCatalog.isPassable(name), ZoneCatalog.isPassable(zone) else { return false }
        return ZoneCatalog.equivalent(name, zone)
    }
}

// MARK: - systemsetup

public enum SystemsetupParse {
    /// The names `systemsetup -listtimezones` prints (as root): a "Time Zones:" line, then one name
    /// per line, indented (measured on macOS 26 and 27: 443 names, Asia/Calcutta but not
    /// Asia/Kolkata, and GMT). `nil` when the header is missing: run without root it prints only
    /// "You need administrator access to run this tool... exiting!".
    public static func listedZones(_ output: String) -> [String]? {
        var lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let header = lines.firstIndex(of: "Time Zones:") else { return nil }
        lines.removeFirst(header + 1)
        let names = lines.filter { line in
            !line.isEmpty && line.utf8.count <= 64 && !line.contains(" ")
                && line.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
        }
        return names.isEmpty ? nil : names
    }

    /// The name to hand `systemsetup -settimezone` for a zone: the zone under the name the tool
    /// lists (Asia/Kolkata is set as Asia/Calcutta). `nil` when the tool lists none of its names:
    /// then only the direct link can set it.
    public static func listedName(for zone: ZoneID, listed: [String]) -> String? {
        ZoneCatalog(names: listed).canonicalize(zone)
    }

    /// Whether `systemsetup -settimezone` says it set the zone: exit 0 and "Set TimeZone: ..." on
    /// its output (measured; it also prints an unrelated "### Error:-99" line on stderr when it
    /// succeeds, and "<name> is not a valid timezone" with exit 1 when it does not).
    public static func setSucceeded(status: Int32, output: String) -> Bool {
        status == 0 && output.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("Set TimeZone:") }
    }
}

// MARK: - networksetup

/// One network service as `networksetup` lists it, and how it reaches the network.
public enum NetworkSetupParse {
    /// `networksetup -listallnetworkservices`: a note line, then one service per line, a disabled
    /// one marked with a leading "*". [需核实: the note's wording; only the "*" mark is relied on]
    public static func services(_ output: String) -> [(name: String, enabled: Bool)] {
        var found: [(name: String, enabled: Bool)] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("An asterisk") || line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if line.hasPrefix("*") {
                found.append((String(line.dropFirst()), false))
            } else {
                found.append((line, true))
            }
        }
        return found
    }

    /// `networksetup -listnetworkserviceorder`: the device of each service, from lines
    /// "(1) Wi-Fi" followed by "(Hardware Port: Wi-Fi, Device: en0)". A service without a device
    /// (a VPN configuration) is left out. [需核实: the exact layout]
    public static func devices(_ output: String) -> [String: String] {
        var devices: [String: String] = [:]
        var service: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("(Hardware Port:") {
                guard let name = service, let range = line.range(of: "Device: ") else { continue }
                let device = line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ") "))
                if !device.isEmpty, device.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                    devices[name] = device
                }
                service = nil
            } else if line.hasPrefix("("), let close = line.firstIndex(of: ")"),
                      Int(line[line.index(after: line.startIndex)..<close]) != nil {
                // "(1) Wi-Fi", or "(*) Name" for a disabled one.
                service = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("(*)") {
                service = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        return devices
    }

    /// The IPv6 configuration from `networksetup -getinfo <service>`: its "IPv6: ..." line.
    /// Automatic and Off are read; link-local only as well (it has no global address); anything
    /// else (set by hand) is not known here, so the fix leaves that service alone.
    /// [需核实: the wording of the link-local line]
    public static func ipv6Mode(getinfo output: String) -> FixFacts.IPv6Mode? {
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("IPv6:") else { continue }
            let value = line.dropFirst("IPv6:".count).trimmingCharacters(in: .whitespaces).lowercased()
            switch value {
            case "automatic": return .automatic
            case "off": return .off
            default: return value.contains("link") && value.contains("local") ? .linkLocal : nil
            }
        }
        return nil
    }

    /// The `networksetup` arguments that give a service this IPv6 mode; `nil` for a mode set by
    /// hand, which the helper never changes or writes back.
    public static func arguments(setting mode: FixFacts.IPv6Mode, service: String) -> [String]? {
        switch mode {
        case .off: return ["-setv6off", service]
        case .automatic: return ["-setv6automatic", service]
        case .linkLocal: return ["-setv6LinkLocal", service]
        case .other: return nil
        }
    }

    /// The text an IPv6 mode is recorded under (`HelperOriginals.ipv6Modes`), and back.
    public static func recordText(_ mode: FixFacts.IPv6Mode) -> String? {
        switch mode {
        case .off: return "off"
        case .automatic: return "automatic"
        case .linkLocal: return "linkLocal"
        case .other: return nil
        }
    }

    public static func mode(recordText text: String?) -> FixFacts.IPv6Mode? {
        switch text {
        case "off"?: return .off
        case "automatic"?: return .automatic
        case "linkLocal"?: return .linkLocal
        default: return nil
        }
    }
}

// MARK: - scutil

public enum ScutilParse {
    public enum Name: Equatable, Sendable {
        case set(String)
        case notSet
        case unreadable
    }

    /// `scutil --get <name>`: the value on its own line with exit 0; "<name>: not set" with a
    /// failing exit when there is none (usual for HostName). [需核实: the "not set" wording]
    public static func name(status: Int32, output: String, key: String) -> Name {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0 {
            guard !text.isEmpty, !text.contains("\n"), text.utf8.count <= 255 else { return .unreadable }
            return .set(text)
        }
        return text == "\(key): not set" ? .notSet : .unreadable
    }
}

// MARK: - codesign

public struct CodeSigningFacts: Equatable, Sendable {
    /// The CodeDirectory hash, 40 lowercase hexadecimal digits.
    public var cdhash: String?
    /// The CodeDirectory flags by name ("adhoc", "runtime").
    public var flags: [String]
    /// The hardened runtime is on: dyld ignores DYLD_ variables unless an entitlement allows them.
    public var runtime: Bool { flags.contains("runtime") }

    public init(cdhash: String?, flags: [String]) {
        self.cdhash = cdhash
        self.flags = flags
    }
}

public enum CodesignParse {
    /// The entitlements that would let another program run code inside a signed one; the agent's
    /// build must carry none of them (spec v2 §0).
    public static let forbiddenEntitlements = [
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.get-task-allow",
        "com.apple.security.cs.allow-unsigned-executable-memory",
    ]

    /// `codesign -dvvv <path>` (it prints to stderr): the "CDHash=" line and the flags of the
    /// "CodeDirectory" line, "flags=0x10002(adhoc,runtime)" (measured in H1).
    public static func facts(_ output: String) -> CodeSigningFacts {
        var cdhash: String?
        var flags: [String] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("CDHash=") {
                let hex = line.dropFirst("CDHash=".count).lowercased()
                if isCDHash(String(hex)) { cdhash = String(hex) }
            } else if line.hasPrefix("CodeDirectory "), let range = line.range(of: "flags=") {
                let rest = line[range.upperBound...]
                if let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")"), open < close {
                    flags = rest[rest.index(after: open)..<close].split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }.filter { !$0.isEmpty }
                }
            }
        }
        return CodeSigningFacts(cdhash: cdhash, flags: flags)
    }

    /// The forbidden entitlements a program carries, from `codesign -d --entitlements - --xml`:
    /// the property list from its first "<?xml" or "<plist" on. No list at all (an ad-hoc build
    /// without entitlements prints none, only its "Executable=" line) is none. `nil` when there is
    /// something else, or a list that cannot be read.
    public static func forbidden(entitlementsOutput output: Data) -> [String]? {
        guard let text = String(data: output, encoding: .utf8) else { return nil }
        guard let start = text.range(of: "<?xml") ?? text.range(of: "<plist") else {
            let other = text.split(whereSeparator: \.isNewline).filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("Executable=")
            }
            return other.isEmpty ? [] : nil
        }
        let plist = Data(text[start.lowerBound...].utf8)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        return forbiddenEntitlements.filter { key in
            guard let value = dictionary[key] else { return false }
            return (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? true
        }
    }

    /// 40 lowercase hexadecimal digits: the only form a pin takes.
    public static func isCDHash(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

// MARK: - The Mac's model, for the generic computer name

public enum SystemProfilerParse {
    /// The "Model Name: MacBook Pro" line of `system_profiler SPHardwareDataType`. FixPlan takes
    /// only Apple's words for a family from it, so anything else ends as "Mac".
    /// [需核实: the label on 27]
    public static func modelName(_ output: String) -> String? {
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Model Name:") else { continue }
            let value = line.dropFirst("Model Name:".count).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }
}

// MARK: - Preferences the helper reads as root

public enum SystemPrefsParse {
    /// Where locationd keeps its switch: the host-specific preferences of its own account
    /// (`defaults -currentHost` as `_locationd` writes there). [需核实: path and key on 27.3]
    public static let locationdPreferences = "/var/db/locationd/Library/Preferences/ByHost"

    /// The file of this host among the listed ones: "com.apple.locationd.<host UUID>.plist"; when
    /// the host's UUID is not known, the only such file there is. `nil` when it cannot be told.
    public static func locationdFile(listing: [String], hostUUID: String?) -> String? {
        let candidates = listing.filter { $0.hasPrefix("com.apple.locationd.") && $0.hasSuffix(".plist") }
        if let uuid = hostUUID {
            let wanted = "com.apple.locationd.\(uuid).plist"
            if candidates.contains(wanted) { return wanted }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// `LocationServicesEnabled` (stored as 0/1, or a boolean). `nil` when absent or of another type.
    public static func locationServices(_ plist: [String: Any]) -> Bool? {
        switch plist["LocationServicesEnabled"] {
        case let value as Bool: return value
        case let value as Int: return value != 0
        case let value as NSNumber: return value.intValue != 0
        default: return nil
        }
    }

    /// IPConfiguration's verbose switch: the "Verbose" boolean of its control preferences
    /// (`com.apple.IPConfiguration.control.plist`, SCPreferences; bootp-534.100.6
    /// IPConfigurationControlPrefs.c). Absent is off: ipconfigd reads it with the default false.
    public static func ipconfigVerbose(_ value: Any?) -> Bool? {
        switch value {
        case nil: return false
        case let flag as Bool: return flag
        case let number as NSNumber: return number.boolValue
        default: return nil
        }
    }

    /// The Preboot volume's folder from `kern.apfsprebootuuid`: a volume identifier, never written
    /// anywhere; `nil` for anything that is not one.
    public static func prebootLink(uuid: String?) -> String? {
        guard let uuid = uuid?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty, uuid.utf8.count <= 64,
              uuid.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF-").contains($0) }) else { return nil }
        return "/System/Volumes/Preboot/\(uuid)/etc/localtime"
    }
}

/// Where the Preboot volume's copy of the zone stands against the link (report only: SIP keeps the
/// helper from writing that copy, spec v2 §1).
public enum PrebootState: String, Codable, Sendable, CaseIterable {
    /// It names the zone the link names.
    case current
    /// It names another zone: "cannot be hidden on this Mac", without naming either.
    case stale
    /// It could not be read (no Preboot volume, an Intel Mac, a link of another form).
    case unreadable

    public static func compare(link: String?, preboot: String?) -> PrebootState {
        guard let copy = ZoneLinkText.zone(of: preboot), ZoneCatalog.isPassable(copy) else { return .unreadable }
        guard let zone = ZoneLinkText.zone(of: link), ZoneCatalog.isPassable(zone) else { return .unreadable }
        return ZoneCatalog.equivalent(copy, zone) ? .current : .stale
    }
}
