const std = @import("std");
const Type = @import("types.zig").Type;
const Allocator = std.mem.Allocator;

pub const Format = enum { core, component };

pub fn detect(bytes: []const u8) !Format {
    if (bytes.len < 8) return error.TruncatedHeader;
    if (!std.mem.eql(u8, bytes[0..4], "\x00asm")) return error.BadMagicNumber;
    if (std.mem.eql(u8, bytes[4..8], "\x01\x00\x00\x00")) return .core;
    if (std.mem.eql(u8, bytes[4..8], "\x0d\x00\x01\x00")) return .component;
    return error.BadVersionNumber;
}

pub const Sort = enum {
    core_func,
    table,
    memory,
    global,
    tag,
    core_type,
    module,
    core_instance,
    func,
    value,
    type,
    component,
    instance,
};

pub const Ref = struct { sort: Sort, index: u32 };
pub const Named = struct { name: []const u8, ref: Ref };
pub const Instance = struct { target: ?u32, items: []const Named };
pub const Alias = struct { sort: Sort, source: union(enum) {
    outer: struct { count: u32, index: u32 },
    core: struct { instance: u32, name: []const u8 },
    instance: struct { instance: u32, name: []const u8 },
} };
pub const Val = union(enum) { primitive: *const Type, index: u32 };
pub const Field = struct { name: []const u8, ty: ?Val };
pub const Bound = union(enum) { index: Ref, resource, value: Val };
pub const Declaration = struct { name: []const u8, bound: Bound };
pub const Definition = union(enum) {
    primitive: *const Type,
    record: []const Field,
    variant: []const Field,
    list: Val,
    tuple: []const Field,
    flags: []const Field,
    enumeration: []const Field,
    option: Val,
    result: [2]?Val,
    own: u32,
    borrow: u32,
    resource: ?u32,
    func: struct { params: []const Field, result: ?Val },
    instance: []const Item,
    component: []const Item,
};
pub const Options = struct {
    encoding: enum { utf8, utf16, latin1_utf16 } = .utf8,
    memory: ?u32 = null,
    realloc: ?u32 = null,
    post_return: ?u32 = null,
};
pub const Canonical = struct {
    kind: enum { lift, lower, resource_new, resource_drop, resource_rep },
    index: u32,
    options: Options = .{},
    type_index: ?u32 = null,
};
pub const CoreSignature = struct { params: []const u8, results: []const u8 };
pub const Limits = struct { min: u32, max: ?u32, shared: bool };
pub const CoreExternal = union(enum) {
    func: u32,
    table: struct { element: u8, limits: Limits },
    memory: Limits,
    global: struct { ty: u8, mutable: bool },
    tag: u32,
};
pub const ModuleDeclaration = union(enum) {
    import: struct { module: []const u8, name: []const u8, ty: CoreExternal },
    func: CoreSignature,
    outer: struct { count: u32, index: u32 },
    export_item: struct { name: []const u8, ty: CoreExternal },
};
pub const CoreType = union(enum) { func: CoreSignature, module: []const ModuleDeclaration };

pub const Item = struct {
    offset: usize,
    data: union(enum) {
        module: []const u8,
        core_instance: Instance,
        core_type: CoreType,
        component: []const Item,
        instance: Instance,
        alias: Alias,
        definition: Definition,
        canonical: Canonical,
        start: struct { index: u32, args: []const u32, results: u32 },
        import: Declaration,
        export_item: struct { item: Named, ascription: ?Bound },
        type_export: Declaration,
    },
};

pub const Diagnostic = struct {
    offset: usize = 0,
    path: [64]usize = undefined,
    depth: usize = 0,
};

const Error = Allocator.Error || error{
    TruncatedHeader,
    BadMagicNumber,
    BadVersionNumber,
    ExpectedComponent,
    ExpectedModule,
    UnexpectedEnd,
    InvalidLeb,
    InvalidName,
    InvalidSort,
    InvalidSection,
    InvalidDeclaration,
    InvalidType,
    InvalidTag,
    InvalidAlias,
    InvalidInstance,
    InvalidCanonical,
    InvalidOption,
    DuplicateStart,
    TrailingData,
    UnsupportedComponentFeature,
    ComponentLimitExceeded,
};

pub fn parse(arena: Allocator, bytes: []const u8, diag: *Diagnostic) Error![]const Item {
    diag.* = .{};
    var remaining: usize = 1_000_000;
    var reader = Reader{ .arena = arena, .bytes = bytes, .base = 0, .diag = diag, .remaining = &remaining };
    return reader.component();
}

