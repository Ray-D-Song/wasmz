pub const types = @import("types.zig");
pub const parser = @import("parser.zig");
pub const canonical = @import("canonical.zig");
pub const plan = @import("plan.zig");
pub const Component = plan.Component;
pub const linker = @import("linker.zig");
pub const resources = @import("resources.zig");
pub const codec = @import("codec.zig");
pub const Value = codec.Value;
pub const Instance = @import("instance.zig").Instance;

test {
    _ = resources;
    _ = @import("codec_test.zig");
    _ = @import("instance_test.zig");
    _ = canonical;
    _ = @import("parser_test.zig");
    _ = @import("validate_test.zig");
}
