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
  z3lib.py dns-answer --address 127.0.0.2 --answer 203.0.113.9 --stop FILE [--timeout 600] [--out FILE]
  z3lib.py dns-ask --address 127.0.0.2 --name NAME [--timeout 1]
  z3lib.py dns-snapshot --out FILE
  z3lib.py dns-wait (--all VALUE | --same FILE) [--service NAME --value VALUE] [--timeout 30] [--label NAME] --out FILE

Exit status 0 when what was waited for happened in time, 1 when not, 2 on usage errors. Every
measurement is written to its file either way: a check that did not hold says by how much."""

import ipaddress
import json
import os
import re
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


def dns_reply(query, answer):
    """The reply of a DNS server that answers every A question with one record for the IPv4
    address `answer` (time to live 0), and every other question with no record: a server on this
    Mac that answers for real, unlike a client's fake-IP DNS. None for what is not one query with
    one question."""
    if len(query) < 12:
        return None
    flags = int.from_bytes(query[2:4], "big")
    if flags & 0x8000 or int.from_bytes(query[4:6], "big") != 1:
        return None
    index = 12
    while True:
        if index >= len(query):
            return None
        length = query[index]
        if length == 0:
            index += 1
            break
        if length & 0xC0:
            return None
        index += 1 + length
    if index + 4 > len(query):
        return None
    question = query[12:index + 4]
    kind = int.from_bytes(query[index:index + 2], "big")
    klass = int.from_bytes(query[index + 2:index + 4], "big")
    record = b""
    if kind == 1 and klass == 1:
        address = bytes(int(part) for part in answer.split("."))
        # The name by a pointer to the question's (offset 12), type A, class IN, TTL 0, 4 bytes.
        record = b"\xc0\x0c" + b"\x00\x01" + b"\x00\x01" + b"\x00\x00\x00\x00" + b"\x00\x04" + address
    # A response, recursion desired as asked, recursion available, no error.
    reply_flags = 0x8000 | (flags & 0x0100) | 0x0080
    header = query[0:2] + reply_flags.to_bytes(2, "big") + b"\x00\x01" + (1 if record else 0).to_bytes(2, "big") + b"\x00\x00\x00\x00"
    return header + question + record


def dns_addresses(reply, ident):
    """The IPv4 addresses in the reply to the query with this id; None for what is no such reply."""
    if len(reply) < 12 or reply[0:2] != ident or not reply[2] & 0x80:
        return None

    def skip_name(index):
        while index < len(reply):
            length = reply[index]
            if length == 0:
                return index + 1
            if length & 0xC0 == 0xC0:
                return index + 2
            index += 1 + length
        return None

    index = 12
    for _ in range(int.from_bytes(reply[4:6], "big")):
        index = skip_name(index)
        if index is None:
            return None
        index += 4
    found = []
    for _ in range(int.from_bytes(reply[6:8], "big")):
        index = skip_name(index)
        if index is None or index + 10 > len(reply):
            return None
        kind = int.from_bytes(reply[index:index + 2], "big")
        length = int.from_bytes(reply[index + 8:index + 10], "big")
        data = reply[index + 10:index + 10 + length]
        if len(data) != length:
            return None
        if kind == 1 and length == 4:
            found.append(".".join(str(part) for part in data))
        index += 10 + length
    return found


def dns_ask(address, name, timeout=1.0, port=53):
    """One A question for `name` sent to the DNS server at address:port over UDP: the addresses it
    answered with, or None when it did not answer in time. What ci/z3.sh asks a server with,
    rather than a tool that a runner may not have."""
    import socket
    ident = os.urandom(2)
    labels = b"".join(bytes([len(part)]) + part.encode() for part in name.split(".")) + b"\x00"
    query = ident + b"\x01\x00" + b"\x00\x01" + b"\x00\x00" * 3 + labels + b"\x00\x01\x00\x01"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(timeout)
        try:
            sock.sendto(query, (address, port))
            reply, _ = sock.recvfrom(4096)
        except OSError:
            return None
    return dns_addresses(reply, ident)


def dns_answer(address, answer, stop, timeout, port=53):
    """Serves dns_reply on UDP address:port until the file `stop` exists or `timeout` seconds have
    passed; returns how many queries it answered. Run as root for port 53."""
    import socket
    served = 0
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((address, port))
        sock.settimeout(0.2)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and not os.path.exists(stop):
            try:
                query, peer = sock.recvfrom(4096)
            except socket.timeout:
                continue
            reply = dns_reply(query, answer)
            if reply is not None:
                sock.sendto(reply, peer)
                served += 1
    return served


# --- the system DNS following the VPN (0.4.4) ---------------------------------------------------------

NETWORKSETUP = "/usr/sbin/networksetup"
# What networksetup -getdnsservers says of a service with no server set by hand (the network's own:
# NetworkSetupParse.dnsSetting relies on the same words).
NO_SERVERS = "There aren't any DNS Servers set on"


def physical_services(order):
    """The enabled services whose device is physical, from `networksetup -listnetworkserviceorder`
    ("(1) Ethernet" then "(Hardware Port: Ethernet, Device: en0)"; "(*) Name" is a disabled one), in
    its order: the ones the helper changes (EnvironmentParse.path(ofInterface:): en<n> and
    bridge<n> are physical)."""
    found = []
    name = None
    for raw in order.splitlines():
        line = raw.strip()
        head = re.match(r"^\((\d+|\*)\)\s*(.*)$", line)
        if head:
            name = head.group(2).strip() if head.group(1) != "*" else None
            continue
        device = re.match(r"^\(Hardware Port: .*Device: ([A-Za-z0-9]*)\)$", line)
        if device:
            if name and re.fullmatch(r"(en|bridge)[0-9]+", device.group(1)) and name not in found:
                found.append(name)
            name = None
    return found


def dns_setting(output):
    """A service's DNS as `networksetup -getdnsservers` prints it: "automatic" for none set by hand,
    the servers set by hand joined by spaces, in their order, or None for anything else (an error,
    nothing, words that are not addresses)."""
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    if len(lines) == 1 and lines[0].startswith(NO_SERVERS):
        return "automatic"
    if not lines:
        return None
    for line in lines:
        try:
            ipaddress.ip_address(line)
        except ValueError:
            return None
    return " ".join(lines)


def networksetup(*arguments):
    try:
        return subprocess.run([NETWORKSETUP] + list(arguments), capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def read_dns(run=networksetup):
    """Every physical service's DNS, by name ("unreadable" where it cannot be read)."""
    return {name: dns_setting(run("-getdnsservers", name)) or "unreadable" for name in physical_services(run("-listnetworkserviceorder"))}


