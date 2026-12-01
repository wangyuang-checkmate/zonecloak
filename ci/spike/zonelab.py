#!/usr/bin/env python3
"""Small tools and the analysis of the system-zone experiments E1, E2, E3 and E5 (ci/spike/zone.sh).

Tools (paths always come from the caller):
  plist OUT LABEL PROGRAM LOG [ARG...]   a launchd property list for a one-shot job (RunAtLoad, no KeepAlive)
  infoplist OUT BUNDLE_ID EXECUTABLE     the Info.plist of a small accessory app (no Dock icon)
  wait-link TEXT SECONDS                 wait until /private/etc/localtime holds TEXT; print when it was seen
  wait-tick LOG RUN SECONDS              wait until the tick page of RUN has reported
  wait-kind FILE KIND SECONDS            wait until a JSON line of that kind is in FILE (zcspike-tzwatch)
  sample OUT STOPFILE SECONDS NAME=FILE...   follow the JSON files zcprobe `stay` keeps rewriting
  settle DATA ZONE T0 TLINK THAWFILE MAXEND  watch a change until every observer has followed, or MAXEND
  lstat [PATH]                           lstat of the link as one JSON object (nanoseconds kept)
  citykeys                               the two city keys of the any-user global preferences, as shapes only
  remaining T0 SECONDS                   seconds left until T0 + SECONDS, never negative
  logtime EPOCH                          EPOCH as "YYYY-MM-DD HH:MM:SS+0000", the form `log show --start` takes
  json-field FILE KEY                    one top-level field of a JSON file (empty when there is none)
  redact                                 copy stdin to stdout with addresses and volume identifiers replaced
  manpage                                stdin (a manual page) reduced to the lines about the zone options
  names                                  stdin (`strings` output) reduced to names that may be notifications
  fsusage                                stdin (`fs_usage -w -f filesys`) reduced to what touched the zone link
  freeze-record STOPPED SCAN T0 T1       what zs_freeze stopped (PID<tab>GROUP[<tab>PASS] lines), checked right after:
                                         each process's state (T: stopped) and what a new search finds running
  webkit-services PID                    WebKit's processes (name, parent, whether in PID's tree, whom launchd
                                         holds responsible for them [unverified]); pids and short names only
Analysis (each writes its summary into DATA and prints verdict lines ID|VERDICT|SUMMARY):
  e1 DATA      lab DATA      e5 DATA
Absent data is never a PASS or a FAIL: a verdict that rests on readings that are not there is INCONCLUSIVE.
"""

import functools
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import sys
import time
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

LINK = "/private/etc/localtime"
TZDIR = "/var/db/timezone/zoneinfo"
ZONE_FILES = os.environ.get("ZC_ZONE_FILES_FOR_TESTS", TZDIR)    # where E1 walks the zone files; a test may point elsewhere
CITY_KEYS = ["com.apple.preferences.timezone.selected_city", "com.apple.TimeZonePref.Last_Selected_City"]
FOLLOW_SECONDS = 10.0          # "follows": shows the new zone within this long of the change (of the thaw, when frozen)
WINDOW_SECONDS = 30.0          # how long a change is watched at most; "not-followed" needs readings up to its end
FROZEN_WINDOW_SECONDS = 24.0   # the same, counted from the thaw (5 s after the change)
SPAN_SLACK = 3.0               # the last reading of a "not-followed" observer is at most this long before the end
STABLE_SECONDS = 2.0           # a change is over early once every observer has shown the new zone this long
SETTLE_MIN_SECONDS = 12.0      # ... and never before this long after the change
SAMPLES = ([datetime(2026, month, 15, 12, tzinfo=timezone.utc) for month in range(1, 13)]
           + [datetime(2027, month, 15, 12, tzinfo=timezone.utc) for month in (1, 4, 7, 10)])

# The observers of the lab, by the group the shell starts them in (e23-observers.jsonl).
GROUPS = {
    "probe-plain": ["app-foundation", "app-libc"],            # zcprobe `stay`: an AppKit app
    "tzwatch": ["cli-foundation", "cli-libc-watch"],          # Foundation process with a run loop
    "cloop": ["cli-libc-loop"],                               # C process without a run loop
    "date": ["new-process-date"],                             # a new process every second
    "chrome": ["chrome-main", "chrome-worker"],
    "firefox": ["firefox-main", "firefox-worker"],
    "safari": ["safari-main", "safari-worker"],
}
FROZEN_GROUPS = {                                             # SIGSTOP 1 s before each change, SIGCONT 5 s after it
    "probe-frozen": ["frozen-app-foundation", "frozen-app-libc"],
    "chrome-frozen": ["chrome-frozen-main", "chrome-frozen-worker"],
    "firefox-frozen": ["firefox-frozen-main", "firefox-frozen-worker"],
}
COUNTERPART = {"frozen-app-foundation": "app-foundation", "frozen-app-libc": "app-libc",
               "chrome-frozen-main": "chrome-main", "chrome-frozen-worker": "chrome-worker",
               "firefox-frozen-main": "firefox-main", "firefox-frozen-worker": "firefox-worker"}
FROZEN_GROUP_OF = {name: group for group, names in FROZEN_GROUPS.items() for name in names}
PINNED = ["pinned-foundation", "pinned-libc"]                 # zcprobe pinned with TZ: must never move
EXTRA = ["app-autoupdating", "cli-autoupdating", "cli-nstimezone-system"]   # reported, never judged
# The clear results, ranked: an observer does worse than the session only by a higher rank. "flapped" and
# "not-followed" both end on another zone. unclear, no-data and already are no class: nothing to compare.
CLASS_RANK = {"followed": 0, "late": 1, "flapped": 2, "not-followed": 2}
SESSION_STEPS = ("E2-0", "E3A")                               # changes made from the session: the controls
VARIANTS = ("E2a", "E2b", "E2c")
LAYER_STEPS = ("E2-0", "E2a", "E2b", "E2c", "E3A", "E3B", "E3B1", "E3B2")   # every change of the lab
FREEZE_START_SLACK = 0.3       # readings this soon after the last SIGSTOP are not held against the freeze
FREEZE_END_SLACK = 0.2         # ... nor this close before the thaw (taken right before SIGCONT)
WEBKIT_NOT_COVERED = ("WebKit (Safari, WKWebView apps): their page processes are WebKit's XPC services, started by "
                      "launchd, outside the app's bundle and process tree, so the frozen browser here is Chrome or "
                      "Firefox; E2-freeze-webkit measures what stopping only the app's own processes does to a Safari page "
                      "(for WKWebView apps the same is inferred, not measured)")


# --- small helpers ---------------------------------------------------------------------------

def load_json(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def load_jsonl(path):
    rows = []
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    value = json.loads(line)
                except ValueError:
                    continue
                if isinstance(value, dict):
                    rows.append(value)
    except OSError:
        pass
    return rows


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return None


def write_json(path, value):
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=1, sort_keys=True)


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def parse_capture(path):
    """A file written by zs_capture: the command, its exit status, its output and its errors apart."""
    text = read_text(path)
    if text is None:
        return None
    out = {"command": "", "exit": None, "stdout": "", "stderr": ""}
    match = re.search(r"^command: (.*)$", text, re.M)
    if match:
        out["command"] = match.group(1)
    match = re.search(r"^exit: (-?\d+)$", text, re.M)
    if match:
        out["exit"] = int(match.group(1))
    if "--- stdout\n" in text:
        rest = text.split("--- stdout\n", 1)[1]
        if "--- stderr\n" in rest:
            out["stdout"], out["stderr"] = rest.split("--- stderr\n", 1)
        else:
            out["stdout"] = rest
    return out


def lines_of(text, limit=8):
    return [line.rstrip() for line in (text or "").splitlines() if line.strip()][:limit]


@functools.lru_cache(maxsize=4096)
def same_zone(a, b):
    """Two names are the same zone when they agree on the offset at every sample date (Asia/Calcutta, Asia/Kolkata)."""
    if not a or not b:
        return False
    if a == b:
        return True
    try:
        first, second = ZoneInfo(a), ZoneInfo(b)
        return all(t.astimezone(first).utcoffset() == t.astimezone(second).utcoffset() for t in SAMPLES)
    except Exception:
        return False


def offset_at(zone, when):
    try:
        return int(datetime.fromtimestamp(when, ZoneInfo(zone)).utcoffset().total_seconds())
    except Exception:
        return None


def clean(text):
    """One line of a verdict summary: no field separator, no line breaks."""
    return re.sub(r"\s+", " ", str(text).replace("|", "/")).strip()[:600]


def emit(identifier, value, summary):
    print("%s|%s|%s" % (identifier, value, clean(summary)))


# --- tools ------------------------------------------------------------------------------------

def tool_plist(out, label, program, log, arguments):
    job = {"Label": label, "ProgramArguments": [program] + list(arguments), "RunAtLoad": True,
           "StandardOutPath": log, "StandardErrorPath": log}
    with open(out, "wb") as handle:
        plistlib.dump(job, handle)
    return 0


def tool_infoplist(out, identifier, executable):
    info = {"CFBundleIdentifier": identifier, "CFBundleName": executable, "CFBundleExecutable": executable,
            "CFBundlePackageType": "APPL", "CFBundleInfoDictionaryVersion": "6.0", "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1", "LSMinimumSystemVersion": "15.0", "LSUIElement": True}
    with open(out, "wb") as handle:
        plistlib.dump(info, handle)
    return 0


def tool_wait_link(text, seconds):
    deadline = time.time() + float(seconds)
    while True:
        try:
            seen = os.readlink(LINK)
        except OSError:
            seen = None
        if seen == text:
            print("%.3f" % time.time())
            return 0
        if time.time() >= deadline:
            return 1
        time.sleep(0.02)


def tool_wait_tick(log, run, seconds):
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        if any(row.get("run") == run for row in load_jsonl(log)):
            return 0
        time.sleep(0.5)
    return 1


def tool_wait_kind(path, kind, seconds):
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        if any(row.get("kind") == kind for row in load_jsonl(path)):
            return 0
        time.sleep(0.1)
    return 1


def tool_sample(out, stop, seconds, pairs):
    files = dict(pair.split("=", 1) for pair in pairs)
    last = {}
    deadline = time.time() + float(seconds)
    with open(out, "a", encoding="utf-8") as handle:
        while time.time() < deadline and not os.path.exists(stop):
            for name, path in files.items():
                report = load_json(path)
                if not isinstance(report, dict):
                    continue
                key = (report.get("updatedAt"), report.get("startTime"), report.get("pid"))
                if last.get(name) == key:
                    continue
                last[name] = key
                now = round(time.time(), 3)
                record = {"src": name, "t": report.get("updatedAt") or now, "tRead": now, "pid": report.get("pid"),
                          "foundation": report.get("foundation"), "libc": report.get("libc"),
                          "tz": (report.get("environment") or {}).get("TZ")}
                handle.write(json.dumps(record, sort_keys=True) + "\n")
                handle.flush()
            time.sleep(0.2)
    return 0


def lstat_of(path=LINK):
    try:
        info = os.lstat(path)
    except OSError as error:
        return {"exists": False, "error": error.strerror}
    out = {"exists": True, "inode": info.st_ino, "ctimeNs": info.st_ctime_ns, "mtimeNs": info.st_mtime_ns,
           "birthtime": getattr(info, "st_birthtime", None)}
    try:
        out["link"] = os.readlink(path)
    except OSError:
        out["link"] = None
    return out


def tool_lstat(path):
    print(json.dumps(lstat_of(path), sort_keys=True))
    return 0


def global_preferences():
    """The any-user global domain as cfprefsd serves it; the file itself when that does not work."""
    try:
        done = subprocess.run(["defaults", "export", "/Library/Preferences/.GlobalPreferences", "-"],
                              capture_output=True, timeout=20)
        if done.returncode == 0 and done.stdout:
            return plistlib.loads(done.stdout), "defaults export"
    except Exception:
        pass
    try:
        with open("/Library/Preferences/.GlobalPreferences.plist", "rb") as handle:
            return plistlib.load(handle), "file"
    except Exception as error:
        return None, "unreadable: %s" % type(error).__name__


