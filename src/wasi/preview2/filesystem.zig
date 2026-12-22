const std = @import("std");
const builtin = @import("builtin");
const host = @import("host.zig");
const V = @import("wasmz").component.Value;
const Op = @import("bindings.zig").Op;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const read_flag = 1;
const write_flag = 2;
const mutate_flag = 32;
const chunk = 64 * 1024;

pub const Permissions = struct { read: bool = true, write: bool = false };
pub const Preopen = struct { dir: Dir, name: []const u8, permissions: Permissions };

pub const Descriptor = struct {
    allocator: Allocator,
    io: Io,
    object: union(enum) { file: File, dir: Dir },
    flags: u64,
    refs: usize = 1,

    pub fn release(self: *Descriptor) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        switch (self.object) {
            .file => |f| f.close(self.io),
            .dir => |d| d.close(self.io),
        }
        self.allocator.destroy(self);
    }

    fn file(self: *const Descriptor) File {
        return switch (self.object) {
            .file => |f| f,
            .dir => |d| .{ .handle = d.handle, .flags = .{ .nonblocking = false } },
        };
    }

    fn dir(self: *const Descriptor, mutate: bool) !Dir {
        if (self.object != .dir) return error.NotDir;
        if (mutate and self.flags & mutate_flag == 0) return error.ReadOnlyFileSystem;
        return self.object.dir;
    }

    fn require(self: *const Descriptor, flag: u64) !File {
        if (self.object != .file) return error.IsDir;
        if (self.flags & flag == 0) return error.BadDescriptor;
        return self.object.file;
    }

    fn writable(self: *const Descriptor) !void {
        if (self.object == .dir) {
            _ = try self.dir(true);
        } else _ = try self.require(write_flag);
    }
};

pub const Stream = struct {
    descriptor: *Descriptor,
    offset: u64,
    append: bool = false,

    pub fn deinit(self: *Stream) void {
        const a = self.descriptor.allocator;
        self.descriptor.release();
        a.destroy(self);
    }

    pub fn read(self: *Stream, bytes: []u8) !usize {
        const d = self.descriptor;
        try checkOffset(self.offset, bytes.len);
        const n = try (try d.require(read_flag)).readPositional(d.io, &.{bytes}, self.offset);
        if (n == 0 and bytes.len != 0) return error.EndOfStream;
        self.offset = std.math.add(u64, self.offset, n) catch return error.FileTooBig;
        return n;
    }

    pub fn write(self: *Stream, bytes: []const u8) !void {
        const d = self.descriptor;
        const f = try d.require(write_flag);
        if (self.append) {
            if (builtin.os.tag != .linux) return error.OperationUnsupported;
            const linux = std.os.linux;
            var offset: usize = 0;
            while (offset < bytes.len) {
                const iov = [_]std.posix.iovec_const{.{ .base = bytes[offset..].ptr, .len = bytes.len - offset }};
                const rc = linux.pwritev2(f.handle, &iov, 1, 0, linux.RWF.APPEND);
                if (linux.errno(rc) == .INTR) continue;
                try errno(linux.errno(rc));
                if (rc == 0) return error.InputOutput;
                offset += rc;
            }
        } else {
            try checkOffset(self.offset, bytes.len);
            const next = std.math.add(u64, self.offset, bytes.len) catch return error.FileTooBig;
            try f.writePositionalAll(d.io, bytes, self.offset);
            self.offset = next;
        }
        if (d.flags & 12 != 0) try f.sync(d.io);
    }
};

pub const DirectoryStream = struct {
    dir: Dir,
    iterator: Dir.Iterator,
};

pub const ErrorCode = enum(u32) {
    access,
    would_block,
    already,
    bad_descriptor,
    busy,
    deadlock,
    quota,
    exist,
    file_too_large,
    illegal_byte_sequence,
    in_progress,
    interrupted,
    invalid,
    io,
    is_directory,
    loop,
    too_many_links,
    message_size,
    name_too_long,
    no_device,
    no_entry,
    no_lock,
    insufficient_memory,
    insufficient_space,
    not_directory,
    not_empty,
    not_recoverable,
    unsupported,
    no_tty,
    no_such_device,
    overflow,
    not_permitted,
    pipe,
    read_only,
    invalid_seek,
    text_file_busy,
    cross_device,
};

