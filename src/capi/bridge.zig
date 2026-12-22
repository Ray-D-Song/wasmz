// The only shared representations are C records. All pointers are borrowed
// until the synchronous callback returns. Each side owns its own arena.
const std = @import("std");
const component = @import("wasmz").component;
const V = component.Value;
const A = std.mem.Allocator;
pub const ErrorHandle = opaque {};
pub const Error = ?*ErrorHandle;
pub const Bytes = extern struct {
    ptr: ?[*]const u8 = null,
    len: usize = 0,
    pub fn of(s: []const u8) Bytes {
        return .{ .ptr = s.ptr, .len = s.len };
    }
    pub fn slice(b: Bytes) []const u8 {
        return if (b.ptr) |p| p[0..b.len] else "";
    }
};

pub const Value = extern struct {
    kind: u32 = 0,
    tag: u32 = 0,
    number: u64 = 0,
    bytes: Bytes = .{},
    items: ?[*]const Value = null,
    count: usize = 0,

    pub fn from(a: A, v: V) anyerror!Value {
        return switch (v) {
            .unit => .{},
            .number => |n| .{ .kind = 1, .number = n },
            .bytes => |s| .{ .kind = 2, .bytes = .of(s) },
            .items => |list| .{ .kind = 3, .items = (try pack(a, list)).ptr, .count = list.len },
            .tagged => |t| if (t.payload) |p| .{ .kind = 4, .tag = t.tag, .items = (try pack(a, @as([*]const V, @ptrCast(p))[0..1])).ptr, .count = 1 } else .{ .kind = 4, .tag = t.tag },
            .handle => |h| .{ .kind = 5, .bytes = .of(h.name), .tag = h.rep, .number = @intFromBool(h.borrowed) },
        };
    }
    pub fn pack(a: A, list: []const V) ![]Value {
        const out = try a.alloc(Value, list.len);
        for (list, out) |v, *c| c.* = try from(a, v);
        return out;
    }
    pub fn unpack(a: A, ptr: ?[*]const Value, len: usize, depth: usize) anyerror![]const V {
        if (len == 0) return &.{};
        if (ptr == null or len > 1_000_000 or depth > 128) return error.InvalidValue;
        const out = try a.alloc(V, len);
        for (ptr.?[0..len], out) |v, *dst| {
            if (v.bytes.len != 0 and v.bytes.ptr == null) return error.InvalidValue;
            dst.* = switch (v.kind) {
                0 => .unit,
                1 => V.num(v.number),
                2 => V.string(try a.dupe(u8, v.bytes.slice())),
                3 => .{ .items = try unpack(a, v.items, v.count, depth + 1) },
                4 => switch (v.count) {
                    0 => V.tag(v.tag),
                    1 => .{ .tagged = .{ .tag = v.tag, .payload = &(try unpack(a, v.items, 1, depth + 1))[0] } },
                    else => return error.InvalidValue,
                },
                5 => .{ .handle = .{ .name = try a.dupe(u8, v.bytes.slice()), .rep = v.tag, .borrowed = v.number != 0 } },
                else => return error.InvalidValue,
            };
        }
        return out;
    }
};

pub const Sink = *const fn (?*anyopaque, *const Value) callconv(.c) c_int;
pub const Capture = struct {
    a: A,
    value: ?V = null,
    pub fn receive(raw: ?*anyopaque, v: *const Value) callconv(.c) c_int {
        const self: *Capture = @ptrCast(@alignCast(raw.?));
        if (self.value != null) return -1;
        self.value = (Value.unpack(self.a, @ptrCast(v), 1, 0) catch return -1)[0];
        return 0;
    }
};

pub const version = 1;
pub const Provider = extern struct {
    abi_version: u32 = version,
    struct_size: u32 = @sizeOf(Provider),
    context: ?*anyopaque,
    check: ?*const fn (*anyopaque, Bytes, Bytes, Bytes, *u32) callconv(.c) c_int,
    create: ?*const fn (*anyopaque) callconv(.c) ?*anyopaque,
    destroy: ?*const fn (*anyopaque) callconv(.c) void,
    call: ?*const fn (*anyopaque, u32, [*]const Value, usize, Sink, ?*anyopaque) callconv(.c) c_int,
    drop: ?*const fn (*anyopaque, Bytes, u32, bool) callconv(.c) c_int,
};

