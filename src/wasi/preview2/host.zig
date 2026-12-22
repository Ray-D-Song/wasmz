const std = @import("std");
const wasmz = @import("wasmz");
const p2 = @import("root.zig");
const env = @import("../preview1/env_args.zig");
const streams = @import("io.zig");
const filesystem = @import("filesystem.zig");
const Clock = @import("../preview1/clock.zig").Clock;
const Allocator = std.mem.Allocator;
const V = wasmz.component.Value;
const Handle = wasmz.component.resources.Handle;
const Op = p2.bindings.Op;

const sockets = @import("sockets.zig");
const http = @import("http.zig");
pub const Permissions = struct { dns: bool = false, listen: bool = false, connect: bool = false, http: bool = false };
pub const Host = struct {
    permissions: Permissions = .{},
    io: std.Io,
    env_args: env.EnvArgs,
    cwd: ?[]const u8 = null,
    ca_file: ?[]const u8 = null,
    stdin: streams.Input = .{},
    stdout: streams.Output = .{},
    stderr: streams.Output = .{},
    clocks: Clock,
    resource_limit: usize = 65536,
    preopens: std.ArrayList(filesystem.Preopen) = .empty,

    pub fn init(a: Allocator, io: std.Io) Host {
        return .{ .io = io, .env_args = .init(a), .clocks = .init() };
    }

    pub fn deinit(self: *Host) void {
        for (self.preopens.items) |preopen| {
            preopen.dir.close(self.io);
            self.env_args.allocator.free(preopen.name);
        }
        self.preopens.deinit(self.env_args.allocator);
        if (self.ca_file) |path| self.env_args.allocator.free(path);
        if (self.cwd) |path| self.env_args.allocator.free(path);
        self.env_args.deinit();
        self.* = undefined;
    }

    pub fn setArgs(self: *Host, args: []const []const u8) !void {
        try self.env_args.setArgs(args);
    }

    pub fn setEnv(self: *Host, vars: []const env.EnvVar) !void {
        try self.env_args.setEnv(vars);
    }

    pub fn setCertificateFile(self: *Host, path: ?[]const u8) !void {
        const a = self.env_args.allocator;
        const copy = if (path) |p| try a.dupe(u8, p) else null;
        if (self.ca_file) |old| a.free(old);
        self.ca_file = copy;
    }

    pub fn setInitialCwd(self: *Host, path: ?[]const u8) !void {
        const a = self.env_args.allocator;
        const copy = if (path) |s| try a.dupe(u8, s) else null;
        if (self.cwd) |old| a.free(old);
        self.cwd = copy;
    }

    pub fn setStdin(self: *Host, input: streams.Input) void {
        self.stdin = input;
    }

    pub fn setStdout(self: *Host, output: streams.Output) void {
        self.stdout = output;
    }

    pub fn setStderr(self: *Host, output: streams.Output) void {
        self.stderr = output;
    }

    pub fn preopenDirectory(self: *Host, dir: std.Io.Dir, guest_path: []const u8, permissions: filesystem.Permissions) !void {
        if (!std.unicode.utf8ValidateSlice(guest_path) or std.mem.indexOfScalar(u8, guest_path, 0) != null) return error.InvalidPath;
        const a = self.env_args.allocator;
        const name = try a.dupe(u8, guest_path);
        errdefer a.free(name);
        const copy = try dir.openDir(self.io, ".", .{ .iterate = true, .follow_symlinks = false });
        errdefer copy.close(self.io);
        try self.preopens.append(a, .{ .dir = copy, .name = name, .permissions = permissions });
    }

    pub fn addToLinker(self: *Host, linker: *wasmz.ComponentLinker) void {
        linker.* = .{ .resolver = p2.resolveImport, .host = .{
            .context = self,
            .init = State.create,
            .deinit = State.destroy,
            .call = State.dispatch,
            .drop = State.drop,
        } };
    }
};

pub const Resource = union(enum) {
    input: streams.Reader,
    output: streams.Writer,
    pollable: streams.Pollable,
    io_error: streams.Failure,
    http: http.Resource,
    network,
    socket: sockets.Socket,
    lookup: *sockets.Lookup,
    incoming_datagrams,
    outgoing_datagrams,
    terminal_input,
    terminal_output,
    descriptor: *filesystem.Descriptor,
    directory_stream: filesystem.DirectoryStream,

    pub fn name(self: *const Resource) []const u8 {
        return switch (self.*) {
            .input => "wasi:io/streams#input-stream",
            .output => "wasi:io/streams#output-stream",
            .pollable => "wasi:io/poll#pollable",
            .io_error => "wasi:io/error#error",
            .http => |r| r.name(),
            .network => "wasi:sockets/network#network",
            .socket => |s| if (s.tcp) "wasi:sockets/tcp#tcp-socket" else "wasi:sockets/udp#udp-socket",
            .lookup => "wasi:sockets/ip-name-lookup#resolve-address-stream",
            .incoming_datagrams => "wasi:sockets/udp#incoming-datagram-stream",
            .outgoing_datagrams => "wasi:sockets/udp#outgoing-datagram-stream",
            .terminal_input => "wasi:cli/terminal-input#terminal-input",
            .terminal_output => "wasi:cli/terminal-output#terminal-output",
            .descriptor => "wasi:filesystem/types#descriptor",
            .directory_stream => "wasi:filesystem/types#directory-entry-stream",
        };
    }
};

