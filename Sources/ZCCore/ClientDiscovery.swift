import Foundation

// Finding the user's VPN client and its control interface with no help from the user (U9).
//
// Everything here comes from a source-level reading of each client (2026-12-01, every claim
// re-checked by a second reader at the cited commits; summarised in docs/DESIGN.md): bundle ids,
// where each one puts its control socket or writes its controller address and secret, and
// which ones have no control interface at all. Discovery is pure: the facts of this Mac (running
// apps, processes, files, sockets) come in through `DiscoveryFacts`, so all of it runs in tests.
//
// Order of preference, for each place found:
// 1. A Unix socket of a mihomo core: no secret, and nothing to read from another program's files.
// 2. The command line of a core running as this user (`-ext-ctl-unix`, `-ext-ctl`, `-secret`,
//    `-f`, `-d`): read by the kernel for processes of the same user only.
// 3. The settings file a client writes its runtime controller and secret into.
// 4. A client's default port, for clients whose secret cannot be read (it may need none).
// Sockets are tried whichever client is running, since a core can outlive its window; files
// and ports only for clients that are running. A core found this way may not be the one that
// carries the traffic (one started by hand, one an old client left running): while traffic
// leaves by a tunnel, an answer whose TUN is off or is another tunnel is set aside when the
// answers are put together, unless the system proxy points at that core; one whose TUN is
// another tunnel then counts only when no answer may carry the tunnel (`ClientProbe.examine`).
//
// Trust: a socket counts only when this user or root owns it. Sockets in /tmp can be created by
// any user, but only root and this user can create one owned by root or this user. A controller
// that answers is still only believed about itself: the lock judges routes and exits on its own.

/// A VPN client ZoneCloak recognises.
public struct KnownClient: Sendable, Equatable {
    public var id: String
    public var name: String
    public var bundleIDs: [String]
    /// Process names (as the kernel keeps them, at most 16 bytes) of its cores, when it runs one.
    public var coreNames: [String]
    public var locators: [ClientLocator]
    /// Why it has no usable control interface, when it has none.
    public var noInterface: Bool
    /// Set for a VPN with its own daemon (`DaemonVPN.swift`): a kind of its own, with no
    /// controller to ask, whose state its own command-line tool tells.
    public var daemon: DaemonVPNClient?

    public init(id: String, name: String, bundleIDs: [String], coreNames: [String] = [],
                locators: [ClientLocator] = [], noInterface: Bool = false, daemon: DaemonVPNClient? = nil) {
        self.id = id
        self.name = name
        self.bundleIDs = bundleIDs
        self.coreNames = coreNames
        self.locators = locators
        self.noInterface = noInterface
        self.daemon = daemon
    }
}

/// A place a client's control interface can be found. Paths may hold {home}, {tmp} (this
/// user's temporary directory) and {uid}; a final path component may hold one `*`.
public enum ClientLocator: Sendable, Equatable {
    /// A mihomo Unix socket.
    case socket(String)
    /// A mihomo YAML settings file: top-level `external-controller`, `external-controller-unix`,
    /// `secret`.
    case mihomoConfig(String)
    /// A sing-box JSON settings file: `experimental.clash_api.external_controller` and `.secret`.
    /// Some clients put mihomo YAML in the same file; both are read.
    case singboxConfig(String)
    /// FlClash's preferences: key `flutter.config`, a JSON string whose `patchClashConfig` holds
    /// `external-controller` and `secret`.
    case flclashPreferences(String)
    /// Surge's KDDefaults.plist: `ConfigDirectoryPath` + `SelectedConfigName` name the profile,
    /// whose [General] section may have `http-api = <key>@<host>:<port>`.
    case surgeDefaults(String)
    /// A default TCP port on 127.0.0.1, tried without a secret.
    case port(Int)
}