pub fn errorCode(err: anyerror) ?ErrorCode {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => .access,
        error.NotPermitted => .not_permitted,
        error.WouldBlock => .would_block,
        error.BadDescriptor, error.NotOpenForReading, error.NotOpenForWriting => .bad_descriptor,
        error.DeviceBusy, error.LockViolation => .busy,
        error.DiskQuota => .quota,
        error.PathAlreadyExists => .exist,
        error.FileTooBig => .file_too_large,
        error.InvalidUtf8 => .illegal_byte_sequence,
        error.BadPathName, error.InvalidArgument, error.NotLink => .invalid,
        error.InputOutput, error.HardwareFailure, error.Unexpected => .io,
        error.IsDir => .is_directory,
        error.SymLinkLoop => .loop,
        error.LinkQuotaExceeded => .too_many_links,
        error.NameTooLong => .name_too_long,
        error.NoDevice => .no_device,
        error.FileNotFound => .no_entry,
        error.SystemResources, error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded => .insufficient_memory,
        error.NoSpaceLeft => .insufficient_space,
        error.NotDir => .not_directory,
        error.DirNotEmpty => .not_empty,
        error.OperationUnsupported => .unsupported,
        error.BrokenPipe => .pipe,
        error.ReadOnlyFileSystem => .read_only,
        error.Unseekable => .invalid_seek,
        error.FileBusy => .text_file_busy,
        error.CrossDevice => .cross_device,
        else => null,
    };
}

fn errno(code: std.os.linux.E) !void {
    return switch (code) {
        .SUCCESS => {},
        .ACCES, .PERM => error.AccessDenied,
        .BADF => error.BadDescriptor,
        .DQUOT => error.DiskQuota,
        .FBIG => error.FileTooBig,
        .NOSPC => error.NoSpaceLeft,
        .NOMEM => error.SystemResources,
        .AGAIN => error.WouldBlock,
        .INVAL => error.InvalidArgument,
        .ISDIR => error.IsDir,
        .ROFS => error.ReadOnlyFileSystem,
        .NOSYS, .OPNOTSUPP => error.OperationUnsupported,
        .SPIPE => error.Unseekable,
        .NOENT => error.FileNotFound,
        .NOTDIR => error.NotDir,
        .LOOP => error.SymLinkLoop,
        .NAMETOOLONG => error.NameTooLong,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .TXTBSY => error.FileBusy,
        .EXIST => error.PathAlreadyExists,
        else => error.InputOutput,
    };
}

fn openFile(dir: Dir, io: Io, name: []const u8, options: Dir.OpenFileOptions) !File {
    if (builtin.os.tag != .linux) return dir.openFile(io, name, options);
    const linux = std.os.linux;
    var buf: [4097]u8 = undefined;
    const path = try std.mem.printSentinel(&buf, "{s}", .{name}, 0);
    const flags: linux.O = .{
        .ACCMODE = switch (options.mode) {
            .read_only => .RDONLY,
            .write_only => .WRONLY,
            .read_write => .RDWR,
        },
        .CLOEXEC = true,
        .NOFOLLOW = true,
        .NONBLOCK = true,
        .NOCTTY = true,
    };
    while (true) {
        const rc = linux.openat(dir.handle, path, flags, 0);
        if (linux.errno(rc) == .INTR) continue;
        try errno(linux.errno(rc));
        return .{ .handle = @intCast(rc), .flags = .{ .nonblocking = true } };
    }
}

fn checkOffset(offset: u64, len: usize) !void {
    if (offset > std.math.maxInt(i64) or len > std.math.maxInt(i64) - offset) return error.InvalidArgument;
}

fn pathCheck(path: []const u8) !void {
    if (path.len == 0) return error.FileNotFound;
    if (path.len > 4096) return error.NameTooLong;
    if (path[0] == '/') return error.NotPermitted;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidArgument;
    if (!std.unicode.utf8ValidateSlice(path)) return error.InvalidUtf8;
    if (builtin.os.tag == .windows and std.mem.indexOfAny(u8, path, "\\:") != null) return error.NotPermitted;
}

const Resolved = struct {
    dir: Dir,
    name: []const u8,
    directory: bool,

    fn close(self: Resolved, io: Io) void {
        self.dir.close(io);
    }
};

