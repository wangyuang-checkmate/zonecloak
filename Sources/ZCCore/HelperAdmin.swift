import Foundation

// The helper's maintenance commands for root (0.3.0, WP2): what the installer, the uninstaller and
// CI run as `sudo /Library/PrivilegedHelperTools/dev.lumen.helper admin <command>`, and the rules
// that turn a bundle the administrator names into an app the helper may freeze.
//
// Root can do all of this anyway (it can edit the root-only record), so the commands give no new
// privilege; they exist so that nobody edits the record by hand while the helper runs. A running
// helper owns the record (it holds the record's lock for its whole life): `admin` then hands its
// request to the helper through a root-only folder (`HelperNames.adminDirectory`) and waits for
// the reply; with no helper running it carries the request out itself under the same lock.
//
// Resolving a protected app (spec v2 §2.6): the helper takes the bundle's real path and the real
// path of its executable (Contents/MacOS/<CFBundleExecutable>) once, when the app is protected,
// and keeps them; it never resolves at freeze time, so a link put into /Applications later cannot
// redirect a freeze. The resolved bundle must say the identifier the request declared, lie where
// an app may (`HelperPolicy.resolved`), and a copy in Apple's own folders must be root's.

public enum HelperAdminCommand: Equatable, Sendable, Codable, CustomStringConvertible, CustomReflectable {
    /// The status as the agent would get it, plus whether a helper answered.
    case status(json: Bool)
    /// The protected list, as bundle paths (none clears it).
    case setProtected([String])
    case setEnabled(Bool)
    /// Puts back the zone link (with the protected apps still frozen), the fixes and the stored
    /// cities, then lets the apps go on and leaves protection off (the uninstaller's first step).
    case restoreAll
    /// The read-only self-test.
    case selfTest(json: Bool)
    /// Lets every protected app that is stopped go on, and changes nothing in the record
    /// (0.4.0): the update job's last resort when it ends with no helper left running
    /// (`HelperUpdate.adminThaw`). With a helper running it does nothing.
    case thaw
    /// The fixes the helper is to have, by name (0.4.4): what the window sends as `applyFixes`, for
    /// CI to turn the opt-in fix on with as root. None is none.
    case setFixes([FixID])
    /// Renew the kept lease now (0.4.5, `LeasePin`): back to DHCP, a new lease, kept again, as at
    /// the renewal time. For CI to see a renewal without waiting half a lease. Nothing kept: nothing.
    case renewLease
    /// The tunnel guard's captive-login pause (0.4.6): the same request the window sends
    /// (`AdminRequest.pauseTunnelGuard`), with root's own authority. 0 ends a pause; 1 to
    /// `TunnelGuard.maxPauseMinutes` minutes.
    case pauseTunnelGuard(minutes: Int)
    /// Chrome's remembered country removed (0.4.6), as `AdminRequest.resetBrowserCountry`.
    case resetBrowserCountry(CountryResetBrowser)

    public static let usage = """
        usage: dev.lumen.helper admin status [--json]
               dev.lumen.helper admin set-protected <bundle path>...
               dev.lumen.helper admin set-enabled on|off
               dev.lumen.helper admin restore-all
               dev.lumen.helper admin self-test [--json]
               dev.lumen.helper admin thaw
               dev.lumen.helper admin set-fixes <fix>...
               dev.lumen.helper admin renew-lease
               dev.lumen.helper admin pause-tunnel-guard <minutes>   (0 ends the pause; at most 15)
               dev.lumen.helper admin reset-browser-country chrome
        """

