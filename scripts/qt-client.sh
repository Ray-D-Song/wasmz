#!/usr/bin/env bash
# Build and launch (or self-test) the Qt 6 QML desktop workstation for esp32-wasm-runtime.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QT_DIR="${QT_DIR:-/opt/homebrew/opt/qt}"
CLIENT_DIR="$ROOT/ports/qt_client"
BUILD_DIR="$CLIENT_DIR/build"

cd "$ROOT"

# Ensure host libwasmz shared library and sysmon_rust.wasm are up to date.
if [[ ! -f "$ROOT/zig-out/lib/libwasmz.dylib" && ! -f "$ROOT/zig-out/lib/libwasmz.so" ]]; then
    mise exec -- zig build
fi

if [[ ! -f "$ROOT/zig-out/esp32s3/sysmon_rust.wasm" ]]; then
    (cd "$ROOT/ports/esp32s3/examples/sysmon_rust" && cargo build --release >/dev/null)
    mkdir -p "$ROOT/zig-out/esp32s3"
    cp "$ROOT/ports/esp32s3/examples/sysmon_rust/target/wasm32-wasip1/release/sysmon_rust.wasm" \
       "$ROOT/zig-out/esp32s3/sysmon_rust.wasm"
fi

cmake -S "$CLIENT_DIR" -B "$BUILD_DIR" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_PREFIX_PATH="$QT_DIR"

cmake --build "$BUILD_DIR" -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"

APP_BIN="$BUILD_DIR/wasmz-studio"
if [[ ! -x "$APP_BIN" ]]; then
    echo "Expected executable not found at $APP_BIN" >&2
    exit 1
fi

if [[ "${1:-}" == "--test" ]]; then
    QT_QPA_PLATFORM=offscreen "$APP_BIN" --headless-test "$ROOT/zig-out/esp32s3/sysmon_rust.wasm"
    exit 0
fi

exec "$APP_BIN" "$@"
