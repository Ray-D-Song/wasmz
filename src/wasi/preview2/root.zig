const std = @import("std");
const wasmz = @import("wasmz");
const types = wasmz.component.types;
const linker = wasmz.component.linker;
pub const bindings = @import("bindings.zig");
pub const State = @import("host.zig").State;
pub const Host = @import("host.zig").Host;
pub const Input = @import("io.zig").Input;
pub const Output = @import("io.zig").Output;
pub const DirectoryPermissions = @import("filesystem.zig").Permissions;
pub const EnvVar = @import("../preview1/env_args.zig").EnvVar;
pub const ClockSource = @import("../preview1/clock.zig").ClockSource;
pub const runCommand = @import("cli.zig").runCommand;

pub fn resolveImport(name: []const u8, member: ?[]const u8) !linker.Binding {
    const iface = try Interface.resolve(name);
    for (bindings.command_exports ++ bindings.proxy_exports) |export_name| {
        if (std.mem.eql(u8, iface.definition.name, export_name)) return error.ExpectedGuestExport;
    }
    const key = member orelse return .interface;
    for (iface.definition.types) |field| {
        if (!std.mem.eql(u8, field.name, key)) continue;
        if (field.since > iface.patch) return error.UnsupportedVersion;
        return .{ .data = field.ty };
    }
    const f = try iface.lookup(key);
    return .{ .func = .{ .id = @backingInt(f.op), .signature = f.signature } };
}

pub fn findExport(component: wasmz.Component, op: bindings.Op) !*const wasmz.component.plan.Function {
    const expected = switch (op) {
        .cli_run_run => bindings.command_exports[0],
        .http_incoming_handler_handle => bindings.proxy_exports[0],
        else => return error.ExpectedGuestExport,
    };
    const exports = component.exports();
    var found: ?*const wasmz.component.plan.Function = null;
    for (exports.keys(), exports.values()) |name, value| {
        const split = std.mem.indexOfScalar(u8, name, '@') orelse name.len;
        if (!std.mem.eql(u8, name[0..split], expected)) continue;
        if (found != null) return error.AmbiguousComponentExport;
        const iface = try Interface.resolve(name);
        if (value != .instance) return error.ExpectedInstance;
        const key = bindings.functions[@backingInt(op)].name;
        const field = value.instance.get(key) orelse return error.MissingComponentExport;
        if (field != .func or try iface.match(key, field.func.signature) != op) return error.SignatureMismatch;
        found = field.func;
    }
    return found orelse error.MissingComponentExport;
}

pub const Interface = struct {
    definition: *const bindings.Interface,
    patch: u8,

    pub fn resolve(name: []const u8) !Interface {
        const split = std.mem.lastIndexOfScalar(u8, name, '@') orelse return error.MissingVersion;
        const version = name[split + 1 ..];
        if (!std.mem.startsWith(u8, version, "0.2.")) return error.UnsupportedVersion;
        const suffix = version[4..];
        if (suffix.len == 0 or suffix.len > 2 or (suffix.len > 1 and suffix[0] == '0')) return error.UnsupportedVersion;
        var patch: u8 = 0;
        for (suffix) |c| {
            if (!std.ascii.isDigit(c)) return error.UnsupportedVersion;
            patch = patch * 10 + (c - '0');
        }
        if (patch > 12) return error.UnsupportedVersion;
        for (&bindings.interfaces) |*iface| {
            if (std.mem.eql(u8, name[0..split], iface.name)) {
                if (iface.since > patch) return error.UnsupportedVersion;
                return .{ .definition = iface, .patch = patch };
            }
        }
        return error.UnknownInterface;
    }

    pub fn lookup(self: Interface, name: []const u8) !*const bindings.Function {
        for (self.definition.functions) |*f| {
            if (std.mem.eql(u8, name, f.name)) {
                if (f.since > self.patch) return error.UnsupportedVersion;
                return f;
            }
        }
        return error.UnknownFunction;
    }

    pub fn match(self: Interface, name: []const u8, signature: types.Signature) !bindings.Op {
        const f = try self.lookup(name);
        if (!f.signature.eql(signature)) return error.SignatureMismatch;
        return f.op;
    }
};

