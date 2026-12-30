//! The sidebar's GTK widgets: rows drawn from `rows.List` with a tab's icons as a deck on their tiles and its progress pie, a hovered tab row's close x, a host's or session's chevron and ⊕, a host's pill, the muted mark, an Activity row's age and chip, the messages too long for their rows, which loop, and a tab's title and message, which take turns on its line, all on one tick for the whole list, the header in the title row Toolbar Behavior slides, with Back and Forward, the eye with its dot, the command mark and the plus, the footer with the host menu, the filter and the New Session and Add Remote Host buttons, the edge at the panes' left, a divider's grip, that drags the width, and the drag and drop of rows.
//! Building block: The sidebar's widgets.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const rows = @import("../desk/rows.zig");
const actions = @import("../desk/actions.zig");
const prefs = @import("../desk/prefs.zig");
const popover = @import("popover.zig");
const row_cells = @import("row_cells.zig");
const marquee = @import("../desk/marquee.zig");
const theme = @import("../desk/theme.zig");
const tab_area = @import("tab_area.zig");

/// What the sidebar tells the window. Most events are notices; `drag` and
/// `drop` answer whether the row may move, in the call's bool.
pub const Event = union(enum) {
    activate: rows.Key,
    /// The Activity button: true lists Activity, false the sessions.
    mode: bool,
    filter: FilterEvent,
    menu: struct { key: rows.Key, at: popover.Anchor },
    close: rows.Key,
    fold: rows.Key,
    add: rows.Key,
    pill: rows.Key,
    /// The pointer came onto a row (true) or left it (false): its end is
    /// drawn again, and the hover card hears of it.
    hover: struct { key: rows.Key, inside: bool },
    /// A primary press on a host row's lead. A popover it opens takes the
    /// release, so the row isn't activated.
    lead: struct { key: rows.Key, anchor: *c.GtkWidget },
    act: actions.Action,
    /// The footer's host button was pressed: its menu opens at the widget.
    hosts: *c.GtkWidget,
    /// The edge handle's drag ended: the width it left, in pixels.
    width: u16,
    drag: rows.Key,
    /// Whether the dragged row lands above or below another, and with
    /// `commit`, lands it.
    drop: struct { dragged: rows.Key, over: rows.Key, below: bool, commit: bool },
    rested,
    let_go,
};

pub const Calls = struct {
    ctx: *anyopaque,
    event: *const fn (*anyopaque, Event) bool,
    chord: *const fn (*anyopaque, actions.Action, []u8) []const u8,
};

pub fn pressing(comptime action: actions.Action) *const fn (*c.GtkButton, ?*anyopaque) callconv(.c) void {
    return &struct {
        fn pressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
            const calls: *const Calls = @ptrCast(@alignCast(data));
            _ = calls.event(calls.ctx, .{ .act = action });
        }
    }.pressed;
}

pub const Navigation = struct {
    slot: *c.GtkWidget,
    back: *c.GtkWidget,
    forward: *c.GtkWidget,

    pub fn init(calls: *const Calls) Navigation {
        const self: Navigation = .{ .slot = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2).?, .back = row_cells.flatButton("go-previous-symbolic", "Navigate Back"), .forward = row_cells.flatButton("go-next-symbolic", "Navigate Forward") };
        c.gtk_widget_set_visible(self.slot, 0);
        inline for (.{ .{ self.back, .navigate_back }, .{ self.forward, .navigate_forward } }) |b| {
            c.gtk_box_append(@ptrCast(self.slot), b[0]);
            g.connect(b[0], "query-tooltip", tooltip(b[1]), @constCast(calls));
            g.connect(b[0], "clicked", pressing(b[1]), @constCast(calls));
        }
        return self;
    }

    pub fn set(self: Navigation, shown: bool, can_back: bool, can_forward: bool) void {
        g.setVisible(self.slot, shown);
        inline for (.{ .{ self.back, can_back }, .{ self.forward, can_forward } }) |b| {
            if ((c.gtk_widget_get_sensitive(b[0]) != 0) != b[1]) c.gtk_widget_set_sensitive(b[0], @intFromBool(b[1]));
        }
    }

    fn tooltip(comptime action: actions.Action) *const fn (*c.GtkWidget, c.gint, c.gint, c.gboolean, *c.GtkTooltip, ?*anyopaque) callconv(.c) c.gboolean {
        return &struct {
            fn asked(_: *c.GtkWidget, _: c.gint, _: c.gint, _: c.gboolean, tip: *c.GtkTooltip, data: ?*anyopaque) callconv(.c) c.gboolean {
                const calls: *const Calls = @ptrCast(@alignCast(data));
                return @import("pane_header.zig").actionTooltip(tip, actions.spec(action).title, action, calls.ctx, calls.chord);
            }
        }.asked;
    }
};

pub fn addTools(header: *c.GtkWidget, calls: *const Calls) void {
    inline for (.{ .{ "nom-command-symbolic", "Command Palette", .palette_toggle }, .{ "list-add-symbolic", "New Tab", .tab_new } }) |tool| {
        const button = row_cells.flatButton(tool[0], tool[1]);
        c.gtk_box_append(@ptrCast(header), button);
        g.connect(button, "clicked", pressing(tool[2]), @constCast(calls));
    }
}