def dns_expected(readings, every=None, same=None, service=None, value=None):
    """What each service should read: EVERY for each service there is now, or the snapshot SAME
    (each service it holds, also one that is gone now); SERVICE reads VALUE whichever."""
    want = dict(same) if same is not None else {name: every for name in readings}
    if service is not None:
        want[service] = value
    return want


def wait_dns(expected, timeout, interval=0.5, read=read_dns, clock=time.monotonic, sleep=time.sleep):
    """Reads the services until each reads what `expected(readings)` says, or TIMEOUT seconds are
    over. The outcome counts, never names: how long it took, how many services, how many did not
    read as expected at the end. No service at all never passes."""
    started = clock()
    while True:
        readings = read()
        want = expected(readings)
        mismatched = [name for name in want if readings.get(name) != want[name]]
        seconds = round(clock() - started, 2)
        if want and not mismatched:
            return {"ok": True, "seconds": seconds, "services": len(want), "mismatched": 0}
        if seconds >= timeout:
            return {"ok": False, "seconds": seconds, "services": len(want), "mismatched": len(mismatched)}
        sleep(interval)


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
    elif command == "dns-answer":
        if "address" not in options or "answer" not in options or "stop" not in options:
            print("usage: z3lib.py dns-answer --address 127.0.0.2 --answer 203.0.113.9 --stop FILE [--timeout 600]", file=sys.stderr)
            return 2
        served = dns_answer(options["address"], options["answer"], options["stop"], float(options.get("timeout", "600")))
        outcome = {"ok": True, "served": served}
    elif command == "dns-ask":
        if "address" not in options or "name" not in options:
            print("usage: z3lib.py dns-ask --address 127.0.0.2 --name NAME [--timeout 1]", file=sys.stderr)
            return 2
        found = dns_ask(options["address"], options["name"], float(options.get("timeout", "1")))
        print(" ".join(found or []))
        return 0 if found else 1
    elif command == "dns-snapshot":
        if "out" not in options:
            print("usage: z3lib.py dns-snapshot --out FILE", file=sys.stderr)
            return 2
        # The services' names and settings: in the run's work folder, never in its results.
        readings = read_dns()
        with open(options.pop("out"), "w", encoding="utf-8") as handle:
            json.dump(readings, handle, sort_keys=True)
        outcome = {"ok": bool(readings), "services": len(readings)}
    elif command == "dns-wait":
        if ("all" in options) == ("same" in options) or ("service" in options) != ("value" in options):
            print("usage: z3lib.py dns-wait (--all VALUE | --same FILE) [--service NAME --value VALUE] --out FILE", file=sys.stderr)
            return 2
        same = None
        if "same" in options:
            with open(options["same"], encoding="utf-8") as handle:
                same = json.load(handle)
        every, service, value = options.get("all"), options.get("service"), options.get("value")
        outcome = wait_dns(lambda readings: dns_expected(readings, every=every, same=same, service=service, value=value),
                           float(options.get("timeout", "30")))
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
