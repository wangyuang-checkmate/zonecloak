import XCTest
@testable import ZCCore

/// Bundles nobody could get from Sigstore: validly signed under a throw-away authority and log
/// (`ci/mkattest.py`), each saying one wrong thing. The signatures all hold, so what refuses each
/// is the one rule about what it says.
final class SigstoreGeneratorTests: XCTestCase {

    /// Everything is dated by hand, so that no test depends on the day it runs: the authority
    /// from `from` to `until`, the signing at `time`.
    private static let from: Int64 = 1_799_000_000
    private static let until: Int64 = 2_100_000_000
    private static let time: Int64 = 1_800_000_000
    private static let repository = "https://github.com/example-owner/example-repo"
    private static let workflow = repository + "/.github/workflows/ci.yml@refs/heads/main"

    private struct Shared {
        let generator: AttestationGenerator
        let trustFile: Data
        let trust: SigstoreTrust
        let artifact: (path: String, digest: [UInt8])
    }

    private static var shared: Result<Shared, Error>?

    /// One authority for the whole class: making keys is the slow part.
    private func shared() throws -> Shared {
        try XCTSkipUnless(AttestationGenerator.isAvailable, "needs python3 and /usr/bin/openssl")
        if Self.shared == nil {
            Self.shared = Result {
                let generator = try AttestationGenerator()
                let file = try generator.initialize("trust", ["--repository-id", "1001", "--owner-id", "2002",
                                                              "--not-before", String(Self.from), "--not-after", String(Self.until)])
                // A second authority and log, with the same names and other keys.
                _ = try generator.initialize("other", ["--not-before", String(Self.from), "--not-after", String(Self.until)])
                return Shared(generator: generator, trustFile: file, trust: try XCTUnwrap(SigstoreTrust(json: file)),
                              artifact: try generator.artifact())
            }
        }
        return try XCTUnwrap(Self.shared).get()
    }

    override class func tearDown() {
        shared = nil
        super.tearDown()
    }

    private func bundle(_ knobs: [String] = [], under name: String = "trust") throws -> Data {
        let shared = try shared()
        return try shared.generator.sign(shared.artifact.path, under: name, ["--integrated-time", String(Self.time)] + knobs)
    }

    private func verify(_ bundle: Data, trust: SigstoreTrust? = nil, digest: [UInt8]? = nil,
                        crypto: SignatureChecking = OpenSSLSignatureCheck.shared) throws -> Result<SigstoreProvenance, SigstoreRefusal> {
        let shared = try shared()
        return SigstoreVerifier.verify(bundle: bundle, artifactSHA256: digest ?? shared.artifact.digest,
                                       trust: trust ?? shared.trust, crypto: crypto)
    }

    private func refusal(_ knobs: [String], trust: SigstoreTrust? = nil) throws -> SigstoreRefusal? {
        switch try verify(try bundle(knobs), trust: trust) {
        case .success: return nil
        case .failure(let refusal): return refusal
        }
    }

    // MARK: Believed

    func testAGeneratedBundleIsBelievedUnderItsOwnTrust() throws {
        let shared = try shared()
        XCTAssertEqual(shared.trust.repositoryID, "1001")
        XCTAssertEqual(shared.trust.ownerID, "2002")
        let result = try verify(try bundle(["--commit", String(repeating: "ab", count: 20)]))
        XCTAssertEqual(result, .success(SigstoreProvenance(subjectName: "ZoneCloak-9.9.9-x27.zip",
                                                           commit: String(repeating: "ab", count: 20),
                                                           integratedTime: Self.time, repositoryID: "1001")))
        // The name in the statement is handed back, whatever the file was called: the digest binds.
        let named = try verify(try bundle(["--subject-name", "another-name.zip"]))
        XCTAssertEqual(try named.get().subjectName, "another-name.zip")
    }

