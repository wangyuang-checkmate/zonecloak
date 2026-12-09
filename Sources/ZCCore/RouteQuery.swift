import Foundation

/// Where traffic to an address would leave, asked of the kernel's routing table through the
/// routing socket (route(4)): one `RTM_GET` message written, its reply read. No socket is
/// connected to the destination and nothing is sent anywhere, so a lookup for an address on the
/// local network (a router as DNS server) is not "finding devices on local networks" and does not
/// set off macOS's Local Network privacy prompt, as the UDP `connect()` of 0.4.1 did (docs/DESIGN.md).
///
/// This file holds the bytes and their meaning; `RouteSocket` in ZCMac writes and reads them.
///
/// Layouts from xnu's bsd/net/route.h, bsd/net/if_dl.h and bsd/netinet/in.h [checked against the
/// sources of xnu and of route(8) in network_cmds]:
/// - `struct rt_msghdr` (92 bytes on every Mac ZoneCloak runs on): `u_short rtm_msglen; u_char
///   rtm_version; u_char rtm_type; u_short rtm_index;` two bytes of padding, `int rtm_flags;
///   int rtm_addrs; pid_t rtm_pid; int rtm_seq; int rtm_errno; int rtm_use; u_int32_t rtm_inits;
///   struct rt_metrics rtm_rmx;` (14 words). Host byte order: little-endian.
/// - After it, one socket address for each bit of `rtm_addrs`, lowest bit first, each taking its
///   `sa_len` rounded up to a multiple of four (`ROUNDUP32` in xnu's rtsock.c, `ROUNDUP` with
///   `sizeof(uint32_t)` in route(8)); a length of zero takes four bytes.
/// - `sockaddr_in` (16 bytes, AF_INET 2), `sockaddr_in6` (28 bytes, AF_INET6 30 on Darwin: the
///   address at byte 8, the scope id at 24), `sockaddr_dl` (AF_LINK 18: index at 2, type at 4,
///   name length at 5, link address length at 6, the name from byte 8, at least 20 bytes).
///
/// The request is the one `route -n get` writes: the destination and an empty `sockaddr_dl` under
/// `RTA_IFP`, which makes the kernel answer with the route's interface (`RTA_IFP`) and its address
/// (`RTA_IFA`). For the default route, a netmask of length zero as well. A link-local destination
/// carries its interface in the address's second group (the KAME form), which the kernel moves to
/// the scope id. The kernel answers the sender with its own message, `rtm_pid` and `rtm_seq` filled
/// in; it sends every `RTM_GET` to every other routing socket too (the helper's among them:
/// `RouteMessage` does not count lookups).
public enum RouteQuery {
    /// What a lookup says. The same three answers the connected UDP socket of 0.4.1 gave.
    public enum Answer: Equatable, Sendable {
        /// There is no route: nothing of this kind leaves at all.
        case noRoute
        /// The lookup could not be made or read.
        case unknown
        /// The route's interface ("en0", "utun4"); `nil` when it has no name that could be read.
        case interface(String?)
    }

    /// What is looked up.
    public enum Target: Equatable, Sendable {
        /// One address. `scope` is the interface index of a link-local IPv6 address (0: none).
        case host(IPAddress, scope: UInt32)
        /// The default route of a family, as `route get default` looks it up (0/0, not the
        /// longest match for 0.0.0.0: a client's 0/1 route is not the default route).
        case defaultRoute(IPFamily)

        /// "default", "default6", or a numeric address, IPv6 optionally with "%" and an interface
        /// (its name, as `scutil --dns` writes a router's address, or its index). Never a name to
        /// look up: anything else is `nil`, as is a scope naming an interface that is not there.
        public init?(text: String, scopeIndex: (String) -> UInt32?) {
            if text == "default" { self = .defaultRoute(.ipv4); return }
            if text == "default6" { self = .defaultRoute(.ipv6); return }
            let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let address = IPAddress(parts[0]) else { return nil }
            guard parts.count == 2 else { self = .host(address, scope: 0); return }
            let zone = parts[1]
            guard address.family == .ipv6, !zone.isEmpty, zone.count <= 16 else { return nil }
            if zone.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), let number = UInt32(zone), number > 0 {
                self = .host(address, scope: number)
            } else if let index = scopeIndex(zone), index > 0 {
                self = .host(address, scope: index)
            } else {
                return nil
            }
        }

