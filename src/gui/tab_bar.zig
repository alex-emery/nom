//! The tab bar's GTK widgets, one bar across the window's top in place of the sidebar, drawn from `rows.bar`'s list: Back and Forward, the session button, the shown session's tabs, which narrow together and then scroll with the shown one in view, the empty room that moves the window, the eye with its dot, the command mark and the plus.
//! Building block: The tab bar's widgets.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const rows = @import("../desk/rows.zig");
const theme = @import("../desk/theme.zig");
const popover = @import("popover.zig");
const row_cells = @import("row_cells.zig");
const sidebar = @import("sidebar.zig");

pub const height = 44;
pub const narrowest_tab = 120;
pub const widest_tab = 240;
const close_from_end = 20;
const narrowest_tabs = 100;
const carry_edge = [2]f64{ 9, 7 };

const Tab = struct {
    owner: *TabBar,
    key: rows.Key,
    seen: bool = true,
    reveal: *c.GtkWidget,
    row: *c.GtkWidget,
    lead: row_cells.Lead,
    dot: *c.GtkWidget,
    title: *c.GtkWidget,
    end: row_cells.End,
    motion: *c.GtkEventController,
    grabbed: [2]f64 = .{ 0, 0 },
};

const listing = row_cells.Listing(TabBar, Tab);

