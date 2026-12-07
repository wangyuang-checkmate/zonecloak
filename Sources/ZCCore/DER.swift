import Foundation

// A strict DER reader and the slice of X.509 the update check needs (0.4.0).
//
// The root helper decides whether an update may be installed from a certificate that arrives with
// the download: bytes anyone on the path could have written. So this reader takes DER and nothing
// else. BER's freedoms (indefinite lengths, lengths with leading zeros, long lengths for short
// contents, tags in the high-number form) are each a way to write one value in two ways, and two
// parsers that read one input differently are how a forged certificate gets through. What is not
// exactly DER is refused, with no attempt to make sense of it.
//
// Everything here is bounded: the input size, the nesting depth, the number of elements. Nothing
// recurses deeper than `maxDepth`, nothing loops more often than there are bytes, and nothing
// traps on any input: a refusal is `nil`.
//
// No cryptography happens here. A certificate is cut into the parts a signature check needs (the
// signed bytes, the algorithm, the signature, the key) and the parts the policy reads.

// MARK: - The reader

public enum DER {
    /// The largest input this reader looks at. The certificates it is for are under 2 KiB.
    public static let maxBytes = 16 * 1024
    /// How deep constructed elements may nest. A certificate nests 7 deep.
    public static let maxDepth = 16
    /// How many elements one input may hold in all. A certificate holds a few hundred.
    public static let maxElements = 4096

    // The universal tags this file reads.
    public static let tagBoolean: UInt8 = 0x01
    public static let tagInteger: UInt8 = 0x02
    public static let tagBitString: UInt8 = 0x03
    public static let tagOctetString: UInt8 = 0x04
    public static let tagObjectIdentifier: UInt8 = 0x06
    public static let tagUTF8String: UInt8 = 0x0C
    public static let tagUTCTime: UInt8 = 0x17
    public static let tagGeneralizedTime: UInt8 = 0x18
    public static let tagSequence: UInt8 = 0x30
    public static let tagSet: UInt8 = 0x31

    /// One element: its tag, its content, and the whole of it (tag, length and content), which is
    /// what a signature is over and what two elements are compared by.
    public struct Element: Equatable, Sendable {
        public let tag: UInt8
        public let content: ArraySlice<UInt8>
        public let encoded: ArraySlice<UInt8>

        /// Whether the element holds other elements (bit 6 of the tag).
        public var isConstructed: Bool { tag & 0x20 != 0 }
    }

    /// Reads the elements of one level, one after the other. `next` gives `nil` both at the end
    /// and for bytes that are not DER, so a caller that expects the end asks `isAtEnd`: bytes left
    /// over after the last element it wanted are a refusal like any other.
    public struct Reader: Sendable {
        private var rest: ArraySlice<UInt8>

        public init(_ bytes: ArraySlice<UInt8>) { rest = bytes }
        public init(_ bytes: [UInt8]) { rest = bytes[...] }

        public var isAtEnd: Bool { rest.isEmpty }

        /// The tag of the element that comes next, without reading it.
        public var nextTag: UInt8? { rest.first }

        /// The next element, of whatever tag.
        public mutating func next() -> Element? {
            guard let header = DER.header(rest) else { return nil }
            let start = rest.startIndex
            let contentStart = start + header.headerLength
            let end = contentStart + header.contentLength
            let element = Element(tag: header.tag, content: rest[contentStart..<end], encoded: rest[start..<end])
            rest = rest[end...]
            return element
        }

        /// The next element if it has this tag. Nothing is read otherwise.
        public mutating func next(_ tag: UInt8) -> Element? {
            guard rest.first == tag else { return nil }
            return next()
        }
    }

