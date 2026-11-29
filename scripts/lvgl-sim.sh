#!/usr/bin/env bash
# Build libwasmz + LVGL guest .wasm + macOS SDL2 simulator and run the Wasm UI.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIM_BUILD="$ROOT/ports/lvgl_sim/build"

cd "$ROOT"
mise exec -- zig build clib esp32s3

cmake -S "$ROOT/ports/lvgl_sim" -B "$SIM_BUILD" -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build "$SIM_BUILD" -j"$(sysctl -n hw.ncpu)"

WASM_APP="${1:-$ROOT/zig-out/esp32s3/lvgl_demo.wasm}"
shift || true
exec "$SIM_BUILD/wasmz-lvgl-sim" "$WASM_APP" "$@"
