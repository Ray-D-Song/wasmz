const std = @import("std");
const p = @import("parser.zig");
const types = @import("types.zig");
const plan = @import("plan.zig");
const abi = @import("canonical.zig");
const core = @import("validate_core.zig");
const Module = @import("../wasmz/module.zig").Module;
const Allocator = std.mem.Allocator;
const Entity = plan.Entity;
const Namespace = plan.Namespace;
const Type = types.Type;
const Sort = p.Sort;
const visibility = @import("visibility.zig");
const names = @import("names.zig");
const String = []const u8;

pub const Scope = struct {
    spaces: [@typeInfo(Sort).@"enum".field_names.len]std.ArrayList(Entity) = @splat(.empty),
    outer: ?*const Scope = null,
    view_of: ?*const Scope = null,
    limits: [@typeInfo(Sort).@"enum".field_names.len]usize = undefined,
    owner: usize = 0,
    import_names: names.Names = .{},
    export_names: names.Names = .{},
    imports: Namespace = .empty,
    exports: Namespace = .empty,
    args: ?*const Namespace = null,
    interface: ?String = null,
    checking: bool = false,
    abstract: bool = false,
    visible: visibility.Context = undefined,
    structural: bool = true,
    structural_size: usize = 1,
    max_depth: usize = 0,
    type_budget: usize = 1_000_000,
    depth: usize = 0,

    fn push(self: *Scope, a: Allocator, item: Entity) !void {
        const space = &self.spaces[@backingInt(std.meta.activeTag(item))];
        try space.append(a, item);
    }

    pub fn get(self: *const Scope, sort: Sort, idx: u32) !Entity {
        const i = @backingInt(sort);
        if (self.view_of != null and idx >= self.limits[i]) return error.InvalidComponentIndex;
        const space = (self.view_of orelse self).spaces[i].items;
        if (idx >= space.len) return error.InvalidComponentIndex;
        return space[idx];
    }

    fn typeAt(self: *const Scope, index: u32) !plan.TypeDef {
        return (try self.get(.type, index)).type;
    }

    fn resource(self: *const Scope, index: u32) !String {
        const def = try self.typeAt(index);
        if (def != .data or def.data.* != .resource) return error.ExpectedResource;
        return def.data.resource;
    }

    fn val(self: *const Scope, ty: p.Val) !*const Type {
        switch (ty) {
            .primitive => |t| return t,
            .index => |idx| {
                const def = try self.typeAt(idx);
                if (def != .data or def.data.* == .resource) return error.InvalidValueType;
                return def.data;
            },
        }
    }

    fn opt(self: *const Scope, ty: ?p.Val) !?*const Type {
        return if (ty) |v| try self.val(v) else null;
    }

    fn fields(self: *const Scope, a: Allocator, entries: []const p.Field, tuple: bool) ![]const types.Field {
        const fs = try a.alloc(types.Field, entries.len);
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (entries, fs) |entry, *field| {
            if (!tuple and (!names.kebab(entry.name) or (try seen.getOrPut(a, try std.ascii.allocLowerString(a, entry.name))).found_existing)) return error.InvalidFieldName;
            field.* = .{ .name = entry.name, .ty = try self.opt(entry.ty) };
        }
        return fs;
    }

    fn alias(self: *const Scope, item: p.Alias) !Entity {
        if (self.interface != null and item.source == .instance and item.sort != .type and item.sort != .instance) return error.InvalidAlias;
        const result = switch (item.source) {
            .outer => |o| blk: {
                switch (item.sort) {
                    .module, .core_type, .type, .component => {},
                    else => return error.InvalidOuterAlias,
                }
                var current = self;
                for (0..o.count) |_| current = current.outer orelse return error.InvalidOuterAlias;
                break :blk try current.get(item.sort, o.index);
            },
            .core => |c| (try self.get(.core_instance, c.instance)).core_instance.get(c.name) orelse return error.MissingCoreExport,
            .instance => |i| (try self.get(.instance, i.instance)).instance.get(i.name) orelse return error.MissingComponentExport,
        };
        if (std.meta.activeTag(result) != item.sort) return error.AliasSortMismatch;
        return result;
    }

    fn arguments(self: *const Scope, a: Allocator, entries: []const p.Named) !*const Namespace {
        const args = try a.create(Namespace);
        args.* = .empty;
        for (entries) |entry| try define(a, args, entry.name, try self.get(entry.ref.sort, entry.ref.index));
        return args;
    }

    fn options(self: *const Scope, raw: p.Options, shape: abi.Shape) !plan.Options {
        var opts = plan.Options{ .encoding = raw.encoding, .memory = null, .realloc = null, .post_return = null };
        if (raw.memory) |index| {
            const mem = (try self.get(.memory, index)).memory;
            const def = try core.memory(mem);
            if (def.memory64 or def.shared) return error.UnsupportedCanonicalMemory;
            opts.memory = mem;
        } else if (shape.needs_memory or raw.realloc != null) return error.MissingCanonicalMemory;
        if (raw.realloc) |index| {
            const f = (try self.get(.core_func, index)).core_func;
            if (!core.canonicalFunction(f) or !f.signature.eql(.{ .params = &.{ .I32, .I32, .I32, .I32 }, .results = &.{.I32} })) return error.InvalidRealloc;
            opts.realloc = f;
        } else if (shape.needs_realloc) return error.MissingRealloc;
        if (raw.post_return) |index| {
            const f = (try self.get(.core_func, index)).core_func;
            if (!core.canonicalFunction(f) or !f.signature.eql(.{ .params = shape.signature.results, .results = &.{} })) return error.InvalidPostReturn;
            opts.post_return = f;
        }
        return opts;
    }
};