def shape(value):
    """A preference value reduced to what may be published: present, type, the zones it names."""
    if value is None:
        return {"present": False}
    out = {"present": True, "type": type(value).__name__}
    if isinstance(value, dict):
        out["keys"] = sorted(value)
        if isinstance(value.get("TimeZoneName"), str):
            out["zone"] = value["TimeZoneName"]
    elif isinstance(value, list):
        out["count"] = len(value)
        out["zones"] = [item for item in value if isinstance(item, str) and "/" in item]
    return out


def tool_citykeys():
    domain, source = global_preferences()
    out = {"source": source}
    for key in CITY_KEYS:
        out[key] = shape((domain or {}).get(key))
    print(json.dumps(out, sort_keys=True))
    return 0


def tool_remaining(t0, seconds):
    print("%.3f" % max(0.0, float(t0) + float(seconds) - time.time()))
    return 0


def tool_logtime(epoch):
    print(time.strftime("%Y-%m-%d %H:%M:%S+0000", time.gmtime(float(epoch))))
    return 0


def tool_json_field(path, key):
    value = load_json(path)
    if isinstance(value, dict) and value.get(key) is not None:
        print(value[key])
    return 0


ADDRESS = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
ADDRESS6 = re.compile(r"\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b")
UUID = re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")
LONG_HEX = re.compile(r"\b[0-9A-Fa-f]{32,}\b")


def redact_text(text):
    return ADDRESS6.sub("<ipv6>", ADDRESS.sub("<ipv4>", LONG_HEX.sub("<hex>", UUID.sub("<uuid>", text))))


def tool_redact():
    for line in sys.stdin:
        sys.stdout.write(redact_text(line))
    return 0


def tool_manpage():
    """Only the manual's lines about the zone options (and Full Disk Access), and a digest of the whole page."""
    text = sys.stdin.read()
    lines = text.splitlines()
    keep, shown = set(), []
    for index, line in enumerate(lines):
        if re.search(r"settimezone|gettimezone|listtimezones|Full Disk Access", line, re.I):
            keep.update(range(index, min(len(lines), index + 4)))
    for index in sorted(keep)[:80]:
        shown.append(lines[index].rstrip())
    print("\n".join(shown))
    print("[%d of %d lines kept; sha256 of the whole page: %s]"
          % (len(shown), len(lines), hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()))
    return 0


# Names that are documented constants (their string values are not; harmless to watch if wrong) and one
# the research saw named in forum posts [unverified]. The rest come from the binaries on the runner.
KNOWN_NAMES = ["NSSystemTimeZoneDidChangeNotification", "kCFTimeZoneSystemTimeZoneDidChangeNotification",
               "NSSystemTimeZoneDidChangeDistributedNotification"]


def tool_names():
    found = list(KNOWN_NAMES)
    for line in sys.stdin:
        for word in re.findall(r"[A-Za-z][A-Za-z0-9_.-]{5,119}", line):
            if not re.search(r"time.?zone|SignificantTime", word, re.I):
                continue
            if not re.search(r"Notification|DidChange|Changed|Change$|\.change", word, re.I):
                continue
            if "/" in word or word in found:
                continue
            found.append(word)
            if len(found) >= 60:
                break
        if len(found) >= 60:
            break
    print("\n".join(found))
    return 0


WRITE_CALLS = {"unlink", "unlinkat", "symlink", "symlinkat", "rename", "renameat", "renameatx_np", "renamex_np",
               "link", "linkat", "exchangedata", "clonefileat"}


def fsusage_rows(text):
    """Lines of `fs_usage -w -f filesys`: the call, the path that holds 'localtime', the process (no thread id)."""
    rows = []
    for line in (text or "").splitlines():
        if "localtime" not in line:
            continue
        tokens = line.split()
        if len(tokens) < 3:
            continue
        call = tokens[1]
        process = tokens[-1]
        match = re.match(r"^(.*)\.(\d+)$", process)
        if match:
            process = match.group(1)
        paths = [token for token in tokens if "localtime" in token]
        rows.append({"call": call, "process": process, "paths": paths, "write": call in WRITE_CALLS})
    return rows


def tool_fsusage():
    kept = 0
    for line in sys.stdin:
        if "localtime" in line and kept < 300:
            sys.stdout.write(redact_text(line))
            kept += 1
    return 0


def process_table():
    """Every process: pid -> (parent, state, short name). `ps -axo` reads the same on macOS and Linux."""
    try:
        done = subprocess.run(["ps", "-axo", "pid=,ppid=,stat=,comm="], capture_output=True, text=True, timeout=20)
    except Exception:
        return {}
    table = {}
    for line in done.stdout.splitlines():
        parts = line.split(None, 3)
        if len(parts) >= 3 and parts[0].isdigit() and parts[1].isdigit():
            name = os.path.basename(parts[3].strip()) if len(parts) > 3 else ""
            table[int(parts[0])] = (int(parts[1]), parts[2], name[:60])
    return table


def pid_rows(path):
    """PID<tab>GROUP[<tab>PASS] lines, as zs_freeze writes them."""
    rows = []
    for line in (read_text(path) or "").splitlines():
        parts = [part.strip() for part in line.split("\t")]
        if parts and parts[0].isdigit():
            rows.append((int(parts[0]), parts[1] if len(parts) > 1 else "", parts[2] if len(parts) > 2 else ""))
    return rows


def tool_freeze_record(stopped_path, scan_path, t_first, t_done):
    """What was stopped, as it is right after the stop: each process's state ("T" is stopped; "gone" has
    exited), and what the same search now finds that is not stopped ("missed"). Pids, groups and the
    short names of the programs only: no arguments, no paths."""
    table = process_table()
    stopped = pid_rows(stopped_path)
    known = {pid for pid, _, _ in stopped}

    def entry(pid, group):
        parent, state, name = table.get(pid) or (None, "gone", "")
        return {"pid": pid, "group": group, "state": state, "name": name, "ppid": parent}
    pids = []
    for pid, group, done_in in stopped[:64]:
        row = entry(pid, group)
        row["pass"] = int(done_in) if done_in.isdigit() else None
        pids.append(row)
    missed = [entry(pid, group) for pid, group, _ in pid_rows(scan_path) if pid not in known]
    missed = [row for row in missed if not row["state"].startswith(("T", "Z")) and row["state"] != "gone"][:64]
    print(json.dumps({"t": number(t_first), "tDone": number(t_done), "count": len(stopped), "pids": pids,
                      "missed": missed}, sort_keys=True))
    return 0


def tree_of(table, root):
    tree, frontier = {root}, [root]
    while frontier:
        parent = frontier.pop()
        for pid, (ppid, _, _) in table.items():
            if ppid == parent and pid not in tree:
                tree.add(pid)
                frontier.append(pid)
    return tree


def tool_webkit_services(app_pid):
    """WebKit's processes while the app is stopped: their names, parents, whether they are in the app's
    process tree, and whom launchd holds responsible for them. The last comes from `launchctl procinfo`
    (as root, 4 s each, three at most), whose output is not documented [unverified]: only the responsible
    pid and the name of the responsible program are kept, nothing else of what it prints."""
    table = process_table()
    try:
        app = int(app_pid)
    except ValueError:
        app = -1
    tree = tree_of(table, app) if app in table else set()
    services = [{"pid": pid, "ppid": ppid, "name": name, "inAppTree": pid in tree}
                for pid, (ppid, _, name) in sorted(table.items()) if name.startswith("com.apple.WebKit")][:24]
    asked = 0
    for service in sorted(services, key=lambda row: (not row["name"].endswith("WebContent"), row["pid"])):
        if asked >= 3:
            break
        asked += 1
        try:
            done = subprocess.run(["sudo", "-n", "/bin/launchctl", "procinfo", str(service["pid"])],
                                  capture_output=True, text=True, timeout=4)
            said = done.stdout or ""
        except Exception:
            said = ""
        match = re.search(r"^\s*responsible pid = (\d+)", said, re.M)
        path = re.search(r"^\s*responsible path = (.+)$", said, re.M)
        service["responsiblePid"] = int(match.group(1)) if match else None
        service["responsibleName"] = os.path.basename(path.group(1).strip())[:60] if path else None
        service["responsibleIsApp"] = (int(match.group(1)) == app) if match else None
    print(json.dumps({"appPid": app if app in table else None, "appTree": sorted(tree)[:32], "services": services},
                     sort_keys=True))
    return 0


# --- E1: systemsetup ---------------------------------------------------------------------------

def zone_files(root):
    """Every TZif file under the zone directory: whether tzlinkd would link it, and a digest of its contents."""
    found = {}
    for folder, folders, names in os.walk(root):
        folders[:] = [name for name in folders if name not in ("posix", "right")]
        relative = os.path.relpath(folder, root)
        for name in names:
            path = os.path.join(folder, name)
            zone = name if relative == "." else os.path.join(relative, name)
            try:
                info = os.lstat(path)
                with open(path, "rb") as handle:
                    content = handle.read()
            except OSError:
                continue
            if not content.startswith(b"TZif"):
                continue
            regular = stat.S_ISREG(info.st_mode)
            found[zone] = {
                "type": "file" if regular else "symlink" if stat.S_ISLNK(info.st_mode) else "other",
                "tzlinkdAccepts": regular and info.st_uid == 0 and info.st_gid == 0 and (info.st_mode & 0o777) == 0o644,
                "digest": hashlib.sha1(content).hexdigest(),
            }
    return found


def zone_tables(root):
    names = set()
    for table in ("zone1970.tab", "zone.tab"):
        for line in (read_text(os.path.join(root, table)) or "").splitlines():
            if line.startswith("#") or not line.strip():
                continue
            fields = line.split("\t")
            if len(fields) >= 3:
                names.add(fields[2].strip())
    return names


def listed_names(capture):
    if not capture:
        return []
    lines = [line.strip() for line in capture["stdout"].splitlines() if line.strip()]
    return [line for line in lines if not line.endswith(":")]


def names_report(data):
    capture = parse_capture(os.path.join(data, "e1-listtimezones-root.txt"))
    if not capture or capture.get("exit") != 0:
        return {"available": False, "why": "no list from systemsetup -listtimezones (run as root)"}
    listed = listed_names(capture)
    files = zone_files(ZONE_FILES)
    canonical = zone_tables(ZONE_FILES)
    by_digest = {}
    for zone, entry in files.items():
        by_digest.setdefault(entry["digest"], []).append(zone)
    listed_set = set(listed)
    refused_canonical = []
    for zone in sorted(canonical - listed_set):
        twins = sorted(name for name in by_digest.get((files.get(zone) or {}).get("digest"), []) if name in listed_set)
        refused_canonical.append({"name": zone, "present": zone in files,
                                  "tzlinkdAccepts": (files.get(zone) or {}).get("tzlinkdAccepts", False),
                                  "listedAlias": twins})
    legacy_listed = []
    for zone in sorted(listed_set - canonical):
        twins = sorted(name for name in by_digest.get((files.get(zone) or {}).get("digest"), []) if name in canonical)
        legacy_listed.append({"name": zone, "canonicalTwin": twins})
    return {
        "available": True,
        "listedCount": len(listed), "zoneFileCount": len(files), "canonicalCount": len(canonical),
        "listedButNoZoneFile": sorted(listed_set - set(files)),
        "zoneFilesNotListed": len(set(files) - listed_set),
        "canonicalNotListed": refused_canonical,
        "listedButNotCanonical": legacy_listed,
        "listedTzlinkdWouldRefuse": sorted(zone for zone in listed if not (files.get(zone) or {}).get("tzlinkdAccepts")),
        "symlinkedZones": sorted(zone for zone, entry in files.items() if entry["type"] == "symlink")[:50],
    }


