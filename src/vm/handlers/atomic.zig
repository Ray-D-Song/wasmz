/// handlers_atomic.zig — M3 threaded-dispatch atomic instruction handlers
///
/// atomic_fence, atomic_load, atomic_store, atomic_rmw, atomic_cmpxchg,
/// atomic_notify, atomic_wait32, atomic_wait64
const std = @import("std");
const builtin = @import("builtin");
const ir = @import("../../compiler/ir.zig");
const encode = @import("../../compiler/encode/encode.zig");
const dispatch = @import("../dispatch.zig");
const core = @import("core");
const arch = core.platform;
const common = @import("common.zig");

const RawVal = dispatch.RawVal;
const Trap = dispatch.Trap;
const Handler = dispatch.Handler;
const DispatchState = dispatch.DispatchState;
const ExecEnv = dispatch.ExecEnv;

const readOps = common.readOps;
const stride = common.stride;
const trapReturn = common.trapReturn;
const effectiveAddr = common.effectiveAddr;

inline fn nonAtomicLoad(comptime T: type, ptr: [*]u8) T {
    return std.mem.bytesAsValue(T, ptr[0..@sizeOf(T)]).*;
}

inline fn nonAtomicStore(comptime T: type, ptr: [*]u8, val: T) void {
    std.mem.bytesAsValue(T, ptr[0..@sizeOf(T)]).* = val;
}

inline fn nonAtomicRmw(comptime T: type, ptr: [*]u8, op: ir.AtomicRmwOp, val: T) T {
    const slot = std.mem.bytesAsValue(T, ptr[0..@sizeOf(T)]);
    const old = slot.*;
    slot.* = switch (op) {
        .add => old +% val,
        .sub => old -% val,
        .@"and" => old & val,
        .@"or" => old | val,
        .xor => old ^ val,
        .xchg => val,
    };
    return old;
}

inline fn nonAtomicCmpxchg(comptime T: type, ptr: [*]u8, expected: T, replacement: T) T {
    const slot = std.mem.bytesAsValue(T, ptr[0..@sizeOf(T)]);
    const old = slot.*;
    if (old == expected) slot.* = replacement;
    return old;
}

// atomic_fence

pub fn handle_atomic_fence(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    if (comptime !builtin.single_threaded) {
        const Fence = struct {
            threadlocal var dummy: u8 = 0;
        };
        _ = @atomicRmw(u8, &Fence.dummy, .Or, 0, .seq_cst);
    }
    dispatch.next(ip, stride(encode.ops.OpsNone), slots, frame, env, r0, fp0);
}

// atomic_load

pub fn handle_atomic_load(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicLoad, ip);
    const mem = frame.memSlice();
    const width: ir.AtomicWidth = @fromBackingInt(ops.width);
    const ty: ir.AtomicType = @fromBackingInt(ops.ty);
    const access_size = width.byteSize();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, access_size, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % access_size != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const raw_ptr: [*]u8 = mem.ptr + ea;
    const atomic_u = arch.AtomicUint;
    const val: u64 = if (comptime builtin.single_threaded) switch (width) {
        .@"8" => nonAtomicLoad(u8, raw_ptr),
        .@"16" => nonAtomicLoad(u16, raw_ptr),
        .@"32" => nonAtomicLoad(u32, raw_ptr),
        .@"64" => nonAtomicLoad(u64, raw_ptr),
    } else switch (width) {
        .@"8" => @atomicLoad(u8, @as(*u8, @ptrCast(raw_ptr)), .seq_cst),
        .@"16" => @atomicLoad(u16, @as(*u16, @ptrCast(@alignCast(raw_ptr))), .seq_cst),
        .@"32" => @atomicLoad(u32, @as(*u32, @ptrCast(@alignCast(raw_ptr))), .seq_cst),
        .@"64" => @atomicLoad(atomic_u, @as(*atomic_u, @ptrCast(@alignCast(raw_ptr))), .seq_cst),
    };
    slots[ops.dst] = switch (ty) {
        .i32 => RawVal.from(@as(i32, @bitCast(@as(u32, @truncate(val))))),
        .i64 => RawVal.from(@as(i64, @bitCast(@as(u64, val)))),
    };
    dispatch.next(ip, stride(encode.ops.OpsAtomicLoad), slots, frame, env, r0, fp0);
}

