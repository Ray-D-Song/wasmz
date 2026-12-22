const std = @import("std");
const core = @import("core");
const types = @import("types.zig");
const ValType = core.ValType;

pub const CoreSignature = struct {
    params: []const ValType,
    results: []const ValType,

    pub fn eql(a: CoreSignature, b: CoreSignature) bool {
        return ValType.eqlSlice(a.params, b.params) and ValType.eqlSlice(a.results, b.results);
    }
};

pub const Direction = enum { lift, lower };
pub const Shape = struct {
    signature: CoreSignature,
    indirect_params: bool,
    indirect_result: bool,
    needs_memory: bool,
    needs_realloc: bool,
};

pub const Layout = struct {
    size: u32 = 0,
    alignment: u32 = 1,
    has_pointer: bool = false,
    has_borrow: bool = false,
    // 17 represents any flat arity above the synchronous parameter limit.
    flat: [17]ValType = undefined,
    count: usize = 0,

    fn push(self: *Layout, value: ValType) void {
        if (self.count == self.flat.len) return;
        self.flat[self.count] = value;
        self.count += 1;
    }

    fn scalar(value: ValType, size: u32) Layout {
        var l = Layout{ .size = size, .alignment = size };
        l.push(value);
        return l;
    }

    fn absorb(self: *Layout, other: Layout) void {
        self.has_pointer = self.has_pointer or other.has_pointer;
        self.has_borrow = self.has_borrow or other.has_borrow;
        self.alignment = @max(self.alignment, other.alignment);
    }

    fn append(self: *Layout, other: Layout) !void {
        self.absorb(other);
        self.size = try std.math.add(u32, try alignTo(self.size, other.alignment), other.size);
        for (other.flat[0..other.count]) |value| self.push(value);
    }

    fn merge(self: *Layout, other: Layout) void {
        self.absorb(other);
        self.size = @max(self.size, other.size);
        for (other.flat[0..other.count], 0..) |value, i| {
            if (i >= self.count) {
                self.push(value);
            } else if (!self.flat[i].eql(value)) {
                self.flat[i] = if (wide(self.flat[i]) or wide(value)) .I64 else .I32;
            }
        }
    }

    fn wide(v: ValType) bool {
        return v == .I64 or v == .F64;
    }
};

pub fn alignTo(offset: u32, alignment: u32) !u32 {
    return (try std.math.add(u32, offset, alignment - 1)) & ~(alignment - 1);
}

pub fn discriminantSize(count: usize) u32 {
    return if (count <= 256) 1 else if (count <= 65536) 2 else 4;
}

const Walker = struct {
    remaining: usize = 65536,

    fn fields(self: *Walker, entries: []const types.Field, depth: usize, variant: bool) !Layout {
        var l = Layout{};
        for (entries) |entry| {
            const child = try self.visit(entry.ty orelse continue, depth + 1);
            if (variant) l.merge(child) else try l.append(child);
        }
        if (!variant) l.size = try alignTo(l.size, l.alignment);
        return l;
    }

    fn visit(self: *Walker, ty: *const types.Type, depth: usize) error{ Overflow, ComponentLimitExceeded, InvalidValueType }!Layout {
        if (depth > 64 or self.remaining == 0) return error.ComponentLimitExceeded;
        self.remaining -= 1;
        switch (ty.*) {
            .scalar => |s| return switch (s) {
                .boolean, .u8, .s8 => Layout.scalar(.I32, 1),
                .u16, .s16 => Layout.scalar(.I32, 2),
                .u32, .s32, .char => Layout.scalar(.I32, 4),
                .u64, .s64 => Layout.scalar(.I64, 8),
                .f32 => Layout.scalar(.F32, 4),
                .f64 => Layout.scalar(.F64, 8),
                .string => pointer(false),
            },
            .list => |item| return pointer((try self.visit(item, depth + 1)).has_borrow),
            .record, .tuple => |entries| return self.fields(entries, depth, false),
            .option => |item| return tagged(1, try self.visit(item, depth + 1)),
            .variant, .result => |cases| return tagged(discriminantSize(cases.len), try self.fields(cases, depth, true)),
            .enumeration => |entries| return Layout.scalar(.I32, discriminantSize(entries.len)),
            .flags => |entries| {
                if (entries.len <= 16) return Layout.scalar(.I32, if (entries.len <= 8) 1 else 2);
                const words: u32 = @intCast((entries.len + 31) / 32);
                var l = Layout{ .size = words * 4, .alignment = 4 };
                for (0..@min(l.flat.len, words)) |_| l.push(.I32);
                return l;
            },
            .resource => return error.InvalidValueType,
            .own, .borrow => {
                var l = Layout.scalar(.I32, 4);
                l.has_borrow = ty.* == .borrow;
                return l;
            },
        }
    }

    fn pointer(has_borrow: bool) Layout {
        var l = Layout{ .size = 8, .alignment = 4, .has_pointer = true, .has_borrow = has_borrow };
        l.push(.I32);
        l.push(.I32);
        return l;
    }

    fn tagged(size: u32, payload: Layout) !Layout {
        var l = Layout.scalar(.I32, size);
        try l.append(payload);
        l.size = try alignTo(l.size, l.alignment);
        return l;
    }
};

