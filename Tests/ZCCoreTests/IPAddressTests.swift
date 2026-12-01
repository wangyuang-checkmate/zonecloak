import XCTest
@testable import ZCCore

// The addresses used here are from the ranges reserved for documentation:
// 192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24 and 2001:db8::/32.
final class IPAddressTests: XCTestCase {

    private func bytes(_ text: String) -> [UInt8]? {
        IPAddress(text)?.bytes
    }

    // MARK: IPv4

    func testParsesIPv4() {
        XCTAssertEqual(bytes("203.0.113.7"), [203, 0, 113, 7])
        XCTAssertEqual(bytes("0.0.0.0"), [0, 0, 0, 0])
        XCTAssertEqual(bytes("255.255.255.255"), [255, 255, 255, 255])
        XCTAssertEqual(bytes("1.1.1.1"), [1, 1, 1, 1])
        XCTAssertEqual(IPAddress("203.0.113.7")?.family, .ipv4)
        XCTAssertEqual(IPAddress("203.0.113.7")?.fullText, "203.0.113.7")
        XCTAssertEqual(IPAddress("192.0.2.10")?.fullText, "192.0.2.10")
    }

    func testRejectsEverythingThatIsNotExactlyOneIPv4Address() {
        let bad = ["", " ", ".", "...", "1.2.3", "1.2.3.4.5", "1.2.3.", ".1.2.3", "1..2.3", "1.2.3.4.",
                   "256.1.1.1", "1.2.3.256", "1.2.3.1000", "999.999.999.999",
                   // Forms inet_aton would take: octal, hexadecimal, fewer parts, one number.
                   "01.2.3.4", "1.2.3.04", "00.0.0.0", "0x7f.0.0.1", "127.1", "2130706433",
                   // Anything around the address.
                   " 203.0.113.7", "203.0.113.7 ", "203.0.113.7\n", "\t203.0.113.7", "203.0.113.7:443",
                   "203.0.113.7/24", "203.0.113.7%en0", "[203.0.113.7]", "203.0.113.7,203.0.113.8",
                   "+1.2.3.4", "-1.2.3.4", "1.2.3.-4", "1.2.3.4a", "a.b.c.d", "1,2,3,4",
                   // Digits that are not ASCII digits.
                   "１.2.3.4", "1.2.3.٤"]
        for text in bad {
            XCTAssertNil(IPAddress(text), "should reject \(text.debugDescription)")
        }
    }

    // MARK: IPv6

