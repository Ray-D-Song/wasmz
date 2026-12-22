const std = @import("std");
const wasmz = @import("wasmz");
const p2 = @import("root.zig");
const State = @import("host.zig").State;
const V = wasmz.component.Value;

pub fn runCommand(instance: *wasmz.ComponentInstance) !u8 {
    const run = try p2.findExport(instance.component, .cli_run_run);
    var arena = std.heap.ArenaAllocator.init(instance.store.allocator);
    defer arena.deinit();
    p2.recordCall(.cli_run_run);
    const result = instance.call(arena.allocator(), run, &.{}) catch |err| {
        if (err == error.WasiExit) return (try State.from(instance)).exit_code orelse return error.InvalidExit;
        return err;
    };
    return @intCast(result.tagged.tag);
}

pub fn call(self: *State, a: std.mem.Allocator, op: p2.bindings.Op, args: []const V) !V {
    const cfg = &self.config;
    switch (op) {
        .cli_environment_get_arguments => {
            const list = try a.alloc(V, cfg.env_args.args.len);
            for (list, cfg.env_args.args) |*dst, src| dst.* = V.string(src);
            return .{ .items = list };
        },
        .cli_environment_get_environment => {
            const list = try a.alloc(V, cfg.env_args.env.len);
            for (list, cfg.env_args.env) |*dst, src| dst.* = try V.sequence(a, &.{ V.string(src.key), V.string(src.value) });
            return .{ .items = list };
        },
        .cli_environment_initial_cwd => return if (cfg.cwd) |path| V.payload(a, 1, V.string(path)) else V.tag(0),
        .cli_stdin_get_stdin => return self.add(.{ .input = .{ .source = cfg.stdin } }, null),
        .cli_stdout_get_stdout, .cli_stderr_get_stderr => return self.add(.{ .output = .{ .sink = if (op == .cli_stdout_get_stdout) cfg.stdout else cfg.stderr } }, null),
        .cli_terminal_stdin_get_terminal_stdin => return if (cfg.stdin.terminal) V.payload(a, 1, try self.add(.terminal_input, null)) else V.tag(0),
        .cli_terminal_stdout_get_terminal_stdout, .cli_terminal_stderr_get_terminal_stderr => {
            const sink = if (op == .cli_terminal_stdout_get_terminal_stdout) cfg.stdout else cfg.stderr;
            return if (sink.terminal) V.payload(a, 1, try self.add(.terminal_output, null)) else V.tag(0);
        },
        .cli_exit_exit, .cli_exit_exit_with_code => {
            self.exit_code = if (op == .cli_exit_exit) @intCast(args[0].tagged.tag) else @intCast(args[0].number);
            return error.WasiExit;
        },
        else => unreachable,
    }
}
