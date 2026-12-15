"""Bundle the Flutter window with its separately executable Cliport daemon."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import tarfile

base = Path("apps/flutter/build")
release = Path("target/release")
dist = Path("dist")
dist.mkdir(exist_ok=True)
arch = platform.machine().lower().replace("amd64", "x86_64").replace("aarch64", "arm64")
system = platform.system()
platform_id = "macos" if system == "Darwin" else system.lower()
name = f"cliport-{platform_id}-{arch}"

if system == "Windows":
    app = base / "windows/x64/runner/Release"
    assert (app / "cliport.exe").exists()
    shutil.copy2(release / "cliport.exe", app / "cliport-daemon.exe")
    shutil.make_archive(str(dist / name), "zip", app)
elif system == "Darwin":
    app = base / "macos/Build/Products/Release/cliport.app"
    binary = app / "Contents/MacOS/cliport-daemon"
    if intel := os.environ.get("CLIPORT_MACOS_INTEL_DAEMON"):
        subprocess.run(["lipo", "-create", release / "cliport", intel, "-output", binary], check=True)
        for path in (binary, binary.with_name("cliport")):
            subprocess.run(["lipo", path, "-verify_arch", "arm64", "x86_64"], check=True)
        name = "cliport-macos-universal"
    else:
        shutil.copy2(release / "cliport", binary)
    for path in (binary, app):
        subprocess.run(["codesign", "--force", "--sign", "-", str(path)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    subprocess.run(["ditto", "-c", "-k", "--keepParent", str(app), str(dist / (name + ".zip"))], check=True)
elif system == "Linux":
    app = next((base / "linux").glob("*/release/bundle"))
    assert (app / "cliport").exists()
    shutil.copy2(release / "cliport", app / "cliport-daemon")
    extension = Path("apps/gnome/cliport@sdutwsl.github.io")
    shutil.make_archive(str(app / f"{extension.name}.shell-extension"), "zip", extension)
    with tarfile.open(dist / (name + ".tar.gz"), "w:gz") as archive:
        archive.add(app, arcname="cliport")
else:
    raise SystemExit("Unsupported desktop")

if "GITHUB_OUTPUT" in os.environ:
    folder = app / "Contents/MacOS" if system == "Darwin" else app
    daemon = folder / ("cliport-daemon.exe" if system == "Windows" else "cliport-daemon")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"daemon={daemon.as_posix()}", file=output)
