const std = @import("std");
const Io = std.Io;

pub const FlagType = enum {
    boolean,
    string,
    strings,
    int,
};

pub const Flag = struct {
    name: []const u8,
    short: ?[]const u8 = null,
    help: []const u8 = "",
    type: FlagType,
    default: union {
        boolean: bool,
        string: ?[]const u8,
        int: ?i64,
    },

    pub fn boolFlag(name: []const u8, help: []const u8) Flag {
        return .{
            .name = name,
            .help = help,
            .type = .boolean,
            .default = .{ .boolean = false },
        };
    }

    pub fn stringFlag(name: []const u8, help: []const u8) Flag {
        return .{
            .name = name,
            .help = help,
            .type = .string,
            .default = .{ .string = null },
        };
    }

    pub fn stringsFlag(name: []const u8, help: []const u8) Flag {
        return .{ .name = name, .help = help, .type = .strings, .default = .{ .string = null } };
    }

    pub fn intFlag(name: []const u8, help: []const u8) Flag {
        return .{
            .name = name,
            .help = help,
            .type = .int,
            .default = .{ .int = null },
        };
    }
};

pub const Arg = struct {
    name: []const u8,
    help: []const u8 = "",
    required: bool = false,
};

pub const Command = struct {
    name: []const u8,
    help: []const u8 = "",
    flags: []const Flag = &.{},
    args: []const Arg = &.{},

    pub fn printUsage(self: *const Command) void {
        const io = Io.Threaded.global_single_threaded.io();
        var buf: [1024]u8 = undefined;
        var bw = std.Io.File.stderr().writer(io, &buf);
        defer bw.interface.flush() catch {};
        bw.interface.writeAll("Usage:\n") catch {};
        writeCommandUsage(self, &bw.interface) catch {};
        writeFlags(self, &bw.interface) catch {};
        writeArgs(self, &bw.interface) catch {};
    }
};

fn writeCommandUsage(cmd: *const Command, w: *Io.Writer) !void {
    try w.print("  {s}", .{cmd.name});
    if (cmd.flags.len > 0) try w.writeAll(" [options]");
    for (cmd.args) |arg| {
        if (arg.required) {
            try w.print(" <{s}>", .{arg.name});
        } else {
            try w.print(" [{s}]", .{arg.name});
        }
    }
    try w.writeAll("\n\n");
}

fn writeFlags(cmd: *const Command, w: *Io.Writer) !void {
    if (cmd.flags.len == 0) return;
    try w.writeAll("Options:\n");
    for (cmd.flags) |flag| {
        if (flag.short) |short| {
            try w.print("  -{s}, --{s}", .{ short, flag.name });
        } else {
            try w.print("  --{s}", .{flag.name});
        }
        switch (flag.type) {
            .string, .strings => try w.writeAll(" <string>"),
            .int => try w.writeAll(" <int>"),
            .boolean => {},
        }
        if (flag.help.len > 0) try w.print("  {s}", .{flag.help});
        try w.writeAll("\n");
    }
    try w.writeAll("\n");
}

fn writeArgs(cmd: *const Command, w: *Io.Writer) !void {
    if (cmd.args.len == 0) return;
    try w.writeAll("Arguments:\n");
    for (cmd.args) |arg| {
        try w.print("  {s}", .{arg.name});
        if (arg.help.len > 0) try w.print("  {s}", .{arg.help});
        try w.writeAll("\n");
    }
}

pub const Parsed = struct {
    flags: std.StringHashMap(FlagValue),
    positional: []const []const u8,
    _allocator: std.mem.Allocator,
    _string_values: std.ArrayList([]const u8),

    pub const FlagValue = union(enum) {
        boolean: bool,
        string: ?[]const u8,
        strings: std.ArrayList([]const u8),
        int: ?i64,
    };

    pub fn getStrings(self: *const Parsed, name: []const u8) []const []const u8 {
        if (self.flags.get(name)) |value| {
            if (value == .strings) return value.strings.items;
        }
        return &.{};
    }

    fn deinitFlags(flags: *std.StringHashMap(FlagValue), allocator: std.mem.Allocator) void {
        var values = flags.valueIterator();
        while (values.next()) |value| {
            if (value.* == .strings) value.strings.deinit(allocator);
        }
        flags.deinit();
    }

    pub fn getBool(self: *const Parsed, name: []const u8) bool {
        if (self.flags.get(name)) |val| {
            return switch (val) {
                .boolean => |b| b,
                else => false,
            };
        }
        return false;
    }

    pub fn getString(self: *const Parsed, name: []const u8) ?[]const u8 {
        if (self.flags.get(name)) |val| {
            return switch (val) {
                .string => |s| s,
                else => null,
            };
        }
        return null;
    }

    pub fn getInt(self: *const Parsed, name: []const u8) ?i64 {
        if (self.flags.get(name)) |val| {
            return switch (val) {
                .int => |i| i,
                else => null,
            };
        }
        return null;
    }

    pub fn deinit(self: *Parsed) void {
        deinitFlags(&self.flags, self._allocator);
        for (self._string_values.items) |s| {
            self._allocator.free(s);
        }
        self._string_values.deinit(self._allocator);
        if (self.positional.len > 0) {
            self._allocator.free(self.positional);
        }
    }
};