// atomic_store

pub fn handle_atomic_store(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicStore, ip);
    const mem = frame.memSlice();
    const width: ir.AtomicWidth = @fromBackingInt(ops.width);
    const ty: ir.AtomicType = @fromBackingInt(ops.ty);
    const access_size = width.byteSize();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, access_size, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % access_size != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const raw_ptr: [*]u8 = mem.ptr + ea;
    const atomic_u = arch.AtomicUint;
    const src_val: u64 = switch (ty) {
        .i32 => @as(u64, @as(u32, @bitCast(slots[ops.src].readAs(i32)))),
        .i64 => @as(u64, @bitCast(slots[ops.src].readAs(i64))),
    };
    if (comptime builtin.single_threaded) {
        switch (width) {
            .@"8" => nonAtomicStore(u8, raw_ptr, @truncate(src_val)),
            .@"16" => nonAtomicStore(u16, raw_ptr, @truncate(src_val)),
            .@"32" => nonAtomicStore(u32, raw_ptr, @truncate(src_val)),
            .@"64" => nonAtomicStore(u64, raw_ptr, src_val),
        }
    } else switch (width) {
        .@"8" => @atomicStore(u8, @as(*u8, @ptrCast(raw_ptr)), @truncate(src_val), .seq_cst),
        .@"16" => @atomicStore(u16, @as(*u16, @ptrCast(@alignCast(raw_ptr))), @truncate(src_val), .seq_cst),
        .@"32" => @atomicStore(u32, @as(*u32, @ptrCast(@alignCast(raw_ptr))), @truncate(src_val), .seq_cst),
        .@"64" => @atomicStore(atomic_u, @as(*atomic_u, @ptrCast(@alignCast(raw_ptr))), @truncate(src_val), .seq_cst),
    }
    dispatch.next(ip, stride(encode.ops.OpsAtomicStore), slots, frame, env, r0, fp0);
}

// atomic_rmw

