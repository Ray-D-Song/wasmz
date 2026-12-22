const std = @import("std");
const p = @import("parser.zig");
const plan = @import("plan.zig");
const abi = @import("canonical.zig");
const mod = @import("../wasmz/module.zig");
const core = @import("core");

fn signature(m: *const mod.Module, index: u32) !abi.CoreSignature {
    if (index >= m.composite_types.len) return error.InvalidFunctionTypeIndex;
    const ft = switch (m.composite_types[index]) {
        .func_type => |*ft| ft,
        else => return error.InvalidFunctionTypeIndex,
    };
    return .{ .params = ft.params(), .results = ft.results() };
}

fn imported(args: *const plan.Namespace, namespace: []const u8, name: []const u8, sort: p.Sort) !plan.Entity {
    const instance = args.get(namespace) orelse return error.MissingCoreArgument;
    if (instance != .core_instance) return error.InvalidCoreArgument;
    const e = instance.core_instance.get(name) orelse return error.MissingCoreImport;
    if (std.meta.activeTag(e) != sort) return error.CoreImportMismatch;
    return e;
}

fn fits(min: anytype, max: ?@TypeOf(min), got_min: @TypeOf(min), got_max: ?@TypeOf(min)) bool {
    if (got_min < min) return false;
    if (max) |limit| return (got_max orelse return false) <= limit;
    return true;
}

pub fn memoryDef(m: *const mod.Module) !mod.MemoryDef {
    if (m.memory) |mem| return mem;
    const imp = m.imported_memory orelse return error.MissingMemory;
    return .{ .min_pages = imp.min_pages, .max_pages = imp.max_pages, .shared = imp.shared, .memory64 = imp.memory64 };
}

fn checkImports(m: *const mod.Module, args: *const plan.Namespace) !void {
    for (m.tags) |tag| if (tag.import) |imp| {
        const source = (try imported(args, imp.module, imp.field, .tag)).tag;
        if (source.module) |origin| {
            if (source.index >= origin.tags.len) return error.InvalidTag;
            const actual = origin.tags[source.index].type_index;
            if (!(try signature(origin, actual)).eql(try signature(m, tag.type_index)) or origin.type_final[actual] != m.type_final[tag.type_index] or origin.type_ancestors[actual].len != m.type_ancestors[tag.type_index].len) return error.TagMismatch;
        }
    };
    for (m.imported_funcs) |imp| {
        const f = (try imported(args, imp.module_name, imp.func_name, .core_func)).core_func;
        if (!f.signature.eql(try signature(m, imp.type_index))) return error.CoreSignatureMismatch;
    }
    for (m.imported_globals) |imp| {
        const g = (try imported(args, imp.module_name, imp.global_name, .global)).global;
        if (g.external) |ext| {
            if (!val(ext.global.ty).eql(imp.val_type) or ext.global.mutable != (imp.mutability == .Var)) return error.ImportGlobalMismatch;
            continue;
        }
        const origin = g.module.?;
        if (g.index < origin.imported_globals.len) {
            const def = origin.imported_globals[g.index];
            if (!def.val_type.eql(imp.val_type) or def.mutability != imp.mutability) return error.ImportGlobalMismatch;
        } else {
            const idx = g.index - origin.imported_globals.len;
            if (idx >= origin.globals.len) return error.InvalidGlobalIndex;
            const def = origin.globals[idx];
            if (!globalMatches(def.value.ty, imp.val_type, imp.mutability) or def.mutability != imp.mutability) return error.ImportGlobalMismatch;
        }
    }
    for (m.imported_tables) |imp| {
        const t = (try imported(args, imp.module_name, imp.table_name, .table)).table;
        if (t.external) |ext| {
            const limits = ext.table.limits;
            if (!val(ext.table.element).eql(imp.elem_type) or !fits(imp.min, imp.max, limits.min, limits.max)) return error.ImportTableMismatch;
            continue;
        }
        if (t.index >= t.module.?.table_defs.len) return error.InvalidTableIndex;
        const def = t.module.?.table_defs[t.index];
        if (def.table64 != imp.table64 or !def.elem_type.eql(imp.elem_type) or !fits(imp.min, imp.max, def.min, def.max)) return error.ImportTableMismatch;
    }
    if (m.imported_memory) |imp| {
        const mem = (try imported(args, imp.module_name, imp.memory_name, .memory)).memory;
        const def = try memory(mem);
        if (def.memory64 != imp.memory64 or def.shared != imp.shared or !fits(imp.min_pages, imp.max_pages, def.min_pages, def.max_pages)) return error.ImportMemoryMismatch;
    }
}

