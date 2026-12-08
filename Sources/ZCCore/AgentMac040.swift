import Foundation

// Small decisions the 0.4.0 macOS layer of the agent needs, kept here so that they are tested on
// Linux: which controls only a real click may use, which updater notices become which
// notification, the release-manifest command's version rule, the facts of an automatic restart,
// and whether the daemon of a VPN with its own daemon runs.

extension WindowModel {
    /// Whether only a real click in the window may use this control. `debug press` (and with it
    /// every other word of the command line, which any program of the user can send) refuses it:
    /// - everything that sends the helper an administrator's request (`needsAdministrator`);
    /// - everything that has a program outside ZoneCloak do something (`runsClientCommand`);
    /// - the "yes" to an update check or install that would go out without the VPN: that question
    ///   is the user's alone (the command line never answers it either, `UpdateCoordinator`).
    public static func needsRealClick(_ action: WindowAction, pending: WindowAction? = nil) -> Bool {
        if needsAdministrator(action, pending: pending) || action.runsClientCommand { return true }
        guard case .confirm = action, let pending = pending else { return false }
        switch pending {
        case .checkForUpdates, .installUpdate: return true
        default: return pending.runsClientCommand
        }
    }
}

extension NotificationPolicy {
    /// The identifier of the "a newer release is there" notification (`notify` mode).
    public static let availableID = "update.available"

    /// The notification event an updater notice is told by (`NotificationPolicy.step`); `nil` for
    /// `.available`, which has no event of its own (`availableNotification`).
    public static func event(for notice: UpdateNotice) -> NotificationEvent? {
        switch notice {
        case .installed(let version): return .updateInstalled(version: version.description)
        case .failed: return .updateFailed
        case .available: return nil
        }
    }

    /// "A newer release is there": the updater's own words (`UpdateText.notice`), which never hold
    /// a command. Told once per release by the updater itself (`UpdateState.notifiedSHA256`).
    public static func availableNotification(_ version: ReleaseVersion, repository: String?, language: Language) -> UserNotification {
        UserNotification(id: availableID, title: UpdateText.notice(.available(version), repository: repository, language: language),
                         body: "")
    }
}

extension UpdateMaintenance {
    /// `release-manifest` as the installed app runs it: refused unless the archive's name says the
    /// very version of the app that runs the command (`appVersion`, its `ZCVersion`). The release
    /// workflow runs the app that was installed from this archive; any other archive is a mistake.
    public static func releaseManifest(zipPath: String, zipBytes: Int, zipSHA256: String, minimumSystem: String?,
                                       appVersion: String) -> Data? {
        guard let app = ReleaseVersion(appVersion), let named = UpdateManifest.version(ofZipName: fileName(ofPath: zipPath)),
              app == named else { return nil }
        return releaseManifest(zipPath: zipPath, zipBytes: zipBytes, zipSHA256: zipSHA256, minimumSystem: minimumSystem)
    }
}

extension RestartPolicy {
    /// The candidates for a plan (`plan`), from the apps that need a restart (`RestartNeeds.apps`),
    /// the app in front, and when each app was last left (lower-cased bundle identifier → wall
    /// time). An app nobody was seen leaving since `since` (the agent's start) counts as in the
    /// background since then. Each app once.
    public static func candidates(needing apps: [BundleID], frontmost: BundleID?, lastLeft: [String: Timestamp], since: Timestamp,
                                  now: Timestamp) -> [RestartCandidate] {
        var seen: Set<String> = []
        let front = frontmost?.lowercased()
        return apps.compactMap { app in
            let key = app.lowercased()
            guard seen.insert(key).inserted else { return nil }
            let left = lastLeft[key] ?? since
            let behind = now.isFinite && left.isFinite ? max(0, now - left) : 0
            return RestartCandidate(bundleID: app, frontmost: key == front, inBackgroundFor: key == front ? 0 : behind)
        }
    }
}

extension DaemonVPNClient {
    /// Whether the daemon runs: a process of root's under the daemon's name, at the catalogued
    /// path where the kernel tells the path (`path`; `nil` when it does not tell, which another
    /// user's process may be).
    public func isRunning(among processes: [DiscoveryFacts.Process], path: (Int32) -> String?) -> Bool {
        processes.contains { process in
            guard process.uid == 0, process.name == daemonName else { return false }
            return path(process.pid).map { $0 == daemonPath } ?? true
        }
    }
}
