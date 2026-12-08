import Foundation

// The helper's files of an update and the one-shot job that carries an accepted one out (0.4.0).
// The decisions are here; the macOS layer (zonecloakd) makes the folders, copies, runs the tools
// and starts the job.
//
//   <data>/update/                 root's, 0700 (`HelperUpdate.stageDirectory`)
//     stage.XXXXXX/                one per submission (mkdtemp, 0700)
//       payload.zip                root's copy of the archive, hashed while it was copied
//       payload.sigstore.json      root's copy of its provenance bundle
//       unpacked/ZoneCloak.app     the proven archive, unpacked (`ditto`)
//     job.plist                    the one-shot job (root 0644), outside /Library/LaunchDaemons
//     update.log                   the job's standard output and error (root-only)
//   <data>/update.marker           written before the job starts, removed by the job
//   <data>/test-trust.json         CI only: a Sigstore trust root put there by root (`testTrust`)
//   <pub>/update.result            the job's result (or the helper's, for a job that died)
//
// A stage stays while an update is under way (the job runs the staged bundle's own script) and is
// removed by the helper once no fresh marker is there.

extension HelperUpdate {
    /// The start of every stage's name: `mkdtemp` fills in the six X.
    public static let stagePrefix = "stage."
    /// The template `mkdtemp` makes a stage from.
    public static let stageTemplate = stageDirectory + "/" + stagePrefix + "XXXXXX"
    /// The names of the two copies and of the unpacked folder in a stage.
    public static let stagedZipName = "payload.zip"
    public static let stagedBundleName = "payload.sigstore.json"
    public static let unpackedName = "unpacked"
    /// The one thing the archive may hold.
    public static let appName = "ZoneCloak.app"
    /// The one-shot job's definition and its log.
    public static let jobFile = stageDirectory + "/job.plist"
    public static let jobLogFile = stageDirectory + "/update.log"
    /// How long `ditto` may take to unpack an archive of at most `UpdateLimits.zipBytes`.
    public static let unpackLimit: Double = 120
    /// How long one `codesign` run on the staged bundle may take.
    public static let codesignLimit: Double = 60
    /// The test trust (CI only): a Sigstore trust root in `SigstoreTrust`'s file format, which root
    /// alone can put into the helper's own folder. Never used by the app's `verify-update`.
    public static let testTrustFile = HelperNames.dataDirectory + "/test-trust.json"

    /// Whether a name in `stageDirectory` is one of the helper's stages: the prefix and the
    /// characters `mkdtemp` fills in (letters and digits), nothing else.
    public static func isStageName(_ name: String) -> Bool {
        guard name.hasPrefix(stagePrefix) else { return false }
        let rest = name.utf8.dropFirst(stagePrefix.utf8.count)
        return !rest.isEmpty && rest.count <= 16
            && rest.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }
    }

    /// Whether what the archive unpacked to may be looked at further: exactly one item, the app.
    /// (That it is a folder and no link is the file system's to say: `UpdateBundleFacts.appIsBundle`.)
    public static func unpackedIsOneApp(_ names: [String]) -> Bool {
        names == [appName]
    }

    /// Whether the test trust file may be read, by what `fstat` of the opened file says (it was
    /// opened without following a link): a plain file of root's, readable and writable by root
    /// alone (0600, no other bit), not empty and no longer than a trust file is.
    public static func testTrustFileIsTrusted(ownerUID: UInt32, mode: UInt32, isRegularFile: Bool, bytes: Int) -> Bool {
        isRegularFile && ownerUID == 0 && mode & 0o7777 == 0o600 && bytes > 0 && bytes <= SigstoreTrust.maxFileBytes
    }

    /// One submitted file as `fstat` of the descriptor the helper opened without following a link
    /// found it, held to the helper's rule beyond `stagingFailure`'s: the owner's own file, and its
    /// only name. `nil` (`UpdateStagingFailure.unreadable`) for a file of another user (root's
    /// included) or a regular file with a second hard link, which somebody else could have put
    /// there or could still change through another path.
    public static func submittedShape(isRegularFile: Bool, bytes: Int64, fileOwner: UInt32, linkCount: Int, owner: UInt32) -> UpdateFileShape? {
        guard owner != 0, fileOwner == owner else { return nil }
        if isRegularFile && linkCount != 1 { return nil }
        return UpdateFileShape(isRegularFile: isRegularFile, bytes: bytes < 0 ? 0 : Int(clamping: bytes))
    }

    /// The folders from the owner's home down to the updates folder, each one name: what the helper
    /// opens one after the other, never through a link. `nil` when the home is not one a path is
    /// worked out from.
    public static func updatesFolderParts(userHome: String) -> [String]? {
        guard UpdateSubmission.isHome(userHome) else { return nil }
        let folder = UpdatePaths.directory(userHome: userHome)
        let below = String(folder.utf8.dropFirst(userHome.utf8.count + 1)) ?? ""
        let parts = below.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return parts
    }

    /// What the one-shot job runs: the NEW bundle's own script with the arguments the script's
    /// update mode takes (`scripts/install.sh.in`, root_part): the archive, its SHA-256, the
    /// version, the owner, "-" for "no test root" (launchd is not relied on to pass an empty
    /// argument), "current" (ignored in update mode) and "update". `nil` when a value is not of
    /// its form: an absolute path each, 64 lowercase hex digits, a release, an owner who is not
    /// root.
    public static func jobArguments(stagedApp: String, zip: String, zipSHA256: String, version: ReleaseVersion, ownerUID: UInt32) -> [String]? {
        guard isPlainPath(stagedApp), isPlainPath(zip), UpdateManifest.isSHA256(zipSHA256), version.isRelease, ownerUID != 0 else {
            return nil
        }
        return ["/bin/bash", stagedApp + "/" + bundledScript, zip, zipSHA256, version.description, String(ownerUID), "-", "current", "update"]
    }

    /// The one-shot job's definition, as an XML property list: run once at load, never again
    /// (no KeepAlive), with the system's own PATH and the C locale, its output into a root-only
    /// log. It is bootstrapped from a file outside /Library/LaunchDaemons, so that it is never
    /// started again at boot and leaves no background-item record; its script's last step takes it
    /// out of launchd (measured on CI, spike U1). `nil` when the arguments or the log are not
    /// of their form.
    public static func jobDefinition(arguments: [String], logPath: String) -> Data? {
        guard arguments.count == 9, arguments.first == "/bin/bash", arguments.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }),
              isPlainPath(logPath) else { return nil }
        let definition: [String: Any] = [
            "Label": jobLabel,
            "ProgramArguments": arguments,
            "RunAtLoad": true,
            "ProcessType": "Standard",
            "EnvironmentVariables": ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"],
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
            "ExitTimeOut": 60,
        ]
        return try? PropertyListSerialization.data(fromPropertyList: definition, format: .xml, options: 0)
    }

    /// An absolute path written plainly: no empty, "." or ".." part, no control character.
    static func isPlainPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count > 1, path.utf8.count <= 1024,
              path.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return false }
        return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// The result the helper writes when the job could not be started at all: nothing was
    /// changed and the helper that ran before answers, so the version from before runs.
    public static func notStartedResult(marker: UpdateMarker, now: Timestamp) -> UpdateResult? {
        UpdateResult(version: marker.version, zipSHA256: marker.zipSHA256, outcome: .rolledBack(.notPrepared), at: now)
    }
}