def plist_keys(path):
    """The keys of a property list codesign printed; None when there is no file, {} when it has no plist."""
    text = read_text(path)
    if text is None:
        return None
    start = text.find("<?xml")
    if start < 0:
        start = text.find("<plist")
    if start < 0:
        return {}
    try:
        value = plistlib.loads(text[start:].encode("utf-8"))
        return value if isinstance(value, dict) else {}
    except Exception:
        return None


def runs_of(path):
    match = re.search(r"\bruns = (\d+)", read_text(path) or "")
    return int(match.group(1)) if match else None


def preboot_link_in(path):
    """The Preboot link text an e1-preboot-*.txt listing shows (as root), or None."""
    match = re.search(r"^link \(as root\): (/\S+)\s*$", read_text(path) or "", re.M)
    return match.group(1) if match else None


def analyse_e1(data):
    sets = {row.get("tag"): row for row in load_jsonl(os.path.join(data, "e1-sets.jsonl"))}
    names = names_report(data)
    write_json(os.path.join(data, "e1-names.json"), names)

    # Who may ask tzlinkd for a change: the entitlement of each named candidate, as a fact.
    candidates = {}
    for line in (read_text(os.path.join(data, "e1-candidates.txt")) or "").splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        keys = plist_keys(os.path.join(data, "e1-entitlements-%s.plist" % parts[0]))
        candidates[parts[0]] = {"path": parts[1], "readable": keys is not None,
                                "tzlinkAllow": None if keys is None else bool(keys.get("com.apple.tzlink.allow")),
                                "entitlements": None if keys is None else sorted(keys)}
    containing = [line.strip() for line in (read_text(os.path.join(data, "e1-tzlink-strings.txt")) or "").splitlines()
                  if line.startswith("/")]

    def set_view(tag):
        row = sets.get(tag)
        if not row:
            return None
        capture = parse_capture(os.path.join(data, "e1-set-%s.txt" % tag)) or {}
        before, after = row.get("statBefore") or {}, row.get("statAfter") or {}
        return {"zone": row.get("zone"), "who": row.get("who"), "exit": row.get("exit"),
                "linkBefore": row.get("linkBefore"), "linkAfter": row.get("linkAfter"),
                "linkChanged": row.get("linkBefore") != row.get("linkAfter"),
                "inodeChanged": before.get("inode") != after.get("inode"),
                "ctimeChanged": before.get("ctimeNs") != after.get("ctimeNs"),
                "preboot": row.get("preboot"), "prebootZoneFile": row.get("prebootZoneFile"),
                "stdout": lines_of(capture.get("stdout")), "stderr": lines_of(capture.get("stderr"))}

    views = {tag: set_view(tag) for tag in sets}
    tokyo = views.get("root-tokyo") or {}
    changed = (tokyo.get("linkAfter") or "").endswith("/Asia/Tokyo")

    # Mechanism: did tzlinkd run for the Tokyo set, and who wrote the link (fs_usage)?
    runs_before = runs_of(os.path.join(data, "e1-tzlinkd-before.txt"))
    runs_after = runs_of(os.path.join(data, "e1-tzlinkd-after-tokyo.txt"))
    runs_rose = runs_before is not None and runs_after is not None and runs_after > runs_before
    fs_text = read_text(os.path.join(data, "e1-fsusage.txt"))
    fs_rows = fsusage_rows(fs_text)
    writers = sorted({row["process"] for row in fs_rows if row["write"]
                      and any("etc/localtime" in path and ".zcspike" not in path for path in row["paths"])})
    fs_ran = bool(fs_text) and "fs_usage: ran" in fs_text
    writer_tzlinkd = any(name.startswith("tzlinkd") for name in writers)
    others = [name for name in writers if not name.startswith("tzlinkd")]
    tzlinkd_shown = runs_rose or writer_tzlinkd

    preboot_found = "no Preboot volume" not in (read_text(os.path.join(data, "e1-preboot-before.txt")) or "no Preboot volume")
    preboot_before = preboot_link_in(os.path.join(data, "e1-preboot-before.txt"))
    preboot_tokyo = tokyo.get("preboot") if (tokyo.get("preboot") or "").startswith("/") else None
    preboot_copy = preboot_found and bool(preboot_before or preboot_tokyo)
    preboot_followed = (preboot_tokyo or "").endswith("/Asia/Tokyo")

    log_text = read_text(os.path.join(data, "e1-log.txt")) or ""
    refused = {tag: views[tag] for tag in ("user-tokyo", "root-utc", "root-kolkata", "root-nonsense") if views.get(tag)}
    noop = views.get("root-tokyo-again") or {}
    entitled = {name: entry["tzlinkAllow"] for name, entry in candidates.items()}
    summary = {
        "changed": changed, "candidates": candidates, "binariesContainingTheString": containing,
        "tzlinkdRuns": {"before": runs_before, "afterTokyo": runs_after,
                        "afterAll": runs_of(os.path.join(data, "e1-tzlinkd-after.txt"))},
        "fsUsage": {"ran": fs_ran, "linesAboutTheLink": len(fs_rows), "linkWriters": writers},
        "tzlinkdShown": tzlinkd_shown, "tzlinkdLogLines": sum(1 for line in log_text.splitlines() if "tzlinkd" in line),
        "preboot": {"volumeFound": preboot_found, "copyBefore": preboot_before, "copyAfterTokyo": preboot_tokyo,
                    "copyExists": preboot_copy, "followed": preboot_followed,
                    "zoneFileAfterTokyo": tokyo.get("prebootZoneFile")},
        "sets": views, "noopRewritesLink": bool(noop.get("inodeChanged") or noop.get("ctimeChanged")),
        "listUser": parse_capture(os.path.join(data, "e1-listtimezones-user.txt")),
        "getUser": parse_capture(os.path.join(data, "e1-gettimezone-user.txt")),
        "getRoot": parse_capture(os.path.join(data, "e1-gettimezone-root.txt")),
        "citykeysBefore": load_json(os.path.join(data, "e1-citykeys-before.json")),
        "citykeysAfter": load_json(os.path.join(data, "e1-citykeys-after.json")),
        "names": {key: names.get(key) for key in ("available", "listedCount", "zoneFileCount", "canonicalCount", "zoneFilesNotListed")},
        "notRun": [row.get("tag") for row in load_jsonl(os.path.join(data, "e1-skipped.jsonl"))],
    }
    for key in ("listUser", "getUser", "getRoot"):
        if summary[key]:
            summary[key]["stdout"] = lines_of(summary[key]["stdout"], 4)
            summary[key]["stderr"] = lines_of(summary[key]["stderr"], 4)
    write_json(os.path.join(data, "e1-summary.json"), summary)

    def outcome(view):
        named = (view.get("linkAfter") or "").endswith("/" + (view.get("zone") or "?"))
        if named and view.get("linkChanged"):
            return "TOOK"
        return "already so" if named else "refused"
    refused_text = ", ".join("%s%s exit %s %s" % (view.get("zone"), " (no sudo)" if view.get("who") == "user" else "",
                                                  view.get("exit"), outcome(view))
                             for view in refused.values())
    india = views.get("root-calcutta") or {}
    entitled_text = ", ".join("%s=%s" % (name, value) for name, value in sorted(entitled.items())) or "none read"
    detail = ("com.apple.tzlink.allow: %s; %d binaries contain the string; tzlinkd runs %s->%s; fs_usage %s, link written by: %s; "
              "Preboot copy %s; refused: %s; Asia/Calcutta leaves the link at %s; no-op set rewrites the link=%s; "
              "%s canonical zones not listed"
              % (entitled_text, len(containing), runs_before, runs_after, "ran" if fs_ran else "gave nothing",
                 ", ".join(writers) or "nobody seen",
                 ("followed to Tokyo" if preboot_followed else "did not follow (%s)" % preboot_tokyo) if preboot_copy
                 else ("none on this system" if preboot_found else "no Preboot volume found"),
                 refused_text or "not run", india.get("linkAfter"), summary["noopRewritesLink"],
                 len(names["canonicalNotListed"]) if names.get("available") else "n/a"))
    if not changed:
        emit("E1", "INCONCLUSIVE", "sudo systemsetup -settimezone Asia/Tokyo did not move the link (%s); " % (
            "not run" if not tokyo else "exit %s" % tokyo.get("exit")) + detail)
    elif preboot_copy and not preboot_followed:
        emit("E1", "FAIL", "systemsetup changed the zone but the Preboot copy did not follow; " + detail)
    elif tzlinkd_shown:
        emit("E1", "PASS", "systemsetup's change goes through tzlinkd (%s)%s; " % (
            " and ".join(part for part, shown in (("its run count rose", runs_rose), ("fs_usage shows it writing the link",
                                                                                         writer_tzlinkd)) if shown),
            ", and the Preboot copy followed" if preboot_copy else "") + detail)
    elif fs_ran and others:
        emit("E1", "FAIL", "the link was written by %s, not by tzlinkd; " % ", ".join(others) + detail)
    else:
        emit("E1", "INCONCLUSIVE", "the zone changed, but neither tzlinkd's run count nor fs_usage showed who wrote the link; " + detail)
    return 0


# --- E2 and E3: the lab ------------------------------------------------------------------------

def observer_config(data):
    """Which observers the lab was meant to have, and why some were left out (e23-observers.jsonl).

    An observer whose tool was not there to start (tzwatch not built, browser not installed) is left
    out with a caveat. One that should have been there but gave nothing stays in: its "no-data" makes
    the verdict INCONCLUSIVE, never PASS."""
    core, frozen, caveats, groups = [], [], [], {}
    pinned = False
    for row in load_jsonl(os.path.join(data, "e23-observers.jsonl")):
        group = row.get("group")
        groups[group] = {"expected": bool(row.get("expected")), "started": bool(row.get("started")),
                         "why": row.get("why") or ""}
        if not row.get("expected"):
            if group in GROUPS or group in FROZEN_GROUPS:
                caveats.append("%s left out: %s" % (group, row.get("why") or "not available"))
            continue
        if group in GROUPS:
            core += [name for name in GROUPS[group] if name not in core]
        elif group in FROZEN_GROUPS:
            frozen += [name for name in FROZEN_GROUPS[group] if name not in frozen]
        elif group == "probe-pinned":
            pinned = True
    return {"core": core, "frozen": frozen, "pinned": pinned, "caveats": caveats, "groups": groups}


def lab_series(data):
    """Every observer's readings: (time, zone, offset, the reader's own clock). The last is there for the
    pages only (tickserver.py "c"): when the script ran, which can be long before its report arrived."""
    series = {}

    def add(name, when, zone, offset, client=None):
        when = number(when)
        if when is None:
            return
        series.setdefault(name, []).append((when, zone, offset, number(client)))

    for row in load_jsonl(os.path.join(data, "e23-probes.jsonl")):
        foundation, libc = row.get("foundation") or {}, row.get("libc") or {}
        prefix = {"plain": "app", "pinned": "pinned", "frozen": "frozen-app"}.get(row.get("src"))
        if prefix is None:
            continue
        add(prefix + "-foundation", row.get("t"), foundation.get("zone"), foundation.get("offsetSeconds"))
        add(prefix + "-libc", row.get("t"), None, libc.get("gmtoffSeconds"))
        if prefix == "app":
            add("app-autoupdating", row.get("t"), foundation.get("autoupdatingZone"), None)
    for row in load_jsonl(os.path.join(data, "e23-watch.jsonl")):
        if row.get("kind") in ("start", "sample", "end", "NSSystemTimeZoneDidChange", "cf"):
            add("cli-foundation", row.get("t"), row.get("current"), row.get("currentOffset"))
            add("cli-autoupdating", row.get("t"), row.get("autoupdating"), None)
            add("cli-nstimezone-system", row.get("t"), row.get("system"), None)
            add("cli-libc-watch", row.get("t"), None, row.get("libcOffset"))
    for line in (read_text(os.path.join(data, "e23-cloop.txt")) or "").splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                add("cli-libc-loop", float(parts[0]), None, int(parts[2]))
            except ValueError:
                pass
    for line in (read_text(os.path.join(data, "e23-date.txt")) or "").splitlines():
        match = re.match(r"^(\d+) ([+-])(\d\d)(\d\d)\b", line)
        if match:
            sign = 1 if match.group(2) == "+" else -1
            # date prints whole seconds: put the sample in the middle of its second
            add("new-process-date", int(match.group(1)) + 0.5, None, sign * (int(match.group(3)) * 3600 + int(match.group(4)) * 60))
    for row in load_jsonl(os.path.join(data, "e23-ticks.jsonl")):
        run = str(row.get("run", ""))
        if not run.startswith("e23-") or row.get("src") not in ("main", "worker"):
            continue
        try:
            offset = -int(row.get("off")) * 60
        except (TypeError, ValueError):
            offset = None
        add("%s-%s" % (run[4:], row["src"]), row.get("t"), row.get("zone"), offset, row.get("c"))
    for name in series:
        series[name].sort(key=lambda sample: sample[0])
    return series


