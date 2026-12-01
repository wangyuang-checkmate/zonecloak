"""Synthetic readings for the analysis of the system-zone experiments (ci/spike/zonelab.py): a lab of
E2 and E3 as ci/spike/zone.sh records it, and the files of E1 and E5, each with knobs for one way a
run can go wrong on a hosted Mac (an observer that is slow for every writer, one that falls silent,
browsers that never report, a watcher that sets its TZ too late...). Used by ci/tests/test_ci.py."""

import json
import os
from datetime import datetime
from zoneinfo import ZoneInfo

T = 1796100000.0
TZDIR = "/var/db/timezone/zoneinfo"


def off(zone, t):
    return int(datetime.fromtimestamp(t, ZoneInfo(zone)).utcoffset().total_seconds())


def dump(path, rows):
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row) + "\n")


def save(path, text):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def save_json(path, value):
    save(path, json.dumps(value))


CHANGES = [  # id, experiment, method, target
    ("E2-0", "E2", "systemsetup", "America/New_York"),
    ("E2a", "E2", "daemon:systemsetup", "Asia/Tokyo"),
    ("E2b", "E2", "daemon:asuser:501", "Europe/Berlin"),
    ("E2c", "E2", "daemon:link", "America/Sao_Paulo"),
    ("E3A", "E3", "systemsetup", "Australia/Sydney"),
    ("E3B", "E3", "link", "Asia/Dubai"),
    ("E3B1", "E3", "link+significant", "Asia/Bangkok"),
    ("E3B2", "E3", "link", "Asia/Kolkata"),
]
SESSION = ("E2-0", "E3A")


FROZEN_PIDS = [  # what zs_freeze stops in a lab with Chrome: the frozen probe, the frozen Chrome and its renderer
    {"pid": 501, "group": "probe-frozen", "name": "zcprobe"},
    {"pid": 601, "group": "chrome-frozen", "name": "Google Chrome"},
    {"pid": 602, "group": "chrome-frozen", "name": "Google Chrome Helper (Renderer)"},
]


def freeze_record(t0, knobs):
    """The record zs_freeze leaves in a change step (zonelab.py freeze-record), as the knobs make it."""
    if knobs.get("unfrozen"):
        return 0, {"t": t0 - 1.3, "tDone": t0 - 1.2, "count": 0, "pids": [], "missed": []}
    pids, missed = [], []
    for entry in FROZEN_PIDS:
        row = dict(entry, state="T", ppid=1 if entry["pid"] != 602 else 601, **{"pass": 1})
        if knobs.get("partial_freeze") and entry["pid"] == 602:
            missed.append(dict(row, state="S"))      # a new search found the renderer running: never stopped
            continue
        pids.append(row)
    return len(pids), {"t": t0 - 1.3, "tDone": t0 - 1.2, "count": len(pids), "pids": pids, "missed": missed}