fn resolve(a: Allocator, io: Io, base: Dir, path: []const u8, follow: bool) !Resolved {
    try pathCheck(path);
    var dirs: [256]Dir = undefined;
    dirs[0] = try base.openDir(io, ".", .{ .follow_symlinks = false });
    var depth: usize = 1;
    defer for (dirs[0..depth]) |d| d.close(io);
    var remaining = path;
    var symlinks: usize = 0;
    while (true) {
        const end = std.mem.indexOfScalar(u8, remaining, '/') orelse remaining.len;
        const part = remaining[0..end];
        var next = if (end == remaining.len) remaining[end..] else remaining[end + 1 ..];
        while (std.mem.startsWith(u8, next, "/")) next = next[1..];
        const last = next.len == 0;
        const trailing = end != remaining.len and last;
        if (part.len == 0 or std.mem.eql(u8, part, ".")) {
            if (!last) {
                remaining = next;
                continue;
            }
            const result = dirs[depth - 1];
            depth -= 1;
            return .{ .dir = result, .name = ".", .directory = true };
        }
        if (std.mem.eql(u8, part, "..")) {
            if (depth == 1) return error.NotPermitted;
            depth -= 1;
            dirs[depth].close(io);
            remaining = if (last) "." else next;
            continue;
        }
        const parent = dirs[depth - 1];
        if (!last or follow) {
            var buf: [4096]u8 = undefined;
            const n: ?usize = parent.readLink(io, part, &buf) catch |err| switch (err) {
                error.NotLink, error.FileNotFound => null,
                else => return err,
            };
            if (n) |len| {
                if (len == buf.len) return error.NameTooLong;
                symlinks += 1;
                if (symlinks > 40) return error.SymLinkLoop;
                try pathCheck(buf[0..len]);
                remaining = if (!last or trailing)
                    try std.fmt.allocPrint(a, "{s}/{s}", .{ buf[0..len], if (last) "." else next })
                else
                    try a.dupe(u8, buf[0..len]);
                if (remaining.len > 4096) return error.NameTooLong;
                continue;
            }
        }
        if (last) {
            depth -= 1;
            return .{ .dir = parent, .name = part, .directory = trailing };
        }
        if (depth == dirs.len) return error.NameTooLong;
        // Every component is opened without following links, including after a raced readlink.
        dirs[depth] = try parent.openDir(io, part, .{ .follow_symlinks = false });
        depth += 1;
        remaining = next;
    }
}

fn kind(k: File.Kind) V {
    return V.num(switch (k) {
        .block_device => @as(u8, 1),
        .character_device => 2,
        .directory => 3,
        .named_pipe => 4,
        .sym_link => 5,
        .file => 6,
        .unix_domain_socket => 7,
        else => 0,
    });
}

fn timestamp(a: Allocator, value: ?Io.Timestamp) !V {
    const ns = if (value) |v| v.nanoseconds else return V.tag(0);
    if (ns < 0 or @divTrunc(ns, std.time.ns_per_s) > std.math.maxInt(u64)) return V.tag(0);
    return V.payload(a, 1, try V.sequence(a, &.{ V.num(@intCast(@divTrunc(ns, std.time.ns_per_s))), V.num(@intCast(@mod(ns, std.time.ns_per_s))) }));
}

fn newTimestamp(value: V) !File.SetTimestamp {
    return switch (value.tagged.tag) {
        0 => .unchanged,
        1 => .now,
        2 => blk: {
            const parts = value.tagged.payload.?.items;
            if (parts[1].number >= std.time.ns_per_s) return error.InvalidArgument;
            break :blk .{ .new = .{ .nanoseconds = @as(i96, parts[0].number) * std.time.ns_per_s + @as(i96, @intCast(parts[1].number)) } };
        },
        else => error.InvalidArgument,
    };
}

fn statValue(a: Allocator, st: File.Stat) !V {
    return V.sequence(a, &.{ kind(st.kind), V.num(st.nlink), V.num(st.size), try timestamp(a, st.atime), try timestamp(a, st.mtime), try timestamp(a, st.ctime) });
}

fn hashValue(self: *host.State, a: Allocator, st: File.Stat) !V {
    var h = std.hash.Wyhash.init(self.seed[0]);
    inline for (.{ st.inode, st.size, st.mtime.nanoseconds, st.ctime.nanoseconds }) |field| h.update(std.mem.asBytes(&field));
    const lower = h.final();
    return V.sequence(a, &.{ V.num(lower), V.num(std.hash.Wyhash.hash(self.seed[1], std.mem.asBytes(&lower))) });
}

