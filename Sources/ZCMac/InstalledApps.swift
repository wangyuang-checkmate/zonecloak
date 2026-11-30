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
    public static func scan() -> [AppCandidate] {
        let apps = NSWorkspace.shared.runningApplications
        let running = Set(apps.compactMap { $0.bundleURL?.path })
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
        for app in apps where app.activationPolicy == .regular {
            if let path = app.bundleURL?.path { add(path) }
        }
        return found
    }
}
