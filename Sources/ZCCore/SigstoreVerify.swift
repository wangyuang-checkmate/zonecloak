import Foundation

// Was this zip built by this repository's release workflow? (0.4.0)
//
// From 0.4.0 the root helper installs an update without asking for a password. What stands in for
// the password is this check. The release workflow has GitHub attest every zip it builds: the
// run asks Sigstore's certificate authority for a ten-minute certificate that says which workflow
// of which repository is running, signs a statement "the file with this SHA-256 came out of this
// run" with the certificate's key, and has the signing recorded in a public log. The bundle that
// holds all of that is downloaded with the zip. Nobody holds a long-lived signing key; there is
// none to steal and none for this project to guard.
//
// `SigstoreVerifier.verify` answers for one bundle and one digest, offline, from the bundle, the
// built-in trust (SigstoreTrust.swift) and one borrowed primitive: an ECDSA signature check. The
// steps, in the order they run; the first that fails names the refusal:
//
//  1. The bundle is read strictly (SigstoreBundle.swift), and so is the certificate (DER.swift).
//  2. The log. The entry names the pinned log, and the log's signature (the "signed entry
//     timestamp") holds over the entry's record, index and time. From here on the time is known:
//     `integratedTime`, as the log signed it. The clock of this Mac is never asked: the
//     certificate lived ten minutes and is long expired when an update is installed, and a check
//     that depended on the local clock could be steered by whoever sets the clock.
//  3. The chain. At that time the certificate was valid, as was every certificate of the
//     authority; the certificate is signed by the authority's issuing certificate, each authority
//     certificate by the next, the root by itself; the certificate is for code signing and is not
//     itself a CA.
//  4. The envelope. The signature in the DSSE envelope holds over the payload and its type, with
//     the certificate's key.
//  5. The record is about this envelope: it carries the payload's digest, this signature and
//     this certificate. Without this a valid record of some other signing could lend its time.
//  6. The statement. An in-toto statement of SLSA provenance that names the SHA-256 the caller
//     computed over the zip. Only the digest binds; the file name in the statement is handed back
//     for the caller to compare with what it expected.
//  7. Who it was. From the certificate, as the authority wrote it from GitHub's token: the
//     pinned repository and owner (by number), the workflow `ci.yml` on `refs/heads/main`,
//     started by a push, on a runner GitHub hosts. A fork, another branch, a pull request, a tag,
//     a manually started run, another workflow file, a self-hosted runner: each is a refusal.
//
// What this does not do, and why that is enough here: it does not check the inclusion proof (the
// log's signed promise is what steps 2 and 5 rest on, as an offline verifier's must), nor the
// certificate-transparency timestamp inside the certificate (a second witness of issuance, not
// of who signed what). A refusal is final for the bundle; nothing is retried in a weaker way.

// MARK: - The borrowed primitive

/// The hash an ECDSA signature is made with.
public enum SigstoreHash: String, CaseIterable, Sendable {
    case sha256
    case sha384
}

/// The one cryptographic operation the check needs and ZCCore does not have. macOS answers with
/// CryptoKit; the tests on Linux with the `openssl` command line.
///
/// What an implementation is given, always: `spki` is a SubjectPublicKeyInfo in DER for an
/// uncompressed point on P-256 or P-384 (`ECCurve(spki:)` says which); `signatureDER` is an ECDSA
/// signature in DER, already checked to be two positive integers of the curve's size; `hash` is
/// SHA-256 with a P-256 key and SHA-384 with a P-384 key, never otherwise. `message` is the
/// message itself: the implementation hashes it. It answers true only when the signature holds;
/// a key it cannot load, a pairing it was never promised, or any error is false.
public protocol SignatureChecking {
    func verifyECDSA(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool
}

// MARK: - The answer

/// What a bundle proved about the zip.
public struct SigstoreProvenance: Equatable, Sendable {
    /// The name the statement gives the file with the caller's digest. Not what binds: the caller
    /// compares it with the name it expected. At most 255 bytes, no control characters.
    public let subjectName: String
    /// The commit the workflow ran at, in hexadecimal (40 digits, or 64 in a SHA-256 repository).
    public let commit: String
    /// When the log recorded the signing, in seconds since 1970, as the log signed it.
    public let integratedTime: Int64
    /// The repository's number: the pinned one.
    public let repositoryID: String
}

/// Why a bundle was not believed: the first check that failed. A closed set of names for the
/// helper's log and for tests; none carries any text from the bundle, so a refusal can be logged
/// and shown as it is.
public enum SigstoreRefusal: String, Error, CaseIterable, Sendable {
    // What the caller handed in.
    /// The digest is not 32 bytes.
    case artifactDigest
    /// The trust could not be built, or its own certificates do not sign one another.
    case trustUnusable