    func testItIsRefusedUnderTheBuiltInTrustAndUnderAnyOtherTrust() throws {
        let shared = try shared()
        let good = try bundle()
        // Another log first of all: nothing a throw-away log signed is looked at any further.
        XCTAssertEqual(try verify(good, trust: .production), .failure(.logID))
        XCTAssertEqual(try verify(good, trust: .production, crypto: AgreeingSignatureCheck()), .failure(.logID))
        let otherFile = try Data(contentsOf: shared.generator.directory.appendingPathComponent("other/trust.json"))
        let other = try XCTUnwrap(SigstoreTrust(json: otherFile))
        XCTAssertEqual(try verify(good, trust: other), .failure(.logID))
        // The built-in trust with the throw-away log put in: the authority is still not Sigstore's.
        let production = SigstoreTrust.production
        let mixed = try XCTUnwrap(SigstoreTrust(
            authorities: production.authorities.map(\.der), authoritiesValidFrom: production.authoritiesValidFrom,
            authoritiesValidUntil: production.authoritiesValidUntil, logKey: shared.trust.logKey, logID: shared.trust.logID,
            logValidFrom: shared.trust.logValidFrom, logValidUntil: shared.trust.logValidUntil,
            repositoryID: shared.trust.repositoryID, ownerID: shared.trust.ownerID))
        XCTAssertEqual(try verify(good, trust: mixed), .failure(.chainIssuer))
        // And for another file.
        XCTAssertEqual(try verify(good, digest: SHA256.digest(Array("another file".utf8))), .failure(.subjectDigest))
    }

    // MARK: Refused, one wrong thing each

    func testEachWrongStatementOfIdentityIsRefused() throws {
        let cases: [(String, [String], SigstoreRefusal)] = [
            ("another repository id", ["--repository-id", "1002"], .repositoryID),
            ("the owner's id as the repository's", ["--repository-id", "2002"], .repositoryID),
            ("another owner id", ["--owner-id", "2003"], .ownerID),
            ("another branch", ["--ref", "refs/heads/other"], .ref),
            ("a tag", ["--ref", "refs/tags/v1"], .ref),
            ("a pull request's merge ref", ["--ref", "refs/pull/7/merge"], .ref),
            ("another branch, the workflow still named at main", ["--ref", "refs/heads/other", "--signer-uri", Self.workflow], .ref),
            ("the workflow at another branch", ["--signer-uri", Self.repository + "/.github/workflows/ci.yml@refs/heads/other"], .workflow),
            ("the workflow at a commit", ["--signer-uri", Self.repository + "/.github/workflows/ci.yml@0123456789abcdef0123456789abcdef01234567"], .workflow),
            ("another workflow file", ["--workflow", "other.yml"], .workflow),
            ("a workflow file whose name only begins alike", ["--workflow", "ci.yml.yml"], .workflow),
            ("started from another workflow file", ["--build-config-uri", Self.repository + "/.github/workflows/other.yml@refs/heads/main"], .workflow),
            ("signed by a reusable workflow of another repository",
             ["--signer-uri", "https://github.com/example-owner/other-repo/.github/workflows/ci.yml@refs/heads/main",
              "--build-config-uri", Self.workflow, "--san", Self.workflow], .workflow),
            ("a pull request", ["--trigger", "pull_request"], .trigger),
            ("a pull request from a fork, run in the base", ["--trigger", "pull_request_target"], .trigger),
            ("started by hand", ["--trigger", "workflow_dispatch"], .trigger),
            ("a schedule", ["--trigger", "schedule"], .trigger),
            ("a self-hosted runner", ["--runner", "self-hosted"], .runnerEnvironment),
            ("another token issuer", ["--issuer", "https://token.actions.example.net"], .issuer),
            ("an issuer that only begins alike", ["--issuer", "https://token.actions.githubusercontent.com.example.net"], .issuer),
            ("a name other than the workflow", ["--san", Self.repository + "/.github/workflows/other.yml@refs/heads/main"], .subjectAlternativeName),
            ("a second name beside the workflow", ["--extra-san", "https://github.com/example-owner/other-repo/.github/workflows/ci.yml@refs/heads/main"], .subjectAlternativeName),
            ("a name that is not critical", ["--san-not-critical"], .subjectAlternativeName),
            ("a repository elsewhere", ["--repo-uri", "https://gitlab.example.net/example-owner/example-repo"], .sourceRepository),
            ("a repository URI with more to it", ["--repo-uri", Self.repository + "/extra"], .sourceRepository),
        ]
        for (name, knobs, expected) in cases {
            XCTAssertEqual(try refusal(knobs), expected, name)
        }
    }

