import CFNetwork
import CoreLocation
import Darwin
import Foundation
import SystemConfiguration
import ZCCore

/// Reads what the environment check looks at. Nothing here sends a packet: settings are read,
/// the socket list is read, and where traffic would go is found by asking the routing table
/// (a UDP socket that is connected but never written to). The facts carry names and stay in
/// memory; `EnvironmentCheck` turns them into conclusions.
///
/// Blocking (it runs two small system tools): call it off the main thread.
public enum EnvironmentProbe {
    /// Destinations for the route lookups: two well-known public addresses. Any address on the
    /// internet would do; nothing is sent to them.
    static let internetIPv4 = "1.1.1.1"
    static let internetIPv6 = "2606:4700:4700::1111"

    public static func collect() -> EnvironmentFacts {
        let system = standardSystemZone()
        let interfaces = InterfaceAddresses.read()
        // The first resolver as the system's DNS service sees it: its servers, and the interface
        // its queries are bound to (servers the network handed out are bound to it; servers set
        // by hand are not, and follow the routes). Without it, the dynamic store's list and routes.
        let resolver = EnvironmentParse.defaultResolver(scutilDNS: SystemFacts.run("/usr/sbin/scutil", ["--dns"]).output)
        let servers = resolver.map { $0.servers } ?? dnsServers()
        let bound = resolver?.boundInterface.map { EnvironmentParse.path(ofInterface: $0) }
        let automatic = automaticZone()
        return EnvironmentFacts(
            os: "\(SystemFacts.osVersionText()) (\(SystemFacts.osBuild()))",
            sip: SystemFacts.sip(),
            systemZone: system,
            storedCityZones: storedCityZones(),
            locationServices: CLLocationManager.locationServicesEnabled(),
            automaticZone: automatic.value,
            automaticZoneConfirmed: automatic.confirmed,
            proxy: proxy(),
            ipv4: route(to: internetIPv4, port: 443, interfaces: interfaces),
            ipv6: route(to: internetIPv6, port: 443, interfaces: interfaces),
            // A server on this Mac is `.local` whatever the binding (`EnvironmentParse.dnsPath`).
            dns: servers.map { server in
                EnvironmentParse.dnsPath(server: server, boundInterface: bound,
                                         route: { route(to: server, port: 53, interfaces: interfaces) })
            },
            dnsBound: bound != nil,
            fakeIPDNS: servers.contains(where: EnvironmentParse.isFakeIP),
            globalIPv6OutsideTunnel: interfaces.contains { entry in
                let kind = EnvironmentParse.path(ofInterface: entry.name)
                return (kind == .physical || kind == .unknown) && EnvironmentParse.isGlobalIPv6(entry.address)
            },
            uplinkHasIPv4: interfaces.contains { entry in
                let kind = EnvironmentParse.path(ofInterface: entry.name)
                return (kind == .physical || kind == .unknown) && EnvironmentParse.isRoutableIPv4(entry.address)
            },
            computerNameLooksPersonal: computerNameLooksPersonal())
    }

    // MARK: The zone and what the system keeps about the place