/// What the filter and the keys on a row tell the window: the query changed;
/// Enter in the field; Escape in it; Down in it, which moves the keyboard to
/// the first row; Escape on a row, which gives the keyboard back to the pane.
pub const FilterEvent = enum { changed, picked, stopped, down, leave };

/// One row's widgets: its key, its cells and its place in the list. A
/// slot's value lives in GTK, written only where it differs, so no copy of
/// a `rows.Row` is kept here.
const Cells = struct {
    owner: *Sidebar,
    key: rows.Key,
    /// The row's place in the list `update` was last given: the sort key.
    index: usize,
    seen: bool = true,
    reveal: *c.GtkWidget,
    row: *c.GtkWidget,
    lead: ?row_cells.Lead = null,
    dot: *c.GtkWidget,
    title: *c.GtkWidget,
    /// Line 1 of an Activity row (its age at the right) or the empty note.
    line: ?Line = null,
    /// Line 2 of an Activity row: the chip, the blocked kind over the message.
    chip: ?Chip = null,
    turns: ?Turns = null,
    end: row_cells.End,
    pill: ?*c.GtkWidget = null,
    /// Whether the pointer is on the row is GTK's, asked when it draws.
    motion: *c.GtkEventController,

    const Line = struct { box: *c.GtkWidget, text: Marquee, age: *c.GtkWidget };
    const Chip = struct { box: *c.GtkWidget, kind: *c.GtkWidget, msg: Marquee };
};

pub const Marquee = struct {
    view: *c.GtkWidget,
    text: *c.GtkWidget,
    second_copy: *c.GtkWidget,
    began_ms: ?i64 = null,

    fn init(sidebar: *Sidebar) Marquee {
        const self: Marquee = .{ .view = c.gtk_scrolled_window_new().?, .text = row_cells.cutLabel(), .second_copy = row_cells.cutLabel() };
        const copies = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_add_css_class(copies, "nom-row-marquee");
        c.gtk_box_append(@ptrCast(copies), self.text);
        c.gtk_box_append(@ptrCast(copies), self.second_copy);
        c.gtk_widget_set_visible(self.second_copy, 0);
        c.g_object_set(self.second_copy, "accessible-role", @as(c_int, c.GTK_ACCESSIBLE_ROLE_NONE), @as(?*anyopaque, null));
        c.gtk_scrolled_window_set_policy(@ptrCast(self.view), c.GTK_POLICY_NEVER, c.GTK_POLICY_NEVER);
        c.gtk_scrolled_window_set_child(@ptrCast(self.view), copies);
        c.gtk_scrolled_window_set_propagate_natural_width(@ptrCast(self.view), 1);
        c.gtk_widget_set_can_target(self.view, 0);
        g.connect(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.view)), "changed", &Sidebar.marqueesChanged, sidebar);
        return self;
    }

    fn set(self: *Marquee, words: []const u8, may_scroll: bool) void {
        if (!std.mem.eql(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(self.text))), words)) self.toStart();
        for ([_]*c.GtkWidget{ self.text, self.second_copy }) |label| g.setText(label, words);
        if (self.mayScroll() == may_scroll) return;
        self.toStart();
        c.gtk_scrolled_window_set_policy(@ptrCast(self.view), if (may_scroll) c.GTK_POLICY_EXTERNAL else c.GTK_POLICY_NEVER, c.GTK_POLICY_NEVER);
        for ([_]*c.GtkWidget{ self.text, self.second_copy }) |label| c.gtk_label_set_ellipsize(@ptrCast(label), if (may_scroll) c.PANGO_ELLIPSIZE_NONE else c.PANGO_ELLIPSIZE_END);
    }

    fn toStart(self: *Marquee) void {
        self.began_ms = null;
        g.setVisible(self.second_copy, false);
        c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.view)), 0);
    }

    fn mayScroll(self: *const Marquee) bool {
        return c.gtk_label_get_ellipsize(@ptrCast(self.text)) == c.PANGO_ELLIPSIZE_NONE;
    }

    const Loop = union(enum) { not_laid_out, fits, length: f64 };

    fn loop(self: *Marquee) Loop {
        const room = c.gtk_widget_get_width(self.view);
        if (room == 0) return .fits;
        var natural: c_int = 0;
        c.gtk_widget_measure(self.text, c.GTK_ORIENTATION_HORIZONTAL, -1, null, &natural, null, null);
        if (c.gtk_widget_get_width(self.text) != natural) return .not_laid_out;
        const too_long = natural > room;
        if (too_long and c.gtk_widget_get_visible(self.second_copy) == 0) self.began_ms = null;
        g.setVisible(self.second_copy, too_long);
        if (!too_long) return .fits;
        var second: c.graphene_rect_t = undefined;
        if (c.gtk_widget_compute_bounds(self.second_copy, self.text, &second) == 0) return .not_laid_out;
        return .{ .length = second.origin.x };
    }

    fn moveTo(self: *Marquee, offset: f64) void {
        const pixels = c.gdk_surface_get_scale(c.gtk_native_get_surface(c.gtk_widget_get_native(self.view)));
        const at = @round(offset * pixels) / pixels;
        const adjustment = c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.view));
        if (c.gtk_adjustment_get_value(adjustment) != at) c.gtk_adjustment_set_value(adjustment, at);
    }

    fn step(self: *Marquee, now_ms: i64) bool {
        const length = switch (self.loop()) {
            .not_laid_out => return true,
            .fits => return false,
            .length => |length| length,
        };
        const began = self.began_ms orelse now_ms;
        self.began_ms = began;
        self.moveTo(marquee.offset(length, @intCast(now_ms - began)));
        return true;
    }
};

