const std = @import("std");
const t = std.testing;
const p2 = @import("root.zig");
const host = @import("host.zig");
const fs = @import("filesystem.zig");
const V = @import("wasmz").component.Value;
const Op = p2.bindings.Op;

const Test = struct {
    state: *host.State,
    arena: std.heap.ArenaAllocator,

    fn init(dir: std.Io.Dir, perms: fs.Permissions) !Test {
        var cfg = p2.Host.init(t.allocator, t.io);
        defer cfg.deinit();
        try cfg.preopenDirectory(dir, "/sandbox", perms);
        return .{ .state = @ptrCast(@alignCast(try host.State.create(&cfg, t.allocator))), .arena = .init(t.allocator) };
    }

    fn deinit(self: *Test) void {
        host.State.destroy(self.state);
        self.arena.deinit();
    }

    fn call(self: *Test, op: Op, args: []const V) !V {
        return self.state.call(self.arena.allocator(), op, args);
    }

    fn ok(self: *Test, op: Op, args: []const V) !V {
        const result = try self.call(op, args);
        if (result.tagged.tag != 0) std.debug.print("{s}: {any}\n", .{ @tagName(op), result });
        try t.expectEqual(@as(u32, 0), result.tagged.tag);
        return if (result.tagged.payload) |p| p.* else .unit;
    }

    fn err(self: *Test, expected: fs.ErrorCode, op: Op, args: []const V) !void {
        const result = try self.call(op, args);
        try t.expectEqual(@as(u32, 1), result.tagged.tag);
        try t.expectEqual(@as(u64, @backingInt(expected)), result.tagged.payload.?.number);
    }

    fn root(self: *Test) !V {
        const list = try self.call(.filesystem_preopens_get_directories, &.{});
        try t.expectEqual(@as(usize, 1), list.items.len);
        try t.expectEqualStrings("/sandbox", list.items[0].items[1].bytes);
        return list.items[0].items[0];
    }

    fn open(self: *Test, d: V, name: []const u8, mode: u64, flags: u64) !V {
        return self.ok(.filesystem_types_method_descriptor_open_at, &.{ d, V.num(1), V.string(name), V.num(mode), V.num(flags) });
    }

    fn drop(self: *Test, v: V) !void {
        try host.State.drop(self.state, v.handle);
    }
};

