// A structural match alone cannot make a private type public. Keep the type
// indices introduced by imports and exports distinct even for equal shapes.
const std = @import("std");
const plan = @import("plan.zig");
const Type = @import("types.zig").Type;
const Signature = @import("types.zig").Signature;
const A = std.mem.Allocator;
pub const Origins = std.AutoHashMapUnmanaged(*const Type, *const Type);
pub const Context = struct {
    imported: std.AutoHashMapUnmanaged(*const Type, void) = .empty,
    exported: std.AutoHashMapUnmanaged(*const Type, void) = .empty,
    origins: *const Origins,
    budget: usize = 1_000_000,

    fn known(c: *Context, t: *const Type, importing: bool) bool {
        return c.imported.contains(t) or (!importing and c.exported.contains(t));
    }
    fn require(c: *Context, t: *const Type, importing: bool, root: bool) anyerror!void {
        if (c.budget == 0) return error.ComponentLimitExceeded;
        c.budget -= 1;
        if (c.known(t, importing)) return;
        if (importing and c.exported.contains(t)) return error.PrivateComponentType;
        switch (t.*) {
            .scalar => {},
            .resource => if (!root) return error.PrivateResource,
            .own, .borrow => {
                const origin = c.origins.get(t) orelse return error.PrivateResource;
                if (!c.known(origin, importing)) return error.PrivateResource;
            },
            .list, .option => |child| try c.require(child, importing, false),
            inline else => |fields, k| {
                if (!root and k != .tuple and k != .result) return error.PrivateComponentType;
                for (fields) |f| if (f.ty) |ty| try c.require(ty, importing, false);
            },
        }
    }
    fn signature(c: *Context, sig: Signature, importing: bool) !void {
        for (sig.params) |p| try c.require(p.ty.?, importing, false);
        if (sig.result) |t| try c.require(t, importing, false);
    }
    fn namespace(c: *Context, a: A, ns: *const plan.Namespace, importing: bool) anyerror!void {
        for (ns.values()) |e| try c.expose(a, e, importing);
    }
    pub fn expose(c: *Context, a: A, e: plan.Entity, importing: bool) anyerror!void {
        if (c.budget == 0) return error.ComponentLimitExceeded;
        c.budget -= 1;
        switch (e) {
            .func => |f| try c.signature(f.signature, importing),
            .value => |v| try c.require(v.ty, importing, false),
            .instance => |ns| try c.namespace(a, ns, importing),
            .type => |d| switch (d) {
                .func => |sig| try c.signature(sig, importing),
                .data => |ty| {
                    try c.require(ty, importing, true);
                    const table = if (importing) &c.imported else &c.exported;
                    try table.put(a, ty, {});
                },
                .instance => |t| try c.namespace(a, t.shape.?, importing),
                else => {},
            },
            else => {},
        }
    }
};
