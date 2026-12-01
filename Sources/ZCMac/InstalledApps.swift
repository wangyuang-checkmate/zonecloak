import AppKit
import ZCCore

/// The apps on this Mac that a rule could be set for, as far as looking in the usual places goes.
/// What the window offers out of these, and in what order, is decided in ZCCore (`AppCatalog`).
public enum InstalledApps {
    /// Where apps are installed: for everybody, by the system, and for this user alone.
    static var roots: [String] {
        ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private static func flag(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? String { return value == "1" || value.lowercased() == "yes" || value.lowercased() == "true" }
        if let value = value as? NSNumber { return value.boolValue }
        return false
    }

    /// One app bundle as a candidate; `nil` when the bundle cannot be read.
    public static func candidate(at path: String, running: Set<String> = []) -> AppCandidate? {
        guard path.hasSuffix(".app"), let bundle = Bundle(path: path) else { return nil }
        let info = bundle.infoDictionary ?? [:]
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let agent = flag(info["LSUIElement"]) || flag(info["LSBackgroundOnly"])
        return AppCandidate(bundleID: bundle.bundleIdentifier, name: name, path: path, isAgent: agent, isRunning: running.contains(path))
    }

    /// Every app in the usual places and one folder below them ("Utilities", a vendor's folder),
    /// and every ordinary app that is running from anywhere else.
    /// Where the running apps are, and which of them are ordinary apps (asked on the main thread).
    public struct Running: Sendable {
        public var paths: Set<String>
        public var regular: [String]
    }

    public static func running() -> Running {
        let apps = NSWorkspace.shared.runningApplications
        return Running(paths: Set(apps.compactMap { $0.bundleURL?.path }),
                       regular: apps.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path })
    }

    public static func scan(running apps: Running) -> [AppCandidate] {
        let running = apps.paths
        var found: [AppCandidate] = []
        var seen = Set<String>()
        func add(_ path: String) {
            guard seen.insert(path).inserted, let app = candidate(at: path, running: running) else { return }
            found.append(app)
        }
        let files = FileManager.default
        for root in roots {
            for entry in ((try? files.contentsOfDirectory(atPath: root)) ?? []).sorted() where !entry.hasPrefix(".") {
                let path = root + "/" + entry
                if entry.hasSuffix(".app") {
                    add(path)
                } else if isDirectory(path) {
                    for inner in ((try? files.contentsOfDirectory(atPath: path)) ?? []).sorted() where inner.hasSuffix(".app") {
                        add(path + "/" + inner)
                    }
                }
            }
        }
        for path in apps.regular { add(path) }
        return found
    }
}
