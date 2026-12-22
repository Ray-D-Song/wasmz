# wasmz

<div align="center">
    <img src="imgs/logo.svg" width="60px">
</div>

A WebAssembly runtime written in [Zig](https://ziglang.org/), designed to be fast, compact, and easy to embed.

## Performance

In my benchmarks, **wasmz** is currently the fastest WebAssembly interpreter I have tested.

- Benchmark report: [https://ray-d-song.github.io/wasmz/bench.html](https://ray-d-song.github.io/wasmz/bench.html)
- Full docs: [https://ray-d-song.github.io/wasmz/](https://ray-d-song.github.io/wasmz/)

The benchmark chapter also includes notes on the parser and interpreter optimizations used in wasmz.

If you find workloads where wasmz has a clear disadvantage, please let me know. I will do my best to optimize them :)

### Real-World Tested

Validated with production WASM workloads:
- **esbuild** - JavaScript bundler compiled to WASM
- **QuickJS** - Lightweight JavaScript engine compiled to WASM
- **SQLite** - Database engine compiled to WASM

## Features

### WebAssembly Support

- **MVP** - All core instructions and validation rules
- **Multi-value** - Functions and blocks with multiple return values
- **Bulk operations** - Memory and table bulk operations
- **Sign-extension** - Sign-extension instructions
- **GC** - Structs, arrays, and reference types with automatic memory management
- **SIMD** - 128-bit vector operations
- **Exception Handling** - Both legacy and new proposal formats
- **Threading** - Shared memory and atomic operations

### WASI Preview 1

Full implementation including:
- File system operations
- Socket operations
- Environment variables and arguments
- Random number generation
- Process control
- Clock and time operations

### WASI Preview 2

Run a binary component directly with `wasmz command.wasm --args "abc"` or serve
a proxy with `wasmz proxy.wasm --serve 127.0.0.1:8080`. Native Linux supports
the seven stable WASI interface groups from 0.2.0 through 0.2.12, subject to
signature and resource compatibility. Directories, environment variables and
outbound network access require explicit grants. See the [embedding and
permissions guide](docs/src/wasi.md#preview-2) for Zig, C and Rust.

## Quick Start

```bash
# Install from the latest release
curl -fsSL https://raw.githubusercontent.com/Ray-D-Song/wasmz/main/scripts/install.sh | bash

# Run a WASM file
wasmz module.wasm

# Call a function with arguments
wasmz module.wasm add 3 4
# Output: 7
```

## Installation

### Install from Release

Linux / macOS:

```bash
curl -fsSL https://raw.githubusercontent.com/Ray-D-Song/wasmz/main/scripts/install.sh | bash
```

Windows:

```powershell
powershell -ExecutionPolicy Bypass -c "iwr https://raw.githubusercontent.com/Ray-D-Song/wasmz/main/scripts/install.ps1 -UseBasicParsing | iex"
```

By default, these install to:
- `~/.local/bin/wasmz` on Linux / macOS
- `%LOCALAPPDATA%\wasmz\bin\wasmz.exe` on Windows

## CLI Usage

```bash
# List exported functions
wasmz module.wasm

# Call a function
wasmz module.wasm add 3 4

# Run _start with WASI arguments
wasmz program.wasm --args "--verbose --output=result.txt"

# Reactor mode (call _initialize first)
wasmz library.wasm --reactor --func process

# Memory statistics
wasmz program.wasm --mem-stats
```

### Prerequisites

- **Zig 0.17.1** - Download from [ziglang.org](https://ziglang.org/download/)
- **Git** - For cloning the repository
- **make** - For build commands

### Build from Source

```bash
git clone https://github.com/Ray-D-Song/wasmz.git
cd wasmz
make build
```

### Build Commands

| Command | Description |
|---------|-------------|
| `make build` | ReleaseSafe build (recommended) |
| `make build-debug` | Debug build (unoptimized) |
| `make release` | ReleaseFast build (maximum performance) |
| `make test` | Run all unit tests |
| `make install` | Install to `~/.local/bin` |
| `make uninstall` | Remove `~/.local/bin/wasmz` |

## Zig API

```zig
const std = @import("std");
const wasmz = @import("wasmz");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var engine = try wasmz.Engine.init(allocator, .{});
    defer engine.deinit();

    const bytes = try std.fs.cwd().readFileAlloc(allocator, "module.wasm", 1024 * 1024);
    defer allocator.free(bytes);

    var module = try wasmz.Module.compile(engine, bytes);
    defer module.deinit();

    var store = try wasmz.Store.init(allocator, engine);
    defer store.deinit();

    var instance = try wasmz.Instance.init(&store, module, .empty);
    defer instance.deinit();

    const result = try instance.call("add", &.{ .{ .i32 = 1 }, .{ .i32 = 2 } });
    std.debug.print("Result: {d}\n", .{result.ok.?.readAs(i32)});
}
```

## C API

For a pure Core Wasm or Component Model application, link `wasmz-engine`.
For Preview 1 or Preview 2, also link `wasmz-wasi`. The [SDK packages](https://github.com/Ray-D-Song/wasmz/releases)
include headers, libraries, C examples and a dynamically linked CLI. The regular
CLI downloads remain self-contained.

```bash
zig build sdk -Doptimize=safe --prefix zig-out/sdk
zig-out/sdk/bin/wasmz tests/wasi/preview2/command.wasm --args sdk
```

See [SDK installation](docs/src/installation.md#native-sdk) and
[linking examples](docs/src/c-api.md#split-libraries). Existing clients can
keep using the combined library with the following command.

```bash
make clib
```

Output:
- `zig-out/lib/libwasmz.{so,dylib,dll}`
- `zig-out/include/{wasmz.h,wasmz_engine.h,wasmz_wasi.h}`

## Documentation

Full documentation is available online at [https://ray-d-song.github.io/wasmz/](https://ray-d-song.github.io/wasmz/).

Source files live under [`docs/src`](docs/src), including:

- [Introduction](docs/src/introduction.md)
- [Benchmark Report](docs/src/bench.md)
- [Installation](docs/src/installation.md)
- [CLI Usage](docs/src/cli-usage.md)
- [Zig API](docs/src/zig-api/README.md)
- [C API](docs/src/c-api.md)
- [WASI Support](docs/src/wasi.md)
- [Architecture](docs/src/architecture/README.md)

## License

MIT License - see [LICENSE](LICENSE) file for details.
