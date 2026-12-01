import Foundation

// The read-only control interface of the user's VPN client, for 0.3.0: which mode it is in,
// whether its TUN is on, which node carries traffic, and which chain a given connection took.
// The user gives the address and the secret (kept in the Keychain); nothing here reads a
// client's configuration files, and nothing is ever changed through the interface.
//
// mihomo (the core of Clash Verge, Clash Verge Rev, ClashX Meta, Mihomo Party, FlClash...)
// documents `Authorization: Bearer <secret>`, GET /configs (mode, tun, ports), GET /proxies
// (every group's `now`), GET /connections (`chains`, `rule`, `rulePayload`, `metadata`)
// [documented: MetaCubeX/Meta-Docs docs/api/index.en.md]. The exact shapes are read
// leniently: only the fields named there are used, and a field that is missing or of another
// type is "not known", never a guess. Whole responses as the clients send them are to be
// recorded by experiment K1 [需核实→K1].
//
// Node and group names are the user's data and often name places ("Tokyo 01"): they stay in
// memory, and nothing that leaves the process (reports, logs, files) carries them.

public enum ClientKind: String, Codable, Sendable, CaseIterable {
    case mihomo
}

/// Where the client's controller listens. Only an address on this Mac is accepted: the secret
/// goes with every request, and it must never leave the Mac.
public struct ClientEndpoint: Equatable, Sendable {
    public var kind: ClientKind
    public var host: String
    public var port: Int

    /// From what the user pastes: "127.0.0.1:9090", "http://127.0.0.1:9090", "localhost:9097",
    /// "[::1]:9090". `nil` for anything else (another machine, https, a path, no port).
    public init?(kind: ClientKind, address: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("http://") { text = String(text.dropFirst("http://".count)) }
        if text.hasSuffix("/") { text = String(text.dropLast()) }
        guard !text.isEmpty, !text.contains("/"), !text.contains("@"), !text.contains("?"), !text.contains("#") else { return nil }
        let host: String
        let portText: Substring
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            guard rest.hasPrefix(":") else { return nil }
            portText = rest.dropFirst()
        } else {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            host = String(parts[0])
            portText = parts[1]
        }
        guard let port = Int(portText), (1...65_535).contains(port), String(port) == portText,
              EnvironmentParse.isLoopback(host) else { return nil }
        self.kind = kind
        self.host = host.lowercased() == "localhost" ? "127.0.0.1" : host
        self.port = port
    }

    /// The address of a request, built from fixed paths only.
    public func url(_ path: ClientAPI.Path) -> String {
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "http://\(shownHost):\(port)\(path.rawValue)"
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

    /// Groups pick among members; everything else is a node or a built-in outbound.
    public var isGroup: Bool { ["selector", "urltest", "fallback", "loadbalance", "relay"].contains(type.lowercased()) }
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
    /// `nil` when the answer did not say.
    public var tunEnabled: Bool?
    /// The node global mode sends everything through, following `now` from the built-in GLOBAL
    /// group down nested groups. `nil` when it cannot be told (no GLOBAL group, a loop, a
    /// load-balancing group on the way).
    public var globalNode: String?

    public init(mode: ClientMode, tunEnabled: Bool?, globalNode: String?) {
        self.mode = mode
        self.tunEnabled = tunEnabled
        self.globalNode = globalNode
    }
}

public enum ClientAPI {
    /// The only requests ever sent: three reads.
    public enum Path: String, CaseIterable, Sendable {
        case configs = "/configs"
        case proxies = "/proxies"
        case connections = "/connections"
    }

    /// The headers of a request. The secret is only ever put here, never into an address.
    public static func headers(secret: String) -> [String: String] {
        var headers = ["Accept": "application/json"]
        if !secret.isEmpty { headers["Authorization"] = "Bearer \(secret)" }
        return headers
    }

    // MARK: Decoding

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// GET /configs: the mode and whether TUN is on. `nil` when the answer is not a JSON object.
    public static func decodeConfigs(_ data: Data) -> (mode: ClientMode, tunEnabled: Bool?)? {
        guard let root = object(data) else { return nil }
        let mode: ClientMode
        switch (root["mode"] as? String)?.lowercased() {
        case "global"?: mode = .global
        case "rule"?: mode = .rule
        case "direct"?: mode = .direct
        default: mode = .unknown
        }
        let tun = (root["tun"] as? [String: Any])?["enable"] as? Bool
        return (mode, tun)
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

    /// What the client is doing, from its /configs and /proxies answers.
    public static func state(configs: Data, proxies: Data) -> ClientState? {
        guard let config = decodeConfigs(configs) else { return nil }
        let table = decodeProxies(proxies)
        return ClientState(mode: config.mode, tunEnabled: config.tunEnabled,
                           globalNode: table.flatMap { resolve("GLOBAL", in: $0) })
    }

    /// Whether a connection to `host` went through a node and not out directly: the chain the
    /// client lists for it ends in something other than its built-in DIRECT (or REJECT)
    /// outbound. `nil` when no such connection is listed (it may be over already).
    public static func wentThroughNode(host: String, in connections: [ClientConnection], proxies: [String: ClientProxy]) -> Bool? {
        let wanted = host.lowercased()
        let matching = connections.filter { $0.host?.lowercased() == wanted }
        guard !matching.isEmpty else { return nil }
        // Read the same whichever end of the chain the client lists first: any built-in outbound
        // in it means the connection did not go through a node.
        func builtIn(_ name: String) -> Bool {
            let kind = proxies[name]?.type.lowercased() ?? name.lowercased()
            return ["direct", "reject", "reject-drop", "pass", "compatible"].contains(kind)
        }
        return matching.allSatisfy { !$0.chains.isEmpty && !$0.chains.contains(where: builtIn) }
    }
}
