import Foundation

// The read-only control interface of the user's VPN client, for 0.3.0: which mode it is in,
// whether its TUN is on, which node carries traffic, and which chain a given connection took.
// ZoneCloak finds the interface itself (ClientDiscovery.swift); nothing is ever changed through
// it, and only the reads named in `ClientAPI.Path` are ever sent.
//
// Two dialects:
// - The Clash API, spoken by mihomo (the core of Clash Verge Rev, ClashX Meta, Clash Party,
//   FlClash, Clash Nyanpasu) and by sing-box's `clash_api` option (Hiddify, v2rayN, sing-box):
//   `Authorization: Bearer <secret>`, GET /version, /configs (mode, tun), /proxies (every group's
//   `now`), /connections (`chains`, `rule`, `metadata`) [documented: MetaCubeX/Meta-Docs
//   docs/api/index.en.md; sing-box experimental/clashapi, read at v1.14.6]. A Unix socket
//   (`external-controller-unix`) needs no secret [source: mihomo hub/route/server.go, v1.19.34].
//   sing-box answers /configs with `tun: null` and its mode in capitals ("Rule", "Global"). Its
//   mode is a label its own rules compare with, and `mode-list` lists the default label and the
//   labels they use (`ClientAPI.modeDecidesRouting`).
// - Surge's HTTP API: `X-Key: <key>`, GET /v1/outbound → {"mode": "direct" | "proxy" | "rule"}
//   [secondary sources only; 需核实].
//
// The exact shapes are read leniently: only the fields named here are used, and a field that is
// missing or of another type is "not known", never a guess. Whole answers from a real mihomo are
// recorded by experiment K1.
//
// Node and group names are the user's data and often name places ("Tokyo 01"); secrets are
// credentials. Both stay in memory: nothing that leaves the process (reports, logs, files)
// carries them.

/// The language a control interface speaks.
public enum ClientDialect: String, Codable, Sendable {
    case clash
    case surge
}

/// A control interface found on this Mac, with what it takes to use it.
public struct ClientEndpoint: Hashable, Sendable {
    public var address: LocalAddress
    public var dialect: ClientDialect
    /// Empty when none is needed (a Unix socket, or a controller without a secret).
    public var secret: String

    public init(address: LocalAddress, dialect: ClientDialect, secret: String = "") {
        self.address = address
        self.dialect = dialect
        self.secret = secret
    }

    /// The headers of a request. The secret is only ever put here, never into a path.
    public var headers: [String: String] {
        var headers = ["Accept": "application/json"]
        guard !secret.isEmpty else { return headers }
        switch dialect {
        case .clash: headers["Authorization"] = "Bearer \(secret)"
        case .surge: headers["X-Key"] = secret
        }
        return headers
    }
}

/// How the client routes traffic.
public enum ClientMode: String, Codable, Sendable {
    /// Every connection goes through the selected node.
    case global
    /// Rules decide per connection: some may go direct.
    case rule
    /// Nothing goes through a node.
    case direct
    case unknown
}

/// The program behind a Clash API, from GET /version.
public enum ClientCore: String, Codable, Sendable {
    case mihomo
    case singbox
    /// Another program speaking the Clash API (Clash Premium, Stash, ...).
    case otherClash
    case surge
    /// No Clash API at all: a VPN with its own daemon, read through its own tool (`DaemonVPNProbe`).
    case daemonVPN
}

/// One proxy or group as GET /proxies lists it (only the fields used).
public struct ClientProxy: Equatable, Sendable {
    public var name: String
    public var type: String
    /// The selected member of a group (absent for plain nodes and load-balancing groups).
    public var now: String?
    public var members: [String]

    public init(name: String, type: String, now: String? = nil, members: [String] = []) {
        self.name = name
        self.type = type
        self.now = now
        self.members = members
    }

    /// Groups pick among members; everything else is a node or a built-in outbound. sing-box
    /// calls its groups Selector and URLTest, Hiddify adds Balancer.
    public var isGroup: Bool {
        ["selector", "urltest", "fallback", "loadbalance", "relay", "balancer"].contains(type.lowercased())
    }
}

/// One connection as GET /connections lists it (only the fields used).
public struct ClientConnection: Equatable, Sendable {
    public var host: String?
    public var destinationIP: String?
    /// As the client lists it: the node first, the group the rule chose last.
    public var chains: [String]
    public var rule: String?
    public var rulePayload: String?
    public var process: String?
}

/// What the client says about itself, put together from its answers.
public struct ClientState: Equatable, Sendable {
    public var mode: ClientMode
    /// `nil` when the answer did not say (sing-box never does).
    public var tunEnabled: Bool?
    /// The TUN interface the client says it uses ("utun1024"), when it says.
    public var tunDevice: String?
    /// The node global mode sends everything through, following `now` from the built-in GLOBAL
    /// group down nested groups. `nil` when it cannot be told (no GLOBAL group, a loop, a
    /// load-balancing group on the way).
    public var globalNode: String?
    /// GLOBAL ends at the built-in DIRECT (or REJECT) outbound: in global mode nothing goes
    /// through a node.
    public var globalEndsDirect: Bool

