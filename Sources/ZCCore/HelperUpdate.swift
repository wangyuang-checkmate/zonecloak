import Foundation

// The root helper's part of an update (0.4.0), the decisions only. The helper never uses the
// network: the unprivileged agent downloads an archive and its provenance bundle into the owner's
// updates folder and asks the helper to install them (`HelperRequest.installUpdate`). The request
// needs no administrator and no password, because the helper only ever installs what it can
// prove:
//
//   1. the request names two files of a fixed form in one fixed folder (`UpdateSubmission`);
//   2. the macOS layer opens each without following a link, takes only a regular file within its
//      size limit, copies it into a folder only root can read and hashes that copy
//      (`HelperUpdate.stagingFailure`): from here on nothing the user can still change is read;
//   3. the provenance verifier says whether the copy's SHA-256 is an archive this repository's
//      release workflow built on main (`UpdateProvenance`); only then is the archive unpacked
//      (`HelperUpdate.mayUnpack`): root runs no tool on bytes nobody vouched for;
//   4. the unpacked bundle is checked as the installer checks it (`UpdateBundleFacts`), and
//      `HelperUpdate.judge` accepts only a release that is strictly newer than what is installed.
//
// What follows an acceptance is done by a one-shot job of root's that runs the NEW bundle's own
// script (the helper cannot replace itself). Its two files are decided here:
// - `UpdateMarker`, written by the helper before the job starts. While it is fresh, the helper
//   that is stopped for the swap does NOT let the protected apps go on (`thawsOnStop`), and the
//   helper that starts under it is on probation: what is frozen stays frozen, no fix is made and
//   no zone is written (`onProbation`, `HelperLoopInput.updateProbation`), until the job clears
//   the marker or the marker goes stale. The apps are never let run by a helper nobody has
//   confirmed yet, and never left stopped for good by a job that died.
// - `UpdateResult`, written by the job where the agent can read it.

// MARK: - Provenance

/// What the provenance verifier said about the staged archive, as the judge takes it. The
/// verifier is another module (`SigstoreVerifier`); the macOS layer turns its answer into this.
public enum UpdateProvenance: Equatable, Sendable {
    /// The archive's SHA-256 is the subject of an attestation by this repository's release
    /// workflow. `subjectName` is the file name that attestation gives its subject.
    case proven(subjectName: String)
    case refused
}

// MARK: - The request

