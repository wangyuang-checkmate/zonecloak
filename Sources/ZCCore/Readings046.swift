import Foundation

// What the agent's probes of 0.4.6 read from the system's tools and files, for the Leak Test's new
// lines (spec §3): the names of the network locations, the VPN configurations and the automatic
// proxy configuration's host (Q10), the printers (Q11), the trust settings (Q12), Firefox's
// default profile (Q5) and whether a router advertises on a physical network (Q4). The probes run
// in the macOS layer (ZCMac's `EnvironmentProbe046`); the parsing is here, where it is tested.
//
// What is parsed here are names and addresses, in memory only: the probe keeps a count of them
// (`NameLooks.count`) or a boolean, and nothing of this leaves it.

public enum Readings046 {
    // MARK: Names (Q10)

    /// The non-empty lines, trimmed (`networksetup -listlocations`: one location per line).
    public static func lines(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The names of the VPN configurations in `scutil --nc list`: the quoted text of each line
    /// after the heading, from its first double quote to its last. [需核实: how scutil prints a
    /// name that holds a double quote; the name is only judged, so a few characters more or less
    /// change nothing that matters.]
    public static func vpnConfigurationNames(scutilNCList output: String) -> [String] {
        var names: [String] = []
        for (index, line) in output.split(whereSeparator: \.isNewline).enumerated() where index > 0 {
            guard let open = line.firstIndex(of: "\""), let close = line.lastIndex(of: "\""), open < close else { continue }
            let name = String(line[line.index(after: open)..<close])
            if !name.isEmpty { names.append(name) }
        }
        return names
    }

    /// The host of the automatic proxy configuration's address (a web address only); `nil`
    /// without one.
    public static func pacHost(_ address: String?) -> String? {
        guard let address = address, let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        return host
    }

    // MARK: Printers (Q11)

    /// A CUPS queue name as it may be handed to `lpoptions -p`: 1 to 127 characters, none of them
    /// a space, a control character, "/" or "#", and not starting with "-".
    public static func isPrinterQueue(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...127).contains(scalars.count), name.first != "-" else { return false }
        return scalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && scalar != "/" && scalar != "#"
                && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    /// The queues `lpstat -p` lists: the second word of each line that starts with "printer "
    /// (with the C locale: "printer NAME is idle.  enabled since …", "printer NAME disabled
    /// since …"); indented lines (reasons, alerts) and what is no queue name are left out. Only the
    /// queues added to this Mac: `lpstat -e` would also list printers found on the network, and
    /// asking about one of those can reach out to it. [需核实: lpstat -p's wording on macOS 15 to 27.]
    public static func printerQueues(lpstatP output: String) -> [String] {
        var queues: [String] = []
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("printer ") {
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count >= 2 else { continue }
            let name = String(words[1])
            if isPrinterQueue(name), !queues.contains(name) { queues.append(name) }
        }
        return queues
    }

    /// Whether `lpstat -p` said there is no printer at all (it then exits with an error).
    /// [需核实: its exit status and wording without a printer.]
    public static func noPrinters(lpstatP output: String) -> Bool {
        output.contains("No destinations added")
    }

    /// The description (`printer-info`) and location (`printer-location`) in `lpoptions -p
    /// <queue>`'s one line of options, unquoted (single or double quotes, backslash escapes), in
    /// that order; empty ones are left out. [需核实: lpoptions' quoting on macOS 15 to 27.]
    public static func printerTexts(lpoptions output: String) -> [String] {
        let options = Readings046.options(output)
        return ["printer-info", "printer-location"].compactMap { key in
            options[key].flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// `key=value` pairs separated by white space, a value quoted or escaped as a shell would.
    static func options(_ line: String) -> [String: String] {
        var out: [String: String] = [:]
        var key = "", value = "", inValue = false
        var quote: Character?
        var escaped = false
        func finish() {
            if !key.isEmpty { out[key] = value }
            (key, value, inValue) = ("", "", false)
        }
        for character in line {
            if escaped {
                if inValue { value.append(character) } else { key.append(character) }
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if let open = quote {
                if character == open { quote = nil } else if inValue { value.append(character) } else { key.append(character) }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
            } else if character.isWhitespace {
                finish()
            } else if character == "=" && !inValue {
                inValue = true
            } else if inValue {
                value.append(character)
            } else {
                key.append(character)
            }
        }
        finish()
        return out
    }

    // MARK: Trust settings (Q12)

    /// How many certificates `security dump-trust-settings` (the user's domain) or with `-d`
    /// (the administrators') lists: its "Number of trusted certs = N", or 0 when it says there
    /// are no trust settings in the domain (whatever its exit status); `nil` for anything else (it
    /// failed otherwise, or printed
    /// something not known here). [需核实: the exit status that goes with "No Trust Settings".]
    public static func trustedCertificates(dumpTrustSettings output: String, status: Int32) -> Int? {
        for line in lines(output) {
            let parts = line.components(separatedBy: "=")
            guard status == 0, parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "Number of trusted certs" else { continue }
            return Int(parts[1].trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }
        }
        if output.contains("No Trust Settings were found") { return 0 }
        return nil
    }

    /// The certificates someone added to the user's and the administrators' trust settings (the
    /// system's own are in neither); `nil` when neither could be read.
    public static func addedRoots(user: Int?, admin: Int?) -> Int? {
        guard user != nil || admin != nil else { return nil }
        return (user ?? 0) + (admin ?? 0)
    }

    // MARK: Firefox (Q5)

    /// The default profile's folder, relative to Firefox's folder in Application Support, from
    /// profiles.ini: an installation's `Default=` first (current Firefox), then the profile marked
    /// `Default=1`, then the only profile. Only a relative path that stays inside that folder;
    /// `nil` otherwise, and when it cannot be told.
    public static func firefoxProfile(profilesINI text: String) -> String? {
        var sections: [(name: String, values: [String: String])] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                sections.append((String(line.dropFirst().dropLast()), [:]))
            } else if let equals = line.firstIndex(of: "="), !sections.isEmpty {
                let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
                sections[sections.count - 1].values[key] = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let install = sections.first(where: { $0.name.hasPrefix("Install") && $0.values["Default"] != nil }) {
            return install.values["Default"].flatMap(insideFolder)
        }
        let profiles = sections.filter { $0.name.hasPrefix("Profile") && $0.values["Path"] != nil }
        let chosen = profiles.first { $0.values["Default"] == "1" } ?? (profiles.count == 1 ? profiles[0] : nil)
        guard let profile = chosen, profile.values["IsRelative"] == "1" else { return nil }
        return profile.values["Path"].flatMap(insideFolder)
    }

    /// A relative path without "..", "." or empty parts.
    static func insideFolder(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        return path
    }

    // MARK: Router advertisements (Q4)

    /// A service as the dynamic store has it: whether its interface is physical (Wi‑Fi,
    /// Ethernet), whether it has IPv6 state at all (IPv6 on), the IPv6 router it learned and its
    /// DNS servers. In memory only: no description holds a value.
    public struct IPv6Service: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var physical: Bool
        public var ipv6On: Bool
        public var router: String?
        public var dnsServers: [String]

        public init(physical: Bool, ipv6On: Bool, router: String?, dnsServers: [String]) {
            self.physical = physical
            self.ipv6On = ipv6On
            self.router = router
            self.dnsServers = dnsServers
        }

        public var description: String { "IPv6 service (physical: \(physical), on: \(ipv6On))" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// Whether a router advertises on a physical network whose IPv6 is on (spike Q4): the
    /// service learned an IPv6 router (a default router with a lifetime above 0), or has an IPv6
    /// DNS server (advertised RDNSS; DHCPv6's is as readable). `false` when none does.
    /// [需核实: the dynamic store's IPv6 "Router" of a service under a router advertisement, on
    /// a Mac with a real IPv6 router; the spike saw the DNS in the service's DNS state.]
    public static func routerAdvertised(_ services: [IPv6Service]) -> Bool {
        services.contains { service in
            guard service.physical, service.ipv6On else { return false }
            if let router = service.router, !router.isEmpty, router != "::" { return true }
            return service.dnsServers.contains { $0.contains(":") }
        }
    }
}