public enum ClientCatalog {
    public static let all: [KnownClient] = [
        KnownClient(
            id: "clash-verge-rev", name: "Clash Verge Rev",
            bundleIDs: ["io.github.clash-verge-rev.clash-verge-rev"],
            coreNames: ["verge-mihomo", "verge-mihomo-alp"],
            locators: [
                .socket("{tmp}/verge-mihomo.sock"),                                    // 2.5.4+, run by the app
                .socket("/var/run/clash-verge-service/users/{uid}/verge-mihomo.sock"), // 2.5.4+, run by its service
                .socket("/tmp/verge/verge-mihomo.sock"),                               // 2.4.3 to 2.5.2
                .socket("/var/tmp/verge/verge-mihomo.sock"),                           // 2.4.0 to 2.4.2
                .mihomoConfig("{home}/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml"),
            ]),
        KnownClient(
            id: "clashx-meta", name: "ClashX Meta",
            bundleIDs: ["com.metacubex.ClashX.meta"],
            locators: [
                .socket("/tmp/clashx_meta_*.sock"),                                    // new name at every start, root's core
            ]),
        KnownClient(
            id: "clash-party", name: "Clash Party",
            bundleIDs: ["party.mihomo.app"],
            coreNames: ["mihomo", "mihomo-alpha", "mihomo-smart"],
            locators: [
                .socket("/tmp/mihomo-party-{uid}-*.sock"),
                .socket("/tmp/mihomo-party-{uid}.sock"),
                .socket("/tmp/mihomo-party.sock"),
                .socket("/tmp/mihomo-party-admin.sock"),
                .mihomoConfig("{home}/Library/Application Support/mihomo-party/work/config.yaml"),
            ]),
        KnownClient(
            id: "flclash", name: "FlClash",
            bundleIDs: ["com.follow.clash"],
            coreNames: ["FlClashCore"],
            locators: [
                // FlClash's own /tmp/FlClashSocket_N.sock is a private channel, not mihomo's API.
                .flclashPreferences("{home}/Library/Preferences/com.follow.clash.plist"),
                .mihomoConfig("{home}/Library/Application Support/com.follow.clash/config.yaml"),
            ]),
        KnownClient(
            id: "clash-nyanpasu", name: "Clash Nyanpasu",
            bundleIDs: ["moe.elaina.clash.nyanpasu"],
            coreNames: ["mihomo", "mihomo-alpha", "clash", "meow", "meow-alpha"],
            locators: [
                .socket("{home}/Library/Application Support/Clash Nyanpasu/config/runtime/control/core-*.sock"),
                .socket("/var/run/nyanpasu-core/core-*.sock"),
                .mihomoConfig("{home}/Library/Application Support/Clash Nyanpasu/config/runtime/clash-config.yaml"),
                .port(17650),
            ]),
        KnownClient(
            id: "hiddify", name: "Hiddify",
            bundleIDs: ["apple.hiddify.com", "app.hiddify.com"],
            locators: [
                .singboxConfig("{home}/Library/Application Support/apple.hiddify.com/data/current-config.json"),
                .singboxConfig("{home}/Library/Application Support/app.hiddify.com/data/current-config.json"),
            ]),
        KnownClient(
            id: "surge", name: "Surge",
            bundleIDs: ["com.nssurge.surge-mac"],
            locators: [.surgeDefaults("{home}/Library/Application Support/com.nssurge.surge-mac/KDDefaults.plist")]),
        KnownClient(
            id: "stash", name: "Stash",
            bundleIDs: ["ws.stash.app.mac"],
            locators: [.port(9090)]),
        // The cores of v2rayN that offer a Clash API see only the local hop to its main core
        // (Xray by default), so their answers would mislead: recognised, not asked.
        KnownClient(id: "v2rayn", name: "v2rayN", bundleIDs: ["2dust.v2rayN"], noInterface: true),
        // sing-box for Apple keeps its controller in a group container, which macOS 27 does not
        // let other teams' apps read.
        KnownClient(id: "sfm", name: "sing-box", bundleIDs: [
            "io.nekohasekai.sfamt", "io.nekohasekai.sfamt.standalone", "io.nekohasekai.sfavt",
            "io.nekohasekai.sfavt.standalone", "io.nekohasekai.sfa", "io.nekohasekai.sfa.independent",
        ], noInterface: true),
        KnownClient(id: "loon", name: "Loon", bundleIDs: ["com.loon.Loon", "com.ruikq.decar"], noInterface: true),
        KnownClient(id: "quantumult-x", name: "Quantumult X", bundleIDs: ["com.crossutility.quantumult-x"], noInterface: true),
        KnownClient(id: "shadowrocket", name: "Shadowrocket", bundleIDs: ["com.liguangming.Shadowrocket"], noInterface: true),
        // A VPN with its own daemon: no controller, nothing in `locators`. Its daemon is not among
        // `coreNames`: those are cores whose command line is read and whose name counts for the
        // Clash-type rules, and neither is wanted of root's daemon.
        KnownClient(id: "mullvad", name: "Mullvad VPN", bundleIDs: ["net.mullvad.vpn"], daemon: .mullvad),
    ]

