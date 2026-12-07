import Foundation

// The two maintenance commands of the released app that the release workflow runs (0.4.0):
//
//     zonecloak verify-update ZIP BUNDLE     exit 0 only when BUNDLE proves ZIP, by the built-in trust
//     zonecloak release-manifest ZIP         prints the channel's stable.json for ZIP
//
// They are not in the usage text and are never sent to the running app: the command line carries
// them out in its own process, with the user's own rights, on files the caller names. That is why
// they may take paths, which no request to the app ever does (`CLICommand`). They exist so that
// the release is checked by the very code that will check it on a user's Mac: a release whose
// provenance the built-in verifier refuses never reaches the channel, and the manifest's format
// has one definition (`UpdateManifest.encoded`).
//
// Decided here: which arguments are one of the two commands, and what each answers from the facts
// the macOS layer gathers (the file's name, size and SHA-256; the verifier's word).

public enum UpdateMaintenanceCommand: Equatable, Sendable {
    case verifyUpdate(zipPath: String, bundlePath: String)
    case releaseManifest(zipPath: String)

    public static let names = ["verify-update", "release-manifest"]
    public static let usage = """
        usage: zonecloak verify-update <archive> <archive>.sigstore.json
               zonecloak release-manifest <archive>
        """

    /// `nil` when the arguments are not one of the two commands at all (the command line then
    /// reads them as ever, `CLIArguments.parse`); a failure when they name one and are not of its
    /// form.
    public static func parse(_ arguments: [String]) -> Result<UpdateMaintenanceCommand, CLIArguments.UsageError>? {
        guard let name = arguments.first, names.contains(name) else { return nil }
        let paths = Array(arguments.dropFirst())
        guard paths.allSatisfy(isPath) else { return .failure(CLIArguments.UsageError(usage)) }
        switch (name, paths.count) {
        case ("verify-update", 2): return .success(.verifyUpdate(zipPath: paths[0], bundlePath: paths[1]))
        case ("release-manifest", 1): return .success(.releaseManifest(zipPath: paths[0]))
        default: return .failure(CLIArguments.UsageError(usage))
        }
    }

    /// A path as an argument: not empty, not an option, no control character, not longer than a
    /// path is.
    static func isPath(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("-") && text.utf8.count <= HelperChannel.maxPathBytes
            && text.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
    }
}

public enum UpdateMaintenance {
    /// The exit codes of both commands.
    public static let exitOK: Int32 = 0
    public static let exitRefused: Int32 = 1
    public static let exitUsage: Int32 = 2

    /// The file name a path ends in.
    static func fileName(ofPath path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    }

    /// `release-manifest`: the channel's manifest for an archive, from the archive's own name, its
    /// size and SHA-256 as the caller measured them, and the oldest macOS the build runs on (the
    /// running app's own `LSMinimumSystemVersion`: the command is run by the app that was
    /// installed from this archive). `nil` when any of them is not of its form, or the archive is
    /// not a release's: nothing but a release goes into the channel.
    public static func releaseManifest(zipPath: String, zipBytes: Int, zipSHA256: String, minimumSystem: String?) -> Data? {
        let name = fileName(ofPath: zipPath)
        guard let version = UpdateManifest.version(ofZipName: name), version.isRelease,
              let system = minimumSystem.flatMap(SystemVersion.init),
              let manifest = UpdateManifest(version: version, zipName: name, zipSHA256: zipSHA256, zipBytes: zipBytes,
                                            minimumSystem: system) else { return nil }
        let data = manifest.encoded()
        // What is printed must be what a user's agent reads back.
        guard !data.isEmpty, UpdateManifest.parse(data) == manifest else { return nil }
        return data
    }

    /// `verify-update`: whether the provenance bundle proves the archive as a release of its
    /// name. The verifier's word is on the archive's SHA-256; here the name is held to it as the
    /// helper holds the bundle's version to it (`HelperUpdate.judge`): the archive is named as a
    /// release, and the attestation names an archive of the same version.
    public static func verifyUpdate(zipPath: String, provenance: UpdateProvenance) -> Bool {
        guard let version = UpdateManifest.version(ofZipName: fileName(ofPath: zipPath)), version.isRelease,
              case .proven(let subject) = provenance else { return false }
        return UpdateManifest.version(ofZipName: fileName(ofPath: subject)) == version
    }
}
