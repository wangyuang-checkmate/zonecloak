import Foundation

// What the helper takes back when it stops (0.4.6, spec §4).
//
// An older helper keeps record items it does not know (`HelperOriginals.unknownItems`) but never
// acts on them, so a change only 0.4.6 knows how to undo would stay forever after a downgrade. So
// at every stop the helper decides here what of 0.4.6's own changes it takes back, three-way as
// always (a setting the user changed since is theirs). The older install.sh (0.4.5) places the new
// helper binary and the new app first and only then boots the running helper out (SIGTERM): the
// 0.4.6 helper still runs from memory then, but the app at its path is already 0.4.5's (round 8).
//
// - Always: the tunnel guard's anchor is flushed and its token given back. Its rules must never
//   outlive the helper's watch (they do not survive a restart of the Mac anyway), as the DNS and
//   lease fixes' precedent in the helper's stop.
// - A fresh update marker that names 0.4.6 or later (`HelperUpdate.isFresh`; the helper passes the
//   marker only while it is fresh): the helper that starts next knows them; nothing else.
// - `kern.willshutdown` reads 1: the Mac is shutting down or restarting; the changes persist and
//   the next start keeps them. Wi‑Fi must not come back on at boot. Nothing else.
// - Otherwise (a bootout: a downgrade, the old uninstaller, `launchctl bootout` or `kickstart -k`
//   by hand, the installer's own restart, or a shutdown whose flag read 0 [需核实: the flag's value
//   during a shutdown's SIGTERM]): Wi‑Fi power and the browser policies are taken back. Their
//   record entries go once restored, and so do the ones the user changed since (theirs: "left as
//   the user set it"); the fixes stay wanted, so the next 0.4.6 start applies them again within
//   seconds. The cost: a stop that is really a shutdown but read 0 has them applied again seconds
//   after boot. An entry is forgotten only once no write of the fixes' own can still land after
//   the stop's reading (`lockWait`, `forgettable(_:locked:)`).
//
// Never taken back at a stop (round 8):
// - The Chrome country reset: an action the person asked for once, not a fix; nothing would ever
//   do it again after a stop put the keys back. And at a downgrade the app binary that would put
//   them back is already 0.4.5's, which has no `browser-prefs`. Its entry stays on record (0.4.5
//   keeps it as an unknown item): a later 0.4.6 restore-all or uninstall still puts the keys back
//   (`ChromeCountryReset.restore`). After a downgrade the reset stays as it is; Chrome writes the
//   keys again at its next start anyway.
// - The SMB names (NetBIOSName, ServerDescription of `genericComputerName`): while the fix is
//   applied the computer names are generic, and no stop puts those back (0.4.5 knows the fix and
//   keeps it applied after a downgrade). The person's own NetBIOS name and description alone,
//   next to a generic computer name, would show who the Mac is. Their entries (and
//   `smbNamesAtRecording`) stay on record: a later 0.4.6 off, restore-all or uninstall puts them
//   back. Accepted limit: after a downgrade, 0.4.5's own restore of the names makes netbiosd
//   derive the SMB keys from the restored name; values the person had set by hand in them are
//   then lost. The uninstaller's helper-gone path (the undo list's "smb" lines) is unchanged.
//
// The agent has no 0.4.6 item of its own (the browser items go through the helper): nothing to do
// on its side at a handover quit.

/// One kind of 0.4.6 change the helper may take back at a stop.
public enum StopTakeBackItem: String, Equatable, Sendable, CaseIterable {
    /// `TunnelGuard`'s anchor and pf reference.
    case tunnelGuard
    /// `WiFiPower`'s interfaces.
    case wifiPower
    /// `browserWebRTCPolicy`'s preference keys.
    case browserPolicies
}

public enum StopTakeBack {
    /// The time the whole stop may take, in seconds since launchd's SIGTERM (0.4.6, after the
    /// review of the macOS layer): launchd kills the helper about 20 s after it [需核实: the
    /// helper's ExitTimeOut, launchd's default], and the record has to be saved before that.
    public static let budget: Double = 12
    /// The longest one tool of the take-back may run, and the least worth starting.
    static let longestTool: Double = 5
    static let shortestTool: Double = 1