test "filesystem descriptors support positional data metadata and independent directory streams" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var h = try Test.init(tmp.dir, .{ .write = true });
    defer h.deinit();
    const root = try h.root();
    try t.expectEqual(@as(u64, 33), (try h.ok(.filesystem_types_method_descriptor_get_flags, &.{root})).number);
    try t.expectEqual(@as(u64, 3), (try h.ok(.filesystem_types_method_descriptor_get_type, &.{root})).number);
    _ = try h.ok(.filesystem_types_method_descriptor_create_directory_at, &.{ root, V.string("sub") });
    const sub = try h.open(root, "sub", 2, 33);
    const file = try h.open(sub, "file", 5, 3);
    try t.expectEqual(@as(u64, 6), (try h.ok(.filesystem_types_method_descriptor_get_type, &.{file})).number);
    try t.expectEqual(@as(u64, 2), (try h.ok(.filesystem_types_method_descriptor_write, &.{ file, V.string("ab"), V.num(4) })).number);
    const data = try h.ok(.filesystem_types_method_descriptor_read, &.{ file, V.num(100), V.num(0) });
    try t.expectEqualStrings("\x00\x00\x00\x00ab", data.items[0].bytes);
    try t.expectEqual(@as(u64, 1), data.items[1].number);
    const st = try h.ok(.filesystem_types_method_descriptor_stat, &.{file});
    try t.expectEqual(@as(u64, 6), st.items[2].number);
    const hash = try h.ok(.filesystem_types_method_descriptor_metadata_hash, &.{file});
    const at_hash = try h.ok(.filesystem_types_method_descriptor_metadata_hash_at, &.{ sub, V.num(1), V.string("file") });
    try t.expectEqual(hash.items[0].number, at_hash.items[0].number);
    try t.expectEqual(hash.items[1].number, at_hash.items[1].number);
    _ = try h.ok(.filesystem_types_method_descriptor_set_size, &.{ file, V.num(3) });
    try t.expect((try h.ok(.filesystem_types_method_descriptor_metadata_hash, &.{file})).items[0].number != hash.items[0].number);
    const a = h.arena.allocator();
    const when = try V.payload(a, 2, try V.sequence(a, &.{ V.num(1_600_000_000), V.num(123_000_000) }));
    _ = try h.ok(.filesystem_types_method_descriptor_set_times, &.{ file, V.tag(0), when });
    const stamped = try h.ok(.filesystem_types_method_descriptor_stat_at, &.{ sub, V.num(1), V.string("file") });
    try t.expectEqual(@as(u64, 1_600_000_000), stamped.items[4].tagged.payload.?.items[0].number);
    _ = try h.ok(.filesystem_types_method_descriptor_set_times_at, &.{ sub, V.num(1), V.string("file"), V.tag(1), V.tag(1) });
    _ = try h.ok(.filesystem_types_method_descriptor_sync, &.{file});
    _ = try h.ok(.filesystem_types_method_descriptor_sync_data, &.{file});
    for (0..6) |advice| _ = try h.ok(.filesystem_types_method_descriptor_advise, &.{ file, V.num(0), V.num(3), V.num(advice) });
    const other = try h.open(root, "./sub/../sub/file", 0, 1);
    try t.expectEqual(@as(u64, 1), (try h.call(.filesystem_types_method_descriptor_is_same_object, &.{ file, other })).number);
    try t.expectEqual(@as(u64, 0), (try h.call(.filesystem_types_method_descriptor_is_same_object, &.{ file, root })).number);
    const ds1 = try h.ok(.filesystem_types_method_descriptor_read_directory, &.{sub});
    const ds2 = try h.ok(.filesystem_types_method_descriptor_read_directory, &.{sub});
    try h.drop(sub);
    for ([_]V{ ds1, ds2 }) |ds| {
        const entry = try h.ok(.filesystem_types_method_directory_entry_stream_read_directory_entry, &.{ds});
        try t.expectEqual(@as(u32, 1), entry.tagged.tag);
        try t.expectEqualStrings("file", entry.tagged.payload.?.items[1].bytes);
        try t.expectEqual(@as(u32, 0), (try h.ok(.filesystem_types_method_directory_entry_stream_read_directory_entry, &.{ds})).tagged.tag);
        try h.drop(ds);
    }
    try h.err(.invalid, .filesystem_types_method_descriptor_read, &.{ file, V.num(1), V.num(std.math.maxInt(u64)) });
    try h.err(.invalid, .filesystem_types_method_descriptor_write, &.{ file, V.string("x"), V.num(std.math.maxInt(u64)) });
    try h.err(.invalid, .filesystem_types_method_descriptor_set_size, &.{ file, V.num(std.math.maxInt(u64)) });
    try h.drop(other);
    try h.drop(file);
}

test "filesystem streams retain files independently and append atomically without changing positional writes" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var h = try Test.init(tmp.dir, .{ .write = true });
    defer h.deinit();
    const root = try h.root();
    const file = try h.open(root, "data", 5, 3);
    const input = try h.ok(.filesystem_types_method_descriptor_read_via_stream, &.{ file, V.num(0) });
    const out = try h.ok(.filesystem_types_method_descriptor_write_via_stream, &.{ file, V.num(0) });
    const append = try h.ok(.filesystem_types_method_descriptor_append_via_stream, &.{file});
    try h.drop(file);
    _ = try h.ok(.io_streams_method_output_stream_blocking_write_and_flush, &.{ out, V.string("abc") });
    _ = try h.ok(.io_streams_method_output_stream_blocking_write_and_flush, &.{ append, V.string("def") });
    _ = try h.ok(.io_streams_method_output_stream_blocking_write_and_flush, &.{ out, V.string("Z") });
    try h.drop(out);
    try h.drop(append);
    try t.expectEqualStrings("abcZef", (try h.ok(.io_streams_method_input_stream_blocking_read, &.{ input, V.num(100) })).bytes);
    const end = try h.call(.io_streams_method_input_stream_blocking_read, &.{ input, V.num(1) });
    try t.expectEqual(@as(u32, 1), end.tagged.payload.?.tagged.tag);
    try h.drop(input);
    const foreign_error = try h.state.add(.{ .io_error = .{ .cause = error.InputOutput } }, null);
    try t.expectEqual(@as(u32, 0), (try h.call(.filesystem_types_filesystem_error_code, &.{foreign_error})).tagged.tag);
    const fs_error = try h.state.add(.{ .io_error = .{ .cause = error.NoSpaceLeft, .filesystem = true } }, null);
    try t.expectEqual(@as(u64, @backingInt(fs.ErrorCode.insufficient_space)), (try h.call(.filesystem_types_filesystem_error_code, &.{fs_error})).tagged.payload.?.number);
}

