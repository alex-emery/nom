//! Settings › General › App Version: nom's version, a line saying the last check for a newer release failed, a line saying what the last check that worked found or how far an update is, View Release, and Check Now or, in its place, Update, Relaunch or Try Again.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const Window = @import("window.zig").Window;
const settings_ui = @import("settings.zig");
const update = @import("../desk/update.zig");

pub const Row = struct {
    win: *Window,
    row: *c.GtkWidget,
    title: *c.GtkWidget,
    failure: *c.GtkWidget,
    status: *c.GtkWidget,
    view: *c.GtkWidget,
    button: *c.GtkWidget,

    pub fn create(win: *Window) ?*Row {
        const self = win.alloc.create(Row) catch return null;
        const row = c.adw_action_row_new().?;
        const lines = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_hexpand(lines, 1);
        c.gtk_widget_set_margin_top(lines, 7);
        c.gtk_widget_set_margin_bottom(lines, 7);
        c.adw_action_row_add_prefix(@ptrCast(row), lines);
        const title = line(lines, null);
        const failure = line(lines, "error");
        c.gtk_widget_set_margin_top(failure, 3);
        c.gtk_widget_add_css_class(failure, "caption");
        const status = line(lines, "subtitle");
        c.gtk_widget_add_css_class(status, "nom-app-version-last");
        const view = settings_ui.button("View Release");
        const button = settings_ui.button("Check Now");
        c.adw_action_row_add_suffix(@ptrCast(row), view);
        c.adw_action_row_add_suffix(@ptrCast(row), button);
        self.* = .{ .win = win, .row = row, .title = title, .failure = failure, .status = status, .view = view, .button = button };
        g.connect(view, "clicked", &viewPressed, self);
        g.connect(button, "clicked", &buttonPressed, self);
        g.connect(row, "destroy", &destroyed, self);
        self.follow();
        return self;
    }

    fn line(lines: *c.GtkWidget, class: ?[*:0]const u8) *c.GtkWidget {
        const label = c.gtk_label_new(null).?;
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        if (class) |name| c.gtk_widget_add_css_class(label, name);
        c.gtk_box_append(@ptrCast(lines), label);
        return label;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Row = @ptrCast(@alignCast(data));
        self.win.alloc.destroy(self);
    }

    fn viewPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Row = @ptrCast(@alignCast(data));
        self.win.updateButton(update.view_release);
    }

    fn buttonPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Row = @ptrCast(@alignCast(data));
        self.win.updateButton((self.win.update.rowButton() orelse return).button.id);
    }

    pub fn follow(self: *Row) void {
        const u = &self.win.update;
        var text: [160]u8 = undefined;
        const when = self.lastChecked();
        defer c.g_free(when);
        g.setText(self.title, u.title(&text));
        const lines = u.rowLines(&text, if (when) |s| std.mem.span(s) else null);
        g.setText(self.failure, lines.failure);
        g.setText(self.status, lines.status);
        c.gtk_widget_set_visible(self.view, @intFromBool(u.viewsRelease()));
        const offer = u.rowButton();
        c.gtk_widget_set_visible(self.button, @intFromBool(offer != null));
        const held = offer orelse return;
        c.gtk_button_set_label(@ptrCast(self.button), g.z(&text, held.button.label));
        c.gtk_widget_set_sensitive(self.button, @intFromBool(held.enabled));
        g.setClass(self.button, "suggested-action", held.accent);
    }

    fn lastChecked(self: *Row) ?[*:0]u8 {
        return g.dayTime(self.win.update.checked_s orelse return null, @divFloor(self.win.wall(), 1000));
    }
};
