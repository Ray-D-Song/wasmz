"""Compare deterministic fixture results with Wasmtime on Linux loopback."""
import http.client
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parent
wasmz = os.environ.get("WASMZ", root.parents[2] / "zig-out/bin/wasmz")


def check(name, args="", reference=(), flags=(), status=0):
    path = root / (name + ".wasm")
    commands = [
        ["wasmtime", *reference, path, *args.split()],
        [wasmz, path, *flags, *(["--args", args] if args else [])],
    ]
    runs = [subprocess.run(cmd, stdout=subprocess.PIPE, timeout=15) for cmd in commands]
    if any(r.returncode != status for r in runs) or runs[0].stdout != runs[1].stdout:
        raise RuntimeError(runs)
    print(name, args, status, runs[0].stdout)


def proxy(cmd):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        addr = "127.0.0.1:%d" % sock.getsockname()[1]
    process = subprocess.Popen([*cmd, addr], stdout=subprocess.DEVNULL)
    try:
        for _ in range(100):
            if process.poll() is not None:
                raise RuntimeError("proxy exited early")
            conn = http.client.HTTPConnection(addr, timeout=5)
            try:
                conn.request("POST", "/compare", b"abc")
                reply = conn.getresponse()
                return reply.status, reply.getheader("x-path"), reply.read()
            except ConnectionRefusedError:
                time.sleep(0.05)
            finally:
                conn.close()
        raise TimeoutError(addr)
    finally:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


if __name__ == "__main__":
    for name in ("command", "adapted"):
        check(name, "abc")
    check("exit-code", status=7)
    with tempfile.TemporaryDirectory() as a, tempfile.TemporaryDirectory() as b:
        check("filesystem", "write", ["-S", "http=y", "--dir", a + "::/sandbox"], ["--dir", b + "::/sandbox"])
    for family in ("v4", "v6"):
        check("network", family, ["-S", "inherit-network=y", "-S", "allow-ip-name-lookup=y"],
              ["--allow-connect", "--allow-listen", "--allow-dns"])
    path = root / "proxy.wasm"
    reference = proxy(["wasmtime", "serve", "-S", "cli=y", path, "--addr"])
    actual = proxy([wasmz, path, "--serve"])
    if reference != actual or actual != (201, "/compare", b"echo:abc"):
        raise RuntimeError((reference, actual))
    print("proxy", actual)
