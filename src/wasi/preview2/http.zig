const std = @import("std");
const wasmz = @import("wasmz");
const p2 = @import("root.zig");
const host = @import("host.zig");
const State = host.State;
const Op = p2.bindings.Op;
const V = wasmz.component.Value;
const A = std.mem.Allocator;
const Header = std.http.Header;
const Io = std.Io;
const methods = [_][]const u8{ "GET", "HEAD", "POST", "PUT", "DELETE", "CONNECT", "OPTIONS", "TRACE", "PATCH" };
const Kind = enum { fields, incoming_request, outgoing_request, incoming_response, outgoing_response, response_outparam, request_options, incoming_body, outgoing_body, future_trailers, future_incoming_response };
pub const Request = struct {
    method: []const u8,
    path: []const u8,
    authority: ?[]const u8 = null,
    https: bool = false,
    headers: []const Header = &.{},
    input: p2.Input = .{},
    read_trailers: ?*const fn (?*anyopaque, A) anyerror![]const Header = null,
};
pub const Response = struct {
    ctx: ?*anyopaque,
    start: *const fn (?*anyopaque, u16, []const Header) anyerror!void,
    output: p2.Output,
    finish: *const fn (?*anyopaque, []const Header) anyerror!void,
};
pub const Resource = struct {
    kind: Kind,
    obj: *Object,
    used: bool = false,
    pub fn name(r: Resource) []const u8 {
        return switch (r.kind) {
            inline else => |k| comptime blk: {
                var n = @tagName(k)[0..@tagName(k).len].*;
                for (&n) |*c| {
                    if (c.* == '_') c.* = '-';
                }
                break :blk "wasi:http/types#" ++ n;
            },
        };
    }
    pub fn release(r: Resource) void {
        if (r.kind == .outgoing_body and !r.obj.finished) r.obj.upload_done.store(true, .release);
        r.obj.release();
    }
};
const Object = struct {
    allocator: A,
    arena: std.heap.ArenaAllocator,
    refs: usize = 1,
    headers: std.ArrayList(Header) = .empty,
    immutable: bool = false,
    method: []const u8 = "GET",
    path: ?[]const u8 = null,
    authority: ?[]const u8 = null,
    scheme: ?[]const u8 = null,
    status: u16 = 200,
    body_taken: bool = false,
    finished: bool = false,
    input: p2.Input = .{},
    read_trailers: ?*const fn (?*anyopaque, A) anyerror![]const Header = null,
    output: p2.Output = .{},
    receiver: ?Response = null,
    trailers: ?*Object = null,
    timeouts: [3]?u64 = @splat(null),
    data: std.ArrayList(u8) = .empty,
    task: ?*Transfer = null,
    upload: ?*Pipe = null,
    sender: ?*Transfer = null,
    upload_done: std.atomic.Value(bool) = .init(false),
    fn capacity(ctx: ?*anyopaque) !usize {
        const o: *Object = @ptrCast(@alignCast(ctx.?));
        if (o.upload) |p| {
            const sender = o.sender orelse return error.Closed;
            if (sender.check()) return error.Closed;
            return p.buf.len - p.available();
        }
        return 65536;
    }
    fn create(s: *State) !*Object {
        const o = try s.allocator.create(Object);
        o.* = .{ .allocator = s.allocator, .arena = .init(s.allocator) };
        return o;
    }
    fn mem(o: *Object) A {
        return o.arena.allocator();
    }
    fn retain(o: *Object) *Object {
        o.refs += 1;
        return o;
    }
    fn release(o: *Object) void {
        o.refs -= 1;
        if (o.refs != 0) return;
        if (o.task) |t| t.destroy();
        if (o.trailers) |tr| tr.release();
        o.data.deinit(o.allocator);
        o.arena.deinit();
        o.allocator.destroy(o);
    }
    fn add(o: *Object, s: *State, k: Kind, parent: ?*host.Entry) !V {
        const v = try s.add(.{ .http = .{ .kind = k, .obj = o } }, parent);
        _ = o.retain();
        return v;
    }
    fn append(o: *Object, key: []const u8, value: []const u8) !void {
        if (o.headers.items.len >= 1024 or key.len > 8192 or value.len > 65536) return error.HeaderLimit;
        try o.headers.append(o.mem(), .{ .name = try std.ascii.allocLowerString(o.mem(), key), .value = try o.mem().dupe(u8, value) });
    }
    fn copyFields(o: *Object, s: *State, owner: ?*host.Entry) !V {
        const copy = try create(s);
        defer copy.release();
        for (o.headers.items) |h| try copy.append(h.name, h.value);
        copy.immutable = owner != null;
        return copy.add(s, .fields, owner);
    }
    fn write(ctx: ?*anyopaque, bytes: []const u8) !void {
        const o: *Object = @ptrCast(@alignCast(ctx.?));
        if (o.finished) return error.Closed;
        if (o.output.write_fn) |f| return f(o.output.ctx, bytes);
        if (o.upload) |p| {
            var i: usize = 0;
            if (bytes.len > p.buf.len - p.available()) return error.WouldBlock;
            while (i < bytes.len) i += p.push(bytes[i..]);
            return;
        }
        if (o.data.items.len + bytes.len > 8 * 1024 * 1024) return error.BodyTooLarge;
        try o.data.appendSlice(o.allocator, bytes);
    }
    fn flush(ctx: ?*anyopaque) !void {
        const o: *Object = @ptrCast(@alignCast(ctx.?));
        if (o.output.flush_fn) |f| try f(o.output.ctx);
    }
};
fn get(s: *State, v: V) !*Object {
    return (try s.get(v.handle)).data.http.obj;
}
fn take(s: *State, v: V) !*Object {
    const obj = (try get(s, v)).retain();
    errdefer obj.release();
    try State.drop(s, v.handle);
    return obj;
}
fn tagText(a: A, text: []const u8, names: []const []const u8) !V {
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, text)) return V.tag(@intCast(i));
    return V.payload(a, @intCast(names.len), V.string(text));
}
fn textTag(o: *Object, v: V, names: []const []const u8) ![]const u8 {
    if (v.tagged.payload) |p| return o.mem().dupe(u8, p.bytes);
    return names[v.tagged.tag];
}
fn token(key: []const u8) bool {
    if (key.len == 0) return false;
    for (key) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_\x60|~", c) == null) return false;
    return true;
}
fn valid(value: []const u8) bool {
    for (value) |c| if ((c < 32 and c != 9) or c == 127) return false;
    return true;
}
fn forbidden(key: []const u8) bool {
    for ([_][]const u8{ "connection", "keep-alive", "transfer-encoding", "upgrade", "host", "proxy-connection", "te" }) |k| if (std.ascii.eqlIgnoreCase(key, k)) return true;
    return false;
}
fn fieldError(a: A, key: []const u8, value: []const u8) !?V {
    if (!token(key) or !valid(value)) return try V.payload(a, 1, V.tag(0));
    if (forbidden(key)) return try V.payload(a, 1, V.tag(1));
    return null;
}
fn fields(s: *State, a: A, op: Op, args: []const V, o: *Object) !V {
    if (op == .http_types_method_fields_clone) return o.copyFields(s, null);
    const list = &o.headers;
    if (op == .http_types_method_fields_entries) {
        const rows = try a.alloc(V, list.items.len);
        for (rows, list.items) |*r, h| r.* = try V.sequence(a, &.{ V.string(h.name), V.string(h.value) });
        return .{ .items = rows };
    }
    const key = args[1].bytes;
    if (op == .http_types_method_fields_get or op == .http_types_method_fields_has) {
        var values: std.ArrayList(V) = .empty;
        for (list.items) |h| if (std.ascii.eqlIgnoreCase(h.name, key)) {
            try values.append(a, V.string(h.value));
        };
        if (op == .http_types_method_fields_has) return V.num(@intFromBool(values.items.len != 0));
        return .{ .items = values.items };
    }
    if (o.immutable) return V.payload(a, 1, V.tag(2));
    if (try fieldError(a, key, "")) |err| return err;
    if (op == .http_types_method_fields_append) {
        if (!valid(args[2].bytes)) return V.payload(a, 1, V.tag(0));
        try o.append(key, args[2].bytes);
    } else {
        if (op == .http_types_method_fields_set) for (args[2].items) |v| {
            if (!valid(v.bytes)) return V.payload(a, 1, V.tag(0));
        };
        var i: usize = 0;
        while (i < list.items.len) {
            if (std.ascii.eqlIgnoreCase(list.items[i].name, key)) {
                _ = list.orderedRemove(i);
            } else i += 1;
        }
        if (op == .http_types_method_fields_set) for (args[2].items) |v| {
            try o.append(key, v.bytes);
        };
    }
    return V.tag(0);
}
pub fn handle(inst: *wasmz.ComponentInstance, req: Request, res: Response) !void {
    if (inst.busy or inst.failed) return error.CannotEnterComponent;
    const f = try p2.findExport(inst.component, .http_incoming_handler_handle);
    const s = try State.from(inst);
    return handleWith(s, inst, f, req, res);
}