pub fn instantiate(arena: std.mem.Allocator, inst: plan.CoreInstantiation) !*const plan.Namespace {
    const m = inst.arc.value;
    try checkImports(m, inst.args);
    const exports = try arena.create(plan.Namespace);
    exports.* = .empty;
    var it = m.exports.iterator();
    while (it.next()) |entry| {
        const name = entry.key_ptr.*;
        const idx = switch (entry.value_ptr.*) {
            inline else => |i| i,
        };
        const source = plan.CoreExport{ .slot = inst.slot, .index = idx, .name = name, .module = m };
        const e: plan.Entity = switch (entry.value_ptr.*) {
            .function_index => blk: {
                if (idx >= m.func_type_indices.len) return error.InvalidFunctionIndex;
                const f = try arena.create(plan.CoreFunc);
                f.* = .{ .signature = try signature(m, m.func_type_indices[idx]), .source = .{ .exported = source } };
                break :blk .{ .core_func = f };
            },
            .table_index => .{ .table = source },
            .memory_index => .{ .memory = source },
            .tag_index => .{ .tag = source },
            .global_index => .{ .global = source },
        };
        try exports.put(arena, name, e);
    }
    return exports;
}

fn globalMatches(got: core.ValType, want: core.ValType, mutability: core.Mutability) bool {
    if (got == .Ref and want == .Ref and mutability == .Const) return got.Ref.isSubtypeOf(want.Ref);
    return got.eql(want);
}

pub fn memory(source: plan.CoreExport) !mod.MemoryDef {
    if (source.external) |ext| return .{ .min_pages = ext.memory.min, .max_pages = if (ext.memory.max) |max| max else null, .shared = ext.memory.shared };
    return memoryDef(source.module.?);
}

fn val(b: u8) core.ValType {
    return switch (b) {
        0x7f => .I32,
        0x7e => .I64,
        0x7d => .F32,
        0x7c => .F64,
        0x7b => .V128,
        0x70 => .funcref(),
        0x6f => .externref(),
        else => unreachable,
    };
}
fn vals(a: std.mem.Allocator, bytes: []const u8) ![]const core.ValType {
    const out = try a.alloc(core.ValType, bytes.len);
    for (out, bytes) |*v, b| v.* = val(b);
    return out;
}

fn external(a: std.mem.Allocator, types: []const abi.CoreSignature, ty: p.CoreExternal, name: []const u8) !plan.Entity {
    const source = plan.CoreExport{ .external = ty, .module = null, .index = 0, .slot = 0, .name = name };
    switch (ty) {
        .func => |idx| {
            if (idx >= types.len) return error.InvalidFunctionTypeIndex;
            const f = try a.create(plan.CoreFunc);
            f.* = .{ .signature = types[idx], .source = .{ .exported = source } };
            return .{ .core_func = f };
        },
        .tag => |idx| {
            if (idx >= types.len or types[idx].results.len != 0) return error.InvalidTag;
            return .{ .tag = source };
        },
        .memory => return .{ .memory = source },
        .table => return .{ .table = source },
        .global => return .{ .global = source },
    }
}