fn addDescriptor(self: *host.State, object: @FieldType(Descriptor, "object"), flags: u64) !V {
    errdefer switch (object) {
        .file => |f| f.close(self.config.io),
        .dir => |d| d.close(self.config.io),
    };
    const d = try self.allocator.create(Descriptor);
    errdefer self.allocator.destroy(d);
    d.* = .{ .allocator = self.allocator, .io = self.config.io, .object = object, .flags = flags };
    return self.add(.{ .descriptor = d }, null);
}

fn getDirectories(self: *host.State, a: Allocator) !V {
    const list = try a.alloc(V, self.config.preopens.items.len);
    var initialized: usize = 0;
    errdefer for (list[0..initialized]) |item| host.State.drop(self, item.items[0].handle) catch {};
    for (self.config.preopens.items, list) |preopen, *item| {
        const d = try preopen.dir.openDir(self.config.io, ".", .{ .iterate = true, .follow_symlinks = false });
        const handle = try addDescriptor(self, .{ .dir = d }, @as(u64, if (preopen.permissions.read) read_flag else 0) | @as(u64, if (preopen.permissions.write) mutate_flag else 0));
        errdefer host.State.drop(self, handle.handle) catch {};
        item.* = try V.sequence(a, &.{ handle, V.string(preopen.name) });
        initialized += 1;
    }
    return .{ .items = list };
}

fn open(self: *host.State, a: Allocator, d: *Descriptor, args: []const V) !V {
    const open_flags = args[3].number;
    const flags = args[4].number;
    const create = open_flags & 1 != 0;
    const directory = open_flags & 2 != 0;
    const exclusive = open_flags & 4 != 0;
    const truncate = open_flags & 8 != 0;
    if (exclusive and !create or directory and (create or truncate) or truncate and flags & write_flag == 0) return error.InvalidArgument;
    const base = try d.dir(create or truncate or flags & (write_flag | mutate_flag) != 0);
    if (flags & read_flag != 0 and d.flags & read_flag == 0) return error.AccessDenied;
    const io = self.config.io;
    const path = try resolve(a, io, base, args[2].bytes, args[1].number != 0 and !(create and exclusive));
    defer path.close(io);
    const st: ?File.Stat = path.dir.statFile(io, path.name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (st) |s| {
        if (create and exclusive) return error.PathAlreadyExists;
        if (s.kind == .sym_link) return error.SymLinkLoop;
        if (s.kind == .directory) {
            if (truncate or flags & write_flag != 0) return error.IsDir;
            return addDescriptor(self, .{ .dir = try path.dir.openDir(io, path.name, .{ .iterate = true, .follow_symlinks = false }) }, flags);
        }
        if (s.kind != .file) return error.OperationUnsupported;
    }
    if (directory or path.directory) return if (st != null) error.NotDir else error.FileNotFound;
    const options: Dir.OpenFileOptions = .{
        .mode = if (flags & write_flag == 0) .read_only else if (flags & read_flag == 0) .write_only else .read_write,
        .follow_symlinks = false,
        .allow_directory = false,
    };
    const f = if (create) blk: {
        break :blk path.dir.createFile(io, path.name, .{ .read = flags & read_flag != 0, .exclusive = true, .truncate = false }) catch |err| switch (err) {
            error.PathAlreadyExists => if (exclusive) return err else try openFile(path.dir, io, path.name, options),
            else => return err,
        };
    } else try openFile(path.dir, io, path.name, options);
    var transferred = false;
    errdefer if (!transferred) f.close(io);
    if ((try f.stat(io)).kind != .file) return error.OperationUnsupported;
    if (truncate) try f.setLength(io, 0);
    transferred = true;
    return addDescriptor(self, .{ .file = f }, flags & ~@as(u64, mutate_flag));
}

fn sameObject(a: *Descriptor, b: *Descriptor) !bool {
    if (a == b) return true;
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        var sa: linux.Statx = undefined;
        var sb: linux.Statx = undefined;
        try errno(linux.errno(linux.statx(a.file().handle, "", linux.AT.EMPTY_PATH, .{ .INO = true }, &sa)));
        try errno(linux.errno(linux.statx(b.file().handle, "", linux.AT.EMPTY_PATH, .{ .INO = true }, &sb)));
        return sa.ino == sb.ino and sa.dev_major == sb.dev_major and sa.dev_minor == sb.dev_minor;
    }
    return error.OperationUnsupported;
}

