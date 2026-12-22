#!/bin/sh
# Linux ABI regression check. Supply two installed prefixes and a 0.2.0 build.
set -eu
cd "$(dirname "$0")/.."
sdk=$(realpath "${1:?SDK prefix}")
combined=$(realpath "${2:?combined clib prefix}")
baseline=$(realpath "${3:?0.2.0 clib prefix}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
symbols() {
    nm -D --defined-only "$1" | awk '$3 ~ /^wasmz_/ { print $3 }' | sort
}
symbols "$baseline/lib/libwasmz.so" >"$work/baseline"
symbols "$combined/lib/libwasmz.so" >"$work/combined"
symbols "$sdk/lib/libwasmz-engine.so" >"$work/engine"
symbols "$sdk/lib/libwasmz-wasi.so" >"$work/wasi"
test -s "$work/baseline"
test -s "$work/wasi"
comm -23 "$work/baseline" "$work/combined" >"$work/missing"
comm -12 "$work/engine" "$work/wasi" >"$work/duplicates"
if test -s "$work/missing" || test -s "$work/duplicates"; then
    cat "$work/missing" "$work/duplicates"
    exit 1
fi
sort "$work/engine" "$work/wasi" >"$work/both"
diff -u "$work/combined" "$work/both"
python3 - "$work" <<'PY'
from pathlib import Path
import re, sys
for name in ("engine", "wasi"):
    header = Path(f"include/wasmz_{name}.h").read_text()
    public = set(re.findall(r"^WASMZ_\w+_API [^\n(]*?\b(wasmz_\w+)\(", header, re.M))
    actual = set((Path(sys.argv[1])/name).read_text().splitlines())
    api = {s for s in actual if not s.startswith("wasmz_bridge_")}
    if not public or public != api:
        sys.exit(f"{name} header / library mismatch: {public ^ api}")
    print(f"{name}: {len(public)} public exports")
PY
for header in wasmz_engine wasmz_wasi wasmz; do
    printf '#include <%s.h>\n' "$header" | c++ -I"$sdk/include" -x c++ -fsyntax-only -
done
for program in main preview1; do
    # One executable, compiled and linked only against the released ABI.
    cc -I"$baseline/include" "tests/capi/$program.c" -L"$baseline/lib" -lwasmz -lm -o "$work/$program"
    LD_LIBRARY_PATH="$baseline/lib" "$work/$program"
    LD_LIBRARY_PATH="$combined/lib" "$work/$program"
done
for program in main preview1 split; do
    cc -I"$sdk/include" "tests/capi/$program.c" -L"$sdk/lib" -lwasmz-wasi -lwasmz-engine -lm \
        -fsanitize=address -fno-omit-frame-pointer -no-pie -o "$work/$program"
    LD_LIBRARY_PATH="$sdk/lib" ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 "$work/$program"
done