/// What the agent hands the helper: where the two files are. Nothing else is said, and nothing
/// that is said is believed beyond "look there": the helper reads the version from the bundle, the
/// digest from its own copy, and the provenance from the verifier.
public struct UpdateSubmission: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    /// The archive: `<updates folder>/ZoneCloak-<version>-<builder>.zip`.
    public let zipPath: String
    /// Its provenance bundle: the archive's path followed by ".sigstore.json".
    public let bundlePath: String

    public init(zipPath: String, bundlePath: String) {
        self.zipPath = zipPath
        self.bundlePath = bundlePath
    }

    /// The submission for an archive of this name in the owner's updates folder; `nil` when the
    /// name is not an archive's or the home folder is not one.
    public init?(userHome: String, zipName: String) {
        let directory = UpdatePaths.directory(userHome: userHome)
        self.init(zipPath: directory + "/" + zipName, bundlePath: directory + "/" + UpdateManifest.bundleName(forZipName: zipName))
        guard isWellFormed(userHome: userHome) else { return nil }
    }

    /// Whether the two paths are what they must be, as far as text can tell: each is the owner's
    /// updates folder, one "/" and a file name of the fixed form, and the bundle's name is the
    /// archive's with ".sigstore.json". The folder is compared as a whole, so a path with "..",
    /// "//" or "/./" in it, one into another folder, or one that merely starts like the folder is
    /// none of these; the names have no "/" by their form. Whether a link stands at that path the
    /// text cannot tell: the macOS layer opens both without following one.
    public func isWellFormed(userHome: String) -> Bool {
        guard UpdateSubmission.isHome(userHome), zipPath.utf8.count <= HelperChannel.maxPathBytes,
              bundlePath.utf8.count <= HelperChannel.maxPathBytes else { return false }
        let prefix = UpdatePaths.directory(userHome: userHome) + "/"
        guard zipPath.utf8.starts(with: prefix.utf8), bundlePath.utf8.starts(with: prefix.utf8) else { return false }
        let zipName = String(zipPath.utf8.dropFirst(prefix.utf8.count)) ?? ""
        let bundleName = String(bundlePath.utf8.dropFirst(prefix.utf8.count)) ?? ""
        return UpdateManifest.version(ofZipName: zipName) != nil && bundleName == UpdateManifest.bundleName(forZipName: zipName)
    }

    /// A home folder the helper works a path out from: absolute, not the root, and written
    /// without "..", "." or empty parts.
    static func isHome(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count > 1, path.utf8.count <= 512,
              path.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return false }
        return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    // The wire form: {"zip": <path>, "bundle": <path>}, exactly.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: UpdateWireKey.self)
        try UpdateWireKey.expect(["zip", "bundle"], in: container)
        zipPath = try container.decode(String.self, forKey: "zip")
        bundlePath = try container.decode(String.self, forKey: "bundle")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: UpdateWireKey.self)
        try container.encode(zipPath, forKey: "zip")
        try container.encode(bundlePath, forKey: "bundle")
    }

    /// For the helper's log: never a path.
    public var description: String { "an update submission" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: - The facts

/// One of the two submitted files as the macOS layer found it when it opened it (O_NOFOLLOW, then
/// `fstat` on what was opened).
public struct UpdateFileShape: Equatable, Sendable {
    public var isRegularFile: Bool
    public var bytes: Int

    public init(isRegularFile: Bool, bytes: Int) {
        self.isRegularFile = isRegularFile
        self.bytes = bytes
    }
}

/// Why the two files did not get into root's stage.
public enum UpdateStagingFailure: String, Equatable, Sendable, CaseIterable {
    /// A file could not be opened: not there, or a link stands at its path.
    case unreadable
    /// Not a regular file (a folder, a FIFO, a device).
    case notRegularFile
    /// Empty, or beyond its limit (`UpdateLimits`).
    case size
    /// The copy into the stage or its hash failed, or the file grew past its limit while copied.
    case copy

    public var refusal: UpdateRefusal {
        switch self {
        case .unreadable: return .unreadable
        case .notRegularFile: return .notRegularFile
        case .size: return .size
        case .copy: return .stage
        }
    }
}

/// How the staging went.
public enum UpdateStaging: Equatable, Sendable {
    /// Both files are in root's stage; this is the SHA-256 of the staged archive.
    case staged(zipSHA256: String)
    case failed(UpdateStagingFailure)
}

/// What the unpacked, staged bundle says: what the installer checks before it installs
/// (`scripts/install.sh.in`, "root's own copy of the archive, checked there"), fact by fact. Each
/// is gathered by the macOS layer from root's own copy; anything it could not gather is `nil` or
/// `false`, which the judge takes for the bad case.
public struct UpdateBundleFacts: Equatable, Sendable {
    /// `ZoneCloak.app` is there as a folder, and not a link.
    public var appIsBundle: Bool
    /// `Contents/MacOS/zonecloak` is a regular file, and not a link.
    public var executableIsFile: Bool
    /// `Contents/Library/Helpers/dev.lumen.helper` is a regular file, and not a link.
    public var helperIsFile: Bool
    /// The script the update job runs (`HelperUpdate.bundledScript`) is a regular file, and not a link.
    public var scriptIsFile: Bool
    /// `codesign --verify --strict --deep <app>` succeeded.
    public var appVerified: Bool
    /// `codesign --verify --strict <helper>` succeeded.
    public var helperVerified: Bool
    /// The app's Info.plist (`HelperUpdate.info`): `CFBundleIdentifier`, `ZCVersion`,
    /// `LSMinimumSystemVersion`.
    public var bundleIdentifier: String?
    public var version: String?
    public var minimumSystem: String?
    /// `codesign -dvvv` of the app and of the helper (`CodesignParse.facts`); `nil` when codesign
    /// could not read the signature.
    public var appSigning: CodeSigningFacts?
    public var helperSigning: CodeSigningFacts?
    /// The identifier each signature states (`CodesignParse.identifier`).
    public var appSigningIdentifier: String?
    public var helperSigningIdentifier: String?
    /// The keys of each one's entitlements (`CodesignParse.entitlementKeys`); `nil` when they
    /// could not be read, empty when there are none.
    public var appEntitlements: [String]?
    public var helperEntitlements: [String]?

    public init(appIsBundle: Bool, executableIsFile: Bool, helperIsFile: Bool, scriptIsFile: Bool, appVerified: Bool,
                helperVerified: Bool, bundleIdentifier: String?, version: String?, minimumSystem: String?,
                appSigning: CodeSigningFacts?, helperSigning: CodeSigningFacts?, appSigningIdentifier: String?,
                helperSigningIdentifier: String?, appEntitlements: [String]?, helperEntitlements: [String]?) {
        self.appIsBundle = appIsBundle
        self.executableIsFile = executableIsFile
        self.helperIsFile = helperIsFile
        self.scriptIsFile = scriptIsFile
        self.appVerified = appVerified
        self.helperVerified = helperVerified
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.minimumSystem = minimumSystem
        self.appSigning = appSigning
        self.helperSigning = helperSigning
        self.appSigningIdentifier = appSigningIdentifier
        self.helperSigningIdentifier = helperSigningIdentifier
        self.appEntitlements = appEntitlements
        self.helperEntitlements = helperEntitlements
    }
}

/// Everything one judgement goes by.
public struct UpdateJudgeFacts: Equatable, Sendable {
    /// An update is under way already: a fresh marker is there (`HelperUpdate.isFresh`).
    public var updateInFlight: Bool
    public var staging: UpdateStaging
    /// The verifier's word on the staged archive's SHA-256; `nil` when it was not asked (nothing
    /// was staged).
    public var provenance: UpdateProvenance?
    /// `nil` when the archive was not unpacked (`HelperUpdate.mayUnpack`), or unpacking failed.
    public var bundle: UpdateBundleFacts?
    /// `ZCVersion` of the installed app, from an Info.plist only root can write
    /// (`HelperUpdate.installedVersion`); `nil` when it could not be read. The helper has no
    /// version of its own to go by.
    public var installedVersion: String?
    /// The running macOS ("15.3.1"); `nil` when it could not be read.
    public var systemVersion: String?

    public init(updateInFlight: Bool, staging: UpdateStaging, provenance: UpdateProvenance?, bundle: UpdateBundleFacts?,
                installedVersion: String?, systemVersion: String?) {
        self.updateInFlight = updateInFlight
        self.staging = staging
        self.provenance = provenance
        self.bundle = bundle
        self.installedVersion = installedVersion
        self.systemVersion = systemVersion
    }
}

// MARK: - The decision

/// What a refusal is about. The agent's words to the user go by this and by nothing finer:
/// - `provenance`: the archive is not one this repository published. The window says so and
///   offers nothing: whoever put it there must not be the one who says what to run next.
/// - `notApplicable`: a genuine build that is not for this Mac now (not newer, not a release).
/// - `local`: something on this Mac kept the helper from judging or starting.
public enum UpdateRefusalClass: String, Equatable, Sendable, Codable, CaseIterable {
    case provenance
    case notApplicable
    case local
}

/// Why the helper does not install a submission: a closed set, by name on the wire and in the log.
public enum UpdateRefusal: String, Equatable, Sendable, Codable, CaseIterable {
    // The archive is not what was published.
    /// The verifier did not prove the staged archive.
    case provenance
    /// The proven archive's name does not state the version its bundle states.
    case subjectMismatch

    // Genuine, and not to be installed here.
    /// The bundle's version has a suffix: only a release is installed.
    case notRelease
    /// Not strictly newer than the installed version: no reinstall, and never a downgrade.
    case notNewer
    /// It needs a newer macOS than this Mac runs.
    case systemTooOld

    // Something on this Mac.
    /// Another update is under way.
    case busy
    case unreadable
    case notRegularFile
    case size
    /// The files could not be copied into root's stage, or hashed there.
    case stage
    /// The proven archive could not be unpacked.
    case unpack
    /// The bundle lacks the app, its program, the helper or the update script.
    case incomplete
    /// A code signature does not verify.
    case signature
    /// A bundle or signing identifier is not ZoneCloak's.
    case identifier
    /// Not signed with the hardened runtime, or the signature's facts could not be read.
    case notHardened
    /// An entitlement that is not on the list, or entitlements that could not be read.
    case entitlements
    /// The bundle states no version of the form, or no minimum system.
    case versionUnreadable
    /// The installed version or the running system could not be read.
    case installedUnknown
    /// Accepted, but the marker could not be written or the job not started: nothing was changed.
    case notStarted

    public var refusalClass: UpdateRefusalClass {
        switch self {
        case .provenance, .subjectMismatch: return .provenance
        case .notRelease, .notNewer, .systemTooOld: return .notApplicable
        case .busy, .unreadable, .notRegularFile, .size, .stage, .unpack, .incomplete, .signature, .identifier, .notHardened,
             .entitlements, .versionUnreadable, .installedUnknown, .notStarted:
            return .local
        }
    }
}

public enum UpdateDecision: Equatable, Sendable, CustomStringConvertible {
    /// Install it: this version, from the staged archive of this SHA-256.
    case accept(version: ReleaseVersion, zipSHA256: String)
    case refuse(UpdateRefusal)

    /// For the helper's log. The version is one that passed `ReleaseVersion`: a few characters of
    /// a narrow set, whoever wrote it.
    public var description: String {
        switch self {
        case .accept(let version, _): return "update \(version) accepted"
        case .refuse(let refusal): return "update refused (\(refusal.refusalClass.rawValue): \(refusal.rawValue))"
        }
    }
}

/// The helper's answer to `installUpdate`.
public enum UpdateReply: Equatable, Sendable, Codable, CustomStringConvertible {
    /// The helper proved the archive and starts the swap now. The agent expects to be replaced.
    case accepted(version: ReleaseVersion)
    case refused(UpdateRefusal)

    public init(_ decision: UpdateDecision) {
        switch decision {
        case .accept(let version, _): self = .accepted(version: version)
        case .refuse(let refusal): self = .refused(refusal)
        }
    }

    // The wire form: {"outcome": "accepted", "version": <x.y.z>} or
    // {"outcome": "refused", "class": <class>, "kind": <kind>}, exactly. The class is said next
    // to the kind, and has to be that kind's own.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: UpdateWireKey.self)
        func corrupt(_ what: String) -> DecodingError {
            DecodingError.dataCorrupted(DecodingError.Context(codingPath: container.codingPath, debugDescription: what))
        }
        switch try container.decode(String.self, forKey: "outcome") {
        case "accepted":
            try UpdateWireKey.expect(["outcome", "version"], in: container)
            guard let version = ReleaseVersion(try container.decode(String.self, forKey: "version")), version.isRelease else {
                throw corrupt("not a release version")
            }
            self = .accepted(version: version)
        case "refused":
            try UpdateWireKey.expect(["outcome", "class", "kind"], in: container)
            guard let refusal = UpdateRefusal(rawValue: try container.decode(String.self, forKey: "kind")),
                  refusal.refusalClass.rawValue == (try container.decode(String.self, forKey: "class")) else {
                throw corrupt("unknown refusal")
            }
            self = .refused(refusal)
        default:
            throw corrupt("unknown outcome")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: UpdateWireKey.self)
        switch self {
        case .accepted(let version):
            try container.encode("accepted", forKey: "outcome")
            try container.encode(version.description, forKey: "version")
        case .refused(let refusal):
            try container.encode("refused", forKey: "outcome")
            try container.encode(refusal.refusalClass.rawValue, forKey: "class")
            try container.encode(refusal.rawValue, forKey: "kind")
        }
    }

    public var description: String { "\(decision)" }

    private var decision: UpdateDecision {
        switch self {
        case .accepted(let version): return .accept(version: version, zipSHA256: "")
        case .refused(let refusal): return .refuse(refusal)
        }
    }
}

