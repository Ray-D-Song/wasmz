const std = @import("std");
const plan = @import("plan.zig");
const types = @import("types.zig");

pub const Binding = union(enum) {
    interface,
    data: *const types.Type,
    func: struct { id: u32, signature: types.Signature },
};

pub const Diagnostic = struct {
    interface: []const u8 = "",
    member: []const u8 = "",
};

const Value = @import("codec.zig").Value;
const Handle = @import("resources.zig").Handle;

pub const Host = struct {
    context: *anyopaque,
    init: *const fn (*anyopaque, std.mem.Allocator) anyerror!*anyopaque,
    deinit: *const fn (*anyopaque) void,
    call: *const fn (*anyopaque, std.mem.Allocator, u32, []const Value) anyerror!Value,
    drop: *const fn (*anyopaque, Handle) anyerror!void,
};

pub const Linker = struct {
    host: ?Host = null,
    verify: ?*const fn (*anyopaque, []const u8, ?[]const u8, Binding) anyerror!u32 = null,
    resolver: ?*const fn ([]const u8, ?[]const u8) anyerror!Binding = null,

    pub fn link(self: Linker, allocator: std.mem.Allocator, component: plan.Component, diag: *Diagnostic) ![]u32 {
        diag.* = .{};
        const ids = try allocator.alloc(u32, component.handle.value.host_functions);
        errdefer allocator.free(ids);
        const imports = component.imports();
        for (imports.keys(), imports.values()) |name, imp| {
            diag.* = .{ .interface = name };
            if (self.verify) |verify| {
                const ctx = (self.host orelse return error.MissingComponentHost).context;
                if (imp != .instance) {
                    try verifyEntity(verify, ctx, name, null, imp, ids);
                    continue;
                }
                _ = try verify(ctx, name, null, .interface);
                for (imp.instance.keys(), imp.instance.values()) |member, entity| {
                    diag.member = member;
                    try verifyEntity(verify, ctx, name, member, entity, ids);
                }
                continue;
            }
            const resolve = self.resolver orelse return error.MissingComponentImport;
            if (imp != .instance) {
                try bind(imp, try resolve(name, null), ids);
                continue;
            }
            if (try resolve(name, null) != .interface) return error.ExpectedInstance;
            for (imp.instance.keys(), imp.instance.values()) |member, entity| {
                diag.member = member;
                try bind(entity, try resolve(name, member), ids);
            }
        }
        diag.* = .{};
        return ids;
    }

    fn verifyEntity(verify: anytype, ctx: *anyopaque, name: []const u8, member: ?[]const u8, entity: plan.Entity, ids: []u32) !void {
        switch (entity) {
            .func => |f| ids[f.source.host] = try verify(ctx, name, member, .{ .func = .{ .id = 0, .signature = f.signature } }),
            .type => |t| {
                if (t != .data) return error.ComponentTypeMismatch;
                _ = try verify(ctx, name, member, .{ .data = t.data });
            },
            else => return error.UnsupportedComponentImport,
        }
    }

    fn bind(entity: plan.Entity, binding: Binding, ids: []u32) !void {
        switch (entity) {
            .func => |f| {
                if (binding != .func or !f.signature.eql(binding.func.signature)) return error.SignatureMismatch;
                ids[f.source.host] = binding.func.id;
            },
            .type => |t| {
                if (t != .data or binding != .data or !t.data.eql(binding.data)) return error.ComponentTypeMismatch;
            },
            else => return error.UnsupportedComponentImport,
        }
    }
};