pub fn handleWith(s: *State, inst: anytype, f: anytype, req: Request, res: Response) !void {
    if (!token(req.method) or !std.unicode.utf8ValidateSlice(req.path)) return error.InvalidRequest;
    if (req.authority) |v| if (!std.unicode.utf8ValidateSlice(v)) return error.InvalidRequest;
    for (req.headers) |h| if (!token(h.name) or !valid(h.value)) return error.InvalidRequest;
    const input = try Object.create(s);
    defer input.release();
    input.method = try input.mem().dupe(u8, req.method);
    input.path = try input.mem().dupe(u8, req.path);
    if (req.authority) |v| input.authority = try input.mem().dupe(u8, v);
    input.scheme = if (req.https) "https" else "http";
    input.input = req.input;
    input.read_trailers = req.read_trailers;
    for (req.headers) |h| try input.append(h.name, h.value);
    const out = try Object.create(s);
    defer out.release();
    out.receiver = res;
    var arena = std.heap.ArenaAllocator.init(s.allocator);
    defer arena.deinit();
    const request = try input.add(s, .incoming_request, null);
    const response = out.add(s, .response_outparam, null) catch |err| {
        try State.drop(s, request.handle);
        return err;
    };
    defer {
        input.input = .{};
        input.read_trailers = null;
        out.receiver = null;
        for (s.entries.values()) |entry| switch (entry.data) {
            .input => |*stream| if (entry.parent) |parent| {
                if (parent.data == .http and parent.data.http.obj == input) stream.source = .{};
            },
            .http => |r| if (r.obj.receiver != null) {
                r.obj.receiver = null;
                r.obj.output = .{};
            },
            else => {},
        };
    }
    p2.recordCall(.http_incoming_handler_handle);
    _ = try inst.call(arena.allocator(), f, &.{ request, response });
    if (!out.finished) return error.NoHttpResponse;
}
const schemes = [_][]const u8{ "http", "https" };
pub fn call(s: *State, a: A, op: Op, args: []const V) !V {
    switch (op) {
        .http_types_http_error_code => {
            const failure = (try s.get(args[0].handle)).data.io_error;
            return if (failure.cause == error.HttpReadFailed) V.payload(a, 1, V.tag(25)) else V.tag(0);
        },
        .http_types_constructor_fields, .http_types_static_fields_from_list, .http_types_constructor_request_options => {
            const o = try Object.create(s);
            defer o.release();
            if (op == .http_types_constructor_request_options) return o.add(s, .request_options, null);
            if (op == .http_types_constructor_fields) return o.add(s, .fields, null);
            for (args[0].items) |row| {
                const k = row.items[0].bytes;
                const v = row.items[1].bytes;
                if (try fieldError(a, k, v)) |err| return err;
                try o.append(k, v);
            }
            return V.payload(a, 0, try o.add(s, .fields, null));
        },
        .http_types_constructor_outgoing_request, .http_types_constructor_outgoing_response => {
            const o = try take(s, args[0]);
            defer o.release();
            return o.add(s, if (op == .http_types_constructor_outgoing_request) .outgoing_request else .outgoing_response, null);
        },
        .http_types_static_response_outparam_set => {
            const param = try take(s, args[0]);
            defer param.release();
            const res = param.receiver orelse return error.Closed;
            if (args[1].tagged.tag != 0) return error.HttpResponseFailed;
            const o = try take(s, args[1].tagged.payload.?.*);
            defer o.release();
            try res.start(res.ctx, o.status, o.headers.items);
            o.receiver = res;
            o.output = res.output;
            if (o.data.items.len != 0) if (res.output.write_fn) |f| {
                try f(res.output.ctx, o.data.items);
            };
            if (!o.body_taken or o.finished) try res.finish(res.ctx, if (o.trailers) |t| t.headers.items else &.{});
            param.finished = true;
            return .unit;
        },
        .http_types_static_outgoing_body_finish => {
            const o = try take(s, args[0]);
            defer o.release();
            if (args[1].tagged.payload) |p| o.trailers = try take(s, p.*);
            o.finished = true;
            o.upload_done.store(true, .release);
            if (o.receiver) |r| try r.finish(r.ctx, if (o.trailers) |tr| tr.headers.items else &.{});
            return V.tag(0);
        },
        .http_types_static_incoming_body_finish => {
            const o = try take(s, args[0]);
            defer o.release();
            if (o.task) |t| t.discard.store(true, .release);
            if (o.read_trailers) |read| {
                const headers = try read(o.input.ctx, a);
                if (headers.len > 0) {
                    const tr = try Object.create(s);
                    o.trailers = tr;
                    for (headers) |h| {
                        if (!token(h.name) or !valid(h.value) or forbidden(h.name)) return error.InvalidTrailers;
                        try tr.append(h.name, h.value);
                    }
                }
            }
            return o.add(s, .future_trailers, null);
        },
        .http_outgoing_handler_handle => return outgoing(s, a, args),
        else => {},
    }
    const entry = try s.get(args[0].handle);
    const r = &entry.data.http;
    const o = r.obj;
    switch (op) {
        .http_types_method_fields_get, .http_types_method_fields_has, .http_types_method_fields_set, .http_types_method_fields_delete, .http_types_method_fields_append, .http_types_method_fields_entries, .http_types_method_fields_clone => return fields(s, a, op, args, o),
        .http_types_method_incoming_request_method, .http_types_method_outgoing_request_method => return tagText(a, o.method, &methods),
        .http_types_method_incoming_request_path_with_query, .http_types_method_outgoing_request_path_with_query => return if (o.path) |v| V.payload(a, 1, V.string(v)) else V.tag(0),
        .http_types_method_incoming_request_authority, .http_types_method_outgoing_request_authority => return if (o.authority) |v| V.payload(a, 1, V.string(v)) else V.tag(0),
        .http_types_method_incoming_request_scheme, .http_types_method_outgoing_request_scheme => return if (o.scheme) |v| V.payload(a, 1, try tagText(a, v, &schemes)) else V.tag(0),
        .http_types_method_outgoing_request_set_method => {
            const v = try textTag(o, args[1], &methods);
            if (!token(v)) return V.tag(1);
            o.method = v;
        },
        .http_types_method_outgoing_request_set_scheme => {
            o.scheme = if (args[1].tagged.payload) |p| try textTag(o, p.*, &schemes) else null;
        },
        .http_types_method_outgoing_request_set_path_with_query, .http_types_method_outgoing_request_set_authority => {
            const path = op == .http_types_method_outgoing_request_set_path_with_query;
            const dst = if (path) &o.path else &o.authority;
            if (args[1].tagged.payload) |p| {
                if (!valid(p.bytes) or std.mem.indexOfAny(u8, p.bytes, if (path) " \t#" else " \t#/?@\\") != null) return V.tag(1);
                if (path and p.bytes.len > 0 and p.bytes[0] != '/') return V.tag(1);
                dst.* = try o.mem().dupe(u8, p.bytes);
            } else dst.* = null;
        },
        .http_types_method_incoming_request_headers, .http_types_method_outgoing_request_headers, .http_types_method_incoming_response_headers, .http_types_method_outgoing_response_headers => return o.copyFields(s, entry),
        .http_types_method_outgoing_response_status_code, .http_types_method_incoming_response_status => return V.num(o.status),
        .http_types_method_outgoing_response_set_status_code => {
            if (args[1].number < 100 or args[1].number > 599) return V.tag(1);
            o.status = @intCast(args[1].number);
        },
        .http_types_method_incoming_request_consume, .http_types_method_incoming_response_consume, .http_types_method_outgoing_request_body, .http_types_method_outgoing_response_body => {
            if (o.body_taken) return V.tag(1);
            o.body_taken = true;
            const incoming = r.kind == .incoming_request or r.kind == .incoming_response;
            return V.payload(a, 0, try o.add(s, if (incoming) .incoming_body else .outgoing_body, null));
        },
        .http_types_method_incoming_body_stream, .http_types_method_outgoing_body_write => {
            if (r.used) return V.tag(1);
            r.used = true;
            return V.payload(a, 0, if (r.kind == .incoming_body) try s.add(.{ .input = .{ .source = o.input } }, entry) else try s.add(.{ .output = .{ .sink = .{ .ctx = o, .write_fn = Object.write, .capacity_fn = Object.capacity, .flush_fn = Object.flush } } }, entry));
        },
        .http_types_method_request_options_connect_timeout, .http_types_method_request_options_first_byte_timeout, .http_types_method_request_options_between_bytes_timeout, .http_types_method_request_options_set_connect_timeout, .http_types_method_request_options_set_first_byte_timeout, .http_types_method_request_options_set_between_bytes_timeout => {
            const index: usize = switch (op) {
                .http_types_method_request_options_connect_timeout, .http_types_method_request_options_set_connect_timeout => 0,
                .http_types_method_request_options_first_byte_timeout, .http_types_method_request_options_set_first_byte_timeout => 1,
                else => 2,
            };
            if (args.len == 1) return if (o.timeouts[index]) |ns| V.payload(a, 1, V.num(ns)) else V.tag(0);
            o.timeouts[index] = if (args[1].tagged.payload) |p| p.number else null;
        },
        .http_types_method_future_trailers_subscribe, .http_types_method_future_incoming_response_subscribe => {
            return s.add(.{ .pollable = .{ .custom = .{ .ctx = r, .ready = futureReady } } }, entry);
        },
        .http_types_method_future_trailers_get, .http_types_method_future_incoming_response_get => {
            if (!futureReady(r)) return V.tag(0);
            if (r.used) return V.payload(a, 1, V.tag(1));
            r.used = true;
            const result = if (o.task) |t| try t.result(s, a, r.kind == .future_trailers) else try V.payload(a, 0, if (o.trailers) |tr| try V.payload(a, 1, try tr.copyFields(s, null)) else V.tag(0));
            return V.payload(a, 1, try V.payload(a, 0, result));
        },
        else => unreachable,
    }
    return V.tag(0);
}
fn futureReady(ctx: ?*anyopaque) bool {
    const r: *Resource = @ptrCast(@alignCast(ctx.?));
    const t = r.obj.task orelse return true;
    return t.ready(r.kind == .future_trailers);
}

