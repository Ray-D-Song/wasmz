const std = @import("std");
const wasmz = @import("wasmz");
const wasi_preview1 = @import("wasi").preview1;
const p2 = @import("wasi").preview2;
const mmap = @import("../utils/mmap.zig");
const args_mod = @import("args.zig");
const diag_mod = @import("diag.zig");
const errors = @import("errors.zig");

const CliArgs = args_mod.CliArgs;
const DiagSession = diag_mod.DiagSession;
const Engine = wasmz.Engine;
const Module = wasmz.Module;
const Store = wasmz.Store;
const Instance = wasmz.Instance;
const Linker = wasmz.Linker;
const RawVal = wasmz.RawVal;

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    cli: *const CliArgs,
    mapped: mmap.MappedFile,
    engine: Engine,
    arc_module: wasmz.ArcModule,
    store: Store,
    instance: Instance,
    linker: Linker,
    wasi_host: ?wasi_preview1.Host,
    diag: DiagSession,
    component: ?wasmz.Component,

    pub fn init(
        self: *Runtime,
        allocator: std.mem.Allocator,
        io: std.Io,
        environ: *const std.process.Environ.Map,
        cli: *const CliArgs,
    ) void {
        self.allocator = allocator;
        self.io = io;
        self.cli = cli;
        self.linker = Linker.empty;
        self.wasi_host = null;
        self.diag = DiagSession.init(environ, cli.mem_trace);

        const file_path = cli.file_path;
        const file = std.Io.Dir.cwd().openFile(io, file_path, .{}) catch |err|
            errors.fatal("Unable to open {s}: {s}", .{ file_path, @errorName(err) });
        defer file.close(io);

        self.mapped = mmap.mapFile(file, io) catch |err| switch (err) {
            error.EmptyFile => errors.fatal("{s}: file is empty", .{file_path}),
            error.MapFailed => errors.fatal("Failed to mmap {s}", .{file_path}),
        };
        const wasm_bytes = self.mapped.data;
        self.diag.mark(.after_mmap);

        const use_eager_compile = cli.eagerCompilePolicy(wasm_bytes.len);

        self.engine = Engine.init(allocator, .{
            .legacy_exceptions = cli.legacy_exceptions,
            .mem_limit_bytes = if (cli.mem_limit_mb) |mb| mb * 1024 * 1024 else null,
            .eager_compile = cli.serve != null or use_eager_compile,
            .validate = !cli.no_validate,
        }) catch |err| errors.fatal("Failed to initialize engine: {s}", .{@errorName(err)});

        self.component = null;
        if ((wasmz.component.parser.detect(wasm_bytes) catch .core) == .component) {
            if (cli.func_name != null or cli.reactor or cli.no_validate or cli.legacy_exceptions)
                errors.fatal("Core function calls, --reactor, --no-validate and --legacy-exceptions are incompatible with components", .{});
            var diag: wasmz.component.parser.Diagnostic = .{};
            self.component = wasmz.Component.compileWithDiagnostic(self.engine, wasm_bytes, &diag) catch |err|
                errors.fatal("Failed to compile component {s} at 0x{x} (path {any}): {s}", .{ file_path, diag.offset, diag.path[0..diag.depth], @errorName(err) });
            self.diag.mark(.after_compile);
            return;
        }

        if (cli.ca_file != null or cli.serve != null or cli.allow_dns or cli.allow_listen or cli.allow_connect or cli.allow_http or cli.directories.len != 0 or cli.readonly_directories.len != 0 or cli.environment.len != 0 or cli.initial_cwd != null)
            errors.fatal("Network permissions, --dir, --dir-ro, --env and --cwd currently require a component", .{});

        self.arc_module = Module.compileArc(self.engine, wasm_bytes) catch |err|
            errors.fatal("Failed to compile {s}: {s}", .{ file_path, @errorName(err) });
        self.diag.mark(.after_compile);

        self.store = Store.init(allocator, self.engine, io) catch |err|
            errors.fatal("Failed to init store: {s}", .{@errorName(err)});
        if (cli.mem_limit_mb != null) self.store.linkBudget();
        self.diag.mark(.after_store);

        if (errors.moduleNeedsWasi(self.arc_module.value)) {
            self.wasi_host = wasi_preview1.Host.init(allocator, io);
            self.wasi_host.?.setArgs(cli.wasi_args) catch |err|
                errors.fatal("Failed to set WASI args: {s}", .{@errorName(err)});
            self.wasi_host.?.addToLinker(&self.linker, allocator) catch |err|
                errors.fatal("Failed to add WASI to linker: {s}", .{@errorName(err)});
        }

        self.instance = Instance.init(&self.store, self.arc_module.retain(), self.linker) catch |err| {
            wasmz.printInitError(self.arc_module, self.linker, err);
            std.process.exit(1);
        };
        self.instance.mem_trace = cli.mem_trace;
        self.diag.mark(.after_instantiate);
        self.diag.setupOnExit(
            if (self.wasi_host) |*h| h else null,
            &self.store,
            &self.instance,
            cli.mem_stats,
        );

        self.runPreamble();
    }

    const Stream = struct {
        file: std.Io.File,
        io: std.Io,

        fn write(raw: ?*anyopaque, bytes: []const u8) !void {
            const stream: *Stream = @ptrCast(@alignCast(raw.?));
            try stream.file.writeStreamingAll(stream.io, bytes);
        }

        fn read(raw: ?*anyopaque, bytes: []u8) !usize {
            const stream: *Stream = @ptrCast(@alignCast(raw.?));
            return stream.file.readStreaming(stream.io, &.{bytes});
        }

        fn ready(raw: ?*anyopaque) bool {
            if (@import("builtin").os.tag == .windows or @import("builtin").os.tag == .wasi) return true;
            const stream: *Stream = @ptrCast(@alignCast(raw.?));
            var fds = [_]std.posix.pollfd{.{ .fd = stream.file.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            return (std.posix.poll(&fds, 0) catch return true) > 0;
        }

        fn output(self: *Stream) p2.Output {
            return .{ .ctx = self, .write_fn = write, .terminal = self.file.isTty(self.io) catch false };
        }
    };

    pub fn runComponent(self: *Runtime, component: wasmz.Component, stdout: *std.Io.Writer) !u8 {
        if (self.cli.serve == null) _ = p2.findExport(component, .cli_run_run) catch |err| {
            if (err != error.MissingComponentExport) return err;
            try stdout.writeAll("Component exports:\n");
            for (component.exports().keys()) |name| try stdout.print("  {s}\n", .{name});
            return 0;
        };
        var input = Stream{ .file = .stdin(), .io = self.io };
        var output = Stream{ .file = .stdout(), .io = self.io };
        var stderr = Stream{ .file = .stderr(), .io = self.io };
        var cfg = p2.Host.init(self.allocator, self.io);
        defer cfg.deinit();
        cfg.permissions = .{ .dns = self.cli.allow_dns, .listen = self.cli.allow_listen, .connect = self.cli.allow_connect, .http = self.cli.allow_http };
        try cfg.setArgs(self.cli.wasi_args);
        try cfg.setCertificateFile(self.cli.ca_file);
        try cfg.setInitialCwd(self.cli.initial_cwd);
        const env = try self.allocator.alloc(p2.EnvVar, self.cli.environment.len);
        defer self.allocator.free(env);
        for (self.cli.environment, env) |value, *entry| {
            const eq = std.mem.indexOfScalar(u8, value, '=') orelse return error.ExpectedEnvironmentAssignment;
            if (eq == 0) return error.ExpectedEnvironmentAssignment;
            entry.* = .{ .key = value[0..eq], .value = value[eq + 1 ..] };
        }
        try cfg.setEnv(env);
        for (self.cli.readonly_directories) |value| try self.preopenDirectory(&cfg, value, false);
        for (self.cli.directories) |value| try self.preopenDirectory(&cfg, value, true);
        cfg.setStdin(.{ .ctx = &input, .read_fn = Stream.read, .ready_fn = Stream.ready, .terminal = input.file.isTty(self.io) catch false });
        cfg.setStdout(output.output());
        cfg.setStderr(stderr.output());
        if (self.cli.serve) |address| return @import("serve.zig").serve(&cfg, component, address);
        var linker: wasmz.ComponentLinker = .{};
        cfg.addToLinker(&linker);
        var diag: wasmz.component.linker.Diagnostic = .{};
        const inst = wasmz.ComponentInstance.init(self.allocator, self.io, component, linker, &diag) catch |err| {
            if (diag.interface.len > 0) std.debug.print("Failed to link {s}#{s}: {s}\n", .{ diag.interface, diag.member, @errorName(err) });
            return err;
        };
        defer inst.deinit();
        self.diag.mark(.after_instantiate);
        for (inst.modules) |*m| m.mem_trace = self.cli.mem_trace;
        defer if (self.cli.mem_stats) {
            for (inst.modules) |*m| wasmz.profiling.printMemStats(&inst.store, m);
        };
        self.diag.mark(.before_start);
        const code = p2.runCommand(inst) catch |err| {
            if (inst.trap) |trap| {
                const message = try trap.allocPrint(self.allocator);
                defer self.allocator.free(message);
                std.debug.print("Component trap: {s}\n", .{message});
            }
            return err;
        };
        self.diag.mark(.after_start);
        self.diag.printStartReturn();
        return code;
    }

    fn preopenDirectory(self: *Runtime, cfg: *p2.Host, value: []const u8, writable: bool) !void {
        const split = std.mem.indexOf(u8, value, "::") orelse return error.ExpectedDirectoryMapping;
        if (split == 0 or split + 2 == value.len) return error.ExpectedDirectoryMapping;
        const dir = try std.Io.Dir.cwd().openDir(self.io, value[0..split], .{ .iterate = true });
        defer dir.close(self.io);
        try cfg.preopenDirectory(dir, value[split + 2 ..], .{ .write = writable });
    }

    pub fn deinit(self: *Runtime) void {
        if (self.component) |c| {
            c.deinit();
            self.engine.deinit();
            mmap.unmap(self.mapped);
            self.* = undefined;
            return;
        }
        if (self.cli.mem_stats) wasmz.profiling.printMemStats(&self.store, &self.instance);
        self.instance.deinit();
        self.linker.deinit(self.allocator);
        if (self.wasi_host) |*h| h.deinit();
        self.store.deinit();
        if (self.arc_module.releaseUnwrap()) |m| {
            var mod = m;
            mod.deinit();
        }
        self.engine.deinit();
        mmap.unmap(self.mapped);
        self.* = undefined;
    }

    pub fn module(self: *const Runtime) *const Module {
        return self.arc_module.value;
    }

    pub fn listExports(self: *const Runtime, stdout: *std.Io.Writer) void {
        const m = self.module();
        if (m.exports.count() == 0) {
            stdout.writeAll("(module has no exported functions)\n") catch {};
            return;
        }
        stdout.writeAll("Exported functions:\n") catch {};
        var iter = m.exports.iterator();
        while (iter.next()) |entry| {
            stdout.print("  {s}\n", .{entry.key_ptr.*}) catch {};
        }
    }

    pub fn runStart(self: *Runtime) void {
        self.diag.mark(.before_start);
        const result = self.instance.call("_start", &.{}) catch |err|
            errors.fatal("Failed to call _start: {s}", .{@errorName(err)});
        if (result == .trap) errors.fatalTrap(result.trap, self.allocator, self.module(), "trap");
        self.diag.mark(.after_start);
        self.diag.printStartReturn();
    }

    pub fn callExport(
        self: *Runtime,
        stdout: *std.Io.Writer,
        func_name: []const u8,
        i32_args: []const []const u8,
    ) void {
        var call_args: std.ArrayList(RawVal) = .empty;
        defer call_args.deinit(self.allocator);

        for (i32_args) |arg| {
            const val = std.fmt.parseInt(i32, arg, 10) catch
                errors.fatal("Argument \"{s}\" is not a valid i32", .{arg});
            call_args.append(self.allocator, RawVal.from(val)) catch |err|
                errors.fatal("Failed to append arg: {s}", .{@errorName(err)});
        }

        const result = self.instance.call(func_name, call_args.items) catch |err|
            errors.fatal("Failed to call \"{s}\": {s}", .{ func_name, @errorName(err) });

        switch (result) {
            .ok => |val| if (val) |v| stdout.print("{d}\n", .{v.readAs(i32)}) catch {},
            .trap => |t| errors.fatalTrap(t, self.allocator, self.module(), "trap"),
        }
    }

    fn runPreamble(self: *Runtime) void {
        if (self.instance.runStartFunction() catch |err|
            errors.fatal("Failed to run start function: {s}", .{@errorName(err)})) |result|
        {
            if (result == .trap) errors.fatalTrap(result.trap, self.allocator, self.arc_module.value, "start function trapped");
        }
        self.diag.mark(.after_run_start);

        if (self.cli.reactor) {
            if (self.instance.initializeReactor() catch |err|
                errors.fatal("Failed to call _initialize: {s}", .{@errorName(err)})) |res|
            {
                if (res == .trap) errors.fatalTrap(res.trap, self.allocator, self.arc_module.value, "_initialize trapped");
            }
        }
    }
};
