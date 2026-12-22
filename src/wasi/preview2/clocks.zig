const std = @import("std");
const V = @import("wasmz").component.Value;
const State = @import("host.zig").State;
const Op = @import("bindings.zig").Op;

pub fn datetime(a: std.mem.Allocator, ns: u64) !V {
    return V.sequence(a, &.{ V.num(ns / std.time.ns_per_s), V.num(ns % std.time.ns_per_s) });
}

pub fn call(self: *State, a: std.mem.Allocator, op: Op, args: []const V) !V {
    const clocks = self.config.clocks;
    return switch (op) {
        .clocks_wall_clock_now => datetime(a, clocks.realtime.now()),
        .clocks_wall_clock_resolution => datetime(a, clocks.realtime.resolution_ns),
        .clocks_monotonic_clock_now => V.num(clocks.monotonic.now()),
        .clocks_monotonic_clock_resolution => V.num(clocks.monotonic.resolution_ns),
        .clocks_monotonic_clock_subscribe_instant, .clocks_monotonic_clock_subscribe_duration => blk: {
            const deadline = if (op == .clocks_monotonic_clock_subscribe_duration) clocks.monotonic.now() +| args[0].number else args[0].number;
            break :blk self.add(.{ .pollable = .{ .deadline = deadline } }, null);
        },
        else => unreachable,
    };
}