pub const TabBar = struct {
    pub const across = true;
    pub const slide = listing.slide;

    alloc: std.mem.Allocator,
    root: *c.GtkWidget,
    navigation: sidebar.Navigation,
    session: *c.GtkWidget,
    lead: row_cells.Lead,
    dot: *c.GtkWidget,
    name: *c.GtkWidget,
    host_name: *c.GtkWidget,
    scroll: *c.GtkWidget,
    list: *c.GtkWidget,
    eye: *c.GtkWidget,
    eye_dot: *c.GtkWidget,
    calls: sidebar.Calls,
    cells: std.AutoHashMapUnmanaged(rows.Key, *Tab) = .empty,
    host_key: ?rows.Key = null,
    session_key: ?rows.Key = null,
    scope: ?u64 = null,
    revealed: ?rows.Key = null,
    scroll_to: ?rows.Key = null,
    rests_in: u8 = 0,
    shown_at: usize = 0,
    dragging: bool = false,

    pub fn init(self: *TabBar, alloc: std.mem.Allocator, calls: sidebar.Calls) void {
        const dot = row_cells.newDot();
        const eye: @import("pane_header.zig").DottedButton = .init("view-reveal-symbolic", "View Activity\u{2026}");
        self.* = .{
            .alloc = alloc,
            .root = c.gtk_revealer_new().?,
            .navigation = .init(&self.calls),
            .session = c.gtk_button_new().?,
            .lead = .init(dot, true),
            .dot = dot,
            .name = row_cells.cutLabel(),
            .host_name = row_cells.cutLabel(),
            .scroll = c.gtk_scrolled_window_new().?,
            .list = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?,
            .eye = eye.button,
            .eye_dot = eye.dot,
            .calls = calls,
        };
        c.gtk_revealer_set_transition_type(@ptrCast(self.root), c.GTK_REVEALER_TRANSITION_TYPE_SLIDE_DOWN);
        c.gtk_widget_set_valign(self.root, c.GTK_ALIGN_START);
        const bar = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2).?;
        for ([_][*:0]const u8{ "nom-sidebar", "nom-bar" }) |class| c.gtk_widget_add_css_class(bar, class);
        c.gtk_revealer_set_child(@ptrCast(self.root), bar);
        c.gtk_widget_add_css_class(self.eye, "image-button");
        g.connect(self.eye, "clicked", sidebar.pressing(.view_activity), &self.calls);
        const room = c.gtk_window_handle_new().?;
        c.gtk_widget_set_hexpand(room, 1);
        self.buildSession();
        self.buildTabs();
        for ([_]*c.GtkWidget{ self.navigation.slot, self.session, self.scroll, room, self.eye }) |part| c.gtk_box_append(@ptrCast(bar), part);
        sidebar.addTools(bar, &self.calls);
        var part = c.gtk_widget_get_first_child(bar);
        while (part) |held| : (part = c.gtk_widget_get_next_sibling(held)) if (held != room) c.gtk_widget_set_valign(held, c.GTK_ALIGN_CENTER);
    }

    fn buildSession(self: *TabBar) void {
        for ([_][*:0]const u8{ "flat", "nom-bar-session" }) |class| c.gtk_widget_add_css_class(self.session, class);
        c.gtk_widget_set_focus_on_click(self.session, 0);
        const names = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_valign(names, c.GTK_ALIGN_CENTER);
        c.gtk_widget_add_css_class(self.name, "nom-bar-name");
        c.gtk_widget_add_css_class(self.host_name, "nom-row-second");
        for ([_]*c.GtkWidget{ self.name, self.host_name }) |label| {
            c.gtk_label_set_width_chars(@ptrCast(label), 4);
            c.gtk_label_set_max_width_chars(@ptrCast(label), 22);
            c.gtk_box_append(@ptrCast(names), label);
        }
        const inside = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_box_append(@ptrCast(inside), self.lead.cell);
        c.gtk_box_append(@ptrCast(inside), names);
        c.gtk_button_set_child(@ptrCast(self.session), inside);
        g.connect(self.session, "clicked", sidebar.pressing(.session_switch), &self.calls);
        const lead_press = c.gtk_gesture_click_new().?;
        g.connect(lead_press, "pressed", &leadPressed, self);
        c.gtk_widget_add_controller(self.lead.cell, @ptrCast(lead_press));
        const secondary = c.gtk_gesture_click_new().?;
        c.gtk_gesture_single_set_button(@ptrCast(secondary), c.GDK_BUTTON_SECONDARY);
        g.connect(secondary, "pressed", &sessionMenu, self);
        c.gtk_widget_add_controller(self.session, @ptrCast(secondary));
    }

    fn buildTabs(self: *TabBar) void {
        c.gtk_widget_add_css_class(self.list, "nom-bar-tabs");
        c.gtk_scrolled_window_set_policy(@ptrCast(self.scroll), c.GTK_POLICY_EXTERNAL, c.GTK_POLICY_NEVER);
        c.gtk_scrolled_window_set_propagate_natural_width(@ptrCast(self.scroll), 1);
        c.gtk_scrolled_window_set_min_content_width(@ptrCast(self.scroll), narrowest_tabs);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroll), self.list);
        const wheel = c.gtk_event_controller_scroll_new(c.GTK_EVENT_CONTROLLER_SCROLL_VERTICAL).?;
        c.gtk_event_controller_set_propagation_phase(wheel, c.GTK_PHASE_CAPTURE);
        g.connect(wheel, "scroll", &wheeled, self);
        c.gtk_widget_add_controller(self.scroll, wheel);
        listing.takeDrops(self);
        g.connect(self.list, "map", g.bind(TabBar, TabBar.showShown), self);
        g.connect(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.scroll)), "notify::page-size", g.bind3(TabBar, TabBar.showShown), self);
    }

    fn showShown(self: *TabBar) void {
        self.scroll_to = self.revealed;
        listing.rest(self);
    }

    pub fn emit(self: *TabBar, event: sidebar.Event) bool {
        return self.calls.event(self.calls.ctx, event);
    }

    pub fn hold(self: *TabBar, held: bool) void {
        if (held) c.gtk_widget_set_state_flags(self.session, c.GTK_STATE_FLAG_CHECKED, 0) else c.gtk_widget_unset_state_flags(self.session, c.GTK_STATE_FLAG_CHECKED);
    }

    pub fn update(self: *TabBar, list: rows.List, lit: rows.NumberSet, palette: *const theme.ChromePalette) void {
        const motion_ms = listing.begin(self, list, self.root);
        var host: ?*const rows.Row = null;
        var session: ?*const rows.Row = null;
        var before: ?*c.GtkWidget = null;
        for (list.rows, 0..) |*row, at| switch (row.key.kind) {
            .host => host = row,
            .session => session = row,
            else => {
                const w = self.cells.get(row.key) orelse self.add(row.key) catch continue;
                w.seen = true;
                if (row.shown and at != self.shown_at) {
                    self.shown_at = at;
                    self.revealed = null;
                }
                g.seat(self.list, w.reveal, before);
                before = w.reveal;
                w.lead.draw(row.lead);
                row_cells.drawDot(w.dot, row.dot);
                row_cells.drawTitle(w.title, row, palette);
                row_cells.drawState(w.row, row);
                w.end.draw(row, lit, listing.pointed(w), motion_ms);
                if (!listing.listed(w)) slide(w, true, motion_ms);
            },
        };
        if (host) |row| {
            self.lead.draw(row.lead);
            row_cells.drawDot(self.dot, row.dot);
            g.setText(self.host_name, row.title);
        }
        if (session orelse host) |row| g.setText(self.name, row.title);
        g.setVisible(self.host_name, session != null);
        self.host_key = if (host) |row| row.key else null;
        self.session_key = if (session) |row| row.key else null;
        _ = listing.leave(self, motion_ms);
        listing.settle(self, list);
    }

    fn add(self: *TabBar, key: rows.Key) !*Tab {
        const w = try self.alloc.create(Tab);
        errdefer self.alloc.destroy(w);
        try self.cells.put(self.alloc, key, w);
        const dot = row_cells.newDot();
        w.* = .{ .owner = self, .key = key, .reveal = c.gtk_revealer_new().?, .row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?, .lead = .init(dot, false), .dot = dot, .title = row_cells.cutLabel(), .end = .init(), .motion = c.gtk_event_controller_motion_new().? };
        for ([_]*c.GtkWidget{ w.end.add, w.end.chevron }) |unused| c.gtk_widget_set_visible(unused, 0);
        c.gtk_widget_add_css_class(w.row, "nom-bar-tab");
        const inside = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_set_hexpand(w.title, 1);
        for ([_]*c.GtkWidget{ w.lead.cell, w.title, w.end.stack }) |part| c.gtk_box_append(@ptrCast(inside), part);
        c.gtk_box_append(@ptrCast(w.row), inside);
        c.gtk_widget_set_hexpand(w.row, 0);
        c.gtk_widget_set_layout_manager(w.row, c.gtk_custom_layout_new(null, &measure, &allocate));
        c.gtk_revealer_set_transition_type(@ptrCast(w.reveal), c.GTK_REVEALER_TRANSITION_TYPE_SLIDE_RIGHT);
        c.gtk_revealer_set_child(@ptrCast(w.reveal), w.row);
        listing.listen(w);
        const click = c.gtk_gesture_click_new().?;
        g.connect(click, "released", &released, w);
        c.gtk_widget_add_controller(w.row, @ptrCast(click));
        const source = c.gtk_drag_source_new().?;
        c.gtk_drag_source_set_actions(source, c.GDK_ACTION_MOVE);
        g.connect(source, "prepare", &dragPrepare, w);
        g.connect(source, "drag-begin", &dragBegan, w);
        g.connect(source, "drag-end", &dragEnded, self);
        c.gtk_widget_add_controller(w.row, @ptrCast(source));
        c.gtk_box_append(@ptrCast(self.list), w.reveal);
        return w;
    }

    pub fn drop(self: *TabBar, w: *Tab) void {
        listing.forget(self, w);
        c.gtk_box_remove(@ptrCast(self.list), w.reveal);
        self.alloc.destroy(w);
    }

    pub fn anchor(self: *TabBar, key: rows.Key) ?popover.Anchor {
        if (c.gtk_widget_get_mapped(self.list) == 0) return null;
        if (key.kind == .session) return .{ .widget = self.session };
        const w = self.cells.get(key) orelse return null;
        const width: f64 = @floatFromInt(c.gtk_widget_get_width(w.row));
        const at = g.pointIn(w.row, .{ width / 2, 0 }, self.scroll) orelse return null;
        if (at[0] < 0 or at[0] > @as(f64, @floatFromInt(c.gtk_widget_get_width(self.scroll)))) return null;
        return .{ .widget = w.row, .point = .{ width - close_from_end, @floatFromInt(c.gtk_widget_get_height(w.row)) } };
    }

    pub fn rowAt(self: *TabBar, x: f64, y: f64) ?*Tab {
        var it = self.cells.valueIterator();
        while (it.next()) |w| {
            const at = g.pointIn(self.list, .{ x, y }, w.*.reveal) orelse continue;
            if (listing.listed(w.*) and at[0] >= 0 and at[0] < @as(f64, @floatFromInt(c.gtk_widget_get_width(w.*.reveal)))) return w.*;
        }
        return null;
    }

    fn measure(row: [*c]c.GtkWidget, orientation: c.GtkOrientation, for_size: c_int, least: [*c]c_int, natural: [*c]c_int, _: [*c]c_int, _: [*c]c_int) callconv(.c) void {
        if (orientation == c.GTK_ORIENTATION_VERTICAL) return c.gtk_widget_measure(c.gtk_widget_get_first_child(row), orientation, for_size, least, natural, null, null);
        least.* = narrowest_tab;
        natural.* = widest_tab;
    }

    fn allocate(row: [*c]c.GtkWidget, width: c_int, tall: c_int, baseline: c_int) callconv(.c) void {
        c.gtk_widget_allocate(c.gtk_widget_get_first_child(row), width, tall, baseline, null);
    }

    fn wheeled(controller: *c.GtkEventControllerScroll, _: f64, dy: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *TabBar = @ptrCast(@alignCast(data));
        const at = c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.scroll));
        const step: f64 = if (c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_SURFACE) 1 else narrowest_tab;
        c.gtk_adjustment_set_value(at, c.gtk_adjustment_get_value(at) + dy * step);
        return 1;
    }

    fn leadPressed(press: *c.GtkGestureClick, _: c.gint, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabBar = @ptrCast(@alignCast(data));
        if (self.emit(.{ .lead = .{ .key = self.host_key orelse return, .anchor = self.lead.cell } })) _ = c.gtk_gesture_set_state(@ptrCast(press), c.GTK_EVENT_SEQUENCE_CLAIMED);
    }

    fn sessionMenu(press: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabBar = @ptrCast(@alignCast(data));
        _ = self.emit(.{ .menu = .{ .key = self.session_key orelse return, .at = .pressed(press, x, y) } });
    }

    fn released(_: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const w: *Tab = @ptrCast(@alignCast(data));
        if (c.gtk_widget_contains(w.row, x, y) != 0) _ = w.owner.emit(.{ .activate = w.key });
    }

    fn dragPrepare(_: *c.GtkDragSource, x: f64, y: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
        const w: *Tab = @ptrCast(@alignCast(data));
        w.grabbed = .{ x, y };
        return if (w.owner.emit(.{ .drag = w.key })) row_cells.dragContent(w.key) else null;
    }

    fn dragBegan(_: *c.GtkDragSource, drag: *c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
        const w: *Tab = @ptrCast(@alignCast(data));
        w.owner.dragging = true;
        const drawn = c.gtk_widget_paintable_new(w.row).?;
        defer g.unref(drawn);
        const carried = c.gtk_picture_new_for_paintable(drawn).?;
        for ([_][*:0]const u8{ "nom-carry", "nom-bar-carry" }) |class| c.gtk_widget_add_css_class(carried, class);
        c.gtk_drag_icon_set_child(@ptrCast(c.gtk_drag_icon_get_for_drag(drag)), carried);
        c.gdk_drag_set_hotspot(drag, @intFromFloat(w.grabbed[0] + carry_edge[0]), @intFromFloat(w.grabbed[1] + carry_edge[1]));
    }

    fn dragEnded(_: *c.GtkDragSource, _: *c.GdkDrag, _: c.gboolean, data: ?*anyopaque) callconv(.c) void {
        const self: *TabBar = @ptrCast(@alignCast(data));
        self.dragging = false;
        _ = self.emit(.let_go);
    }
};
