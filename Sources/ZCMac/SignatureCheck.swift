import CryptoKit
import Foundation
import ZCCore

/// The one primitive the portable Sigstore verifier asks of the platform (`SignatureChecking`):
/// an ECDSA signature by a P-256 or P-384 key over a message, hashed with the hash the CALLER
/// names. The curve is the one the key's own SubjectPublicKeyInfo names (`ECCurve(spki:)`, the
/// portable DER reader): the matching CryptoKit key type is the only one tried, and a key of any
/// other kind is refused. The message is hashed here and the DIGEST is verified, so that the hash
/// is the named one whatever the curve. Anything CryptoKit refuses (a point off the curve, a
/// signature of the wrong form) is `false`; nothing throws out of here.
///
/// ZCCore has a `SHA256` of its own: here it is always `CryptoKit.SHA256`.
public struct CryptoKitSignatureChecker: SignatureChecking {
    public init() {}

    public func verifyECDSA(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool {
        guard let curve = ECCurve(spki: spki) else { return false }
        do {
            switch curve {
            case .p256:
                let key = try P256.Signing.PublicKey(derRepresentation: spki)
                let signature = try P256.Signing.ECDSASignature(derRepresentation: signatureDER)
                switch hash {
                case .sha256: return key.isValidSignature(signature, for: CryptoKit.SHA256.hash(data: message))
                case .sha384: return key.isValidSignature(signature, for: CryptoKit.SHA384.hash(data: message))
                }
            case .p384:
                let key = try P384.Signing.PublicKey(derRepresentation: spki)
                let signature = try P384.Signing.ECDSASignature(derRepresentation: signatureDER)
                switch hash {
                case .sha256: return key.isValidSignature(signature, for: CryptoKit.SHA256.hash(data: message))
                case .sha384: return key.isValidSignature(signature, for: CryptoKit.SHA384.hash(data: message))
                }
            }
        } catch {
            return false
        }
    }
}