const Reader = struct {
    arena: Allocator,
    bytes: []const u8,
    base: usize,
    pos: usize = 0,
    diag: *Diagnostic,
    remaining: *usize,

    fn take(self: *Reader, n: usize) Error![]const u8 {
        self.diag.offset = self.base + self.pos;
        if (n > self.bytes.len - self.pos) return error.UnexpectedEnd;
        const start = self.pos;
        self.pos += n;
        return self.bytes[start..self.pos];
    }

    fn byte(self: *Reader) Error!u8 {
        return (try self.take(1))[0];
    }

    fn flag(self: *Reader) Error!bool {
        return switch (try self.byte()) {
            0 => false,
            1 => true,
            else => error.InvalidTag,
        };
    }

    fn index(self: *Reader) Error!u32 {
        var value: u32 = 0;
        var shift: u5 = 0;
        while (true) : (shift += 7) {
            const b = try self.byte();
            if (shift == 28 and b > 15) return error.InvalidLeb;
            value |= @as(u32, b & 127) << shift;
            if (b < 128) return value;
        }
    }

    fn reserve(self: *Reader, n: usize) Error!void {
        if (n > self.remaining.*) return error.ComponentLimitExceeded;
        self.remaining.* -= n;
    }

    fn count(self: *Reader) Error!usize {
        const n = try self.index();
        if (n > self.bytes.len - self.pos) return error.UnexpectedEnd;
        try self.reserve(n);
        return n;
    }

    fn name(self: *Reader) Error![]const u8 {
        const s = try self.take(try self.index());
        if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidName;
        return s;
    }

    fn externName(self: *Reader) Error![]const u8 {
        _ = try self.flag();
        return self.name();
    }

    fn component(self: *Reader) Error![]const Item {
        if (try detect(self.bytes) != .component) return error.ExpectedComponent;
        self.pos = 8;
        var items: std.ArrayList(Item) = .empty;
        var started = false;
        while (self.pos < self.bytes.len) {
            const id = try self.byte();
            const size = try self.index();
            const offset = self.base + self.pos;
            const content = try self.take(size);
            var s = Reader{ .arena = self.arena, .bytes = content, .base = offset, .diag = self.diag, .remaining = self.remaining };
            try self.reserve(1);
            switch (id) {
                0 => {
                    _ = try s.name();
                    continue;
                },
                1 => {
                    if (try detect(content) != .core) return error.ExpectedModule;
                    try items.append(self.arena, .{ .offset = offset, .data = .{ .module = content } });
                    continue;
                },
                4 => {
                    if (self.diag.depth == self.diag.path.len) return error.ComponentLimitExceeded;
                    self.diag.path[self.diag.depth] = offset;
                    self.diag.depth += 1;
                    const nested = try s.component();
                    self.diag.depth -= 1;
                    try items.append(self.arena, .{ .offset = offset, .data = .{ .component = nested } });
                },
                9 => {
                    if (started) return error.DuplicateStart;
                    started = true;
                    const func = try s.index();
                    const args = try self.arena.alloc(u32, try s.count());
                    for (args) |*arg| arg.* = try s.index();
                    try items.append(self.arena, .{ .offset = offset, .data = .{ .start = .{ .index = func, .args = args, .results = try s.index() } } });
                },
                2, 3, 5...8, 10, 11 => {
                    const n = try s.count();
                    for (0..n) |_| {
                        var item: Item = .{ .offset = s.base + s.pos, .data = undefined };
                        item.data = switch (id) {
                            2 => .{ .core_instance = try s.instance(true) },
                            3 => .{ .core_type = try s.coreType() },
                            5 => .{ .instance = try s.instance(false) },
                            6 => .{ .alias = try s.alias() },
                            7 => .{ .definition = try s.definition(0) },
                            8 => .{ .canonical = try s.canonical() },
                            10 => .{ .import = try s.declaration() },
                            11 => .{ .export_item = .{ .item = try s.named(false, false), .ascription = if (try s.flag()) try s.bound() else null } },
                            else => unreachable,
                        };
                        try items.append(self.arena, item);
                    }
                },
                else => return error.InvalidSection,
            }
            if (s.pos != content.len) return error.TrailingData;
        }
        return items.items;
    }

    fn coreSort(self: *Reader) Error!Sort {
        return switch (try self.byte()) {
            0 => .core_func,
            1 => .table,
            2 => .memory,
            3 => .global,
            4 => .tag,
            0x10 => .core_type,
            0x11 => .module,
            0x12 => .core_instance,
            else => error.InvalidSort,
        };
    }

    fn sort(self: *Reader) Error!Sort {
        return switch (try self.byte()) {
            0 => self.coreSort(),
            1 => .func,
            2 => .value,
            3 => .type,
            4 => .component,
            5 => .instance,
            else => error.InvalidSort,
        };
    }

    fn named(self: *Reader, core: bool, arg: bool) Error!Named {
        const key = if (core or arg) try self.name() else try self.externName();
        const kind = if (core) try self.coreSort() else try self.sort();
        if (core and (if (arg) kind != .core_instance else @backingInt(kind) > @backingInt(Sort.tag))) return error.InvalidInstance;
        return .{ .name = key, .ref = .{ .sort = kind, .index = try self.index() } };
    }

    fn instance(self: *Reader, core: bool) Error!Instance {
        const exports = try self.flag();
        const target = if (exports) null else try self.index();
        const items = try self.arena.alloc(Named, try self.count());
        for (items) |*item| item.* = try self.named(core, !exports);
        return .{ .target = target, .items = items };
    }

    fn alias(self: *Reader) Error!Alias {
        const kind = try self.sort();
        return .{ .sort = kind, .source = switch (try self.byte()) {
            0 => .{ .instance = .{ .instance = try self.index(), .name = try self.name() } },
            1 => .{ .core = .{ .instance = try self.index(), .name = try self.name() } },
            2 => .{ .outer = .{ .count = try self.index(), .index = try self.index() } },
            else => return error.InvalidAlias,
        } };
    }

    fn bound(self: *Reader) Error!Bound {
        const kind = try self.sort();
        switch (kind) {
            .value => return .{ .value = try self.val() },
            .type => if (try self.flag()) return .resource,
            .module, .func, .instance, .component => {},
            else => return error.InvalidSort,
        }
        return .{ .index = .{ .sort = kind, .index = try self.index() } };
    }

    fn declaration(self: *Reader) Error!Declaration {
        return .{ .name = try self.externName(), .bound = try self.bound() };
    }

    fn primitive(b: u8) ?*const Type {
        return switch (b) {
            0x7f => &Type.prim_bool,
            0x7e => &Type.prim_s8,
            0x7d => &Type.prim_u8,
            0x7c => &Type.prim_s16,
            0x7b => &Type.prim_u16,
            0x7a => &Type.prim_s32,
            0x79 => &Type.prim_u32,
            0x78 => &Type.prim_s64,
            0x77 => &Type.prim_u64,
            0x76 => &Type.prim_f32,
            0x75 => &Type.prim_f64,
            0x74 => &Type.prim_char,
            0x73 => &Type.prim_string,
            else => null,
        };
    }

    fn val(self: *Reader) Error!Val {
        const first = try self.byte();
        if (primitive(first)) |p| return .{ .primitive = p };
        self.pos -= 1;
        const idx = try self.index();
        if (self.bytes[self.pos - 1] & 0x40 != 0) return error.InvalidType;
        return .{ .index = idx };
    }

    fn optional(self: *Reader) Error!?Val {
        return if (try self.flag()) try self.val() else null;
    }

    fn fields(self: *Reader, code: u8) Error![]const Field {
        const entries = try self.arena.alloc(Field, try self.count());
        for (entries) |*entry| {
            entry.name = if (code == 0x6f) "" else try self.name();
            entry.ty = switch (code) {
                0x6d, 0x6e => null,
                0x71 => blk: {
                    const ty = try self.optional();
                    if (try self.byte() != 0) return error.InvalidType;
                    break :blk ty;
                },
                else => try self.val(),
            };
        }
        return entries;
    }

    fn coreValue(b: u8) Error!u8 {
        return switch (b) {
            0x7b...0x7f, 0x70, 0x6f => b,
            else => error.UnsupportedComponentFeature,
        };
    }

    fn coreValues(self: *Reader) Error![]const u8 {
        const values = try self.take(try self.count());
        for (values) |b| _ = try coreValue(b);
        return values;
    }

    fn coreSignature(self: *Reader) Error!CoreSignature {
        return .{ .params = try self.coreValues(), .results = try self.coreValues() };
    }

    fn limits(self: *Reader, memory: bool) Error!Limits {
        const flags = try self.byte();
        if (flags > 3 or (!memory and flags > 1)) return error.UnsupportedComponentFeature;
        const min = try self.index();
        const max = if (flags & 1 != 0) try self.index() else null;
        if (flags == 2 or min > (max orelse std.math.maxInt(u32))) return error.InvalidType;
        if (memory and (max orelse min) > 65536) return error.InvalidType;
        return .{ .min = min, .max = max, .shared = flags & 2 != 0 };
    }

    fn coreExternal(self: *Reader) Error!CoreExternal {
        return switch (try self.coreSort()) {
            .core_func => .{ .func = try self.index() },
            .memory => .{ .memory = try self.limits(true) },
            .table => blk: {
                const elem = try self.byte();
                if (elem != 0x70 and elem != 0x6f) return error.UnsupportedComponentFeature;
                break :blk .{ .table = .{ .element = elem, .limits = try self.limits(false) } };
            },
            .global => .{ .global = .{ .ty = try coreValue(try self.byte()), .mutable = try self.flag() } },
            .tag => if (try self.byte() == 0) .{ .tag = try self.index() } else error.InvalidTag,
            else => error.InvalidSort,
        };
    }

    fn coreType(self: *Reader) Error!CoreType {
        switch (try self.byte()) {
            0x60 => return .{ .func = try self.coreSignature() },
            0x50 => {},
            else => return error.UnsupportedComponentFeature,
        }
        const decls = try self.arena.alloc(ModuleDeclaration, try self.count());
        for (decls) |*d| {
            d.* = switch (try self.byte()) {
                0 => .{ .import = .{ .module = try self.name(), .name = try self.name(), .ty = try self.coreExternal() } },
                1 => if (try self.byte() == 0x60) .{ .func = try self.coreSignature() } else return error.UnsupportedComponentFeature,
                2 => blk: {
                    if (try self.byte() != 0x10 or try self.byte() != 1) return error.InvalidAlias;
                    break :blk .{ .outer = .{ .count = try self.index(), .index = try self.index() } };
                },
                3 => .{ .export_item = .{ .name = try self.name(), .ty = try self.coreExternal() } },
                else => return error.InvalidDeclaration,
            };
        }
        return .{ .module = decls };
    }

    fn definition(self: *Reader, depth: usize) Error!Definition {
        if (depth >= 64) return error.ComponentLimitExceeded;
        const code = try self.byte();
        if (primitive(code)) |p| return .{ .primitive = p };
        return switch (code) {
            0x3f => blk: {
                if (try self.byte() != 0x7f) return error.InvalidType;
                break :blk .{ .resource = if (try self.flag()) try self.index() else null };
            },
            0x40 => blk: {
                const params = try self.fields(code);
                if (try self.flag()) {
                    if (try self.byte() != 0) return error.InvalidType;
                    break :blk .{ .func = .{ .params = params, .result = null } };
                }
                break :blk .{ .func = .{ .params = params, .result = try self.val() } };
            },
            0x41, 0x42 => blk: {
                const entries = try self.arena.alloc(Item, try self.count());
                for (entries) |*entry| {
                    entry.offset = self.base + self.pos;
                    entry.data = switch (try self.byte()) {
                        0 => .{ .core_type = try self.coreType() },
                        1 => .{ .definition = try self.definition(depth + 1) },
                        2 => .{ .alias = try self.alias() },
                        3 => if (code == 0x41) .{ .import = try self.declaration() } else return error.InvalidDeclaration,
                        4 => .{ .type_export = try self.declaration() },
                        else => return error.InvalidDeclaration,
                    };
                }
                break :blk if (code == 0x41) .{ .component = entries } else .{ .instance = entries };
            },
            0x72 => .{ .record = try self.fields(code) },
            0x71 => .{ .variant = try self.fields(code) },
            0x70 => .{ .list = try self.val() },
            0x6f => .{ .tuple = try self.fields(code) },
            0x6e => .{ .flags = try self.fields(code) },
            0x6d => .{ .enumeration = try self.fields(code) },
            0x6b => .{ .option = try self.val() },
            0x6a => .{ .result = .{ try self.optional(), try self.optional() } },
            0x69 => .{ .own = try self.index() },
            0x68 => .{ .borrow = try self.index() },
            else => error.UnsupportedComponentFeature,
        };
    }

    fn canonical(self: *Reader) Error!Canonical {
        const code = try self.byte();
        if (code > 4) return error.UnsupportedComponentFeature;
        if (code < 2 and try self.byte() != 0) return error.InvalidCanonical;
        var c: Canonical = .{ .kind = @fromBackingInt(@intCast(code)), .index = try self.index() };
        if (code >= 2) return c;
        var encoding = false;
        for (0..try self.count()) |_| {
            const opt = try self.byte();
            switch (opt) {
                0...2 => {
                    if (encoding) return error.InvalidOption;
                    encoding = true;
                    c.options.encoding = @fromBackingInt(@intCast(opt));
                },
                3, 4, 5 => {
                    const target = switch (opt) {
                        3 => &c.options.memory,
                        4 => &c.options.realloc,
                        else => if (code == 0) &c.options.post_return else return error.InvalidOption,
                    };
                    if (target.* != null) return error.InvalidOption;
                    target.* = try self.index();
                },
                else => return error.UnsupportedComponentFeature,
            }
        }
        if (code == 0) c.type_index = try self.index();
        return c;
    }
};
