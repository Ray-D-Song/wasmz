const std = @import("std");
const core = @import("core");
const plan = @import("plan.zig");
const link = @import("linker.zig");
const codec = @import("codec.zig");
const abi = @import("canonical.zig");
const resources = @import("resources.zig");
const Store = @import("../wasmz/store.zig").Store;
const vm = @import("../wasmz/instance.zig");
const host = @import("../wasmz/host.zig");
const Allocator = std.mem.Allocator;
const Raw = core.RawVal;
const Value = codec.Value;

const Gate = struct { entered: bool = false, can_leave: bool = true };

const Thunk = struct {
    instance: *Instance,
    func: *const plan.CoreFunc,

    fn invoke(data: ?*anyopaque, ctx: *host.HostContext, args: []const Raw, out: []Raw) host.HostError!void {
        const self: *Thunk = @ptrCast(@alignCast(data.?));
        const inst = self.instance;
        inst.coreCall(self.func, args, out) catch |err| {
            if (inst.cause == null) inst.cause = err;
            return ctx.raiseTrap(vm.Trap.hostMessage(@errorName(err)));
        };
    }
};

const Frame = struct {
    instance: *Instance,
    options: plan.Options,
    owner: usize,
    scope: resources.Scope,

    fn init(inst: *Instance, options: plan.Options, owner: usize) Frame {
        return .{ .instance = inst, .options = options, .owner = owner, .scope = .{ .table = &inst.table } };
    }

    fn conversion(self: *Frame, a: Allocator) codec.Codec {
        return .{
            .arena = a,
            .encoding = self.options.encoding,
            .memory = if (self.options.memory) |e| &self.instance.modules[e.slot].memory else null,
            .context = self,
            .allocate = allocate,
            .scope = &self.scope,
            .owner = self.owner,
            .component = self.instance.component.handle.value,
        };
    }

    fn allocate(ctx: ?*anyopaque, alignment: u32, len: u32) anyerror!u32 {
        const self: *Frame = @ptrCast(@alignCast(ctx.?));
        const f = self.options.realloc orelse return error.MissingRealloc;
        const gate = &self.instance.gates[self.owner];
        const prior = gate.can_leave;
        gate.can_leave = false;
        defer gate.can_leave = prior;
        var raw: [1]Raw = undefined;
        try self.instance.coreCall(f, &.{ Raw.fromBits64(0), Raw.fromBits64(0), Raw.from(alignment), Raw.from(len) }, &raw);
        return raw[0].readAs(u32);
    }
};