    /// The numbers pin, not the names: the same names with other numbers were refused above, and
    /// other names with the pinned numbers (a renamed repository) are believed.
    func testARenamedRepositoryWithThePinnedNumbersIsBelieved() throws {
        XCTAssertNil(try refusal(["--repo-uri", "https://github.com/renamed-owner/renamed-repo"]))
    }

    func testAMissingDoubledOrMisshapenIdentityValueIsRefused() throws {
        for number in [8, 9, 11, 12, 13, 14, 15, 17, 18, 20] {
            XCTAssertEqual(try refusal(["--omit", String(number)]), .identityMissing, "without .\(number)")
        }
        // The values this check does not read may be absent.
        XCTAssertNil(try refusal(["--omit", "10", "--omit", "16", "--omit", "19", "--omit", "21", "--omit", "22"]))
        // Stated twice, the certificate is not read at all (which of the two would count?).
        XCTAssertEqual(try refusal(["--duplicate", "15"]), .certificateMalformed)
        XCTAssertEqual(try refusal(["--duplicate", "22"]), .certificateMalformed)
        // Bare text where a UTF8String belongs is not a value.
        XCTAssertEqual(try refusal(["--unwrapped", "15"]), .identityMissing)
        XCTAssertEqual(try refusal(["--unwrapped", "20"]), .identityMissing)
        // A commit that is not one: a name, capitals, a short or an over-long run of digits.
        XCTAssertEqual(try refusal(["--commit", "main"]), .identityMissing)
        XCTAssertEqual(try refusal(["--commit", String(repeating: "AB", count: 20)]), .identityMissing)
        XCTAssertEqual(try refusal(["--commit", "0123abc"]), .identityMissing)
        XCTAssertEqual(try refusal(["--commit", String(repeating: "ab", count: 21)]), .identityMissing)
        XCTAssertNil(try refusal(["--commit", String(repeating: "ab", count: 32)]), "a SHA-256 repository's commit")
        // A value that is empty, has a space or a byte beyond ASCII in it, or is longer than any
        // real one is no value: said so, rather than left to fail some comparison further on.
        XCTAssertEqual(try refusal(["--trigger", ""]), .identityMissing)
        XCTAssertEqual(try refusal(["--runner", "self hosted"]), .identityMissing)
        XCTAssertEqual(try refusal(["--runner", "self-hosted\n"]), .identityMissing)
        XCTAssertEqual(try refusal(["--runner", "self-hostéd"]), .identityMissing)
        XCTAssertEqual(try refusal(["--runner", String(repeating: "x", count: 513)]), .identityMissing)
        XCTAssertEqual(try refusal(["--runner", String(repeating: "x", count: 512)]), .runnerEnvironment)
    }

    func testEachWrongStatementAboutTheFileIsRefused() throws {
        let other = StrictHex.encode(SHA256.digest(Array("another file".utf8)))
        let cases: [(String, [String], SigstoreRefusal)] = [
            ("the digest of another file", ["--subject-digest", other], .subjectDigest),
            ("another predicate", ["--predicate-type", "https://slsa.dev/provenance/v0.2"], .predicateType),
            ("a predicate that is not provenance", ["--predicate-type", "https://spdx.dev/Document/v2.3"], .predicateType),
            ("another statement type", ["--statement-type", "https://in-toto.io/Statement/v0.1"], .statementType),
            ("another payload type", ["--payload-type", "application/vnd.dsse+json"], .payloadType),
            ("another bundle format", ["--media-type", "application/vnd.dev.sigstore.bundle+json;version=0.2"], .mediaType),
            ("a subject name with a line break", ["--subject-name", "a.zip\nb.zip"], .statementMalformed),
            ("a subject name too long to be a file's", ["--subject-name", String(repeating: "n", count: 256)], .statementMalformed),
        ]
        for (name, knobs, expected) in cases {
            XCTAssertEqual(try refusal(knobs), expected, name)
        }
    }

