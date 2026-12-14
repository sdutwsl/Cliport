"""Start the packaged Linux GUI with a fresh home, then control the bundled daemon."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile
import time

from native import wait, terminate


def run(bundle, root, stack, screenshot):
    env = {k: v for k, v in os.environ.items() if not k.startswith(('CLIPORT_', 'DBUS_')) and
           k not in ('DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'SWAYSOCK', 'I3SOCK')}
    env.update(HOME=str(root), XDG_DATA_HOME=str(root / 'data'), XDG_CONFIG_HOME=str(root / 'config'),
               XDG_RUNTIME_DIR=str(root), XDG_CACHE_HOME=str(root / 'cache'), GDK_BACKEND="x11",
               DBUS_SESSION_BUS_ADDRESS=f"unix:path={root}/absent",
               LIBGL_ALWAYS_SOFTWARE="1", NO_AT_BRIDGE='1')
    if mesa := os.environ.get('CLIPORT_TEST_MESA'):
        # A GitHub runner doesn't have the host's /run/opengl-driver link.
        manifest = Path(mesa) / 'share/glvnd/egl_vendor.d/50_mesa.json'
        assert manifest.is_file()
        env.update(__EGL_VENDOR_LIBRARY_FILENAMES=str(manifest),
                   LIBGL_DRIVERS_PATH=str(Path(mesa) / 'lib/dri'))
    if screenshot:
        support = root / 'data/dev.sdutwsl.cliport'
        support.mkdir(parents=True)
        (support / 'preferences.json').write_text(json.dumps({'name':'Studio'}))
    xorg = sp.Popen(["Xvfb", "-displayfd", "1", "-screen", "0", "1280x720x24", "-nolisten", "tcp"],
                    stdout=sp.PIPE, env=env)
    stack.callback(terminate, xorg)
    number = xorg.stdout.readline().decode().strip()
    assert number.isdigit()
    env['DISPLAY'] = ':' + number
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
        assert window.poll() is None
        terminate(window)
        assert cli("status")['id'] == state['id']
        print("The GUI launched its bundled daemon and the daemon survived window exit")
    finally:
        cli("stop", check=False)
        wait(lambda: cli("status", check=False) is None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle", type=Path, default=Path("apps/flutter/build/linux/x64/release/bundle"))
    parser.add_argument("--screenshot", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as home, ExitStack() as scope:
        run(args.bundle.absolute(), Path(home), scope, args.screenshot)
