import XCTest
@testable import ZCCore

// What the Sigstore tests share: the ECDSA check (the `openssl` command line stands in for
// CryptoKit), the real bundle of release 0.3.1, a way to alter one part of a bundle, and the
// generator `ci/mkattest.py` run into a temporary directory.

/// The one cryptographic primitive, answered by `openssl dgst -verify`. Answers are remembered:
/// a table of altered bundles asks the same question about the unaltered parts again and again.
final class OpenSSLSignatureCheck: SignatureChecking {
    static let path = "/usr/bin/openssl"
    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: path) }
    static let shared = OpenSSLSignatureCheck()

    private var answers: [[UInt8]: Bool] = [:]
    private let lock = NSLock()
    /// How many questions were asked in all, and what was asked last: tests hold the verifier to
    /// what the protocol promises an implementation.
    private(set) var asked: [(curve: ECCurve?, hash: SigstoreHash)] = []

    func verifyECDSA(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        asked.append((ECCurve(spki: spki), hash))
        let question = SHA256.digest(Array(hash.rawValue.utf8) + SHA256.digest(spki) + SHA256.digest(message) + SHA256.digest(signatureDER))
        if let known = answers[question] { return known }
        let answer = ask(spki: spki, message: message, signatureDER: signatureDER, hash: hash)
        answers[question] = answer
        return answer
    }

    private func ask(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("zc-sig-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let key = "-----BEGIN PUBLIC KEY-----\n" + StrictBase64.encode(spki) + "\n-----END PUBLIC KEY-----\n"
            try Data(key.utf8).write(to: work.appendingPathComponent("key.pem"))
            try Data(message).write(to: work.appendingPathComponent("message"))
            try Data(signatureDER).write(to: work.appendingPathComponent("signature"))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.path)
            process.arguments = ["dgst", "-" + hash.rawValue, "-verify", work.appendingPathComponent("key.pem").path,
                                 "-signature", work.appendingPathComponent("signature").path,
                                 work.appendingPathComponent("message").path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

/// A check that says yes to everything: for the rules that must hold whatever the signatures say,
/// and to show that a refusal did not come from a signature.
struct AgreeingSignatureCheck: SignatureChecking {
    func verifyECDSA(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool { true }
}

/// A check that says no to everything.
struct RefusingSignatureCheck: SignatureChecking {
    func verifyECDSA(spki: [UInt8], message: [UInt8], signatureDER: [UInt8], hash: SigstoreHash) -> Bool { false }
}

enum SigstoreFixture {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let repository = directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The bundle GitHub's attestation made for the x27 zip of release 0.3.1, as the API gave it.
    static func releaseBundle() throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("release-0.3.1.sigstore.json"))
    }

    /// What that bundle is about.
    static let releaseDigestHex = "9bd2549c6c6975b50dc63784c636fd961dfc840d6828cea58aced3b19b2c280d"
    static let releaseSubject = "ZoneCloak-0.3.1-x27.zip"
    static let releaseCommit = "308fe3e2a93f0572939174d4c0dffe830bf0a713"
    static let releaseTime: Int64 = 1_796_630_649

    static func releaseDigest() throws -> [UInt8] {
        try XCTUnwrap(SigstoreVerifier.digest(fromHex: releaseDigestHex))
    }

    /// A certificate as PEM text, in lines of this length.
    static func pem(_ der: [UInt8], lineLength: Int = 64) -> [UInt8] {
        var lines: [Substring] = []
        var rest = Substring(StrictBase64.encode(der))
        while !rest.isEmpty {
            lines.append(rest.prefix(lineLength))
            rest = rest.dropFirst(lineLength)
        }
        return Array(("-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n").utf8)
    }

    /// Sigstore's published trusted root, as fetched when the fixture was made.
    static func trustedRoot() throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("sigstore-trusted-root.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// A bundle as a tree that can be altered and written again. (Foundation's JSON here, on purpose:
/// what the tests write is read back by the strict reader under test.)
struct BundleEditor {
    var root: [String: Any]

    init(_ data: Data) throws {
        root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    var data: Data {
        // The tree came from JSON and holds nothing JSON cannot.
        (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data()
    }

    var material: [String: Any] {
        get { root["verificationMaterial"] as? [String: Any] ?? [:] }
        set { root["verificationMaterial"] = newValue }
    }

    var entries: [[String: Any]] {
        get { material["tlogEntries"] as? [[String: Any]] ?? [] }
        set { material["tlogEntries"] = newValue }
    }

    var entry: [String: Any] {
        get { entries.first ?? [:] }
        set { entries = [newValue] + entries.dropFirst() }
    }

    var envelope: [String: Any] {
        get { root["dsseEnvelope"] as? [String: Any] ?? [:] }
        set { root["dsseEnvelope"] = newValue }
    }

    var certificate: [UInt8] {
        get { StrictBase64.decode((material["certificate"] as? [String: Any])?["rawBytes"] as? String ?? "") ?? [] }
        set { material["certificate"] = ["rawBytes": StrictBase64.encode(newValue)] }
    }

    var payload: [UInt8] {
        get { StrictBase64.decode(envelope["payload"] as? String ?? "") ?? [] }
        set { envelope["payload"] = StrictBase64.encode(newValue) }
    }

    var signature: [UInt8] {
        get { StrictBase64.decode((envelope["signatures"] as? [[String: Any]])?.first?["sig"] as? String ?? "") ?? [] }
        set { envelope["signatures"] = [["sig": StrictBase64.encode(newValue)]] }
    }

    var signedEntryTimestamp: [UInt8] {
        get { StrictBase64.decode((entry["inclusionPromise"] as? [String: Any])?["signedEntryTimestamp"] as? String ?? "") ?? [] }
        set { entry["inclusionPromise"] = ["signedEntryTimestamp": StrictBase64.encode(newValue)] }
    }

    var body: [UInt8] {
        get { StrictBase64.decode(entry["canonicalizedBody"] as? String ?? "") ?? [] }
        set { entry["canonicalizedBody"] = StrictBase64.encode(newValue) }
    }

    /// This bundle with one change.
    func with(_ change: (inout BundleEditor) -> Void) -> Data {
        var copy = self
        change(&copy)
        return copy.data
    }
}

extension Array where Element == UInt8 {
    /// These bytes with one bit of the byte at `index` turned over.
    func flipped(at index: Int, bit: UInt8 = 0x01) -> [UInt8] {
        var copy = self
        copy[index] ^= bit
        return copy
    }

    /// Where `needle` first stands in these bytes.
    func firstIndex(of needle: [UInt8]) -> Int? {
        guard !needle.isEmpty, count >= needle.count else { return nil }
        return (0...(count - needle.count)).first { Array(self[$0..<$0 + needle.count]) == needle }
    }
}

/// `ci/mkattest.py`, run for a test: a throw-away authority and log in a temporary directory, and
/// bundles signed under them.
final class AttestationGenerator {
    let directory: URL
    private static let python = ["/usr/bin/python3", "/usr/local/bin/python3", "/opt/homebrew/bin/python3"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static var isAvailable: Bool { python != nil && OpenSSLSignatureCheck.isAvailable }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("zc-attest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Runs the generator and gives what it printed.
    @discardableResult
    func run(_ arguments: [String]) throws -> String {
        guard let python = Self.python else { throw Failure(description: "no python3") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [SigstoreFixture.repository.appendingPathComponent("ci/mkattest.py").path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["ZC_OPENSSL"] = OpenSSLSignatureCheck.path
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let printed = out.fileHandleForReading.readDataToEndOfFile()
        let complaint = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "mkattest \(arguments.first ?? "") failed: " + String(decoding: complaint, as: UTF8.self))
        }
        return String(decoding: printed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A new authority, log key and trust in the subdirectory `name`; gives the trust file's bytes.
    func initialize(_ name: String = "trust", _ options: [String] = []) throws -> Data {
        let path = directory.appendingPathComponent(name).path
        try run(["init", path] + options)
        return try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("trust.json"))
    }

    /// A file to attest, with these bytes; gives its path and SHA-256.
    func artifact(_ name: String = "ZoneCloak-9.9.9-x27.zip", bytes: [UInt8] = Array("not really a zip".utf8)) throws -> (path: String, digest: [UInt8]) {
        let url = directory.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return (url.path, SHA256.digest(bytes))
    }

    /// A bundle for `artifact` under the trust in the subdirectory `name`, with these knobs.
    func sign(_ artifact: String, under name: String = "trust", _ knobs: [String] = []) throws -> Data {
        let out = directory.appendingPathComponent("bundle-" + UUID().uuidString + ".json")
        try run(["sign", directory.appendingPathComponent(name).path, artifact, "--out", out.path] + knobs)
        return try Data(contentsOf: out)
    }
}
