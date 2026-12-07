import Foundation

// The update channel as the agent reads it (0.4.0), the decisions only: the macOS layer makes the
// requests (`UpdateFetching`).
//
// - After a release has passed its checks, CI writes `stable.json` to the branch `updates` of the
//   repository the build came from. The agent reads it from raw.githubusercontent.com. The
//   manifest is NOT trusted: it only says that a version exists. What is installed is decided by
//   the root helper, from the archive's provenance and from the bundle itself (`HelperUpdate`).
// - The manifest names no address. Where the archive and its provenance bundle are is DERIVED
//   from the repository, the version and the archive's name, each of a narrow form, so a manifest
//   somebody else wrote cannot send the agent anywhere but to this repository's releases.
// - Every request, and every redirect it is answered with, goes to one of four hosts of GitHub's
//   over https, without credentials, a port or an address in place of a name
//   (`UpdateTransportRules`). Every answer has a size it may not pass: the transport stops reading
//   one byte past it.
// - Nothing identifies the Mac: the requests carry a fixed User-Agent and nothing else of ours.

/// The sizes nothing of an update may pass.
public enum UpdateLimits {
    /// The channel's manifest.
    public static let manifestBytes = 16 * 1024
    /// The provenance bundle (`<archive>.sigstore.json`).
    public static let bundleBytes = 64 * 1024
    /// The archive, whatever the manifest says.
    public static let zipBytes = 64 * 1024 * 1024
    /// The helper's marker of an update under way.
    public static let markerBytes = 1024
    /// The result file the update job writes.
    public static let resultBytes = 2 * 1024
}

/// Where the build came from: "owner/name" of a repository on GitHub, as the app's Info.plist
/// states it (`ZCRepository`, filled in when the app is packaged, never written in the source).
/// The two names go into addresses, so nothing but plain names is one
/// (`WindowModel.releasesAddress` holds the rule).
public struct UpdateRepository: Equatable, Sendable, CustomStringConvertible {
    public let name: String

    public init?(_ text: String?) {
        guard let text = text, WindowModel.releasesAddress(repository: text) != nil else { return nil }
        name = text
    }

    public var description: String { "a repository" }
}

