#!/usr/bin/env python3
"""What ci/z3.sh measures with more than a shell can time: how long until processes are stopped
(state T) or running again, and how long a protected app that is started while the lock holds
runs before it is stopped. Also the summary of a run. The polling takes its process table and its
clock as arguments, so that ci/tests/test_ci.py can drive it without a Mac.

  z3lib.py wait --want stopped|running --pids 12,34 [--must 12] [--timeout 10] [--interval 0.02] --out FILE
  z3lib.py launch-stop --name EXE --before "12 34" [--timeout 30] --out FILE
  z3lib.py zone LINK_TEXT
  z3lib.py summary DATA_DIR OUT
  z3lib.py watch-link --out FILE --stop FILE [--timeout 300] [--keep-log DIR --log-copy FILE]

Exit status 0 when what was waited for happened in time, 1 when not, 2 on usage errors. Every
measurement is written to its file either way: a check that did not hold says by how much."""

import json
import os
import subprocess
import sys
import time


def ps_states(text):
    """`ps -o pid=,stat=` output: {pid: stat}."""
    states = {}
    for line in text.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit():
            states[int(parts[0])] = parts[1]
    return states


def is_stopped(stat):
    return stat.startswith("T")


def read_states(pids):
    """The present state of these processes; a process that is gone is missing."""
    if not pids:
        return {}
    done = subprocess.run(["ps", "-o", "pid=,stat=", "-p", ",".join(str(pid) for pid in pids)],
                          capture_output=True, text=True)
    return ps_states(done.stdout)


def wait_states(pids, want, timeout, interval=0.02, read=read_states, clock=time.monotonic, sleep=time.sleep, must=None):
    """Polls until every pid is in the wanted state ("stopped": T; "running": anything else).
    Returns {"want", "seconds": {pid: first time it was so, or None}, "all": seconds or None,
    "gone": [pids that disappeared]}.

    Without `must`, a process that is gone is neither: it never counts, and the wait fails. With
    `must` (the apps' main processes), only those have to stay: the other processes of a protected
    app are its helpers (Safari's XPC services, which quit when idle and are started again), and one
    that is gone is no longer running and no longer has to be stopped. A main process that is gone
    still fails the wait: an app that died was neither frozen nor let go on."""
    start = clock()
    pids = list(pids)
    must = set(must or [])
    pids += [pid for pid in sorted(must) if pid not in pids]
    seen = {pid: None for pid in pids}
    gone = set()
    while True:
        now = clock() - start
        states = read(pids)
        for pid in pids:
            stat = states.get(pid)
            if stat is None:
                gone.add(pid)
                continue
            matched = is_stopped(stat) if want == "stopped" else not is_stopped(stat)
            if matched and seen[pid] is None:
                seen[pid] = round(now, 3)
            if not matched and want == "running":
                seen[pid] = None      # running means running now, not once
        if must:
            present = [pid for pid in pids if pid not in gone]
            done = bool(present) and not (must & gone) and all(seen[pid] is not None for pid in present)
            if done:
                return {"want": want, "seconds": {str(pid): seen[pid] for pid in pids},
                        "all": max(seen[pid] for pid in present), "gone": sorted(gone)}
        elif pids and all(seen[pid] is not None for pid in pids):
            return {"want": want, "seconds": {str(pid): seen[pid] for pid in pids}, "all": max(seen.values()), "gone": []}
        if now >= timeout:
            return {"want": want, "seconds": {str(pid): seen[pid] for pid in pids}, "all": None, "gone": sorted(gone)}
        sleep(interval)


def new_pids(name, before):
    done = subprocess.run(["pgrep", "-x", name], capture_output=True, text=True)
    return [int(pid) for pid in done.stdout.split() if pid.isdigit() and int(pid) not in before]


def launch_stop(name, before, timeout, interval=0.02, find=new_pids, read=read_states, clock=time.monotonic, sleep=time.sleep):
    """Waits for a new process of NAME, then for it to be stopped. Returns {"pid", "appearedAfter",
    "stoppedAfter", "ranFor"}: seconds from the start of the wait, and how long it ran once seen."""
    start = clock()
    pid = None
    appeared = None
    while clock() - start < timeout:
        if pid is None:
            found = find(name, before)
            if found:
                pid = found[0]
                appeared = round(clock() - start, 3)
        if pid is not None:
            stat = read([pid]).get(pid)
            if stat is not None and is_stopped(stat):
                stopped = round(clock() - start, 3)
                return {"pid": pid, "appearedAfter": appeared, "stoppedAfter": stopped, "ranFor": round(stopped - appeared, 3)}
        sleep(interval)
    return {"pid": pid, "appearedAfter": appeared, "stoppedAfter": None, "ranFor": None}


def link_state(path="/private/etc/localtime"):
    """What the zone link is now: its text, or "(absent)", or "(not a link)"."""
    try:
        return os.readlink(path)
    except FileNotFoundError:
        return "(absent)"
    except OSError:
        return "(not a link)"


