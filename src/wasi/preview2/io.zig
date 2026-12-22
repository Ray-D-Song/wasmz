const std = @import("std");
const host = @import("host.zig");
const State = host.State;
const V = @import("wasmz").component.Value;
const Op = @import("bindings.zig").Op;
const Allocator = std.mem.Allocator;
const chunk = 64 * 1024;
const retry_ns = std.time.ns_per_ms;

pub const Input = struct {
    ctx: ?*anyopaque = null,
    /// Zero means temporarily unavailable; EOF must return error.EndOfStream.
    read_fn: ?*const fn (?*anyopaque, []u8) anyerror!usize = null,
    ready_fn: ?*const fn (?*anyopaque) bool = null,
    terminal: bool = false,
};

pub const Output = struct {
    ctx: ?*anyopaque = null,
    write_fn: ?*const fn (?*anyopaque, []const u8) anyerror!void = null,
    capacity_fn: ?*const fn (?*anyopaque) anyerror!usize = null,
    flush_fn: ?*const fn (?*anyopaque) anyerror!void = null,
    terminal: bool = false,
};

pub const Reader = struct {
    source: Input,
    file: ?*@import("filesystem.zig").Stream = null,
    closed: bool = false,

    fn ready(self: Reader) bool {
        return self.closed or if (self.source.ready_fn) |f| f(self.source.ctx) else true;
    }

    fn read(self: *Reader, io: std.Io, buf: []u8, blocking: bool) !usize {
        if (self.closed) return error.Closed;
        if (buf.len == 0) return 0;
        if (self.file) |f| return f.read(buf);
        const f = self.source.read_fn orelse return error.Closed;
        while (true) {
            if (self.ready()) {
                const n = f(self.source.ctx, buf) catch |err| switch (err) {
                    error.WouldBlock => 0,
                    else => return err,
                };
                if (n > buf.len) return error.InvalidReadLength;
                if (n != 0) return n;
            }
            if (!blocking) return 0;
            try io.sleep(.fromNanoseconds(retry_ns), .awake);
        }
    }
};

pub const Writer = struct {
    sink: Output,
    file: ?*@import("filesystem.zig").Stream = null,
    permit: ?usize = null,
    closed: bool = false,
    flushing: bool = false,
    pending_error: ?anyerror = null,

    fn ready(self: *Writer) bool {
        return (self.capacity() catch |err| {
            self.pending_error = err;
            return true;
        }) != 0;
    }

    fn capacity(self: *Writer) !usize {
        if (self.closed) return error.Closed;
        if (self.pending_error) |err| return err;
        if (self.flushing) try self.flush();
        if (self.flushing) return 0;
        return if (self.sink.capacity_fn) |f| @min(chunk, try f(self.sink.ctx)) else chunk;
    }

    fn flush(self: *Writer) !void {
        if (self.closed) return error.Closed;
        if (self.pending_error) |err| return err;
        self.permit = null;
        if (self.sink.flush_fn) |f| f(self.sink.ctx) catch |err| switch (err) {
            error.WouldBlock => {
                self.flushing = true;
                return;
            },
            else => return err,
        };
        self.flushing = false;
    }

    fn wait(self: *Writer, io: std.Io) !usize {
        while (true) {
            const n = try self.capacity();
            if (n > 0) return n;
            try io.sleep(.fromNanoseconds(retry_ns), .awake);
        }
    }

    fn send(self: *Writer, bytes: []const u8) !void {
        if (self.closed) return error.Closed;
        if (self.pending_error) |err| return err;
        self.permit = null;
        if (self.file) |f| return f.write(bytes);
        if (self.sink.write_fn) |f| try f(self.sink.ctx, bytes);
    }

    fn blockingWrite(self: *Writer, io: std.Io, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const n = @min(bytes.len - offset, try self.wait(io));
            try self.send(bytes[offset..][0..n]);
            offset += n;
        }
        try self.flush();
        while (self.flushing) {
            try io.sleep(.fromNanoseconds(retry_ns), .awake);
            try self.flush();
        }
    }
};

pub const Failure = struct { cause: anyerror, filesystem: bool = false };

pub const Pollable = union(enum) {
    custom: struct { ctx: *anyopaque, ready: *const fn (?*anyopaque) bool },
    deadline: u64,
    input: *Reader,
    output: *Writer,

    fn delay(self: Pollable, now: u64) u64 {
        return switch (self) {
            .custom => |c| if (c.ready(c.ctx)) 0 else retry_ns,
            .deadline => |ns| ns -| now,
            .input => |source| if (source.ready()) 0 else retry_ns,
            .output => |sink| if (sink.ready()) 0 else retry_ns,
        };
    }
};

