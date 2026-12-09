import Foundation

// Saved Wi‑Fi networks (0.4.5). The names of the networks a Mac has joined say where its owner has
// been, and apps can read them (CoreWLAN's configuration profiles, `networksetup
// -listpreferredwirelessnetworks`). The helper lists them, read as root from the system's own
// file, for the window's list only, and forgets those an administrator picks.
//
// The names are the user's. They go to the authenticated agent in one answer
// (`HelperReply.savedWiFi`) and are shown in one place: the window's list of networks to forget.
// No log line, description, mirror, debug dump or report of ours carries one: they say how many.

/// One saved network: its name (the SSID as text) and when it was last joined, if the file says.
public struct SavedWiFiNetwork: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    public var name: String
    public var lastJoined: Timestamp?

    public init(name: String, lastJoined: Timestamp? = nil) {
        self.name = name
        self.lastJoined = lastJoined
    }

    // Exactly these fields; a name that is no network name is refused.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        try WireKey.expect(["name"], optional: ["lastJoined"], in: container)
        name = try container.decode(String.self, forKey: "name")
        lastJoined = try container.decodeIfPresent(Timestamp.self, forKey: "lastJoined")
        guard SavedWiFi.isName(name), lastJoined.map({ $0.isFinite }) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: "name", in: container, debugDescription: "not a network name")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WireKey.self)
        try container.encode(name, forKey: "name")
        try container.encodeIfPresent(lastJoined, forKey: "lastJoined")
    }

    public var description: String { "a saved network" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why a list of names to forget is refused before anything is done with it.
public enum SavedWiFiError: String, Error, CaseIterable, Sendable {
    case empty
    case tooMany
    /// Not a network name: empty, longer than 32 bytes, or with a control character.
    case name
    case duplicate
}

public enum SavedWiFi {
    /// The longest SSID (IEEE 802.11): 32 bytes.
    public static let maxNameBytes = 32
    /// The most networks a list or a request carries. A Mac with more lists the most recent.
    public static let maxNetworks = 256
    /// The system's file of known networks (macOS 11 and later), readable by root only.
    public static let knownNetworksPath = "/Library/Preferences/com.apple.wifi.known-networks.plist"

    /// A network name as the helper takes one: 1 to 32 bytes of UTF‑8 with no control character
    /// (none of C0, DEL or C1): it is passed to networksetup as one argument and shown in a list.
    public static func isName(_ text: String) -> Bool {
        let bytes = text.utf8.count
        guard bytes >= 1, bytes <= maxNameBytes else { return false }
        return !text.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || (scalar.value >= 0x7F && scalar.value <= 0x9F)
        }
    }

    /// The names an administrator asked to forget, as the request may carry them.
    public static func validate(_ names: [String]) throws {
        guard !names.isEmpty else { throw SavedWiFiError.empty }
        guard names.count <= maxNetworks else { throw SavedWiFiError.tooMany }
        var seen: Set<String> = []
        for name in names {
            guard isName(name) else { throw SavedWiFiError.name }
            guard seen.insert(name).inserted else { throw SavedWiFiError.duplicate }
        }
    }

    /// Of the names asked for, those in the helper's own fresh list, in the order asked: only these
    /// are removed. The rest are counted as not removed.
    public static func toForget(_ asked: [String], known: [SavedWiFiNetwork]) -> (remove: [String], unknown: Int) {
        let names = Set(known.map(\.name))
        let remove = asked.filter(names.contains)
        return (remove, asked.count - remove.count)
    }

    // MARK: Reading

    /// The networks in the known-networks file, most recently joined first (those with no date
    /// last, by name). Defensive: anything that is not a dictionary of the expected shape is
    /// skipped, never an error; a name that is no network name is left out.
    ///
    /// [unverified] The shape as read on macOS 13–26: a dictionary whose keys are
    /// "wifi.network.ssid.<SSID>", each a dictionary with "SSID" (data, the raw bytes) and the
    /// dates "JoinedByUserAt", "JoinedBySystemAt" and "LastDiscoveredAt". The CI runners have no
    /// Wi‑Fi: the file was not seen there.
    public static func parseKnownNetworks(_ data: Data) -> [SavedWiFiNetwork] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let top = plist as? [String: Any] else { return [] }
        let prefix = "wifi.network.ssid."
        var found: [String: Timestamp?] = [:]
        for (key, value) in top {
            guard let entry = value as? [String: Any] else { continue }
            var name: String?
            if let raw = entry["SSID"] as? Data {
                name = String(data: raw, encoding: .utf8)
            } else if let raw = entry["SSID"] as? String {
                name = raw
            } else if key.hasPrefix(prefix) {
                name = String(key.dropFirst(prefix.count))
            }
            guard let ssid = name, isName(ssid) else { continue }
            let dates = ["JoinedByUserAt", "JoinedBySystemAt"].compactMap { entry[$0] as? Date }
            let joined = dates.map { $0.timeIntervalSince1970 }.max()
            if let before = found[ssid] {
                found[ssid] = [before, joined].compactMap { $0 }.max()
            } else {
                found[ssid] = joined
            }
        }
        let networks = found.map { SavedWiFiNetwork(name: $0.key, lastJoined: $0.value) }
        return Array(ordered(networks).prefix(maxNetworks))
    }

    /// Most recently joined first; those with no date after them, by name.
    public static func ordered(_ networks: [SavedWiFiNetwork]) -> [SavedWiFiNetwork] {
        networks.sorted { lhs, rhs in
            switch (lhs.lastJoined, rhs.lastJoined) {
            case let (left?, right?) where left != right: return left > right
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.name < rhs.name
            }
        }
    }

    /// The Wi‑Fi interface in `networksetup -listallhardwareports`: the "Device:" after a
    /// "Hardware Port: Wi-Fi" (or "AirPort", on older systems). `nil` when there is none.
    public static func wifiDevice(hardwarePorts output: String) -> String? {
        var port: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                port = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Device:"), let name = port, name == "Wi-Fi" || name == "AirPort" || name == "Wi‑Fi" {
                let device = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                return isInterface(device) ? device : nil
            }
        }
        return nil
    }

    /// An interface name as networksetup takes one ("en0").
    public static func isInterface(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 15 else { return false }
        return text.unicodeScalars.allSatisfy { ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) }
    }

    /// The names in `networksetup -listpreferredwirelessnetworks <device>` as a user runs it: the
    /// first line says which interface ("Preferred networks on en0:"), each name after it is
    /// indented by a tab. An error ("… is not a Wi-Fi interface.") lists none.
    public static func parsePreferred(_ output: String) -> [String] {
        var names: [String] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard raw.hasPrefix("\t") else { continue }
            let name = String(raw.dropFirst())
            if isName(name) && !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Ticked when the list opens: every network but the one joined most recently, which is most
    /// likely the one the Mac is on. With no dates at all, none is ticked: nothing tells which one
    /// that is.
    public static func preselected(_ networks: [SavedWiFiNetwork]) -> Set<String> {
        guard let latest = networks.compactMap(\.lastJoined).max() else { return [] }
        let keep = ordered(networks).first { $0.lastJoined == latest }?.name
        return Set(networks.map(\.name).filter { $0 != keep })
    }

    /// How a list stands in a log line or a dump: counts, never a name.
    public static func summary(_ networks: [SavedWiFiNetwork]) -> String {
        "\(networks.count) saved networks"
    }
}
