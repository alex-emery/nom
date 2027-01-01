//! The toasts on screen: the newest notices in a column at the Notification Position over the window, each with its buttons and a close x, and, on one that folds, the arrow and click that open it, and the keyboard Show Notice Details gives it.
//! Building block: The toast column.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const desk = @import("../desk/toasts.zig");

pub const Calls = struct {
    ctx: *anyopaque,
    button: *const fn (ctx: *anyopaque, toast: desk.Toast, id: u32) void,
    keyboard_back: *const fn (ctx: *anyopaque, before: ?*c.GtkWidget) void,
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
    fold: *c.GtkWidget,
    body: *c.GtkWidget,
    buttons: [2]*c.GtkWidget,
    close: *c.GtkWidget,
};

const half_gap = 4;
const title_chars = 60;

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

    pub fn openNewest(self: *Toasts) void {
        const key = self.queue.openNewest() orelse return;
        self.sync();
        const row = self.held(key) orelse return;
        const to = if (c.gtk_widget_get_visible(row.buttons[0]) != 0) row.buttons[0] else row.fold;
        c.gtk_window_set_focus_visible(@ptrCast(@alignCast(c.gtk_widget_get_root(to))), 1);
        _ = c.gtk_widget_grab_focus(to);
    }

    fn toggle(self: *Toasts, key: desk.Key) void {
        if (self.queue.toggle(key)) self.sync();
    }

    fn keyed(self: *Toasts) ?desk.Key {
        const root = c.gtk_widget_get_root(self.box) orelse return null;
        const at = c.gtk_root_get_focus(root) orelse return null;
        for (self.rows.items) |row| if (c.gtk_widget_is_ancestor(at, row.reveal) != 0) return row.key;
        return null;
    }

    /// Builds the column from the queue's visible toasts: a row is kept by
    /// its key, so an updated toast only changes its labels. Then the timer
    /// waits for the next toast to go.
    fn sync(self: *Toasts) void {
        const had_keyboard = self.keyed();
        defer if (had_keyboard) |key| {
            if (self.rowOf(key) == null) self.calls.keyboard_back(self.calls.ctx, null);
        };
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

    fn slid(row: *Row) void {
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
        c.gtk_box_append(@ptrCast(root), icon);
        const spinner = c.adw_spinner_new().?;
        c.gtk_box_append(@ptrCast(root), spinner);
        const text = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 2).?;
        c.gtk_widget_set_hexpand(text, 1);
        c.gtk_widget_set_valign(text, c.GTK_ALIGN_CENTER);
        const head = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 4).?;
        c.gtk_widget_add_css_class(head, "nom-toast-head");
        const title = g.label("", "nom-toast-title", 0);
        c.gtk_label_set_wrap_mode(@ptrCast(title), c.PANGO_WRAP_WORD_CHAR);
        c.gtk_box_append(@ptrCast(head), title);
        const fold = g.flatButton("pan-end-symbolic", null);
        c.gtk_widget_add_css_class(fold, "nom-toast-fold");
        c.gtk_widget_set_valign(fold, c.GTK_ALIGN_CENTER);
        g.connect(fold, "clicked", g.bind(Row, foldPressed), row);
        c.gtk_box_append(@ptrCast(head), fold);
        const body = c.gtk_label_new(null).?;
        c.gtk_widget_add_css_class(body, "nom-toast-body");
        c.gtk_label_set_xalign(@ptrCast(body), 0);
        c.gtk_label_set_wrap_mode(@ptrCast(body), c.PANGO_WRAP_WORD_CHAR);
        c.gtk_label_set_max_width_chars(@ptrCast(body), 48);
        c.gtk_box_append(@ptrCast(text), head);
        c.gtk_box_append(@ptrCast(text), body);
        c.gtk_box_append(@ptrCast(root), text);
        var buttons: [2]*c.GtkWidget = undefined;
        for (&buttons, [_]*const fn (*c.GtkButton, ?*anyopaque) callconv(.c) void{ &firstPressed, &secondPressed }) |*b, on_press| {
            b.* = c.gtk_button_new().?;
            c.gtk_widget_add_css_class(b.*, "pill");
            c.gtk_widget_set_focus_on_click(b.*, 0);
            g.connect(b.*, "clicked", on_press, row);
            c.gtk_box_append(@ptrCast(root), b.*);
        }
        const close = c.gtk_button_new_from_icon_name("window-close-symbolic").?;
        c.gtk_widget_add_css_class(close, "circular");
        c.gtk_widget_add_css_class(close, "nom-toast-close");
        c.gtk_widget_set_focus_on_click(close, 0);
        var buf: [64]u8 = undefined;
        var tip: [96]u8 = undefined;
        const chord = self.calls.chord(self.calls.ctx, &buf);
        const said = if (chord.len == 0)
            std.fmt.bufPrintSentinel(&tip, "Dismiss notice", .{}, 0) catch unreachable
        else
            std.fmt.bufPrintSentinel(&tip, "Dismiss notice  {s}", .{chord}, 0) catch unreachable;
        c.gtk_widget_set_tooltip_text(close, said.ptr);
        g.connect(close, "clicked", g.bind(Row, closePressed), row);
        c.gtk_box_append(@ptrCast(root), close);
        const click = c.gtk_gesture_click_new().?;
        g.connect(click, "released", &rowClicked, row);
        c.gtk_widget_add_controller(root, @ptrCast(click));
        const keys = c.gtk_event_controller_key_new().?;
        g.connect(keys, "key-pressed", &rowKey, row);
        c.gtk_widget_add_controller(root, keys);
        c.gtk_widget_set_margin_top(root, half_gap);
        c.gtk_widget_set_margin_bottom(root, half_gap);
        const reveal = g.ref(c.gtk_revealer_new().?);
        c.gtk_revealer_set_child(@ptrCast(reveal), root);
        g.connect(reveal, "notify::child-revealed", g.bind3(Row, slid), row);
        c.gtk_box_append(@ptrCast(self.box), reveal);
        row.* = .{ .owner = self, .key = key, .reveal = reveal, .root = root, .icon = icon, .spinner = spinner, .title = title, .fold = fold, .body = body, .buttons = buttons, .close = close };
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
        const open = t.fold == .open;
        g.setClass(row.root, "nom-toast-folds", t.fold != .none);
        g.setClass(row.root, "nom-toast-open", open);
        c.gtk_widget_set_halign(row.reveal, if (t.fold == .none) c.GTK_ALIGN_FILL else c.gtk_widget_get_halign(row.owner.box));
        for ([_]*c.GtkWidget{ row.icon, row.spinner, row.buttons[0], row.buttons[1], row.close }) |w| c.gtk_widget_set_valign(w, if (open) c.GTK_ALIGN_START else c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_visible(row.fold, @intFromBool(t.fold != .none));
        c.gtk_button_set_icon_name(@ptrCast(row.fold), if (open) "pan-down-symbolic" else "pan-end-symbolic");
        c.gtk_widget_set_tooltip_text(row.fold, if (open) "Collapse" else "Expand");
        setText(row.title, t.title);
        setText(row.body, t.body);
        c.gtk_label_set_ellipsize(@ptrCast(row.title), if (t.fold == .shut) c.PANGO_ELLIPSIZE_END else c.PANGO_ELLIPSIZE_NONE);
        c.gtk_label_set_max_width_chars(@ptrCast(row.title), if (t.fold == .none) -1 else title_chars);
        c.gtk_label_set_wrap(@ptrCast(row.title), @intFromBool(open));
        c.gtk_label_set_single_line_mode(@ptrCast(row.body), @intFromBool(!t.two_lines and !open));
        c.gtk_label_set_ellipsize(@ptrCast(row.body), if (open) c.PANGO_ELLIPSIZE_NONE else if (t.keeps_end) c.PANGO_ELLIPSIZE_MIDDLE else c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_wrap(@ptrCast(row.body), @intFromBool(open));
        c.gtk_widget_set_visible(row.body, @intFromBool(t.body.len > 0 and t.fold != .shut));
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
        const id = row.ids[which];
        const toast = self.queue.take(row.key) orelse return;
        defer self.queue.release(toast);
        self.sync();
        self.calls.button(self.calls.ctx, toast, id);
    }

    fn firstPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        pressed(@ptrCast(@alignCast(data)), 0);
    }

    fn secondPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        pressed(@ptrCast(@alignCast(data)), 1);
    }

    fn closePressed(row: *Row) void {
        row.owner.dismiss(row.key);
    }

    fn foldPressed(row: *Row) void {
        row.owner.toggle(row.key);
    }

    fn rowClicked(_: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data));
        if (c.gtk_widget_contains(row.root, x, y) != 0) row.owner.toggle(row.key);
    }

    fn rowKey(_: *c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const row: *Row = @ptrCast(@alignCast(data));
        if (keyval != c.GDK_KEY_Escape or c.gtk_widget_get_visible(row.fold) == 0) return 0;
        const self = row.owner;
        if (c.gtk_widget_get_visible(row.body) != 0) self.toggle(row.key);
        self.calls.keyboard_back(self.calls.ctx, null);
        return 1;
    }
};
