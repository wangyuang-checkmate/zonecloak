import Darwin
import Foundation
import ZCCore

/// The zone writer (spec v2 §3; measured in E1, E2, E3).
///
/// - Only when the link does not hold the accepted zone (`HelperLoop.zoneAction`): every write
///   replaces the link, with a new change time any app can read, and systemsetup does so even for
///   the zone in place.
/// - Always inside a transition: the protected apps are frozen first (`zoneChanging`), the zone is
///   written and the link verified, then the lock decides again and lets them go on.
/// - `systemsetup -settimezone <the name it lists>` first: it goes through tzlinkd, which keeps the
///   system's own bookkeeping (and tries the Preboot copy). It unlinks the link about 140 ms before
///   it makes the new one, so the link is waited for, not read once.
/// - Only when systemsetup did not set it: the link itself, made next to it and renamed over it in
///   one step, pointing into /var/db/timezone/zoneinfo (a link into /usr/share/zoneinfo makes
///   Foundation read GMT, E3-D), and SignificantTimeChangeNotification posted as tzlinkd does
///   (notifyd posts com.apple.system.timezone by itself).
/// - Then the Preboot copy is compared (report only: SIP keeps the helper from writing it).
enum ZoneWriting {
    static let localtime = "/private/etc/localtime"

    struct Outcome {
        var ok: Bool
        /// "systemsetup", "link" or "none": for the log.
        var method: String
        /// The link's text afterwards (it may name the real zone: never logged).
        var link: String?
    }

    /// Writes the zone. Blocking: call on the writer's queue.
    static func write(zone: ZoneID, listed: [String]?) -> Outcome {
        guard ZoneCatalog.isPassable(zone) else { return Outcome(ok: false, method: "none", link: RootFiles.linkText(localtime)) }
        // The list is read once at the start; a write before it came reads it here.
        let names = listed ?? SystemsetupParse.listedZones(Runner.run("/usr/sbin/systemsetup", ["-listtimezones"], timeout: 30).output)
        let name = names.flatMap { SystemsetupParse.listedName(for: zone, listed: $0) }
        if let name = name {
            let result = Runner.run("/usr/sbin/systemsetup", ["-settimezone", name], timeout: 30)
            if SystemsetupParse.setSucceeded(status: result.status, output: result.output),
               let link = awaitLink({ ZoneLinkText.holds($0, zone: zone) }) {
                return Outcome(ok: true, method: "systemsetup", link: link)
            }
        }
        let target = ZoneLinkText.text(for: name ?? zone)
        guard isZoneFile(target), relink(to: target) else { return Outcome(ok: false, method: "none", link: RootFiles.linkText(localtime)) }
        postSignificantTimeChange()
        let link = awaitLink { $0 == target }
        return Outcome(ok: link != nil, method: "link", link: link ?? RootFiles.linkText(localtime))
    }

    /// How a restore of the link went, for the log: never the link's text, which names the real zone.
    struct Restored {
        var ok: Bool
        /// "unchanged", "systemsetup", "link", "removed" or "failed".
        var method: String
        /// What the link had become each time it moved away in the seconds after it was put back
        /// ("absent", "not a link", "another target"), and was put back once more.
        var movedAway: [String] = []

        var logText: String {
            ok ? "back (\(method)" + (movedAway.isEmpty ? ")" : "; it moved away \(movedAway.count) times and was put back again: \(movedAway.joined(separator: ", ")))")
                : "not back (\(method))"
        }
    }

    /// Puts the link back to the exact text it had before the helper (`nil`: there was none).
    /// Nothing is written when it holds that text already. Then the link is watched for a few
    /// seconds (`holdRestored`): what the restore of the fixes just before it may set off in the
    /// system (a zone written again) must not be what is left. Blocking.
    static func restore(original: String?, listed: [String]?) -> Restored {
        var restored = putBack(original: original, listed: listed)
        if restored.ok {
            restored.movedAway = holdRestored(original)
            restored.ok = RootFiles.linkText(localtime) == original
        }
        return restored
    }

    private static func putBack(original: String?, listed: [String]?) -> Restored {
        let current = RootFiles.linkText(localtime)
        guard let text = original else {
            // No link before: the helper's link goes.
            var info = Darwin.stat()
            guard lstat(localtime, &info) == 0 else { return Restored(ok: true, method: "unchanged") }
            guard (info.st_mode & S_IFMT) == S_IFLNK, unlink(localtime) == 0 else { return Restored(ok: false, method: "failed") }
            postSignificantTimeChange()
            return Restored(ok: true, method: "removed")
        }
        if current == text { return Restored(ok: true, method: "unchanged") }
        // The standard form, and a name systemsetup lists exactly: through tzlinkd, as any change.
        if let name = ZoneLinkText.zone(of: text), text == ZoneLinkText.text(for: name), listed?.contains(name) == true {
            let result = Runner.run("/usr/sbin/systemsetup", ["-settimezone", name], timeout: 30)
            if SystemsetupParse.setSucceeded(status: result.status, output: result.output), awaitLink({ $0 == text }) != nil {
                return Restored(ok: true, method: "systemsetup")
            }
        }
        guard relink(to: text) else { return Restored(ok: false, method: "failed") }
        postSignificantTimeChange()
        return Restored(ok: awaitLink { $0 == text } != nil, method: "link")
    }

