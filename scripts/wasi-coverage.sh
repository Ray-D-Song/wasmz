#!/bin/sh
# Execute Zig/C and real guest tests against an isolated instrumented build.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/ops"
case "${1:-}" in
  --shared) zig build sdk --prefix "$work/out" -Dwasi-coverage="$work/ops" ;;
  "") zig build test install --prefix "$work/out" -Dwasi-coverage="$work/ops" ;;
  *) echo "usage: $0 [--shared]" >&2; exit 2 ;;
esac
WASMZ="$work/out/bin/wasmz" pnpm --dir tests test wasi/preview2
python3 - "$work/ops" <<'PY'
import pathlib, re, sys
source = pathlib.Path("src/wasi/preview2/bindings.zig").read_text()
ops = set(re.findall(r'\.op = \.(\w+), \.package = ', source))
seen = {p.name for p in pathlib.Path(sys.argv[1]).iterdir()}
print(f"Executed {len(ops & seen)}/{len(ops)} stable operations")
if not ops or seen != ops:
    sys.exit("Missing or unexpected operations: " + ", ".join(sorted(ops ^ seen)))
PY
