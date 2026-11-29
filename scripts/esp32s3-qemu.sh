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

echo "[1/4] Emitting freestanding C source via Zig 0.17.1..."
cd "$ROOT"
mise exec -- zig build esp32s3

echo "[2/4] Building ESP32-S3 firmware with ESP-IDF..."
# shellcheck disable=SC1091
source "$IDF_PATH/export.sh" >/dev/null
cd "$PORT_DIR"
if [[ ! -f sdkconfig ]] || ! grep -q 'CONFIG_IDF_TARGET="esp32s3"' sdkconfig; then
    idf.py set-target esp32s3
fi
idf.py build

echo "[3/4] Merging 16MB flash image for QEMU..."
cd "$BUILD_DIR"
python -m esptool --chip esp32s3 merge_bin \
    --fill-flash-size 16MB \
    -o "$BUILD_DIR/flash_image.bin" \
    @flash_args >/dev/null

echo "[4/4] Running Espressif QEMU (-M esp32s3)..."
python - "$QEMU_BIN" "$BUILD_DIR/flash_image.bin" << 'PYEOF'
import subprocess
import sys
import time

qemu_bin = sys.argv[1]
flash_img = sys.argv[2]

cmd = [
    qemu_bin,
    "-nographic",
    "-M", "esp32s3",
    "-m", "32M",
    "-drive", f"file={flash_img},if=mtd,format=raw",
    "-global", "driver=timer.esp32s3.timg,property=wdt_disable,value=true",
    "-global", "driver=ssi_psram,property=is_octal,value=true",
    "-serial", "mon:stdio",
]

proc = subprocess.Popen(
    cmd,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    stdin=subprocess.DEVNULL,
    text=True,
    errors="replace",
    bufsize=1,
)

deadline = time.monotonic() + 30.0
passed = False
failed = False

try:
    while time.monotonic() < deadline:
        line = proc.stdout.readline()
        if not line:
            if proc.poll() is not None:
                break
            time.sleep(0.05)
            continue
        sys.stdout.write(line)
        sys.stdout.flush()
        if "=== WASMZ ESP32-S3 ALL TESTS PASSED ===" in line:
            passed = True
            break
        if "=== WASMZ ESP32-S3 TESTS FAILED" in line or "Guru Meditation Error" in line or "abort() was called" in line:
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
