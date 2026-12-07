import XCTest
@testable import ZCCore

/// Whom the update check believes: the built-in trust, held to Sigstore's own published trusted
/// root, and the trust file a test on CI may put in its place.
final class SigstoreTrustTests: XCTestCase {

    // MARK: The built-in trust

    /// The constants in the source are the ones in Sigstore's trusted root: the second Fulcio
    /// authority (the one in use) and the first Rekor log, and nothing else.
    func testTheBuiltInTrustIsSigstoresPublishedOne() throws {
        let root = try SigstoreFixture.trustedRoot()
        let trust = SigstoreTrust.production
        XCTAssertTrue(trust.isUsable)

        let authorities = try XCTUnwrap(root["certificateAuthorities"] as? [[String: Any]])
        XCTAssertEqual(authorities.count, 2)
        let authority = authorities[1]
        XCTAssertEqual(authority["uri"] as? String, "https://fulcio.sigstore.dev")
        let chain = try XCTUnwrap((authority["certChain"] as? [String: Any])?["certificates"] as? [[String: Any]])
        XCTAssertEqual(trust.authorities.map { StrictBase64.encode($0.der) }, chain.compactMap { $0["rawBytes"] as? String })
        XCTAssertEqual(trust.authorities.count, 2)
        let span = try XCTUnwrap(authority["validFor"] as? [String: Any])
        XCTAssertEqual(span["start"] as? String, "2022-04-13T20:06:15Z")
        XCTAssertNil(span["end"])
        XCTAssertEqual(trust.authoritiesValidFrom, 1_649_880_375)
        XCTAssertEqual(Date(timeIntervalSince1970: TimeInterval(trust.authoritiesValidFrom)), ISO8601DateFormatter().date(from: "2022-04-13T20:06:15Z"))
        XCTAssertNil(trust.authoritiesValidUntil)

        let logs = try XCTUnwrap(root["tlogs"] as? [[String: Any]])
        let log = logs[0]
        XCTAssertEqual(log["baseUrl"] as? String, "https://rekor.sigstore.dev")
        let key = try XCTUnwrap(log["publicKey"] as? [String: Any])
        XCTAssertEqual(key["keyDetails"] as? String, "PKIX_ECDSA_P256_SHA_256")
        XCTAssertEqual(StrictBase64.encode(trust.logKey), key["rawBytes"] as? String)
        XCTAssertEqual(StrictBase64.encode(trust.logID), (log["logId"] as? [String: Any])?["keyId"] as? String)
        XCTAssertEqual(StrictBase64.encode(trust.logID), SigstoreTrust.productionLogID)
        XCTAssertEqual(SigstoreTrust.productionLogID, "wNI9atQGlz+VWfO6LRygH4QUfY/8W4RFwiT5i5WRgB0=")
        XCTAssertEqual(trust.logID, SHA256.digest(trust.logKey))
        XCTAssertEqual((key["validFor"] as? [String: Any])?["start"] as? String, "2021-01-12T11:53:27Z")
        XCTAssertEqual(Date(timeIntervalSince1970: TimeInterval(trust.logValidFrom)), ISO8601DateFormatter().date(from: "2021-01-12T11:53:27Z"))
        XCTAssertNil(trust.logValidUntil)

        // The repository and its owner, by number.
        XCTAssertEqual(trust.repositoryID, "1475382056")
        XCTAssertEqual(trust.ownerID, "338708478")
    }

    /// The authority's certificates sign one another, and the root itself: checked with real
    /// signatures, since the trust's own initializer cannot.
    func testTheBuiltInAuthoritySignsItself() throws {
        try XCTSkipUnless(OpenSSLSignatureCheck.isAvailable, "no /usr/bin/openssl to check signatures with")
        let authorities = SigstoreTrust.production.authorities
        let intermediate = authorities[0], root = authorities[1]
        let crypto = OpenSSLSignatureCheck.shared
        XCTAssertTrue(crypto.verifyECDSA(spki: root.publicKey, message: intermediate.signedBytes, signatureDER: intermediate.signature, hash: .sha384))
        XCTAssertTrue(crypto.verifyECDSA(spki: root.publicKey, message: root.signedBytes, signatureDER: root.signature, hash: .sha384))
        XCTAssertFalse(crypto.verifyECDSA(spki: intermediate.publicKey, message: root.signedBytes, signatureDER: root.signature, hash: .sha384))
        XCTAssertFalse(crypto.verifyECDSA(spki: root.publicKey, message: intermediate.signedBytes, signatureDER: intermediate.signature, hash: .sha256))
    }

