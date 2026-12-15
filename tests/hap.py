"""Run the actual ARM64 library in a HAP against the desktop daemon on Linux.

The QEMU user process uses an ARM64 musl loader. It exercises the Rust ABI and
network stack, without simulating ArkUI, Pasteboard or the OS permission model.
"""
import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import subprocess as sp
import tempfile
from zipfile import ZipFile

from native import terminate, wait
from peers import Peer, environment


class HapCore:
    def __init__(self, stack, root, hap):
        with ZipFile(hap) as archive:
            native = archive.read("libs/arm64-v8a/libcliport_ffi.so")
        (root / "libcliport_ffi.so").write_bytes(native)
        bridge = root / "bridge"
        sp.run(["target/ohos-tools/aarch64/clang", "-Wall", "-Wextra", "-Werror",
                "tests/hap_bridge.c", "-L", root, "-lcliport_ffi", "-o", bridge],
               check=True, timeout=30)
        env = environment()
        env.pop("LD_LIBRARY_PATH", None)
        env["HOME"] = str(root)
        self.child = sp.Popen(
            ["qemu-aarch64", os.environ["CLIPORT_ARM64_LOADER"], "--library-path", root, bridge],
            stdin=sp.PIPE, stdout=sp.PIPE, encoding="utf-8", env=env)
        stack.callback(terminate, self.child)
        self.config = {"name": "ARM64 HAP", "dir": str(root / "mobile"),
                       "platform": "HarmonyOS NEXT", "mdns": False, "receive_files": True}
        state = self("start", config=self.config)
        self.id, self.port = state["id"], state["port"]

    def __call__(self, op, *args, **fields):
        if op == "approve":
            fields["id"], fields["code"] = args
        print(json.dumps({"op": op, **fields}, ensure_ascii=False), file=self.child.stdin, flush=True)
        if not select.select([self.child.stdout], [], [], 30)[0]:
            raise TimeoutError(f"ARM64 request timed out: {op}")
        line = self.child.stdout.readline()
        if not line:
            raise RuntimeError(f"ARM64 process exited during {op}: {self.child.wait(timeout=5)}")
        response = json.loads(line)
        if "error" in response:
            raise RuntimeError(response["error"])
        return response["result"]


def run(root, stack, args):
    mobile = HapCore(stack, root, args.hap)
    desktop = Peer(stack, root, args.bin, "desktop")
    desktop.pair(mobile)
    assert desktop("send", text="你好，鸿蒙 PC 🖥\n第二行")["delivered"] == 1
    assert mobile("read")["text"] == "你好，鸿蒙 PC 🖥\n第二行"
    html = "<strong>来自 ARM64</strong>"
    assert mobile("send_html", text="来自 ARM64", html=html)["delivered"] == 1
    assert desktop("read")["html"] == html
    image = Path("apps/flutter/assets/mark.png").resolve()
    assert desktop("send-image", image)["delivered"] == 1
    encoded = mobile("read_image", revision=mobile("status")["revision"])
    assert b64decode(encoded, validate=True) == image.read_bytes()
    payload = root / "跨架构.bin"
    payload.write_bytes(bytes(range(256)) * 513)
    assert desktop("send-file", payload)["delivered"] == 1
    assert Path(mobile("inbox")[0]["path"]).read_bytes() == payload.read_bytes()
    mobile("pause", paused=True)
    assert desktop("send", text="paused")["delivered"] == 0
    assert not mobile("history")
    mobile("stop")
    state = mobile("start", config=mobile.config)
    assert state["paused"] and state["id"] == mobile.id
    assert state["trusted"][0]["id"] == desktop.id and mobile("read") is None
    mobile("pause", paused=False)
    wait(lambda: mobile("status")["trusted"][0]["online"], seconds=35)
    assert mobile("send", text="重连后发送")["delivered"] == 1
    assert desktop("read")["text"] == "重连后发送"
    mobile("revoke", id=desktop.id)
    assert not mobile("status")["trusted"]
    mobile("stop")
    mobile.child.stdin.close()
    assert mobile.child.wait(timeout=10) == 0
    desktop.stop()
    print("ARM64 Rust core from the HAP passed pairing, text, HTML, PNG, file, pause, restart and revocation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    parser.add_argument("--hap", default="apps/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")
    with tempfile.TemporaryDirectory() as work, ExitStack() as stack:
        run(Path(work), stack, parser.parse_args())
