const std = @import("std");
const objc = @import("objc");
const core = @import("../core.zig");
const log = @import("../log.zig");

const c = objc.c;

// NSApplicationActivationPolicyAccessory — menu-bar-only, no Dock icon.
const NSApplicationActivationPolicyAccessory: c_long = 1;

// NSVariableStatusItemLength — width sized to the title.
const NSVariableStatusItemLength: f64 = -1.0;

/// Held in a global because the NSTimer callback has no closure capture.
var g_status_item: objc.Object = undefined;
var g_gpa: std.heap.GeneralPurposeAllocator(.{}) = .init;
var g_last_session_count: usize = std.math.maxInt(usize);
var g_tick_count: u64 = 0;

pub fn run() !void {
    const NSApplication = objc.getClass("NSApplication").?;
    const app = NSApplication.msgSend(objc.Object, "sharedApplication", .{});
    _ = app.msgSend(void, "setActivationPolicy:", .{NSApplicationActivationPolicyAccessory});

    const NSStatusBar = objc.getClass("NSStatusBar").?;
    const status_bar = NSStatusBar.msgSend(objc.Object, "systemStatusBar", .{});
    g_status_item = status_bar.msgSend(
        objc.Object,
        "statusItemWithLength:",
        .{NSVariableStatusItemLength},
    );
    // Status bar holds a weak reference; retain so it lives for the app's lifetime.
    _ = g_status_item.retain();

    try setTitle("·");

    // Register a tiny ObjC class with one method, so NSTimer has something
    // to send `-tick:` to on the main thread.
    const NSObject = objc.getClass("NSObject").?;
    const Ticker = objc.allocateClassPair(NSObject, "ClaudeStatusBarTicker").?;
    std.debug.assert(Ticker.addMethod("tick:", tickMethod));
    objc.registerClassPair(Ticker);

    const ticker = Ticker.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "init", .{});

    // Immediate first paint so we don't wait a full second.
    update();

    const NSTimer = objc.getClass("NSTimer").?;
    _ = NSTimer.msgSend(
        objc.Object,
        "scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:",
        .{
            @as(f64, 1.0),
            ticker,
            objc.sel("tick:"),
            @as(?*anyopaque, null),
            true,
        },
    );

    _ = app.msgSend(void, "run", .{});
}

fn tickMethod(target: c.id, sel: c.SEL, timer: c.id) callconv(.c) void {
    _ = target;
    _ = sel;
    _ = timer;
    update();
}

/// Polls once and pushes a fresh title to the status item. Runs on the
/// main thread (called from the NSTimer fire) so direct UI access is safe.
fn update() void {
    g_tick_count += 1;

    var arena: std.heap.ArenaAllocator = .init(g_gpa.allocator());
    defer arena.deinit();
    const a = arena.allocator();

    const sessions = core.pollOnce(a) catch |e| {
        log.warn("pollOnce failed on tick {d}: {s}", .{ g_tick_count, @errorName(e) });
        setTitle("?") catch |se| log.err("setTitle(?) failed: {s}", .{@errorName(se)});
        return;
    };

    if (sessions.len != g_last_session_count) {
        if (g_last_session_count == std.math.maxInt(usize)) {
            log.info("first poll: {d} live sessions (tick {d})", .{ sessions.len, g_tick_count });
        } else {
            log.info("session count {d} -> {d} (tick {d})", .{ g_last_session_count, sessions.len, g_tick_count });
        }
        g_last_session_count = sessions.len;
    }

    if (sessions.len == 0) {
        setTitle("·") catch |e| log.err("setTitle(·) failed: {s}", .{@errorName(e)});
        return;
    }

    var buf: std.ArrayList(u8) = .{};
    for (sessions) |s| {
        const dot: []const u8 = switch (s.status) {
            .busy => "🟡",
            .awaiting_permission => "🔴",
            .idle => "🟢",
            .finished => "⚫",
            .unknown => "⚪",
        };
        buf.appendSlice(a, dot) catch |e| {
            log.err("buf.appendSlice failed: {s}", .{@errorName(e)});
            return;
        };
    }
    buf.append(a, 0) catch |e| {
        log.err("buf.append(0) failed: {s}", .{@errorName(e)});
        return;
    };

    const z: [:0]const u8 = buf.items[0 .. buf.items.len - 1 :0];
    setTitle(z) catch |e| log.err("setTitle failed: {s}", .{@errorName(e)});
}

fn setTitle(s: [:0]const u8) !void {
    const NSString = objc.getClass("NSString").?;
    const ns_title = NSString.msgSend(
        objc.Object,
        "stringWithUTF8String:",
        .{s.ptr},
    );
    const button = g_status_item.msgSend(objc.Object, "button", .{});
    button.msgSend(void, "setTitle:", .{ns_title});
}