    // MARK: A trust from its parts

    private struct TrustParts {
        var authorities: [[UInt8]] = SigstoreTrust.production.authorities.map(\.der)
        var authoritiesValidFrom: Int64 = 100
        var authoritiesValidUntil: Int64?
        var logKey: [UInt8] = SigstoreTrust.production.logKey
        var logID: [UInt8] = SigstoreTrust.production.logID
        var logValidFrom: Int64 = 100
        var logValidUntil: Int64?
        var repositoryID = "1001"
        var ownerID = "2002"

        var trust: SigstoreTrust? {
            SigstoreTrust(authorities: authorities, authoritiesValidFrom: authoritiesValidFrom, authoritiesValidUntil: authoritiesValidUntil,
                          logKey: logKey, logID: logID, logValidFrom: logValidFrom, logValidUntil: logValidUntil,
                          repositoryID: repositoryID, ownerID: ownerID)
        }
    }

    private func trust(_ change: (inout TrustParts) -> Void = { _ in }) -> SigstoreTrust? {
        var parts = TrustParts()
        change(&parts)
        return parts.trust
    }

    func testATrustIsBuiltFromSoundPartsOnly() throws {
        let production = SigstoreTrust.production
        let intermediate = production.authorities[0].der, root = production.authorities[1].der
        let leaf = try BundleEditor(SigstoreFixture.releaseBundle()).certificate
        let sound = try XCTUnwrap(trust())
        XCTAssertTrue(sound.isUsable)
        XCTAssertEqual(sound.repositoryID, "1001")
        XCTAssertNotNil(trust { $0.authorities = [root] }, "a root that issues directly")
        XCTAssertNotNil(trust { $0.authoritiesValidUntil = 100; $0.logValidUntil = 100 }, "a span of one second")
        XCTAssertNotNil(trust { $0.repositoryID = "18446744073709551615" })

        let refused: [(String, (inout TrustParts) -> Void)] = [
            ("no authority", { $0.authorities = [] }),
            ("five authorities", { $0.authorities = [intermediate, root, root, root, root] }),
            ("the root first", { $0.authorities = [root, intermediate] }),
            ("an intermediate with no root", { $0.authorities = [intermediate] }),
            ("an intermediate under itself", { $0.authorities = [intermediate, intermediate, root] }),
            ("a signing certificate as an authority", { $0.authorities = [leaf, intermediate, root] }),
            ("an authority that is not a certificate", { $0.authorities = [Array(intermediate.dropLast()), root] }),
            ("an authority with something after it", { $0.authorities = [intermediate + [0x00], root] }),
            ("an authority span that ends before it begins", { $0.authoritiesValidUntil = 99 }),
            ("a log span that ends before it begins", { $0.logValidUntil = 99 }),
            ("a log key on P-384", { $0.logKey = production.authorities[0].publicKey; $0.logID = SHA256.digest($0.logKey) }),
            ("a log key that is not a key", { $0.logKey = [0x30, 0x00]; $0.logID = SHA256.digest($0.logKey) }),
            ("a log id that is not the key's digest", { $0.logID[0] ^= 1 }),
            ("a log id of 31 bytes", { $0.logID.removeLast() }),
            ("no log id", { $0.logID = [] }),
            ("no repository id", { $0.repositoryID = "" }),
            ("a repository id with a leading zero", { $0.repositoryID = "01001" }),
            ("a repository id of zero", { $0.repositoryID = "0" }),
            ("a repository name", { $0.repositoryID = "example-owner/example-repo" }),
            ("a negative repository id", { $0.repositoryID = "-1" }),
            ("a repository id with a space", { $0.repositoryID = "1001 " }),
            ("a repository id in other digits", { $0.repositoryID = "١٠٠١" }),
            ("a repository id of 21 digits", { $0.repositoryID = String(repeating: "9", count: 21) }),
            ("no owner id", { $0.ownerID = "" }),
            ("an owner name", { $0.ownerID = "example-owner" }),
        ]
        for (name, change) in refused {
            XCTAssertNil(trust(change), name)
        }
    }

