#!/usr/bin/env python3
"""Checks the request rules of ci/beacon.py: path token, Host, Origin, size, and that it only
listens on loopback. Run with: python3 ci/tests/test_beacon.py"""

import http.client
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BEACON = os.path.join(HERE, "..", "beacon.py")


class BeaconTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="zc-beacon-")
        cls.state_file = os.path.join(cls.tmp, "state.json")
        cls.log_file = os.path.join(cls.tmp, "log.jsonl")
        cls.process = subprocess.Popen(
            [sys.executable, BEACON, "--state-file", cls.state_file, "--log", cls.log_file, "--stun"])
        deadline = time.time() + 10
        while not os.path.exists(cls.state_file) and time.time() < deadline:
            time.sleep(0.05)
        with open(cls.state_file, encoding="utf-8") as handle:
            cls.state = json.load(handle)

    @classmethod
    def tearDownClass(cls):
        cls.process.terminate()
        cls.process.wait(timeout=10)
        shutil.rmtree(cls.tmp, ignore_errors=True)

    # -- helpers ---------------------------------------------------------------------------

    def request(self, method, path, port=None, host=None, headers=None, body=None):
        port = port or self.state["port"]
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        all_headers = {"Host": host or "127.0.0.1:%d" % port}
        all_headers.update(headers or {})
        connection.putrequest(method, path, skip_host=True)
        for name, value in all_headers.items():
            connection.putheader(name, value)
        if body is not None:
            connection.putheader("Content-Length", str(len(body)))
        connection.endheaders()
        if body is not None:
            connection.send(body)
        response = connection.getresponse()
        data = response.read()
        connection.close()
        return response, data

    def log(self):
        with open(self.log_file, encoding="utf-8") as handle:
            return [json.loads(line) for line in handle if line.strip()]

    @property
    def base(self):
        return "/%s/" % self.state["token"]

    @property
    def origin(self):
        return "http://127.0.0.1:%d" % self.state["port"]

    # -- tests -----------------------------------------------------------------------------

    def test_token_is_128_bits(self):
        self.assertEqual(len(self.state["token"]), 32)
        int(self.state["token"], 16)

    def test_page_is_served_with_strict_headers(self):
        response, data = self.request("GET", self.base + "?lm=1782907200&run=x")
        self.assertEqual(response.status, 200)
        self.assertIn(b"ZoneCloak", data)
        self.assertEqual(response.getheader("Cache-Control"), "no-store")
        self.assertEqual(response.getheader("Referrer-Policy"), "no-referrer")
        self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
        self.assertIn("default-src 'self'", response.getheader("Content-Security-Policy"))
        self.assertEqual(response.getheader("Last-Modified"), "Wed, 01 Jul 2026 12:00:00 GMT")

    def test_wrong_token_is_rejected(self):
        response, _ = self.request("GET", "/" + "0" * 32 + "/")
        self.assertEqual(response.status, 404)

    def test_wrong_host_is_rejected(self):
        # A page on another site that resolves its own name to 127.0.0.1 sends its own Host.
        response, _ = self.request("GET", self.base, host="attacker.example:%d" % self.state["port"])
        self.assertEqual(response.status, 403)

    def test_result_needs_the_page_origin(self):
        body = json.dumps({"main": {"zone": "Asia/Tokyo"}}).encode()
        response, _ = self.request("POST", self.base + "result", body=body)
        self.assertEqual(response.status, 403)
        response, _ = self.request("POST", self.base + "result", headers={"Origin": "http://evil.example"}, body=body)
        self.assertEqual(response.status, 403)
        response, _ = self.request("POST", self.base + "result?run=ok", headers={"Origin": self.origin}, body=body)
        self.assertEqual(response.status, 204)
        self.assertTrue(any(e["kind"] == "result" and e.get("run") == "ok" for e in self.log()))

    def test_oversized_and_malformed_results_are_rejected(self):
        big = json.dumps({"pad": "x" * 5000}).encode()
        response, _ = self.request("POST", self.base + "result", headers={"Origin": self.origin}, body=big)
        self.assertEqual(response.status, 413)
        response, _ = self.request("POST", self.base + "result", headers={"Origin": self.origin}, body=b"not json")
        self.assertEqual(response.status, 400)
        response, _ = self.request("POST", self.base + "result", headers={"Origin": self.origin}, body=b"[1,2]")
        self.assertEqual(response.status, 400)

    def test_beacons_are_logged(self):
        response, _ = self.request("GET", self.base + "t/hello?run=r1")
        self.assertEqual(response.status, 204)
        self.assertTrue(any(e["kind"] == "beacon" and e["name"] == "hello" and e["run"] == "r1" for e in self.log()))

    def test_unknown_paths_and_methods(self):
        response, _ = self.request("GET", self.base + "nope")
        self.assertEqual(response.status, 404)
        response, _ = self.request("POST", self.base + "t/x", headers={"Origin": self.origin}, body=b"{}")
        self.assertEqual(response.status, 404)

    def test_frame_server_checks_host_and_serves_only_the_frame(self):
        alt = self.state["altPort"]
        frame_base = "/%s/" % self.state["frameToken"]
        response, data = self.request("GET", frame_base + "frame.html", port=alt, host="localhost:%d" % alt)
        self.assertEqual(response.status, 200)
        self.assertIn(b"zcFrame", data)
        response, _ = self.request("GET", frame_base + "frame.html", port=alt, host="127.0.0.1:%d" % alt)
        self.assertEqual(response.status, 403)
        response, _ = self.request("GET", frame_base, port=alt, host="localhost:%d" % alt)
        self.assertEqual(response.status, 404)

    def test_frame_has_a_token_of_its_own(self):
        # The frame is fetched from the name "localhost": the page's token must not go there.
        alt = self.state["altPort"]
        self.assertNotEqual(self.state["frameToken"], self.state["token"])
        response, _ = self.request("GET", self.base + "frame.html", port=alt, host="localhost:%d" % alt)
        self.assertEqual(response.status, 404)
        response, _ = self.request("GET", "/%s/" % self.state["frameToken"])
        self.assertEqual(response.status, 404)

    def test_listens_on_loopback_only(self):
        # Find a non-loopback address of this machine, if it has one, and make sure the port is closed there.
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            probe.connect(("192.0.2.1", 9))  # no packet is sent; this only picks the outgoing interface
            address = probe.getsockname()[0]
        except OSError:
            address = None
        finally:
            probe.close()
        if not address or address.startswith("127."):
            self.skipTest("no non-loopback address on this machine")
        with self.assertRaises(OSError):
            socket.create_connection((address, self.state["port"]), timeout=2).close()

    def test_stun_binding_request_is_logged_and_answered(self):
        transaction = os.urandom(12)
        request = struct.pack("!HHI", 0x0001, 0, 0x2112A442) + transaction
        client = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        client.settimeout(3)
        client.sendto(request, (self.state["stunHost"], self.state["stunPort"]))
        data, _ = client.recvfrom(2048)
        local_port = client.getsockname()[1]
        client.close()
        msg_type, length, magic = struct.unpack("!HHI", data[:8])
        self.assertEqual(msg_type, 0x0101)
        self.assertEqual(magic, 0x2112A442)
        self.assertEqual(data[8:20], transaction)
        attr_type, attr_len, _, family, xport, xaddr = struct.unpack("!HHBBHI", data[20:20 + 12])
        self.assertEqual((attr_type, attr_len, family), (0x0020, 8, 1))
        self.assertEqual(xport ^ (0x2112A442 >> 16), local_port)
        self.assertEqual(socket.inet_ntoa(struct.pack("!I", xaddr ^ 0x2112A442)), "127.0.0.1")
        time.sleep(0.1)
        self.assertTrue(any(e["kind"] == "stun" for e in self.log()))

    def test_garbage_udp_is_ignored(self):
        client = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        client.settimeout(0.7)
        client.sendto(b"hello", (self.state["stunHost"], self.state["stunPort"]))
        with self.assertRaises(socket.timeout):
            client.recvfrom(2048)
        client.close()


if __name__ == "__main__":
    unittest.main(verbosity=1)
