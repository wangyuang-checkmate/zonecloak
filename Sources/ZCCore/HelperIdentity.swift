import Foundation

// Which running programs are the VPN client's (0.3.0, spec v2 §2.5 and §2.6), as the root helper
// tells them: by code identity, never by a process name alone.
//
// - A program is the client's when its executable lies inside the bundle of a client the
//   catalogue knows (the bundle's identifier is one of `ClientCatalog`'s), or when it is a
//   catalogued core binary: a file named like one of the catalogue's cores, at a place only root
//   can have put it (the file and every folder above it root's, not writable by group or others,
//   no symbolic link on the way). A name alone would let any program the user starts claim to be
//   the client.
// - The DNS server on this Mac is the client's ("local resolver is the client") only when every
//   socket that can receive the queries (bound to the resolver's address or to the wildcard
//   address, on port 53) belongs to a root process that is the client's by the rule above, and
//   there is at least one. A process of the user may bind the wildcard address on port 53 (only a
//   specific address below 1024 needs root), so one such socket, or any socket of another program,
//   leaves the question open. And the client must answer in fake-IP mode (the agent's probe):
//   otherwise it resolves names outside the VPN.
// - A VPN client's main process (the bundle's own executable, started by launchd) keeps its
//   resource coalition out of every freeze: the client's window may be a web view whose processes
//   run from /System in that coalition. A coalition that also holds a protected app's main process
//   is not kept out: the client was started from inside that app, and its exclusion would take
//   the protected app's own processes with it.
//
// Nothing here prints a path or a name.

/// What the helper read about one file on the way to a program, for the root-only rule.
public struct FileOwnership: Equatable, Sendable {
    public var uid: UInt32
    /// st_mode.
    public var mode: UInt32
    public var isSymbolicLink: Bool

    public init(uid: UInt32, mode: UInt32, isSymbolicLink: Bool) {
        self.uid = uid
        self.mode = mode
        self.isSymbolicLink = isSymbolicLink
    }
}

/// One socket bound on port 53 of this Mac, as root reads it (libproc).
public struct ResolverListener: Equatable, Sendable {
    public var pid: Int32
    public var uid: UInt32
    /// The local address as text: "127.0.0.1", "0.0.0.0", "::1", "::".
    public var address: String
    public var udp: Bool
    /// The program is the client's (`ClientIdentity.isClientCode`).
    public var isClientCode: Bool
    /// The program is the daemon of a VPN with its own daemon (`ClientIdentity.isDaemonVPNCode`).
    public var isDaemonVPN: Bool

    public init(pid: Int32, uid: UInt32, address: String, udp: Bool, isClientCode: Bool, isDaemonVPN: Bool = false) {
        self.pid = pid
        self.uid = uid
        self.address = address
        self.udp = udp
        self.isClientCode = isClientCode
        self.isDaemonVPN = isDaemonVPN
    }
}

public enum ClientIdentity {
    /// The bundle an executable lies in: the outermost "<name>.app" folder whose next component is
    /// Contents (a core inside the client's bundle counts for the client, a helper app nested in
    /// it too). `nil` for a path outside any bundle, or one that is not a plain absolute path.
    public static func bundle(ofExecutable path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let components = Array(parts)
        for index in components.indices.dropLast() where components[index].hasSuffix(".app") && components[index].count > 4
            && components[index + 1] == "Contents" && index + 2 < components.count {
            return "/" + components[...index].joined(separator: "/")
        }
        return nil
    }

    /// Whether a bundle identifier is one of a client the catalogue knows (compared without regard
    /// to case, as the system does).
    public static func isClientBundleID(_ identifier: String?) -> Bool {
        guard let id = identifier?.lowercased(), !id.isEmpty else { return false }
        return ClientCatalog.all.contains { client in client.bundleIDs.contains { $0.lowercased() == id } }
    }

    /// The core names the catalogue knows, by the bytes the kernel keeps; ClashX Meta's core, which
    /// is named after its helper, by that prefix.
    static func isCoreName(_ fileName: String) -> Bool {
        if fileName.hasPrefix("com.metacubex.ClashX.ProxyConfigHelper") { return true }
        let kernel = FreezeScope.kernelName(fileName)
        return FreezeScope.clientCoreNames.contains { FreezeScope.kernelName($0) == kernel }
    }

