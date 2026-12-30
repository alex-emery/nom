//! The GTK application: opens the desk's window on the given rex, pumps the store on wakes, holds the saver past the window's window-removed, starts an updated nom-gui in its own place once everything has ended, and routes GLib's log records into nom's log.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const store_mod = @import("../desk/store.zig");
const rex = @import("../rex/host.zig");
const endpoint = @import("../rex/endpoint.zig");
const hosts = @import("../desk/hosts.zig");
const Window = @import("window.zig").Window;
const Wakes = @import("wakes.zig").Wakes;
const save_mod = @import("save.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");

/// One store's wake, coalesced to one idle pump: the application's and the
/// GUI tests' windowless clients share it.
pub const StorePump = struct {
    ctx: ?*anyopaque,
    func: *const fn (?*anyopaque) void,
    pending: std.atomic.Value(bool) = .init(false),

    pub fn init(ctx: ?*anyopaque, func: *const fn (?*anyopaque) void) StorePump {
        return .{ .ctx = ctx, .func = func };
    }

    pub fn waker(self: *StorePump) rex.Wake {
        return .{ .ctx = self, .func = wake };
    }

    fn wake(ctx: ?*anyopaque) void {
        const self: *StorePump = @ptrCast(@alignCast(ctx));
        if (self.pending.swap(true, .acq_rel)) return;
        _ = c.g_idle_add(&pumpIdle, self);
    }

    fn pumpIdle(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *StorePump = @ptrCast(@alignCast(data));
        self.pending.store(false, .release);
        self.func(self.ctx);
        return 0;
    }
};

pub const App = struct {
    store: store_mod.Store,
    pump: StorePump,
    window: ?*Window = null,
    /// prefs.json's saver, which the window's last write outlives.
    save: save_mod.Save = undefined,
    rex: []const u8,
    given_rex: bool,
};

var app_state: App = undefined;
var relaunch: ?[:0]const u8 = null;

pub fn main(init: std.process.Init) u8 {
    const rc = run(init);
    const file = relaunch orelse return rc;
    _ = std.os.linux.close_range(3, std.math.maxInt(i32), .{ .UNSHARE = false, .CLOEXEC = true });
    const err = std.os.linux.errno(std.os.linux.execve(file, @ptrCast(init.minimal.args.vector.ptr), init.minimal.environ.block.slice.ptr));
    log.open();
    defer log.global.close();
    log.line(.main, "relaunch-failed", "err={t}", .{err});
    return 1;
}

fn run(init: std.process.Init) u8 {
    // First open, last closed: the store's teardown joins host threads that log.
    log.open();
    defer log.global.close();
    c.g_log_set_writer_func(&glibWriter, null, null);
    const a = std.heap.c_allocator;
    const given = givenRex(init.minimal.args.vector);
    const rex_text = given orelse defaultRex() orelse {
        std.debug.print("nom: no --rex, REX_RUNTIME_DIR, XDG_RUNTIME_DIR or HOME\n", .{});
        return 2;
    };
    app_state = .{ .store = undefined, .pump = StorePump.init(&app_state, pumpApp), .rex = rex_text, .given_rex = given != null };
    app_state.store = store_mod.Store.init(a, app_state.pump.waker());
    defer app_state.store.deinit();
    watch.start() catch |err| log.line(.main, "watch-failed", "err={t}", .{err});
    defer watch.stop();
    hookPoll();
    if (c.g_getenv("GSK_RENDERER") == null) _ = c.g_setenv("GSK_RENDERER", "gl", 0);
    const gsk: [*:0]const u8 = c.g_getenv("GSK_RENDERER") orelse "";
    log.line(.main, "start", "pid={d} gtk={d}.{d}.{d} adw={d}.{d}.{d} gsk={f} rex={f}", .{ std.c.getpid(), c.gtk_get_major_version(), c.gtk_get_minor_version(), c.gtk_get_micro_version(), c.adw_get_major_version(), c.adw_get_minor_version(), c.adw_get_micro_version(), log.q(std.mem.span(gsk)), log.q(rex_text) });
    c.g_set_application_name("nom");
    c.adw_init();
    const app = c.adw_application_new("dev.nom.Terminal", c.G_APPLICATION_NON_UNIQUE) orelse return 1;
    defer g.unref(app);
    app_state.save.init(a, @ptrCast(app));
    defer app_state.save.deinit();
    g.connect(app, "activate", &activate, null);
    g.connect(app, "window-removed", &windowRemoved, null);
    // Runs until the desk's window has gone and the last write has landed.
    const rc = c.g_application_run(@ptrCast(app), 0, null);
    return @truncate(@as(u32, @bitCast(rc)));
}