fn poll(self: *State, a: Allocator, args: []const V) !V {
    if (args.len == 0 or args.len > std.math.maxInt(u32)) return error.InvalidPollList;
    const out = try a.alloc(V, args.len);
    while (true) {
        var count: usize = 0;
        var wait: u64 = std.math.maxInt(u64);
        const now = self.config.clocks.monotonic.now();
        for (args, 0..) |arg, i| {
            const delay = (try self.get(arg.handle)).data.pollable.delay(now);
            if (delay == 0) {
                out[count] = V.num(i);
                count += 1;
            }
            wait = @min(wait, delay);
        }
        if (count > 0) return .{ .items = out[0..count] };
        try self.config.io.sleep(.fromNanoseconds(@min(wait, std.time.ns_per_s)), .awake);
    }
}

fn failure(self: *State, a: Allocator, stream: *host.Entry, err: anyerror) !V {
    if (err == error.Canceled) return err;
    switch (stream.data) {
        .input => |*r| r.closed = true,
        .output => |*w| w.closed = true,
        else => unreachable,
    }
    const closed = err == error.Closed or err == error.EndOfStream;
    const filesystem = switch (stream.data) {
        .input => |r| r.file != null,
        .output => |w| w.file != null,
        else => unreachable,
    };
    const detail = if (closed) V.tag(1) else try V.payload(a, 0, try self.add(.{ .io_error = .{ .cause = err, .filesystem = filesystem } }, null));
    return V.payload(a, 1, detail);
}

pub fn call(self: *State, a: Allocator, op: Op, args: []const V) !V {
    if (op == .io_poll_poll) return poll(self, a, args[0].items);
    const e = try self.get(args[0].handle);
    const io = self.config.io;
    switch (op) {
        .io_error_method_error_to_debug_string => return V.string(@errorName(e.data.io_error.cause)),
        .io_poll_method_pollable_ready => return V.num(@intFromBool(e.data.pollable.delay(self.config.clocks.monotonic.now()) == 0)),
        .io_poll_method_pollable_block => {
            _ = try poll(self, a, args);
            return .unit;
        },
        .io_streams_method_input_stream_subscribe => return self.add(.{ .pollable = .{ .input = &e.data.input } }, e),
        .io_streams_method_output_stream_subscribe => return self.add(.{ .pollable = .{ .output = &e.data.output } }, e),
        .io_streams_method_input_stream_read, .io_streams_method_input_stream_blocking_read, .io_streams_method_input_stream_skip, .io_streams_method_input_stream_blocking_skip => {
            const blocking = op == .io_streams_method_input_stream_blocking_read or op == .io_streams_method_input_stream_blocking_skip;
            const skip = op == .io_streams_method_input_stream_skip or op == .io_streams_method_input_stream_blocking_skip;
            const buf = try a.alloc(u8, @intCast(@min(args[1].number, chunk)));
            const n = e.data.input.read(io, buf, blocking) catch |err| return failure(self, a, e, err);
            return V.payload(a, 0, if (skip) V.num(n) else V.string(buf[0..n]));
        },
        else => {},
    }
    const w = &e.data.output;
    switch (op) {
        .io_streams_method_output_stream_check_write => {
            const n = w.capacity() catch |err| return failure(self, a, e, err);
            w.permit = n;
            return V.payload(a, 0, V.num(n));
        },
        .io_streams_method_output_stream_write, .io_streams_method_output_stream_write_zeroes, .io_streams_method_output_stream_blocking_write_and_flush, .io_streams_method_output_stream_blocking_write_zeroes_and_flush => {
            const blocking = op == .io_streams_method_output_stream_blocking_write_and_flush or op == .io_streams_method_output_stream_blocking_write_zeroes_and_flush;
            const zeroes = args[1] == .number;
            const n = if (zeroes) args[1].number else args[1].bytes.len;
            if (w.closed) return failure(self, a, e, error.Closed);
            const max_len: usize = if (blocking) 4096 else w.permit orelse return error.MissingWritePermit;
            if (n > max_len) return error.WritePermitExceeded;
            const buf = if (zeroes) blk: {
                const data = try a.alloc(u8, @intCast(n));
                @memset(data, 0);
                break :blk data;
            } else args[1].bytes;
            if (blocking) {
                w.blockingWrite(io, buf) catch |err| return failure(self, a, e, err);
            } else w.send(buf) catch |err| return failure(self, a, e, err);
            return V.tag(0);
        },
        .io_streams_method_output_stream_flush, .io_streams_method_output_stream_blocking_flush => {
            w.flush() catch |err| return failure(self, a, e, err);
            if (op == .io_streams_method_output_stream_blocking_flush) _ = w.wait(io) catch |err| return failure(self, a, e, err);
            return V.tag(0);
        },
        .io_streams_method_output_stream_splice, .io_streams_method_output_stream_blocking_splice => {
            const blocking = op == .io_streams_method_output_stream_blocking_splice;
            const src = try self.get(args[1].handle);
            const capacity = (if (blocking) w.wait(io) else w.capacity()) catch |err| return failure(self, a, e, err);
            const buf = try a.alloc(u8, @intCast(@min(capacity, args[2].number)));
            const n = src.data.input.read(io, buf, blocking) catch |err| return failure(self, a, src, err);
            if (n > 0) w.send(buf[0..n]) catch |err| return failure(self, a, e, err);
            return V.payload(a, 0, V.num(n));
        },
        else => unreachable,
    }
}