    // The bundle as a document.
    case bundleTooLarge
    /// Not strict JSON, a member missing or of the wrong type, not strict base64, a part over its cap.
    case bundleMalformed
    case mediaType
    /// A shape this check does not read: a plain message signature, a bare public key or a
    /// certificate chain in place of one certificate, more or fewer than one signature.
    case unsupportedContent
    /// Not exactly one log entry.
    case logEntryCount
    /// The log entry is not of kind `dsse`, version 0.0.1.
    case logEntryKind
    /// The log entry has no signed entry timestamp (only an inclusion proof, or a timestamp
    /// authority's answer elsewhere in the bundle).
    case noSignedEntryTimestamp
    /// The envelope does not say its payload is an in-toto statement.
    case payloadType
    case certificateMalformed

    // The log.
    /// The entry is from another log than the pinned one.
    case logID
    /// The entry's time is outside the span the pinned log key signed in.
    case logKeyValidity
    /// The log's signature does not hold over the record, index, log and time.
    case signedEntryTimestamp

    // The chain, at the log's time.
    case authorityNotValidAtLogTime
    case certificateNotValidAtLogTime
    /// The certificate is a CA, is not for code signing, may not sign, has a key that is not
    /// P-256, or has a critical extension this check does not read.
    case certificateUsage
    /// The certificate does not name the authority's issuing certificate as its issuer.
    case chainIssuer
    /// The certificate is not signed by the authority's issuing certificate.
    case chainSignature

    // The envelope and its record.
    case envelopeSignature
    case logEntryBodyMalformed
    /// The log's record is of another payload, another signature or another certificate.
    case logEntryMismatch

    // The statement.
    case statementMalformed
    case statementType
    case predicateType
    /// No subject of the statement has the caller's digest.
    case subjectDigest

    // Who it was.
    /// A value the identity is read from is missing from the certificate or not in its form.
    case identityMissing
    case issuer
    case sourceRepository
    case repositoryID
    case ownerID
    case ref
    /// Not `.github/workflows/ci.yml` of the source repository at the ref.
    case workflow
    /// The certificate's subject alternative name is not, critically, the one URI of the workflow.
    case subjectAlternativeName
    case runnerEnvironment
    case trigger
}

// MARK: - The check

public enum SigstoreVerifier {
    // What the statement and the identity must say. Constants, not part of the trust: a trust
    // read from a file can name another authority, log and repository, but cannot ask for less
    // than "the release workflow, on main, from a push, on GitHub's own runner".
    static let payloadType = "application/vnd.in-toto+json"
    static let statementType = "https://in-toto.io/Statement/v1"
    static let predicateType = "https://slsa.dev/provenance/v1"
    static let tokenIssuer = "https://token.actions.githubusercontent.com"
    static let repositoryPrefix = "https://github.com/"
    static let workflowPath = "/.github/workflows/ci.yml"
    static let ref = "refs/heads/main"
    static let runnerEnvironment = "github-hosted"
    static let trigger = "push"

    /// Fulcio's certificate extensions, 1.3.6.1.4.1.57264.1.N. Those from 8 on hold a DER
    /// UTF8String; the older 1 to 6 (raw text, the same facts) are not read.
    static func fulcioOID(_ number: Int) -> String { "1.3.6.1.4.1.57264.1.\(number)" }

