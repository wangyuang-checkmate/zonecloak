import Darwin
import Foundation
import ZCCore
import ZCMac

/// The release workflow's two hidden commands (`UpdateMaintenanceCommand`), carried out in this
/// process with the caller's own rights, on the files the caller names. Never sent to the app and
/// never starting it: they work while the app is installed and not running. No network.
///
///     zonecloak verify-update ZIP BUNDLE     exit 0 only when BUNDLE proves ZIP, by the built-in trust
///     zonecloak release-manifest ZIP         prints the channel's stable.json for ZIP
enum MaintenanceTool {
    /// Carries out the command and ends the process.
    static func run(_ command: UpdateMaintenanceCommand) -> Never {
        switch command {
        case .verifyUpdate(let zipPath, let bundlePath):
            verifyUpdate(zipPath: zipPath, bundlePath: bundlePath)
        case .releaseManifest(let zipPath):
            releaseManifest(zipPath: zipPath)
        }
    }

    static func usage(_ error: CLIArguments.UsageError) -> Never {
        finish(UpdateMaintenance.exitUsage, error.message)
    }

    /// The archive proven by the bundle, with the production trust and nothing else (a test trust
    /// is the helper's, from a root-only file; this command never reads one).
    private static func verifyUpdate(zipPath: String, bundlePath: String) -> Never {
        guard let zip = measure(zipPath, cap: UpdateLimits.zipBytes) else {
            finish(UpdateMaintenance.exitRefused, "refused: the archive cannot be read")
        }
        guard let bytes = contents(bundlePath, cap: SigstoreBundle.maxBytes) else {
            finish(UpdateMaintenance.exitRefused, "refused: the provenance bundle cannot be read")
        }
        let verified = SigstoreVerifier.verify(bundle: bytes, artifactSHA256: zip.digest, trust: .production,
                                               crypto: CryptoKitSignatureChecker())
        if UpdateMaintenance.verifyUpdate(zipPath: zipPath, verified: verified) {
            finish(UpdateMaintenance.exitOK, "verified: \(zip.sha256)")
        }
        switch verified {
        case .failure(let refusal): finish(UpdateMaintenance.exitRefused, "refused: \(refusal.rawValue)")
        case .success: finish(UpdateMaintenance.exitRefused, "refused: the attestation names another archive")
        }
    }

    /// The channel's manifest for an archive of this very app's version.
    private static func releaseManifest(zipPath: String) -> Never {
        guard let zip = measure(zipPath, cap: UpdateLimits.zipBytes) else {
            finish(UpdateMaintenance.exitRefused, "refused: the archive cannot be read")
        }
        let minimum = Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String
        guard let manifest = UpdateMaintenance.releaseManifest(zipPath: zipPath, zipBytes: zip.bytes, zipSHA256: zip.sha256,
                                                               minimumSystem: minimum, appVersion: CommandLineTool.version) else {
            finish(UpdateMaintenance.exitRefused, "refused: not a release archive of this app's version (\(CommandLineTool.version))")
        }
        FileHandle.standardOutput.write(manifest)
        exit(UpdateMaintenance.exitOK)
    }

    /// A regular file, opened without following a link and held to `cap` bytes.
    private static func opened(_ path: String, cap: Int) -> FileHandle? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0, info.st_size <= off_t(cap) else {
            return nil
        }
        return handle
    }

    /// The size and SHA-256 of a file (`opened`), read in pieces.
    private static func measure(_ path: String, cap: Int) -> (bytes: Int, sha256: String, digest: [UInt8])? {
        opened(path, cap: cap).flatMap { UpdateDownloads.hash($0, cap: cap) }
    }

    /// The bytes of a small file (`opened`).
    private static func contents(_ path: String, cap: Int) -> Data? {
        guard let handle = opened(path, cap: cap) else { return nil }
        var data = Data()
        while true {
            // The end of the file reads as empty data or as none ([unverified] which); a failed
            // read throws.
            let read: Data?
            do { read = try handle.read(upToCount: 64 * 1024) } catch { return nil }
            guard let chunk = read, !chunk.isEmpty else { return data }
            data.append(chunk)
            guard data.count <= cap else { return nil }
        }
    }

    private static func finish(_ code: Int32, _ line: String) -> Never {
        let handle = code == UpdateMaintenance.exitOK ? FileHandle.standardOutput : FileHandle.standardError
        handle.write(Data((line + "\n").utf8))
        exit(code)
    }
}