    public init(mode: ClientMode, tunEnabled: Bool?, tunDevice: String? = nil, globalNode: String?, globalEndsDirect: Bool = false) {
        self.mode = mode
        self.tunEnabled = tunEnabled
        self.tunDevice = tunDevice
        self.globalNode = globalNode
        self.globalEndsDirect = globalEndsDirect
    }

    /// Whether the client says that every connection it takes goes through a node: global mode,
    /// with GLOBAL not ending at DIRECT. In every other mode some connections, or all, may leave
    /// directly: what the lock calls clientNotGlobal, and what stops the exit checks
    /// (`ExitFollow.requestsAllowed`).
    public var sendsEverythingThroughANode: Bool { mode == .global && !globalEndsDirect }
}

public enum ClientAPI {
    /// The only requests ever sent: reads.
    public enum Path: String, CaseIterable, Sendable {
        case version = "/version"
        case configs = "/configs"
        case proxies = "/proxies"
        case connections = "/connections"
        case surgeOutbound = "/v1/outbound"
    }

    // MARK: Decoding

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// GET /version: which program answers. `nil` when the answer is not a Clash API's.
    public static func decodeVersion(_ data: Data) -> ClientCore? {
        guard let root = object(data), let version = root["version"] as? String else { return nil }
        if version.lowercased().hasPrefix("sing-box") { return .singbox }
        if root["meta"] as? Bool == true { return .mihomo }
        return .otherClash
    }