    /// Whether `bundle` proves that the file with this SHA-256 was built by the release workflow
    /// of the repository `trust` pins.
    ///
    /// - Parameters:
    ///   - bundle: the bytes of the Sigstore bundle (the `.sigstore.json` beside the zip), as
    ///     downloaded. Untrusted.
    ///   - artifactSHA256: the 32-byte SHA-256 the caller computed over the zip it is about to
    ///     install, from the very bytes it will install.
    ///   - trust: `SigstoreTrust.production`, or on CI a trust read from a root-only file.
    ///   - crypto: the platform's ECDSA check.
    public static func verify(bundle: Data, artifactSHA256: [UInt8], trust: SigstoreTrust,
                              crypto: SignatureChecking) -> Result<SigstoreProvenance, SigstoreRefusal> {
        guard artifactSHA256.count == 32 else { return .failure(.artifactDigest) }
        guard trust.isUsable else { return .failure(.trustUnusable) }

        // 1. Reading.
        let parsed: SigstoreBundle
        switch SigstoreBundle.parse(bundle) {
        case .success(let value): parsed = value
        case .failure(let refusal): return .failure(refusal)
        }
        guard StrictJSON.same(parsed.payloadType, payloadType) else { return .failure(.payloadType) }
        guard let leaf = X509Certificate(der: parsed.certificate) else { return .failure(.certificateMalformed) }

        // 2. The log, and with it the time.
        let time = parsed.integratedTime
        guard parsed.logID == trust.logID else { return .failure(.logID) }
        guard trust.logValidFrom <= time, time <= trust.logValidUntil ?? Int64.max else { return .failure(.logKeyValidity) }
        guard DER.isECDSASignature(parsed.signedEntryTimestamp, curve: .p256),
              crypto.verifyECDSA(spki: trust.logKey, message: signedEntryMessage(parsed),
                                 signatureDER: parsed.signedEntryTimestamp, hash: .sha256) else {
            return .failure(.signedEntryTimestamp)
        }

        // 3. The chain at that time.
        if let refusal = chainRefusal(leaf: leaf, at: time, trust: trust, crypto: crypto) { return .failure(refusal) }

        // 4. The envelope.
        guard DER.isECDSASignature(parsed.signature, curve: leaf.curve),
              crypto.verifyECDSA(spki: leaf.publicKey, message: preAuthenticationEncoding(type: parsed.payloadType, payload: parsed.payload),
                                 signatureDER: parsed.signature, hash: leaf.curve.hash) else {
            return .failure(.envelopeSignature)
        }

        // 5. The record is of this envelope.
        if let refusal = recordRefusal(parsed) { return .failure(refusal) }

        // 6. The statement.
        let subjectName: String
        switch subject(ofStatement: parsed.payload, withDigest: artifactSHA256) {
        case .success(let name): subjectName = name
        case .failure(let refusal): return .failure(refusal)
        }

        // 7. Who it was.
        switch identity(of: leaf, trust: trust) {
        case .success(let commit):
            return .success(SigstoreProvenance(subjectName: subjectName, commit: commit, integratedTime: time,
                                               repositoryID: trust.repositoryID))
        case .failure(let refusal):
            return .failure(refusal)
        }
    }

    /// The 32 bytes of a SHA-256 written as 64 hexadecimal digits (as an update manifest and
    /// `shasum` write it), or `nil`.
    public static func digest(fromHex text: String) -> [UInt8]? {
        guard text.utf8.count == 64 else { return nil }
        return StrictHex.decode(text)
    }

    // MARK: Step 2

    /// What the log signs for an entry: the JSON object of the record (in base64), the time, the
    /// log's id (in hexadecimal) and the index, with the keys in order and no space anywhere.
    /// Built from the decoded values, so that there is one message for one entry however the
    /// bundle spelled its numbers.
    static func signedEntryMessage(_ bundle: SigstoreBundle) -> [UInt8] {
        Array(("{\"body\":\"" + StrictBase64.encode(bundle.canonicalizedBody) + "\",\"integratedTime\":" + String(bundle.integratedTime)
            + ",\"logID\":\"" + StrictHex.encode(bundle.logID) + "\",\"logIndex\":" + String(bundle.logIndex) + "}").utf8)
    }

    // MARK: Step 3