    /// Whether only root can have put the file at `path`: the file and every folder above it
    /// root's, not writable by group or others, and none of them a symbolic link. `stat` reads one
    /// path without following a final link (lstat); `nil` when it cannot.
    public static func isRootOnly(_ path: String, stat: (String) -> FileOwnership?) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        var prefixes = ["/"]
        var current = ""
        for part in parts {
            current += "/" + part
            prefixes.append(current)
        }
        return prefixes.allSatisfy { prefix in
            guard let info = stat(prefix) else { return false }
            return info.uid == 0 && (info.mode & 0o022) == 0 && !info.isSymbolicLink
        }
    }

    /// Whether the program at `executable` is the VPN client's: inside the bundle of a catalogued
    /// client (`bundleID` reads a bundle's identifier from its Info.plist, `nil` when it cannot),
    /// or a catalogued core binary where only root can have put it.
    public static func isClientCode(executable: String?, bundleID: (String) -> String?, stat: (String) -> FileOwnership?) -> Bool {
        guard let path = executable else { return false }
        if let bundle = bundle(ofExecutable: path), isClientBundleID(bundleID(bundle)) { return true }
        guard let name = path.split(separator: "/").last.map(String.init), isCoreName(name) else { return false }
        return isRootOnly(path, stat: stat)
    }

    /// Whether the DNS server at `resolvers` (the loopback addresses among the system's DNS servers)
    /// is the client's, as far as the sockets show (see the top of this file). `nil` when there is
    /// no loopback resolver to ask about.
    public static func resolverOwnerIsClient(resolvers: [String], listeners: [ResolverListener]) -> Bool? {
        let addresses = Set(resolvers.compactMap(loopbackAddress))
        guard !addresses.isEmpty else { return nil }
        let wildcards = Set(addresses.map { $0.contains(":") ? "::" : "0.0.0.0" }).union(["::"])
        let receiving = listeners.filter { addresses.contains(normalized($0.address)) || wildcards.contains(normalized($0.address)) }
        // At least one socket on each resolver's own address or a wildcard, and all of them the client's,
        // in root's processes.
        guard receiving.contains(where: \.udp) else { return false }
        return receiving.allSatisfy { $0.uid == 0 && $0.isClientCode }
    }

    /// A loopback address as the sockets name it, `nil` for any other.
    static func loopbackAddress(_ text: String) -> String? {
        let bare = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        guard EnvironmentParse.isLoopback(bare) else { return nil }
        return normalized(bare)
    }

    static func normalized(_ text: String) -> String {
        guard let address = IPAddress(text) else { return text.lowercased() }
        switch address.family {
        case .ipv4: return address.bytes.map(String.init).joined(separator: ".")
        case .ipv6:
            if address.bytes == [UInt8](repeating: 0, count: 16) { return "::" }
            if address.bytes == [UInt8](repeating: 0, count: 15) + [1] { return "::1" }
            return text.lowercased()
        }
    }

    /// The coalitions to keep out of every freeze: those of the running VPN clients' main
    /// processes (`clientMainExecutables`: each catalogued client bundle's own executable, as the
    /// helper read it), started by launchd, unless the coalition also holds a protected app's main
    /// process.
    public static func excludedCoalitions(table: [ProcessEntry], clientMainExecutables: Set<String>,
                                          protectedApps: [ProtectedApp]) -> Set<UInt64> {
        let protectedExecutables = Set(protectedApps.compactMap(\.resolvedExecutable).map(foldedPath))
        let clients = Set(clientMainExecutables.map(foldedPath))
        var excluded: Set<UInt64> = []
        var held: Set<UInt64> = []
        for entry in table {
            guard let coalition = entry.coalition, coalition != 0, let path = entry.executablePath.map(foldedPath) else { continue }
            if protectedExecutables.contains(path) { held.insert(coalition) }
            if clients.contains(path), entry.ppid == 1 { excluded.insert(coalition) }
        }
        return excluded.subtracting(held)
    }

    /// The bundles of the running catalogued clients, kept out of every freeze by path.
    public static func clientBundles(table: [ProcessEntry], bundleID: (String) -> String?) -> [String] {
        var bundles: Set<String> = []
        var looked: Set<String> = []
        for entry in table {
            guard let path = entry.executablePath, let bundle = bundle(ofExecutable: path), looked.insert(bundle).inserted else { continue }
            if isClientBundleID(bundleID(bundle)) { bundles.insert(bundle) }
        }
        return bundles.sorted()
    }

    /// Paths as macOS volumes compare them: without regard to case.
    static func foldedPath(_ path: String) -> String { path.lowercased() }
}
