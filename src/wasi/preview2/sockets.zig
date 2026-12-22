const std = @import("std");
const linux = std.os.linux;
const native = @import("builtin").os.tag == .linux;
const net = std.Io.net;
const host = @import("host.zig");
const State = host.State;
const A = std.mem.Allocator;
const V = @import("wasmz").component.Value;
const Op = @import("bindings.zig").Op;

fn checked(rc: usize) !usize {
    return switch (linux.errno(rc)) {
        .SUCCESS => rc,
        .AGAIN, .INPROGRESS, .ALREADY => error.WouldBlock,
        .ACCES, .PERM => error.Denied,
        .INVAL, .AFNOSUPPORT => error.Invalid,
        .ADDRNOTAVAIL => error.NotBindable,
        .ADDRINUSE => error.InUse,
        .CONNREFUSED => error.Refused,
        .CONNRESET, .PIPE => error.Reset,
        .CONNABORTED => error.Aborted,
        .NETUNREACH, .HOSTUNREACH => error.UnreachableHost,
        .TIMEDOUT => error.Timeout,
        .MSGSIZE => error.TooLarge,
        .NOTCONN, .ISCONN => error.InvalidState,
        .NFILE, .MFILE => error.Limit,
        .NOBUFS, .NOMEM => error.NoBuffer,
        .OPNOTSUPP, .NOPROTOOPT, .PROTONOSUPPORT => error.Unsupported,
        else => error.NetworkError,
    };
}
fn code(err: anyerror) !u32 {
    return switch (err) {
        error.NetworkError => 0,
        error.Denied => 1,
        error.Unsupported => 2,
        error.Invalid => 3,
        error.NoBuffer => 4,
        error.Timeout => 5,
        error.Conflict => 6,
        error.NotStarted => 7,
        error.WouldBlock => 8,
        error.InvalidState => 9,
        error.Limit => 10,
        error.NotBindable => 11,
        error.InUse => 12,
        error.UnreachableHost => 13,
        error.Refused => 14,
        error.Reset => 15,
        error.Aborted => 16,
        error.TooLarge => 17,
        error.Unresolved => 18,
        error.Temporary => 19,
        error.Permanent => 20,
        else => err,
    };
}
fn ip(a: A, bytes: []const u8) !V {
    var fields: [8]V = undefined;
    const n: usize = if (bytes.len == 4) 4 else 8;
    for (0..n) |i| fields[i] = V.num(if (n == 4) bytes[i] else std.mem.readInt(u16, bytes[i * 2 ..][0..2], .big));
    return V.sequence(a, fields[0..n]);
}
pub const Lookup = struct {
    name: []u8,
    results: [16]net.HostName.LookupResult = undefined,
    count: usize = 0,
    index: usize = 0,
    done: std.atomic.Value(bool) = .init(false),
    task: ?std.Io.Future(void) = null,
    failure: ?anyerror = null,
    fn run(l: *Lookup, io: std.Io) void {
        defer l.done.store(true, .release);
        if (net.IpAddress.parse(l.name, 0)) |addr| {
            l.results[0] = .{ .address = addr };
            l.count = 1;
            return;
        } else |_| {}
        const name = net.HostName.init(l.name) catch {
            l.failure = error.Invalid;
            return;
        };
        var buf: [16]net.HostName.LookupResult = undefined;
        var q = std.Io.Queue(net.HostName.LookupResult).init(&buf);
        name.lookup(io, &q, .{ .port = 0 }) catch |err| {
            l.failure = if (err == error.UnknownHostName) error.Unresolved else error.Temporary;
            return;
        };
        while (q.getOneUncancelable(io)) |r| {
            if (r == .address) {
                l.results[l.count] = r;
                l.count += 1;
            }
        } else |_| {}
        if (l.count == 0) l.failure = error.Unresolved;
    }
    fn ready(ctx: ?*anyopaque) bool {
        const l: *Lookup = @ptrCast(@alignCast(ctx.?));
        return l.done.load(.acquire);
    }
    pub fn destroy(l: *Lookup, s: *State) void {
        if (l.task) |*t| t.cancel(s.config.io);
        s.allocator.free(l.name);
        s.allocator.destroy(l);
    }
};
const Addr = struct {
    storage: linux.sockaddr.storage = undefined,
    len: u32 = @sizeOf(linux.sockaddr.storage),
    fn ptr(x: *Addr) *linux.sockaddr {
        return @ptrCast(&x.storage);
    }
    fn from(v: V, v6: bool) !Addr {
        if (v.tagged.tag != @intFromBool(v6)) return error.Invalid;
        const p = v.tagged.payload.?.items;
        const port = std.mem.nativeToBig(u16, @intCast(p[0].number));
        var x: Addr = .{};
        if (v6) {
            const y: *linux.sockaddr.in6 = @ptrCast(&x.storage);
            y.* = .{ .port = port, .flowinfo = std.mem.nativeToBig(u32, @intCast(p[1].number)), .addr = undefined, .scope_id = @intCast(p[3].number) };
            for (p[2].items, 0..) |item, i| std.mem.writeInt(u16, y.addr[i * 2 ..][0..2], @intCast(item.number), .big);
            if (std.mem.eql(u8, y.addr[0..12], &(@as([10]u8, @splat(0)) ++ [_]u8{ 255, 255 }))) return error.Invalid;
            x.len = @sizeOf(linux.sockaddr.in6);
        } else {
            const y: *linux.sockaddr.in = @ptrCast(&x.storage);
            y.* = .{ .port = port, .addr = 0 };
            for (p[1].items, 0..) |item, i| std.mem.asBytes(&y.addr)[i] = @intCast(item.number);
            x.len = @sizeOf(linux.sockaddr.in);
        }
        return x;
    }
    fn value(x: *Addr, a: A) !V {
        if (x.storage.family == linux.AF.INET) {
            const y: *linux.sockaddr.in = @ptrCast(&x.storage);
            return V.payload(a, 0, try V.sequence(a, &.{ V.num(std.mem.bigToNative(u16, y.port)), try ip(a, std.mem.asBytes(&y.addr)) }));
        }
        const y: *linux.sockaddr.in6 = @ptrCast(&x.storage);
        return V.payload(a, 1, try V.sequence(a, &.{ V.num(std.mem.bigToNative(u16, y.port)), V.num(std.mem.bigToNative(u32, y.flowinfo)), try ip(a, &y.addr), V.num(y.scope_id) }));
    }
};
pub const Socket = struct {
    fd: i32,
    tcp: bool,
    v6: bool,
    phase: enum { fresh, binding, bound, connecting, connected, starting, listening, failed } = .fresh,
    backlog: u32 = 128,
    permit: u32 = 0,
    buffer: [4096]u8 = undefined,
    pending: usize = 0,
    pub fn close(s: *Socket) void {
        if (native) _ = linux.close(s.fd);
    }
    fn poll(s: *Socket, events: i16) bool {
        var p = linux.pollfd{ .fd = s.fd, .events = events, .revents = 0 };
        return linux.poll(@ptrCast(&p), 1, 0) != 0;
    }
    fn cast(ctx: ?*anyopaque) *Socket {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn readable(ctx: ?*anyopaque) bool {
        return cast(ctx).poll(linux.POLL.IN);
    }
    fn writable(ctx: ?*anyopaque) bool {
        return cast(ctx).poll(linux.POLL.OUT);
    }
    fn ready(ctx: ?*anyopaque) bool {
        return switch (cast(ctx).phase) {
            .connecting => writable(ctx),
            .listening => readable(ctx),
            else => true,
        };
    }
    fn read(ctx: ?*anyopaque, b: []u8) !usize {
        const n = try checked(linux.recvfrom(cast(ctx).fd, b.ptr, b.len, 0, null, null));
        return if (n == 0) error.EndOfStream else n;
    }
    fn flush(ctx: ?*anyopaque) !void {
        const s = cast(ctx);
        while (s.pending > 0) {
            const n = try checked(linux.sendto(s.fd, &s.buffer, s.pending, linux.MSG.NOSIGNAL, null, 0));
            if (n == 0) return error.Closed;
            std.mem.copyForwards(u8, s.buffer[0 .. s.pending - n], s.buffer[n..s.pending]);
            s.pending -= n;
        }
    }
    fn capacity(ctx: ?*anyopaque) !usize {
        flush(ctx) catch |err| if (err == error.WouldBlock) return 0 else return err;
        return if (writable(ctx)) cast(ctx).buffer.len else 0;
    }
    fn write(ctx: ?*anyopaque, b: []const u8) !void {
        const s = cast(ctx);
        if (s.pending != 0 or b.len > s.buffer.len) return error.WritePermitExceeded;
        @memcpy(s.buffer[0..b.len], b);
        s.pending = b.len;
        flush(ctx) catch |err| if (err != error.WouldBlock) return err;
    }
    fn set(s: *Socket, level: i32, key: u32, n: u32) !void {
        _ = try checked(linux.setsockopt(s.fd, level, key, std.mem.asBytes(&n), 4));
    }
    fn get(s: *Socket, level: i32, key: u32) !u32 {
        var n: u32 = 0;
        var len: u32 = 4;
        _ = try checked(linux.getsockopt(s.fd, level, key, std.mem.asBytes(&n), &len));
        return n;
    }
};
fn addSocket(h: *State, s: Socket) !V {
    var sock = s;
    errdefer sock.close();
    if (sock.v6 and sock.phase == .fresh) try sock.set(linux.IPPROTO.IPV6, linux.IPV6.V6ONLY, 1);
    return h.add(.{ .socket = sock }, null);
}
fn streams(h: *State, a: A, parent: *host.Entry, accepted: ?V) !V {
    const s = &parent.data.socket;
    const input = try h.add(.{ .input = .{ .source = .{ .ctx = s, .read_fn = Socket.read, .ready_fn = Socket.readable } } }, parent);
    errdefer State.drop(h, input.handle) catch {};
    const output = try h.add(.{ .output = .{ .sink = .{ .ctx = s, .write_fn = Socket.write, .capacity_fn = Socket.capacity, .flush_fn = Socket.flush } } }, parent);
    errdefer State.drop(h, output.handle) catch {};
    if (accepted) |v| return V.sequence(a, &.{ v, input, output });
    return V.sequence(a, &.{ input, output });
}
fn subscribe(h: *State, e: *host.Entry, ctx: *anyopaque, ready: *const fn (?*anyopaque) bool) !V {
    return h.add(.{ .pollable = .{ .custom = .{ .ctx = ctx, .ready = ready } } }, e);
}
pub fn call(h: *State, a: A, op: Op, args: []const V) !V {
    if (op == .sockets_instance_network_instance_network) return h.add(.network, null);
    if (!native) return V.payload(a, 1, V.num(2));
    const v = operation(h, a, op, args) catch |err| return V.payload(a, 1, V.num(try code(err)));
    return switch (op) {
        .sockets_tcp_method_tcp_socket_is_listening, .sockets_tcp_method_tcp_socket_address_family, .sockets_udp_method_udp_socket_address_family, .sockets_ip_name_lookup_method_resolve_address_stream_subscribe, .sockets_tcp_method_tcp_socket_subscribe, .sockets_udp_method_udp_socket_subscribe, .sockets_udp_method_incoming_datagram_stream_subscribe, .sockets_udp_method_outgoing_datagram_stream_subscribe => v,
        else => if (v == .unit) V.tag(0) else V.payload(a, 0, v),
    };
}
fn operation(h: *State, a: A, op: Op, args: []const V) !V {
    const permissions = h.config.permissions;
    switch (op) {
        .sockets_ip_name_lookup_resolve_addresses => {
            _ = try h.get(args[0].handle);
            if (!permissions.dns) return error.Denied;
            if (args[1].bytes.len > 255) return error.Invalid;
            var count: usize = 0;
            for (h.entries.values()) |e| {
                if (e.data == .lookup) count += 1;
            }
            if (count >= 16) return error.Limit;
            const name = try h.allocator.dupe(u8, args[1].bytes);
            errdefer h.allocator.free(name);
            const l = try h.allocator.create(Lookup);
            errdefer h.allocator.destroy(l);
            l.* = .{ .name = name };
            l.task = h.config.io.concurrent(Lookup.run, .{ l, h.config.io }) catch return error.Limit;
            errdefer l.task.?.cancel(h.config.io);
            return h.add(.{ .lookup = l }, null);
        },
        .sockets_tcp_create_socket_create_tcp_socket, .sockets_udp_create_socket_create_udp_socket => {
            const tcp = op == .sockets_tcp_create_socket_create_tcp_socket;
            const v6 = args[0].number == 1;
            const kind: u32 = if (tcp) linux.SOCK.STREAM else linux.SOCK.DGRAM;
            const fd = try checked(linux.socket(if (v6) linux.AF.INET6 else linux.AF.INET, kind | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0));
            return addSocket(h, .{ .fd = @intCast(fd), .tcp = tcp, .v6 = v6 });
        },
        else => {},
    }
    const e = try h.get(args[0].handle);
    if (e.data == .lookup) {
        const l = e.data.lookup;
        if (op == .sockets_ip_name_lookup_method_resolve_address_stream_subscribe) return subscribe(h, e, l, Lookup.ready);
        if (!Lookup.ready(l)) return error.WouldBlock;
        if (l.failure) |err| {
            l.failure = null;
            return err;
        }
        if (l.index == l.count) return V.tag(0);
        const addr = l.results[l.index].address;
        l.index += 1;
        return V.payload(a, 1, switch (addr) {
            .ip4 => |x| try V.payload(a, 0, try ip(a, &x.bytes)),
            .ip6 => |x| try V.payload(a, 1, try ip(a, &x.bytes)),
        });
    }
    const s = &(e.parent orelse e).data.socket;
    switch (op) {
        .sockets_tcp_method_tcp_socket_address_family, .sockets_udp_method_udp_socket_address_family => return V.num(@intFromBool(s.v6)),
        .sockets_tcp_method_tcp_socket_is_listening => return V.num(@intFromBool(s.phase == .listening)),
        .sockets_tcp_method_tcp_socket_start_bind, .sockets_udp_method_udp_socket_start_bind => {
            _ = try h.get(args[1].handle);
            if (!permissions.listen) return error.Denied;
            if (s.phase != .fresh) return error.InvalidState;
            var addr = try Addr.from(args[2], s.v6);
            _ = try checked(linux.bind(s.fd, addr.ptr(), addr.len));
            s.phase = .binding;
        },
        .sockets_tcp_method_tcp_socket_finish_bind, .sockets_udp_method_udp_socket_finish_bind => {
            if (s.phase != .binding) return error.NotStarted;
            s.phase = .bound;
        },
        .sockets_tcp_method_tcp_socket_start_listen => {
            if (!permissions.listen) return error.Denied;
            if (s.phase != .bound) return error.InvalidState;
            _ = try checked(linux.listen(s.fd, s.backlog));
            s.phase = .starting;
        },
        .sockets_tcp_method_tcp_socket_finish_listen => {
            if (s.phase != .starting) return error.NotStarted;
            s.phase = .listening;
        },
        .sockets_tcp_method_tcp_socket_set_listen_backlog_size => {
            if (args[1].number == 0) return error.Invalid;
            s.backlog = @intCast(@min(args[1].number, 65535));
            if (s.phase == .listening) _ = try checked(linux.listen(s.fd, s.backlog));
        },
        .sockets_tcp_method_tcp_socket_start_connect => {
            _ = try h.get(args[1].handle);
            if (!permissions.connect) return error.Denied;
            if (s.phase != .bound and s.phase != .fresh) return error.InvalidState;
            var addr = try Addr.from(args[2], s.v6);
            _ = checked(linux.connect(s.fd, addr.ptr(), addr.len)) catch |err| if (err != error.WouldBlock) return err;
            s.phase = .connecting;
        },
        .sockets_tcp_method_tcp_socket_finish_connect => {
            if (s.phase != .connecting) return error.NotStarted;
            if (!Socket.writable(s)) return error.WouldBlock;
            const errno = try s.get(linux.SOL.SOCKET, linux.SO.ERROR);
            if (errno != 0) {
                s.phase = .failed;
                _ = try checked(0 -% @as(usize, errno));
                return error.NetworkError;
            }
            s.phase = .connected;
            return streams(h, a, e, null);
        },
        .sockets_tcp_method_tcp_socket_accept => {
            if (s.phase != .listening) return error.InvalidState;
            const fd = try checked(linux.accept4(s.fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC));
            const accepted = try addSocket(h, .{ .fd = @intCast(fd), .tcp = true, .v6 = s.v6, .phase = .connected });
            errdefer State.drop(h, accepted.handle) catch {};
            return streams(h, a, try h.get(accepted.handle), accepted);
        },
        .sockets_tcp_method_tcp_socket_shutdown => {
            if (s.phase != .connected) return error.InvalidState;
            _ = try checked(linux.shutdown(s.fd, @intCast(args[1].number)));
        },
        .sockets_tcp_method_tcp_socket_local_address, .sockets_udp_method_udp_socket_local_address, .sockets_tcp_method_tcp_socket_remote_address, .sockets_udp_method_udp_socket_remote_address => {
            const local = op == .sockets_tcp_method_tcp_socket_local_address or op == .sockets_udp_method_udp_socket_local_address;
            if (s.phase == .fresh or s.phase == .binding or (!local and s.phase != .connected)) return error.InvalidState;
            var addr: Addr = .{};
            _ = try checked(if (local) linux.getsockname(s.fd, addr.ptr(), &addr.len) else linux.getpeername(s.fd, addr.ptr(), &addr.len));
            return addr.value(a);
        },
        .sockets_tcp_method_tcp_socket_subscribe, .sockets_udp_method_udp_socket_subscribe => return subscribe(h, e, s, Socket.ready),
        .sockets_udp_method_incoming_datagram_stream_subscribe => return subscribe(h, e, s, Socket.readable),
        .sockets_udp_method_outgoing_datagram_stream_subscribe => return subscribe(h, e, s, Socket.writable),
        .sockets_udp_method_udp_socket_stream => {
            if (s.phase != .bound and s.phase != .connected) return error.InvalidState;
            for (h.entries.values()) |child| if (child.parent == e and child.data != .pollable) return error.Conflict;
            if (args[1].tagged.payload) |remote| {
                if (!permissions.connect) return error.Denied;
                var addr = try Addr.from(remote.*, s.v6);
                _ = try checked(linux.connect(s.fd, addr.ptr(), addr.len));
                s.phase = .connected;
            } else if (s.phase == .connected) {
                var addr = std.mem.zeroes(linux.sockaddr);
                _ = try checked(linux.connect(s.fd, &addr, @sizeOf(linux.sockaddr)));
                s.phase = .bound;
            }
            s.permit = 0;
            const input = try h.add(.incoming_datagrams, e);
            errdefer State.drop(h, input.handle) catch {};
            const output = try h.add(.outgoing_datagrams, e);
            errdefer State.drop(h, output.handle) catch {};
            return V.sequence(a, &.{ input, output });
        },
        .sockets_udp_method_incoming_datagram_stream_receive => {
            const list = try a.alloc(V, @intCast(@min(args[1].number, 16)));
            var count: usize = 0;
            for (list) |*item| {
                var addr: Addr = .{};
                const b = try a.alloc(u8, 65536);
                const n = checked(linux.recvfrom(s.fd, b.ptr, b.len, 0, addr.ptr(), &addr.len)) catch |err| if (count > 0 or err == error.WouldBlock) break else return err;
                item.* = try V.sequence(a, &.{ V.string(b[0..n]), try addr.value(a) });
                count += 1;
            }
            return .{ .items = list[0..count] };
        },
        .sockets_udp_method_outgoing_datagram_stream_check_send => {
            if (!permissions.connect) return error.Denied;
            s.permit = if (Socket.writable(s)) 16 else 0;
            return V.num(s.permit);
        },
        .sockets_udp_method_outgoing_datagram_stream_send => {
            if (!permissions.connect) return error.Denied;
            if (args[1].items.len > s.permit) return error.WritePermitExceeded;
            s.permit = 0;
            for (args[1].items, 0..) |msg, i| {
                const b = msg.items[0].bytes;
                var addr: Addr = .{};
                const dst = msg.items[1].tagged.payload;
                if (dst) |value| {
                    addr = try Addr.from(value.*, s.v6);
                    if (s.phase == .connected) {
                        var peer: Addr = .{};
                        _ = try checked(linux.getpeername(s.fd, peer.ptr(), &peer.len));
                        if (!std.mem.eql(u8, std.mem.asBytes(&addr.storage)[0..addr.len], std.mem.asBytes(&peer.storage)[0..peer.len])) return error.Invalid;
                    }
                } else if (s.phase != .connected) return error.Invalid;
                _ = checked(linux.sendto(s.fd, b.ptr, b.len, linux.MSG.NOSIGNAL, if (dst != null) addr.ptr() else null, if (dst != null) addr.len else 0)) catch |err| if (i > 0 or err == error.WouldBlock) return V.num(i) else return err;
            }
            return V.num(args[1].items.len);
        },
        else => return option(s, op, args),
    }
    return .unit;
}
fn option(s: *Socket, op: Op, args: []const V) !V {
    const opt: struct { i32, u32, u64 } = switch (op) {
        .sockets_tcp_method_tcp_socket_keep_alive_enabled, .sockets_tcp_method_tcp_socket_set_keep_alive_enabled => .{ linux.SOL.SOCKET, linux.SO.KEEPALIVE, 1 },
        .sockets_tcp_method_tcp_socket_keep_alive_count, .sockets_tcp_method_tcp_socket_set_keep_alive_count => .{ linux.IPPROTO.TCP, linux.TCP.KEEPCNT, 1 },
        .sockets_tcp_method_tcp_socket_keep_alive_idle_time, .sockets_tcp_method_tcp_socket_set_keep_alive_idle_time => .{ linux.IPPROTO.TCP, linux.TCP.KEEPIDLE, std.time.ns_per_s },
        .sockets_tcp_method_tcp_socket_keep_alive_interval, .sockets_tcp_method_tcp_socket_set_keep_alive_interval => .{ linux.IPPROTO.TCP, linux.TCP.KEEPINTVL, std.time.ns_per_s },
        .sockets_tcp_method_tcp_socket_hop_limit, .sockets_tcp_method_tcp_socket_set_hop_limit, .sockets_udp_method_udp_socket_unicast_hop_limit, .sockets_udp_method_udp_socket_set_unicast_hop_limit => if (s.v6) .{ linux.IPPROTO.IPV6, linux.IPV6.UNICAST_HOPS, 1 } else .{ linux.IPPROTO.IP, linux.IP.TTL, 1 },
        .sockets_tcp_method_tcp_socket_receive_buffer_size, .sockets_tcp_method_tcp_socket_set_receive_buffer_size, .sockets_udp_method_udp_socket_receive_buffer_size, .sockets_udp_method_udp_socket_set_receive_buffer_size => .{ linux.SOL.SOCKET, linux.SO.RCVBUF, 1 },
        .sockets_tcp_method_tcp_socket_send_buffer_size, .sockets_tcp_method_tcp_socket_set_send_buffer_size, .sockets_udp_method_udp_socket_send_buffer_size, .sockets_udp_method_udp_socket_set_send_buffer_size => .{ linux.SOL.SOCKET, linux.SO.SNDBUF, 1 },
        else => unreachable,
    };
    if (args.len == 1) return V.num(@as(u64, try s.get(opt[0], opt[1])) * opt[2]);
    const n = args[1].number;
    if (n == 0 and op != .sockets_tcp_method_tcp_socket_set_keep_alive_enabled) return error.Invalid;
    try s.set(opt[0], opt[1], @intCast(@min(std.math.maxInt(i32), (n +| (opt[2] - 1)) / opt[2])));
    return .unit;
}