    /// The arguments after "admin". `nil` for anything else.
    public static func parse(_ arguments: [String]) -> HelperAdminCommand? {
        guard let name = arguments.first else { return nil }
        let rest = Array(arguments.dropFirst())
        switch name {
        case "status":
            guard rest.isEmpty || rest == ["--json"] else { return nil }
            return .status(json: !rest.isEmpty)
        case "self-test":
            guard rest.isEmpty || rest == ["--json"] else { return nil }
            return .selfTest(json: !rest.isEmpty)
        case "set-protected":
            guard rest.count <= HelperChannel.maxProtectedApps, rest.allSatisfy({ $0.hasPrefix("/") && !$0.hasPrefix("--") }) else { return nil }
            return .setProtected(rest.map(trimmedBundlePath))
        case "set-enabled":
            switch rest {
            case ["on"]: return .setEnabled(true)
            case ["off"]: return .setEnabled(false)
            default: return nil
            }
        case "restore-all":
            return rest.isEmpty ? .restoreAll : nil
        case "thaw":
            return rest.isEmpty ? .thaw : nil
        case "set-fixes":
            let fixes = rest.compactMap(FixID.init(rawValue:))
            guard fixes.count == rest.count, Set(fixes).count == fixes.count else { return nil }
            return .setFixes(fixes)
        case "renew-lease":
            return rest.isEmpty ? .renewLease : nil
        case "pause-tunnel-guard":
            // Digits only: no sign, no fraction, no spaces; within what the request takes.
            guard rest.count == 1, let text = rest.first, !text.isEmpty, text.utf8.count <= 2,
                  text.utf8.allSatisfy({ (48...57).contains($0) }), let minutes = Int(text),
                  (0...TunnelGuard.maxPauseMinutes).contains(minutes) else { return nil }
            return .pauseTunnelGuard(minutes: minutes)
        case "reset-browser-country":
            guard rest.count == 1, let browser = rest.first.flatMap(CountryResetBrowser.init(rawValue:)) else { return nil }
            return .resetBrowserCountry(browser)
        default:
            return nil
        }
    }

    /// The administrative request a command is (0.4.6): what the agent's own request reaches in
    /// the helper (`Helper.perform`), carried out with root's authority. `nil` for the commands
    /// that have their own code.
    public var adminRequest: AdminRequest? {
        switch self {
        case .pauseTunnelGuard(let minutes): return .pauseTunnelGuard(minutes: minutes)
        case .resetBrowserCountry(let browser): return .resetBrowserCountry(browser)
        case .status, .selfTest, .setProtected, .setEnabled, .restoreAll, .thaw, .setFixes, .renewLease: return nil
        }
    }

    /// The line `admin pause-tunnel-guard` prints (0.4.6, after the second review of the macOS
    /// layer). With no helper running, `admin` carried the request out itself: the pause (or its
    /// end) is only on record, nothing was loaded to take back, and the next helper's start keeps
    /// it; the line says so. A refusal names no reason: the helper's log has it.
    public static func pauseReply(minutes: Int, ok: Bool, helperRunning: Bool) -> String {
        guard ok else { return "refused (see the helper's log)" }
        if helperRunning { return minutes == 0 ? "tunnel guard pause ended" : "tunnel guard paused" }
        return minutes == 0 ? "no helper is running: the pause's end is on record for its next start"
            : "no helper is running: the pause is on record for its next start (nothing was loaded to take back)"
    }

