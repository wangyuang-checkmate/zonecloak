import CryptoKit
import Darwin
import Foundation
import ZCCore

// The updater's network and its folder (0.4.0), as the agent's own user. Every decision is in
// ZCCore (`UpdateCoordinator`, `UpdatePolicy`, `UpdateTransportRules`); this only fetches what it is
// told, where the rules allow, and keeps the files in the one folder the helper takes them from.

/// The updates folder (`UpdatePaths.directory`): made when missing, believed only as a real
/// directory of this user's that nobody else can enter, and emptied before a download and after
/// a result. Nothing here follows a link: the folder itself is looked at with `lstat`, files are
/// created with `O_EXCL | O_NOFOLLOW` and removed with `unlink`, which removes a link and never
/// what it points at.
public enum UpdateDownloads {
    /// The folder, ready to write into; `nil` when it is not (not ours, a link, not a directory).
    public static func prepare(userHome: String) -> String? {
        let directory = UpdatePaths.directory(userHome: userHome)
        let parent = (directory as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: parent) {
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        if mkdir(directory, 0o700) != 0 && errno != EEXIST { return nil }
        var info = Darwin.stat()
        guard lstat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return nil }
        if (info.st_mode & 0o077) != 0, chmod(directory, 0o700) != 0 { return nil }
        return directory
    }

    /// Removes every file in the folder but those named in `keeping`. A folder that is not ours is
    /// left alone.
    public static func clear(userHome: String, keeping: Set<String> = []) {
        let directory = UpdatePaths.directory(userHome: userHome)
        var info = Darwin.stat()
        guard lstat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where !keeping.contains(name) {
            _ = unlink(directory + "/" + name)
        }
    }

    /// A new, empty file of this name in the folder, 0600, for writing: what was there under the
    /// name is removed first. `nil` when the folder is not usable or the file cannot be made.
    static func create(_ name: String, userHome: String) -> (path: String, handle: FileHandle)? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != "..", let directory = prepare(userHome: userHome) else { return nil }
        let path = directory + "/" + name
        _ = unlink(path)
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        return (path, FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
    }

    /// The size and lowercase hexadecimal SHA-256 of a file of ours, read in pieces (an archive is
    /// up to `UpdateLimits.zipBytes`) without following a link; `nil` when it is not a regular
    /// file of this user's or is longer than `cap`.
    public static func measure(_ path: String, cap: Int) -> (bytes: Int, sha256: String)? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_size >= 0, info.st_size <= off_t(cap) else { return nil }
        guard let digest = hash(handle, cap: cap) else { return nil }
        return (digest.bytes, digest.sha256)
    }

    /// The SHA-256 of what a handle reads to its end, at most `cap` bytes (`nil` past it, or on an
    /// error). CryptoKit's streaming hash: ZCCore's is written for clarity, not for 64 MiB.
    public static func hash(_ handle: FileHandle, cap: Int) -> (bytes: Int, sha256: String, digest: [UInt8])? {
        var hasher = CryptoKit.SHA256()
        var total = 0
        while true {
            // The end of the file reads as empty data or as none ([unverified] which); a failed
            // read throws.
            let read: Data?
            do {
                read = try handle.read(upToCount: 1 << 20)
            } catch {
                return nil
            }
            guard let chunk = read, !chunk.isEmpty else { break }
            total += chunk.count
            guard total <= cap else { return nil }
            hasher.update(data: chunk)
        }
        let digest = Array(hasher.finalize())
        return (total, digest.map { String(format: "%02x", $0) }.joined(), digest)
    }
}

/// `UpdateFetching` over HTTPS (`CappedSession`): an ephemeral session as `ExitTransport`'s (no
/// cookies, no cache, no stored credentials) with the updater's fixed User-Agent that names
/// nothing but the product, the address held to `UpdateTransportRules` both as text and as the
/// system's own parser reads it, before the request and at every redirect, at most
/// `UpdateTransportRules.maxRedirects` of them, and at most the request's cap of bytes taken.
/// Answers on the main queue (the agent's thread), exactly once.
public final class UpdateTransport: UpdateFetching {
    private let session: CappedSession
    private let userHome: String

    public init(userHome: String) {
        self.userHome = userHome
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // A fixed language: CFNetwork would otherwise add the user's preferred languages. [unverified on CI:
        // the headers actually sent.]
        configuration.httpAdditionalHeaders = ["User-Agent": UpdateTransportRules.userAgent, "Accept": "*/*", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        configuration.waitsForConnectivity = false
        session = CappedSession(configuration: configuration)
    }

    /// Both readings of an address must allow it: the text (`allows(_:)`), and the parts the
    /// system's parser finds in it (`allows(scheme:host:port:user:password:)`).
    static func allows(_ url: URL) -> Bool {
        guard UpdateTransportRules.allows(url.absoluteString),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return UpdateTransportRules.allows(scheme: parts.scheme, host: parts.host, port: parts.port, user: parts.user,
                                           password: parts.password)
    }

    public func fetch(_ request: UpdateFetchRequest, completion: @escaping (Result<UpdateFetched, UpdateFetchError>) -> Void) {
        func answer(_ result: Result<UpdateFetched, UpdateFetchError>) {
            DispatchQueue.main.async { completion(result) }
        }
        guard UpdateTransportRules.allows(request.url), let url = URL(string: request.url), UpdateTransport.allows(url) else {
            return answer(.failure(.notAllowed))
        }
        // Every redirect: counted, and held to both readings of the rules.
        let redirects = Counter()
        let redirect: (URL) -> Bool = { target in
            redirects.increment() <= UpdateTransportRules.maxRedirects && UpdateTransport.allows(target)
        }
        // Never more than the largest file the updater takes, whatever a manifest said.
        let cap = min(request.cap, UpdateLimits.zipBytes)
        switch request.destination {
        case .memory:
            session.get(url, cap: cap, redirect: redirect) { result in
                answer(result.map { UpdateFetched.bytes($0) }.mapError(UpdateTransport.error))
            }
        case .file(let name):
            // Before a download: only this file and its partner (the archive and its provenance
            // bundle) may stay in the folder; what is under this name is replaced.
            UpdateDownloads.clear(userHome: userHome, keeping: [name, UpdateTransport.partner(of: name)])
            guard let file = UpdateDownloads.create(name, userHome: userHome) else { return answer(.failure(.file)) }
            session.get(url, cap: cap, into: file.handle, redirect: redirect) { result in
                try? file.handle.close()
                switch result {
                case .failure(let failure):
                    _ = unlink(file.path)
                    answer(.failure(UpdateTransport.error(failure)))
                case .success:
                    guard let measured = UpdateDownloads.measure(file.path, cap: cap) else {
                        _ = unlink(file.path)
                        return answer(.failure(.file))
                    }
                    answer(.success(.file(name: name, bytes: measured.bytes, sha256: measured.sha256)))
                }
            }
        }
    }

    /// The other file of a download: the archive's provenance bundle, or the bundle's archive.
    static func partner(of name: String) -> String {
        let suffix = ".sigstore.json"
        return name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : UpdateManifest.bundleName(forZipName: name)
    }

    static func error(_ failure: CappedSession.Failure) -> UpdateFetchError {
        switch failure {
        case .timeout, .unreachable: return .network
        case .http: return .status
        case .tooLarge: return .tooLarge
        case .redirectRefused: return .notAllowed
        case .file: return .file
        }
    }
}

/// A count kept across the session's delegate queue.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
