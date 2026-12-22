const std = @import("std");
const testing = std.testing;
const Engine = @import("../engine/root.zig").Engine;
const Component = @import("plan.zig").Component;
const Diagnostic = @import("parser.zig").Diagnostic;
const hdr = "\x00asm\x0d\x00\x01\x00";

test "compile complete Rust command graphs including adapter, fixups and nested exports" {
    const engine = try Engine.init(testing.allocator, .{});
    defer engine.deinit();
    for ([_][]const u8{ "tests/wasi/preview2/command.wasm", "tests/wasi/preview2/adapted.wasm" }) |path| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1024 * 1024));
        var diag: Diagnostic = .{};
        const c = blk: {
            defer testing.allocator.free(bytes);
            break :blk Component.compileWithDiagnostic(engine, bytes, &diag) catch |err| {
                std.debug.print("{s}: compile error at 0x{x} depth {d}\n", .{ path, diag.offset, diag.depth });
                return err;
            };
        };
        const copy = c.retain();
        c.deinit();
        defer copy.deinit();
        try testing.expect(copy.imports().count() >= 10);
        try testing.expectEqual(1, copy.exports().count());
        const run = copy.exports().values()[0].instance.get("run").?.func;
        try testing.expect(run.source == .lift);
        try testing.expectEqual(0, run.signature.params.len);
        try testing.expect(run.signature.result.?.* == .result);
        try testing.expect(copy.handle.value.core_instances >= 3);
        try testing.expect(copy.handle.value.host_functions > 10);
    }
}

test "validation rejects bad alias, value type, handle, start and nested capture" {
    const engine = try Engine.init(testing.allocator, .{});
    defer engine.deinit();
    try testing.expectError(error.InvalidComponentIndex, Component.compile(engine, hdr ++ "\x06\x05\x01\x03\x02\x00\x00"));
    try testing.expectError(error.InvalidComponentIndex, Component.compile(engine, hdr ++ "\x07\x03\x01\x70\x00"));
    try testing.expectError(error.ExpectedResource, Component.compile(engine, hdr ++ "\x07\x04\x02\x79\x68\x00"));
    try testing.expectError(error.InvalidComponentIndex, Component.compile(engine, hdr ++ "\x09\x03\x00\x00\x00"));
    var diag: Diagnostic = .{};
    try testing.expectError(error.InvalidOuterAlias, Component.compileWithDiagnostic(engine, hdr ++ "\x04\x0f" ++ hdr ++ "\x06\x05\x01\x03\x02\x02\x00", &diag));
    try testing.expectEqual(1, diag.depth);
    try testing.expectEqual(21, diag.offset);
}
