"""Two loopback DNS fixtures. No recursive lookups or external destinations."""

import selectors
import socket
import struct
import sys
from contextlib import ExitStack

# The emulator can reach 10.0.2.2 directly. Only the proxy can reach the
# documentation address. Zero TTL makes a repeat probe exercise the resolver.
DIRECT = "10.0.2.2"
REMOTE = "203.0.113.10"
HEADER = struct.Struct("!HHHHHH")
QUESTION = struct.Struct("!HH")


def answer(packet, address):
    """Answer one ordinary DNS question. Ignore malformed or compressed input."""
    if len(packet) < HEADER.size:
        return None
    ident, flags, count, _, _, _ = HEADER.unpack_from(packet)
    if count != 1 or flags & 0xF800:  # Response, or opcode other than QUERY.
        return None
    offset = HEADER.size
    labels = []
    while True:
        if offset >= len(packet) or offset - HEADER.size >= 255:
            return None
        size = packet[offset]
        offset += 1
        if not size:
            break
        if size > 63 or offset + size > len(packet):
            return None
        labels.append(packet[offset:offset + size].lower())
        offset += size
    if offset + QUESTION.size > len(packet):
        return None
    kind, family = QUESTION.unpack_from(packet, offset)
    question = packet[HEADER.size:offset + QUESTION.size]
    # Echo RD and advertise no recursion. Unknown names stop here. Do not
    # export or log any name from a device's unrelated background traffic.
    response = 0x8400 | (flags & 0x0100)
    if labels[-2:] != [b"stand", b"test"] or family != 1:
        return HEADER.pack(ident, response | 3, 1, 0, 0, 0) + question
    if kind != 1:
        return HEADER.pack(ident, response, 1, 0, 0, 0) + question
    record = struct.pack("!HHHIH4s", 0xC00C, 1, 1, 0, 4, socket.inet_aton(address))
    return HEADER.pack(ident, response, 1, 1, 0, 0) + question + record


def serve(direct_port, remote_port):
    with ExitStack() as stack:
        events = stack.enter_context(selectors.DefaultSelector())
        for port, address in ((direct_port, DIRECT), (remote_port, REMOTE)):
            sock = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
            sock.bind(("127.0.0.1", port))
            events.register(sock, selectors.EVENT_READ, address)
        while True:
            for event, _ in events.select():
                sock = event.fileobj
                packet, peer = sock.recvfrom(4096)
                reply = answer(packet, event.data)
                if reply is not None:
                    sock.sendto(reply, peer)


if __name__ == "__main__":
    serve(int(sys.argv[1]), int(sys.argv[2]))
