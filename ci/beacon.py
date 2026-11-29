#!/usr/bin/env python3
"""Loopback beacon server for the verify page.

A stand-in for the app's own verify server, used in CI and for local tests. It serves
Resources/verify.html under a random path token, records beacons and results as JSON lines,
serves a cross-origin frame on a second port, and can log STUN binding requests.

It listens on the loopback interface only and makes no outbound request of any kind.
See ci/README.md for the interface.
"""

import argparse
import email.utils
import json
import os
import secrets
import signal
import socket
import socketserver
import struct
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

MAX_RESULT_BYTES = 4096
STUN_MAGIC = 0x2112A442

# The scripts are fixed strings so that the app's own server can serve byte-identical copies.
WORKER_JS = (
    "function z(){return{zone:Intl.DateTimeFormat().resolvedOptions().timeZone,"
    "offsetMinutes:new Date().getTimezoneOffset()}}\n"
    "if(typeof onconnect!=='undefined'&&typeof SharedWorkerGlobalScope!=='undefined'){"
    "onconnect=function(e){e.ports[0].postMessage(z())}}else{postMessage(z())}\n"
)
SERVICE_WORKER_JS = (
    "self.addEventListener('install',function(e){self.skipWaiting()});\n"
    "self.addEventListener('activate',function(e){e.waitUntil(self.clients.claim())});\n"
    "self.addEventListener('message',function(e){if(e.ports&&e.ports[0]){e.ports[0].postMessage({"
    "zone:Intl.DateTimeFormat().resolvedOptions().timeZone,offsetMinutes:new Date().getTimezoneOffset()})}});\n"
)
FRAME_HTML = (
    "<!doctype html><meta charset=utf-8><script>"
    "parent.postMessage({zcFrame:true,zone:Intl.DateTimeFormat().resolvedOptions().timeZone,"
    "offsetMinutes:new Date().getTimezoneOffset()},'*');</script>"
)


class Log:
    """Appends one JSON object per line; safe to call from several threads."""

    def __init__(self, path):
        self._path = path
        self._lock = threading.Lock()

    def write(self, kind, **fields):
        entry = {"t": round(time.time(), 3), "kind": kind}
        entry.update(fields)
        line = json.dumps(entry, ensure_ascii=False, sort_keys=True)
        with self._lock:
            with open(self._path, "a", encoding="utf-8") as handle:
                handle.write(line + "\n")


class Shared:
    def __init__(self, token, log, page_path):
        self.token = token
        # The frame's port has a token of its own: the frame is fetched from a name, and the
        # token that delivers the result does not go to a name.
        self.frame_token = secrets.token_hex(16)
        self.log = log
        self.page_path = page_path
        self.port = 0
        self.alt_port = 0


def make_handler(shared, role):
    """role is "main" (the page, beacons, results) or "alt" (the cross-origin frame)."""

    class Handler(BaseHTTPRequestHandler):
        server_version = "zc-beacon"
        sys_version = ""

        def log_message(self, fmt, *args):  # keep stderr quiet; everything goes to the JSON log
            return

        # -- helpers -------------------------------------------------------------------------

        def _reject(self, status, reason):
            shared.log.write("rejected", role=role, method=self.command, path=self.path, reason=reason)
            self.send_response(status)
            self.send_header("Content-Length", "0")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()

        def _expected_host(self):
            if role == "main":
                return "127.0.0.1:%d" % shared.port
            return "localhost:%d" % shared.alt_port

        def _route(self):
            """Returns the path below /<token>/ and the query, or None when the request is not ours."""
            if self.headers.get("Host", "") != self._expected_host():
                self._reject(403, "host")
                return None
            parts = urlsplit(self.path)
            prefix = "/" + (shared.token if role == "main" else shared.frame_token) + "/"
            if not parts.path.startswith(prefix):
                self._reject(404, "token")
                return None
            return parts.path[len(prefix):], parse_qs(parts.query)

        def _send(self, body, content_type, extra=None):
            data = body if isinstance(body, bytes) else body.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Content-Type-Options", "nosniff")
            for name, value in (extra or {}).items():
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(data)

        # -- methods -------------------------------------------------------------------------

        def do_GET(self):
            routed = self._route()
            if routed is None:
                return
            rest, query = routed
            if role == "alt":
                if rest == "frame.html":
                    self._send(FRAME_HTML, "text/html; charset=utf-8")
                else:
                    self._reject(404, "path")
                return

            if rest == "":
                try:
                    with open(shared.page_path, "rb") as handle:
                        page = handle.read()
                except OSError as error:
                    self._reject(500, "page: %s" % error)
                    return
                # The page derives the engine's own zone offset from document.lastModified, so the
                # caller chooses the instant (normally "now") and passes it as ?lm=<epoch seconds>.
                headers = {
                    "Content-Security-Policy": (
                        "default-src 'self'; script-src 'self' 'unsafe-inline' blob:; "
                        "worker-src 'self' blob:; style-src 'unsafe-inline'; "
                        "frame-src http://localhost:%d; connect-src 'self'" % shared.alt_port
                    ),
                }
                try:
                    instant = int(query.get("lm", [""])[0])
                    headers["Last-Modified"] = email.utils.formatdate(instant, usegmt=True)
                except ValueError:
                    pass
                shared.log.write("page", run=query.get("run", [""])[0])
                self._send(page, "text/html; charset=utf-8", headers)
            elif rest == "w.js":
                self._send(WORKER_JS, "text/javascript; charset=utf-8")
            elif rest == "sw.js":
                self._send(SERVICE_WORKER_JS, "text/javascript; charset=utf-8")
            elif rest.startswith("t/"):
                shared.log.write("beacon", name=rest[2:][:120], run=query.get("run", [""])[0][:120])
                self.send_response(204)
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
            else:
                self._reject(404, "path")

        def do_POST(self):
            routed = self._route()
            if routed is None:
                return
            rest, query = routed
            if role != "main" or rest != "result":
                self._reject(404, "path")
                return
            if self.headers.get("Origin", "") != "http://127.0.0.1:%d" % shared.port:
                self._reject(403, "origin")
                return
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                self._reject(411, "length")
                return
            if length <= 0 or length > MAX_RESULT_BYTES:
                self._reject(413, "size")
                return
            raw = self.rfile.read(length)
            try:
                result = json.loads(raw.decode("utf-8"))
                if not isinstance(result, dict):
                    raise ValueError("not an object")
            except (ValueError, UnicodeDecodeError) as error:
                self._reject(400, "json: %s" % error)
                return
            shared.log.write("result", run=query.get("run", [""])[0][:120], result=result)
            self.send_response(204)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Clear-Site-Data", '"storage"')
            self.end_headers()

    return Handler


