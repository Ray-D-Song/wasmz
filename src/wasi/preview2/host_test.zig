const std = @import("std");
const t = std.testing;
const wasmz = @import("wasmz");
const p2 = @import("root.zig");
const V = wasmz.component.Value;
const State = @import("host.zig").State;

const Buffer = struct {
    bytes: [1024]u8 = undefined,
    len: usize = 0,
    pos: usize = 0,
    available: usize = 1024,
    fail: bool = false,

    fn write(ctx: ?*anyopaque, data: []const u8) !void {
        const b: *Buffer = @ptrCast(@alignCast(ctx.?));
        if (b.fail or b.len + data.len > b.bytes.len) return error.Io;
        @memcpy(b.bytes[b.len..][0..data.len], data);
        b.len += data.len;
    }

    fn capacity(ctx: ?*anyopaque) !usize {
        const b: *Buffer = @ptrCast(@alignCast(ctx.?));
        return b.available;
    }

    fn read(ctx: ?*anyopaque, out: []u8) !usize {
        const b: *Buffer = @ptrCast(@alignCast(ctx.?));
        if (b.pos == b.len) return error.EndOfStream;
        const n = @min(out.len, b.len - b.pos);
        @memcpy(out[0..n], b.bytes[b.pos..][0..n]);
        b.pos += n;
        return n;
    }
};

fn run(path: []const u8, args: []const []const u8, expected: []const u8, code: u8) !void {
    const engine = try wasmz.Engine.init(t.allocator, .{});
    defer engine.deinit();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(t.io, path, t.allocator, .limited(1024 * 1024));
    defer t.allocator.free(bytes);
    const c = try wasmz.Component.compile(engine, bytes);
    defer c.deinit();
    var output = Buffer{};
    var diag: wasmz.component.linker.Diagnostic = .{};
    const inst = blk: {
        var cfg = p2.Host.init(t.allocator, t.io);
        defer cfg.deinit();
        try cfg.setArgs(args);
        cfg.setStdout(.{ .ctx = &output, .write_fn = Buffer.write });
        var linker: wasmz.ComponentLinker = .{};
        cfg.addToLinker(&linker);
        break :blk try wasmz.ComponentInstance.init(t.allocator, t.io, c, linker, &diag);
    };
    defer inst.deinit();
    const status = p2.runCommand(inst) catch |err| {
        if (inst.trap) |trap| {
            const detail = try trap.allocPrint(t.allocator);
            defer t.allocator.free(detail);
            std.debug.print("{s}: {s}\n", .{ path, detail });
        }
        return err;
    };
    try t.expectEqual(code, status);
    try t.expectEqualStrings(expected, output.bytes[0..output.len]);
}

test "native and adapted commands execute in wasmz with copied arguments, stdout and exit status" {
    for ([_][]const u8{ "tests/wasi/preview2/adapted.wasm", "tests/wasi/preview2/command.wasm" }) |path| {
        try run(path, &.{ "cmd", "foo", "bar" }, "hello: foo,bar\n", 0);
        try run(path, &.{ "cmd", "exit" }, "hello: exit\n", 1);
    }
}

test "exit-with-code terminates only the component with its exact status" {
    try run("tests/wasi/preview2/exit-code.wasm", &.{}, "", 7);
}

fn state(cfg: *p2.Host) !*State {
    return @ptrCast(@alignCast(try State.create(cfg, t.allocator)));
}

fn ok(value: V) !V {
    try t.expectEqual(@as(u32, 0), value.tagged.tag);
    return if (value.tagged.payload) |p| p.* else .unit;
}

fn closed(value: V) !void {
    try t.expectEqual(@as(u32, 1), value.tagged.tag);
    try t.expectEqual(@as(u32, 1), value.tagged.payload.?.tagged.tag);
}

