const std = @import("std");
const wasmz = @import("wasmz");
const is_freestanding = @import("builtin").os.tag == .freestanding;
const wasi = if (is_freestanding) struct {} else @import("wasi");
const p2 = wasi.preview2;
const B = @import("bridge.zig");
const alloc = if (is_freestanding) std.heap.page_allocator else std.heap.c_allocator;
const wasmz_error_t = B.ErrorHandle;
const wasmz_wasi_host_t = extern struct { ptr: *anyopaque };
const wasmz_linker_t = opaque {};
const ERR_RUNTIME = 3;
extern fn wasmz_bridge_error(c_int, B.Bytes) *wasmz_error_t;
extern fn wasmz_error_delete(B.Error) void;
fn makeErrorKind(kind: c_int, comptime fmt: []const u8, args: anytype) *wasmz_error_t {
    var buf: [2048]u8 = undefined;
    return wasmz_bridge_error(kind, .of(std.fmt.bufPrint(&buf, fmt, args) catch "host error"));
}
fn makeError(comptime fmt: []const u8, args: anytype) *wasmz_error_t {
    return makeErrorKind(0, fmt, args);
}

const CoreVal = extern struct {
    kind: c_int,
    pad: u32,
    payload: extern union { small: i32, wide: i64, vector: [16]u8 },
};
const Callback = *const fn (*anyopaque, *anyopaque, [*]const CoreVal, usize, [*]CoreVal, usize) callconv(.c) c_int;
extern fn wasmz_linker_define_func(*wasmz_linker_t, [*:0]const u8, [*:0]const u8, [*]const c_int, usize, [*]const c_int, usize, Callback, *anyopaque) B.Error;
extern fn wasmz_context_memory(*anyopaque) ?[*]u8;
extern fn wasmz_context_memory_size(*anyopaque) usize;
extern fn wasmz_context_is_memory64(*anyopaque) bool;
extern fn wasmz_context_trap(*anyopaque, [*:0]const u8) void;
const Registrar = struct {
    linker: *wasmz_linker_t,
    err: B.Error = null,
    pub fn bind(self: *Registrar, host: *wasi.preview1.Host, comptime module: []const u8, comptime name: []const u8, comptime callback: anytype, params: []const wasmz.ValType, results: []const wasmz.ValType) !void {
        const Adapter = struct {
            fn run(data: *anyopaque, raw: *anyopaque, in: [*]const CoreVal, n: usize, out: [*]CoreVal, m: usize) callconv(.c) c_int {
                var args: [16]wasmz.RawVal = undefined;
                if (n > args.len or m > 1) return -1;
                for (in[0..n], 0..) |v, i| args[i] = if (v.kind == 0) wasmz.RawVal.from(v.payload.small) else wasmz.RawVal.from(v.payload.wide);
                var result: [1]wasmz.RawVal = undefined;
                const mem: []u8 = if (wasmz_context_memory(raw)) |ptr| ptr[0..wasmz_context_memory_size(raw)] else &.{};
                var ctx = wasmz.HostContext{ .store = undefined, .host_instance = undefined, .host_data_ptr = data, .borrowed = .{ .bytes = mem, .wide = wasmz_context_is_memory64(raw), .alloc = alloc } };
                callback(data, &ctx, args[0..n], result[0..m]) catch |err| {
                    wasmz_context_trap(raw, if (comptime std.mem.eql(u8, name, "proc_exit")) "__wasmz_wasi_exit" else @errorName(err));
                    return -1;
                };
                if (m != 0) out[0].payload.small = result[0].readAs(i32);
                return 0;
            }
        };
        var kinds: [16]c_int = undefined;
        for (params, 0..) |t, i| kinds[i] = switch (t) {
            .I32 => 0,
            .I64 => 1,
            else => unreachable,
        };
        self.err = wasmz_linker_define_func(self.linker, module ++ "\x00", name ++ "\x00", &kinds, params.len, &.{0}, results.len, Adapter.run, host);
        if (self.err != null) return error.RegistrationFailed;
    }
};
const CWasiHost = if (is_freestanding) struct {} else struct {
    host: wasi.preview1.Host,
};