pub const Instance = struct {
    component: plan.Component,
    store: Store,
    arena: std.heap.ArenaAllocator,
    modules: []vm.Instance = &.{},
    initialized: usize = 0,
    gates: []Gate = &.{},
    ids: []const u32 = &.{},
    table: resources.Table,
    provider: ?link.Host = null,
    trap: ?vm.Trap = null,
    cause: ?anyerror = null,
    depth: usize = 0,
    busy: bool = false,
    failed: bool = false,

    pub fn init(a: Allocator, io: std.Io, component: plan.Component, linker: link.Linker, diag: *link.Diagnostic) !*Instance {
        const p = component.handle.value;
        const inst = try a.create(Instance);
        const store = Store.init(a, p.engine, io) catch |err| {
            a.destroy(inst);
            return err;
        };
        inst.* = .{ .component = component.retain(), .store = store, .arena = .init(a), .table = .{ .allocator = a } };
        errdefer inst.deinit();
        const arena = inst.arena.allocator();
        inst.ids = try linker.link(arena, component, diag);
        if (linker.host) |callbacks| {
            var provider = callbacks;
            provider.context = try callbacks.init(callbacks.context, a);
            inst.provider = provider;
        } else if (inst.ids.len != 0) return error.MissingComponentHost;
        inst.modules = try arena.alloc(vm.Instance, p.core_instances);
        inst.gates = try arena.alloc(Gate, p.components);
        @memset(inst.gates, .{});
        const values = try arena.alloc(Value, p.values);
        for (p.steps.items) |step| switch (step) {
            .core => |m| try inst.instantiate(m),
            .start => |start| {
                const args = try arena.alloc(Value, start.args.len);
                for (args, start.args) |*arg, slot| arg.* = values[slot];
                const result = try inst.invoke(arena, start.func, args);
                if (start.result) |slot| values[slot] = result;
            },
        };
        return inst;
    }

    pub fn deinit(self: *Instance) void {
        const a = self.store.allocator;
        if (self.trap) |*trap| trap.deinit();
        while (self.initialized > 0) {
            self.initialized -= 1;
            self.modules[self.initialized].deinit();
        }
        self.table.deinit();
        if (self.provider) |p| p.deinit(p.context);
        self.arena.deinit();
        self.store.deinit();
        self.component.deinit();
        a.destroy(self);
    }

    fn instantiate(self: *Instance, step: plan.CoreInstantiation) !void {
        var imports = host.Linker.empty;
        const a = self.store.allocator;
        defer imports.deinit(a);
        for (step.args.keys(), step.args.values()) |namespace, arg| {
            if (arg != .core_instance) return error.InvalidCoreArgument;
            for (arg.core_instance.keys(), arg.core_instance.values()) |name, e| switch (e) {
                .core_func => |f| {
                    const thunk = try self.arena.allocator().create(Thunk);
                    thunk.* = .{ .instance = self, .func = f };
                    try imports.define(a, namespace, name, host.HostFunc.init(thunk, Thunk.invoke, f.signature.params, f.signature.results));
                },
                .memory => |m| try imports.defineMemory(a, namespace, name, self.modules[m.slot].exportMemory(m.name) orelse return error.MissingMemory),
                .table => |t| try imports.defineTable(a, namespace, name, self.modules[t.slot].exportTable(t.name) orelse return error.InvalidTableIndex),
                .global => |g| try imports.defineGlobalHandle(a, namespace, name, self.modules[g.slot].exportGlobal(g.name) orelse return error.InvalidGlobalIndex),
                .tag => {},
                else => return error.InvalidCoreArgument,
            };
        }
        const budget = &self.store.memory_budget;
        const previous = budget.linear_bytes;
        const additional = if (step.arc.value.memory) |m| try std.math.mul(u64, m.min_pages, core.WASM_PAGE_SIZE) else 0;
        if (!budget.canGrow(additional)) return error.MemoryLimitExceeded;
        const module = &self.modules[step.slot];
        module.* = vm.Instance.init(&self.store, step.arc.retain(), imports) catch |err| {
            step.arc.release();
            return err;
        };
        self.initialized += 1;
        budget.recordLinearGrow(previous + additional);
        if (step.arc.value.start_function) |idx| try self.run(module, idx, &.{}, &.{});
    }

    fn run(self: *Instance, module: *vm.Instance, index: u32, args: []const Raw, out: []Raw) !void {
        switch (try module.callByIndex(index, args)) {
            .ok => {
                const values = module.lastResults();
                if (values.len != out.len) return error.CoreSignatureMismatch;
                @memcpy(out, values);
            },
            .trap => |t| {
                if (self.trap == null) {
                    self.trap = t;
                } else {
                    var outer = t;
                    outer.deinit();
                }
                return self.cause orelse error.ComponentTrap;
            },
        }
    }

    fn coreCall(self: *Instance, f: *const plan.CoreFunc, args: []const Raw, out: []Raw) anyerror!void {
        if (self.depth >= 128) return error.ComponentStackOverflow;
        self.depth += 1;
        defer self.depth -= 1;
        switch (f.source) {
            .exported => |e| try self.run(&self.modules[e.slot], e.index, args, out),
            .resource => |r| {
                if (!self.gates[r.owner].can_leave) return error.CannotLeaveComponent;
                const n = args[0].readAs(u32);
                switch (r.kind) {
                    .resource_new => out[0] = Raw.from(try self.table.insert(r.owner, .{ .name = r.name, .rep = n })),
                    .resource_rep => out[0] = Raw.from(try self.table.rep(r.owner, r.name, n)),
                    .resource_drop => {
                        const h = try self.table.remove(r.owner, r.name, n, false);
                        if (h.borrowed) return;
                        if (self.component.handle.value.resources.get(r.name)) |resource| {
                            if (resource.owner != r.owner and self.gates[resource.owner].entered) return error.CannotEnterComponent;
                            if (resource.destructor) |dtor| try self.coreCall(dtor, &.{Raw.from(h.rep)}, &.{});
                        } else {
                            const p = self.provider orelse return error.MissingComponentHost;
                            try p.drop(p.context, h);
                        }
                    },
                    else => unreachable,
                }
            },
            .lower => |lower| {
                if (!self.gates[lower.owner].can_leave) return error.CannotLeaveComponent;
                var temp = std.heap.ArenaAllocator.init(self.store.allocator);
                defer temp.deinit();
                var frame = Frame.init(self, lower.options, lower.owner);
                defer frame.scope.deinit();
                var c = frame.conversion(temp.allocator());
                var slots: [17]Raw = undefined;
                @memcpy(slots[0..args.len], args);
                const src: codec.Cursor = if (lower.shape.indirect_params) .{ .ptr = args[0].readAs(u32) } else .{ .flat = slots[0..args.len] };
                const input = try c.lift(&.{ .tuple = lower.func.signature.params }, src);
                const result = try self.invoke(temp.allocator(), lower.func, input.items);
                if (lower.func.signature.result) |ty| {
                    const dst: codec.Cursor = if (lower.shape.indirect_result) .{ .ptr = args[args.len - 1].readAs(u32) } else .{ .flat = out };
                    try c.lower(ty, dst, result);
                }
                try frame.scope.finish();
            },
        }
    }

    fn invoke(self: *Instance, arena: Allocator, f: *const plan.Function, args: []const Value) anyerror!Value {
        if (args.len != f.signature.params.len) return error.ValueTypeMismatch;
        switch (f.source) {
            .host => |i| {
                const p = self.provider orelse return error.MissingComponentHost;
                return p.call(p.context, arena, self.ids[i], args);
            },
            .lift => |lift| {
                const gate = &self.gates[lift.owner];
                if (gate.entered) return error.CannotEnterComponent;
                gate.entered = true;
                defer gate.entered = false;
                var frame = Frame.init(self, lift.options, lift.owner);
                defer frame.scope.deinit();
                var c = frame.conversion(arena);
                var params: [16]Raw = undefined;
                var results: [1]Raw = undefined;
                const input = params[0..lift.shape.signature.params.len];
                const output = results[0..lift.shape.signature.results.len];
                const tuple = @import("types.zig").Type{ .tuple = f.signature.params };
                const dst: codec.Cursor = if (lift.shape.indirect_params) blk: {
                    const layout = try abi.layout(&tuple);
                    const ptr = try c.alloc(layout.alignment, layout.size);
                    input[0] = Raw.from(ptr);
                    break :blk .{ .ptr = ptr };
                } else .{ .flat = input };
                try c.lower(&tuple, dst, .{ .items = args });
                try self.coreCall(lift.func, input, output);
                const result: Value = if (f.signature.result) |ty| try c.lift(ty, if (lift.shape.indirect_result) .{ .ptr = output[0].readAs(u32) } else .{ .flat = output }) else .unit;
                if (lift.options.post_return) |post| try self.coreCall(post, output, &.{});
                try frame.scope.finish();
                return result;
            },
        }
    }

    pub fn call(self: *Instance, arena: Allocator, f: *const plan.Function, args: []const Value) !Value {
        if (self.busy or self.failed) return error.CannotEnterComponent;
        self.busy = true;
        defer self.busy = false;
        errdefer self.failed = true;
        return self.invoke(arena, f, args);
    }
};
