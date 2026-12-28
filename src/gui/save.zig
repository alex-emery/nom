//! nom's files written off the main thread, in the saver's order: a GLib source offers what the desk keeps at the end of a main-loop turn, GIO replaces or deletes each file put, and each write holds the application until it lands.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const kept_mod = @import("../desk/kept.zig");
const prefs = @import("../desk/prefs.zig");
const config = @import("../desk/config.zig");
const os = @import("../os.zig");
const log = @import("../log.zig");
const watch = @import("../watch.zig");

/// The application's saver, which outlives the desk's window: an answer
/// that comes after the window has gone touches only the saver.
pub const Save = struct {
    saver: kept_mod.Saver,
    app: *c.GApplication,
    /// prefs.json's path; null without a state directory, when nothing is
    /// written.
    path: ?[:0]u8,
    /// What the desk's window keeps, while it lives.
    kept: ?kept_mod.Kept = null,
    source: ?*c.GSource = null,
    /// The write in flight found no directory and made it, once.
    made_dir: bool = false,
    /// The desk's window's answer to each write, while it lives.
    answer: ?Answer = null,

    /// Told each write and, for a failure, why, after the next write has
    /// started.
    pub const Answer = struct { ctx: ?*anyopaque, func: *const fn (?*anyopaque, kept_mod.Put, ?[]const u8) void };

    pub fn init(self: *Save, alloc: std.mem.Allocator, app: *c.GApplication) void {
        self.* = .{
            .saver = .{ .alloc = alloc, .write = .{ .ctx = self, .func = write } },
            .app = app,
            .path = prefs.path(alloc) catch null,
        };
    }

    /// Once the last write has landed: its hold has kept the application
    /// running until then.
    pub fn deinit(self: *Save) void {
        self.saver.deinit();
        if (self.path) |held| self.saver.alloc.free(held);
        self.path = null;
    }

    /// Follows what the window keeps from the next turn on.
    pub fn attach(self: *Save, kept: kept_mod.Kept, answer: Answer) void {
        self.kept = kept;
        self.answer = answer;
        self.saver.offered = kept.gen();
        if (self.path == null) return;
        const source: *Source = @ptrCast(@alignCast(c.g_source_new(&funcs, @sizeOf(Source))));
        source.save = self;
        c.g_source_set_name(&source.base, "nom prefs.json");
        _ = c.g_source_attach(&source.base, null);
        self.source = &source.base;
    }

    /// The window goes: its last change is offered, and nothing more is
    /// followed. GtkApplication's window-removed calls it, so the last
    /// write's hold comes before GApplication counts its holds again.
    pub fn detach(self: *Save) void {
        const kept = self.kept orelse return;
        self.answer = null;
        if (self.source) |source| {
            if (self.saver.due(kept)) self.saver.offer(kept, self.path.?);
            c.g_source_destroy(source);
            c.g_source_unref(source);
        }
        self.source = null;
        self.kept = null;
    }

    /// The saver's write: GIO's replace, a temporary file and a rename, or
    /// its delete, on GLib's worker threads, holding the application until
    /// it lands.
    fn write(ctx: ?*anyopaque, p: kept_mod.Put) void {
        const self: *Save = @ptrCast(@alignCast(ctx));
        c.g_application_hold(self.app);
        self.start(p);
    }

    /// prefs.json replaces a link and stays private; the config family keeps
    /// its file's owner and mode, written to the link's target.
    fn start(self: *Save, p: kept_mod.Put) void {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "{s}", .{p.path}, 0) catch return self.done(.{ .why = "The path is too long." });
        const file = c.g_file_new_for_path(path.ptr).?;
        defer g.unref(file);
        const bytes = p.bytes orelse return c.g_file_delete_async(file, c.G_PRIORITY_DEFAULT, null, &deleted, self);
        const data = c.g_bytes_new_static(bytes.ptr, bytes.len).?;
        defer c.g_bytes_unref(data);
        const flags: c.GFileCreateFlags = if (p.kind == .prefs) c.G_FILE_CREATE_PRIVATE | c.G_FILE_CREATE_REPLACE_DESTINATION else 0;
        c.g_file_replace_contents_bytes_async(file, data, null, 0, flags, null, &replaced, self);
    }

    fn replaced(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: c.gpointer) callconv(.c) void {
        const self: *Save = @ptrCast(@alignCast(data));
        var err: ?*c.GError = null;
        if (c.g_file_replace_contents_finish(@ptrCast(source), res, null, &err) != 0) return self.done(.{});
        const e = err.?;
        defer c.g_error_free(e);
        // GIO makes no parents: the directory is made once, in a GTask.
        if (!self.made_dir and c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_NOT_FOUND) != 0) {
            self.made_dir = true;
            if (g.inThread([]const u8, ?[]const u8, self.saver.flight.?.path, makeDir, noFree, null, dirMade, self)) return;
        }
        self.done(.{ .err = e });
    }

    fn deleted(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: c.gpointer) callconv(.c) void {
        const self: *Save = @ptrCast(@alignCast(data));
        var err: ?*c.GError = null;
        if (c.g_file_delete_finish(@ptrCast(source), res, &err) != 0) return self.done(.{});
        const e = err.?;
        defer c.g_error_free(e);
        self.done(if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_NOT_FOUND) != 0) .{} else .{ .err = e });
    }

    fn makeDir(path: []const u8) ?[]const u8 {
        os.createTrustedDirPath(std.fs.path.dirname(path) orelse return "The file has no directory.") catch |err| return config.why(err);
        return null;
    }

    fn noFree(_: ?[]const u8) void {}

    fn dirMade(ctx: ?*anyopaque, why: ?[]const u8) void {
        const self: *Save = @ptrCast(@alignCast(ctx));
        if (why) |reason| return self.done(.{ .why = reason });
        self.start(self.saver.flight.?);
    }

    const Outcome = struct { err: ?*c.GError = null, why: ?[]const u8 = null };

    /// The write in flight landed or failed: the saver starts the next, the
    /// window hears, and the hold goes.
    fn done(self: *Save, outcome: Outcome) void {
        self.made_dir = false;
        const kind = self.saver.flight.?.kind;
        const why: ?[]const u8 = if (outcome.err) |e| std.mem.span(e.message) else outcome.why;
        if (outcome.err) |e| log.line(.main, "save-failed", "kind={t} err={s}:{d}", .{ kind, std.mem.span(c.g_quark_to_string(e.domain)), e.code }) else if (why != null) log.line(.main, "save-failed", "kind={t} err=no-directory", .{kind});
        self.saver.written(why == null);
        if (self.answer) |answer| answer.func(answer.ctx, self.saver.last.?, why);
        c.g_application_release(self.app);
    }
};

/// The source that looks at the end of each main-loop turn: ready only when
/// the owners' generation has moved, with no timeout, so an idle desk gains
/// no wakeups.
pub const Source = extern struct {
    base: c.GSource,
    save: *Save,
};

var funcs: c.GSourceFuncs = .{ .prepare = prepare, .check = check, .dispatch = dispatch, .finalize = null, .closure_callback = null, .closure_marshal = null };

fn due(source: [*c]c.GSource) bool {
    const self: *Source = @ptrCast(@alignCast(source));
    return self.save.saver.due(self.save.kept orelse return false);
}

fn prepare(source: [*c]c.GSource, timeout: [*c]c.gint) callconv(.c) c.gboolean {
    timeout.* = -1;
    return @intFromBool(due(source));
}

fn check(source: [*c]c.GSource) callconv(.c) c.gboolean {
    return @intFromBool(due(source));
}

fn dispatch(source: [*c]c.GSource, _: c.GSourceFunc, _: c.gpointer) callconv(.c) c.gboolean {
    const self: *Source = @ptrCast(@alignCast(source));
    const old = watch.main.mark.label(.save, 0);
    defer watch.main.mark.back(old);
    self.save.saver.offer(self.save.kept.?, self.save.path.?);
    return 1;
}
