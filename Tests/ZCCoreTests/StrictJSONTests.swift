import XCTest
@testable import ZCCore

/// The JSON, base64 and hexadecimal readers the update check reads a download with. One text, one
/// meaning: whatever two readers could take two ways is refused.
final class StrictJSONTests: XCTestCase {

    private func parse(_ text: String, maxDepth: Int = 32, maxValues: Int = 4096) -> StrictJSON? {
        StrictJSON.parse(Array(text.utf8), maxDepth: maxDepth, maxValues: maxValues)
    }

    func testValuesAreRead() {
        XCTAssertEqual(parse("null"), .null)
        XCTAssertEqual(parse(" true "), .bool(true))
        XCTAssertEqual(parse("false"), .bool(false))
        XCTAssertEqual(parse("\"a\""), .string("a"))
        XCTAssertEqual(parse("12"), .number("12"))
        XCTAssertEqual(parse("-0.5e+10"), .number("-0.5e+10"))
        XCTAssertEqual(parse("[]"), .array([]))
        XCTAssertEqual(parse("{}"), .object([]))
        XCTAssertEqual(parse("\t{ \"a\" : [ 1 , \"b\" , null ] ,\r\n \"c\" : { } }\n"),
                       .object([.init(key: "a", value: .array([.number("1"), .string("b"), .null])), .init(key: "c", value: .object([]))]))
        XCTAssertEqual(parse("\"\\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041\\u00e9\\ud83d\\ude00\""), .string("\"\\/\u{08}\u{0C}\n\r\tAé😀"))
        XCTAssertEqual(parse("\"é😀\""), .string("é😀"))
    }

    func testWhatIsNotExactlyOneJSONValueIsRefused() {
        let refused = [
            "", " ", "{", "}", "[", "]", "{]", "[}", "[1,]", "[,1]", "{\"a\":1,}", "{,}", "{\"a\"}", "{\"a\":}", "{a:1}", "{1:1}",
            "{'a':1}", "'a'", "\"a", "a\"", "nul", "NULL", "True", "tru", "truefalse", "{} {}", "{}{}", "[] 1", "1 2", "1,",
            "01", "-", "+1", "1.", ".5", "1e", "1e+", "-01", "0x10", "1_000", "NaN", "Infinity", "-Infinity",
            "\"\\x41\"", "\"\\u12\"", "\"\\u12G4\"", "\"\\a\"", "\"\\\"", "\"\t\"", "\"\n\"", "\"\u{0}\"", "\"\u{1F}\"",
            "\"\\ud83d\"", "\"\\ud83d\\u0041\"", "\"\\ude00\"", "\"\\ude00\\ud83d\"", "\"\\ud83dx\"",
            "// comment\n1", "/* c */ 1", "[1 2]", "{\"a\":1 \"b\":2}", "{\"a\":1}x",
        ]
        for text in refused {
            XCTAssertNil(parse(text), text.debugDescription)
        }
        // Not UTF-8, a byte order mark, a NUL after the value.
        XCTAssertNil(StrictJSON.parse([0x22, 0xFF, 0x22]))
        XCTAssertNil(StrictJSON.parse([0x22, 0xC3, 0x28, 0x22]))
        XCTAssertNil(StrictJSON.parse([0x22, 0xED, 0xA0, 0x80, 0x22]))
        XCTAssertNil(StrictJSON.parse([0xEF, 0xBB, 0xBF] + Array("{}".utf8)))
        XCTAssertNil(StrictJSON.parse(Array("{}".utf8) + [0x00]))
        // A number longer than any number here is.
        XCTAssertNotNil(parse(String(repeating: "1", count: 64)))
        XCTAssertNil(parse(String(repeating: "1", count: 65)))
    }

    /// Which of two members with one key counts differs from reader to reader, so neither does.
    func testAKeyTwiceInOneObjectIsRefused() {
        XCTAssertNil(parse("{\"a\":1,\"a\":2}"))
        XCTAssertNil(parse("{\"a\":1,\"b\":2,\"a\":1}"))
        XCTAssertNil(parse("{\"x\":{\"a\":1,\"a\":1}}"))
        XCTAssertNil(parse("[{\"a\":1,\"a\":1}]"))
        // The same key written with an escape is the same key.
        XCTAssertNil(parse("{\"a\":1,\"\\u0061\":2}"))
        // In two objects it is two keys.
        XCTAssertNotNil(parse("[{\"a\":1},{\"a\":1}]"))
        XCTAssertNotNil(parse("{\"a\":{\"a\":1}}"))
    }

    /// Keys and strings are bytes. Swift's `==` on `String` would call a KELVIN SIGN a letter K
    /// and a composed "é" its decomposed form; nothing read here may.
    func testKeysAndStringsAreComparedByteForByte() throws {
        let kelvin = "\u{212A}", composed = "\u{E9}", decomposed = "e\u{301}"
        XCTAssertEqual(composed, decomposed, "what Swift says, and why it is not asked")
        XCTAssertFalse(StrictJSON.same(composed, decomposed))
        XCTAssertFalse(StrictJSON.same("K", kelvin))
        XCTAssertTrue(StrictJSON.same("K", "K"))
        // Two keys Swift would call equal are two keys, and each is found only by its own bytes.
        let object = try XCTUnwrap(parse("{\"\(composed)\":1,\"\(decomposed)\":2}"))
        XCTAssertEqual(object[composed], .number("1"))
        XCTAssertEqual(object[decomposed], .number("2"))
        XCTAssertNil(parse("{\"\(composed)\":1}")?[decomposed])
        XCTAssertNil(parse("{\"mediaType\":1}")?["mediatype"])
        XCTAssertNil(parse("[1]")?["0"])
    }

