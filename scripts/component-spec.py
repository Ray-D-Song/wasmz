"""Run wasm-tools v1.264.0 default Component Model binary validation cases.

Pass the tests/cli/component-model directory after building with zig build clib.
Text parsing, runtime directives and cases requiring extra proposal flags are
outside this binary validation harness.
"""
import ctypes as c
import os
import json
from pathlib import Path
import subprocess
import sys
import tempfile

lib = c.CDLL(str(Path(os.environ.get("WASMZ_ENGINE_LIB", "zig-out/lib/libwasmz.so")).resolve()))
ptr = c.c_void_p
lib.wasmz_engine_new.restype = ptr
lib.wasmz_component_new.argtypes = [ptr, ptr, c.c_size_t, c.POINTER(ptr)]
lib.wasmz_component_new.restype = ptr
lib.wasmz_error_message.argtypes = [ptr]
lib.wasmz_error_message.restype = c.c_char_p
for delete in (lib.wasmz_engine_delete, lib.wasmz_component_delete, lib.wasmz_error_delete):
    delete.argtypes = [ptr]
    delete.restype = None


def check(engine, data):
    component = ptr()
    err = lib.wasmz_component_new(engine, data, len(data), c.byref(component))
    if err:
        msg = lib.wasmz_error_message(err).decode()
        lib.wasmz_error_delete(err)
        return msg
    lib.wasmz_component_delete(component)
    return None


def run(engine, root, work):
    passed = failed = 0
    for src in sorted(root.glob("*.wast")):
        flags = src.read_text().splitlines()[0]
        if " -f " in flags or "--features" in flags or "--assert default" not in flags:
            continue
        raw = subprocess.check_output(["wasm-tools", "json-from-wast", src.resolve()], cwd=work)
        for cmd in json.loads(raw)["commands"]:
            name = cmd.get("filename", "")
            if not name.endswith(".wasm"):
                continue
            data = (work / name).read_bytes()
            if data[:8] != b"\0asm\x0d\0\1\0":
                continue
            valid = cmd["type"] in ("module", "module_definition")
            if not valid and cmd["type"] not in ("assert_invalid", "assert_malformed"):
                continue
            error = check(engine, data)
            if valid == (error is None):
                passed += 1
            else:
                failed += 1
                print(name, cmd["line"], cmd["type"], error or cmd["text"])
    print(f"{passed} passed, {failed} failed")
    return int(failed != 0 or not passed)


if __name__ == "__main__":
    engine = lib.wasmz_engine_new()
    try:
        with tempfile.TemporaryDirectory() as work:
            sys.exit(run(engine, Path(sys.argv[1]), Path(work)))
    finally:
        lib.wasmz_engine_delete(engine)
