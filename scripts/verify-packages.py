"""Check the six packages from a single workflow run, then generate SHA256SUMS."""
import argparse
from hashlib import sha256
from io import BytesIO
from pathlib import Path, PurePosixPath
import plistlib
import struct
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
    "cliport-macos": ("cliport-macos-universal.zip", None, {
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


def verify_elf(data, name, machine, android=False):
    require(data[:6] == b"\x7fELF\x02\x01" and int.from_bytes(data[18:20], "little") == machine,
            f"wrong ELF architecture: {name}")
    if android:
        # All PT_LOAD segments must work on Android's 16 KiB page-size devices.
        start, = struct.unpack_from("<Q", data, 32)
        stride, count = struct.unpack_from("<HH", data, 54)
        require(stride >= 56 and start + stride * count <= len(data), "invalid ELF header table")
        loads = [start + i * stride for i in range(count)
                 if struct.unpack_from("<I", data, start + i * stride)[0] == 1]
        require(loads and all(struct.unpack_from("<Q", data, pos + 48)[0] >= 16384 for pos in loads),
                f"ELF load segment not aligned for 16 KiB pages: {name}")


def verify_apple(package, name, *, universal=False, executable=True):
    if executable:
        require((package.getinfo(name).external_attr >> 16) & 0o111, f"missing executable bit: {name}")
    with package.open(name) as binary:
        header = binary.read(4096)
    # macOS ships a universal bundle, while iOS targets ARM64 devices.
    if header.startswith(b"\xca\xfe\xba\xbe"):
        count, = struct.unpack_from(">I", header, 4)
        require(0 < count <= 32, f"invalid Mach-O header: {name}")
        cpus = [struct.unpack_from(">I", header, 8 + 20 * i)[0] for i in range(count)]
    else:
        require(header.startswith(b"\xcf\xfa\xed\xfe"), f"expected 64-bit Mach-O: {name}")
        cpus = [struct.unpack_from("<I", header, 4)[0]]
    require(0x0100000C in cpus, f"missing Apple ARM64 binary: {name}")
    if universal:
        require(0x01000007 in cpus, f"missing Intel x86-64 binary: {name}")


def verify_windows(package, name):
    with package.open(name) as binary:
        header = binary.read(4096)
    offset, = struct.unpack_from("<I", header, 60)
    require(header.startswith(b"MZ") and header[offset:offset+6] == b"PE\0\0\x64\x86",
            f"expected x86-64 PE binary: {name}")


def verify(artifact, path, required):
    if artifact == "cliport-linux":
        with open_tar(path, "r:gz") as package:
            check_members(package.getnames(), required)
            for name in required:
                item = package.getmember(name)
                require(item.isfile() and item.size > 0, f"empty or missing file: {name}")
                if name in ("cliport/cliport", "cliport/cliport-daemon"):
                    require(item.mode & 0o111, f"missing executable bit: {name}")
                    verify_elf(package.extractfile(item).read(64), name, 62)
                if name.endswith(".shell-extension.zip"):
                    with ZipFile(BytesIO(package.extractfile(item).read())) as extension:
                        check_members(extension.namelist(), {"metadata.json", "extension.js", "sync.js"})
                        require(extension.testzip() is None, "invalid GNOME extension")
        return
    with ZipFile(path) as package:
        check_members(package.namelist(), required)
        require(package.testzip() is None, f"failed CRC check: {path.name}")
        for name in required:
            require(package.getinfo(name).file_size > 0, f"empty file: {name}")
        if artifact == "cliport-windows":
            for binary in ["cliport.exe", "cliport-daemon.exe", "flutter_windows.dll"]:
                verify_windows(package, binary)
        elif artifact == "cliport-macos":
            for binary in ["cliport", "cliport-daemon"]:
                verify_apple(package, MAC + "MacOS/" + binary, universal=True)
            for framework in ["FlutterMacOS", "App", "objective_c"]:
                verify_apple(package, MAC + f"Frameworks/{framework}.framework/Versions/A/{framework}",
                             universal=True, executable=False)
        elif artifact == "cliport-ios-unsigned":
            for binary in [IOS + "Runner", SHARE + "CliportShare"]:
                verify_apple(package, binary)
            info = plistlib.loads(package.read(SHARE + "Info.plist"))
            require(info["CFBundleExecutable"] == "CliportShare", "incorrect iOS extension")
            require(FRB in package.read(IOS + "Runner"), "missing iOS bridge")
        elif artifact == "cliport-android-arm64-preview":
            for name in package.namelist():
                if name.startswith("lib/") and name.endswith(".so"):
                    require(name.startswith(LIB), f"unmatched Android ABI: {name}")
                    verify_elf(package.read(name), name, 183, android=True)
            native = package.read(LIB + "libcliport_ffi.so")
            require(FRB in native and b"Java_dev_sdutwsl_cliport_KeyboardBridge_invoke" in native,
                    "missing Android bridge or keyboard native function")
        elif artifact == "cliport-harmonyos-arm64-unsigned":
            for name in required:
                if name.endswith(".so"):
                    verify_elf(package.read(name), name, 183)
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
