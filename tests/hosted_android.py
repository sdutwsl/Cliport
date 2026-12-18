"""Run the ARM64 preview APK against the Linux daemon on a disposable Android 14 device."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile
import time
import xml.etree.ElementTree as ET

from peers import Peer, wait
from native import terminate


APP = "dev.sdutwsl.cliport"
AVD = "CliportSandbox"
SDK = Path("/suite/sdk")
ADB = [str(SDK / "platform-tools/adb"), "-s", "emulator-5674"]


def adb(*args, timeout=40):
    return sp.check_output([*ADB, *args], text=True, timeout=timeout, stderr=sp.STDOUT).strip()


def shell(*args, **kwargs):
    return adb("shell", *args, **kwargs)


def key(name):
    shell("input", "keyevent", name)


def boot(root, stack):
    home = root / "home"
    avds = home / ".android/avd"
    directory = avds / f"{AVD}.avd"
    directory.mkdir(parents=True)
    os.environ.update(HOME=str(home), ANDROID_HOME=str(SDK), ANDROID_SDK_ROOT=str(SDK),
                      ANDROID_AVD_HOME=str(avds), ADB_MDNS_AUTO_CONNECT="0")
    (avds / f"{AVD}.ini").write_text(f"path={directory}\ntarget=android-34\n")
    (directory / "config.ini").write_text(f"""AvdId={AVD}
