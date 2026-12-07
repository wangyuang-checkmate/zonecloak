import XCTest
@testable import ZCCore

/// The update check against the real thing: the bundle GitHub's attestation made for the x27 zip
/// of release 0.3.1, under the built-in trust. Then the same bundle with one part altered at a
/// time: each must be refused, and for the reason that names the altered part.
final class SigstoreVerifyTests: XCTestCase {

    private var crypto: OpenSSLSignatureCheck { .shared }

    override func setUpWithError() throws {
        try XCTSkipUnless(OpenSSLSignatureCheck.isAvailable, "no /usr/bin/openssl to check signatures with")
    }

    private func verify(_ bundle: Data, digest: [UInt8]? = nil, trust: SigstoreTrust = .production,
                        crypto: SignatureChecking? = nil) throws -> Result<SigstoreProvenance, SigstoreRefusal> {
        SigstoreVerifier.verify(bundle: bundle, artifactSHA256: try digest ?? SigstoreFixture.releaseDigest(),
                                trust: trust, crypto: crypto ?? self.crypto)
    }

    private func refusal(_ bundle: Data, digest: [UInt8]? = nil, crypto: SignatureChecking? = nil) throws -> SigstoreRefusal? {
        switch try verify(bundle, digest: digest, crypto: crypto) {
        case .success: return nil
        case .failure(let refusal): return refusal
        }
    }

    // MARK: The real bundle

    func testTheReleaseBundleIsBelievedUnderTheBuiltInTrust() throws {
        let result = try verify(SigstoreFixture.releaseBundle())
        XCTAssertEqual(result, .success(SigstoreProvenance(subjectName: SigstoreFixture.releaseSubject,
                                                           commit: SigstoreFixture.releaseCommit,
                                                           integratedTime: SigstoreFixture.releaseTime,
                                                           repositoryID: "1475382056")))
    }

    func testItIsRefusedForAnotherDigest() throws {
        let bundle = try SigstoreFixture.releaseBundle()
        var other = try SigstoreFixture.releaseDigest()
        other[31] ^= 1
        XCTAssertEqual(try refusal(bundle, digest: other), .subjectDigest)
        XCTAssertEqual(try refusal(bundle, digest: SHA256.digest(Array("another zip".utf8))), .subjectDigest)
        // A digest that is not one at all is the caller's mistake, named as such.
        XCTAssertEqual(try refusal(bundle, digest: []), .artifactDigest)
        XCTAssertEqual(try refusal(bundle, digest: Array(other.dropLast())), .artifactDigest)
        XCTAssertEqual(try refusal(bundle, digest: other + [0]), .artifactDigest)
    }

    /// The verifier asks the platform only what the protocol promises: SHA-256 with a P-256 key,
    /// SHA-384 with a P-384 key, five questions for one bundle (the log's signature, the two
    /// authority certificates, the signing certificate, the envelope).
    func testOnlyThePromisedPairingsAreAskedOfThePlatform() throws {
        let recorder = OpenSSLSignatureCheck()
        XCTAssertNil(try refusal(SigstoreFixture.releaseBundle(), crypto: recorder))
        XCTAssertEqual(recorder.asked.count, 5)
        for question in recorder.asked {
            XCTAssertEqual(question.curve?.hash, question.hash)
        }
        XCTAssertEqual(recorder.asked.map(\.curve), [.p256, .p384, .p384, .p384, .p256])
    }

    /// Every signature counts: with a platform that refuses all of them nothing is believed, and
    /// the first one asked is the log's.
    func testNothingIsBelievedWithoutSignatures() throws {
        XCTAssertEqual(try refusal(SigstoreFixture.releaseBundle(), crypto: RefusingSignatureCheck()), .signedEntryTimestamp)
    }