    /// Cores run without a window (a mihomo or sing-box started by hand, by a service, or by a
    /// client not in the list): found by their process name, read through their command line.
    /// Whether a process of this name is a core whose command line discovery reads. Command
    /// lines of other processes are never asked for.
    public static func wantsCommandLine(processName name: String) -> Bool {
        mihomoCoreNames.contains(name) || singboxCoreNames.contains(name) || all.contains { $0.coreNames.contains(name) }
    }

    static let mihomoCoreNames: Set<String> = ["mihomo", "clash", "clash-meta", "clash.meta", "verge-mihomo",
                                               "verge-mihomo-alp", "mihomo-alpha", "mihomo-smart", "FlClashCore"]
    static let singboxCoreNames: Set<String> = ["sing-box"]
}

/// What discovery needs to know about this Mac. The macOS layer fills it in; tests make it up.
public struct DiscoveryFacts {
    public struct Process: Equatable, Sendable {
        public var pid: Int32
        public var uid: UInt32
        /// The kernel's name for it, at most 16 bytes.
        public var name: String
        /// `nil` when the kernel would not tell (another user's process).
        public var argv: [String]?

        public init(pid: Int32, uid: UInt32, name: String, argv: [String]?) {
            self.pid = pid
            self.uid = uid
            self.name = name
            self.argv = argv
        }
    }

    public var uid: UInt32
    public var home: String
    /// This user's temporary directory, without a trailing slash.
    public var tempDirectory: String
    public var runningBundleIDs: Set<String>
    public var processes: [Process]
    /// The names in a directory; empty when it cannot be read.
    public var list: (String) -> [String]
    /// The owner of the Unix socket at a path, `nil` when there is no socket there.
    public var socketOwner: (String) -> UInt32?
    /// A regular file's bytes (never through a symbolic link, never above a size limit), `nil`
    /// when it cannot be read.
    public var read: (String) -> Data?

    public init(uid: UInt32, home: String, tempDirectory: String, runningBundleIDs: Set<String>,
                processes: [Process], list: @escaping (String) -> [String],
                socketOwner: @escaping (String) -> UInt32?, read: @escaping (String) -> Data?) {
        self.uid = uid
        self.home = home
        self.tempDirectory = tempDirectory.hasSuffix("/") ? String(tempDirectory.dropLast()) : tempDirectory
        self.runningBundleIDs = runningBundleIDs
        self.processes = processes
        self.list = list
        self.socketOwner = socketOwner
        self.read = read
    }
}

/// How a control interface was found: shown in tests and in the experiment's record, never with
/// a path or a secret.
public enum DiscoverySource: String, Codable, Sendable {
    case socket
    case commandLine
    case settingsFile
    case defaultPort
    /// The command-line tool of a VPN with its own daemon (`DaemonVPNProbe`).
    case daemonTool
}

/// One control interface to try.
public struct ClientCandidate: Equatable, Sendable {
    public var endpoint: ClientEndpoint
    /// The client it belongs to, when known.
    public var clientID: String?
    public var source: DiscoverySource

    public init(endpoint: ClientEndpoint, clientID: String?, source: DiscoverySource) {
        self.endpoint = endpoint
        self.clientID = clientID
        self.source = source
    }
}

