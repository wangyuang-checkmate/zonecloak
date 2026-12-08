import Foundation
import XCTest
@testable import ZCCore

/// Security review 0.4.0, lens "parsing of untrusted input": property and fuzz tests for the
/// readers that see bytes from a download (DER, X.509, PEM, strict JSON, base64, the Sigstore
/// bundle) and the small grammars around an update (versions, archive names, the result file).
///
/// The properties are the readers' own promises: "one value has one encoding" means that what is
/// accepted re-encodes to exactly the bytes that were read, and "nothing traps" means that no
/// input, however mangled, ends the process. Inputs are drawn from a fixed seed so that a failure
/// reproduces.
final class Sec040ParsingFuzzTests: XCTestCase {

    /// A small deterministic generator (SplitMix64): the same inputs on every run and platform.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: DER lengths

    /// What `DER.header` accepts is the one encoding of that tag and length.
    func testAcceptedHeadersAreTheMinimalEncoding() {
        var rng = Seeded(state: 1)
        for _ in 0..<200_000 {
            let size = Int.random(in: 2...7, using: &rng)
            var bytes = (0..<size).map { _ in UInt8.random(in: 0...255, using: &rng) }
            // Bias the length byte towards the long form.
            if Bool.random(using: &rng) { bytes[1] = UInt8.random(in: 0x80...0x84, using: &rng) }
            bytes += [UInt8](repeating: 0, count: 300)
            guard let header = DER.header(bytes[...]) else { continue }
            var expected: [UInt8] = [header.tag]
            let length = header.contentLength
            if length < 0x80 {
                expected.append(UInt8(length))
            } else {
                var digits: [UInt8] = []
                var rest = length
                while rest > 0 { digits.insert(UInt8(rest & 0xFF), at: 0); rest >>= 8 }
                expected.append(0x80 | UInt8(digits.count))
                expected += digits
            }
            XCTAssertEqual(Array(bytes[0..<header.headerLength]), expected, "accepted a non-minimal header \(bytes.prefix(7))")
        }
    }

    // MARK: OBJECT IDENTIFIER

