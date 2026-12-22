const std = @import("std");
const plan = @import("plan.zig");
const String = []const u8;

pub fn kebab(name: String) bool {
    var segments = std.mem.splitScalar(u8, name, '-');
    while (segments.next()) |part| {
        if (part.len == 0 or !std.ascii.isAlphabetic(part[0])) return false;
        const upper = std.ascii.isUpper(part[0]);
        for (part[1..]) |c| {
            if (std.ascii.isDigit(c)) continue;
            if (!std.ascii.isAlphabetic(c) or upper != std.ascii.isUpper(c)) return false;
        }
    }
    return true;
}
fn package(name: String) bool {
    const colon = std.mem.indexOfScalar(u8, name, ':') orelse return false;
    const slash = std.mem.indexOfScalar(u8, name, '/') orelse return false;
    if (slash <= colon or !kebab(name[0..colon]) or !kebab(name[colon + 1 .. slash])) return false;
    const suffix = name[slash + 1 ..];
    const at = std.mem.indexOfScalar(u8, suffix, '@') orelse return kebab(suffix);
    if (!kebab(suffix[0..at])) return false;
    _ = std.SemanticVersion.parse(suffix[at + 1 ..]) catch return false;
    return true;
}

pub const Names = struct {
    keys: std.StringHashMapUnmanaged(void) = .empty,
    pub fn check(self: *Names, a: std.mem.Allocator, space: *const plan.Namespace, name: String, entity: plan.Entity) !void {
        const constructor = std.mem.startsWith(u8, name, "[constructor]");
        const method = std.mem.startsWith(u8, name, "[method]");
        const static = std.mem.startsWith(u8, name, "[static]");
        if (constructor or method or static) {
            if (entity != .func) return error.ExpectedFunction;
            const rest = name[if (constructor) @as(usize, 13) else 8..];
            const end = if (constructor) rest.len else std.mem.indexOfScalar(u8, rest, '.') orelse return error.InvalidName;
            if (!constructor and !kebab(rest[end + 1 ..])) return error.InvalidName;
            const resource = rest[0..end];
            if (!kebab(resource)) return error.InvalidName;
            const r = space.get(resource) orelse return error.UnknownResourceName;
            if (r != .type or r.type != .data or r.type.data.* != .resource) return error.ExpectedResource;
            const id = r.type.data.resource;
            const sig = entity.func.signature;
            if (method) {
                if (sig.params.len == 0 or !std.mem.eql(u8, sig.params[0].name, "self")) return error.InvalidMethod;
                const t = sig.params[0].ty.?;
                if (t.* != .borrow or !std.mem.eql(u8, id, t.borrow)) return error.InvalidMethod;
            }
            if (constructor) {
                var ty = sig.result orelse return error.InvalidConstructor;
                if (ty.* == .result) ty = ty.result[0].ty orelse return error.InvalidConstructor;
                if (ty.* != .own or !std.mem.eql(u8, id, ty.own)) return error.InvalidConstructor;
            }
        } else if (!kebab(name) and !package(name)) return error.InvalidName;
        const key = try std.ascii.allocLowerString(a, if (static) name[8..] else if (method) name[8..] else name);
        if ((try self.keys.getOrPut(a, key)).found_existing) return error.DuplicateComponentName;
    }
};
