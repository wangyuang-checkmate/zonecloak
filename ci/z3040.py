#!/usr/bin/env python3
"""What ci/z3.sh needs for the parts of 0.4.0 a shell cannot do by itself (ci/z3update.sh,
ci/z3mullvad.sh). Python's standard library and an openssl command, nothing else.

  z3040.py certs --dir DIR --openssl PATH
      A throw-away authority and a server certificate for GitHub's four download hosts and the
      decoy (ca.pem, ca.key, leaf.pem, leaf.key in DIR). The authority is trusted on the runner
      for the update scenario only and taken away again.
  z3040.py manifest --zip FILE --name NAME --version V --out FILE [--minimum 15.0]
      The channel's stable.json for FILE, served under NAME (the updater's format: schema 1).
  z3040.py serve --routes FILE --cert PEM --key KEY --log FILE --stop FILE [--port 443] [--timeout 1800]
      A stand-in for GitHub's download hosts on this Mac's loopback addresses. Every request is
      answered from the routes file, read again at each request: {"files": {"<last part of the
      path>": "<local file>"}, "redirect": "<host>", "stall": {"name": "<last part>", "reached":
      FILE, "go": FILE, "seconds": 60}}. As GitHub does, github.com never sends a release asset
      itself: it answers 302 to the asset's address on "redirect" (default
      release-assets.githubusercontent.com), with a signed query, and that host sends the file. A
      stalled file is sent half, then the rest once "go" exists (or the seconds are over): the
      scenario changes the downloaded files meanwhile. The decoy (codeload.github.com: GitHub's,
      not on the updater's list) answers like an asset host, so that a client that followed a
      redirect there would be seen getting the file. Each request is a line of the log: host,
      path, the file (last part), status, bytes, User-Agent, whether a cookie or credential came.
  z3040.py timeline --out FILE --stop FILE --fixture EXE [--interval 0.2] [--timeout 600]
      The swap as the process table shows it, every interval: the fixture's processes and their
      states, the helpers alive, the update job, the agents.
  z3040.py timeline-judge FILE [--frozen-throughout]
      Fails when the fixture ran while no helper was alive (or, with --frozen-throughout, ran at
      all); prints what the timeline shows.
  z3040.py routes OUT [--redirect HOST] [--stall NAME --reached FILE --go FILE [--seconds N]] NAME=FILE...
      Writes the stand-in's routes file (atomically: the server reads it at every request): where
      github.com redirects to (an asset host or the decoy), and the stall of one file when asked.
  z3040.py fact --file JSON --key A/B/C
      One value of a JSON file (e2e.json), printed as text; exit 1 when it is not there.
  z3040.py mullvad-status --out FILE  < stdout of `mullvad status -j`
      Mullvad's status as the app's parser reads it (the first line that starts with "{"), with
      every value of its location replaced: while disconnected it is this Mac's own public address
      and place, which never goes into a result. Exit 1 when no state could be read.

Exit status 0 when what was asked held, 1 when not, 2 on usage errors."""

import hashlib
import http.server
import json
import os
import re
import secrets
import socket
import ssl
import subprocess
import sys
import threading
import time

