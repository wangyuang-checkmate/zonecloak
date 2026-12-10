import Darwin
import Foundation

/// A file of this user's own in their home (0.4.6): Chrome's Local State, Firefox's profiles.ini
/// and prefs.js. Read and replaced as the user, never as root, without following a final link,
/// only when it is a regular file this user owns, and only up to a cap. The calls are the ones the
/// helper's own files use (`Updater.readOpened`, `Updater.copy`).
public enum UserFile {
    public enum Read: Equatable {
        /// There is no such file.
        case missing
        /// It is a link, not a regular file, someone else's, too large, or could not be read.
        case unreadable
        /// Its bytes, and its permission bits (kept when it is replaced).
        case read([UInt8], mode: mode_t)
    }

    /// The file's bytes, when it is a regular file of this user's of at most `maxBytes`.
    public static func read(_ path: String, maxBytes: Int) -> Read {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_size >= 0, info.st_size <= off_t(maxBytes) else { return .unreadable }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(info.st_size))
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .unreadable
            }
            bytes += chunk[0..<count]
            // It grew since `fstat`: not read.
            guard bytes.count <= maxBytes else { return .unreadable }
        }
        return .read(bytes, mode: info.st_mode & 0o7777)
    }

    /// Replaces the file with `bytes`, in one step: a new file next to it (created here, never one
    /// that was there, never through a link), written, flushed to disk, given `mode`, and renamed
    /// over it. `false` when anything failed; the new file is then removed and the old one is as it
    /// was. The folder is not checked again: the caller read the file in it a moment ago.
    public static func replace(_ path: String, with bytes: [UInt8], mode: mode_t) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !folder.isEmpty, !name.isEmpty else { return false }
        var random: UInt64 = 0
        arc4random_buf(&random, MemoryLayout<UInt64>.size)
        let partial = folder + "/." + name + ".zonecloak-" + String(random, radix: 16)
        let target = open(partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard target >= 0 else { return false }
        var ok = fchmod(target, mode & 0o0777) == 0
        var offset = 0
        while ok && offset < bytes.count {
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.write(target, buffer.baseAddress! + offset, bytes.count - offset)
            }
            if written < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                ok = false
            } else {
                offset += written
            }
        }
        ok = ok && fsync(target) == 0
        close(target)
        guard ok, rename(partial, path) == 0 else {
            unlink(partial)
            return false
        }
        return true
    }
}
