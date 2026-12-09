import Darwin
import Foundation
import ZCCore
import ZCMac

/// `zonecloak probe-routes [DESTINATION...]`: for the test scripts. For each destination (by
/// default: the IPv4 and IPv6 default routes, every server of the system's first resolver, and
/// the two internet addresses the environment check looks up), one JSON line: the interface the
/// routing-socket lookup found (`lookup`, the kernel's answer as it is), what the environment check
/// takes it to mean (`meaning`), the interface `route -n get` names (`route`, `null` when its
/// output could not be read; then `routeOutput` holds it) and whether the two agree (`agree`, `null`
/// when there is nothing to compare). Answered by this process itself; the app is not involved.
///
/// For the two internet addresses only, `connected` is what 0.4.1's way of finding a route gave: a
/// UDP socket connected (nothing is sent) and the interface holding its source address. That way
/// is kept here, for the comparison, and nowhere else: connecting a socket to an address on the
/// local network is what set off macOS's Local Network prompt, so it is never done for a DNS
/// server or any destination given on the command line (docs/DESIGN.md, "Route lookups").
enum ProbeRoutes {
    static let internet = ["1.1.1.1", "2606:4700:4700::1111"]

    static func run(_ arguments: [String]) -> Never {
        let given = Array(arguments.dropFirst())
        guard given.count <= 16, given.allSatisfy({ RouteSocket.target($0) != nil }) else {
            FileHandle.standardError.write(Data("usage: zonecloak probe-routes [default|default6|ADDRESS...]\n".utf8))
            exit(2)
        }
        var destinations = given
        if destinations.isEmpty {
            let scutil = SystemFacts.run("/usr/sbin/scutil", ["--dns"], timeout: 5)
            let servers = EnvironmentParse.defaultResolver(scutilDNS: scutil.output)?.servers ?? []
            destinations = ["default", "default6"] + servers.prefix(8) + internet
        }
        let interfaces = InterfaceAddresses.read()
        for destination in destinations {
            print(line(destination, interfaces: interfaces))
        }
        exit(0)
    }

    static func line(_ destination: String, interfaces: [InterfaceAddresses.Entry]) -> String {
        var out: [String: Any] = ["destination": destination]
        guard let target = RouteSocket.target(destination) else {
            out["lookup"] = "unknown"
            return json(out)
        }
        let lookup = RouteSocket.lookup(target)
        let seen = RouteQuery.observed(writeError: lookup.writeError, reply: lookup.reply, nameOfIndex: RouteSocket.name(ofIndex:))
        out["lookup"] = word(seen)
        out["meaning"] = word(RouteQuery.answer(writeError: lookup.writeError, reply: lookup.reply, target: target,
                                                interfaces: interfaces.map { (name: $0.name, address: $0.address) },
                                                nameOfIndex: RouteSocket.name(ofIndex:)))
        if let reply = lookup.reply {
            out["flags"] = String(reply.flags, radix: 16)
        } else if let error = lookup.writeError {
            out["writeError"] = Int(error)
        }
        // route(8) as a person would run it: -inet6 for IPv6, "default" for the default routes.
        var routeArguments = ["-n", "get"]
        if target.family == .ipv6 { routeArguments.append("-inet6") }
        routeArguments.append(destination == "default6" ? "default" : destination)
        let route = SystemFacts.run("/sbin/route", routeArguments, timeout: 5)
        if let named = RouteQuery.routeGetInterface(route.output) {
            out["route"] = word(named)
            out["agree"] = word(named) == word(seen)
        } else {
            out["route"] = NSNull()
            out["agree"] = NSNull()
            out["routeOutput"] = String(route.output.prefix(400))
        }
        if internet.contains(destination) {
            out["connected"] = connectedInterface(destination, interfaces: interfaces)
        }
        return json(out)
    }

    static func word(_ answer: RouteQuery.Answer) -> String {
        switch answer {
        case .noRoute: return "none"
        case .unknown: return "unknown"
        case .interface(let name): return name ?? "unnamed"
        }
    }

    /// 0.4.1's lookup, for a public address only: a UDP socket connected to it (which sends
    /// nothing), its source address, and the interface that holds that address.
    static func connectedInterface(_ address: String, interfaces: [InterfaceAddresses.Entry]) -> String {
        guard internet.contains(address) else { return "not asked" }
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, "443", &hints, &found) == 0, let info = found else { return "unknown" }
        defer { freeaddrinfo(found) }
        let socketFD = Darwin.socket(info.pointee.ai_family, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else { return "unknown" }
        defer { close(socketFD) }
        if connect(socketFD, info.pointee.ai_addr, info.pointee.ai_addrlen) != 0 {
            return errno == ENETUNREACH || errno == EHOSTUNREACH || errno == EADDRNOTAVAIL ? "none" : "unknown"
        }
        var local = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        guard named == 0 else { return "unknown" }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return "unknown" }
        let source = String(cString: host).split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
        return interfaces.first { $0.address == source }?.name ?? "unnamed"
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