pub const Entry = struct {
    data: Resource,
    parent: ?*Entry,
    children: usize = 0,
};

pub const State = struct {
    allocator: Allocator,
    config: Host,
    seed: [2]u64,
    exit_code: ?u8 = null,
    entries: std.AutoArrayHashMapUnmanaged(u32, *Entry) = .empty,
    next: u32 = 1,

    pub fn create(raw: *anyopaque, a: Allocator) !*anyopaque {
        const source: *Host = @ptrCast(@alignCast(raw));
        const self = try a.create(State);
        errdefer a.destroy(self);
        self.* = .{ .allocator = a, .config = .init(a, source.io), .seed = undefined };
        errdefer self.config.deinit();
        try self.config.setArgs(source.env_args.args);
        try self.config.setEnv(source.env_args.env);
        try self.config.setInitialCwd(source.cwd);
        try self.config.setCertificateFile(source.ca_file);
        for (source.preopens.items) |p| try self.config.preopenDirectory(p.dir, p.name, p.permissions);
        self.config.stdin = source.stdin;
        self.config.stdout = source.stdout;
        self.config.stderr = source.stderr;
        self.config.clocks = source.clocks;
        self.config.permissions = source.permissions;
        self.config.resource_limit = source.resource_limit;
        source.io.random(std.mem.asBytes(&self.seed));
        return self;
    }

    pub fn from(instance: *wasmz.ComponentInstance) !*State {
        const provider = instance.provider orelse return error.MissingComponentHost;
        if (provider.call != dispatch) return error.MissingComponentHost;
        return @ptrCast(@alignCast(provider.context));
    }

    pub fn destroy(raw: *anyopaque) void {
        const self: *State = @ptrCast(@alignCast(raw));
        while (self.entries.pop()) |kv| self.release(kv.value);
        self.entries.deinit(self.allocator);
        self.config.deinit();
        self.allocator.destroy(self);
    }

    fn release(self: *State, entry: *Entry) void {
        switch (entry.data) {
            .http => |r| r.release(),
            .socket => |*s| s.close(),
            .lookup => |l| l.destroy(self),
            .descriptor => |d| d.release(),
            .directory_stream => |s| s.dir.close(self.config.io),
            .input => |s| if (s.file) |f| f.deinit(),
            .output => |s| if (s.file) |f| f.deinit(),
            else => {},
        }
        self.allocator.destroy(entry);
    }

    pub fn add(self: *State, data: Resource, parent: ?*Entry) !V {
        if (self.next == 0 or self.entries.count() >= self.config.resource_limit) return error.ResourceLimitExceeded;
        const item = try self.allocator.create(Entry);
        errdefer self.allocator.destroy(item);
        item.* = .{ .data = data, .parent = parent };
        const id = self.next;
        try self.entries.putNoClobber(self.allocator, id, item);
        self.next +%= 1;
        if (parent) |p| p.children += 1;
        return .{ .handle = .{ .name = data.name(), .rep = id } };
    }

    pub fn get(self: *State, h: Handle) !*Entry {
        const entry = self.entries.get(h.rep) orelse return error.InvalidHandle;
        if (!std.mem.eql(u8, h.name, entry.data.name())) return error.InvalidHandle;
        return entry;
    }

    pub fn drop(raw: *anyopaque, h: Handle) !void {
        const self: *State = @ptrCast(@alignCast(raw));
        if (h.borrowed) return error.ExpectedOwnedHandle;
        const entry = try self.get(h);
        if (entry.children != 0) return error.ResourceHasChildren;
        if (entry.parent) |p| p.children -= 1;
        _ = self.entries.swapRemove(h.rep);
        self.release(entry);
    }

    fn dispatch(raw: *anyopaque, a: Allocator, id: u32, args: []const V) !V {
        const self: *State = @ptrCast(@alignCast(raw));
        return self.call(a, p2.bindings.functions[id].op, args);
    }

    pub fn call(self: *State, a: Allocator, op: Op, args: []const V) !V {
        p2.recordCall(op);
        if (op == .cli_run_run or op == .http_incoming_handler_handle) return error.ExpectedGuestExport;
        return switch (p2.bindings.functions[@backingInt(op)].package) {
            .cli => @import("cli.zig").call(self, a, op, args),
            .io => streams.call(self, a, op, args),
            .clocks => @import("clocks.zig").call(self, a, op, args),
            .random => @import("random.zig").call(self, a, op, args),
            .filesystem => filesystem.call(self, a, op, args),
            .sockets => sockets.call(self, a, op, args),
            .http => http.call(self, a, op, args),
        };
    }
};