pub const Turns = struct {
    title: *c.GtkWidget,
    message: Marquee,
    turn: ?marquee.Turn = null,

    fn init(sidebar: *Sidebar, title: *c.GtkWidget) Turns {
        const self: Turns = .{ .title = title, .message = .init(sidebar) };
        self.show(.title);
        return self;
    }

    fn set(self: *Turns, words: []const u8) void {
        g.setVisible(self.message.view, words.len > 0);
        self.message.set(words, words.len > 0);
        if (words.len > 0) return;
        self.turn = null;
        self.show(.title);
    }

    fn show(self: *const Turns, whose: marquee.Whose) void {
        c.gtk_widget_set_opacity(self.title, if (whose == .title) 1 else 0);
        c.gtk_widget_set_opacity(self.message.view, if (whose == .message) 1 else 0);
    }

    fn step(self: *Turns, now_ms: i64) bool {
        const length = switch (self.message.loop()) {
            .not_laid_out => return true,
            .fits => 0,
            .length => |length| length,
        };
        var turn = self.turn orelse marquee.Turn{ .began_ms = now_ms };
        if (self.message.began_ms == null) {
            turn = turn.reworded(now_ms);
            self.message.began_ms = now_ms;
        }
        turn = turn.at(length, now_ms);
        self.turn = turn;
        self.message.moveTo(turn.moved(length, now_ms));
        self.show(turn.whose);
        return true;
    }
};

const cells_data = "nom-row-cells";

fn cellsOf(row: *c.GtkListBoxRow) *Cells {
    return @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(row), cells_data).?));
}

const listing = row_cells.Listing(Sidebar, Cells);