    // MARK: The trust file

    private func file(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let production = SigstoreTrust.production
        var root: [String: Any] = [
            "format": "zonecloak-sigstore-trust-1",
            "certificateAuthority": ["certificates": production.authorities.map { StrictBase64.encode($0.der) },
                                     "validFrom": 1_649_880_375, "validUntil": 1_949_880_375] as [String: Any],
            "transparencyLog": ["publicKey": StrictBase64.encode(production.logKey), "logID": StrictBase64.encode(production.logID),
                                "validFrom": 1_610_452_407] as [String: Any],
            "identity": ["repositoryID": "1001", "ownerID": "2002"],
        ]
        change(&root)
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
    }

    private func edit(_ member: String, _ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
        { root in
            var inner = root[member] as? [String: Any] ?? [:]
            change(&inner)
            root[member] = inner
        }
    }

    func testATrustFileIsRead() throws {
        let trust = try XCTUnwrap(SigstoreTrust(json: try file()))
        let production = SigstoreTrust.production
        XCTAssertEqual(trust.authorities, production.authorities)
        XCTAssertEqual(trust.authoritiesValidFrom, 1_649_880_375)
        XCTAssertEqual(trust.authoritiesValidUntil, 1_949_880_375)
        XCTAssertEqual(trust.logKey, production.logKey)
        XCTAssertEqual(trust.logID, production.logID)
        XCTAssertEqual(trust.logValidFrom, 1_610_452_407)
        XCTAssertNil(trust.logValidUntil)
        XCTAssertEqual(trust.repositoryID, "1001")
        XCTAssertEqual(trust.ownerID, "2002")
        XCTAssertEqual(SigstoreTrust.fileFormat, "zonecloak-sigstore-trust-1")
        // The file says which repository; the built-in one is not implied.
        XCTAssertNotEqual(trust, production)
    }

