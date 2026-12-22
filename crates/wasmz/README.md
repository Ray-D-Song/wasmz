# wasmz

Safe Rust bindings for [wasmz](https://github.com/Ray-D-Song/wasmz).

Builds `libwasmz` via Zig (`zig build static-lib`) and exposes the C API as safe-ish Rust wrappers.

The wasmz sources are built from the same Git checkout as these bindings. Set
`WASMZ_ROOT` to point at another checkout explicitly when developing locally.

## Linking

The default features build the combined static library. Disable default
features to omit WASI. Enable `dynamic` to link against an installed SDK.
The SDK must match the target, architecture and version. Set `WASMZ_SDK` to
the directory containing `lib/` and `include/`. When deploying, arrange for
the operating system to find the required shared libraries.

```sh
export WASMZ_SDK="$PWD/zig-out/sdk"
export LD_LIBRARY_PATH="$WASMZ_SDK/lib"
cargo test --workspace --features dynamic
cargo test --workspace --no-default-features --features dynamic
cargo test --workspace --no-default-features
```

On macOS use an application rpath or `DYLD_LIBRARY_PATH`. On Windows put the
DLLs beside the application or add the SDK's `bin` to `PATH`. The
`instantiate_pure()` and `call_number()` methods work without the `wasi`
feature. See the pure component test in `crates/wasmz/tests/pure.rs`.

## Requirements

- Zig 0.17 for static builds or an installed SDK for dynamic linking

## Usage

```rust
use wasmz::{Engine, Instance, Module, Store, Val, ValKind};

let engine = Engine::new().unwrap();
let store = Store::new(&engine).unwrap();
let module = Module::compile(&engine, &wasm_bytes).unwrap();
let instance = Instance::new(&store, &module, None).unwrap();
let result = instance
    .call("add", &[Val::i32(1), Val::i32(2)], &[ValKind::I32])
    .unwrap();
```

Note that `Instance` borrows the `Store` it was created from, so drop it before
the store. `call` takes the expected result kinds because wasmz writes each
result back into a slot tagged with the kind the caller asked for.
## WASI Preview 2

```rust
let engine = wasmz::Engine::new()?;
let component = wasmz::Component::compile(&engine, bytes)?;
let mut host = wasmz::Wasi2Host::new()?;
host.set_args(&["command", "abc"])?;
let mut instance = component.instantiate(&mut host)?;
let status = instance.run_command()?;
```

The instance borrows the host exclusively. For a proxy pass an
`HttpRequest` with a mutable reader and a separate mutable writer to
`instance.handle_http(request, &mut output)`. The result contains the status,
headers and trailers. See `crates/wasmz/tests/preview2.rs` for complete tests.

Linux hosts support stable WASI 0.2.0 through 0.2.12 imports with compatible
signatures. Use `set_env`, `preopen` and `set_permissions(dns, listen, connect,
http)` for explicit grants. See the [platform and permissions guide](../../docs/src/wasi.md#preview-2).