HOSTS = ["github.com", "raw.githubusercontent.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
# The two stores GitHub redirects a release download to (UpdateTransportRules allows both).
ASSET_HOSTS = ["release-assets.githubusercontent.com", "objects.githubusercontent.com"]
# GitHub's, and NOT on the updater's list: a redirect there must not be followed.
DECOY = "codeload.github.com"

# ---- certificates -----------------------------------------------------------------------------------

CONFIG = """[req]
distinguished_name = dn
prompt = no
[dn]
CN = ZoneCloak CI throw-away authority
[authority]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = %s
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
""" % ",".join("DNS:" + host for host in HOSTS + [DECOY])


def make_certs(directory, openssl):
    """The authority and the server certificate, valid for 30 days (a system keeps a much shorter
    limit for server certificates than for authorities it was told to trust: 825 days)."""
    os.makedirs(directory, exist_ok=True)
    path = lambda name: os.path.join(directory, name)
    with open(path("openssl.cnf"), "w", encoding="utf-8") as handle:
        handle.write(CONFIG)
    serial = str(secrets.randbelow(2 ** 62) + 1)
    steps = [
        [openssl, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", path("ca.key")],
        [openssl, "req", "-new", "-x509", "-config", path("openssl.cnf"), "-extensions", "authority", "-key", path("ca.key"),
         "-sha256", "-days", "30", "-out", path("ca.pem")],
        [openssl, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", path("leaf.key")],
        [openssl, "req", "-new", "-config", path("openssl.cnf"), "-subj", "/CN=github.com", "-key", path("leaf.key"),
         "-sha256", "-out", path("leaf.csr")],
        [openssl, "x509", "-req", "-in", path("leaf.csr"), "-CA", path("ca.pem"), "-CAkey", path("ca.key"), "-set_serial", serial,
         "-sha256", "-days", "30", "-extfile", path("openssl.cnf"), "-extensions", "server", "-out", path("leaf.pem")],
    ]
    for command in steps:
        done = subprocess.run(command, capture_output=True, text=True, timeout=60)
        if done.returncode != 0:
            sys.stderr.write("%s: %s\n" % (" ".join(command[1:3]), (done.stderr or done.stdout).strip()[-400:]))
            return False
    for name in ("ca.key", "leaf.key"):
        os.chmod(path(name), 0o600)
    return True


# ---- the channel's manifest ----------------------------------------------------------------------------

def manifest(zip_path, name, version, minimum="15.0"):
    data = open(zip_path, "rb").read()
    entry = {"minimumSystem": minimum, "schema": 1, "sha256": hashlib.sha256(data).hexdigest(), "size": len(data),
             "version": version, "zip": name}
    return json.dumps(entry, indent=2, sort_keys=True) + "\n"


# ---- the stand-in for GitHub ---------------------------------------------------------------------------

def last_part(path):
    return path.split("?", 1)[0].rstrip("/").rsplit("/", 1)[-1]


def route(routes_file, path):
    """(local file or None, stall or None, the host github.com redirects to) for a request path:
    by its last part."""
    try:
        routes = json.load(open(routes_file, encoding="utf-8"))
    except (OSError, ValueError):
        return None, None, ASSET_HOSTS[0]
    last = last_part(path)
    target = (routes.get("files") or {}).get(last)
    stall = routes.get("stall") if isinstance(routes.get("stall"), dict) and routes["stall"].get("name") == last else None
    redirect = routes.get("redirect") if routes.get("redirect") in ASSET_HOSTS + [DECOY] else ASSET_HOSTS[0]
    return target, stall, redirect


def asset_location(host, name):
    """Where github.com sends a release download: the store, an opaque path, a signed query (the
    shape of GitHub's own; the file's name last in the path, which is how the stand-in finds it)."""
    return ("https://%s/github-production-release-asset/1001/zc-ci-%s/%s?sp=r&sv=2018-11-09&sr=b&spr=https"
            "&se=2099-01-01T00%%3A00%%3A00Z&rscd=attachment%%3B+filename%%3D%s&rsct=application%%2Foctet-stream&sig=zc-ci"
            % (host, secrets.token_hex(8), name, name))


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    routes_file = ""
    log_file = ""
    lock = threading.Lock()

    def log_message(self, *args):  # the log is the JSON lines below
        pass

    def record(self, status, sent):
        line = {"t": round(time.time(), 3), "host": (self.headers.get("Host") or "").split(":")[0], "path": self.path,
                "file": last_part(self.path), "status": status, "bytes": sent, "userAgent": self.headers.get("User-Agent"),
                "cookie": "Cookie" in self.headers, "authorization": "Authorization" in self.headers}
        with Handler.lock, open(self.log_file, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(line, sort_keys=True) + "\n")

    def do_GET(self):
        host = (self.headers.get("Host") or "").split(":")[0]
        target, stall, redirect = route(self.routes_file, self.path)
        if host not in HOSTS + [DECOY] or not target or not os.path.isfile(target):
            body = b"not found\n"
            self.send_response(404)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.record(404, 0)
            return
        if host == "github.com":
            # A release asset is never sent from github.com itself.
            self.send_response(302)
            self.send_header("Location", asset_location(redirect, last_part(self.path)))
            self.send_header("Content-Length", "0")
            self.end_headers()
            self.record(302, 0)
            return
        data = open(target, "rb").read()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        sent = 0
        try:
            if stall:
                half = len(data) // 2
                self.wfile.write(data[:half])
                self.wfile.flush()
                sent = half
                if stall.get("reached"):
                    open(stall["reached"], "w").close()
                deadline = time.monotonic() + float(stall.get("seconds", 60))
                while time.monotonic() < deadline and not os.path.exists(stall.get("go", "/nonexistent")):
                    time.sleep(0.1)
            self.wfile.write(data[sent:])
            self.wfile.flush()
            sent = len(data)
        except OSError:
            pass
        self.record(200, sent)


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, family, context):
        self.address_family = family
        self.context = context
        super().__init__(address, Handler)

    def get_request(self):
        sock, peer = super().get_request()
        return self.context.wrap_socket(sock, server_side=True), peer


def serve(routes, cert, key, log, stop, port=443, timeout=1800.0):
    Handler.routes_file = routes
    Handler.log_file = log
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert, key)
    servers = []
    for family, address in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")):
        try:
            servers.append(Server((address, port), family, context))
        except OSError as error:
            sys.stderr.write("not listening on %s: %s\n" % (address, error))
    if not servers:
        return 1
    for server in servers:
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True).start()
    print(json.dumps({"listening": [server.server_address[0] for server in servers], "port": port}), flush=True)
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and not os.path.exists(stop):
        time.sleep(0.2)
    for server in servers:
        server.shutdown()
    return 0