fn define(a: Allocator, map: *Namespace, name: String, e: Entity) !void {
    const result = try map.getOrPut(a, name);
    if (result.found_existing) return error.DuplicateComponentName;
    result.value_ptr.* = e;
}

fn matches(actual: Entity, expected: Entity, budget: *usize) bool {
    if (budget.* == 0 or std.meta.activeTag(actual) != std.meta.activeTag(expected)) return false;
    budget.* -= 1;
    switch (expected) {
        .module => |m| return core.moduleMatches(actual.module, m),
        .component => return false,
        .func => |f| return actual.func.signature.eql(f.signature),
        .value => |v| return actual.value.ty.eql(v.ty),
        .type => |t| return switch (t) {
            .data => |ty| actual.type == .data and actual.type.data.eql(ty),
            .func => |sig| actual.type == .func and actual.type.func.eql(sig),
            else => false,
        },
        .instance => |iface| {
            for (iface.keys(), iface.values()) |name, entity| {
                if (!matches(actual.instance.get(name) orelse return false, entity, budget)) return false;
            }
            return true;
        },
        else => return false,
    }
}

const Builder = struct {
    a: Allocator,
    dest: *plan.Plan,
    diag: *p.Diagnostic,
    match_budget: usize = 1_000_000,
    budget: usize = 1_000_000,
    unique: usize = 0,
    origins: visibility.Origins = .empty,
    metadata: std.AutoHashMapUnmanaged(*const Type, Meta) = .empty,
    const Meta = struct {
        size: usize = 1,
        resource: bool = false,
        depth: usize = 1,
        fn add(m: *Meta, other: Meta) void {
            m.size +|= other.size;
            m.resource = m.resource or other.resource;
            m.depth = @max(m.depth, other.depth + 1);
        }
    };
    fn meta(self: *Builder, t: *const Type) Meta {
        return self.metadata.get(t) orelse .{ .resource = t.* == .resource };
    }
    fn sigMeta(self: *Builder, sig: types.Signature) Meta {
        var m: Meta = .{};
        for (sig.params) |p0| m.add(self.meta(p0.ty.?));
        if (sig.result) |ty| m.add(self.meta(ty));
        return m;
    }
    fn freshType(self: *Builder, entity: Entity) !Entity {
        if (entity != .type or entity.type != .data) return entity;
        const src = entity.type.data;
        const t = try self.box(Type, src.*);
        try self.metadata.put(self.a, t, self.meta(src));
        if (self.origins.get(src)) |origin| try self.origins.put(self.a, t, origin);
        return .{ .type = .{ .data = t } };
    }
    fn outerAlias(self: *Builder, s: *Scope, item: p.Alias) !Entity {
        const e = try s.alias(item);
        if (item.source != .outer or e != .type) return e;
        var cross = false;
        var scope: *const Scope = s;
        for (0..item.source.outer.count) |_| {
            const real = scope.view_of orelse scope;
            if (real.interface == null or real.abstract) cross = true;
            scope = scope.outer orelse return error.InvalidOuterAlias;
        }
        if (cross) {
            const m: Meta = switch (e.type) {
                .data => |t| self.meta(t),
                .func => |f| self.sigMeta(f),
                else => .{},
            };
            if (m.resource) return error.OuterResourceCapture;
            if (m.size > s.type_budget) return error.ComponentLimitExceeded;
            s.type_budget -= m.size;
        }
        return e;
    }

    fn spend(self: *Builder, n: usize) !void {
        if (n > self.budget) return error.ComponentLimitExceeded;
        self.budget -= n;
    }

    fn box(self: *Builder, comptime T: type, value: T) !*T {
        const ptr = try self.a.create(T);
        ptr.* = value;
        return ptr;
    }

    fn fresh(self: *Builder) !String {
        self.unique += 1;
        return std.fmt.allocPrint(self.a, "$resource:{d}", .{self.unique});
    }

    fn canonical(self: *Builder, s: *Scope, c: p.Canonical) !Entity {
        switch (c.kind) {
            .lift => {
                const def = try s.typeAt(c.type_index.?);
                if (def != .func) return error.ExpectedFunctionType;
                const target = (try s.get(.core_func, c.index)).core_func;
                const shape = try abi.shape(self.a, def.func, .lift);
                if (!target.signature.eql(shape.signature)) return error.LiftSignatureMismatch;
                return .{ .func = try self.box(plan.Function, .{
                    .signature = def.func,
                    .source = .{ .lift = .{ .func = target, .options = try s.options(c.options, shape), .shape = shape, .owner = s.owner } },
                }) };
            },
            .lower => {
                const target = (try s.get(.func, c.index)).func;
                const shape = try abi.shape(self.a, target.signature, .lower);
                return .{ .core_func = try self.box(plan.CoreFunc, .{
                    .signature = shape.signature,
                    .source = .{ .lower = .{ .func = target, .options = try s.options(c.options, shape), .shape = shape, .owner = s.owner } },
                }) };
            },
            .resource_drop, .resource_new, .resource_rep => {
                const name = try s.resource(c.index);
                if (c.kind != .resource_drop) {
                    const local = self.dest.resources.get(name) orelse return error.ResourceNotOwned;
                    if (local.owner != s.owner) return error.ResourceNotOwned;
                }
                return .{ .core_func = try self.box(plan.CoreFunc, .{
                    .signature = .{ .params = &.{.I32}, .results = if (c.kind == .resource_drop) &.{} else &.{.I32} },
                    .source = .{ .resource = .{ .name = name, .kind = c.kind, .owner = s.owner } },
                }) };
            },
        }
    }

    fn capture(self: *Builder, s: *Scope, items: []const p.Item) !plan.Template {
        // Outer aliases can see only indices defined before this declaration.
        const snapshot = try self.box(Scope, .{ .view_of = s, .owner = s.owner, .outer = s.outer });
        for (&snapshot.limits, s.spaces) |*limit, space| limit.* = space.items.len;
        return .{ .items = items, .outer = snapshot };
    }

    fn expand(self: *Builder, t: plan.Template, args: ?*const Namespace, iface: ?String, checking: bool, depth: usize) anyerror!*Scope {
        if (depth > 64) return error.ComponentLimitExceeded;
        try self.spend(1);
        const owner = if (iface != null) t.outer.owner else self.dest.components;
        if (iface == null) self.dest.components += 1;
        const child = try self.box(Scope, .{ .abstract = t.abstract, .outer = t.outer, .owner = owner, .interface = iface, .args = args, .checking = checking, .depth = depth });
        child.visible = .{ .origins = &self.origins };
        try self.process(child, t.items);
        return child;
    }

    fn definition(self: *Builder, s: *Scope, def: p.Definition) anyerror!plan.TypeDef {
        const data: Type = switch (def) {
            .primitive => |t| return .{ .data = t },
            .func => |f| {
                const sig = types.Signature{ .params = try s.fields(self.a, f.params, false), .result = try s.opt(f.result) };
                _ = try abi.shape(self.a, sig, .lower);
                return .{ .func = sig };
            },
            .instance, .component => |items| {
                var template = try self.capture(s, items);
                template.abstract = def == .component;
                const shape = try self.expand(template, null, "", true, s.depth + 1);
                template.structural = shape.structural;
                template.structural_size = shape.structural_size;
                template.shape = &shape.exports;
                template.depth = shape.max_depth + 1;
                if (template.depth > 64) return error.ComponentLimitExceeded;
                return if (def == .instance) .{ .instance = template } else .{ .component = template };
            },
            .resource => |dtor| blk: {
                if (s.interface != null) return error.InvalidResourceDefinition;
                const name = try self.fresh();
                const f = if (dtor) |idx| (try s.get(.core_func, idx)).core_func else null;
                if (f) |func| if (!core.canonicalFunction(func) or !func.signature.eql(.{ .params = &.{.I32}, .results = &.{} })) return error.InvalidDestructor;
                try self.dest.resources.put(self.a, name, .{ .owner = s.owner, .destructor = f });
                break :blk .{ .resource = name };
            },
            .list => |t| .{ .list = try s.val(t) },
            .option => |t| .{ .option = try s.val(t) },
            .result => |r| blk: {
                const pair = try self.a.alloc(types.Field, 2);
                pair[0] = .{ .name = "ok", .ty = try s.opt(r[0]) };
                pair[1] = .{ .name = "err", .ty = try s.opt(r[1]) };
                break :blk .{ .result = pair };
            },
            .own => |idx| .{ .own = try s.resource(idx) },
            .borrow => |idx| .{ .borrow = try s.resource(idx) },
            inline .record, .tuple, .enumeration, .flags, .variant => |entries, tag| blk: {
                if (tag == .flags and entries.len > 32) return error.InvalidFlags;
                if (entries.len == 0) return error.EmptyComponentType;
                break :blk @unionInit(Type, @tagName(tag), try s.fields(self.a, entries, tag == .tuple));
            },
        };
        const t = try self.box(Type, data);
        var m: Meta = .{};
        switch (data) {
            .scalar => {},
            .resource => m.resource = true,
            .own, .borrow => {
                m.resource = true;
                const idx = if (def == .own) def.own else def.borrow;
                try self.origins.put(self.a, t, (try s.typeAt(idx)).data);
            },
            .option, .list => |child| m.add(self.meta(child)),
            inline else => |fields| for (fields) |field| {
                if (field.ty) |ty| m.add(self.meta(ty));
            },
        }
        if (m.size > 1_000_000 or m.depth > 64) return error.ComponentLimitExceeded;
        try self.metadata.put(self.a, t, m);
        return .{ .data = t };
    }

    fn bound(self: *Builder, s: *Scope, name: String, b: p.Bound, actual: ?Entity) anyerror!Entity {
        switch (b) {
            .value => |v| return .{ .value = .{ .ty = try s.val(v), .slot = 0 } },
            .resource => {
                if (actual) |e| {
                    if (e != .type or e.type != .data or e.type.data.* != .resource) return error.ExpectedResource;
                    return e;
                }
                const id = if (s.interface) |iface| blk: {
                    const end = std.mem.lastIndexOfScalar(u8, iface, '@') orelse iface.len;
                    break :blk try std.fmt.allocPrint(self.a, "{s}#{s}", .{ iface[0..end], name });
                } else try self.fresh();
                return .{ .type = .{ .data = try self.box(Type, .{ .resource = id }) } };
            },
            .index => |ref| {
                if (ref.sort == .module) {
                    const mt = (try s.get(.core_type, ref.index)).core_type;
                    if (mt != .module) return error.ExpectedModuleType;
                    return .{ .module = .{ .declared = mt.module } };
                }
                const def = try s.typeAt(ref.index);
                switch (ref.sort) {
                    .type => return .{ .type = def },
                    .func => {
                        if (def != .func) return error.ExpectedFunctionType;
                        s.structural_size +|= 1;
                        const index = self.dest.host_functions;
                        if (!s.checking and actual == null) self.dest.host_functions += 1;
                        return .{ .func = try self.box(plan.Function, .{ .signature = def.func, .source = .{ .host = index } }) };
                    },
                    .instance => {
                        if (def != .instance) return error.ExpectedInstanceType;
                        s.max_depth = @max(s.max_depth, def.instance.depth);
                        if (actual) |e| if (e != .instance) return error.ExpectedInstance;
                        if (!def.instance.structural) s.structural = false;
                        // Cached imports still count towards the cost of remapping
                        // nested component types on each instantiation.
                        if (def.instance.structural) {
                            s.structural_size +|= def.instance.structural_size;
                            if (s.checking and actual == null and s.interface == null)
                                try self.spend(def.instance.structural_size);
                        }
                        if (s.checking and actual == null and (def.instance.structural or (s.interface != null and s.interface.?.len == 0))) return .{ .instance = def.instance.shape.? };
                        const child = try self.expand(def.instance, if (actual) |e| e.instance else null, name, s.checking or actual != null, s.depth + 1);
                        return .{ .instance = &child.exports };
                    },
                    .component => {
                        if (def != .component) return error.ExpectedComponentType;
                        return .{ .component = def.component };
                    },
                    else => return error.InvalidSort,
                }
            },
        }
    }

    fn declare(self: *Builder, s: *Scope, decl: p.Declaration, importing: bool) !void {
        const actual = if (s.args != null and (importing or !s.abstract)) s.args.?.get(decl.name) orelse return error.MissingComponentArgument else null;
        if (decl.bound != .index or (decl.bound.index.sort != .func and decl.bound.index.sort != .instance)) s.structural = false;
        // A function-only namespace has no fresh type identities. Compare its
        // cached shape directly but retain the supplied executable bindings.
        const expected = blk: {
            if (actual != null and decl.bound == .index and decl.bound.index.sort == .instance) {
                const t = try s.typeAt(decl.bound.index.index);
                if (t == .instance and t.instance.structural) break :blk Entity{ .instance = t.instance.shape.? };
            }
            break :blk try self.bound(s, decl.name, decl.bound, actual);
        };
        if (actual) |e| {
            if (e == .component and expected == .component) {
                const wanted = try self.expand(expected.component, null, "", true, s.depth + 1);
                const given = try self.expand(e.component, &wanted.imports, if (e.component.abstract) "" else null, true, s.depth + 1);
                if (!matches(.{ .instance = &given.exports }, .{ .instance = &wanted.exports }, &self.match_budget)) return error.ComponentTypeMismatch;
            } else if (!matches(e, expected, &self.match_budget)) return error.ComponentTypeMismatch;
        }
        var resolved = actual orelse expected;
        if (actual == null and decl.bound == .index and resolved == .type and resolved.type == .data) {
            const src = resolved.type.data;
            if (importing and s.visible.exported.contains(src)) return error.PrivateComponentType;

            resolved = try self.freshType(resolved);
        }
        if (s.interface == null or s.abstract) try s.visible.expose(self.a, if (actual != null and expected == .func) expected else resolved, importing);
        if (resolved == .component) s.max_depth = @max(s.max_depth, resolved.component.depth);
        const table = if (importing) &s.import_names else &s.export_names;
        try table.check(self.a, if (importing) &s.imports else &s.exports, decl.name, resolved);
        try define(self.a, if (importing) &s.imports else &s.exports, decl.name, resolved);
        try s.push(self.a, resolved);
    }

    fn instantiate(self: *Builder, s: *Scope, inst: p.Instance, is_core: bool) anyerror!Entity {
        const args = try s.arguments(self.a, inst.items);
        if (inst.target == null and !is_core) {
            var ns: names.Names = .{};
            for (args.keys(), args.values()) |name, e| {
                try ns.check(self.a, args, name, e);
                if (name.len > 0 and name[0] == '[' and e == .func) try s.visible.expose(self.a, e, false);
            }
        }
        const target = inst.target orelse return if (is_core) .{ .core_instance = args } else .{ .instance = args };
        if (!is_core) {
            const template = (try s.get(.component, target)).component;
            const child = try self.expand(template, args, if (template.abstract) "" else null, s.checking, s.depth + 1);
            return .{ .instance = &child.exports };
        }
        const ref = (try s.get(.module, target)).module;
        if (ref == .declared) {
            if (!core.includes(args, &ref.declared.imports)) return error.CoreImportMismatch;
            return .{ .core_instance = &ref.declared.exports };
        }
        const arc = ref.compiled;
        try self.spend(try core.instantiationSize(arc.value));
        const step = plan.CoreInstantiation{ .arc = arc, .args = args, .slot = self.dest.core_instances };
        const exports = try core.instantiate(self.a, step);
        if (!s.checking) {
            self.dest.core_instances += 1;
            try self.dest.steps.append(self.a, .{ .core = step });
        }
        return .{ .core_instance = exports };
    }

    fn start(self: *Builder, s: *Scope, call: anytype) !void {
        const f = (try s.get(.func, call.index)).func;
        if (call.args.len != f.signature.params.len or call.results != @as(u32, @intFromBool(f.signature.result != null))) return error.StartSignatureMismatch;
        const args = try self.a.alloc(usize, call.args.len);
        for (args, call.args, f.signature.params) |*slot, idx, field| {
            const v = (try s.get(.value, idx)).value;
            if (!v.ty.eql(field.ty.?)) return error.StartSignatureMismatch;
            slot.* = v.slot;
        }
        const slot = if (f.signature.result) |t| blk: {
            const idx = self.dest.values;
            if (!s.checking) self.dest.values += 1;
            try s.push(self.a, .{ .value = .{ .ty = t, .slot = idx } });
            break :blk idx;
        } else null;
        if (!s.checking) try self.dest.steps.append(self.a, .{ .start = .{ .func = f, .args = args, .result = slot } });
    }

    fn process(self: *Builder, s: *Scope, items: []const p.Item) anyerror!void {
        try self.spend(items.len);
        for (items) |item| {
            self.diag.offset = item.offset;
            const e: Entity = switch (item.data) {
                .module => |bytes| blk: {
                    const entry = try self.dest.modules.getOrPut(self.a, item.offset);
                    if (!entry.found_existing) {
                        entry.value_ptr.* = Module.compileArc(self.dest.engine, bytes) catch |err| {
                            _ = self.dest.modules.remove(item.offset);
                            return err;
                        };
                    }
                    if (!entry.found_existing) try core.validateModule(self.a, entry.value_ptr.value);
                    break :blk .{ .module = .{ .compiled = entry.value_ptr.* } };
                },
                .core_type => |t| .{ .core_type = try core.declaration(self.a, s, t) },
                .component => |body| blk: {
                    const t = try self.capture(s, body);
                    if (self.diag.depth == self.diag.path.len) return error.ComponentLimitExceeded;
                    self.diag.path[self.diag.depth] = item.offset;
                    self.diag.depth += 1;
                    _ = try self.expand(t, null, null, true, s.depth + 1);
                    self.diag.depth -= 1;
                    break :blk .{ .component = t };
                },
                .instance => |inst| try self.instantiate(s, inst, false),
                .core_instance => |inst| try self.instantiate(s, inst, true),
                .alias => |a| try self.outerAlias(s, a),
                .definition => |def| .{ .type = try self.definition(s, def) },
                .canonical => |c| try self.canonical(s, c),
                .import => |d| {
                    try self.declare(s, d, true);
                    continue;
                },
                .type_export => |d| {
                    try self.declare(s, d, false);
                    continue;
                },
                .start => |call| {
                    try self.start(s, call);
                    continue;
                },
                .export_item => |exp| blk: {
                    var actual = try s.get(exp.item.ref.sort, exp.item.ref.index);
                    if (exp.ascription) |b| {
                        const expected = try self.bound(s, exp.item.name, b, actual);
                        if (!matches(actual, expected, &self.match_budget)) return error.ExportTypeMismatch;
                        if (actual == .instance) actual = expected;
                        if (actual == .func) actual = .{ .func = try self.box(plan.Function, .{ .source = actual.func.source, .signature = expected.func.signature }) };
                    }
                    actual = try self.freshType(actual);
                    try s.visible.expose(self.a, actual, false);
                    try s.export_names.check(self.a, &s.exports, exp.item.name, actual);
                    try define(self.a, &s.exports, exp.item.name, actual);
                    break :blk actual;
                },
            };
            try s.push(self.a, e);
        }
    }
};

pub fn build(dest: *plan.Plan, items: []const p.Item, diag: *p.Diagnostic) !void {
    var b = Builder{ .a = dest.arena.allocator(), .dest = dest, .diag = diag };
    const root = try b.box(Scope, .{});
    root.visible = .{ .origins = &b.origins };
    dest.components = 1;
    try b.process(root, items);
    dest.imports = root.imports;
    dest.exports = root.exports;
}
