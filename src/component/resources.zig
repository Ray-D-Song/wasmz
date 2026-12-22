const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Handle = struct {
    name: []const u8,
    rep: u32,
    borrowed: bool = false,
};

const Entry = struct {
    owner: usize,
    handle: Handle,
    loans: usize = 0,
};

pub const Table = struct {
    allocator: Allocator,
    entries: std.AutoHashMapUnmanaged(u32, Entry) = .empty,
    next: u32 = 1,
    limit: usize = 65536,

    pub fn deinit(self: *Table) void {
        self.entries.deinit(self.allocator);
    }

    pub fn insert(self: *Table, owner: usize, handle: Handle) !u32 {
        if (self.entries.count() >= self.limit or self.next == 0) return error.ResourceLimitExceeded;
        const id = self.next;
        try self.entries.putNoClobber(self.allocator, id, .{ .owner = owner, .handle = handle });
        self.next +%= 1;
        return id;
    }

    fn entry(self: *Table, owner: usize, name: []const u8, id: u32) !*Entry {
        const e = self.entries.getPtr(id) orelse return error.InvalidHandle;
        if (e.owner != owner or !std.mem.eql(u8, name, e.handle.name)) return error.InvalidHandle;
        return e;
    }

    pub fn rep(self: *Table, owner: usize, name: []const u8, id: u32) !u32 {
        return (try self.entry(owner, name, id)).handle.rep;
    }

    pub fn remove(self: *Table, owner: usize, name: []const u8, id: u32, move: bool) !Handle {
        const e = try self.entry(owner, name, id);
        if (e.loans != 0) return error.ResourceBorrowed;
        if (move and e.handle.borrowed) return error.ExpectedOwnedHandle;
        const handle = e.handle;
        _ = self.entries.remove(id);
        return handle;
    }
};

pub const Scope = struct {
    table: *Table,
    loans: std.ArrayList(u32) = .empty,
    borrows: std.ArrayList(u32) = .empty,

    pub fn deinit(self: *Scope) void {
        for (self.borrows.items) |id| _ = self.table.entries.remove(id);
        for (self.loans.items) |id| self.table.entries.getPtr(id).?.loans -= 1;
        self.loans.deinit(self.table.allocator);
        self.borrows.deinit(self.table.allocator);
    }

    pub fn finish(self: *Scope) !void {
        for (self.borrows.items) |id| if (self.table.entries.contains(id)) return error.OutstandingBorrow;
    }

    pub fn lift(self: *Scope, owner: usize, name: []const u8, id: u32, borrow: bool) !Handle {
        if (!borrow) return self.table.remove(owner, name, id, true);
        const e = try self.table.entry(owner, name, id);
        try self.loans.append(self.table.allocator, id);
        e.loans += 1;
        return .{ .name = e.handle.name, .rep = e.handle.rep, .borrowed = true };
    }

    pub fn lower(self: *Scope, owner: usize, name: []const u8, handle: Handle, borrow: bool, local: bool) !u32 {
        if (!std.mem.eql(u8, name, handle.name)) return error.InvalidHandle;
        if (!borrow and handle.borrowed) return error.ExpectedOwnedHandle;
        if (borrow and local) return handle.rep;
        if (borrow) try self.borrows.ensureUnusedCapacity(self.table.allocator, 1);
        const id = try self.table.insert(owner, .{ .name = name, .rep = handle.rep, .borrowed = borrow });
        if (borrow) self.borrows.appendAssumeCapacity(id);
        return id;
    }
};

test "handles are isolated, borrowed during calls and moved exactly once" {
    const t = std.testing;
    var table = Table{ .allocator = t.allocator };
    defer table.deinit();
    const id = try table.insert(0, .{ .name = "file", .rep = 23 });
    try t.expectError(error.InvalidHandle, table.rep(1, "file", id));
    try t.expectError(error.InvalidHandle, table.rep(0, "other", id));
    {
        var scope = Scope{ .table = &table };
        defer scope.deinit();
        const h = try scope.lift(0, "file", id, true);
        try t.expectError(error.ResourceBorrowed, table.remove(0, "file", id, true));
        try t.expectError(error.ExpectedOwnedHandle, scope.lower(1, "file", h, false, false));
        const borrowed = try scope.lower(1, "file", h, true, false);
        try t.expectError(error.OutstandingBorrow, scope.finish());
        try t.expect((try table.remove(1, "file", borrowed, false)).borrowed);
        try scope.finish();
    }
    const h = try table.remove(0, "file", id, true);
    try t.expectError(error.InvalidHandle, table.remove(0, "file", id, false));
    const moved = try table.insert(1, h);
    try t.expectEqual(23, try table.rep(1, "file", moved));
    try t.expectEqual(23, (try table.remove(1, "file", moved, false)).rep);
}