// MARK: - The marker

/// The helper's note that an update is under way: a file only root can read, written before the
/// update job is started and removed by the job when it is done.
public struct UpdateMarker: Equatable, Sendable, CustomStringConvertible {
    public static let schema = 1

    public let version: ReleaseVersion
    public let zipSHA256: String
    /// When the helper accepted the update (seconds since 1970).
    public let startedAt: Timestamp
    /// `HelperRecord.currentSchema` of the helper that wrote the marker. A job that rolls back
    /// puts the saved record in place only when the new helper left one of a newer schema, which
    /// the old helper would refuse to read (`HelperUpdate.rollbackRestoresRecord`).
    public let recordSchema: Int

    public init?(version: ReleaseVersion, zipSHA256: String, startedAt: Timestamp, recordSchema: Int = HelperRecord.currentSchema) {
        guard version.isRelease, UpdateManifest.isSHA256(zipSHA256), startedAt.isFinite, startedAt >= 0,
              recordSchema >= 1, recordSchema <= 1_000_000 else { return nil }
        self.version = version
        self.zipSHA256 = zipSHA256
        self.startedAt = startedAt
        self.recordSchema = recordSchema
    }

    private struct Wire: Codable {
        var schema: Int
        var version: String
        var sha256: String
        var startedAt: Double
        var recordSchema: Int
    }

