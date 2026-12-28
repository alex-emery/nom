//! The find bar over a terminal pane's top right corner: a search entry, the count, Find Next and Previous, and a close x.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;
const style = @import("style.zig");
const Needle = @import("../term/pane.zig").Needle;

pub const FindBar = struct {
    corner: ?*c.GtkWidget = null,
    term: ?*TerminalWidget = null,
    box: ?*c.GtkWidget = null,
    /// Copy mode's search: Enter takes the copy cursor to the next match, in
    /// this direction (forward is down), and the bar goes, keeping the search.
    copy: ?bool = null,
    entry: *c.GtkWidget = undefined,
    count: *c.GtkWidget = undefined,

    /// Opens the bar, or gives its entry the keyboard when it is open:
    /// `tips` are Find Next's and Find Previous's tooltips, and `copy` the
    /// direction of copy mode's search, or null for Find's own.
    pub fn open(self: *FindBar, tips: [2][:0]const u8, copy: ?bool) void {
        const corner = self.corner orelse return;
        self.copy = copy;
        if (self.box == null) {
            const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 4).?;
            c.gtk_widget_add_css_class(box, "nom-pill");
            style.fadeIn(box, true);
            c.gtk_widget_set_halign(box, c.GTK_ALIGN_END);
            self.entry = c.gtk_search_entry_new().?;
            g.connect(self.entry, "changed", &changed, self);
            const keys = c.gtk_event_controller_key_new().?;
            c.gtk_event_controller_set_propagation_phase(keys, c.GTK_PHASE_CAPTURE);
            g.connect(keys, "key-pressed", &keyed, self);
            c.gtk_widget_add_controller(self.entry, keys);
            self.count = c.gtk_label_new("").?;
            c.gtk_widget_add_css_class(self.count, "nom-pill-plain");
            for ([_]*c.GtkWidget{ self.entry, self.count }) |w| c.gtk_box_append(@ptrCast(box), w);
            const Button = struct { icon: [*:0]const u8, tip: ?[:0]const u8, func: *const fn (*c.GtkButton, ?*anyopaque) callconv(.c) void };
            for ([_]Button{ .{ .icon = "go-up-symbolic", .tip = tips[0], .func = &next }, .{ .icon = "go-down-symbolic", .tip = tips[1], .func = &previous }, .{ .icon = "window-close-symbolic", .tip = null, .func = &closed } }) |b| {
                const button = c.gtk_button_new_from_icon_name(b.icon).?;
                c.gtk_widget_add_css_class(button, "flat");
                c.gtk_widget_set_focus_on_click(button, 0);
                if (b.tip) |tip| c.gtk_widget_set_tooltip_text(button, tip.ptr);
                g.connect(button, "clicked", b.func, self);
                c.gtk_box_append(@ptrCast(box), button);
            }
            c.gtk_box_prepend(@ptrCast(corner), box);
            self.box = box;
        }
        _ = c.gtk_widget_grab_focus(self.entry);
    }

    /// Ends Find and gives the pane back the keyboard; the view stays.
    pub fn close(self: *FindBar) void {
        if (self.hide()) |term| term.pane.send(.{ .find = .{} });
    }

    fn hide(self: *FindBar) ?*TerminalWidget {
        const box = self.box orelse return null;
        self.box = null;
        c.gtk_box_remove(@ptrCast(self.corner.?), box);
        const term = self.term orelse return null;
        term.grabFocus();
        return term;
    }

    pub fn show(self: *FindBar) void {
        if (self.box == null) return;
        var buf: [32]u8 = undefined;
        g.setText(self.count, self.term.?.findWords(&buf));
    }

    fn step(self: *FindBar, n: i8) void {
        if (self.term) |t| t.pane.send(.{ .find_step = n });
    }

    fn from(data: ?*anyopaque) *FindBar {
        return @ptrCast(@alignCast(data));
    }

    fn changed(_: *c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = from(data);
        const text = g.editableText(self.entry);
        if (self.term) |t| t.pane.send(.{ .find = Needle.of(text) });
    }

    /// Enter is Find Next, shift+Enter Find Previous, and Escape closes, as
    /// GNOME's and Ghostty's find bars have them.
    /// In copy mode's search Enter jumps to a match and leaves the bar.
    fn keyed(_: *c.GtkEventControllerKey, keyval: c.guint, _: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = from(data);
        const shift = state & c.GDK_SHIFT_MASK != 0;
        switch (keyval) {
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => if (self.copy) |forward| {
                if (self.hide()) |term| term.pane.send(.{ .copy_op = .{ .op = .{ .jump = forward != shift } } });
            } else self.step(if (shift) -1 else 1),
            c.GDK_KEY_Escape => self.close(),
            else => return 0,
        }
        return 1;
    }

    fn next(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        from(data).step(1);
    }

    fn previous(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        from(data).step(-1);
    }

    fn closed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        from(data).close();
    }
};