    /// The zone /etc/localtime links to, only when the link has the standard form. Unlike
    /// `SystemFacts.systemZone()` there is no fallback: an unusual link is itself a finding.
    static func standardSystemZone() -> ZoneID? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime"),
              let range = target.range(of: "/zoneinfo/") else { return nil }
        let name = String(target[range.upperBound...])
        return name.isEmpty ? nil : name
    }

    /// The "selected city" entries macOS keeps in the global preferences, in the domain of every
    /// user and in the user's own. Each one that exists gives its zone, or `nil` when no zone can
    /// be read from it. Measured on macOS 15, 26 and 27: the dictionary holds only an Apple Maps
    /// identifier of the place (`AppleMapID`), "new.selected_city" an encoded form of it, and the
    /// older array still holds coordinates, zone and city name.
    static func storedCityZones() -> [ZoneID?] {
        var zones: [ZoneID?] = []
        for user in [kCFPreferencesAnyUser, kCFPreferencesCurrentUser] {
            if let value = CFPreferencesCopyValue("com.apple.preferences.timezone.selected_city" as CFString,
                                                  kCFPreferencesAnyApplication, user, kCFPreferencesAnyHost) {
                zones.append((value as? [String: Any]).flatMap { EnvironmentParse.cityZone(selectedCity: $0) })
            }
            if CFPreferencesCopyValue("com.apple.preferences.timezone.new.selected_city" as CFString,
                                      kCFPreferencesAnyApplication, user, kCFPreferencesAnyHost) != nil {
                zones.append(nil)
            }
            if let value = CFPreferencesCopyValue("com.apple.TimeZonePref.Last_Selected_City" as CFString,
                                                  kCFPreferencesAnyApplication, user, kCFPreferencesAnyHost) {
                zones.append((value as? [Any]).flatMap { EnvironmentParse.cityZone(lastSelectedCity: $0) })
            }
        }
        return zones
    }

    /// "Set time zone automatically". Current systems keep it in timed's own preferences, which
    /// only root can read (measured on macOS 15, 26 and 27, where it said off while the older
    /// record in /Library/Preferences/com.apple.timezone.auto said on). Neither place is documented.
    static func automaticZone() -> (value: Bool?, confirmed: Bool) {
        let timed = "/private/var/db/timed/Library/Preferences/com.apple.timed.plist"
        if let data = FileManager.default.contents(atPath: timed),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let on = plist["TMAutomaticTimeZoneEnabled"] as? Bool {
            return (on, true)
        }
        if let value = CFPreferencesCopyValue("Active" as CFString, "com.apple.timezone.auto" as CFString,
                                              kCFPreferencesAnyUser, kCFPreferencesAnyHost),
           let on = value as? Bool {
            return (on, false)
        }
        return (nil, false)
    }

    // MARK: Where traffic goes

    /// The system proxy, and whether something listens where it points.
    static func proxy() -> EnvironmentFacts.Proxy {
        guard let settings = proxySettings() else { return .none }
        // Whether anything listens is only looked at when there is a proxy on this Mac.
        let local = !settings.automatic && settings.entries.contains { EnvironmentParse.isLoopback($0.host) }
        let check = local ? listeningCheck().check : { _ in false }
        return EnvironmentParse.proxy(entries: settings.entries, automatic: settings.automatic, isListening: check)
    }

    /// The system proxy as the settings have it: the entries that are on (web, secure web,
    /// SOCKS), whether auto-configuration (a script or discovery) is on, and the address of the
    /// script when one is on. Reading it touches nothing. `nil` when the system hands nothing over.
    static func proxySettings() -> (entries: [EnvironmentParse.ProxyEntry], automatic: Bool, scriptURL: String?)? {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return nil }
        func on(_ key: CFString) -> Bool { ((settings[key as String] as? NSNumber)?.intValue ?? 0) != 0 }
        func entry(_ enable: CFString, _ host: CFString, _ port: CFString) -> EnvironmentParse.ProxyEntry? {
            guard on(enable), let name = settings[host as String] as? String else { return nil }
            return EnvironmentParse.ProxyEntry(host: name, port: (settings[port as String] as? NSNumber)?.intValue ?? 0)
        }
        let entries = [
            entry(kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPProxy, kCFNetworkProxiesHTTPPort),
            entry(kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesHTTPSProxy, kCFNetworkProxiesHTTPSPort),
            entry(kCFNetworkProxiesSOCKSEnable, kCFNetworkProxiesSOCKSProxy, kCFNetworkProxiesSOCKSPort),
        ].compactMap { $0 }
        let script = on(kCFNetworkProxiesProxyAutoConfigEnable)
            ? settings[kCFNetworkProxiesProxyAutoConfigURLString as String] as? String : nil
        let automatic = on(kCFNetworkProxiesProxyAutoConfigEnable) || on(kCFNetworkProxiesProxyAutoDiscoveryEnable)
        return (entries, automatic, script)
    }

    /// How to tell whether something on this Mac accepts connections at an entry's address. The
    /// socket list comes first: reading it touches nothing. Where `netstat` prints no list at all
    /// (macOS 27.0.1 printed nothing, measured), a connection is tried on the loopback interface
    /// instead; it never leaves this Mac and is closed at once. `method` says which, for the tests.
    public static func listeningCheck() -> (method: String, check: (EnvironmentParse.ProxyEntry) -> Bool) {
        let netstat = SystemFacts.run("/usr/sbin/netstat", ["-an", "-p", "tcp"]).output
        if EnvironmentParse.isSocketList(netstat) {
            let ports = EnvironmentParse.listeningPorts(netstat: netstat)
            return ("socket-list", { ports.contains($0.port) })
        }
        return ("loopback-connection", { entry in
            let hosts = entry.host.lowercased() == "localhost" ? ["127.0.0.1", "::1"] : [entry.host]
            return hosts.contains { connects(to: $0, port: entry.port) }
        })
    }

    /// A TCP connection to an address on this Mac, given half a second. Only loopback addresses
    /// are ever tried.
    static func connects(to host: String, port: Int) -> Bool {
        guard (1...65_535).contains(port), EnvironmentParse.isLoopback(host) else { return false }
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0, let info = found else { return false }
        defer { freeaddrinfo(found) }
        let socket = Darwin.socket(info.pointee.ai_family, SOCK_STREAM, IPPROTO_TCP)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        let flags = fcntl(socket, F_GETFL, 0)
        guard flags >= 0, fcntl(socket, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        if connect(socket, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var waiting = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 500) == 1 else { return false }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(socket, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return false }
        return failure == 0
    }

    /// The DNS servers of the system's main resolver, as the system configuration has them.
    static func dnsServers() -> [String] {
        // "State:/Network/Global/DNS" and "ServerAddresses" are the documented strings behind
        // kSCDynamicStoreDomainState, kSCEntNetDNS and kSCPropNetDNSServerAddresses (what
        // `scutil --dns` shows as the first resolver).
        guard let store = SCDynamicStoreCreate(nil, "ZoneCloak" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any],
              let servers = value["ServerAddresses"] as? [String] else { return [] }
        return servers
    }

    /// The kind of interface traffic to `address` would leave through. A UDP socket is
    /// connected, which makes the kernel pick a route and a source address and sends nothing;
    /// the interface that holds the source address is the one the route goes out of.
    static func route(to address: String, port: UInt16, interfaces: [InterfaceAddresses.Entry]) -> EnvironmentFacts.Path {
        switch routeInterface(to: address, port: port, interfaces: interfaces) {
        case .noRoute: return .none
        case .unknown: return .unknown
        case .interface(let name): return EnvironmentParse.path(ofInterface: name)
        }
    }

    /// The interface traffic to the internet would leave by ("utun4", "en0"): the one for IPv4,
    /// and the one for IPv6 when there is no IPv4 route at all (the helper counts such a Mac as
    /// routed by its IPv6 route alone). `nil` when there is no route or it cannot be told.
    public static func internetInterface() -> String? {
        let interfaces = InterfaceAddresses.read()
        switch routeInterface(to: internetIPv4, port: 443, interfaces: interfaces) {
        case .interface(let name): return name
        case .unknown: return nil
        case .noRoute:
            guard case .interface(let name) = routeInterface(to: internetIPv6, port: 443, interfaces: interfaces) else { return nil }
            return name
        }
    }

    /// Whether traffic of `family` to the internet leaves by a tunnel right now: the route the
    /// kernel picks for the same address as `read()` (nothing is sent). `false` without a route.
    public static func internetGoesThroughTunnel(_ family: IPFamily) -> Bool {
        let address = family == .ipv6 ? internetIPv6 : internetIPv4
        guard case .interface(let name) = routeInterface(to: address, port: 443, interfaces: InterfaceAddresses.read()) else { return false }
        return EnvironmentParse.path(ofInterface: name) == .tunnel
    }

    /// Whether every way to the internet leaves by a tunnel: each family that has a route at all
    /// (IPv4 and IPv6) takes a tunnel interface, and at least one family has a route. A family
    /// whose route cannot be read counts against. For requests that must not leave outside the VPN
    /// whatever family the system picks for them (Happy Eyeballs prefers IPv6).
    public static func internetGoesOnlyThroughTunnel() -> Bool {
        let interfaces = InterfaceAddresses.read()
        var routed = false
        for address in [internetIPv4, internetIPv6] {
            switch routeInterface(to: address, port: 443, interfaces: interfaces) {
            case .noRoute: continue
            case .unknown: return false
            case .interface(let name):
                guard let name = name, EnvironmentParse.path(ofInterface: name) == .tunnel else { return false }
                routed = true
            }
        }
        return routed
    }

    /// Whether a question sent to the DNS server at `server` (numeric) would leave by a tunnel
    /// interface right now: the route the kernel picks for it, as the environment check classifies
    /// it (`route(to:port:interfaces:)`, nothing is sent). No route, a route that cannot be read,
    /// a physical, loopback or unknown interface: `false`. For the fake-IP probe (`AgentReads.probeDNS`).
    public static func dnsServerIsInTunnel(_ server: String) -> Bool {
        route(to: server, port: 53, interfaces: InterfaceAddresses.read()) == .tunnel
    }

    /// Whether the system's DNS is answered through the tunnel, for the updater (0.4.1): the
    /// default resolver as `collect()` reads it (`scutil --dns`, resolver #1: its servers and the
    /// interface it is bound to), each server classified as the environment check does, judged by
    /// `UpdateDNSGate` with the helper's word on a server on this Mac. `scutil` that fails gives
    /// "not through": without it a binding to Wi-Fi could not be seen. Blocking (it runs `scutil`).
    public static func dnsGoesThroughTunnel(helper: HelperStatus?, helperReachable: Bool) -> Bool {
        let scutil = SystemFacts.run("/usr/sbin/scutil", ["--dns"], timeout: 5)
        guard scutil.status == 0 else { return false }
        let interfaces = InterfaceAddresses.read()
        let resolver = EnvironmentParse.defaultResolver(scutilDNS: scutil.output)
        let servers = resolver.map { $0.servers } ?? dnsServers()
        let bound = resolver?.boundInterface.map { EnvironmentParse.path(ofInterface: $0) }
        return UpdateDNSGate.throughTunnel(servers: servers, bound: bound, route: { route(to: $0, port: 53, interfaces: interfaces) },
                                           helper: helper, helperReachable: helperReachable)
    }

    enum RouteAnswer: Equatable {
        case noRoute
        case unknown
        case interface(String?)
    }

    static func routeInterface(to address: String, port: UInt16, interfaces: [InterfaceAddresses.Entry]) -> RouteAnswer {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var found: UnsafeMutablePointer<addrinfo>?
        // Numeric only: no name is ever looked up here.
        guard getaddrinfo(address, String(port), &hints, &found) == 0, let info = found else { return .unknown }
        defer { freeaddrinfo(found) }
        let socket = Darwin.socket(info.pointee.ai_family, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return .unknown }
        defer { close(socket) }
        if connect(socket, info.pointee.ai_addr, info.pointee.ai_addrlen) != 0 {
            switch errno {
            case ENETUNREACH, EHOSTUNREACH, EADDRNOTAVAIL: return .noRoute
            default: return .unknown
            }
        }
        var local = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        guard named == 0, let source = InterfaceAddresses.numeric(&local, length) else { return .unknown }
        // A link-local source reaches nothing beyond the link: there is no way to the internet.
        // Unless the destination is on the link itself (a router's fe80:: address as DNS server):
        // then the interface it is on is the answer.
        let destination = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        if EnvironmentParse.isLinkLocal(source) && !EnvironmentParse.isLinkLocal(destination) { return .noRoute }
        return .interface(interfaces.first { $0.address == source }?.name)
    }

    // MARK: The computer's names

    static func computerNameLooksPersonal() -> Bool? {
        var names: [String] = []
        if let name = SCDynamicStoreCopyComputerName(nil, nil) { names.append(name as String) }
        if let name = SCDynamicStoreCopyLocalHostName(nil) { names.append(name as String) }
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 { names.append(String(cString: buffer)) }
        guard !names.isEmpty else { return nil }
        let user = NSUserName()
        let full = NSFullUserName()
        return names.contains { EnvironmentParse.nameLooksPersonal($0, userName: user, fullName: full) }
    }
}

/// The addresses of this Mac's interfaces, from getifaddrs.
public enum InterfaceAddresses {
    public struct Entry: Equatable {
        public var name: String
        /// Numeric, without a scope ("%en0").
        public var address: String
    }

    public static func read() -> [Entry] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var entries: [Entry] = []
        var cursor = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var storage = sockaddr_storage()
            let length = socklen_t(address.pointee.sa_len)
            withUnsafeMutableBytes(of: &storage) { target in
                target.copyMemory(from: UnsafeRawBufferPointer(start: address, count: Int(length)))
            }
            if let text = numeric(&storage, length) {
                entries.append(Entry(name: String(cString: current.pointee.ifa_name), address: text))
            }
        }
        return entries
    }

    /// The numeric form of a socket address, without a scope.
    static func numeric(_ storage: inout sockaddr_storage, _ length: socklen_t) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        let text = String(cString: host)
        return text.split(separator: "%", maxSplits: 1).first.map(String.init)
    }
}
