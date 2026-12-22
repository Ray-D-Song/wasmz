const std = @import("std");
const testing = std.testing;
const core = @import("core");
const codec = @import("codec.zig");
const T = @import("types.zig").Type;
const Value = codec.Value;

const Heap = struct {
    next: u32 = 32,
    fn alloc(ctx: ?*anyopaque, alignment: u32, size: u32) !u32 {
        const heap: *Heap = @ptrCast(@alignCast(ctx.?));
        const base = try @import("canonical.zig").alignTo(heap.next, alignment);
        heap.next = base + size;
        return base;
    }
};

test "all string encodings copy nested list and result payloads out of guest memory" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ty: T = .{ .result = &.{ .{ .name = "ok", .ty = &.{ .list = &T.prim_string } }, .{ .name = "err", .ty = &T.prim_u64 } } };
    const texts = [_]Value{ Value.string(""), Value.string("cafÉ"), Value.string("中文\u{1d11e}") };
    const input = try Value.payload(a, 0, .{ .items = &texts });
    inline for (.{ .utf8, .utf16, .latin1_utf16 }) |encoding| {
        var bytes: [1024]u8 = @splat(0xaa);
        var mem = core.Memory.initBorrowed(&bytes);
        var heap = Heap{};
        var c = codec.Codec{ .arena = a, .memory = &mem, .context = &heap, .allocate = Heap.alloc, .encoding = encoding };
        try c.lower(&ty, .{ .ptr = 8 }, input);
        const result = try c.lift(&ty, .{ .ptr = 8 });
        @memset(&bytes, 0);
        try testing.expectEqual(0, result.tagged.tag);
        for (texts, result.tagged.payload.?.items) |want, got| try testing.expectEqualStrings(want.bytes, got.bytes);
    }
}

test "canonical flat variant joins, narrow signed integers and invalid values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bytes: [64]u8 = @splat(0xff);
    var mem = core.Memory.initBorrowed(&bytes);
    var c = codec.Codec{ .arena = a, .memory = &mem };
    const ty: T = .{ .variant = &.{ .{ .name = "a", .ty = &T.prim_s8 }, .{ .name = "b", .ty = &T.prim_u64 }, .{ .name = "c", .ty = &T.prim_string } } };
    var slots: [3]core.RawVal = undefined;
    try c.lower(&ty, .{ .flat = &slots }, try Value.payload(a, 0, Value.num(255)));
    try testing.expectEqual(0xffffffff, slots[1].low64);
    try testing.expectEqual(0, slots[2].low64);
    slots[0].low64 = 256;
    try testing.expectError(error.InvalidDiscriminant, c.lift(&ty, .{ .flat = &slots }));
    try testing.expectError(error.UnalignedPointer, c.lift(&ty, .{ .ptr = 1 }));
    try testing.expectError(error.MemoryOutOfBounds, c.lift(&ty, .{ .ptr = 56 }));
    slots[0].low64 = 0xd800;
    try testing.expectError(error.InvalidCodepoint, c.lift(&T.prim_char, .{ .flat = &slots }));
    slots[0].low64 = 0;
    slots[1].low64 = 1;
    try testing.expectError(error.InvalidUtf8, c.lift(&T.prim_string, .{ .flat = &slots }));
    slots[1].low64 = 0xffffffff;
    try testing.expectError(error.Overflow, c.lift(&.{ .list = &T.prim_u64 }, .{ .flat = &slots }));
}
