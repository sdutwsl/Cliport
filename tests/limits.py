"""Exercise actual clipboard limits with two private, headless desktop profiles."""
import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import subprocess as sp
import tempfile

from native import terminate, wait
from peers import Peer

MIB = 1024 * 1024
MAX_FILE = 512 * MIB


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").digest()


def run(binary, root, stack):
    sender = Peer(stack, root, binary, "sender")
    receiver = Peer(stack, root, binary, "receiver", "--receive-files")
    sender.pair(receiver)
    text = "🌲" * (MIB // 4)
    assert sender("send", text=text)["delivered"] == 1
    assert receiver("read")["text"] == text
    oversized = sp.run([*sender.cmd, "send"], input=text.encode() + b"!", capture_output=True,
                       env=sender.env, timeout=10)
    assert oversized.returncode != 0 and b"input too large" in oversized.stderr
    assert receiver("read")["text"] == text

    empty = root / "empty.bin"
    empty.touch()
    assert sender("send-file", empty)["delivered"] == 1
    assert Path(receiver("read")["file"]).read_bytes() == b""

    # Sparse source, with non-zero bytes at both ends to catch truncation.
    large = root / "文件.bin"
    with large.open("wb") as stream:
        stream.write(bytes(range(256)))
        stream.seek(MAX_FILE - 3)
        stream.write(b"end!")
    command = [*sender.cmd, "send-file", large]
    oversized = sp.run(command, capture_output=True, timeout=15, env=sender.env)
    assert oversized.returncode != 0 and b"512 MiB" in oversized.stderr
    assert len(receiver("inbox")) == 1

    with large.open("r+b") as stream:
        stream.truncate(MAX_FILE)
    partial = sp.Popen(command, env=sender.env, stdout=sp.PIPE)
    stack.callback(terminate, partial)
    inbox = receiver.directory / "inbox"
    # Wait for staging to begin before pausing. The partial file must never
    # become an inbox item, including after the receiver resumes.
    wait(lambda: len(list(inbox.iterdir())) == 2, seconds=45)
    receiver("pause")
    response, _ = partial.communicate(timeout=30)
    assert partial.returncode == 0 and json.loads(response)["delivered"] == 0
    wait(lambda: len(list(inbox.iterdir())) == 1)
    receiver("resume")
    assert len(receiver("inbox")) == 1

    result = sp.check_output(command, env=sender.env, timeout=330)
    assert json.loads(result)["delivered"] == 1
    saved = Path(receiver("read")["file"])
    assert saved.stat().st_size == MAX_FILE and digest(saved) == digest(large)
    assert len(receiver("inbox")) == 2
    sender.stop()
    receiver.stop()
    print("Verified 1 MiB text, empty and 512 MiB files, oversized rejection and partial file cleanup")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/release/cliport")
    with tempfile.TemporaryDirectory() as directory, ExitStack() as scope:
        run(parser.parse_args().bin, Path(directory), scope)
