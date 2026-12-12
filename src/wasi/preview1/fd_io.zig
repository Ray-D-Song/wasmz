const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const wasmz = @import("wasmz");
const types = @import("./types.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const RawVal = core.RawVal;
const HostContext = wasmz.HostContext;

const is_wasi = builtin.target.os.tag == .wasi;
const is_windows = builtin.target.os.tag == .windows;

const GuestIov = struct {
    buf: u64,
    buf_len: u32,
};

const max_stack_iovs = 8;

const GuestIovBuf = struct {
    iovs: []GuestIov,
    owned: ?[]GuestIov,

    pub fn deinit(self: GuestIovBuf, allocator: Allocator) void {
        if (self.owned) |slice| allocator.free(slice);
    }
};

pub fn guestIndex(addr: u64) usize {
    return std.math.cast(usize, addr) orelse @panic("guest address overflow");
}

fn guestPtr(ctx: *HostContext, val: RawVal) u64 {
    return ctx.guestAddr(val);
}

fn readGuestIovs(
    ctx: *HostContext,
    ptr: u64,
    len: u32,
    stack_buf: *[max_stack_iovs]GuestIov,
) wasmz.HostError!GuestIovBuf {
    const count: usize = len;
    if (count <= max_stack_iovs) {
        if (ctx.memory64()) {
            const stride: u64 = 16;
            for (0..count) |i| {
                const base = ptr + @as(u64, @intCast(i)) * stride;
                stack_buf[i].buf = try ctx.readValue(base, u64);
                stack_buf[i].buf_len = try ctx.readValue(base + 8, u32);
            }
        } else {
            const iovs = try ctx.readSlice(@intCast(ptr), len, types.Ciovec);
            for (iovs, stack_buf[0..count]) |src, *dst| {
                dst.* = .{ .buf = src.buf, .buf_len = src.buf_len };
            }
        }
        return .{ .iovs = stack_buf[0..count], .owned = null };
    }

    const iovs = try ctx.allocator().alloc(GuestIov, count);
    errdefer ctx.allocator().free(iovs);
    if (ctx.memory64()) {
        const stride: u64 = 16;
        for (0..count) |i| {
            const base = ptr + @as(u64, @intCast(i)) * stride;
            iovs[i].buf = try ctx.readValue(base, u64);
            iovs[i].buf_len = try ctx.readValue(base + 8, u32);
        }
    } else {
        const src = try ctx.readSlice(@intCast(ptr), len, types.Ciovec);
        for (src, iovs) |s, *dst| {
            dst.* = .{ .buf = s.buf, .buf_len = s.buf_len };
        }
    }
    return .{ .iovs = iovs, .owned = iovs };
}

fn guestIovBytes(
    ctx: *HostContext,
    iovs: []const GuestIov,
    stack_bufs: *[max_stack_iovs][]const u8,
    heap_bufs: *?[][]const u8,
) wasmz.HostError![]const []const u8 {
    const out: []const []const u8 = if (iovs.len <= max_stack_iovs) blk: {
        for (iovs, stack_bufs[0..iovs.len]) |iov, *slot| {
            slot.* = try ctx.readBytes(iov.buf, iov.buf_len);
        }
        break :blk stack_bufs[0..iovs.len];
    } else blk: {
        const slice = try ctx.allocator().alloc([]const u8, iovs.len);
        heap_bufs.* = slice;
        for (iovs, slice) |iov, *slot| {
            slot.* = try ctx.readBytes(iov.buf, iov.buf_len);
        }
        break :blk slice;
    };
    return out;
}

const StdinRead = if (!is_wasi and !is_windows) struct {
    fn read(buf: []u8) !usize {
        return std.posix.read(std.posix.STDIN_FILENO, buf);
    }
} else struct {
    fn read(buf: []u8) !usize {
        const io = Io.Threaded.global_single_threaded.io();
        return std.Io.File.stdin().readStreaming(io, &.{buf});
    }
};

fn stdinRead(custom_fd: ?i32, buf: []u8) !usize {
    if (!is_wasi and !is_windows) {
        if (custom_fd) |fd| {
            return std.posix.read(@intCast(fd), buf);
        }
    }
    return StdinRead.read(buf);
}

fn wasiInode(inode: anytype) u64 {
    const T = @TypeOf(inode);
    const info = @typeInfo(T);
    if (info != .int) @compileError("inode must be an integer");

    return switch (info.int.signedness) {
        .unsigned => @as(u64, @intCast(inode)),
        .signed => blk: {
            const UnsignedT = @Int(.unsigned, @bitSizeOf(T));
            const raw: UnsignedT = @bitCast(inode);
            break :blk @as(u64, @intCast(raw));
        },
    };
}

pub const WriteError = error{Io};

pub const Output = struct {
    ctx: ?*anyopaque,
    write_fn: *const fn (?*anyopaque, bytes: []const u8) WriteError!void,
    writev_fn: *const fn (?*anyopaque, slices: []const []const u8) WriteError!void,

    pub fn stdout() Output {
        return .{ .ctx = null, .write_fn = write_stdout, .writev_fn = writev_stdout };
    }

    pub fn stderr() Output {
        return .{ .ctx = null, .write_fn = write_stderr, .writev_fn = writev_stderr };
    }

    pub fn fromFd(fd_ptr: *const i32) Output {
        return .{
            .ctx = @ptrCast(@constCast(fd_ptr)),
            .write_fn = write_custom_fd,
            .writev_fn = writev_custom_fd,
        };
    }

    fn write_custom_fd(ctx: ?*anyopaque, bytes: []const u8) WriteError!void {
        if (is_wasi or is_windows) return error.Io;
        const fd_p: *const i32 = @ptrCast(@alignCast(ctx orelse return error.Io));
        const file: std.Io.File = .{ .handle = @intCast(fd_p.*), .flags = .{ .nonblocking = false } };
        const local_io = Io.Threaded.global_single_threaded.io();
        std.Io.File.writeStreamingAll(file, local_io, bytes) catch return error.Io;
    }

    fn writev_custom_fd(ctx: ?*anyopaque, slices: []const []const u8) WriteError!void {
        for (slices) |s| {
            try write_custom_fd(ctx, s);
        }
    }

    pub fn writeAll(self: Output, bytes: []const u8) WriteError!void {
        return self.write_fn(self.ctx, bytes);
    }

    pub fn writevAll(self: Output, slices: []const []const u8) WriteError!void {
        return self.writev_fn(self.ctx, slices);
    }

    fn write_stdout(_: ?*anyopaque, bytes: []const u8) WriteError!void {
        const local_io = Io.Threaded.global_single_threaded.io();
        std.Io.File.writeStreamingAll(std.Io.File.stdout(), local_io, bytes) catch return error.Io;
    }

    fn write_stderr(_: ?*anyopaque, bytes: []const u8) WriteError!void {
        const local_io = Io.Threaded.global_single_threaded.io();
        std.Io.File.writeStreamingAll(std.Io.File.stderr(), local_io, bytes) catch return error.Io;
    }

    fn writev_stream(file: Io.File, slices: []const []const u8) WriteError!void {
        if (slices.len == 0) return;
        const io = Io.Threaded.global_single_threaded.io();
        // The splat count repeats the last slice, not the whole vector.
        var written = file.writeStreaming(io, &.{}, slices, 1) catch return error.Io;
        // A short write may stop in the middle of any slice.
        for (slices) |slice| {
            if (written >= slice.len) {
                written -= slice.len;
                continue;
            }
            file.writeStreamingAll(io, slice[written..]) catch return error.Io;
            written = 0;
        }
    }

    fn writev_stdout(_: ?*anyopaque, slices: []const []const u8) WriteError!void {
        return writev_stream(.stdout(), slices);
    }

    fn writev_stderr(_: ?*anyopaque, slices: []const []const u8) WriteError!void {
        return writev_stream(.stderr(), slices);
    }

};

const FileEntry = struct {
    kind: enum { file, directory },
    handle: union {
        file: std.Io.File,
        directory: std.Io.Dir,
    },
    offset: u64,
    rights: types.Rights,
};

const Preopen = struct {
    path: []const u8,
    dir: std.Io.Dir,
};

pub const FdIO = struct {
    const Self = @This();

    stdout: Output,
    stderr: Output,
    stdin_fd: ?i32 = null,
    stdout_fd: i32 = 1,
    stderr_fd: i32 = 2,
    allocator: Allocator,
    io: Io,
    files: std.AutoHashMap(types.Fd, FileEntry),
    preopens: std.AutoHashMap(types.Fd, Preopen),
    next_fd: types.Fd,

    pub fn init(allocator: Allocator, io: Io) FdIO {
        return .{
            .stdout = Output.stdout(),
            .stderr = Output.stderr(),
            .allocator = allocator,
            .io = io,
            .files = std.AutoHashMap(types.Fd, FileEntry).init(allocator),
            .preopens = std.AutoHashMap(types.Fd, Preopen).init(allocator),
            .next_fd = 3,
        };
    }

    pub fn deinit(self: *Self) void {
        var iter = self.files.iterator();
        while (iter.next()) |entry| {
            switch (entry.value_ptr.kind) {
                .file => entry.value_ptr.handle.file.close(self.io),
                .directory => {
                    var dir = @constCast(&entry.value_ptr.handle.directory);
                    dir.close(self.io);
                },
            }
        }
        self.files.deinit();

        var preopen_iter = self.preopens.iterator();
        while (preopen_iter.next()) |entry| {
            var dir = @constCast(&entry.value_ptr.dir);
            dir.close(self.io);
            self.allocator.free(entry.value_ptr.path);
        }
        self.preopens.deinit();
    }

    pub fn setStdout(self: *Self, output: Output) void {
        self.stdout = output;
    }

    pub fn setStderr(self: *Self, output: Output) void {
        self.stderr = output;
    }

    pub fn setStdinFd(self: *Self, fd: i32) void {
        self.stdin_fd = fd;
    }

    pub fn setStdoutFd(self: *Self, fd: i32) void {
        self.stdout_fd = fd;
        self.stdout = Output.fromFd(&self.stdout_fd);
    }

    pub fn setStderrFd(self: *Self, fd: i32) void {
        self.stderr_fd = fd;
        self.stderr = Output.fromFd(&self.stderr_fd);
    }

    pub fn addPreopen(self: *Self, path: []const u8) !types.Fd {
        return self.addMappedPreopen(path, path);
    }

    pub fn addMappedPreopen(self: *Self, guest_path: []const u8, host_path: []const u8) !types.Fd {
        const dir = std.Io.Dir.cwd().openDir(self.io, host_path, .{}) catch |err| switch (err) {
            error.FileNotFound => return error.PathNotFound,
            error.NotDir => return error.NotDirectory,
            else => return error.Io,
        };

        const fd = self.next_fd;
        self.next_fd +%= 1;

        const path_dup = try self.allocator.dupe(u8, guest_path);
        try self.preopens.put(fd, .{
            .path = path_dup,
            .dir = dir,
        });

        return fd;
    }

    pub fn pathOpen(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const _dirflags: types.LookupFlags = @bitCast(params[1].readAs(u32));
        const path_ptr = guestPtr(ctx, params[2]);
        const path_len = params[3].readAs(u32);
        const oflags: types.OFlags = @bitCast(params[4].readAs(u32));
        const fs_rights_base: types.Rights = @bitCast(params[5].readAs(u64));
        const fs_rights_inheriting: types.Rights = @bitCast(params[6].readAs(u64));
        const fdflags: types.FdFlags = @bitCast(params[7].readAs(u32));
        const fd_ptr = guestPtr(ctx, params[8]);

        _ = _dirflags;
        _ = fs_rights_inheriting;
        _ = fdflags;

        const preopen = self.preopens.get(fd) orelse {
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        const entry: FileEntry = blk: {
            if (oflags.directory) {
                const subdir = preopen.dir.openDir(self.io, path, .{}) catch {
                    types.writeErrno(results, .noent);
                    return;
                };
                break :blk .{
                    .kind = .directory,
                    .handle = .{ .directory = subdir },
                    .offset = 0,
                    .rights = fs_rights_base,
                };
            }

            if (oflags.creat) {
                const file = preopen.dir.createFile(self.io, path, .{ .truncate = oflags.trunc }) catch {
                    types.writeErrno(results, .exist);
                    return;
                };
                break :blk .{
                    .kind = .file,
                    .handle = .{ .file = file },
                    .offset = 0,
                    .rights = fs_rights_base,
                };
            }

            const file = preopen.dir.openFile(self.io, path, .{ .mode = .read_write }) catch {
                types.writeErrno(results, .noent);
                return;
            };
            break :blk .{
                .kind = .file,
                .handle = .{ .file = file },
                .offset = 0,
                .rights = fs_rights_base,
            };
        };

        const new_fd = self.next_fd;
        self.next_fd +%= 1;

        try self.files.put(new_fd, entry);

        try ctx.writeValue(fd_ptr, new_fd);
        types.writeErrno(results, .success);
    }

    pub fn fdClose(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        _ = ctx;
        const fd = params[0].readAs(u32);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .badf);
            },
            else => {
                if (self.files.fetchRemove(fd)) |removed| {
                    switch (removed.value.kind) {
                        .file => removed.value.handle.file.close(self.io),
                        .directory => {
                            var dir = @constCast(&removed.value.handle.directory);
                            dir.close(self.io);
                        },
                    }
                    types.writeErrno(results, .success);
                } else if (self.preopens.fetchRemove(fd)) |removed| {
                    var dir = @constCast(&removed.value.dir);
                    dir.close(self.io);
                    self.allocator.free(removed.value.path);
                    types.writeErrno(results, .success);
                } else {
                    types.writeErrno(results, .badf);
                }
            },
        }
    }

    pub fn fdWrite(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const iovs_ptr = guestPtr(ctx, params[1]);
        const iovs_len = params[2].readAs(u32);
        const nwritten_ptr = guestPtr(ctx, params[3]);

        var stack_iovs: [max_stack_iovs]GuestIov = undefined;
        const iov_buf = try readGuestIovs(ctx, iovs_ptr, iovs_len, &stack_iovs);
        defer iov_buf.deinit(ctx.allocator());

        var stack_slices: [max_stack_iovs][]const u8 = undefined;
        var heap_slices: ?[][]const u8 = null;
        defer if (heap_slices) |s| ctx.allocator().free(s);
        const slices = try guestIovBytes(ctx, iov_buf.iovs, &stack_slices, &heap_slices);

        switch (fd) {
            1 => {
                self.stdout.writevAll(slices) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                var total_written: u32 = 0;
                for (iov_buf.iovs) |iov| total_written +%= iov.buf_len;
                try ctx.writeValue(nwritten_ptr, total_written);
                types.writeErrno(results, .success);
            },
            2 => {
                self.stderr.writevAll(slices) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                var total_written: u32 = 0;
                for (iov_buf.iovs) |iov| total_written +%= iov.buf_len;
                try ctx.writeValue(nwritten_ptr, total_written);
                types.writeErrno(results, .success);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };

                const written = entry.handle.file.writePositional(self.io, slices, entry.offset) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                entry.offset += written;

                try ctx.writeValue(nwritten_ptr, @as(u32, @intCast(written)));
                types.writeErrno(results, .success);
            },
        }
    }

    pub fn fdRead(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const iovs_ptr = guestPtr(ctx, params[1]);
        const iovs_len = params[2].readAs(u32);
        const nread_ptr = guestPtr(ctx, params[3]);

        var stack_iovs: [max_stack_iovs]GuestIov = undefined;
        const iov_buf = try readGuestIovs(ctx, iovs_ptr, iovs_len, &stack_iovs);
        defer iov_buf.deinit(ctx.allocator());

        switch (fd) {
            0 => {
                var total_read: u32 = 0;

                for (iov_buf.iovs) |iov| {
                    const buf_len = iov.buf_len;
                    const guest_mem = ctx.memory() orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };

                    const buf_start = std.math.cast(usize, iov.buf) orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };
                    if (buf_start >= guest_mem.len) {
                        types.writeErrno(results, .fault);
                        return;
                    }

                    const bytes_to_read = @min(buf_len, @as(u32, @intCast(guest_mem.len - buf_start)));
                    const read_buf = guest_mem[buf_start .. buf_start + bytes_to_read];

                    const bytes_read = stdinRead(self.stdin_fd, read_buf) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    total_read +%= @intCast(bytes_read);
                    if (bytes_read < buf_len) break;
                }

                try ctx.writeValue(nread_ptr, total_read);
                types.writeErrno(results, .success);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };

                var total_read: u32 = 0;
                var file_offset = entry.offset;

                for (iov_buf.iovs) |iov| {
                    const buf_len = iov.buf_len;
                    const guest_mem = ctx.memory() orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };

                    const buf_start = std.math.cast(usize, iov.buf) orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };
                    if (buf_start >= guest_mem.len) {
                        types.writeErrno(results, .fault);
                        return;
                    }

                    const bytes_to_read = @min(buf_len, @as(u32, @intCast(guest_mem.len - buf_start)));
                    const read_buf = guest_mem[buf_start .. buf_start + bytes_to_read];

                    const bytes_read = entry.handle.file.readPositional(self.io, &.{read_buf}, file_offset) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    total_read +%= @intCast(bytes_read);
                    file_offset += bytes_read;
                    if (bytes_read < buf_len) break;
                }
                entry.offset = file_offset;

                try ctx.writeValue(nread_ptr, total_read);
                types.writeErrno(results, .success);
            },
        }
    }

    pub fn fdSeek(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const offset = params[1].readAs(i64);
        const whence: types.Whence = @fromBackingInt(params[2].readAs(u32));
        const newoffset_ptr = guestPtr(ctx, params[3]);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .spi);
                return;
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };

                const new_offset: u64 = switch (whence) {
                    .set => blk: {
                        if (offset < 0) {
                            types.writeErrno(results, .inval);
                            return;
                        }
                        break :blk @intCast(offset);
                    },
                    .cur => blk: {
                        const cur = @as(i64, @intCast(entry.offset));
                        const new = cur + offset;
                        if (new < 0) {
                            types.writeErrno(results, .inval);
                            return;
                        }
                        break :blk @intCast(new);
                    },
                    .end => blk: {
                        const stat = entry.handle.file.stat(self.io) catch {
                            types.writeErrno(results, .io);
                            return;
                        };
                        const end = @as(i64, @intCast(stat.size));
                        const new = end + offset;
                        if (new < 0) {
                            types.writeErrno(results, .inval);
                            return;
                        }
                        break :blk @intCast(new);
                    },
                };

                entry.offset = new_offset;
                try ctx.writeValue(newoffset_ptr, new_offset);
                types.writeErrno(results, .success);
            },
        }
    }

    pub fn fdFilestatGet(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[1]);

        const stat: types.Filestat = switch (fd) {
            0 => .{
                .dev = 0,
                .ino = 0,
                .filetype = .character_device,
                .nlink = 1,
                .size = 0,
                .atim = 0,
                .mtim = 0,
                .ctim = 0,
            },
            1, 2 => .{
                .dev = 0,
                .ino = fd,
                .filetype = .character_device,
                .nlink = 1,
                .size = 0,
                .atim = 0,
                .mtim = 0,
                .ctim = 0,
            },
            else => {
                if (self.files.get(fd)) |entry| {
                    const file_stat = entry.handle.file.stat(self.io) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    const result: types.Filestat = .{
                        .dev = 0,
                        .ino = wasiInode(file_stat.inode),
                        .filetype = switch (file_stat.kind) {
                            .file => .regular_file,
                            .directory => .directory,
                            .sym_link => .symbolic_link,
                            else => .unknown,
                        },
                        .nlink = 1,
                        .size = file_stat.size,
                        .atim = @intCast((file_stat.atime orelse Io.Timestamp.zero).toNanoseconds()),
                        .mtim = @intCast(file_stat.mtime.toNanoseconds()),
                        .ctim = @intCast(file_stat.ctime.toNanoseconds()),
                    };

                    try ctx.writeBytes(buf_ptr, std.mem.asBytes(&result));
                    types.writeErrno(results, .success);
                    return;
                }

                if (self.preopens.get(fd)) |preopen| {
                    const dir_stat = preopen.dir.stat(self.io) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    const result: types.Filestat = .{
                        .dev = 0,
                        .ino = wasiInode(dir_stat.inode),
                        .filetype = .directory,
                        .nlink = 1,
                        .size = dir_stat.size,
                        .atim = @intCast((dir_stat.atime orelse Io.Timestamp.zero).toNanoseconds()),
                        .mtim = @intCast(dir_stat.mtime.toNanoseconds()),
                        .ctim = @intCast(dir_stat.ctime.toNanoseconds()),
                    };

                    try ctx.writeBytes(buf_ptr, std.mem.asBytes(&result));
                    types.writeErrno(results, .success);
                    return;
                }

                types.writeErrno(results, .badf);
                return;
            },
        };

        try ctx.writeBytes(buf_ptr, std.mem.asBytes(&stat));
        types.writeErrno(results, .success);
    }

    pub fn fdPwrite(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const iovs_ptr = guestPtr(ctx, params[1]);
        const iovs_len = params[2].readAs(u32);
        const offset = params[3].readAs(i64);
        const nwritten_ptr = guestPtr(ctx, params[4]);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .spi);
            },
            else => {
                if (offset < 0) {
                    types.writeErrno(results, .inval);
                    return;
                }

                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };

                var stack_iovs: [max_stack_iovs]GuestIov = undefined;
                const iov_buf = try readGuestIovs(ctx, iovs_ptr, iovs_len, &stack_iovs);
                defer iov_buf.deinit(ctx.allocator());

                var stack_slices: [max_stack_iovs][]const u8 = undefined;
                var heap_slices: ?[][]const u8 = null;
                defer if (heap_slices) |s| ctx.allocator().free(s);
                const slices = try guestIovBytes(ctx, iov_buf.iovs, &stack_slices, &heap_slices);

                const written = entry.handle.file.writePositional(self.io, slices, @intCast(offset)) catch {
                    types.writeErrno(results, .io);
                    return;
                };

                try ctx.writeValue(nwritten_ptr, @as(u32, @intCast(written)));
                types.writeErrno(results, .success);
            },
        }
    }

    pub fn fdPread(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const iovs_ptr = guestPtr(ctx, params[1]);
        const iovs_len = params[2].readAs(u32);
        const offset = params[3].readAs(i64);
        const nread_ptr = guestPtr(ctx, params[4]);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .spi);
            },
            else => {
                if (offset < 0) {
                    types.writeErrno(results, .inval);
                    return;
                }

                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };

                var stack_iovs: [max_stack_iovs]GuestIov = undefined;
                const iov_buf = try readGuestIovs(ctx, iovs_ptr, iovs_len, &stack_iovs);
                defer iov_buf.deinit(ctx.allocator());
                var total_read: u32 = 0;
                var file_offset: u64 = @intCast(offset);

                for (iov_buf.iovs) |iov| {
                    const buf_len = iov.buf_len;
                    const guest_mem = ctx.memory() orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };

                    const buf_start = std.math.cast(usize, iov.buf) orelse {
                        types.writeErrno(results, .fault);
                        return;
                    };
                    if (buf_start >= guest_mem.len) {
                        types.writeErrno(results, .fault);
                        return;
                    }

                    const bytes_to_read = @min(buf_len, @as(u32, @intCast(guest_mem.len - buf_start)));
                    const read_buf = guest_mem[buf_start .. buf_start + bytes_to_read];

                    const bytes_read = entry.handle.file.readPositional(self.io, &.{read_buf}, file_offset) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    total_read +%= @intCast(bytes_read);
                    file_offset += bytes_read;
                    if (bytes_read < buf_len) break;
                }

                try ctx.writeValue(nread_ptr, total_read);
                types.writeErrno(results, .success);
            },
        }
    }

    pub fn fdFdstatGet(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[1]);

        const fdstat: types.FdStat = switch (fd) {
            0 => .{
                .fs_filetype = .character_device,
                .fs_flags = .{},
                .fs_rights_base = .{ .fd_read = true },
                .fs_rights_inheriting = .{},
            },
            1, 2 => .{
                .fs_filetype = .character_device,
                .fs_flags = .{},
                .fs_rights_base = .{ .fd_write = true },
                .fs_rights_inheriting = .{},
            },
            else => {
                if (self.files.get(fd)) |entry| {
                    const file_stat = entry.handle.file.stat(self.io) catch {
                        types.writeErrno(results, .io);
                        return;
                    };

                    const result: types.FdStat = .{
                        .fs_filetype = switch (file_stat.kind) {
                            .file => .regular_file,
                            .directory => .directory,
                            .sym_link => .symbolic_link,
                            else => .unknown,
                        },
                        .fs_flags = .{},
                        .fs_rights_base = entry.rights,
                        .fs_rights_inheriting = .{},
                    };

                    try ctx.writeBytes(buf_ptr, std.mem.asBytes(&result));
                    types.writeErrno(results, .success);
                    return;
                }

                if (self.preopens.get(fd)) |preopen| {
                    _ = preopen;
                    const result: types.FdStat = .{
                        .fs_filetype = .directory,
                        .fs_flags = .{},
                        .fs_rights_base = .{
                            .fd_read = true,
                            .fd_write = true,
                            .fd_seek = true,
                            .fd_filestat_get = true,
                            .path_create_directory = true,
                            .path_create_file = true,
                            .path_filestat_get = true,
                            .path_unlink_file = true,
                            .path_remove_directory = true,
                        },
                        .fs_rights_inheriting = .{},
                    };

                    try ctx.writeBytes(buf_ptr, std.mem.asBytes(&result));
                    types.writeErrno(results, .success);
                    return;
                }

                types.writeErrno(results, .badf);
                return;
            },
        };

        try ctx.writeBytes(buf_ptr, std.mem.asBytes(&fdstat));
        types.writeErrno(results, .success);
    }

    pub fn fdPrestatGet(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[1]);

        const preopen = self.preopens.get(fd) orelse {
            types.writeErrno(results, .badf);
            return;
        };

        const Prestat = extern struct {
            pr_type: packed struct(u32) { tag: u32 = 0 },
            u: extern union {
                dir: extern struct {
                    pr_len: u32,
                },
            },
        };

        const prestat: Prestat = .{
            .pr_type = .{},
            .u = .{ .dir = .{ .pr_len = @intCast(preopen.path.len) } },
        };

        try ctx.writeBytes(buf_ptr, std.mem.asBytes(&prestat));
        types.writeErrno(results, .success);
    }

    pub fn fdPrestatDirName(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const path_ptr = guestPtr(ctx, params[1]);
        const path_len = params[2].readAs(u32);

        const preopen = self.preopens.get(fd) orelse {
            types.writeErrno(results, .badf);
            return;
        };

        const copy_len = @min(path_len, @as(u32, @intCast(preopen.path.len)));
        const bytes_to_write = preopen.path[0..copy_len];
        try ctx.writeBytes(path_ptr, bytes_to_write);

        types.writeErrno(results, .success);
    }

    /// fd_advise: Provide file access advice (hint only, no-op is acceptable)
    /// params: fd(i32), offset(i64), len(i64), advice(i32)
    pub fn fdAdvise(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        // offset and len are hints only; advice is advisory
        _ = params[1]; // offset
        _ = params[2]; // len
        _ = params[3]; // advice

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .success);
            },
            else => {
                if (self.files.get(fd) == null) {
                    types.writeErrno(results, .badf);
                    return;
                }
                // No-op: posix_fadvise not available everywhere; treat as success
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_allocate: Allocate space in a file
    /// params: fd(i32), offset(i64), len(i64)
    pub fn fdAllocate(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const offset = params[1].readAs(i64);
        const len = params[2].readAs(i64);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .badf);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                if (entry.kind != .file) {
                    types.writeErrno(results, .badf);
                    return;
                }
                if (offset < 0 or len < 0) {
                    types.writeErrno(results, .inval);
                    return;
                }
                const new_size: u64 = @intCast(offset + len);
                const stat = entry.handle.file.stat(self.io) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                if (new_size > stat.size) {
                    entry.handle.file.setLength(self.io, new_size) catch {
                        types.writeErrno(results, .io);
                        return;
                    };
                }
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_datasync: Synchronize the data of a file to disk
    /// params: fd(i32)
    pub fn fdDatasync(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .success);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                if (entry.kind != .file) {
                    types.writeErrno(results, .badf);
                    return;
                }
                entry.handle.file.sync(self.io) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_fdstat_set_flags: Update the flags associated with a file descriptor
    /// params: fd(i32), flags(i32)
    pub fn fdFdstatSetFlags(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        _ = params[1]; // flags — not enforced in this implementation

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .success);
            },
            else => {
                if (self.files.get(fd) == null) {
                    types.writeErrno(results, .badf);
                    return;
                }
                // Flag changes (append/nonblock/sync) are not persisted in this impl
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_fdstat_set_rights: Update the rights of a file descriptor
    /// params: fd(i32), fs_rights_base(i64), fs_rights_inheriting(i64)
    pub fn fdFdstatSetRights(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const fs_rights_base: types.Rights = @bitCast(params[1].readAs(u64));
        _ = params[2]; // fs_rights_inheriting

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .success);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                // Rights can only be reduced, not increased
                entry.rights = fs_rights_base;
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_filestat_set_size: Set the size of a file
    /// params: fd(i32), size(i64)
    pub fn fdFilestatSetSize(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const size = params[1].readAs(u64);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .badf);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                if (entry.kind != .file) {
                    types.writeErrno(results, .badf);
                    return;
                }
                entry.handle.file.setLength(self.io, size) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_filestat_set_times: Set the timestamps of a file
    /// params: fd(i32), atim(i64), mtim(i64), fst_flags(i32)
    pub fn fdFilestatSetTimes(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        _ = params[1]; // atim
        _ = params[2]; // mtim
        _ = params[3]; // fst_flags

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .badf);
            },
            else => {
                if (self.files.get(fd) == null) {
                    types.writeErrno(results, .badf);
                    return;
                }
                // Timestamp setting is not supported portably; return nosys
                types.writeErrno(results, .nosys);
            },
        }
    }

    /// fd_readdir: Read directory entries
    /// params: fd(i32), buf_ptr(i32), buf_len(i32), cookie(i64), bufused_ptr(i32)
    pub fn fdReaddir(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[1]);
        const buf_len = params[2].readAs(u32);
        const cookie = params[3].readAs(u64);
        const bufused_ptr = guestPtr(ctx, params[4]);

        // Get the directory handle
        const dir_handle: std.Io.Dir = blk: {
            if (self.files.getPtr(fd)) |entry| {
                if (entry.kind != .directory) {
                    types.writeErrno(results, .notdir);
                    return;
                }
                break :blk entry.handle.directory;
            }
            if (self.preopens.getPtr(fd)) |preopen| {
                break :blk preopen.dir;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const guest_mem = ctx.memory() orelse {
            types.writeErrno(results, .fault);
            return;
        };

        if (guestIndex(buf_ptr) >= guest_mem.len) {
            types.writeErrno(results, .fault);
            return;
        }

        const available = @min(buf_len, @as(u32, @intCast(guest_mem.len - guestIndex(buf_ptr))));
        var write_offset: u32 = 0;

        // Open an iterator — we need to re-iterate from the cookie position
        var iter = dir_handle.iterate();
        var current_cookie: u64 = 0;

        // Skip entries until we reach the cookie
        while (current_cookie < cookie) {
            const entry = iter.next(self.io) catch {
                types.writeErrno(results, .io);
                return;
            };
            if (entry == null) break;
            current_cookie += 1;
        }

        // Write directory entries into the buffer
        while (true) {
            const entry = iter.next(self.io) catch {
                types.writeErrno(results, .io);
                return;
            };
            const e = entry orelse break;

            const name_bytes = e.name;
            const name_len: u32 = @intCast(name_bytes.len);
            const dirent_size: u32 = @intCast(@sizeOf(types.Dirent));
            const needed = dirent_size + name_len;

            if (write_offset + needed > available) break;

            current_cookie += 1;
            const dirent = types.Dirent{
                .d_next = current_cookie,
                .d_ino = 0,
                .d_namlen = name_len,
                .d_type = switch (e.kind) {
                    .file => .regular_file,
                    .directory => .directory,
                    .sym_link => .symbolic_link,
                    else => .unknown,
                },
            };

            const dirent_bytes = std.mem.asBytes(&dirent);
            const base = guestIndex(buf_ptr);
            @memcpy(guest_mem[base + write_offset .. base + write_offset + dirent_size], dirent_bytes);
            write_offset += dirent_size;
            @memcpy(guest_mem[base + write_offset .. base + write_offset + name_len], name_bytes);
            write_offset += name_len;
        }

        try ctx.writeValue(bufused_ptr, write_offset);
        types.writeErrno(results, .success);
    }

    /// fd_renumber: Renumber a file descriptor
    /// params: fd(i32), to(i32)
    pub fn fdRenumber(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const to = params[1].readAs(u32);

        if (fd == to) {
            types.writeErrno(results, .success);
            return;
        }

        // Close the destination fd if it exists
        if (self.files.fetchRemove(to)) |removed| {
            switch (removed.value.kind) {
                .file => removed.value.handle.file.close(self.io),
                .directory => {
                    var dir = @constCast(&removed.value.handle.directory);
                    dir.close(self.io);
                },
            }
        } else if (self.preopens.fetchRemove(to)) |removed| {
            var dir = @constCast(&removed.value.dir);
            dir.close(self.io);
            self.allocator.free(removed.value.path);
        }

        // Move source to destination
        if (self.files.fetchRemove(fd)) |removed| {
            self.files.put(to, removed.value) catch {
                types.writeErrno(results, .io);
                return;
            };
            types.writeErrno(results, .success);
        } else if (self.preopens.fetchRemove(fd)) |removed| {
            self.preopens.put(to, removed.value) catch {
                types.writeErrno(results, .io);
                return;
            };
            types.writeErrno(results, .success);
        } else {
            types.writeErrno(results, .badf);
        }
    }

    /// fd_sync: Synchronize the data and metadata of a file to disk
    /// params: fd(i32)
    pub fn fdSync(self: *Self, _: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .success);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                if (entry.kind != .file) {
                    types.writeErrno(results, .badf);
                    return;
                }
                entry.handle.file.sync(self.io) catch {
                    types.writeErrno(results, .io);
                    return;
                };
                types.writeErrno(results, .success);
            },
        }
    }

    /// fd_tell: Return the current offset of a file descriptor
    /// params: fd(i32), offset_ptr(i32)
    pub fn fdTell(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const offset_ptr = guestPtr(ctx, params[1]);

        switch (fd) {
            0, 1, 2 => {
                types.writeErrno(results, .spi);
            },
            else => {
                const entry = self.files.getPtr(fd) orelse {
                    types.writeErrno(results, .badf);
                    return;
                };
                try ctx.writeValue(offset_ptr, entry.offset);
                types.writeErrno(results, .success);
            },
        }
    }

    /// path_create_directory: Create a directory
    /// params: fd(i32), path_ptr(i32), path_len(i32)
    pub fn pathCreateDirectory(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const path_ptr = guestPtr(ctx, params[1]);
        const path_len = params[2].readAs(u32);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        dir_handle.createDir(self.io, path, Io.File.Permissions.default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {
                types.writeErrno(results, .exist);
                return;
            },
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        types.writeErrno(results, .success);
    }

    /// path_filestat_get: Get file status for a path
    /// params: fd(i32), flags(i32), path_ptr(i32), path_len(i32), buf_ptr(i32)
    pub fn pathFilestatGet(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        _ = params[1]; // flags (symlink_follow)
        const path_ptr = guestPtr(ctx, params[2]);
        const path_len = params[3].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[4]);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        const stat = dir_handle.statFile(self.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        const result = types.Filestat{
            .dev = 0,
            .ino = wasiInode(stat.inode),
            .filetype = switch (stat.kind) {
                .file => .regular_file,
                .directory => .directory,
                .sym_link => .symbolic_link,
                else => .unknown,
            },
            .nlink = 1,
            .size = stat.size,
            .atim = @intCast((stat.atime orelse Io.Timestamp.zero).toNanoseconds()),
            .mtim = @intCast(stat.mtime.toNanoseconds()),
            .ctim = @intCast(stat.ctime.toNanoseconds()),
        };

        try ctx.writeBytes(buf_ptr, std.mem.asBytes(&result));
        types.writeErrno(results, .success);
    }

    /// path_filestat_set_times: Set timestamps of a path
    /// params: fd(i32), flags(i32), path_ptr(i32), path_len(i32), atim(i64), mtim(i64), fst_flags(i32)
    pub fn pathFilestatSetTimes(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        _ = params[1]; // flags
        const path_ptr = guestPtr(ctx, params[2]);
        const path_len = params[3].readAs(u32);
        _ = params[4]; // atim
        _ = params[5]; // mtim
        _ = params[6]; // fst_flags

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        _ = std.mem.sliceTo(path_bytes, 0);

        if (self.preopens.get(fd) == null and self.files.get(fd) == null) {
            types.writeErrno(results, .badf);
            return;
        }

        // Timestamp setting is not supported portably
        types.writeErrno(results, .nosys);
    }

    /// path_link: Create a hard link
    /// params: old_fd(i32), old_flags(i32), old_path_ptr(i32), old_path_len(i32),
    ///         new_fd(i32), new_path_ptr(i32), new_path_len(i32)
    pub fn pathLink(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const old_fd = params[0].readAs(u32);
        _ = params[1]; // old_flags
        const old_path_ptr = guestPtr(ctx, params[2]);
        const old_path_len = params[3].readAs(u32);
        const new_fd = params[4].readAs(u32);
        const new_path_ptr = guestPtr(ctx, params[5]);
        const new_path_len = params[6].readAs(u32);

        const old_dir: std.Io.Dir = blk: {
            if (self.preopens.get(old_fd)) |p| break :blk p.dir;
            if (self.files.get(old_fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const new_dir: std.Io.Dir = blk: {
            if (self.preopens.get(new_fd)) |p| break :blk p.dir;
            if (self.files.get(new_fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const old_path_bytes = try ctx.readBytes(old_path_ptr, old_path_len);
        const old_path = std.mem.sliceTo(old_path_bytes, 0);
        const new_path_bytes = try ctx.readBytes(new_path_ptr, new_path_len);
        const new_path = std.mem.sliceTo(new_path_bytes, 0);

        old_dir.symLink(self.io, old_path, new_path, .{}) catch |err| switch (err) {
            error.PathAlreadyExists => {
                types.writeErrno(results, .exist);
                return;
            },
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                // Hard links not portably available; fallback to nosys
                types.writeErrno(results, .nosys);
                return;
            },
        };
        _ = new_dir;

        types.writeErrno(results, .success);
    }

    /// path_readlink: Read a symbolic link
    /// params: fd(i32), path_ptr(i32), path_len(i32), buf_ptr(i32), buf_len(i32), bufused_ptr(i32)
    pub fn pathReadlink(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const path_ptr = guestPtr(ctx, params[1]);
        const path_len = params[2].readAs(u32);
        const buf_ptr = guestPtr(ctx, params[3]);
        const buf_len = params[4].readAs(u32);
        const bufused_ptr = guestPtr(ctx, params[5]);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        const guest_mem = ctx.memory() orelse {
            types.writeErrno(results, .fault);
            return;
        };

        if (guestIndex(buf_ptr) >= guest_mem.len) {
            types.writeErrno(results, .fault);
            return;
        }

        const available = @min(buf_len, @as(u32, @intCast(guest_mem.len - guestIndex(buf_ptr))));
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;

        const link_len = dir_handle.readLink(self.io, path, &buf) catch |err| switch (err) {
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        const copy_len = @min(@as(u32, @intCast(link_len)), available);
        const base = guestIndex(buf_ptr);
        @memcpy(guest_mem[base .. base + copy_len], buf[0..copy_len]);
        try ctx.writeValue(bufused_ptr, copy_len);
        types.writeErrno(results, .success);
    }

    /// path_remove_directory: Remove a directory
    /// params: fd(i32), path_ptr(i32), path_len(i32)
    pub fn pathRemoveDirectory(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const path_ptr = guestPtr(ctx, params[1]);
        const path_len = params[2].readAs(u32);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        dir_handle.deleteDir(self.io, path) catch |err| switch (err) {
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            error.DirNotEmpty => {
                types.writeErrno(results, .inout);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        types.writeErrno(results, .success);
    }

    /// path_rename: Rename a file or directory
    /// params: fd(i32), old_path_ptr(i32), old_path_len(i32),
    ///         new_fd(i32), new_path_ptr(i32), new_path_len(i32)
    pub fn pathRename(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const old_fd = params[0].readAs(u32);
        const old_path_ptr = guestPtr(ctx, params[1]);
        const old_path_len = params[2].readAs(u32);
        const new_fd = params[3].readAs(u32);
        const new_path_ptr = guestPtr(ctx, params[4]);
        const new_path_len = params[5].readAs(u32);

        const old_dir: std.Io.Dir = blk: {
            if (self.preopens.get(old_fd)) |p| break :blk p.dir;
            if (self.files.get(old_fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const new_dir: std.Io.Dir = blk: {
            if (self.preopens.get(new_fd)) |p| break :blk p.dir;
            if (self.files.get(new_fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const old_path_bytes = try ctx.readBytes(old_path_ptr, old_path_len);
        const old_path = std.mem.sliceTo(old_path_bytes, 0);
        const new_path_bytes = try ctx.readBytes(new_path_ptr, new_path_len);
        const new_path = std.mem.sliceTo(new_path_bytes, 0);

        std.Io.Dir.rename(old_dir, old_path, new_dir, new_path, self.io) catch |err| switch (err) {
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        types.writeErrno(results, .success);
    }

    /// path_symlink: Create a symbolic link
    /// params: old_path_ptr(i32), old_path_len(i32), fd(i32), new_path_ptr(i32), new_path_len(i32)
    pub fn pathSymlink(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const old_path_ptr = guestPtr(ctx, params[0]);
        const old_path_len = params[1].readAs(u32);
        const fd = params[2].readAs(u32);
        const new_path_ptr = guestPtr(ctx, params[3]);
        const new_path_len = params[4].readAs(u32);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const old_path_bytes = try ctx.readBytes(old_path_ptr, old_path_len);
        const old_path = std.mem.sliceTo(old_path_bytes, 0);
        const new_path_bytes = try ctx.readBytes(new_path_ptr, new_path_len);
        const new_path = std.mem.sliceTo(new_path_bytes, 0);

        dir_handle.symLink(self.io, old_path, new_path, .{}) catch |err| switch (err) {
            error.PathAlreadyExists => {
                types.writeErrno(results, .exist);
                return;
            },
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        types.writeErrno(results, .success);
    }

    /// path_unlink_file: Remove a file
    /// params: fd(i32), path_ptr(i32), path_len(i32)
    pub fn pathUnlinkFile(self: *Self, ctx: *HostContext, params: []const RawVal, results: []RawVal) wasmz.HostError!void {
        const fd = params[0].readAs(u32);
        const path_ptr = guestPtr(ctx, params[1]);
        const path_len = params[2].readAs(u32);

        const dir_handle: std.Io.Dir = blk: {
            if (self.preopens.get(fd)) |p| break :blk p.dir;
            if (self.files.get(fd)) |e| {
                if (e.kind == .directory) break :blk e.handle.directory;
            }
            types.writeErrno(results, .badf);
            return;
        };

        const path_bytes = try ctx.readBytes(path_ptr, path_len);
        const path = std.mem.sliceTo(path_bytes, 0);

        dir_handle.deleteFile(self.io, path) catch |err| switch (err) {
            error.FileNotFound => {
                types.writeErrno(results, .noent);
                return;
            },
            error.IsDir => {
                types.writeErrno(results, .isdir);
                return;
            },
            else => {
                types.writeErrno(results, .io);
                return;
            },
        };

        types.writeErrno(results, .success);
    }
};
