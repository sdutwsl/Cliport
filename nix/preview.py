"""Create a self-contained Nix expression for one verified Linux archive."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parent
ARCHIVE = "cliport-linux-x86_64.tar.gz"


def prepare(verified, destination, revision):
    lock = json.loads((ROOT.parent / "flake.lock").read_text())["nodes"]["nixpkgs"]["locked"]
    if (lock["owner"], lock["repo"]) != ("NixOS", "nixpkgs"):
        raise ValueError("unexpected nixpkgs source")
    for commit in (revision, lock["rev"]):
        if not re.fullmatch("[0-9a-f]{40}", commit):
            raise ValueError("expected a full commit ID")
    if not re.fullmatch(r"sha256-[A-Za-z0-9+/]{43}=", lock["narHash"]):
        raise ValueError("invalid nixpkgs hash")

    archive = verified / ARCHIVE
    digest = sha256(archive.read_bytes()).hexdigest()
    checksum = f"{digest}  {ARCHIVE}"
    if checksum not in (verified / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        raise ValueError("Linux archive failed release checksum")
    expression = (ROOT / "preview.nix.in").read_text(encoding="utf-8")
    expression = (expression.replace("@sha256@", digest)
                  .replace("@nixpkgs@", lock["rev"])
                  .replace("@narHash@", lock["narHash"])
                  .replace("@revision@", revision[:7]))
    destination.mkdir(parents=True, exist_ok=False)
    shutil.copyfile(archive, destination / ARCHIVE)
    launcher = destination / "default.nix"
    launcher.write_text(expression, encoding="utf-8")
    (destination / "SHA256SUMS").write_text(
        f"{checksum}\n{sha256(launcher.read_bytes()).hexdigest()}  default.nix\n", encoding="ascii")
    print(f"Prepared immutable Cliport preview for {revision}")


if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("verified", type=Path)
    args.add_argument("destination", type=Path)
    args.add_argument("revision")
    prepare(**vars(args.parse_args()))
