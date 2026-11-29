#!/usr/bin/env bash
# Build wasmz + ESP-IDF ESP32-S3 firmware and run automated verification in Espressif QEMU.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IDF_PATH="${IDF_PATH:-/Users/ray-d-song/codebase/zig-esp32-demo/tools/esp-idf}"
QEMU_BIN="${QEMU_BIN:-/Users/ray-d-song/codebase/zig-esp32-demo/tools/qemu/qemu/bin/qemu-system-xtensa}"
PORT_DIR="$ROOT/ports/esp32s3"
BUILD_DIR="$PORT_DIR/build"

if [[ ! -f "$IDF_PATH/export.sh" ]]; then
    echo "ESP-IDF not found at $IDF_PATH" >&2
    exit 1
fi
if [[ ! -x "$QEMU_BIN" ]]; then
    echo "Espressif QEMU not found at $QEMU_BIN" >&2
    exit 1
fi

echo "[1/4] Emitting freestanding C source + Zig/Rust guest wasm..."
cd "$ROOT"
mise exec -- zig build esp32s3
(cd "$ROOT/ports/esp32s3/examples/sysmon_rust" && cargo build --release >/dev/null)
cp "$ROOT/ports/esp32s3/examples/sysmon_rust/target/wasm32-wasip1/release/sysmon_rust.wasm" "$ROOT/zig-out/esp32s3/sysmon_rust.wasm"

echo "[2/4] Building ESP32-S3 firmware with ESP-IDF..."
# shellcheck disable=SC1091
source "$IDF_PATH/export.sh" >/dev/null
cd "$PORT_DIR"
if [[ ! -f sdkconfig ]] || ! grep -q 'CONFIG_IDF_TARGET="esp32s3"' sdkconfig; then
    idf.py set-target esp32s3
fi
idf.py build

echo "[3/4] Merging 16MB flash image + QEMU eFuse image..."
cd "$BUILD_DIR"
python -m esptool --chip esp32s3 merge_bin \
    --fill-flash-size 16MB \
    -o "$BUILD_DIR/flash_image.bin" \
    @flash_args >/dev/null

python - "$BUILD_DIR/qemu_efuse.bin" << 'PYEOF'
import sys

# ESP32-S3 eFuse layout in QEMU nvram:
# - EFUSE_BLK0 (bytes  0..23): 6 words
# - EFUSE_BLK1 (bytes 24..47): 6 words -> WAFER_VERSION_MINOR_LO at bit 114 -> byte 38 = 0x0c (rev 0.3)
# - EFUSE_BLK2 (bytes 48..79): 8 words -> BLK_VERSION_MAJOR at bit 128 -> byte 64 = 0x01 (ADC calib V1)
efuse = bytearray(1024)
efuse[38] = 0x0c
efuse[64] = 0x01
with open(sys.argv[1], "wb") as f:
    f.write(efuse)
PYEOF

echo "[4/4] Running Espressif QEMU (-M esp32s3)..."
python - "$QEMU_BIN" "$BUILD_DIR/flash_image.bin" "$BUILD_DIR/qemu_efuse.bin" << 'PYEOF'
import os
import select
import subprocess
import sys
import time

qemu_bin = sys.argv[1]
flash_img = sys.argv[2]
efuse_img = sys.argv[3]

cmd = [
    qemu_bin,
    "-nographic",
    "-M", "esp32s3",
    "-m", "8M",
    "-drive", f"file={flash_img},if=mtd,format=raw",
    "-drive", f"file={efuse_img},if=none,format=raw,id=efuse",
    "-global", "driver=nvram.esp32s3.efuse,property=drive,value=efuse",
    "-global", "driver=timer.esp32s3.timg,property=wdt_disable,value=true",
    "-global", "driver=ssi_psram,property=is_octal,value=true",
    "-serial", "mon:stdio",
]

proc = subprocess.Popen(
    cmd,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    stdin=subprocess.DEVNULL,
)

fd = proc.stdout.fileno()
deadline = time.monotonic() + 30.0
buf = ""
passed = False
failed = False

try:
    while time.monotonic() < deadline:
        r, _, _ = select.select([fd], [], [], 0.2)
        if not r:
            if proc.poll() is not None:
                break
            continue
        data = os.read(fd, 4096)
        if not data:
            break
        text = data.decode("utf-8", errors="replace")
        sys.stdout.write(text)
        sys.stdout.flush()
        buf += text
        if "=== WASMZ ESP32-S3 ALL TESTS PASSED ===" in buf:
            passed = True
            break
        if "=== WASMZ ESP32-S3 TESTS FAILED" in buf or "Guru Meditation Error" in buf or "abort() was called" in buf:
            failed = True
            break
finally:
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()

if passed and not failed:
    sys.exit(0)
sys.stderr.write("\nQEMU verification did not pass within timeout.\n")
sys.exit(1)
PYEOF
