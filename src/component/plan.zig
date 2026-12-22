const std = @import("std");
const zigrc = @import("zigrc");
const module = @import("../wasmz/module.zig");
const Engine = @import("../engine/root.zig").Engine;
const parser = @import("parser.zig");
const types = @import("types.zig");
const abi = @import("canonical.zig");
const validate = @import("validate.zig");

pub const Namespace = std.StringArrayHashMapUnmanaged(Entity);
pub const Template = struct { structural: bool = false, structural_size: usize = 1, shape: ?*const Namespace = null, depth: usize = 0, abstract: bool = false, items: []const parser.Item, outer: *validate.Scope };
pub const TypeDef = union(enum) {
    data: *const types.Type,
    func: types.Signature,
    instance: Template,
    component: Template,
};
pub const ModuleType = struct { imports: Namespace = .empty, exports: Namespace = .empty };
pub const CoreType = union(enum) { func: abi.CoreSignature, module: *ModuleType };
pub const ModuleRef = union(enum) { compiled: module.ArcModule, declared: *ModuleType };
pub const CoreExport = struct { external: ?parser.CoreExternal = null, slot: usize, index: u32, name: []const u8, module: ?*const module.Module };
pub const Options = struct {
    encoding: @FieldType(parser.Options, "encoding"),
    memory: ?CoreExport,
    realloc: ?*const CoreFunc,
    post_return: ?*const CoreFunc,
};
pub const Function = struct {
    signature: types.Signature,
    source: union(enum) {
        host: usize,
        lift: struct { func: *const CoreFunc, options: Options, shape: abi.Shape, owner: usize },
    },
};
pub const CoreFunc = struct {
    signature: abi.CoreSignature,
    source: union(enum) {
        exported: CoreExport,
        lower: struct { func: *const Function, options: Options, shape: abi.Shape, owner: usize },
        resource: struct { kind: @FieldType(parser.Canonical, "kind"), name: []const u8, owner: usize },
    },
};
pub const Entity = union(parser.Sort) {
    core_func: *const CoreFunc,
    table: CoreExport,
    memory: CoreExport,
    global: CoreExport,
    tag: CoreExport,
    core_type: CoreType,
    module: ModuleRef,
    core_instance: *const Namespace,
    func: *const Function,
    value: struct { ty: *const types.Type, slot: usize },
    type: TypeDef,
    component: Template,
    instance: *const Namespace,
};
pub const CoreInstantiation = struct { arc: module.ArcModule, args: *const Namespace, slot: usize };
pub const Step = union(enum) {
    core: CoreInstantiation,
    start: struct { func: *const Function, args: []const usize, result: ?usize },
};
pub const Resource = struct { owner: usize, destructor: ?*const CoreFunc };

pub const Plan = struct {
    engine: Engine,
    arena: std.heap.ArenaAllocator,
    modules: std.AutoHashMapUnmanaged(usize, module.ArcModule) = .empty,
    imports: Namespace = .empty,
    exports: Namespace = .empty,
    resources: std.StringHashMapUnmanaged(Resource) = .empty,
    steps: std.ArrayList(Step) = .empty,
    host_functions: usize = 0,
    core_instances: usize = 0,
    components: usize = 0,
    values: usize = 0,

    fn deinit(self: *Plan) void {
        var it = self.modules.valueIterator();
        while (it.next()) |arc| {
            if (arc.releaseUnwrap()) |m| {
                var owned = m;
                owned.deinit();
            }
        }
        self.arena.deinit();
        self.engine.deinit();
    }
};

pub const Component = struct {
    handle: zigrc.Arc(Plan),

    pub fn compile(engine: Engine, bytes: []const u8) !Component {
        var diag: parser.Diagnostic = .{};
        return compileWithDiagnostic(engine, bytes, &diag);
    }

    pub fn compileWithDiagnostic(engine: Engine, bytes: []const u8, diag: *parser.Diagnostic) !Component {
        const a = engine.allocator();
        const c = Component{ .handle = try zigrc.Arc(Plan).init(a, .{ .engine = engine, .arena = .init(a) }) };
        c.handle.value.engine = engine.clone();
        errdefer c.deinit();
        const arena = c.handle.value.arena.allocator();
        const source = try arena.dupe(u8, bytes);
        const items = try parser.parse(arena, source, diag);
        try validate.build(c.handle.value, items, diag);
        return c;
    }

    pub fn retain(self: Component) Component {
        return .{ .handle = self.handle.retain() };
    }

    pub fn deinit(self: Component) void {
        var plan = self.handle.releaseUnwrap() orelse return;
        plan.deinit();
    }

    pub fn imports(self: Component) *const Namespace {
        return &self.handle.value.imports;
    }

    pub fn exports(self: Component) *const Namespace {
        return &self.handle.value.exports;
    }
};