pub const Sidebar = struct {
    pub const across = false;

    alloc: std.mem.Allocator,
    root: *c.GtkWidget,
    edge: *c.GtkWidget,
    grab_width: c_int = 0,
    /// The title row: the header in a revealer, which Toolbar Behavior slides.
    title_row: *c.GtkWidget,
    header: *c.GtkWidget,
    navigation: Navigation,
    list: *c.GtkWidget,
    cells: std.AutoHashMapUnmanaged(rows.Key, *Cells) = .empty,
    revealed: ?rows.Key = null,
    scroll_to: ?rows.Key = null,
    rests_in: u8 = 0,
    scope: ?u64 = null,
    /// Every lead cell, and every end stack: GTK gives each of the two
    /// columns one width across the rows, at any font or text size.
    leads: *c.GtkSizeGroup,
    ends: *c.GtkSizeGroup,
    calls: Calls,
    activity: *c.GtkWidget,
    filter: *c.GtkWidget,
    /// The dot on the Activity button, drawn while something needs attention.
    eye_dot: *c.GtkWidget,
    /// The footer's host menu button, linked to the filter, and its New
    /// Session and Add Remote Host buttons.
    host_menu: *c.GtkWidget,
    new_session: *c.GtkWidget,
    add_host: *c.GtkWidget,
    pressed: ?rows.Key = null,
    dragged: ?*c.GtkWidget = null,
    marquee_tick: c_uint = 0,
    marquee_layout_seen: bool = true,

    pub fn init(self: *Sidebar, alloc: std.mem.Allocator, calls: Calls) void {
        const root = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_add_css_class(root, "nom-sidebar");
        c.gtk_widget_set_size_request(root, prefs.default_width, -1);
        c.gtk_widget_set_hexpand(root, 0);
        const handle = c.gtk_window_handle_new().?;
        const header = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2).?;
        c.gtk_widget_add_css_class(header, "nom-sidebar-header");
        c.gtk_window_handle_set_child(@ptrCast(handle), header);
        const title_row = c.gtk_revealer_new().?;
        c.gtk_revealer_set_transition_type(@ptrCast(title_row), c.GTK_REVEALER_TRANSITION_TYPE_SLIDE_DOWN);
        c.gtk_revealer_set_reveal_child(@ptrCast(title_row), 1);
        c.gtk_revealer_set_child(@ptrCast(title_row), handle);
        c.gtk_box_append(@ptrCast(root), title_row);
        const list = c.gtk_list_box_new().?;
        c.gtk_list_box_set_selection_mode(@ptrCast(list), c.GTK_SELECTION_NONE);
        c.gtk_list_box_set_sort_func(@ptrCast(list), @ptrCast(&order), null, null);
        c.gtk_widget_add_css_class(list, "nom-sidebar-rows");
        c.gtk_widget_set_margin_start(list, 6);
        c.gtk_widget_set_margin_end(list, 6);
        const scroll = c.gtk_scrolled_window_new().?;
        c.gtk_scrolled_window_set_policy(@ptrCast(scroll), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_child(@ptrCast(scroll), list);
        g.connect(list, "map", &marqueesChanged, self);
        for ([_][*:0]const u8{ "value-changed", "changed" }) |moved| g.connect(c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroll)), moved, &marqueesChanged, self);
        c.gtk_widget_set_vexpand(scroll, 1);
        c.gtk_box_append(@ptrCast(root), scroll);
        // The footer: the host menu linked to
        // the filter, then New Session and Add Remote Host.
        const filter = c.gtk_search_entry_new().?;
        c.gtk_search_entry_set_placeholder_text(@ptrCast(filter), "Filter");
        c.gtk_widget_set_visible(c.gtk_widget_get_first_child(filter), 0);
        c.gtk_widget_set_hexpand(filter, 1);
        c.gtk_editable_set_width_chars(@ptrCast(filter), 1);
        c.gtk_editable_set_max_width_chars(@ptrCast(filter), 1);
        const host_menu = c.gtk_button_new_from_icon_name("nom-filter-symbolic").?;
        c.gtk_widget_set_focus_on_click(host_menu, 0);
        c.gtk_widget_set_tooltip_text(host_menu, "Hosts");
        const linked = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_add_css_class(linked, "linked");
        c.gtk_widget_set_hexpand(linked, 1);
        c.gtk_box_append(@ptrCast(linked), host_menu);
        c.gtk_box_append(@ptrCast(linked), filter);
        const footer = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2).?;
        c.gtk_widget_add_css_class(footer, "nom-sidebar-footer");
        c.gtk_widget_set_margin_start(footer, 4);
        c.gtk_widget_set_margin_end(footer, 4);
        c.gtk_widget_set_margin_top(footer, 4);
        c.gtk_widget_set_margin_bottom(footer, 6);
        c.gtk_box_append(@ptrCast(footer), linked);
        const new_session = row_cells.flatButton("nom-new-session-symbolic", "New Session");
        const add_host = row_cells.flatButton("nom-host-add-symbolic", "Add Remote Host\u{2026}");
        c.gtk_box_append(@ptrCast(footer), new_session);
        c.gtk_box_append(@ptrCast(footer), add_host);
        c.gtk_box_append(@ptrCast(root), footer);
        const activity = c.gtk_toggle_button_new().?;
        c.gtk_widget_set_focus_on_click(activity, 0);
        c.gtk_widget_add_css_class(activity, "flat");
        c.gtk_widget_add_css_class(activity, "nom-eye");
        c.gtk_widget_set_tooltip_text(activity, "Activity");
        const eye = @import("pane_header.zig").dotted("view-reveal-symbolic");
        c.gtk_button_set_child(@ptrCast(activity), eye.overlay);
        self.* = .{
            .alloc = alloc,
            .root = root,
            .edge = @import("tab_area.zig").grip(false),
            .title_row = title_row,
            .header = header,
            .navigation = .init(&self.calls),
            .list = list,
            .leads = c.gtk_size_group_new(c.GTK_SIZE_GROUP_HORIZONTAL).?,
            .ends = c.gtk_size_group_new(c.GTK_SIZE_GROUP_HORIZONTAL).?,
            .calls = calls,
            .activity = activity,
            .eye_dot = eye.dot,
            .filter = filter,
            .host_menu = host_menu,
            .new_session = new_session,
            .add_host = add_host,
        };
        g.connect(new_session, "clicked", pressing(.session_new), &self.calls);
        g.connect(add_host, "clicked", pressing(.host_add), &self.calls);
        g.connect(host_menu, "clicked", &hostsPressed, self);
        g.connect(list, "row-activated", &activated, self);
        g.connect(activity, "toggled", &modeToggled, self);
        g.connect(filter, "search-changed", &filterChanged, self);
        g.connect(filter, "activate", &filterPicked, self);
        g.connect(filter, "stop-search", &filterStopped, self);
        const filter_keys = c.gtk_event_controller_key_new().?;
        g.connect(filter_keys, "key-pressed", &filterKey, self);
        c.gtk_widget_add_controller(filter, filter_keys);
        const keys = c.gtk_event_controller_key_new().?;
        g.connect(keys, "key-pressed", &rowKey, self);
        c.gtk_widget_add_controller(list, keys);
        listing.takeDrops(self);
        // Where the press was: the drag source reports where the pointer
        // had got to by the time it moved far enough, which may be another row.
        const press = c.gtk_gesture_click_new().?;
        c.gtk_event_controller_set_propagation_phase(@ptrCast(press), c.GTK_PHASE_CAPTURE);
        g.connect(press, "pressed", &pressedAt, self);
        c.gtk_widget_add_controller(list, @ptrCast(press));
        const again = c.gtk_gesture_click_new().?;
        g.connect(again, "released", &repeatReleased, self);
        c.gtk_widget_add_controller(list, @ptrCast(again));
        // One drag source for every row, picking the row under the pointer; in
        // the capture phase, before the list box's own click claims the press.
        const source = c.gtk_drag_source_new().?;
        c.gtk_drag_source_set_actions(source, c.GDK_ACTION_MOVE);
        c.gtk_event_controller_set_propagation_phase(@ptrCast(source), c.GTK_PHASE_CAPTURE);
        g.connect(source, "prepare", &dragPrepare, self);
        g.connect(source, "drag-begin", &dragBegan, self);
        c.gtk_widget_add_controller(list, @ptrCast(source));
    }

    pub fn finishHeader(self: *Sidebar) void {
        const spacer = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_set_hexpand(spacer, 1);
        c.gtk_box_append(@ptrCast(self.header), spacer);
        c.gtk_box_append(@ptrCast(self.header), self.navigation.slot);
        c.gtk_box_append(@ptrCast(self.header), self.activity);
        addTools(self.header, &self.calls);
    }

    fn hostsPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .hosts = self.host_menu });
    }

    pub fn emit(self: *Sidebar, event: Event) bool {
        return self.calls.event(self.calls.ctx, event);
    }

    /// Toolbar Behavior: the title row slides in or out.
    pub fn setTitleRow(self: *Sidebar, shown: bool) void {
        if ((c.gtk_revealer_get_reveal_child(@ptrCast(self.title_row)) != 0) == shown) return;
        c.gtk_revealer_set_reveal_child(@ptrCast(self.title_row), @intFromBool(shown));
    }

    pub fn titleRowHeight(self: *const Sidebar) u32 {
        var natural: c_int = 0;
        c.gtk_widget_measure(self.header, c.GTK_ORIENTATION_VERTICAL, -1, null, &natural, null, null);
        return @intCast(@max(natural, 0));
    }

    /// The sidebar's width: its width request, which the edge drag and the
    /// saved width set.
    pub fn width(self: *const Sidebar) u16 {
        var w: c_int = 0;
        c.gtk_widget_get_size_request(self.root, &w, null);
        return prefs.clampWidth(w);
    }

    pub fn setWidth(self: *Sidebar, px: u16) void {
        c.gtk_widget_set_size_request(self.root, prefs.clampWidth(px), -1);
    }

    pub fn placeEdge(self: *Sidebar, over: *c.GtkWidget) void {
        c.gtk_overlay_add_overlay(@ptrCast(over), self.edge);
        const resize = c.gtk_gesture_drag_new().?;
        c.gtk_event_controller_set_propagation_phase(@ptrCast(resize), c.GTK_PHASE_CAPTURE);
        g.connect(resize, "drag-begin", &resizeBegin, self);
        g.connect(resize, "drag-update", &resizeUpdate, self);
        g.connect(resize, "drag-end", &resizeEnd, self);
        c.gtk_widget_add_controller(over, @ptrCast(resize));
    }

    fn resizeBegin(gesture: *c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        if (c.gtk_widget_pick(c.gtk_event_controller_get_widget(@ptrCast(gesture)), x, y, c.GTK_PICK_DEFAULT) != self.edge)
            return tab_area.refuse(gesture);
        _ = c.gtk_gesture_set_state(@ptrCast(gesture), c.GTK_EVENT_SEQUENCE_CLAIMED);
        self.grab_width = self.width();
    }

    fn resizeUpdate(_: *c.GtkGestureDrag, dx: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        self.setWidth(prefs.clampWidth(self.grab_width + @as(c_int, @intFromFloat(dx))));
    }

    fn resizeEnd(_: *c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        if (self.grab_width == 0) return;
        self.grab_width = 0;
        _ = self.emit(.{ .width = self.width() });
    }

    pub fn clearFilter(self: *Sidebar) void {
        c.gtk_editable_set_text(@ptrCast(self.filter), "");
    }

    fn filterChanged(_: *c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .filter = .changed });
    }

    fn filterPicked(_: *c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .filter = .picked });
    }

    fn filterStopped(_: *c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        self.clearFilter();
        _ = self.emit(.{ .filter = .stopped });
    }

    fn filterKey(_: *c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        if (keyval != c.GDK_KEY_Down) return 0;
        _ = self.emit(.{ .filter = .down });
        return 1;
    }

    /// Escape on a row gives the keyboard back to the pane; Enter, Space and
    /// the arrows are the list's own.
    fn rowKey(_: *c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        if (keyval != c.GDK_KEY_Escape) return 0;
        _ = self.emit(.{ .filter = .leave });
        return 1;
    }

    pub fn focusRow(self: *Sidebar, key: rows.Key) bool {
        const w = self.cells.get(key) orelse return false;
        return c.gtk_widget_grab_focus(w.row) != 0;
    }

    /// Whether any of `row` shows in the list's scrolled view: a row
    /// scrolled out of it is still mapped.
    pub fn inView(self: *Sidebar, row: *c.GtkWidget) bool {
        const view = c.gtk_widget_get_ancestor(self.list, c.gtk_scrolled_window_get_type()) orelse return false;
        var r: c.graphene_rect_t = undefined;
        if (c.gtk_widget_compute_bounds(row, view, &r) == 0) return false;
        return r.origin.y + r.size.height > 0 and r.origin.y < @as(f32, @floatFromInt(c.gtk_widget_get_height(view)));
    }

    /// The dot on the eye shows while `n` tabs need attention; the button's
    /// own state hides it while Activity shows.
    pub fn setBadge(self: *Sidebar, n: usize) void {
        g.setVisible(self.eye_dot, n > 0);
    }

    fn modeToggled(button: *c.GtkToggleButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .mode = c.gtk_toggle_button_get_active(button) != 0 });
    }

    pub fn deinit(self: *Sidebar) void {
        var it = self.cells.valueIterator();
        while (it.next()) |w| self.alloc.destroy(w.*);
        self.cells.deinit(self.alloc);
        g.unref(self.leads);
        g.unref(self.ends);
    }

    /// Shows `list`: one row per key, in the list's order, each slot written
    /// only where GTK holds another value. `lit` is the set of Go to Tab
    /// digits to show, read from the toolkit by the caller when it asks;
    /// `palette` colours the filter's match and the grey text.
    pub fn update(self: *Sidebar, list: rows.List, lit: rows.NumberSet, palette: *const theme.ChromePalette) void {
        g.setClass(self.list, "nom-rows-activity", list.columns.second);
        const motion_ms = listing.begin(self, list, self.title_row);
        var moved = false;
        for (list.rows, 0..) |*row, i| {
            const w = self.cells.get(row.key) orelse added: {
                moved = true;
                break :added self.add(row.key, i) catch continue;
            };
            w.seen = true;
            if (w.index != i) {
                w.index = i;
                moved = true;
            }
            draw(w, row, list.columns, lit, palette);
            if (listing.listed(w)) continue;
            moved = true;
            slide(w, true, motion_ms);
        }
        moved = listing.leave(self, motion_ms) or moved;
        if (moved) {
            self.seatLeaving(list.rows.len);
            c.gtk_list_box_invalidate_sort(@ptrCast(self.list));
        }
        listing.settle(self, list);
        self.runMarquees();
    }

    pub fn slide(w: *Cells, in: bool, motion_ms: c.guint) void {
        c.gtk_list_box_row_set_activatable(@ptrCast(w.row), @intFromBool(in));
        listing.slide(w, in, motion_ms);
    }

    fn seatLeaving(self: *Sidebar, end: usize) void {
        var next = end;
        var child = c.gtk_widget_get_last_child(self.list);
        while (child) |row| : (child = c.gtk_widget_get_prev_sibling(row)) {
            const w = cellsOf(@ptrCast(row));
            if (listing.listed(w)) {
                next = w.index;
                continue;
            }
            w.index = next;
        }
    }

    fn runMarquees(self: *Sidebar) void {
        self.marquee_layout_seen = false;
        if (self.marquee_tick != 0 or c.gtk_widget_get_mapped(self.list) == 0) return;
        self.marquee_tick = c.gtk_widget_add_tick_callback(self.list, &marqueeTick, self, null);
    }

    fn marqueesChanged(_: *c.GObject, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        self.runMarquees();
    }

    fn marqueeTick(_: [*c]c.GtkWidget, clock: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        const moving = self.stepMarquees(@divTrunc(c.gdk_frame_clock_get_frame_time(clock), std.time.us_per_ms));
        if (moving or !self.marquee_layout_seen) {
            self.marquee_layout_seen = true;
            return 1;
        }
        self.marquee_tick = 0;
        return 0;
    }

    pub fn stepMarquees(self: *Sidebar, now_ms: i64) bool {
        if (c.gtk_widget_get_mapped(self.list) == 0) return false;
        var any_moves = false;
        var it = self.cells.valueIterator();
        while (it.next()) |held| {
            const w = held.*;
            const lines = [_]?*Marquee{ if (w.line) |*line| &line.text else null, if (w.chip) |*chip| &chip.msg else null };
            for (lines) |line| if (line) |text| {
                if (self.canMove(text) and text.step(now_ms)) any_moves = true;
            };
            if (w.turns) |*turns| {
                if (self.canMove(&turns.message) and turns.step(now_ms)) any_moves = true;
            }
        }
        return any_moves;
    }

    fn canMove(self: *Sidebar, text: *const Marquee) bool {
        return text.mayScroll() and c.gtk_widget_get_mapped(text.view) != 0 and self.inView(text.view);
    }

    /// A row's grid: the lead in column 0 (the kinds with one), the title in
    /// column 1, the end stack in column 2, and an Activity item's lines 1
    /// and 2 under the title. A heading has no lead: its title starts in
    /// column 0, at the left edge, and a group's dot follows its word; the
    /// empty note's line 1 starts there too.
    fn add(self: *Sidebar, key: rows.Key, index: usize) !*Cells {
        const w = try self.alloc.create(Cells);
        errdefer self.alloc.destroy(w);
        try self.cells.put(self.alloc, key, w);
        const row = c.gtk_list_box_row_new().?;
        c.gtk_widget_set_focus_on_click(row, 0);
        c.gtk_widget_add_css_class(row, "nom-row");
        var class: [32]u8 = undefined;
        c.gtk_widget_add_css_class(row, (std.fmt.bufPrintSentinel(&class, "nom-row-{s}", .{@tagName(key.kind)}, 0) catch unreachable).ptr);
        const grid = c.gtk_grid_new().?;
        // The row's min-height leaves room the grid's lines don't fill: the
        // lines take the middle of it, not its top.
        c.gtk_widget_set_valign(grid, c.GTK_ALIGN_CENTER);
        const title = row_cells.cutLabel();
        const dot = row_cells.newDot();
        const end: row_cells.End = .init();
        const motion = c.gtk_event_controller_motion_new().?;
        const reveal = c.gtk_revealer_new().?;
        w.* = .{ .owner = self, .key = key, .index = index, .reveal = reveal, .row = row, .dot = dot, .title = title, .end = end, .motion = motion };
        g.connect(end.add, "clicked", &addPressed, w);
        g.connect(end.chevron, "clicked", &foldPressed, w);
        switch (key.kind) {
            .host, .tab, .item, .detached, .forward => {
                const lead: row_cells.Lead = .init(dot, key.kind == .host);
                c.gtk_widget_set_hexpand(title, 1);
                c.gtk_grid_attach(@ptrCast(grid), lead.cell, 0, 0, 1, if (key.kind == .item) 2 else 1);
                c.gtk_grid_attach(@ptrCast(grid), title, 1, 0, 1, 1);
                c.gtk_size_group_add_widget(self.leads, lead.cell);
                w.lead = lead;
                if (key.kind == .tab) {
                    w.turns = .init(self, title);
                    c.gtk_grid_attach(@ptrCast(grid), w.turns.?.message.view, 1, 0, 1, 1);
                }
                if (key.kind == .item) {
                    w.line = self.newLine(grid, 1);
                    const chip = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                    c.gtk_widget_add_css_class(chip, "nom-row-chip");
                    const kind = row_cells.cutLabel();
                    c.gtk_widget_add_css_class(kind, "nom-row-chip-kind");
                    c.gtk_box_append(@ptrCast(chip), kind);
                    const msg: Marquee = .init(self);
                    c.gtk_box_append(@ptrCast(chip), msg.view);
                    w.chip = .{ .box = chip, .kind = kind, .msg = msg };
                    c.gtk_grid_attach(@ptrCast(grid), chip, 1, 2, 2, 1);
                }
                if (key.kind == .host) {
                    const press = c.gtk_gesture_click_new().?;
                    c.gtk_gesture_single_set_button(@ptrCast(press), c.GDK_BUTTON_PRIMARY);
                    g.connect(press, "pressed", &leadPressed, w);
                    c.gtk_widget_add_controller(lead.cell, @ptrCast(press));
                    const pill = c.gtk_button_new_with_label("").?;
                    c.gtk_widget_add_css_class(pill, "nom-row-pill");
                    c.gtk_widget_set_focus_on_click(pill, 0);
                    c.gtk_widget_set_valign(pill, c.GTK_ALIGN_CENTER);
                    g.connect(pill, "clicked", &pillPressed, w);
                    c.gtk_grid_attach(@ptrCast(grid), pill, 3, 0, 1, 1);
                    w.pill = pill;
                }
            },
            .session, .group, .note, .host_group => {
                const head = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
                c.gtk_widget_add_css_class(head, "nom-row-head");
                c.gtk_widget_set_hexpand(head, 1);
                c.gtk_widget_set_valign(dot, c.GTK_ALIGN_CENTER);
                c.gtk_box_append(@ptrCast(head), title);
                c.gtk_box_append(@ptrCast(head), dot);
                c.gtk_grid_attach(@ptrCast(grid), head, 0, 0, 2, 1);
                if (key.kind == .note) w.line = self.newLine(grid, 0);
            },
        }
        c.gtk_grid_attach(@ptrCast(grid), end.stack, 2, 0, 1, 1);
        c.gtk_size_group_add_widget(self.ends, end.fold);
        const body = c.gtk_center_box_new().?;
        c.gtk_orientable_set_orientation(@ptrCast(body), c.GTK_ORIENTATION_VERTICAL);
        c.gtk_widget_add_css_class(body, "nom-row-body");
        c.gtk_center_box_set_center_widget(@ptrCast(body), grid);
        c.gtk_revealer_set_transition_type(@ptrCast(reveal), c.GTK_REVEALER_TRANSITION_TYPE_FADE_SLIDE_DOWN);
        c.gtk_revealer_set_child(@ptrCast(reveal), body);
        listing.listen(w);
        c.gtk_list_box_row_set_child(@ptrCast(row), reveal);
        c.g_object_set_data(@ptrCast(row), cells_data, w);
        c.gtk_list_box_append(@ptrCast(self.list), row);
        return w;
    }

    /// Takes a row away: out of both size groups first, then out of the list.
    pub fn drop(self: *Sidebar, w: *Cells) void {
        listing.forget(self, w);
        if (w.lead) |lead| c.gtk_size_group_remove_widget(self.leads, lead.cell);
        c.gtk_size_group_remove_widget(self.ends, w.end.fold);
        c.gtk_list_box_remove(@ptrCast(self.list), w.row);
        self.alloc.destroy(w);
    }

    fn order(a: *c.GtkListBoxRow, b: *c.GtkListBoxRow, _: ?*anyopaque) callconv(.c) c_int {
        const p = cellsOf(a);
        const q = cellsOf(b);
        return if (p.index < q.index) -1 else @intFromBool(p.index > q.index);
    }

    fn activated(_: *c.GtkListBox, row: *c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .activate = cellsOf(row).key });
    }

    fn leadPressed(press: *c.GtkGestureClick, _: c.gint, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const w: *Cells = @ptrCast(@alignCast(data));
        if (w.owner.emit(.{ .lead = .{ .key = w.key, .anchor = w.lead.?.cell } })) _ = c.gtk_gesture_set_state(@ptrCast(press), c.GTK_EVENT_SEQUENCE_CLAIMED);
    }

    /// The chevron and the ⊕ claim their press, as the x does: the row isn't activated.
    fn foldPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const w: *Cells = @ptrCast(@alignCast(data));
        _ = w.owner.emit(.{ .fold = w.key });
    }

    fn pillPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const w: *Cells = @ptrCast(@alignCast(data));
        _ = w.owner.emit(.{ .pill = w.key });
    }

    fn addPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const w: *Cells = @ptrCast(@alignCast(data));
        _ = w.owner.emit(.{ .add = w.key });
    }

    fn pressedAt(_: *c.GtkGestureClick, _: c.gint, _: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        self.pressed = if (self.rowAt(0, y)) |w| w.key else null;
    }

    fn repeatReleased(_: *c.GtkGestureClick, n_press: c.gint, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        if (n_press < 2) return;
        _ = self.emit(.{ .fold = self.pressed orelse return });
    }

    /// The row the press was on is picked up: its key is the drag's
    /// content, as bytes of its kind and id.
    fn dragPrepare(_: *c.GtkDragSource, _: f64, _: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        const w = self.cells.get(self.pressed orelse return null) orelse return null;
        if (!self.emit(.{ .drag = w.key })) return null;
        self.dragged = w.row;
        return row_cells.dragContent(w.key);
    }

    fn dragBegan(source: *c.GtkDragSource, _: *c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
        const self: *Sidebar = @ptrCast(@alignCast(data));
        const row = self.dragged orelse return;
        const picture = c.gtk_widget_paintable_new(row).?;
        defer g.unref(picture);
        c.gtk_drag_source_set_icon(source, @ptrCast(picture), 0, 0);
    }

    pub fn rowAt(self: *Sidebar, _: f64, y: f64) ?*Cells {
        return cellsOf(c.gtk_list_box_get_row_at_y(@ptrCast(self.list), @intFromFloat(y)) orelse return null);
    }

    fn newLine(self: *Sidebar, grid: *c.GtkWidget, column: c_int) Cells.Line {
        const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        const line: Cells.Line = .{ .box = box, .text = .init(self), .age = c.gtk_label_new("").? };
        for ([_]*c.GtkWidget{ line.text.view, line.age }) |part| {
            c.gtk_widget_add_css_class(part, "nom-row-second");
            c.gtk_box_append(@ptrCast(box), part);
        }
        c.gtk_widget_set_hexpand(line.text.view, 1);
        c.gtk_grid_attach(@ptrCast(grid), box, column, 1, 3 - column, 1);
        return line;
    }
};

