/// host.zig - Host function and linking surface
const std = @import("std");
const core = @import("core");
const store_mod = @import("./store.zig");
const module_mod = @import("./module.zig");

const Allocator = std.mem.Allocator;
const Store = store_mod.Store;
const Module = module_mod.Module;
const FuncType = core.func_type.FuncType;
const Global = core.Global;
const SharedGlobal = core.SharedGlobal;
const SharedTable = core.SharedTable;
const RawVal = core.RawVal;
const Trap = core.Trap;
const TrapCode = core.TrapCode;
const ValType = core.ValType;
const Memory = core.Memory;

pub const HostError = Allocator.Error || error{HostTrap};

/// A readonly runtime view of the current instance passed to host calls.
pub const HostInstance = struct {
    module: *const Module,
    globals: []*Global,
    /// Pointer into the Instance's Memory value (never null for modules with a memory section).
    memory: *Memory,
    tables: []SharedTable,
};

/// Runtime context exposed to host functions.
///
/// This object is created per-host-call and must not be cached.
pub const HostContext = struct {
    store: *Store,
    host_instance: *HostInstance,
    host_data_ptr: ?*anyopaque,
    pending_trap: ?Trap = null,
    // Callback-local memory view for hosts connected over the C ABI.
    borrowed: ?struct { bytes: []u8, wide: bool, alloc: Allocator } = null,

    pub fn init(store: *Store, host_instance: *HostInstance, host_data_ptr: ?*anyopaque) HostContext {
        return .{
            .store = store,
            .host_instance = host_instance,
            .host_data_ptr = host_data_ptr,
        };
    }

    pub fn allocator(self: *HostContext) Allocator {
        if (self.borrowed) |v| return v.alloc;
        return self.store.allocator;
    }

    pub fn memory(self: *HostContext) ?[]u8 {
        if (self.borrowed) |v| return if (v.bytes.len == 0) null else v.bytes;
        const mem = self.host_instance.memory;
        const b = mem.bytes();
        return if (b.len == 0) null else b;
    }

    pub fn user_data(self: *HostContext, comptime T: type) ?*T {
        return self.store.getUserData(T);
    }

    pub fn host_data(self: *HostContext, comptime T: type) ?*T {
        const ptr = self.host_instancePtrCast(T, self.host_data_ptr);
        return ptr;
    }

    pub fn globals(self: *HostContext) []*Global {
        return self.host_instance.globals;
    }

    pub fn tables(self: *HostContext) []SharedTable {
        return self.host_instance.tables;
    }

    pub fn instance(self: *HostContext) *HostInstance {
        return self.host_instance;
    }

    /// True when the guest module uses memory64 linear-memory addresses.
    pub fn memory64(self: *const HostContext) bool {
        if (self.borrowed) |v| return v.wide;
        return self.host_instance.module.memory64();
    }

    /// Read a guest linear-memory pointer from a host-call parameter.
    pub fn guestAddr(self: *const HostContext, val: RawVal) u64 {
        if (self.memory64()) {
            return @bitCast(val.readAs(i64));
        }
        return val.readAs(u32);
    }

    pub fn readBytes(self: *HostContext, ptr: u64, len: usize) HostError![]const u8 {
        const mem = self.memory() orelse {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const start = std.math.cast(usize, ptr) orelse {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const end = std.math.add(usize, start, len) catch {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        if (end > mem.len) {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        }
        return mem[start..end];
    }

    pub fn writeBytes(self: *HostContext, ptr: u64, bytes: []const u8) HostError!void {
        const mem = self.memory() orelse {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const start = std.math.cast(usize, ptr) orelse {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const end = std.math.add(usize, start, bytes.len) catch {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        if (end > mem.len) {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        }
        @memcpy(mem[start..end], bytes);
    }

    pub fn readValue(self: *HostContext, ptr: u64, comptime T: type) HostError!T {
        const bytes = try self.readBytes(ptr, @sizeOf(T));
        return std.mem.bytesToValue(T, bytes[0..@sizeOf(T)]);
    }

    pub fn writeValue(self: *HostContext, ptr: u64, value: anytype) HostError!void {
        var copy = value;
        return self.writeBytes(ptr, std.mem.asBytes(&copy));
    }

    pub fn readSlice(self: *HostContext, ptr: u64, len: usize, comptime T: type) HostError![]align(1) const T {
        const byte_len = std.math.mul(usize, len, @sizeOf(T)) catch {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const bytes = try self.readBytes(ptr, byte_len);
        const typed_ptr: [*]align(1) const T = @ptrCast(bytes.ptr);
        return typed_ptr[0..len];
    }

    pub fn write_value(self: *HostContext, ptr: u32, value: anytype) HostError!void {
        var copy = value;
        return self.writeBytes(ptr, std.mem.asBytes(&copy));
    }

    pub fn read_slice(self: *HostContext, ptr: u32, len: usize, comptime T: type) HostError![]align(1) const T {
        const byte_len = std.math.mul(usize, len, @sizeOf(T)) catch {
            try self.raiseTrap(Trap.fromTrapCode(.MemoryOutOfBounds));
            unreachable;
        };
        const bytes = try self.readBytes(ptr, byte_len);
        const typed_ptr: [*]align(1) const T = @ptrCast(bytes.ptr);
        return typed_ptr[0..len];
    }

    pub fn raiseTrap(self: *HostContext, trap: Trap) HostError!void {
        self.pending_trap = trap;
        return error.HostTrap;
    }

    pub fn takeTrap(self: *HostContext) Trap {
        const trap = self.pending_trap orelse Trap.hostMessage("host trap raised without payload");
        self.pending_trap = null;
        return trap;
    }

    fn host_instancePtrCast(self: *HostContext, comptime T: type, ptr: ?*anyopaque) ?*T {
        _ = self;
        const raw = ptr orelse return null;
        return @ptrCast(@alignCast(raw));
    }
};

pub const HostFuncFn = *const fn (
    host_data: ?*anyopaque,
    ctx: *HostContext,
    params: []const RawVal,
    results: []RawVal,
) HostError!void;

/// A host function together with its opaque host object and declared core-wasm signature.
///
/// `param_types` and `result_types` must remain valid for as long as this value
/// is stored in a [`Linker`] or an instantiated [`Instance`].
pub const HostFunc = struct {
    host_data: ?*anyopaque,
    func: HostFuncFn,
    param_types: []const ValType,
    result_types: []const ValType,

    pub fn init(
        host_data: ?*anyopaque,
        func: HostFuncFn,
        param_types: []const ValType,
        result_types: []const ValType,
    ) HostFunc {
        return .{
            .host_data = host_data,
            .func = func,
            .param_types = param_types,
            .result_types = result_types,
        };
    }

    pub fn call(
        self: HostFunc,
        ctx: *HostContext,
        params: []const RawVal,
        results: []RawVal,
    ) HostError!void {
        return self.func(self.host_data, ctx, params, results);
    }

    pub fn matches(self: HostFunc, func_type: FuncType) bool {
        return ValType.eqlSlice(self.param_types, func_type.params()) and
            ValType.eqlSlice(self.result_types, func_type.results());
    }
};

/// Two-level string map: module name -> function name -> HostFunc.
pub const Linker = struct {
    map: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(HostFunc)),
    /// Two-level string map for imported globals: module name -> global name -> RawVal (initial value).
    global_map: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(RawVal)),
    /// Two-level string map for shared Global handles: module name -> global name -> SharedGlobal.
    global_handle_map: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(SharedGlobal)),
    /// Two-level string map for imported memories: module name -> field name -> Memory.
    memory_map: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(Memory)),
    /// Two-level string map for imported tables: module name -> field name -> SharedTable.
    table_map: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(SharedTable)),

    pub const empty: Linker = .{
        .map = .empty,
        .global_map = .empty,
        .global_handle_map = .empty,
        .memory_map = .empty,
        .table_map = .empty,
    };

    pub fn define(
        self: *Linker,
        allocator: Allocator,
        module_name: []const u8,
        func_name: []const u8,
        host_func: HostFunc,
    ) Allocator.Error!void {
        const gop = try self.map.getOrPut(allocator, module_name);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.put(allocator, func_name, host_func);
    }

    pub fn get(
        self: *const Linker,
        module_name: []const u8,
        func_name: []const u8,
    ) ?HostFunc {
        const inner = self.map.get(module_name) orelse return null;
        return inner.get(func_name);
    }

    /// Register a global import value with the linker.
    /// The module_name and global_name keys are not copied; the caller must ensure they remain valid.
    pub fn defineGlobal(
        self: *Linker,
        allocator: Allocator,
        module_name: []const u8,
        global_name: []const u8,
        value: RawVal,
    ) Allocator.Error!void {
        const gop = try self.global_map.getOrPut(allocator, module_name);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.put(allocator, global_name, value);
    }

    /// Look up a global import value by (module_name, global_name).
    pub fn getGlobal(
        self: *const Linker,
        module_name: []const u8,
        global_name: []const u8,
    ) ?RawVal {
        const inner = self.global_map.get(module_name) orelse return null;
        return inner.get(global_name);
    }

    pub fn defineGlobalHandle(
        self: *Linker,
        allocator: Allocator,
        module_name: []const u8,
        global_name: []const u8,
        global: SharedGlobal,
    ) Allocator.Error!void {
        const gop = try self.global_handle_map.getOrPut(allocator, module_name);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.put(allocator, global_name, global.clone());
    }

    pub fn getGlobalHandle(
        self: *const Linker,
        module_name: []const u8,
        global_name: []const u8,
    ) ?SharedGlobal {
        const inner = self.global_handle_map.get(module_name) orelse return null;
        return inner.get(global_name);
    }

    /// Register an imported linear memory with the linker.
    /// The module_name and field_name keys are not copied; the caller must ensure they remain valid.
    pub fn defineMemory(
        self: *Linker,
        allocator: Allocator,
        module_name: []const u8,
        field_name: []const u8,
        memory: Memory,
    ) Allocator.Error!void {
        const gop = try self.memory_map.getOrPut(allocator, module_name);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.put(allocator, field_name, memory.clone());
    }

    /// Look up an imported linear memory by (module_name, field_name).
    pub fn getMemory(
        self: *const Linker,
        module_name: []const u8,
        field_name: []const u8,
    ) ?Memory {
        const inner = self.memory_map.get(module_name) orelse return null;
        return inner.get(field_name);
    }

    pub fn defineTable(
        self: *Linker,
        allocator: Allocator,
        module_name: []const u8,
        field_name: []const u8,
        table: SharedTable,
    ) Allocator.Error!void {
        const gop = try self.table_map.getOrPut(allocator, module_name);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.put(allocator, field_name, table.clone());
    }

    pub fn getTable(
        self: *const Linker,
        module_name: []const u8,
        field_name: []const u8,
    ) ?SharedTable {
        const inner = self.table_map.get(module_name) orelse return null;
        return inner.get(field_name);
    }

    pub fn deinit(self: *Linker, allocator: Allocator) void {
        var it = self.map.valueIterator();
        while (it.next()) |inner| {
            inner.deinit(allocator);
        }
        self.map.deinit(allocator);
        var git = self.global_map.valueIterator();
        while (git.next()) |inner| {
            inner.deinit(allocator);
        }
        self.global_map.deinit(allocator);
        var gh_it = self.global_handle_map.valueIterator();
        while (gh_it.next()) |inner| {
            var entry_it = inner.iterator();
            while (entry_it.next()) |entry| {
                var g = entry.value_ptr.*;
                g.deinit();
            }
            inner.deinit(allocator);
        }
        self.global_handle_map.deinit(allocator);
        var mem_it = self.memory_map.valueIterator();
        while (mem_it.next()) |inner| {
            var entry_it = inner.iterator();
            while (entry_it.next()) |entry| {
                var mem = entry.value_ptr.*;
                mem.deinit();
            }
            inner.deinit(allocator);
        }
        self.memory_map.deinit(allocator);
        var tbl_it = self.table_map.valueIterator();
        while (tbl_it.next()) |inner| {
            var entry_it = inner.iterator();
            while (entry_it.next()) |entry| {
                var t = entry.value_ptr.*;
                t.deinit();
            }
            inner.deinit(allocator);
        }
        self.table_map.deinit(allocator);
        self.* = .empty;
    }
};
