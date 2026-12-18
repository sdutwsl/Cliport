"""Start the packaged Linux GUI with a fresh home, then control the bundled daemon."""
import argparse
from contextlib import ExitStack
import json
import os
import re
import shlex
from pathlib import Path
import subprocess as sp
import tempfile
import time

from native import PrivateClipboard, start_wayland, wait, terminate


def idle_cpu(*pids):
    """Report process and reaped child CPU time as a fraction of one logical CPU."""
    def ticks(pid):
        fields = Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
        return sum(map(int, fields[11:15]))  # utime, stime, cutime, cstime
    time.sleep(1)  # Allow the last submitted frame and clipboard update to finish.
    initial = [ticks(pid) for pid in pids]
    start = time.monotonic()
    time.sleep(4)
    total = (time.monotonic() - start) * os.sysconf("SC_CLK_TCK")
    return [(ticks(pid) - first) / total for pid, first in zip(pids, initial)]


def wayland_windows(env, ipc, pid, action):
    def sway(*args):
        return json.loads(sp.check_output(["swaymsg", "-s", ipc, "-r", "-t", *args], env=env, timeout=6))

    def windows(node):
        if node.get("pid") == pid and node.get("visible"):
            yield node["id"]
        for child in node.get("nodes", []) + node.get("floating_nodes", []):
            yield from windows(child)

    ids = list(windows(sway("get_tree")))
    if action == "close":
        # Sway sends xdg_toplevel.close to this native Wayland window.
        for ident in ids:
            reply, = sway("command", f"[con_id={ident}] kill")
            assert reply["success"], reply
    return len(ids)