pub fn declaration(a: std.mem.Allocator, s: *const @import("validate.zig").Scope, t: p.CoreType) !plan.CoreType {
    if (t == .func) return .{ .func = .{ .params = try vals(a, t.func.params), .results = try vals(a, t.func.results) } };
    const m = try a.create(plan.ModuleType);
    m.* = .{};
    var types: std.ArrayList(abi.CoreSignature) = .empty;
    var spaces: std.StringHashMapUnmanaged(*plan.Namespace) = .empty;
    for (t.module) |decl| switch (decl) {
        .func => |f| try types.append(a, .{ .params = try vals(a, f.params), .results = try vals(a, f.results) }),
        .outer => |ref| {
            if (ref.count == 0) {
                if (ref.index >= types.items.len) return error.InvalidFunctionTypeIndex;
                try types.append(a, types.items[ref.index]);
            } else {
                var scope = s;
                for (1..ref.count) |_| scope = scope.outer orelse return error.InvalidOuterAlias;
                const ct = (try scope.get(.core_type, ref.index)).core_type;
                if (ct != .func) return error.ExpectedFunctionType;
                try types.append(a, ct.func);
            }
        },
        .import => |imp| {
            const ns = try spaces.getOrPut(a, imp.module);
            if (!ns.found_existing) {
                const space = try a.create(plan.Namespace);
                space.* = .empty;
                ns.value_ptr.* = space;
                try m.imports.put(a, imp.module, .{ .core_instance = space });
            }
            const space = ns.value_ptr.*;
            if (space.contains(imp.name)) return error.DuplicateCoreImport;
            try space.put(a, imp.name, try external(a, types.items, imp.ty, imp.name));
        },
        .export_item => |exp| {
            if (m.exports.contains(exp.name)) return error.DuplicateCoreExport;
            try m.exports.put(a, exp.name, try external(a, types.items, exp.ty, exp.name));
        },
    };
    return .{ .module = m };
}

pub fn includes(actual: *const plan.Namespace, expected: *const plan.Namespace) bool {
    for (expected.keys(), expected.values()) |name, want| {
        const got = actual.get(name) orelse return false;
        if (std.meta.activeTag(got) != std.meta.activeTag(want)) return false;
        switch (want) {
            .core_instance => |ns| if (!includes(got.core_instance, ns)) return false,
            .core_func => |f| if (!got.core_func.signature.eql(f.signature)) return false,
            .memory => |mem| {
                const x = memory(got.memory) catch return false;
                const y = memory(mem) catch return false;
                if (x.shared != y.shared or x.memory64 != y.memory64 or !fits(y.min_pages, y.max_pages, x.min_pages, x.max_pages)) return false;
            },
            inline .table, .global, .tag => |e, k| {
                const other = @field(got, @tagName(k));
                if (other.external != null and !std.meta.eql(e.external, other.external)) return false;
            },
            else => return false,
        }
    }
    return true;
}
pub fn moduleMatches(actual: plan.ModuleRef, expected: plan.ModuleRef) bool {
    if (expected != .declared) return false;
    const m = expected.declared;
    if (actual == .declared) return includes(&actual.declared.exports, &m.exports) and includes(&m.imports, &actual.declared.imports);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const exports = instantiate(arena.allocator(), .{ .slot = 0, .arc = actual.compiled, .args = &m.imports }) catch return false;
    return includes(exports, &m.exports);
}

pub fn canonicalFunction(f: *const plan.CoreFunc) bool {
    if (f.source != .exported) return true;
    const e = f.source.exported;
    const m = e.module orelse return true;
    const idx = m.func_type_indices[e.index];
    return m.type_final[idx] and m.type_ancestors[idx].len == 0;
}

pub fn validateModule(a: std.mem.Allocator, m: *const mod.Module) !void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    inline for (.{ m.imported_funcs, m.imported_globals, m.imported_tables }, .{ "func_name", "global_name", "table_name" }) |imports, field| {
        for (imports) |imp| {
            const key = try std.fmt.allocPrint(a, "{d}:{s}{s}", .{ imp.module_name.len, imp.module_name, @field(imp, field) });
            if ((try seen.getOrPut(a, key)).found_existing) return error.DuplicateCoreImport;
        }
    }
}

pub fn instantiationSize(m: *const mod.Module) !usize {
    var n: usize = m.exports.count();
    var it = m.exports.valueIterator();
    while (it.next()) |e| if (e.* == .function_index) {
        if (e.function_index >= m.func_type_indices.len) return error.InvalidFunctionIndex;
        const sig = try signature(m, m.func_type_indices[e.function_index]);
        n +|= sig.params.len + sig.results.len;
    };
    return n;
}