export fn wasmz_wasi_host_new() ?*wasmz_wasi_host_t {
    if (comptime is_freestanding) return null;

    const wh = alloc.create(CWasiHost) catch return null;

    wh.* = .{
        .host = wasi.preview1.Host.init(alloc, std.Io.Threaded.global_single_threaded.io()),
    };

    const handle = alloc.create(wasmz_wasi_host_t) catch {
        wh.host.deinit();
        alloc.destroy(wh);

        return null;
    };

    handle.* = .{ .ptr = wh };

    return handle;
}

export fn wasmz_wasi_host_delete(handle: ?*wasmz_wasi_host_t) void {
    if (comptime is_freestanding) return;

    const h = handle orelse return;
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    wh.host.deinit();
    alloc.destroy(wh);
    alloc.destroy(h);
}

export fn wasmz_wasi_host_set_args(
    handle: ?*wasmz_wasi_host_t,
    args_ptr: ?[*]const [*:0]const u8,
    count: usize,
) ?*wasmz_error_t {
    if (comptime is_freestanding) return makeError("wasi host unsupported on freestanding", .{});

    const h = handle orelse return makeError("wasi host is null", .{});
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    if (count > 0 and args_ptr == null) return makeError("args is null", .{});

    const slices = alloc.alloc([]const u8, count) catch return makeError("out of memory", .{});
    defer alloc.free(slices);

    for (0..count) |i| {
        slices[i] = std.mem.span(args_ptr.?[i]);
    }

    wh.host.setArgs(slices) catch return makeError("out of memory", .{});

    return null;
}

export fn wasmz_wasi_host_set_env(
    handle: ?*wasmz_wasi_host_t,
    keys_ptr: ?[*]const [*:0]const u8,
    vals_ptr: ?[*]const [*:0]const u8,
    count: usize,
) ?*wasmz_error_t {
    if (comptime is_freestanding) return makeError("wasi host unsupported on freestanding", .{});

    const h = handle orelse return makeError("wasi host is null", .{});
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    if (count > 0 and (keys_ptr == null or vals_ptr == null)) return makeError("env keys/values null", .{});

    const vars = alloc.alloc(wasi.preview1.EnvVar, count) catch return makeError("out of memory", .{});
    defer alloc.free(vars);

    for (0..count) |i| {
        vars[i] = .{
            .key = std.mem.span(keys_ptr.?[i]),
            .value = std.mem.span(vals_ptr.?[i]),
        };
    }

    wh.host.setEnv(vars) catch return makeError("out of memory", .{});

    return null;
}

export fn wasmz_wasi_host_add_preopen(
    handle: ?*wasmz_wasi_host_t,
    guest_path_ptr: ?[*:0]const u8,
    host_path_ptr: ?[*:0]const u8,
) ?*wasmz_error_t {
    if (comptime is_freestanding) return makeError("wasi host unsupported on freestanding", .{});

    const h = handle orelse return makeError("wasi host is null", .{});
    const gp = guest_path_ptr orelse return makeError("guest_path is null", .{});
    const hp = host_path_ptr orelse return makeError("host_path is null", .{});
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    _ = wh.host.addMappedPreopen(std.mem.span(gp), std.mem.span(hp)) catch |err|
        return makeErrorKind(ERR_RUNTIME, "add preopen failed: {s}", .{@errorName(err)});

    return null;
}

export fn wasmz_wasi_host_set_stdio_fds(
    handle: ?*wasmz_wasi_host_t,
    stdin_fd: i32,
    stdout_fd: i32,
    stderr_fd: i32,
) void {
    if (comptime is_freestanding) return;

    const h = handle orelse return;
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    if (stdin_fd >= 0) wh.host.setStdinFd(stdin_fd);

    if (stdout_fd >= 0) wh.host.setStdoutFd(stdout_fd);

    if (stderr_fd >= 0) wh.host.setStderrFd(stderr_fd);
}