fn activate(app: *c.AdwApplication, _: ?*anyopaque) callconv(.c) void {
    if (app_state.window != null) return;
    const a = std.heap.c_allocator;
    const parsed = endpoint.parse(app_state.rex) catch |err| {
        std.debug.print("nom: {s}\n", .{endpoint.refusal(err)});
        return;
    };
    const name = std.mem.span(c.g_get_host_name());
    // The window first: its config's label and its saved place go in the
    // host's first hello and bootstrap.
    app_state.window = Window.create(a, app, &app_state.store, &app_state.save, Wakes.start, .desktop) catch return;
    if (!app_state.given_rex) app_state.window.?.start.state = .idle;
    _ = app_state.store.addHost(name, "", parsed.tries(), .{}) catch return;
    app_state.window.?.refresh();
    app_state.window.?.scheduleUpdate();
}

/// GLib's, GDK's and GTK's records go to nom's log, whose thread writes
/// them: GLib's own writer writes on the thread that logged, for GTK the
/// main thread. A record GLib would drop is dropped; a fatal one, and any
/// before the log opens, goes to GLib's writer, since GLib aborts once the
/// writer returns; a message goes to both, as GLib's writer prints it.
fn glibWriter(level: c.GLogLevelFlags, fields: [*c]const c.GLogField, n: c.gsize, _: ?*anyopaque) callconv(.c) c.GLogWriterOutput {
    var domain: ?[*:0]const u8 = null;
    var message: []const u8 = "";
    for (fields[0..n]) |f| {
        const key = std.mem.span(f.key);
        const bytes: [*]const u8 = @ptrCast(f.value orelse continue);
        const value = if (f.length < 0) std.mem.span(@as([*:0]const u8, @ptrCast(bytes))) else bytes[0..@intCast(f.length)];
        if (std.mem.eql(u8, key, "GLIB_DOMAIN")) domain = @ptrCast(bytes);
        if (std.mem.eql(u8, key, "MESSAGE")) message = value;
    }
    if (c.g_log_writer_default_would_drop(level, domain) != 0) return c.G_LOG_WRITER_HANDLED;
    const to = glibRoute(level, c.g_log_get_always_fatal());
    const at = switch (to) {
        .glib => return c.g_log_writer_default(level, fields, n, null),
        .log, .both => |l| l,
    };
    if (!log.record(at, if (domain) |d| std.mem.span(d) else "", message) or to == .both) return c.g_log_writer_default(level, fields, n, null);
    return c.G_LOG_WRITER_HANDLED;
}

const GlibRoute = union(enum) {
    glib,
    log: std.log.Level,
    both: std.log.Level,
};

fn glibRoute(level: c.GLogLevelFlags, always_fatal: c.GLogLevelFlags) GlibRoute {
    if (level & (c.G_LOG_FLAG_FATAL | c.G_LOG_FLAG_RECURSION | c.G_LOG_LEVEL_ERROR | always_fatal) != 0) return .glib;
    if (level & c.G_LOG_LEVEL_CRITICAL != 0) return .{ .log = .err };
    if (level & c.G_LOG_LEVEL_WARNING != 0) return .{ .log = .warn };
    if (level & c.G_LOG_LEVEL_MESSAGE != 0) return .{ .both = .info };
    if (level & c.G_LOG_LEVEL_DEBUG != 0) return .{ .log = .debug };
    return .{ .log = .info };
}