    /// "/Applications/Safari.app/" is "/Applications/Safari.app".
    static func trimmedBundlePath(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    /// Whether the command changes the record (and so needs the helper, or the record's lock).
    /// `thaw` changes no record, and is here all the same: what it does depends on whether a
    /// helper runs, and holding the record's lock is how `admin` knows that none does.
    public var changes: Bool {
        switch self {
        case .status, .selfTest: return false
        case .setProtected, .setEnabled, .restoreAll, .thaw, .setFixes, .renewLease, .pauseTunnelGuard, .resetBrowserCountry: return true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case command, json, paths, enabled, fixes, minutes, browser
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .command) {
        case "status": self = .status(json: try container.decode(Bool.self, forKey: .json))
        case "selfTest": self = .selfTest(json: try container.decode(Bool.self, forKey: .json))
        case "setProtected":
            let paths = try container.decode([String].self, forKey: .paths)
            guard paths.count <= HelperChannel.maxProtectedApps,
                  paths.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= HelperChannel.maxPathBytes }) else {
                throw DecodingError.dataCorruptedError(forKey: .paths, in: container, debugDescription: "not bundle paths")
            }
            self = .setProtected(paths)
        case "setEnabled": self = .setEnabled(try container.decode(Bool.self, forKey: .enabled))
        case "restoreAll": self = .restoreAll
        case "thaw": self = .thaw
        case "setFixes": self = .setFixes(try container.decode([FixID].self, forKey: .fixes))
        case "renewLease": self = .renewLease
        case "pauseTunnelGuard":
            let minutes = try container.decode(Int.self, forKey: .minutes)
            guard (0...TunnelGuard.maxPauseMinutes).contains(minutes) else {
                throw DecodingError.dataCorruptedError(forKey: .minutes, in: container, debugDescription: "out of range")
            }
            self = .pauseTunnelGuard(minutes: minutes)
        case "resetBrowserCountry": self = .resetBrowserCountry(try container.decode(CountryResetBrowser.self, forKey: .browser))
        default: throw DecodingError.dataCorruptedError(forKey: .command, in: container, debugDescription: "unknown command")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .status(let json):
            try container.encode("status", forKey: .command)
            try container.encode(json, forKey: .json)
        case .selfTest(let json):
            try container.encode("selfTest", forKey: .command)
            try container.encode(json, forKey: .json)
        case .setProtected(let paths):
            try container.encode("setProtected", forKey: .command)
            try container.encode(paths, forKey: .paths)
        case .setEnabled(let on):
            try container.encode("setEnabled", forKey: .command)
            try container.encode(on, forKey: .enabled)
        case .restoreAll:
            try container.encode("restoreAll", forKey: .command)
        case .thaw:
            try container.encode("thaw", forKey: .command)
        case .setFixes(let fixes):
            try container.encode("setFixes", forKey: .command)
            try container.encode(fixes, forKey: .fixes)
        case .renewLease:
            try container.encode("renewLease", forKey: .command)
        case .pauseTunnelGuard(let minutes):
            try container.encode("pauseTunnelGuard", forKey: .command)
            try container.encode(minutes, forKey: .minutes)
        case .resetBrowserCountry(let browser):
            try container.encode("resetBrowserCountry", forKey: .command)
            try container.encode(browser, forKey: .browser)
        }
    }

    public var description: String {
        switch self {
        case .status: return "status"
        case .selfTest: return "self-test"
        case .setProtected(let paths): return "set protected (\(paths.count) apps)"
        case .setEnabled(let on): return on ? "enable protection" : "disable protection"
        case .restoreAll: return "restore all"
        case .thaw: return "thaw"
        case .setFixes(let fixes): return "set fixes (\(fixes.count))"
        case .renewLease: return "renew the kept lease"
        case .pauseTunnelGuard(let minutes): return minutes == 0 ? "end the tunnel guard's pause" : "pause the tunnel guard (\(minutes) min)"
        case .resetBrowserCountry(.chrome): return "reset Chrome's remembered country"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One request of `admin` to the running helper, as a root-only file, and the helper's reply.
public struct HelperAdminMessage: Equatable, Codable, Sendable {
    /// Letters, digits and "-" only: the id names the request's and the reply's files.
    public var id: String
    public var command: HelperAdminCommand

    public init(id: String, command: HelperAdminCommand) {
        self.id = id
        self.command = command
    }

    public static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 64
            && text.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "-").contains($0) || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }

    public static func requestFile(_ id: String) -> String { "request-\(id).json" }
    public static func replyFile(_ id: String) -> String { "reply-\(id).json" }

    /// The id of a request file's name, `nil` for any other name.
    public static func requestID(fileName: String) -> String? {
        guard fileName.hasPrefix("request-"), fileName.hasSuffix(".json") else { return nil }
        let id = String(fileName.dropFirst("request-".count).dropLast(".json".count))
        return isID(id) ? id : nil
    }
}

public struct HelperAdminReply: Equatable, Codable, Sendable {
    public var id: String
    /// Carried out (or, for a read, answered).
    public var ok: Bool
    /// What `admin` prints: JSON for `--json`, else a line of text. Never an original or the owner.
    public var output: String

    public init(id: String, ok: Bool, output: String) {
        self.id = id
        self.ok = ok
        self.output = output
    }
}

// MARK: - Bundles

/// What the helper reads from a bundle's Info.plist, as root: the identifier and the executable's
/// name, nothing else. The file is the user's: it is read with a bound on its size, and both values
/// are checked for their form before anything is done with them.
public enum BundleInfo {
    /// No Info.plist is larger: a bigger file is not read.
    public static let maxInfoBytes = 1 << 20

    public static func parse(_ data: Data) -> (identifier: String?, executable: String?) {
        guard data.count <= maxInfoBytes,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let plist = object as? [String: Any] else { return (nil, nil) }
        let identifier = (plist["CFBundleIdentifier"] as? String).flatMap { CLIProtocol.isBundleIdentifier($0) ? $0 : nil }
        let executable = (plist["CFBundleExecutable"] as? String).flatMap { isFileName($0) ? $0 : nil }
        return (identifier, executable)
    }

    /// A plain file name: no "/", not "." or "..", no control characters, at most 255 bytes.
    public static func isFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 && !name.contains("/")
            && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    /// Where an executable of this name lies in a bundle.
    public static func executablePath(bundle: String, name: String) -> String {
        bundle + "/Contents/MacOS/" + name
    }
}

