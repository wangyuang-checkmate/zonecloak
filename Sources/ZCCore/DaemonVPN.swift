import Foundation

// A VPN with its own daemon (0.4.0): a full-tunnel VPN whose root daemon holds the tunnel, sets
// the system DNS to a resolver of its own on this Mac and forwards the queries into the tunnel
// itself. Mullvad is the first one the catalogue knows.
//
// Why it is a kind of its own, and not one more Clash-type client:
// - It has no controller to ask over a socket. What it says about itself comes from its own
//   command-line tool, which the macOS layer runs and whose bytes are parsed here.
// - Its resolver answers with real addresses: there is no fake-IP range to probe for. Under 0.3.1's
//   rule ("a resolver on this Mac must answer fake addresses") the protected apps stayed frozen
//   for good. For this kind, and only for it, the helper goes by who holds port 53 and by the
//   default route (`ClientIdentity.resolverOwnerIsDaemonVPN`, `DaemonVPNPolicy`).
// - There is no mode to be in: connected, everything leaves through the tunnel, but for the apps
//   the user excluded (split tunnelling).
//
// Everything the tool prints is another program's output: parsed strictly, capped, and a value
// that is not what it should be is "not known", never a guess. The shapes of the output, the
// places in the bundle and their ownership were measured with Mullvad 2026.6 on macOS 26 and 27
// (no account): `status -j` (one JSON line, after a warning line when not logged in),
// `split-tunnel get` (text; `split-tunnel list` does not exist), `lockdown-mode get` (one line).
// Not yet seen: `status -j` while connected, and `split-tunnel get` with apps excluded.
//
// While NOT connected, the status's "location" is this Mac's own public address and place (what
// the client calls the visible location). It is never evidence of anything, and the parser drops
// it: an address leaves `parse` only connected, with the daemon calling it its own exit.
//
// Addresses, the relay's name and the excluded apps' paths stay in memory: nothing here prints them.

/// What the catalogue knows about a VPN of this kind, beside its name and bundle identifiers.
public struct DaemonVPNClient: Equatable, Sendable {
    /// The daemon's process name as the kernel keeps it (at most 16 bytes).
    public var daemonName: String
    /// The one place the app is looked for. A copy anywhere else is not this client: the daemon
    /// and the tool are trusted by where they are and who owns them.
    public var bundlePath: String
    /// The daemon's and the command-line tool's place inside the bundle ("Contents/…").
    public var daemonSubpath: String
    public var toolSubpath: String
    /// The only command lines ever run, one per kind.
    public var commands: [DaemonVPNCommand]

    public init(daemonName: String, bundlePath: String, daemonSubpath: String, toolSubpath: String, commands: [DaemonVPNCommand]) {
        self.daemonName = daemonName
        self.bundlePath = bundlePath
        self.daemonSubpath = daemonSubpath
        self.toolSubpath = toolSubpath
        self.commands = commands
    }

    public var daemonPath: String { bundlePath + "/" + daemonSubpath }
    /// Never a link elsewhere (/usr/local/bin) and never a name looked up in PATH.
    public var toolPath: String { bundlePath + "/" + toolSubpath }

    public func command(_ kind: DaemonVPNCommand.Kind) -> DaemonVPNCommand? {
        commands.first { $0.kind == kind }
    }

    public static let mullvad = DaemonVPNClient(
        daemonName: "mullvad-daemon",
        bundlePath: "/Applications/Mullvad VPN.app",
        daemonSubpath: "Contents/Resources/mullvad-daemon",
        toolSubpath: "Contents/Resources/mullvad",
        commands: [
            DaemonVPNCommand(kind: .status, arguments: ["status", "-j"], timeout: 5, outputCap: DaemonVPNStatus.maxBytes, changes: false),
            // `split-tunnel list` does not exist (exit status 2): `get` prints the state and the list.
            DaemonVPNCommand(kind: .splitTunnel, arguments: ["split-tunnel", "get"], timeout: 5,
                             outputCap: DaemonVPNStatus.maxBytes, changes: false),
            DaemonVPNCommand(kind: .lockdown, arguments: ["lockdown-mode", "get"], timeout: 5, outputCap: 4096, changes: false),
            DaemonVPNCommand(kind: .connect, arguments: ["connect"], timeout: 10, outputCap: 4096, changes: true),
        ])
}