def watch_link(out, stop, timeout, keep_log=None, log_copy=None, interval=0.02, state=link_state,
               clock=time.time, sleep=time.sleep, exists=os.path.exists):
    """Writes every change of the zone link, with the time (epoch seconds), one JSON line each,
    until the stop file appears or the timeout passes; with keep_log, the newest *.log in that
    directory is copied to log_copy every 0.2 s while the directory exists (the uninstaller removes
    it: what it held last is what is kept). Returns the changes seen."""
    changes = []
    last = None
    started = clock()
    next_copy = 0.0
    with open(out, "a", encoding="utf-8") as handle:
        while True:
            now = clock()
            current = state()
            if current != last:
                entry = {"t": round(now, 3), "link": current}
                changes.append(entry)
                handle.write(json.dumps(entry) + "\n")
                handle.flush()
                last = current
            if keep_log and log_copy and now >= next_copy:
                next_copy = now + 0.2
                try:
                    names = sorted(name for name in os.listdir(keep_log) if name.endswith(".log"))
                except OSError:
                    names = []
                if names:
                    try:
                        with open(os.path.join(keep_log, names[-1]), "rb") as source:
                            data = source.read()
                        with open(log_copy, "wb") as target:
                            target.write(data)
                    except OSError:
                        pass
            if exists(stop) or now - started > timeout:
                return changes
            sleep(interval)


def zone_of(link):
    """The zone a /etc/localtime link names: what follows /zoneinfo/."""
    marker = "/zoneinfo/"
    return link.split(marker, 1)[1] if marker in link else link


def summary(data):
    """Everything z3 measured, in one object: the measurement files (z3-*.json) by name, and the
    facts (z3-facts.jsonl) by key. Names no zone of the person's: these are the runner's."""
    result = {"measurements": {}, "facts": {}}
    for name in sorted(os.listdir(data)):
        path = os.path.join(data, name)
        if name.startswith("z3-") and name.endswith(".json") and name != "z3-summary.json":
            try:
                with open(path, encoding="utf-8") as handle:
                    result["measurements"][name[3:-5]] = json.load(handle)
            except (OSError, ValueError) as error:
                result["measurements"][name[3:-5]] = {"unreadable": type(error).__name__}
    facts = os.path.join(data, "z3-facts.jsonl")
    if os.path.exists(facts):
        with open(facts, encoding="utf-8") as handle:
            for line in handle:
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                key = entry.pop("key", None)
                if key:
                    result["facts"].setdefault(key, []).append(entry)
    return result


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    command, rest = argv[1], argv[2:]
    options = {}
    index = 0
    positional = []
    while index < len(rest):
        if rest[index].startswith("--") and index + 1 < len(rest):
            options[rest[index][2:]] = rest[index + 1]
            index += 2
        else:
            positional.append(rest[index])
            index += 1
    if command == "wait":
        pids = [int(pid) for pid in options.get("pids", "").split(",") if pid.strip().isdigit()]
        want = options.get("want")
        if want not in ("stopped", "running") or not pids:
            print("usage: z3lib.py wait --want stopped|running --pids 12,34 --out FILE", file=sys.stderr)
            return 2
        must = [int(pid) for pid in options.get("must", "").split(",") if pid.strip().isdigit()]
        outcome = wait_states(pids, want, float(options.get("timeout", "10")), float(options.get("interval", "0.02")), must=must)
    elif command == "launch-stop":
        if "name" not in options:
            print("usage: z3lib.py launch-stop --name EXE --before PIDS --out FILE", file=sys.stderr)
            return 2
        before = {int(pid) for pid in options.get("before", "").split() if pid.isdigit()}
        outcome = launch_stop(options["name"], before, float(options.get("timeout", "30")))
        outcome["ok"] = outcome["stoppedAfter"] is not None
    elif command == "watch-link":
        if "out" not in options or "stop" not in options:
            print("usage: z3lib.py watch-link --out FILE --stop FILE [--timeout 300] [--keep-log DIR --log-copy FILE]",
                  file=sys.stderr)
            return 2
        watch_link(options["out"], options["stop"], float(options.get("timeout", "300")),
                   options.get("keep-log"), options.get("log-copy"))
        return 0
    elif command == "zone" and len(positional) == 1:
        print(zone_of(positional[0]))
        return 0
    elif command == "summary" and len(positional) == 2:
        with open(positional[1], "w", encoding="utf-8") as handle:
            json.dump(summary(positional[0]), handle, indent=1, sort_keys=True)
        return 0
    else:
        print(__doc__, file=sys.stderr)
        return 2
    if "label" in options:
        outcome["label"] = options["label"]
    text = json.dumps(outcome, sort_keys=True)
    if "out" in options:
        with open(options["out"], "w", encoding="utf-8") as handle:
            handle.write(text + "\n")
    print(text)
    if command == "wait":
        return 0 if outcome["all"] is not None else 1
    return 0 if outcome["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