    /// The marker a file holds; `nil` for anything else (too long, another schema, a field of
    /// another form). A marker that cannot be read is no marker: the helper behaves as ever and
    /// takes the file away (`HelperUpdate.settle`).
    public static func parse(_ data: Data) -> UpdateMarker? {
        guard data.count <= UpdateLimits.markerBytes, let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.schema == schema, let version = ReleaseVersion(wire.version) else { return nil }
        return UpdateMarker(version: version, zipSHA256: wire.sha256, startedAt: wire.startedAt, recordSchema: wire.recordSchema)
    }

    public func encoded() -> Data {
        let wire = Wire(schema: UpdateMarker.schema, version: version.description, sha256: zipSHA256, startedAt: startedAt,
                        recordSchema: recordSchema)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(wire)) ?? Data()
    }

    public var description: String { "update marker (version \(version))" }
}

// MARK: - The result

/// What went wrong with a swap. The update script names it with a word of its own (the `reason=`
/// line of the result, `UpdateResult`); `resultWord` is that word.
public enum UpdateFailureWord: String, Equatable, Sendable, Codable, CaseIterable {
    /// Nothing was changed: the stage, the owner or a tool was not as the script needs it.
    case notPrepared
    /// The app could not be put in place.
    case appNotReplaced
    /// macOS's "App Management" protection did not let the job replace the app: the version
    /// that ran before keeps running.
    case appManagement
    /// The helper's program or its launchd job could not be put in place.
    case helperNotReplaced
    /// The new helper did not start, or did not stay up.
    case helperNotStarted
    /// The new agent did not start.
    case agentNotStarted
    /// The job was stopped in the middle (a signal, a shutdown).
    case interrupted
    /// Not everything could be put back as it was.
    case rollbackIncomplete
    /// No result came: the job died (the helper writes this for a marker that went stale), or the
    /// agent gave up waiting.
    case timedOut
    /// A word this version does not know (a newer script's).
    case other

    /// The words of the result file, each with what it means. The update script
    /// (`scripts/install.sh.in`, its update part) defines the file and writes the first seven;
    /// "timed-out" is written only by the helper, for a job that died without a result
    /// (`HelperUpdate.settle`), and "rollback-incomplete" by nobody today (the script says "not
    /// everything is back" by its outcome `failed`). Both are read all the same.
    static let resultWords: [(word: String, failure: UpdateFailureWord)] = [
        ("check", .notPrepared),
        ("helper-files", .helperNotReplaced),
        ("app-management", .appManagement),
        ("app-swap", .appNotReplaced),
        ("helper-start", .helperNotStarted),
        ("agent-restart", .agentNotStarted),
        ("interrupted", .interrupted),
        ("timed-out", .timedOut),
        ("rollback-incomplete", .rollbackIncomplete),
    ]

    /// The word for it on the `reason=` line. `other` is written as "other", which reads back as
    /// `other` because no entry has it.
    public var resultWord: String {
        UpdateFailureWord.resultWords.first { $0.failure == self }?.word ?? "other"
    }

    /// What a `reason=` word means. A word this version does not know is `other`: the script that
    /// writes the result belongs to the NEW version, and the agent reading it after a rollback is
    /// the old one.
    public init(resultWord: String) {
        self = UpdateFailureWord.resultWords.first { $0.word == resultWord }?.failure ?? .other
    }
}

/// How an accepted update ended: written by root (the update job, or the helper for a job that
/// died) into the helper's public folder, read by the agent.
public struct UpdateResult: Equatable, Sendable, CustomStringConvertible {
    public enum Outcome: Equatable, Sendable {
        /// The new version runs.
        case installed
        /// The swap failed, everything is back as it was and the helper that ran before answers
        /// again: the version from before runs.
        case rolledBack(UpdateFailureWord)
        /// The swap failed, and not everything could be put back or no helper answers (or the job
        /// died: the helper's `timedOut`). Nothing is known to be as it was.
        case failed(UpdateFailureWord)
    }

