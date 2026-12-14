"""Exercise two copies of a packaged desktop daemon without a desktop session."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile

from native import terminate, wait


def environment():
    return {k: v for k, v in os.environ.items() if not k.startswith("CLIPORT_")}


class Peer:
    def __init__(self, stack, root, binary, name, *options, discover=False, native=False):
        self.directory = root / name
        self.cmd = (binary, "--data-dir", str(self.directory))
        self.env = environment()
        flags = ([] if native else ["--headless"]) + ([] if discover else ["--no-mdns"])
        self.daemon = sp.Popen([*self.cmd, "daemon", *flags, "--name", name, *options], env=self.env)
        stack.callback(terminate, self.daemon)
        wait(lambda: (self.directory / "control").exists())
        state = self("status")
        assert state["mdns"] == discover and not state["history"] and state["headless"] != native
        self.id, self.port = state["id"], state["port"]

    def __call__(self, *args, text=None):
        assert self.daemon.poll() is None
        # Rust writes UTF-8 to a redirected Windows pipe irrespective of the local code page.
        return json.loads(sp.check_output([*self.cmd, *args], timeout=20, input=text,
                                          env=self.env, encoding="utf-8"))

    def pair(self, other, *, by_key=False):
        address = [] if by_key else ["--address", f"127.0.0.1:{other.port}"]
        self("pair", other.id, *address)
        def pending():
            state = self("status")
            if state["warning"]:
                raise RuntimeError(state["warning"])
            return state["pending"]
        pin = wait(pending)[0]["code"]
        assert pin == wait(lambda: other("status")["pending"])[0]["code"]
        self("approve", other.id, pin)
        other("approve", self.id, pin)
        for peer in (self, other):
            wait(lambda: any(p["online"] for p in peer("status")["trusted"]))

    def stop(self):
        self("stop")
        assert self.daemon.wait(timeout=10) == 0


def run(binary, root, stack):
    a = Peer(stack, root, binary, "one")
    b = Peer(stack, root, binary, "two", "--receive-files")
    a.pair(b)
    for sender, receiver, message in ((a, b, "前往桌面 🖥"), (b, a, "back to the other peer")):
        assert sender("send", text=message)["delivered"] == 1
        assert receiver("read")["text"] == message
    source = root / "中文 文件.bin"
    source.write_bytes(bytes(range(256)) * 257)
    assert b("send-file", source)["delivered"] == 0
    assert not a("inbox")
    assert a("send-file", source)["delivered"] == 1
    receipt = b("inbox")[0]
    assert receipt["name"] == source.name and Path(receipt["path"]).read_bytes() == source.read_bytes()
    b("pause")
    assert a("send", text="not delivered")["delivered"] == 0
    b("resume")
    assert not a("history") and not b("history")
    a("revoke", b.id)
    assert not a("status")["trusted"]
    a.stop()
    b.stop()
    print("Packaged daemon pairing, UTF-8 text, file opt-in, pause and revocation passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(parser.parse_args().bin, Path(home), scope)
