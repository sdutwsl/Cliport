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
from native import terminate


def windows_probe(process):
    import ctypes as c
    from ctypes import wintypes as w

    user = c.WinDLL("user32", use_last_error=True)
    user.FindWindowW.argtypes, user.FindWindowW.restype = [w.LPCWSTR, w.LPCWSTR], w.HWND
    user.GetWindowThreadProcessId.argtypes = [w.HWND, c.POINTER(w.DWORD)]
    user.IsWindowVisible.argtypes = [w.HWND]
    user.PostMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]

    def window():
        assert process.poll() is None, "Windows client exited during launch"
        handle = user.FindWindowW("FLUTTER_RUNNER_WIN32_WINDOW", "Cliport")
        owner = w.DWORD()
        if handle and user.GetWindowThreadProcessId(handle, c.byref(owner)) and owner.value == process.pid:
            return handle
    hwnd = wait(window, 25)

    def visible():
        assert process.poll() is None and window() == hwnd, "Cliport destroyed the original window"
        return bool(user.IsWindowVisible(hwnd))

    def close_and_restore():
        assert user.PostMessageW(hwnd, 0x0010, 0, 0)  # WM_CLOSE, as sent by the title bar X.
        wait(lambda: not visible())
        # Deliver tray_manager's WM_USER + 1 callback with WM_LBUTTONUP.
        assert user.PostMessageW(hwnd, 0x0401, 0, 0x0202)
        wait(visible)
        print("Windows WM_CLOSE hid the window and the tray callback restored the same HWND")

    return visible, close_and_restore


def hidden_window(binary, root, stack, desktop):
    windows = platform.system() == "Windows"
    executable = Path(binary).resolve().with_name("cliport.exe" if windows else "cliport")
    env = dict(desktop.env, CLIPORT_DATA_DIR=str(desktop.directory))
    hidden = dict(env, CLIPORT_START_HIDDEN="1")
    process = sp.Popen([executable, "--background"], env=hidden)
    stack.callback(terminate, process)
    if windows:
        visible, close_and_restore = windows_probe(process)
    else:
        probe = root / "windows"
        sp.run(["cc", Path(__file__).with_name("window_macos.c"), "-framework", "CoreGraphics",
                "-framework", "CoreFoundation", "-o", probe], check=True, timeout=45)
        lock = Path.home() / "Library/Application Support/dev.sdutwsl.cliport/window.lock"
        wait(lock.exists, 25)

        def visible():
            assert process.poll() is None, "The menu bar application exited"
            return int(sp.check_output([probe, str(process.pid)], timeout=8)) == 1

    def restore():
        assert not visible(), "The background window became visible while syncing"
        sp.run([executable], env=env, check=True, timeout=25)
        wait(visible, 20)
        print("Background launch, sync while hidden and single-instance restore passed on", platform.system())
        if windows:
            close_and_restore()
        terminate(process)

    # The runner creates the native window before Flutter sets up its tray.
    time.sleep(2)
    wait(lambda: not visible())
    return restore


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
    original = desktop("status")["pid"]
    restore = hidden_window(binary, root, stack, desktop)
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
    restore()
    assert desktop("status")["pid"] == original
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
