import Foundation

/// Which Internet Protocol version an address, or a request, belongs to.
public enum IPFamily: String, Codable, Sendable {
    case ipv4
    case ipv6
}

/// An IPv4 or IPv6 address, parsed strictly from its textual form.
///
/// Privacy is built into the type, because the exit address of this Mac is exactly what the tool
/// must not leave lying around:
///
/// - It is deliberately not `Codable`, so it cannot become part of anything written to disk.
/// - Printing it, interpolating it into a string or dumping a value that contains it gives the
///   truncated form. The whole address has to be asked for by name (`fullText`), and the only
///   place that should need it is the URL of a geolocation request.
///
/// A macOS source file that also imports the Network framework has to write `ZCCore.IPAddress`.
public struct IPAddress: Hashable, Sendable {
    public let family: IPFamily
    /// Network byte order: 4 bytes for IPv4, 16 for IPv6.
    public let bytes: [UInt8]

    /// Accepts exactly one address and nothing around it.
    ///
    /// IPv4 is four decimal numbers from 0 to 255 without leading zeros. IPv6 is the notation of
    /// RFC 4291: eight groups of one to four hexadecimal digits, at most one "::", optionally
    /// with the last 32 bits in dotted form. Refused: surrounding spaces, brackets, ports, zone
    /// identifiers ("%en0"), prefix lengths, and every shorthand that inet_aton would take.
    ///
    /// An IPv4-mapped IPv6 address (::ffff:a.b.c.d) is the IPv4 address in another spelling and
    /// becomes that IPv4 address, so that one exit never appears as two.
    public init?(_ text: String) {
        let raw = Array(text.utf8)
        if let v4 = IPAddress.parseIPv4(raw[...]) {
            family = .ipv4
            bytes = v4
        } else if let v6 = IPAddress.parseIPv6(raw) {
            if v6[0..<10].allSatisfy({ $0 == 0 }), v6[10] == 0xff, v6[11] == 0xff {
                family = .ipv4
                bytes = Array(v6[12..<16])
            } else {
                family = .ipv6
                bytes = v6
            }
        } else {
            return nil
        }
    }

    // MARK: Text

    /// The complete address in canonical form (RFC 5952 for IPv6). Never put this into a log, a
    /// status line or a file: use `redacted` there.
    public var fullText: String {
        switch family {
        case .ipv4:
            return bytes.map { String($0) }.joined(separator: ".")
        case .ipv6:
            let groups = self.groups
            // The longest run of zero groups becomes "::"; the first one when two are equally
            // long; a single zero group is written out.
            var best = (start: 0, length: 0)
            var index = 0
            while index < groups.count {
                guard groups[index] == 0 else { index += 1; continue }
                var end = index
                while end < groups.count, groups[end] == 0 { end += 1 }
                if end - index > best.length { best = (index, end - index) }
                index = end
            }
            func hex(_ part: ArraySlice<UInt16>) -> String {
                part.map { String($0, radix: 16) }.joined(separator: ":")
            }
            guard best.length >= 2 else { return hex(groups[...]) }
            return hex(groups[..<best.start]) + "::" + hex(groups[(best.start + best.length)...])
        }
    }

    /// The form for logs and status lines: the first 16 bits of an IPv4 address, the first 32
    /// bits of an IPv6 address, the rest masked. Enough to tell two providers apart when reading
    /// a log, not enough to name a subscriber or the home network (which is a /24 or a /48).
    public var redacted: String {
        switch family {
        case .ipv4:
            return "\(bytes[0]).\(bytes[1]).x.x"
        case .ipv6:
            let groups = self.groups
            return String(groups[0], radix: 16) + ":" + String(groups[1], radix: 16) + ":x:x:x:x:x:x"
        }
    }

    private var groups: [UInt16] {
        stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
    }

    // MARK: Networks

    /// Number of leading bits that stand for "the same site": a /24 for IPv4, a /48 for IPv6.
    public var sitePrefixBits: Int { family == .ipv4 ? 24 : 48 }

    /// The leading bytes that identify the site this address belongs to: the /24 of an IPv4
    /// address (3 bytes), the /48 of an IPv6 address (6 bytes).
    public var sitePrefix: [UInt8] { Array(bytes.prefix(sitePrefixBits / 8)) }

    // MARK: Parsing

    private static func parseIPv4(_ text: ArraySlice<UInt8>) -> [UInt8]? {
        guard text.count >= 7, text.count <= 15 else { return nil }
        let parts = text.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for part in parts {
            guard part.count >= 1, part.count <= 3 else { return nil }
            // A leading zero is refused: some parsers read such a number as octal, and one text
            // must not be able to mean two addresses.
            if part.count > 1, part.first == UInt8(ascii: "0") { return nil }
            var value = 0
            for byte in part {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            guard value <= 255 else { return nil }
            out.append(UInt8(value))
        }
        return out
    }

    private static func parseIPv6(_ text: [UInt8]) -> [UInt8]? {
        // The longest form is six groups followed by a dotted quad: 45 characters.
        guard text.count >= 2, text.count <= 45 else { return nil }
        let colon = UInt8(ascii: ":")

        // Where the first "::" is. A second one, or a third colon in a row, leaves an empty
        // group in what follows and is refused there.
        var gap: Int?
        for index in 0..<(text.count - 1) where text[index] == colon && text[index + 1] == colon {
            gap = index
            break
        }

        func groups(_ part: ArraySlice<UInt8>, dottedTail: Bool) -> [UInt16]? {
            if part.isEmpty { return [] }
            let pieces = part.split(separator: colon, omittingEmptySubsequences: false)
            var out: [UInt16] = []
            for (position, piece) in pieces.enumerated() {
                if dottedTail, position == pieces.count - 1, piece.contains(UInt8(ascii: ".")) {
                    guard let v4 = parseIPv4(piece) else { return nil }
                    out.append(UInt16(v4[0]) << 8 | UInt16(v4[1]))
                    out.append(UInt16(v4[2]) << 8 | UInt16(v4[3]))
                    continue
                }
                // An empty piece here is a stray colon at either end.
                guard piece.count >= 1, piece.count <= 4 else { return nil }
                var value: UInt16 = 0
                for byte in piece {
                    guard let digit = hexValue(byte) else { return nil }
                    value = value << 4 | UInt16(digit)
                }
                out.append(value)
            }
            return out
        }

        let all: [UInt16]
        if let gap = gap {
            // The dotted form can only be the very end of the address, so only after the "::".
            guard let head = groups(text[..<gap], dottedTail: false),
                  let tail = groups(text[(gap + 2)...], dottedTail: true) else { return nil }
            // "::" stands for at least one group of zeros.
            guard head.count + tail.count <= 7 else { return nil }
            all = head + [UInt16](repeating: 0, count: 8 - head.count - tail.count) + tail
        } else {
            guard let whole = groups(text[...], dottedTail: true), whole.count == 8 else { return nil }
            all = whole
        }

        var out: [UInt8] = []
        out.reserveCapacity(16)
        for group in all {
            out.append(UInt8(group >> 8))
            out.append(UInt8(group & 0xff))
        }
        return out
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48          // 0-9
        case 97...102: return byte - 97 + 10    // a-f
        case 65...70: return byte - 65 + 10     // A-F
        default: return nil
        }
    }
}

// What the standard library prints for an address is the truncated form, so that an address that
// ends up in a log line, an assertion message or a dump by accident is not the whole address.
extension IPAddress: CustomStringConvertible, CustomReflectable {
    public var description: String { redacted }

    public var customMirror: Mirror { Mirror(self, children: []) }
}