        public var family: IPFamily {
            switch self {
            case .host(let address, _): return address.family
            case .defaultRoute(let family): return family
            }
        }
    }

    // MARK: Constants (xnu, Darwin)

    static let version: UInt8 = 5            // RTM_VERSION
    static let get: UInt8 = 0x4              // RTM_GET
    static let headerSize = 92               // sizeof(struct rt_msghdr)
    static let destinationBit: UInt32 = 0x1  // RTA_DST
    static let gatewayBit: UInt32 = 0x2      // RTA_GATEWAY
    static let netmaskBit: UInt32 = 0x4      // RTA_NETMASK
    static let interfaceBit: UInt32 = 0x10   // RTA_IFP
    static let interfaceAddressBit: UInt32 = 0x20  // RTA_IFA
    static let up: UInt32 = 0x1              // RTF_UP
    static let hostFlag: UInt32 = 0x4        // RTF_HOST
    static let reject: UInt32 = 0x8          // RTF_REJECT
    static let staticFlag: UInt32 = 0x800    // RTF_STATIC
    static let blackhole: UInt32 = 0x1000    // RTF_BLACKHOLE
    static let inet: UInt8 = 2               // AF_INET
    static let inet6: UInt8 = 30             // AF_INET6 on Darwin
    static let link: UInt8 = 18              // AF_LINK
    static let linkAddressSize = 20          // sizeof(struct sockaddr_dl)
    /// Darwin's errno values that mean "no route" (sys/errno.h): ESRCH, ENETUNREACH, EHOSTUNREACH.
    static let noRouteErrors: Set<Int32> = [3, 51, 65]

    // MARK: The request

    /// The `RTM_GET` message for `target`, numbered `sequence`. `rtm_pid` is left zero: the kernel
    /// fills it in.
    public static func request(for target: Target, sequence: Int32) -> [UInt8] {
        var addresses: [UInt8] = []
        var bits = destinationBit | interfaceBit
        var flags = staticFlag
        switch target {
        case .host(let address, let scope):
            addresses += socketAddress(address, scope: scope)
            flags |= hostFlag
        case .defaultRoute(let family):
            let zero = IPAddress(family == .ipv4 ? "0.0.0.0" : "::")!
            addresses += socketAddress(zero, scope: 0)
            // route(8)'s "default" netmask: length zero, the family, padding to four bytes.
            addresses += [0, family == .ipv4 ? inet : inet6, 0, 0]
            bits |= netmaskBit
        }
        // An empty link address asks for the interface.
        addresses += [UInt8(linkAddressSize), link] + [UInt8](repeating: 0, count: linkAddressSize - 2)

        var bytes = [UInt8](repeating: 0, count: headerSize)
        let length = headerSize + addresses.count
        bytes[0] = UInt8(length & 0xff)
        bytes[1] = UInt8(length >> 8)
        bytes[2] = version
        bytes[3] = get
        put(flags, into: &bytes, at: 8)
        put(bits, into: &bytes, at: 12)
        put(UInt32(bitPattern: sequence), into: &bytes, at: 20)
        return bytes + addresses
    }

    /// `sockaddr_in` or `sockaddr_in6`. A link-local IPv6 address carries its scope in its second
    /// group, the scope id field zero (as route(8) writes it).
    static func socketAddress(_ address: IPAddress, scope: UInt32) -> [UInt8] {
        switch address.family {
        case .ipv4:
            return [16, inet, 0, 0] + address.bytes + [UInt8](repeating: 0, count: 8)
        case .ipv6:
            var bytes = address.bytes
            if isLinkLocalV6(bytes), scope > 0, scope <= 0xffff {
                bytes[2] = UInt8(scope >> 8)
                bytes[3] = UInt8(scope & 0xff)
            }
            return [28, inet6, 0, 0, 0, 0, 0, 0] + bytes + [0, 0, 0, 0]
        }
    }

    // MARK: The reply

    /// One routing message as read from the socket, with what a lookup needs of it.
    public struct Reply: Equatable, Sendable {
        public var type: UInt8
        public var flags: UInt32
        public var addrs: UInt32
        public var pid: Int32
        public var sequence: Int32
        public var errno: Int32
        /// The interface index the kernel put in the header.
        public var index: UInt16
        /// The name in the `RTA_IFP` link address, when it holds one.
        public var interfaceName: String?
        /// `RTA_IFA`: the address of the route's interface the route uses, without a scope.
        public var interfaceAddress: IPAddress?
        /// `RTA_GATEWAY`, when it is an IP address.
        public var gateway: IPAddress?

        public init(type: UInt8, flags: UInt32, addrs: UInt32, pid: Int32, sequence: Int32, errno: Int32, index: UInt16,
                    interfaceName: String?, interfaceAddress: IPAddress?, gateway: IPAddress?) {
            self.type = type
            self.flags = flags
            self.addrs = addrs
            self.pid = pid
            self.sequence = sequence
            self.errno = errno
            self.index = index
            self.interfaceName = interfaceName
            self.interfaceAddress = interfaceAddress
            self.gateway = gateway
        }

        /// Reads a message: `nil` for one that is shorter than it says, of another version, or
        /// whose socket addresses run past its end. Bytes after its own length are not read.
        public init?(_ message: [UInt8]) {
            guard message.count >= RouteQuery.headerSize else { return nil }
            let length = Int(message[0]) | Int(message[1]) << 8
            guard length >= RouteQuery.headerSize, length <= message.count, message[2] == RouteQuery.version else { return nil }
            let bytes = Array(message[0..<length])
            type = bytes[3]
            index = UInt16(bytes[4]) | UInt16(bytes[5]) << 8
            flags = RouteQuery.word(bytes, at: 8)
            addrs = RouteQuery.word(bytes, at: 12)
            pid = Int32(bitPattern: RouteQuery.word(bytes, at: 16))
            sequence = Int32(bitPattern: RouteQuery.word(bytes, at: 20))
            errno = Int32(bitPattern: RouteQuery.word(bytes, at: 24))
            interfaceName = nil
            interfaceAddress = nil
            gateway = nil
            var offset = RouteQuery.headerSize
            for bit in 0..<8 where addrs & (1 << UInt32(bit)) != 0 {
                guard offset < bytes.count else { return nil }
                let saLength = Int(bytes[offset])
                let taken = saLength == 0 ? 4 : (saLength + 3) / 4 * 4
                // The address itself must be in the message; the padding after the last may be cut.
                guard offset + max(saLength, 2) <= bytes.count else { return nil }
                let address = Array(bytes[offset..<(offset + max(saLength, 2))])
                switch UInt32(1) << UInt32(bit) {
                case RouteQuery.gatewayBit: gateway = RouteQuery.ipAddress(address)
                case RouteQuery.interfaceBit: interfaceName = RouteQuery.linkName(address)
                case RouteQuery.interfaceAddressBit: interfaceAddress = RouteQuery.ipAddress(address)
                default: break
                }
                offset += taken
            }
        }

        /// Whether this is the kernel's answer to our lookup numbered `sequence`.
        public func answers(sequence: Int32, pid: Int32) -> Bool {
            type == RouteQuery.get && self.sequence == sequence && self.pid == pid
        }
    }

    static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    static func put(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        for shift in 0..<4 { bytes[offset + shift] = UInt8((value >> (8 * UInt32(shift))) & 0xff) }
    }

    static func isLinkLocalV6(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
    }

    /// An IPv4 or IPv6 socket address, without its scope (a link-local address the kernel hands
    /// out may carry it embedded in the second group).
    static func ipAddress(_ address: [UInt8]) -> IPAddress? {
        guard address.count >= 2 else { return nil }
        if address[1] == inet, address.count >= 8 {
            return IPAddress(address[4..<8].map { String($0) }.joined(separator: "."))
        }
        if address[1] == inet6, address.count >= 24 {
            var raw = Array(address[8..<24])
            if isLinkLocalV6(raw) {
                raw[2] = 0
                raw[3] = 0
            }
            let groups = stride(from: 0, to: 16, by: 2).map { String(UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]), radix: 16) }
            return IPAddress(groups.joined(separator: ":"))
        }
        return nil
    }

    /// The interface name in a `sockaddr_dl`, when it holds one that fits inside it.
    static func linkName(_ address: [UInt8]) -> String? {
        guard address.count >= 8, address[1] == link else { return nil }
        let count = Int(address[5])
        guard count > 0, 8 + count <= address.count else { return nil }
        let name = Array(address[8..<(8 + count)])
        guard name.allSatisfy({ $0 > 0x20 && $0 < 0x7f }) else { return nil }
        return String(decoding: name, as: UTF8.self)
    }

    // MARK: What it means

    /// The route as the kernel gave it: `.noRoute` when the write was refused for want of one (or
    /// the reply says so), the interface's name (from the reply, else from its index), `.unknown`
    /// when there is no answer to read. No judgement on top: what `route -n get` would print.
    public static func observed(writeError: Int32?, reply: Reply?, nameOfIndex: (UInt16) -> String? = { _ in nil }) -> Answer {
        if let error = writeError { return noRouteErrors.contains(error) ? .noRoute : .unknown }
        guard let reply = reply else { return .unknown }
        if reply.errno != 0 { return noRouteErrors.contains(reply.errno) ? .noRoute : .unknown }
        if let name = reply.interfaceName { return .interface(name) }
        return .interface(reply.index > 0 ? nameOfIndex(reply.index) : nil)
    }

    /// What the environment check takes the route to mean, with the rules the connected socket of
    /// 0.4.1 followed by itself:
    /// - a route that is down, rejects or discards carries nothing: no route;
    /// - one of this Mac's own addresses is routed through the loopback interface; the socket of
    ///   before named the interface that holds the address (a fake-IP DNS server on a tunnel's own
    ///   address is in the tunnel), and so does this;
    /// - the socket took a link-local source address only where the interface had nothing better,
    ///   and such a source reaches nothing beyond the link: an interface whose addresses of the
    ///   destination's family are all link-local is no way to a destination off the link. Where
    ///   the interface's addresses of that family are not known, its route stands.
    /// `interfaces`: this Mac's addresses (getifaddrs), numeric, without a scope.
    public static func answer(writeError: Int32?, reply: Reply?, target: Target, interfaces: [(name: String, address: String)],
                              nameOfIndex: (UInt16) -> String? = { _ in nil }) -> Answer {
        let seen = observed(writeError: writeError, reply: reply, nameOfIndex: nameOfIndex)
        guard case .interface(let routed) = seen, let reply = reply else { return seen }
        if reply.flags & up == 0 || reply.flags & (reject | blackhole) != 0 { return .noRoute }
        guard let name = routed else { return seen }
        let known = interfaces.compactMap { entry in IPAddress(entry.address).map { (name: entry.name, address: $0) } }
        if case .host(let destination, _) = target, !isLoopback(destination),
           let owner = known.first(where: { $0.address == destination }) {
            return .interface(owner.name)
        }
        let destinationIsLinkLocal: Bool
        switch target {
        case .host(let destination, _): destinationIsLinkLocal = isLinkLocal(destination)
        case .defaultRoute: destinationIsLinkLocal = false
        }
        if !destinationIsLinkLocal {
            let own = known.filter { $0.name == name && $0.address.family == target.family }
            if !own.isEmpty, own.allSatisfy({ isLinkLocal($0.address) }) { return .noRoute }
        }
        return .interface(name)
    }

    static func isLinkLocal(_ address: IPAddress) -> Bool {
        switch address.family {
        case .ipv4: return address.bytes[0] == 169 && address.bytes[1] == 254
        case .ipv6: return isLinkLocalV6(address.bytes)
        }
    }

    static func isLoopback(_ address: IPAddress) -> Bool {
        switch address.family {
        case .ipv4: return address.bytes[0] == 127
        case .ipv6: return address.bytes == [UInt8](repeating: 0, count: 15) + [1]
        }
    }

    // MARK: route(8), for the CI comparison

    /// What `route -n get` printed, read the way the comparison on CI needs it: the interface it
    /// named, "no route" for its "not in table", `nil` for output that says neither.
    public static func routeGetInterface(_ output: String) -> Answer? {
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("interface:") {
                let name = text.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? nil : .interface(name)
            }
            if text.hasSuffix("not in table") { return .noRoute }
        }
        return nil
    }
}