test "isolated command configuration copies environment and exposes explicit terminals" {
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    const empty = try state(&cfg);
    defer State.destroy(empty);
    try cfg.setArgs(&.{ "cmd", "arg" });
    try cfg.setEnv(&.{.{ .key = "KEY", .value = "value" }});
    try cfg.setInitialCwd("/sandbox");
    cfg.stdin.terminal = true;
    cfg.stdout.terminal = true;
    cfg.stderr.terminal = true;
    const copy = try state(&cfg);
    defer State.destroy(copy);
    try cfg.setArgs(&.{});
    try cfg.setEnv(&.{});
    try cfg.setInitialCwd(null);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(usize, 0), (try empty.call(a, .cli_environment_get_arguments, &.{})).items.len);
    try t.expectEqual(@as(usize, 0), (try empty.call(a, .cli_environment_get_environment, &.{})).items.len);
    try t.expectEqual(@as(u32, 0), (try empty.call(a, .cli_environment_initial_cwd, &.{})).tagged.tag);
    try t.expectEqualStrings("arg", (try copy.call(a, .cli_environment_get_arguments, &.{})).items[1].bytes);
    const env = (try copy.call(a, .cli_environment_get_environment, &.{})).items[0].items;
    try t.expectEqualStrings("KEY", env[0].bytes);
    try t.expectEqualStrings("value", env[1].bytes);
    try t.expectEqualStrings("/sandbox", (try copy.call(a, .cli_environment_initial_cwd, &.{})).tagged.payload.?.bytes);
    for ([_]p2.bindings.Op{ .cli_terminal_stdin_get_terminal_stdin, .cli_terminal_stdout_get_terminal_stdout, .cli_terminal_stderr_get_terminal_stderr }) |op| {
        try t.expectEqual(@as(u32, 0), (try empty.call(a, op, &.{})).tagged.tag);
        const terminal = (try copy.call(a, op, &.{})).tagged.payload.?.handle;
        try State.drop(copy, terminal);
        try t.expectError(error.InvalidHandle, State.drop(copy, terminal));
    }
    const input = try empty.call(a, .cli_stdin_get_stdin, &.{});
    try closed(try empty.call(a, .io_streams_method_input_stream_blocking_read, &.{ input, V.num(1) }));
    try t.expectError(error.WasiExit, empty.call(a, .cli_exit_exit, &.{V.tag(1)}));
    try t.expectEqual(@as(?u8, 1), empty.exit_code);
    try t.expectEqual(@as(?u8, null), copy.exit_code);
}

test "output permits backpressure zeroes flush and stream errors" {
    var buffer = Buffer{ .available = 3 };
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    cfg.setStdout(.{ .ctx = &buffer, .write_fn = Buffer.write, .capacity_fn = Buffer.capacity });
    const s = try state(&cfg);
    defer State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try s.call(a, .cli_stdout_get_stdout, &.{});
    const ready = try s.call(a, .io_streams_method_output_stream_subscribe, &.{out});
    try t.expectError(error.ResourceHasChildren, State.drop(s, out.handle));
    try t.expectError(error.MissingWritePermit, s.call(a, .io_streams_method_output_stream_write, &.{ out, V.string("x") }));
    try t.expectEqual(@as(u64, 3), (try ok(try s.call(a, .io_streams_method_output_stream_check_write, &.{out}))).number);
    try t.expectError(error.WritePermitExceeded, s.call(a, .io_streams_method_output_stream_write, &.{ out, V.string("abcd") }));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_write, &.{ out, V.string("abc") }));
    try t.expectError(error.MissingWritePermit, s.call(a, .io_streams_method_output_stream_write, &.{ out, V.string("x") }));
    buffer.available = 0;
    try t.expectEqual(@as(u64, 0), (try s.call(a, .io_poll_method_pollable_ready, &.{ready})).number);
    try t.expectEqual(@as(u64, 0), (try ok(try s.call(a, .io_streams_method_output_stream_check_write, &.{out}))).number);
    buffer.available = 3;
    _ = try ok(try s.call(a, .io_streams_method_output_stream_check_write, &.{out}));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_write_zeroes, &.{ out, V.num(2) }));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_blocking_write_and_flush, &.{ out, V.string("defg") }));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_blocking_write_zeroes_and_flush, &.{ out, V.num(1) }));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_flush, &.{out}));
    _ = try ok(try s.call(a, .io_streams_method_output_stream_blocking_flush, &.{out}));
    try t.expectEqualStrings("abc\x00\x00defg\x00", buffer.bytes[0..buffer.len]);
    buffer.fail = true;
    const failed = try s.call(a, .io_streams_method_output_stream_blocking_write_and_flush, &.{ out, V.string("x") });
    try t.expectEqual(@as(u32, 1), failed.tagged.tag);
    const detail = failed.tagged.payload.?.tagged.payload.?.*;
    try t.expectEqualStrings("Io", (try s.call(a, .io_error_method_error_to_debug_string, &.{detail})).bytes);
    try closed(try s.call(a, .io_streams_method_output_stream_check_write, &.{out}));
    try closed(try s.call(a, .io_streams_method_output_stream_write, &.{ out, V.string("x") }));
    try t.expectEqual(@as(u64, 1), (try s.call(a, .io_poll_method_pollable_ready, &.{ready})).number);
    try State.drop(s, detail.handle);
    try State.drop(s, ready.handle);
    try State.drop(s, out.handle);
}

