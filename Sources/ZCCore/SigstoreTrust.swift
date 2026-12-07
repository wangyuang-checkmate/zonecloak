import Foundation

// Whom the update check believes (0.4.0).
//
// A release zip is installed without a password when it comes with proof that this repository's
// release workflow built it. The proof rests on three things nobody on the download path can
// make up, and this value holds them:
// - the certificate authority whose certificates say "GitHub vouched for this workflow run"
//   (Sigstore's Fulcio: its intermediate and its root);
// - the transparency log whose signature says when the signing was recorded (Sigstore's Rekor:
//   its public key, and the key's digest, by which a record names its log);
// - which repository it must be: the numeric ids of the repository and of its owner. Ids, not
//   names: a repository deleted and created again under the same name, by whoever holds the name
//   then, has the same name and another id.
//
// `production` is built in and is what the helper uses. A trust can also be read from a JSON
// file: the end-to-end test on CI makes a throw-away authority and log with `ci/mkattest.py` and
// has the helper read that instead. A file that can replace the built-in trust is the key to
// installing anything as root, so the helper reads it only from a place that takes root to write
// (that rule is the helper's; this file only defines the format).
//
// The format of that file, with nothing else allowed in it (an unknown member is a refusal: it is
// our own format, and a member this version does not know belongs to another version):
//
//     {
//       "format": "zonecloak-sigstore-trust-1",
//       "certificateAuthority": {
//         "certificates": ["<base64 of DER>", "..."],  issuer of the signing certificates first,
//                                                      each signed by the next, the root last
//         "validFrom": 1700000000,                     seconds since 1970; signings recorded before
//         "validUntil": 1900000000                     or after are not believed; "validUntil" may
//       },                                             be left out (still in use)
//       "transparencyLog": {
//         "publicKey": "<base64 of the SubjectPublicKeyInfo, DER>",   ECDSA P-256
//         "logID": "<base64 of the SHA-256 of publicKey>",
//         "validFrom": 1700000000                      as above; "validUntil" may be left out
//       },
//       "identity": { "repositoryID": "123", "ownerID": "456" }       decimal, as strings
//     }
//
// Rotation: when Sigstore replaces its authority or its log, bundles signed under the new ones are
// refused by this version (fail closed) and a release with the new constants has to reach the Mac
// the manual way. The release workflow checks each new release's bundle against the built-in
// trust before the update channel announces it, so this shows on CI, not on a user's Mac.

public struct SigstoreTrust: Equatable, Sendable {
    /// The authority's certificates: the issuer of signing certificates first, the root last.
    /// Empty in a trust that could not be built, which refuses everything.
    public let authorities: [X509Certificate]
    /// The span of log times in which this authority issued: a signing recorded outside it is not
    /// believed, whatever the certificates' own dates say.
    public let authoritiesValidFrom: Int64
    public let authoritiesValidUntil: Int64?
    /// The log's key (SubjectPublicKeyInfo, P-256), its digest, and the span it signed in.
    public let logKey: [UInt8]
    public let logID: [UInt8]
    public let logValidFrom: Int64
    public let logValidUntil: Int64?
    /// The repository and its owner, as GitHub numbers them.
    public let repositoryID: String
    public let ownerID: String

    /// Whether this trust can accept anything at all.
    public var isUsable: Bool { !authorities.isEmpty }

    /// The largest trust file read.
    public static let maxFileBytes = 32 * 1024
    public static let fileFormat = "zonecloak-sigstore-trust-1"

    /// A trust from its parts, or `nil` when they do not make one. Everything about the parts that
    /// can be judged without a signature check is judged here, once:
    /// - one to four authority certificates, each a CA (basic constraints say so, key usage allows
    ///   signing certificates, a stated path length leaves room for the certificates below it),
    ///   with no critical extension this code does not read;
    /// - their names chain: each one's issuer is the next one's subject, and the last is its own;
    /// - each is signed with the hash that goes with its issuer's curve;
    /// - the log key is on P-256 and `logID` is its SHA-256;
    /// - the ids are decimal numbers.
    /// The signatures between the authority certificates need the platform's signature check and
    /// are checked at every verification.
    public init?(authorities: [[UInt8]], authoritiesValidFrom: Int64, authoritiesValidUntil: Int64?,
                 logKey: [UInt8], logID: [UInt8], logValidFrom: Int64, logValidUntil: Int64?,
                 repositoryID: String, ownerID: String) {
        guard authorities.count >= 1, authorities.count <= 4 else { return nil }
        var chain: [X509Certificate] = []
        for der in authorities {
            guard let certificate = X509Certificate(der: der) else { return nil }
            chain.append(certificate)
        }
        for (index, certificate) in chain.enumerated() {
            guard let constraints = certificate.basicConstraints, constraints.isCA,
                  constraints.pathLength.map({ $0 >= index }) ?? true,
                  certificate.allowsCertificateSigning, certificate.understandsCriticalExtensions else { return nil }
            let issuer = index + 1 < chain.count ? chain[index + 1] : certificate
            guard certificate.issuer == issuer.subject, certificate.signatureHash == issuer.curve.hash else { return nil }
        }
        guard authoritiesValidFrom <= authoritiesValidUntil ?? Int64.max, logValidFrom <= logValidUntil ?? Int64.max,
              ECCurve(spki: logKey) == .p256, logID == SHA256.digest(logKey),
              Self.isID(repositoryID), Self.isID(ownerID) else { return nil }
        self.authorities = chain
        self.authoritiesValidFrom = authoritiesValidFrom
        self.authoritiesValidUntil = authoritiesValidUntil
        self.logKey = logKey
        self.logID = logID
        self.logValidFrom = logValidFrom
        self.logValidUntil = logValidUntil
        self.repositoryID = repositoryID
        self.ownerID = ownerID
    }

