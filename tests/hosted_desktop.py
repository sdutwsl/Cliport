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


def matches(expected):
    cmd = ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
           "Get-Clipboard -Raw -ErrorAction Stop"] if platform.system() == "Windows" else ["pbpaste"]
    return sp.check_output(cmd, timeout=15).strip() == expected


def run(binary, root, stack):
    # This test writes to the system clipboard, so only run on disposable CI machines.
    if (os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted"
            or platform.system() not in ("Windows", "Darwin")):
        raise SystemExit("Run only in a disposable macOS or Windows GitHub-hosted job")
    peer = Peer(stack, root, binary, "headless")
    desktop = Peer(stack, root, binary, "desktop", native=True)
    desktop.pair(peer)
    assert desktop("read") is None and peer("read") is None
    copy_sample()
    assert matches(b"Cliport native sample"), "The host did not retain the sample text"
    try:
        wait(lambda: (peer("read") or {}).get("text", "").strip() == "Cliport native sample")
    except TimeoutError:
        # Distinguish an adapter failure from transport issues without printing clipboard data.
        print("Desktop sent", desktop("status")["sent"], "peer received", peer("status")["received"])
        raise
    assert peer("send", text="return from headless")["delivered"] == 1
    wait(lambda: matches(b"return from headless"))
    time.sleep(.9)
    assert desktop("status")["sent"] == 1
    desktop.stop()
    peer.stop()

    # The startup selection is private. Explicitly copying that exact text
    # again after pairing must count as a new user action on these platforms.
    copy_sample()
    second = Peer(stack, root, binary, "second", native=True)
    target = Peer(stack, root, binary, "target")
    second.pair(target)
    assert second("read") is None and target("read") is None
    copy_sample()
    wait(lambda: (target("read") or {}).get("text", "").strip() == "Cliport native sample")
    wait(lambda: second("status")["sent"] == 1)
    second.stop()
    target.stop()
    print("Native first copy, startup privacy, receive and echo suppression passed on", platform.system())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(args.bin, Path(home), scope)
