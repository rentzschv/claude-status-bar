const std = @import("std");
const core = @import("../core.zig");

// TODO(linux): pick a rendering strategy. Two reasonable options:
//   1. libayatana-appindicator via GTK — proper tray icon, works in
//      most desktop environments, but pulls a chunky GTK dependency.
//   2. Print a single status line to stdout on each poll, intended to
//      be consumed by a bar (waybar / polybar / i3blocks). Zero deps,
//      cross-DE, and matches the Unix way.
// Until one of those is implemented, fall back to printing sessions to
// stdout once per second so `core.zig` is at least exercised on Linux.

pub fn run() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .init;
    defer _ = gpa.deinit();

    while (true) {
        var arena: std.heap.ArenaAllocator = .init(gpa.allocator());
        defer arena.deinit();

        const sessions = try core.pollOnce(arena.allocator());

        const stdout = std.io.getStdOut().writer();
        try stdout.print("[{d} sessions]", .{sessions.len});
        for (sessions) |s| {
            try stdout.print(" {s}", .{@tagName(s.status)});
        }
        try stdout.print("\n", .{});

        std.Thread.sleep(1 * std.time.ns_per_s);
    }
}