def stun_loop(sock, log, stop):
    """Logs STUN binding requests and answers with the source address it saw (RFC 5389)."""
    sock.settimeout(0.5)
    while not stop.is_set():
        try:
            data, addr = sock.recvfrom(2048)
        except socket.timeout:
            continue
        except OSError:
            return
        if len(data) < 20:
            continue
        msg_type, _length, magic = struct.unpack("!HHI", data[:8])
        if magic != STUN_MAGIC or msg_type != 0x0001:
            continue
        log.write("stun", source=[addr[0], addr[1]])
        transaction = data[8:20]
        port = addr[1] ^ (STUN_MAGIC >> 16)
        try:
            raw_ip = struct.unpack("!I", socket.inet_aton(addr[0]))[0]
        except OSError:
            continue
        attribute = struct.pack("!HHBBHI", 0x0020, 8, 0, 0x01, port, raw_ip ^ STUN_MAGIC)
        header = struct.pack("!HHI", 0x0101, len(attribute), STUN_MAGIC) + transaction
        try:
            sock.sendto(header + attribute, addr)
        except OSError:
            pass


class LoopbackServer(ThreadingHTTPServer):
    """A ThreadingHTTPServer that does not ask for the name of its own address. The standard
    class looks up the fully qualified name of the address it binds to, a reverse DNS query
    that took more than twenty seconds on a hosted Mac whose resolver was slow, twice in a row.
    Nothing here uses that name."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name = self.server_address[0]
        self.server_port = self.server_address[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--state-file", required=True, help="where to write port numbers and the token")
    parser.add_argument("--log", required=True, help="JSON lines log file")
    parser.add_argument("--page", default=None, help="path of verify.html (default: Resources/verify.html next to ci/)")
    parser.add_argument("--stun", action="store_true", help="also log STUN binding requests on a loopback UDP port")
    parser.add_argument("--stun-host", default="127.0.0.1", help="address for the STUN listener (default 127.0.0.1)")
    args = parser.parse_args()

    here = os.path.dirname(os.path.abspath(__file__))
    page = args.page or os.path.join(here, "..", "Resources", "verify.html")
    log = Log(args.log)
    shared = Shared(secrets.token_hex(16), log, page)

    main_server = LoopbackServer(("127.0.0.1", 0), make_handler(shared, "main"))
    alt_server = LoopbackServer(("127.0.0.1", 0), make_handler(shared, "alt"))
    shared.port = main_server.server_address[1]
    shared.alt_port = alt_server.server_address[1]

    stop = threading.Event()
    stun_port = None
    stun_socket = None
    if args.stun:
        stun_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        stun_socket.bind((args.stun_host, 0))
        stun_port = stun_socket.getsockname()[1]
        threading.Thread(target=stun_loop, args=(stun_socket, log, stop), daemon=True).start()

    state = {"port": shared.port, "altPort": shared.alt_port, "token": shared.token, "frameToken": shared.frame_token,
             "stunHost": args.stun_host if args.stun else None, "stunPort": stun_port, "pid": os.getpid()}
    temporary = args.state_file + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(state, handle)
    os.replace(temporary, args.state_file)
    log.write("started", port=shared.port, altPort=shared.alt_port, stunPort=stun_port)

    def shutdown(_signum, _frame):
        stop.set()
        threading.Thread(target=main_server.shutdown, daemon=True).start()
        threading.Thread(target=alt_server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)

    threading.Thread(target=alt_server.serve_forever, daemon=True).start()
    try:
        main_server.serve_forever()
    finally:
        stop.set()
        main_server.server_close()
        alt_server.server_close()
        if stun_socket is not None:
            stun_socket.close()
        log.write("stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
