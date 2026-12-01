import Foundation
import ZCCore

/// The tool's log: one small file per day under the state directory (0600 in a 0700 directory),
/// kept for a week. Nothing goes to the unified log any more (0.3.0, review:
/// privacy-logs-and-leftovers): an app that is not sandboxed can read the unified log, which also
/// keeps the UTC offset of every entry, and a subsystem there would name the product.
///
/// Lines never contain a zone, a city, an address or a node name: callers say none, and every
/// line goes through `TraceScrubber` as well before it is written (zones become "a zone", places
/// "a place", addresses "an address"), a last guard behind the redacted descriptions.
public final class FileLog {
    private let directory: URL
    private let formatter: DateFormatter
    private let scrubber: TraceScrubber
    private let lock = NSLock()

    public init(directory: URL, catalog: ZoneCatalog = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)) {
        self.directory = directory
        scrubber = TraceScrubber(catalog: catalog)
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        prune()
    }

    /// Safe from any thread.
    public func write(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let stamp = formatter.string(from: now)
        let file = directory.appendingPathComponent(String(stamp.prefix(10)) + ".log")
        let clean = scrubber.scrub(line.replacingOccurrences(of: "\n", with: " "))
        guard let data = "\(stamp) \(clean)\n".data(using: .utf8) else { return }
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
