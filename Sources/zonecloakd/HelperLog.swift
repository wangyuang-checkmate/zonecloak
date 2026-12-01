import Darwin
import Foundation
import ZCCore

/// The helper's log: one root-only file (0600 in root's 0700 directory), rotated at 1 MB with one
/// older generation kept. Never the unified log: unsandboxed apps can read that, and a subsystem
/// would name the product (review: privacy-logs-and-leftovers). Lines are made of redacted
/// descriptions and fixed words, and pass `HelperLogText.line`, which drops anything that looks
/// like a zone or an address, so that no zone, city, IP address, original or node name is written.
final class HelperLog: @unchecked Sendable {
    static let rotateAt = 1 << 20

    private let lock = NSLock()
    private let path: String
    private let formatter: DateFormatter

    init(path: String = HelperNames.logFile) {
        self.path = path
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    }

    func write(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = formatter.string(from: Date()) + " " + HelperLogText.line(text) + "\n"
        rotateIfNeeded()
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = Darwin.stat()
        // Only a file of root's, as it was created here.
        guard fstat(descriptor, &info) == 0, info.st_uid == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        if (info.st_mode & 0o077) != 0 { _ = fchmod(descriptor, 0o600) }
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBufferPointer { buffer in Darwin.write(descriptor, buffer.baseAddress, buffer.count) }
    }

    private func rotateIfNeeded() {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0, info.st_size >= off_t(HelperLog.rotateAt) else { return }
        _ = rename(path, path + ".1")
    }
}