test "input read skip splice EOF and poll preserve stream lifetimes" {
    var input = Buffer{};
    try Buffer.write(&input, "abcdefgh");
    var output = Buffer{};
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    cfg.setStdin(.{ .ctx = &input, .read_fn = Buffer.read });
    cfg.setStderr(.{ .ctx = &output, .write_fn = Buffer.write });
    const s = try state(&cfg);
    defer State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const in = try s.call(a, .cli_stdin_get_stdin, &.{});
    const out = try s.call(a, .cli_stderr_get_stderr, &.{});
    const ready = try s.call(a, .io_streams_method_input_stream_subscribe, &.{in});
    try t.expectError(error.ResourceHasChildren, State.drop(s, in.handle));
    try t.expectEqualStrings("", (try ok(try s.call(a, .io_streams_method_input_stream_blocking_read, &.{ in, V.num(0) }))).bytes);
    try t.expectEqualStrings("ab", (try ok(try s.call(a, .io_streams_method_input_stream_read, &.{ in, V.num(2) }))).bytes);
    try t.expectEqual(@as(u64, 1), (try ok(try s.call(a, .io_streams_method_input_stream_skip, &.{ in, V.num(1) }))).number);
    try t.expectEqual(@as(u64, 1), (try ok(try s.call(a, .io_streams_method_input_stream_blocking_skip, &.{ in, V.num(1) }))).number);
    try t.expectEqual(@as(u64, 2), (try ok(try s.call(a, .io_streams_method_output_stream_splice, &.{ out, in, V.num(2) }))).number);
    try t.expectEqual(@as(u64, 2), (try ok(try s.call(a, .io_streams_method_output_stream_blocking_splice, &.{ out, in, V.num(20) }))).number);
    try t.expectEqualStrings("efgh", output.bytes[0..output.len]);
    try closed(try s.call(a, .io_streams_method_input_stream_blocking_read, &.{ in, V.num(1) }));
    try closed(try s.call(a, .io_streams_method_input_stream_read, &.{ in, V.num(0) }));
    const list = try V.sequence(a, &.{ ready, ready });
    const polled = try s.call(a, .io_poll_poll, &.{list});
    try t.expectEqual(@as(usize, 2), polled.items.len);
    try t.expectEqual(@as(u64, 0), polled.items[0].number);
    try t.expectEqual(@as(u64, 1), polled.items[1].number);
    try t.expectError(error.InvalidPollList, s.call(a, .io_poll_poll, &.{.{ .items = &.{} }}));
    try State.drop(s, ready.handle);
    try State.drop(s, in.handle);
}

test "poll readiness retains asynchronous flush failures" {
    const F = struct {
        calls: usize = 0,
        fn flush(raw: ?*anyopaque) !void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.calls += 1;
            if (self.calls == 1) return error.WouldBlock;
            if (self.calls == 2) return error.InputOutput;
        }
    };
    var flush = F{};
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    cfg.setStdout(.{ .ctx = &flush, .flush_fn = F.flush });
    const s = try state(&cfg);
    defer State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try s.call(a, .cli_stdout_get_stdout, &.{});
    const ready = try s.call(a, .io_streams_method_output_stream_subscribe, &.{out});
    _ = try ok(try s.call(a, .io_streams_method_output_stream_flush, &.{out}));
    try t.expectEqual(@as(u64, 1), (try s.call(a, .io_poll_method_pollable_ready, &.{ready})).number);
    const failed = try s.call(a, .io_streams_method_output_stream_check_write, &.{out});
    try t.expectEqual(@as(u32, 1), failed.tagged.tag);
    try t.expectEqual(@as(u32, 0), failed.tagged.payload.?.tagged.tag);
    try t.expectEqual(@as(usize, 2), flush.calls);
}

