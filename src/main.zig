const std = @import("std");
const builtin = @import("builtin");

pub const core = @import("core.zig");

const platform = switch (builtin.os.tag) {
    .macos => @import("platform/macos.zig"),
    .linux => @import("platform/linux.zig"),
    else => @compileError("unsupported OS — only macOS and Linux are wired up"),
};



pub fn main() !void {
    std.debug.print("claude-status-bar starting on \n", .{});
    try platform.run();
}
