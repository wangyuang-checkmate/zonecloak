import Foundation

// What the helper takes back when it stops (0.4.6, spec §4).
//
// An older install.sh (0.4.5) boots the running helper out (SIGTERM) BEFORE it replaces it, and an
// older helper keeps record items it does not know (`HelperOriginals.unknownItems`) but never acts
// on them. A change only 0.4.6 knows how to undo would stay forever after a downgrade. So at every
// stop the helper decides here what of 0.4.6's own changes it takes back, three-way as always (a
// setting the user changed since is theirs):
//
// - Always: the tunnel guard's anchor is flushed and its token given back. Its rules must never
//   outlive the helper's watch (they do not survive a restart of the Mac anyway), as the DNS and
//   lease fixes' precedent in the helper's stop.
// - A fresh update marker that names 0.4.6 or later (`HelperUpdate.isFresh`; the helper passes the
//   marker only while it is fresh): the helper that starts next knows them; nothing else.
// - `kern.willshutdown` reads 1: the Mac is shutting down or restarting; the changes persist and
//   the next start keeps them. Wi‑Fi must not come back on at boot. Nothing else.
// - Otherwise (a bootout: a downgrade, the old uninstaller, `launchctl bootout` by hand, or a
//   shutdown whose flag read 0 [需核实: the flag's value during a shutdown's SIGTERM]): Wi‑Fi power,
//   the SMB names, the browser policies and the browser-country reset are taken back. Their record
//   entries go once restored, and so do the ones the user changed since (theirs: "left as the user
//   set it"); the fixes stay wanted, so the next 0.4.6 start applies them again. The cost: a stop
//   that is really a shutdown but read 0 has the items applied again seconds after boot.
//
// The agent has no 0.4.6 item of its own (the browser items go through the helper): nothing to do
// on its side at a handover quit.

/// One kind of 0.4.6 change the helper may take back at a stop.
public enum StopTakeBackItem: String, Equatable, Sendable, CaseIterable {
    /// `TunnelGuard`'s anchor and pf reference.
    case tunnelGuard
    /// `WiFiPower`'s interfaces.
    case wifiPower
    /// NetBIOSName and ServerDescription (`genericComputerName`, 0.4.6's SMB targets).
    case smbNames
    /// `browserWebRTCPolicy`'s preference keys.
    case browserPolicies
    /// Chrome's remembered country keys removed by `AdminRequest.resetBrowserCountry`.
    case browserCountry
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

    /// The fix an item belongs to, for the fixes a restore covers (`FixPlan.restore(fixes:)`);
    /// `nil` for the browser-country reset, which is an action, not a fix. The SMB names belong to
    /// the generic name, whose other targets (the computer names) an older helper knows and puts
    /// back itself: a stop takes back only the SMB targets of the restore's steps.
    public static func fix(for item: StopTakeBackItem) -> FixID? {
        switch item {
        case .tunnelGuard: return .tunnelOutsideBlocked
        case .wifiPower: return .wifiOffWhileProtected
        case .smbNames: return .genericComputerName
        case .browserPolicies: return .browserWebRTCPolicy
        case .browserCountry: return nil
        }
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