def lab_events(data):
    events = []
    for row in load_jsonl(os.path.join(data, "e23-watch.jsonl")):
        kind = row.get("kind")
        if kind in ("NSSystemTimeZoneDidChange", "cf", "darwin", "distributed") and number(row.get("t")) is not None:
            events.append((float(row["t"]), "watch:" + kind, row.get("name") or kind))
    for line in (read_text(os.path.join(data, "e23-notifyutil.txt")) or "").splitlines():
        match = re.match(r"^\[\d+\]\s+(\d+)\.(\d+)\s+(\S+)", line)
        if match:
            events.append((float("%s.%s" % (match.group(1), match.group(2))), "notifyutil", match.group(3)))
    events.sort()
    return events


def watched_names(data):
    for row in load_jsonl(os.path.join(data, "e23-watch.jsonl")):
        if row.get("kind") == "watching":
            return {"distributed": row.get("distributed") or [], "darwin": row.get("darwin") or []}
    return None


def matches(sample, zone):
    when, seen_zone, seen_offset = sample[0], sample[1], sample[2]
    if seen_zone is None and seen_offset is None:
        return False
    if seen_zone is not None and not same_zone(seen_zone, zone):
        return False
    if seen_offset is not None and seen_offset != offset_at(zone, when):
        return False
    return True


def show(sample):
    if sample is None:
        return None
    return {"t": round(sample[0], 3), "zone": sample[1], "offset": sample[2]}


def reading_time(sample):
    """When the observer read the zone: its own clock where it reports one (the pages), else the time logged."""
    return sample[3] if len(sample) > 3 and sample[3] is not None else sample[0]


def judge(samples, zone, t0, reference, end, window=WINDOW_SECONDS):
    """Whether one observer showed ZONE within FOLLOW_SECONDS of `reference` (the link change, or the thaw).

    followed      the zone within FOLLOW_SECONDS, and nothing later shows anything else
    late          a reading at or after reference + FOLLOW_SECONDS still showed another zone; the zone came later
    not-followed  readings from reference + FOLLOW_SECONDS to the end of a full window, none of them the zone
    flapped       showed the zone, then something else again
    unclear       not enough readings to tell (silent around the 10 s mark, or not up to the window's end)
    already       the reading before the change showed the zone already: nothing to learn
    no-data       no reading after the change at all
    """
    before = [sample for sample in samples if sample[0] < t0]
    window_samples = [sample for sample in samples if t0 <= sample[0] < end]
    after = [sample for sample in window_samples if sample[0] >= reference - 0.05]
    out = {"before": show(before[-1] if before else None), "after": show(after[-1] if after else None),
           "samples": len(after),
           "lastSampleAfterChange": round(after[-1][0] - reference, 3) if after else None}
    if before and matches(before[-1], zone):
        out["result"] = "already"
        return out
    if not after:
        out["result"] = "no-data"
        return out
    hit = next((sample for sample in after if matches(sample, zone)), None)
    stale_after_limit = [sample for sample in after if sample[0] >= reference + FOLLOW_SECONDS and not matches(sample, zone)]
    if hit is None:
        covered = (end >= reference + window - 1.0 and after[-1][0] >= end - SPAN_SLACK and bool(stale_after_limit))
        out["result"] = "not-followed" if covered else "unclear"
        return out
    latency = max(0.0, hit[0] - reference)
    out["latency"] = round(latency, 3)
    out["fellBack"] = any(not matches(sample, zone) for sample in after if sample[0] > hit[0])
    if out["fellBack"]:
        out["result"] = "flapped"
    elif latency <= FOLLOW_SECONDS:
        out["result"] = "followed"
    elif any(sample[0] < hit[0] for sample in stale_after_limit):
        out["result"] = "late"
    else:
        out["result"] = "unclear"
    return out


def judge_pinned(samples, zone, t0, end):
    window = [sample for sample in samples if t0 <= sample[0] < end]
    if not window:
        return {"result": "no-data"}
    moved = [sample for sample in window if not matches(sample, zone)]
    return {"result": "kept" if not moved else "moved", "samples": len(window), "firstMoved": show(moved[0] if moved else None)}


def count_events(events, t0, end):
    counts = {}
    for when, source, name in events:
        if t0 - 0.5 <= when < end:
            key = "%s %s" % (source, name)
            counts[key] = counts.get(key, 0) + 1
    return counts


def link_wanted(step):
    return step.get("linkWanted") or "%s/%s" % (TZDIR, step.get("target") or "")


def change_reference(step):
    """When the link changed: what the watcher saw, else (latency unknown) the latest moment it can have."""
    if number(step.get("tLink")) is not None:
        return float(step["tLink"]), False
    if step.get("linkAfter") and step.get("linkAfter") == link_wanted(step):
        daemon = step.get("daemon") if isinstance(step.get("daemon"), dict) else {}
        finished = number(daemon.get("finished"))
        return (finished if finished is not None else float(step["t0"])), True
    return None, False


def freeze_problem(step, name, samples):
    """Why one frozen observer cannot be taken as stopped across this change; None when it was.

    Proof has three parts: something was stopped at all (frozenPids); among it, processes of this
    observer's group, each found stopped right after SIGSTOP (state T), with nothing of the group found
    running by a second search; and no reading from the observer between the stop and the thaw, by its
    own clock where it has one (a page whose network process was stopped can still run its script)."""
    record = step.get("frozen") if isinstance(step.get("frozen"), dict) else None
    if not number(step.get("frozenPids")):
        return "nothing was stopped (frozenPids %s)" % step.get("frozenPids")
    if record is None:
        return "no record of what was stopped"
    group = FROZEN_GROUP_OF.get(name)
    mine = [entry for entry in record.get("pids") or [] if entry.get("group") == group]
    stopped = [entry for entry in mine if str(entry.get("state") or "").startswith("T")]
    if not stopped:
        return "none of the %d stopped processes is %s's" % (len(record.get("pids") or []), group) if not mine else \
            "its processes were not in the stopped state after SIGSTOP (%s)" % ", ".join(
                "%s %s" % (entry.get("name") or entry.get("pid"), entry.get("state")) for entry in mine[:4])
    running = [entry for entry in mine if not str(entry.get("state") or "").startswith(("T", "Z")) and entry.get("state") != "gone"]
    missed = [entry for entry in record.get("missed") or [] if entry.get("group") == group]
    if running or missed:
        return "%d of its processes still ran after SIGSTOP (%s)" % (len(running) + len(missed), ", ".join(
            "%s %s" % (entry.get("name") or entry.get("pid"), entry.get("state")) for entry in (running + missed)[:4]))
    thaw = number(step.get("tThaw"))
    if thaw is None:
        return "the moment of the thaw is not known"
    done = number(record.get("tDone")) or number(record.get("t"))
    start = (done + FREEZE_START_SLACK) if done is not None else float(step["t0"]) - 0.5
    if thaw - FREEZE_END_SLACK - start < 2.0:
        return "the stop lasted only %.1f s" % (thaw - start)
    during = [sample for sample in samples if start <= reading_time(sample) < thaw - FREEZE_END_SLACK]
    if during:
        return "it reported %d times while it should have been stopped (the first %.1f s after the stop)" % (
            len(during), reading_time(during[0]) - (start - FREEZE_START_SLACK))
    return None


def judge_change(step, series, config, end, prove_freeze=True):
    """Every observer's result for one change step (also used while the step is still running, then
    without the proof of the freeze: what was stopped is recorded only once the step is over)."""
    t0 = float(step["t0"])
    reference, unknown = change_reference(step)
    if reference is None:
        return None, None, unknown
    thaw = number(step.get("tThaw"))
    results = {}
    for name in config["core"] + EXTRA:
        results[name] = judge(series.get(name, []), step["target"], t0, reference, end)
    for name in config["frozen"]:
        results[name] = judge(series.get(name, []), step["target"], t0,
                              thaw if thaw is not None else reference + 5.0, end, FROZEN_WINDOW_SECONDS)
        if prove_freeze:
            problem = freeze_problem(step, name, series.get(name, []))
            results[name]["frozen"] = problem or "proven"
            if problem:
                results[name]["afterThaw"] = results[name]["result"]
                results[name]["result"] = "not-frozen"
    for name in PINNED:
        results[name] = judge_pinned(series.get(name, []), step.get("pinned") or "Asia/Kathmandu", t0, end)
    if unknown:
        for result in results.values():
            if result.get("result") == "late":
                result["result"] = "unclear"
                result["why"] = "the moment of the link change is not known"
    return results, reference, unknown


def tz_trick(path, t0, zone, positive=False):
    """E3 (C): a watcher with TZ set inside itself after start. A reset of Foundation shows as current == zone.

    The TZ has to be in place at least a second before the post (else the reading means nothing), and for
    the positive control the moment of the explicit reset takes the place of the post."""
    rows = load_jsonl(path)
    if not rows:
        return {"result": "no-data", "why": "the watcher wrote nothing"}
    tz_set = next((row for row in rows if row.get("kind") == "tz-set"), None)
    if positive:
        called = next((row for row in rows if row.get("kind") == "reset-called"), None)
        if called is None:
            return {"result": "no-data", "why": "the reset was never called"}
        t0 = float(called["t"])
    if tz_set is None:
        return {"result": "no-data", "why": "TZ was never set in the watcher"}
    lead = t0 - float(tz_set["t"])
    if lead < 1.0:
        return {"result": "no-data", "why": "TZ was set only %.2f s before the post" % lead, "tzSetBeforeThePost": round(lead, 3)}
    readings = [row for row in rows if row.get("kind") in ("sample", "NSSystemTimeZoneDidChange", "cf", "end", "reset-called")
                and number(row.get("t")) is not None]
    early = [row for row in readings if float(tz_set["t"]) <= float(row["t"]) < t0]
    late = [row for row in readings if float(row["t"]) >= t0]
    spurious = any(same_zone(row.get("current"), zone) for row in early)
    reset = next((row for row in late if same_zone(row.get("current"), zone)), None)
    out = {
        "tzSetBeforeThePost": round(lead, 3),
        "currentBefore": early[-1].get("current") if early else None,
        "currentAfter": late[-1].get("current") if late else None,
        "resetAfterSeconds": round(float(reset["t"]) - t0, 3) if reset else None,
        "readingsAfter": len(late),
        "nsNotifications": sum(1 for row in rows if row.get("kind") == "NSSystemTimeZoneDidChange" and float(row.get("t", 0)) >= t0),
        "cfNotifications": sum(1 for row in rows if row.get("kind") == "cf" and float(row.get("t", 0)) >= t0),
        "darwin": sorted({row.get("name") for row in rows if row.get("kind") == "darwin" and float(row.get("t", 0)) >= t0}),
    }
    if spurious:
        out["result"] = "reset-before"
    elif reset:
        out["result"] = "reset"
    elif len(late) < 4:
        out["result"] = "no-data"
        out["why"] = "too few readings after the post"
    else:
        out["result"] = "kept"
    return out


