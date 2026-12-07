import Foundation

// The Sigstore bundle that comes with a release zip, read strictly (0.4.0).
//
// GitHub's `actions/attest` writes one for every release zip: a JSON document (bundle format
// v0.3) with the signing certificate, the signed statement in a DSSE envelope, and the
// transparency log's record of it. The unprivileged agent downloads it next to the zip; the root
// helper reads it. Whoever can alter the download can write these bytes, so:
// - one shape only is read: one certificate, a DSSE envelope with one signature, one log entry of
//   kind `dsse` 0.0.1 with a signed entry timestamp. Other things a bundle may legitimately hold
//   (a plain message signature, a bare public key, a certificate chain, an entry with only an
//   inclusion proof, a timestamp authority's answer in place of the log's) are refused by name,
//   not half-supported;
// - every part has a size cap and every text field is strict base64 (StrictJSON.swift);
// - members this code does not use (the inclusion proof, for one) are skipped, not interpreted: a
//   field added to the format tomorrow does not stop updates, and what is not read cannot mislead.
//
// Nothing is verified here. This is the reading; SigstoreVerify.swift does the believing.

/// What a bundle holds, as bytes. Every field is as the sender wrote it and nothing more.
public struct SigstoreBundle: Equatable, Sendable {
    /// The signing certificate (the leaf), DER.
    public let certificate: [UInt8]
    /// The DSSE envelope: the type of the payload, the payload, and its one signature.
    public let payloadType: String
    public let payload: [UInt8]
    public let signature: [UInt8]
    /// The log entry: where it is in the log, which log, when it was entered, the log's signature
    /// over those and the record (the "signed entry timestamp"), and the record itself.
    public let logIndex: Int64
    public let logID: [UInt8]
    public let integratedTime: Int64
    public let signedEntryTimestamp: [UInt8]
    public let canonicalizedBody: [UInt8]

    /// The one bundle format read.
    public static let mediaType = "application/vnd.dev.sigstore.bundle.v0.3+json"
    /// The largest bundle read. The bundle of a release is about 11 KiB.
    public static let maxBytes = 64 * 1024
    static let maxCertificateBytes = 8 * 1024
    static let maxPayloadBytes = 32 * 1024
    static let maxBodyBytes = 16 * 1024
    /// An ECDSA signature on P-384 in DER is at most 104 bytes.
    static let maxSignatureBytes = 128

    public static func parse(_ data: Data) -> Result<SigstoreBundle, SigstoreRefusal> {
        guard data.count <= maxBytes else { return .failure(.bundleTooLarge) }
        guard let root = StrictJSON.parse(Array(data)), root.members != nil,
              let media = root["mediaType"]?.string else { return .failure(.bundleMalformed) }
        guard StrictJSON.same(media, mediaType) else { return .failure(.mediaType) }

        // What is signed: a DSSE envelope and nothing else.
        guard root["messageSignature"] == nil else { return .failure(.unsupportedContent) }
        guard let envelope = root["dsseEnvelope"], envelope.members != nil,
              let payloadType = envelope["payloadType"]?.string, payloadType.utf8.count <= 128,
              let payload = bytes(envelope["payload"], atMost: maxPayloadBytes),
              let signatures = envelope["signatures"]?.array else { return .failure(.bundleMalformed) }
        guard signatures.count == 1 else { return .failure(.unsupportedContent) }
        guard let signature = bytes(signatures[0]["sig"], atMost: maxSignatureBytes), !signature.isEmpty else {
            return .failure(.bundleMalformed)
        }

        // Who signed: one certificate.
        guard let material = root["verificationMaterial"], material.members != nil else { return .failure(.bundleMalformed) }
        guard material["publicKey"] == nil, material["x509CertificateChain"] == nil else { return .failure(.unsupportedContent) }
        guard let certificate = bytes(material["certificate"]?["rawBytes"], atMost: maxCertificateBytes), !certificate.isEmpty else {
            return .failure(.bundleMalformed)
        }

        // The log's record: exactly one, of the one kind, with the log's signature.
        guard let entries = material["tlogEntries"]?.array else { return .failure(.bundleMalformed) }
        guard entries.count == 1 else { return .failure(.logEntryCount) }
        let entry = entries[0]
        guard entry.members != nil, let kind = entry["kindVersion"]?["kind"]?.string,
              let version = entry["kindVersion"]?["version"]?.string else { return .failure(.bundleMalformed) }
        guard StrictJSON.same(kind, "dsse"), StrictJSON.same(version, "0.0.1") else { return .failure(.logEntryKind) }
        guard let promise = entry["inclusionPromise"]?["signedEntryTimestamp"] else { return .failure(.noSignedEntryTimestamp) }
        guard let timestamp = bytes(promise, atMost: maxSignatureBytes) else { return .failure(.bundleMalformed) }
        guard !timestamp.isEmpty else { return .failure(.noSignedEntryTimestamp) }
        guard let logIndex = entry["logIndex"]?.wholeNumber,
              let integratedTime = entry["integratedTime"]?.wholeNumber, integratedTime > 0,
              let logID = bytes(entry["logId"]?["keyId"], atMost: 32), logID.count == 32,
              let body = bytes(entry["canonicalizedBody"], atMost: maxBodyBytes), !body.isEmpty else {
            return .failure(.bundleMalformed)
        }

        return .success(SigstoreBundle(certificate: certificate, payloadType: payloadType, payload: payload, signature: signature,
                                       logIndex: logIndex, logID: logID, integratedTime: integratedTime,
                                       signedEntryTimestamp: timestamp, canonicalizedBody: body))
    }

    /// The bytes a base64 string member stands for, when it is one and they are within the cap.
    private static func bytes(_ value: StrictJSON?, atMost cap: Int) -> [UInt8]? {
        guard let text = value?.string, text.utf8.count <= (cap + 2) / 3 * 4,
              let bytes = StrictBase64.decode(text), bytes.count <= cap else { return nil }
        return bytes
    }
}
