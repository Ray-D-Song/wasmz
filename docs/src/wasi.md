# WASI Support

Use **WASI Preview 1** for core modules and [Preview 2](#preview-2) for binary components.

## Implementation Status

All WASI Preview 1 functions are implemented:

### Environment

| Function | Status |
|----------|--------|
| `args_get` | ✅ |
| `args_sizes_get` | ✅ |
| `environ_get` | ✅ |
| `environ_sizes_get` | ✅ |

### Clock

| Function | Status |
|----------|--------|
| `clock_res_get` | ✅ |
| `clock_time_get` | ✅ |

### File Descriptors

| Function | Status |
|----------|--------|
| `fd_advise` | ✅ |
| `fd_allocate` | ✅ |
| `fd_close` | ✅ |
| `fd_datasync` | ✅ |
| `fd_fdstat_get` | ✅ |
| `fd_fdstat_set_flags` | ✅ |
| `fd_fdstat_set_rights` | ✅ |
| `fd_filestat_get` | ✅ |
| `fd_filestat_set_size` | ✅ |
| `fd_filestat_set_times` | ✅ |
| `fd_pread` | ✅ |
| `fd_prestat_get` | ✅ |
| `fd_prestat_dir_name` | ✅ |
| `fd_pwrite` | ✅ |
| `fd_read` | ✅ |
| `fd_readdir` | ✅ |
| `fd_renumber` | ✅ |
| `fd_seek` | ✅ |
| `fd_sync` | ✅ |
| `fd_tell` | ✅ |
| `fd_write` | ✅ |

### Path Operations

| Function | Status |
|----------|--------|
| `path_create_directory` | ✅ |
| `path_filestat_get` | ✅ |
| `path_filestat_set_times` | ✅ |
| `path_link` | ✅ |
| `path_open` | ✅ |
| `path_readlink` | ✅ |
| `path_remove_directory` | ✅ |
| `path_rename` | ✅ |
| `path_symlink` | ✅ |
| `path_unlink_file` | ✅ |

### Polling

| Function | Status |
|----------|--------|
| `poll_oneoff` | ✅ |

### Process

| Function | Status |
|----------|--------|
| `proc_exit` | ✅ |
| `proc_raise` | ✅ |
| `sched_yield` | ✅ |

### Random

| Function | Status |
|----------|--------|
| `random_get` | ✅ |

### Sockets

| Function | Status |
|----------|--------|
| `sock_accept` | ✅ |
| `sock_recv` | ✅ |
| `sock_send` | ✅ |
| `sock_shutdown` | ✅ |

## CLI Integration

### Passing Arguments

```bash
# Pass arguments to WASM module
wasmz program.wasm --args "arg1 arg2 'arg with spaces'"
```

### Environment Variables

Environment variables are automatically inherited from the host process.

## Zig API Integration

```zig
const wasi = @import("wasi").preview1;

// Create WASI host
var wasi_host = wasi.Host.init(allocator);
defer wasi_host.deinit();

// Set arguments
try wasi_host.setArgs(&[_][]const u8{
    "program.wasm",
    "--verbose",
    "input.txt",
});

// Set environment variables
try wasi_host.setEnv("MY_VAR", "value");

// Pre-open directory
try wasi_host.preopenDir("/data", "/data");

// Add to linker
var linker = wasmz.Linker.empty;
try wasi_host.addToLinker(&linker, allocator);
```

## Pre-opened Directories

WASI uses pre-opened directories for filesystem access. By default:

- `/` is pre-opened as the current working directory
- Additional directories can be pre-opened via the API

```zig
// Pre-open specific directories
try wasi_host.preopenDir("/tmp", "/tmp");
try wasi_host.preopenDir("/home/user/data", "/data");
```

## Exit Code

When a WASM module calls `proc_exit`, the exit code is returned:

```zig
const result = try instance.call("_start", &.{});
if (result.trap) |trap| {
    if (trap.code == .Exit) {
        const exit_code = trap.exit_code;
        // Handle exit code
    }
}
```

## Exit Callback

Register a callback for `proc_exit`:

```zig
fn onExit(code: u32, ctx: ?*anyopaque) void {
    std.debug.print("Module exited with code {d}\n", .{code});
}

wasi_host.setOnExit(onExit, &my_context);
```

## Linking a native host

With the [native SDK](installation.md#native-sdk), link both WASI and the
engine. In Preview 1, create a `wasmz_wasi_host_t`, configure arguments and
preopens, then call `wasmz_linker_add_wasi(linker, host)` before
`wasmz_instance_new_with_linker`. Keep the host alive while callbacks can run.
For embedding, set `wasmz_wasi_host_set_return_on_exit(host, 1)` and consult
`wasmz_wasi_host_exit_code` after an exit. See `tests/capi/preview1.c`.

In Preview 2 use `wasmz_component_instantiate` with an explicit WASI host.
The engine-only entry point accepts components without host imports. Existing
combined-library clients can keep their current symbol names and call sequence.

## Preview 2

The CLI detects the binary header. Components use a separate linker and
resource table. The pinned WASI 0.2.12 WIT covers CLI, clocks, filesystem,
HTTP, I/O, random and sockets. Imports from 0.2.0 through 0.2.12 must match
the member's introduction version, signature and resource identities.
Experimental members and Preview 3 are outside this contract. Running
components needs no adapter or external runtime. A bare Preview 1 module
still follows the Preview 1 execution path.

### Commands and permissions

```sh
wasmz tests/wasi/preview2/command.wasm --args "foo bar"
wasmz tests/wasi/preview2/filesystem.wasm --dir-ro "$PWD::/sandbox" --args read
wasmz tests/wasi/preview2/proxy.wasm --serve 127.0.0.1:8080
```

The filesystem example expects a file named `data` in the current directory.
Command success and failure return 0 and 1. Explicit `exit-with-code` preserves
the supplied status. A component without a command lists its exports by default.

| Option | Grant |
| --- | --- |
| `--env KEY=value` | One environment entry |
| `--cwd /sandbox` | Initial directory string only |
| `--dir-ro HOST::GUEST`, `--dir HOST::GUEST` | Read-only or writable preopen |
| `--allow-dns` | Guest name lookup |
| `--allow-connect`, `--allow-listen` | Guest socket connections or listening |
| `--allow-http` | Outbound HTTP and HTTPS, including resolution for those requests |
| `--http-ca-file FILE` | Alternate trust bundle for HTTPS |
| `--serve IP:PORT` | Host listener for incoming HTTP requests |

No environment, directories or guest network grants are inherited. Treat
outbound HTTP as access to hosts reachable from the embedding process,
including local services. The proxy has EOF on stdin and handles successive
requests with isolated instances, up to 16 connections at a time. It closes
each connection after the response. The native network and filesystem tests
target Linux. Socket operations use Linux system calls. The wasm32-wasi and
freestanding build targets do not imply native host capabilities.

### Zig

Import the build modules `wasmz` and `wasi`. Given an allocator, an Io,
an engine and component bytes, a command can run as follows.

```zig
const c = try wasmz.Component.compile(engine, bytes);
defer c.deinit();
var host = wasi.preview2.Host.init(allocator, io);
defer host.deinit();
try host.setArgs(&.{ "command", "abc" });
var linker: wasmz.ComponentLinker = .{};
host.addToLinker(&linker);
var diag: wasmz.component.linker.Diagnostic = .{};
const inst = try wasmz.ComponentInstance.init(allocator, io, c, linker, &diag);
defer inst.deinit();
const status = try wasi.preview2.runCommand(inst);
return status;
```

For a proxy, call `try wasi.preview2.handleHttp(inst, request, response)`.
Supply the request input stream and the response start, output and finish
callbacks. Keep the callback contexts alive for the entire call.

### C

Include `wasmz.h`. This example assumes a valid engine and a configured host
from `wasmz_wasi2_host_new()`. The caller owns the returned error and releases
it with `wasmz_error_delete`. Inspect the status only on success.

```c
wasmz_error_t *run(wasmz_engine_t *engine, wasmz_wasi2_host_t *host,
                   const uint8_t *bytes, size_t size, uint8_t *status) {
    wasmz_component_t *component;
    wasmz_component_instance_t *instance;
    wasmz_error_t *err = wasmz_component_new(engine, bytes, size, &component);
    if (err) return err;
    err = wasmz_component_instantiate(component, host, &instance);
    wasmz_component_delete(component);
    if (err) return err;
    err = wasmz_component_run_command(instance, status);
    wasmz_component_instance_delete(instance);
    return err;
}
```

Configure preopens and permissions before instantiation. Delete the host with
`wasmz_wasi2_host_delete`. Instances retain the compiled component and copy
configuration. Stdio callback tables and contexts must outlive every instance
using them. For HTTP pass a `wasmz_wasi2_http_t` to
`wasmz_component_handle_http`. Callback buffers are borrowed for one callback.
Copy any data you keep and avoid re-entering the instance.

### Rust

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

### Reproducing the checks

Use Zig 0.17, Rust with both wasm32-wasip1 and wasm32-wasip2, wasm-tools
1.264.0 and the Wasmtime 52.0.0 command adapter. Set `WASI_ADAPTER` to the
absolute path of `wasi_snapshot_preview1.command.wasm`. Install test dependencies
and cache the locked Rust dependencies before running offline.

```sh
cargo run --offline --locked --manifest-path scripts/wasi-bindgen/Cargo.toml -- --check
sh tests/wasi/preview2/build.sh
zig build clib
zig build
python3 tests/wasi/preview2/compare.py
python3 scripts/component-spec.py /path/to/wasm-tools-1.264.0/tests/cli/component-model
scripts/wasi-coverage.sh
scripts/wasi-coverage.sh --shared
```

The spec runner checks default binary component validation cases from the
upstream WAST files. The coverage script records calls during Zig, C and CLI
tests and checks the operation set against the generated bindings.