    /// The tag and the two lengths of the element `bytes` begins with, or `nil` when the bytes are
    /// not the start of a DER element that fits in them.
    ///
    /// Refused, each because DER has exactly one encoding and these are a second one, or none:
    /// - the tag 0 (the end-of-contents mark of the indefinite form) and tags in the high-number
    ///   form (no element this file reads has a tag number above 30);
    /// - the indefinite length (0x80) and the reserved length byte 0xFF;
    /// - a length in more than four bytes (nothing under `maxBytes` needs more than two);
    /// - a long-form length with a leading zero byte, or for a value the short form holds;
    /// - a length beyond the bytes that are there.
    static func header(_ bytes: ArraySlice<UInt8>) -> (tag: UInt8, headerLength: Int, contentLength: Int)? {
        guard bytes.count >= 2 else { return nil }
        let start = bytes.startIndex
        let tag = bytes[start]
        guard tag != 0, tag & 0x1F != 0x1F else { return nil }
        let first = bytes[start + 1]
        if first < 0x80 {
            guard Int(first) <= bytes.count - 2 else { return nil }
            return (tag, 2, Int(first))
        }
        let lengthBytes = Int(first & 0x7F)
        guard first != 0x80, first != 0xFF, lengthBytes <= 4, bytes.count >= 2 + lengthBytes else { return nil }
        guard bytes[start + 2] != 0 else { return nil }
        var length = 0
        for offset in 0..<lengthBytes {
            length = length << 8 | Int(bytes[start + 2 + offset])
        }
        guard length >= 0x80, length <= bytes.count - 2 - lengthBytes else { return nil }
        return (tag, 2 + lengthBytes, length)
    }

    /// Whether `bytes` are exactly one DER element whose constructed elements, all the way down,
    /// hold nothing but DER elements, within the caps. A parser that only walks the path it needs
    /// would accept a certificate with rubbish in a corner it does not look at; this looks at all
    /// of it first. (What is inside an OCTET STRING or a BIT STRING is content, not structure, and
    /// is judged by whoever reads it.)
    public static func isWellFormed(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, bytes.count <= maxBytes else { return false }
        var reader = Reader(bytes)
        var budget = maxElements
        guard let root = reader.next(), reader.isAtEnd else { return false }
        return walk(root, depth: 1, budget: &budget)
    }

    private static func walk(_ element: Element, depth: Int, budget: inout Int) -> Bool {
        budget -= 1
        guard budget >= 0, depth <= maxDepth else { return false }
        guard element.isConstructed else { return true }
        var reader = Reader(element.content)
        while !reader.isAtEnd {
            guard let child = reader.next(), walk(child, depth: depth + 1, budget: &budget) else { return false }
        }
        return true
    }

    // MARK: Values

    /// An OBJECT IDENTIFIER's content as dotted decimal ("1.2.840.10045.2.1"). Each arc is in
    /// base 128 with no leading 0x80 (the one way DER writes it) and must fit 32 bits; the last
    /// byte must end an arc.
    public static func objectIdentifier(_ content: ArraySlice<UInt8>) -> String? {
        guard !content.isEmpty, content.count <= 32 else { return nil }
        var arcs: [UInt64] = []
        var value: UInt64 = 0
        var inArc = false
        for byte in content {
            if !inArc && byte == 0x80 { return nil }
            value = value << 7 | UInt64(byte & 0x7F)
            guard value <= UInt64(UInt32.max) else { return nil }
            if byte & 0x80 != 0 {
                inArc = true
            } else {
                arcs.append(value)
                value = 0
                inArc = false
            }
        }
        guard !inArc, let first = arcs.first else { return nil }
        // The first two arcs share one number: 40 * first + second, the first being 0, 1 or 2.
        let head: [UInt64] = first < 40 ? [0, first] : first < 80 ? [1, first - 40] : [2, first - 80]
        return (head + arcs.dropFirst()).map { String($0) }.joined(separator: ".")
    }

    /// A BOOLEAN's content. DER writes true as 0xFF and false as 0x00, nothing else.
    public static func boolean(_ content: ArraySlice<UInt8>) -> Bool? {
        guard content.count == 1, let byte = content.first else { return nil }
        return byte == 0xFF ? true : byte == 0x00 ? false : nil
    }