# ---- the swap's timeline -----------------------------------------------------------------------------

HELPER = "/Library/PrivilegedHelperTools/dev.lumen.helper"
AGENT = "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"


def sample(ps_text, fixture):
    """One look at the process table (`ps -A -ww -o pid=,stat=,args=`)."""
    seen = {"fixture": [], "helpers": [], "job": False, "agents": []}
    for line in ps_text.splitlines():
        parts = line.split(None, 2)
        if len(parts) < 3 or not parts[0].isdigit():
            continue
        pid, stat, args = int(parts[0]), parts[1], parts[2]
        program = args.split(" ", 1)[0]
        if os.path.basename(program) == fixture:
            seen["fixture"].append([pid, stat])
        elif program == HELPER:
            seen["helpers"].append(pid)
        elif program == AGENT and len(args.split()) == 1:
            seen["agents"].append(pid)
        if "update-root.sh" in args:
            seen["job"] = True
    return seen


def timeline(out, stop, fixture, interval=0.2, timeout=600.0):
    deadline = time.monotonic() + timeout
    with open(out, "a", encoding="utf-8") as handle:
        while time.monotonic() < deadline and not os.path.exists(stop):
            done = subprocess.run(["ps", "-A", "-ww", "-o", "pid=,stat=,args="], capture_output=True, text=True)
            line = sample(done.stdout, fixture)
            line["t"] = round(time.time(), 3)
            handle.write(json.dumps(line, sort_keys=True) + "\n")
            handle.flush()
            time.sleep(interval)
    return 0


def judge_timeline(lines, frozen_throughout=False):
    """What the timeline shows, and whether it held: the fixture never ran while no helper was
    alive (with frozen_throughout: never ran at all), and it was there in every sample."""
    samples = [json.loads(line) for line in lines if line.strip()]
    running_without_helper = [s["t"] for s in samples if not s["helpers"] and any(not stat.startswith("T") for _, stat in s["fixture"])]
    running = [s["t"] for s in samples if any(not stat.startswith("T") for _, stat in s["fixture"])]
    without_fixture = [s["t"] for s in samples if not s["fixture"]]
    helper_pids = []
    for s in samples:
        for pid in s["helpers"]:
            if pid not in helper_pids:
                helper_pids.append(pid)
    verdict = {"samples": len(samples), "helperPids": helper_pids,
               "samplesWithoutHelper": sum(1 for s in samples if not s["helpers"]),
               "samplesWithJob": sum(1 for s in samples if s["job"]),
               "fixtureStoppedSamples": sum(1 for s in samples if s["fixture"] and all(stat.startswith("T") for _, stat in s["fixture"])),
               "runningWithoutHelper": running_without_helper[:20], "running": running[:20], "withoutFixture": without_fixture[:20]}
    ok = bool(samples) and not running_without_helper and not without_fixture and not (frozen_throughout and running)
    verdict["ok"] = ok
    return verdict


# ---- Mullvad's status, without this Mac's address ------------------------------------------------------

ADDRESS = re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b|\b[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}\b")


def redact_value(value):
    if isinstance(value, dict):
        return {key: redact_value(item) for key, item in value.items()}
    if isinstance(value, list):
        return [redact_value(item) for item in value]
    if value is None or isinstance(value, bool):
        return value
    return "<redacted>"