    func testATrustFileThatIsNotExactlyOneIsRefused() throws {
        XCTAssertNotNil(SigstoreTrust(json: try file()))
        let refused: [(String, (inout [String: Any]) -> Void)] = [
            ("another format", { $0["format"] = "zonecloak-sigstore-trust-2" }),
            ("no format", { $0["format"] = nil }),
            ("a member this version does not know", { $0["comment"] = "x" }),
            ("no authority", { $0["certificateAuthority"] = nil }),
            ("no log", { $0["transparencyLog"] = nil }),
            ("no identity", { $0["identity"] = nil }),
            ("an unknown member of the authority", edit("certificateAuthority") { $0["uri"] = "https://example.net" }),
            ("an unknown member of the log", edit("transparencyLog") { $0["baseUrl"] = "https://example.net" }),
            ("an unknown member of the identity", edit("identity") { $0["repository"] = "example-owner/example-repo" }),
            ("no certificates", edit("certificateAuthority") { $0["certificates"] = [String]() }),
            ("certificates that are not text", edit("certificateAuthority") { $0["certificates"] = [1, 2] }),
            ("a certificate in PEM", edit("certificateAuthority") {
                $0["certificates"] = SigstoreTrust.production.authorities.map { String(decoding: SigstoreFixture.pem($0.der), as: UTF8.self) }
            }),
            ("the root first", edit("certificateAuthority") { $0["certificates"] = Array(($0["certificates"] as? [String] ?? []).reversed()) }),
            ("no start of the authority's span", edit("certificateAuthority") { $0["validFrom"] = nil }),
            ("a start that is text", edit("certificateAuthority") { $0["validFrom"] = "2022-04-13T20:06:15Z" }),
            ("an end that is not a number", edit("certificateAuthority") { $0["validUntil"] = NSNull() }),
            ("an end before the start", edit("certificateAuthority") { $0["validUntil"] = 1_649_880_374 }),
            ("a fractional time", edit("transparencyLog") { $0["validFrom"] = 1.5 }),
            ("a negative time", edit("transparencyLog") { $0["validFrom"] = -1 }),
            ("no log key", edit("transparencyLog") { $0["publicKey"] = nil }),
            ("a log key in PEM", edit("transparencyLog") { $0["publicKey"] = "-----BEGIN PUBLIC KEY-----" }),
            ("no log id", edit("transparencyLog") { $0["logID"] = nil }),
            ("a log id in hexadecimal", edit("transparencyLog") { $0["logID"] = StrictHex.encode(SigstoreTrust.production.logID) }),
            ("another log's id", edit("transparencyLog") { $0["logID"] = "zxGZFVvd0FEmjR8WrFwMdcAJ9vtaY/QXf44Y1wUeP6A=" }),
            ("a repository id that is a number", edit("identity") { $0["repositoryID"] = 1001 }),
            ("no owner id", edit("identity") { $0["ownerID"] = nil }),
            ("an owner name", edit("identity") { $0["ownerID"] = "example-owner" }),
        ]
        for (name, change) in refused {
            XCTAssertNil(SigstoreTrust(json: try file(change)), name)
        }
        // Not JSON, not an object, a member twice, more than the cap.
        let good = try file()
        XCTAssertNil(SigstoreTrust(json: Data()))
        XCTAssertNil(SigstoreTrust(json: Data("[]".utf8)))
        XCTAssertNil(SigstoreTrust(json: good.dropLast(2)))
        XCTAssertNil(SigstoreTrust(json: good + Data("{}".utf8)))
        let text = String(decoding: good, as: UTF8.self)
        let twice = text.replacingOccurrences(of: "\"identity\"", with: "\"identity\" : {}, \"identity\"")
        XCTAssertNotEqual(twice, text)
        XCTAssertNil(SigstoreTrust(json: Data(twice.utf8)))
        XCTAssertEqual(SigstoreTrust.maxFileBytes, 32 * 1024)
        XCTAssertNotNil(SigstoreTrust(json: good + Data(repeating: 0x20, count: SigstoreTrust.maxFileBytes - good.count)))
        XCTAssertNil(SigstoreTrust(json: good + Data(repeating: 0x20, count: SigstoreTrust.maxFileBytes - good.count + 1)))
    }

    /// A trust read from a file names another authority, log and repository. It cannot ask for
    /// less than the release workflow on main: the real bundle, under a file trust that pins its
    /// numbers, is believed; under one that pins other numbers it is not.
    func testAFileTrustPinsItsOwnRepository() throws {
        try XCTSkipUnless(OpenSSLSignatureCheck.isAvailable, "no /usr/bin/openssl to check signatures with")
        let bundle = try SigstoreFixture.releaseBundle()
        let digest = try SigstoreFixture.releaseDigest()
        func verify(_ change: @escaping (inout [String: Any]) -> Void) throws -> Result<SigstoreProvenance, SigstoreRefusal> {
            let trust = try XCTUnwrap(SigstoreTrust(json: try file(edit("identity", change))))
            return SigstoreVerifier.verify(bundle: bundle, artifactSHA256: digest, trust: trust, crypto: OpenSSLSignatureCheck.shared)
        }
        XCTAssertEqual(try verify { $0["repositoryID"] = "1475382056"; $0["ownerID"] = "338708478" }.get().repositoryID, "1475382056")
        XCTAssertEqual(try verify { $0["repositoryID"] = "1475382057"; $0["ownerID"] = "338708478" }, .failure(.repositoryID))
        XCTAssertEqual(try verify { $0["repositoryID"] = "1475382056"; $0["ownerID"] = "338708479" }, .failure(.ownerID))
        XCTAssertEqual(try verify { $0["repositoryID"] = "338708478"; $0["ownerID"] = "1475382056" }, .failure(.repositoryID))
    }
}
