"""Contract checks for the local stand. No emulator or external services required."""

import hashlib
import http.client
import http.server
import json
import os
from pathlib import Path
import subprocess
from threading import Thread
import unittest

from stand_http import BlobHandler


def render(name, isolated):
    script = Path(__file__).with_name("emulator_stand.sh")
    return subprocess.check_output(
        ["bash", "-c", 'source "$1" && "$2"', "stand", str(script), name],
        env={**os.environ, "STAND_ISOLATED": str(isolated), "STAND_HOST": "stand.example"},
        text=True,
    )


class StandConfigTest(unittest.TestCase):
    def test_isolated_stand_has_only_the_local_http_route(self):
        xray = json.loads(render("xray_config", 1))
        self.assertEqual(xray["outbounds"][0]["protocol"], "blackhole")
        self.assertEqual(xray["routing"]["rules"], [
            {"type": "field", "network": "tcp", "ip": ["203.0.113.10"],
             "port": "80", "outboundTag": "blob"},
        ])
        self.assertEqual(xray["outbounds"][1]["settings"]["redirect"], "127.0.0.1:18090")
        core = json.loads(render("core_config", 1))
        self.assertEqual(core["route"]["rules"], [
            {"network": "tcp", "port": 80, "ip_cidr": ["203.0.113.10/32"],
             "action": "route", "outbound": "direct", "override_address": "127.0.0.1",
             "override_port": 18090},
            {"action": "reject"},
        ])
        self.assertNotIn("stand.example", render("links", 1))

    def test_regular_stand_keeps_its_named_servers_and_direct_route(self):
        self.assertIn("stand.example", render("links", 0))
        self.assertEqual(json.loads(render("xray_config", 0))["outbounds"][0]["protocol"], "freedom")
        self.assertEqual(json.loads(render("core_config", 0))["route"]["final"], "direct")


class StandHTTPTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), BlobHandler)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(thread.join)
        cls.addClassCleanup(server.shutdown)
        cls.address = server.server_address

    def request(self, method, path, status):
        connection = http.client.HTTPConnection(*self.address, timeout=5)
        try:
            connection.request(method, path)
            response = connection.getresponse()
            self.assertEqual(response.status, status)
            return response.read()
        finally:
            connection.close()

    def test_probe_methods_have_no_body(self):
        for method in ("HEAD", "GET"):
            self.assertEqual(self.request(method, "/generate_204", 204), b"")

    def test_fast_and_slow_transfers_match_the_same_digest(self):
        digest = self.request("GET", "/digest?mb=1", 200).decode().strip()
        for path in ("/blob?mb=1", "/slow?mb=1"):
            body = self.request("GET", path, 200)
            self.assertEqual(len(body), 1024 * 1024)
            self.assertEqual(hashlib.sha256(body).hexdigest(), digest)
        self.assertEqual(self.request("GET", "/blob?mb=0", 200), b"")

    def test_bad_sizes_are_rejected(self):
        for size in ("-1", "4097", "bad"):
            self.request("GET", f"/digest?mb={size}", 400)


if __name__ == "__main__":
    unittest.main()
