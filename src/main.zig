const std = @import("std");
const builtin = @import("builtin");

pub const core = @import("core.zig");
pub const log = @import("log.zig");

const platform = switch (builtin.os.tag) {
    .macos => @import("platform/macos.zig"),
    .linux => @import("platform/linux.zig"),
    else => @compileError("unsupported OS — only macOS and Linux are wired up"),
};

pub const Panic = std.debug.FullPanic(log.onPanic);

pub fn main() !void {
    log.init();
    log.installCrashHandlers();
    log.info("entering platform runloop ({s})", .{@tagName(builtin.os.tag)});
    platform.run() catch |e| {
        log.fatal("platform.run returned error: {s}", .{@errorName(e)});
        return e;
    };
    log.info("platform.run returned cleanly", .{});
}