    /// Whether an INTEGER's content is the one DER encoding of a number above zero in at most
    /// `maxBytes` bytes of magnitude: no sign bit, no needless leading zero, not zero. Serial
    /// numbers and the two halves of an ECDSA signature are such numbers.
    public static func isPositiveInteger(_ content: ArraySlice<UInt8>, maxBytes: Int) -> Bool {
        guard let first = content.first, first & 0x80 == 0 else { return false }
        let start = content.startIndex
        if first == 0 {
            // A leading zero is there only to keep the next byte's top bit from reading as a sign.
            guard content.count >= 2, content[start + 1] & 0x80 != 0 else { return false }
            return content.count - 1 <= maxBytes
        }
        return content.count <= maxBytes
    }

    /// A small number that is zero or more (a version, a path length): an INTEGER's content of at
    /// most three bytes in its one DER encoding.
    public static func smallNumber(_ content: ArraySlice<UInt8>) -> Int? {
        guard let first = content.first, first & 0x80 == 0, content.count <= 3 else { return nil }
        if content.count > 1 && first == 0 && content[content.startIndex + 1] & 0x80 == 0 { return nil }
        return content.reduce(0) { $0 << 8 | Int($1) }
    }

    /// A BIT STRING's content: the bytes and how many bits of the last one are not used. DER wants
    /// the unused bits zero, and none of them when there are no bytes.
    public static func bitString(_ content: ArraySlice<UInt8>) -> (bytes: ArraySlice<UInt8>, unusedBits: Int)? {
        guard let unused = content.first, unused <= 7 else { return nil }
        let bytes = content.dropFirst()
        guard let last = bytes.last else { return unused == 0 ? (bytes, 0) : nil }
        guard last & (UInt8(1) << unused &- 1) == 0 else { return nil }
        return (bytes, Int(unused))
    }

    /// The moment a UTCTime or GeneralizedTime names, in seconds since 1970. Only the forms
    /// RFC 5280 allows in a certificate: `YYMMDDHHMMSSZ` for the years 1950 to 2049 and
    /// `YYYYMMDDHHMMSSZ` from 2050 on (a date has one encoding, not two), both to the second and
    /// in UTC. A local offset, a missing seconds field, fractions and impossible dates are refused.
    public static func time(tag: UInt8, _ content: ArraySlice<UInt8>) -> Int64? {
        let text = Array(content)
        let yearDigits: Int
        switch (tag, text.count) {
        case (tagUTCTime, 13): yearDigits = 2
        case (tagGeneralizedTime, 15): yearDigits = 4
        default: return nil
        }
        guard text.last == UInt8(ascii: "Z") else { return nil }
        var fields: [Int] = []
        var at = 0
        for width in [yearDigits, 2, 2, 2, 2, 2] {
            var value = 0
            for byte in text[at..<at + width] {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            fields.append(value)
            at += width
        }
        var year = fields[0]
        if yearDigits == 2 { year += year < 50 ? 2000 : 1900 }
        let month = fields[1], day = fields[2], hour = fields[3], minute = fields[4], second = fields[5]
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard year >= (yearDigits == 2 ? 1950 : 2050), month >= 1, month <= 12, day >= 1, day <= lengths[month - 1],
              hour <= 23, minute <= 59, second <= 59 else { return nil }
        // Days since 1970-01-01 in the proleptic Gregorian calendar, with the year taken to begin
        // in March so that the leap day is its last day.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Int64(days) * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
    }

    /// The bytes of a UTF8String that is all there is in `bytes`: how Fulcio writes the values of
    /// its newer certificate extensions inside the extension's OCTET STRING. The text must be
    /// valid UTF-8.
    public static func utf8String(_ bytes: [UInt8]) -> [UInt8]? {
        var reader = Reader(bytes)
        guard let element = reader.next(tagUTF8String), reader.isAtEnd else { return nil }
        let text = Array(element.content)
        guard Array(String(decoding: text, as: UTF8.self).utf8) == text else { return nil }
        return text
    }

    /// Whether `bytes` are an ECDSA signature as X9.62 writes it for this curve: a SEQUENCE of two
    /// positive INTEGERs no longer than the curve's order, and nothing else. The check itself is
    /// the platform's; this keeps anything but one exact shape from reaching it, so that what
    /// passes does not depend on how forgiving a platform's own reader is.
    public static func isECDSASignature(_ bytes: [UInt8], curve: ECCurve) -> Bool {
        var outer = Reader(bytes)
        guard bytes.count <= 2 * curve.coordinateBytes + 16,
              let sequence = outer.next(tagSequence), outer.isAtEnd else { return false }
        var inner = Reader(sequence.content)
        guard let r = inner.next(tagInteger), let s = inner.next(tagInteger), inner.isAtEnd else { return false }
        return isPositiveInteger(r.content, maxBytes: curve.coordinateBytes)
            && isPositiveInteger(s.content, maxBytes: curve.coordinateBytes)
    }
}

// MARK: - Keys

/// The two curves the update check knows. A closed set: a key on any other curve, or of any other
/// kind, is not a key as far as this code goes.
public enum ECCurve: String, CaseIterable, Sendable {
    case p256
    case p384

