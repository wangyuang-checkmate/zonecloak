import Foundation
import os

/// The tool's log: the unified log, plus one small file per day under the state directory that
/// is kept for a week. Lines never contain addresses or the contents of environments.
public final class FileLog {
    private let directory: URL
    private let logger = Logger(subsystem: "app.zonecloak", category: "engine")
    private let formatter: DateFormatter

    public init(directory: URL) {
        self.directory = directory
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        prune()
    }

    public func write(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        let now = Date()
        let stamp = formatter.string(from: now)
        let file = directory.appendingPathComponent(String(stamp.prefix(10)) + ".log")
        guard let data = "\(stamp) \(line)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    private func prune() {
        let keep = Date().addingTimeInterval(-7 * 86_400)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".log") {
            let url = directory.appendingPathComponent(name)
            if let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, modified < keep {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