public enum ClientDiscovery {
    /// The clients that are running, by their bundle ids, in catalogue order. A VPN with its own
    /// daemon also runs while its window is closed: root's daemon of that name counts for it.
    public static func recognised(_ facts: DiscoveryFacts, catalog: [KnownClient] = ClientCatalog.all) -> [KnownClient] {
        catalog.filter { client in
            if client.bundleIDs.contains(where: facts.runningBundleIDs.contains) { return true }
            guard let daemon = client.daemon else { return false }
            return facts.processes.contains { $0.uid == 0 && $0.name == daemon.daemonName }
        }
    }

    /// Every control interface worth trying, best first, each address once.
    public static func candidates(_ facts: DiscoveryFacts, catalog: [KnownClient] = ClientCatalog.all) -> [ClientCandidate] {
        let running = Set(recognised(facts, catalog: catalog).map(\.id))
        var found: [ClientCandidate] = []
        var seen: Set<LocalAddress> = []
        func add(_ candidate: ClientCandidate) {
            guard seen.insert(candidate.endpoint.address).inserted else { return }
            found.append(candidate)
        }

        // 1. Sockets, whichever client is running.
        for client in catalog {
            for case .socket(let pattern) in client.locators {
                for path in expand(pattern, facts) where trusted(socket: path, facts) {
                    add(ClientCandidate(endpoint: ClientEndpoint(address: .unix(path: path), dialect: .clash),
                                        clientID: client.id, source: .socket))
                }
            }
        }

        // 2. Command lines of this user's cores.
        for process in facts.processes where process.uid == facts.uid {
            guard let argv = process.argv else { continue }
            let owner = catalog.first { $0.coreNames.contains(process.name) && running.contains($0.id) }?.id
            if ClientCatalog.mihomoCoreNames.contains(process.name) || owner != nil {
                for candidate in mihomoCommandLine(argv, facts) {
                    add(ClientCandidate(endpoint: candidate.endpoint, clientID: owner, source: candidate.source))
                }
            } else if ClientCatalog.singboxCoreNames.contains(process.name) {
                for endpoint in singboxCommandLine(argv, facts) {
                    add(ClientCandidate(endpoint: endpoint, clientID: nil, source: .commandLine))
                }
            }
        }

        // 3 and 4. Settings files and default ports of the clients that are running.
        for client in catalog where running.contains(client.id) && !client.noInterface {
            for locator in client.locators {
                switch locator {
                case .socket:
                    continue
                case .mihomoConfig(let pattern):
                    for path in expand(pattern, facts) {
                        guard let data = read(path, facts) else { continue }
                        for endpoint in MihomoSettings.endpoints(String(decoding: data, as: UTF8.self),
                                                                 directory: directory(of: path), facts) {
                            add(ClientCandidate(endpoint: endpoint, clientID: client.id, source: .settingsFile))
                        }
                    }
                case .singboxConfig(let pattern):
                    for path in expand(pattern, facts) {
                        guard let data = read(path, facts) else { continue }
                        let found = SingboxSettings.endpoint(data).map { [$0] }
                            ?? MihomoSettings.endpoints(String(decoding: data, as: UTF8.self), directory: directory(of: path), facts)
                        for endpoint in found {
                            add(ClientCandidate(endpoint: endpoint, clientID: client.id, source: .settingsFile))
                        }
                    }
                case .flclashPreferences(let pattern):
                    for path in expand(pattern, facts) {
                        guard let data = read(path, facts), let endpoint = FlClashSettings.endpoint(data) else { continue }
                        add(ClientCandidate(endpoint: endpoint, clientID: client.id, source: .settingsFile))
                    }
                case .surgeDefaults(let pattern):
                    for path in expand(pattern, facts) {
                        guard let data = read(path, facts), let profile = SurgeSettings.profilePath(data),
                              let text = read(profile, facts), let endpoint = SurgeSettings.endpoint(String(decoding: text, as: UTF8.self))
                        else { continue }
                        add(ClientCandidate(endpoint: endpoint, clientID: client.id, source: .settingsFile))
                    }
                case .port(let port):
                    add(ClientCandidate(endpoint: ClientEndpoint(address: .tcp(host: "127.0.0.1", port: port), dialect: .clash),
                                        clientID: client.id, source: .defaultPort))
                }
            }
        }
        return found
    }

