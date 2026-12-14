"""Check discovery, pairing by ID and reconnecting after both ports change."""
from contextlib import ExitStack
from pathlib import Path
import argparse
import socket
import tempfile
from peers import Peer, wait


def run(root, stack, binary):
    def start(name):
        return Peer(stack, root, binary, name, discover=True)

    a, b = start("test-discovery-one"), start("test-discovery-two")
    for local, remote in [(a, b), (b, a)]:
        wait(lambda: any(p["id"] == remote.id and p["addresses"] for p in local("status")["discovered"]))
    a.pair(b, by_key=True)
    assert a("send", text="before restart")["delivered"] == 1
    assert b("read")["text"] == "before restart"
    a.stop()
    b.stop()
    # Keep both old ephemeral IPv4 ports unavailable for these two test instances.
    for port in [a.port, b.port]:
        blocker = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
        blocker.bind(("127.0.0.1", port))
    c, d = start("test-discovery-one"), start("test-discovery-two")
    assert a.id == c.id and b.id == d.id
    assert a.port != c.port and b.port != d.port
    for peer in [c, d]:
        wait(lambda: any(p["online"] for p in peer("status")["trusted"]), seconds=36)
        assert peer("read") is None and not peer("status")["pending"]
    assert d("send", text="after restart")["delivered"] == 1
    assert c("read")["text"] == "after restart"
    c.stop()
    d.stop()
    print("Both mDNS peers rediscovered each other on new ports without replay")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as home, ExitStack() as stack:
        run(Path(home), stack, args.bin)
