// Dynamic CLI. The native CLI and this client share argument parsing, diagnostics
// and the HTTP server. Only C handles and synchronous callbacks cross a DSO.
const std = @import("std");
const c = @import("c");
const B = @import("capi/bridge.zig");
const p2 = @import("wasi").preview2;
const Cli = @import("cli/args.zig").CliArgs;
const Diag = @import("cli/diag.zig").DiagSession;
const mmap = @import("utils/mmap.zig");
const A = std.mem.Allocator;
const Z = [*:0]const u8;
const Writer = std.Io.Writer;
const fatal = @import("cli/errors.zig").fatal;
pub const panic = @import("cli/errors.zig").panic;
extern fn wasmz_bridge_process_stdio(*c.wasmz_wasi2_host_t, bool) void;
extern fn wasmz_bridge_world(*c.wasmz_component_t, bool) c_int;
extern fn wasmz_bridge_http(*c.wasmz_component_instance_t, *B.Exchange, ?B.Trailers) ?*c.wasmz_error_t;
fn check(e: ?*c.wasmz_error_t) !void {
    if (e) |err| {
        defer c.wasmz_error_delete(err);
        const message = std.mem.span(c.wasmz_error_message(err));
        if (std.mem.indexOf(u8, message, "__wasmz_wasi_exit") == null) std.debug.print("{s}\n", .{message});
        return error.RuntimeError;
    }
}
fn z(a: A, s: []const u8) !Z {
    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.InvalidString;
    return (try a.dupeSentinel(u8, s, 0)).ptr;
}
pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const raw = try init.minimal.args.toSlice(a);
    var cli = Cli.parse(a, raw) catch |err| switch (err) {
        error.MissingFilePath => {
            Cli.command.printUsage();
            return 1;
        },
        else => fatal("Failed to parse args: {s}", .{@errorName(err)}),
    };
    defer cli.deinit(a);
    var buf: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &buf);
    defer output.interface.flush() catch {};
    var diag = Diag.init(init.environ_map, cli.mem_trace);
    const file = try std.Io.Dir.cwd().openFile(init.io, cli.file_path, .{});
    defer file.close(init.io);
    const mapped = try mmap.mapFile(file, init.io);
    defer mmap.unmap(mapped);
    diag.mark(.after_mmap);
    const bytes = mapped.data;
    const engine = c.wasmz_engine_new_config(if (cli.mem_limit_mb) |mb| mb * 1024 * 1024 else std.math.maxInt(u64), cli.legacy_exceptions, cli.serve != null or cli.eagerCompilePolicy(bytes.len), !cli.no_validate) orelse return error.OutOfMemory;
    defer c.wasmz_engine_delete(engine);
    const args = try a.alloc(Z, cli.wasi_args.len);
    for (args, cli.wasi_args) |*dst, arg| dst.* = try z(a, arg);
    const ctx = Context{ .a = a, .io = init.io, .engine = engine, .cli = &cli, .out = &output.interface, .diag = &diag, .args = args };
    const component = std.mem.startsWith(u8, bytes, "\x00asm\x0d\x00\x01\x00");
    const run = if (component) ctx.component(bytes) else ctx.core(bytes);
    return run catch |err| {
        if (err != error.RuntimeError) std.debug.print("Execution failed: {s}\n", .{@errorName(err)});
        return 1;
    };
}
const Context = struct {
    a: A,
    io: std.Io,
    engine: *c.wasmz_engine_t,
    cli: *const Cli,
    out: *Writer,
    diag: *Diag,
    args: []const Z,
    fn core(self: Context, bytes: []const u8) !u8 {
        const cli = self.cli;
        if (cli.ca_file != null or cli.serve != null or cli.allow_dns or cli.allow_listen or cli.allow_connect or cli.allow_http or cli.directories.len != 0 or cli.readonly_directories.len != 0 or cli.environment.len != 0 or cli.initial_cwd != null)
            fatal("Network permissions, --dir, --dir-ro, --env and --cwd currently require a component", .{});
        var m: ?*c.wasmz_module_t = null;
        try check(c.wasmz_module_new(self.engine, bytes.ptr, bytes.len, &m));
        defer c.wasmz_module_delete(m);
        self.diag.mark(.after_compile);
        const store = c.wasmz_store_new(self.engine) orelse return error.OutOfMemory;
        defer c.wasmz_store_delete(store);
        self.diag.mark(.after_store);
        const host = c.wasmz_wasi_host_new() orelse return error.OutOfMemory;
        defer c.wasmz_wasi_host_delete(host);
        const linker = c.wasmz_linker_new() orelse return error.OutOfMemory;
        defer c.wasmz_linker_delete(linker);
        c.wasmz_wasi_host_set_return_on_exit(host, 1);
        try check(c.wasmz_wasi_host_set_args(host, @ptrCast(self.args.ptr), self.args.len));
        try check(c.wasmz_linker_add_wasi(linker, host));
        var inst: ?*c.wasmz_instance_t = null;
        try check(c.wasmz_instance_new_with_linker(store, m, linker, &inst));
        defer c.wasmz_instance_delete(inst);
        defer if (cli.mem_stats) c.wasmz_instance_print_mem_stats(inst);
        c.wasmz_instance_set_trace(inst, cli.mem_trace);
        self.diag.mark(.after_instantiate);
        return self.invoke(inst.?, m.?) catch |err| {
            var status: u32 = 0;
            if (c.wasmz_wasi_host_exit_code(host, &status) != 0) return @truncate(status);
            return err;
        };
    }
    fn invoke(self: Context, inst: *c.wasmz_instance_t, m: *c.wasmz_module_t) !u8 {
        const cli = self.cli;
        try check(c.wasmz_instance_run_start(inst));
        self.diag.mark(.after_run_start);
        if (cli.reactor) try check(c.wasmz_instance_initialize(inst));
        const name = if (cli.func_name) |f| try z(self.a, f) else if (c.wasmz_instance_is_command(inst) != 0) @as(Z, "_start") else {
            const n = c.wasmz_module_export_count(m);
            try self.out.writeAll(if (n == 0) "(module has no exported functions)\n" else "Exported functions:\n");
            var key: c.wasmz_bytes_t = undefined;
            for (0..n) |i| if (c.wasmz_module_export_bytes(m, i, &key)) {
                try self.out.print("  {s}\n", .{key.ptr[0..key.len]});
            };
            return 0;
        };
        var n: usize = 0;
        var idx: u32 = 0;
        if (c.wasmz_instance_export_func_info(inst, name, &idx, null, &n) != 0) return error.ExportNotFound;
        const vals = try self.a.alloc(c.wasmz_val_t, cli.i32_args.len);
        for (cli.i32_args, vals) |arg, *v| v.* = c.wasmz_val_i32(try std.fmt.parseInt(i32, arg, 10));
        const out = try self.a.alloc(c.wasmz_val_t, n);
        const kinds = try self.a.alloc(c.wasmz_val_kind_t, n);
        if (c.wasmz_instance_func_sig(inst, idx, null, 0, null, kinds.ptr, n, null) != 0) return error.UnsupportedResult;
        for (out, kinds) |*v, k| v.kind = k;
        if (cli.func_name == null) self.diag.mark(.before_start);
        try check(c.wasmz_instance_call(inst, name, vals.ptr, vals.len, out.ptr, n));
        if (cli.func_name == null) {
            self.diag.mark(.after_start);
            self.diag.printStartReturn();
        } else if (n != 0) try self.out.print("{d}\n", .{out[0].of.i32});
        return 0;
    }
    fn component(self: Context, bytes: []const u8) !u8 {
        const cli = self.cli;
        if (cli.func_name != null or cli.reactor or cli.no_validate or cli.legacy_exceptions)
            fatal("Core function calls, --reactor, --no-validate and --legacy-exceptions are incompatible with components", .{});
        var comp: ?*c.wasmz_component_t = null;
        try check(c.wasmz_component_new(self.engine, bytes.ptr, bytes.len, &comp));
        defer c.wasmz_component_delete(comp);
        self.diag.mark(.after_compile);
        const world = wasmz_bridge_world(comp.?, cli.serve != null);
        if (world < 0) return error.SignatureMismatch;
        if (world == 0) {
            if (cli.serve != null) return error.MissingComponentExport;
            try self.out.writeAll("Component exports:\n");
            var key: c.wasmz_bytes_t = undefined;
            var i: usize = 0;
            while (c.wasmz_component_export_name(comp, i, &key)) : (i += 1) try self.out.print("  {s}\n", .{key.ptr[0..key.len]});
            return 0;
        }
        const host = c.wasmz_wasi2_host_new() orelse return error.OutOfMemory;
        defer c.wasmz_wasi2_host_delete(host);
        try check(c.wasmz_wasi2_set_permissions(host, @intFromBool(cli.allow_dns), @intFromBool(cli.allow_listen), @intFromBool(cli.allow_connect), @intFromBool(cli.allow_http)));
        try check(c.wasmz_wasi2_set_args(host, @ptrCast(self.args.ptr), self.args.len));
        if (cli.initial_cwd) |cwd| try check(c.wasmz_wasi2_set_cwd(host, try z(self.a, cwd)));
        if (cli.ca_file) |path| try check(c.wasmz_wasi2_set_ca_file(host, try z(self.a, path)));
        const keys = try self.a.alloc(Z, cli.environment.len);
        const values = try self.a.alloc(Z, keys.len);
        for (cli.environment, keys, values) |pair, *k, *v| {
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return error.ExpectedEnvironmentAssignment;
            if (eq == 0) return error.ExpectedEnvironmentAssignment;
            k.* = try z(self.a, pair[0..eq]);
            v.* = try z(self.a, pair[eq + 1 ..]);
        }
        try check(c.wasmz_wasi2_set_env(host, @ptrCast(keys.ptr), @ptrCast(values.ptr), keys.len));
        for ([_]bool{ false, true }) |write| {
            for (if (write) cli.directories else cli.readonly_directories) |mapping| {
                const sep = std.mem.indexOf(u8, mapping, "::") orelse return error.ExpectedDirectoryMapping;
                if (sep == 0 or sep + 2 == mapping.len) return error.ExpectedDirectoryMapping;
                try check(c.wasmz_wasi2_preopen(host, try z(self.a, mapping[0..sep]), try z(self.a, mapping[sep + 2 ..]), @intFromBool(write)));
            }
        }
        var io = self.io;
        var callbacks = c.wasmz_wasi2_stdio_t{ .ctx = &io, .read = if (cli.serve == null) read else null, .stdout_write = writeOut, .stderr_write = writeErr };
        try check(c.wasmz_wasi2_set_stdio(host, &callbacks));
        wasmz_bridge_process_stdio(host, cli.serve == null);
        if (cli.serve) |addr| return @import("cli/serve.zig").listen(Server{ .io = io, .host = host }, comp.?, addr);
        var inst: ?*c.wasmz_component_instance_t = null;
        try check(c.wasmz_component_instantiate(comp, host, &inst));
        defer c.wasmz_component_instance_delete(inst);
        var code: u8 = 0;
        try check(c.wasmz_component_run_command(inst, &code));
        return code;
    }
    fn cast(ctx: ?*anyopaque) std.Io {
        const io: *std.Io = @ptrCast(@alignCast(ctx.?));
        return io.*;
    }
    fn read(ctx: ?*anyopaque, ptr: [*c]u8, len: usize) callconv(.c) isize {
        return @intCast(std.Io.File.stdin().readStreaming(cast(ctx), &.{ptr[0..len]}) catch |err| return if (err == error.EndOfStream) 0 else -1);
    }
    fn writeOut(ctx: ?*anyopaque, ptr: [*c]const u8, len: usize) callconv(.c) c_int {
        std.Io.File.stdout().writeStreamingAll(cast(ctx), ptr[0..len]) catch return -1;
        return 0;
    }
    fn writeErr(ctx: ?*anyopaque, ptr: [*c]const u8, len: usize) callconv(.c) c_int {
        std.Io.File.stderr().writeStreamingAll(cast(ctx), ptr[0..len]) catch return -1;
        return 0;
    }
};
const Server = struct {
    io: std.Io,
    host: *c.wasmz_wasi2_host_t,
    pub fn handle(self: Server, a: A, comp: *c.wasmz_component_t, req: p2.http.Request, res: p2.http.Response) !void {
        var inst: ?*c.wasmz_component_instance_t = null;
        try check(c.wasmz_component_instantiate(comp, self.host, &inst));
        defer c.wasmz_component_instance_delete(inst);
        var x = Exchange{ .a = a, .req = req, .res = res };
        const headers = try B.Exchange.fields(req.headers);
        defer std.heap.c_allocator.free(headers);
        defer if (x.extra) |list| std.heap.c_allocator.free(list);
        var call = B.Exchange{ .ctx = &x, .method = try z(a, req.method), .path = try z(a, req.path), .authority = if (req.authority) |v| try z(a, v) else null, .https = 0, .headers = headers.ptr, .count = headers.len, .read = Exchange.read, .head = Exchange.head, .write = Exchange.write, .finish = Exchange.finish };
        try check(wasmz_bridge_http(inst.?, &call, Exchange.trailers));
    }
};
const Exchange = struct {
    a: A,
    req: p2.http.Request,
    res: p2.http.Response,
    extra: ?[]B.Field = null,
    fn cast(raw: ?*anyopaque) *Exchange {
        return @ptrCast(@alignCast(raw.?));
    }
    fn read(raw: ?*anyopaque, b: [*]u8, n: usize) callconv(.c) isize {
        const input = cast(raw).req.input;
        // Io.Reader can consume framing without yielding payload. The C stream
        // protocol reserves zero for end-of-stream.
        while (n != 0) {
            const len = input.read_fn.?(input.ctx, b[0..n]) catch |err| return if (err == error.EndOfStream) 0 else -1;
            if (len != 0) return @intCast(len);
        }
        return 0;
    }
    fn write(raw: ?*anyopaque, b: [*]const u8, n: usize) callconv(.c) c_int {
        const out = cast(raw).res.output;
        out.write_fn.?(out.ctx, b[0..n]) catch return -1;
        out.flush_fn.?(out.ctx) catch return -1;
        return 0;
    }
    fn fields(self: *Exchange, list: []const B.Field) ![]std.http.Header {
        const h = try self.a.alloc(std.http.Header, list.len);
        for (h, list) |*dst, f| dst.* = .{ .name = f.name[0..f.name_len], .value = f.value[0..f.value_len] };
        return h;
    }
    fn head(raw: ?*anyopaque, status: u16, ptr: [*]const B.Field, n: usize) callconv(.c) c_int {
        const x = cast(raw);
        x.res.start(x.res.ctx, status, x.fields(ptr[0..n]) catch return -1) catch return -1;
        return 0;
    }
    fn trailers(raw: ?*anyopaque, out: *?[*]const B.Field) callconv(.c) isize {
        const x = cast(raw);
        const list = x.req.read_trailers.?(x.req.input.ctx, x.a) catch return -1;
        x.extra = B.Exchange.fields(list) catch return -1;
        out.* = x.extra.?.ptr;
        return @intCast(list.len);
    }
    fn finish(raw: ?*anyopaque, ptr: [*]const B.Field, n: usize) callconv(.c) c_int {
        const x = cast(raw);
        x.res.finish(x.res.ctx, x.fields(ptr[0..n]) catch return -1) catch return -1;
        return 0;
    }
};