    // MARK: Paths

    /// The paths a pattern names on this Mac. A `*` in the last component matches names in that
    /// directory (sorted, so the result does not depend on the order the directory lists them).
    static func expand(_ pattern: String, _ facts: DiscoveryFacts) -> [String] {
        let path = pattern
            .replacingOccurrences(of: "{home}", with: facts.home)
            .replacingOccurrences(of: "{tmp}", with: facts.tempDirectory)
            .replacingOccurrences(of: "{uid}", with: String(facts.uid))
        guard path.contains("*") else { return [path] }
        let parent = directory(of: path)
        let last = String(path.dropFirst(parent.count + 1))
        guard !parent.contains("*"), last.filter({ $0 == "*" }).count == 1,
              let star = last.firstIndex(of: "*") else { return [] }
        let prefix = String(last[..<star])
        let suffix = String(last[last.index(after: star)...])
        return facts.list(parent)
            .filter { $0.count > prefix.count + suffix.count && $0.hasPrefix(prefix) && $0.hasSuffix(suffix) && !$0.contains("/") }
            .sorted()
            .map { "\(parent)/\($0)" }
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    /// Files in other apps' containers, group containers and iCloud folders are never read:
    /// macOS guards them with a privacy prompt or a refusal, and ZoneCloak asks nothing of the
    /// user for this.
    static func mayRead(_ path: String, home: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains("/../"), !path.hasSuffix("/..") else { return false }
        let guarded = ["Library/Containers/", "Library/Group Containers/", "Library/Mobile Documents/",
                       "Library/CloudStorage/", "Library/Mail/", "Library/Messages/", "Library/Safari/"]
        return !guarded.contains { path.hasPrefix("\(home)/\($0)") }
    }

    static func read(_ path: String, _ facts: DiscoveryFacts) -> Data? {
        mayRead(path, home: facts.home) ? facts.read(path) : nil
    }

    static func trusted(socket path: String, _ facts: DiscoveryFacts) -> Bool {
        guard let owner = facts.socketOwner(path) else { return false }
        return owner == facts.uid || owner == 0
    }

    /// A path as a core resolves it: relative paths are taken from its home directory.
    static func resolve(_ path: String, against directory: String?) -> String? {
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("/") { return path }
        guard let directory = directory, directory.hasPrefix("/") else { return nil }
        return directory == "/" ? "/\(path)" : "\(directory)/\(path)"
    }

    // MARK: Command lines

    /// mihomo's flags: `-d <home>`, `-f <config>`, `-ext-ctl <addr>`, `-ext-ctl-unix <path>`,
    /// `-secret <s>` (Go's flag package: one or two dashes, `-name value` or `-name=value`).
    static func mihomoCommandLine(_ argv: [String], _ facts: DiscoveryFacts) -> [(endpoint: ClientEndpoint, source: DiscoverySource)] {
        let flags = goFlags(argv)
        // Relative paths on a command line are relative to the core's working directory, which
        // is not known here: only absolute ones are followed. Without -d, mihomo's home is
        // ~/.config/mihomo.
        let home = flags["d"].map { $0.hasPrefix("/") ? $0 : "" } ?? "\(facts.home)/.config/mihomo"
        let knownHome: String? = home.isEmpty ? nil : home
        var found: [(ClientEndpoint, DiscoverySource)] = []
        var secret = flags["secret"]
        var tcp = flags["ext-ctl"].flatMap(LocalAddress.init(controller:))
        var unix = flags["ext-ctl-unix"].flatMap { resolve($0, against: knownHome) }
        // What the command line leaves out comes from the settings file it names, or the
        // default one in its home directory.
        let configPath = flags["f"].map { $0.hasPrefix("/") ? $0 : "" } ?? knownHome.map { "\($0)/config.yaml" }
        if let configPath = configPath, !configPath.isEmpty, let data = read(configPath, facts) {
            let settings = MihomoSettings.read(String(decoding: data, as: UTF8.self))
            if secret == nil { secret = settings.secret }
            if tcp == nil { tcp = settings.controller.flatMap(LocalAddress.init(controller:)) }
            if unix == nil { unix = settings.unixSocket.flatMap { resolve($0, against: knownHome ?? directory(of: configPath)) } }
        }
        if let unix = unix, trusted(socket: unix, facts) {
            found.append((ClientEndpoint(address: .unix(path: unix), dialect: .clash), .commandLine))
        }
        if let tcp = tcp {
            found.append((ClientEndpoint(address: tcp, dialect: .clash, secret: secret ?? ""), .commandLine))
        }
        return found
    }

    /// sing-box: `run -c <file>` (several allowed) or `-C <directory>`.
    static func singboxCommandLine(_ argv: [String], _ facts: DiscoveryFacts) -> [ClientEndpoint] {
        var files: [String] = []
        var directoryArgument: String?
        var workingDirectory: String?
        var index = 1
        while index < argv.count {
            let argument = argv[index]
            func value() -> String? { index + 1 < argv.count ? argv[index + 1] : nil }
            switch argument {
            case "-c", "--config": if let v = value() { files.append(v); index += 1 }
            case "-C", "--config-directory": if let v = value() { directoryArgument = v; index += 1 }
            case "-D", "--directory": if let v = value() { workingDirectory = v; index += 1 }
            default:
                if argument.hasPrefix("--config=") { files.append(String(argument.dropFirst("--config=".count))) }
                if argument.hasPrefix("--config-directory=") { directoryArgument = String(argument.dropFirst("--config-directory=".count)) }
                if argument.hasPrefix("--directory=") { workingDirectory = String(argument.dropFirst("--directory=".count)) }
            }
            index += 1
        }
        if let directoryArgument = directoryArgument.flatMap({ resolve($0, against: workingDirectory) }) {
            files += facts.list(directoryArgument).filter { $0.hasSuffix(".json") }.sorted().map { "\(directoryArgument)/\($0)" }
        }
        if files.isEmpty { files = ["config.json"] }
        return files.compactMap { resolve($0, against: workingDirectory) }
            .compactMap { read($0, facts) }
            .compactMap(SingboxSettings.endpoint)
    }

    /// Go's flag syntax: `-name value`, `--name value`, `-name=value`, `--name=value`. Booleans
    /// are not told apart from flags with values; only the names asked for are used.
    static func goFlags(_ argv: [String]) -> [String: String] {
        var flags: [String: String] = [:]
        var index = 1
        while index < argv.count {
            let argument = argv[index]
            index += 1
            guard argument.hasPrefix("-"), argument != "-", argument != "--" else { continue }
            let name = String(argument.drop(while: { $0 == "-" }))
            if let equals = name.firstIndex(of: "=") {
                flags[String(name[..<equals])] = String(name[name.index(after: equals)...])
                continue
            }
            guard ["d", "f", "ext-ctl", "ext-ctl-unix", "secret"].contains(name), index < argv.count else { continue }
            flags[name] = argv[index]
            index += 1
        }
        return flags
    }
}

// MARK: Settings files

/// The few top-level keys of a mihomo YAML file that say where its controller is. Only plain
/// `key: value` lines at the start of a line are read; nothing else of YAML is needed, and
/// nothing else is trusted.
enum MihomoSettings {
    struct Read: Equatable {
        var controller: String?
        var unixSocket: String?
        var secret: String?
    }

