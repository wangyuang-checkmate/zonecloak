#!/usr/bin/env python3
"""A loopback page that reports the time zone it sees once a second (E2 and E3, ci/spike/zone.sh).

    tickserver.py serve --state FILE --log FILE [--seconds N]   serve for at most N seconds (default 900)
    tickserver.py url STATE RUN                                print the page address for one browser run

The page reports from its main thread and from one dedicated worker it starts at load and keeps,
so a change of the system zone shows up in both while the page stays open, and the moment it does
can be read off the log. Every report becomes one JSON line in the log:
    {"t": <server time>, "c": <the page's own clock when it read the zone>, "run": ..., "src": "main" | "worker",
     "seq": n, "zone": ..., "off": minutes, "vis": ...}
"c" tells when the page's script ran even when its report arrived late: a page whose network process was
stopped can still run, and its reports then arrive in a burst after the stop (E2-freeze, E2-freeze-webkit).
It listens on 127.0.0.1 only, under a random token, and serves nothing but the page, its worker
and the report address. (verify.html is the app's own page and reports once; it is left alone.)
"""

import argparse
import http.server
import json
import os
import secrets
import sys
import threading
import time
import urllib.parse

PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>zone ticks</title></head>
<body><p id="z">zone ticks</p>
<script>
(function () {
  var q = new URLSearchParams(location.search), run = q.get("run") || "";
  var base = location.pathname.replace(/[^/]*$/, "");
  var seq = 0;
  function send(zone, off) {
    fetch(base + "t?run=" + encodeURIComponent(run) + "&src=main&seq=" + (seq++) + "&zone=" + encodeURIComponent(zone) +
          "&off=" + off + "&vis=" + document.visibilityState + "&c=" + Date.now(), { cache: "no-store" }).catch(function () {});
  }
  function tick() {
    var zone = Intl.DateTimeFormat().resolvedOptions().timeZone, off = new Date().getTimezoneOffset();
    send(zone, off);
    document.getElementById("z").textContent = run + ": " + zone + " (" + off + ")";
  }
  tick();
  setInterval(tick, 1000);
  try {
    new Worker(base + "w.js?run=" + encodeURIComponent(run));
  } catch (e) {
    fetch(base + "t?run=" + encodeURIComponent(run) + "&src=worker&seq=-1&zone=error&off=0&vis=" +
          encodeURIComponent(String(e).slice(0, 60)), { cache: "no-store" }).catch(function () {});
  }
})();
</script></body></html>
"""

WORKER = """var run = new URLSearchParams(self.location.search).get("run") || "";
var base = self.location.pathname.replace(/[^/]*$/, "");
var seq = 0;
function tick() {
  var zone = Intl.DateTimeFormat().resolvedOptions().timeZone, off = new Date().getTimezoneOffset();
  fetch(base + "t?run=" + encodeURIComponent(run) + "&src=worker&seq=" + (seq++) + "&zone=" + encodeURIComponent(zone) +
        "&off=" + off + "&vis=worker&c=" + Date.now(), { cache: "no-store" }).catch(function () {});
}
tick();
setInterval(tick, 1000);
"""


def client_time(text):
    """The page's Date.now() (milliseconds) as seconds since 1970, or None."""
    try:
        value = float(text) / 1000.0
    except ValueError:
        return None
    return round(value, 3) if 0 < value < 1e11 else None


def serve(state_path, log_path, seconds):
    token = secrets.token_hex(8)
    lock = threading.Lock()
    log = open(log_path, "a", encoding="utf-8")

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):  # nothing on stderr for each request
            pass

        def send(self, status, body=b"", kind="text/plain"):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body:
                self.wfile.write(body)

        def do_GET(self):
            url = urllib.parse.urlsplit(self.path)
            prefix = "/%s/" % token
            if not url.path.startswith(prefix):
                self.send(404)
                return
            rest = url.path[len(prefix):]
            if rest == "":
                self.send(200, PAGE.encode("utf-8"), "text/html; charset=utf-8")
            elif rest == "w.js":
                self.send(200, WORKER.encode("utf-8"), "text/javascript; charset=utf-8")
            elif rest == "t":
                query = urllib.parse.parse_qs(url.query)
                one = lambda key: (query.get(key) or [""])[0][:80]
                entry = {"t": round(time.time(), 3), "run": one("run"), "src": one("src"), "seq": one("seq"),
                         "zone": one("zone"), "off": one("off"), "vis": one("vis"), "c": client_time(one("c"))}
                with lock:
                    log.write(json.dumps(entry, sort_keys=True) + "\n")
                    log.flush()
                self.send(204)
            else:
                self.send(404)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    with open(state_path + ".part", "w", encoding="utf-8") as handle:
        json.dump({"port": server.server_address[1], "token": token}, handle)
    os.replace(state_path + ".part", state_path)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    deadline = time.time() + seconds
    try:
        while time.time() < deadline:
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    server.shutdown()
    log.close()


def url(state_path, run):
    state = json.load(open(state_path, encoding="utf-8"))
    print("http://127.0.0.1:%d/%s/?%s" % (state["port"], state["token"], urllib.parse.urlencode({"run": run})))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    serving = sub.add_parser("serve")
    serving.add_argument("--state", required=True)
    serving.add_argument("--log", required=True)
    serving.add_argument("--seconds", type=float, default=900)
    addressing = sub.add_parser("url")
    addressing.add_argument("state")
    addressing.add_argument("run")
    arguments = parser.parse_args()
    if arguments.command == "serve":
        serve(arguments.state, arguments.log, arguments.seconds)
    else:
        url(arguments.state, arguments.run)
    return 0


if __name__ == "__main__":
    sys.exit(main())