    func testDepthAndCountAreBounded() {
        func nested(_ depth: Int) -> String { String(repeating: "[", count: depth) + String(repeating: "]", count: depth) }
        XCTAssertNotNil(parse(nested(32)))
        XCTAssertNil(parse(nested(33)))
        XCTAssertNotNil(parse(nested(8), maxDepth: 8))
        XCTAssertNil(parse(nested(9), maxDepth: 8))
        XCTAssertNil(parse(String(repeating: "{\"a\":", count: 33) + "1" + String(repeating: "}", count: 33)))
        // A depth bomb the size of a whole bundle is refused without descending into it.
        XCTAssertNil(parse(String(repeating: "[", count: 60_000)))
        XCTAssertNil(parse(nested(30_000)))
        // Values in all: an array of n numbers is n + 1 values.
        func numbers(_ count: Int) -> String { "[" + Array(repeating: "1", count: count).joined(separator: ",") + "]" }
        XCTAssertNotNil(parse(numbers(4095)))
        XCTAssertNil(parse(numbers(4096)))
        XCTAssertNotNil(parse(numbers(63), maxValues: 64))
        XCTAssertNil(parse(numbers(64), maxValues: 64))
    }

    func testWholeNumbers() {
        XCTAssertEqual(parse("0")?.wholeNumber, 0)
        XCTAssertEqual(parse("1796630649")?.wholeNumber, 1_796_630_649)
        XCTAssertEqual(parse("\"1796630649\"")?.wholeNumber, 1_796_630_649, "protobuf's JSON writes 64-bit numbers as strings")
        XCTAssertEqual(parse("999999999999999999")?.wholeNumber, 999_999_999_999_999_999)
        for text in ["-1", "1.0", "1e3", "01", "\"01\"", "\"\"", "\" 1\"", "\"1 \"", "\"+1\"", "\"0x1\"", "\"١\"", "1000000000000000000",
                     "\"9223372036854775808\"", "true", "null", "[1]"] {
            XCTAssertNil(parse(text)?.wholeNumber, text)
        }
    }

    func testAccessors() {
        XCTAssertEqual(parse("\"a\"")?.string, "a")
        XCTAssertNil(parse("1")?.string)
        XCTAssertEqual(parse("[1]")?.array, [.number("1")])
        XCTAssertNil(parse("{}")?.array)
        XCTAssertEqual(parse("{\"a\":1}")?.members?.map(\.key), ["a"])
        XCTAssertNil(parse("[]")?.members)
    }

    // MARK: Base64 and hexadecimal

    func testBase64HasOneTextForOneByteString() {
        let cases: [([UInt8], String)] = [([], ""), ([0x66], "Zg=="), ([0x66, 0x6F], "Zm8="), ([0x66, 0x6F, 0x6F], "Zm9v"),
                                           ([0xFB, 0xFF, 0xBE], "+/++"), ([0x41], "QQ=="), ([0x00, 0x00, 0x00, 0x00], "AAAAAA==")]
        for (bytes, text) in cases {
            XCTAssertEqual(StrictBase64.encode(bytes), text)
            XCTAssertEqual(StrictBase64.decode(text), bytes, text)
        }
        let refused = ["Zg", "Zg=", "Zm8", "Z", "Zg==Zg==", "Zg==\n", "Zm9v\n", " Zm9v", "Zm 9v", "Zm9v ", "Z=9v", "====", "=Zg=", "Zg=a",
                       "QR==", "QQ=", "Zm9=", "Zm+=", "-_-_", "Zm9v====", "Zm\r\n9v", "Zm9vZg", "Z\u{0}==", "Zé=="]
        for text in refused {
            XCTAssertNil(StrictBase64.decode(text), text.debugDescription)
        }
        // Every byte string comes back as it went in.
        for length in 0..<70 {
            let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ length) }
            XCTAssertEqual(StrictBase64.decode(StrictBase64.encode(bytes)), bytes)
            XCTAssertEqual(StrictBase64.encode(bytes), Data(bytes).base64EncodedString())
        }
    }

    func testHexadecimal() {
        XCTAssertEqual(StrictHex.decode("00ff10Ab"), [0x00, 0xFF, 0x10, 0xAB])
        XCTAssertEqual(StrictHex.decode(""), [])
        XCTAssertEqual(StrictHex.encode([0x00, 0xFF, 0x10, 0xAB]), "00ff10ab")
        for text in ["0", "0g", "0x00", " 00", "00 ", "0０"] {
            XCTAssertNil(StrictHex.decode(text), text)
        }
    }
}