    /// A trust from the bytes of a trust file (the format is at the top of this file), or `nil`
    /// for anything that is not exactly one.
    public init?(json: Data) {
        guard json.count <= Self.maxFileBytes, let root = StrictJSON.parse(Array(json)),
              Self.hasOnly(root, ["format", "certificateAuthority", "transparencyLog", "identity"]),
              let format = root["format"]?.string, StrictJSON.same(format, Self.fileFormat),
              let authority = root["certificateAuthority"], Self.hasOnly(authority, ["certificates", "validFrom", "validUntil"]),
              let certificates = authority["certificates"]?.array, certificates.count <= 4,
              let authorityFrom = authority["validFrom"]?.wholeNumber,
              let log = root["transparencyLog"], Self.hasOnly(log, ["publicKey", "logID", "validFrom", "validUntil"]),
              let keyText = log["publicKey"]?.string, let key = StrictBase64.decode(keyText),
              let idText = log["logID"]?.string, let logID = StrictBase64.decode(idText),
              let logFrom = log["validFrom"]?.wholeNumber,
              let identity = root["identity"], Self.hasOnly(identity, ["repositoryID", "ownerID"]),
              let repositoryID = identity["repositoryID"]?.string, let ownerID = identity["ownerID"]?.string else { return nil }
        var chain: [[UInt8]] = []
        for item in certificates {
            guard let text = item.string, let der = StrictBase64.decode(text) else { return nil }
            chain.append(der)
        }
        // "validUntil" may be absent; present, it has to be a number.
        var authorityUntil: Int64?
        if let value = authority["validUntil"] {
            guard let number = value.wholeNumber else { return nil }
            authorityUntil = number
        }
        var logUntil: Int64?
        if let value = log["validUntil"] {
            guard let number = value.wholeNumber else { return nil }
            logUntil = number
        }
        self.init(authorities: chain, authoritiesValidFrom: authorityFrom, authoritiesValidUntil: authorityUntil,
                  logKey: key, logID: logID, logValidFrom: logFrom, logValidUntil: logUntil,
                  repositoryID: repositoryID, ownerID: ownerID)
    }

    /// Whether `value` is an object with no member besides these.
    private static func hasOnly(_ value: StrictJSON, _ keys: [String]) -> Bool {
        guard let members = value.members else { return false }
        return members.allSatisfy { member in keys.contains { StrictJSON.same($0, member.key) } }
    }

