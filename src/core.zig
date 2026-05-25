const std = @import("std");
const log = @import("log.zig");

pub const Status = enum {
    busy,
    idle,
    awaiting_permission,
    finished,
    unknown,

    pub fn fromString(s: []const u8) Status {
        if (std.mem.eql(u8, s, "busy")) return .busy;
        if (std.mem.eql(u8, s, "idle")) return .idle;
        if (std.mem.eql(u8, s, "awaiting_permission")) return .awaiting_permission;
        if (std.mem.eql(u8, s, "finished")) return .finished;
        return .unknown;
    }
};

pub const Session = struct {
    pid: i32,
    session_id: []const u8,
    cwd: []const u8,
    status: Status,
    updated_at: i64,
};

const SessionFile = struct {
    pid: i32,
    sessionId: []const u8,
    cwd: []const u8,
    status: []const u8,
    updatedAt: i64,
};

/// Returns true if the process is alive. `kill(pid, 0)` is the POSIX
/// liveness probe: no signal is sent, but errno tells us whether the
/// process exists. EPERM means it exists but we lack permission — still alive.
fn isAlive(pid: i32) bool {
    std.posix.kill(@intCast(pid), 0) catch |err| switch (err) {
        error.PermissionDenied => return true,
        else => return false,
    };
    return true;
}

fn sessionsDir(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.NoHomeDir,
        else => return err,
    };
    defer allocator.free(home);
    return std.fs.path.join(allocator, &.{ home, ".claude", "sessions" });
}

/// Polls ~/.claude/sessions/*.json and returns one Session per *live* PID.
/// Stale files (process gone) are skipped silently. Caller owns the slice
/// and every string inside via `arena`.
pub fn pollOnce(arena: std.mem.Allocator) ![]Session {
    const dir_path = try sessionsDir(arena);

    var dir = std.fs.openDirAbsolute(dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => {
            log.err("openDir {s} failed: {s}", .{ dir_path, @errorName(err) });
            return err;
        },
    };
    defer dir.close();

    var sessions = std.ArrayList(Session){};

    var it = dir.iterate();
    while (it.next() catch |err| {
        log.err("readdir {s} failed: {s}", .{ dir_path, @errorName(err) });
        return err;
    }) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;

        const bytes = dir.readFileAlloc(arena, entry.name, 64 * 1024) catch |e| {
            // FileNotFound is normal — a session may have been deleted between
            // readdir and open. Anything else is worth knowing about.
            if (e != error.FileNotFound) {
                log.warn("read {s} failed: {s}", .{ entry.name, @errorName(e) });
            }
            continue;
        };

        const parsed = std.json.parseFromSliceLeaky(
            SessionFile,
            arena,
            bytes,
            .{ .ignore_unknown_fields = true },
        ) catch |e| {
            log.warn("parse {s} failed: {s} ({d} bytes)", .{ entry.name, @errorName(e), bytes.len });
            continue;
        };

        if (!isAlive(parsed.pid)) continue;

        sessions.append(arena, .{
            .pid = parsed.pid,
            .session_id = parsed.sessionId,
            .cwd = parsed.cwd,
            .status = Status.fromString(parsed.status),
            .updated_at = parsed.updatedAt,
        }) catch |e| {
            log.err("session append failed: {s}", .{@errorName(e)});
            return e;
        };
    }

    return sessions.toOwnedSlice(arena);
}