test "filesystem path resolution contains dotdot and symlinks while supporting safe relative links" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var h = try Test.init(tmp.dir, .{ .write = true });
    defer h.deinit();
    const root = try h.root();
    _ = try h.ok(.filesystem_types_method_descriptor_create_directory_at, &.{ root, V.string("sub") });
    const file = try h.open(root, "file", 5, 3);
    _ = try h.ok(.filesystem_types_method_descriptor_symlink_at, &.{ root, V.string("../file"), V.string("sub/link") });
    try t.expectEqualStrings("../file", (try h.ok(.filesystem_types_method_descriptor_readlink_at, &.{ root, V.string("sub/link") })).bytes);
    const linked = try h.open(root, "sub/link", 0, 1);
    try t.expectEqual(@as(u64, 1), (try h.call(.filesystem_types_method_descriptor_is_same_object, &.{ file, linked })).number);
    const lstat = try h.ok(.filesystem_types_method_descriptor_stat_at, &.{ root, V.num(0), V.string("sub/link") });
    try t.expectEqual(@as(u64, 5), lstat.items[0].number);
    const stat = try h.ok(.filesystem_types_method_descriptor_stat_at, &.{ root, V.num(1), V.string("sub/link") });
    try t.expectEqual(@as(u64, 6), stat.items[0].number);
    try h.err(.loop, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(0), V.string("sub/link"), V.num(0), V.num(1) });
    try h.err(.exist, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("sub/link"), V.num(5), V.num(3) });
    for ([_][]const u8{ "../file", "/file", "sub/../../file" }) |path| try h.err(.not_permitted, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string(path), V.num(0), V.num(1) });
    try h.err(.invalid, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("file\x00suffix"), V.num(0), V.num(1) });
    try h.err(.no_entry, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("missing/../file"), V.num(0), V.num(1) });
    try h.err(.not_directory, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("file/../file"), V.num(0), V.num(1) });
    _ = try h.ok(.filesystem_types_method_descriptor_symlink_at, &.{ root, V.string("../outside"), V.string("escape") });
    try h.err(.not_permitted, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("escape"), V.num(0), V.num(1) });
    try tmp.dir.symLink(t.io, "/outside", "absolute", .{});
    try h.err(.not_permitted, .filesystem_types_method_descriptor_readlink_at, &.{ root, V.string("absolute") });
    try h.err(.not_permitted, .filesystem_types_method_descriptor_symlink_at, &.{ root, V.string("/outside"), V.string("rejected") });
    try h.err(.not_permitted, .filesystem_types_method_descriptor_open_at, &.{ root, V.num(1), V.string("absolute"), V.num(0), V.num(1) });
    _ = try h.ok(.filesystem_types_method_descriptor_symlink_at, &.{ root, V.string("cycle"), V.string("cycle") });
    try h.err(.loop, .filesystem_types_method_descriptor_stat_at, &.{ root, V.num(1), V.string("cycle") });
    const sub = try h.open(root, "sub", 2, 1);
    try h.err(.not_permitted, .filesystem_types_method_descriptor_open_at, &.{ sub, V.num(1), V.string("link"), V.num(0), V.num(1) });
}

