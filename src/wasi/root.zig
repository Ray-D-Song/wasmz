pub const preview1 = struct {
    pub const Host = @import("./preview1/host.zig").Host;
    pub const EnvVar = @import("./preview1/host.zig").EnvVar;
    pub const types = @import("./preview1/types.zig");
};

pub const preview2 = @import("preview2/root.zig");

test {
    _ = @import("preview1/tests/host_test.zig");
    _ = preview2;
}
