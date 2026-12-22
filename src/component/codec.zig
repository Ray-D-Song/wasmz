const std = @import("std");
const core = @import("core");
const abi = @import("canonical.zig");
const types = @import("types.zig");
const resources = @import("resources.zig");
const plan = @import("plan.zig");
const T = types.Type;
const Raw = core.RawVal;
const Allocator = std.mem.Allocator;

pub const Value = union(enum) {
    unit,
    number: u64,
    bytes: []const u8,
    items: []const Value,
    tagged: struct { tag: u32, payload: ?*const Value = null },
    handle: resources.Handle,

    pub fn num(n: u64) Value {
        return .{ .number = n };
    }

    pub fn string(s: []const u8) Value {
        return .{ .bytes = s };
    }

    pub fn tag(index: u32) Value {
        return .{ .tagged = .{ .tag = index } };
    }

    pub fn payload(a: Allocator, index: u32, value: Value) !Value {
        const p = try a.create(Value);
        p.* = value;
        return .{ .tagged = .{ .tag = index, .payload = p } };
    }

    pub fn sequence(a: Allocator, values: []const Value) !Value {
        return .{ .items = try a.dupe(Value, values) };
    }
};

pub const Cursor = union(enum) {
    flat: []Raw,
    ptr: u32,

    fn at(self: Cursor, offset: u32) Cursor {
        return switch (self) {
            .flat => |slots| .{ .flat = slots[offset..] },
            .ptr => |ptr| .{ .ptr = ptr + offset },
        };
    }
};

const Pair = struct { ptr: u32, len: u32 };
const utf16_tag: u32 = 1 << 31;

