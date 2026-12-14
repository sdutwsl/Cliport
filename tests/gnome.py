"""Run GJS and real QUIC peers, without enabling an extension in the user's shell."""
from contextlib import ExitStack
import argparse
from pathlib import Path
import subprocess as sp
import tempfile
from peers import Peer, environment


def run(binary, root, stack):
    local = Peer(stack, root, binary, "a", "--text-only")
    other = Peer(stack, root, binary, "b", "--text-only")
    local.pair(other)
    sp.run(["gjs", "-m", "tests/gnome.js", binary, local.directory, other.directory],
           check=True, timeout=30, env=environment())
    local.stop()
    other.stop()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(parser.parse_args().bin, Path(home), scope)