    /// The length of one coordinate, and of the order, in bytes.
    public var coordinateBytes: Int { self == .p256 ? 32 : 48 }

    /// The hash an ECDSA signature by a key on this curve is made with here: SHA-256 with P-256,
    /// SHA-384 with P-384. Sigstore uses no other pairing, so no other is ever asked of the
    /// platform's signature check.
    public var hash: SigstoreHash { self == .p256 ? .sha256 : .sha384 }

    /// The curve of the key in a SubjectPublicKeyInfo, or `nil` when the bytes are not exactly an
    /// uncompressed point on P-256 or P-384 under `id-ecPublicKey`. (Whether the point is on the
    /// curve is the platform's to say when it loads the key.)
    public init?(spki: [UInt8]) {
        guard spki.count <= 256 else { return nil }
        var outer = DER.Reader(spki)
        guard let sequence = outer.next(DER.tagSequence), outer.isAtEnd else { return nil }
        var parts = DER.Reader(sequence.content)
        guard let algorithm = parts.next(DER.tagSequence), let key = parts.next(DER.tagBitString), parts.isAtEnd else { return nil }
        var names = DER.Reader(algorithm.content)
        guard let kind = names.next(DER.tagObjectIdentifier), let curve = names.next(DER.tagObjectIdentifier), names.isAtEnd,
              DER.objectIdentifier(kind.content) == "1.2.840.10045.2.1",
              let point = DER.bitString(key.content), point.unusedBits == 0, point.bytes.first == 0x04 else { return nil }
        switch DER.objectIdentifier(curve.content) {
        case "1.2.840.10045.3.1.7": self = .p256
        case "1.3.132.0.34": self = .p384
        default: return nil
        }
        guard point.bytes.count == 1 + 2 * coordinateBytes else { return nil }
    }
}

// MARK: - Certificates

/// One extension of a certificate: its identifier in dotted decimal, whether it is marked
/// critical, and the content of its OCTET STRING.
public struct X509Extension: Equatable, Sendable {
    public let oid: String
    public let critical: Bool
    public let value: [UInt8]
}

/// One entry of a subject alternative name: the context tag it carries (0x86 is a URI) and its
/// bytes.
public struct X509GeneralName: Equatable, Sendable {
    public let tag: UInt8
    public let value: [UInt8]

