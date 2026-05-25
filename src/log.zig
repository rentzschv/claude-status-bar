const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

pub const Level = enum {
    info,
    warn,
    err,
    fatal,

    fn tag(self: Level) []const u8 {
        return switch (self) {
            .info => "INFO ",
            .warn => "WARN ",
            .err => "ERROR",
            .fatal => "FATAL",
        };
    }
};

var g_file: ?std.fs.File = null;
var g_path_storage: [std.fs.max_path_bytes]u8 = undefined;
var g_path_len: usize = 0;
var g_mutex: std.Thread.Mutex = .{};
var g_inited: bool = false;

/// Opens ~/.claude/status-bar.log in append mode. Best-effort: if the file
/// can't be opened we still log to stderr, so a terminal run is unaffected.
/// Safe to call exactly once at startup.
pub fn init() void {
    if (g_inited) return;
    g_inited = true;

    const home = posix.getenv("HOME") orelse {
        warn("$HOME not set, file logging disabled", .{});
        return;
    };

    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, "{s}/.claude", .{home}) catch return;
    std.fs.makeDirAbsolute(dir) catch |e| switch (e) {
        error.PathAlreadyExists => {},
        else => {
            warn("could not create {s}: {s}", .{ dir, @errorName(e) });
            return;
        },
    };

    const path = std.fmt.bufPrint(&g_path_storage, "{s}/.claude/status-bar.log", .{home}) catch return;
    g_path_len = path.len;

    const file = std.fs.createFileAbsolute(path, .{ .truncate = false }) catch |e| {
        warn("could not open log {s}: {s}", .{ path, @errorName(e) });
        return;
    };
    file.seekFromEnd(0) catch {};
    g_file = file;

    info("--- status bar started (pid={d}) ---", .{std.c.getpid()});
}

pub fn logPath() []const u8 {
    return g_path_storage[0..g_path_len];
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    write(.info, fmt, args);
}
pub fn warn(comptime fmt: []const u8, args: anytype) void {
    write(.warn, fmt, args);
}
pub fn err(comptime fmt: []const u8, args: anytype) void {
    write(.err, fmt, args);
}
pub fn fatal(comptime fmt: []const u8, args: anytype) void {
    write(.fatal, fmt, args);
}

fn write(level: Level, comptime fmt: []const u8, args: anytype) void {
    g_mutex.lock();
    defer g_mutex.unlock();

    var buf: [4096]u8 = undefined;
    var ts_buf: [40]u8 = undefined;
    const ts = formatTimestamp(&ts_buf);

    const head = std.fmt.bufPrint(&buf, "{s} [{s}] ", .{ ts, level.tag() }) catch return;
    const remaining = buf[head.len..];
    const body = std.fmt.bufPrint(remaining, fmt ++ "\n", args) catch {
        const tail = "<message truncated>\n";
        if (remaining.len >= tail.len) {
            @memcpy(remaining[0..tail.len], tail);
            emit(buf[0 .. head.len + tail.len]);
        }
        return;
    };
    emit(buf[0 .. head.len + body.len]);
}

fn emit(slice: []const u8) void {
    if (g_file) |f| f.writeAll(slice) catch {};
    _ = posix.write(posix.STDERR_FILENO, slice) catch {};
}

fn formatTimestamp(out: []u8) []const u8 {
    const now_ms = std.time.milliTimestamp();
    const secs_total = @divFloor(now_ms, 1000);
    const ms_part: i64 = @mod(now_ms, 1000);
    if (secs_total < 0) return std.fmt.bufPrint(out, "[?]", .{}) catch "[?]";

    const epoch_secs: std.time.epoch.EpochSeconds = .{ .secs = @intCast(secs_total) };
    const day_secs = epoch_secs.getDaySeconds();
    const epoch_day = epoch_secs.getEpochDay();
    const yd = epoch_day.calculateYearDay();
    const md = yd.calculateMonthDay();
    return std.fmt.bufPrint(out, "[{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z]", .{
        yd.year,
        md.month.numeric(),
        md.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
        @as(u32, @intCast(ms_part)),
    }) catch "[?]";
}

// --- Crash handlers -------------------------------------------------------

const crash_signals = [_]u6{
    posix.SIG.SEGV,
    posix.SIG.BUS,
    posix.SIG.ABRT,
    posix.SIG.ILL,
    posix.SIG.FPE,
};

/// Install signal handlers for the common fatal signals so a crash leaves a
/// breadcrumb in the log instead of disappearing silently. After logging, we
/// reset the disposition to default and re-raise so the OS sees the real exit.
pub fn installCrashHandlers() void {
    var sa: posix.Sigaction = .{
        .handler = .{ .sigaction = crashHandler },
        .mask = std.mem.zeroes(posix.sigset_t),
        .flags = posix.SA.SIGINFO,
    };
    for (crash_signals) |sig| posix.sigaction(sig, &sa, null);
}

fn crashHandler(sig: c_int, _: *const posix.siginfo_t, _: ?*anyopaque) callconv(.c) void {
    // Signal handlers must be async-signal-safe: no allocator, no mutex,
    // no f.writeAll (which can buffer). Hand pre-formatted bytes straight
    // to write(2) via libc.
    const msg: []const u8 = switch (sig) {
        posix.SIG.SEGV => "\n[FATAL] received SIGSEGV (segmentation fault) — exiting\n",
        posix.SIG.BUS => "\n[FATAL] received SIGBUS — exiting\n",
        posix.SIG.ABRT => "\n[FATAL] received SIGABRT — exiting\n",
        posix.SIG.ILL => "\n[FATAL] received SIGILL — exiting\n",
        posix.SIG.FPE => "\n[FATAL] received SIGFPE — exiting\n",
        else => "\n[FATAL] received fatal signal — exiting\n",
    };
    if (g_file) |f| {
        _ = std.c.write(f.handle, msg.ptr, msg.len);
    }
    _ = std.c.write(posix.STDERR_FILENO, msg.ptr, msg.len);

    var dfl: posix.Sigaction = .{
        .handler = .{ .handler = posix.SIG.DFL },
        .mask = std.mem.zeroes(posix.sigset_t),
        .flags = 0,
    };
    posix.sigaction(@intCast(sig), &dfl, null);
    _ = std.c.raise(sig);
    while (true) {}
}

/// Panic handler installed in main.zig via `pub const Panic`. Logs the
/// message, then aborts (which raises SIGABRT and hits crashHandler).
pub fn onPanic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    fatal("PANIC: {s}", .{msg});
    if (first_trace_addr) |addr| fatal("  first trace addr: 0x{x}", .{addr});
    std.process.abort();
}
