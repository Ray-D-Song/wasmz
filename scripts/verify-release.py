"""Check the full CLI + SDK download matrix before making a release public."""
import sys
from pathlib import Path
from zipfile import ZipFile
import tarfile

cli = ("macos-x86_64 macos-arm64 windows-x86_64 windows-x86 windows-arm64 "
       "linux-x86_64 linux-x86 linux-arm linux-arm64 linux-riscv64 linux-mips "
       "linux-loongarch64 wasi wasm").split()
sdk = ("linux-x86_64-gnu linux-arm64-gnu macos-x86_64 macos-arm64 "
       "windows-x86_64 windows-arm64").split()


def verify(root, tag):
    expected = {}
    for prefix, platforms in [("", cli), ("sdk-", sdk)]:
        for platform in platforms:
            win = platform.startswith("windows")
            ext = "zip" if win else "tar.gz"
            filename = f"wasmz-{tag}-{prefix}{platform}.{ext}"
            exe = "wasmz.exe" if win else "wasmz.wasm" if platform in ("wasm", "wasi") else "wasmz"
            files = {exe}
            if prefix:
                files = {"bin/" + exe, "include/wasmz_engine.h", "include/wasmz_wasi.h",
                         "include/wasmz.h", "VERSION", "LICENSE", "SHA256SUMS",
                         "examples/engine.c", "examples/command.c"}
                for lib in ("engine", "wasi"):
                    if win:
                        files.update({f"bin/wasmz-{lib}.dll", f"lib/wasmz-{lib}.lib"})
                    else:
                        suffix = "so" if platform.startswith("linux") else "dylib"
                        files.add(f"lib/libwasmz-{lib}.{suffix}")
            expected[filename] = files
    actual = {p.name for p in root.iterdir()}
    if actual != expected.keys():
        sys.exit(f"missing or unexpected assets: {actual ^ expected.keys()}")
    for filename, required in expected.items():
        path = root / filename
        if path.suffix == ".zip":
            with ZipFile(path) as archive:
                files = {f.filename for f in archive.infolist() if f.file_size}
                if archive.testzip():
                    sys.exit(f"corrupt archive: {path}")
        else:
            with tarfile.open(path) as archive:
                files = {f.name.removeprefix("./") for f in archive if f.isfile() and f.size}
        if files != required:
            sys.exit(f"{path}: missing or unexpected files: {files ^ required}")
    print(f"Verified {len(cli)} CLI and {len(sdk)} SDK packages")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2])
