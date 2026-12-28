//! Settings › Diagnostics: the rows desk/health.zig decides, read and drawn once a second while the page is mapped, with each connected host asked for its version every 2 s.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const os = @import("../os.zig");
const watch = @import("../watch.zig");
const health = @import("../desk/health.zig");
const hosts = @import("../desk/hosts.zig");
const stats_overlay = @import("stats_overlay.zig");
const settings_ui = @import("settings.zig");
const Window = @import("window.zig").Window;

const probe_every_ticks = 2;

pub fn usageNow() watch.Usage {
    return watch.registry.usage(os.monotonicNs(), os.cpuNs());
}

pub fn facts(win: *Window, a: std.mem.Allocator, now: watch.Usage, since: ?watch.Usage) !health.Facts {
    const now_ns = os.monotonicNs();
    const list = try a.alloc(health.Host, win.store.hosts.items.len);
    for (win.store.hosts.items, list) |h, *out| {
        const slow = watch.registry.slowOf(&h.pending_mark);
        out.* = .{ .link = stats_overlay.hostOf(h, now_ns), .stage = hosts.stage(h), .own = h.listed_id.len == 0, .local = h.dialTry() == .unix, .slow = slow, .when = try whenText(win, a, slow) };
    }
    const nom = watch.registry.slowOf(&watch.main);
    return .{ .now_ms = @truncate(now_ns / std.time.ns_per_ms), .hosts = list, .nom = nom, .nom_when = try whenText(win, a, nom), .disk = watch.registry.disk(), .now = now, .since = since, .noted = watch.registry.newest(), .oldest = watch.registry.oldest() };
}

fn whenText(win: *Window, a: std.mem.Allocator, slow: watch.Slow) ![]const u8 {
    if (slow.count == 0) return "";
    const text = g.dayTime(@divFloor(slow.wall_ms, 1000), @divFloor(win.wall(), 1000)) orelse return "";
    defer c.g_free(text);
    return a.dupe(u8, std.mem.span(text));
}

pub const Page = struct {
    win: *Window,
    list: *c.GtkWidget,
    values: std.ArrayList(*c.GtkWidget) = .empty,
    usage: *const fn () watch.Usage = &usageNow,
    every_ms: c.guint = 1000,
    timer: c.guint = 0,
    ticks: u32 = 0,
    since: ?watch.Usage = null,

    pub fn create(win: *Window) ?*Page {
        const self = win.alloc.create(Page) catch return null;
        self.* = .{ .win = win, .list = settings_ui.boxedList(&.{}) };
        g.connect(self.list, "map", g.bind(Page, start), self);
        g.connect(self.list, "unmap", g.bind(Page, stop), self);
        g.connect(self.list, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.stop();
        self.values.deinit(self.win.alloc);
        self.win.alloc.destroy(self);
    }

    fn start(self: *Page) void {
        if (self.timer != 0) return;
        self.timer = c.g_timeout_add(self.every_ms, &ticked, self);
        self.tick();
    }

    fn stop(self: *Page) void {
        g.stopSource(&self.timer);
        self.ticks = 0;
        self.since = null;
    }

    fn ticked(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Page = @ptrCast(@alignCast(data));
        self.tick();
        return 1;
    }

    fn tick(self: *Page) void {
        if (self.ticks % probe_every_ticks == 0) {
            for (self.win.store.hosts.items) |h| h.sendProbe();
        }
        self.ticks +%= 1;
        const now = self.usage();
        self.paint(now);
        self.since = now;
    }

    fn paint(self: *Page, now: watch.Usage) void {
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const read = facts(self.win, a, now, self.since) catch return;
        const rows = health.rows(a, read) catch return;
        while (self.values.items.len > rows.len) c.gtk_list_box_remove(@ptrCast(self.list), rowOf(self.values.pop().?));
        while (self.values.items.len < rows.len) self.values.append(self.win.alloc, self.addRow()) catch return;
        for (rows, self.values.items) |row, value| {
            c.adw_preferences_row_set_title(@ptrCast(rowOf(value)), a.dupeSentinel(u8, row.title, 0) catch return);
            c.adw_action_row_set_subtitle(@ptrCast(rowOf(value)), a.dupeSentinel(u8, row.line, 0) catch return);
            g.setText(value, row.value);
            g.setClass(value, "warning", row.warn);
            g.setClass(value, "dim-label", !row.warn);
        }
    }

    fn addRow(self: *Page) *c.GtkWidget {
        const row = c.adw_action_row_new().?;
        c.adw_preferences_row_set_use_markup(@ptrCast(row), 0);
        const value = c.gtk_label_new("").?;
        c.adw_action_row_add_suffix(@ptrCast(row), value);
        c.gtk_list_box_append(@ptrCast(self.list), row);
        return value;
    }

    fn rowOf(value: *c.GtkWidget) *c.GtkWidget {
        return c.gtk_widget_get_ancestor(value, c.adw_action_row_get_type()).?;
    }
};