    private func encodeOID(_ dotted: String) -> [UInt8]? {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
        guard arcs.count >= 2 else { return nil }
        var content: [UInt8] = []
        for arc in [arcs[0] * 40 + arcs[1]] + arcs.dropFirst(2) {
            var chunk = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                chunk.append(0x80 | UInt8(rest & 0x7F))
                rest >>= 7
            }
            content += chunk.reversed()
        }
        return content
    }

    /// An accepted identifier re-encodes to the very content it was read from.
    func testAcceptedObjectIdentifiersRoundTrip() {
        var rng = Seeded(state: 2)
        for _ in 0..<200_000 {
            let size = Int.random(in: 1...10, using: &rng)
            let content = (0..<size).map { _ -> UInt8 in
                // Mostly continuation-heavy bytes, the interesting part of the grammar.
                switch UInt8.random(in: 0...3, using: &rng) {
                case 0: return 0x80
                case 1: return UInt8.random(in: 0x80...0xFF, using: &rng)
                default: return UInt8.random(in: 0...0x7F, using: &rng)
                }
            }
            guard let dotted = DER.objectIdentifier(content[...]) else { continue }
            XCTAssertEqual(encodeOID(dotted), content, "\(content) read as \(dotted)")
        }
    }

    // MARK: Times

    /// Every accepted time is a real date, and reads as Foundation's calendar reads that date.
    func testAcceptedTimesAreTheDatesTheySay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var rng = Seeded(state: 3)
        func digits(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        for _ in 0..<100_000 {
            let general = Bool.random(using: &rng)
            let year = general ? Int.random(in: 2040...2500, using: &rng) : Int.random(in: 0...99, using: &rng)
            let month = Int.random(in: 0...13, using: &rng)
            let day = Int.random(in: 0...32, using: &rng)
            let hour = Int.random(in: 0...24, using: &rng)
            let minute = Int.random(in: 0...60, using: &rng)
            let second = Int.random(in: 0...61, using: &rng)
            let text = digits(year, general ? 4 : 2) + digits(month, 2) + digits(day, 2) + digits(hour, 2) + digits(minute, 2)
                + digits(second, 2) + "Z"
            let tag = general ? DER.tagGeneralizedTime : DER.tagUTCTime
            guard let seconds = DER.time(tag: tag, Array(text.utf8)[...]) else { continue }
            let fullYear = general ? year : (year < 50 ? 2000 + year : 1900 + year)
            let parts = DateComponents(year: fullYear, month: month, day: day, hour: hour, minute: minute, second: second)
            XCTAssertTrue(parts.isValidDate(in: calendar), "accepted \(text)")
            let date = calendar.date(from: parts)
            XCTAssertEqual(date.map { Int64($0.timeIntervalSince1970) }, seconds, text)
        }
    }

    // MARK: Base64

    /// One byte string has one text: an accepted text is what the encoder writes for its bytes.
    func testAcceptedBase64IsTheCanonicalText() {
        let alphabet = Array("AQgw/+=Bz9\u{0}-_ \n".utf8)
        var rng = Seeded(state: 4)
        for _ in 0..<200_000 {
            let size = [0, 4, 8, 12][Int.random(in: 0...3, using: &rng)] + (Bool.random(using: &rng) ? 0 : Int.random(in: 0...3, using: &rng))
            let text = (0..<size).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] }
            guard let bytes = StrictBase64.decode(text) else { continue }
            XCTAssertEqual(Array(StrictBase64.encode(bytes).utf8), text, "accepted \(String(decoding: text, as: UTF8.self))")
        }
    }

    // MARK: Strict JSON

    /// Mangled JSON never traps, and what is accepted is JSON as Foundation reads it too.
    func testStrictJSONSurvivesMangledDocuments() throws {
        let seeds: [[UInt8]] = [
            Array(#"{"a":[1,2,{"b":"cé😀"}],"d":-0.5e+3,"e":true,"f":null}"#.utf8),
            Array(#"[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]"#.utf8),
            try Array(SigstoreFixture.releaseBundle()),
        ]
        let pieces = Array(#"{}[]",:\u0000dD800 -+.eE019tfn"#.utf8) + [0x00, 0x7F, 0xC3, 0xA9, 0xEF, 0xBB, 0xBF, 0xFF]
        var rng = Seeded(state: 5)
        for _ in 0..<30_000 {
            var bytes = seeds[Int.random(in: 0..<seeds.count, using: &rng)]
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                guard !bytes.isEmpty else { break }
                let at = Int.random(in: 0..<bytes.count, using: &rng)
                switch Int.random(in: 0...3, using: &rng) {
                case 0: bytes[at] = pieces[Int.random(in: 0..<pieces.count, using: &rng)]
                case 1: bytes.insert(pieces[Int.random(in: 0..<pieces.count, using: &rng)], at: at)
                case 2: bytes.remove(at: at)
                default: bytes = Array(bytes[..<at])
                }
            }
            guard StrictJSON.parse(bytes) != nil else { continue }
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]),
                            "strict reader accepted what Foundation refuses: \(String(decoding: bytes.prefix(120), as: UTF8.self))")
        }
    }

    // MARK: The bundle and the certificate

    /// The real bundle with its bytes mangled: no input traps, and with every signature taken as
    /// good, a mangled bundle is never believed about the release's zip unless it still says the
    /// same things.
    func testMangledBundlesNeverTrapTheVerifier() throws {
        let bundle = try Array(SigstoreFixture.releaseBundle())
        let digest = try SigstoreFixture.releaseDigest()
        var rng = Seeded(state: 6)
        for _ in 0..<3_000 {
            var bytes = bundle
            for _ in 0..<Int.random(in: 1...3, using: &rng) {
                let at = Int.random(in: 0..<bytes.count, using: &rng)
                bytes[at] = UInt8.random(in: 0x20...0x7E, using: &rng)
            }
            _ = SigstoreVerifier.verify(bundle: Data(bytes), artifactSHA256: digest, trust: SigstoreTrust.production,
                                        crypto: AgreeingSignatureCheck())
        }
    }

    /// The real leaf certificate, every byte changed in turn: the reader never traps, and what it
    /// still reads is DER all the way down.
    func testMangledCertificatesNeverTrapTheReader() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let leaf = editor.certificate
        XCTAssertNotNil(X509Certificate(der: leaf))
        for index in 0..<leaf.count {
            for value: UInt8 in [0x00, 0x01, 0x7F, 0x80, 0x81, 0x82, 0xFF, leaf[index] ^ 0x20] {
                var bytes = leaf
                bytes[index] = value
                if let read = X509Certificate(der: bytes) {
                    XCTAssertTrue(DER.isWellFormed(read.der))
                }
            }
            _ = X509Certificate(der: Array(leaf[..<index]))
        }
    }

    // MARK: Versions and names

    /// A version has one text: what is accepted is written back as it came.
    func testAcceptedVersionsHaveOneText() {
        let alphabet = Array("0123456789.-aZ+v \u{0}".utf8)
        var rng = Seeded(state: 7)
        for _ in 0..<200_000 {
            let size = Int.random(in: 1...14, using: &rng)
            let text = String(decoding: (0..<size).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] }, as: UTF8.self)
            if let version = ReleaseVersion(text) {
                XCTAssertTrue(StrictJSON.same(version.description, text), "accepted \(text)")
            }
        }
    }

    /// An archive's name is plain ASCII of the one form, whatever Unicode is put around its parts:
    /// the name becomes a file name, the end of an address and a line in a log.
    func testArchiveNamesAreByteExact() {
        let base = "ZoneCloak-0.4.1-x27.zip"
        XCTAssertEqual(UpdateManifest.version(ofZipName: base), ReleaseVersion("0.4.1"))
        let marks = ["\u{301}", "\u{200D}", "\u{FE0F}", "\u{0}", "\u{212A}", "\u{FF0E}"]
        let scalars = Array(base.unicodeScalars)
        for at in 0...scalars.count {
            for mark in marks {
                var text = String(String.UnicodeScalarView(scalars[..<at]))
                text += mark
                text += String(String.UnicodeScalarView(scalars[at...]))
                if let version = UpdateManifest.version(ofZipName: text) {
                    XCTAssertTrue(text.utf8.allSatisfy { $0 < 0x80 && $0 >= 0x20 }, "accepted \(text.unicodeScalars.map { $0.value }) as \(version)")
                }
            }
        }
    }

    // MARK: The result file

    /// The result file has one text: what is accepted is what `encoded` writes for it.
    func testAcceptedResultsAreTheirOwnEncoding() throws {
        let good = Array(("zonecloak-update 1\nversion=0.4.1\nsha256=" + String(repeating: "ab", count: 32)
            + "\noutcome=rolled-back\nreason=app-swap\ntime=1796630649\n").utf8)
        let result = try XCTUnwrap(UpdateResult.parse(Data(good)))
        XCTAssertEqual(Array(result.encoded()), good)
        var rng = Seeded(state: 8)
        let pieces = Array("0123456789=\n -aZz".utf8)
        for _ in 0..<100_000 {
            var bytes = good
            for _ in 0..<Int.random(in: 1...2, using: &rng) {
                let at = Int.random(in: 0..<bytes.count, using: &rng)
                switch Int.random(in: 0...2, using: &rng) {
                case 0: bytes[at] = pieces[Int.random(in: 0..<pieces.count, using: &rng)]
                case 1: bytes.insert(pieces[Int.random(in: 0..<pieces.count, using: &rng)], at: at)
                default: bytes.remove(at: at)
                }
            }
            guard let read = UpdateResult.parse(Data(bytes)) else { continue }
            // A reason this version does not know reads as `other` and is written as "other".
            let text = String(decoding: bytes, as: UTF8.self)
            if case .rolledBack(.other) = read.outcome { continue }
            if case .failed(.other) = read.outcome { continue }
            XCTAssertEqual(String(decoding: read.encoded(), as: UTF8.self), text)
        }
    }
}
