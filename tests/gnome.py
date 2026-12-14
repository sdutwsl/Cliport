"""Run GJS and real QUIC peers, without enabling an extension in the user's shell."""
from contextlib import ExitStack
import argparse
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile
from native import wait, terminate


def run(binary, root, stack):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLIPORT_")}

    def call(path, *cmd):
        return json.loads(sp.check_output([binary, "--data-dir", path, *cmd], env=env, timeout=10))

    a, b = root / "a", root / "b"
    for path in (a, b):
        daemon = sp.Popen([binary, "--data-dir", path, "daemon", "--headless", "--text-only", "--no-mdns"], env=env)
        stack.callback(terminate, daemon)
        wait(lambda: (path / "control").exists())
    local, remote = call(a, "status"), call(b, "status")
    call(a, "pair", remote["id"], "--address", f"127.0.0.1:{remote['port']}")
    code = wait(lambda: call(a, "status")["pending"])[0]["code"]
    assert code == wait(lambda: call(b, "status")["pending"])[0]["code"]
    call(a, "approve", remote["id"], code)
    call(b, "approve", local["id"], code)
    for path in (a, b):
        wait(lambda: any(p["online"] for p in call(path, "status")["trusted"]))
    sp.run(["gjs", "-m", "tests/gnome.js", binary, a, b], check=True, timeout=30, env=env)
    for path in (a, b):
        call(path, "stop")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(parser.parse_args().bin, Path(home), scope)
