const std = @import("std");

pub const Field = struct {
    name: []const u8,
    ty: ?*const Type,
};

pub const Signature = struct {
    params: []const Field,
    result: ?*const Type,

    pub fn eql(a: Signature, b: Signature) bool {
        var budget: usize = 65536;
        return fieldsEqual(a.params, b.params, &budget) and equal(a.result, b.result, &budget);
    }
};

pub const Type = union(enum) {
    scalar: enum { boolean, u8, u16, u32, u64, s8, s16, s32, s64, f32, f64, char, string },
    record: []const Field,
    tuple: []const Field,
    variant: []const Field,
    flags: []const Field,
    enumeration: []const Field,
    result: []const Field,
    list: *const Type,
    option: *const Type,
    resource: []const u8,
    own: []const u8,
    borrow: []const u8,

    pub fn eql(self: *const Type, other: *const Type) bool {
        var budget: usize = 65536;
        return equal(self, other, &budget);
    }

    pub const prim_bool: Type = .{ .scalar = .boolean };
    pub const prim_u8: Type = .{ .scalar = .u8 };
    pub const prim_u16: Type = .{ .scalar = .u16 };
    pub const prim_u32: Type = .{ .scalar = .u32 };
    pub const prim_u64: Type = .{ .scalar = .u64 };
    pub const prim_s8: Type = .{ .scalar = .s8 };
    pub const prim_s16: Type = .{ .scalar = .s16 };
    pub const prim_s32: Type = .{ .scalar = .s32 };
    pub const prim_s64: Type = .{ .scalar = .s64 };
    pub const prim_f32: Type = .{ .scalar = .f32 };
    pub const prim_f64: Type = .{ .scalar = .f64 };
    pub const prim_char: Type = .{ .scalar = .char };
    pub const prim_string: Type = .{ .scalar = .string };
};

fn fieldsEqual(a: []const Field, b: []const Field, budget: *usize) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name) or !equal(x.ty, y.ty, budget)) return false;
    }
    return true;
}

fn equal(a: ?*const Type, b: ?*const Type, budget: *usize) bool {
    if (a == b) return true;
    const x = a orelse return false;
    const y = b orelse return false;
    if (budget.* == 0 or std.meta.activeTag(x.*) != std.meta.activeTag(y.*)) return false;
    budget.* -= 1;
    return switch (x.*) {
        .scalar => |s| s == y.scalar,
        inline .list, .option => |item, tag| equal(item, @field(y, @tagName(tag)), budget),
        inline .resource, .own, .borrow => |name, tag| std.mem.eql(u8, name, @field(y, @tagName(tag))),
        inline else => |fields, tag| fieldsEqual(fields, @field(y, @tagName(tag)), budget),
    };
}