def step_view(step, series, events, config, data):
    t0 = float(step["t0"])
    end = number(step.get("tEnd")) or t0 + 12
    view = {key: step.get(key) for key in ("id", "experiment", "kind", "method", "target", "linkWanted", "linkAfter",
                                             "preboot", "statAfter", "post", "note", "settle", "why", "frozenPids", "frozen")}
    view.update({"t0": t0, "tLink": step.get("tLink"), "tThaw": step.get("tThaw"), "tEnd": end,
                 "events": count_events(events, t0, end)})
    if number(step.get("tLink")) is not None:
        view["linkSecondsAfterStart"] = round(float(step["tLink"]) - t0, 3)
    if step.get("daemon") is not None:
        daemon = step["daemon"] if isinstance(step["daemon"], dict) else {}
        view["daemon"] = {key: daemon.get(key) for key in ("uid", "euid", "ppid", "managername", "asuserManagername", "exit",
                                                           "timedOut", "error", "waitError", "linkBefore", "linkAfter",
                                                           "posted", "started", "finished")}
        view["daemon"]["stdout"] = lines_of(daemon.get("stdout"), 4)
        view["daemon"]["stderr"] = lines_of(daemon.get("stderr"), 6)
        view["daemonRan"] = bool(daemon)
    kind = step.get("kind")
    if kind == "change":
        results, reference, unknown = judge_change(step, series, config, end)
        view["linkChanged"] = reference is not None
        view["latencyUnknown"] = unknown
        view["observers"] = results or {}
    elif kind == "key":
        positive = bool(step.get("positiveControl"))
        if step.get("post") and step.get("posted") is False:
            view["trick"] = {"result": "no-data", "why": "the post itself failed (%s)" % (step.get("note") or "notifyutil")}
        else:
            view["trick"] = tz_trick(os.path.join(data, step.get("watch") or "-"), t0, step.get("trickZone") or "Pacific/Auckland",
                                     positive)
    elif kind == "wrong-prefix":
        at_end = {}
        for name in config["core"] + EXTRA:
            window = [sample for sample in series.get(name, []) if t0 <= sample[0] < end]
            at_end[name] = show(window[-1]) if window else None
        view["observersAtEnd"] = at_end
        fresh = load_json(os.path.join(data, step.get("fresh") or "-")) or {}
        view["freshProcess"] = {"foundation": (fresh.get("foundation") or {}).get("zone"),
                                "foundationOffset": (fresh.get("foundation") or {}).get("offsetSeconds"),
                                "libcAbbreviation": (fresh.get("libc") or {}).get("abbreviation"),
                                "libcOffset": (fresh.get("libc") or {}).get("gmtoffSeconds"),
                                "webkit": (fresh.get("webkit") or {}).get("zone")} if fresh else None
    elif kind == "webkit-freeze":
        view.update(webkit_view(step, series, end))
    return view


def webkit_view(step, series, end):
    """E2-freeze-webkit: Safari's own processes stopped from t0 to tCont. The page's readings by its own
    clock before, during and after the stop, and what was stopped and what of WebKit ran meanwhile."""
    t_stop = float(step["t0"])
    t_cont = number(step.get("tCont"))
    record = step.get("stopped") if isinstance(step.get("stopped"), dict) else {}
    done = number(record.get("tDone")) or t_stop
    out = {"tCont": t_cont, "safariPid": step.get("safariPid"), "stopped": record or None,
           "webkitServices": step.get("webkitServices") if isinstance(step.get("webkitServices"), dict) else None,
           "readings": {}}
    for source in ("main", "worker"):
        samples = series.get("safari-" + source, [])
        count = lambda start, stop: sum(1 for sample in samples if start <= reading_time(sample) < stop)
        out["readings"][source] = {
            "before": count(t_stop - 3.0, t_stop),
            "during": None if t_cont is None else count(done + FREEZE_START_SLACK, t_cont - FREEZE_END_SLACK),
            "after": None if t_cont is None else count(t_cont, end + 1.0)}
    return out


LAYERS = [("Foundation", {"app-foundation": "app", "cli-foundation": "cli"}),
          ("libc", {"app-libc": "app", "cli-libc-watch": "runloop", "cli-libc-loop": "no-runloop"}),
          ("new process", {"new-process-date": "date"}),
          ("Chrome", {"chrome-main": "page", "chrome-worker": "worker"}),
          ("Firefox", {"firefox-main": "page", "firefox-worker": "worker"}),
          ("Safari", {"safari-main": "page", "safari-worker": "worker"}),
          ("frozen", {"frozen-app-foundation": "app-Foundation", "frozen-app-libc": "app-libc",
                      "chrome-frozen-main": "Chrome-page", "chrome-frozen-worker": "Chrome-worker",
                      "firefox-frozen-main": "Firefox-page", "firefox-frozen-worker": "Firefox-worker"})]


def compact(entries):
    """'app-foundation (not-followed)', ... grouped by layer: 'Foundation[app,cli] Chrome[page,worker] (not-followed)'."""
    names = {entry.split(" ")[0] for entry in entries}
    parts = []
    for layer, members in LAYERS:
        hit = [short for name, short in members.items() if name in names]
        if hit:
            parts.append("%s[%s]" % (layer, ",".join(hit)))
    kinds = sorted({entry.split("(")[-1].rstrip(")") for entry in entries if "(" in entry})
    return " ".join(parts) + (" (%s)" % "/".join(kinds) if kinds else "")


def session_results(name, controls):
    """One observer's result for each change made from the session (sudo systemsetup): [(id, result)]."""
    return [(control["id"], ((control.get("observers") or {}).get(name) or {}).get("result") or "no-data")
            for control in controls]


def against_session(result, session):
    """One observer's result for a change, set against its results for the session's own changes.

    followed      within FOLLOW_SECONDS: nothing to set it against
    fail          each of the session's changes was followed within FOLLOW_SECONDS, this one was not
    like-session  as after the session's changes: the same class, or one within the range they span
                  (late where the session was late or never followed, never where it never followed)
    unknown       no clear reading here or after a session change, or slower than the session was where the
                  session itself was slow (a late follower can miss the window by a later turn of its delay)
    """
    if result == "followed":
        return "followed", ""
    if result not in CLASS_RANK:
        return "unknown", "no clear reading here (%s)" % result
    if not session:
        return "unknown", "%s here, and no change from the session to set it against" % result
    said = ", ".join("%s %s" % pair for pair in session)
    if any(value not in CLASS_RANK for _, value in session):
        return "unknown", "%s here; after the session's changes: %s" % (result, said)
    if all(value == "followed" for _, value in session):
        return "fail", "%s here; after the session's changes: %s" % (result, said)
    if any(value == "followed" for _, value in session):
        return "unknown", "%s here, and the session's own changes disagree for it (%s): it can follow a change from the " \
            "session, so its behaviour changed during the lab" % (result, said)
    if CLASS_RANK[result] <= max(CLASS_RANK[value] for _, value in session):
        return "like-session", "%s here; after the session's changes: %s" % (result, said)
    return "unknown", "%s here, slower than after the session's changes (%s), which were slow themselves" % (result, said)


def daemon_context_problem(view):
    """Why the daemon's own record does not show the context its variant is about; None when it does."""
    if "daemon" not in view:
        return None
    if not view.get("daemonRan"):
        return "the daemon wrote nothing (%s)" % (view.get("note") or "see logs/zcspike-launchctl.txt")
    daemon = view["daemon"]
    if daemon.get("uid") != 0 or daemon.get("euid") != 0:
        return "the daemon did not run as root (uid %s, euid %s)" % (daemon.get("uid"), daemon.get("euid"))
    if daemon.get("ppid") != 1:
        return "the daemon's parent was not launchd (ppid %s)" % daemon.get("ppid")
    if (daemon.get("managername") or "").strip().lower() != "system":
        return "launchctl managername in the daemon said %r, not System" % daemon.get("managername")
    if str(view.get("method") or "").startswith("daemon:asuser:") and (daemon.get("asuserManagername") or "").strip().lower() != "aqua":
        return "launchctl asuser did not reach the Aqua session (managername there: %r)" % daemon.get("asuserManagername")
    return None


def pinned_problem(view, config):
    results = view.get("observers") or {}
    if not config["pinned"]:
        return "the TZ-pinned probe was not started"
    states = [(results.get(name) or {}).get("result") for name in PINNED]
    if any(state == "moved" for state in states):
        return "the probe pinned with TZ moved, so the observers cannot be trusted"
    if any(state != "kept" for state in states):
        return "the probe pinned with TZ gave no reading"
    return None


def change_verdict(view, controls, config):
    """PASS, FAIL or INCONCLUSIVE for one change, each observer set against its results for the changes made
    from the session (against_session).

    FAIL only for an observer that followed each of the session's changes within FOLLOW_SECONDS and not this
    one. An observer that did as it did after the session's changes (followed late, or not at all, there as
    here) is "like the session": left out of PASS and FAIL and named, and E2-layers reports it on its own
    line. INCONCLUSIVE only for readings that are unclear or missing, here or after a session change."""
    if view.get("kind") == "skipped" or view.get("why") == "budget":
        return "INCONCLUSIVE", "not run: %s" % (view.get("why") or "skipped"), {}
    problem = daemon_context_problem(view)
    if problem:
        return "INCONCLUSIVE", problem, {}
    if not config["core"]:
        return "INCONCLUSIVE", "no observer was set up", {}
    if not view.get("linkChanged"):
        if not controls:
            return "INCONCLUSIVE", "the link did not change, and no change made from the session did either", {}
        daemon = view.get("daemon") or {}
        first = (daemon.get("stderr") or daemon.get("stdout") or [""])[0] if daemon else ""
        detail = "exit %s%s" % (daemon.get("exit"), ": " + first if first else "") if daemon else (view.get("note") or "see the step's data")
        return "FAIL", "the link did not change (%s)" % detail, {}
    controls = [control for control in controls if control is not view]
    groups = {"followed": [], "fail": [], "like-session": [], "unknown": [], "why": {}}
    for name in config["core"]:
        result = (view["observers"].get(name) or {}).get("result", "no-data")
        kind, why = against_session(result, session_results(name, controls))
        groups[kind].append(name if kind == "followed" else "%s (%s)" % (name, result))
        if why:
            groups["why"][name] = why
    slowest = max([(view["observers"][name].get("latency") or 0) for name in groups["followed"]] or [0])
    followed_text = compact(groups["followed"]) or "nothing"
    like = ("; as after the session's own changes, not within %ds here either: %s" % (FOLLOW_SECONDS, compact(groups["like-session"]))
            if groups["like-session"] else "")
    if groups["fail"]:
        return "FAIL", "link changed after %ss; followed the session's changes but not this one within %ds: %s; followed: %s%s" % (
            view.get("linkSecondsAfterStart"), FOLLOW_SECONDS, compact(groups["fail"]), followed_text, like), groups
    problem = pinned_problem(view, config)
    if groups["unknown"] or problem:
        reasons = []
        if groups["unknown"]:
            reasons.append("no clear reading from %s (here or after the session's changes)" % compact(groups["unknown"]))
        if problem:
            reasons.append(problem)
        return "INCONCLUSIVE", "followed: %s%s; %s" % (followed_text, like, "; ".join(reasons)), groups
    if not groups["followed"]:
        return "INCONCLUSIVE", "no observer followed this change within %ds, nor the session's own: the lab shows nothing " \
            "about this writer%s" % (FOLLOW_SECONDS, like), groups
    if groups["like-session"]:
        return "PASS", "like the session's own changes: followed within %ds (slowest %.1fs): %s%s (see E2-layers); the " \
            "TZ-pinned probe kept its zone" % (FOLLOW_SECONDS, slowest, followed_text, like), groups
    return "PASS", "every observer followed within %ds of the link change (slowest %.1fs); the TZ-pinned probe kept its zone" % (
        FOLLOW_SECONDS, slowest), groups


