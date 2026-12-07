import Foundation

// A strict JSON reader, with base64 and hexadecimal to go with it (0.4.0).
//
// The update check reads three JSON documents that arrive with a download: the Sigstore bundle,
// the transparency log's record inside it and the signed statement inside that. The root helper
// reads them, so the reader is written out here rather than taken from Foundation:
// - it behaves the same on Linux, where the tests run, and on macOS, where it matters;
// - it is bounded (size, depth, number of values) and cannot be made to recurse without limit;
// - it refuses what JSON leaves open: a key that occurs twice in one object (which of the two
//   counts differs from reader to reader), text that is not UTF-8, an unpaired surrogate, a byte
//   order mark, anything after the value;
// - it compares keys and strings byte for byte. Swift's `==` on `String` holds for canonically
//   equivalent text, so a KELVIN SIGN would pass for the letter K; nothing here may depend on that.

/// One JSON value. Numbers keep their text: the documents read here carry whole numbers only where
/// it matters, and what is not looked at is not interpreted.
enum StrictJSON: Equatable, Sendable {
    case object([Member])
    case array([StrictJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    struct Member: Equatable, Sendable {
        let key: String
        let value: StrictJSON
    }

    /// The value `bytes` are, or `nil` when they are not exactly one JSON value within the caps.
    static func parse(_ bytes: [UInt8], maxDepth: Int = 32, maxValues: Int = 4096) -> StrictJSON? {
        // Valid UTF-8 as a whole first; after that the parser can work on bytes.
        guard Array(String(decoding: bytes, as: UTF8.self).utf8) == bytes else { return nil }
        var parser = Parser(bytes: bytes, at: 0, depthLeft: maxDepth, valuesLeft: maxValues)
        parser.skipSpace()
        guard let value = parser.value() else { return nil }
        parser.skipSpace()
        return parser.at == bytes.count ? value : nil
    }

    /// The member of an object with this key, compared byte for byte.
    subscript(key: String) -> StrictJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { StrictJSON.same($0.key, key) }?.value
    }

    var string: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    var array: [StrictJSON]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var members: [Member]? {
        if case .object(let members) = self { return members }
        return nil
    }

    /// A whole number of zero or more in 63 bits, written as JSON writes it (no sign, no leading
    /// zero, no fraction, no exponent), whether as a number or, as protobuf's JSON form has 64-bit
    /// numbers, as a string of the same digits.
    var wholeNumber: Int64? {
        let text: String
        switch self {
        case .number(let digits), .string(let digits): text = digits
        default: return nil
        }
        return StrictJSON.wholeNumber(Array(text.utf8))
    }

    static func wholeNumber(_ digits: [UInt8]) -> Int64? {
        guard !digits.isEmpty, digits.count <= 18, digits.count == 1 || digits[0] != UInt8(ascii: "0") else { return nil }
        var value: Int64 = 0
        for digit in digits {
            guard digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "9") else { return nil }
            value = value * 10 + Int64(digit - UInt8(ascii: "0"))
        }
        return value
    }

    /// Whether two strings are the same bytes.
    static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    private struct Parser {
        let bytes: [UInt8]
        var at: Int
        var depthLeft: Int
        var valuesLeft: Int

        var peek: UInt8? { at < bytes.count ? bytes[at] : nil }

        mutating func skipSpace() {
            while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { at += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard peek == byte else { return false }
            at += 1
            return true
        }

        mutating func take(word: String) -> Bool {
            let wanted = Array(word.utf8)
            guard at + wanted.count <= bytes.count, Array(bytes[at..<at + wanted.count]) == wanted else { return false }
            at += wanted.count
            return true
        }

        mutating func value() -> StrictJSON? {
            valuesLeft -= 1
            guard valuesLeft >= 0, let byte = peek else { return nil }
            switch byte {
            case UInt8(ascii: "{"): return object()
            case UInt8(ascii: "["): return array()
            case UInt8(ascii: "\""): return string().map { .string($0) }
            case UInt8(ascii: "t"): return take(word: "true") ? .bool(true) : nil
            case UInt8(ascii: "f"): return take(word: "false") ? .bool(false) : nil
            case UInt8(ascii: "n"): return take(word: "null") ? .null : nil
            default: return number()
            }
        }

        mutating func object() -> StrictJSON? {
            guard depthLeft > 0, take(UInt8(ascii: "{")) else { return nil }
            depthLeft -= 1
            defer { depthLeft += 1 }
            var members: [Member] = []
            var seen = Set<[UInt8]>()
            skipSpace()
            if take(UInt8(ascii: "}")) { return .object(members) }
            while true {
                skipSpace()
                guard let key = string(), seen.insert(Array(key.utf8)).inserted else { return nil }
                skipSpace()
                guard take(UInt8(ascii: ":")) else { return nil }
                skipSpace()
                guard let value = value() else { return nil }
                members.append(Member(key: key, value: value))
                skipSpace()
                if take(UInt8(ascii: "}")) { return .object(members) }
                guard take(UInt8(ascii: ",")) else { return nil }
            }
        }

        mutating func array() -> StrictJSON? {
            guard depthLeft > 0, take(UInt8(ascii: "[")) else { return nil }
            depthLeft -= 1
            defer { depthLeft += 1 }
            var items: [StrictJSON] = []
            skipSpace()
            if take(UInt8(ascii: "]")) { return .array(items) }
            while true {
                skipSpace()
                guard let value = value() else { return nil }
                items.append(value)
                skipSpace()
                if take(UInt8(ascii: "]")) { return .array(items) }
                guard take(UInt8(ascii: ",")) else { return nil }
            }
        }

        /// A string: no raw control character, the escapes of RFC 8259 and no other, and a
        /// `\u` surrogate only as half of a pair.
        mutating func string() -> String? {
            guard take(UInt8(ascii: "\"")) else { return nil }
            var out: [UInt8] = []
            while let byte = peek {
                at += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return String(decoding: out, as: UTF8.self)
                case 0..<0x20:
                    return nil
                case UInt8(ascii: "\\"):
                    guard let escape = peek else { return nil }
                    at += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        guard var scalar = hex4() else { return nil }
                        if scalar >= 0xD800 && scalar <= 0xDBFF {
                            guard take(UInt8(ascii: "\\")), take(UInt8(ascii: "u")),
                                  let low = hex4(), low >= 0xDC00, low <= 0xDFFF else { return nil }
                            scalar = 0x10000 + (scalar - 0xD800) << 10 + (low - 0xDC00)
                        }
                        guard let unicode = Unicode.Scalar(scalar) else { return nil }
                        out.append(contentsOf: Array(String(Character(unicode)).utf8))
                    default:
                        return nil
                    }
                default:
                    out.append(byte)
                }
            }
            return nil
        }

