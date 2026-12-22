const std = @import("std");
const p2 = @import("wasi").preview2;
const wasmz = @import("wasmz");
const Io = std.Io;
const Header = std.http.Header;

const Exchange = struct {
    req: *std.http.Server.Request,
    reader: *Io.Reader,
    writer: ?std.http.BodyWriter = null,
    finished: bool = false,
    fn cast(ctx: ?*anyopaque) *Exchange {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn read(ctx: ?*anyopaque, b: []u8) !usize {
        var slices = [_][]u8{b};
        return cast(ctx).reader.readVec(&slices);
    }
    fn trailers(ctx: ?*anyopaque, a: std.mem.Allocator) ![]const Header {
        const bytes = cast(ctx).req.server.reader.trailers;
        if (bytes.len == 0) return &.{};
        var it = std.http.HeaderIterator{ .bytes = bytes, .index = 0, .is_trailer = true };
        var result: std.ArrayList(Header) = .empty;
        while (it.next()) |h| try result.append(a, h);
        return result.items;
    }
    fn start(ctx: ?*anyopaque, status: u16, headers: []const Header) !void {
        const x = cast(ctx);
        if (status < 200 or x.writer != null) return error.InvalidStatus;
        var filtered: [1024]Header = undefined;
        var n: usize = 0;
        for (headers) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, "content-length")) continue;
            if (n == filtered.len) return error.TooManyHeaders;
            filtered[n] = h;
            n += 1;
        }
        x.writer = try x.req.respondStreaming(&.{}, .{ .respond_options = .{ .status = @fromBackingInt(@intCast(status)), .extra_headers = filtered[0..n], .keep_alive = false } });
        try x.writer.?.flush();
    }
    fn write(ctx: ?*anyopaque, b: []const u8) !void {
        try cast(ctx).writer.?.writer.writeAll(b);
    }
    fn flush(ctx: ?*anyopaque) !void {
        try cast(ctx).writer.?.flush();
    }
    fn finish(ctx: ?*anyopaque, headers: []const Header) !void {
        const x = cast(ctx);
        if (x.finished) return error.Closed;
        try x.writer.?.endChunked(.{ .trailers = headers });
        x.finished = true;
    }
};
fn connection(cfg: anytype, c: anytype, stream: Io.net.Stream) !void {
    const io = cfg.io;
    defer stream.close(io);
    var read_buf: [32768]u8 = undefined;
    var write_buf: [8192]u8 = undefined;
    var reader = stream.reader(io, &read_buf);
    var writer = stream.writer(io, &write_buf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    var req = try server.receiveHead();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try a.dupe(u8, req.head.target);
    var headers: std.ArrayList(Header) = .empty;
    var authority: ?[]const u8 = null;
    var it = req.iterateHeaders();
    while (it.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "host")) authority = try a.dupe(u8, h.value) else if (!std.ascii.eqlIgnoreCase(h.name, "connection") and !std.ascii.eqlIgnoreCase(h.name, "transfer-encoding"))
            try headers.append(a, .{ .name = try a.dupe(u8, h.name), .value = try a.dupe(u8, h.value) });
    }
    var buf: [8192]u8 = undefined;
    const body = if (req.head.content_length == null and req.head.transfer_encoding == .none) Io.Reader.ending else try req.readerExpectContinue(&buf);
    var x = Exchange{ .req = &req, .reader = body };
    try cfg.handle(a, c, .{ .method = @tagName(req.head.method), .path = path, .authority = authority, .headers = headers.items, .read_trailers = Exchange.trailers, .input = .{ .ctx = &x, .read_fn = Exchange.read } }, .{ .ctx = &x, .start = Exchange.start, .output = .{ .ctx = &x, .write_fn = Exchange.write, .flush_fn = Exchange.flush }, .finish = Exchange.finish });
    if (!x.finished) return error.UnfinishedResponse;
}
fn Worker(comptime T: type, comptime C: type) type {
    return struct {
        fn worker(cfg: T, c: C, stream: Io.net.Stream, permits: *Io.Semaphore) Io.Cancelable!void {
            defer permits.post(cfg.io);
            connection(cfg, c, stream) catch |err| {
                if (err == error.Canceled) return error.Canceled;
                if (err != error.HttpConnectionClosing) std.debug.print("HTTP request failed: {s}\n", .{@errorName(err)});
            };
        }
    };
}
const Native = struct {
    io: Io,
    host: *p2.Host,
    pub fn handle(self: Native, _: std.mem.Allocator, c: wasmz.Component, req: p2.http.Request, res: p2.http.Response) !void {
        const cfg = self.host;
        const io = self.io;
        var linker: wasmz.ComponentLinker = .{};
        cfg.addToLinker(&linker);
        var diag: wasmz.component.linker.Diagnostic = .{};
        const inst = try wasmz.ComponentInstance.init(cfg.env_args.allocator, io, c, linker, &diag);
        defer inst.deinit();
        try p2.handleHttp(inst, req, res);
    }
};

pub fn serve(cfg: *p2.Host, c: wasmz.Component, address: []const u8) !u8 {
    if (@import("builtin").os.tag == .wasi) return error.UnsupportedPlatform;
    _ = try p2.findExport(c, .http_incoming_handler_handle);
    cfg.setStdin(.{});
    return listen(Native{ .io = cfg.io, .host = cfg }, c, address);
}
pub fn listen(cfg: anytype, c: anytype, address: []const u8) !u8 {
    const addr = try Io.net.IpAddress.parseLiteral(address);
    var listener = try addr.listen(cfg.io, .{ .reuse_address = true });
    defer listener.deinit(cfg.io);
    std.debug.print("Listening on {s}\n", .{address});
    // Eager compilation in runtime.zig makes shared core code immutable.
    var permits: Io.Semaphore = .{ .permits = 16 };
    var group: Io.Group = .init;
    defer group.cancel(cfg.io);
    while (true) {
        try permits.wait(cfg.io);
        const stream = try listener.accept(cfg.io);
        group.concurrent(cfg.io, Worker(@TypeOf(cfg), @TypeOf(c)).worker, .{ cfg, c, stream, &permits }) catch |err| {
            stream.close(cfg.io);
            return err;
        };
    }
}