pub fn call(self: *host.State, a: Allocator, op: Op, args: []const V) !V {
    if (op == .filesystem_preopens_get_directories) return getDirectories(self, a);
    if (op == .filesystem_types_filesystem_error_code) {
        const failure = (try self.get(args[0].handle)).data.io_error;
        const code = if (failure.filesystem) errorCode(failure.cause) else null;
        return if (code) |c| V.payload(a, 1, V.num(@backingInt(c))) else V.tag(0);
    }
    if (op == .filesystem_types_method_descriptor_is_same_object) {
        const left = (try self.get(args[0].handle)).data.descriptor;
        const right = (try self.get(args[1].handle)).data.descriptor;
        return V.num(@intFromBool(try sameObject(left, right)));
    }
    const result = operation(self, a, op, args) catch |err| {
        const code = errorCode(err) orelse return err;
        return V.payload(a, 1, V.num(@backingInt(code)));
    };
    return if (result == .unit) V.tag(0) else V.payload(a, 0, result);
}

fn operation(self: *host.State, a: Allocator, op: Op, args: []const V) !V {
    const e = try self.get(args[0].handle);
    const io = self.config.io;
    if (op == .filesystem_types_method_directory_entry_stream_read_directory_entry) {
        const entry = try e.data.directory_stream.iterator.next(io) orelse return V.tag(0);
        if (!std.unicode.utf8ValidateSlice(entry.name)) return error.InvalidUtf8;
        return V.payload(a, 1, try V.sequence(a, &.{ kind(entry.kind), V.string(try a.dupe(u8, entry.name)) }));
    }
    const d = e.data.descriptor;
    switch (op) {
        .filesystem_types_method_descriptor_open_at => return open(self, a, d, args),
        .filesystem_types_method_descriptor_get_flags => return V.num(d.flags),
        .filesystem_types_method_descriptor_get_type => return kind((try d.file().stat(io)).kind),
        .filesystem_types_method_descriptor_stat => return statValue(a, try d.file().stat(io)),
        .filesystem_types_method_descriptor_metadata_hash => return hashValue(self, a, try d.file().stat(io)),
        .filesystem_types_method_descriptor_read => {
            const f = try d.require(read_flag);
            const buf = try a.alloc(u8, @intCast(@min(chunk, args[1].number)));
            try checkOffset(args[2].number, buf.len);
            const n = try f.readPositional(io, &.{buf}, args[2].number);
            const size = (try f.stat(io)).size;
            return V.sequence(a, &.{ V.string(buf[0..n]), V.num(@intFromBool(args[2].number +| n >= size)) });
        },
        .filesystem_types_method_descriptor_write => {
            const f = try d.require(write_flag);
            try checkOffset(args[2].number, args[1].bytes.len);
            const n = try f.writePositional(io, &.{args[1].bytes}, args[2].number);
            if (d.flags & 12 != 0) try f.sync(io);
            return V.num(n);
        },
        .filesystem_types_method_descriptor_set_size => {
            try checkOffset(args[1].number, 0);
            try (try d.require(write_flag)).setLength(io, args[1].number);
        },
        .filesystem_types_method_descriptor_set_times => {
            try d.writable();
            try d.file().setTimestamps(io, .{ .access_timestamp = try newTimestamp(args[1]), .modify_timestamp = try newTimestamp(args[2]) });
        },
        .filesystem_types_method_descriptor_sync, .filesystem_types_method_descriptor_sync_data => {
            if (d.flags & (write_flag | mutate_flag) != 0) try d.file().sync(io);
        },
        .filesystem_types_method_descriptor_advise => {
            if (builtin.os.tag != .linux) return error.OperationUnsupported;
            if (args[1].number > std.math.maxInt(i64) or args[2].number > std.math.maxInt(i64)) return error.InvalidArgument;
            const advice = [_]usize{ 0, 2, 1, 3, 4, 5 };
            try errno(std.os.linux.errno(std.os.linux.fadvise(d.file().handle, @intCast(args[1].number), @intCast(args[2].number), advice[@intCast(args[3].number)])));
        },
        .filesystem_types_method_descriptor_read_via_stream, .filesystem_types_method_descriptor_write_via_stream, .filesystem_types_method_descriptor_append_via_stream => {
            const reading = op == .filesystem_types_method_descriptor_read_via_stream;
            _ = try d.require(if (reading) read_flag else write_flag);
            const stream = try self.allocator.create(Stream);
            errdefer self.allocator.destroy(stream);
            stream.* = .{ .descriptor = d, .offset = if (args.len > 1) args[1].number else 0, .append = args.len == 1 };
            const handle = try self.add(if (reading) .{ .input = .{ .source = .{}, .file = stream } } else .{ .output = .{ .sink = .{}, .file = stream } }, null);
            d.refs += 1;
            return handle;
        },
        .filesystem_types_method_descriptor_read_directory => {
            const base = try d.dir(false);
            if (d.flags & read_flag == 0) return error.BadDescriptor;
            const dir = try base.openDir(io, ".", .{ .iterate = true, .follow_symlinks = false });
            errdefer dir.close(io);
            return self.add(.{ .directory_stream = .{ .dir = dir, .iterator = dir.iterate() } }, null);
        },
        .filesystem_types_method_descriptor_stat_at, .filesystem_types_method_descriptor_metadata_hash_at, .filesystem_types_method_descriptor_set_times_at => {
            const base = try d.dir(op == .filesystem_types_method_descriptor_set_times_at);
            const path = try resolve(a, io, base, args[2].bytes, args[1].number != 0);
            defer path.close(io);
            const st = try path.dir.statFile(io, path.name, .{ .follow_symlinks = false });
            if (path.directory and st.kind != .directory) return error.NotDir;
            if (op == .filesystem_types_method_descriptor_stat_at) return statValue(a, st);
            if (op == .filesystem_types_method_descriptor_metadata_hash_at) return hashValue(self, a, st);
            try path.dir.setTimestamps(io, path.name, .{ .follow_symlinks = false, .access_timestamp = try newTimestamp(args[3]), .modify_timestamp = try newTimestamp(args[4]) });
        },
        .filesystem_types_method_descriptor_create_directory_at, .filesystem_types_method_descriptor_remove_directory_at, .filesystem_types_method_descriptor_unlink_file_at, .filesystem_types_method_descriptor_readlink_at => {
            const base = try d.dir(op != .filesystem_types_method_descriptor_readlink_at);
            const path = try resolve(a, io, base, args[1].bytes, false);
            defer path.close(io);
            switch (op) {
                .filesystem_types_method_descriptor_create_directory_at => try path.dir.createDir(io, path.name, .default_dir),
                .filesystem_types_method_descriptor_remove_directory_at => try path.dir.deleteDir(io, path.name),
                .filesystem_types_method_descriptor_unlink_file_at => {
                    if (path.directory) return error.IsDir;
                    try path.dir.deleteFile(io, path.name);
                },
                .filesystem_types_method_descriptor_readlink_at => {
                    if (path.directory) return error.NotDir;
                    const buf = try a.alloc(u8, 4096);
                    const n = try path.dir.readLink(io, path.name, buf);
                    if (n == buf.len) return error.NameTooLong;
                    try pathCheck(buf[0..n]);
                    return V.string(buf[0..n]);
                },
                else => unreachable,
            }
        },
        .filesystem_types_method_descriptor_symlink_at => {
            try pathCheck(args[1].bytes);
            const path = try resolve(a, io, try d.dir(true), args[2].bytes, false);
            defer path.close(io);
            if (path.directory) return error.NotDir;
            try path.dir.symLink(io, args[1].bytes, path.name, .{});
        },
        .filesystem_types_method_descriptor_rename_at, .filesystem_types_method_descriptor_link_at => {
            const link = op == .filesystem_types_method_descriptor_link_at;
            const other = (try self.get(args[if (link) 3 else 2].handle)).data.descriptor;
            const old = try resolve(a, io, try d.dir(true), args[if (link) 2 else 1].bytes, link and args[1].number != 0);
            defer old.close(io);
            const new = try resolve(a, io, try other.dir(true), args[if (link) 4 else 3].bytes, false);
            defer new.close(io);
            if (link) {
                if (new.directory) return error.NotDir;
                const f = try old.dir.openFile(io, old.name, .{ .path_only = true, .follow_symlinks = false });
                defer f.close(io);
                if ((try f.stat(io)).kind == .directory) return error.NotPermitted;
                try f.hardLink(io, new.dir, new.name, .{});
            } else {
                if (old.directory and (try old.dir.statFile(io, old.name, .{ .follow_symlinks = false })).kind != .directory) return error.NotDir;
                if (new.directory and (try new.dir.statFile(io, new.name, .{ .follow_symlinks = false })).kind != .directory) return error.NotDir;
                try old.dir.rename(old.name, new.dir, new.name, io);
            }
        },
        else => unreachable,
    }
    return .unit;
}
