import XCTest
@testable import ZCCore

final class RouteMessageTests: XCTestCase {
    /// A message as the kernel writes it: length, version 5, type, interface index, two bytes of
    /// padding, the flags (little-endian), then the rest of the header (zeroes here).
    private func message(type: UInt8, flags: UInt32 = 0, length: Int = 92) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        if length >= 2 {
            bytes[0] = UInt8(length & 0xff)
            bytes[1] = UInt8(length >> 8)
        }
        if length >= 3 { bytes[2] = 5 }
        if length >= 4 { bytes[3] = type }
        if length >= 12 {
            bytes[8] = UInt8(flags & 0xff)
            bytes[9] = UInt8((flags >> 8) & 0xff)
            bytes[10] = UInt8((flags >> 16) & 0xff)
            bytes[11] = UInt8((flags >> 24) & 0xff)
        }
        return bytes
    }

    /// A TUN's routes (mihomo's 0/1 and 128/1: up, static, through a gateway) coming and going.
    func testRoutesOfATunnelCount() {
        let upGatewayStatic: UInt32 = 0x1 | 0x2 | 0x800
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0x1, flags: upGatewayStatic)))
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0x2, flags: upGatewayStatic)))
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0x3, flags: upGatewayStatic)))
        // A host route a client adds for its server is a route like any other.
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0x1, flags: 0x1 | 0x4 | 0x2)))
    }

    /// Interfaces and addresses: a utun going away, an address removed from it.
    func testInterfacesAndAddressesCount() {
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0xe)))
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0xc)))
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0xd)))
    }

    /// Neighbour entries and cloned routes, which every connect makes: the helper's own readings
    /// must not set off readings.
    func testNeighbourAndClonedRoutesDoNot() {
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x1, flags: 0x1 | 0x4 | 0x400)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x2, flags: 0x1 | 0x4 | 0x400)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x1, flags: 0x1 | 0x4 | 0x2_0000)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x2, flags: 0x1 | 0x4 | 0x2_0000)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x3, flags: 0x2_0400)))
    }

    /// A request the kernel refused comes back to every listener with its error filled in: it
    /// changed nothing (review HS-3).
    func testARefusedRouteRequestDoesNotCount() {
        var bytes = message(type: 0x1, flags: 0x1 | 0x2)
        bytes[24] = 1   // EPERM
        XCTAssertFalse(RouteMessage.movesTraffic(bytes))
        bytes[24] = 0
        bytes[25] = 0x01   // 256: any error at all
        XCTAssertFalse(RouteMessage.movesTraffic(bytes))
        bytes[25] = 0
        XCTAssertTrue(RouteMessage.movesTraffic(bytes))
    }

    /// Lookups (every `route get` broadcasts one), misses, redirects, multicast memberships.
    func testLookupsAndTheRestDoNot() {
        for type: UInt8 in [0x4, 0x5, 0x6, 0x7, 0x8, 0xb, 0xf, 0x10, 0x12, 0x13, 0x14] {
            XCTAssertFalse(RouteMessage.movesTraffic(message(type: type)), "type \(type)")
        }
    }

    /// A message too short to say its type counts: one reading too many is cheap, one too few is
    /// not. A route message shorter than the kernel's header is no message of the kernel's: a
    /// refused request passed on unchanged (review HS-3).
    func testShortMessages() {
        XCTAssertTrue(RouteMessage.movesTraffic([UInt8]()))
        XCTAssertTrue(RouteMessage.movesTraffic([UInt8](repeating: 0, count: 3)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x1, length: 11)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x1, flags: 0x1, length: 91)))
        XCTAssertTrue(RouteMessage.movesTraffic(message(type: 0x1, flags: 0x1, length: 92)))
        XCTAssertFalse(RouteMessage.movesTraffic(message(type: 0x4, length: 4)))
    }

    /// The flags are read from byte 8, not 6 (the two bytes of padding after the index).
    func testFlagsAreReadAfterThePadding() {
        var bytes = message(type: 0x1, flags: 0x1)
        // Padding that, read as the low half of the flags, would hold RTF_LLINFO: ignored.
        bytes[6] = 0x00
        bytes[7] = 0x04
        XCTAssertTrue(RouteMessage.movesTraffic(bytes))
        bytes = message(type: 0x1, flags: 0x400)
        XCTAssertFalse(RouteMessage.movesTraffic(bytes))
    }
}
