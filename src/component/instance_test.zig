const std = @import("std");
const t = std.testing;
const Engine = @import("../engine/root.zig").Engine;
const component = @import("root.zig");

fn load(engine: Engine) !component.Component {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(t.io, "tests/wasi/preview2/composed.wasm", t.allocator, .limited(1024 * 1024));
    defer t.allocator.free(bytes);
    return component.Component.compile(engine, bytes);
}

test "composed component runs start, multivalue direct calls, growth, post-return and traps" {
    const engine = try Engine.init(t.allocator, .{});
    defer engine.deinit();
    const c = try load(engine);
    defer c.deinit();
    var diag: component.linker.Diagnostic = .{};
    const inst = try component.Instance.init(t.allocator, t.io, c, .{}, &diag);
    defer inst.deinit();
    const count = c.exports().get("count").?.func;
    const copy = c.exports().get("copy").?.func;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(1, (try inst.call(a, count, &.{})).number);
    for ([_][]const u8{ "test", "第二次" }, 2..) |text, n| {
        const result = try inst.call(a, copy, &.{component.Value.string(text)});
        try t.expectEqualStrings(text, result.bytes);
        try t.expectEqual(n, (try inst.call(a, count, &.{})).number);
    }
    try t.expectError(error.ComponentTrap, inst.call(a, c.exports().get("fail").?.func, &.{}));
    try t.expect(inst.trap.?.reason == .instruction_trap);
    try t.expectError(error.CannotEnterComponent, inst.call(a, count, &.{}));
}

test "failed partial instantiation releases previously started core instances" {
    const engine = try Engine.init(t.allocator, .{ .mem_limit_bytes = 1024 });
    defer engine.deinit();
    const c = try load(engine);
    defer c.deinit();
    var diag: component.linker.Diagnostic = .{};
    try t.expectError(error.MemoryLimitExceeded, component.Instance.init(t.allocator, t.io, c, .{}, &diag));
}