// A single producer and a single consumer exchange owned bytes. Neither side
// keeps a view of component memory across a callback or a scheduling point.
const Pipe = struct {
    buf: [65536]u8 = undefined,
    head: std.atomic.Value(usize) = .init(0),
    tail: std.atomic.Value(usize) = .init(0),
    fn available(p: *Pipe) usize {
        return p.tail.load(.acquire) -% p.head.load(.acquire);
    }
    fn push(p: *Pipe, b: []const u8) usize {
        const tail = p.tail.load(.monotonic);
        const offset = tail % p.buf.len;
        const n = @min(p.buf.len - p.available(), p.buf.len - offset, b.len);
        @memcpy(p.buf[offset..][0..n], b[0..n]);
        p.tail.store(tail +% n, .release);
        return n;
    }
    fn pop(p: *Pipe, b: []u8) usize {
        const head = p.head.load(.monotonic);
        const offset = head % p.buf.len;
        const n = @min(p.available(), p.buf.len - offset, b.len);
        @memcpy(b[0..n], p.buf[offset..][0..n]);
        p.head.store(head +% n, .release);
        return n;
    }
};
const Transfer = struct {
    io: Io,
    request: *Object,
    response: *Object,
    ca_file: ?[]const u8 = null,
    future: ?Io.Future(void) = null,
    head: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    discard: std.atomic.Value(bool) = .init(false),
    failure: ?u32 = null,
    pipe: Pipe = .{},
    deadline: std.atomic.Value(u64) = .init(0),
    phase: std.atomic.Value(u8) = .init(0),
    fn now(t: *Transfer) u64 {
        return @intCast(Io.Timestamp.now(t.io, .awake).toNanoseconds());
    }
    fn stage(t: *Transfer, n: u8) void {
        t.phase.store(n, .release);
        t.deadline.store(t.now() +| (t.request.timeouts[n] orelse 30 * std.time.ns_per_s), .release);
    }
    fn destroy(t: *Transfer) void {
        if (t.future) |*f| f.cancel(t.io);
        t.request.sender = null;
        t.request.release();
        t.response.allocator.destroy(t);
    }
    fn check(t: *Transfer) bool {
        if (@sizeOf(usize) < 8) return true;
        if (t.done.load(.acquire)) return true;
        if (t.now() >= t.deadline.load(.acquire)) {
            if (t.future) |*f| f.cancel(t.io);
            t.future = null;
            t.failure = if (t.phase.load(.acquire) == 0) 8 else 9;
            t.done.store(true, .release);
            return true;
        }
        return false;
    }
    fn ready(t: *Transfer, trailer: bool) bool {
        return t.check() or (!trailer and t.head.load(.acquire));
    }
    fn result(t: *Transfer, s: *State, a: A, trailer: bool) !V {
        if (t.done.load(.acquire)) if (t.failure) |err| return V.payload(a, 1, V.tag(err));
        if (!trailer) return V.payload(a, 0, try t.response.add(s, .incoming_response, null));
        return V.payload(a, 0, if (t.response.trailers) |tr| try V.payload(a, 1, try tr.copyFields(s, null)) else V.tag(0));
    }
    fn readable(ctx: ?*anyopaque) bool {
        const t: *Transfer = @ptrCast(@alignCast(ctx.?));
        return t.pipe.available() > 0 or t.check();
    }
    fn read(ctx: ?*anyopaque, b: []u8) !usize {
        const t: *Transfer = @ptrCast(@alignCast(ctx.?));
        const n = t.pipe.pop(b);
        if (n > 0) return n;
        if (!t.check()) return 0;
        if (t.failure != null) return error.HttpReadFailed;
        return error.EndOfStream;
    }
    fn run(t: *Transfer) void {
        defer t.done.store(true, .release);
        t.send() catch |err| {
            t.failure = switch (err) {
                error.ConnectionRefused => 6,
                error.UnknownHostName => 2,
                error.TlsInitializationFailed => 13,
                error.Timeout => 8,
                error.ConnectionResetByPeer => 7,
                else => 35,
            };
        };
    }
    fn send(t: *Transfer) !void {
        const req = t.request;
        const res = t.response;
        var client = std.http.Client{ .io = t.io, .allocator = res.allocator };
        defer client.deinit();
        if (t.ca_file) |path| {
            client.now = Io.Timestamp.now(t.io, .real);
            try client.ca_bundle.addCertsFromFilePath(res.allocator, t.io, client.now.?, Io.Dir.cwd(), path);
        }
        const url = try std.fmt.allocPrint(res.mem(), "{s}://{s}{s}", .{ req.scheme orelse "https", req.authority.?, req.path orelse "/" });
        const method = std.meta.stringToEnum(std.http.Method, req.method) orelse return error.InvalidMethod;
        // The HTTP writer owns framing, including the final chunk and trailers.
        var extra: std.ArrayList(Header) = .empty;
        for (req.headers.items) |h| {
            if (!std.ascii.eqlIgnoreCase(h.name, "content-length")) try extra.append(res.mem(), h);
        }
        var request = try client.request(method, try std.Uri.parse(url), .{ .redirect_behavior = .unhandled, .keep_alive = false, .extra_headers = extra.items, .headers = .{ .accept_encoding = .omit } });
        defer request.deinit();
        t.stage(1);
        if (method.requestHasBody()) {
            request.transfer_encoding = .chunked;
            var bw = try request.sendBody(&.{});
            try bw.writer.writeAll(req.data.items);
            var buf: [16384]u8 = undefined;
            while (true) {
                const finished = req.upload_done.load(.acquire);
                const n = req.upload.?.pop(&buf);
                if (n != 0) {
                    try bw.writer.writeAll(buf[0..n]);
                    try bw.flush();
                    try request.connection.?.flush();
                    continue;
                }
                if (finished) break;
                try t.io.sleep(.fromMilliseconds(1), .awake);
            }
            try bw.endChunked(.{ .trailers = if (req.trailers) |tr| tr.headers.items else &.{} });
            try request.connection.?.flush();
        } else try request.sendBodiless();
        var reply = try request.receiveHead(&.{});
        res.status = @backingInt(reply.head.status);
        var headers = reply.head.iterateHeaders();
        while (headers.next()) |h| try res.append(h.name, h.value);
        t.stage(2);
        t.head.store(true, .release);
        var buffer: [16384]u8 = undefined;
        const reader = reply.reader(&buffer);
        var buf: [16384]u8 = undefined;
        while (true) {
            var slices = [_][]u8{&buf};
            const n = reader.readVec(&slices) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
            t.stage(2);
            var i: usize = 0;
            while (i < n and !t.discard.load(.acquire)) {
                const m = t.pipe.push(buf[i..n]);
                i += m;
                if (m == 0) try t.io.sleep(.fromMilliseconds(1), .awake);
            }
        }
        var trailers = reply.iterateTrailers();
        if (trailers.bytes.len == 0) return;
        while (trailers.next()) |h| {
            if (res.trailers == null) {
                const tr = try res.allocator.create(Object);
                tr.* = .{ .allocator = res.allocator, .arena = .init(res.allocator) };
                res.trailers = tr;
            }
            try res.trailers.?.append(h.name, h.value);
        }
    }
};
fn outgoing(s: *State, a: A, args: []const V) !V {
    const req = try take(s, args[0]);
    defer req.release();
    if (args[1].tagged.payload) |v| {
        const opts = try take(s, v.*);
        defer opts.release();
        req.timeouts = opts.timeouts;
    }
    if (!s.config.permissions.http) return V.payload(a, 1, V.tag(15));
    if (@sizeOf(usize) < 8) return V.payload(a, 1, V.tag(37));
    const scheme = req.scheme orelse "https";
    if (req.authority == null or req.authority.?.len == 0 or (!std.mem.eql(u8, scheme, "http") and !std.mem.eql(u8, scheme, "https"))) return V.payload(a, 1, V.tag(19));
    if (std.meta.stringToEnum(std.http.Method, req.method) == null) return V.payload(a, 1, V.tag(18));
    var count: usize = 0;
    for (s.entries.values()) |entry| {
        if (entry.data == .http and entry.data.http.obj.task != null) count += 1;
    }
    if (count >= 16) return V.payload(a, 1, V.tag(11));
    const res = try Object.create(s);
    defer res.release();
    req.upload = try req.mem().create(Pipe);
    req.upload.?.* = .{};
    req.upload_done.store(req.finished or !req.body_taken, .release);
    const t = try s.allocator.create(Transfer);
    t.* = .{ .ca_file = s.config.ca_file, .io = s.config.io, .request = req.retain(), .response = res };
    req.sender = t;
    res.task = t;
    res.input = .{ .ctx = t, .read_fn = Transfer.read, .ready_fn = Transfer.readable };
    t.stage(0);
    t.future = t.io.concurrent(Transfer.run, .{t}) catch return V.payload(a, 1, V.tag(11));
    return V.payload(a, 0, try res.add(s, .future_incoming_response, null));
}