        mutating func hex4() -> UInt32? {
            guard at + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for byte in bytes[at..<at + 4] {
                guard let digit = StrictHex.value(byte) else { return nil }
                value = value << 4 | UInt32(digit)
            }
            at += 4
            return value
        }

        /// A number as RFC 8259 writes it: -? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?
        mutating func number() -> StrictJSON? {
            let start = at
            func isDigit(_ byte: UInt8?) -> Bool { byte.map { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") } ?? false }
            _ = take(UInt8(ascii: "-"))
            if take(UInt8(ascii: "0")) {
                // A zero stands alone.
            } else {
                guard isDigit(peek) else { return nil }
                while isDigit(peek) { at += 1 }
            }
            if take(UInt8(ascii: ".")) {
                guard isDigit(peek) else { return nil }
                while isDigit(peek) { at += 1 }
            }
            if take(UInt8(ascii: "e")) || take(UInt8(ascii: "E")) {
                if !take(UInt8(ascii: "+")) { _ = take(UInt8(ascii: "-")) }
                guard isDigit(peek) else { return nil }
                while isDigit(peek) { at += 1 }
            }
            guard at - start <= 64 else { return nil }
            return .number(String(decoding: bytes[start..<at], as: UTF8.self))
        }
    }
}

/// Base64 as RFC 4648 section 4 writes it, and only so: the standard alphabet, padded to a
/// multiple of four, no line breaks or spaces, and the unused bits of the last character zero.
/// One byte string then has one text, which is what lets a text be compared in place of its bytes
/// and be put back, as it came, into a message whose signature is checked.
enum StrictBase64 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    private static func value(_ character: UInt8) -> UInt32? {
        switch character {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return UInt32(character - UInt8(ascii: "A"))
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return UInt32(character - UInt8(ascii: "a")) + 26
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return UInt32(character - UInt8(ascii: "0")) + 52
        case UInt8(ascii: "+"): return 62
        case UInt8(ascii: "/"): return 63
        default: return nil
        }
    }

    static func decode(_ text: [UInt8]) -> [UInt8]? {
        guard text.count % 4 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(text.count / 4 * 3)
        var index = 0
        while index < text.count {
            let isLast = index + 4 == text.count
            var padding = 0
            if isLast {
                if text[index + 3] == UInt8(ascii: "=") { padding = 1 }
                if padding == 1 && text[index + 2] == UInt8(ascii: "=") { padding = 2 }
            }
            var group: UInt32 = 0
            for offset in 0..<4 - padding {
                guard let bits = value(text[index + offset]) else { return nil }
                group |= bits << UInt32(18 - 6 * offset)
            }
            // What padding leaves unused must be zero: "QQ==" is the one text for the byte 0x41.
            guard padding == 0 || group & (padding == 1 ? 0xFF : 0xFFFF) == 0 else { return nil }
            out.append(UInt8(truncatingIfNeeded: group >> 16))
            if padding < 2 { out.append(UInt8(truncatingIfNeeded: group >> 8)) }
            if padding < 1 { out.append(UInt8(truncatingIfNeeded: group)) }
            index += 4
        }
        return out
    }

    static func decode(_ text: String) -> [UInt8]? { decode(Array(text.utf8)) }

    static func encode(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count + 2) / 3 * 4)
        var index = 0
        while index < bytes.count {
            let left = bytes.count - index
            var group = UInt32(bytes[index]) << 16
            if left > 1 { group |= UInt32(bytes[index + 1]) << 8 }
            if left > 2 { group |= UInt32(bytes[index + 2]) }
            out.append(alphabet[Int(group >> 18 & 63)])
            out.append(alphabet[Int(group >> 12 & 63)])
            out.append(left > 1 ? alphabet[Int(group >> 6 & 63)] : UInt8(ascii: "="))
            out.append(left > 2 ? alphabet[Int(group & 63)] : UInt8(ascii: "="))
            index += 3
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Hexadecimal. Digests are compared as bytes, so either case is read; what is written is lower
/// case, as the transparency log writes its own identifier.
enum StrictHex {
    static func value(_ character: UInt8) -> UInt8? {
        switch character {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return character - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return character - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return character - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    static func decode(_ text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = value(digits[index]), let low = value(digits[index + 1]) else { return nil }
            out.append(high << 4 | low)
        }
        return out
    }

    static func encode(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
