"""Pair using a relay and a public key only. No LAN discovery or public services."""
from contextlib import ExitStack
import argparse
import json
from pathlib import Path
import socket
import ssl
import subprocess as sp
import tempfile
import time


def wait(fn):
    deadline = time.monotonic() + 22
    while time.monotonic() < deadline:
        value = fn()
        if value:
            return value
        time.sleep(.15)
    raise TimeoutError(fn)


def start(stack, *args):
    proc = sp.Popen(args)
    def stop():
        if proc.poll() is None:
            proc.terminate()
        proc.wait(timeout=5)
    stack.callback(stop)
    return proc


class Peer:
    def __init__(self, stack, root, binary, name, url):
        directory = root / name
        self.cmd = (binary, "--data-dir", str(directory))
        self.daemon = start(stack, *self.cmd, "daemon", "--headless", "--no-mdns",
                            "--name", name, "--relay", url)
        wait(lambda: (directory / "control").exists())
        self.id = self("status")["id"]

    def __call__(self, *args, text=None):
        assert self.daemon.poll() is None
        return json.loads(sp.check_output([*self.cmd, *args], timeout=20, input=text, text=True))


def check_tls(stack, root, binary):
    # Use a short-lived CA only for this test client. Never change the trust store.
    key, cert = root / "key.pem", root / "cert.pem"
    sp.run(["openssl", "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
            "-x509", "-days", "1", "-nodes", "-subj", "/CN=relay.example.org",
            "-addext", "subjectAltName=DNS:relay.example.org", "-keyout", key, "-out", cert],
           check=True, stderr=sp.PIPE)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    template = Path("server/relay/relay.example.toml").read_text()
    assert "access.allowlist = []" in template
    rendered = (template.replace("0.0.0.0:", "127.0.0.1:").replace(":8443", f":{port}")
                .replace(":7842", ":0").replace(":8080", ":0")
                .replace("certs/privkey.pem", str(key)).replace("certs/fullchain.pem", str(cert)))
    path = root / "tls.toml"
    path.write_text(rendered)
    process = start(stack, binary, "--config-path", str(path))

    def handshake():
        assert process.poll() is None, "TLS configuration was rejected"
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=3) as stream:
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                ctx.minimum_version = ssl.TLSVersion.TLSv1_3
                ctx.load_verify_locations(cafile=str(cert))
                with ctx.wrap_socket(stream, server_hostname="relay.example.org") as tls:
                    assert tls.version() == "TLSv1.3"
                    tls.sendall(b"GET / HTTP/1.1\r\nHost: relay.example.org\r\nConnection: close\r\n\r\n")
                    response = tls.recv(1024)
                    assert response.startswith(b"HTTP/")
                    while tls.recv(1024):
                        pass
                    return True
        except ConnectionRefusedError:
            return False
    wait(handshake)
    print("Verified TLS 1.3 and the certificate for the production template")


def run(stack, root, args):
    check_tls(stack, root, args.relay)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    url = f"http://127.0.0.1:{port}/"
    config = root / "test.toml"
    config.write_text(f'http_bind_addr = "127.0.0.1:{port}"\nenable_metrics = false\nrelay_urls = ["{url}"]\n')
    relay = start(stack, args.relay, "--dev", "--config-path", str(config))

    def listening():
        assert relay.poll() is None
        with socket.socket() as probe:
            return probe.connect_ex(("127.0.0.1", port)) == 0
    wait(listening)
    a = Peer(stack, root, args.bin, "a", url)
    b = Peer(stack, root, args.bin, "b", url)
    for peer in [a, b]:
        wait(lambda: peer("status")["relay_connected"])
        assert not peer("status")["mdns"]
    a("pair", b.id)
    pin = wait(lambda: a("status")["pending"])[0]["code"]
    assert pin == wait(lambda: b("status")["pending"])[0]["code"]
    a("approve", b.id, pin)
    b("approve", a.id, pin)
    wait(lambda: a("status")["trusted"] and a("status")["trusted"][0]["online"])
    assert a("send", text="via relay")["delivered"] == 1
    assert b("read")["text"] == "via relay"
    assert b("send", text="return trip")["delivered"] == 1
    assert a("read")["text"] == "return trip"
    for peer in [a, b]:
        peer("stop")
        assert peer.daemon.wait(timeout=8) == 0
    print("Key-only pairing and bidirectional sync with a private loopback relay passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default="target/debug/cliport")
    parser.add_argument("--relay", default="iroh-relay")
    with tempfile.TemporaryDirectory() as directory, ExitStack() as scope:
        run(scope, Path(directory), parser.parse_args())
