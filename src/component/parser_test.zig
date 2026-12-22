const std = @import("std");
const testing = std.testing;
const parser = @import("parser.zig");
const header = "\x00asm\x0d\x00\x01\x00";

test "distinguish core, component and invalid headers" {
    try testing.expectEqual(.core, try parser.detect("\x00asm\x01\x00\x00\x00"));
    try testing.expectEqual(.component, try parser.detect(header));
    try testing.expectError(error.TruncatedHeader, parser.detect(header[0..7]));
    try testing.expectError(error.BadMagicNumber, parser.detect("abcdefgh"));
    try testing.expectError(error.BadVersionNumber, parser.detect("\x00asm\x0d\x00\x00\x00"));
}

test "reject malformed section lengths, counts, canonical options and nested components" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: parser.Diagnostic = .{};
    try testing.expectError(error.InvalidLeb, parser.parse(a, header ++ "\x07\xff\xff\xff\xff\x10", &diag));
    try testing.expectError(error.UnexpectedEnd, parser.parse(a, header ++ "\x07\x01\x01", &diag));
    try testing.expectError(error.TrailingData, parser.parse(a, header ++ "\x07\x02\x00\x01", &diag));
    try testing.expectError(error.InvalidOption, parser.parse(a, header ++ "\x08\x07\x01\x01\x00\x00\x02\x00\x01", &diag));
    try testing.expectError(error.InvalidName, parser.parse(a, header ++ "\x00\x02\x01\xff", &diag));
    try testing.expectError(error.DuplicateStart, parser.parse(a, header ++ "\x09\x03\x00\x00\x00\x09\x03\x00\x00\x00", &diag));
    try testing.expectError(error.InvalidSection, parser.parse(a, header ++ "\x04\x0a" ++ header ++ "\xff\x00", &diag));
    try testing.expectEqual(1, diag.depth);
    try testing.expectEqual(10, diag.path[0]);
}

test "decode core function and module type declarations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: parser.Diagnostic = .{};
    const items = try parser.parse(arena.allocator(), header ++ "\x03\x10\x02\x60\x01\x7f\x00\x50\x02\x01\x60\x00\x00\x03\x01f\x00\x00", &diag);
    try testing.expectEqualSlices(u8, "\x7f", items[0].data.core_type.func.params);
    const exp = items[1].data.core_type.module[1].export_item;
    try testing.expectEqualStrings("f", exp.name);
    try testing.expectEqual(0, exp.ty.func);
}

test "decode Rust wasip2 and Preview 1 adapter component graphs" {
    for ([_][]const u8{ "tests/wasi/preview2/command.wasm", "tests/wasi/preview2/adapted.wasm" }) |path| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1024 * 1024));
        var diag: parser.Diagnostic = .{};
        const items = parser.parse(a, bytes, &diag) catch |err| {
            std.debug.print("{s} at 0x{x} depth {d}\n", .{ path, diag.offset, diag.depth });
            return err;
        };
        var modules: usize = 0;
        var lowers: usize = 0;
        var run = false;
        for (items) |item| switch (item.data) {
            .module => modules += 1,
            .canonical => |c| lowers += @intFromBool(c.kind == .lower),
            .export_item => |e| if (std.mem.startsWith(u8, e.item.name, "wasi:cli/run@0.2.")) {
                try testing.expectEqual(.instance, e.item.ref.sort);
                run = true;
            },
            else => {},
        };
        try testing.expect(modules >= 3 and lowers > 0 and run);
    }
}