/// One command line of the client's own tool. The list is closed and every word of it is fixed:
/// nothing the user typed, nothing read from a file and nothing another program said is ever put
/// into an argument.
public struct DaemonVPNCommand: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// The tunnel's state, as JSON (on a line of its own, after warnings).
        case status
        /// The apps excluded from the tunnel.
        case splitTunnel
        /// Whether the client blocks traffic while it is disconnected.
        case lockdown
        /// Connect. The one command that changes anything, run only when the user presses the button.
        case connect
    }

    public var kind: Kind
    /// The arguments after the tool's path.
    public var arguments: [String]
    /// Seconds after which the macOS layer ends the tool and takes its output for unreadable.
    public var timeout: Double
    /// Bytes of standard output read at most; more is unreadable.
    public var outputCap: Int
    /// Whether it changes the client's state. Reads are run on the agent's own schedule; a command
    /// that changes something only in answer to the user's click.
    public var changes: Bool

    public init(kind: Kind, arguments: [String], timeout: Double, outputCap: Int, changes: Bool) {
        self.kind = kind
        self.arguments = arguments
        self.timeout = timeout
        self.outputCap = outputCap
        self.changes = changes
    }
}

/// A command line ready to run: the tool where the catalogue says it is, and the fixed arguments.
/// The caller runs it as the user, without a shell, with an empty environment, and reads at most
/// `outputCap` bytes for at most `timeout` seconds.
public struct DaemonVPNInvocation: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var timeout: Double
    public var outputCap: Int

    public init(executable: String, arguments: [String], timeout: Double, outputCap: Int) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
        self.outputCap = outputCap
    }
}

extension DaemonVPNCommand {
    /// The command line for `kind`, when the tool may be run: the client has such a command, and
    /// only root can have put the tool where it is (`ClientIdentity.isRootInstalled`). `stat`
    /// reads one path without following a final link (lstat), `nil` when it cannot. A tool the
    /// user could have replaced is not run: what it printed would be the user's word, and
    /// "connect" would run a program of anybody's choosing at a click.
    public static func invocation(_ kind: Kind, client: DaemonVPNClient, stat: (String) -> FileOwnership?) -> DaemonVPNInvocation? {
        guard let command = client.command(kind),
              ClientIdentity.isRootInstalled(client.toolPath, inBundle: client.bundlePath, stat: stat) else { return nil }
        return DaemonVPNInvocation(executable: client.toolPath, arguments: command.arguments, timeout: command.timeout,
                                   outputCap: command.outputCap)
    }
}

extension ClientCatalog {
    /// The catalogued clients of this kind.
    public static var daemonVPNs: [KnownClient] { all.filter { $0.daemon != nil } }

    /// The client of this kind with this catalogue id.
    public static func daemonVPN(id: String?) -> KnownClient? {
        guard let id = id else { return nil }
        return all.first { $0.id == id && $0.daemon != nil }
    }
}

extension ClientIdentity {
    /// Whether only root can have installed the file at `path` inside the app bundle at `bundle`:
    /// - the bundle and everything from it down to the file is root's, not writable by group or
    ///   others, and no symbolic link;
    /// - every folder above the bundle is root's, not writable by others, and no symbolic link.
    ///   /Applications is writable by the administrators' group on every Mac, so a member of it
    ///   can rename the bundle and put a folder of their own in its place. But that folder is
    ///   theirs, not root's: nobody but root makes a root-owned tree, and that is what is asked of
    ///   the bundle itself.
    /// `stat` reads one path without following a final link (lstat); `nil` when it cannot.
    public static func isRootInstalled(_ path: String, inBundle bundle: String, stat: (String) -> FileOwnership?) -> Bool {
        guard path.hasPrefix(bundle + "/"), bundle.hasPrefix("/"), bundle.hasSuffix(".app") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        guard let root = stat("/"), root.uid == 0, root.mode & 0o002 == 0, !root.isSymbolicLink else { return false }
        var current = ""
        for part in parts {
            current += "/" + part
            guard let info = stat(current), info.uid == 0, !info.isSymbolicLink else { return false }
            let inside = current.count >= bundle.count
            guard info.mode & (inside ? 0o022 : 0o002) == 0 else { return false }
        }
        return true
    }