    /// Watches the link for `seconds` after a restore; each time it is not `text` (`nil`: no link),
    /// it is put back once more, at most `times` times. What it had become, each time. Blocking.
    static func holdRestored(_ text: String?, seconds: Double = 3, times: Int = 3) -> [String] {
        var seen: [String] = []
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let current = RootFiles.linkText(localtime)
            if current != text {
                guard seen.count < times else { break }
                seen.append(kind(of: current))
                if let text = text {
                    _ = relink(to: text)
                } else {
                    unlink(localtime)
                }
                postSignificantTimeChange()
            }
            usleep(100_000)
        }
        return seen
    }

    /// What the link is when it is not the text looked for: for the log, without the text.
    static func kind(of text: String?) -> String {
        if text != nil { return "another target" }
        var info = Darwin.stat()
        return lstat(localtime, &info) != 0 && errno == ENOENT ? "absent" : "not a link"
    }

    /// The link once it passes `test`, waiting up to `seconds` for it (polled every 50 ms).
    static func awaitLink(within seconds: Double = 3, _ test: (String?) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            let link = RootFiles.linkText(localtime)
            if test(link) { return link }
            usleep(50_000)
        } while Date() < deadline
        return nil
    }

    /// A zone file of the system's own copy (a regular file, through the folder's link).
    static func isZoneFile(_ path: String) -> Bool {
        var info = Darwin.stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Points the link at `text` in one step: a new link next to it, renamed over it (rename
    /// replaces a link, it never follows it). The new link is made readable by everyone (0755, as
    /// tzlinkd makes it): xnu gives a symlink the creator's umask (ACCESSPERMS & ~umask) and checks
    /// read permission on the link itself in readlink (vfs_syscalls.c, readlinkat_internal) [已核实],
    /// and the helper runs with umask 077. A 0700 link is followed by nobody's readlink but root's,
    /// so Foundation, which names the system zone from the link, would report GMT in every app
    /// (z3 round 3: the link was back, and the runner's user read nothing).
    static func relink(to text: String) -> Bool {
        let temporary = "/private/etc/.dev.lumen.localtime.\(getpid())"
        unlink(temporary)
        guard symlink(text, temporary) == 0 else { return false }
        guard lchmod(temporary, 0o755) == 0 else {
            unlink(temporary)
            return false
        }
        guard rename(temporary, localtime) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }

    /// What tzlinkd posts after its own write; posted through the Darwin notify center
    /// (CoreFoundation's front end to notify_post).
    static func postSignificantTimeChange() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("SignificantTimeChangeNotification" as CFString), nil, nil, true)
    }
}

extension Helper {
    /// Starts a write of the accepted zone, inside a transition. A rewrite of the zone guard is
    /// recorded before it is made.
    func startWrite(_ action: ZoneAction) {
        dispatchPrecondition(condition: .onQueue(core))
        if case .guardRewrite = action {
            record.zoneGuardRewrites = ZoneGuard.recordRewrite(at: now, history: record.zoneGuardRewrites)
            saveRecord()
            log.write("zone guard: something else changed the zone; the accepted zone is put back")
        }
        transition = true
        // Frozen first: the decision with the transition gives `zoneChanging`.
        reconcile("the zone is written")
        let zone = action.zone
        let listed = listedZones
        writerQueue.async { [self] in
            let outcome = ZoneWriting.write(zone: zone, listed: listed)
            let preboot = PrebootState.compare(link: outcome.link, preboot: Helper.prebootLinkPath().flatMap(RootFiles.linkText))
            core.async { self.finishWrite(zone: zone, outcome: outcome, preboot: preboot) }
        }
    }

    private func finishWrite(zone: ZoneID, outcome: ZoneWriting.Outcome, preboot: PrebootState) {
        // A restore that began while this write was under way holds the transition until it is
        // done: ended here, the zone guard would find the original link the restore puts back and
        // write the accepted zone over it again (`restoreAll` ends it).
        if !holdFrozen { transition = false }
        linkText = outcome.link
        if outcome.ok {
            writtenZone = zone
            writeFailedAt = nil
            log.write("the zone was written (\(outcome.method))")
        } else {
            writeFailedAt = clock.now()
            log.write("the zone could not be written; tried again in 30 s, the apps stay frozen meanwhile")
        }
        if preboot != self.preboot { log.write("the Preboot copy of the zone: \(preboot.rawValue)") }
        self.preboot = preboot
        reconcile("the zone write ended")
        // The system may write the stored city of the new zone: looked at after every change.
        recheckFixes()
    }

    /// The names systemsetup lists, read once as root; the catalog then knows them too.
    func readListedZones() {
        writerQueue.async { [self] in
            let result = Runner.run("/usr/sbin/systemsetup", ["-listtimezones"], timeout: 30)
            let listed = result.succeeded ? SystemsetupParse.listedZones(result.output) : nil
            core.async {
                self.listedZones = listed
                if let listed = listed {
                    self.catalog = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers + listed)
                }
                self.log.write("systemsetup lists \(listed?.count ?? 0) zones")
            }
        }
    }
}
