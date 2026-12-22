#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${WASI_ADAPTER:?set WASI_ADAPTER to the absolute path of Wasmtime 52.0.0 wasi_snapshot_preview1.command.wasm}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
wit=../../../src/wasi/preview2/wit
contract() {
    pkg=$1 world=$2
    shift 2
    mkdir -p "$work/$pkg/deps"
    cp "$wit/$pkg/"*.wit "$work/$pkg/"
    for dep; do cp -R "$wit/$dep" "$work/$pkg/deps/"; done
    wasm-tools component embed "$work/$pkg" --world "$world" --dummy -o "$work/core.wasm"
    wasm-tools component new "$work/core.wasm" -o "$world-contract.wasm"
}
contract cli command clocks filesystem io random sockets
contract http proxy cli clocks filesystem io random sockets
rustc --target wasm32-wasip1 -C opt-level=z -C strip=symbols command.rs -o "$work/core.wasm"
wasm-tools component new "$work/core.wasm" --adapt "wasi_snapshot_preview1=$WASI_ADAPTER" -o adapted.wasm
rustc --target wasm32-wasip2 ${WASIP2_SYSROOT:+--sysroot "$WASIP2_SYSROOT"} -C opt-level=z -C strip=symbols command.rs -o command.wasm
RUSTFLAGS="${WASIP2_SYSROOT:+--sysroot=$WASIP2_SYSROOT}" cargo build --locked --release --target wasm32-wasip2
cp target/wasm32-wasip2/release/filesystem.wasm .
cp target/wasm32-wasip2/release/network.wasm .
cp target/wasm32-wasip2/release/proxy.wasm .
cp target/wasm32-wasip2/release/client.wasm .
wasm-tools parse composed.wat -o composed.wasm
wasm-tools parse exit-code.wat -o exit-code.wasm
for f in command.wasm adapted.wasm filesystem.wasm network.wasm proxy.wasm client.wasm command-contract.wasm proxy-contract.wasm composed.wasm exit-code.wasm; do
    wasm-tools validate "$f"
    wasm-tools component wit "$f" >/dev/null
done
