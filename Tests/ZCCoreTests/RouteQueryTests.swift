import XCTest
@testable import ZCCore

/// The routing-socket lookup (`RouteQuery`): the request bytes, the reply as the kernel writes it,
/// and what the environment check concludes from it. The fixtures are written out byte by byte
/// from the layouts in xnu's bsd/net/route.h, bsd/net/if_dl.h and netinet/in.h (Darwin, 64-bit,
/// little-endian), not made with the code under test.
final class RouteQueryTests: XCTestCase {
    // MARK: Fixtures

    /// `struct rt_msghdr` (92 bytes): length, version 5, type, index, two bytes of padding,
    /// flags, addrs, pid, seq, errno, then use, inits and the metrics (zeroes here).
    private func header(length: Int, type: UInt8 = 4, index: UInt16 = 0, flags: UInt32, addrs: UInt32,
                        pid: Int32 = 0, seq: Int32, errno: Int32 = 0, version: UInt8 = 5) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 92)
        func put32(_ value: UInt32, at offset: Int) {
            for shift in 0..<4 { bytes[offset + shift] = UInt8((value >> (8 * UInt32(shift))) & 0xff) }
        }
        bytes[0] = UInt8(length & 0xff)
        bytes[1] = UInt8(length >> 8)
        bytes[2] = version
        bytes[3] = type
        bytes[4] = UInt8(index & 0xff)
        bytes[5] = UInt8(index >> 8)
        put32(flags, at: 8)
        put32(addrs, at: 12)
        put32(UInt32(bitPattern: pid), at: 16)
        put32(UInt32(bitPattern: seq), at: 20)
        put32(UInt32(bitPattern: errno), at: 24)
        return bytes
    }

    /// `struct sockaddr_in`: 16 bytes, AF_INET = 2, port 0, the address, eight zeroes.
    private func sin(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> [UInt8] {
        [16, 2, 0, 0, a, b, c, d] + [UInt8](repeating: 0, count: 8)
    }

    /// `struct sockaddr_in6`: 28 bytes, AF_INET6 = 30 on Darwin, port, flow info, the address,
    /// the scope id (host order).
    private func sin6(_ address: [UInt8], scope: UInt32 = 0) -> [UInt8] {
        precondition(address.count == 16)
        return [28, 30, 0, 0, 0, 0, 0, 0] + address
            + [UInt8(scope & 0xff), UInt8((scope >> 8) & 0xff), UInt8((scope >> 16) & 0xff), UInt8(scope >> 24)]
    }

    /// `struct sockaddr_dl`: length, AF_LINK = 18, index, type, name length, address length,
    /// selector length, then the name and the link-level address; at least 20 bytes as the
    /// kernel hands them out, padded here with zeroes to `length` and then to a multiple of four.
    private func sdl(_ name: String, index: UInt16, type: UInt8 = 6, lladdr: [UInt8] = [], length: Int? = nil) -> [UInt8] {
        let nameBytes = Array(name.utf8)
        let body = nameBytes + lladdr
        let len = length ?? max(20, 8 + body.count)
        var bytes: [UInt8] = [UInt8(len), 18, UInt8(index & 0xff), UInt8(index >> 8), type, UInt8(nameBytes.count), UInt8(lladdr.count), 0] + body
        while bytes.count < len { bytes.append(0) }
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }

    private func v6(_ groups: [UInt16]) -> [UInt8] {
        precondition(groups.count == 8)
        return groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] }
    }

    private let cloudflare6: [UInt16] = [0x2606, 0x4700, 0x4700, 0, 0, 0, 0, 0x1111]

    // MARK: The request

    func testRequestForAnIPv4HostIsTheHeaderTheAddressAndAnEmptyLinkAddress() throws {
        let address = try XCTUnwrap(IPAddress("1.1.1.1"))
        let request = RouteQuery.request(for: .host(address, scope: 0), sequence: 7)
        // RTA_DST | RTA_IFP: the interface is asked for as route(8) asks for it.
        var expected = header(length: 128, flags: 0x800 | 0x4, addrs: 0x1 | 0x10, seq: 7)
        expected += sin(1, 1, 1, 1)
        expected += [20, 18] + [UInt8](repeating: 0, count: 18)
        XCTAssertEqual(request, expected)
        XCTAssertEqual(request.count, 128)
    }

    func testRequestForAnIPv6HostCarriesTheWholeSockaddrIn6() throws {
        let address = try XCTUnwrap(IPAddress("2606:4700:4700::1111"))
        let request = RouteQuery.request(for: .host(address, scope: 0), sequence: 0x0102_0304)
        var expected = header(length: 140, flags: 0x804, addrs: 0x11, seq: 0x0102_0304)
        expected += sin6(v6(cloudflare6))
        expected += [20, 18] + [UInt8](repeating: 0, count: 18)
        XCTAssertEqual(request, expected)
    }

    /// A link-local destination carries its interface the KAME way, as route(8) writes it: the
    /// scope in the address's second group, the scope id field zero. The kernel moves it back.
    func testRequestForALinkLocalHostEmbedsItsScope() throws {
        let address = try XCTUnwrap(IPAddress("fe80::1"))
        let request = RouteQuery.request(for: .host(address, scope: 0x0104), sequence: 1)
        var expected = header(length: 140, flags: 0x804, addrs: 0x11, seq: 1)
        expected += sin6([0xfe, 0x80, 0x01, 0x04] + [UInt8](repeating: 0, count: 11) + [1], scope: 0)
        expected += [20, 18] + [UInt8](repeating: 0, count: 18)
        XCTAssertEqual(request, expected)
    }

    /// A scope on an address that is not link-local is not written into it.
    func testScopeOfAGlobalAddressIsIgnored() throws {
        let address = try XCTUnwrap(IPAddress("2606:4700:4700::1111"))
        XCTAssertEqual(RouteQuery.request(for: .host(address, scope: 9), sequence: 1),
                       RouteQuery.request(for: .host(address, scope: 0), sequence: 1))
    }

    /// "route get default": the zero address with a netmask of length zero, which takes four
    /// bytes (ROUNDUP32 of 0 is 4), then the link address; no RTF_HOST.
    func testRequestForTheDefaultRouteHasAZeroLengthNetmask() {
        var expected = header(length: 132, flags: 0x800, addrs: 0x1 | 0x4 | 0x10, seq: 3)
        expected += sin(0, 0, 0, 0)
        expected += [0, 2, 0, 0]
        expected += [20, 18] + [UInt8](repeating: 0, count: 18)
        XCTAssertEqual(RouteQuery.request(for: .defaultRoute(.ipv4), sequence: 3), expected)

        var expected6 = header(length: 144, flags: 0x800, addrs: 0x15, seq: 4)
        expected6 += sin6([UInt8](repeating: 0, count: 16))
        expected6 += [0, 30, 0, 0]
        expected6 += [20, 18] + [UInt8](repeating: 0, count: 18)
        XCTAssertEqual(RouteQuery.request(for: .defaultRoute(.ipv6), sequence: 4), expected6)
    }

    func testTargetsAreReadFromText() throws {
        XCTAssertEqual(RouteQuery.Target(text: "1.1.1.1", scopeIndex: { _ in nil }), .host(try XCTUnwrap(IPAddress("1.1.1.1")), scope: 0))
        XCTAssertEqual(RouteQuery.Target(text: "default", scopeIndex: { _ in nil }), .defaultRoute(.ipv4))
        XCTAssertEqual(RouteQuery.Target(text: "default6", scopeIndex: { _ in nil }), .defaultRoute(.ipv6))
        // A scope by name, as scutil writes a router's address, or by number.
        XCTAssertEqual(RouteQuery.Target(text: "fe80::1%en0", scopeIndex: { $0 == "en0" ? 6 : nil }),
                       .host(try XCTUnwrap(IPAddress("fe80::1")), scope: 6))
        XCTAssertEqual(RouteQuery.Target(text: "fe80::1%7", scopeIndex: { _ in nil }), .host(try XCTUnwrap(IPAddress("fe80::1")), scope: 7))
        // An interface that is not there: no lookup at all, rather than one on the wrong link.
        XCTAssertNil(RouteQuery.Target(text: "fe80::1%en9", scopeIndex: { _ in nil }))
        // Never a name to look up, a port, a prefix or anything around the address.
        for bad in ["", "localhost", "example.com", "1.1.1.1:53", "1.1.1.0/24", " 1.1.1.1", "[::1]", "1.1.1.1%", "%en0"] {
            XCTAssertNil(RouteQuery.Target(text: bad, scopeIndex: { _ in 1 }), bad)
        }
    }

    // MARK: The reply

    /// The default route of a Wi-Fi network: destination, gateway, a netmask of length zero,
    /// the interface (a link address of 17 bytes, padded to 20) and the interface's address.
    private func wifiReply(pid: Int32 = 4242, seq: Int32 = 7) -> [UInt8] {
        var body: [UInt8] = []
        body += sin(0, 0, 0, 0)
        body += sin(192, 168, 1, 1)
        body += [0, 0, 0, 0]
        body += sdl("en0", index: 6, lladdr: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55], length: 17)
        body += sin(192, 168, 1, 23)
        return header(length: 92 + body.count, index: 6, flags: 0x1 | 0x2 | 0x40 | 0x800, addrs: 0x37, pid: pid, seq: seq) + body
    }

    func testReplyOfAWifiDefaultRouteGivesTheInterfaceAndItsAddress() throws {
        let bytes = wifiReply()
        XCTAssertEqual(bytes.count, 92 + 16 + 16 + 4 + 20 + 16)
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertEqual(reply.type, 4)
        XCTAssertEqual(reply.pid, 4242)
        XCTAssertEqual(reply.sequence, 7)
        XCTAssertEqual(reply.errno, 0)
        XCTAssertEqual(reply.index, 6)
        XCTAssertEqual(reply.flags, 0x843)
        XCTAssertEqual(reply.interfaceName, "en0")
        XCTAssertEqual(reply.interfaceAddress, IPAddress("192.168.1.23"))
        XCTAssertEqual(reply.gateway, IPAddress("192.168.1.1"))
        XCTAssertTrue(reply.answers(sequence: 7, pid: 4242))
        XCTAssertFalse(reply.answers(sequence: 8, pid: 4242))
        XCTAssertFalse(reply.answers(sequence: 7, pid: 4243))
    }

    /// An IPv6 route into a tunnel: a link-address gateway without a name, a short netmask, the
    /// tunnel, and its address.
    func testReplyOfATunnelRouteForIPv6() throws {
        var body: [UInt8] = []
        body += sin6(v6([0x2000, 0, 0, 0, 0, 0, 0, 0]))
        body += sdl("", index: 21, type: 0xff)
        body += [6, 30, 0, 0, 0xe0, 0, 0, 0]        // netmask 2000::/3: six bytes, padded to eight
        body += sdl("utun4", index: 21, type: 0xff)
        body += sin6(v6([0xfd00, 0, 0, 0, 0, 0, 0, 2]))
        let bytes = header(length: 92 + body.count, index: 21, flags: 0x1 | 0x40 | 0x800, addrs: 0x37, pid: 99, seq: 2) + body
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertEqual(reply.interfaceName, "utun4")
        XCTAssertEqual(reply.interfaceAddress, IPAddress("fd00::2"))
        XCTAssertNil(reply.gateway, "a link-level gateway is no address")
    }

    /// The kernel leaves the scope embedded in a link-local interface address it hands out; the
    /// address is read without it.
    func testLinkLocalInterfaceAddressLosesItsEmbeddedScope() throws {
        var body: [UInt8] = []
        body += sin6(v6([0xfe80, 0, 0, 0, 0, 0, 0, 0x99]), scope: 0)
        body += sdl("en0", index: 6)
        body += sin6(v6([0xfe80, 0x0006, 0, 0, 0x1c, 0x2d, 0x3e, 0x4f]), scope: 0)
        let bytes = header(length: 92 + body.count, index: 6, flags: 0x45, addrs: 0x1 | 0x10 | 0x20, pid: 1, seq: 1) + body
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertEqual(reply.interfaceName, "en0")
        XCTAssertEqual(reply.interfaceAddress, IPAddress("fe80::1c:2d:3e:4f"))
    }

    /// No route: the kernel sends the request back with ESRCH in rtm_errno and RTF_DONE not set.
    func testNoRouteReplyCarriesESRCH() throws {
        var body = sin(10, 9, 8, 7)
        body += [20, 18] + [UInt8](repeating: 0, count: 18)
        let bytes = header(length: 128, flags: 0x804, addrs: 0x11, pid: 77, seq: 5, errno: 3) + body
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertEqual(reply.errno, 3)
        XCTAssertNil(reply.interfaceName, "the empty link address of the request names nothing")
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: reply, target: .host(try XCTUnwrap(IPAddress("10.9.8.7")), scope: 0),
                                         interfaces: []), .noRoute)
    }

    func testMalformedRepliesAreNotRead() {
        let good = wifiReply()
        // Shorter than its header says, or than a header.
        XCTAssertNil(RouteQuery.Reply(Array(good.prefix(good.count - 1))))
        XCTAssertNil(RouteQuery.Reply(Array(good.prefix(40))))
        // Another version of the messages.
        var other = good
        other[2] = 4
        XCTAssertNil(RouteQuery.Reply(other))
        // A length below the header's own size.
        var tiny = good
        tiny[0] = 50
        tiny[1] = 0
        XCTAssertNil(RouteQuery.Reply(tiny))
        // A socket address that runs past the end of the message.
        var past = header(length: 92 + 8, flags: 0x1, addrs: 0x1, seq: 1)
        past += [16, 2, 0, 0, 1, 2, 3, 4]
        XCTAssertNil(RouteQuery.Reply(past))
    }

    /// The message read may be longer than its own length (nothing after it is read), and the
    /// interface's name is taken only from a link address that holds one.
    func testTrailingBytesAndAnOddLinkAddressAreHandled() throws {
        var bytes = wifiReply()
        bytes += [0xde, 0xad]
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertEqual(reply.interfaceName, "en0")
        // A name length that runs past the link address: no name.
        var body = sin(1, 1, 1, 1)
        body += [20, 18, 6, 0, 6, 30, 0, 0] + [UInt8](repeating: 0x41, count: 12)
        let broken = header(length: 92 + body.count, flags: 0x41, addrs: 0x11, seq: 1) + body
        XCTAssertNil(try XCTUnwrap(RouteQuery.Reply(broken)).interfaceName)
    }

    func testRepliesOfOtherKindsAreNotAnswers() throws {
        var bytes = wifiReply()
        bytes[3] = 1   // RTM_ADD
        let reply = try XCTUnwrap(RouteQuery.Reply(bytes))
        XCTAssertFalse(reply.answers(sequence: 7, pid: 4242))
    }

    // MARK: What it means

    private let wifi: [(name: String, address: String)] = [
        ("lo0", "127.0.0.1"), ("lo0", "::1"), ("lo0", "fe80::1"),
        ("en0", "fe80::1c:2d:3e:4f"), ("en0", "192.168.1.23"), ("en0", "2001:db8:1::23"),
        ("utun4", "fe80::aa"), ("utun4", "198.18.0.1"),
    ]

    private func route(via name: String?, index: UInt16 = 6, flags: UInt32 = 0x843, errno: Int32 = 0) -> RouteQuery.Reply {
        RouteQuery.Reply(type: 4, flags: flags, addrs: 0x37, pid: 1, sequence: 1, errno: errno, index: index,
                         interfaceName: name, interfaceAddress: nil, gateway: nil)
    }

    private func host(_ text: String) -> RouteQuery.Target {
        .host(IPAddress(text)!, scope: 0)
    }

    func testARouteNamesItsInterface() {
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("1.1.1.1"), interfaces: wifi), .interface("en0"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "utun4"), target: host("1.1.1.1"), interfaces: wifi), .interface("utun4"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: .defaultRoute(.ipv4), interfaces: wifi), .interface("en0"))
    }

    /// The write itself fails when there is no route (route(8): "not in table"); the kernel's
    /// other "unreachable" answers mean the same. Darwin's numbers.
    func testWriteErrorsSayWhetherThereIsARoute() {
        let target = host("1.1.1.1")
        XCTAssertEqual(RouteQuery.answer(writeError: 3, reply: nil, target: target, interfaces: wifi), .noRoute)      // ESRCH
        XCTAssertEqual(RouteQuery.answer(writeError: 51, reply: nil, target: target, interfaces: wifi), .noRoute)     // ENETUNREACH
        XCTAssertEqual(RouteQuery.answer(writeError: 65, reply: nil, target: target, interfaces: wifi), .noRoute)     // EHOSTUNREACH
        XCTAssertEqual(RouteQuery.answer(writeError: 1, reply: nil, target: target, interfaces: wifi), .unknown)      // EPERM
        XCTAssertEqual(RouteQuery.answer(writeError: 22, reply: nil, target: target, interfaces: wifi), .unknown)     // EINVAL
        // No answer in time.
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: nil, target: target, interfaces: wifi), .unknown)
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0", errno: 22), target: target, interfaces: wifi), .unknown)
    }

    /// A route that is down, rejects or discards: nothing leaves.
    func testRoutesThatCarryNothing() {
        let target = host("1.1.1.1")
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0", flags: 0x842), target: target, interfaces: wifi), .noRoute)
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x849), target: target, interfaces: wifi), .noRoute)
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x1841), target: target, interfaces: wifi), .noRoute)
    }

    /// Without a name in the reply, the interface of its index; without either, a route to an
    /// interface nobody can name.
    func testInterfaceByIndex() {
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: nil, index: 6), target: host("1.1.1.1"), interfaces: wifi,
                                         nameOfIndex: { $0 == 6 ? "en0" : nil }), .interface("en0"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: nil, index: 0), target: host("1.1.1.1"), interfaces: wifi,
                                         nameOfIndex: { _ in nil }), .interface(nil))
    }

    /// The connected socket of before took a link-local source only where the interface had no
    /// other, and such a source reaches nothing beyond the link: no way to the internet. Unless the
    /// destination is on the link itself (a router's fe80:: address as DNS server).
    func testAnInterfaceWithOnlyLinkLocalAddressesReachesNothingBeyondTheLink() {
        let onlyLinkLocal: [(name: String, address: String)] = [("en0", "fe80::1c:2d:3e:4f"), ("en0", "192.168.1.23"), ("lo0", "::1")]
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("2606:4700:4700::1111"), interfaces: onlyLinkLocal),
                       .noRoute)
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: .defaultRoute(.ipv6), interfaces: onlyLinkLocal),
                       .noRoute)
        // The same interface for IPv4 has a routable address.
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("1.1.1.1"), interfaces: onlyLinkLocal),
                       .interface("en0"))
        // A router on the link.
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: .host(IPAddress("fe80::1")!, scope: 6),
                                         interfaces: onlyLinkLocal), .interface("en0"))
        // IPv4 link-local alike.
        let selfAssigned: [(name: String, address: String)] = [("en0", "169.254.7.8")]
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("1.1.1.1"), interfaces: selfAssigned), .noRoute)
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("169.254.1.1"), interfaces: selfAssigned),
                       .interface("en0"))
        // With a global address as well, IPv6 goes out of en0.
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("2606:4700:4700::1111"), interfaces: wifi),
                       .interface("en0"))
    }

    /// An interface whose addresses are not known (the list could not be read, or holds none of
    /// that family) is not judged: the route's interface stands.
    func testUnknownAddressesDoNotTurnARouteIntoNone() {
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "en0"), target: host("2606:4700:4700::1111"), interfaces: []),
                       .interface("en0"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "utun9"), target: host("2606:4700:4700::1111"), interfaces: wifi),
                       .interface("utun9"))
    }

    /// One of this Mac's own addresses is routed through the loopback interface; the connected
    /// socket of before named the interface that holds it (a fake-IP DNS server on the tunnel's
    /// own address is in the tunnel). A loopback destination stays on lo0.
    func testOwnAddressIsOnItsInterface() {
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x200845), target: host("198.18.0.1"), interfaces: wifi),
                       .interface("utun4"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x200845), target: host("192.168.1.23"), interfaces: wifi),
                       .interface("en0"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x200845), target: host("127.0.0.1"), interfaces: wifi),
                       .interface("lo0"))
        XCTAssertEqual(RouteQuery.answer(writeError: nil, reply: route(via: "lo0", flags: 0x200845), target: host("::1"), interfaces: wifi),
                       .interface("lo0"))
    }

    // MARK: route(8)'s answer, for the CI comparison

    func testRouteGetOutputIsRead() {
        let found = """
           route to: 1.1.1.1
        destination: default
               mask: default
            gateway: 192.168.64.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
         recvpipe  sendpipe  ssthresh  rtt,msec    rttvar  hopcount      mtu     expire
               0         0         0         0         0         0      1500         0
        """
        XCTAssertEqual(RouteQuery.routeGetInterface(found), .interface("en0"))
        XCTAssertEqual(RouteQuery.routeGetInterface("route: writing to routing socket: not in table\n"), .noRoute)
        XCTAssertEqual(RouteQuery.routeGetInterface("   route to: 2606:4700:4700::1111\nroute: writing to routing socket: not in table"), .noRoute)
        XCTAssertNil(RouteQuery.routeGetInterface(""))
        XCTAssertNil(RouteQuery.routeGetInterface("route: bad address: x\n"))
        XCTAssertNil(RouteQuery.routeGetInterface("   route to: 1.1.1.1\ndestination: default\n      flags: <UP>\n"))
    }
}