avd.ini.displayname={AVD}
abi.type=x86_64
hw.cpu.arch=x86_64
hw.gpu.enabled=yes
hw.gpu.mode=swiftshader_indirect
hw.keyboard=yes
hw.lcd.density=280
hw.lcd.width=768
hw.lcd.height=1280
hw.camera.back=none
hw.camera.front=none
hw.audioInput=no
hw.audioOutput=no
hw.gps=no
disk.dataPartition.size=6442450944
image.sysdir.1=system-images/android-34/google_apis/x86_64/
showDeviceFrame=no
tag.id=google_apis
tag.display=Google APIs
target=android-34
vm.heapSize=256
""")
    log = root / "emulator.log"
    sp.run([ADB[0], "start-server"], check=True, timeout=15)
    emulator = sp.Popen([SDK / "emulator/emulator", f"@{AVD}", "-no-window", "-no-snapshot",
                         "-no-metrics", "-no-audio", "-no-boot-anim", "-no-location-ui",
                         "-port", "5674", "-gpu", "swiftshader_indirect", "-feature", "-Vulkan",
                         "-cores", "2", "-memory", "2560", "-accel", "on"],
                        stdout=stack.enter_context(log.open("w")), stderr=sp.STDOUT)
    stack.callback(terminate, emulator)

    def ready():
        if emulator.poll() is not None:
            raise RuntimeError(f"Android emulator exited with code {emulator.returncode}")
        time.sleep(2)
        try:
            return (shell("getprop", "sys.boot_completed", timeout=8) == "1"
                    and "Launcher" in shell("dumpsys", "activity", "activities", timeout=12))
        except (sp.CalledProcessError, sp.TimeoutExpired):
            return False

    try:
        wait(ready, 270)
    except Exception:
        print(log.read_text()[-4000:])
        raise
    if shell("getprop", "ro.kernel.qemu") != "1" or AVD not in adb("emu", "avd", "name").splitlines():
        raise RuntimeError("Refusing to test outside the disposable AVD")
    assert shell("getprop", "ro.build.version.sdk") == "34"
    assert "arm64-v8a" in shell("getprop", "ro.product.cpu.abilist")
    assert "Success" in adb("install", "--no-streaming", "app-release.apk", timeout=120)
    print("Android 14 booted and installed the packaged ARM64 APK")


def launch():
    output = shell("am", "start", "-W", "-n", APP + "/.MainActivity", timeout=90)
    assert "Status: ok" in output, output


def nodes():
    path = "/data/local/tmp/cliport-test.xml"
    if "dumped to" not in shell("uiautomator", "dump", path):
        return []
    tree = ET.fromstring(shell("cat", path))
    return [item.attrib for item in tree.iter("node")]


def label(node):
    return " ".join(node.get(k, "") for k in ("content-desc", "text", "hint")).strip()


def find(text, seconds=28):
    def search():
        return next((n for n in nodes() if n.get("package") == APP and text in label(n)), None)
    try:
        return wait(search, seconds)
    except TimeoutError as error:
        raise TimeoutError("Missing UI element " + re.sub(r"\d{6}", "<redacted>", text)) from error


def tap(text):
    node = find(text)
    assert node["enabled"] == "true", text
    left, top, right, bottom = map(int, re.findall(r"\d+", node["bounds"]))
    shell("input", "tap", str((left + right) // 2), str((top + bottom) // 2))
    time.sleep(.45)


def service():
    services = shell("dumpsys", "activity", "services", APP)
    return ".SyncService" in services and "isForeground=true" in services


def enable():
    launch()
    find("仅前台连接")
    assert not service()
    tap("后台运行")
    tap("后台保持连接")
    tap("在后台写入收到的文本")
    tap("保存")
    wait(service, 25)
    # Dismiss the optional notification prompt without granting permissions.
    if any("permissioncontroller" in n["package"] for n in nodes()):
        key("BACK")
    find("后台服务运行中")
    print("Opt-in started the connected-device foreground service")


def pair(peer):
    tap("手动配对")
    # Empty Android EditTexts do not always expose their floating labels.
    # The key field has autofocus when the pairing dialog appears.
    find("请求配对")
    shell("input", "text", peer.id)
    key("TAB")
    time.sleep(.5)
    shell("input", "text", f"10.0.2.2:{peer.port}")
    tap("请求配对")
    pending, = wait(lambda: peer("status")["pending"], 30)
    assert pending["platform"] == "Android"
    # On short screens the approval button can sit behind the snackbar or
    # partially under the navigation bar. Bring the complete panel into view.
    shell("input", "swipe", "370", "845", "370", "500", "350")
    # Require the code from the real Flutter accessibility tree, not just a
    # pending record on the daemon. Both endpoints still approve explicitly.
    find("配对码 " + pending["code"])
    peer("approve", pending["id"], pending["code"])
    tap("配对码一致")
    # The tap and the remote's trust transaction run on different event
    # loops. The participant must appear before we can require one peer.
    trusted, = wait(lambda: peer("status")["trusted"], 20)
    assert trusted["id"] == pending["id"]
    wait(lambda: connected(peer), 20)
    find("1 台设备已连接")
    print("Both peers confirmed matching codes and connected")


def connected(peer):
    device, = peer("status")["trusted"]
    assert device["platform"] == "Android"
    return device["online"]


def remove_from_recents():
    def recent():
        return APP in shell("dumpsys", "activity", "recents")

    assert recent()
    # The launcher can show a one-time selection hint on the first gesture.
    for _ in range(3):
        key("HOME")
        time.sleep(.8)
        key("APP_SWITCH")
        time.sleep(1.5)
        shell("input", "swipe", "375", "760", "375", "60", "280")
        time.sleep(2)
        if not recent():
            key("HOME")
            print("Removed the activity from Android recents")
            return
    raise AssertionError("Cliport still appears in Android recents")


def background(peer, pid, stage, offsets):
    then = time.monotonic()
    for offset in offsets:
        time.sleep(max(0, then + offset - time.monotonic()))
        assert service() and shell("pidof", APP) == pid
        foreground = [line for line in shell("dumpsys", "activity", "activities").splitlines()
                      if "topResumedActivity" in line]
        assert foreground and all(APP not in line for line in foreground), foreground
        assert connected(peer)
        marker = f"Cliport {stage} sample {offset}"
        assert peer("send", text=marker)["delivered"] == 1
        print(f"{stage} +{offset}s, service active and text acknowledged")
    return marker


def run(root, stack):
    boot(root, stack)
    binary = "/suite/cliport/cliport-daemon"
    name = "Cliport-TestFixture"
    peer = Peer(stack, root, binary, name)
    try:
        enable()
        pair(peer)
        pid = shell("pidof", APP)
        key("HOME")
        time.sleep(3)
        background(peer, pid, "home", [0, 15, 40, 75, 135, 180])
        remove_from_recents()
        background(peer, pid, "removed", [0, 15, 45])
        # No mDNS or relay in this isolated test. Restart the desktop on its
        # saved address while Android has no activity in the recents list.
        old_id, port = peer.id, peer.port
        peer.stop()
        assert service() and shell("pidof", APP) == pid
        peer = Peer(stack, root, binary, name, "--port", str(port))
        assert peer.id == old_id and peer.port == port
        wait(lambda: connected(peer), 60)
        marker = background(peer, pid, "desktop restart", [0])
        print("Android reconnected after desktop restart without reopening the activity")
        time.sleep(2)
        launch()
        find("1 台设备已连接")
        # This indicator is keyed to the exact revision applied by the Kotlin
        # service. A foreground-only clipboard write cannot satisfy it.
        find("最新文本已在后台写入剪贴板")
        tap("发送\nTab")
        tap("粘贴")
        find(marker)
        print("Reopened the app and pasted the last delivery")
        tap("设置\nTab")
        tap("后台保持连接")
        tap("保存")
        find("仅前台连接")
        wait(lambda: not service())
        assert connected(peer), "Saving a background setting interrupted the foreground session"
        key("HOME")
        wait(lambda: not connected(peer), 24)
        print("Background opt-out disconnected the peer after leaving the foreground")
        launch()
        wait(lambda: connected(peer), 35)
        find("1 台设备已连接")
        assert not service()
        assert peer("send", text="Cliport reconnected")["delivered"] == 1
        print("Foreground resume reconnected without re-pairing or restarting the service")
        peer.stop()
    except Exception:
        # Only the fixture runs here. Avoid printing device keys, PINs or clipboard data.
        try:
            for n in nodes():
                value = re.sub(r"[\da-f]{6,}", "<redacted>", label(n))
                if value or n.get("focusable") == "true":
                    print(n["class"], n["bounds"], value[:130].replace("\n", " "))
        except Exception:
            pass
        raise


if __name__ == "__main__":
    if (os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted"
            or not Path("/.dockerenv").exists() or Path.cwd() != Path("/suite")):
        raise SystemExit("Only run in the isolated GitHub-hosted Android job")
    with tempfile.TemporaryDirectory() as temp, ExitStack() as scope:
        run(Path(temp), scope)
