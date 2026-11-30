import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The tool's own files, and the request channel between the command line and the running app.
///
///     <home>/config.json     rules and settings
///     <home>/state.json      ledger, intents, epochs, verification cache
///     <home>/manifest.json   every change made outside this directory, with what it replaced
///     <home>/state.lock      held by the one process that may write the three files above
///     <home>/inbox/          requests from the command line, one file each
///     <home>/outbox/         the app's answers
///     <home>/canary/         result files of the self-check
///     <home>/logs/
///
/// The directory is private to the user (0700) and every file in it is 0600. Unlike the rest of
/// ZCCore this type touches the file system; it uses nothing beyond Foundation and POSIX so that
/// it can be tested on Linux.
public final class Store {
    public let home: URL
    private var lockDescriptor: Int32 = -1

    public init(home: URL) {
        self.home = home
    }

    /// `ZC_HOME` when set (CI uses it to isolate runs), otherwise the usual place under the home directory.
    public static func defaultHome(environment: [String: String], homeDirectory: String) -> URL {
        if let override = environment["ZC_HOME"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library/Application Support/ZoneCloak", isDirectory: true)
    }

    public var configURL: URL { home.appendingPathComponent("config.json") }
    public var stateURL: URL { home.appendingPathComponent("state.json") }
    public var manifestURL: URL { home.appendingPathComponent("manifest.json") }
    public var lockURL: URL { home.appendingPathComponent("state.lock") }
    public var inboxURL: URL { home.appendingPathComponent("inbox", isDirectory: true) }
    public var outboxURL: URL { home.appendingPathComponent("outbox", isDirectory: true) }
    public var canaryURL: URL { home.appendingPathComponent("canary", isDirectory: true) }
    public var logsURL: URL { home.appendingPathComponent("logs", isDirectory: true) }

    public enum StoreError: Error, Equatable {
        case cannotCreate(String)
        case cannotWrite(String)
    }

    /// Creates the directories. Safe to call every time.
    public func prepare() throws {
        for directory in [home, inboxURL, outboxURL, canaryURL, logsURL] {
            if mkdir(directory.path, 0o700) != 0 && errno != EEXIST {
                // The parent may be missing on a fresh account ("Application Support" always exists, ZC_HOME may not).
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                } catch {
                    throw StoreError.cannotCreate(directory.lastPathComponent)
                }
            }
            // The directories inside are this user's own, and never a link to somewhere else:
            // files in them are removed by name. (The home itself may be a link; people move it.)
            var info = stat()
            if directory != home {
                guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
                    throw StoreError.cannotCreate(directory.lastPathComponent)
                }
            }
            chmod(directory.path, 0o700)
        }
    }

    // MARK: The single-writer lock

    /// Who holds the lock: the running app, or a command-line `restore` done while the app is not running.
    public enum LockRole: String, Sendable {
        case app
        case restore
    }

    /// Takes the lock, trying again for up to `seconds`. The lock belongs to this process until
    /// `releaseLock()` or exit, and the lock file says who holds it.
    ///
    /// The wait matters at start-up: a command line that is only checking whether the app runs
    /// holds the lock for an instant, and an app that gave up on the first failure would not start.
    public func acquireLock(role: LockRole = .app, waitingUpTo seconds: Double = 0,
                            sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        var waited = 0.0
        while true {
            if tryLock(role: role, pid: getpid()) { return true }
            if waited >= seconds { return false }
            sleep(0.1)
            waited += 0.1
        }
    }

    /// One attempt. On success the lock file says who holds it.
    private func tryLock(role: LockRole, pid: Int32) -> Bool {
        if lockDescriptor >= 0 { return true }
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)      // never inherited by the apps the tool starts
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return false
        }
        let note = Array("\(role.rawValue) \(pid)\n".utf8)
        _ = ftruncate(descriptor, 0)
        _ = note.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        lockDescriptor = descriptor
        return true
    }

    // MARK: Starting as the app

    /// How this instance of the app came to be started.
    public enum StartOrigin: Sendable {
        /// By a person, by the login item, or by an installer putting an old version back.
        case plain
        /// By the command line, to answer a request it has just put into the inbox.
        case commandLine
    }

    public enum StartOutcome: Equatable, Sendable {
        /// This process holds the lock and is the app.
        case run
        /// Started to answer a command, and no command is waiting: another instance has answered
        /// it since, or whoever asked has given up.
        case nothingToAnswer
        /// A running app holds the lock.
        case appAlreadyRuns(pid: Int32)
        /// Somebody held the lock for as long as a start waits.
        case lockBusy
    }

    /// How long a start waits for a holder that is not a running app: a command line that is
    /// only looking whether the app runs (an instant), or one that is restoring (longer).
    static let startPatience = 3.0
    static let restorePatience = 30.0

    /// What a starting app does about the lock.
    ///
    /// The command line starts the app as a new instance each time it finds the lock free, so two
    /// instances can come up for one command, and one of them may come up late. Neither may end
    /// as a second app, and neither may take over when the first one quits:
    /// - a start that finds a running app holding the lock (the note names an app that is alive,
    ///   at two looks in a row) leaves at once instead of waiting for it;
    /// - a start made for a command that finds no command waiting leaves, even with the lock free.
    /// A holder that is not a running app is waited for, as before.
    public func beginAppStart(origin: StartOrigin, now: () -> Timestamp, pid: Int32 = getpid(),
                              isAlive: (Int32) -> Bool = Store.isAlive,
                              sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> StartOutcome {
        var waited = 0.0
        var sightings = 0
        while true {
            if tryLock(role: .app, pid: pid) {
                if origin == .commandLine, !hasPendingRequest(now: now()) {
                    releaseLock()
                    return .nothingToAnswer
                }
                return .run
            }
            var limit = Store.startPatience
            if let holder = lockHolder(), holder.pid != pid, isAlive(holder.pid) {
                switch holder.role {
                case .app:
                    // One look is not proof: the note may be an old one, about a process whose
                    // number is in use again, while somebody holds the lock for an instant.
                    sightings += 1
                    if sightings >= 2 { return .appAlreadyRuns(pid: holder.pid) }
                case .restore:
                    sightings = 0
                    limit = Store.restorePatience
                }
            } else {
                sightings = 0
            }
            if waited >= limit - 0.05 { return .lockBusy }
            sleep(0.1)
            waited += 0.1
        }
    }

    /// Whether a process with this number exists (also one of another user).
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Whether some process holds the lock right now. Takes it for an instant to find out.
    public func isLocked() -> Bool {
        if holdsLock { return true }
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            flock(descriptor, LOCK_UN)
            return false
        }
        return true
    }

    /// What the lock file says about its holder. Advisory: for messages and for deciding how long to wait.
    public func lockHolder() -> (role: LockRole, pid: Int32)? {
        guard let data = readOwnFile(lockURL, limit: 64), let text = String(data: data, encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, let role = LockRole(rawValue: parts[0]), let pid = Int32(parts[1]) else { return nil }
        return (role, pid)
    }

    public func releaseLock() {
        guard lockDescriptor >= 0 else { return }
        flock(lockDescriptor, LOCK_UN)
        close(lockDescriptor)
        lockDescriptor = -1
    }

    /// This process is the one writer: it holds the lock, and the file it holds it on is still
    /// the lock file of the state directory.
    public var holdsLock: Bool { lockDescriptor >= 0 && !lostTheLockFile }

    /// Whether there is a state directory at the path right now (the one this store was made
    /// for, or one that somebody made anew after it was removed).
    public var homeIsThere: Bool {
        var info = stat()
        return lstat(home.path, &info) == 0
    }

    /// The lock is on a file. When the state directory is deleted, and perhaps made anew by a
    /// command line, that file has no name any more: somebody else can lock the new one, and
    /// this process is no longer the one writer. Always `false` for a store that holds no lock.
    public var lostTheLockFile: Bool {
        guard lockDescriptor >= 0 else { return false }
        var held = stat()
        var named = stat()
        guard fstat(lockDescriptor, &held) == 0 else { return true }
        guard lstat(lockURL.path, &named) == 0 else { return true }
        return held.st_ino != named.st_ino || held.st_dev != named.st_dev
    }

    deinit { releaseLock() }

    // MARK: Atomic files

    /// Writes through a temporary file in the same directory and renames it into place, so a
    /// reader never sees half a file and a crash leaves the previous version.
    func writeAtomically(_ data: Data, to url: URL) throws {
        // A process whose state directory was deleted under it writes nothing more: the
        // directory at that path may be a new one that belongs to another instance by now.
        guard !lostTheLockFile else { throw StoreError.cannotWrite(url.lastPathComponent) }
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        // Never through something that is already there under the temporary name: a leftover
        // of a run that died, or a link somebody planted.
        unlink(temporary.path)
        let descriptor = open(temporary.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw StoreError.cannotWrite(url.lastPathComponent) }
        var ok = true
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { ok = false; break }
                offset += written
            }
        }
        close(descriptor)
        guard ok, rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            throw StoreError.cannotWrite(url.lastPathComponent)
        }
    }

    /// Reads a file of ours, refusing anything that is not a plain file owned by this user.
    ///
    /// The file is opened first — without following a link and without blocking, so that a FIFO
    /// planted under this name cannot hang the caller — and then judged by what was actually
    /// opened, not by what the path named a moment earlier.
    func readOwnFile(_ url: URL, limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              Int(info.st_size) <= limit else { return nil }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 { return nil }
            if count == 0 { break }
            data.append(contentsOf: chunk[0..<count])
            if data.count > limit { return nil }
        }
        return data
    }

    /// A file that cannot be decoded is moved aside rather than overwritten, so nothing is lost silently.
    private func setAside(_ url: URL, now: Timestamp) {
        _ = rename(url.path, asideURL(for: url, now: now).path)
    }

    private func asideURL(for url: URL, now: Timestamp) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).unreadable-\(Int(now))")
    }

    /// Keeps the configuration file as it is under the name of a file set aside. For a file that
    /// could be read but held entries the tool cannot use: the next save leaves them out, and
    /// what the user wrote should not be gone with that.
    public func keepConfigAsLoaded(now: Timestamp) {
        guard let data = readOwnFile(configURL, limit: Store.fileLimit) else { return }
        try? writeAtomically(data, to: asideURL(for: configURL, now: now))
    }

    private static let fileLimit = 4 * 1024 * 1024

    public enum Loaded<T> {
        case missing
        case value(T)
        /// The file was there but could not be used; it was moved aside under this name.
        case unreadable
    }

    private func load<T: Decodable>(_ type: T.Type, _ url: URL, now: Timestamp) -> Loaded<T> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = readOwnFile(url, limit: Store.fileLimit),
              let value = try? StateCoding.decode(type, from: data) else {
            setAside(url, now: now)
            return .unreadable
        }
        return .value(value)
    }

    public func loadConfig(now: Timestamp) -> Loaded<Config> {
        let loaded = load(Config.self, configURL, now: now)
        if case .value(let config) = loaded, config.schemaVersion != Config.currentSchema {
            // Written by a newer version: not interpreted.
            setAside(configURL, now: now)
            return .unreadable
        }
        return loaded
    }

    public func saveConfig(_ config: Config) throws {
        try writeAtomically(try StateCoding.encode(config), to: configURL)
    }

    public func loadState(now: Timestamp) -> Loaded<EngineState> {
        switch load(PersistedState.self, stateURL, now: now) {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .value(let persisted):
            guard let state = EngineState(persisted: persisted) else {
                setAside(stateURL, now: now)
                return .unreadable
            }
            return .value(state)
        }
    }

    public func saveState(_ state: EngineState) throws {
        try writeAtomically(try StateCoding.encode(state.persisted), to: stateURL)
    }

    public func loadManifest(now: Timestamp) -> Loaded<Manifest> {
        load(Manifest.self, manifestURL, now: now)
    }

    public func saveManifest(_ manifest: Manifest) throws {
        try writeAtomically(try StateCoding.encode(manifest), to: manifestURL)
    }

    // MARK: Requests (app side)

    public struct Rejected: Equatable {
        public var fileName: String
        public var reason: String
        /// The request id, when the file at least had the name of a request: somebody may be waiting for an answer.
        public var id: String?
    }

    /// Reads and removes every request waiting in the inbox. Files that are not requests — wrong
    /// name, not a plain file of this user, too large, malformed, stale — are removed unanswered
    /// and reported, never interpreted.
    /// Whether the inbox holds a request that `takeRequests` would hand to the app. Nothing is
    /// taken and nothing is removed.
    public func hasPendingRequest(now: Timestamp) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inboxURL.path)) ?? []
        for name in names where CLIProtocol.isRequestFileName(name) {
            guard let data = readOwnFile(inboxURL.appendingPathComponent(name), limit: CLIProtocol.maxRequestBytes),
                  let request = try? CLIProtocol.decode(data, now: now),
                  CLIProtocol.fileName(for: request.id).lowercased() == name.lowercased() else { continue }
            return true
        }
        return false
    }

    public func takeRequests(now: Timestamp) -> (requests: [CLIRequest], rejected: [Rejected]) {
        var requests: [CLIRequest] = []
        var rejected: [Rejected] = []
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: inboxURL.path)) ?? []).sorted()
        for name in names {
            let url = inboxURL.appendingPathComponent(name)
            guard CLIProtocol.isRequestFileName(name) else {
                // A writer's temporary file is left alone while it is fresh, and it may be gone
                // by now, renamed to its final name; anything else goes.
                guard let age = age(of: url, now: now) else { continue }
                if name.hasPrefix("."), age < CLIProtocol.maxAgeSeconds { continue }
                unlink(url.path)
                rejected.append(Rejected(fileName: name, reason: "not a request file", id: nil))
                continue
            }
            let id = String(name.dropLast(5))
            let data = readOwnFile(url, limit: CLIProtocol.maxRequestBytes)
            unlink(url.path)
            guard let data = data else {
                rejected.append(Rejected(fileName: name, reason: "not a plain file of this user, or too large", id: id))
                continue
            }
            do {
                let request = try CLIProtocol.decode(data, now: now)
                guard CLIProtocol.fileName(for: request.id).lowercased() == name.lowercased() else {
                    rejected.append(Rejected(fileName: name, reason: "id does not match the file name", id: id))
                    continue
                }
                requests.append(request)
            } catch {
                rejected.append(Rejected(fileName: name, reason: String(describing: error), id: id))
            }
        }
        return (requests.sorted { $0.createdAt < $1.createdAt }, rejected)
    }

    private func age(of url: URL, now: Timestamp) -> Double? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        #if canImport(Darwin)
        let modified = Double(info.st_mtimespec.tv_sec)
        #else
        let modified = Double(info.st_mtim.tv_sec)
        #endif
        return now - modified
    }

    public func respond(_ response: CLIResponse) throws {
        guard CLIProtocol.isUUID(response.id) else { throw StoreError.cannotWrite("outbox") }
        let url = outboxURL.appendingPathComponent(CLIProtocol.fileName(for: response.id))
        try writeAtomically(try JSONEncoder().encode(response), to: url)
    }

    /// Answers nobody collected are removed after a while.
    public func sweepOutbox(now: Timestamp, olderThan seconds: Double = 300) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: outboxURL.path)) ?? [] {
            let url = outboxURL.appendingPathComponent(name)
            if let age = age(of: url, now: now), age > seconds { unlink(url.path) }
        }
    }

    // MARK: Requests (command-line side)

    /// Drops a request into the inbox: written under a name the app ignores, then renamed.
    public func submit(_ request: CLIRequest) throws {
        let data = try CLIProtocol.encode(request)
        let final = inboxURL.appendingPathComponent(CLIProtocol.fileName(for: request.id))
        let temporary = inboxURL.appendingPathComponent(".\(request.id).tmp")
        let descriptor = open(temporary.path, O_CREAT | O_WRONLY | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw StoreError.cannotWrite("inbox") }
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        close(descriptor)
        guard written == data.count, rename(temporary.path, final.path) == 0 else {
            unlink(temporary.path)
            throw StoreError.cannotWrite("inbox")
        }
    }

    /// The answer to a request, removed from the outbox once read. `nil` while there is none yet.
    public func takeResponse(id: String) -> CLIResponse? {
        guard CLIProtocol.isUUID(id) else { return nil }
        let url = outboxURL.appendingPathComponent(CLIProtocol.fileName(for: id))
        guard let data = readOwnFile(url, limit: 1024 * 1024),
              let response = try? JSONDecoder().decode(CLIResponse.self, from: data), response.id == id else { return nil }
        unlink(url.path)
        return response
    }

    /// Removes a request nobody picked up (the command line gave up waiting).
    /// Whether a request sent with `submit` is still waiting in the inbox: no app has taken it.
    public func hasRequest(id: String) -> Bool {
        guard CLIProtocol.isUUID(id) else { return false }
        var info = stat()
        return lstat(inboxURL.appendingPathComponent(CLIProtocol.fileName(for: id)).path, &info) == 0
    }

    @discardableResult
    public func withdraw(id: String) -> Bool {
        guard CLIProtocol.isUUID(id) else { return false }
        return unlink(inboxURL.appendingPathComponent(CLIProtocol.fileName(for: id)).path) == 0
    }
}
