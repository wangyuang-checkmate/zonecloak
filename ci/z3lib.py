#!/usr/bin/env python3
"""What ci/z3.sh measures with more than a shell can time: how long until processes are stopped
(state T) or running again, and how long a protected app that is started while the lock holds
runs before it is stopped. Also the summary of a run. The polling takes its process table and its
clock as arguments, so that ci/tests/test_ci.py can drive it without a Mac.

  z3lib.py wait --want stopped|running --pids 12,34 [--timeout 10] [--interval 0.02] --out FILE
  z3lib.py launch-stop --name EXE --before "12 34" [--timeout 30] --out FILE
  z3lib.py zone LINK_TEXT
  z3lib.py summary DATA_DIR OUT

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


def wait_states(pids, want, timeout, interval=0.02, read=read_states, clock=time.monotonic, sleep=time.sleep):
    """Polls until every pid is in the wanted state ("stopped": T; "running": anything else).
    Returns {"want", "seconds": {pid: first time it was so, or None}, "all": seconds or None,
    "gone": [pids that disappeared]}. A process that is gone is neither: it never counts."""
    start = clock()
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
        if pids and all(seen[pid] is not None for pid in pids):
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
        outcome = wait_states(pids, want, float(options.get("timeout", "10")), float(options.get("interval", "0.02")))
    elif command == "launch-stop":
        if "name" not in options:
            print("usage: z3lib.py launch-stop --name EXE --before PIDS --out FILE", file=sys.stderr)
            return 2
        before = {int(pid) for pid in options.get("before", "").split() if pid.isdigit()}
        outcome = launch_stop(options["name"], before, float(options.get("timeout", "30")))
        outcome["ok"] = outcome["stoppedAfter"] is not None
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
