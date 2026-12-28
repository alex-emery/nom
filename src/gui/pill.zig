//! The pane pill, a rounded label row over a pane's bottom edge: a mode's name, keys and words, a button, or a panel of rows.
//! Building block: The pane pill.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;

pub const Place = enum { bottom_centre, bottom_right };

pub const Segment = struct {
    text: []const u8,
    /// name: the accent-coloured word ("VISUAL", a mode's name); key: a
    /// keycap ("^B", "esc"); plain: dim text; button: a word to click,
    /// which calls the pill's click.
    style: enum { name, key, plain, button } = .plain,
};

pub const Row = struct { title: []const u8, key: []const u8 };

pub const Click = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque) void };

pub const Pill = struct {
    overlay: ?*c.GtkWidget = null,
    box: ?*c.GtkWidget = null,
    click: ?Click = null,

    /// Shows the segments in order at place, replacing what showed. It
    /// takes a click only when a segment is a button, and never the
    /// keyboard.
    pub fn set(self: *Pill, segments: []const Segment, place: Place) void {
        const box = self.fresh(c.GTK_ORIENTATION_HORIZONTAL, 6) orelse return;
        c.gtk_widget_set_halign(box, if (place == .bottom_right) c.GTK_ALIGN_END else c.GTK_ALIGN_CENTER);
        var targets = false;
        for (segments) |s| {
            c.gtk_box_append(@ptrCast(box), self.segment(s));
            targets = targets or s.style == .button;
        }
        c.gtk_widget_set_can_target(box, @intFromBool(targets));
    }

    /// Shows a panel at the bottom centre: the header's segments, with the
    /// trailing ones pushed to its right, then one row per entry.
    pub fn setPanel(self: *Pill, header: []const Segment, trailing: []const Segment, rows: []const Row) void {
        const box = self.fresh(c.GTK_ORIENTATION_VERTICAL, 6) orelse return;
        c.gtk_widget_add_css_class(box, "nom-pill-panel");
        c.gtk_widget_set_halign(box, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_can_target(box, 0);
        const top = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        for (header) |s| c.gtk_box_append(@ptrCast(top), self.segment(s));
        const gap = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_set_hexpand(gap, 1);
        c.gtk_box_append(@ptrCast(top), gap);
        for (trailing) |s| c.gtk_box_append(@ptrCast(top), self.segment(s));
        c.gtk_box_append(@ptrCast(box), top);
        for (rows) |r| {
            const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 24).?;
            const title = label(r.title, "nom-pill-row");
            c.gtk_widget_set_hexpand(title, 1);
            c.gtk_label_set_xalign(@ptrCast(title), 0);
            c.gtk_box_append(@ptrCast(line), title);
            c.gtk_box_append(@ptrCast(line), self.segment(.{ .text = r.key, .style = .key }));
            c.gtk_box_append(@ptrCast(box), line);
        }
    }

    /// A tooltip over what shows: with one, the pill takes the pointer, so
    /// a hover shows it.
    pub fn tip(self: *Pill, text: [:0]const u8) void {
        const box = self.box orelse return;
        c.gtk_widget_set_tooltip_text(box, text.ptr);
        c.gtk_widget_set_can_target(box, 1);
    }

    pub fn tipText(self: *const Pill) ?[]const u8 {
        const box = self.box orelse return null;
        return std.mem.span(c.gtk_widget_get_tooltip_text(box) orelse return null);
    }

    pub fn nameText(self: *const Pill) ?[]const u8 {
        var child = c.gtk_widget_get_first_child(self.box orelse return null);
        while (child) |w| : (child = c.gtk_widget_get_next_sibling(w)) if (c.gtk_widget_has_css_class(w, "nom-pill-name") != 0) return std.mem.span(c.gtk_label_get_text(@ptrCast(w)));
        return null;
    }

    pub fn mark(self: *Pill, class: [*:0]const u8) void {
        c.gtk_widget_add_css_class(self.box orelse return, class);
    }

    pub fn marked(self: *const Pill, class: [*:0]const u8) bool {
        return c.gtk_widget_has_css_class(self.box orelse return false, class) != 0;
    }

    pub fn hide(self: *Pill) void {
        const box = self.box orelse return;
        if (self.overlay) |overlay| c.gtk_overlay_remove_overlay(@ptrCast(overlay), box);
        self.box = null;
    }

    fn fresh(self: *Pill, orientation: c.GtkOrientation, spacing: c_int) ?*c.GtkWidget {
        const overlay = self.overlay orelse return null;
        self.hide();
        const b = c.gtk_box_new(orientation, spacing).?;
        c.gtk_widget_add_css_class(b, "nom-pill");
        c.gtk_widget_set_valign(b, c.GTK_ALIGN_END);
        c.gtk_overlay_add_overlay(@ptrCast(overlay), b);
        self.box = b;
        return b;
    }

    fn segment(self: *Pill, s: Segment) *c.GtkWidget {
        if (s.style == .button) {
            const text = c.g_strndup(s.text.ptr, s.text.len);
            defer c.g_free(text);
            const button = c.gtk_button_new_with_label(text).?;
            c.gtk_widget_add_css_class(button, "nom-pill-button");
            c.gtk_widget_add_css_class(button, "flat");
            c.gtk_widget_set_focusable(button, 0);
            c.gtk_widget_set_focus_on_click(button, 0);
            g.connect(button, "clicked", &clicked, self);
            return button;
        }
        const text = label(s.text, switch (s.style) {
            .name => "nom-pill-name",
            .key => "nom-pill-key",
            .plain, .button => "nom-pill-plain",
        });
        if (s.style == .name) c.gtk_label_set_ellipsize(@ptrCast(text), c.PANGO_ELLIPSIZE_END);
        return text;
    }

    fn label(text: []const u8, class: [*:0]const u8) *c.GtkWidget {
        const z = c.g_strndup(text.ptr, text.len);
        defer c.g_free(z);
        const l = c.gtk_label_new(z).?;
        c.gtk_widget_add_css_class(l, class);
        return l;
    }

    fn clicked(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Pill = @ptrCast(@alignCast(data));
        const click = self.click orelse return;
        click.func(click.ctx);
    }
};