def control_verdict(view, config):
    """A change made from the session, on its own terms: who followed it within FOLLOW_SECONDS. Not a
    verdict line; it says what the variants are set against. PASS when everybody did, else PARTIAL."""
    if not view.get("linkChanged"):
        return "INCONCLUSIVE", "the link did not change (%s)" % (view.get("note") or "see the step's data")
    results = {name: (view["observers"].get(name) or {}).get("result", "no-data") for name in config["core"]}
    failing = ["%s (%s)" % (name, value) for name, value in results.items() if value in CLASS_RANK and value != "followed"]
    unclear = ["%s (%s)" % (name, value) for name, value in results.items() if value not in CLASS_RANK]
    problem = pinned_problem(view, config)
    if not failing and not unclear and not problem:
        return "PASS", "every observer followed within %ds" % FOLLOW_SECONDS
    parts = ["followed within %ds: %s" % (FOLLOW_SECONDS, compact([name for name, value in results.items() if value == "followed"])
                                         or "nothing")]
    if failing:
        parts.append("not within %ds: %s" % (FOLLOW_SECONDS, compact(failing)))
    if unclear:
        parts.append("no clear reading: %s" % compact(unclear))
    if problem:
        parts.append(problem)
    return "PARTIAL", "; ".join(parts)


def layer_report(by_id, config):
    """E2-layers: each observer over every change of the lab, whoever made it. "follows": within FOLLOW_SECONDS
    at least once; "no-writer": clear readings for at least two changes and never followed in the window
    (WINDOW_SECONDS); "late-only": never within FOLLOW_SECONDS, but within the window at least once; "unknown":
    fewer than two clear readings."""
    steps = [by_id[key] for key in LAYER_STEPS if by_id.get(key) and by_id[key].get("kind") == "change"
             and by_id[key].get("linkChanged")]
    report = {}
    for name in config["core"]:
        results = [(view["id"], ((view.get("observers") or {}).get(name) or {}).get("result") or "no-data") for view in steps]
        clear = [value for _, value in results if value in CLASS_RANK]
        last = max([index for index, (_, value) in enumerate(results) if value == "followed"] or [-1])
        after = [(key, value) for key, value in results[last + 1:] if value in CLASS_RANK]
        if "followed" in clear and len(after) >= 2 and any(key in SESSION_STEPS for key, _ in after):
            kind = "stopped"
        elif "followed" in clear:
            kind = "follows"
        elif len(clear) < 2:
            kind = "unknown"
        elif "late" in clear:
            kind = "late-only"
        else:
            kind = "no-writer"
        report[name] = {"kind": kind, "results": dict(results)}
    return report, [view["id"] for view in steps]


def freeze_pairs(view, config):
    """For one change: each frozen observer against its running twin.

    ok            proven stopped across the change, followed within FOLLOW_SECONDS of SIGCONT, as its twin did
    like-running  its twin did not follow within FOLLOW_SECONDS either, and it did no worse (from the thaw)
    fail          proven stopped, its twin followed within FOLLOW_SECONDS, it did not within FOLLOW_SECONDS of SIGCONT
    not-frozen    not shown to have been stopped (freeze_problem): what it did after SIGCONT says nothing
    unknown       no clear reading from it or from its twin, or slower than a twin that was slow itself"""
    pairs = {}
    results = view.get("observers") or {}
    for name in config["frozen"]:
        twin = COUNTERPART.get(name)
        if twin not in config["core"]:
            continue
        frozen, running = (results.get(name) or {}).get("result"), (results.get(twin) or {}).get("result")
        if frozen == "not-frozen":
            pairs[name] = "not-frozen"
        elif frozen not in CLASS_RANK or running not in CLASS_RANK:
            pairs[name] = "unknown"
        elif running == "followed":
            pairs[name] = "ok" if frozen == "followed" else "fail"
        elif CLASS_RANK[frozen] <= CLASS_RANK[running]:
            pairs[name] = "like-running"
        else:
            pairs[name] = "unknown"
    return pairs


def not_frozen_text(freeze, by_id):
    """The frozen observers that were not shown stopped, grouped: 'frozen[Chrome-page,Chrome-worker] in E2-0, E2a:
    2 of its processes still ran after SIGSTOP (...)', the reason as the first of those changes gave it."""
    seen = {}
    for key, pairs in freeze.items():
        for name, value in pairs.items():
            if value == "not-frozen":
                why = str((by_id[key]["observers"].get(name) or {}).get("frozen") or "not shown")
                seen.setdefault(name, []).append((key, why))
    groups = {}
    for name, entries in seen.items():
        kind = re.sub(r"\d+(\.\d+)?", "N", entries[0][1].split(" (")[0])
        groups.setdefault((tuple(key for key, _ in entries), kind), []).append((name, entries[0][1]))
    return ["%s in %s: %s" % (compact(sorted(name for name, _ in members)), ", ".join(keys), members[0][1])
            for (keys, _), members in sorted(groups.items())]


def webkit_verdict(view):
    """E2-freeze-webkit: (VERDICT, SUMMARY). PASS: stopping Safari's own processes (what a lock scoped to the
    app's bundle and its process tree stops) stopped its page too. FAIL: the page or its worker read the zone
    while Safari was stopped. A page that did not report right before the stop, or not again after SIGCONT,
    is no control: INCONCLUSIVE."""
    if not view or view.get("kind") == "skipped":
        return "INCONCLUSIVE", "not run: %s" % ((view or {}).get("why") or "the lab did not get to it")
    if view.get("kind") != "webkit-freeze":
        return "INCONCLUSIVE", "no reading"
    record = view.get("stopped") or {}
    stopped = [entry for entry in record.get("pids") or [] if str(entry.get("state") or "").startswith("T")]
    if not stopped:
        return "INCONCLUSIVE", "Safari was not shown stopped after SIGSTOP (%s)" % (
            ", ".join("%s %s" % (entry.get("name") or entry.get("pid"), entry.get("state")) for entry in (record.get("pids") or [])[:4])
            or "nothing was stopped")
    readings = view.get("readings") or {}
    total = lambda when: sum((readings.get(source) or {}).get(when) or 0 for source in ("main", "worker"))
    services = (view.get("webkitServices") or {}).get("services") or []
    counted = {}
    for service in services:
        counted[service.get("name")] = counted.get(service.get("name"), 0) + 1
    outside = [service for service in services if service.get("inAppTree") is False]
    responsible = [service for service in services if service.get("responsibleIsApp")]
    context = "stopped: %d of Safari's processes (%s); WebKit processes meanwhile: %s, %d of them outside Safari's process " \
              "tree (parent %s); launchd holds Safari responsible for %d of %d asked [unverified reading of launchctl procinfo]" % (
                  len(stopped), ", ".join(sorted({entry.get("name") or "?" for entry in stopped}))[:120],
                  ", ".join("%s x%d" % (name, count) for name, count in sorted(counted.items())) or "none seen",
                  len(outside), ", ".join(sorted({str(service.get("ppid")) for service in outside})) or "-", len(responsible),
                  sum(1 for service in services if "responsiblePid" in service))
    page = "page %s, worker %s" % ((readings.get("main") or {}).get("during"), (readings.get("worker") or {}).get("during"))
    if total("before") == 0:
        return "INCONCLUSIVE", "Safari's page did not report in the 3 s before the stop, so its silence would show nothing; " + context
    if total("during") > 0:
        return "FAIL", "with Safari's own processes stopped for 10 s, its page kept running (readings by the page's own clock " \
            "during the stop: %s): a lock that stops only an app's bundle and process tree leaves WebKit's page processes " \
            "running, so it must also stop the WebKit services that act for a protected app (by the responsible pid " \
            "[unverified API]) or quit the app; %s" % (page, context)
    if total("after") == 0:
        return "INCONCLUSIVE", "no reading during the stop, but none after SIGCONT either: the page may have stopped for " \
            "another reason; " + context
    return "PASS", "stopping Safari's own processes stopped its page too: no reading for 10 s (%s), readings again after " \
        "SIGCONT; %s" % (page, context)


def short_events(view, watched):
    events = view.get("events") or {}
    pick = lambda prefix: sum(count for key, count in events.items() if key.startswith(prefix))
    text = "NS=%d CF=%d darwin(timezone)=%d darwin(significant)=%d" % (
        pick("watch:NSSystemTimeZoneDidChange"), pick("watch:cf"), pick("notifyutil com.apple.system.timezone"),
        pick("notifyutil SignificantTimeChangeNotification"))
    if watched is None:
        return text + "; other names: not observable (no watcher)"
    names = sorted({key.split(" ", 1)[1] for key in events if key.startswith("watch:distributed ")}
                   | {key.split(" ", 1)[1] for key in events if key.startswith("watch:darwin ")
                      and key.split(" ", 1)[1] not in ("com.apple.system.timezone", "SignificantTimeChangeNotification")})
    if not watched["distributed"]:
        return text + "; distributed: not observable (no name to watch)"
    return text + "; of %d watched names seen: %s" % (len(watched["distributed"]), ", ".join(names) or "none")


def seen_names(view):
    events = view.get("events") or {}
    return sorted({key.split(" ", 1)[1] for key in events if key.startswith("watch:distributed ")})


