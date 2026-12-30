//! The cells a sidebar row and a tab in the tab bar share, drawn from a `rows.Row`: the lead (a tab's icons as a deck on their tiles, its progress pie, a host's icon, spinner or failed mark, and the dot on its corner), the title with the grey text after it and the filter's match, the end with a page per `rows.End` tag, the row's classes, and a dragged row's key as the drag's bytes. Also what the two lists do alike: a row's close x, menu and pointer, rows that open and close their own room and leave the list, the shown one scrolled into view, and the drop line.
//! Building block: A row's cells.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const rows = @import("../desk/rows.zig");
const tiles_of = @import("../desk/title.zig");
const theme = @import("../desk/theme.zig");
const hover_card = @import("hover_card.zig");

pub const Lead = struct {
    cell: *c.GtkWidget,
    icon: *c.GtkWidget,
    behind: [2]*c.GtkWidget,
    pie: *c.GtkWidget,
    spinner: ?*c.GtkWidget,

    pub fn init(dot: *c.GtkWidget, spins: bool) Lead {
        const cell = c.gtk_overlay_new().?;
        c.gtk_widget_add_css_class(cell, "nom-row-lead");
        c.gtk_widget_set_valign(cell, c.GTK_ALIGN_CENTER);
        const icon = c.gtk_image_new().?;
        c.gtk_overlay_set_child(@ptrCast(cell), icon);
        var behind: [2]*c.GtkWidget = undefined;
        for (&behind, 0..) |*strip, i| {
            strip.* = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
            c.gtk_widget_set_overflow(strip.*, c.GTK_OVERFLOW_HIDDEN);
            c.gtk_widget_add_css_class(strip.*, if (i == 0) "nom-row-behind-1" else "nom-row-behind-2");
            c.gtk_widget_set_valign(strip.*, c.GTK_ALIGN_START);
            c.gtk_box_append(@ptrCast(strip.*), c.gtk_image_new().?);
            c.gtk_overlay_add_overlay(@ptrCast(cell), strip.*);
        }
        const pie = hover_card.pie(0, 0);
        c.gtk_widget_set_valign(pie, c.GTK_ALIGN_FILL);
        c.gtk_overlay_add_overlay(@ptrCast(cell), pie);
        const spinner: ?*c.GtkWidget = if (spins) c.adw_spinner_new() else null;
        if (spinner) |dialling| {
            c.gtk_widget_set_halign(dialling, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_valign(dialling, c.GTK_ALIGN_CENTER);
            c.gtk_overlay_add_overlay(@ptrCast(cell), dialling);
        }
        c.gtk_widget_set_halign(dot, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
        c.gtk_overlay_add_overlay(@ptrCast(cell), dot);
        return .{ .cell = cell, .icon = icon, .behind = behind, .pie = pie, .spinner = spinner };
    }

    pub fn draw(self: Lead, lead: rows.Lead) void {
        const tiles: [3]tiles_of.Tile = if (lead == .icons) lead.icons.tile else .{ .plain, .plain, .plain };
        setTile(self.icon, tiles[0]);
        g.setIcon(self.icon, switch (lead) {
            .none => "",
            .icons => |s| s.names[0],
            .host => |h| switch (h.mark) {
                .icon => h.icon,
                .dialling => "",
                .failed => "nom-host-failed-symbolic",
            },
        });
        const mark: ?rows.Mark = if (lead == .host) lead.host.mark else null;
        if (self.spinner) |dialling| g.setVisible(dialling, mark == .dialling);
        g.setClass(self.icon, "warning", mark == .failed);
        for (self.behind, 1..) |strip, i| {
            const shows = lead == .icons and i < lead.icons.n;
            g.setVisible(strip, shows);
            if (shows) {
                g.setIcon(c.gtk_widget_get_first_child(strip).?, lead.icons.names[i]);
                setTile(c.gtk_widget_get_first_child(strip).?, tiles[i]);
            }
        }
        const pie = if (lead == .icons) lead.icons.pie else null;
        g.setVisible(self.pie, pie != null);
        if (pie) |p| hover_card.setPie(self.pie, p);
        if ((c.gtk_widget_get_opacity(self.icon) == 0) != (pie != null)) c.gtk_widget_set_opacity(self.icon, if (pie != null) 0 else 1);
    }
};

pub const End = struct {
    stack: *c.GtkWidget,
    number: *c.GtkWidget,
    close: *c.GtkWidget,
    add: *c.GtkWidget,
    chevron: *c.GtkWidget,
    fold: *c.GtkWidget,
    speaker: *c.GtkWidget,
    dots: *c.GtkWidget,

    pub fn init() End {
        const stack = c.gtk_stack_new().?;
        c.gtk_widget_add_css_class(stack, "nom-row-end");
        c.gtk_stack_set_hhomogeneous(@ptrCast(stack), 1);
        c.gtk_stack_set_transition_type(@ptrCast(stack), c.GTK_STACK_TRANSITION_TYPE_CROSSFADE);
        c.gtk_widget_set_valign(stack, c.GTK_ALIGN_CENTER);
        _ = c.gtk_stack_add_named(@ptrCast(stack), c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?, "none");
        const working = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 5).?;
        c.gtk_widget_set_halign(working, c.GTK_ALIGN_END);
        const speaker = mutedMark();
        const dots = workingMark();
        c.gtk_box_append(@ptrCast(working), speaker);
        c.gtk_box_append(@ptrCast(working), dots);
        _ = c.gtk_stack_add_named(@ptrCast(stack), working, "working");
        const number = c.gtk_label_new("").?;
        c.gtk_widget_add_css_class(number, "nom-row-number");
        c.gtk_widget_set_halign(number, c.GTK_ALIGN_END);
        _ = c.gtk_stack_add_named(@ptrCast(stack), number, "number");
        const close = endButton("window-close-symbolic", "Close Tab");
        c.gtk_widget_set_halign(close, c.GTK_ALIGN_END);
        _ = c.gtk_stack_add_named(@ptrCast(stack), close, "close");
        _ = c.gtk_stack_add_named(@ptrCast(stack), mutedMark(), "muted");
        const add = endButton("list-add-symbolic", "New Tab in Session");
        const chevron = endButton("pan-down-symbolic", null);
        const fold = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_set_halign(fold, c.GTK_ALIGN_END);
        c.gtk_box_append(@ptrCast(fold), add);
        c.gtk_box_append(@ptrCast(fold), chevron);
        _ = c.gtk_stack_add_named(@ptrCast(stack), fold, "fold");
        return .{ .stack = stack, .number = number, .close = close, .add = add, .chevron = chevron, .fold = fold, .speaker = speaker, .dots = dots };
    }

    pub fn draw(self: End, row: *const rows.Row, lit: rows.NumberSet, pointed: bool, motion_ms: c.guint) void {
        var digit: [2]u8 = undefined;
        g.setText(self.number, if (row.ordinal > 0) std.fmt.bufPrint(&digit, "{d}", .{row.ordinal}) catch unreachable else "");
        const shown = rows.end(row, lit, pointed);
        const resting = rows.end(row, .empty, false);
        g.setVisible(self.speaker, resting == .working and resting.working.muted);
        if (shown == .fold) {
            g.setVisible(self.add, shown.fold.add);
            c.gtk_button_set_icon_name(@ptrCast(self.chevron), if (shown.fold.open) "pan-down-symbolic" else "pan-end-symbolic");
            c.gtk_widget_set_tooltip_text(self.chevron, if (shown.fold.open) "Collapse" else "Expand");
        }
        c.gtk_stack_set_transition_duration(@ptrCast(self.stack), motion_ms);
        const page: [:0]const u8 = switch (shown) {
            inline else => |_, tag| @tagName(tag),
        };
        const now = c.gtk_stack_get_visible_child_name(@ptrCast(self.stack));
        if (now == null or !std.mem.eql(u8, std.mem.span(now), page)) c.gtk_stack_set_visible_child_name(@ptrCast(self.stack), page.ptr);
        g.setVisible(self.stack, shown != .none);
    }
};

fn mutedMark() *c.GtkWidget {
    const muted = c.gtk_image_new_from_icon_name("audio-volume-muted-symbolic").?;
    c.gtk_widget_add_css_class(muted, "nom-row-muted");
    c.gtk_widget_set_halign(muted, c.GTK_ALIGN_END);
    c.gtk_widget_set_valign(muted, c.GTK_ALIGN_CENTER);
    return muted;
}

fn endButton(icon: [:0]const u8, tooltip: ?[:0]const u8) *c.GtkWidget {
    const button = flatButton(icon, tooltip);
    c.gtk_widget_add_css_class(button, "nom-row-button");
    c.gtk_widget_set_valign(button, c.GTK_ALIGN_CENTER);
    return button;
}

pub fn flatButton(icon: [:0]const u8, tooltip: ?[:0]const u8) *c.GtkWidget {
    const button = c.gtk_button_new_from_icon_name(icon.ptr).?;
    c.gtk_widget_add_css_class(button, "flat");
    c.gtk_widget_set_focus_on_click(button, 0);
    if (tooltip) |text| c.gtk_widget_set_tooltip_text(button, text.ptr);
    return button;
}

pub fn cutLabel() *c.GtkWidget {
    const label = c.gtk_label_new("").?;
    c.gtk_label_set_xalign(@ptrCast(label), 0);
    c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
    return label;
}

pub fn workingMark() *c.GtkWidget {
    const working = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_add_css_class(working, "nom-row-working");
    c.gtk_widget_set_halign(working, c.GTK_ALIGN_END);
    c.gtk_widget_set_valign(working, c.GTK_ALIGN_CENTER);
    for (0..3) |_| c.gtk_box_append(@ptrCast(working), c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?);
    return working;
}

pub fn newDot() *c.GtkWidget {
    const dot = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_add_css_class(dot, "nom-row-dot");
    return dot;
}

pub fn drawDot(dot: *c.GtkWidget, shown: rows.Dot) void {
    g.setVisible(dot, shown != .none);
    inline for (.{ .unseen, .blocked, .failed, .asking }) |of| g.setClass(dot, "nom-row-dot-" ++ @tagName(of), shown == of);
}

pub fn drawState(widget: *c.GtkWidget, row: *const rows.Row) void {
    g.setClass(widget, "nom-row-shown", row.shown);
    g.setClass(widget, "nom-row-stale", row.stale);
    g.setClass(widget, "nom-row-hops", row.hops);
}

pub fn drawTitle(label: *c.GtkWidget, row: *const rows.Row, palette: *const theme.ChromePalette) void {
    var buf: [600]u8 = undefined;
    const text = if (row.dim.len == 0) row.title else std.fmt.bufPrint(&buf, "{s} {s}", .{ row.title, row.dim }) catch row.title;
    g.setText(label, text);
    const attrs = c.pango_attr_list_new().?;
    defer c.pango_attr_list_unref(attrs);
    if (row.dim.len > 0 and text.len > row.title.len) {
        c.pango_attr_list_insert(attrs, foreground(if (row.shown) palette.soft else palette.quiet, row.title.len + 1, text.len));
    }
    if (row.hit) |h| if (h.start + h.len <= row.title.len) c.pango_attr_list_insert(attrs, foreground(palette.accent, h.start, h.start + h.len));
    const now = c.gtk_label_get_attributes(@ptrCast(label));
    if (now) |held| {
        if (c.pango_attr_list_equal(held, attrs) != 0) return;
    } else if (row.dim.len == 0 and row.hit == null) return;
    c.gtk_label_set_attributes(@ptrCast(label), attrs);
}

fn foreground(rgb: u24, start: usize, end: usize) *c.PangoAttribute {
    const channel = struct {
        fn of(value: u24, shift: u5) u16 {
            return @as(u16, @as(u8, @truncate(value >> shift))) * 257;
        }
    }.of;
    const mark = c.pango_attr_foreground_new(channel(rgb, 16), channel(rgb, 8), channel(rgb, 0)).?;
    mark.*.start_index = @intCast(start);
    mark.*.end_index = @intCast(end);
    return mark;
}

fn setTile(image: *c.GtkWidget, tile: tiles_of.Tile) void {
    inline for (comptime std.enums.values(tiles_of.Tile)) |t| if (t != .plain) g.setClass(image, "nom-tile-" ++ @tagName(t), tile == t);
    g.setClass(image, "nom-tile", tile != .plain);
}

pub fn dragContent(key: rows.Key) *c.GdkContentProvider {
    var raw: [17]u8 = undefined;
    raw[0] = @backingInt(key.kind);
    @memcpy(raw[1..], &key.id);
    return g.bytesContent(&raw);
}

pub fn draggedKey(value: *const c.GValue) ?rows.Key {
    const raw = g.bytesOf(value) orelse return null;
    if (raw.len != 17) return null;
    return .{ .kind = std.enums.fromInt(rows.Kind, raw[0]) orelse return null, .id = raw[1..17].* };
}

pub fn Listing(comptime Owner: type, comptime Cells: type) type {
    return struct {
        pub fn begin(self: *Owner, list: rows.List, mover: *c.GtkWidget) c.guint {
            const travels = list.scope != null and std.meta.eql(list.scope, self.scope) and self.cells.count() > 0;
            self.scope = list.scope;
            var it = self.cells.valueIterator();
            while (it.next()) |w| w.*.seen = false;
            return if (travels) c.gtk_revealer_get_transition_duration(@ptrCast(mover)) else 0;
        }

        pub fn leave(self: *Owner, motion_ms: c.guint) bool {
            var gone: std.ArrayList(*Cells) = .empty;
            defer gone.deinit(self.alloc);
            var it = self.cells.valueIterator();
            while (it.next()) |w| if (!w.*.seen and (listed(w.*) or motion_ms == 0 or closed(w.*))) gone.append(self.alloc, w.*) catch {};
            for (gone.items) |w| if (motion_ms == 0 or closed(w) or c.gtk_widget_get_mapped(w.row) == 0) self.drop(w) else Owner.slide(w, false, motion_ms);
            return gone.items.len > 0;
        }

        pub fn settle(self: *Owner, list: rows.List) void {
            const working = for (list.rows) |row| {
                if (row.rest == .working) break true;
            } else false;
            const turned = (c.gtk_widget_has_css_class(self.list, "nom-rows-working") != 0) != working;
            g.setClass(self.list, "nom-rows-working", working);
            if (turned) restyleDots(self);
            if (rows.revealed(&self.revealed, list)) |key| self.scroll_to = key;
            if (travelling(self)) return;
            if (!Owner.across) scrollToShown(self) else if (self.scroll_to != null) rest(self);
        }

        pub fn rest(self: *Owner) void {
            if (self.rests_in == 0) _ = c.gtk_widget_add_tick_callback(self.list, &rested, self, null);
            self.rests_in = if (Owner.across) 2 else 1;
        }

        fn scrollToShown(self: *Owner) void {
            const key = self.scroll_to orelse return;
            self.scroll_to = null;
            if (self.cells.get(key)) |w| g.reveal(w.row);
        }

        fn travelling(self: *const Owner) bool {
            var it = self.cells.valueIterator();
            while (it.next()) |w| if (listed(w.*) != (c.gtk_revealer_get_child_revealed(@ptrCast(w.*.reveal)) != 0)) return true;
            return false;
        }

        pub fn slide(w: *Cells, in: bool, motion_ms: c.guint) void {
            if (!in) g.setClass(w.row, "nom-row-shown", false);
            c.gtk_widget_set_can_target(w.row, @intFromBool(in));
            c.gtk_widget_set_can_focus(w.row, @intFromBool(in));
            c.gtk_widget_set_overflow(w.reveal, c.GTK_OVERFLOW_HIDDEN);
            c.gtk_revealer_set_transition_duration(@ptrCast(w.reveal), motion_ms);
            c.gtk_revealer_set_reveal_child(@ptrCast(w.reveal), @intFromBool(in));
        }

        pub fn listed(w: *const Cells) bool {
            return c.gtk_revealer_get_reveal_child(@ptrCast(w.reveal)) != 0;
        }

        fn closed(w: *const Cells) bool {
            return !listed(w) and c.gtk_revealer_get_child_revealed(@ptrCast(w.reveal)) == 0;
        }

        fn slid(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
            const w: *Cells = @ptrCast(@alignCast(data));
            const self = w.owner;
            const travelled = c.gtk_revealer_get_transition_duration(@ptrCast(w.reveal)) != 0;
            if (c.gtk_revealer_get_child_revealed(@ptrCast(w.reveal)) != 0) {
                c.gtk_widget_set_overflow(w.reveal, c.GTK_OVERFLOW_VISIBLE);
            } else if (!listed(w) and c.gtk_widget_get_mapped(w.reveal) != 0) self.drop(w) else return;
            if (travelled and !travelling(self)) rest(self);
        }

        fn rested(_: [*c]c.GtkWidget, _: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
            const self: *Owner = @ptrCast(@alignCast(data));
            self.rests_in -= 1;
            if (self.rests_in > 0) return 1;
            if (travelling(self)) return 0;
            scrollToShown(self);
            _ = self.emit(.rested);
            return 0;
        }

        fn restyleDots(self: *Owner) void {
            var it = self.cells.valueIterator();
            while (it.next()) |w| {
                var dot = c.gtk_widget_get_first_child(w.*.end.dots);
                while (dot) |d| : (dot = c.gtk_widget_get_next_sibling(d)) {
                    var style_read: c.GdkRGBA = undefined;
                    c.gtk_widget_get_color(d, &style_read);
                }
            }
        }

        pub fn listen(w: *Cells) void {
            g.connect(w.end.close, "clicked", &closePressed, w);
            g.connect(w.motion, "notify::contains-pointer", &hoverChanged, w);
            c.gtk_widget_add_controller(w.row, w.motion);
            g.connect(w.reveal, "notify::child-revealed", &slid, w);
            const secondary = c.gtk_gesture_click_new().?;
            c.gtk_gesture_single_set_button(@ptrCast(secondary), c.GDK_BUTTON_SECONDARY);
            g.connect(secondary, "pressed", &menuPressed, w);
            c.gtk_widget_add_controller(w.row, @ptrCast(secondary));
        }

        pub fn forget(self: *Owner, w: *Cells) void {
            _ = self.cells.remove(w.key);
            for ([_]*anyopaque{ w.motion, w.reveal }) |heard| _ = c.g_signal_handlers_disconnect_matched(heard, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, w);
        }

        pub fn pointed(w: *const Cells) bool {
            return c.gtk_event_controller_motion_contains_pointer(@ptrCast(w.motion)) != 0;
        }

        fn hoverChanged(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
            const w: *Cells = @ptrCast(@alignCast(data));
            _ = w.owner.emit(.{ .hover = .{ .key = w.key, .inside = pointed(w) } });
        }

        fn menuPressed(press: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
            const w: *Cells = @ptrCast(@alignCast(data));
            _ = w.owner.emit(.{ .menu = .{ .key = w.key, .at = .pressed(press, x, y) } });
        }

        fn closePressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
            const w: *Cells = @ptrCast(@alignCast(data));
            _ = w.owner.emit(.{ .close = w.key });
        }

        pub fn takeDrops(self: *Owner) void {
            const target = c.gtk_drop_target_new(c.g_bytes_get_type(), c.GDK_ACTION_MOVE).?;
            c.gtk_drop_target_set_preload(target, 1);
            g.connect(target, "motion", &dropMotion, self);
            g.connect(target, "leave", &dropLeave, self);
            g.connect(target, "drop", &dropped, self);
            c.gtk_widget_add_controller(self.list, @ptrCast(target));
        }

        fn landing(self: *Owner, value: ?*const c.GValue, x: f64, y: f64, commit: bool) bool {
            clearMarks(self);
            const dragged = draggedKey(value orelse return false) orelse return false;
            const w = self.rowAt(x, y) orelse return false;
            var r: c.graphene_rect_t = undefined;
            if (c.gtk_widget_compute_bounds(w.row, self.list, &r) == 0) return false;
            const past = if (Owner.across) x > r.origin.x + r.size.width / 2 else y > r.origin.y + r.size.height / 2;
            if (!self.emit(.{ .drop = .{ .dragged = dragged, .over = w.key, .below = past, .commit = commit } })) return false;
            if (!commit) g.setClass(if (Owner.across) w.reveal else w.row, if (past) "nom-drop-below" else "nom-drop-above", true);
            return true;
        }

        fn clearMarks(self: *Owner) void {
            var it = self.cells.valueIterator();
            while (it.next()) |w| inline for (.{ "nom-drop-above", "nom-drop-below" }) |class| g.setClass(if (Owner.across) w.*.reveal else w.*.row, class, false);
        }

        fn dropLeave(_: *c.GtkDropTarget, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
            clearMarks(@ptrCast(@alignCast(data)));
        }

        fn dropMotion(target: *c.GtkDropTarget, x: f64, y: f64, data: ?*anyopaque) callconv(.c) c.GdkDragAction {
            return if (landing(@ptrCast(@alignCast(data)), c.gtk_drop_target_get_value(target), x, y, false)) c.GDK_ACTION_MOVE else 0;
        }

        fn dropped(_: *c.GtkDropTarget, value: *const c.GValue, x: f64, y: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
            return @intFromBool(landing(@ptrCast(@alignCast(data)), value, x, y, true));
        }
    };
}
