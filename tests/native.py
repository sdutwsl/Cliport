"""Exercise real native clipboards on isolated X11 and/or Wayland displays."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile
import time


def wait(predicate, seconds=14):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if value := predicate():
            return value
        time.sleep(0.12)
    raise TimeoutError(str(predicate))


def terminate(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(timeout=3)
        except sp.TimeoutExpired:
            child.kill()
            child.wait()


def start_wayland(env, stack, resolution="800x600"):
    """Start a private compositor and return its IPC path for this test only."""
    runtime = Path(env["XDG_RUNTIME_DIR"])
    config = runtime / "sway.conf"
    config.write_text(f"xwayland disable\noutput * resolution {resolution}\n")
    env.update(XDG_SESSION_TYPE="wayland", WLR_BACKENDS="headless", WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1")
    compositor = sp.Popen(["sway", "-c", str(config)], env=env)
    stack.callback(terminate, compositor)
    socket = wait(lambda: next((p for p in runtime.glob("wayland-*") if p.is_socket()), None))
    env["WAYLAND_DISPLAY"] = socket.name
    # The display socket can appear seconds before wlroots exposes a seat.
    ipc = wait(lambda: next((p for p in runtime.glob("sway-ipc.*.sock") if p.is_socket()), None))

    def seat_ready():
        if compositor.poll() is not None:
            raise RuntimeError(f"Sway exited during startup ({compositor.returncode})")
        # swaymsg has its own short IPC timeout. On a cold runner Sway
        # can still be initializing even after both sockets exist.
        try:
            result = sp.run(["swaymsg", "-s", str(ipc), "-r", "-t", "get_seats"],
                            env=env, capture_output=True, timeout=6)
        except sp.TimeoutExpired:
            return False
        return result.returncode == 0 and bool(json.loads(result.stdout))

    wait(seat_ready, seconds=25)
    return ipc


class PrivateClipboard:
    def __init__(self, env, stack, wayland):
        self.env = env
        self.stack = stack
        self.wayland = wayland

    def spawn(self, argv, **kwargs):
        proc = sp.Popen(argv, env=self.env, **kwargs)
        self.stack.callback(terminate, proc)
        return proc

    def copy(self, text, mime="text/plain", sensitive=False):
        cmd = ["wl-copy", "--foreground", "--type", mime] if self.wayland else [
            "xclip", "-selection", "clipboard", "-quiet", "-in", "-target", "UTF8_STRING" if mime == "text/plain" else mime]
        if sensitive:
            assert self.wayland
            cmd.append("--sensitive")
        proc = self.spawn(cmd, stdin=sp.PIPE, stderr=sp.DEVNULL)
        proc.stdin.write(text.encode() if isinstance(text, str) else text)
        proc.stdin.close()
        time.sleep(0.15)

    def paste(self, mime="text/plain"):
        cmd = ["wl-paste", "-n", "--type", mime] if self.wayland else [
            "xclip", "-selection", "clipboard", "-out", "-target", "UTF8_STRING" if mime == "text/plain" else mime]
        return sp.run(cmd, env=self.env, capture_output=True, timeout=6).stdout


class Instance(PrivateClipboard):
    def __init__(self, root, name, stack, wayland, *, binary, mdns):
        self.dir = root / name
        runtime = root / (name + "-runtime")
        runtime.mkdir(mode=0o700)
        env = {k: v for k, v in os.environ.items() if k not in
               ("WAYLAND_DISPLAY", "WAYLAND_SOCKET", "DISPLAY", "SWAYSOCK", "I3SOCK",
                "DBUS_SESSION_BUS_ADDRESS", "XAUTHORITY", "CLIPORT_RELAY")}
        super().__init__(env, stack, wayland)
        self.env.update(XDG_RUNTIME_DIR=str(runtime))
        if wayland:
            start_wayland(self.env, stack)
        else:
            child = self.spawn(["Xvfb", "-displayfd", "1", "-screen", "0", "800x600x24", "-nolisten", "tcp"], stdout=sp.PIPE)
            number = child.stdout.readline().decode().strip()
            assert number.isdigit()
            self.env["DISPLAY"] = ":" + number
        self.copy("private at startup")
        wait(lambda: self.paste() == b"private at startup")
        self.cmd = [binary, "--data-dir", str(self.dir)]
        self.daemon = self.spawn([*self.cmd, "daemon", "--name", name, "--receive-files", "--share-files",
                                  *([] if mdns else ["--no-mdns"])])
        wait(lambda: (self.dir / "control").exists())
        self.id = self.call("status")["id"]

    def call(self, *args):
        assert self.daemon.poll() is None
        return json.loads(sp.check_output([*self.cmd, *args], env=self.env, timeout=15))


def run(root, stack, options):
    a = Instance(root, "test-a", stack, False, binary=options.bin, mdns=options.mdns)
    b = Instance(root, "test-b", stack, options.wayland, binary=options.bin, mdns=options.mdns)
    if options.mdns:
        wait(lambda: any(d["id"] == b.id for d in a.call("status")["discovered"]))
        a.call("pair", b.id)
    else:
        a.call("pair", b.id, "--address", "127.0.0.1:" + str(b.call("status")["port"]))
    left = wait(lambda: a.call("status")["pending"])[0]
    right = wait(lambda: b.call("status")["pending"])[0]
    assert left["code"] == right["code"]
    a.call("approve", b.id, left["code"])
    b.call("approve", a.id, right["code"])
    wait(lambda: any(p["online"] for p in a.call("status")["trusted"]))
    assert a.call("read") is None and b.call("read") is None
    a.copy("Cliport 你好")
    try:
        wait(lambda: b.paste() == "Cliport 你好".encode())
    except TimeoutError:
        for client in (a, b):
            state = client.call("status")
            print({k: state.get(k) for k in ("sent", "received", "warning", "paused")},
                  "clipboard size", len(client.paste()), flush=True)
        raise
    b.copy("two-way")
    wait(lambda: a.paste() == b"two-way")
    time.sleep(1.2)
    assert a.call("status")["sent"] == b.call("status")["sent"] == 1
    b.call("pause")
    b.copy("private during pause")
    wait(lambda: b.paste() == b"private during pause")
    b.call("resume")
    time.sleep(1.2)
    assert a.paste() == b"two-way"
    assert b.call("status")["sent"] == 1
    if b.wayland:
        b.copy("ordinary words with a confidential clipboard marker", sensitive=True)
        time.sleep(1)
        assert a.paste() == b"two-way"
        assert b.call("status")["sent"] == 1
    guarded = b.paste()
    a.copy("123456")
    time.sleep(1)
    assert b.paste() == guarded
    png = Path("apps/flutter/assets/mark.png").read_bytes()
    # Alternate formats and owners. A receiving desktop must never publish
    # its own inbox path as another file transfer.
    rounds = 3
    for i in range(rounds):
        html = f"<b>hello {i}</b>"
        a.copy(html, "text/html")
        wait(lambda: html.encode() in b.paste("text/html"))
        b.copy(png, "image/png")
        wait(lambda: a.paste("image/png").startswith(b"\x89PNG"))
        sample = root / f"example-{i}.txt"
        sample.write_text(f"stream a copied file {i}")
        a.copy(sample.as_uri() + "\r\n", "text/uri-list")
        saved = wait(lambda: b.call("read").get("file"))
        assert Path(saved).read_bytes() == sample.read_bytes()
        wait(lambda: sample.name.encode() in b.paste("text/uri-list"))
    time.sleep(1.2)
    expected = (1 + 2 * rounds, 1 + rounds)
    for peer, counts in [(a, expected), (b, expected[::-1])]:
        state = peer.call("status")
        observed = state["sent"], state["received"]
        assert observed == counts, (peer.dir.name, observed, counts)
    assert not a.call("inbox")
    a.call("revoke", b.id)
    a.call("stop")
    b.call("stop")
    assert a.daemon.wait(timeout=8) == b.daemon.wait(timeout=8) == 0
    print("Native clipboard, filtering and loop prevention passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    parser.add_argument("--mdns", action="store_true")
    parser.add_argument("--wayland", action="store_true")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory, ExitStack() as scope:
        run(Path(directory), scope, options)