def mullvad_status(raw):
    """(the status with its location replaced, whether a state was read)."""
    text = raw.decode("utf-8", errors="replace")
    others, status = [], None
    for line in text.splitlines():
        if status is None and line.startswith("{"):
            try:
                status = json.loads(line)
            except ValueError:
                status = None
        elif line.strip():
            others.append(ADDRESS.sub("<address>", line)[:200])
    if not isinstance(status, dict):
        return {"read": False, "otherLines": others}, False
    details = status.get("details") if isinstance(status.get("details"), dict) else {}
    kept = {key: value for key, value in details.items() if key != "location"}
    if "location" in details:
        location = details["location"]
        kept["location"] = {key: (item if key == "mullvad_exit_ip" else redact_value(item))
                            for key, item in location.items()} if isinstance(location, dict) else redact_value(location)
    for key, value in list(kept.items()):
        if key not in ("location", "cause", "locked_down", "block_failure"):
            kept[key] = redact_value(value)
    redacted = {"read": True, "state": status.get("state"), "details": kept, "otherLines": others}
    # Nothing that looks like an address goes out, whatever key it came under.
    text = json.dumps(redacted, sort_keys=True)
    if ADDRESS.search(text.replace("<address>", "")):
        return {"read": True, "state": status.get("state"), "withheld": "an address remained after redaction"}, True
    return redacted, isinstance(status.get("state"), str)


# ---- small things for the shell ------------------------------------------------------------------------

def write_routes(out, pairs, options=None):
    options = options or {}
    files = {}
    for pair in pairs:
        name, sep, path = pair.partition("=")
        if not sep or not name or "/" in name:
            return False
        files[name] = os.path.abspath(path)
    routes = {"files": files}
    if "redirect" in options:
        if options["redirect"] not in ASSET_HOSTS + [DECOY]:
            return False
        routes["redirect"] = options["redirect"]
    if "stall" in options:
        if "/" in options["stall"] or not options.get("reached") or not options.get("go"):
            return False
        try:
            seconds = float(options.get("seconds", "60"))
        except ValueError:
            return False
        routes["stall"] = {"name": options["stall"], "reached": os.path.abspath(options["reached"]),
                           "go": os.path.abspath(options["go"]), "seconds": seconds}
    temporary = out + ".new"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(routes, handle, indent=1, sort_keys=True)
    os.replace(temporary, out)
    return True


def fact(path, key):
    try:
        value = json.load(open(path, encoding="utf-8"))
    except (OSError, ValueError):
        return None
    for part in key.split("/"):
        if not isinstance(value, dict) or part not in value:
            return None
        value = value[part]
    if isinstance(value, bool):
        return "true" if value else "false"
    return value if isinstance(value, str) else json.dumps(value, sort_keys=True)


# ---- the command line ------------------------------------------------------------------------------

def options_of(argv):
    options, positional, flags = {}, [], set()
    index = 0
    while index < len(argv):
        token = argv[index]
        if token in ("--frozen-throughout",):
            flags.add(token[2:])
            index += 1
        elif token.startswith("--") and index + 1 < len(argv):
            options[token[2:]] = argv[index + 1]
            index += 2
        else:
            positional.append(token)
            index += 1
    return options, positional, flags


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    command = argv[1]
    options, positional, flags = options_of(argv[2:])
    if command == "certs" and {"dir", "openssl"} <= set(options):
        return 0 if make_certs(options["dir"], options["openssl"]) else 1
    if command == "manifest" and {"zip", "name", "version", "out"} <= set(options):
        with open(options["out"], "w", encoding="utf-8") as handle:
            handle.write(manifest(options["zip"], options["name"], options["version"], options.get("minimum", "15.0")))
        return 0
    if command == "serve" and {"routes", "cert", "key", "log", "stop"} <= set(options):
        return serve(options["routes"], options["cert"], options["key"], options["log"], options["stop"],
                     int(options.get("port", "443")), float(options.get("timeout", "1800")))
    if command == "timeline" and {"out", "stop", "fixture"} <= set(options):
        return timeline(options["out"], options["stop"], options["fixture"], float(options.get("interval", "0.2")),
                        float(options.get("timeout", "600")))
    if command == "timeline-judge" and len(positional) == 1:
        try:
            lines = open(positional[0], encoding="utf-8").read().splitlines()
        except OSError:
            lines = []
        verdict = judge_timeline(lines, "frozen-throughout" in flags)
        print(json.dumps(verdict, sort_keys=True))
        return 0 if verdict["ok"] else 1
    if command == "routes" and len(positional) >= 1:
        return 0 if write_routes(positional[0], positional[1:], options) else 2
    if command == "fact" and {"file", "key"} <= set(options):
        value = fact(options["file"], options["key"])
        if value is None:
            return 1
        print(value)
        return 0
    if command == "mullvad-status" and "out" in options:
        redacted, read = mullvad_status(sys.stdin.buffer.read(65536))
        with open(options["out"], "w", encoding="utf-8") as handle:
            json.dump(redacted, handle, indent=1, sort_keys=True)
        print(redacted.get("state") or "unreadable")
        return 0 if read else 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