    /// The time limit of every tool the stop runs after the flush, readers included (0.4.6, after
    /// the second review of the macOS layer): what is left of `budget` since `start` (monotonic
    /// seconds, the stop's own clock), at most `longestTool`; once less than `shortestTool` is
    /// left, nothing more is started, and an item whose tools are not run leaves its entries on
    /// record for the next start. The whole take-back so ends by `budget` plus the last tool's
    /// kill (`ToolLimit.killGrace`), however many tools an item runs.
    public static func limit(start: Double, clock: @escaping () -> Double) -> ToolLimit {
        .until(start + budget, longest: longestTool, shortest: shortestTool, clock: clock)
    }
    /// The first helper that knows every item.
    public static let firstVersion = ReleaseVersion("0.4.6")!

    /// What a stop takes back. `marker`: the update marker while it is fresh, `nil` otherwise.
    /// `willShutdown`: `sysctl kern.willshutdown` (`willShutdown(sysctl:)`), `nil` when not read,
    /// which is taken as a bootout: an older helper never undoes what is left.
    public static func items(marker: UpdateMarker?, willShutdown: Bool?) -> Set<StopTakeBackItem> {
        if let marker = marker, marker.version >= firstVersion { return [.tunnelGuard] }
        if willShutdown == true { return [.tunnelGuard] }
        return Set(StopTakeBackItem.allCases)
    }

    /// The fix an item belongs to, for the fixes a restore covers (`FixPlan.restore(fixes:)`).
    public static func fix(for item: StopTakeBackItem) -> FixID? {
        switch item {
        case .tunnelGuard: return .tunnelOutsideBlocked
        case .wifiPower: return .wifiOffWhileProtected
        case .browserPolicies: return .browserWebRTCPolicy
        }
    }

    // MARK: The fixes' write lock (round 8)

    /// The time limit of one write the stop's take-back judges, made off the core queue under the
    /// helper's write lock for them (Wi‑Fi power: `networksetup -setairportpower`; a browser
    /// policy: `sudo -u <owner> defaults write`). The lock is held from after the record's save
    /// through the write, never across a `core.sync` (the stop runs on the core queue), and a
    /// write starts only while the stop has not closed the gate.
    public static let lockedWrite: Double = 4
    /// The longest the stop waits for that lock, once it has closed the gate: longer than one
    /// write under it with its kill (`lockedWrite + ToolLimit.killGrace`), so that no write started
    /// before the gate closed can land after the take-back's reading; within `budget`.
    public static let stopLockWait: Double = 7

    /// The stop's wait for the fixes' write lock: what is left of `budget` since `start` (monotonic
    /// seconds, the stop's own clock), at most `stopLockWait`; `nil` once the budget is spent or for
    /// a clock that is not a time (the lock is then not waited for, and nothing is forgotten).
    public static func lockWait(start: Double, now: Double) -> Double? {
        guard start.isFinite, now.isFinite else { return nil }
        let left = min(stopLockWait, start + budget - now)
        return left > 0 ? left : nil
    }

    /// `forgettable`, for a stop: only with the write lock taken. Without it a write of the
    /// fixes' own may still land after the reading, and every entry must outlive it (they stay on
    /// record for the next start or a restore-all).
    public static func forgettable(_ restore: FixRestore, locked: Bool) -> [FixTarget] {
        locked ? forgettable(restore) : []
    }

    /// `sysctl -n kern.willshutdown` ("1") or `sysctl kern.willshutdown` ("kern.willshutdown: 1");
    /// `nil` for anything else.
    public static func willShutdown(sysctl output: String) -> Bool? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = text.hasPrefix("kern.willshutdown:") ? text.dropFirst("kern.willshutdown:".count).trimmingCharacters(in: .whitespaces) : text
        switch value {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    /// The record entries a stop's restore lets go, once its steps have succeeded: those back as
    /// they were, and those the user changed since (theirs; the helper logs "left as the user set
    /// it"). One that could not be read stays on record, to be tried again.
    public static func forgettable(_ restore: FixRestore) -> [FixTarget] {
        var out = restore.forget
        for conflict in restore.conflicts where !out.contains(conflict.target) { out.append(conflict.target) }
        return out
    }
}