pub const ParseError = error{
    MissingRequiredArg,
    UnknownFlag,
    InvalidFlagValue,
    OutOfMemory,
};

pub const Parser = struct {
    command: *const Command,
    allocator: std.mem.Allocator,

    pub fn init(command: *const Command, allocator: std.mem.Allocator) Parser {
        return .{
            .command = command,
            .allocator = allocator,
        };
    }

    pub fn parse(self: *Parser, raw_args: []const []const u8) ParseError!Parsed {
        var flags = std.StringHashMap(Parsed.FlagValue).init(self.allocator);
        errdefer Parsed.deinitFlags(&flags, self.allocator);

        var string_values: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (string_values.items) |s| self.allocator.free(s);
            string_values.deinit(self.allocator);
        }

        for (self.command.flags) |flag| {
            const default_val: Parsed.FlagValue = switch (flag.type) {
                .boolean => .{ .boolean = flag.default.boolean },
                .string => .{ .string = flag.default.string },
                .strings => .{ .strings = .empty },
                .int => .{ .int = flag.default.int },
            };
            flags.put(flag.name, default_val) catch
                return error.OutOfMemory;
        }

        var positional: std.ArrayList([]const u8) = .empty;
        errdefer positional.deinit(self.allocator);

        var idx: usize = 1;
        while (idx < raw_args.len) : (idx += 1) {
            const arg = raw_args[idx];

            if (std.mem.startsWith(u8, arg, "--")) {
                if (std.mem.find(u8, arg, "=")) |eq_pos| {
                    const flag_name = arg[2..eq_pos];
                    const flag_value = arg[eq_pos + 1 ..];
                    try self.setFlag(&flags, &string_values, flag_name, flag_value);
                } else {
                    const flag_name = arg[2..];
                    if (self.findFlag(flag_name)) |flag| {
                        switch (flag.type) {
                            .boolean => {
                                flags.put(flag_name, .{ .boolean = true }) catch
                                    return error.OutOfMemory;
                            },
                            .string, .strings, .int => {
                                idx += 1;
                                if (idx >= raw_args.len) {
                                    std.debug.print("error: --{s} requires a value\n", .{flag_name});
                                    self.command.printUsage();
                                    return error.InvalidFlagValue;
                                }
                                try self.setFlag(&flags, &string_values, flag_name, raw_args[idx]);
                            },
                        }
                    } else {
                        std.debug.print("error: unknown flag: --{s}\n", .{flag_name});
                        self.command.printUsage();
                        return error.UnknownFlag;
                    }
                }
            } else if (std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
                const short_name = arg[1..];
                if (self.findFlagByShort(short_name)) |flag| {
                    switch (flag.type) {
                        .boolean => {
                            flags.put(flag.name, .{ .boolean = true }) catch
                                return error.OutOfMemory;
                        },
                        .string, .strings, .int => {
                            idx += 1;
                            if (idx >= raw_args.len) {
                                std.debug.print("error: -{s} requires a value\n", .{short_name});
                                self.command.printUsage();
                                return error.InvalidFlagValue;
                            }
                            try self.setFlag(&flags, &string_values, flag.name, raw_args[idx]);
                        },
                    }
                } else {
                    std.debug.print("error: unknown flag: -{s}\n", .{short_name});
                    self.command.printUsage();
                    return error.UnknownFlag;
                }
            } else {
                positional.append(self.allocator, arg) catch
                    return error.OutOfMemory;
            }
        }

        for (self.command.args, 0..) |arg_spec, i| {
            if (arg_spec.required and i >= positional.items.len) {
                if (flags.get("help")) |val| {
                    if (val == .boolean and val.boolean) {
                        return .{
                            .flags = flags,
                            .positional = positional.toOwnedSlice(self.allocator) catch
                                return error.OutOfMemory,
                            ._allocator = self.allocator,
                            ._string_values = string_values,
                        };
                    }
                }
                std.debug.print("error: missing required argument: {s}\n", .{arg_spec.name});
                self.command.printUsage();
                return error.MissingRequiredArg;
            }
        }

        return .{
            .flags = flags,
            .positional = positional.toOwnedSlice(self.allocator) catch
                return error.OutOfMemory,
            ._allocator = self.allocator,
            ._string_values = string_values,
        };
    }

    fn findFlag(self: *Parser, name: []const u8) ?*const Flag {
        for (self.command.flags) |*flag| {
            if (std.mem.eql(u8, flag.name, name)) {
                return flag;
            }
        }
        return null;
    }

    fn findFlagByShort(self: *Parser, short: []const u8) ?*const Flag {
        for (self.command.flags) |*flag| {
            if (flag.short) |s| {
                if (std.mem.eql(u8, s, short)) {
                    return flag;
                }
            }
        }
        return null;
    }

    fn setFlag(
        self: *Parser,
        flags: *std.StringHashMap(Parsed.FlagValue),
        string_values: *std.ArrayList([]const u8),
        name: []const u8,
        value: []const u8,
    ) ParseError!void {
        if (self.findFlag(name)) |flag| {
            switch (flag.type) {
                .boolean => {
                    const bool_val = std.mem.eql(u8, value, "true") or
                        std.mem.eql(u8, value, "1");
                    flags.put(name, .{ .boolean = bool_val }) catch
                        return error.OutOfMemory;
                },
                .string, .strings => {
                    const duped = self.allocator.dupe(u8, value) catch
                        return error.OutOfMemory;
                    string_values.append(self.allocator, duped) catch {
                        self.allocator.free(duped);
                        return error.OutOfMemory;
                    };
                    if (flag.type == .strings) {
                        try flags.getPtr(name).?.strings.append(self.allocator, duped);
                    } else try flags.put(name, .{ .string = duped });
                },
                .int => {
                    const int_val = std.fmt.parseInt(i64, value, 10) catch {
                        std.debug.print("error: --{s} value must be an integer\n", .{name});
                        return error.InvalidFlagValue;
                    };
                    flags.put(name, .{ .int = int_val }) catch
                        return error.OutOfMemory;
                },
            }
        } else {
            std.debug.print("error: unknown flag: --{s}\n", .{name});
            self.command.printUsage();
            return error.UnknownFlag;
        }
    }
};