pub fn handle_atomic_rmw(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicRmw, ip);
    const mem = frame.memSlice();
    const width: ir.AtomicWidth = @fromBackingInt(ops.width);
    const ty: ir.AtomicType = @fromBackingInt(ops.ty);
    const rmw_op: ir.AtomicRmwOp = @fromBackingInt(ops.op);
    const access_size = width.byteSize();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, access_size, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % access_size != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const raw_ptr: [*]u8 = mem.ptr + ea;
    const src_val: u64 = switch (ty) {
        .i32 => @as(u64, @as(u32, @bitCast(slots[ops.src].readAs(i32)))),
        .i64 => @as(u64, @bitCast(slots[ops.src].readAs(i64))),
    };

    const old: u64 = if (comptime builtin.single_threaded) switch (width) {
        .@"8" => nonAtomicRmw(u8, raw_ptr, rmw_op, @truncate(src_val)),
        .@"16" => nonAtomicRmw(u16, raw_ptr, rmw_op, @truncate(src_val)),
        .@"32" => nonAtomicRmw(u32, raw_ptr, rmw_op, @truncate(src_val)),
        .@"64" => nonAtomicRmw(u64, raw_ptr, rmw_op, src_val),
    } else switch (width) {
        .@"8" => blk: {
            const p = @as(*u8, @ptrCast(raw_ptr));
            const v: u8 = @truncate(src_val);
            break :blk switch (rmw_op) {
                .add => @atomicRmw(u8, p, .Add, v, .seq_cst),
                .sub => @atomicRmw(u8, p, .Sub, v, .seq_cst),
                .@"and" => @atomicRmw(u8, p, .And, v, .seq_cst),
                .@"or" => @atomicRmw(u8, p, .Or, v, .seq_cst),
                .xor => @atomicRmw(u8, p, .Xor, v, .seq_cst),
                .xchg => @atomicRmw(u8, p, .Xchg, v, .seq_cst),
            };
        },
        .@"16" => blk: {
            const p = @as(*u16, @ptrCast(@alignCast(raw_ptr)));
            const v: u16 = @truncate(src_val);
            break :blk switch (rmw_op) {
                .add => @atomicRmw(u16, p, .Add, v, .seq_cst),
                .sub => @atomicRmw(u16, p, .Sub, v, .seq_cst),
                .@"and" => @atomicRmw(u16, p, .And, v, .seq_cst),
                .@"or" => @atomicRmw(u16, p, .Or, v, .seq_cst),
                .xor => @atomicRmw(u16, p, .Xor, v, .seq_cst),
                .xchg => @atomicRmw(u16, p, .Xchg, v, .seq_cst),
            };
        },
        .@"32" => blk: {
            const p = @as(*u32, @ptrCast(@alignCast(raw_ptr)));
            const v: u32 = @truncate(src_val);
            break :blk switch (rmw_op) {
                .add => @atomicRmw(u32, p, .Add, v, .seq_cst),
                .sub => @atomicRmw(u32, p, .Sub, v, .seq_cst),
                .@"and" => @atomicRmw(u32, p, .And, v, .seq_cst),
                .@"or" => @atomicRmw(u32, p, .Or, v, .seq_cst),
                .xor => @atomicRmw(u32, p, .Xor, v, .seq_cst),
                .xchg => @atomicRmw(u32, p, .Xchg, v, .seq_cst),
            };
        },
        .@"64" => blk: {
            const atomic_u = arch.AtomicUint;
            const p = @as(*atomic_u, @ptrCast(@alignCast(raw_ptr)));
            const v: atomic_u = @truncate(src_val);
            break :blk switch (rmw_op) {
                .add => @atomicRmw(atomic_u, p, .Add, v, .seq_cst),
                .sub => @atomicRmw(atomic_u, p, .Sub, v, .seq_cst),
                .@"and" => @atomicRmw(atomic_u, p, .And, v, .seq_cst),
                .@"or" => @atomicRmw(atomic_u, p, .Or, v, .seq_cst),
                .xor => @atomicRmw(atomic_u, p, .Xor, v, .seq_cst),
                .xchg => @atomicRmw(atomic_u, p, .Xchg, v, .seq_cst),
            };
        },
    };
    slots[ops.dst] = switch (ty) {
        .i32 => RawVal.from(@as(i32, @bitCast(@as(u32, @truncate(old))))),
        .i64 => RawVal.from(@as(i64, @bitCast(old))),
    };
    dispatch.next(ip, stride(encode.ops.OpsAtomicRmw), slots, frame, env, r0, fp0);
}

// atomic_cmpxchg