    /// GET /configs: the mode, whether TUN is on, and its interface. `nil` when the answer is not
    /// a JSON object.
    public static func decodeConfigs(_ data: Data) -> (mode: ClientMode, tunEnabled: Bool?, tunDevice: String?)? {
        guard let root = object(data) else { return nil }
        let tun = root["tun"] as? [String: Any]
        let device = (tun?["device"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (mode(root["mode"]), tun?["enable"] as? Bool, device)
    }

    /// GET /configs: the ports on which the core takes connections to proxy, the ones a system
    /// proxy entry can point at: `port` (HTTP), `socks-port` and `mixed-port` (both). mihomo
    /// reports the ports its listeners are bound to at that moment and 0 for a listener it does
    /// not have [source: mihomo hub/executor/executor.go `GetGeneral` and listener/listener.go
    /// `GetPorts`, read at v1.19.34]; sing-box always sends 0 [source: sing-box
    /// experimental/clashapi/configs.go, read at v1.14.6]. The ports of mihomo's `listeners:`
    /// section are not in the answer.
    public static func decodeProxyPorts(_ data: Data) -> Set<Int> {
        guard let root = object(data) else { return [] }
        return Set(["port", "socks-port", "mixed-port"].compactMap { root[$0] as? Int }.filter { (1...65_535).contains($0) })
    }

    private static func mode(_ value: Any?) -> ClientMode {
        switch (value as? String)?.lowercased() {
        case "global"?: return .global
        case "rule"?: return .rule
        case "direct"?: return .direct
        default: return .unknown
        }
    }

    /// sing-box's GET /configs: the modes it can be switched between ("mode-list"), as it lists
    /// them. `nil` when the answer does not list them: sing-box lists them from 1.10.3 on.
    public static func decodeModeList(_ data: Data) -> [String]? {
        guard let root = object(data), let list = root["mode-list"] as? [Any] else { return nil }
        return list.compactMap { $0 as? String }
    }

    /// Whether the mode a core reports decides where its traffic goes. mihomo's modes, like the
    /// other cores', are built in: global mode sends every connection through the selected node.
    /// sing-box's mode is only a label that its own `clash_mode` rules compare with, ignoring
    /// case. `mode-list` holds the labels its route and DNS rules use and, before them, the
    /// default label when no rule uses it: `clash_api.default_mode`, or "Rule" when the settings
    /// name none [source: sing-box experimental/clashmode/mode_list.go `CalculateModeList` and
    /// manager.go `NewManager`, read at v1.14.6]. Without a "global" label in the list there is no
    /// global mode to switch to, and "Rule" says nothing about routing: read as rule mode, it
    /// would keep the protected apps frozen for good and advise a switch the client does not have
    /// (Hiddify writes no such rules, and its ["Rule"] is that default alone: field review VC-4).
    /// A sing-box that does not list its modes cannot show that it has one either.
    ///
    /// A known limit: "Global" in the list does not prove that a rule uses it. A sing-box set to
    /// `default_mode: "Global"` with no `clash_mode` rules lists it too, and is read as global
    /// mode although the label routes nothing there. The lock loses nothing by it: global mode
    /// adds no reason, as an answer that is not understood adds none, and the path and the exit
    /// are judged on their own either way.
    public static func modeDecidesRouting(core: ClientCore, configs: Data) -> Bool {
        guard core == .singbox else { return true }
        return decodeModeList(configs)?.contains { $0.lowercased() == "global" } ?? false
    }

    /// Surge's GET /v1/outbound: {"mode": "direct" | "proxy" | "rule"}; "proxy" is Surge's
    /// global mode [需核实: secondary sources only].
    public static func decodeSurgeOutbound(_ data: Data) -> ClientMode? {
        guard let root = object(data), let text = root["mode"] as? String else { return nil }
        switch text.lowercased() {
        case "proxy": return .global
        case "rule": return .rule
        case "direct": return .direct
        default: return .unknown
        }
    }

    /// GET /proxies: every proxy and group by name. Entries without a name of their own take the
    /// key's. `nil` when the answer has no `proxies` object.
    public static func decodeProxies(_ data: Data) -> [String: ClientProxy]? {
        guard let root = object(data), let table = root["proxies"] as? [String: Any] else { return nil }
        var proxies: [String: ClientProxy] = [:]
        for (key, value) in table {
            guard let entry = value as? [String: Any] else { continue }
            let name = (entry["name"] as? String) ?? key
            proxies[key] = ClientProxy(name: name, type: (entry["type"] as? String) ?? "",
                                       now: entry["now"] as? String, members: (entry["all"] as? [String]) ?? [])
        }
        return proxies
    }

    /// The node a group ends at: `now` is followed from group to group. `nil` when it cannot be
    /// told: an unknown name, a group with no selection (load balancing), or a loop.
    public static func resolve(_ start: String, in proxies: [String: ClientProxy]) -> String? {
        var name = start
        var seen: Set<String> = []
        while let proxy = proxies[name] {
            guard proxy.isGroup else { return proxy.name }
            guard seen.insert(name).inserted, let next = proxy.now, !next.isEmpty else { return nil }
            name = next
        }
        return nil
    }

    /// GET /connections: each connection's destination, chain and rule.
    public static func decodeConnections(_ data: Data) -> [ClientConnection]? {
        guard let root = object(data) else { return nil }
        // A client with no connections may send null for the list.
        guard let list = root["connections"] as? [[String: Any]] else {
            return root["connections"] is NSNull || root["connections"] == nil ? [] : nil
        }
        return list.map { entry in
            let metadata = entry["metadata"] as? [String: Any] ?? [:]
            func text(_ key: String) -> String? {
                guard let value = metadata[key] as? String, !value.isEmpty else { return nil }
                return value
            }
            return ClientConnection(host: text("host"), destinationIP: text("destinationIP"),
                                    chains: (entry["chains"] as? [String]) ?? [],
                                    rule: entry["rule"] as? String, rulePayload: entry["rulePayload"] as? String,
                                    process: text("process"))
        }
    }

    /// What the client is doing, from its /configs and /proxies answers. `core`, when known, is
    /// whose answers they are.
    public static func state(configs: Data, proxies: Data?, core: ClientCore? = nil) -> ClientState? {
        guard let config = decodeConfigs(configs) else { return nil }
        var node: String?
        var endsDirect = false
        if let table = proxies.flatMap(decodeProxies), let end = resolve("GLOBAL", in: table) {
            if isBuiltIn(end, in: table) {
                // sing-box's GLOBAL is a group of its Clash API alone: its `now` is the default
                // outbound (route.final), not where its global mode sends traffic (that is where its
                // `clash_mode: global` rule says). Its ending at DIRECT says nothing about global
                // mode there, and taken for a direct global mode it would hold the apps for good
                // with advice already followed. Whether the exit check itself went straight out is
                // still told by the client's connection list.
                endsDirect = core != .singbox
            } else {
                node = end
            }
        }
        return ClientState(mode: config.mode, tunEnabled: config.tunEnabled, tunDevice: config.tunDevice,
                           globalNode: node, globalEndsDirect: endsDirect)
    }

    /// The outbounds every client has built in, none of which is a node: by type, or by name
    /// when the table does not list it.
    static func isBuiltIn(_ name: String, in proxies: [String: ClientProxy]) -> Bool {
        let kind = proxies[name]?.type.lowercased() ?? name.lowercased()
        return ["direct", "reject", "reject-drop", "pass", "compatible", "block", "dns"].contains(kind)
    }

    /// Whether a connection to `host` went through a node and not out directly: the chain the
    /// client lists for it holds nothing but nodes and groups. `nil` when no such connection is
    /// listed (it may be over already).
    public static func wentThroughNode(host: String, in connections: [ClientConnection], proxies: [String: ClientProxy]) -> Bool? {
        let wanted = host.lowercased()
        let matching = connections.filter { $0.host?.lowercased() == wanted }
        guard !matching.isEmpty else { return nil }
        // Read the same whichever end of the chain the client lists first: any built-in outbound
        // in it means the connection did not go through a node.
        return matching.allSatisfy { !$0.chains.isEmpty && !$0.chains.contains(where: { isBuiltIn($0, in: proxies) }) }
    }
}