    /// Whether the program at `executable` is the daemon of a catalogued VPN of this kind: the
    /// very path the catalogue names, where only root can have installed it. A name alone, or the
    /// client's bundle identifier on a bundle somewhere else, is not enough: on this word the
    /// helper takes DNS for going through the VPN without any probe.
    public static func isDaemonVPNCode(executable: String?, stat: (String) -> FileOwnership?) -> Bool {
        guard let path = executable else { return false }
        return ClientCatalog.daemonVPNs.contains { client in
            guard let daemon = client.daemon, daemon.daemonPath == path else { return false }
            return isRootInstalled(path, inBundle: daemon.bundlePath, stat: stat)
        }
    }

    /// Whether the DNS the system uses is answered by the daemon of a VPN of this kind, as far as
    /// the sockets show: every server the system resolver uses is an address of this Mac, at
    /// least one socket receives on port 53 there, and every socket that can receive those queries
    /// (bound to a server's address or to a wildcard address) belongs to a root process that is
    /// such a daemon (`ResolverListener.isDaemonVPN`). One socket of anything else, a daemon the
    /// user runs, or one server that is not on this Mac, and the answer is no. `nil` when there is
    /// no resolver on this Mac to ask about.
    public static func resolverOwnerIsDaemonVPN(resolvers: [String], listeners: [ResolverListener]) -> Bool? {
        let local = resolvers.compactMap(loopbackAddress)
        guard !local.isEmpty else { return nil }
        guard local.count == resolvers.count else { return false }
        let addresses = Set(local)
        let wildcards = Set(addresses.map { $0.contains(":") ? "::" : "0.0.0.0" }).union(["::"])
        let receiving = listeners.filter { addresses.contains(normalized($0.address)) || wildcards.contains(normalized($0.address)) }
        // Each server has a socket of its own or a wildcard one that takes its queries.
        for address in addresses {
            let wildcard = address.contains(":") ? ["::"] : ["0.0.0.0", "::"]
            guard receiving.contains(where: { $0.udp && (normalized($0.address) == address || wildcard.contains(normalized($0.address))) })
            else { return false }
        }
        return receiving.allSatisfy { $0.uid == 0 && $0.isDaemonVPN }
    }
}

// MARK: - What the daemon says

/// The tunnel's state, as the daemon names it: a closed set.
public enum DaemonVPNState: String, CaseIterable, Codable, Sendable {
    case connected
    case connecting
    case disconnected
    case disconnecting
    /// The daemon could not set the tunnel up and blocks traffic (or failed to).
    case error

    /// On the way from one state to another: nothing to tell the user yet.
    public var isTransition: Bool { self == .connecting || self == .disconnecting }
}

/// What one run of the status command gave.
public enum DaemonVPNReading: Equatable, Sendable {
    /// Nothing that can be gone by: not run, timed out, too long, not the JSON it should be, or a
    /// state outside the closed set.
    case unreadable
    case read(DaemonVPNStatus)
}

