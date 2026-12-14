"""Exercise a fresh GitHub-hosted runner's native clipboard and a headless peer."""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import platform
import subprocess as sp
import tempfile
import time
from peers import Peer, wait


def copy_sample():
    if platform.system() == "Windows":
        sp.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                "Set-Clipboard -Value 'Cliport native sample' -ErrorAction Stop"], check=True, timeout=15)
    else:
        sp.run(["pbcopy"], input=b"Cliport native sample", check=True, timeout=10)


def received():
    cmd = ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
           "Get-Clipboard -Raw -ErrorAction Stop"] if platform.system() == "Windows" else ["pbpaste"]
    return sp.check_output(cmd, timeout=15).strip() == b"return from headless"


def run(binary, root, stack):
    # This test writes to the system clipboard, so only run on disposable CI machines.
    if (os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted"
            or platform.system() not in ("Windows", "Darwin")):
        raise SystemExit("Run only in a disposable macOS or Windows GitHub-hosted job")
    desktop = Peer(stack, root, binary, "desktop", native=True)
    peer = Peer(stack, root, binary, "headless")
    desktop.pair(peer)
    copy_sample()
    wait(lambda: (peer("read") or {}).get("text", "").strip() == "Cliport native sample")
    assert peer("send", text="return from headless")["delivered"] == 1
    wait(received)
    time.sleep(.9)
    assert desktop("status")["sent"] == 1
    desktop.stop()
    peer.stop()
    print("Native clipboard send, receive and echo suppression passed on", platform.system())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(args.bin, Path(home), scope)