    /// A GitHub id: decimal digits, no leading zero, at most 20 of them.
    static func isID(_ text: String) -> Bool {
        let digits = Array(text.utf8)
        return !digits.isEmpty && digits.count <= 20 && digits[0] != UInt8(ascii: "0")
            && digits.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    /// The trust that refuses everything: what `production` would be if its constants did not
    /// parse. The root helper must not be able to crash on a constant, and must not install on one.
    private init() {
        authorities = []
        authoritiesValidFrom = 0
        authoritiesValidUntil = nil
        logKey = []
        logID = []
        logValidFrom = 0
        logValidUntil = nil
        repositoryID = ""
        ownerID = ""
    }

    // MARK: - The built-in trust

    /// Sigstore's public instance and this project's repository.
    ///
    /// The certificates and the key are those of Sigstore's published trusted root
    /// (`trusted_root.json` of the public-good instance): the Fulcio authority in use since
    /// 2022-04-13 (intermediate and root, both P-384, both valid until 2031-10-05) and the Rekor
    /// log `rekor.sigstore.dev` (P-256, in use since 2021-01-12). The retired first Fulcio
    /// authority and the newer Ed25519 log are left out: nothing GitHub signs today uses them, and
    /// what is not here cannot be used against the check.
    public static let production: SigstoreTrust = {
        guard let intermediate = StrictBase64.decode(fulcioIntermediate), let root = StrictBase64.decode(fulcioRoot),
              let key = StrictBase64.decode(rekorKey),
              let trust = SigstoreTrust(authorities: [intermediate, root],
                                        authoritiesValidFrom: 1_649_880_375, authoritiesValidUntil: nil,
                                        logKey: key, logID: SHA256.digest(key),
                                        logValidFrom: 1_610_452_407, logValidUntil: nil,
                                        repositoryID: "1475382056", ownerID: "338708478") else { return SigstoreTrust() }
        return trust
    }()

    /// What `logID` of `production` must come out as: the id the log's records carry, in base64.
    /// A test holds the constants above to it.
    static let productionLogID = "wNI9atQGlz+VWfO6LRygH4QUfY/8W4RFwiT5i5WRgB0="

    private static let fulcioIntermediate =
        "MIICGjCCAaGgAwIBAgIUALnViVfnU0brJasmRkHrn/UnfaQwCgYIKoZIzj0EAwMwKjEVMBMGA1UEChMMc2lnc3RvcmUuZGV2MREw" +
        "DwYDVQQDEwhzaWdzdG9yZTAeFw0yMjA0MTMyMDA2MTVaFw0zMTEwMDUxMzU2NThaMDcxFTATBgNVBAoTDHNpZ3N0b3JlLmRldjEe" +
        "MBwGA1UEAxMVc2lnc3RvcmUtaW50ZXJtZWRpYXRlMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE8RVS/ysH+NOvuDZyPIZtilgUF9Nl" +
        "arYpAd9HP1vBBH1U5CV77LSS7s0ZiH4nE7Hv7ptS6LvvR/STk798LVgMzLlJ4HeIfF3tHSaexLcYpSASr1kS0N/RgBJz/9jWCiXn" +
        "o3sweTAOBgNVHQ8BAf8EBAMCAQYwEwYDVR0lBAwwCgYIKwYBBQUHAwMwEgYDVR0TAQH/BAgwBgEB/wIBADAdBgNVHQ4EFgQU39Pp" +
        "z1YkEZb5qNjpKFWixi4YZD8wHwYDVR0jBBgwFoAUWMAeX5FFpWapesyQoZMi0CrFxfowCgYIKoZIzj0EAwMDZwAwZAIwPCsQK4DY" +
        "iZYDPIaDi5HFKnfxXx6ASSVmERfsynYBiX2X6SJRnZU84/9DZdnFvvxmAjBOt6QpBlc4J/0DxvkTCqpclvziL6BCCPnjdlIB3Pu3" +
        "BxsPmygUY7Ii2zbdCdliiow="
    private static let fulcioRoot =
        "MIIB9zCCAXygAwIBAgIUALZNAPFdxHPwjeDloDwyYChAO/4wCgYIKoZIzj0EAwMwKjEVMBMGA1UEChMMc2lnc3RvcmUuZGV2MREw" +
        "DwYDVQQDEwhzaWdzdG9yZTAeFw0yMTEwMDcxMzU2NTlaFw0zMTEwMDUxMzU2NThaMCoxFTATBgNVBAoTDHNpZ3N0b3JlLmRldjER" +
        "MA8GA1UEAxMIc2lnc3RvcmUwdjAQBgcqhkjOPQIBBgUrgQQAIgNiAAT7XeFT4rb3PQGwS4IajtLk3/OlnpgangaBclYpsYBr5i+4" +
        "ynB07ceb3LP0OIOZdxexX69c5iVuyJRQ+Hz05yi+UF3uBWAlHpiS5sh0+H2GHE7SXrk1EC5m1Tr19L9gg92jYzBhMA4GA1UdDwEB" +
        "/wQEAwIBBjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBRYwB5fkUWlZql6zJChkyLQKsXF+jAfBgNVHSMEGDAWgBRYwB5fkUWl" +
        "Zql6zJChkyLQKsXF+jAKBggqhkjOPQQDAwNpADBmAjEAj1nHeXZp+13NWBNa+EDsDP8G1WWg1tCMWP/WHPqpaVo0jhsweNFZgSs0" +
        "eE7wYI4qAjEA2WB9ot98sIkoF3vZYdd3/VtWB5b9TNMea7Ix/stJ5TfcLLeABLE4BNJOsQ4vnBHJ"
    private static let rekorKey =
        "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE2G2Y+2tabdTV5BcGiBIx0a9fAFwrkBbmLSGtks4L3qX6yYY0zufBnhC8Ur/iy55G" +
        "hWP/9A/bY2LhC30M9+RYtw=="
}