    public let version: ReleaseVersion
    public let zipSHA256: String
    public let outcome: Outcome
    /// When it was written, in whole seconds since 1970 (the script writes `date +%s`).
    public let at: Timestamp

    /// The latest time a result may carry: twelve digits, as the file allows.
    static let latest: Timestamp = 999_999_999_999

    /// `at` is kept in whole seconds, as the file holds it: a fraction is cut off.
    public init?(version: ReleaseVersion, zipSHA256: String, outcome: Outcome, at: Timestamp) {
        guard version.isRelease, UpdateManifest.isSHA256(zipSHA256), at.isFinite, at >= 0, at <= UpdateResult.latest else { return nil }
        self.version = version
        self.zipSHA256 = zipSHA256
        self.outcome = outcome
        self.at = at.rounded(.down)
    }

    /// The first line, which names the file and its form.
    static let header = "zonecloak-update 1"

    /// The result a file holds. The update script defines the file, and this reads exactly what
    /// its `printf` writes: six lines, each ended by a line feed, and nothing after the last.
    ///
    ///     zonecloak-update 1
    ///     version=0.4.1
    ///     sha256=<64 lowercase hex digits>
    ///     outcome=installed | rolled-back | failed
    ///     reason=none | check | helper-files | app-management | app-swap | helper-start | agent-restart | interrupted
    ///     time=<seconds since 1970>
    ///
    /// Strict in everything the agent acts on: the size, the order of the lines, the line feeds,
    /// a release version and a digest (the script leaves both empty when what it was handed is
    /// neither: no result this version could settle anything with), the outcome, the time (digits
    /// only, no zero in front). `installed` goes with `none`, and `none` only with it. Lenient in
    /// one thing, because the script belongs to the NEW version and the agent reading it after a
    /// rollback is the old one: a reason this version does not know reads as `other`, as long as
    /// it is one plain word (`isWord`).
    public static func parse(_ data: Data) -> UpdateResult? {
        guard !data.isEmpty, data.count <= UpdateLimits.resultBytes, data.last == 0x0A,
              data.allSatisfy({ $0 == 0x0A || ($0 >= 0x20 && $0 < 0x7F) }) else { return nil }
        let lines = String(decoding: data.dropLast(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 6, lines[0] == header,
              let versionText = value(lines[1], "version"), let version = ReleaseVersion(versionText),
              let digest = value(lines[2], "sha256"),
              let outcomeText = value(lines[3], "outcome"),
              let reason = value(lines[4], "reason"), isWord(reason),
              let timeText = value(lines[5], "time"), let time = seconds(timeText) else { return nil }
        let outcome: Outcome
        switch (outcomeText, reason) {
        case ("installed", "none"): outcome = .installed
        case ("installed", _), (_, "none"): return nil
        case ("rolled-back", _): outcome = .rolledBack(UpdateFailureWord(resultWord: reason))
        case ("failed", _): outcome = .failed(UpdateFailureWord(resultWord: reason))
        default: return nil
        }
        return UpdateResult(version: version, zipSHA256: digest, outcome: outcome, at: time)
    }

    /// What follows `name=` on a line of that name.
    private static func value(_ line: Substring, _ name: String) -> String? {
        let prefix = name + "="
        guard line.hasPrefix(prefix) else { return nil }
        return String(line.dropFirst(prefix.count))
    }

    /// Seconds as the file writes them: digits only, at most twelve, no zero in front of another.
    private static func seconds(_ text: String) -> Timestamp? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= 12, bytes.allSatisfy({ $0 >= 48 && $0 <= 57 }), bytes.count == 1 || bytes[0] != 48,
              let value = Int64(text) else { return nil }
        return Timestamp(value)
    }

    /// A reason as the script writes one: a lowercase letter, then lowercase letters and dashes,
    /// at most 40 in all.
    static func isWord(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, first >= 97, first <= 122, bytes.count <= 40 else { return false }
        return bytes.allSatisfy { ($0 >= 97 && $0 <= 122) || $0 == 45 }
    }

    /// The file's text, exactly as the script writes it (the helper writes one for a job that died).
    public func encoded() -> Data {
        let outcomeText: String
        let reason: String
        switch outcome {
        case .installed: (outcomeText, reason) = ("installed", "none")
        case .rolledBack(let word): (outcomeText, reason) = ("rolled-back", word.resultWord)
        case .failed(let word): (outcomeText, reason) = ("failed", word.resultWord)
        }
        let lines = [UpdateResult.header, "version=\(version)", "sha256=\(zipSHA256)", "outcome=\(outcomeText)", "reason=\(reason)",
                     "time=\(Int64(at))"]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Whether the result file may be believed, by what the agent's `fstat` of the opened file
    /// says: a plain file of root's that nobody else can write, and no longer than a result is.
    /// It sits in a folder any user can read; only root can have written this one.
    public static func fileIsTrusted(ownerUID: UInt32, mode: UInt32, isRegularFile: Bool, bytes: Int) -> Bool {
        isRegularFile && ownerUID == 0 && mode & 0o022 == 0 && bytes > 0 && bytes <= UpdateLimits.resultBytes
    }

    public var description: String {
        switch outcome {
        case .installed: return "update result: \(version) installed"
        case .rolledBack(let word): return "update result: \(version) rolled back (\(word.rawValue))"
        case .failed(let word): return "update result: \(version) failed (\(word.rawValue))"
        }
    }
}

// MARK: - The judge and the helper's other decisions

public enum HelperUpdate {
    /// Root's files of an update. The marker and the stage are in the helper's own folder (0700);
    /// the result is in its public one, where the agent reads it. `stageDirectory` holds every
    /// stage (`HelperUpdate.stageTemplate`), the one-shot job's definition and its log.
    public static let markerFile = HelperNames.dataDirectory + "/update.marker"
    public static let stageDirectory = HelperNames.dataDirectory + "/update"
    public static let resultFile = HelperNames.publicDirectory + "/update.result"
    /// The label of the one-shot job that does the swap.
    public static let jobLabel = "dev.lumen.helper.update"
    /// Where the script that job runs lies in the NEW bundle.
    public static let bundledScript = "Contents/Resources/update-root.sh"
    /// Where the installed app says its version, in a bundle only root can write.
    public static let installedInfo = HelperNames.appBundle + "/Contents/Info.plist"

    /// The app's identifier, in its Info.plist and in its signature.
    public static let appIdentifier = "app.zonecloak.ZoneCloak"
    /// Every entitlement the app may carry: exactly the keys of `packaging/ZoneCloak.entitlements`
    /// (a test reads that file). An ALLOW-list: a key that is not here refuses the update,
    /// whatever it is, so a build that asks for more than this version knows of is installed by
    /// hand, with the user's eyes on it. A build that carries fewer is taken.
    public static let allowedAppEntitlements = ["com.apple.security.automation.apple-events"]
    /// The helper carries none.
    public static let allowedHelperEntitlements: [String] = []

    /// How long a marker counts: the swap takes seconds; a job that has not cleared its marker
    /// after five minutes is dead.
    public static let markerLife: Double = 300
    /// How long a marker stands at most while launchd still reports the job as running: a job
    /// that runs this long is hung, and its marker goes (with a `timedOut` result).
    public static let markerHardLife: Double = 3600

    // MARK: Staging

    /// Whether the two files, as they were opened, may be copied into root's stage; `nil` when
    /// they may. The copy itself reads at most each limit and one byte, and fails (`copy`) on a
    /// file that turned out longer: what `fstat` said a moment ago is not what is read.
    public static func stagingFailure(zip: UpdateFileShape?, bundle: UpdateFileShape?) -> UpdateStagingFailure? {
        guard let zip = zip, let bundle = bundle else { return .unreadable }
        guard zip.isRegularFile, bundle.isRegularFile else { return .notRegularFile }
        guard zip.bytes > 0, zip.bytes <= UpdateLimits.zipBytes, bundle.bytes > 0, bundle.bytes <= UpdateLimits.bundleBytes else {
            return .size
        }
        return nil
    }

    /// Whether root may unpack the staged archive: only once it is staged AND proven. An archive
    /// nobody vouched for is not handed to `ditto` or `codesign` as root.
    public static func mayUnpack(staging: UpdateStaging, provenance: UpdateProvenance?) -> Bool {
        guard case .staged = staging, case .proven? = provenance else { return false }
        return true
    }

    // MARK: Reading a bundle

    /// What an Info.plist says that an update goes by: the identifier, `ZCVersion` and
    /// `LSMinimumSystemVersion`, each only as a short plain text. Read with a bound on the size.
    public static func info(_ data: Data?) -> (identifier: String?, version: String?, minimumSystem: String?) {
        guard let data = data, data.count <= BundleInfo.maxInfoBytes,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let plist = object as? [String: Any] else { return (nil, nil, nil) }
        func plain(_ key: String) -> String? {
            guard let text = plist[key] as? String, !text.isEmpty, text.utf8.count <= 255,
                  text.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return nil }
            return text
        }
        return (plain("CFBundleIdentifier"), plain("ZCVersion"), plain("LSMinimumSystemVersion"))
    }

    /// The installed version, from the installed app's Info.plist as the helper's `fstat` found
    /// it: believed only from a plain file of root's that nobody else can write. `nil` otherwise,
    /// and the judge then refuses: without it "newer" cannot be told.
    /// `linkCount` is the file's own; `folders` are what `lstat` says of the app and its Contents
    /// (owner, mode, whether a folder and no link). Root's alone and one name only: a folder the
    /// owner put together around a second name of an older Info.plist (a hard link), or a Contents
    /// that links to an older copy, must not pass for the installation (no downgrade through a decoy).
    public static func installedVersion(info data: Data?, ownerUID: UInt32, mode: UInt32, isRegularFile: Bool, linkCount: UInt64,
                                        folders: [(ownerUID: UInt32, mode: UInt32, isFolder: Bool)]) -> String? {
        guard isRegularFile, ownerUID == 0, mode & 0o022 == 0, linkCount == 1, folders.count == 2,
              folders.allSatisfy({ $0.isFolder && $0.ownerUID == 0 && $0.mode & 0o022 == 0 }) else { return nil }
        return info(data).version
    }

    // MARK: The judge

    /// Whether the helper installs what was submitted. It accepts only what passes every rule,
    /// and names the first that fails, in this order: what costs nothing, what the user's files
    /// were, whether the archive is proven, what the proven bundle is, and last whether it is for
    /// this Mac now. Provenance comes before every word about the bundle: nothing an unproven
    /// archive says about itself is looked at.
    public static func judge(_ facts: UpdateJudgeFacts) -> UpdateDecision {
        if facts.updateInFlight { return .refuse(.busy) }
        guard case .staged(let digest) = facts.staging else {
            if case .failed(let failure) = facts.staging { return .refuse(failure.refusal) }
            return .refuse(.stage)
        }
        guard UpdateManifest.isSHA256(digest) else { return .refuse(.stage) }
        guard case .proven(let subject)? = facts.provenance else { return .refuse(.provenance) }
        guard let bundle = facts.bundle else { return .refuse(.unpack) }

        if let refusal = bundleRefusal(bundle) { return .refuse(refusal) }
        guard let version = bundle.version.flatMap(ReleaseVersion.init), let minimum = bundle.minimumSystem.flatMap(SystemVersion.init) else {
            return .refuse(.versionUnreadable)
        }
        // The attestation names the file it is about. The digest is what binds; the name only has
        // to agree: an archive published as one version does not hold the bundle of another.
        let name = subject.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard UpdateManifest.version(ofZipName: name) == version else { return .refuse(.subjectMismatch) }

        guard version.isRelease else { return .refuse(.notRelease) }
        guard let installed = facts.installedVersion.flatMap(ReleaseVersion.init), let system = facts.systemVersion.flatMap(SystemVersion.init) else {
            return .refuse(.installedUnknown)
        }
        guard installed < version else { return .refuse(.notNewer) }
        guard minimum <= system else { return .refuse(.systemTooOld) }
        return .accept(version: version, zipSHA256: digest)
    }

    /// The installer's checks of a bundle, in its order; `nil` when all pass.
    static func bundleRefusal(_ bundle: UpdateBundleFacts) -> UpdateRefusal? {
        guard bundle.appIsBundle, bundle.executableIsFile, bundle.helperIsFile, bundle.scriptIsFile else { return .incomplete }
        guard bundle.appVerified, bundle.helperVerified else { return .signature }
        guard bundle.bundleIdentifier == appIdentifier, bundle.appSigningIdentifier == appIdentifier,
              bundle.helperSigningIdentifier == HelperNames.label else { return .identifier }
        // The hardened runtime, and a code hash that can be read: the installer pins both programs
        // by it, and a hash only stands for "this code and nothing else" under the runtime.
        for signing in [bundle.appSigning, bundle.helperSigning] {
            guard let signing = signing, signing.runtime, signing.cdhash != nil else { return .notHardened }
        }
        guard let app = bundle.appEntitlements, Set(app).isSubset(of: allowedAppEntitlements),
              let helper = bundle.helperEntitlements, Set(helper).isSubset(of: allowedHelperEntitlements) else { return .entitlements }
        return nil
    }

    // MARK: The marker

    /// The marker the helper writes once it has accepted an update.
    public static func marker(for decision: UpdateDecision, now: Timestamp) -> UpdateMarker? {
        guard case .accept(let version, let digest) = decision else { return nil }
        return UpdateMarker(version: version, zipSHA256: digest, startedAt: now)
    }

    /// Whether a marker still stands for an update under way: written no longer than `markerLife`
    /// ago. One that says a time after now (the clock was set back) is stale as well: it must not
    /// hold the apps for longer than a swap can take.
    public static func isFresh(_ marker: UpdateMarker?, now: Timestamp) -> Bool {
        guard let marker = marker, now.isFinite else { return false }
        return marker.startedAt <= now && now - marker.startedAt <= markerLife
    }

    /// Whether a helper that is told to stop lets the protected apps go on, as it always did
    /// (`Helper.stop`). Not while an update is under way: the helper is stopped so that the new
    /// one can take its place, and the new one continues exactly the processes on record. Letting
    /// them run in between would be the one moment nobody watches the exit.
    public static func thawsOnStop(marker: UpdateMarker?, now: Timestamp) -> Bool {
        !isFresh(marker, now: now)
    }

    /// Whether a helper that found this marker when it STARTED is on probation now: the swap is
    /// not confirmed yet, so it holds what is frozen, makes no fix and writes no zone
    /// (`HelperLoopInput.updateProbation`). The helper that wrote the marker itself, and runs
    /// until it is stopped, is not on probation. The helper asks again at every decision, with the
    /// marker as the file holds it then: probation ends when the job has removed it, or when it
    /// went stale.
    public static func onProbation(startedUnder marker: UpdateMarker?, now: Timestamp) -> Bool {
        isFresh(marker, now: now)
    }

    /// The lock a helper on probation goes by, from the one the facts gave: a freeze is taken as
    /// decided, a thaw is not. What was frozen stays frozen, and no clear period runs, exactly
    /// like a helper that has just started (`LockState.fresh`); the whole thaw delay begins once
    /// probation is over.
    ///
    /// Only while the lock applies at all (`enabled`: protection is on and no session is ending).
    /// With protection off nothing is frozen and nothing may be: a helper on probation must not
    /// stop the apps of a user who switched the protection off, and an app that is asked to quit
    /// at logout must be able to answer.
    public static func probationLock(decided: LockState, previous: LockState, enabled: Bool) -> LockState {
        guard enabled, previous.frozen else { return decided }
        guard decided.frozen else { return LockState(frozen: true, since: previous.since) }
        var held = decided
        held.clearSince = nil
        return held
    }

    /// What the helper does about the marker file when it looks at it (at its start and at every
    /// decision after).
    public enum MarkerStep: Equatable, Sendable {
        /// There is none.
        case nothing
        /// An update is under way: leave it.
        case wait
        /// The file is there and no update is under way any more: remove it. When a result comes
        /// with it, write that first: the job died without leaving one.
        case clear(writing: UpdateResult?)
    }

    /// - Parameters:
    ///   - present: the marker file is there.
    ///   - marker: what it holds, when that can be read.
    ///   - result: the result file's content, when there is one that can be read.
    ///   - jobRunning: launchd reports the one-off job as running now. Asked only once the marker
    ///     is no longer fresh: a slow swap or rollback still reads from the stage, which must not
    ///     go from under it. It is believed up to `markerHardLife`, never longer.
    public static func settle(present: Bool, marker: UpdateMarker?, result: UpdateResult?, now: Timestamp,
                              jobRunning: Bool = false) -> MarkerStep {
        guard present else { return .nothing }
        // A marker nobody can read stands for nothing, and says nothing a result could be made of.
        guard let marker = marker else { return .clear(writing: nil) }
        if isFresh(marker, now: now) { return .wait }
        // The job wrote its result and died before it removed the marker: its word stands.
        if let result = result, isResult(result, of: marker) { return .clear(writing: nil) }
        if jobRunning, marker.startedAt <= now, now - marker.startedAt <= markerHardLife { return .wait }
        return .clear(writing: UpdateResult(version: marker.version, zipSHA256: marker.zipSHA256, outcome: .failed(.timedOut), at: now))
    }

    /// Whether a result is the word of the job this marker stands for: about the same archive, and
    /// written at or after the second the marker was. The result file stays until the next job
    /// writes another, and an archive that failed is tried again after some days: the result of
    /// the EARLIER attempt at the same archive then lies there while this one runs, and must not
    /// pass for its word. The job writes whole seconds, so the marker's second counts.
    public static func isResult(_ result: UpdateResult, of marker: UpdateMarker) -> Bool {
        result.zipSHA256 == marker.zipSHA256 && result.at >= marker.startedAt.rounded(.down)
    }

    /// Whether a job that rolls back puts the saved record in place of the one it finds: only when
    /// the new helper left a record of a newer schema than the old helper writes, which the old
    /// helper refuses to read. Otherwise the record on disk is the newer truth (what is frozen
    /// now), and it stays.
    public static func rollbackRestoresRecord(marker: UpdateMarker, recordSchemaNow: Int?) -> Bool {
        guard let now = recordSchemaNow else { return false }
        return now > marker.recordSchema
    }

    // MARK: admin thaw

    /// What `admin thaw` does.
    public enum AdminThaw: Equatable, Sendable {
        /// No helper runs: every process on record as stopped goes on, and the record is left as
        /// it is otherwise (protection stays on, the list and the zone stay).
        case thawAll
        /// A helper runs and holds the lock: whether the apps run is its decision, made again
        /// every second. Nothing is done.
        case leaveToHelper
    }

    /// The update job's last resort when it ends with no helper left running: without one, apps
    /// that were stopped would stay stopped until the next boot. Unlike `restore-all` it changes
    /// nothing else. With a helper running it does nothing: letting apps go on behind the lock's
    /// back is exactly what the lock is there to prevent.
    public static func adminThaw(helperRunning: Bool) -> AdminThaw {
        helperRunning ? .leaveToHelper : .thawAll
    }
}

extension CodesignParse {
    /// The keys of a program's entitlements, from `codesign -d --entitlements - --xml`: the
    /// property list from its first "<?xml" or "<plist" on. No list at all (a build without
    /// entitlements prints only its "Executable=" line) is none. `nil` when there is something
    /// else, or a list that cannot be read. Every key counts, whatever its value: an entitlement
    /// set to false is still one the build asked to be allowed to carry.
    public static func entitlementKeys(_ output: Data) -> [String]? {
        guard output.count <= BundleInfo.maxInfoBytes, let text = String(data: output, encoding: .utf8) else { return nil }
        guard let start = text.range(of: "<?xml") ?? text.range(of: "<plist") else {
            let other = text.split(whereSeparator: \.isNewline).filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("Executable=")
            }
            return other.isEmpty ? [] : nil
        }
        let plist = Data(text[start.lowerBound...].utf8)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        return dictionary.keys.sorted()
    }

    /// The identifier a signature states, from `codesign -dvvv`: its "Identifier=" line. `nil`
    /// when there is none or it is not of an identifier's form.
    public static func identifier(_ output: String) -> String? {
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Identifier=") else { continue }
            let value = String(line.dropFirst("Identifier=".count))
            return CLIProtocol.isBundleIdentifier(value) ? value : nil
        }
        return nil
    }
}

// MARK: - Wire helper

/// A key of any name, so that a decoder sees every field a message has (as `HelperPolicy`'s own).
struct UpdateWireKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }

    /// Exactly these fields, no more, no fewer.
    static func expect(_ names: [String], in container: KeyedDecodingContainer<UpdateWireKey>) throws {
        guard Set(container.allKeys.map(\.stringValue)) == Set(names) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: container.codingPath,
                                                                    debugDescription: "unexpected or missing field"))
        }
    }
}