def run(bundle, root, stack, screenshot, wayland=False):
    env = {k: v for k, v in os.environ.items() if not k.startswith(('CLIPORT_', 'DBUS_')) and
           k not in ('DISPLAY', 'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'XAUTHORITY', 'SWAYSOCK', 'I3SOCK')}
    env.update(HOME=str(root), XDG_DATA_HOME=str(root / 'data'), XDG_CONFIG_HOME=str(root / 'config'),
               XDG_RUNTIME_DIR=str(root), XDG_CACHE_HOME=str(root / 'cache'),
               GDK_BACKEND="wayland" if wayland else "x11",
               DBUS_SESSION_BUS_ADDRESS=f"unix:path={root}/absent",
               LIBGL_ALWAYS_SOFTWARE="1", NO_AT_BRIDGE='1')
    if mesa := os.environ.get('CLIPORT_TEST_MESA'):
        # A GitHub runner doesn't have the host's /run/opengl-driver link.
        manifest = Path(mesa) / 'share/glvnd/egl_vendor.d/50_mesa.json'
        assert manifest.is_file()
        # GTK on X11 also uses GLX. libglvnd looks up the vendor by soname,
        # whereas the EGL manifest provides its own absolute library path.
        lib = Path(mesa) / 'lib'
        assert (lib / "libGLX_mesa.so.0").is_file()
        libraries = [str(lib), *filter(None, [env.get("LD_LIBRARY_PATH")])]
        env.update(__EGL_VENDOR_LIBRARY_FILENAMES=str(manifest),
                   __GLX_VENDOR_LIBRARY_NAME="mesa", GALLIUM_DRIVER="llvmpipe",
                   LD_LIBRARY_PATH=os.pathsep.join(libraries),
                   LIBGL_DRIVERS_PATH=str(lib / 'dri'))
    # Expose only the temporary session bus, without host service activation.
    config = root / "dbus.conf"
    config.write_text(f"""<busconfig><type>session</type><listen>unix:path={root}/bus</listen>
        <auth>EXTERNAL</auth><policy context="default">
        <allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/>
        </policy></busconfig>""")
    bus = sp.Popen(["dbus-daemon", f"--config-file={config}", "--nofork", "--print-address=1"],
                   env=env, stdout=sp.PIPE)
    stack.callback(terminate, bus)
    address = bus.stdout.readline().decode().strip()
    assert address.startswith(f"unix:path={root}/bus")
    env["DBUS_SESSION_BUS_ADDRESS"] = address
    support = root / 'data/dev.sdutwsl.cliport'
    support.mkdir(parents=True)
    # Only the optional demo screenshot needs to advertise test identities.
    settings = {'name': 'Studio'} if screenshot else {'mdns': False}
    (support / 'preferences.json').write_text(json.dumps(settings))
    if wayland:
        ipc = start_wayland(env, stack, "1280x720")
    else:
        probe = root / "window"
        flags = sp.check_output(["pkg-config", "--cflags", "--libs", "x11"], text=True)
        sp.run(["cc", Path(__file__).with_name("window.c"), "-o", probe, *shlex.split(flags)], check=True)
        xorg = sp.Popen(["Xvfb", "-displayfd", "1", "-screen", "0", "1280x720x24", "-nolisten", "tcp"],
                        stdout=sp.PIPE, env=env)
        stack.callback(terminate, xorg)
        number = xorg.stdout.readline().decode().strip()
        assert number.isdigit()
        env['DISPLAY'] = ':' + number
    clipboard = PrivateClipboard(env, stack, wayland)
    binary = bundle / "cliport-daemon"
    assert binary.is_file()
    executable = bundle / "cliport-ui" if (bundle / "cliport-ui").exists() else bundle / "cliport"
    window = sp.Popen([executable], env=env)
    stack.callback(terminate, window)

    def cli(*args, check=True):
        result = sp.run([binary, *args], timeout=10, capture_output=True, env=env)
        if not check and result.returncode:
            return None
        result.check_returncode()
        return json.loads(result.stdout)

    def started():
        assert window.poll() is None, f'GUI exited before launching its daemon ({window.returncode})'
        return cli("status", check=False)

    try:
        state = wait(started, 24)
        assert not state["history"] and not state["receive_files"] and not state["paused"]
        assert not state["relay"] and not state["trusted"]
        cli("pause")
        assert cli("status")["paused"]
        cli("resume")
        if screenshot:
            peer_args = ("--data-dir", str(root / "second"))
            peer = sp.Popen([binary, *peer_args, "daemon", "--headless", "--name", "书房 · Tablet"], env=env)
            stack.callback(terminate, peer)
            wait(lambda: (root / "second/control").exists())
            peer_id = cli(*peer_args, "status")["id"]
            wait(lambda: any(p["id"] == peer_id for p in cli("status")["discovered"]))
            cli("pair", peer_id)
            code = wait(lambda: cli("status")["pending"])[0]["code"]
            assert code == wait(lambda: cli(*peer_args,"status")["pending"])[0]["code"]
            cli("approve", peer_id, code)
            cli(*peer_args, "approve", state["id"], code)
            wait(lambda: any(p["online"] for p in cli("status")["trusted"]))
            sp.run([binary, *peer_args, "send"], input=b"hello from the test device", env=env, check=True)
            nearby = ('--data-dir', str(root / 'third'))
            third = sp.Popen([binary, *nearby, 'daemon', '--headless', '--name','客厅 · Laptop'], env=env)
            stack.callback(terminate, third)
            wait(lambda: (root / 'third/control').exists())
            nearby_id = cli(*nearby, "status")["id"]
            wait(lambda: any(p['id'] == nearby_id for p in cli('status')['discovered']))
            time.sleep(3)
            assert window.poll() is None
            sp.run(["import", "-window", "root", screenshot], env=env, check=True, timeout=10)
            cli(*nearby, "stop")
            third.wait(timeout=10)
            cli(*peer_args,"stop")
            peer.wait(timeout=10)
        def visible(action="count"):
            assert window.poll() is None, f'window exited unexpectedly ({window.returncode})'
            if wayland:
                return wayland_windows(env, ipc, window.pid, action)
            return int(sp.check_output([probe, env['DISPLAY'], action], env=env))

        wait(lambda: visible() == 1)
        assert visible("close") == 1
        wait(lambda: visible() == 0)
        assert cli("status")["pid"] == state["pid"]
        close = "xdg_toplevel.close" if wayland else "WM_DELETE_WINDOW"
        print(f"{close} hid the window and kept the tray process alive", flush=True)
        sp.run([executable], env=env, check=True, timeout=15)
        wait(lambda: visible() == 1)
        assert cli("status")["pid"] == state["pid"]
        print("Relaunch restored the original window with one daemon", flush=True)
        def find_tray():
            names = sp.check_output(["gdbus", "call", "--session", "--dest", "org.freedesktop.DBus",
                                     "--object-path", "/org/freedesktop/DBus", "--method",
                                     "org.freedesktop.DBus.ListNames"], env=env, text=True)
            for name in re.findall(r"':1\.\d+'", names):
                tree = sp.run(["gdbus", "introspect", "--session", "--dest", name.strip("'"),
                               "--object-path", "/", "--recurse"], env=env, text=True, capture_output=True)
                match = re.search(r"node (/.*/Menu) \{", tree.stdout)
                if match:
                    return name.strip("'"), match[1]
        destination, menu = wait(find_tray)
        def tray(method, *args):
            return sp.check_output(["gdbus", "call", "--session", "--dest", destination, "--object-path", menu,
                                    "--method", f"com.canonical.dbusmenu.{method}", "--", *args], env=env, text=True)
        layout = tray("GetLayout", "0", "-1", "[]")
        def click(label):
            item = re.search(r"<\((\d+), \{[^}]*'label': <'" + re.escape(label) + "'>", layout)
            assert item, layout
            tray("Event", item[1], "clicked", "<0>", "0")

        click("隐藏到托盘")
        wait(lambda: visible() == 0)
        click("暂停 / 继续同步")
        wait(lambda: cli("status")["paused"])
        click("暂停 / 继续同步")
        wait(lambda: not cli("status")["paused"])

        args = ["--data-dir", str(root / "hidden-peer")]
        peer = sp.Popen([binary, *args, "daemon", "--headless", "--no-mdns"], env=env)
        stack.callback(terminate, peer)
        other = wait(lambda: cli(*args, "status", check=False))
        cli(*args, "pair", state["id"], "--address", f'127.0.0.1:{state["port"]}')
        code = wait(lambda: cli("status")["pending"])[0]["code"]
        assert code == wait(lambda: cli(*args, "status")["pending"])[0]["code"]
        cli("approve", other["id"], code)
        cli(*args, "approve", state["id"], code)
        wait(lambda: any(p["id"] == other["id"] and p["online"] for p in cli("status")["trusted"]))
        ack = sp.check_output([binary, *args, "send"], input=b"while hidden", env=env, timeout=12)
        assert json.loads(ack)["delivered"] == 1
        wait(lambda: clipboard.paste() == b"while hidden")
        clipboard.copy("from the hidden desktop")
        wait(lambda: (cli(*args, "read") or {}).get("text") == "from the hidden desktop")
        if Path("/proc/self/stat").is_file():
            gui, daemon = idle_cpu(window.pid, state["pid"])
            print(f"Hidden and paired over 4 s, GUI {gui:.2%}, daemon {daemon:.2%} of one CPU", flush=True)
        assert visible() == 0
        click("显示 Cliport")
        wait(lambda: visible() == 1)
        print("Tray pause, resume, two-way clipboard sync while hidden and restore passed", flush=True)
        terminate(window)
        assert cli("status")['id'] == state['id']
        print("The daemon survived an unexpected GUI exit", flush=True)

        # A hidden launch must be usable before mapping a window. Also quit
        # during the first visible frame and after hiding the window again.
        for mode in ("show", "background", "hide"):
            window = sp.Popen([executable, "--background"], env=env)
            stack.callback(terminate, window)
            assert wait(started, 24)["id"] == state["id"]
            destination, menu = wait(find_tray)
            wait(lambda: "停止同步并退出" in tray("GetLayout", "0", "-1", "[]"))
            layout = tray("GetLayout", "0", "-1", "[]")
            wait(lambda: visible() == 0)
            if mode != "background":
                click("显示 Cliport")
                wait(lambda: visible() == 1)
            if mode == "hide":
                assert visible("close") == 1
                wait(lambda: visible() == 0)
            if mode == "background":
                click("暂停 / 继续同步")
                wait(lambda: cli("status")["paused"])
                click("暂停 / 继续同步")
                wait(lambda: not cli("status")["paused"])
                assert visible() == 0
            click("停止同步并退出")
            try:
                code = window.wait(timeout=15)
            except sp.TimeoutExpired as error:
                alive = cli("status", check=False) is not None
                raise AssertionError(f"Tray exit timed out ({mode}, daemon alive={alive})") from error
            assert code == 0, f"Explicit exit returned {code}"
            wait(lambda: cli("status", check=False) is None)
            time.sleep(1.2)
            assert cli("status", check=False) is None
        print("Three background launches and clean explicit exits without a restart passed", flush=True)
        # Only change the GUI preferences inside this test's temporary home.
        assert (support / "window.lock").is_file()
        (support / "preferences.json").write_text(json.dumps({"close_to_tray": False, "mdns": False}))
        # Close as soon as each window appears, including while a frame is
        # still in flight on the raster thread.
        for _ in range(3):
            window = sp.Popen([executable], env=env)
            stack.callback(terminate, window)
            assert not wait(started, 24)["mdns"]
            wait(lambda: visible() == 1)
            assert visible("close") == 1
            code = window.wait(timeout=15)
            assert code == 0, f"X with close-to-tray disabled returned {code}"
            wait(lambda: cli("status", check=False) is None)
        print("Three clean X exits with close-to-tray disabled passed", flush=True)
    finally:
        cli("stop", check=False)
        wait(lambda: cli("status", check=False) is None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle", type=Path, default=Path("apps/flutter/build/linux/x64/release/bundle"))
    display = parser.add_mutually_exclusive_group()
    display.add_argument("--screenshot", type=Path)
    display.add_argument("--wayland", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(args.bundle.absolute(), Path(home), scope, args.screenshot, args.wayland)