/// What the channel says is published. Nothing in it is believed: it is where the agent looks,
/// not what the helper installs.
public struct UpdateManifest: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    /// The only schema this version reads. A manifest of another schema is not read at all: what
    /// its fields mean is not known here.
    public static let schema = 1

    public let version: ReleaseVersion
    /// The archive's file name: `ZoneCloak-<version>-<builder>.zip`.
    public let zipName: String
    /// SHA-256 of the archive, 64 lowercase hexadecimal digits.
    public let zipSHA256: String
    public let zipBytes: Int
    /// The oldest macOS the version runs on.
    public let minimumSystem: SystemVersion

    public init?(version: ReleaseVersion, zipName: String, zipSHA256: String, zipBytes: Int, minimumSystem: SystemVersion) {
        guard UpdateManifest.version(ofZipName: zipName) == version, UpdateManifest.isSHA256(zipSHA256),
              zipBytes > 0, zipBytes <= UpdateLimits.zipBytes else { return nil }
        self.version = version
        self.zipName = zipName
        self.zipSHA256 = zipSHA256
        self.zipBytes = zipBytes
        self.minimumSystem = minimumSystem
    }

    /// The manifest as CI writes it:
    ///
    ///     {"schema": 1, "version": "0.4.1", "zip": "ZoneCloak-0.4.1-macos15.zip",
    ///      "sha256": "<64 hex>", "size": 12345678, "minimumSystem": "15.0"}
    ///
    /// Strict: at most `UpdateLimits.manifestBytes`, a JSON object, schema 1, every field there and
    /// of its type, the archive's name of the one form and naming the manifest's own version. Keys
    /// this version does not know are passed over, so that a later schema-1 manifest may say more.
    public static func parse(_ data: Data) -> UpdateManifest? {
        guard data.count <= UpdateLimits.manifestBytes, let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.schema == schema, let version = ReleaseVersion(wire.version),
              let system = SystemVersion(wire.minimumSystem) else { return nil }
        return UpdateManifest(version: version, zipName: wire.zip, zipSHA256: wire.sha256, zipBytes: wire.size, minimumSystem: system)
    }

    private struct Wire: Codable {
        var schema: Int
        var version: String
        var zip: String
        var sha256: String
        var size: Int
        var minimumSystem: String
    }

    // Kept between runs in the same form the channel has, and read back by the same rules: a
    // state file somebody edited gets no further than a manifest somebody forged.
    public init(from decoder: Decoder) throws {
        let wire = try Wire(from: decoder)
        guard wire.schema == UpdateManifest.schema, let version = ReleaseVersion(wire.version),
              let system = SystemVersion(wire.minimumSystem),
              let made = UpdateManifest(version: version, zipName: wire.zip, zipSHA256: wire.sha256, zipBytes: wire.size,
                                        minimumSystem: system) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "not a manifest"))
        }
        self = made
    }

    public func encode(to encoder: Encoder) throws {
        try Wire(schema: UpdateManifest.schema, version: version.description, zip: zipName, sha256: zipSHA256, size: zipBytes,
                 minimumSystem: minimumSystem.description).encode(to: encoder)
    }

    /// The manifest as the channel carries it (`stable.json`): what `zonecloak release-manifest`
    /// prints and CI pushes to the `updates` branch. This and `parse` are the one definition of
    /// the format; whatever this writes, `parse` reads back as the same manifest. Keys sorted, one
    /// per line, a newline at the end: the file is read by people too, and two runs over the same
    /// archive give the same bytes.
    public func encoded() -> Data {
        let wire = Wire(schema: UpdateManifest.schema, version: version.description, zip: zipName, sha256: zipSHA256, size: zipBytes,
                        minimumSystem: minimumSystem.description)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(wire) else { return Data() }
        data.append(0x0A)
        return data
    }

    /// 64 lowercase hexadecimal digits: the one way a digest is written here.
    public static func isSHA256(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// The version an archive's name states: `ZoneCloak-<version>-<builder>.zip`, the builder one
    /// to twelve lowercase letters and digits (`^ZoneCloak-<version>-[a-z0-9]{1,12}\.zip$`). `nil`
    /// for any other name. The name becomes a file name and the end of an address: this form has
    /// no "/", no "..", no space and nothing a shell or an address reads specially.
    public static func version(ofZipName name: String) -> ReleaseVersion? {
        let prefix = "ZoneCloak-"
        let ending = ".zip"
        guard name.utf8.count <= 80, name.hasPrefix(prefix), name.hasSuffix(ending) else { return nil }
        let middle = name.dropFirst(prefix.count).dropLast(ending.count)
        guard let dash = middle.lastIndex(of: "-") else { return nil }
        let builder = middle[middle.index(after: dash)...].utf8
        guard (1...12).contains(builder.count),
              builder.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }) else { return nil }
        return ReleaseVersion(String(middle[..<dash]))
    }

    /// The name of the provenance bundle that belongs to an archive.
    public static func bundleName(forZipName name: String) -> String { name + ".sigstore.json" }

    public var bundleName: String { UpdateManifest.bundleName(forZipName: zipName) }

    public var description: String { "manifest (version \(version), \(zipBytes) bytes)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The three addresses the updater ever asks for, each made from the repository and a manifest
/// that passed `UpdateManifest`'s rules. No address is taken from anywhere else.
public enum UpdateChannel {
    /// The branch CI writes the manifest to, and the manifest's name there.
    public static let branch = "updates"
    public static let manifestName = "stable.json"

    public static func manifestURL(_ repository: UpdateRepository) -> String {
        "https://raw.githubusercontent.com/\(repository.name)/\(branch)/\(manifestName)"
    }

    public static func zipURL(_ repository: UpdateRepository, _ manifest: UpdateManifest) -> String {
        "https://github.com/\(repository.name)/releases/download/v\(manifest.version)/\(manifest.zipName)"
    }

    public static func bundleURL(_ repository: UpdateRepository, _ manifest: UpdateManifest) -> String {
        zipURL(repository, manifest) + ".sigstore.json"
    }
}

/// What the transport may talk to, as a pure rule: asked for the first address of a request and
/// again for every redirect, before anything is sent there.
public enum UpdateTransportRules {
    /// GitHub's hosts for the three files: the release page's download address, the raw file of
    /// the `updates` branch, and the two stores a release download is redirected to.
    public static let hosts = ["github.com", "raw.githubusercontent.com", "objects.githubusercontent.com",
                               "release-assets.githubusercontent.com"]
    /// What every request says about its sender, and all it says: no version, no system, no
    /// identifier. The transport sets no cookie, no cache and no other header of ours, and uses a
    /// session that keeps nothing.
    public static let userAgent = "ZoneCloak"
    /// The longest address taken (a redirect to a store carries a signed query).
    public static let maxURLBytes = 4096
    /// The most redirects one request follows.
    public static let maxRedirects = 5

    /// Whether an address, as text, may be asked: `https://<one of the hosts>/…` and nothing else.
    /// Read by hand, not by a URL parser: parsers disagree on what the host of an odd address is
    /// ("https://github.com\@evil.example/", "https://github.com%2f@evil.example/"), and this rule
    /// must not depend on which one the system has. So the text is held to a form no parser can
    /// read two ways:
    /// - the scheme `https://`, in lower case;
    /// - then the host, which runs to the first "/" and must be one of the four names exactly, in
    ///   lower case: no user or password before it ("@"), no port after it (":"), no dot at its
    ///   end, no address in place of a name;
    /// - then a path starting with "/", made of visible ASCII only, with no backslash and no "@".
    public static func allows(_ url: String) -> Bool {
        let scheme = "https://"
        // Compared byte by byte: what counts as "the same text" to a string comparison is one more
        // thing parsers need not agree on.
        guard url.utf8.count <= maxURLBytes, url.utf8.starts(with: scheme.utf8) else { return false }
        let rest = url.utf8.dropFirst(scheme.utf8.count)
        guard let slash = rest.firstIndex(of: 47) else { return false }
        guard let host = String(rest[..<slash]), hosts.contains(host) else { return false }
        return rest[slash...].allSatisfy { $0 > 0x20 && $0 < 0x7F && $0 != 92 && $0 != 64 }
    }

    /// The same question about the parts the system's own parser found in the address it is about
    /// to ask (`URLComponents`): both must agree before a request leaves, the text and the parts.
    public static func allows(scheme: String?, host: String?, port: Int?, user: String?, password: String?) -> Bool {
        guard scheme == "https", let host = host, hosts.contains(host) else { return false }
        return port == nil && user == nil && password == nil
    }
}

// MARK: - Fetching

/// One request of the updater, for the macOS layer to make.
public struct UpdateFetchRequest: Equatable, Sendable, CustomStringConvertible {
    public enum Destination: Equatable, Sendable {
        /// The answer's bytes, handed back (the manifest).
        case memory
        /// The answer written to a file of this name in the agent's updates folder
        /// (`UpdatePaths.directory`), replacing what was there. The name is one of the two forms
        /// `UpdateManifest` gives.
        case file(name: String)
    }

    /// An address that passed `UpdateTransportRules.allows`.
    public let url: String
    /// The most bytes the answer may have. The transport reads at most one byte more, and then
    /// stops with `.tooLarge`: an answer is never read to its end just to find it too long.
    public let cap: Int
    public let destination: Destination

    /// `nil` for an address the transport may not ask, or a limit that is none.
    public init?(url: String, cap: Int, destination: Destination) {
        guard UpdateTransportRules.allows(url), cap > 0 else { return nil }
        if case .file(let name) = destination {
            guard UpdateManifest.version(ofZipName: name) != nil
                    || (name.hasSuffix(".sigstore.json")
                        && UpdateManifest.version(ofZipName: String(name.dropLast(".sigstore.json".count))) != nil) else { return nil }
        }
        self.url = url
        self.cap = cap
        self.destination = destination
    }

    public var description: String {
        switch destination {
        case .memory: return "fetch at most \(cap) bytes"
        case .file: return "fetch at most \(cap) bytes into a file"
        }
    }
}

/// What a request gave.
public enum UpdateFetched: Equatable, Sendable {
    case bytes(Data)
    /// The file was written. `sha256` is the digest of exactly the bytes written, 64 lowercase
    /// hexadecimal digits, taken while writing.
    case file(name: String, bytes: Int, sha256: String)
}

/// Why a request gave nothing: a closed set, and nothing of the answer or the address in it.
public enum UpdateFetchError: String, Error, Equatable, Sendable, CaseIterable {
    /// The address, or one it was redirected to, is not one the rules allow; or too many redirects.
    case notAllowed
    /// The answer is longer than the request's limit.
    case tooLarge
    /// The server answered with something other than 200.
    case status
    /// No connection, no answer in time, a connection that broke.
    case network
    /// The file could not be written.
    case file
}

/// The unprivileged transport, as the macOS layer provides it. It follows the rules above and
/// nothing else is asked of it: what was fetched is judged by the agent, and then by the helper.
/// The completion comes exactly once, on the agent's thread; it may come at once.
public protocol UpdateFetching: AnyObject {
    func fetch(_ request: UpdateFetchRequest, completion: @escaping (Result<UpdateFetched, UpdateFetchError>) -> Void)
}

/// Where the agent keeps what it downloaded, and the only place the helper takes an update from.
public enum UpdatePaths {
    /// The owner's updates folder. Always under the home folder itself: the helper works the path
    /// out from the owner it serves and takes no other (`UpdateSubmission`).
    public static func directory(userHome: String) -> String {
        userHome + "/Library/Application Support/ZoneCloak/updates"
    }
}