export fn wasmz_wasi_host_set_return_on_exit(handle: ?*wasmz_wasi_host_t, return_on_exit: c_int) void {
    if (comptime is_freestanding) return;

    const h = handle orelse return;
    const wh: *CWasiHost = @ptrCast(@alignCast(h.ptr));

    wh.host.setReturnOnExit(return_on_exit != 0);
}

export fn wasmz_wasi_host_exit_code(handle: ?*const wasmz_wasi_host_t, out_code: ?*u32) c_int {
    if (comptime is_freestanding) return 0;

    const h = handle orelse return 0;
    const wh: *const CWasiHost = @ptrCast(@alignCast(h.ptr));

    if (wh.host.exitCode()) |c| {
        if (out_code) |p| p.* = c;

        return 1;
    }

    return 0;
}

export fn wasmz_linker_add_wasi(
    linker_handle: ?*wasmz_linker_t,
    wasi_handle: ?*wasmz_wasi_host_t,
) ?*wasmz_error_t {
    if (comptime is_freestanding) return makeError("wasi host unsupported on freestanding", .{});

    const lh = linker_handle orelse return makeError("linker is null", .{});
    const wh_ptr = wasi_handle orelse return makeError("wasi host is null", .{});
    const wh: *CWasiHost = @ptrCast(@alignCast(wh_ptr.ptr));
    var reg = Registrar{ .linker = lh };
    wh.host.register(&reg, alloc) catch return reg.err;
    return null;
}
comptime {
    if (!is_freestanding) _ = ComponentApi;
}
const ComponentApi = struct {
    const Host = p2.Host;
    const Component = opaque {};
    const Runtime = opaque {};
    const Error = ?*wasmz_error_t;
    const Strings = ?[*]const [*:0]const u8;
    fn failure(err: anyerror) Error {
        return makeErrorKind(ERR_RUNTIME, "{s}", .{@errorName(err)});
    }
    fn invalid() Error {
        return makeError("invalid component API argument", .{});
    }
    export fn wasmz_wasi2_host_new() ?*Host {
        const h = alloc.create(Host) catch return null;
        h.* = Host.init(alloc, std.Io.Threaded.global_single_threaded.io());
        return h;
    }
    export fn wasmz_wasi2_host_delete(value: ?*Host) void {
        if (value) |h| {
            h.deinit();
            alloc.destroy(h);
        }
    }
    export fn wasmz_wasi2_set_args(value: ?*Host, argv: Strings, len: usize) Error {
        const h = value orelse return invalid();
        if (len > 0 and argv == null) return invalid();
        const list = alloc.alloc([]const u8, len) catch |err| return failure(err);
        defer alloc.free(list);
        for (list, 0..) |*v, i| v.* = std.mem.span(argv.?[i]);
        h.setArgs(list) catch |err| return failure(err);
        return null;
    }
    export fn wasmz_wasi2_set_env(value: ?*Host, keys: Strings, vals: Strings, len: usize) Error {
        const h = value orelse return invalid();
        if (len > 0 and (keys == null or vals == null)) return invalid();
        const list = alloc.alloc(wasi.preview2.EnvVar, len) catch |err| return failure(err);
        defer alloc.free(list);
        for (list, 0..) |*v, i| v.* = .{ .key = std.mem.span(keys.?[i]), .value = std.mem.span(vals.?[i]) };
        h.setEnv(list) catch |err| return failure(err);
        return null;
    }
    export fn wasmz_wasi2_set_cwd(value: ?*Host, path: ?[*:0]const u8) Error {
        const h = value orelse return invalid();
        h.setInitialCwd(if (path) |p| std.mem.span(p) else null) catch |err| return failure(err);
        return null;
    }
    export fn wasmz_wasi2_preopen(value: ?*Host, path: ?[*:0]const u8, guest: ?[*:0]const u8, write: c_int) Error {
        const h = value orelse return invalid();
        const dir = std.Io.Dir.cwd().openDir(h.io, std.mem.span(path orelse return invalid()), .{ .iterate = true }) catch |err| return failure(err);
        defer dir.close(h.io);
        h.preopenDirectory(dir, std.mem.span(guest orelse return invalid()), .{ .write = write != 0 }) catch |err| return failure(err);
        return null;
    }
    export fn wasmz_wasi2_set_permissions(value: ?*Host, dns: c_int, listen: c_int, connect: c_int, http: c_int) Error {
        const h = value orelse return invalid();
        h.permissions = .{ .dns = dns != 0, .listen = listen != 0, .connect = connect != 0, .http = http != 0 };
        return null;
    }
    const Read = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) isize;
    const Write = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
    const Callbacks = extern struct {
        ctx: ?*anyopaque,
        read: ?Read,
        stdout: ?Write,
        stderr: ?Write,
        fn input(ctx: ?*anyopaque, b: []u8) !usize {
            const cb: *Callbacks = @ptrCast(@alignCast(ctx.?));
            const n = if (cb.read) |f| f(cb.ctx, b.ptr, b.len) else 0;
            if (n == 0) return error.EndOfStream;
            if (n < 0 or n > b.len) return error.ReadFailed;
            return @intCast(n);
        }
        fn output(ctx: ?*anyopaque, b: []const u8) !void {
            const cb: *Callbacks = @ptrCast(@alignCast(ctx.?));
            if (cb.stdout) |f| if (f(cb.ctx, b.ptr, b.len) != 0) return error.WriteFailed;
        }
        fn diagnostic(ctx: ?*anyopaque, b: []const u8) !void {
            const cb: *Callbacks = @ptrCast(@alignCast(ctx.?));
            if (cb.stderr) |f| if (f(cb.ctx, b.ptr, b.len) != 0) return error.WriteFailed;
        }
    };
    export fn wasmz_wasi2_set_stdio(value: ?*Host, cb: ?*Callbacks) Error {
        const h = value orelse return invalid();
        h.setStdin(if (cb != null) .{ .ctx = cb, .read_fn = Callbacks.input } else .{});
        h.setStdout(if (cb != null) .{ .ctx = cb, .write_fn = Callbacks.output } else .{});
        h.setStderr(if (cb != null) .{ .ctx = cb, .write_fn = Callbacks.diagnostic } else .{});
        return null;
    }
    fn stdinReady(_: ?*anyopaque) bool {
        if (@import("builtin").os.tag == .windows or @import("builtin").os.tag == .wasi) return true;
        var fds = [_]std.posix.pollfd{.{ .fd = std.Io.File.stdin().handle, .events = std.posix.POLL.IN, .revents = 0 }};
        return (std.posix.poll(&fds, 0) catch return true) > 0;
    }
    // The CLI's callbacks wrap process streams. User callbacks must not
    // automatically inherit the process's terminal or readiness state.
    export fn wasmz_bridge_process_stdio(h: *Host, input: bool) void {
        if (input) {
            h.stdin.ready_fn = stdinReady;
            h.stdin.terminal = std.Io.File.stdin().isTty(h.io) catch false;
        }
        h.stdout.terminal = std.Io.File.stdout().isTty(h.io) catch false;
        h.stderr.terminal = std.Io.File.stderr().isTty(h.io) catch false;
    }
    extern fn wasmz_component_instantiate_with(*Component, *const B.Provider, *?*Runtime) Error;
    extern fn wasmz_component_export_name(*const Component, usize, *B.Bytes) bool;
    extern fn wasmz_bridge_validate(*const Component, B.Bytes, B.Bytes, B.Bytes) bool;
    extern fn wasmz_bridge_state(*Runtime, *const fn (*anyopaque) callconv(.c) void) ?*anyopaque;
    extern fn wasmz_bridge_component(*Runtime) *const Component;
    extern fn wasmz_component_call(*Runtime, B.Bytes, B.Bytes, [*]const B.Value, usize, B.Sink, ?*anyopaque) Error;
    const Context = struct {
        io: std.Io.Threaded,
        state: *p2.State,
        fn get(raw: *anyopaque) *Context {
            return @ptrCast(@alignCast(raw));
        }
        fn init(raw: *anyopaque) callconv(.c) ?*anyopaque {
            const source: *Host = @ptrCast(@alignCast(raw));
            const ctx = alloc.create(Context) catch return null;
            ctx.io = .init(alloc, .{});
            var cfg = source.*;
            cfg.io = ctx.io.io();
            ctx.state = @ptrCast(@alignCast(p2.State.create(&cfg, alloc) catch {
                ctx.io.deinit();
                alloc.destroy(ctx);
                return null;
            }));
            return ctx;
        }
        fn destroy(raw: *anyopaque) callconv(.c) void {
            const ctx = get(raw);
            p2.State.destroy(ctx.state);
            ctx.io.deinit();
            alloc.destroy(ctx);
        }
        fn check(_: *anyopaque, iface: B.Bytes, member: B.Bytes, sig: B.Bytes, id: *u32) callconv(.c) c_int {
            const b = p2.resolveImport(iface.slice(), if (member.len == 0) null else member.slice()) catch |err| return if (err == error.UnsupportedVersion) 2 else 3;
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const expected = B.signature(arena.allocator(), b) catch return 1;
            if (!std.mem.eql(u8, expected, sig.slice())) return 1;
            if (b == .func) id.* = b.func.id;
            return 0;
        }
        fn dispatch(raw: *anyopaque, id: u32, args: [*]const B.Value, n: usize, sink: B.Sink, ctx: ?*anyopaque) callconv(.c) c_int {
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const a = arena.allocator();
            if (id >= p2.bindings.functions.len) return -1;
            const values = B.Value.unpack(a, args, n, 0) catch return -1;
            const v = get(raw).state.call(a, p2.bindings.functions[id].op, values) catch |err| return if (err == error.WasiExit) 1 else -1;
            const result = B.Value.from(a, v) catch return -1;
            return sink(ctx, &result);
        }
        fn drop(raw: *anyopaque, name: B.Bytes, rep: u32, borrowed: bool) callconv(.c) c_int {
            p2.State.drop(get(raw).state, .{ .name = name.slice(), .rep = rep, .borrowed = borrowed }) catch return -1;
            return 0;
        }
    };
    export fn wasmz_component_instantiate(component: ?*Component, value: ?*Host, out: ?*?*Runtime) Error {
        const result = out orelse return invalid();
        result.* = null;
        const cb = B.Provider{ .context = value orelse return invalid(), .check = Context.check, .create = Context.init, .destroy = Context.destroy, .call = Context.dispatch, .drop = Context.drop };
        return wasmz_component_instantiate_with(component orelse return invalid(), &cb, result);
    }
    const Target = struct { iface: B.Bytes, name: B.Bytes };
    fn find(c: *const Component, op: p2.bindings.Op) !Target {
        const expected = if (op == .cli_run_run) p2.bindings.command_exports[0] else p2.bindings.proxy_exports[0];
        var i: usize = 0;
        var name: B.Bytes = .{};
        var found: ?Target = null;
        while (wasmz_component_export_name(c, i, &name)) : (i += 1) {
            const bytes = name.slice();
            if (!std.mem.eql(u8, bytes[0 .. std.mem.indexOfScalar(u8, bytes, '@') orelse bytes.len], expected)) continue;
            if (found != null) return error.AmbiguousComponentExport;
            const iface = try p2.Interface.resolve(bytes);
            const key = p2.bindings.functions[@backingInt(op)].name;
            const f = try iface.lookup(key);
            var temp = std.heap.ArenaAllocator.init(alloc);
            defer temp.deinit();
            const sig = try B.signature(temp.allocator(), .{ .func = .{ .id = 0, .signature = f.signature } });
            if (f.op != op or !wasmz_bridge_validate(c, name, .of(key), .of(sig))) return error.SignatureMismatch;
            found = .{ .iface = name, .name = .of(key) };
        }
        return found orelse error.MissingComponentExport;
    }
    const Runner = struct {
        runtime: *Runtime,
        state: *p2.State,
        fn init(r: *Runtime) !Runner {
            const ctx = Context.get(wasmz_bridge_state(r, Context.destroy) orelse return error.CannotEnterComponent);
            return .{ .state = ctx.state, .runtime = r };
        }
        pub fn call(self: Runner, a: std.mem.Allocator, f: Target, args: []const wasmz.component.Value) !wasmz.component.Value {
            const inputs = try B.Value.pack(a, args);
            var got = B.Capture{ .a = a };
            if (wasmz_component_call(self.runtime, f.iface, f.name, inputs.ptr, inputs.len, B.Capture.receive, &got)) |err| {
                wasmz_error_delete(err);
                if (self.state.exit_code != null) return error.WasiExit;
                return error.ComponentTrap;
            }
            return got.value orelse error.MissingResult;
        }
    };
    export fn wasmz_component_run_command(value: ?*Runtime, status: ?*u8) Error {
        const r = value orelse return invalid();
        const out = status orelse return invalid();
        const runner = Runner.init(r) catch |err| return failure(err);
        const f = find(wasmz_bridge_component(r), .cli_run_run) catch |err| return failure(err);
        var temp = std.heap.ArenaAllocator.init(alloc);
        defer temp.deinit();
        p2.recordCall(.cli_run_run);
        const result = runner.call(temp.allocator(), f, &.{}) catch |err| {
            if (err != error.WasiExit) return failure(err);
            out.* = runner.state.exit_code.?;
            return null;
        };
        out.* = @intCast(result.tagged.tag);
        return null;
    }
    const Exchange = B.Exchange;
    export fn wasmz_bridge_world(c: *const Component, proxy: bool) c_int {
        _ = find(c, if (proxy) .http_incoming_handler_handle else .cli_run_run) catch |err| return if (err == error.MissingComponentExport) 0 else -1;
        return 1;
    }
    export fn wasmz_component_handle_http(value: ?*Runtime, exchange: ?*Exchange) Error {
        const r = value orelse return invalid();
        return wasmz_bridge_http(r, exchange orelse return invalid(), null);
    }
    export fn wasmz_bridge_http(r: *Runtime, x: *Exchange, trailers: ?B.Trailers) Error {
        var ext = B.Extended{ .exchange = x, .read = trailers orelse undefined };
        if (x.count > 1024 or (x.count != 0 and x.headers == null)) return invalid();
        const list = alloc.alloc(std.http.Header, x.count) catch |err| return failure(err);
        defer alloc.free(list);
        for (list, 0..) |*h, i| {
            const field = x.headers.?[i];
            h.* = .{ .name = field.name[0..field.name_len], .value = field.value[0..field.value_len] };
        }
        const runner = Runner.init(r) catch |err| return failure(err);
        const f = find(wasmz_bridge_component(r), .http_incoming_handler_handle) catch |err| return failure(err);
        p2.http.handleWith(runner.state, runner, f, .{ .method = std.mem.span(x.method), .path = std.mem.span(x.path), .authority = if (x.authority) |v| std.mem.span(v) else null, .https = x.https != 0, .headers = list, .read_trailers = if (trailers != null) B.Extended.trailers else null, .input = if (trailers != null) .{ .ctx = &ext, .read_fn = B.Extended.input } else .{ .ctx = x, .read_fn = Exchange.input } }, .{ .ctx = x, .start = Exchange.start, .output = .{ .ctx = x, .write_fn = Exchange.output }, .finish = Exchange.end }) catch |err| return failure(err);
        return null;
    }
    export fn wasmz_wasi2_set_ca_file(value: ?*Host, path: ?[*:0]const u8) Error {
        const h = value orelse return invalid();
        h.setCertificateFile(if (path) |p| std.mem.span(p) else null) catch |err| return failure(err);
        return null;
    }
};
