"""Verify native dependencies in the actual package, including DT_NEEDED names."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

sdk = Path(os.environ["DEVECO_SDK_HOME"]) / "default/openharmony/native"
readelf = sdk / "llvm/bin/llvm-readelf"
with ZipFile(sys.argv[1]) as hap, tempfile.TemporaryDirectory() as tmp:
    assert hap.testzip() is None
    assert {"module.json", "ets/modules.abc"} <= set(hap.namelist())
    module = hap.read("module.json")
    info = json.loads(module)["module"]
    permissions = {permission["name"] for permission in info["requestPermissions"]}
    assert {"ohos.permission.READ_PASTEBOARD", "ohos.permission.INTERNET",
            "ohos.permission.KEEP_BACKGROUND_RUNNING"} <= permissions
    entry, = (a for a in info["abilities"] if a["name"] == "EntryAbility")
    assert entry["backgroundModes"] == ["multiDeviceConnection"]
    for lib in ["libcliport.so", "libcliport_ffi.so", "libc++_shared.so"]:
        native = Path(tmp, lib)
        native.write_bytes(hap.read("libs/arm64-v8a/" + lib))
        elf = subprocess.check_output([readelf, "-d", "-h", "--dyn-syms", "--wide", native], text=True)
        assert "AArch64" in elf
        assert not any("/" in line for line in elf.splitlines() if "NEEDED" in line or "RUNPATH" in line)
        if lib == "libcliport.so":
            assert "[libcliport_ffi.so]" in elf
        if lib == "libcliport_ffi.so":
            assert "cliport_invoke" in elf and "cliport_free" in elf
print("Verified ArkTS, permissions, ARM64 ELF dependencies and exported Rust ABI")
