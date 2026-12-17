"""Run the actual ARM64 library in a HAP against the desktop daemon on Linux.

The QEMU user process uses an ARM64 musl loader. It exercises the Rust ABI and
network stack, without simulating ArkUI, Pasteboard or the OS permission model.
"""
import argparse
from base64 import b64decode
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import subprocess as sp
import tempfile
import time
from zipfile import ZipFile

from native import Instance, terminate, wait
from peers import Peer, environment


class HapCore:
    def __init__(self, stack, root, hap, *, mdns=False):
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
                       "platform": "HarmonyOS NEXT", "mdns": mdns, "receive_files": True}
        state = self("start", config=self.config)
        assert state["mdns"] == mdns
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

    def close(self):
        self("stop")
        self.child.stdin.close()
        assert self.child.wait(timeout=10) == 0


def run(root, stack, args):
    mobile = HapCore(stack, root, args.hap)
    desktop = Peer(stack, root, args.bin, "desktop")
    desktop.pair(mobile)
    # Without discovery both sides need a usable route when either port changes.
    assert mobile("status")["trusted"][0]["address"]
    assert desktop("status")["trusted"][0]["address"]
    with ThreadPoolExecutor(max_workers=1) as worker:
        change = worker.submit(mobile, "wait_for_change", revision=None, paused=False, online=1)
        assert desktop("send", text="你好，鸿蒙 PC 🖥\n第二行")["delivered"] == 1
        received = change.result(timeout=8)
        assert received["revision"].startswith(desktop.id + "/") and received["received"] == 1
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
    mobile.close()
    desktop.stop()
    print("ARM64 HAP core passed pairing, event wake-up, text, HTML, PNG, file, pause, restart and revocation")


def wayland(root, stack, args):
    desk = Instance(root, "test-wayland", stack, True, binary=args.bin, mdns=True)
    mobile = HapCore(stack, root, args.hap, mdns=True)
    wait(lambda: any(p["id"] == mobile.id for p in desk.call("status")["discovered"]), 25)
    wait(lambda: any(p["id"] == desk.id for p in mobile("status")["discovered"]), 25)
    mobile("pair", id=desk.id)
    pin = wait(lambda: mobile("status")["pending"])[0]["code"]
    assert pin == wait(lambda: desk.call("status")["pending"])[0]["code"]
    mobile("approve", desk.id, pin)
    assert not desk.call("status")["trusted"]
    desk.call("approve", mobile.id, pin)
    wait(lambda: any(p["online"] for p in mobile("status")["trusted"]))
    wait(lambda: any(p["online"] for p in desk.call("status")["trusted"]))
    assert desk.call("read") is None and mobile("read") is None
    text = "来自 Wayland 的文字。\n第二行 ✓"
    desk.copy(text)
    wait(lambda: (mobile("read") or {}).get("text") == text)
    reply = "来自 ARM64 的文字 🥝"
    assert mobile("send", text=reply)["delivered"] == 1
    wait(lambda: desk.paste() == reply.encode())
    desk.copy("confidential clipboard sample", sensitive=True)
    time.sleep(1)
    assert desk.call("status")["sent"] == 1
    assert mobile("send_html", text="富文本", html="<b>富文本</b>")["delivered"] == 1
    wait(lambda: "富文本".encode() in desk.paste("text/html"))
    desk.copy(Path("apps/flutter/assets/mark.png").read_bytes(), "image/png")
    wait(lambda: mobile("read").get("mime") == "image/png")
    source = root / "sample.bin"
    source.write_bytes(bytes(range(256)) * 4097)
    desk.copy(source.as_uri() + "\r\n", "text/uri-list")
    saved = wait(lambda: mobile("read").get("file"))
    assert Path(saved).read_bytes() == source.read_bytes()
    wait(lambda: desk.call("status")["sent"] == 3)
    assert mobile("status")["sent"] == 2
    mobile("revoke", id=desk.id)
    wait(lambda: not desk.call("status")["trusted"][0]["online"])
    desk.call("stop")
    assert desk.daemon.wait(timeout=8) == 0
    mobile.close()
    print("Wayland and HAP core passed mDNS, clipboard exchange, privacy markers and echo suppression")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    parser.add_argument("--hap", default="apps/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")
    parser.add_argument("--wayland", action="store_true", help="Also use a private Sway display and mDNS")
    args = parser.parse_args()
    for case in ([run, wayland] if args.wayland else [run]):
        with tempfile.TemporaryDirectory() as work, ExitStack() as stack:
            case(Path(work), stack, args)
