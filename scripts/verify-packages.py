"""Check the six packages from a single workflow run, then generate SHA256SUMS."""
import argparse
from hashlib import sha256
from pathlib import Path, PurePosixPath
import plistlib
from tarfile import open as open_tar
from zipfile import ZipFile

LIB = "lib/arm64-v8a/"
HAP = "libs/arm64-v8a/"
MAC = "cliport.app/Contents/"
IOS = "Runner.app/"
SHARE = IOS + "PlugIns/CliportShare.appex/"
FRB = b"frb_pde_ffi_dispatcher_primary"

# GitHub artifact name -> file in that artifact, public name, required members.
PACKAGES = {
    "cliport-linux": ("cliport-linux-x86_64.tar.gz", None, {
        "cliport/cliport", "cliport/cliport-daemon", "cliport/lib/libapp.so",
        "cliport/cliport@sdutwsl.github.io.shell-extension.zip",
        "cliport/lib/libflutter_linux_gtk.so", "cliport/data/flutter_assets/assets/mark.png",
    }),
    "cliport-windows": ("cliport-windows-x86_64.zip", None, {
        "cliport.exe", "cliport-daemon.exe", "flutter_windows.dll", "data/flutter_assets/assets/mark.png",
    }),
    "cliport-macos": ("cliport-macos-arm64.zip", None, {
        MAC + "MacOS/cliport", MAC + "MacOS/cliport-daemon", MAC + "Info.plist",
    }),
    "cliport-android-arm64-preview": ("app-release.apk", "cliport-android-arm64-preview.apk", {
        "AndroidManifest.xml", LIB + "libapp.so", LIB + "libflutter.so", LIB + "libcliport_ffi.so",
    }),
    "cliport-harmonyos-arm64-unsigned": ("entry-default-unsigned.hap", "cliport-harmonyos-arm64-unsigned.hap", {
        "module.json", "ets/modules.abc", HAP + "libcliport.so",
        HAP + "libcliport_ffi.so", HAP + "libc++_shared.so",
    }),
    "cliport-ios-unsigned": ("cliport-ios-unsigned.zip", None, {
        IOS + "Runner", IOS + "Info.plist", SHARE + "Info.plist", SHARE + "CliportShare",
    }),
}


def require(condition, error):
    if not condition:
        raise ValueError(error)


def check_members(names, required):
    require(len(names) == len(set(names)), "duplicate package entry")
    for name in names:
        path = PurePosixPath(name)
        require(not path.is_absolute() and ".." not in path.parts and "\\" not in name, "invalid package path")
    missing = required.difference(names)
    require(not missing, f"missing files: {sorted(missing)}")


def verify(artifact, path, required):
    if artifact == "cliport-linux":
        with open_tar(path, "r:gz") as package:
            check_members(package.getnames(), required)
            for name in required:
                item = package.getmember(name)
                require(item.isfile() and item.size > 0, f"empty or missing file: {name}")
                if name in ("cliport/cliport", "cliport/cliport-daemon"):
                    require(item.mode & 0o111, f"missing executable bit: {name}")
        return
    with ZipFile(path) as package:
        check_members(package.namelist(), required)
        require(package.testzip() is None, f"failed CRC check: {path.name}")
        for name in required:
            require(package.getinfo(name).file_size > 0, f"empty file: {name}")
        if artifact == "cliport-ios-unsigned":
            info = plistlib.loads(package.read(SHARE + "Info.plist"))
            require(info["CFBundleExecutable"] == "CliportShare", "incorrect iOS extension")
            require(FRB in package.read(IOS + "Runner"), "missing iOS bridge")
        elif artifact == "cliport-android-arm64-preview":
            native = package.read(LIB + "libcliport_ffi.so")
            require(FRB in native and b"Java_dev_sdutwsl_cliport_KeyboardBridge_invoke" in native,
                    "missing Android bridge or keyboard native function")
        elif artifact == "cliport-harmonyos-arm64-unsigned":
            native = package.read(HAP + "libcliport_ffi.so")
            require(b"cliport_invoke" in native and b"cliport_free" in native, "missing OHOS bridge")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    sources = []
    for artifact, (filename, output, required) in PACKAGES.items():
        path = args.artifacts / artifact / filename
        verify(artifact, path, required)
        sources.append((path, output or filename))
        print(f"Verified {artifact}")
    dest = args.destination
    dest.mkdir(exist_ok=True, parents=True)
    require(not any(dest.iterdir()), "destination must be empty")
    sums = []
    for path, name in sorted(sources, key=lambda item: item[1]):
        digest = sha256()
        with path.open("rb") as source, (dest / name).open("xb") as target:
            while block := source.read(1024 * 1024):
                digest.update(block)
                target.write(block)
        sums.append(f"{digest.hexdigest()}  {name}\n")
    (dest / "SHA256SUMS").write_text("".join(sums), encoding="ascii")


if __name__ == "__main__":
    main()