fn draw(w: *Cells, row: *const rows.Row, columns: rows.Columns, lit: rows.NumberSet, palette: *const theme.ChromePalette) void {
    if (w.lead) |lead| lead.draw(row.lead);
    row_cells.drawDot(w.dot, row.dot);
    row_cells.drawTitle(w.title, row, palette);
    if (w.line) |*line| {
        g.setVisible(line.box, columns.second);
        line.text.set(row.second, row.scrolls_message and row.chip.msg.len == 0);
        g.setText(line.age, row.age);
    }
    if (w.chip) |*chip| {
        g.setVisible(chip.box, row.chip.msg.len > 0);
        g.setClass(chip.box, "nom-row-chip-box", row.chip.shape == .box);
        c.gtk_widget_set_halign(chip.box, if (row.chip.shape == .box) c.GTK_ALIGN_FILL else c.GTK_ALIGN_START);
        g.setVisible(chip.kind, row.chip.kind.len > 0);
        g.setText(chip.kind, row.chip.kind);
        chip.msg.set(row.chip.msg, row.scrolls_message);
    }
    if (w.turns) |*turns| turns.set(row.chip.msg);
    w.end.draw(row, lit, listing.pointed(w), c.gtk_revealer_get_transition_duration(@ptrCast(w.owner.title_row)));
    if (w.pill) |pill| {
        g.setVisible(pill, row.pill != .none);
        c.gtk_button_set_label(@ptrCast(pill), row.pill.label().ptr);
    }
    row_cells.drawState(w.row, row);
}