test "a GLib record goes to nom's log at its level, a message to stderr too, and a fatal one, or one GLib makes fatal, to GLib's writer" {
    const t = std.testing;
    try t.expectEqual(GlibRoute{ .log = .err }, glibRoute(c.G_LOG_LEVEL_CRITICAL, 0));
    try t.expectEqual(GlibRoute{ .log = .warn }, glibRoute(c.G_LOG_LEVEL_WARNING, 0));
    try t.expectEqual(GlibRoute{ .both = .info }, glibRoute(c.G_LOG_LEVEL_MESSAGE, 0));
    try t.expectEqual(GlibRoute{ .log = .info }, glibRoute(c.G_LOG_LEVEL_INFO, 0));
    try t.expectEqual(GlibRoute{ .log = .debug }, glibRoute(c.G_LOG_LEVEL_DEBUG, 0));
    try t.expectEqual(GlibRoute.glib, glibRoute(c.G_LOG_LEVEL_ERROR, 0));
    try t.expectEqual(GlibRoute.glib, glibRoute(c.G_LOG_LEVEL_WARNING | c.G_LOG_FLAG_FATAL, 0));
    try t.expectEqual(GlibRoute.glib, glibRoute(c.G_LOG_LEVEL_CRITICAL | c.G_LOG_FLAG_RECURSION, 0));
    // G_DEBUG=fatal-warnings: GLib aborts after the writer, so its writer writes.
    try t.expectEqual(GlibRoute.glib, glibRoute(c.G_LOG_LEVEL_WARNING, c.G_LOG_LEVEL_WARNING | c.G_LOG_LEVEL_CRITICAL));
}

fn windowRemoved(_: *c.GtkApplication, window: *c.GtkWindow, _: ?*anyopaque) callconv(.c) void {
    const w = app_state.window orelse return;
    if (@as(*c.GtkWindow, @ptrCast(w.window)) != window) return;
    relaunch = w.relaunching;
    w.removed();
    app_state.window = null;
}

fn pumpApp(ctx: ?*anyopaque) void {
    const s: *App = @ptrCast(@alignCast(ctx));
    if (s.window) |w| w.pump() else s.store.pump();
}

var prior_poll: c.GPollFunc = null;

pub fn hookPoll() void {
    const hook: c.GPollFunc = &pollHook;
    if (c.g_main_context_get_poll_func(null) == hook) return;
    prior_poll = c.g_main_context_get_poll_func(null);
    c.g_main_context_set_poll_func(null, hook);
}

fn pollHook(fds: [*c]c.GPollFD, n: c.guint, timeout: c.gint) callconv(.c) c.gint {
    watch.main.mark.rest(.idle, watch.nowMs());
    defer watch.main.mark.begin(.dispatch, 0, watch.nowMs());
    return if (prior_poll) |poll| poll(fds, n, timeout) else c.g_poll(fds, n, timeout);
}

pub fn rexArg(args: []const [*:0]const u8) ?[]const u8 {
    return givenRex(args) orelse defaultRex();
}

fn givenRex(args: []const [*:0]const u8) ?[]const u8 {
    for (args, 0..) |arg, i| {
        const a = std.mem.span(arg);
        if (std.mem.startsWith(u8, a, "--rex=")) return a["--rex=".len..];
        if (std.mem.eql(u8, a, "--rex") and i + 1 < args.len) return std.mem.span(args[i + 1]);
    }
    return null;
}

fn defaultRex() ?[]const u8 {
    return hosts.ownSocket(&default_rex_buf, envText("REX_RUNTIME_DIR"), envText("XDG_RUNTIME_DIR"), envText("HOME"));
}

fn envText(name: [*:0]const u8) ?[]const u8 {
    return std.mem.span(std.c.getenv(name) orelse return null);
}

var default_rex_buf: [256]u8 = undefined;