    public static let uriTag: UInt8 = 0x86
}

/// The basic constraints of a certificate: whether it may sign certificates, and how many CA
/// certificates may follow below it (`nil`: no limit stated).
public struct X509BasicConstraints: Equatable, Sendable {
    public let isCA: Bool
    public let pathLength: Int?
}

/// The parts of an X.509 certificate the update check reads. Parsed strictly: a certificate that
/// is not version 3, not signed with ECDSA over SHA-256 or SHA-384, whose key is not on P-256 or
/// P-384, that states an extension twice, or that is not DER throughout, is not parsed at all.
public struct X509Certificate: Equatable, Sendable {
    /// The whole certificate.
    public let der: [UInt8]
    /// The signed part (the TBSCertificate with its tag and length): what `signature` is over.
    public let signedBytes: [UInt8]
    /// The hash of the signature, from its algorithm identifier.
    public let signatureHash: SigstoreHash
    /// The signature: an ECDSA value in DER.
    public let signature: [UInt8]
    /// The issuer's and the subject's names as they are encoded. Names are compared byte for
    /// byte, never taken apart: two encodings of "the same" name are two names.
    public let issuer: [UInt8]
    public let subject: [UInt8]
    /// The first and the last second the certificate is valid at, since 1970.
    public let notBefore: Int64
    public let notAfter: Int64
    /// The key as a SubjectPublicKeyInfo, and its curve.
    public let publicKey: [UInt8]
    public let curve: ECCurve
    /// The extensions in the order they stand in, each identifier once.
    public let extensions: [X509Extension]
    public let basicConstraints: X509BasicConstraints?
    /// The key usage bits, the first named bit (digitalSignature) in the top bit of the first byte.
    public let keyUsage: [UInt8]?
    /// The identifiers of the extended key usages.
    public let extendedKeyUsage: [String]?
    public let subjectAlternativeNames: [X509GeneralName]?

    public static let oidBasicConstraints = "2.5.29.19"
    public static let oidKeyUsage = "2.5.29.15"
    public static let oidExtendedKeyUsage = "2.5.29.37"
    public static let oidSubjectAlternativeName = "2.5.29.17"
    public static let oidCodeSigning = "1.3.6.1.5.5.7.3.3"

    /// The extension with this identifier, if the certificate has it.
    public func extensionValue(_ oid: String) -> X509Extension? {
        extensions.first { $0.oid == oid }
    }

    /// Whether the certificate is valid at this moment.
    public func isValid(at time: Int64) -> Bool { notBefore <= time && time <= notAfter }

    /// May sign with its key (key usage, when stated, has digitalSignature).
    public var allowsDigitalSignature: Bool { keyUsage.map { ($0.first ?? 0) & 0x80 != 0 } ?? true }
    /// May sign certificates (key usage, when stated, has keyCertSign).
    public var allowsCertificateSigning: Bool { keyUsage.map { ($0.first ?? 0) & 0x04 != 0 } ?? true }

    /// Whether every extension marked critical is one this code reads. RFC 5280 has a verifier
    /// refuse a certificate with a critical extension it does not understand: the issuer marked
    /// it so because ignoring it changes what the certificate means.
    public var understandsCriticalExtensions: Bool {
        let understood = [Self.oidBasicConstraints, Self.oidKeyUsage, Self.oidExtendedKeyUsage, Self.oidSubjectAlternativeName]
        return extensions.allSatisfy { !$0.critical || understood.contains($0.oid) }
    }

