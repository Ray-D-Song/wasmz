"""Package and smoke-test a native SDK on its target platform."""
import argparse
import hashlib
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WINDOWS = sys.platform == "win32"
MAC = sys.platform == "darwin"
EXE = ".exe" if WINDOWS else ""
SUFFIX = ".dll" if WINDOWS else ".dylib" if MAC else ".so"
PREFIX = "" if WINDOWS else "lib"


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def run(*args, expected=None, **kwargs):
    print("+", *args, flush=True)
    result = subprocess.run(args, check=True, stdout=subprocess.PIPE, **kwargs)
    output = result.stdout.decode(errors="replace").strip()
    if expected is not None:
        require(output == expected, repr(output))
    return output


def manifest(sdk):
    return "".join(
        f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(sdk).as_posix()}\n"
        for p in sorted(sdk.rglob("*"))
        if p.is_file() and p.name != "SHA256SUMS"
    )


def library(sdk, name):
    return sdk / ("bin" if WINDOWS else "lib") / f"{PREFIX}wasmz-{name}{SUFFIX}"


def dependencies(path):
    if WINDOWS:
        # A clean Windows runner does not necessarily have dumpbin on PATH.
        tool = shutil.which("llvm-readobj") or r"C:\Program Files\LLVM\bin\llvm-readobj.exe"
        if Path(tool).exists():
            return run(tool, "--coff-imports", path).lower()
        # Read PE import descriptors directly on Arm runners without LLVM.
        import struct
        pe = path.read_bytes()
        word = lambda at: struct.unpack_from("<I", pe, at)[0]
        nt = word(60)
        require(pe[nt:nt+4] == b"PE\0\0", "invalid PE")
        opt = nt + 24
        count = struct.unpack_from("<H", pe, nt + 6)[0]
        sections = opt + struct.unpack_from("<H", pe, nt + 20)[0]

        def offset(rva):
            for i in range(count):
                section = sections + i * 40
                delta = rva - word(section + 12)
                if 0 <= delta < word(section + 16):
                    return word(section + 20) + delta
            raise ValueError("unmapped import")

        desc = offset(word(opt + 120))
        names = []
        while word(desc + 12):
            pos = offset(word(desc + 12))
            names.append(pe[pos:pe.index(b"\0", pos)].decode().lower())
            desc += 20
        return "\n".join(names)
    return run("otool", "-L", path).split("\n", 1)[1] if MAC else run("readelf", "-d", path)


def smoke(sdk, work):
    engine, wasi = (library(sdk, name) for name in ("engine", "wasi"))
    cli = sdk / "bin" / ("wasmz" + EXE)
    core_deps, host_deps, cli_deps = map(dependencies, (engine, wasi, cli))
    require(wasi.name not in core_deps, "reverse dependency")
    require(engine.name in host_deps, "host missing engine")
    require(engine.name in cli_deps and wasi.name in cli_deps, "CLI not split")
    for deps in (core_deps, host_deps, cli_deps):
        require(".zig-cache" not in deps, deps)
    if MAC:
        for binary in (wasi, cli):
            info = run("otool", "-l", binary)
            require(".zig-cache" not in info and "LC_RPATH" in info, str(binary))
    elif not WINDOWS:
        require("$ORIGIN" in host_deps and "$ORIGIN/../lib" in cli_deps, "missing runpath")
    fixture = ROOT / "tests/wasi/preview2"
    run(cli, fixture / "command.wasm", "--args", "sdk", expected="hello: sdk")
    run(cli, ROOT / "src/wasmz/tests/fixtures/reactor_add.wasm", "--func", "fib", "10", expected="55")
    for library_name in ("engine", "wasi"):
        if WINDOWS:
            require((sdk / "lib" / f"wasmz-{library_name}.lib").exists(), "missing import library")
    for name, source, host in (
        ("engine", sdk / "examples/engine.c", False),
        ("command", sdk / "examples/command.c", True),
        ("negative", ROOT / "tests/capi/split.c", True),
        ("regression", ROOT / "tests/capi/main.c", True),
    ):
        directory = work / ("full" if host else "pure")
        directory.mkdir(exist_ok=True)
        exe = directory / (name + EXE)
        libs = [wasi, engine] if host else [engine]
        for lib in libs:
            shutil.copy2(lib, directory)
        cmd = ["zig", "cc"] if WINDOWS else ["cc"]
        cmd += ["-std=c11", "-DWASMZ_SHARED", "-I", sdk / "include", source, "-o", exe]
        if WINDOWS:
            cmd += [sdk / "lib" / (lib.stem + ".lib") for lib in libs]
        else:
            cmd += ["-L", sdk / "lib", "-Wl,-rpath," + ("@loader_path" if MAC else "$ORIGIN")]
            cmd += ["-l" + lib.name[3:].split(".")[0] for lib in libs] + ["-lm"]
        run(*cmd)
        if name == "engine":
            require(not (directory / wasi.name).exists(), "dirty pure test directory")
            run(exe, fixture / "composed.wasm", expected="engine ok")
        elif name == "command":
            run(exe, fixture / "command.wasm", expected="hello: sdk")
        else:
            run(exe, cwd=ROOT)


def package(args):
    arch = platform.machine().lower()
    arch = {"amd64": "x86_64", "aarch64": "arm64"}.get(arch, arch)
    require(args.platform.removesuffix("-gnu").endswith("-" + arch), f"runner architecture is {arch}")
    require(re.fullmatch(r"v\d+\.\d+\.\d+", args.tag), "expected vX.Y.Z")
    require(f'.version = "{args.tag[1:]}"' in (ROOT / "build.zig.zon").read_text(), "tag mismatch")
    sdk = args.sdk.resolve()
    for p in sdk.rglob("*.pdb"):
        p.unlink()
    (sdk / "VERSION").write_text(args.tag + "\n")
    (sdk / "SHA256SUMS").write_text(manifest(sdk))
    name = args.output.resolve() / f"wasmz-{args.tag}-sdk-{args.platform}"
    name.parent.mkdir(parents=True, exist_ok=True)
    archive = shutil.make_archive(str(name), "zip" if WINDOWS else "gztar", sdk)
    with tempfile.TemporaryDirectory(prefix="wasmz sdk ") as d:
        work = Path(d)
        dest = work / "relocated sdk"
        shutil.unpack_archive(archive, dest)
        require((dest / "SHA256SUMS").read_text() == manifest(dest), "manifest mismatch")
        smoke(dest, work)
    print("verified", archive)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("sdk", type=Path)
    parser.add_argument("platform")
    parser.add_argument("tag")
    parser.add_argument("--output", type=Path, default=Path("dist"))
    package(parser.parse_args())
