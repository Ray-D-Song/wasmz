const std = @import("std");
const testing = std.testing;
const wasmz = @import("wasmz");
const p2 = @import("root.zig");
const Diagnostic = wasmz.component.linker.Diagnostic;

fn load(path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1024 * 1024));
}

test "official command and proxy worlds cover every stable operation" {
    const engine = try wasmz.Engine.init(testing.allocator, .{});
    defer engine.deinit();
    const linker = wasmz.ComponentLinker{ .resolver = p2.resolveImport };
    var seen: [p2.bindings.functions.len]bool = @splat(false);
    inline for (.{ "command", "proxy" }, .{ p2.bindings.Op.cli_run_run, p2.bindings.Op.http_incoming_handler_handle }) |world, op| {
        const bytes = try load("tests/wasi/preview2/" ++ world ++ "-contract.wasm");
        defer testing.allocator.free(bytes);
        const c = try wasmz.Component.compile(engine, bytes);
        defer c.deinit();
        var diag: Diagnostic = .{};
        const ids = linker.link(testing.allocator, c, &diag) catch |err| {
            std.debug.print("{s}: {s}#{s}\n", .{ world, diag.interface, diag.member });
            return err;
        };
        defer testing.allocator.free(ids);
        for (ids) |id| seen[id] = true;
        _ = try p2.findExport(c, op);
        seen[@backingInt(op)] = true;
    }
    for (seen, p2.bindings.functions) |found, f| {
        if (!found) std.debug.print("not covered: {s}\n", .{@tagName(f.op)});
        try testing.expect(found);
    }
    try testing.expectError(error.UnsupportedVersion, p2.resolveImport("wasi:http/types@0.2.0", "field-name"));
    _ = try p2.resolveImport("wasi:http/types@0.2.1", "field-name");
}

test "link complete WASI signatures for real command and adapter graphs" {
    const engine = try wasmz.Engine.init(testing.allocator, .{});
    defer engine.deinit();
    const linker = wasmz.ComponentLinker{ .resolver = p2.resolveImport };
    for ([_][]const u8{ "tests/wasi/preview2/command.wasm", "tests/wasi/preview2/adapted.wasm" }) |path| {
        const bytes = try load(path);
        defer testing.allocator.free(bytes);
        const c = try wasmz.Component.compile(engine, bytes);
        defer c.deinit();
        var diag: Diagnostic = .{};
        const ids = linker.link(testing.allocator, c, &diag) catch |err| {
            std.debug.print("{s}: {s}#{s}\n", .{ path, diag.interface, diag.member });
            return err;
        };
        defer testing.allocator.free(ids);
        const has = struct {
            fn op(list: []const u32, operation: p2.bindings.Op) bool {
                return std.mem.indexOfScalar(u32, list, @backingInt(operation)) != null;
            }
        }.op;
        try testing.expect(has(ids, .cli_environment_get_arguments));
        try testing.expect(has(ids, .cli_stdout_get_stdout));
        try testing.expect(has(ids, .io_streams_method_output_stream_write));
        _ = try p2.findExport(c, .cli_run_run);
        try testing.expectError(error.MissingComponentExport, p2.findExport(c, .http_incoming_handler_handle));
        try testing.expectError(error.MissingComponentImport, (wasmz.ComponentLinker{}).link(testing.allocator, c, &diag));
        try testing.expectEqualStrings(c.imports().keys()[0], diag.interface);
    }
}

test "a mismatched component import reports interface and member" {
    const engine = try wasmz.Engine.init(testing.allocator, .{});
    defer engine.deinit();
    const bytes = try load("tests/wasi/preview2/command.wasm");
    defer testing.allocator.free(bytes);
    const needle = "contents";
    const index = std.mem.indexOf(u8, bytes, needle).?;
    @memcpy(bytes[index..][0..needle.len], "replaced");
    const c = try wasmz.Component.compile(engine, bytes);
    defer c.deinit();
    const linker = wasmz.ComponentLinker{ .resolver = p2.resolveImport };
    var diag: Diagnostic = .{};
    try testing.expectError(error.SignatureMismatch, linker.link(testing.allocator, c, &diag));
    try testing.expectEqualStrings("wasi:io/streams@0.2.9", diag.interface);
    try testing.expectEqualStrings("[method]output-stream.write", diag.member);
}