    /// The clock of this machine is never asked: the certificate expired ten minutes after it was
    /// issued, and the bundle is believed all the same, at the time the log signed.
    func testTheCertificateIsJudgedAtTheLogsTimeNotNow() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let leaf = try XCTUnwrap(X509Certificate(der: editor.certificate))
        XCTAssertEqual(leaf.notAfter - leaf.notBefore, 600)
        XCTAssertLessThan(leaf.notAfter, Int64(Date().timeIntervalSince1970))
        XCTAssertTrue(leaf.isValid(at: SigstoreFixture.releaseTime))
        XCTAssertNil(try refusal(editor.data))
    }

    // MARK: One part altered

    func testAFlippedBitAnywhereInThePayloadBreaksTheEnvelopeSignature() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let payload = editor.payload
        XCTAssertGreaterThan(payload.count, 500)
        // In the digest the statement names (which the caller's digest then no longer matches,
        // but the signature is asked first), and here and there in the rest.
        let digestAt = try XCTUnwrap(payload.firstIndex(of: Array(SigstoreFixture.releaseDigestHex.utf8)))
        for index in [digestAt, digestAt + 63] + Array(stride(from: 0, to: payload.count, by: 97)) {
            let altered = editor.with { $0.payload = payload.flipped(at: index) }
            XCTAssertEqual(try refusal(altered), .envelopeSignature, "byte \(index)")
        }
    }

    func testAFlippedBitInTheEnvelopeSignatureIsRefused() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let signature = editor.signature
        for index in stride(from: 0, to: signature.count, by: 5) {
            let altered = editor.with { $0.signature = signature.flipped(at: index) }
            XCTAssertEqual(try refusal(altered), .envelopeSignature, "byte \(index)")
        }
    }

    func testAFlippedBitInTheSignedEntryTimestampIsRefused() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let timestamp = editor.signedEntryTimestamp
        for index in stride(from: 0, to: timestamp.count, by: 5) {
            let altered = editor.with { $0.signedEntryTimestamp = timestamp.flipped(at: index) }
            XCTAssertEqual(try refusal(altered), .signedEntryTimestamp, "byte \(index)")
        }
    }

    func testAFlippedBitInTheCertificateIsRefused() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let certificate = editor.certificate
        // In the commit the certificate names: still a certificate, no longer the one that was signed.
        let commitAt = try XCTUnwrap(certificate.firstIndex(of: Array(SigstoreFixture.releaseCommit.utf8)))
        let altered = editor.with { $0.certificate = certificate.flipped(at: commitAt) }
        XCTAssertEqual(try refusal(altered), .chainSignature)
        // And anywhere: whatever the altered bytes still are, they are not believed. Where the
        // bytes stay a certificate, it is the authority's signature that no longer holds.
        var reasons = Set<SigstoreRefusal>()
        for index in stride(from: 0, to: certificate.count, by: 31) {
            let reason = try refusal(editor.with { $0.certificate = certificate.flipped(at: index, bit: 0x04) })
            XCTAssertNotNil(reason, "byte \(index)")
            if let reason { reasons.insert(reason) }
        }
        XCTAssertTrue(reasons.contains(.chainSignature))
        XCTAssertTrue(reasons.isSubset(of: [.chainSignature, .certificateMalformed, .certificateNotValidAtLogTime,
                                            .certificateUsage, .chainIssuer]), "\(reasons)")
    }

    func testAFlippedBitInTheLogsRecordBreaksTheLogsSignature() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let body = editor.body
        for index in stride(from: 0, to: body.count, by: 211) {
            let altered = editor.with { $0.body = body.flipped(at: index) }
            XCTAssertEqual(try refusal(altered), .signedEntryTimestamp, "byte \(index)")
        }
    }

    func testEveryFieldTheLogSignedIsHeldToItsSignature() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        // The time, a second either way, and far enough for the certificate to be valid "then".
        for time in [SigstoreFixture.releaseTime + 1, SigstoreFixture.releaseTime - 1, SigstoreFixture.releaseTime + 86_400] {
            XCTAssertEqual(try refusal(editor.with { $0.entry["integratedTime"] = String(time) }), .signedEntryTimestamp)
        }
        XCTAssertEqual(try refusal(editor.with { $0.entry["logIndex"] = "4285983332" }), .signedEntryTimestamp)
        XCTAssertEqual(try refusal(editor.with { $0.entry["logIndex"] = "0" }), .signedEntryTimestamp)
        // The same numbers written as JSON numbers are the same entry.
        XCTAssertNil(try refusal(editor.with {
            $0.entry["integratedTime"] = NSNumber(value: SigstoreFixture.releaseTime)
            $0.entry["logIndex"] = NSNumber(value: 4_285_983_331 as Int64)
        }))
    }

    func testAnEntryOfAnotherLogIsRefusedBeforeAnySignatureIsAsked() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        var other = try XCTUnwrap(StrictBase64.decode(SigstoreTrust.productionLogID))
        other[0] ^= 1
        let altered = editor.with { $0.entry["logId"] = ["keyId": StrictBase64.encode(other)] }
        XCTAssertEqual(try refusal(altered), .logID)
        XCTAssertEqual(try refusal(altered, crypto: AgreeingSignatureCheck()), .logID)
        // The newer log of the same instance (Ed25519; its id is in Sigstore's trusted root).
        let newer = editor.with { $0.entry["logId"] = ["keyId": "zxGZFVvd0FEmjR8WrFwMdcAJ9vtaY/QXf44Y1wUeP6A="] }
        XCTAssertEqual(try refusal(newer, crypto: AgreeingSignatureCheck()), .logID)
    }

    func testThePayloadTypeIsHeldToInToto() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        for type in ["application/vnd.in-toto+jsom", "application/json", "", "application/vnd.in-toto+json "] {
            let altered = editor.with { $0.envelope["payloadType"] = type }
            XCTAssertEqual(try refusal(altered), .payloadType, type)
            // Not a matter of the signature (which covers the type): the type itself is refused.
            XCTAssertEqual(try refusal(altered, crypto: AgreeingSignatureCheck()), .payloadType, type)
        }
    }

    func testTheShapeOfTheBundleIsHeldToOneCertificateOneEnvelopeOneEntryWithATimestamp() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let cases: [(String, SigstoreRefusal, (inout BundleEditor) -> Void)] = [
            ("a second log entry", .logEntryCount, { $0.entries = $0.entries + $0.entries }),
            ("no log entry", .logEntryCount, { $0.entries = [] }),
            ("no signed entry timestamp", .noSignedEntryTimestamp, { $0.entry["inclusionPromise"] = nil }),
            ("an empty promise", .noSignedEntryTimestamp, { $0.entry["inclusionPromise"] = [String: Any]() }),
            ("an empty timestamp", .noSignedEntryTimestamp, { $0.entry["inclusionPromise"] = ["signedEntryTimestamp": ""] }),
            ("another media type", .mediaType, { $0.root["mediaType"] = "application/vnd.dev.sigstore.bundle+json;version=0.2" }),
            ("a later media type", .mediaType, { $0.root["mediaType"] = "application/vnd.dev.sigstore.bundle.v0.4+json" }),
            ("no media type", .bundleMalformed, { $0.root["mediaType"] = nil }),
            ("a message signature beside the envelope", .unsupportedContent, { $0.root["messageSignature"] = ["signature": "AAAA"] }),
            ("a message signature in place of the envelope", .unsupportedContent, {
                $0.root["dsseEnvelope"] = nil
                $0.root["messageSignature"] = ["signature": "AAAA"]
            }),
            ("a bare public key", .unsupportedContent, { $0.material["publicKey"] = ["hint": "x"] }),
            ("a certificate chain", .unsupportedContent, {
                $0.material["x509CertificateChain"] = ["certificates": [$0.material["certificate"]]]
            }),
            ("two signatures", .unsupportedContent, {
                let one = ["sig": StrictBase64.encode($0.signature)]
                $0.envelope["signatures"] = [one, one]
            }),
            ("no signature", .unsupportedContent, { $0.envelope["signatures"] = [Any]() }),
            ("an entry of another kind", .logEntryKind, { $0.entry["kindVersion"] = ["kind": "hashedrekord", "version": "0.0.1"] }),
            ("an entry of another version", .logEntryKind, { $0.entry["kindVersion"] = ["kind": "dsse", "version": "0.0.2"] }),
            ("no certificate", .bundleMalformed, { $0.material["certificate"] = nil }),
            ("no envelope", .bundleMalformed, { $0.root["dsseEnvelope"] = nil }),
            ("no record", .bundleMalformed, { $0.entry["canonicalizedBody"] = nil }),
            ("no time", .bundleMalformed, { $0.entry["integratedTime"] = nil }),
            ("a time of zero", .bundleMalformed, { $0.entry["integratedTime"] = "0" }),
            ("a negative time", .bundleMalformed, { $0.entry["integratedTime"] = "-1796630649" }),
            ("a time with a leading zero", .bundleMalformed, { $0.entry["integratedTime"] = "01796630649" }),
            ("a time too long to be one", .bundleMalformed, { $0.entry["integratedTime"] = "1796630649000000000000" }),
            ("a log id of 31 bytes", .bundleMalformed, { $0.entry["logId"] = ["keyId": StrictBase64.encode(Array(repeating: 7, count: 31))] }),
            ("a payload that is not base64", .bundleMalformed, { $0.envelope["payload"] = "e30" }),
            ("a payload in the URL alphabet", .bundleMalformed, { $0.envelope["payload"] = "e30_" }),
            ("a certificate that is not a certificate", .certificateMalformed, { $0.certificate = [0x30, 0x03, 0x02, 0x01, 0x01] }),
        ]
        for (name, expected, change) in cases {
            let altered = editor.with(change)
            XCTAssertEqual(try refusal(altered), expected, name)
            // None of these is a matter of signatures.
            XCTAssertEqual(try refusal(altered, crypto: AgreeingSignatureCheck()), expected, name)
        }
    }

    func testABundleOverTheCapOrCutShortIsRefused() throws {
        let bundle = try SigstoreFixture.releaseBundle()
        // Padded with spaces, which JSON allows: one byte over the cap is too large, the cap is not.
        let room = SigstoreBundle.maxBytes - bundle.count
        XCTAssertEqual(SigstoreBundle.maxBytes, 64 * 1024)
        XCTAssertNil(try refusal(bundle + Data(repeating: 0x20, count: room)))
        XCTAssertEqual(try refusal(bundle + Data(repeating: 0x20, count: room + 1)), .bundleTooLarge)
        XCTAssertEqual(try refusal(Data(repeating: 0x20, count: 10 * 1024 * 1024)), .bundleTooLarge)
        // Cut short anywhere, it is not JSON; nor is it with something after it.
        for length in [0, 1, 2, bundle.count / 2, bundle.count - 3, bundle.count - 2] {
            XCTAssertEqual(try refusal(bundle.prefix(length)), .bundleMalformed, "\(length) bytes")
        }
        XCTAssertEqual(try refusal(bundle + Data("{}".utf8)), .bundleMalformed)
        XCTAssertEqual(try refusal(Data("[]".utf8)), .bundleMalformed)
        XCTAssertEqual(try refusal(Data("null".utf8)), .bundleMalformed)
        XCTAssertEqual(try refusal(Data([0xEF, 0xBB, 0xBF]) + bundle), .bundleMalformed)
    }

    /// A member twice in one object is two bundles in one: which one a reader takes differs from
    /// reader to reader. Refused, wherever it is.
    func testAMemberStatedTwiceIsRefused() throws {
        let text = String(decoding: try SigstoreFixture.releaseBundle(), as: UTF8.self)
        let twice = text.replacingOccurrences(of: "\"dsseEnvelope\":", with: "\"dsseEnvelope\":{},\"dsseEnvelope\":")
        XCTAssertNotEqual(twice, text)
        XCTAssertEqual(try refusal(Data(twice.utf8)), .bundleMalformed)
        let inner = text.replacingOccurrences(of: "\"integratedTime\":", with: "\"integratedTime\":\"1\",\"integratedTime\":")
        XCTAssertNotEqual(inner, text)
        XCTAssertEqual(try refusal(Data(inner.utf8)), .bundleMalformed)
    }

    // MARK: The log's record must be of this envelope

    /// With a platform that agrees to every signature, what is left is the comparison of the
    /// record with the envelope: each of the three parts it names must be this bundle's.
    func testTheRecordIsComparedWithTheEnvelopeItself() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let agreeing = AgreeingSignatureCheck()
        XCTAssertNil(try refusal(editor.data, crypto: agreeing))

        func record(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(editor.body)) as? [String: Any])
            change(&record)
            let body = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            return editor.with { $0.body = Array(body) }
        }
        func spec(_ change: @escaping (inout [String: Any]) -> Void) throws -> Data {
            try record { record in
                var spec = record["spec"] as? [String: Any] ?? [:]
                change(&spec)
                record["spec"] = spec
            }
        }
        func signatureEntry(_ change: @escaping (inout [String: Any]) -> Void) throws -> Data {
            try spec { spec in
                var entry = (spec["signatures"] as? [[String: Any]])?.first ?? [:]
                change(&entry)
                spec["signatures"] = [entry]
            }
        }
        let otherHash = StrictHex.encode(SHA256.digest(Array("another payload".utf8)))
        // Another certificate, as the log would record it: the authority's own will do.
        let pem = SigstoreFixture.pem(try XCTUnwrap(SigstoreTrust.production.authorities.first).der)
        var otherSignature = editor.signature
        otherSignature[10] ^= 1

        // Unchanged, written again by another JSON writer: still this envelope's record.
        XCTAssertNil(try refusal(try record { _ in }, crypto: agreeing))

        XCTAssertEqual(try refusal(try spec { $0["payloadHash"] = ["algorithm": "sha256", "value": otherHash] }, crypto: agreeing), .logEntryMismatch)
        XCTAssertEqual(try refusal(try signatureEntry { $0["signature"] = StrictBase64.encode(otherSignature) }, crypto: agreeing), .logEntryMismatch)
        XCTAssertEqual(try refusal(try signatureEntry { $0["verifier"] = StrictBase64.encode(pem) }, crypto: agreeing), .logEntryMismatch)

        // And a record that is not of the one kind, or lacks a part, is not read at all.
        let malformed: [(String, Data)] = [
            ("another kind", try record { $0["kind"] = "hashedrekord" }),
            ("another version", try record { $0["apiVersion"] = "0.0.2" }),
            ("no spec", try record { $0["spec"] = nil }),
            ("no payload hash", try spec { $0["payloadHash"] = nil }),
            ("a payload hash of another algorithm", try spec { $0["payloadHash"] = ["algorithm": "sha512", "value": otherHash] }),
            ("a short payload hash", try spec { $0["payloadHash"] = ["algorithm": "sha256", "value": String(otherHash.dropLast(2))] }),
            ("no envelope hash", try spec { $0["envelopeHash"] = nil }),
            ("two signatures", try spec { $0["signatures"] = ($0["signatures"] as? [Any] ?? []) + ($0["signatures"] as? [Any] ?? []) }),
            ("no signatures", try spec { $0["signatures"] = [Any]() }),
            ("no verifier", try signatureEntry { $0["verifier"] = nil }),
            ("a verifier that is not PEM", try signatureEntry { $0["verifier"] = StrictBase64.encode(editor.certificate) }),
            ("not JSON", editor.with { $0.body = Array("{".utf8) }),
        ]
        for (name, altered) in malformed {
            XCTAssertEqual(try refusal(altered, crypto: agreeing), .logEntryBodyMalformed, name)
        }
    }

    /// The certificate in the record is compared as bytes: the same certificate in PEM lines of
    /// another length is the same certificate.
    func testTheRecordedCertificateIsComparedAsBytesNotAsText() throws {
        let editor = try BundleEditor(SigstoreFixture.releaseBundle())
        let pem = SigstoreFixture.pem(editor.certificate, lineLength: 76)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(editor.body)) as? [String: Any])
        var spec = try XCTUnwrap(record["spec"] as? [String: Any])
        var entry = try XCTUnwrap((spec["signatures"] as? [[String: Any]])?.first)
        XCTAssertNotEqual(entry["verifier"] as? String, StrictBase64.encode(pem))
        entry["verifier"] = StrictBase64.encode(pem)
        spec["signatures"] = [entry]
        record["spec"] = spec
        let body = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        XCTAssertNil(try refusal(editor.with { $0.body = Array(body) }, crypto: AgreeingSignatureCheck()))
    }

    // MARK: The pieces

    func testThePreAuthenticationEncodingCountsBytes() {
        XCTAssertEqual(SigstoreVerifier.preAuthenticationEncoding(type: "http://example.com/HelloWorld", payload: Array("hello world".utf8)),
                       Array("DSSEv1 29 http://example.com/HelloWorld 11 hello world".utf8))
        XCTAssertEqual(SigstoreVerifier.preAuthenticationEncoding(type: "", payload: []), Array("DSSEv1 0  0 ".utf8))
        // Bytes, not characters: "é" is two.
        XCTAssertEqual(SigstoreVerifier.preAuthenticationEncoding(type: "é", payload: [0xFF, 0x00]),
                       Array("DSSEv1 2 é 2 ".utf8) + [0xFF, 0x00])
    }

    func testTheMessageTheLogSignedIsCanonicalJSON() throws {
        let bundle = SigstoreBundle(certificate: [], payloadType: "", payload: [], signature: [], logIndex: 42,
                                    logID: Array(repeating: 0xAB, count: 32), integratedTime: 1_700_000_000,
                                    signedEntryTimestamp: [], canonicalizedBody: Array("{}".utf8))
        XCTAssertEqual(String(decoding: SigstoreVerifier.signedEntryMessage(bundle), as: UTF8.self),
                       "{\"body\":\"e30=\",\"integratedTime\":1700000000,\"logID\":\"" + String(repeating: "ab", count: 32) + "\",\"logIndex\":42}")
    }

    func testADigestIsReadFromSixtyFourHexadecimalDigits() {
        XCTAssertEqual(SigstoreVerifier.digest(fromHex: String(repeating: "0a", count: 32)), Array(repeating: 0x0A, count: 32))
        XCTAssertEqual(SigstoreVerifier.digest(fromHex: String(repeating: "0A", count: 32)), Array(repeating: 0x0A, count: 32))
        XCTAssertNil(SigstoreVerifier.digest(fromHex: String(repeating: "0a", count: 31)))
        XCTAssertNil(SigstoreVerifier.digest(fromHex: String(repeating: "0a", count: 33)))
        XCTAssertNil(SigstoreVerifier.digest(fromHex: String(repeating: "0g", count: 32)))
        XCTAssertNil(SigstoreVerifier.digest(fromHex: ""))
    }

    func testARepositoryURIIsThePrefixAndTwoNames() {
        func ok(_ text: String) -> Bool { SigstoreVerifier.isRepositoryURI(Array(text.utf8)) }
        XCTAssertTrue(ok("https://github.com/example-owner/example.repo_1"))
        for bad in ["https://github.com/example-owner", "https://github.com/example-owner/", "https://github.com//repo",
                    "https://github.com/example-owner/repo/extra", "https://github.com/example-owner/repo/",
                    "http://github.com/example-owner/repo", "https://github.com.example.net/owner/repo",
                    "https://gitlab.com/example-owner/repo", "https://github.com/example-owner/repo@x",
                    "https://github.com/example-owner/re po", "https://github.com/example-owner/repo?x", ""] {
            XCTAssertFalse(ok(bad), bad)
        }
    }

    func testNoRefusalCarriesTextAndEveryNameIsDistinct() {
        XCTAssertEqual(Set(SigstoreRefusal.allCases.map(\.rawValue)).count, SigstoreRefusal.allCases.count)
        for refusal in SigstoreRefusal.allCases {
            XCTAssertTrue(refusal.rawValue.allSatisfy { $0.isASCII && $0.isLetter }, refusal.rawValue)
        }
    }
}