    private static func chainRefusal(leaf: X509Certificate, at time: Int64, trust: SigstoreTrust, crypto: SignatureChecking) -> SigstoreRefusal? {
        guard trust.authoritiesValidFrom <= time, time <= trust.authoritiesValidUntil ?? Int64.max,
              trust.authorities.allSatisfy({ $0.isValid(at: time) }) else { return .authorityNotValidAtLogTime }
        guard leaf.isValid(at: time) else { return .certificateNotValidAtLogTime }
        guard leaf.basicConstraints?.isCA != true, leaf.allowsDigitalSignature,
              leaf.extendedKeyUsage?.contains(X509Certificate.oidCodeSigning) == true,
              leaf.curve == .p256, leaf.understandsCriticalExtensions else { return .certificateUsage }
        guard let issuing = trust.authorities.first, leaf.issuer == issuing.subject else { return .chainIssuer }

        // The authority's own certificates: each signed by the next, the root by itself. Their
        // names and algorithms were matched when the trust was built.
        for (index, certificate) in trust.authorities.enumerated() {
            let issuer = index + 1 < trust.authorities.count ? trust.authorities[index + 1] : certificate
            guard signed(certificate, by: issuer, crypto: crypto) else { return .trustUnusable }
        }
        guard leaf.signatureHash == issuing.curve.hash, signed(leaf, by: issuing, crypto: crypto) else { return .chainSignature }
        return nil
    }

    private static func signed(_ certificate: X509Certificate, by issuer: X509Certificate, crypto: SignatureChecking) -> Bool {
        DER.isECDSASignature(certificate.signature, curve: issuer.curve)
            && crypto.verifyECDSA(spki: issuer.publicKey, message: certificate.signedBytes,
                                  signatureDER: certificate.signature, hash: certificate.signatureHash)
    }

    // MARK: Step 4

    /// DSSE's pre-authentication encoding: what the envelope's signature is over. The lengths are
    /// byte counts in decimal; the payload is the bytes, not their base64.
    static func preAuthenticationEncoding(type: String, payload: [UInt8]) -> [UInt8] {
        let typeBytes = Array(type.utf8)
        return Array("DSSEv1 \(typeBytes.count) ".utf8) + typeBytes + Array(" \(payload.count) ".utf8) + payload
    }

    // MARK: Step 5

    /// The log's record of a DSSE signing (kind `dsse`, version 0.0.1) names the payload by its
    /// SHA-256, and carries the signature and the certificate (as PEM, in base64). All three must
    /// be this envelope's. The certificate is compared as bytes, not as text.
    ///
    /// The record's `envelopeHash` is only checked for its form: it is the digest of the envelope
    /// as the signer happened to serialise it for the log, which the bundle does not carry.
    /// Nothing is lost by that: the signature covers the payload and its type, the type is held
    /// to a constant, and payload, signature and certificate are compared here.
    private static func recordRefusal(_ bundle: SigstoreBundle) -> SigstoreRefusal? {
        guard let record = StrictJSON.parse(bundle.canonicalizedBody, maxDepth: 8, maxValues: 64),
              let version = record["apiVersion"]?.string, let kind = record["kind"]?.string,
              StrictJSON.same(version, "0.0.1"), StrictJSON.same(kind, "dsse"),
              let spec = record["spec"],
              let payloadHash = sha256(spec["payloadHash"]), sha256(spec["envelopeHash"]) != nil,
              let signatures = spec["signatures"]?.array, signatures.count == 1,
              let signatureText = signatures[0]["signature"]?.string, let signature = StrictBase64.decode(signatureText),
              let verifierText = signatures[0]["verifier"]?.string, let verifier = StrictBase64.decode(verifierText),
              let certificate = PEM.certificate(verifier) else { return .logEntryBodyMalformed }
        guard payloadHash == SHA256.digest(bundle.payload), signature == bundle.signature,
              certificate == bundle.certificate else { return .logEntryMismatch }
        return nil
    }

    /// The digest in `{"algorithm":"sha256","value":"<64 hexadecimal digits>"}`.
    private static func sha256(_ value: StrictJSON?) -> [UInt8]? {
        guard let algorithm = value?["algorithm"]?.string, StrictJSON.same(algorithm, "sha256"),
              let hex = value?["value"]?.string else { return nil }
        return digest(fromHex: hex)
    }

    // MARK: Step 6

