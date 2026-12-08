import Darwin
import Foundation
import ZCCore

/// The helper's files, which only root may write and (but for the public pin) only root may read.
///
/// Rules (review: installer-reads-user-controlled-paths, H1's rootOnlyText):
/// - The helper's directory and every file it reads there must be root's, not writable by group
///   or others, and no symbolic link; anything else counts as absent (and the directory as
///   unusable: the helper does not run on it).
/// - Files are opened without following a final link, checked again on the open descriptor, and
///   read up to a bound.
/// - Writes go to a new file next to the target (0600, O_EXCL), are flushed, and replace the
///   target by rename: a reader sees the old file or the new one, never half of either.
/// - The record has one writer at a time: the running helper holds `HelperNames.lockFile` for its
///   whole life, `admin` while it edits the record itself.
enum RootFiles {
    /// No file of the helper's is larger than this.
    static let maxBytes = 4 << 20

    /// Whether `path` is a directory of root's, 0700 or tighter for others, and no link.
    static func isRootDirectory(_ path: String) -> Bool {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_uid == 0 && (info.st_mode & S_IFMT) == S_IFDIR && (info.st_mode & 0o022) == 0
    }

    /// Creates the helper's directories when they are missing (root:wheel 0700) and checks them.
    /// `false` when one exists in another form (another owner, writable by others, a link): the
    /// helper must not run on files somebody else could have put there.
    static func prepareDirectories() -> Bool {
        // The update folder (0.4.0) lies inside the data folder, so it comes after it.
        for path in [HelperNames.dataDirectory, HelperNames.logDirectory, HelperNames.adminDirectory, HelperUpdate.stageDirectory] {
            var info = Darwin.stat()
            if lstat(path, &info) != 0 {
                guard errno == ENOENT, mkdir(path, 0o700) == 0, chown(path, 0, 0) == 0, chmod(path, 0o700) == 0 else { return false }
            }
            guard isRootDirectory(path) else { return false }
            // Group and others get nothing in root's own folders.
            if (info.st_mode & 0o077) != 0 { _ = chmod(path, 0o700) }
        }
        return true
    }

    /// A root-only file's bytes; `nil` when it is missing or not root's, writable by others, a link,
    /// not a regular file, or larger than the bound.
    static func read(_ path: String, maxBytes: Int = RootFiles.maxBytes) -> Data? {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0, rootOnly(info) else { return nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard fstat(descriptor, &info) == 0, rootOnly(info), info.st_size <= off_t(maxBytes) else { return nil }
        return readAll(descriptor, limit: maxBytes)
    }

    /// The text of a root-only file, without the surrounding white space.
    static func text(_ path: String, maxBytes: Int = 4096) -> String? {
        read(path, maxBytes: maxBytes).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func rootOnly(_ info: Darwin.stat) -> Bool {
        info.st_uid == 0 && (info.st_mode & S_IFMT) == S_IFREG && (info.st_mode & 0o022) == 0
    }

    static func readAll(_ descriptor: Int32, limit: Int) -> Data? {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count > 0 {
                data.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                return data
            } else if errno != EINTR {
                return nil
            }
        }
        return nil
    }

    /// Replaces `path` with `data` in one rename, as a root-only file of `mode` (0600 unless said).
    @discardableResult
    static func write(_ data: Data, to path: String, mode: mode_t = 0o600) -> Bool {
        let directory = (path as NSString).deletingLastPathComponent
        let temporary = directory + "/." + (path as NSString).lastPathComponent + ".\(getpid()).\(UInt32.random(in: 0...UInt32.max))"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        var ok = fchown(descriptor, 0, 0) == 0 && fchmod(descriptor, mode) == 0
        if ok {
            ok = data.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    offset += written
                }
                return true
            }
        }
        ok = ok && fsync(descriptor) == 0
        close(descriptor)
        guard ok, rename(temporary, path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }

    // MARK: The record's lock

    /// Takes the record's lock: at once or not at all (`wait` false), or within `wait` seconds.
    /// Returns the descriptor that holds it (closed, or the process ended, the lock is free again).
    static func lockRecord(wait: Double) -> Int32? {
        let descriptor = open(HelperNames.lockFile, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, rootOnly(info) else {
            close(descriptor)
            return nil
        }
        let deadline = Date().addingTimeInterval(max(0, wait))
        repeat {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            guard errno == EWOULDBLOCK || errno == EINTR else { break }
            if wait <= 0 { break }
            usleep(100_000)
        } while Date() < deadline
        close(descriptor)
        return nil
    }

    // MARK: Paths of other owners

    /// `realpath` of a path; `nil` when it does not resolve.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The owner and mode of one path, without following a final link.
    static func ownership(_ path: String) -> FileOwnership? {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileOwnership(uid: info.st_uid, mode: UInt32(info.st_mode), isSymbolicLink: (info.st_mode & S_IFMT) == S_IFLNK)
    }

    /// A bundle's Info.plist, read as the user's file it is: no final link, a regular file, within
    /// the bound `BundleInfo` sets. Only the identifier and the executable's name are taken.
    static func bundleInfo(_ bundle: String) -> (identifier: String?, executable: String?) {
        let path = bundle + "/Contents/Info.plist"
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return (nil, nil) }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(BundleInfo.maxInfoBytes),
              let data = readAll(descriptor, limit: BundleInfo.maxInfoBytes) else { return (nil, nil) }
        return BundleInfo.parse(data)
    }

    /// The text a symbolic link holds; `nil` when there is no link at the path.
    static func linkText(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(path, &buffer, buffer.count - 1)
        guard length > 0 else { return nil }
        buffer[length] = 0
        return String(cString: buffer)
    }
}