    func testEachBrokenLinkOfTheSigningIsRefused() throws {
        let cases: [(String, [String], SigstoreRefusal)] = [
            ("the envelope signed by another key", ["--sign-with-other-key"], .envelopeSignature),
            ("the log's record of another envelope", ["--body-for-other-envelope"], .logEntryMismatch),
            ("a certificate from an authority outside the trust", ["--issuer-dir", try shared().generator.directory.appendingPathComponent("other").path], .chainSignature),
            ("a certificate that is itself an authority", ["--leaf-is-ca"], .certificateUsage),
            ("a certificate for server authentication", ["--leaf-usage", "1.3.6.1.5.5.7.3.1"], .certificateUsage),
        ]
        for (name, knobs, expected) in cases {
            XCTAssertEqual(try refusal(knobs), expected, name)
        }
    }

    // MARK: Time

    func testTheCertificateMustBeValidAtTheLogsTime() throws {
        let time = Self.time
        let cases: [(String, [String], SigstoreRefusal?)] = [
            ("issued a second after", ["--leaf-not-before", String(time + 1)], .certificateNotValidAtLogTime),
            ("expired a second before", ["--leaf-not-before", String(time - 600), "--leaf-not-after", String(time - 1)], .certificateNotValidAtLogTime),
            ("long expired", ["--leaf-not-before", String(time - 90_000), "--leaf-not-after", String(time - 86_400)], .certificateNotValidAtLogTime),
            ("issued that very second", ["--leaf-not-before", String(time)], nil),
            ("expiring that very second", ["--leaf-not-before", String(time - 600), "--leaf-not-after", String(time)], nil),
        ]
        for (name, knobs, expected) in cases {
            XCTAssertEqual(try refusal(knobs), expected, name)
        }
    }

    func testTheAuthorityMustBeValidAtTheLogsTime() throws {
        let shared = try shared()
        let generator = shared.generator
        // An intermediate that expired a second before the signing; one not yet valid; a
        // root that expired while its intermediate had not.
        let variants: [(String, [String])] = [
            ("expired-intermediate", ["--intermediate-not-after", String(Self.time - 1)]),
            ("young-intermediate", ["--intermediate-not-before", String(Self.time + 1)]),
            ("expired-root", ["--not-after", String(Self.time - 1), "--intermediate-not-after", String(Self.until)]),
        ]
        for (name, options) in variants {
            let file = try generator.initialize(name, ["--not-before", String(Self.from), "--not-after", String(Self.until),
                                                       "--valid-from", String(Self.from)] + options)
            let trust = try XCTUnwrap(SigstoreTrust(json: file), name)
            let bundle = try generator.sign(shared.artifact.path, under: name, ["--integrated-time", String(Self.time)])
            XCTAssertEqual(try verify(bundle, trust: trust), .failure(.authorityNotValidAtLogTime), name)
        }
    }

    /// The trust's own spans (when the authority issued, when the log key signed) hold whatever
    /// the certificates' dates say.
    func testTheTrustsOwnSpansAreHeld() throws {
        let shared = try shared()
        let good = try bundle()
        func trust(authorityFrom: Int64? = nil, authorityUntil: Int64? = nil, logFrom: Int64? = nil, logUntil: Int64? = nil) throws -> SigstoreTrust {
            try XCTUnwrap(SigstoreTrust(
                authorities: shared.trust.authorities.map(\.der),
                authoritiesValidFrom: authorityFrom ?? shared.trust.authoritiesValidFrom, authoritiesValidUntil: authorityUntil,
                logKey: shared.trust.logKey, logID: shared.trust.logID,
                logValidFrom: logFrom ?? shared.trust.logValidFrom, logValidUntil: logUntil,
                repositoryID: shared.trust.repositoryID, ownerID: shared.trust.ownerID))
        }
        let time = Self.time
        XCTAssertEqual(try verify(good, trust: try trust(authorityFrom: time + 1)), .failure(.authorityNotValidAtLogTime))
        XCTAssertEqual(try verify(good, trust: try trust(authorityUntil: time - 1)), .failure(.authorityNotValidAtLogTime))
        XCTAssertEqual(try verify(good, trust: try trust(logFrom: time + 1)), .failure(.logKeyValidity))
        XCTAssertEqual(try verify(good, trust: try trust(logUntil: time - 1)), .failure(.logKeyValidity))
        // The ends of a span are in it.
        XCTAssertNoThrow(try verify(good, trust: try trust(authorityFrom: time, authorityUntil: time, logFrom: time, logUntil: time)).get())
    }
}