    /// The name of the statement's subject that has this SHA-256.
    private static func subject(ofStatement payload: [UInt8], withDigest digest: [UInt8]) -> Result<String, SigstoreRefusal> {
        guard let statement = StrictJSON.parse(payload), statement.members != nil,
              let type = statement["_type"]?.string, let predicate = statement["predicateType"]?.string,
              let subjects = statement["subject"]?.array, subjects.count <= 64 else { return .failure(.statementMalformed) }
        guard StrictJSON.same(type, statementType) else { return .failure(.statementType) }
        guard StrictJSON.same(predicate, predicateType) else { return .failure(.predicateType) }
        for subject in subjects {
            guard let digests = subject["digest"], digests.members != nil else { return .failure(.statementMalformed) }
            guard let hex = digests["sha256"]?.string, self.digest(fromHex: hex) == digest else { continue }
            guard let name = subject["name"]?.string, !name.isEmpty, name.utf8.count <= 255,
                  name.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return .failure(.statementMalformed) }
            return .success(name)
        }
        return .failure(.subjectDigest)
    }

    // MARK: Step 7

    /// Holds the certificate to the pinned identity and gives the commit it was built at.
    private static func identity(of leaf: X509Certificate, trust: SigstoreTrust) -> Result<String, SigstoreRefusal> {
        // Every value read, present exactly once (a certificate that states an extension twice
        // was not parsed at all) and in its form: a UTF8String of visible ASCII.
        func value(_ number: Int) -> [UInt8]? {
            guard let bytes = leaf.extensionValue(fulcioOID(number))?.value, let text = DER.utf8String(bytes),
                  !text.isEmpty, text.count <= 512, text.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return nil }
            return text
        }
        guard let issuer = value(8), let signer = value(9), let runner = value(11), let repository = value(12),
              let commit = value(13), let ref = value(14), let repositoryID = value(15), let ownerID = value(17),
              let buildConfig = value(18), let trigger = value(20),
              commit.count == 40 || commit.count == 64,
              commit.allSatisfy({ ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f")) })
        else { return .failure(.identityMissing) }

        guard issuer == Array(tokenIssuer.utf8) else { return .failure(.issuer) }
        guard isRepositoryURI(repository) else { return .failure(.sourceRepository) }
        // The numbers are what pins. The name in the URI is whatever the repository is called
        // today and is only held to its form.
        guard repositoryID == Array(trust.repositoryID.utf8) else { return .failure(.repositoryID) }
        guard ownerID == Array(trust.ownerID.utf8) else { return .failure(.ownerID) }
        guard ref == Array(Self.ref.utf8) else { return .failure(.ref) }
        // The workflow that asked for the certificate, and the one the run was started from (the
        // two differ when a workflow calls a reusable one): both the release workflow, at the ref.
        let workflow = repository + Array((workflowPath + "@" + Self.ref).utf8)
        guard signer == workflow, buildConfig == workflow else { return .failure(.workflow) }
        // The subject alternative name is what a generic verifier reads the identity from. It
        // says the same, is the only name, and is critical (the certificate has no subject).
        guard let names = leaf.subjectAlternativeNames, names.count == 1, names[0].tag == X509GeneralName.uriTag,
              names[0].value == workflow,
              leaf.extensionValue(X509Certificate.oidSubjectAlternativeName)?.critical == true else {
            return .failure(.subjectAlternativeName)
        }
        guard runner == Array(runnerEnvironment.utf8) else { return .failure(.runnerEnvironment) }
        guard trigger == Array(Self.trigger.utf8) else { return .failure(.trigger) }
        return .success(String(decoding: commit, as: UTF8.self))
    }

    /// `https://github.com/<owner>/<repository>`: the prefix and exactly two names of letters,
    /// digits, `-`, `_` and `.`. Nothing after, so that nothing appended to it can pass for the
    /// workflow path.
    static func isRepositoryURI(_ uri: [UInt8]) -> Bool {
        let prefix = Array(repositoryPrefix.utf8)
        guard uri.starts(with: prefix) else { return false }
        let names = uri.dropFirst(prefix.count).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        return names.count == 2 && names.allSatisfy { name in
            !name.isEmpty && name.count <= 100 && name.allSatisfy { byte in
                (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                    || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                    || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
            }
        }
    }
}