    func testParsesIPv6InItsSeveralSpellings() {
        let full: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        XCTAssertEqual(bytes("2001:db8::1"), full)
        XCTAssertEqual(bytes("2001:0db8:0000:0000:0000:0000:0000:0001"), full)
        XCTAssertEqual(bytes("2001:db8:0:0:0:0:0:1"), full)
        XCTAssertEqual(bytes("2001:DB8::1"), full)
        XCTAssertEqual(bytes("2001:db8:0:0::0:1"), full)
        XCTAssertEqual(IPAddress("2001:db8::1")?.family, .ipv6)

        XCTAssertEqual(bytes("::"), [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(bytes("::1"), [UInt8](repeating: 0, count: 15) + [1])
        XCTAssertEqual(bytes("1::"), [0, 1] + [UInt8](repeating: 0, count: 14))
        XCTAssertEqual(bytes("1:2:3:4:5:6:7:8"), [0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8])
        // "::" may stand for a single group.
        XCTAssertEqual(bytes("1:2:3:4:5:6:7::"), [0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 0])
        XCTAssertEqual(bytes("::2:3:4:5:6:7:8"), [0, 0, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8])
        XCTAssertEqual(bytes("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"), [UInt8](repeating: 0xff, count: 16))
    }

    func testParsesTheDottedTailOfAnIPv6Address() {
        // The last 32 bits may be written as an IPv4 address (RFC 4291, section 2.2).
        XCTAssertEqual(bytes("64:ff9b::192.0.2.33"), [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, 192, 0, 2, 33])
        XCTAssertEqual(bytes("2001:db8:1:2:3:4:192.0.2.33"),
                       [0x20, 0x01, 0x0d, 0xb8, 0, 1, 0, 2, 0, 3, 0, 4, 192, 0, 2, 33])
        XCTAssertEqual(IPAddress("::192.0.2.33")?.family, .ipv6)
        XCTAssertEqual(IPAddress("64:ff9b::192.0.2.33")?.fullText, "64:ff9b::c000:221")
    }

    func testRejectsEverythingThatIsNotExactlyOneIPv6Address() {
        let bad = [":", ":::", "::::", "1", "1:", ":1", "1:2", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9",
                   "1::2::3", "::1::", "2001:db8:::1", "12345::1", "2001:db8::10000", "g::1", "2001:db8::xyz",
                   ":1:2:3:4:5:6:7", "1:2:3:4:5:6:7:", ":1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7:8:",
                   // "::" has to stand for at least one group.
                   "1:2:3:4:5:6:7::8", "::1:2:3:4:5:6:7:8", "1:2:3:4::5:6:7:8",
                   // Zone identifiers, brackets, ports, prefix lengths, white space.
                   "fe80::1%en0", "fe80::1%25en0", "[2001:db8::1]", "[2001:db8::1]:443", "2001:db8::1/64",
                   " 2001:db8::1", "2001:db8::1 ", "2001:db8::1\n", "2001:db8:: 1",
                   // The dotted form only at the very end, and only a strict IPv4 address.
                   "192.0.2.33::", "192.0.2.33::1", "::192.0.2.33:1", "1:2:3:4:5:6:7:192.0.2.33",
                   "1:2:3:4:5:192.0.2.33", "::192.0.2", "::192.0.2.256", "::192.0.02.33", "::192.0.2.33.4",
                   "2001:db8::ｆ"]
        for text in bad {
            XCTAssertNil(IPAddress(text), "should reject \(text.debugDescription)")
        }
    }

    func testPrintsIPv6InTheCanonicalForm() {
        // RFC 5952: lower case, no leading zeros, the longest run of zero groups shortened,
        // the first one on a tie, and never a single group.
        let cases = [
            ("2001:0DB8:0000:0000:0000:0000:0000:0001", "2001:db8::1"),
            ("0:0:0:0:0:0:0:0", "::"),
            ("0:0:0:0:0:0:0:1", "::1"),
            ("1:0:0:0:0:0:0:0", "1::"),
            ("2001:db8:0:1:1:1:1:1", "2001:db8:0:1:1:1:1:1"),
            ("2001:0:0:1:0:0:0:1", "2001:0:0:1::1"),
            ("2001:db8:0:0:1:0:0:1", "2001:db8::1:0:0:1"),
            ("0:0:1:0:0:0:1:0", "0:0:1::1:0"),
            ("1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7:8"),
            ("2001:db8:a0b:12f0::1", "2001:db8:a0b:12f0::1"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(IPAddress(input)?.fullText, expected, input)
        }
    }

    func testCanonicalTextParsesBackToTheSameAddress() {
        for text in ["203.0.113.7", "2001:db8::1", "::", "::1", "1::", "2001:0:0:1::1", "64:ff9b::c000:221",
                     "2001:db8:85a3::8a2e:370:7334"] {
            let address = IPAddress(text)
            XCTAssertNotNil(address, text)
            XCTAssertEqual(address?.fullText, text)
            XCTAssertEqual(address.flatMap { IPAddress($0.fullText) }, address)
        }
    }

    func testOneAddressInTwoSpellingsIsEqual() {
        XCTAssertEqual(IPAddress("2001:DB8:0:0:0:0:0:1"), IPAddress("2001:db8::1"))
        XCTAssertEqual(IPAddress("2001:db8::1")?.hashValue, IPAddress("2001:0db8::0001")?.hashValue)
        XCTAssertNotEqual(IPAddress("2001:db8::1"), IPAddress("2001:db8::2"))
        XCTAssertNotEqual(IPAddress("203.0.113.7"), IPAddress("203.0.113.8"))
    }

    func testAnIPv4MappedAddressIsTheIPv4Address() {
        let plain = IPAddress("203.0.113.7")
        XCTAssertNotNil(plain)
        for mapped in ["::ffff:203.0.113.7", "::FFFF:203.0.113.7", "::ffff:cb00:7107", "0:0:0:0:0:ffff:203.0.113.7",
                       "0000:0000:0000:0000:0000:ffff:cb00:7107"] {
            XCTAssertEqual(IPAddress(mapped), plain, mapped)
            XCTAssertEqual(IPAddress(mapped)?.family, .ipv4, mapped)
            XCTAssertEqual(IPAddress(mapped)?.fullText, "203.0.113.7", mapped)
        }
        // Not mapped: the deprecated "compatible" form and the NAT64 prefix stay IPv6 addresses.
        XCTAssertEqual(IPAddress("::203.0.113.7")?.family, .ipv6)
        XCTAssertEqual(IPAddress("64:ff9b::203.0.113.7")?.family, .ipv6)
        XCTAssertEqual(IPAddress("::fffe:203.0.113.7")?.family, .ipv6)
    }

    // MARK: Site prefixes

    func testTheSitePrefixIsTheSlash24OfAnIPv4Address() throws {
        let address = try XCTUnwrap(IPAddress("203.0.113.7"))
        XCTAssertEqual(address.sitePrefixBits, 24)
        XCTAssertEqual(address.sitePrefix, [203, 0, 113])
        XCTAssertEqual(IPAddress("203.0.113.254")?.sitePrefix, address.sitePrefix)
        XCTAssertNotEqual(IPAddress("203.0.112.7")?.sitePrefix, address.sitePrefix)
        XCTAssertNotEqual(IPAddress("203.1.113.7")?.sitePrefix, address.sitePrefix)
    }

    func testTheSitePrefixIsTheSlash48OfAnIPv6Address() throws {
        let address = try XCTUnwrap(IPAddress("2001:db8:1234:5678:9abc:def0:1234:5678"))
        XCTAssertEqual(address.sitePrefixBits, 48)
        XCTAssertEqual(address.sitePrefix, [0x20, 0x01, 0x0d, 0xb8, 0x12, 0x34])
        XCTAssertEqual(IPAddress("2001:db8:1234::1")?.sitePrefix, address.sitePrefix)
        XCTAssertEqual(IPAddress("2001:db8:1234:ffff:ffff:ffff:ffff:ffff")?.sitePrefix, address.sitePrefix)
        XCTAssertNotEqual(IPAddress("2001:db8:1235::1")?.sitePrefix, address.sitePrefix)
    }

    // MARK: Privacy

    func testTheTruncatedFormKeepsTheProviderAndDropsTheRest() throws {
        let v4 = try XCTUnwrap(IPAddress("203.0.113.7"))
        XCTAssertEqual(v4.redacted, "203.0.x.x")
        XCTAssertFalse(v4.redacted.contains("113"))
        XCTAssertFalse(v4.redacted.contains("7"))

        let v6 = try XCTUnwrap(IPAddress("2001:db8:1234:5678:9abc:def0:1234:5678"))
        XCTAssertEqual(v6.redacted, "2001:db8:x:x:x:x:x:x")
        XCTAssertFalse(v6.redacted.contains("1234"))

        XCTAssertEqual(IPAddress("::1")?.redacted, "0:0:x:x:x:x:x:x")
        XCTAssertEqual(IPAddress("10.20.30.40")?.redacted, "10.20.x.x")
        // Two addresses of one site cannot be told apart by their truncated form.
        XCTAssertEqual(IPAddress("203.0.113.7")?.redacted, IPAddress("203.0.200.99")?.redacted)
    }

    func testPrintingAnAddressNeverShowsAllOfIt() throws {
        for text in ["203.0.113.7", "2001:db8:1234:5678:9abc:def0:1234:5678"] {
            let address = try XCTUnwrap(IPAddress(text))
            let holder = AddressHolder(address: address, maybe: address, list: [address])
            var dumped = ""
            dump(address, to: &dumped)
            dump(holder, to: &dumped)
            let printed = ["\(address)", String(describing: address), String(reflecting: address),
                           "\(holder)", String(reflecting: holder), "\([address])", "\(Optional(address) as Any)", dumped]
            for output in printed {
                XCTAssertFalse(output.contains(text), output)
                XCTAssertFalse(output.contains("113"), output)
                XCTAssertFalse(output.contains("1234"), output)
            }
            XCTAssertEqual("\(address)", address.redacted)
            // The whole address is there when asked for by name.
            XCTAssertEqual(address.fullText, text)
        }
    }

    func testAnAddressCannotBeEncoded() throws {
        // Not being Codable is what keeps addresses out of every file the tool writes.
        let address = try XCTUnwrap(IPAddress("203.0.113.7"))
        XCTAssertFalse((address as Any) is Encodable)
        XCTAssertFalse((address as Any) is Decodable)
    }
}

/// At file scope: printed, a type declared inside a function starts with
/// "(unknown context at $…)", an address that differs from run to run and now and then
/// contains the very digits the test looks for. (Not private either: that adds a hash to the name.)
struct AddressHolder {
    var note = "exit"
    var address: IPAddress
    var maybe: IPAddress?
    var list: [IPAddress]
}