pub const Codec = struct {
    arena: Allocator,
    memory: ?*core.Memory = null,
    encoding: @FieldType(plan.Options, "encoding") = .utf8,
    context: ?*anyopaque = null,
    allocate: ?*const fn (?*anyopaque, u32, u32) anyerror!u32 = null,
    scope: ?*resources.Scope = null,
    owner: usize = 0,
    component: ?*const plan.Plan = null,
    remaining: usize = 64 * 1024 * 1024,

    fn spend(self: *Codec, amount: usize) !void {
        if (amount > self.remaining) return error.ComponentLimitExceeded;
        self.remaining -= amount;
    }

    fn values(self: *Codec, n: usize) ![]Value {
        try self.spend(try std.math.mul(usize, @sizeOf(Value), n));
        return self.arena.alloc(Value, n);
    }

    fn view(self: *Codec, ptr: u32, len: u32, alignment: u32) ![]u8 {
        const mem = (self.memory orelse return error.MissingMemory).bytes();
        if (ptr % alignment != 0) return error.UnalignedPointer;
        if (ptr > mem.len or len > mem.len - ptr) return error.MemoryOutOfBounds;
        return mem[ptr..][0..len];
    }

    pub fn alloc(self: *Codec, alignment: u32, len: u32) !u32 {
        if (len == 0) return alignment;
        try self.spend(len);
        const ptr = try (self.allocate orelse return error.MissingRealloc)(self.context, alignment, len);
        _ = try self.view(ptr, len, alignment);
        return ptr;
    }

    fn read(self: *Codec, c: Cursor, size: u32) !u64 {
        const raw = switch (c) {
            .flat => |slots| slots[0].low64,
            .ptr => |ptr| blk: {
                const data = try self.view(ptr, size, size);
                var buf: [8]u8 = @splat(0);
                @memcpy(buf[0..size], data);
                break :blk std.mem.readInt(u64, &buf, .little);
            },
        };
        return raw & (@as(u64, std.math.maxInt(u64)) >> @intCast((8 - size) * 8));
    }

    fn write(self: *Codec, c: Cursor, size: u32, n: u64) !void {
        switch (c) {
            .flat => |slots| slots[0] = Raw.fromBits64(n),
            .ptr => |ptr| {
                const data = try self.view(ptr, size, size);
                var buf: [8]u8 = undefined;
                std.mem.writeInt(u64, &buf, n, .little);
                @memcpy(data, buf[0..size]);
            },
        }
    }

    fn readPair(self: *Codec, c: Cursor) !Pair {
        return .{ .ptr = @truncate(try self.read(c, 4)), .len = @truncate(try self.read(c.at(if (c == .flat) 1 else 4), 4)) };
    }

    fn writePair(self: *Codec, c: Cursor, pair: Pair) !void {
        try self.write(c, 4, pair.ptr);
        try self.write(c.at(if (c == .flat) 1 else 4), 4, pair.len);
    }

    fn decode(self: *Codec, pair: Pair) ![]const u8 {
        const compact = self.encoding == .latin1_utf16;
        const wide = self.encoding == .utf16 or (compact and pair.len & utf16_tag != 0);
        const units = if (compact) pair.len & ~utf16_tag else pair.len;
        const len = try std.math.mul(u32, units, if (wide) 2 else 1);
        if (len >= utf16_tag) return error.StringTooLong;
        const data = try self.view(pair.ptr, len, if (self.encoding == .utf8) 1 else 2);
        try self.spend(try std.math.mul(usize, len, if (self.encoding == .utf8) 1 else 2));
        if (wide) {
            const aligned = try self.arena.alloc(u16, units);
            @memcpy(std.mem.sliceAsBytes(aligned), data);
            return std.unicode.utf16LeToUtf8Alloc(self.arena, aligned);
        }
        if (compact) {
            const buf = try self.arena.alloc(u8, 2 * data.len);
            var used: usize = 0;
            for (data) |ch| used += try std.unicode.utf8Encode(ch, buf[used..]);
            return buf[0..used];
        }
        if (!std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8;
        return self.arena.dupe(u8, data);
    }

    fn encode(self: *Codec, text: []const u8) !Pair {
        if (text.len >= utf16_tag) return error.StringTooLong;
        const utf8 = try std.unicode.Utf8View.init(text);
        const compact = self.encoding == .latin1_utf16;
        var data = text;
        var len: u32 = @intCast(text.len);
        if (self.encoding != .utf8) {
            var latin = compact;
            if (compact) {
                var it = utf8.iterator();
                while (it.nextCodepoint()) |ch| if (ch > 255) {
                    latin = false;
                    break;
                };
            }
            if (latin) {
                const bytes = try self.arena.alloc(u8, text.len);
                var it = utf8.iterator();
                len = 0;
                while (it.nextCodepoint()) |ch| : (len += 1) bytes[len] = @intCast(ch);
                data = bytes[0..len];
            } else {
                const units = try std.unicode.utf8ToUtf16LeAlloc(self.arena, text);
                data = std.mem.sliceAsBytes(units);
                if (data.len >= utf16_tag) return error.StringTooLong;
                len = @intCast(units.len);
                if (compact) len |= utf16_tag;
            }
        }
        const ptr = try self.alloc(if (self.encoding == .utf8) 1 else 2, @intCast(data.len));
        @memcpy(try self.view(ptr, @intCast(data.len), 1), data);
        return .{ .ptr = ptr, .len = len };
    }

    fn check(self: *Codec, c: Cursor, l: abi.Layout) !void {
        switch (c) {
            .flat => |slots| if (l.count > slots.len or l.count > 16) return error.InvalidFlatArity,
            .ptr => |ptr| _ = try self.view(ptr, l.size, l.alignment),
        }
    }

    fn scalar(s: @FieldType(T, "scalar"), n: u64) !u64 {
        return switch (s) {
            .boolean => @intFromBool(n != 0),
            .u8 => n & 0xff,
            .u16 => n & 0xffff,
            .s8 => @as(u32, @bitCast(@as(i32, Raw.fromBits64(n).readAs(i8)))),
            .s16 => @as(u32, @bitCast(@as(i32, Raw.fromBits64(n).readAs(i16)))),
            .u32, .s32 => n & 0xffffffff,
            .char => if (n <= 0x10ffff and std.unicode.utf8ValidCodepoint(@intCast(n))) n else error.InvalidCodepoint,
            .f32 => if (std.math.isNan(Raw.fromBits64(n).readAs(f32))) 0x7fc00000 else n & 0xffffffff,
            .f64 => if (std.math.isNan(Raw.fromBits64(n).readAs(f64))) 0x7ff8000000000000 else n,
            .u64, .s64 => n,
            .string => unreachable,
        };
    }

    fn caseType(ty: *const T, index: u32) !?*const T {
        return switch (ty.*) {
            .option => |item| switch (index) {
                0 => null,
                1 => item,
                else => error.InvalidDiscriminant,
            },
            .variant, .result => |cases| if (index < cases.len) cases[index].ty else error.InvalidDiscriminant,
            else => unreachable,
        };
    }

    fn visit(self: *Codec, comptime load: bool, ty: *const T, c: Cursor, v: Value) anyerror!Value {
        const l = try abi.layout(ty);
        try self.check(c, l);
        switch (ty.*) {
            .scalar => |s| {
                if (s == .string) {
                    if (load) return Value.string(try self.decode(try self.readPair(c)));
                    if (v != .bytes) return error.ValueTypeMismatch;
                    try self.writePair(c, try self.encode(v.bytes));
                } else {
                    if (load) return Value.num(try scalar(s, try self.read(c, l.size)));
                    if (v != .number) return error.ValueTypeMismatch;
                    try self.write(c, l.size, try scalar(s, v.number));
                }
            },
            .enumeration => |cases| {
                if (!load and v != .number) return error.ValueTypeMismatch;
                const n = if (load) try self.read(c, if (c == .flat) 4 else l.size) else v.number;
                if (n >= cases.len) return error.InvalidDiscriminant;
                if (load) return Value.num(n);
                try self.write(c, l.size, n);
            },
            .flags => |names| {
                const count = (names.len + 31) / 32;
                const out: []Value = if (load and count > 1) try self.values(count) else &.{};
                if (!load and count > 1 and (v != .items or v.items.len != count)) return error.ValueTypeMismatch;
                for (0..count) |i| {
                    const at = c.at(@intCast(if (c == .flat) i else i * 4));
                    const mask: u32 = @as(u32, std.math.maxInt(u32)) >> @intCast(32 - @min(32, names.len - i * 32));
                    const size = @min(l.size, 4);
                    if (load) {
                        const item = Value.num(try self.read(at, size) & mask);
                        if (count == 1) return item;
                        out[i] = item;
                    } else {
                        const item = if (count == 1) v else v.items[i];
                        if (item != .number) return error.ValueTypeMismatch;
                        try self.write(at, size, item.number & mask);
                    }
                }
                if (load) return .{ .items = out };
            },
            .record, .tuple => |fields| {
                if (!load and (v != .items or fields.len != v.items.len)) return error.ValueTypeMismatch;
                const out = if (load) try self.values(fields.len) else undefined;
                var offset: u32 = 0;
                for (fields, 0..) |field, i| {
                    const child = try abi.layout(field.ty.?);
                    if (c == .ptr) offset = try abi.alignTo(offset, child.alignment);
                    const value = try self.visit(load, field.ty.?, c.at(offset), if (load) .unit else v.items[i]);
                    if (load) out[i] = value;
                    offset += if (c == .flat) @as(u32, @intCast(child.count)) else child.size;
                }
                if (load) return .{ .items = out };
            },
            .variant, .option, .result => {
                if (!load and v != .tagged) return error.ValueTypeMismatch;
                const size = if (ty.* == .variant) abi.discriminantSize(ty.variant.len) else @as(u32, 1);
                const index: u32 = if (load) @truncate(try self.read(c, if (c == .flat) 4 else size)) else v.tagged.tag;
                const child = try caseType(ty, index);
                if (!load) {
                    if ((child == null) != (v.tagged.payload == null)) return error.ValueTypeMismatch;
                    if (c == .flat) @memset(c.flat[0..l.count], Raw.fromBits64(0));
                    try self.write(c, size, index);
                }
                if (child) |item| {
                    const at = c.at(if (c == .flat) 1 else try abi.alignTo(size, l.alignment));
                    const p = try self.visit(load, item, at, if (load) .unit else v.tagged.payload.?.*);
                    if (load) return Value.payload(self.arena, index, p);
                }
                if (load) return Value.tag(index);
            },
            .list => |item| {
                const bytes = item.* == .scalar and item.scalar == .u8;
                const child = try abi.layout(item);
                const pair = if (load) try self.readPair(c) else blk: {
                    if (if (bytes) v != .bytes else v != .items) return error.ValueTypeMismatch;
                    const n = std.math.cast(u32, if (bytes) v.bytes.len else v.items.len) orelse return error.Overflow;
                    break :blk Pair{ .ptr = try self.alloc(child.alignment, try std.math.mul(u32, n, child.size)), .len = n };
                };
                const data = try self.view(pair.ptr, try std.math.mul(u32, pair.len, child.size), child.alignment);
                if (bytes) {
                    if (load) {
                        try self.spend(pair.len);
                        return Value.string(try self.arena.dupe(u8, data));
                    }
                    @memcpy(data, v.bytes);
                } else {
                    const out = if (load) try self.values(pair.len) else undefined;
                    for (0..pair.len) |i| {
                        const value = try self.visit(load, item, .{ .ptr = pair.ptr + @as(u32, @intCast(i)) * child.size }, if (load) .unit else v.items[i]);
                        if (load) out[i] = value;
                    }
                    if (load) return .{ .items = out };
                }
                try self.writePair(c, pair);
            },
            .own, .borrow => |name| {
                const scope = self.scope orelse return error.MissingResourceTable;
                const borrow = ty.* == .borrow;
                if (load) return .{ .handle = try scope.lift(self.owner, name, @truncate(try self.read(c, 4)), borrow) };
                if (v != .handle) return error.ValueTypeMismatch;
                const local = if (self.component) |p| if (p.resources.get(name)) |r| r.owner == self.owner else false else false;
                try self.write(c, 4, try scope.lower(self.owner, name, v.handle, borrow, local));
            },
            .resource => return error.InvalidValueType,
        }
        return .unit;
    }

    pub fn lift(self: *Codec, ty: *const T, c: Cursor) !Value {
        return self.visit(true, ty, c, .unit);
    }

    pub fn lower(self: *Codec, ty: *const T, c: Cursor, v: Value) !void {
        _ = try self.visit(false, ty, c, v);
    }
};