    public init?(der: [UInt8]) {
        guard DER.isWellFormed(der) else { return nil }
        var outer = DER.Reader(der)
        guard let certificate = outer.next(DER.tagSequence), outer.isAtEnd else { return nil }
        var parts = DER.Reader(certificate.content)
        guard let tbs = parts.next(DER.tagSequence),
              let outerAlgorithm = parts.next(DER.tagSequence),
              let signatureBits = parts.next(DER.tagBitString), parts.isAtEnd,
              let hash = Self.parseSignatureHash(outerAlgorithm),
              let signature = DER.bitString(signatureBits.content), signature.unusedBits == 0 else { return nil }

        var fields = DER.Reader(tbs.content)
        // version [0] EXPLICIT: only v3 (the number 2), the one version that has extensions.
        guard let versionBox = fields.next(0xA0) else { return nil }
        var versionReader = DER.Reader(versionBox.content)
        guard let version = versionReader.next(DER.tagInteger), versionReader.isAtEnd,
              DER.smallNumber(version.content) == 2 else { return nil }
        guard let serial = fields.next(DER.tagInteger), DER.isPositiveInteger(serial.content, maxBytes: 20),
              // The algorithm is stated twice, inside and outside the signed part; a certificate in
              // which the two differ says one thing to its signer and another to its reader.
              let innerAlgorithm = fields.next(DER.tagSequence), innerAlgorithm.encoded == outerAlgorithm.encoded,
              let issuer = fields.next(DER.tagSequence),
              let validity = fields.next(DER.tagSequence),
              let subject = fields.next(DER.tagSequence),
              let key = fields.next(DER.tagSequence),
              // The unique identifiers ([1], [2]) are refused by not being read: nothing issues them.
              let extensionBox = fields.next(0xA3), fields.isAtEnd else { return nil }

        var times = DER.Reader(validity.content)
        guard let first = times.next(), let last = times.next(), times.isAtEnd,
              let notBefore = DER.time(tag: first.tag, first.content),
              let notAfter = DER.time(tag: last.tag, last.content), notBefore <= notAfter else { return nil }

        let publicKey = Array(key.encoded)
        guard let curve = ECCurve(spki: publicKey), let extensions = Self.parseExtensions(extensionBox) else { return nil }

        self.der = der
        self.signedBytes = Array(tbs.encoded)
        self.signatureHash = hash
        self.signature = Array(signature.bytes)
        self.issuer = Array(issuer.encoded)
        self.subject = Array(subject.encoded)
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.publicKey = publicKey
        self.curve = curve
        self.extensions = extensions

        // The extensions the policy reads are taken apart here, so that one of them being
        // malformed refuses the certificate instead of reading as "not stated".
        func value(_ oid: String) -> [UInt8]? { extensions.first { $0.oid == oid }?.value }
        if let bytes = value(Self.oidBasicConstraints) {
            guard let parsed = Self.parseBasicConstraints(bytes) else { return nil }
            basicConstraints = parsed
        } else {
            basicConstraints = nil
        }
        if let bytes = value(Self.oidKeyUsage) {
            var reader = DER.Reader(bytes)
            guard let bits = reader.next(DER.tagBitString), reader.isAtEnd,
                  let usage = DER.bitString(bits.content), !usage.bytes.isEmpty, usage.bytes.count <= 2 else { return nil }
            keyUsage = Array(usage.bytes)
        } else {
            keyUsage = nil
        }
        if let bytes = value(Self.oidExtendedKeyUsage) {
            var reader = DER.Reader(bytes)
            guard let sequence = reader.next(DER.tagSequence), reader.isAtEnd else { return nil }
            var purposes: [String] = []
            var items = DER.Reader(sequence.content)
            while !items.isAtEnd {
                guard let item = items.next(DER.tagObjectIdentifier), let oid = DER.objectIdentifier(item.content) else { return nil }
                purposes.append(oid)
            }
            guard !purposes.isEmpty else { return nil }
            extendedKeyUsage = purposes
        } else {
            extendedKeyUsage = nil
        }
        if let bytes = value(Self.oidSubjectAlternativeName) {
            var reader = DER.Reader(bytes)
            guard let sequence = reader.next(DER.tagSequence), reader.isAtEnd else { return nil }
            var names: [X509GeneralName] = []
            var items = DER.Reader(sequence.content)
            while !items.isAtEnd {
                // Every GeneralName is context-tagged ([0] to [8]).
                guard let item = items.next(), item.tag & 0xC0 == 0x80 else { return nil }
                names.append(X509GeneralName(tag: item.tag, value: Array(item.content)))
            }
            guard !names.isEmpty else { return nil }
            subjectAlternativeNames = names
        } else {
            subjectAlternativeNames = nil
        }
    }

