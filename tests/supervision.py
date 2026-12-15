"""Crash only our temporary supervised worker and verify an intentional stop is final."""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import signal
import subprocess as sp
import tempfile

from native import wait
from peers import Peer


def run(binary, root, stack):
    other = Peer(stack, root, binary, "other")
    watched = Peer(stack, root, binary, "watched", "--supervise")
    watched.pair(other)
    watched("pause")
    worker = watched("status")["pid"]
    assert worker not in {os.getpid(), watched.daemon.pid, other.daemon.pid}
    control = watched.directory / "control"
    before = control.read_bytes()
    try:
        os.kill(worker, signal.SIGTERM if os.name == "nt" else signal.SIGKILL)
        wait(lambda: control.exists() and control.read_bytes() != before)
        status = watched("status")
        assert status["pid"] != worker and status["id"] == watched.id
        assert status["paused"] and status["trusted"][0]["id"] == other.id
        watched("resume")
        wait(lambda: watched("status")["trusted"][0]["online"], seconds=15)
        assert watched("send", text="after restart")["delivered"] == 1
        assert other("read")["text"] == "after restart"
        watched.stop()
        assert not control.exists()
        other.stop()
        print("Recovery preserved identity, pause, trust and reconnection. Explicit stop ended supervision.")
    finally:
        if watched.daemon.poll() is None:
            sp.run([*watched.cmd, "stop"], env=watched.env, timeout=5, capture_output=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(parser.parse_args().bin, Path(home), scope)