pub fn layout(ty: *const types.Type) !Layout {
    var walker = Walker{};
    return walker.visit(ty, 0);
}

pub fn shape(arena: std.mem.Allocator, sig: types.Signature, direction: Direction) !Shape {
    var walker = Walker{};
    var params = try walker.fields(sig.params, 0, false);
    var results = if (sig.result) |t| try walker.visit(t, 0) else Layout{};
    if (results.has_borrow) return error.BorrowedResult;
    const indirect_params = params.count > 16;
    const indirect_result = results.count > 1;
    const needs_realloc = if (direction == .lift) params.has_pointer or indirect_params else results.has_pointer;
    const needs_memory = indirect_params or indirect_result or params.has_pointer or results.has_pointer;
    if (indirect_params) params = Layout.scalar(.I32, 4);
    if (indirect_result) {
        results = .{};
        if (direction == .lift) results.push(.I32) else params.push(.I32);
    }
    return .{
        .signature = .{
            .params = try arena.dupe(ValType, params.flat[0..params.count]),
            .results = try arena.dupe(ValType, results.flat[0..results.count]),
        },
        .indirect_params = indirect_params,
        .indirect_result = indirect_result,
        .needs_memory = needs_memory,
        .needs_realloc = needs_realloc,
    };
}

test "canonical layouts join variants and align records" {
    const T = types.Type;
    const v: T = .{ .variant = &.{ .{ .name = "n", .ty = &T.prim_f32 }, .{ .name = "s", .ty = &T.prim_string }, .{ .name = "big", .ty = &T.prim_u64 } } };
    const l = try layout(&v);
    try std.testing.expectEqual(16, l.size);
    try std.testing.expectEqual(8, l.alignment);
    try std.testing.expect(ValType.eqlSlice(&.{ .I32, .I64, .I32 }, l.flat[0..l.count]));
    const rec: T = .{ .record = &.{ .{ .name = "a", .ty = &T.prim_u16 }, .{ .name = "v", .ty = &v }, .{ .name = "b", .ty = &T.prim_u8 } } };
    try std.testing.expectEqual(32, (try layout(&rec)).size);
}

test "canonical ABI indirect arguments and result pointers depend on direction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const params: [17]types.Field = @splat(.{ .name = "", .ty = &types.Type.prim_u64 });
    const sig = types.Signature{ .params = &params, .result = &types.Type.prim_string };
    const lifted = try shape(arena.allocator(), sig, .lift);
    try std.testing.expect(lifted.signature.eql(.{ .params = &.{.I32}, .results = &.{.I32} }));
    const lowered = try shape(arena.allocator(), sig, .lower);
    try std.testing.expect(lowered.signature.eql(.{ .params = &.{ .I32, .I32 }, .results = &.{} }));
    try std.testing.expect(lowered.needs_memory and lowered.needs_realloc);
    try std.testing.expectError(error.BorrowedResult, shape(arena.allocator(), .{ .params = &.{}, .result = &.{ .option = &.{ .borrow = "x" } } }, .lift));
}
