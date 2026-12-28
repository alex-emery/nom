//! Settings › Server: the local Rex Server's row with how long it has run, its version popover, Stop Server… and Restart Server…, and the notice that the installed rex isn't the running one.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const os = @import("../os.zig");
const server = @import("../desk/server.zig");
const settings_ui = @import("settings.zig");
const Window = @import("window.zig").Window;

pub const Page = struct {
    win: *Window,
    box: *c.GtkWidget,
    row: *c.GtkWidget,
    info: *c.GtkWidget,
    restart: *c.GtkWidget,
    stop: *c.GtkWidget,
    notice: *c.GtkWidget,
    notice_restart: *c.GtkWidget,
    /// The popover's lines as last drawn, so a refresh that changes nothing
    /// leaves an open popover alone.
    shown: u64 = 0,

    pub fn create(win: *Window) ?*Page {
        const self = win.alloc.create(Page) catch return null;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        const row = c.adw_action_row_new().?;
        c.adw_preferences_row_set_title(@ptrCast(row), "Rex Server");
        const info = c.gtk_menu_button_new().?;
        c.gtk_menu_button_set_icon_name(@ptrCast(info), "dialog-information-symbolic");
        c.gtk_widget_add_css_class(info, "flat");
        c.gtk_widget_add_css_class(info, "circular");
        c.gtk_widget_set_valign(info, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(info, "Version");
        c.gtk_menu_button_set_popover(@ptrCast(info), c.gtk_popover_new());
        const restart = settings_ui.button(server.restart_label);
        const stop = settings_ui.button(server.stop_label);
        c.gtk_widget_add_css_class(stop, "destructive-action");
        c.adw_action_row_add_suffix(@ptrCast(row), info);
        c.adw_action_row_add_suffix(@ptrCast(row), restart);
        c.adw_action_row_add_suffix(@ptrCast(row), stop);

        const notice = c.adw_action_row_new().?;
        const notice_restart = settings_ui.button(server.restart_label);
        c.adw_action_row_add_suffix(@ptrCast(notice), notice_restart);
        const list = settings_ui.boxedList(&.{ row, notice });
        c.gtk_box_append(@ptrCast(box), list);

        self.* = .{ .win = win, .box = box, .row = row, .info = info, .restart = restart, .stop = stop, .notice = notice, .notice_restart = notice_restart };
        g.connect(restart, "clicked", &restartPressed, self);
        g.connect(notice_restart, "clicked", &restartPressed, self);
        g.connect(stop, "clicked", &stopPressed, self);
        g.connect(box, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.alloc.destroy(self);
    }

    fn restartPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.askServer(self.box, true);
    }

    fn stopPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.askServer(self.box, false);
    }

    /// The row as the own host is now: Stop where the server is on this
    /// computer's socket (rex refuses it elsewhere), Restart where
    /// nom could start the server again.
    pub fn follow(self: *Page) void {
        const own = self.win.store.ownHost();
        const up = if (own) |h| h.isUp() else false;
        const local = if (own) |h| up and h.isThisComputer() else false;
        const restartable = local and self.win.start.state != .given;
        c.gtk_widget_set_visible(self.info, @intFromBool(up));
        c.gtk_widget_set_visible(self.stop, @intFromBool(local));
        c.gtk_widget_set_visible(self.restart, @intFromBool(restartable));
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const h = own orelse return;
        if (!up) {
            c.adw_action_row_set_subtitle(@ptrCast(self.row), "Not running");
            c.gtk_widget_set_visible(self.notice, 0);
            return;
        }
        self.win.askInstalled();
        var buf: [96]u8 = undefined;
        const text = server.rowText(&buf, h.instance.started_ms, os.realNow(), h.instance.exit_empty);
        c.adw_action_row_set_subtitle(@ptrCast(self.row), (std.fmt.allocPrintSentinel(a, "{s}", .{text}, 0) catch return).ptr);
        self.lines(a, h.instance.version);
        const notice = (server.notice(a, h.instance.version, self.win.installed) catch null) orelse {
            c.gtk_widget_set_visible(self.notice, 0);
            return;
        };
        c.adw_preferences_row_set_title(@ptrCast(self.notice), (std.fmt.allocPrintSentinel(a, "{s}", .{notice.title}, 0) catch return).ptr);
        c.adw_action_row_set_subtitle(@ptrCast(self.notice), (std.fmt.allocPrintSentinel(a, "{s}", .{notice.body}, 0) catch return).ptr);
        c.gtk_widget_set_visible(self.notice_restart, @intFromBool(restartable));
        c.gtk_widget_set_visible(self.notice, 1);
    }

    fn lines(self: *Page, a: std.mem.Allocator, version: []const u8) void {
        const list = server.info(a, version, self.win.installed) catch return;
        const print = g.fingerprint(.{list});
        if (print == self.shown) return;
        self.shown = print;
        const grid = c.gtk_grid_new().?;
        c.gtk_grid_set_column_spacing(@ptrCast(grid), 16);
        c.gtk_grid_set_row_spacing(@ptrCast(grid), 4);
        c.gtk_widget_set_margin_top(grid, 8);
        c.gtk_widget_set_margin_bottom(grid, 8);
        c.gtk_widget_set_margin_start(grid, 12);
        c.gtk_widget_set_margin_end(grid, 12);
        for (list, 0..) |line, i| {
            const label = c.gtk_label_new((std.fmt.allocPrintSentinel(a, "{s}", .{line.label}, 0) catch return).ptr).?;
            c.gtk_widget_add_css_class(label, "dim-label");
            c.gtk_widget_set_halign(label, c.GTK_ALIGN_START);
            const value = c.gtk_label_new((std.fmt.allocPrintSentinel(a, "{s}", .{line.value}, 0) catch return).ptr).?;
            c.gtk_label_set_selectable(@ptrCast(value), 1);
            c.gtk_widget_set_halign(value, c.GTK_ALIGN_START);
            c.gtk_grid_attach(@ptrCast(grid), label, 0, @intCast(i), 1, 1);
            c.gtk_grid_attach(@ptrCast(grid), value, 1, @intCast(i), 1, 1);
        }
        c.gtk_popover_set_child(c.gtk_menu_button_get_popover(@ptrCast(self.info)), grid);
    }
};
