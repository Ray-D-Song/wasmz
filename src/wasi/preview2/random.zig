const std = @import("std");
const V = @import("wasmz").component.Value;
const State = @import("host.zig").State;
const Op = @import("bindings.zig").Op;

pub fn call(self: *State, a: std.mem.Allocator, op: Op, args: []const V) !V {
    if (op == .random_insecure_seed_insecure_seed) return V.sequence(a, &.{ V.num(self.seed[0]), V.num(self.seed[1]) });
    const secure = op == .random_random_get_random_bytes or op == .random_random_get_random_u64;
    const len = if (args.len == 0) 8 else args[0].number;
    if (len > 16 * 1024 * 1024) return error.ComponentLimitExceeded;
    const data = try a.alloc(u8, @intCast(len));
    if (secure) try self.config.io.randomSecure(data) else self.config.io.random(data);
    return if (args.len == 0) V.num(std.mem.readInt(u64, data[0..8], .little)) else V.string(data);
}