def analyse_lab(data):
    config = observer_config(data)
    steps = sorted(load_jsonl(os.path.join(data, "e23-steps.jsonl")), key=lambda step: number(step.get("t0")) or 0)
    series, events = lab_series(data), lab_events(data)
    watched = watched_names(data)
    views = []
    for step in steps:
        if step.get("kind") == "skipped" or number(step.get("t0")) is None:
            views.append({"id": step.get("id"), "experiment": step.get("experiment"), "kind": "skipped",
                          "why": step.get("why") or "skipped", "method": step.get("method"), "target": step.get("target")})
        else:
            views.append(step_view(step, series, events, config, data))
    by_id = {view["id"]: view for view in views}
    lines = []
    state = lambda view: ((view or {}).get("verdict") or {}).get("value")
    why = lambda view: ((view or {}).get("verdict") or {}).get("why", "not run")
    ran = lambda view: bool(view) and view.get("kind") == "change" and view.get("linkChanged")

    # The changes made from the session (sudo systemsetup), before the variants and after them: what every
    # other change is set against, observer by observer (against_session).
    controls = [by_id[key] for key in SESSION_STEPS if ran(by_id.get(key))]
    for key in SESSION_STEPS:
        if by_id.get(key) and by_id[key].get("kind") == "change":
            value, text = control_verdict(by_id[key], config)
            by_id[key]["verdict"] = {"value": value, "why": text}
    if not controls:
        control_text = "no change from the session moved the link"
    elif all(state(view) == "PASS" for view in controls):
        control_text = "session control %s" % ", ".join("%s PASS" % view["id"] for view in controls)
    else:
        failing = sorted({"%s (%s)" % (name, entry.get("result")) for view in controls for name, entry in view["observers"].items()
                          if name in config["core"] and entry.get("result") in CLASS_RANK and entry.get("result") != "followed"})
        unclear = sorted({name for view in controls for name, entry in view["observers"].items()
                          if name in config["core"] and entry.get("result") not in CLASS_RANK})
        control_text = "session control %s (after a session change, not within %ds: %s%s)" % (
            ", ".join("%s %s" % (view["id"], state(view)) for view in controls), FOLLOW_SECONDS, compact(failing) or "nothing",
            ("; no clear reading: %s" % compact(unclear)) if unclear else "")

    e2 = [by_id[key] for key in VARIANTS if by_id.get(key)]
    if e2:
        verdicts = {}
        for view in e2:
            value, text, groups = change_verdict(view, controls, config)
            verdicts[view["id"]] = (value, text)
            view["verdict"] = {"value": value, "why": text, "groups": groups}
            lines.append((view["id"], value, "%s -> %s: %s [%s]" % (view.get("method"), view.get("target"), text,
                                                                    short_events(view, watched))))
        names_a = set(seen_names(by_id.get("E2a") or {}))
        names_b = set(seen_names(by_id.get("E2b") or {}))
        only_session = sorted(names_b - names_a)
        first = verdicts.get("E2a")
        others = "; ".join("%s %s" % (key, value[0]) for key, value in sorted(verdicts.items()) if key != "E2a")
        caveat = ("; caveats: %s" % "; ".join(config["caveats"])) if config["caveats"] else ""
        if first is None:
            lines.append(("E2", "INCONCLUSIVE", "variant (a) was not run; %s; %s" % (others, control_text)))
        elif first[0] == "PASS":
            groups = by_id["E2a"]["verdict"]["groups"]
            like = groups.get("like-session") or []
            lines.append(("E2", "PASS", "a LaunchDaemon running systemsetup moves the observers in the GUI session as a change "
                          "from the session does (%s); %s; %s%s" % (
                              "like the session: not within %ds after either: %s" % (FOLLOW_SECONDS, compact(like)) if like
                              else "every observer within %ds" % FOLLOW_SECONDS, others, control_text, caveat)))
        elif first[0] == "FAIL":
            lines.append(("E2", "FAIL", "daemon + systemsetup: %s; other variants: %s; %s%s" % (first[1], others or "not run",
                                                                                              control_text, caveat)))
        else:
            lines.append(("E2", "INCONCLUSIVE", "daemon + systemsetup: %s; %s; %s%s" % (first[1], others, control_text, caveat)))

        # Each layer over every change, whoever made it: one that follows no writer needs a relaunch, whatever E2 picks.
        layers, layer_steps = layer_report(by_id, config)
        pick = lambda kind: [name for name, entry in layers.items() if entry["kind"] == kind]
        none_, late_only, unknown = pick("no-writer") + pick("stopped"), pick("late-only"), pick("unknown")
        follows = compact(pick("follows")) or "nothing"
        if not layer_steps:
            lines.append(("E2-layers", "INCONCLUSIVE", "no change of the zone was observed"))
        elif none_ or late_only:
            parts = []
            if none_:
                parts.append("follow no writer within %ds: %s" % (WINDOW_SECONDS, compact(none_)))
            if late_only:
                parts.append("late for every writer (%d-%ds): %s" % (FOLLOW_SECONDS, WINDOW_SECONDS, compact(late_only)))
            lines.append(("E2-layers", "FAIL", "over %d changes (%s): %s; followed at least one writer within %ds: %s%s. A running "
                          "app of such a layer keeps the old zone after a change, whoever makes it: it has to be relaunched (or kept "
                          "frozen until it follows), and 'running apps follow' (DESIGN S10) does not hold for it"
                          % (len(layer_steps), ", ".join(layer_steps), "; ".join(parts), FOLLOW_SECONDS, follows,
                             ("; no clear reading: %s" % compact(unknown)) if unknown else "")))
        elif unknown:
            lines.append(("E2-layers", "INCONCLUSIVE", "fewer than two clear readings over %d changes from: %s; followed at least one "
                          "writer within %ds: %s" % (len(layer_steps), compact(unknown), FOLLOW_SECONDS, follows)))
        else:
            lines.append(("E2-layers", "PASS", "every observer followed at least one writer within %ds over %d changes (%s); which "
                          "writer reaches which is in E2a-c and E3" % (FOLLOW_SECONDS, len(layer_steps), ", ".join(layer_steps))))

        # Freeze, change, thaw (U8.4): do apps that were stopped across the change follow once they run again?
        # Only observers shown to have been stopped count (freeze_problem); WebKit cannot be stopped this way.
        freeze = {}
        for key in ("E2-0", "E2a", "E2b", "E2c", "E3A"):
            if ran(by_id.get(key)):
                freeze[key] = freeze_pairs(by_id[key], config)
        fails = ["%s %s" % (key, name) for key, pairs in freeze.items() for name, value in pairs.items() if value == "fail"]
        not_frozen = not_frozen_text(freeze, by_id)
        good = ("ok", "like-running")
        session_ok = {name for key in SESSION_STEPS for name, value in freeze.get(key, {}).items() if value in good}
        daemon_ok = {name for key in VARIANTS for name, value in freeze.get(key, {}).items() if value in good}
        like_running = sorted({name for pairs in freeze.values() for name, value in pairs.items() if value == "like-running"})
        expected = [name for name in config["frozen"] if COUNTERPART.get(name) in config["core"]]
        not_covered = "not covered: " + WEBKIT_NOT_COVERED
        if not expected:
            lines.append(("E2-freeze", "INCONCLUSIVE", "no frozen observer was set up; " + not_covered))
        elif fails:
            lines.append(("E2-freeze", "FAIL", "stopped across the change (SIGSTOP checked), these did not follow within %ds of "
                          "SIGCONT although their running twins did: %s; %s" % (FOLLOW_SECONDS, ", ".join(fails), not_covered)))
        elif not_frozen:
            lines.append(("E2-freeze", "INCONCLUSIVE", "not shown to have been stopped across the change, so what they did after "
                          "SIGCONT says nothing: %s; %s" % ("; ".join(not_frozen[:4]), not_covered)))
        elif all(name in session_ok and name in daemon_ok for name in expected):
            lines.append(("E2-freeze", "PASS", "every frozen observer (%s), each shown stopped from before the change until SIGCONT, "
                          "followed within %ds of SIGCONT%s, after a session change and after a daemon's change; %s"
                          % (compact(expected), FOLLOW_SECONDS,
                             (" (or did as its running twin did: %s)" % compact(like_running)) if like_running else "", not_covered)))
        elif not any(key in freeze for key in VARIANTS):
            lines.append(("E2-freeze", "INCONCLUSIVE", "no daemon variant changed the zone, so there is no thaw after one; " + not_covered))
        else:
            missing = [name for name in expected if name not in session_ok or name not in daemon_ok]
            lines.append(("E2-freeze", "INCONCLUSIVE", "no clear reading after the thaw (or from the running twin) for: %s; %s"
                          % (compact(missing), not_covered)))

        # What stopping only Safari's own processes (a lock scoped to the app's bundle) does to its page.
        webkit = by_id.get("E2W")
        lines.append(("E2-freeze-webkit",) + webkit_verdict(webkit))
        write_json(os.path.join(data, "e2-summary.json"), {
            "observers": config, "watchedNames": watched, "controls": [by_id.get(key) for key in SESSION_STEPS],
            "variants": e2, "freeze": freeze, "layers": {"steps": layer_steps, "observers": layers},
            "webkitFreeze": webkit, "notCovered": [WEBKIT_NOT_COVERED],
            "distributedSeenInE2bNotE2a": only_session,
            "electronRenderer": "not observed in this lab (E4 covers Electron)"})

    e3 = [view for view in views if view.get("experiment") == "E3" and view["id"] != "E3A"]
    if e3:
        for view in e3:
            if view.get("kind") in ("change", "skipped"):
                value, text, groups = change_verdict(view, controls, config)
                view["verdict"] = {"value": value, "why": text, "groups": groups}
        b, b1, b2 = by_id.get("E3B"), by_id.get("E3B1"), by_id.get("E3B2")
        if not controls:
            lines.append(("E3", "INCONCLUSIVE", "no baseline: no change from the session with systemsetup (E2-0, E3A) ran and "
                          "moved the link (%s)" % why(by_id.get("E3A"))))
        elif b is None:
            lines.append(("E3", "INCONCLUSIVE", "the atomic link replacement was not run"))
        else:
            text = "atomic link replacement, nothing posted: %s [%s]; with SignificantTimeChangeNotification posted: %s; " \
                   "the unlisted name Asia/Kolkata written directly: %s; %s" % (
                       why(b), short_events(b, watched), state(b1) or "not run", state(b2) or "not run", control_text)
            lines.append(("E3", state(b) or "INCONCLUSIVE", text))
        for key, label in (("E3-B1", b1), ("E3-B2", b2)):
            if label is not None:
                lines.append((key, state(label) or "INCONCLUSIVE", "%s -> %s: %s [%s]" % (label.get("method"), label.get("target"),
                                                                                      why(label), short_events(label, watched))))

        control, positive = by_id.get("E3C0"), by_id.get("E3CP")
        tz_key, significant = by_id.get("E3C1"), by_id.get("E3C2")
        trick = lambda view: (view or {}).get("trick") or {"result": "no-data", "why": "not run"}
        lab_ns = lambda view: sum(count for key, count in ((view or {}).get("events") or {}).items()
                                  if key.startswith("watch:NSSystemTimeZoneDidChange"))
        keys = (("com.apple.system.timezone", tz_key), ("SignificantTimeChangeNotification", significant))
        context = "NS notifications in the trick watcher after the post: %s; NSSystemTimeZoneDidChange in the running watcher " \
                  "without a real change: %s" % ("/".join(str(trick(view).get("nsNotifications")) for _, view in keys),
                                                 "not observable" if watched is None else
                                                 ", ".join("%s=%d" % (name, lab_ns(view)) for name, view in keys))
        if trick(control)["result"] in ("no-data",):
            lines.append(("E3-C", "INCONCLUSIVE", "the control watcher gave no usable reading (%s)" % trick(control).get("why")))
        elif trick(control)["result"] != "kept":
            lines.append(("E3-C", "INCONCLUSIVE", "Foundation re-read the zone with nothing posted, so the trick shows nothing"))
        elif trick(positive)["result"] != "reset":
            lines.append(("E3-C", "INCONCLUSIVE", "after an explicit NSTimeZone.resetSystemTimeZone() TimeZone.current did not read "
                          "TZ (%s), so the trick cannot show a reset on this system" % (trick(positive).get("why")
                                                                                       or trick(positive)["result"])))
        elif any(trick(view)["result"] == "reset-before" for _, view in keys):
            lines.append(("E3-C", "INCONCLUSIVE", "a watcher re-read the zone before anything was posted; " + context))
        else:
            resets = [name for name, view in keys if trick(view)["result"] == "reset"]
            kept = [name for name, view in keys if trick(view)["result"] == "kept"]
            unknown = ["%s (%s)" % (name, trick(view).get("why") or trick(view)["result"]) for name, view in keys
                       if trick(view)["result"] not in ("reset", "kept")]
            text = "Foundation re-reads the zone on: %s; not on: %s%s; %s" % (
                ", ".join(resets) or "neither", ", ".join(kept) or "-",
                ("; no reading: " + ", ".join(unknown)) if unknown else "", context)
            if resets:
                lines.append(("E3-C", "PASS", text))
            elif len(kept) == len(keys):
                lines.append(("E3-C", "FAIL", text))
            else:
                lines.append(("E3-C", "INCONCLUSIVE", text))

        wrong = by_id.get("E3D")
        fresh = (wrong or {}).get("freshProcess")
        if not wrong or wrong.get("kind") != "wrong-prefix" or not fresh:
            lines.append(("E3-D", "INCONCLUSIVE", "no reading with a link outside the zone directory (%s)"
                          % ((wrong or {}).get("why") or (wrong or {}).get("note") or "not run")))
        elif wrong.get("linkAfter") != wrong.get("linkWanted"):
            lines.append(("E3-D", "INCONCLUSIVE", "the link could not be pointed outside the zone directory (it reads %s)"
                          % wrong.get("linkAfter")))
        else:
            target = wrong.get("target") or "Pacific/Honolulu"
            want = offset_at(target, float(wrong["t0"]))
            split = fresh.get("foundationOffset") == 0 and fresh.get("libcOffset") == want
            text = "link %s: a new process sees Foundation %s (%s s), libc %s (%s s), WebKit %s" % (
                wrong.get("linkAfter"), fresh.get("foundation"), fresh.get("foundationOffset"), fresh.get("libcAbbreviation"),
                fresh.get("libcOffset"), fresh.get("webkit"))
            if split:
                lines.append(("E3-D", "PASS", "the split is real: " + text))
            elif fresh.get("foundationOffset") == want and fresh.get("libcOffset") == want:
                lines.append(("E3-D", "FAIL", "no split, Foundation reads it too: " + text))
            else:
                lines.append(("E3-D", "INCONCLUSIVE", text))
        write_json(os.path.join(data, "e3-summary.json"), {"observers": config, "watchedNames": watched,
                                                           "baseline": by_id.get("E3A"), "steps": e3})

    for identifier, value, text in lines:
        emit(identifier, value, text)
    return 0