// Length-prefixed structural signatures, compared once at link time.
// Resource names include the defining interface. Keep null distinct from unit.
const Signature = struct {
    a: A,
    bytes: std.ArrayList(u8) = .empty,
    budget: usize = 65536,
    fn string(self: *Signature, s: []const u8) !void {
        var len: [4]u8 = undefined;
        std.mem.writeInt(u32, &len, @intCast(s.len), .little);
        try self.bytes.appendSlice(self.a, &len);
        try self.bytes.appendSlice(self.a, s);
    }
    fn fields(self: *Signature, list: []const component.types.Field) anyerror!void {
        for (list) |f| {
            try self.bytes.append(self.a, 1);
            try self.string(f.name);
            try self.ty(f.ty);
        }
        try self.bytes.append(self.a, 0);
    }
    fn ty(self: *Signature, t: ?*const component.types.Type) anyerror!void {
        if (self.budget == 0) return error.TypeLimit;
        self.budget -= 1;
        const item = t orelse return self.string("");
        try self.string(@tagName(item.*));
        switch (item.*) {
            .scalar => |v| try self.string(@tagName(v)),
            .list, .option => |v| try self.ty(v),
            .resource, .own, .borrow => |v| try self.string(v),
            inline else => |list| try self.fields(list),
        }
    }
};
pub fn signature(a: A, binding: component.linker.Binding) ![]const u8 {
    var s = Signature{ .a = a };
    try s.string(@tagName(binding));
    switch (binding) {
        .interface => {},
        .data => |ty| try s.ty(ty),
        .func => |f| {
            try s.fields(f.signature.params);
            try s.ty(f.signature.result);
        },
    }
    return s.bytes.items;
}

const alloc = std.heap.c_allocator;
pub const Read = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) isize;
pub const Write = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
pub const Trailers = *const fn (?*anyopaque, *?[*]const Field) callconv(.c) isize;
pub const Field = extern struct { name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize };
pub const Exchange = extern struct {
    ctx: ?*anyopaque,
    method: [*:0]const u8,
    path: [*:0]const u8,
    authority: ?[*:0]const u8,
    https: c_int,
    headers: ?[*]const Field,
    count: usize,
    read: ?Read,
    head: *const fn (?*anyopaque, u16, [*]const Field, usize) callconv(.c) c_int,
    write: Write,
    finish: *const fn (?*anyopaque, [*]const Field, usize) callconv(.c) c_int,
    pub fn cast(ctx: ?*anyopaque) *Exchange {
        return @ptrCast(@alignCast(ctx.?));
    }
    pub fn input(ctx: ?*anyopaque, b: []u8) !usize {
        const x = cast(ctx);
        const n = if (x.read) |f| f(x.ctx, b.ptr, b.len) else 0;
        if (n == 0) return error.EndOfStream;
        if (n < 0 or n > b.len) return error.ReadFailed;
        return @intCast(n);
    }
    pub fn output(ctx: ?*anyopaque, b: []const u8) !void {
        const x = cast(ctx);
        if (x.write(x.ctx, b.ptr, b.len) != 0) return error.WriteFailed;
    }
    pub fn fields(headers: []const std.http.Header) ![]Field {
        const list = try alloc.alloc(Field, headers.len);
        for (list, headers) |*dst, h| dst.* = .{ .name = h.name.ptr, .name_len = h.name.len, .value = h.value.ptr, .value_len = h.value.len };
        return list;
    }
    pub fn start(ctx: ?*anyopaque, status: u16, headers: []const std.http.Header) !void {
        const x = cast(ctx);
        const list = try fields(headers);
        defer alloc.free(list);
        if (x.head(x.ctx, status, list.ptr, list.len) != 0) return error.WriteFailed;
    }
    pub fn end(ctx: ?*anyopaque, headers: []const std.http.Header) !void {
        const x = cast(ctx);
        const list = try fields(headers);
        defer alloc.free(list);
        if (x.finish(x.ctx, list.ptr, list.len) != 0) return error.WriteFailed;
    }
};

pub const Extended = struct {
    exchange: *Exchange,
    read: Trailers,
    pub fn trailers(raw: ?*anyopaque, a: A) ![]const std.http.Header {
        const self: *Extended = @ptrCast(@alignCast(raw.?));
        var ptr: ?[*]const Field = null;
        const n = self.read(self.exchange.ctx, &ptr);
        if (n == 0) return &.{};
        if (n < 0 or n > 1024 or ptr == null) return error.InvalidTrailers;
        const rows = try a.alloc(std.http.Header, @intCast(n));
        for (rows, ptr.?[0..rows.len]) |*h, f| h.* = .{ .name = f.name[0..f.name_len], .value = f.value[0..f.value_len] };
        return rows;
    }
    pub fn input(raw: ?*anyopaque, b: []u8) !usize {
        const self: *Extended = @ptrCast(@alignCast(raw.?));
        return Exchange.input(self.exchange, b);
    }
};