def make_lab(folder, **knobs):
    """knobs: slow={observer: seconds for every change}, never={observer: set of step ids it does not follow},
    thin=observer silent after its first reading in E2a, notick, notzwatch, frozen_never, trick_late,
    trick_blind, post_failed, context={step: {field: value}}, link_fails=set of steps.
    The freeze: unfrozen (nothing stopped, the frozen observers run on), frozen_keep_reporting (recorded as
    stopped, yet they report throughout), partial_freeze (Chrome's renderer found running after the stop, its
    page reports throughout), frozen_queued (the frozen page's reports of the stop arrive after the thaw, by
    their own clock from within the stop). WebKit: webkit_runs (Safari's page reports while Safari is stopped),
    webkit_silent_before (no report right before the stop), webkit_skip (the step was not run)."""
    os.makedirs(folder, exist_ok=True)
    slow = knobs.get("slow", {})
    never = knobs.get("never", {})
    steps, timeline, t = [], [("start", T - 100, "UTC", None)], T
    long_watch = bool(slow or never or knobs.get("thin") or knobs.get("frozen_never") or knobs.get("notick"))
    for sid, experiment, method, target in CHANGES:
        t0 = t
        delay = 1.4 if method.startswith("daemon:") or method == "systemsetup" else 0.1
        failed = sid in knobs.get("link_fails", set())
        t_link = None if failed else t0 + delay
        t_thaw = (t_link or t0) + 5
        t_end = (t0 + 31) if failed else t_link + (30 if long_watch else 13)
        count, record = freeze_record(t0, knobs)
        step = {"id": sid, "experiment": experiment, "kind": "change", "method": method, "target": target,
                "linkWanted": "%s/%s" % (TZDIR, target), "t0": t0, "tLink": t_link, "tThaw": t_thaw, "tEnd": t_end,
                "linkAfter": "%s/%s" % (TZDIR, timeline[-1][2] if failed else target), "pinned": "Asia/Kathmandu",
                "note": "", "settle": "settled", "frozenPids": count, "frozen": record}
        if method.startswith("daemon:"):
            step["daemon"] = {"uid": 0, "euid": 0, "ppid": 1, "managername": "System",
                              "asuserManagername": "Aqua" if "asuser" in method else "", "exit": 0,
                              "stdout": "Set TimeZone: " + target, "stderr": "", "error": "", "posted": [],
                              "started": t0 + 0.2, "finished": t0 + 1.6}
            step["daemon"].update(knobs.get("context", {}).get(sid, {}))
        steps.append(step)
        if not failed:
            timeline.append((sid, t_link, target, t_thaw))
        t = t_end + 1.0
    # E3 C and D
    for index, (sid, key, positive) in enumerate([("E3C0", "", False), ("E3CP", "", True),
                                                   ("E3C1", "com.apple.system.timezone", False),
                                                   ("E3C2", "SignificantTimeChangeNotification", False)]):
        start = t
        t0 = start + 2.0 if not knobs.get("trick_late") else start + 0.6
        rows = [{"kind": "start", "t": start, "current": "Asia/Kolkata"},
                {"kind": "watching", "t": start + 0.01, "distributed": [], "darwin": []},
                {"kind": "tz-set", "t": start + 0.05 if not knobs.get("trick_late") else start + 0.4, "current": "Asia/Kolkata"}]
        reset_at = None
        if positive:
            reset_at = start + 4.0
            if not knobs.get("trick_blind"):
                rows.append({"kind": "reset-called", "t": reset_at, "current": "Pacific/Auckland"})
            else:
                rows.append({"kind": "reset-called", "t": reset_at, "current": "Asia/Kolkata"})
        elif key == "com.apple.system.timezone" and not knobs.get("trick_blind") and not knobs.get("post_failed"):
            reset_at = t0 + 0.3
            rows.append({"kind": "NSSystemTimeZoneDidChange", "t": reset_at, "current": "Pacific/Auckland"})
        x = start + 0.25
        while x < start + 9:
            current = "Pacific/Auckland" if (reset_at and x >= reset_at and not knobs.get("trick_blind")) else "Asia/Kolkata"
            rows.append({"kind": "sample", "t": x, "current": current})
            x += 0.25
        rows.sort(key=lambda row: row["t"])
        dump(os.path.join(folder, "e3-%s-watch.jsonl" % sid), rows)
        failed = bool(key) and knobs.get("post_failed")
        steps.append({"id": sid, "experiment": "E3", "kind": "key", "method": "post", "target": "", "t0": t0, "tLink": None,
                      "tEnd": t0 + 5, "post": key, "posted": bool(key) and not failed, "watch": "e3-%s-watch.jsonl" % sid,
                      "trickZone": "Pacific/Auckland", "positiveControl": positive, "note": "the post failed" if failed else ""})
        t = t0 + 6
    d0 = t
    steps.append({"id": "E3D", "experiment": "E3", "kind": "wrong-prefix", "method": "link", "target": "Pacific/Honolulu",
                  "linkWanted": "/usr/share/zoneinfo/Pacific/Honolulu", "t0": d0, "tLink": d0 + 0.1, "tEnd": d0 + 11,
                  "linkAfter": "/usr/share/zoneinfo/Pacific/Honolulu", "fresh": "e3-E3D-fresh.json", "note": ""})
    save_json(os.path.join(folder, "e3-E3D-fresh.json"), {"foundation": {"zone": "GMT", "offsetSeconds": 0}, "libc": {"abbreviation": "HST", "gmtoffSeconds": -36000},
               "webkit": {"zone": "Pacific/Honolulu"}})
    timeline.append(("E3D", d0 + 0.1, "Pacific/Honolulu", None))
    # E2W: Safari's own processes stopped for 10 s (zs_webkit_freeze)
    w0 = d0 + 13
    w_cont = w0 + 10.0
    if knobs.get("webkit_skip"):
        steps.append({"id": "E2W", "experiment": "E2", "kind": "skipped", "method": "webkit-freeze", "target": "safari",
                      "why": "Safari is not installed"})
    else:
        steps.append({"id": "E2W", "experiment": "E2", "kind": "webkit-freeze", "method": "safari:sigstop", "target": "safari",
                      "t0": w0, "tLink": None, "tCont": w_cont, "tEnd": w_cont + 4.2, "safariPid": 701,
                      "stopped": {"t": w0, "tDone": w0 + 0.05, "count": 1, "missed": [],
                                  "pids": [{"pid": 701, "group": "safari", "state": "T", "name": "Safari", "ppid": 1, "pass": 1}]},
                      "webkitServices": {"appPid": 701, "appTree": [701], "services": [
                          {"pid": 711, "ppid": 1, "name": "com.apple.WebKit.WebContent", "inAppTree": False, "responsiblePid": 701,
                           "responsibleName": "Safari", "responsibleIsApp": True},
                          {"pid": 712, "ppid": 1, "name": "com.apple.WebKit.Networking", "inAppTree": False, "responsiblePid": 701,
                           "responsibleName": "Safari", "responsibleIsApp": True}]}})
    end_all = w_cont + 6
    dump(os.path.join(folder, "e23-steps.jsonl"), steps)

    def zone_for(name, x, frozen=False):
        zone = timeline[0][2]
        for sid, when, target, thaw in timeline[1:]:
            if sid in never.get(name, set()):
                continue
            lag = slow.get(name, 0.3)
            if frozen:
                if thaw is None:
                    lag_at = when + lag
                elif knobs.get("frozen_never") and sid not in SESSION:
                    continue
                else:
                    lag_at = thaw + 0.5
            else:
                lag_at = when + lag
            if x >= lag_at:
                zone = target
        return zone

    def frozen_now(x):
        for sid, when, target, thaw in timeline[1:]:
            if thaw is not None and when - 2.4 <= x < thaw:
                return True
        return False

    def stopped(group, x):
        """Whether the frozen observers of this group cannot report at x."""
        if knobs.get("unfrozen") or knobs.get("frozen_keep_reporting"):
            return False
        if knobs.get("partial_freeze") and group == "chrome-frozen":
            return False
        return frozen_now(x)

    def runs_frozen(group):
        """Whether they follow the zone as running observers do (they were never really stopped)."""
        return knobs.get("unfrozen") or knobs.get("frozen_keep_reporting") or (knobs.get("partial_freeze") and group == "chrome-frozen")

    def silent(name, x):
        if knobs.get("thin") == name:
            e2a = next(step for step in steps if step["id"] == "E2a")
            return e2a["tLink"] + 0.7 < x < e2a["tEnd"] + 0.5
        if name.startswith("safari-") and not knobs.get("webkit_skip"):
            if knobs.get("webkit_silent_before") and w0 - 5 <= x < w0:
                return True
            if not knobs.get("webkit_runs") and w0 + 0.01 <= x < w_cont:
                return True
        return False

    probes, watch, cloop, date, ticks = [], [{"kind": "watching", "t": T - 99, "distributed": ["NSSystemTimeZoneDidChangeDistributedNotification"],
                                             "darwin": ["com.apple.system.timezone", "SignificantTimeChangeNotification"]}], [], [], []
    queued = []
    x = T - 30
    while x < end_all:
        for src, prefix, frozen in (("plain", "app", False), ("frozen", "frozen-app", True)):
            if frozen and stopped("probe-frozen", x):
                continue
            if silent(prefix + "-foundation", x):
                continue
            really = frozen and not runs_frozen("probe-frozen")
            fz = zone_for(prefix + "-foundation", x, really)
            lz = zone_for(prefix + "-libc", x, really)
            probes.append({"src": src, "t": x, "foundation": {"zone": fz, "offsetSeconds": off(fz, x), "autoupdatingZone": fz},
                           "libc": {"gmtoffSeconds": off(lz, x)}})
        probes.append({"src": "pinned", "t": x + 0.1, "foundation": {"zone": "Asia/Kathmandu", "offsetSeconds": off("Asia/Kathmandu", x)},
                       "libc": {"gmtoffSeconds": off("Asia/Kathmandu", x)}})
        if not knobs.get("notzwatch"):
            cz, wz = zone_for("cli-foundation", x + 0.2), zone_for("cli-libc-watch", x + 0.2)
            watch.append({"kind": "sample", "t": x + 0.2, "current": cz, "currentOffset": off(cz, x), "autoupdating": cz, "system": cz,
                          "libcOffset": off(wz, x)})
        lz = zone_for("cli-libc-loop", x + 0.3)
        cloop.append("%.3f X %d" % (x + 0.3, off(lz, x)))
        dz = zone_for("new-process-date", x)
        o = off(dz, x)
        date.append("%d %s%02d%02d X" % (int(x), "+" if o >= 0 else "-", abs(o) // 3600, (abs(o) % 3600) // 60))
        if not knobs.get("notick"):
            for browser in ("chrome", "firefox", "safari", "chrome-frozen"):
                frozen = browser.endswith("-frozen")
                when = x + 0.4
                for src in ("main", "worker"):
                    name = "%s-%s" % (browser, src)
                    if silent(name, when):
                        continue
                    if frozen and stopped("chrome-frozen", when):
                        if knobs.get("frozen_queued"):
                            # The page ran, its report waited for the stopped network process: it arrives after the thaw.
                            thaw = next(th for sid, wh, tg, th in timeline[1:] if th is not None and wh - 2.4 <= when < th)
                            bz = zone_for(name, when)
                            queued.append({"t": thaw + 0.05, "c": round(when - 0.003, 3), "run": "e23-" + browser, "src": src,
                                           "zone": bz, "off": str(-off(bz, when) // 60)})
                        continue
                    bz = zone_for(name, when, frozen and not runs_frozen("chrome-frozen"))
                    ticks.append({"t": when, "c": round(when - 0.003, 3), "run": "e23-" + browser, "src": src, "zone": bz,
                                  "off": str(-off(bz, x) // 60)})
        x += 1.0
    for sid, when, target, thaw in timeline[1:]:
        if knobs.get("notzwatch") or sid in never.get("cli-foundation", set()):
            continue
        watch.append({"kind": "NSSystemTimeZoneDidChange", "t": when + slow.get("cli-foundation", 0.3), "current": target, "currentOffset": off(target, when),
                      "autoupdating": target, "system": target, "libcOffset": off(target, when)})
    dump(os.path.join(folder, "e23-probes.jsonl"), probes)
    if not knobs.get("notzwatch"):
        dump(os.path.join(folder, "e23-watch.jsonl"), sorted(watch, key=lambda row: row["t"]))
    save(os.path.join(folder, "e23-cloop.txt"), "\n".join(cloop) + "\n")
    save(os.path.join(folder, "e23-date.txt"), "\n".join(date) + "\n")
    dump(os.path.join(folder, "e23-ticks.jsonl"), sorted(ticks + queued, key=lambda row: row["t"]))
    with open(os.path.join(folder, "e23-notifyutil.txt"), "w", encoding="utf-8") as handle:
        for sid, when, target, thaw in timeline[1:]:
            handle.write("[1] %d.%03d com.apple.system.timezone 0 port\n" % (int(when), int((when % 1) * 1000)))
    observers = [
        {"group": "cloop", "expected": True, "started": True, "why": ""},
        {"group": "date", "expected": True, "started": True, "why": ""},
        {"group": "tzwatch", "expected": not knobs.get("notzwatch"), "started": not knobs.get("notzwatch"),
         "why": "zcspike-tzwatch was not built" if knobs.get("notzwatch") else ""},
        {"group": "probe-plain", "expected": True, "started": True, "why": ""},
        {"group": "probe-pinned", "expected": True, "started": True, "why": ""},
        {"group": "probe-frozen", "expected": True, "started": True, "why": ""},
    ]
    for browser in ("chrome-frozen", "chrome", "firefox", "safari"):
        observers.append({"group": browser, "expected": True, "started": not knobs.get("notick"),
                          "why": "the tick server did not start" if knobs.get("notick") else ""})
    dump(os.path.join(folder, "e23-observers.jsonl"), observers)
    save(os.path.join(folder, "e23-browsers-installed.txt"), "chrome\nfirefox\nsafari\n")


def make_e1(folder, entitled=True, runs=(0, 2), writers=("tzlinkd",), preboot_follows=True, fs_ran=True, changed=True):
    os.makedirs(folder, exist_ok=True)

    def capture(name, command, code, out, err=""):
        with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
            handle.write("command: %s\nexit: %d\n--- stdout\n%s--- stderr\n%s" % (command, code, out, err))
    capture("e1-listtimezones-root.txt", "sudo -n /usr/sbin/systemsetup -listtimezones", 0,
            "Time Zones:\n Asia/Tokyo\n Asia/Calcutta\n GMT\n")
    capture("e1-listtimezones-user.txt", "/usr/sbin/systemsetup -listtimezones", 0, "Time Zones:\n Asia/Tokyo\n")
    capture("e1-gettimezone-root.txt", "x", 0, "Time Zone: UTC\n")
    capture("e1-gettimezone-user.txt", "x", 1, "", "You need administrator access to run this tool... exiting!\n")
    save(os.path.join(folder, "e1-candidates.txt"), "systemsetup\t/usr/sbin/systemsetup\ntzlinkd\t/usr/libexec/tzlinkd\n")
    allow = "<key>com.apple.tzlink.allow</key><true/>" if entitled else ""
    save(os.path.join(folder, "e1-entitlements-systemsetup.plist"), 
        'Executable=/usr/sbin/systemsetup\n<?xml version="1.0"?><plist version="1.0"><dict>%s</dict></plist>\n' % allow)
    save(os.path.join(folder, "e1-entitlements-tzlinkd.plist"), 
        '<?xml version="1.0"?><plist version="1.0"><dict><key>com.apple.rootless.storage.timezone</key><true/></dict></plist>\n')
    save(os.path.join(folder, "e1-tzlink-strings.txt"), "# /usr/libexec\n/usr/libexec/tzlinkd\n")
    save(os.path.join(folder, "e1-tzlinkd-before.txt"), "system/com.apple.tzlinkd = {\n\truns = %d\n}\n" % runs[0])
    save(os.path.join(folder, "e1-tzlinkd-after-tokyo.txt"), "system/com.apple.tzlinkd = {\n\truns = %d\n}\n" % runs[1])
    lines = ["fs_usage: ran (52000 lines in all)" if fs_ran else "fs_usage: gave nothing:"]
    for writer in writers if fs_ran else ():
        lines.append("13:47:33.163870  unlink   /private/etc/localtime   0.000030   %s.88123" % writer)
        lines.append("13:47:33.163901  symlink  /private/etc/localtime   0.000041   %s.88123" % writer)
    lines.append("13:47:33.170001  readlink /private/etc/localtime   0.000004   Finder.4411")
    save(os.path.join(folder, "e1-fsusage.txt"), "\n".join(lines) + "\n")
    save(os.path.join(folder, "e1-preboot-before.txt"), 
        "link (as root): /var/db/timezone/zoneinfo/UTC\nlink (as runner): Permission denied\n")
    sets = []
    for tag, zone, who, took in (("user-tokyo", "Asia/Tokyo", "user", False), ("root-tokyo", "Asia/Tokyo", "root", changed),
                                 ("root-tokyo-again", "Asia/Tokyo", "root", True), ("root-utc", "UTC", "root", False),
                                 ("root-kolkata", "Asia/Kolkata", "root", False), ("root-calcutta", "Asia/Calcutta", "root", True),
                                 ("root-nonsense", "Not/A_Zone", "root", False), ("root-gmt", "GMT", "root", True)):
        after = "%s/%s" % (TZDIR, zone) if took else "%s/UTC" % TZDIR
        preboot = after if (preboot_follows and took) else "%s/UTC" % TZDIR
        sets.append({"tag": tag, "zone": zone, "who": who, "exit": 0, "linkBefore": "%s/UTC" % TZDIR, "linkAfter": after,
                     "statBefore": {"inode": 1, "ctimeNs": 1}, "statAfter": {"inode": 2 if took else 1, "ctimeNs": 2 if took else 1},
                     "preboot": preboot, "prebootZoneFile": "yes" if took else "no"})
        capture("e1-set-%s.txt" % tag, "systemsetup -settimezone " + zone, 0, ("Set TimeZone: %s\n" % zone) if took else
                "%s is not a valid timezone.\n" % zone)
    dump(os.path.join(folder, "e1-sets.jsonl"), sets)


def make_e5(folder, marker=True, root_lines=3, marker_lines=1, boxed_log=0, boxed_ps=False, city_keys=False, running=True,
            sandboxed=True):
    os.makedirs(folder, exist_ok=True)

    def report(plain):
        readable = plain
        return {
            "sandboxed": not plain and sandboxed, "localtime": {"ok": True, "ctime": 1796100000.5},
            "preboot": {"listing": {"ok": readable, "count": 2}, "link": {"ok": readable}, "sysctlUUIDReadable": readable},
            "cityKeys": {"zcspike.e5.marker": {"cfpreferencesAnyUser": {"present": readable and marker},
                                               "userDefaults": {"present": False}}},
            "globalPreferencesFile": {"ok": readable}, "timezoneAuto": {"active": {"present": False}},
            "timedPreferences": {"ok": False}, "launchDaemons": {"ok": readable, "hasLabel": readable},
            "processes": {"ok": True, "hasHelper": readable or boxed_ps, "helperArguments": {"ok": False, "error": "Invalid argument"}},
            "logShow": {"ok": readable, "systemsetupLines": root_lines if readable else boxed_log,
                        "markerLines": marker_lines if readable else 0},
            "osLogStore": {"ok": False, "error": "no entitlement"}, "ps": {"ok": True, "hasHelper": readable or boxed_ps},
            "launchctlPrint": {"ok": readable},
        }
    save_json(os.path.join(folder, "e5-traces-plain.json"), report(True))
    save_json(os.path.join(folder, "e5-traces-sandboxed.json"), report(False))
    dump(os.path.join(folder, "e5-root.jsonl"), [
        {"logMode": "window", "logSystemsetupLines": root_lines, "logMarkerLines": marker_lines,
         "cityKeys": {"com.apple.preferences.timezone.selected_city": city_keys, "com.apple.TimeZonePref.Last_Selected_City": False},
         "marker": "zcspike.e5.marker" if marker else "", "markerPresent": marker, "globalPreferencesFile": True,
         "timezoneAutoKey": False, "timedPreferences": True, "prebootVolume": True, "prebootCopy": True,
         "launchDaemonPlist": True, "linkCtimeNs": 1796100000500000000},
        {"helperRunningBeforePlain": running}, {"helperRunningBeforeSandboxed": running}])
    save_json(os.path.join(folder, "e5-shell.json"), {"user": "runner", "adminGroup": 1, "logSystemsetupLines": root_lines, "psShowsHelper": 1})
    save(os.path.join(folder, "e5-residue.txt"), "")