public enum ProtectedAppResolution {
    /// Why a bundle cannot be protected, for the helper's log only.
    public enum Failure: String, Error, Equatable, Sendable, CaseIterable {
        /// The bundle or its executable could not be resolved or read.
        case unreadable
        /// Not a bundle identifier, the same app twice, too many, or an app that is never frozen.
        case notProtectable
        /// The real path is not one an app may have (`HelperPolicy.resolved`).
        case path
        /// The resolved bundle says another identifier than the one declared.
        case identifier
        /// A copy in Apple's folders that is not root's.
        case notRootOwned
        /// A copy in the owner's ~/Applications that somebody else could change, or with a link
        /// below its bundle folder (`ProtectedAppResolution.checkUserCopy`).
        case userCopyUnsafe
    }

    /// The app as the helper protects it, with the paths resolved; or why not.
    /// - Parameters:
    ///   - realBundle: `realpath` of the declared bundle.
    ///   - realExecutable: `realpath` of the bundle's Contents/MacOS/<CFBundleExecutable>.
    ///   - resolvedIdentifier: CFBundleIdentifier of the resolved bundle's Info.plist.
    ///   - rootOwned: the resolved bundle and executable are root's.
    ///   - userHome: the owner's home folder, for ~/Applications.
    public static func resolve(_ app: ProtectedApp, realBundle: String?, realExecutable: String?, resolvedIdentifier: String?,
                               rootOwned: Bool, userHome: String) -> Result<ProtectedApp, Failure> {
        guard CLIProtocol.isBundleIdentifier(app.bundleID), HelperPolicy.isProtectable(app.bundleID) else { return .failure(.notProtectable) }
        guard HelperPolicy.isApplicationPath(app.bundlePath, userHome: userHome) else { return .failure(.path) }
        guard let bundle = realBundle, let executable = realExecutable else { return .failure(.unreadable) }
        guard let identifier = resolvedIdentifier, identifier.lowercased() == app.bundleID.lowercased() else {
            return .failure(.identifier)
        }
        guard let resolved = HelperPolicy.resolved(app, bundle: bundle, executable: executable, userHome: userHome) else {
            return .failure(.path)
        }
        let inAppleFolder = FreezeScope.appleAppDirectories.contains { bundle.hasPrefix($0 + "/") || app.bundlePath.hasPrefix($0 + "/") }
        if inAppleFolder && !rootOwned { return .failure(.notRootOwned) }
        return .success(resolved)
    }

    /// A whole list: every app resolved, or none (a list the administrator did not ask for is
    /// never put in place). Duplicates by identifier or path, and more than the list holds, are
    /// refused.
    ///
    /// The window sends the whole list with every change, so every entry is resolved again each
    /// time. An entry the record already holds as it is (the same identifier and the same bundle
    /// path, `recorded`) whose bundle or executable is gone now (`Failure.unreadable`) keeps what
    /// was resolved when it was protected: otherwise one protected app deleted since made every
    /// later change of the list fail, adding, removing and switching alike (field review W2).
    /// Kept, it is exactly what the record held and the helper froze by until now; the request's
    /// own choice for the programs it starts applies. A new or changed entry is resolved as ever,
    /// and one that fails refuses the list.
    ///
    /// Only "gone" is forgiven. A bundle that is there and fails one of `resolve`'s checks
    /// (another app's identifier at that path, a real path no app may have, a copy in Apple's
    /// folders that is no longer root's) refuses the list although it is on record: those checks
    /// are what keeps the helper from freezing one program under another app's name, and they
    /// hold for every entry at every change (review BRANCH-HELPER-4). Such a list goes through
    /// again once the entry is taken off it.
    public static func resolveAll(_ apps: [ProtectedApp], recorded: [ProtectedApp] = [],
                                  resolve one: (ProtectedApp) -> Result<ProtectedApp, Failure>) -> Result<[ProtectedApp], Failure> {
        guard apps.count <= HelperChannel.maxProtectedApps else { return .failure(.notProtectable) }
        var identifiers: Set<String> = []
        var paths: Set<String> = []
        var out: [ProtectedApp] = []
        for app in apps {
            guard identifiers.insert(app.bundleID.lowercased()).inserted, paths.insert(app.bundlePath).inserted else {
                return .failure(.notProtectable)
            }
            switch one(app) {
            case .success(let resolved):
                out.append(resolved)
            case .failure(let failure):
                guard failure == .unreadable,
                      var kept = recorded.first(where: { $0.bundleID == app.bundleID && $0.bundlePath == app.bundlePath }) else {
                    return .failure(failure)
                }
                kept.includeForeignChildren = app.includeForeignChildren
                out.append(kept)
            }
        }
        return .success(out)
    }
}