test "repeatable string flags keep separate values and release partial allocations" {
    const T = struct {
        fn run(a: std.mem.Allocator) !void {
            const flags = [_]Flag{Flag.stringsFlag("dir", "directory")};
            const command: Command = .{ .name = "test", .flags = &flags };
            var parser = Parser.init(&command, a);
            var parsed = try parser.parse(&.{ "test", "--dir", "one::/one", "--dir=two::/two" });
            defer parsed.deinit();
            const values = parsed.getStrings("dir");
            try std.testing.expectEqual(@as(usize, 2), values.len);
            try std.testing.expectEqualStrings("one::/one", values[0]);
            try std.testing.expectEqualStrings("two::/two", values[1]);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, T.run, .{});
}

pub fn splitShellArgs(allocator: std.mem.Allocator, s: []const u8) ![][]const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    errdefer result.deinit(allocator);

    var i: usize = 0;
    while (i < s.len) {
        while (i < s.len and (s[i] == ' ' or s[i] == '\t')) : (i += 1) {}
        if (i >= s.len) break;

        var token: std.ArrayList(u8) = .empty;
        errdefer token.deinit(allocator);

        while (i < s.len and s[i] != ' ' and s[i] != '\t') {
            const ch = s[i];
            if (ch == '\'' or ch == '"') {
                const quote = ch;
                i += 1;
                while (i < s.len and s[i] != quote) : (i += 1) {
                    try token.append(allocator, s[i]);
                }
                if (i < s.len) i += 1;
            } else {
                try token.append(allocator, ch);
                i += 1;
            }
        }

        try result.append(allocator, try token.toOwnedSlice(allocator));
    }

    return result.toOwnedSlice(allocator);
}