test {
    _ = @import("link_test.zig");
    _ = @import("host_test.zig");
    _ = @import("filesystem_test.zig");
}

test "stable WASI worlds, types and operations are completely indexed" {
    try std.testing.expectEqual(31, bindings.interfaces.len);
    try std.testing.expectEqual(177, bindings.functions.len);
    try std.testing.expectEqualStrings("wasi:cli/run", bindings.command_exports[0]);
    try std.testing.expectEqualStrings("wasi:http/incoming-handler", bindings.proxy_exports[0]);
    var seen: [bindings.functions.len]bool = @splat(false);
    for (bindings.interfaces) |iface| {
        var buf: [128]u8 = undefined;
        const qualified = try std.fmt.bufPrint(&buf, "{s}@0.2.12", .{iface.name});
        const resolved = try Interface.resolve(qualified);
        for (iface.functions) |f| {
            const op = try resolved.match(f.name, f.signature);
            try std.testing.expectEqual(f.op, op);
            try std.testing.expect(!seen[@backingInt(op)]);
            seen[@backingInt(op)] = true;
        }
    }
    for (seen) |found| try std.testing.expect(found);
    for (bindings.command_imports ++ bindings.proxy_imports) |name| {
        var buf: [128]u8 = undefined;
        _ = try Interface.resolve(try std.fmt.bufPrint(&buf, "{s}@0.2.0", .{name}));
    }
}

test "WASI linking checks version, parameter names, types and resource identities" {
    const old = try Interface.resolve("wasi:cli/exit@0.2.0");
    _ = try old.lookup("exit");
    try std.testing.expectError(error.UnsupportedVersion, old.lookup("exit-with-code"));
    const current = try Interface.resolve("wasi:cli/exit@0.2.12");
    const sig: types.Signature = .{ .params = &.{.{ .name = "status-code", .ty = &types.Type.prim_u8 }}, .result = null };
    try std.testing.expectEqual(bindings.Op.cli_exit_exit_with_code, try current.match("exit-with-code", sig));
    try std.testing.expectError(error.SignatureMismatch, current.match("exit", sig));
    try std.testing.expectError(error.SignatureMismatch, current.match("exit-with-code", .{ .params = &.{.{ .name = "status", .ty = &types.Type.prim_u8 }}, .result = null }));
    const stdout = try Interface.resolve("wasi:cli/stdout@0.2.1");
    try std.testing.expectError(error.SignatureMismatch, stdout.match("get-stdout", .{ .params = &.{}, .result = &.{ .own = "wasi:io/streams#input-stream" } }));
    try std.testing.expectError(error.UnknownInterface, Interface.resolve("wasi:clocks/timezone@0.2.12"));
    try std.testing.expectError(error.MissingVersion, Interface.resolve("wasi:cli/run"));
    inline for (.{ "0.2.", "0.2.01", "0.2.13", "0.2.+1", "0.3.0", "0.2.0-rc" }) |v| {
        try std.testing.expectError(error.UnsupportedVersion, Interface.resolve("wasi:cli/run@" ++ v));
    }
}

pub const http = @import("http.zig");
pub const handleHttp = http.handle;

/// Only enabled by the standalone coverage run. Record actual calls, never
/// declarations or import resolution. The path is selected at build time.
pub fn recordCall(op: bindings.Op) void {
    const options = @import("build_options");
    if (!@hasDecl(options, "wasi_coverage")) return;
    const dir = options.wasi_coverage orelse return;
    const io = std.Io.Threaded.global_single_threaded.io();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, @tagName(op) }) catch @panic("coverage path too long");
    const file = std.Io.Dir.createFileAbsolute(io, path, .{}) catch @panic("cannot record WASI operation");
    file.close(io);
}
