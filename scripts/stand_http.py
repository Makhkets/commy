"""Loopback HTTP fixture for scripts/emulator_stand.sh."""

import hashlib
import http.server
import sys
import time
import urllib.parse

CHUNK = bytes(range(256)) * 4096  # 1 MiB, the same every time


class BlobHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.serve(head=True)

    def do_GET(self):
        self.serve(head=False)

    def serve(self, head):
        url = urllib.parse.urlsplit(self.path)
        if url.path == "/generate_204":
            self.send_response(204)
            self.end_headers()
            return
        try:
            mb = int(urllib.parse.parse_qs(url.query).get("mb", ["1"])[0])
            if not 0 <= mb <= 4096:
                raise ValueError()
        except ValueError:
            self.send_error(400, "Expected mb between 0 and 4096")
            return
        digest = url.path == "/digest"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain" if digest else "application/octet-stream")
        self.send_header("Content-Length", "65" if digest else str(len(CHUNK) * mb))
        self.end_headers()
        if head:
            return
        try:
            if digest:
                checksum = hashlib.sha256()
                for _ in range(mb):
                    checksum.update(CHUNK)
                self.wfile.write(checksum.hexdigest().encode() + b"\n")
                return
            for _ in range(mb):
                if url.path == "/slow":
                    time.sleep(1)
                self.wfile.write(CHUNK)
        except (BrokenPipeError, ConnectionResetError):
            # Disconnecting mid-transfer is an intentional test case.
            self.close_connection = True


if __name__ == "__main__":
    with http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), BlobHandler) as server:
        server.serve_forever()