/// The daemon's status, reduced to what ZoneCloak uses. There is no time zone in it.
public struct DaemonVPNStatus: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Bytes of output read at most.
    public static let maxBytes = 64 * 1024

    public var state: DaemonVPNState
    /// The tunnel's interface ("utun4"), when the status names one of that form.
    public var tunnelInterface: String?
    /// The exit's IPv4 address as the daemon measured it itself: only while connected, and only
    /// one it calls its own exit (`isOwnExit`). `nil` otherwise (not connected, the address is this
    /// Mac's own), when it gave none, or one that cannot be an address on the internet.
    public var exitIPv4: IPAddress?
    /// The daemon says that address is one of its own exits; `nil` when it does not say.
    public var isOwnExit: Bool?
    /// The relay's name: the "node" of this client. In memory only.
    public var relay: String?
    /// Lockdown mode (traffic is blocked while disconnected), where the status says.
    public var lockedDown: Bool?

    public init(state: DaemonVPNState, tunnelInterface: String? = nil, exitIPv4: IPAddress? = nil, isOwnExit: Bool? = nil,
                relay: String? = nil, lockedDown: Bool? = nil) {
        self.state = state
        self.tunnelInterface = tunnelInterface
        self.exitIPv4 = exitIPv4
        self.isOwnExit = isOwnExit
        self.relay = relay
        self.lockedDown = lockedDown
    }

    public var description: String {
        "daemon VPN status (\(state.rawValue), interface \(tunnelInterface == nil ? "not named" : "named"), "
            + "exit address \(exitIPv4 == nil ? "not given" : "given"))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }

    // MARK: Parsing

    /// The status command's output. Lenient about the shape: each field is looked for in the
    /// places the versions read so far put it, and keys nobody asked about are passed over.
    /// Strict about the values: the state is one of the closed set (else the whole reading is
    /// unreadable: without it nothing else means anything), an interface has the form the system
    /// gives tunnels, an address is an IPv4 address that can be on the internet, a switch is a
    /// JSON boolean. A value that is anything else is not known.
    ///
    /// The tool prints warnings on the same output before the JSON ("Warning: You are not logged
    /// in to an account."): the JSON is the first line that begins with "{", to the end. The cap is
    /// on all of the output.
    ///
    /// The exit address and the relay's name are kept only while connected, and the address only
    /// when the daemon calls it its own exit: in any other state "location" is this Mac's own
    /// public address and place, which nothing may use or show.
    public static func parse(_ data: Data) -> DaemonVPNReading {
        guard !data.isEmpty, data.count <= maxBytes, let json = firstJSONLine(data), let root = JSONLeaf.parse(json)?.object,
              let word = root["state"]?.string, let state = DaemonVPNState(rawValue: word.lowercased()) else { return .unreadable }
        let details = root["details"]?.object ?? [:]
        // Innermost first: where current versions put a field, then where older ones did.
        let endpoints = [details["endpoint"]?.object, root["endpoint"]?.object, details, root].compactMap { $0 }
        let locations = [details["location"]?.object, root["location"]?.object, details, root].compactMap { $0 }
        func first<T>(_ places: [[String: JSONLeaf]], _ key: String, _ value: (JSONLeaf) -> T?) -> T? {
            for place in places {
                if let found = place[key] { return value(found) }
            }
            return nil
        }
        var status = DaemonVPNStatus(state: state)
        status.tunnelInterface = first(endpoints, "tunnel_interface") { $0.string.flatMap(interface) }
        status.isOwnExit = first(locations, "mullvad_exit_ip") { $0.bool }
        if state == .connected {
            if status.isOwnExit == true { status.exitIPv4 = first(locations, "ipv4") { $0.string.flatMap(exitAddress) } }
            status.relay = first(locations, "hostname") { $0.string.flatMap(relayName) }
        }
        status.lockedDown = first([details, root], "locked_down") { $0.bool }
        return .read(status)
    }

    /// From the first line that begins with "{" to the end of the output; `nil` when no line does.
    /// Lines before it are passed over unread (they are the tool's warnings); anything after the
    /// JSON object makes it no JSON.
    static func firstJSONLine(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var start = 0
        while start < bytes.count {
            if bytes[start] == UInt8(ascii: "{") { return Data(bytes[start...]) }
            guard let newline = bytes[start...].firstIndex(of: UInt8(ascii: "\n")) else { return nil }
            start = newline + 1
        }
        return nil
    }

    /// "utun" and one to three digits: the only names macOS gives the tunnels of such a client.
    static func interface(_ text: String) -> String? {
        let digits = text.utf8.dropFirst(4)
        guard text.hasPrefix("utun"), (1...3).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return text
    }

    static func exitAddress(_ text: String) -> IPAddress? {
        guard text.utf8.count <= 15, let address = IPAddress(text), address.family == .ipv4,
              HelperPolicy.isInternetAddress(address) else { return nil }
        return address
    }

    /// A host name's label: letters, digits and hyphens, at most 63 bytes. It is only ever
    /// compared with the one before it.
    static func relayName(_ text: String) -> String? {
        guard (1...63).contains(text.utf8.count),
              text.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 })
        else { return nil }
        return text
    }

    /// The lockdown command's output: one line that ends in "on" or "off", as the tool prints it:
    /// "Block traffic when the VPN is disconnected: off". Anything else is not known.
    public static func parseLockdown(_ data: Data) -> Bool? {
        guard !data.isEmpty, data.count <= 4096, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        guard lines.count == 1, let line = lines.first else { return nil }
        let words = line.split(whereSeparator: { $0 == " " || $0 == ":" || $0 == "\t" })
        switch words.last {
        case "on"?, "enabled"?: return true
        case "off"?, "disabled"?: return false
        default: return nil
        }
    }

    // MARK: Split tunnelling

    /// At most this many excluded paths are kept; a longer list is unreadable.
    static let maxExcluded = 512

    /// The paths excluded from the tunnel, from `split-tunnel get`; `nil` when the output cannot
    /// be gone by. The tool prints
    ///
    ///     Split tunneling state: off
    ///     Excluded applications:
    ///
    /// and the excluded apps as further lines. That a listed entry is the path of the app
    /// [unverified: only the empty list has been seen] is read as follows: every non-empty line
    /// after the heading is one entry, trimmed, and it must be an absolute path. An entry that is
    /// not cannot be matched with a protected app, so the list is unreadable: "not verified" on
    /// the Apps page, and nothing frozen for it.
    ///
    /// The state line comes first and decides: "off" means nothing is excluded, whatever is listed
    /// (the list stays on file while split tunnelling is off). Output without it, with another
    /// word in it, or "on" without the heading is not the tool's listing: unreadable.
    public static func parseSplitTunnel(_ data: Data) -> [String]? {
        guard !data.isEmpty, data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else { return nil }
        guard !text.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\n" && $0 != "\r" && $0 != "\t") || $0.value == 0x7F })
        else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let statePrefix = "Split tunneling state:"
        guard let first = lines.first, first.hasPrefix(statePrefix) else { return nil }
        switch first.dropFirst(statePrefix.count).trimmingCharacters(in: .whitespaces) {
        case "off": return []
        case "on": break
        default: return nil
        }
        guard lines.count >= 2, lines[1] == "Excluded applications:" else { return nil }
        var paths: [String] = []
        for line in lines.dropFirst(2) {
            guard line.hasPrefix("/"), line.utf8.count <= 1024, !line.contains("/../"), !line.hasSuffix("/..") else { return nil }
            if !paths.contains(line) { paths.append(line) }
            guard paths.count <= maxExcluded else { return nil }
        }
        return paths
    }

    /// The protected apps the excluded paths cover, in the order of `apps`: an app whose bundle
    /// (as the user chose it, or as the helper resolved it) is excluded itself, holds an excluded
    /// program, or lies inside an excluded folder. Paths are compared as macOS volumes do, without
    /// regard to case.
    public static func excludedApps(_ excluded: [String], among apps: [ProtectedApp]) -> [BundleID] {
        func trimmed(_ path: String) -> String {
            var text = path.lowercased()
            while text.count > 1, text.hasSuffix("/") { text.removeLast() }
            return text
        }
        let listed = excluded.map(trimmed).filter { $0.count > 1 }
        var found: [BundleID] = []
        for app in apps where !found.contains(app.bundleID) {
            let bundles = [app.bundlePath, app.resolvedBundlePath].compactMap { $0 }.map(trimmed).filter { $0.count > 1 }
            let covered = bundles.contains { bundle in
                listed.contains { $0 == bundle || $0.hasPrefix(bundle + "/") || bundle.hasPrefix($0 + "/") }
            }
            if covered { found.append(app.bundleID) }
        }
        return found
    }
}

/// A JSON value, read strictly: `true` is a boolean and `1` is a number, on every platform.
indirect enum JSONLeaf: Decodable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONLeaf])
    case object([String: JSONLeaf])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONLeaf].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONLeaf].self))
        }
    }

    static func parse(_ data: Data) -> JSONLeaf? {
        try? JSONDecoder().decode(JSONLeaf.self, from: data)
    }

    var object: [String: JSONLeaf]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}