pub fn handle_atomic_cmpxchg(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicCmpxchg, ip);
    const mem = frame.memSlice();
    const width: ir.AtomicWidth = @fromBackingInt(ops.width);
    const ty: ir.AtomicType = @fromBackingInt(ops.ty);
    const access_size = width.byteSize();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, access_size, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % access_size != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const raw_ptr: [*]u8 = mem.ptr + ea;
    const exp_val: u64 = switch (ty) {
        .i32 => @as(u64, @as(u32, @bitCast(slots[ops.expected].readAs(i32)))),
        .i64 => @as(u64, @bitCast(slots[ops.expected].readAs(i64))),
    };
    const rep_val: u64 = switch (ty) {
        .i32 => @as(u64, @as(u32, @bitCast(slots[ops.replacement].readAs(i32)))),
        .i64 => @as(u64, @bitCast(slots[ops.replacement].readAs(i64))),
    };

    const old: u64 = if (comptime builtin.single_threaded) switch (width) {
        .@"8" => nonAtomicCmpxchg(u8, raw_ptr, @truncate(exp_val), @truncate(rep_val)),
        .@"16" => nonAtomicCmpxchg(u16, raw_ptr, @truncate(exp_val), @truncate(rep_val)),
        .@"32" => nonAtomicCmpxchg(u32, raw_ptr, @truncate(exp_val), @truncate(rep_val)),
        .@"64" => nonAtomicCmpxchg(u64, raw_ptr, exp_val, rep_val),
    } else switch (width) {
        .@"8" => blk: {
            const p = @as(*u8, @ptrCast(raw_ptr));
            const e: u8 = @truncate(exp_val);
            const r: u8 = @truncate(rep_val);
            const result = @cmpxchgStrong(u8, p, e, r, .seq_cst, .seq_cst);
            break :blk result orelse e;
        },
        .@"16" => blk: {
            const p = @as(*u16, @ptrCast(@alignCast(raw_ptr)));
            const e: u16 = @truncate(exp_val);
            const r: u16 = @truncate(rep_val);
            const result = @cmpxchgStrong(u16, p, e, r, .seq_cst, .seq_cst);
            break :blk result orelse e;
        },
        .@"32" => blk: {
            const p = @as(*u32, @ptrCast(@alignCast(raw_ptr)));
            const e: u32 = @truncate(exp_val);
            const r: u32 = @truncate(rep_val);
            const result = @cmpxchgStrong(u32, p, e, r, .seq_cst, .seq_cst);
            break :blk result orelse e;
        },
        .@"64" => blk: {
            const atomic_u = arch.AtomicUint;
            const p = @as(*atomic_u, @ptrCast(@alignCast(raw_ptr)));
            const exp: atomic_u = @truncate(exp_val);
            const rep: atomic_u = @truncate(rep_val);
            const result = @cmpxchgStrong(atomic_u, p, exp, rep, .seq_cst, .seq_cst);
            break :blk result orelse exp;
        },
    };
    slots[ops.dst] = switch (ty) {
        .i32 => RawVal.from(@as(i32, @bitCast(@as(u32, @truncate(old))))),
        .i64 => RawVal.from(@as(i64, @bitCast(old))),
    };
    dispatch.next(ip, stride(encode.ops.OpsAtomicCmpxchg), slots, frame, env, r0, fp0);
}

// atomic_notify

pub fn handle_atomic_notify(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicNotify, ip);
    const mem = frame.memSlice();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, 4, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % 4 != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const count = @as(u32, @bitCast(slots[ops.count].readAs(i32)));
    const woken = env.memory.notify(ea, count);
    slots[ops.dst] = RawVal.from(@as(i32, @bitCast(woken)));
    dispatch.next(ip, stride(encode.ops.OpsAtomicNotify), slots, frame, env, r0, fp0);
}

// atomic_wait32

pub fn handle_atomic_wait32(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicWait32, ip);

    if (!env.memory.isShared()) {
        trapReturn(frame, .UnsharedMemoryWait);
        return;
    }

    const mem = frame.memSlice();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, 4, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % 4 != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const expected = @as(u32, @bitCast(slots[ops.expected].readAs(i32)));
    const timeout_ns = slots[ops.timeout].readAs(i64);
    const result = env.memory.wait32(ea, expected, timeout_ns);
    slots[ops.dst] = RawVal.from(@as(i32, @backingInt(result)));
    dispatch.next(ip, stride(encode.ops.OpsAtomicWait32), slots, frame, env, r0, fp0);
}

// atomic_wait64

pub fn handle_atomic_wait64(ip: [*]u8, slots: [*]RawVal, frame: *DispatchState, env: *const ExecEnv, r0: u64, fp0: f64) callconv(dispatch.HandlerCallConv) void {
    const ops = readOps(encode.ops.OpsAtomicWait64, ip);

    if (!env.memory.isShared()) {
        trapReturn(frame, .UnsharedMemoryWait);
        return;
    }

    const mem = frame.memSlice();
    const ea = effectiveAddr(slots, ops.addr, ops.offset, 8, mem, frame.memory64) orelse {
        trapReturn(frame, .MemoryOutOfBounds);
        return;
    };

    if (ea % 8 != 0) {
        trapReturn(frame, .UnalignedAtomicAccess);
        return;
    }

    const expected = @as(u64, @bitCast(slots[ops.expected].readAs(i64)));
    const timeout_ns = slots[ops.timeout].readAs(i64);
    const result = env.memory.wait64(ea, expected, timeout_ns);
    slots[ops.dst] = RawVal.from(@as(i32, @backingInt(result)));
    dispatch.next(ip, stride(encode.ops.OpsAtomicWait64), slots, frame, env, r0, fp0);
}