    static func read(_ text: String) -> Read {
        var result = Read()
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine)
            guard let first = line.first, first != " ", first != "\t", first != "#" else { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            let value = scalar(String(line[line.index(after: colon)...]))
            switch key {
            case "external-controller": result.controller = value
            case "external-controller-unix": result.unixSocket = value
            case "secret": result.secret = value
            default: continue
            }
        }
        return result
    }

    /// A YAML scalar written on one line: plain, 'single' or "double" quoted, with an optional
    /// trailing comment.
    static func scalar(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.isEmpty || text == "~" || text == "null" { return nil }
        if text.hasPrefix("\"") {
            var value = ""
            var escaped = false
            for character in text.dropFirst() {
                if escaped {
                    switch character {
                    case "n": value.append("\n")
                    case "t": value.append("\t")
                    default: value.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    return value
                } else {
                    value.append(character)
                }
            }
            return nil
        }
        if text.hasPrefix("'") {
            var value = ""
            var characters = Array(text.dropFirst())
            while !characters.isEmpty {
                let character = characters.removeFirst()
                if character == "'" {
                    if characters.first == "'" {
                        value.append("'")
                        characters.removeFirst()
                    } else {
                        return value
                    }
                } else {
                    value.append(character)
                }
            }
            return nil
        }
        var plain = text
        if let comment = plain.range(of: " #") { plain = String(plain[..<comment.lowerBound]) }
        plain = plain.trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : plain
    }

    static func endpoints(_ text: String, directory: String, _ facts: DiscoveryFacts) -> [ClientEndpoint] {
        let settings = read(text)
        var found: [ClientEndpoint] = []
        if let unix = settings.unixSocket.flatMap({ ClientDiscovery.resolve($0, against: directory) }),
           ClientDiscovery.trusted(socket: unix, facts) {
            found.append(ClientEndpoint(address: .unix(path: unix), dialect: .clash))
        }
        if let tcp = settings.controller.flatMap(LocalAddress.init(controller:)) {
            found.append(ClientEndpoint(address: tcp, dialect: .clash, secret: settings.secret ?? ""))
        }
        return found
    }
}

/// sing-box's JSON settings: `experimental.clash_api`.
enum SingboxSettings {
    static func endpoint(_ data: Data) -> ClientEndpoint? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let api = (root["experimental"] as? [String: Any])?["clash_api"] as? [String: Any],
              let text = api["external_controller"] as? String,
              let address = LocalAddress(controller: text) else { return nil }
        return ClientEndpoint(address: address, dialect: .clash, secret: (api["secret"] as? String) ?? "")
    }
}

