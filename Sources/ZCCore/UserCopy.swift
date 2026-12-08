import Foundation

// A protected app in the owner's own ~/Applications (0.4.0 review). Unlike /Applications, that
// folder is the user's to write, and since 0.4.0 an app may be added to the protected list without
// an administrator. Two rules keep such a copy from becoming a way to point root's freeze at
// something else:
//
// - When it is protected, the bundle folder, every folder down to its executable and the
//   executable itself must be the owner's or root's, writable by nobody else, and no link
//   (`chainIsSafe`): a copy somebody else can change under the owner is not protected.
// - At freeze time only a process whose real and effective user are the owner's counts for such
//   an app (`freezeUID`): a process another account (root included) runs from a folder the user
//   can write is never stopped because of where its program lies.

public enum UserCopy {
    /// Whether a bundle path lies in the owner's ~/Applications (compared byte by byte, as
    /// `HelperPolicy.isApplicationPath` does).
    public static func isUserCopy(_ bundlePath: String, userHome: String) -> Bool {
        guard UpdateSubmission.isHome(userHome) else { return false }
        return bundlePath.utf8.starts(with: (userHome + "/Applications/").utf8)
    }

    /// The paths to look at, from the bundle folder down to the executable, each one level deeper
    /// than the one before: "<bundle>", "<bundle>/Contents", "<bundle>/Contents/MacOS", ...,
    /// "<executable>". `nil` when the executable is not inside the bundle's Contents, or a path is
    /// not written plainly.
    public static func chain(bundle: String, executable: String) -> [String]? {
        guard HelperUpdate.isPlainPath(bundle), HelperUpdate.isPlainPath(executable) else { return nil }
        let contents = bundle + "/Contents/"
        guard executable.utf8.count > contents.utf8.count, executable.utf8.starts(with: contents.utf8) else { return nil }
        let below = String(executable.utf8.dropFirst(bundle.utf8.count + 1)) ?? ""
        var paths = [bundle]
        var current = bundle
        for part in below.split(separator: "/", omittingEmptySubsequences: false) {
            current += "/" + part
            paths.append(current)
        }
        return paths
    }

    /// Whether every path of `chain`, as `lstat` found it, is safe to freeze by: there, no link,
    /// the owner's or root's, and writable by neither group nor others. An empty chain is not.
    public static func chainIsSafe(_ ownerships: [FileOwnership?], ownerUID: UInt32) -> Bool {
        guard !ownerships.isEmpty, ownerUID != 0 else { return false }
        return ownerships.allSatisfy { ownership in
            guard let ownership = ownership, !ownership.isSymbolicLink else { return false }
            return (ownership.uid == ownerUID || ownership.uid == 0) && ownership.mode & 0o022 == 0
        }
    }

    /// The user a process counts as for the freeze (`ProcessEntry.uid`, which FreezeScope holds
    /// against the owner and never stops when it is root's). The effective user, as ever, but for
    /// a process whose program lies in one of the user copies (`userCopies`: their bundle folders,
    /// as chosen or as resolved) and whose real user is not its effective one: that one counts as
    /// root's, and is never stopped for such an app.
    public static func freezeUID(effective: UInt32, real: UInt32?, executablePath: String?, userCopies: [String]) -> UInt32 {
        guard real != effective else { return effective }
        guard let path = executablePath else { return effective }
        let inUserCopy = userCopies.contains { copy in !copy.isEmpty && path.utf8.starts(with: (copy + "/").utf8) }
        return inUserCopy ? 0 : effective
    }

    /// The bundle folders of the protected apps that lie in the owner's ~/Applications, as chosen
    /// and as resolved.
    public static func userCopies(_ apps: [ProtectedApp], userHome: String) -> [String] {
        var found: [String] = []
        for app in apps {
            for path in [app.bundlePath, app.resolvedBundlePath].compactMap({ $0 }) where isUserCopy(path, userHome: userHome) {
                if !found.contains(path) { found.append(path) }
            }
        }
        return found
    }
}

extension ProtectedAppResolution {
    /// A resolved app as `resolve` gave it, held to the rule for user copies: one whose bundle (as
    /// chosen or as resolved) lies in the owner's ~/Applications is refused (`userCopyUnsafe`)
    /// unless every path from its resolved bundle down to its resolved executable is safe
    /// (`UserCopy.chainIsSafe`). Anything else passes unchanged. `stat` reads one path without
    /// following a final link (lstat).
    public static func checkUserCopy(_ resolution: Result<ProtectedApp, Failure>, userHome: String, ownerUID: UInt32,
                                     stat: (String) -> FileOwnership?) -> Result<ProtectedApp, Failure> {
        guard case .success(let app) = resolution else { return resolution }
        let declared = UserCopy.isUserCopy(app.bundlePath, userHome: userHome)
        let real = app.resolvedBundlePath.map { UserCopy.isUserCopy($0, userHome: userHome) } ?? false
        guard declared || real else { return resolution }
        guard let bundle = app.resolvedBundlePath, let executable = app.resolvedExecutable,
              let chain = UserCopy.chain(bundle: bundle, executable: executable),
              UserCopy.chainIsSafe(chain.map(stat), ownerUID: ownerUID) else { return .failure(.userCopyUnsafe) }
        return resolution
    }
}
