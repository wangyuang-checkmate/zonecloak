import XCTest
@testable import ZCCore

/// The DER reader and the slice of X.509 on top of it. What it is given comes with a download, so
/// most of this is about what it refuses: every freedom BER has and DER does not, every bound, and
/// every certificate that is not of the one shape the update check reads.
final class DERTests: XCTestCase {

    // MARK: A writer, for the tests only

    private func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        let count = content.count
        if count < 0x80 { return [tag, UInt8(count)] + content }
        if count < 0x100 { return [tag, 0x81, UInt8(count)] + content }
        return [tag, 0x82, UInt8(count >> 8), UInt8(count & 0xFF)] + content
    }

    private func oid(_ dotted: String) -> [UInt8] {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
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
        return tlv(0x06, content)
    }

    private func nested(_ depth: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x05, 0x00]
        for _ in 1..<depth { bytes = tlv(0x30, bytes) }
        return bytes
    }

    // MARK: The reader

    func testOneElementIsReadWithItsContentAndItsWholeEncoding() throws {
        var reader = DER.Reader([0x30, 0x03, 0x02, 0x01, 0x05, 0x04, 0x00])
        let sequence = try XCTUnwrap(reader.next(DER.tagSequence))
        XCTAssertEqual(Array(sequence.content), [0x02, 0x01, 0x05])
        XCTAssertEqual(Array(sequence.encoded), [0x30, 0x03, 0x02, 0x01, 0x05])
        XCTAssertTrue(sequence.isConstructed)
        XCTAssertFalse(reader.isAtEnd)
        XCTAssertEqual(reader.nextTag, DER.tagOctetString)
        // Asking for another tag reads nothing.
        XCTAssertNil(reader.next(DER.tagInteger))
        let empty = try XCTUnwrap(reader.next(DER.tagOctetString))
        XCTAssertTrue(empty.content.isEmpty)
        XCTAssertFalse(empty.isConstructed)
        XCTAssertTrue(reader.isAtEnd)
        XCTAssertNil(reader.next())
    }

    func testLongLengthsAreReadInTheirOneForm() throws {
        for count in [0x7F, 0x80, 0xFF, 0x100, 0xFFFF] {
            let content = [UInt8](repeating: 0xAA, count: count)
            var reader = DER.Reader(tlv(0x04, content))
            XCTAssertEqual(reader.next(DER.tagOctetString).map { Array($0.content) }, content, "\(count)")
            XCTAssertTrue(reader.isAtEnd)
        }
        // Three and four length bytes, where the length needs them.
        var three = DER.Reader([0x04, 0x83, 0x01, 0x00, 0x00] + [UInt8](repeating: 1, count: 0x10000))
        XCTAssertEqual(three.next()?.content.count, 0x10000)
        var four = DER.Reader([0x04, 0x84, 0x01, 0x00, 0x00, 0x00] + [UInt8](repeating: 1, count: 0x1000000))
        XCTAssertEqual(four.next()?.content.count, 0x1000000)
    }

    /// What is not DER is refused: by the reader, and by the check of a whole input.
    func testWhatIsNotDERIsRefused() {
        let filler = [UInt8](repeating: 0, count: 300)
        let cases: [(String, [UInt8])] = [
            ("nothing", []),
            ("a tag alone", [0x30]),
            ("a long length with no length bytes", [0x30, 0x81]),
            ("a long length cut short", [0x30, 0x82, 0x01]),
            ("a three-byte length cut short", [0x30, 0x83, 0x01, 0x00]),
            ("a length beyond the bytes there are", [0x04, 0x05, 1, 2, 3]),
            ("a length one beyond", [0x04, 0x04, 1, 2, 3]),
            ("a long length beyond the bytes there are", [0x30, 0x81, 0x81] + [UInt8](repeating: 0, count: 0x80)),
            ("a two-byte length beyond the bytes there are", [0x04, 0x82, 0x01, 0x2D] + filler),
            ("the indefinite length", [0x30, 0x80, 0x05, 0x00, 0x00, 0x00]),
            ("the indefinite length on a primitive", [0x04, 0x80, 0x00, 0x00]),
            ("the reserved length byte", [0x04, 0xFF] + filler),
            ("a long form for a short length", [0x04, 0x81, 0x05, 1, 2, 3, 4, 5]),
            ("a long form for 127", [0x04, 0x81, 0x7F] + [UInt8](repeating: 0, count: 0x7F)),
            ("a length with a leading zero", [0x04, 0x82, 0x00, 0x80] + [UInt8](repeating: 0, count: 0x80)),
            ("a three-byte length with a leading zero", [0x04, 0x83, 0x00, 0x01, 0x2C] + filler),
            ("a five-byte length", [0x04, 0x85, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00]),
            ("a five-byte length that would fit", [0x04, 0x85, 0x00, 0x00, 0x00, 0x01, 0x2C] + filler),
            ("an eight-byte length", [0x04, 0x88, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]),
            ("a length of 126 length bytes", [0x04, 0xFE] + filler),
            ("the end-of-contents tag", [0x00, 0x00]),
            ("a tag in the high-number form", [0x1F, 0x21, 0x00]),
            ("a context tag in the high-number form", [0xBF, 0x21, 0x00]),
            // The same with a second byte that would pass for a length that fits: nothing but
            // the tag itself is wrong with these.
            ("a tag in the high-number form, the rest in order", [0x1F, 0x01, 0x00]),
            ("a context tag in the high-number form, the rest in order", [0x9F, 0x01, 0x00]),
        ]
        for (name, bytes) in cases {
            var reader = DER.Reader(bytes)
            XCTAssertNil(reader.next(), name)
            XCTAssertFalse(DER.isWellFormed(bytes), name)
            // Inside a well-formed element it is refused all the same.
            XCTAssertFalse(DER.isWellFormed(tlv(0x30, [0x05, 0x00] + bytes)) && !bytes.isEmpty, name)
        }
    }

    func testAWholeInputIsOneElementWellFormedAllTheWayDown() {
        XCTAssertTrue(DER.isWellFormed([0x05, 0x00]))
        XCTAssertTrue(DER.isWellFormed(tlv(0x30, tlv(0x30, [0x02, 0x01, 0x01]) + [0x04, 0x00])))
        // Bytes after the element.
        XCTAssertFalse(DER.isWellFormed([0x05, 0x00, 0x00]))
        XCTAssertFalse(DER.isWellFormed([0x05, 0x00, 0x05, 0x00]))
        // Rubbish in a corner nobody would read: a child that overruns its parent, a child cut short.
        XCTAssertFalse(DER.isWellFormed([0x30, 0x03, 0x30, 0x05, 0x00]))
        XCTAssertFalse(DER.isWellFormed(tlv(0x30, [0x04, 0x00] + tlv(0xA3, [0x02]))))
        // What is inside a primitive is content and is not judged here.
        XCTAssertTrue(DER.isWellFormed(tlv(0x04, [0x30, 0x80, 0xFF])))
    }

    func testDepthSizeAndCountAreBounded() {
        XCTAssertEqual(DER.maxDepth, 16)
        XCTAssertTrue(DER.isWellFormed(nested(DER.maxDepth)))
        XCTAssertFalse(DER.isWellFormed(nested(DER.maxDepth + 1)))
        // A depth bomb: as deep as the size cap lets it be (4 bytes a level).
        let bomb = nested(4000)
        XCTAssertLessThanOrEqual(bomb.count, DER.maxBytes)
        XCTAssertFalse(DER.isWellFormed(bomb))
        // The size cap, to the byte.
        let most = tlv(0x04, [UInt8](repeating: 0, count: DER.maxBytes - 4))
        XCTAssertEqual(most.count, DER.maxBytes)
        XCTAssertTrue(DER.isWellFormed(most))
        XCTAssertFalse(DER.isWellFormed(tlv(0x04, [UInt8](repeating: 0, count: DER.maxBytes - 3))))
        // The count of elements: 4095 NULLs in a SEQUENCE are 4096 elements, one more is too many.
        func nulls(_ count: Int) -> [UInt8] { tlv(0x30, (0..<count).flatMap { _ in [UInt8(0x05), 0x00] }) }
        XCTAssertTrue(DER.isWellFormed(nulls(DER.maxElements - 1)))
        XCTAssertFalse(DER.isWellFormed(nulls(DER.maxElements)))
    }

    /// Nothing traps and nothing takes long, whatever the bytes: the real certificate cut short at
    /// every length, with every byte altered in turn, and a few thousand inputs of noise.
    func testNoInputTrapsAndEveryAnswerComesAtOnce() throws {
        let leaf = try BundleEditor(SigstoreFixture.releaseBundle()).certificate
        XCTAssertNotNil(X509Certificate(der: leaf))
        let started = Date()
        for length in 0..<leaf.count {
            XCTAssertNil(X509Certificate(der: Array(leaf.prefix(length))), "\(length) bytes")
        }
        var parsed = 0
        for index in leaf.indices {
            for bit in [UInt8(0x01), 0x80] where X509Certificate(der: leaf.flipped(at: index, bit: bit)) != nil { parsed += 1 }
        }
        // Most single-bit changes leave a certificate (its text, its key, its signature changed).
        XCTAssertGreaterThan(parsed, leaf.count / 2)
        var state: UInt64 = 0x243F_6A88_85A3_08D3
        func random() -> UInt8 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for round in 0..<3000 {
            var bytes = (0..<(Int(random()) + 2)).map { _ in random() }
            // Half of them start like a certificate, so that some get past the first tag.
            if round % 2 == 0 { bytes.replaceSubrange(0..<2, with: [0x30, UInt8(min(bytes.count - 2, 0x7F))]) }
            _ = DER.isWellFormed(bytes)
            _ = X509Certificate(der: bytes)
            _ = ECCurve(spki: bytes)
            _ = DER.isECDSASignature(bytes, curve: .p256)
            _ = DER.utf8String(bytes)
            _ = PEM.certificate(bytes)
            _ = DER.objectIdentifier(bytes[...])
            _ = DER.time(tag: DER.tagUTCTime, bytes[...])
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    // MARK: Values

    func testObjectIdentifiers() {
        func content(_ dotted: String) -> ArraySlice<UInt8> { oid(dotted).dropFirst(2) }
        for dotted in ["1.2.840.10045.2.1", "1.2.840.10045.3.1.7", "1.3.132.0.34", "2.5.29.17", "1.3.6.1.4.1.57264.1.20",
                       "0.9.2342", "2.999.4294967295"] {
            XCTAssertEqual(DER.objectIdentifier(content(dotted)), dotted)
        }
        XCTAssertNil(DER.objectIdentifier([]))
        // An arc that starts with 0x80 (a leading zero), one that does not end, one beyond 32 bits.
        XCTAssertNil(DER.objectIdentifier([0x2A, 0x80, 0x01]))
        XCTAssertNil(DER.objectIdentifier([0x2A, 0x86]))
        XCTAssertNil(DER.objectIdentifier([0x2A, 0x90, 0x80, 0x80, 0x80, 0x00]))
        XCTAssertNil(DER.objectIdentifier(ArraySlice([UInt8](repeating: 0x01, count: 33))))
    }

    func testBooleansIntegersAndBitStrings() {
        XCTAssertEqual(DER.boolean([0xFF]), true)
        XCTAssertEqual(DER.boolean([0x00]), false)
        XCTAssertNil(DER.boolean([0x01]))
        XCTAssertNil(DER.boolean([]))
        XCTAssertNil(DER.boolean([0xFF, 0xFF]))

        XCTAssertTrue(DER.isPositiveInteger([0x01], maxBytes: 1))
        XCTAssertTrue(DER.isPositiveInteger([0x00, 0x80], maxBytes: 1))
        XCTAssertTrue(DER.isPositiveInteger([0x7F, 0xFF], maxBytes: 2))
        XCTAssertFalse(DER.isPositiveInteger([], maxBytes: 4))
        XCTAssertFalse(DER.isPositiveInteger([0x00], maxBytes: 4), "zero")
        XCTAssertFalse(DER.isPositiveInteger([0x80], maxBytes: 4), "negative")
        XCTAssertFalse(DER.isPositiveInteger([0x00, 0x7F], maxBytes: 4), "a needless leading zero")
        XCTAssertFalse(DER.isPositiveInteger([0x00, 0x00, 0x80], maxBytes: 4), "two leading zeros")
        XCTAssertFalse(DER.isPositiveInteger([0x01, 0x02], maxBytes: 1), "too long")
        XCTAssertFalse(DER.isPositiveInteger([0x00, 0x80, 0x01], maxBytes: 1), "too long behind its zero")

        XCTAssertEqual(DER.smallNumber([0x00]), 0)
        XCTAssertEqual(DER.smallNumber([0x02]), 2)
        XCTAssertEqual(DER.smallNumber([0x00, 0x80]), 128)
        XCTAssertNil(DER.smallNumber([]))
        XCTAssertNil(DER.smallNumber([0xFF]), "negative")
        XCTAssertNil(DER.smallNumber([0x00, 0x02]), "a needless leading zero")
        XCTAssertNil(DER.smallNumber([0x01, 0x00, 0x00, 0x00]), "too long")

        XCTAssertEqual(DER.bitString([0x00, 0xAB]).map { Array($0.bytes) }, [0xAB])
        XCTAssertEqual(DER.bitString([0x07, 0x80])?.unusedBits, 7)
        XCTAssertEqual(DER.bitString([0x00])?.bytes.count, 0)
        XCTAssertNil(DER.bitString([]))
        XCTAssertNil(DER.bitString([0x08, 0x00]), "eight unused bits")
        XCTAssertNil(DER.bitString([0x01]), "unused bits of no byte")
        XCTAssertNil(DER.bitString([0x07, 0x81]), "an unused bit that is set")
        XCTAssertNil(DER.bitString([0x01, 0x01]), "an unused bit that is set")
    }

    func testTimes() {
        func utc(_ text: String) -> Int64? { DER.time(tag: DER.tagUTCTime, ArraySlice(Array(text.utf8))) }
        func general(_ text: String) -> Int64? { DER.time(tag: DER.tagGeneralizedTime, ArraySlice(Array(text.utf8))) }
        XCTAssertEqual(utc("700101000000Z"), 0)
        XCTAssertEqual(utc("261207080409Z"), 1_796_630_649)
        XCTAssertEqual(utc("000229235959Z"), 951_868_799)
        XCTAssertEqual(utc("491231235959Z"), 2_524_607_999)
        XCTAssertEqual(utc("500101000000Z"), -631_152_000, "50 is 1950")
        XCTAssertEqual(general("20500101000000Z"), 2_524_608_000)
        // One date, one encoding: RFC 5280 has dates before 2050 written as UTCTime, and only so.
        XCTAssertNil(general("20261207080409Z"))
        XCTAssertNil(general("20491231235959Z"))
        XCTAssertEqual(general("99991231235959Z"), 253_402_300_799)
        for bad in ["2612070804Z", "261207080409", "261207080409+0000", "2612070804090", "261307080409Z", "261200080409Z",
                    "261232080409Z", "270229000000Z", "261207240000Z", "261207086009Z", "261207080460Z", "26120708040 Z",
                    "-61207080409Z", "", "Z"] {
            XCTAssertNil(utc(bad), bad)
        }
        for bad in ["202612070804Z", "20261207080409", "20261207080409.5Z", "20261207080409+0100", "19000229000000Z",
                    "19491231235959Z", "261207080409Z", ""] {
            XCTAssertNil(general(bad), bad)
        }
        // Each form only under its own tag, and no other tag at all.
        XCTAssertNil(utc("20261207080409Z"))
        XCTAssertNil(DER.time(tag: DER.tagUTF8String, ArraySlice(Array("261207080409Z".utf8))))
    }

    func testAUTF8StringThatIsAllThereIs() {
        XCTAssertEqual(DER.utf8String([0x0C, 0x04] + Array("push".utf8)), Array("push".utf8))
        XCTAssertEqual(DER.utf8String([0x0C, 0x00]), [])
        XCTAssertNil(DER.utf8String(Array("push".utf8)), "bare text")
        XCTAssertNil(DER.utf8String([0x13, 0x04] + Array("push".utf8)), "a PrintableString")
        XCTAssertNil(DER.utf8String([0x0C, 0x04] + Array("push".utf8) + [0x00]), "something after it")
        XCTAssertNil(DER.utf8String([0x0C, 0x02, 0xC3, 0x28]), "not UTF-8")
        XCTAssertNil(DER.utf8String([0x0C, 0x02, 0xC0, 0xAF]), "an overlong form")
        XCTAssertNil(DER.utf8String([0x0C, 0x03, 0xED, 0xA0, 0x80]), "a surrogate")
    }

    func testAnECDSASignatureIsTwoPositiveIntegersOfTheCurvesSize() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        XCTAssertTrue(DER.isECDSASignature(editor.signature, curve: .p256))
        XCTAssertTrue(DER.isECDSASignature(editor.signedEntryTimestamp, curve: .p256))
        let r = [UInt8](repeating: 0x11, count: 32), high = [0x00] + [UInt8](repeating: 0x81, count: 32)
        func signature(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { tlv(0x30, tlv(0x02, a) + tlv(0x02, b)) }
        XCTAssertTrue(DER.isECDSASignature(signature(r, high), curve: .p256))
        XCTAssertTrue(DER.isECDSASignature(signature([0x01], [0x01]), curve: .p256))
        XCTAssertTrue(DER.isECDSASignature(signature([UInt8](repeating: 0x11, count: 48), r), curve: .p384))
        let refused: [(String, [UInt8])] = [
            ("nothing", []),
            ("one number", tlv(0x30, tlv(0x02, r))),
            ("three numbers", tlv(0x30, tlv(0x02, r) + tlv(0x02, r) + tlv(0x02, r))),
            ("a zero", signature([0x00], r)),
            ("a negative number", signature([0x81] + r.dropFirst(), r)),
            ("a needless leading zero", signature([0x00] + r, r)),
            ("a number longer than the curve", signature([UInt8](repeating: 0x11, count: 33), r)),
            // The second number is held to the same as the first.
            ("a zero as the second number", signature(r, [0x00])),
            ("a negative second number", signature(r, [0x81] + r.dropFirst())),
            ("a needless leading zero on the second number", signature(r, [0x00] + r)),
            ("a second number longer than the curve", signature(r, [UInt8](repeating: 0x11, count: 33))),
            ("something after it", signature(r, r) + [0x00]),
            ("something after the numbers", tlv(0x30, tlv(0x02, r) + tlv(0x02, r) + [0x05, 0x00])),
            ("a long form for its length", [0x30, 0x81, 0x44] + tlv(0x02, r) + tlv(0x02, r)),
            ("the two numbers bare", r + r),
            ("octet strings", tlv(0x30, tlv(0x04, r) + tlv(0x04, r))),
        ]
        for (name, bytes) in refused {
            XCTAssertFalse(DER.isECDSASignature(bytes, curve: .p256), name)
        }
    }

    // MARK: Keys

    func testTheCurveOfAKey() throws {
        let trust = SigstoreTrust.production
        XCTAssertEqual(ECCurve(spki: trust.logKey), .p256)
        XCTAssertEqual(ECCurve(spki: try XCTUnwrap(trust.authorities.first).publicKey), .p384)
        XCTAssertEqual(ECCurve.p256.hash, .sha256)
        XCTAssertEqual(ECCurve.p384.hash, .sha384)
        XCTAssertEqual(ECCurve.p256.coordinateBytes, 32)
        XCTAssertEqual(ECCurve.p384.coordinateBytes, 48)

        let ecKey = oid("1.2.840.10045.2.1"), p256 = oid("1.2.840.10045.3.1.7"), p384 = oid("1.3.132.0.34")
        let point256 = [0x04] + [UInt8](repeating: 0x22, count: 64), point384 = [0x04] + [UInt8](repeating: 0x22, count: 96)
        func spki(_ algorithm: [UInt8], _ bits: [UInt8]) -> [UInt8] { tlv(0x30, tlv(0x30, algorithm) + tlv(0x03, bits)) }
        XCTAssertEqual(ECCurve(spki: spki(ecKey + p256, [0x00] + point256)), .p256)
        XCTAssertEqual(ECCurve(spki: spki(ecKey + p384, [0x00] + point384)), .p384)
        let refused: [(String, [UInt8])] = [
            ("nothing", []),
            ("a P-384 point under P-256", spki(ecKey + p256, [0x00] + point384)),
            ("a P-256 point under P-384", spki(ecKey + p384, [0x00] + point256)),
            ("a compressed point", spki(ecKey + p256, [0x00, 0x02] + [UInt8](repeating: 0x22, count: 32))),
            ("a hybrid point", spki(ecKey + p256, [0x00, 0x06] + [UInt8](repeating: 0x22, count: 64))),
            ("a point a byte short", spki(ecKey + p256, [0x00] + point256.dropLast())),
            ("unused bits", spki(ecKey + p256, [0x01] + point256.dropLast() + [0x22 & 0xFE])),
            ("another curve (secp256k1)", spki(ecKey + oid("1.3.132.0.10"), [0x00] + point256)),
            ("an Ed25519 key", spki(oid("1.3.101.112"), [0x00] + [UInt8](repeating: 0x22, count: 32))),
            ("an RSA key", spki(oid("1.2.840.113549.1.1.1") + [0x05, 0x00], [0x00] + point256)),
            // The right curve and a point of the right size under another kind of key: one for
            // key agreement only (id-ecDH), which is not a key to check a signature with.
            ("a P-256 key for key agreement only", spki(oid("1.3.132.1.12") + p256, [0x00] + point256)),
            ("a P-256 point under the RSA identifier", spki(oid("1.2.840.113549.1.1.1") + p256, [0x00] + point256)),
            ("no curve", spki(ecKey, [0x00] + point256)),
            ("explicit curve parameters", spki(ecKey + tlv(0x30, p256), [0x00] + point256)),
            ("something after the curve", spki(ecKey + p256 + [0x05, 0x00], [0x00] + point256)),
            ("something after the key", spki(ecKey + p256, [0x00] + point256) + [0x00]),
            ("something after the point's bit string", tlv(0x30, tlv(0x30, ecKey + p256) + tlv(0x03, [0x00] + point256) + [0x05, 0x00])),
            ("the point alone", point256),
        ]
        for (name, bytes) in refused {
            XCTAssertNil(ECCurve(spki: bytes), name)
        }
    }

    // MARK: Certificates

    func testTheRealSigningCertificateIsReadAsFulcioWroteIt() throws {
        let der = try BundleEditor(SigstoreFixture.releaseBundle()).certificate
        let leaf = try XCTUnwrap(X509Certificate(der: der))
        XCTAssertEqual(leaf.der, der)
        XCTAssertEqual(leaf.signatureHash, .sha384)
        XCTAssertEqual(leaf.curve, .p256)
        XCTAssertEqual(ECCurve(spki: leaf.publicKey), .p256)
        XCTAssertTrue(DER.isECDSASignature(leaf.signature, curve: .p384))
        XCTAssertEqual(leaf.notBefore, 1_796_630_649)
        XCTAssertEqual(leaf.notAfter, 1_796_631_249)
        XCTAssertTrue(leaf.isValid(at: leaf.notBefore))
        XCTAssertTrue(leaf.isValid(at: leaf.notAfter))
        XCTAssertFalse(leaf.isValid(at: leaf.notBefore - 1))
        XCTAssertFalse(leaf.isValid(at: leaf.notAfter + 1))
        XCTAssertEqual(leaf.subject, [0x30, 0x00], "Fulcio leaves the subject empty")
        XCTAssertEqual(leaf.issuer, try XCTUnwrap(SigstoreTrust.production.authorities.first).subject)
        // The signed part is inside the certificate, right after its outer header.
        XCTAssertEqual(Array(der[4..<4 + leaf.signedBytes.count]), leaf.signedBytes)
        XCTAssertNil(leaf.basicConstraints)
        XCTAssertEqual(leaf.keyUsage, [0x80])
        XCTAssertTrue(leaf.allowsDigitalSignature)
        XCTAssertFalse(leaf.allowsCertificateSigning)
        XCTAssertEqual(leaf.extendedKeyUsage, [X509Certificate.oidCodeSigning])
        XCTAssertTrue(leaf.understandsCriticalExtensions)

        let names = try XCTUnwrap(leaf.subjectAlternativeNames)
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(names.first?.tag, X509GeneralName.uriTag)
        XCTAssertEqual(leaf.extensionValue(X509Certificate.oidSubjectAlternativeName)?.critical, true)
        let name = String(decoding: try XCTUnwrap(names.first).value, as: UTF8.self)
        XCTAssertTrue(name.hasPrefix("https://github.com/"))
        XCTAssertTrue(name.hasSuffix("/.github/workflows/ci.yml@refs/heads/main"))

        // Fulcio's newer extensions: a UTF8String inside the extension's OCTET STRING, not critical.
        func text(_ number: Int) throws -> String {
            let found = try XCTUnwrap(leaf.extensionValue(SigstoreVerifier.fulcioOID(number)), "\(number)")
            XCTAssertFalse(found.critical)
            return String(decoding: try XCTUnwrap(DER.utf8String(found.value), "\(number)"), as: UTF8.self)
        }
        XCTAssertEqual(try text(8), "https://token.actions.githubusercontent.com")
        XCTAssertEqual(try text(9), name)
        XCTAssertEqual(try text(11), "github-hosted")
        XCTAssertEqual(try text(12) + "/.github/workflows/ci.yml@refs/heads/main", name)
        XCTAssertEqual(try text(13), SigstoreFixture.releaseCommit)
        XCTAssertEqual(try text(14), "refs/heads/main")
        XCTAssertEqual(try text(15), "1475382056")
        XCTAssertEqual(try text(17), "338708478")
        XCTAssertEqual(try text(18), name)
        XCTAssertEqual(try text(20), "push")
        // The older ones are bare text and are not read as values.
        let old = try XCTUnwrap(leaf.extensionValue(SigstoreVerifier.fulcioOID(2)))
        XCTAssertEqual(old.value, Array("push".utf8))
        XCTAssertNil(DER.utf8String(old.value))
        XCTAssertNil(leaf.extensionValue("1.3.6.1.4.1.57264.1.99"))
    }

    func testTheAuthoritysCertificatesAreReadAsAuthorities() throws {
        let authorities = SigstoreTrust.production.authorities
        XCTAssertEqual(authorities.count, 2)
        let intermediate = authorities[0], root = authorities[1]
        XCTAssertEqual(intermediate.basicConstraints, X509BasicConstraints(isCA: true, pathLength: 0))
        XCTAssertEqual(root.basicConstraints, X509BasicConstraints(isCA: true, pathLength: nil))
        for authority in authorities {
            XCTAssertEqual(authority.curve, .p384)
            XCTAssertEqual(authority.signatureHash, .sha384)
            XCTAssertTrue(authority.allowsCertificateSigning)
            XCTAssertFalse(authority.allowsDigitalSignature)
            XCTAssertTrue(authority.understandsCriticalExtensions)
        }
        XCTAssertEqual(intermediate.issuer, root.subject)
        XCTAssertEqual(root.issuer, root.subject)
        XCTAssertNotEqual(intermediate.subject, root.subject)
        XCTAssertEqual(intermediate.notBefore, 1_649_880_375)
        XCTAssertEqual(intermediate.notAfter, root.notAfter)
    }

    // A certificate written here part by part, so that one part at a time can be wrong. Its
    // signature is noise: reading a certificate does not check it.
    private struct Parts {
        var version: [UInt8]? = [0xA0, 0x03, 0x02, 0x01, 0x02]
        var serial: [UInt8] = [0x02, 0x02, 0x12, 0x34]
        var innerAlgorithm: [UInt8]?
        var outerAlgorithm: [UInt8]?
        var validity: [UInt8]?
        var subject: [UInt8] = [0x30, 0x00]
        var key: [UInt8]?
        var afterKey: [UInt8] = []
        var extensions: [[UInt8]]?
        var extensionBox: [UInt8]?
        var afterExtensions: [UInt8] = []
        var signature: [UInt8] = [0x00, 0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01]
        var afterSignature: [UInt8] = []
    }

    private func ext(_ dotted: String, critical: [UInt8] = [], _ value: [UInt8]) -> [UInt8] {
        tlv(0x30, oid(dotted) + critical + tlv(0x04, value))
    }

    private func certificate(_ change: (inout Parts) -> Void = { _ in }) -> [UInt8] {
        var parts = Parts()
        change(&parts)
        let sha384 = tlv(0x30, oid("1.2.840.10045.4.3.3"))
        let name = tlv(0x30, tlv(0x31, tlv(0x30, oid("2.5.4.3") + tlv(0x13, Array("test".utf8)))))
        let validity = parts.validity ?? tlv(0x30, tlv(0x17, Array("260101000000Z".utf8)) + tlv(0x17, Array("270101000000Z".utf8)))
        let key = parts.key ?? tlv(0x30, tlv(0x30, oid("1.2.840.10045.2.1") + oid("1.2.840.10045.3.1.7"))
            + tlv(0x03, [0x00, 0x04] + [UInt8](repeating: 0x22, count: 64)))
        let extensions = parts.extensions ?? [ext("2.5.29.15", critical: [0x01, 0x01, 0xFF], [0x03, 0x02, 0x07, 0x80])]
        let box = parts.extensionBox ?? tlv(0xA3, tlv(0x30, extensions.flatMap { $0 }))
        let tbs = tlv(0x30, (parts.version ?? []) + parts.serial + (parts.innerAlgorithm ?? sha384) + name + validity
            + parts.subject + key + parts.afterKey + box + parts.afterExtensions)
        return tlv(0x30, tbs + (parts.outerAlgorithm ?? sha384) + tlv(0x03, parts.signature) + parts.afterSignature)
    }

    func testACertificateOfTheOneShapeIsRead() throws {
        let plain = try XCTUnwrap(X509Certificate(der: certificate()))
        XCTAssertEqual(plain.notBefore, 1_767_225_600)
        XCTAssertEqual(plain.keyUsage, [0x80])
        XCTAssertEqual(plain.extensions.map(\.oid), ["2.5.29.15"])
        XCTAssertEqual(plain.extensions.first?.critical, true)
        // SHA-256 as the signature's hash, GeneralizedTime for a late date, a P-384 key.
        let sha256 = tlv(0x30, oid("1.2.840.10045.4.3.2"))
        XCTAssertEqual(X509Certificate(der: certificate { $0.innerAlgorithm = sha256; $0.outerAlgorithm = sha256 })?.signatureHash, .sha256)
        let late = tlv(0x30, tlv(0x17, Array("260101000000Z".utf8)) + tlv(0x18, Array("20500101000000Z".utf8)))
        XCTAssertEqual(X509Certificate(der: certificate { $0.validity = late })?.notAfter, 2_524_608_000)
        // An extension this code does not know, critical or not, is carried; whether it may be
        // ignored is the caller's question.
        let unknown = try XCTUnwrap(X509Certificate(der: certificate {
            $0.extensions = [self.ext("1.2.3.4", critical: [0x01, 0x01, 0xFF], [0x05, 0x00]), self.ext("1.2.3.5", [0xDE, 0xAD])]
        }))
        XCTAssertFalse(unknown.understandsCriticalExtensions)
        XCTAssertEqual(unknown.extensionValue("1.2.3.5")?.value, [0xDE, 0xAD])
        XCTAssertNil(unknown.keyUsage)
        XCTAssertTrue(unknown.allowsDigitalSignature, "no key usage stated: nothing is ruled out by it")
        let harmless = try XCTUnwrap(X509Certificate(der: certificate { $0.extensions = [self.ext("1.2.3.5", [0xDE, 0xAD])] }))
        XCTAssertTrue(harmless.understandsCriticalExtensions)
    }

    func testACertificateOfAnyOtherShapeIsNotRead() {
        let sha256 = tlv(0x30, oid("1.2.840.10045.4.3.2"))
        let usage = ext("2.5.29.15", critical: [0x01, 0x01, 0xFF], [0x03, 0x02, 0x07, 0x80])
        func times(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { tlv(0x30, a + b) }
        let t1 = tlv(0x17, Array("260101000000Z".utf8)), t2 = tlv(0x17, Array("270101000000Z".utf8))
        let cases: [(String, (inout Parts) -> Void)] = [
            ("version 1 (no version field)", { $0.version = nil }),
            ("version 2", { $0.version = [0xA0, 0x03, 0x02, 0x01, 0x01] }),
            ("version 4", { $0.version = [0xA0, 0x03, 0x02, 0x01, 0x03] }),
            ("a version with something after it", { $0.version = [0xA0, 0x05, 0x02, 0x01, 0x02, 0x05, 0x00] }),
            ("a serial number of zero", { $0.serial = [0x02, 0x01, 0x00] }),
            ("a negative serial number", { $0.serial = [0x02, 0x01, 0x80] }),
            ("a serial number of 21 bytes", { $0.serial = [0x02, 0x15] + [UInt8](repeating: 0x11, count: 21) }),
            ("an algorithm inside that differs from the one outside", { $0.innerAlgorithm = sha256 }),
            ("an algorithm outside that differs from the one inside", { $0.outerAlgorithm = sha256 }),
            ("an algorithm with NULL parameters", {
                $0.innerAlgorithm = self.tlv(0x30, self.oid("1.2.840.10045.4.3.3") + [0x05, 0x00])
                $0.outerAlgorithm = $0.innerAlgorithm
            }),
            ("RSA with SHA-256", {
                $0.innerAlgorithm = self.tlv(0x30, self.oid("1.2.840.113549.1.1.11") + [0x05, 0x00])
                $0.outerAlgorithm = $0.innerAlgorithm
            }),
            ("ECDSA with SHA-512", {
                $0.innerAlgorithm = self.tlv(0x30, self.oid("1.2.840.10045.4.3.4"))
                $0.outerAlgorithm = $0.innerAlgorithm
            }),
            ("ECDSA with SHA-1", {
                $0.innerAlgorithm = self.tlv(0x30, self.oid("1.2.840.10045.4.1"))
                $0.outerAlgorithm = $0.innerAlgorithm
            }),
            ("Ed25519", {
                $0.innerAlgorithm = self.tlv(0x30, self.oid("1.3.101.112"))
                $0.outerAlgorithm = $0.innerAlgorithm
            }),
            ("a validity that ends before it begins", { $0.validity = times(t2, t1) }),
            ("a validity of one time", { $0.validity = self.tlv(0x30, t1) }),
            ("a validity of three times", { $0.validity = self.tlv(0x30, t1 + t2 + t2) }),
            ("a time without seconds", { $0.validity = times(self.tlv(0x17, Array("2601010000Z".utf8)), t2) }),
            ("a time with an offset", { $0.validity = times(self.tlv(0x17, Array("260101000000+0100".utf8)), t2) }),
            ("a time as text", { $0.validity = times(self.tlv(0x0C, Array("260101000000Z".utf8)), t2) }),
            ("a subject that is not a name", { $0.subject = [0x04, 0x00] }),
            // Rubbish in a corner nothing reads: the subject is a SEQUENCE, and inside it a SET
            // claims more bytes than its parent has.
            ("a subject that is not DER inside", { $0.subject = [0x30, 0x03, 0x31, 0x05, 0x00] }),
            ("a key on another curve", {
                $0.key = self.tlv(0x30, self.tlv(0x30, self.oid("1.2.840.10045.2.1") + self.oid("1.3.132.0.10"))
                    + self.tlv(0x03, [0x00, 0x04] + [UInt8](repeating: 0x22, count: 64)))
            }),
            ("an RSA key", {
                $0.key = self.tlv(0x30, self.tlv(0x30, self.oid("1.2.840.113549.1.1.1") + [0x05, 0x00])
                    + self.tlv(0x03, [0x00] + self.tlv(0x30, self.tlv(0x02, [UInt8](repeating: 0x7F, count: 64)) + [0x02, 0x03, 0x01, 0x00, 0x01])))
            }),
            ("an issuer unique identifier", { $0.afterKey = [0x81, 0x02, 0x00, 0x01] }),
            ("a subject unique identifier", { $0.afterKey = [0x82, 0x02, 0x00, 0x01] }),
            ("no extensions at all", { $0.extensionBox = [] }),
            ("an empty list of extensions", { $0.extensions = [] }),
            ("an extension stated twice", { $0.extensions = [usage, usage] }),
            ("an unknown extension stated twice", { $0.extensions = [self.ext("1.2.3.4", [0x01]), self.ext("1.2.3.4", [0x02])] }),
            ("critical written out as false", { $0.extensions = [self.ext("1.2.3.4", critical: [0x01, 0x01, 0x00], [0x01])] }),
            ("critical written as 1", { $0.extensions = [self.ext("1.2.3.4", critical: [0x01, 0x01, 0x01], [0x01])] }),
            ("an extension with no value", { $0.extensions = [self.tlv(0x30, self.oid("1.2.3.4"))] }),
            ("an extension with something after its value", { $0.extensions = [self.tlv(0x30, self.oid("1.2.3.4") + [0x04, 0x00, 0x05, 0x00])] }),
            ("more than 64 extensions", { $0.extensions = (0..<65).map { self.ext("1.2.3.\($0)", [0x01]) } }),
            ("something after the extensions", { $0.afterExtensions = [0x05, 0x00] }),
            ("something after the list of extensions, inside its box", { $0.extensionBox = self.tlv(0xA3, self.tlv(0x30, usage) + [0x05, 0x00]) }),
            ("two lists of extensions", { $0.afterExtensions = self.tlv(0xA3, self.tlv(0x30, usage)) }),
            ("a signature with unused bits", { $0.signature = [0x01, 0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02] }),
            ("something after the signature", { $0.afterSignature = [0x05, 0x00] }),
            ("basic constraints with cA written out as false", { $0.extensions = [self.ext("2.5.29.19", [0x30, 0x03, 0x01, 0x01, 0x00])] }),
            ("basic constraints with a negative path length", { $0.extensions = [self.ext("2.5.29.19", [0x30, 0x06, 0x01, 0x01, 0xFF, 0x02, 0x01, 0xFF])] }),
            ("basic constraints with something after", { $0.extensions = [self.ext("2.5.29.19", [0x30, 0x00, 0x05, 0x00])] }),
            ("basic constraints that are not a sequence", { $0.extensions = [self.ext("2.5.29.19", [0x01, 0x01, 0xFF])] }),
            ("basic constraints with something after the path length", {
                $0.extensions = [self.ext("2.5.29.19", [0x30, 0x08, 0x01, 0x01, 0xFF, 0x02, 0x01, 0x00, 0x05, 0x00])]
            }),
            ("a key usage of three bytes", { $0.extensions = [self.ext("2.5.29.15", [0x03, 0x04, 0x00, 0x80, 0x00, 0x01])] }),
            ("a key usage with something after it", { $0.extensions = [self.ext("2.5.29.15", [0x03, 0x02, 0x07, 0x80, 0x05, 0x00])] }),
            ("a key usage that is not a bit string", { $0.extensions = [self.ext("2.5.29.15", [0x04, 0x01, 0x80])] }),
            ("a key usage of no bits", { $0.extensions = [self.ext("2.5.29.15", [0x03, 0x01, 0x00])] }),
            ("an extended key usage of nothing", { $0.extensions = [self.ext("2.5.29.37", [0x30, 0x00])] }),
            ("an extended key usage of something else", { $0.extensions = [self.ext("2.5.29.37", [0x30, 0x02, 0x05, 0x00])] }),
            ("an alternative name of nothing", { $0.extensions = [self.ext("2.5.29.17", [0x30, 0x00])] }),
            ("an alternative name with a universal tag", { $0.extensions = [self.ext("2.5.29.17", [0x30, 0x03, 0x0C, 0x01, 0x61])] }),
            ("an alternative name cut short", { $0.extensions = [self.ext("2.5.29.17", [0x30, 0x03, 0x86, 0x05, 0x61])] }),
        ]
        XCTAssertNotNil(X509Certificate(der: certificate()))
        for (name, change) in cases {
            XCTAssertNil(X509Certificate(der: certificate(change)), name)
        }
        XCTAssertNil(X509Certificate(der: []))
        XCTAssertNil(X509Certificate(der: certificate() + [0x00]), "something after the certificate")
        XCTAssertNil(X509Certificate(der: tlv(0x31, Array(certificate().dropFirst(4)))), "a SET in place of the SEQUENCE")
    }

    func testBasicConstraintsAsStated() {
        func constraints(_ value: [UInt8]) -> X509BasicConstraints? {
            X509Certificate(der: certificate { $0.extensions = [self.ext("2.5.29.19", value)] })?.basicConstraints
        }
        XCTAssertEqual(constraints([0x30, 0x00]), X509BasicConstraints(isCA: false, pathLength: nil))
        XCTAssertEqual(constraints([0x30, 0x03, 0x01, 0x01, 0xFF]), X509BasicConstraints(isCA: true, pathLength: nil))
        XCTAssertEqual(constraints([0x30, 0x06, 0x01, 0x01, 0xFF, 0x02, 0x01, 0x02]), X509BasicConstraints(isCA: true, pathLength: 2))
    }

    // MARK: Authorities

    /// What makes a certificate an authority a trust may be built on, one condition at a time.
    /// (The certificates are written here and signed by nobody: building a trust reads them, the
    /// signatures are asked at every verification.)
    func testATrustTakesOnlyCertificatesThatAreAuthorities() {
        let name = tlv(0x30, tlv(0x31, tlv(0x30, oid("2.5.4.3") + tlv(0x13, Array("test".utf8)))))
        let p384 = tlv(0x30, tlv(0x30, oid("1.2.840.10045.2.1") + oid("1.3.132.0.34")) + tlv(0x03, [0x00, 0x04] + [UInt8](repeating: 0x22, count: 96)))
        let sign = ext("2.5.29.15", critical: [0x01, 0x01, 0xFF], [0x03, 0x02, 0x01, 0x06])
        func constraints(_ content: [UInt8]) -> [UInt8] { ext("2.5.29.19", critical: [0x01, 0x01, 0xFF], tlv(0x30, content)) }
        let isCA: [UInt8] = [0x01, 0x01, 0xFF]
        func authority(_ extensions: [[UInt8]], _ more: (inout Parts) -> Void = { _ in }) -> [UInt8] {
            certificate {
                $0.subject = name
                $0.key = p384
                $0.extensions = extensions
                more(&$0)
            }
        }
        func trust(_ authorities: [[UInt8]]) -> SigstoreTrust? {
            let production = SigstoreTrust.production
            return SigstoreTrust(authorities: authorities, authoritiesValidFrom: 0, authoritiesValidUntil: nil,
                                 logKey: production.logKey, logID: production.logID, logValidFrom: 0, logValidUntil: nil,
                                 repositoryID: "1", ownerID: "2")
        }
        let root = authority([sign, constraints(isCA)])
        XCTAssertNotNil(trust([root]))
        XCTAssertNotNil(trust([authority([constraints(isCA)])]), "no key usage stated")

        XCTAssertNil(trust([authority([sign])]), "no basic constraints")
        XCTAssertNil(trust([authority([sign, constraints([])])]), "basic constraints that do not say CA")
        XCTAssertNil(trust([authority([ext("2.5.29.15", critical: [0x01, 0x01, 0xFF], [0x03, 0x02, 0x07, 0x80]), constraints(isCA)])]),
                     "a key usage without certificate signing")
        XCTAssertNil(trust([authority([sign, constraints(isCA), ext("1.2.3.4", critical: [0x01, 0x01, 0xFF], [0x05, 0x00])])]),
                     "a critical extension this code does not read")
        XCTAssertNotNil(trust([authority([sign, constraints(isCA), ext("1.2.3.4", [0x05, 0x00])])]), "the same, not critical")
        XCTAssertNil(trust([authority([sign, constraints(isCA)]) { $0.subject = [0x30, 0x00] }]), "a last certificate that is not its own issuer")
        // The hash of a signature goes with the curve of the key that made it: SHA-384 by a
        // P-256 key, or SHA-256 by a P-384 key, is a pairing the platform is never asked.
        XCTAssertNil(trust([authority([sign, constraints(isCA)]) { $0.key = nil }]), "SHA-384 by a P-256 key")
        let sha256 = tlv(0x30, oid("1.2.840.10045.4.3.2"))
        XCTAssertNil(trust([authority([sign, constraints(isCA)]) { $0.innerAlgorithm = sha256; $0.outerAlgorithm = sha256 }]), "SHA-256 by a P-384 key")

        // A stated path length leaves room for the authority certificates below.
        let none = authority([sign, constraints(isCA + [0x02, 0x01, 0x00])])
        let one = authority([sign, constraints(isCA + [0x02, 0x01, 0x01])])
        XCTAssertNotNil(trust([none]))
        XCTAssertNil(trust([none, none]), "an authority below one that allows none")
        XCTAssertNotNil(trust([none, one]))
        XCTAssertNil(trust([none, one, one]))
        XCTAssertNotNil(trust([none, one, root]))
    }

    // MARK: PEM

    func testOneCertificateInPEM() throws {
        let der = try XCTUnwrap(SigstoreTrust.production.authorities.first).der
        let pem = SigstoreFixture.pem(der)
        XCTAssertEqual(PEM.certificate(pem), der)
        XCTAssertEqual(PEM.certificate(SigstoreFixture.pem(der, lineLength: 76)), der)
        XCTAssertEqual(PEM.certificate(Array(pem.dropLast())), der, "no line end after the END line")
        let text = String(decoding: pem, as: UTF8.self)
        let refused: [(String, String)] = [
            ("nothing", ""),
            ("the base64 alone", StrictBase64.encode(der)),
            ("another label", text.replacingOccurrences(of: "CERTIFICATE", with: "PUBLIC KEY")),
            ("no END line", String(text.dropLast(26))),
            ("two certificates", text + text),
            ("text before", "subject=\n" + text),
            ("text after", text + "trailing\n"),
            ("two line ends after", text + "\n"),
            ("carriage returns", text.replacingOccurrences(of: "\n", with: "\r\n")),
            ("an empty line", text.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----\n", with: "-----BEGIN CERTIFICATE-----\n\n")),
            ("a header", text.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----\n", with: "-----BEGIN CERTIFICATE-----\nComment: x\n")),
            ("one long line", String(decoding: SigstoreFixture.pem(der, lineLength: 4096), as: UTF8.self)),
            ("no line end before the END line", text.replacingOccurrences(of: "\n-----END", with: "-----END")),
            ("a space in the base64", text.replacingOccurrences(of: "MII", with: "MI I")),
            ("no certificate between the lines", "-----BEGIN CERTIFICATE-----\n-----END CERTIFICATE-----\n"),
        ]
        for (name, altered) in refused {
            XCTAssertNotEqual(altered, text, name)
            XCTAssertNil(PEM.certificate(Array(altered.utf8)), name)
        }
    }
}