/// FlClash keeps its settings as a JSON string under `flutter.config` in its preferences.
enum FlClashSettings {
    static func endpoint(_ plist: Data) -> ClientEndpoint? {
        guard let root = (try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil)) as? [String: Any],
              let json = root["flutter.config"] as? String,
              let config = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let patch = config["patchClashConfig"] as? [String: Any],
              let text = patch["external-controller"] as? String,
              let address = LocalAddress(controller: text) else { return nil }
        return ClientEndpoint(address: address, dialect: .clash, secret: (patch["secret"] as? String) ?? "")
    }
}

/// Surge: KDDefaults.plist names the profile; the profile's [General] section may enable the
/// HTTP API with `http-api = <key>@<host>:<port>` [需核实: secondary sources only].
enum SurgeSettings {
    static func profilePath(_ plist: Data) -> String? {
        guard let root = (try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil)) as? [String: Any],
              let directory = root["ConfigDirectoryPath"] as? String, directory.hasPrefix("/"),
              let name = root["SelectedConfigName"] as? String, !name.isEmpty, !name.contains("/") else { return nil }
        let base = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        return "\(base)/\(name).conf"
    }

    static func endpoint(_ profile: String) -> ClientEndpoint? {
        var inGeneral = false
        var api: String?
        var tls = false
        for rawLine in profile.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inGeneral = line.lowercased() == "[general]"
                continue
            }
            guard inGeneral, !line.hasPrefix("#"), !line.hasPrefix(";"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if key == "http-api" { api = value }
            if key == "http-api-tls" { tls = value.lowercased() == "true" }
        }
        // HTTPS with Surge's own certificate is not spoken here.
        guard !tls, let api = api, let at = api.lastIndex(of: "@") else { return nil }
        let key = String(api[..<at])
        guard !key.isEmpty, let address = LocalAddress(controller: String(api[api.index(after: at)...])) else { return nil }
        return ClientEndpoint(address: address, dialect: .surge, secret: key)
    }
}
