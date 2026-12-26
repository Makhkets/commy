"""Contract checks for the local stand. No emulator or external services required."""

import base64
import hashlib
import http.client
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
from threading import Thread
import unittest

from stand_dns import DIRECT, HEADER, QUESTION, REMOTE, answer
from stand_http import BlobHandler


def render(name, isolated):
    script = Path(__file__).with_name("emulator_stand.sh")
    return subprocess.check_output(
        ["bash", "-c", 'source "$1" && "$2"', "stand", str(script), name],
        env={**os.environ, "STAND_ISOLATED": str(isolated), "STAND_HOST": "stand.example"},
        text=True,
    )


class StandConfigTest(unittest.TestCase):
    def test_isolated_stand_allows_only_the_local_http_and_dns_routes(self):
        xray = json.loads(render("xray_config", 1))
        self.assertEqual(xray["outbounds"][0]["protocol"], "blackhole")
        self.assertEqual(xray["routing"]["rules"], [
            {"type": "field", "network": "tcp", "ip": ["203.0.113.10"],
             "port": "80", "outboundTag": "blob"},
            {"type": "field", "network": "udp", "ip": ["203.0.113.53"],
             "port": "53", "outboundTag": "resolver"},
        ])
        self.assertEqual(xray["outbounds"][1]["settings"]["redirect"], "127.0.0.1:18090")
        self.assertEqual(xray["outbounds"][2]["settings"]["redirect"], "127.0.0.1:18554")
        core = json.loads(render("core_config", 1))
        self.assertEqual(core["route"]["rules"], [
            {"network": "tcp", "port": 80, "ip_cidr": ["203.0.113.10/32"],
             "action": "route", "outbound": "direct", "override_address": "127.0.0.1",
             "override_port": 18090},
            {"network": "udp", "port": 53, "ip_cidr": ["203.0.113.53/32"],
             "action": "route", "outbound": "direct", "override_address": "127.0.0.1",
             "override_port": 18554},
            {"action": "reject"},
        ])
        self.assertNotIn("stand.example", render("links", 1))

    def decode_profile(self, name):
        link = render(name, 1).strip()
        self.assertRegex(link, r"^commy://routing/[a-zA-Z0-9_-]+$")
        payload = link.rsplit("/", 1)[-1]
        return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))

    def test_split_profile_has_only_local_rules_and_keeps_their_priority(self):
        profile = self.decode_profile("profile")
        self.assertEqual(profile, {
            "v": 1, "name": "Split DNS", "mode": "rules", "lan": True, "ads": False,
            "rules": [
                ["domain:proxy.stand.test", "proxy"],
                ["domain:allowed.deny.stand.test", "proxy"],
                ["domain_suffix:deny.stand.test", "block"],
                ["domain_suffix:stand.test", "direct"],
            ],
        })

    def test_list_profile_tests_both_sides_of_a_mixed_geoip_rule(self):
        self.assertEqual(self.decode_profile("profile_lists"), {
            "v": 1, "name": "Stand lists", "mode": "rules", "lan": False, "ads": True,
            "rules": [
                ["geosite:ru", "block"],
                ["geoip:ru,private", "block"],
                ["ip_cidr:10.0.2.2/32", "direct"],
            ],
        })

    def test_regular_stand_keeps_its_named_servers_and_direct_route(self):
        self.assertIn("stand.example", render("links", 0))
        self.assertEqual(json.loads(render("xray_config", 0))["outbounds"][0]["protocol"], "freedom")
        self.assertEqual(json.loads(render("core_config", 0))["route"]["final"], "direct")


class StandDNSTest(unittest.TestCase):
    @staticmethod
    def question(labels=(b"site", b"stand", b"test"), kind=1):
        wire = b"".join(bytes([len(label)]) + label for label in labels)
        return HEADER.pack(7, 0x0100, 1, 0, 0, 0) + wire + b"\0" + QUESTION.pack(kind, 1)

    def test_only_the_two_fixture_answers_are_returned(self):
        for address in (DIRECT, REMOTE):
            query = self.question((b"Mixed", b"StaND", b"TEST"))
            reply = answer(query, address)
            self.assertEqual(HEADER.unpack_from(reply), (7, 0x8500, 1, 1, 0, 0))
            self.assertEqual(reply[HEADER.size:len(query)], query[HEADER.size:])
            self.assertEqual(socket.inet_ntoa(reply[-4:]), address)
            self.assertEqual(reply[-10:-6], bytes(4))  # Zero TTL.

    def test_no_recursion_or_forwarding_for_unrelated_names(self):
        query = self.question((b"notstand", b"test"))
        reply = answer(query, REMOTE)
        self.assertEqual(HEADER.unpack_from(reply), (7, 0x8503, 1, 0, 0, 0))
        self.assertEqual(len(reply), len(query))
        ipv6 = answer(self.question(kind=28), DIRECT)
        self.assertEqual(HEADER.unpack_from(ipv6), (7, 0x8500, 1, 0, 0, 0))

    def test_ignores_truncated_compressed_and_multi_question_packets(self):
        query = self.question()
        for malformed in (query[:8], query[:-1], query[:12] + b"\xc0\x0c" + query[-4:],
                          query[:4] + b"\0\2" + query[6:], self.question((b"x" * 64,)),
                          self.question((b"x" * 63,) * 4)):
            self.assertIsNone(answer(malformed, REMOTE))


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
