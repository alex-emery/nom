//! The toasts on screen: the newest notices in a column at the Notification Position over the window, each with its buttons and a close x.
//! Building block: The toast column.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const desk = @import("../desk/toasts.zig");

pub const Calls = struct {
    ctx: *anyopaque,
    button: *const fn (ctx: *anyopaque, key: desk.Key, id: u32) void,
    now_ms: *const fn (ctx: *anyopaque) u64,
    /// The Dismiss Notice chord in the keymap in use, for the close x's tooltip.
    chord: *const fn (ctx: *anyopaque, buf: []u8) []const u8,
};

pub const Row = struct {
    owner: *Toasts,
    key: desk.Key,
    ids: [2]u32 = .{ 0, 0 },
    reveal: *c.GtkWidget,
    root: *c.GtkWidget,
    icon: *c.GtkWidget,
    spinner: *c.GtkWidget,
    title: *c.GtkWidget,
    body: *c.GtkWidget,
    buttons: [2]*c.GtkWidget,
};

const half_gap = 4;

pub const Toasts = struct {
    alloc: std.mem.Allocator,
    queue: desk.Queue,
    box: *c.GtkWidget,
    position: desk.Position,
    calls: Calls,
    rows: std.ArrayList(*Row) = .empty,
    timer: c.guint = 0,
    motion_ms: u32 = 0,

    pub fn init(self: *Toasts, alloc: std.mem.Allocator, position: desk.Position, calls: Calls) void {
        self.* = .{ .alloc = alloc, .queue = .{ .alloc = alloc }, .box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?, .position = position, .calls = calls };
        self.sitBelow(0);
        c.gtk_widget_set_margin_bottom(self.box, 12 - half_gap);
        c.gtk_widget_set_margin_start(self.box, 12);
        c.gtk_widget_set_margin_end(self.box, 12);
        c.gtk_widget_set_visible(self.box, 0);
        self.place(position);
    }

    pub fn deinit(self: *Toasts) void {
        g.stopSource(&self.timer);
        for (self.rows.items) |row| {
            _ = c.g_signal_handlers_disconnect_matched(row.reveal, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, row);
            g.unref(row.reveal);
            self.alloc.destroy(row);
        }
        self.rows.deinit(self.alloc);
        self.queue.deinit();
    }

    pub fn sitBelow(self: *Toasts, bar: c_int) void {
        c.gtk_widget_set_margin_top(self.box, 12 - half_gap + bar);
    }

    pub fn place(self: *Toasts, position: desk.Position) void {
        self.position = position;
        c.gtk_widget_set_halign(self.box, switch (position) {
            .top_left, .bottom_left => c.GTK_ALIGN_START,
            .top_center, .bottom_center => c.GTK_ALIGN_CENTER,
            .top_right, .bottom_right => c.GTK_ALIGN_END,
        });
        c.gtk_widget_set_valign(self.box, if (position.atTop()) c.GTK_ALIGN_START else c.GTK_ALIGN_END);
        self.sync();
    }

    pub fn show(self: *Toasts, t: desk.Toast) void {
        self.queue.show(t, self.calls.now_ms(self.calls.ctx)) catch return;
        self.sync();
    }

    pub fn dismiss(self: *Toasts, key: desk.Key) void {
        if (self.queue.dismiss(key)) self.sync();
    }

    pub fn dismissNewest(self: *Toasts) void {
        if (self.queue.dismissNewest()) self.sync();
    }

    /// Builds the column from the queue's visible toasts: a row is kept by
    /// its key, so an updated toast only changes its labels. Then the timer
    /// waits for the next toast to go.
    fn sync(self: *Toasts) void {
        self.queue.expire(self.calls.now_ms(self.calls.ctx));
        const shown = self.queue.visible();
        var i = self.rows.items.len;
        while (i > 0) {
            i -= 1;
            const row = self.rows.items[i];
            for (shown) |t| {
                if (t.key.eql(row.key)) break;
            } else self.slide(row, false);
        }
        if (shown.len > 0) c.gtk_widget_set_visible(self.box, 1);
        var before: ?*c.GtkWidget = null;
        for (0..shown.len) |n| {
            // The newest sits nearest the window's edge.
            const t = shown[if (self.position.atTop()) shown.len - 1 - n else n];
            const row = self.held(t.key) orelse self.makeRow(t.key) orelse continue;
            fill(row, t);
            g.seat(self.box, row.reveal, before);
            self.slide(row, true);
            before = row.reveal;
        }
        c.gtk_widget_set_visible(self.box, @intFromBool(self.rows.items.len > 0));
        g.stopSource(&self.timer);
        if (self.queue.nextExpiry()) |at| {
            const now = self.calls.now_ms(self.calls.ctx);
            self.timer = c.g_timeout_add(@intCast(@min(at -| now, std.math.maxInt(c.guint))), &timeUp, self);
        }
    }

    fn timeUp(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Toasts = @ptrCast(@alignCast(data));
        self.timer = 0;
        self.sync();
        return 0;
    }

    pub fn rowOf(self: *Toasts, key: desk.Key) ?*Row {
        const row = self.held(key) orelse return null;
        return if (c.gtk_revealer_get_reveal_child(@ptrCast(row.reveal)) != 0) row else null;
    }

    fn held(self: *Toasts, key: desk.Key) ?*Row {
        for (self.rows.items) |row| if (row.key.eql(key)) return row;
        return null;
    }

    fn slide(self: *Toasts, row: *Row, in: bool) void {
        const reveal: *c.GtkRevealer = @ptrCast(row.reveal);
        if ((c.gtk_revealer_get_reveal_child(reveal) != 0) == in) return;
        c.gtk_widget_set_overflow(row.reveal, if (in) c.GTK_OVERFLOW_VISIBLE else c.GTK_OVERFLOW_HIDDEN);
        c.gtk_widget_set_can_target(row.reveal, @intFromBool(in));
        c.gtk_revealer_set_transition_type(reveal, if (self.position.atTop()) c.GTK_REVEALER_TRANSITION_TYPE_FADE_SLIDE_DOWN else c.GTK_REVEALER_TRANSITION_TYPE_FADE_SLIDE_UP);
        c.gtk_revealer_set_transition_duration(reveal, self.motion_ms);
        const unmapped = c.gtk_widget_get_mapped(row.reveal) == 0;
        c.gtk_revealer_set_reveal_child(reveal, @intFromBool(in));
        if (unmapped and !in) self.drop(row);
    }

    fn slid(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data));
        if (c.gtk_revealer_get_child_revealed(@ptrCast(row.reveal)) == 0 and c.gtk_widget_get_mapped(row.reveal) != 0) row.owner.drop(row);
    }

    fn drop(self: *Toasts, row: *Row) void {
        c.gtk_box_remove(@ptrCast(self.box), row.reveal);
        const at = std.mem.indexOfScalar(*Row, self.rows.items, row) orelse return;
        _ = self.rows.orderedRemove(at);
        g.unref(row.reveal);
        self.alloc.destroy(row);
        c.gtk_widget_set_visible(self.box, @intFromBool(self.rows.items.len > 0));
    }

    fn makeRow(self: *Toasts, key: desk.Key) ?*Row {
        const row = self.alloc.create(Row) catch return null;
        self.rows.append(self.alloc, row) catch {
            self.alloc.destroy(row);
            return null;
        };
        const root = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 10).?;
        c.gtk_widget_add_css_class(root, "nom-toast");
        const icon = c.gtk_image_new().?;
        c.gtk_widget_set_valign(icon, c.GTK_ALIGN_CENTER);
        c.gtk_box_append(@ptrCast(root), icon);
        const spinner = c.adw_spinner_new().?;
        c.gtk_widget_set_valign(spinner, c.GTK_ALIGN_CENTER);
        c.gtk_box_append(@ptrCast(root), spinner);
        const text = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 2).?;
        c.gtk_widget_set_hexpand(text, 1);
        c.gtk_widget_set_valign(text, c.GTK_ALIGN_CENTER);
        const title = c.gtk_label_new(null).?;
        c.gtk_widget_add_css_class(title, "nom-toast-title");
        c.gtk_label_set_xalign(@ptrCast(title), 0);
        const body = c.gtk_label_new(null).?;
        c.gtk_widget_add_css_class(body, "nom-toast-body");
        c.gtk_label_set_xalign(@ptrCast(body), 0);
        c.gtk_label_set_max_width_chars(@ptrCast(body), 48);
        c.gtk_box_append(@ptrCast(text), title);
        c.gtk_box_append(@ptrCast(text), body);
        c.gtk_box_append(@ptrCast(root), text);
        var buttons: [2]*c.GtkWidget = undefined;
        for (&buttons, [_]*const fn (*c.GtkButton, ?*anyopaque) callconv(.c) void{ &firstPressed, &secondPressed }) |*b, on_press| {
            b.* = c.gtk_button_new().?;
            c.gtk_widget_add_css_class(b.*, "pill");
            c.gtk_widget_set_valign(b.*, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_focus_on_click(b.*, 0);
            g.connect(b.*, "clicked", on_press, row);
            c.gtk_box_append(@ptrCast(root), b.*);
        }
        const close = c.gtk_button_new_from_icon_name("window-close-symbolic").?;
        c.gtk_widget_add_css_class(close, "circular");
        c.gtk_widget_add_css_class(close, "nom-toast-close");
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_focus_on_click(close, 0);
        var buf: [64]u8 = undefined;
        var tip: [96]u8 = undefined;
        const chord = self.calls.chord(self.calls.ctx, &buf);
        const said = if (chord.len == 0)
            std.fmt.bufPrintSentinel(&tip, "Dismiss notice", .{}, 0) catch unreachable
        else
            std.fmt.bufPrintSentinel(&tip, "Dismiss notice  {s}", .{chord}, 0) catch unreachable;
        c.gtk_widget_set_tooltip_text(close, said.ptr);
        g.connect(close, "clicked", &closePressed, row);
        c.gtk_box_append(@ptrCast(root), close);
        c.gtk_widget_set_margin_top(root, half_gap);
        c.gtk_widget_set_margin_bottom(root, half_gap);
        const reveal = g.ref(c.gtk_revealer_new().?);
        c.gtk_revealer_set_child(@ptrCast(reveal), root);
        g.connect(reveal, "notify::child-revealed", &slid, row);
        c.gtk_box_append(@ptrCast(self.box), reveal);
        row.* = .{ .owner = self, .key = key, .reveal = reveal, .root = root, .icon = icon, .spinner = spinner, .title = title, .body = body, .buttons = buttons };
        return row;
    }

    fn fill(row: *Row, t: desk.Toast) void {
        for ([_][*:0]const u8{ "nom-toast-warning", "nom-toast-error" }) |class| c.gtk_widget_remove_css_class(row.root, class);
        switch (t.kind) {
            .info => {},
            .warning => c.gtk_widget_add_css_class(row.root, "nom-toast-warning"),
            .@"error" => c.gtk_widget_add_css_class(row.root, "nom-toast-error"),
        }
        c.gtk_widget_set_visible(row.icon, @intFromBool(t.icon != .none and t.icon != .spinner));
        c.gtk_widget_set_visible(row.spinner, @intFromBool(t.icon == .spinner));
        c.gtk_image_set_from_icon_name(@ptrCast(row.icon), switch (t.icon) {
            .none, .info, .spinner => "dialog-information-symbolic",
            .warning => "dialog-warning-symbolic",
            .@"error" => "dialog-error-symbolic",
            .link => "insert-link-symbolic",
            .key => "nom-key-symbolic",
            .split => "nom-split-right-symbolic",
        });
        setText(row.title, t.title);
        setText(row.body, t.body);
        c.gtk_label_set_single_line_mode(@ptrCast(row.body), @intFromBool(!t.two_lines));
        c.gtk_label_set_ellipsize(@ptrCast(row.body), if (t.keeps_end) c.PANGO_ELLIPSIZE_MIDDLE else c.PANGO_ELLIPSIZE_END);
        c.gtk_widget_set_visible(row.body, @intFromBool(t.body.len > 0));
        for (row.buttons, t.buttons, 0..) |b, maybe, i| {
            c.gtk_widget_set_visible(b, @intFromBool(maybe != null));
            const button = maybe orelse continue;
            row.ids[i] = button.id;
            const label = c.g_strndup(button.label.ptr, button.label.len);
            defer c.g_free(label);
            c.gtk_button_set_label(@ptrCast(b), label);
        }
    }

    fn setText(label: *c.GtkWidget, text: []const u8) void {
        const z = c.g_strndup(text.ptr, text.len);
        defer c.g_free(z);
        c.gtk_label_set_text(@ptrCast(label), z);
    }

    /// The toast goes before its owner hears the press, so an owner that
    /// shows it again keeps it.
    fn pressed(row: *Row, which: usize) void {
        const self = row.owner;
        const key = row.key;
        const id = row.ids[which];
        self.dismiss(key);
        self.calls.button(self.calls.ctx, key, id);
    }

    fn firstPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        pressed(@ptrCast(@alignCast(data)), 0);
    }

    fn secondPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        pressed(@ptrCast(@alignCast(data)), 1);
    }

    fn closePressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data));
        row.owner.dismiss(row.key);
    }
};