def tool_settle(data, zone, t0, t_link, thaw_file, max_end):
    """Watches one change until every observer that has reported at all in this lab has shown ZONE for
    STABLE_SECONDS (frozen ones after their thaw), never shorter than SETTLE_MIN_SECONDS, never past MAX_END.
    An observer that is silent or still shows the old zone keeps the window open to its full length, so
    that "not-followed" can be told from "late"."""
    config = observer_config(data)
    t0, t_link, max_end = float(t0), float(t_link), float(max_end)
    step = {"t0": t0, "tLink": t_link, "target": zone, "pinned": "Asia/Kathmandu"}
    while True:
        now = time.time()
        if now >= max_end:
            print("window")
            return 0
        thaw = None
        text = (read_text(thaw_file) or "").strip()
        if text:
            thaw = number(text.split()[0])
        if now >= t_link + SETTLE_MIN_SECONDS and (not config["frozen"] or (thaw is not None and now >= thaw + 4.0)):
            series = lab_series(data)
            step["tThaw"] = thaw
            results, _, _ = judge_change(step, series, config, now, prove_freeze=False)
            done = True
            for name in config["core"] + config["frozen"]:
                if not series.get(name):
                    continue            # never reported in this lab: waiting longer does not help
                result = (results or {}).get(name) or {}
                reference = thaw if name in config["frozen"] else t_link
                # A late one has said all it will: the window stays open only for those that may still follow.
                if result.get("result") not in ("followed", "late") or reference + result.get("latency", 0) + STABLE_SECONDS > now:
                    done = False
                    break
            if done:
                print("settled")
                return 0
        time.sleep(1.0)


# --- E5: traces --------------------------------------------------------------------------------

def _dig(value, path):
    for key in path:
        if not isinstance(value, dict):
            return None
        value = value.get(key)
    return value


CORE_ROWS = ["any-user global preferences (city keys or marker)", "unified log (log show)",
             "process list (sysctl) shows the helper", "ps shows the helper", "LaunchDaemons listing shows the helper"]


def row_state(present, readable):
    """absent: there is nothing to read (root sees nothing), so the row says nothing either way."""
    if present is None or readable is None:
        return "unknown"
    if not present:
        return "absent"
    return "readable" if readable else "denied"


def row_states(report, root, running_key):
    """What one copy of the traces app could read, against what root sees at the same time."""
    if not isinstance(report, dict):
        return None
    get = lambda *path: _dig(report, path)
    root = root or {}
    keys = get("cityKeys") or {}
    read_key = lambda key: bool(_dig(keys.get(key), ("cfpreferencesAnyUser", "present"))
                                or _dig(keys.get(key), ("userDefaults", "present")))
    city_present = [key for key in CITY_KEYS if (root.get("cityKeys") or {}).get(key)]
    marker = root.get("marker") or ""
    marker_present = bool(marker) and bool(root.get("markerPresent"))
    present_keys = city_present + ([marker] if marker_present else [])
    running = root.get(running_key)
    link_ctime, root_ctime = get("localtime", "ctime"), number(root.get("linkCtimeNs"))
    # The log rows: whatever root reads in the window (systemsetup's lines and the marker line E5 logged
    # itself), the app has to read some of it for "readable".
    total = lambda *values: None if all(value is None for value in values) else sum(value or 0 for value in values)
    root_lines = total(root.get("logSystemsetupLines"), root.get("logMarkerLines"))
    log_lines = total(get("logShow", "systemsetupLines"), get("logShow", "markerLines"))
    store_entries = total(get("osLogStore", "systemsetupEntries"), get("osLogStore", "markerEntries"))
    states = {
        "link (lstat)": row_state(True, bool(get("localtime", "ok"))),
        "link ctime equals the real one": row_state(
            None if link_ctime is None or root_ctime is None else True,
            None if link_ctime is None or root_ctime is None else abs(link_ctime - root_ctime / 1e9) < 0.01),
        "any-user global preferences (city keys or marker)": row_state(bool(present_keys), any(read_key(key) for key in present_keys)),
        "city keys": row_state(bool(city_present), any(read_key(key) for key in city_present)),
        "global preferences file": row_state(root.get("globalPreferencesFile"), bool(get("globalPreferencesFile", "ok"))),
        "automatic time zone key": row_state(root.get("timezoneAutoKey"), bool(get("timezoneAuto", "active", "present"))),
        "timed preferences": row_state(root.get("timedPreferences"), bool(get("timedPreferences", "ok"))),
        "Preboot listing": row_state(root.get("prebootVolume"), bool(get("preboot", "listing", "ok"))),
        "Preboot copy of the zone": row_state(root.get("prebootCopy"), bool(get("preboot", "link", "ok"))),
        "LaunchDaemons listing shows the helper": row_state(root.get("launchDaemonPlist"), bool(get("launchDaemons", "hasLabel"))),
        "process list (sysctl) shows the helper": row_state(running, bool(get("processes", "hasHelper"))),
        "helper's command line (KERN_PROCARGS2)": row_state(running, bool(get("processes", "helperArguments", "ok"))),
        "ps shows the helper": row_state(running, bool(get("ps", "hasHelper"))),
        "launchctl print of the helper": row_state(running, bool(get("launchctlPrint", "ok"))),
        "unified log (log show)": row_state(None if root_lines is None else root_lines > 0,
                                            None if root_lines is None else (log_lines or 0) > 0),
        "unified log (OSLogStore)": row_state(None if root_lines is None else root_lines > 0,
                                              None if root_lines is None else (store_entries or 0) > 0),
    }
    return states


def analyse_e5(data):
    plain = load_json(os.path.join(data, "e5-traces-plain.json"))
    boxed = load_json(os.path.join(data, "e5-traces-sandboxed.json"))
    root = {}
    for row in load_jsonl(os.path.join(data, "e5-root.jsonl")):      # what root saw, one line per moment
        root.update(row)
    not_run = sorted("%s (%s)" % (key[len("skipped-"):], value) for key, value in root.items() if key.startswith("skipped-"))
    shell = load_json(os.path.join(data, "e5-shell.json")) or {}
    standard = load_json(os.path.join(data, "e5-standard.json"))
    residue = [line for line in (read_text(os.path.join(data, "e5-residue.txt")) or "").splitlines() if line.startswith("/")]
    matrix = {"plain": row_states(plain, root, "helperRunningBeforePlain"),
              "sandboxed": row_states(boxed, root, "helperRunningBeforeSandboxed")}
    reports = {}
    for name, report in (("plain", plain), ("sandboxed", boxed)):
        reports[name] = json.loads(redact_text(json.dumps(report))) if report is not None else None
    summary = {"matrix": matrix, "root": root, "shell": shell, "standardUser": standard, "residueFiles": residue,
               "sandboxInForce": bool((boxed or {}).get("sandboxed")), "reports": reports, "notRun": not_run}
    write_json(os.path.join(data, "e5-summary.json"), summary)

    if not boxed:
        emit("E5", "INCONCLUSIVE", "the sandboxed traces app did not report (%s)" % (
            "not run: " + ", ".join(summary["notRun"]) if summary["notRun"] else "see logs/e5-*.txt"))
        return 0
    if not boxed.get("sandboxed"):
        emit("E5", "INCONCLUSIVE", "the traces app that should be sandboxed was not")
        return 0
    inside = matrix["sandboxed"]
    is_link = lambda name: name.startswith("link")
    leaks = [name for name, value in inside.items() if value == "readable" and not is_link(name)]
    denied = [name for name, value in inside.items() if value == "denied" and not is_link(name)]
    untestable = [name for name, value in inside.items() if value in ("absent", "unknown") and not is_link(name)]
    core_untestable = [name for name in CORE_ROWS if inside.get(name) in ("absent", "unknown", None)]
    outside = [name for name, value in (matrix["plain"] or {}).items() if value == "readable" and not is_link(name)]
    lines = lambda record: "%s+%s" % (record.get("logSystemsetupLines"), record.get("logMarkerLines"))
    context = ("ctime of the link visible in the sandbox: %s; log lines (systemsetup+marker) in the window: root %s, the admin shell "
               "%s, a standard user %s; ps as the admin user shows the helper: %s, as a standard user: %s; readable outside the "
               "sandbox: %s; preference files naming a zone used here: %d"
               % (inside.get("link ctime equals the real one"), lines(root), lines(shell),
                  "not run" if standard is None else lines(standard), shell.get("psShowsHelper"),
                  "not run" if standard is None else standard.get("psShowsHelper"),
                  ", ".join(outside) or "nothing", len(residue)))
    if leaks:
        emit("E5", "FAIL", "a sandboxed app can read: %s; " % ", ".join(leaks) + context)
    elif core_untestable:
        emit("E5", "INCONCLUSIVE", "nothing leaked, but these could not be tested here (nothing to read, or no reading): %s; "
             % ", ".join(core_untestable) + context)
    else:
        emit("E5", "PASS", "a sandboxed app sees only the link itself; denied: %s; not testable here: %s; "
             % (", ".join(denied), ", ".join(untestable) or "nothing") + context)
    return 0


# --- entry ----------------------------------------------------------------------------------

def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    command, rest = argv[1], argv[2:]
    if command == "plist" and len(rest) >= 4:
        return tool_plist(rest[0], rest[1], rest[2], rest[3], rest[4:])
    if command == "infoplist" and len(rest) == 3:
        return tool_infoplist(*rest)
    if command == "wait-link" and len(rest) == 2:
        return tool_wait_link(rest[0], rest[1])
    if command == "wait-tick" and len(rest) == 3:
        return tool_wait_tick(*rest)
    if command == "wait-kind" and len(rest) == 3:
        return tool_wait_kind(*rest)
    if command == "sample" and len(rest) >= 4:
        return tool_sample(rest[0], rest[1], rest[2], rest[3:])
    if command == "settle" and len(rest) == 6:
        return tool_settle(*rest)
    if command == "lstat":
        return tool_lstat(rest[0] if rest else LINK)
    if command == "citykeys":
        return tool_citykeys()
    if command == "remaining" and len(rest) == 2:
        return tool_remaining(*rest)
    if command == "logtime" and len(rest) == 1:
        return tool_logtime(rest[0])
    if command == "json-field" and len(rest) == 2:
        return tool_json_field(*rest)
    if command == "redact":
        return tool_redact()
    if command == "manpage":
        return tool_manpage()
    if command == "names":
        return tool_names()
    if command == "fsusage":
        return tool_fsusage()
    if command == "freeze-record" and len(rest) == 4:
        return tool_freeze_record(*rest)
    if command == "webkit-services" and len(rest) == 1:
        return tool_webkit_services(rest[0])
    if command == "e1" and len(rest) == 1:
        return analyse_e1(rest[0])
    if command == "lab" and len(rest) == 1:
        return analyse_lab(rest[0])
    if command == "e5" and len(rest) == 1:
        return analyse_e5(rest[0])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