test "clock subscriptions and random APIs honor their contracts" {
    const C = struct {
        fn now(_: ?*anyopaque) u64 {
            return 12_000_000_034;
        }
    };
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    cfg.clocks.realtime = .{ .now_fn = C.now, .resolution_ns = 5 };
    const s = try state(&cfg);
    defer State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const time = try s.call(a, .clocks_wall_clock_now, &.{});
    try t.expectEqual(@as(u64, 12), time.items[0].number);
    try t.expectEqual(@as(u64, 34), time.items[1].number);
    try t.expectEqual(@as(u64, 5), (try s.call(a, .clocks_wall_clock_resolution, &.{})).items[1].number);
    const before = (try s.call(a, .clocks_monotonic_clock_now, &.{})).number;
    try t.expect((try s.call(a, .clocks_monotonic_clock_resolution, &.{})).number > 0);
    const duration = try s.call(a, .clocks_monotonic_clock_subscribe_duration, &.{V.num(std.time.ns_per_ms)});
    _ = try s.call(a, .io_poll_method_pollable_block, &.{duration});
    try t.expect((try s.call(a, .clocks_monotonic_clock_now, &.{})).number >= before + std.time.ns_per_ms);
    const instant = try s.call(a, .clocks_monotonic_clock_subscribe_instant, &.{V.num(before)});
    try t.expectEqual(@as(u64, 1), (try s.call(a, .io_poll_method_pollable_ready, &.{instant})).number);
    const seed = try s.call(a, .random_insecure_seed_insecure_seed, &.{});
    const again = try s.call(a, .random_insecure_seed_insecure_seed, &.{});
    try t.expectEqual(seed.items[0].number, again.items[0].number);
    try t.expectEqual(seed.items[1].number, again.items[1].number);
    for ([_]p2.bindings.Op{ .random_random_get_random_bytes, .random_insecure_get_insecure_random_bytes }) |op| {
        try t.expectEqual(@as(usize, 0), (try s.call(a, op, &.{V.num(0)})).bytes.len);
        try t.expectEqual(@as(usize, 32), (try s.call(a, op, &.{V.num(32)})).bytes.len);
        try t.expectError(error.ComponentLimitExceeded, s.call(a, op, &.{V.num(std.math.maxInt(u64))}));
    }
    _ = try s.call(a, .random_random_get_random_u64, &.{});
    _ = try s.call(a, .random_insecure_get_insecure_random_u64, &.{});
}

test "HTTP error extraction distinguishes incomplete streams from unrelated I/O" {
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    const s = try state(&cfg);
    defer State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const unrelated = try s.add(.{ .io_error = .{ .cause = error.Io } }, null);
    const failure = try s.add(.{ .io_error = .{ .cause = error.HttpReadFailed } }, null);
    const none = try s.call(arena.allocator(), .http_types_http_error_code, &.{unrelated});
    try t.expectEqual(0, none.tagged.tag);
    const some = try s.call(arena.allocator(), .http_types_http_error_code, &.{failure});
    try t.expectEqual(1, some.tagged.tag);
    try t.expectEqual(25, some.tagged.payload.?.tagged.tag);
}

test "a Rust proxy serves successive streaming requests without retaining host handles" {
    const engine = try wasmz.Engine.init(t.allocator, .{});
    defer engine.deinit();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(t.io, "tests/wasi/preview2/proxy.wasm", t.allocator, .limited(1024 * 1024));
    defer t.allocator.free(bytes);
    const c = try wasmz.Component.compile(engine, bytes);
    defer c.deinit();
    var cfg = p2.Host.init(t.allocator, t.io);
    defer cfg.deinit();
    var linker: wasmz.ComponentLinker = .{};
    cfg.addToLinker(&linker);
    var diag: wasmz.component.linker.Diagnostic = .{};
    const inst = try wasmz.ComponentInstance.init(t.allocator, t.io, c, linker, &diag);
    defer inst.deinit();
    const Callbacks = struct {
        fn start(ctx: ?*anyopaque, status: u16, headers: []const std.http.Header) !void {
            const active: *wasmz.ComponentInstance = @ptrCast(@alignCast(ctx.?));
            const handler = try p2.findExport(active.component, .http_incoming_handler_handle);
            try t.expectError(error.CannotEnterComponent, active.call(t.allocator, handler, &.{}));
            try t.expectEqual(201, status);
            try t.expectEqualStrings("x-path", headers[0].name);
            try t.expectEqualStrings("/test", headers[0].value);
        }
        fn finish(_: ?*anyopaque, trailers: []const std.http.Header) !void {
            try t.expectEqual(0, trailers.len);
        }
    };
    for (0..3) |_| {
        var input = Buffer{ .len = 3 };
        @memcpy(input.bytes[0..3], "abc");
        var output = Buffer{};
        try p2.handleHttp(inst, .{ .method = "POST", .authority = "localhost", .path = "/test", .input = .{ .ctx = &input, .read_fn = Buffer.read } }, .{ .ctx = inst, .start = Callbacks.start, .output = .{ .ctx = &output, .write_fn = Buffer.write }, .finish = Callbacks.finish });
        try t.expectEqualStrings("echo:abc", output.bytes[0..output.len]);
        try t.expectEqual(0, (try State.from(inst)).entries.count());
    }
}