test "filesystem links rename deletion and read-only attenuation" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var h = try Test.init(tmp.dir, .{ .write = true });
    defer h.deinit();
    const root = try h.root();
    const file = try h.open(root, "file", 5, 3);
    _ = try h.ok(.filesystem_types_method_descriptor_link_at, &.{ root, V.num(1), V.string("file"), root, V.string("hard") });
    const hard = try h.open(root, "hard", 0, 1);
    try t.expectEqual(@as(u64, 1), (try h.call(.filesystem_types_method_descriptor_is_same_object, &.{ file, hard })).number);
    try t.expectEqual(@as(u64, 2), (try h.ok(.filesystem_types_method_descriptor_stat, &.{file})).items[1].number);
    _ = try h.ok(.filesystem_types_method_descriptor_rename_at, &.{ root, V.string("hard"), root, V.string("renamed") });
    _ = try h.ok(.filesystem_types_method_descriptor_unlink_file_at, &.{ root, V.string("file") });
    _ = try h.ok(.filesystem_types_method_descriptor_unlink_file_at, &.{ root, V.string("renamed") });
    try t.expectEqual(@as(u64, 0), (try h.ok(.filesystem_types_method_descriptor_stat, &.{file})).items[1].number);
    _ = try h.ok(.filesystem_types_method_descriptor_create_directory_at, &.{ root, V.string("empty") });
    try h.err(.is_directory, .filesystem_types_method_descriptor_unlink_file_at, &.{ root, V.string("empty") });
    _ = try h.ok(.filesystem_types_method_descriptor_remove_directory_at, &.{ root, V.string("empty") });
    const readonly = try h.open(root, ".", 2, 1);
    try h.err(.read_only, .filesystem_types_method_descriptor_create_directory_at, &.{ readonly, V.string("denied") });
    try h.err(.read_only, .filesystem_types_method_descriptor_open_at, &.{ readonly, V.num(0), V.string("denied"), V.num(1), V.num(3) });
    try h.err(.read_only, .filesystem_types_method_descriptor_open_at, &.{ readonly, V.num(0), V.string("."), V.num(2), V.num(33) });
    const fresh = try h.open(root, "fresh", 1, 3);
    const read = try h.open(readonly, "fresh", 0, 1);
    try h.err(.bad_descriptor, .filesystem_types_method_descriptor_write, &.{ read, V.string("x"), V.num(0) });
    try h.err(.bad_descriptor, .filesystem_types_method_descriptor_set_size, &.{ read, V.num(0) });
    try h.err(.bad_descriptor, .filesystem_types_method_descriptor_write_via_stream, &.{ read, V.num(0) });
    _ = try h.ok(.filesystem_types_method_descriptor_sync, &.{read});
    const denied_read = try h.open(root, ".", 2, 32);
    try h.err(.access, .filesystem_types_method_descriptor_open_at, &.{ denied_read, V.num(0), V.string("fresh"), V.num(0), V.num(1) });
    try h.err(.bad_descriptor, .filesystem_types_method_descriptor_read_directory, &.{denied_read});
    _ = fresh;
}

fn allocationFailures(a: std.mem.Allocator, dir: std.Io.Dir) !void {
    var cfg = p2.Host.init(a, t.io);
    defer cfg.deinit();
    try cfg.preopenDirectory(dir, "sandbox", .{ .write = true });
    const s: *host.State = @ptrCast(@alignCast(try host.State.create(&cfg, a)));
    defer host.State.destroy(s);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dirs = try s.call(arena.allocator(), .filesystem_preopens_get_directories, &.{});
    const root = dirs.items[0].items[0];
    const f = try s.call(arena.allocator(), .filesystem_types_method_descriptor_open_at, &.{ root, V.num(0), V.string("existing"), V.num(0), V.num(3) });
    try t.expectEqual(@as(u32, 0), f.tagged.tag);
    _ = try s.call(arena.allocator(), .filesystem_types_method_descriptor_read_via_stream, &.{ f.tagged.payload.?.*, V.num(0) });
}

test "filesystem configuration and partial creation release allocations on failure" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const f = try tmp.dir.createFile(t.io, "existing", .{});
    f.close(t.io);
    try t.checkAllAllocationFailures(t.allocator, allocationFailures, .{tmp.dir});
}
