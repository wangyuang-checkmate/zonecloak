import Foundation

/// An app found on this Mac, as far as offering it for a rule goes.
public struct AppCandidate: Equatable, Sendable {
    public var bundleID: BundleID?
    public var name: String
    public var path: String
    /// An app without a Dock icon of its own (a menu-bar tool, a background helper).
    public var isAgent: Bool
    public var isRunning: Bool

    public init(bundleID: BundleID?, name: String, path: String, isAgent: Bool = false, isRunning: Bool = false) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.isAgent = isAgent
        self.isRunning = isRunning
    }
}

/// Which of the installed apps the window offers for a rule, and in what order. A convenience
/// only: whether an app may be managed at all is decided by the service when the rule is set.
public enum AppCatalog {
    /// Apps installed here are helpers of other apps or of the system, not things people open.
    static let hiddenPathParts = ["/Contents/", "/Library/", ".app/"]

    /// Whether a rule for this app could be set: it has a proper identifier, is not the tool
    /// itself and is not one of the apps that run the session.
    public static func manageable(_ app: AppCandidate) -> Bool {
        guard let bundleID = app.bundleID, CLIProtocol.isBundleIdentifier(bundleID) else { return false }
        if bundleID.hasPrefix(Service.ownBundlePrefix) { return false }
        if Service.protectedPathPrefixes.contains(where: { app.path.hasPrefix($0) }) { return false }
        return true
    }

    /// What is offered: every manageable app once (the copy in the Applications folder when
    /// there are several), without those that have a rule already. The browsers the tool knows
    /// best come first, then what is running, then the rest by name.
    public static func catalogue(_ found: [AppCandidate], rules: Set<BundleID>) -> [AppCandidate] {
        var byID: [BundleID: AppCandidate] = [:]
        for app in found where manageable(app) {
            guard let bundleID = app.bundleID, !rules.contains(bundleID) else { continue }
            if let have = byID[bundleID] {
                var better = prefers(app, over: have) ? app : have
                better.isRunning = have.isRunning || app.isRunning
                byID[bundleID] = better
            } else {
                byID[bundleID] = app
            }
        }
        let browsers = VerifyBrowser.all.map(\.bundleID)
        func rank(_ app: AppCandidate) -> Int {
            if let index = browsers.firstIndex(of: app.bundleID ?? "") { return index }
            if app.isRunning && !app.isAgent { return browsers.count }
            return app.isAgent ? browsers.count + 2 : browsers.count + 1
        }
        // The name of each app is folded once, not at every comparison of the sort.
        return byID.values.map { (app: $0, rank: rank($0), name: ZoneCatalog.fold($0.name)) }.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.name != b.name { return a.name < b.name }
            return a.app.path < b.app.path
        }.map(\.app)
    }

    private static func prefers(_ a: AppCandidate, over b: AppCandidate) -> Bool {
        func place(_ app: AppCandidate) -> Int {
            if app.path.hasPrefix("/Applications/") { return 0 }
            if app.path.hasPrefix("/System/Applications/") { return 1 }
            return 2
        }
        if place(a) != place(b) { return place(a) < place(b) }
        return a.path < b.path
    }

    /// The apps whose name or identifier contains what was typed; all of them when nothing was.
    public static func filter(_ apps: [AppCandidate], query: String) -> [AppCandidate] {
        let needle = ZoneCatalog.fold(query)
        guard !needle.isEmpty else { return apps }
        return apps.filter { app in
            ZoneCatalog.fold(app.name).contains(needle) || (app.bundleID.map { ZoneCatalog.fold($0).contains(needle) } ?? false)
        }
    }
}
