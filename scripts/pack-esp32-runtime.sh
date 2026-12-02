#!/usr/bin/env bash
# Build and export esp32-wasm-runtime flash bundle for Qt USB flasher.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IDF_PATH="${IDF_PATH:-/Users/ray-d-song/codebase/zig-esp32-demo/tools/esp-idf}"
PORT_DIR="$ROOT/ports/esp32s3"
BUILD_DIR="$PORT_DIR/build"
OUT_DIR="$ROOT/zig-out/esp32s3/runtime-bundle"

cd "$ROOT"
mise exec -- zig build esp32s3
mise exec -- zig cc -target wasm32-freestanding -Os -Wall -Wextra -Werror -nostdlib \
    -Wl,--no-entry -Wl,--export=on_init -Wl,--export=on_event -Wl,--strip-all \
    -o "$ROOT/zig-out/esp32s3/weather_c.wasm" \
    "$ROOT/ports/esp32s3/examples/weather_c/main.c"
(cd "$ROOT/ports/esp32s3/examples/sysmon_rust" && cargo build --release >/dev/null)
cp "$ROOT/ports/esp32s3/examples/sysmon_rust/target/wasm32-wasip1/release/sysmon_rust.wasm" "$ROOT/zig-out/esp32s3/sysmon_rust.wasm"

export PATH="$PATH:$HOME/.local/bin"

if command -v tinygo >/dev/null 2>&1; then
    (cd "$ROOT/ports/esp32s3/examples/weather_go" && tinygo build -target=wasip1 -buildmode=c-shared -opt=z -no-debug -o "$ROOT/zig-out/esp32s3/weather_tinygo.wasm" .)
fi

if command -v go >/dev/null 2>&1; then
    (cd "$ROOT/ports/esp32s3/examples/weather_go" && GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -ldflags="-s -w" -o "$ROOT/zig-out/esp32s3/weather_go.wasm" .)
fi

# shellcheck disable=SC1091
source "$IDF_PATH/export.sh" >/dev/null
cd "$PORT_DIR"
idf.py build

mkdir -p "$OUT_DIR"
cp "$BUILD_DIR/bootloader/bootloader.bin" "$OUT_DIR/bootloader.bin"
cp "$BUILD_DIR/partition_table/partition-table.bin" "$OUT_DIR/partition-table.bin"
cp "$BUILD_DIR/wasmz_esp32s3.bin" "$OUT_DIR/wasmz_esp32s3.bin"

cat > "$OUT_DIR/manifest.json" << 'EOF'
{
  "name": "esp32-wasm-runtime",
  "chip": "esp32s3",
  "baud": 460800,
  "flash_mode": "dio",
  "flash_freq": "80m",
  "flash_size": "16MB",
  "segments": [
    { "offset": "0x0",      "file": "bootloader.bin" },
    { "offset": "0x8000",   "file": "partition-table.bin" },
    { "offset": "0x10000",  "file": "wasmz_esp32s3.bin" }
  ]
}
EOF

echo "Packed esp32-wasm-runtime bundle -> $OUT_DIR"
ls -lh "$OUT_DIR"