    /// The hash named by a signature AlgorithmIdentifier: ecdsa-with-SHA256 or ecdsa-with-SHA384,
    /// with no parameters (RFC 5758 has them left out; an identifier with parameters is another
    /// encoding of the same algorithm, and is refused).
    private static func parseSignatureHash(_ algorithm: DER.Element) -> SigstoreHash? {
        var reader = DER.Reader(algorithm.content)
        guard let oid = reader.next(DER.tagObjectIdentifier), reader.isAtEnd else { return nil }
        switch DER.objectIdentifier(oid.content) {
        case "1.2.840.10045.4.3.2": return .sha256
        case "1.2.840.10045.4.3.3": return .sha384
        default: return nil
        }
    }

    /// Extensions ::= SEQUENCE OF SEQUENCE { id, critical BOOLEAN DEFAULT FALSE, value OCTET STRING }.
    /// At least one, at most 64, none twice; `critical` is either left out or true (DER does not
    /// write a default value).
    private static func parseExtensions(_ box: DER.Element) -> [X509Extension]? {
        var boxReader = DER.Reader(box.content)
        guard let list = boxReader.next(DER.tagSequence), boxReader.isAtEnd else { return nil }
        var result: [X509Extension] = []
        var seen = Set<String>()
        var items = DER.Reader(list.content)
        while !items.isAtEnd {
            guard result.count < 64, let item = items.next(DER.tagSequence) else { return nil }
            var fields = DER.Reader(item.content)
            guard let id = fields.next(DER.tagObjectIdentifier), let oid = DER.objectIdentifier(id.content) else { return nil }
            var critical = false
            if fields.nextTag == DER.tagBoolean {
                guard let flag = fields.next(DER.tagBoolean), DER.boolean(flag.content) == true else { return nil }
                critical = true
            }
            guard let value = fields.next(DER.tagOctetString), fields.isAtEnd, seen.insert(oid).inserted else { return nil }
            result.append(X509Extension(oid: oid, critical: critical, value: Array(value.content)))
        }
        return result.isEmpty ? nil : result
    }

    /// BasicConstraints ::= SEQUENCE { cA BOOLEAN DEFAULT FALSE, pathLenConstraint INTEGER OPTIONAL }.
    private static func parseBasicConstraints(_ bytes: [UInt8]) -> X509BasicConstraints? {
        var reader = DER.Reader(bytes)
        guard let sequence = reader.next(DER.tagSequence), reader.isAtEnd else { return nil }
        var fields = DER.Reader(sequence.content)
        var isCA = false
        if fields.nextTag == DER.tagBoolean {
            guard let flag = fields.next(DER.tagBoolean), DER.boolean(flag.content) == true else { return nil }
            isCA = true
        }
        var pathLength: Int?
        if fields.nextTag == DER.tagInteger {
            guard let number = fields.next(DER.tagInteger), let value = DER.smallNumber(number.content) else { return nil }
            pathLength = value
        }
        guard fields.isAtEnd else { return nil }
        return X509BasicConstraints(isCA: isCA, pathLength: pathLength)
    }
}

// MARK: - PEM

public enum PEM {
    /// The certificate in a PEM text that holds exactly one: the BEGIN line, base64 in lines, the
    /// END line, and at most a line end after it. The transparency log records the signing
    /// certificate in this form.
    public static func certificate(_ text: [UInt8]) -> [UInt8]? {
        let begin = Array("-----BEGIN CERTIFICATE-----\n".utf8)
        let end = Array("-----END CERTIFICATE-----".utf8)
        guard text.count <= 2 * DER.maxBytes, text.starts(with: begin) else { return nil }
        var body = Array(text.dropFirst(begin.count))
        if body.last == UInt8(ascii: "\n") { body.removeLast() }
        guard body.count >= end.count, Array(body.suffix(end.count)) == end else { return nil }
        body.removeLast(end.count)
        // Whole lines only: each ends with a line feed, none is empty.
        var base64: [UInt8] = []
        for line in body.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).dropLast() {
            guard !line.isEmpty, line.count <= 76 else { return nil }
            base64.append(contentsOf: line)
        }
        guard !body.isEmpty, body.last == UInt8(ascii: "\n") else { return nil }
        return StrictBase64.decode(base64)
    }
}
