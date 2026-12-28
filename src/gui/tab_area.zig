//! The tab area: a tab's panes, their headers and split handles, placed from desk's layout, sliding to their new places when it changes and following a divider's drag; Toggle Sidebar on the pane that carries it; a float's drag; a pane carried over the others by its handle or with Alt, its label and the zone it would land in; the minimized floats' chips; a divider's grip, which the sidebar's edge shares.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const api = @import("../rex/api.zig");
const layout = @import("../desk/layout.zig");
const store = @import("../desk/store.zig");
const title = @import("../desk/title.zig");
const float = @import("../desk/float.zig");
const actions = @import("../desk/actions.zig");
const config = @import("../desk/config.zig");
const pane_header = @import("pane_header.zig");
const lift = @import("lift.zig");
const Header = pane_header.Header;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;
const modsOf = @import("terminal_widget.zig").modsOf;
const Pill = @import("pill.zig").Pill;
const FindBar = @import("find_bar.zig").FindBar;
const Crossing = @import("cursor_trail.zig").Crossing;
const claim = @import("../desk/claim.zig");
const pane_paint = @import("../desk/pane_paint.zig");
const pointer = @import("../desk/pointer.zig");

/// The pixels between two panes, where the handles sit, in Comfortable;
/// Compact has none.
pub const comfortable_gap = 10;
const divider_grab = 6;
const spring_damping = 0.8;
const spring_rest = 0.001;

pub fn grip(vertical: bool) *c.GtkWidget {
    const w = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_set_cursor_from_name(w, if (vertical) "row-resize" else "col-resize");
    const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_add_css_class(line, "nom-handle-line");
    c.gtk_widget_set_can_target(line, 0);
    c.gtk_widget_set_hexpand(line, 1);
    c.gtk_widget_set_vexpand(line, 1);
    c.gtk_widget_set_halign(line, if (vertical) c.GTK_ALIGN_FILL else c.GTK_ALIGN_START);
    c.gtk_widget_set_valign(line, if (vertical) c.GTK_ALIGN_START else c.GTK_ALIGN_FILL);
    if (vertical) c.gtk_widget_set_margin_top(line, divider_grab / 2) else c.gtk_widget_set_margin_start(line, divider_grab / 2);
    c.gtk_widget_set_size_request(line, if (vertical) -1 else 1, if (vertical) 1 else -1);
    c.gtk_box_append(@ptrCast(w), line);
    return w;
}

pub const Calls = struct {
    ctx: *anyopaque,
    focus: *const fn (*anyopaque, api.BlockId) void,
    resize: *const fn (*anyopaque, layout.Ask, layout.Divider, f64) void,
    letGo: *const fn (*anyopaque) void,
    terminal: *const fn (*anyopaque, api.BlockId) ?*TerminalWidget,
    /// The person allowed (true) or denied a program's clipboard read.
    clip: *const fn (*anyopaque, api.BlockId, bool) void,
    /// A float dragged by its header or an edge, to these bounds.
    move: *const fn (*anyopaque, api.LayerId, float.Bounds) void,
    /// The pointer moved onto a pane with Focus Follows Mouse on: focus it,
    /// which takes nothing.
    hover: *const fn (*anyopaque, api.BlockId) void,
    /// The minimized floats' chips dragged to a corner of the tab.
    corner: *const fn (*anyopaque, config.Corner) void,
    drop: *const fn (*anyopaque, api.BlockId, api.BlockId, layout.Drop) void,
    keyboardHeld: *const fn (*anyopaque) bool,
    header: pane_header.Calls,
};

pub const Frame = struct {
    area: *TabArea,
    block: api.BlockId,
    root: *c.GtkWidget,
    body: *c.GtkWidget,
    col: *c.GtkWidget,
    header: Header = undefined,
    /// The header's revealer, in the column or over it (seat).
    reveal: *c.GtkWidget,
    /// The pointer is at the pane's top, and Reveal Pane Header holds the
    /// header out until the focus moves.
    peek: bool = false,
    revealed: bool = false,
    term: ?*TerminalWidget = null,
    ask: ?*c.GtkWidget = null,
    /// A terminal's GL area sits in this overlay from the pane's making, so
    /// the badge and the stats label come and go without moving the area.
    wrap: ?*c.GtkWidget = null,
    /// The terminal's top right corner: the clipboard ask, Find's bar and
    /// the Exited badge, newest first, above the stats.
    corner: ?*c.GtkWidget = null,
    exited: ?*c.GtkWidget = null,
    exit_code: ?i32 = null,
    stats: ?*c.GtkWidget = null,
    /// The pill over the terminal's bottom edge.
    pill: Pill = .{},
    keyed: bool = false,
    /// Copy mode's pill at the bottom right, and the words it shows.
    copy_pill: Pill = .{},
    copy_words: [32]u8 = undefined,
    copy_words_len: u8 = 0,
    find: FindBar = .{},
    /// "Sized by another client", and the margin it sits in.
    sized: ?*c.GtkWidget = null,
    sized_side: ?claim.Side = null,
    rect: layout.Rect = layout.whole,
    /// The block's layer and its bounds, which a float's drag moves.
    layer: ?api.LayerId = null,
    bounds: float.Bounds = layout.whole,
    floating: bool = false,
    focused: bool = false,
    seen: bool = true,
    travel: Travel = .{},

    /// The pointer moves over the pane: it reveals a header over the pane's
    /// top, and with Focus Follows Mouse focuses the pane, though motion
    /// takes nothing.
    fn moved(ctl: *c.GtkEventControllerMotion, _: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Frame = @ptrCast(@alignCast(data));
        const area = self.area;
        // The header's height, its title and its rule: the pane's top that reveals it.
        var height: c_int = 0;
        c.gtk_widget_measure(self.header.root, c.GTK_ORIENTATION_VERTICAL, -1, null, &height, null, null);
        const peek = y < @as(f64, @floatFromInt(height));
        if (peek != self.peek) {
            self.peek = peek;
            area.settleHeader(self);
        }
        const state = c.gtk_event_controller_get_current_event_state(@ptrCast(ctl));
        const held = state & (c.GDK_BUTTON1_MASK | c.GDK_BUTTON2_MASK | c.GDK_BUTTON3_MASK) != 0;
        if (pointer.followsFocus(area.cfg.panes.focus_follows_mouse, area.pointer_moved, held, area.moving != null or area.dragging != null, self.focused)) area.calls.hover(area.calls.ctx, self.block);
    }

    /// Where the header sits now, as GTK holds its revealer.
    pub fn seat(self: *const Frame) pane_paint.Seat {
        return if (c.gtk_widget_get_parent(self.reveal) == self.col) .above else .over;
    }

    fn left(_: *c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
        const self: *Frame = @ptrCast(@alignCast(data));
        if (!self.peek) return;
        self.peek = false;
        self.area.settleHeader(self);
    }

    fn allowed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Frame = @ptrCast(@alignCast(data));
        self.area.calls.clip(self.area.calls.ctx, self.block, true);
    }

    fn denied(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Frame = @ptrCast(@alignCast(data));
        self.area.calls.clip(self.area.calls.ctx, self.block, false);
    }

    /// Shows the text in the stats label in the terminal's top right
    /// corner, making the label on first use; null removes it.
    pub fn setStats(self: *Frame, text: ?[:0]const u8) void {
        const corner = self.corner orelse return;
        const shown = text orelse {
            if (self.stats) |label| c.gtk_box_remove(@ptrCast(corner), label);
            self.stats = null;
            return;
        };
        const label = self.stats orelse made: {
            const l = c.gtk_label_new(null).?;
            c.gtk_widget_add_css_class(l, "nom-pane-stats");
            c.gtk_widget_set_halign(l, c.GTK_ALIGN_END);
            c.gtk_widget_set_can_target(l, 0);
            c.gtk_label_set_xalign(@ptrCast(l), 0);
            // Wrapped, so a pane narrower than its lines keeps them inside it.
            c.gtk_label_set_wrap(@ptrCast(l), 1);
            c.gtk_label_set_wrap_mode(@ptrCast(l), c.PANGO_WRAP_WORD_CHAR);
            c.gtk_box_append(@ptrCast(corner), l);
            self.stats = l;
            break :made l;
        };
        c.gtk_label_set_text(@ptrCast(label), shown.ptr);
    }

    /// "Sized by another client" while the pane draws another owner's size.
    /// It takes no press: a press passes to the pane, which takes the block
    /// for this window, and the size follows.
    pub fn setSized(self: *Frame, side: ?claim.Side) void {
        const wrap = self.wrap orelse return;
        if (side == self.sized_side) return;
        self.sized_side = side;
        const box = self.sized orelse made: {
            const b = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 2).?;
            for ([_][*:0]const u8{ "nom-pill", "nom-pill-panel" }) |class| c.gtk_widget_add_css_class(b, class);
            c.gtk_widget_set_can_target(b, 0);
            for ([_][2][*:0]const u8{ .{ "Sized by another client", "nom-pill-name" }, .{ "Click to resize it to fit this window.", "nom-pill-plain" } }) |line| {
                const l = c.gtk_label_new(line[0]).?;
                c.gtk_widget_add_css_class(l, line[1]);
                c.gtk_box_append(@ptrCast(b), l);
            }
            c.gtk_overlay_add_overlay(@ptrCast(wrap), b);
            self.sized = b;
            break :made b;
        };
        c.gtk_widget_set_visible(box, @intFromBool(side != null));
        const right = side == .right;
        c.gtk_widget_set_halign(box, if (right) c.GTK_ALIGN_END else c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(box, if (right) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_END);
    }

    /// The "Exited" badge while the block stays after its program exits,
    /// its tooltip the exit code; null removes it.
    pub fn setExited(self: *Frame, code: ?i32) void {
        const corner = self.corner orelse return;
        if (std.meta.eql(code, self.exit_code)) return;
        self.exit_code = code;
        const held = code orelse {
            if (self.exited) |badge| c.gtk_box_remove(@ptrCast(corner), badge);
            self.exited = null;
            return;
        };
        const badge = self.exited orelse made: {
            const b = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 4).?;
            c.gtk_widget_add_css_class(b, "nom-exited");
            c.gtk_widget_set_halign(b, c.GTK_ALIGN_END);
            c.gtk_box_append(@ptrCast(b), c.gtk_image_new_from_icon_name("object-select-symbolic").?);
            c.gtk_box_append(@ptrCast(b), c.gtk_label_new("Exited").?);
            c.gtk_box_prepend(@ptrCast(corner), b);
            self.exited = b;
            break :made b;
        };
        var buf: [48]u8 = undefined;
        const tip = std.fmt.bufPrintSentinel(&buf, "Exited with status {d}", .{held}, 0) catch return;
        c.gtk_widget_set_tooltip_text(badge, tip.ptr);
    }
};

/// A float under a drag: its layer, the block pressed, the edges grabbed
/// (none by the header), the bounds it started from and has now, and
/// whether the drag has taken the press.
const Moving = struct { layer: api.LayerId, block: api.BlockId, edge: float.Edge, from: float.Bounds, now: float.Bounds, claimed: bool = false };

const Carry = struct {
    block: api.BlockId,
    grip: *c.GtkWidget,
    cursor: ?*c.GdkCursor = null,
    from: [2]f64,
    at: [2]f64,
    claimed: bool = false,
    over: ?Over = null,
};

const Over = struct { anchor: api.BlockId, side: layout.Drop, zone: [4]i32 };

const Handle = struct {
    widget: *c.GtkWidget,
    divider: layout.Divider,
    held: ?layout.Held = null,
    travel: Travel = .{},
};

const Travel = struct {
    from: ?[4]i32 = null,
    was: ?struct { drawn: [4]i32, goal: [4]i32 } = null,

    fn leave(self: *Travel, goal: [4]i32) void {
        const was = self.was orelse return;
        self.from = if (std.meta.eql(was.drawn, goal)) null else was.drawn;
    }
};

const Rank = enum { still, travelling, leading };

pub const TabArea = struct {
    alloc: std.mem.Allocator,
    /// config.toml, read where it's used: the panes' settings.
    cfg: *const config.Config,
    calls: Calls,
    overlay: *c.GtkWidget,
    host: ?store.HostHandle = null,
    session: ?api.SessionId = null,
    window: ?api.WindowId = null,
    drags: layout.Drags = .{},
    frames: std.AutoArrayHashMapUnmanaged(api.BlockId, *Frame) = .empty,
    handles: std.ArrayList(*Handle) = .empty,
    focused: ?api.BlockId = null,
    crossing: Crossing,
    dragging: ?*Handle = null,
    origin: [2]f64 = .{ 0, 0 },
    moving: ?Moving = null,
    edge: float.Edge = .{},
    /// The minimized floats' chips, in the corner Minimized Floating Windows
    /// sets, over every pane.
    chips: *c.GtkWidget,
    slide: *c.AdwAnimation = undefined,
    top: ?api.BlockId = null,
    gone: *c.GtkWidget,
    zone: *c.GtkWidget,
    zone_from: [4]i32 = undefined,
    zone_slide: *c.AdwAnimation,
    label: lift.Label,
    carrying: ?Carry = null,
    pointer_at: ?[2]f64 = null,
    pointer_moved: bool = false,
    /// A press on the chips: where it began, whether it has moved far
    /// enough to be a drag, not a press on a chip, and the corner it has
    /// taken them to.
    chip_drag: ?struct { from: [2]f64, claimed: bool = false, corner: config.Corner } = null,
    /// Animation Style's duration as the revealers take it: the setting
    /// crossed with the toolkit's animations, which the window reads.
    animation_ms: u32 = 150,

    pub fn init(self: *TabArea, alloc: std.mem.Allocator, cfg: *const config.Config, calls: Calls) void {
        const overlay = c.gtk_overlay_new().?;
        const base = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_hexpand(base, 1);
        c.gtk_widget_set_vexpand(base, 1);
        c.gtk_overlay_set_child(@ptrCast(overlay), base);
        const gone = c.gtk_picture_new().?;
        c.gtk_widget_set_halign(gone, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(gone, c.GTK_ALIGN_START);
        c.gtk_widget_set_can_target(gone, 0);
        c.gtk_widget_set_visible(gone, 0);
        c.gtk_overlay_add_overlay(@ptrCast(overlay), gone);
        const chips = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        for ([_]*const fn (?*c.GtkWidget, c_int) callconv(.c) void{ c.gtk_widget_set_margin_start, c.gtk_widget_set_margin_end, c.gtk_widget_set_margin_top, c.gtk_widget_set_margin_bottom }) |set| set(chips, 12);
        c.gtk_overlay_add_overlay(@ptrCast(overlay), chips);
        const zone = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_add_css_class(zone, "nom-drop-zone");
        c.gtk_widget_set_can_target(zone, 0);
        c.gtk_widget_set_visible(zone, 0);
        c.gtk_overlay_add_overlay(@ptrCast(overlay), zone);
        const zone_slide = c.adw_timed_animation_new(overlay, 0, 1, 0, c.adw_callback_animation_target_new(&slid, self, null)).?;
        const label = lift.Label.create();
        c.gtk_widget_set_can_target(label.box, 0);
        c.gtk_widget_set_visible(label.box, 0);
        self.* = .{ .alloc = alloc, .cfg = cfg, .calls = calls, .overlay = overlay, .crossing = .{ .area = overlay }, .chips = chips, .gone = gone, .zone = zone, .zone_slide = @ptrCast(zone_slide), .label = label };
        self.slide = self.newSlide();
        g.connect(overlay, "get-child-position", &position, self);
        const drag = c.gtk_gesture_drag_new().?;
        g.connect(drag, "drag-begin", &dragBegin, self);
        g.connect(drag, "drag-update", &dragUpdate, self);
        g.connect(drag, "drag-end", &dragEnd, self);
        c.gtk_widget_add_controller(overlay, @ptrCast(drag));
        // A float's drag sees the press before its header and terminal do.
        const fdrag = c.gtk_gesture_drag_new().?;
        c.gtk_event_controller_set_propagation_phase(@ptrCast(fdrag), c.GTK_PHASE_CAPTURE);
        g.connect(fdrag, "drag-begin", &floatBegin, self);
        g.connect(fdrag, "drag-update", &floatUpdate, self);
        g.connect(fdrag, "drag-end", &floatEnd, self);
        c.gtk_widget_add_controller(overlay, @ptrCast(fdrag));
        // So does a chip drag: the chips go to the corner it is dropped in.
        const cdrag = c.gtk_gesture_drag_new().?;
        c.gtk_event_controller_set_propagation_phase(@ptrCast(cdrag), c.GTK_PHASE_CAPTURE);
        g.connect(cdrag, "drag-begin", &chipBegin, self);
        g.connect(cdrag, "drag-update", &chipUpdate, self);
        g.connect(cdrag, "drag-end", &chipEnd, self);
        c.gtk_widget_add_controller(overlay, @ptrCast(cdrag));
        const motion = c.gtk_event_controller_motion_new().?;
        g.connect(motion, "motion", &hovered, self);
        c.gtk_widget_add_controller(overlay, motion);
    }

    pub fn deinit(self: *TabArea) void {
        g.unref(self.slide);
        g.unref(self.zone_slide);
    }

    fn newSlide(self: *TabArea) *c.AdwAnimation {
        const target = c.adw_callback_animation_target_new(&slid, self, null);
        const slide: *c.AdwAnimation = @ptrCast(if (self.cfg.appearance.animation == .natural and self.animation_ms > 0)
            c.adw_spring_animation_new(self.overlay, 0, 1, c.adw_spring_params_new(spring_damping, 1, self.stiffness()), target).?
        else
            c.adw_timed_animation_new(self.overlay, 0, 1, self.animation_ms, target).?);
        g.connect(slide, "done", &arrived, self);
        return slide;
    }

    fn stiffness(self: *const TabArea) f64 {
        const seconds = @as(f64, @floatFromInt(self.animation_ms)) / std.time.ms_per_s;
        const decay = @log(1.0 / spring_rest) / (spring_damping * seconds);
        return decay * decay;
    }

    pub fn placeLabel(self: *TabArea, outer: *c.GtkWidget) void {
        c.gtk_overlay_add_overlay(@ptrCast(outer), self.label.box);
        g.connect(outer, "get-child-position", &labelPosition, self);
    }

    fn cornered(self: *TabArea, corner: config.Corner) void {
        const right = corner == .bottom_right or corner == .top_right;
        const bottom = corner == .bottom_right or corner == .bottom_left;
        c.gtk_widget_set_halign(self.chips, if (right) c.GTK_ALIGN_END else c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(self.chips, if (bottom) c.GTK_ALIGN_END else c.GTK_ALIGN_START);
        c.gtk_widget_queue_allocate(self.overlay);
    }

    /// A press on the chips: a click on a chip still shows its float, and
    /// one dragged past the threshold moves them, to the corner nearest the
    /// pointer, which the person's release writes to config.toml.
    fn chipBegin(gesture: *c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        self.chip_drag = null;
        var at: c.graphene_rect_t = undefined;
        const p = c.graphene_point_t{ .x = @floatCast(x), .y = @floatCast(y) };
        if (c.gtk_widget_get_mapped(self.chips) == 0 or c.gtk_widget_get_first_child(self.chips) == null or c.gtk_widget_compute_bounds(self.chips, self.overlay, &at) == 0 or !c.graphene_rect_contains_point(&at, &p)) return refuse(gesture);
        self.chip_drag = .{ .from = .{ x, y }, .corner = self.cfg.panes.minimized_corner };
    }

    fn chipUpdate(gesture: *c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const d = if (self.chip_drag) |*held| held else return;
        if (!self.claimPast(gesture, &d.claimed, dx, dy, null)) return;
        const wh = self.size();
        d.corner = float.cornerAt(wh[0], wh[1], d.from[0] + dx, d.from[1] + dy);
        self.cornered(d.corner);
    }

    fn chipEnd(_: *c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const d = self.chip_drag orelse return;
        self.chip_drag = null;
        if (d.claimed) self.calls.corner(self.calls.ctx, d.corner);
    }

    pub fn gap(self: *const TabArea) f64 {
        return if (self.cfg.panes.style == .compact) 0 else comfortable_gap;
    }

    pub fn gripWidth(self: *const TabArea) f64 {
        return @max(self.gap(), divider_grab);
    }

    fn shownRect(self: *const TabArea, f: *const Frame) layout.Rect {
        const p = layout.pullsOf(self.alloc, self.handles.items) catch return f.rect;
        defer self.alloc.free(p);
        return layout.pulled(f.rect, f.layer, p);
    }

    fn shownDivider(self: *const TabArea, d: layout.Divider) layout.Divider {
        const p = layout.pullsOf(self.alloc, self.handles.items) catch return d;
        defer self.alloc.free(p);
        return layout.pulledDivider(d, p);
    }

    pub fn notePointer(self: *TabArea, at: [2]f64) void {
        self.pointer_moved = !std.meta.eql(self.pointer_at, at);
        self.pointer_at = at;
    }

    pub fn sliding(self: *const TabArea) bool {
        return c.adw_animation_get_state(self.slide) == c.ADW_ANIMATION_PLAYING;
    }

    pub fn goal(self: *const TabArea, f: *const Frame) [4]i32 {
        const wh = self.size();
        return layout.pixels(self.shownRect(f), wh[0], wh[1], self.gap());
    }

    fn handleGoal(self: *const TabArea, h: *const Handle) [4]i32 {
        const wh = self.size();
        return layout.handle(self.shownDivider(h.divider), wh[0], wh[1], self.gripWidth());
    }

    fn drawnAt(self: *const TabArea, f: *const Frame) [4]i32 {
        const at = self.onItsWay(f.travel, self.goal(f));
        return if (f.floating) at else self.kept(at, self.gap());
    }

    fn handleDrawnAt(self: *const TabArea, h: *const Handle) [4]i32 {
        return self.kept(self.onItsWay(h.travel, self.handleGoal(h)), 0);
    }

    fn onItsWay(self: *const TabArea, travel: Travel, to: [4]i32) [4]i32 {
        return layout.between(travel.from orelse return to, to, c.adw_animation_get_value(self.slide));
    }

    fn kept(self: *const TabArea, at: [4]i32, gap_px: f64) [4]i32 {
        const wh = self.size();
        return layout.inside(at, layout.pixels(layout.whole, wh[0], wh[1], gap_px));
    }

    pub fn carrier(self: *const TabArea) ?*Frame {
        for (self.frames.values()) |f| if (layout.carries(f.rect, f.floating)) return f;
        return null;
    }

    pub fn showToggle(self: *TabArea, on: bool, dot: bool) void {
        const held = self.carrier();
        for (self.frames.values()) |f| f.header.setToggle(on and f == held, dot);
    }

    pub fn resizeAnswered(self: *TabArea, ask: layout.Ask, revision: ?u64) void {
        for (self.handles.items) |h| if (h.held != null) {
            layout.Held.answered(&h.held, ask, revision);
            if (h.held == null) c.gtk_widget_queue_allocate(self.overlay);
        };
    }

    fn margins(self: *TabArea) void {
        const half: c_int = @intFromFloat(self.gap() / 2);
        for ([_]*const fn (?*c.GtkWidget, c_int) callconv(.c) void{ c.gtk_widget_set_margin_start, c.gtk_widget_set_margin_end, c.gtk_widget_set_margin_bottom }) |set| set(self.overlay, half);
    }

    /// The header takes the seat its setting gives, shows or hides there,
    /// and tells the terminal whether it has the pane's top.
    fn settleHeader(self: *TabArea, f: *Frame) void {
        const seat = pane_paint.headerSeat(self.cfg.panes.header, f.floating);
        if (seat != f.seat()) {
            const held = g.ref(f.reveal);
            defer g.unref(held);
            if (c.gtk_widget_get_parent(f.reveal) == f.col) c.gtk_box_remove(@ptrCast(f.col), f.reveal) else c.gtk_overlay_remove_overlay(@ptrCast(f.body), f.reveal);
            if (seat == .above) {
                c.gtk_box_prepend(@ptrCast(f.col), f.reveal);
            } else {
                c.gtk_widget_set_valign(f.reveal, c.GTK_ALIGN_START);
                c.gtk_overlay_add_overlay(@ptrCast(f.body), f.reveal);
            }
        }
        c.gtk_revealer_set_transition_duration(@ptrCast(f.reveal), self.animation_ms);
        c.gtk_revealer_set_reveal_child(@ptrCast(f.reveal), @intFromBool(pane_paint.headerShows(self.cfg.panes.header, f.floating, f.peek, f.revealed)));
        g.setClass(f.header.root, "nom-header-over", seat == .over);
        if (f.term) |t| t.setHeader(seat == .above);
    }

    /// Reveal Pane Header: the pane's header stays out until the focus moves.
    pub fn revealHeader(self: *TabArea, block: api.BlockId) void {
        const f = self.frames.get(block) orelse return;
        f.revealed = true;
        self.settleHeader(f);
    }

    pub fn update(self: *TabArea, host: *store.Host, p: layout.Plan, focused: ?api.BlockId, prefer_generated: bool, session: api.SessionId, window: api.WindowId, revision: u64) void {
        if (!self.showsOnly(host.handle, session)) self.clear();
        const same_tab = if (self.window) |shown| shown.eql(window) else false;
        self.host = host.handle;
        self.session = session;
        self.window = window;
        self.notePlaces();
        for (self.frames.values()) |f| f.seen = false;
        for (p.panes) |placed| self.place(host, placed, prefer_generated);
        self.setHandles(p.dividers, revision);
        if (!same_tab) self.settle() else if (self.displaced()) {
            if (self.animation_ms > 0 and self.dragging == null and self.moving == null) self.setOff() else self.settle();
        }
        self.dropUnseen();
        self.focus(focused);
        self.restack(p);
        c.gtk_widget_queue_allocate(self.overlay);
    }

    fn notePlaces(self: *TabArea) void {
        for (self.frames.values()) |f| f.travel.was = .{ .drawn = self.drawnAt(f), .goal = self.goal(f) };
        for (self.handles.items) |h| h.travel.was = .{ .drawn = self.handleDrawnAt(h), .goal = self.handleGoal(h) };
    }

    fn displaced(self: *const TabArea) bool {
        for (self.frames.values()) |f| if (f.seen) if (f.travel.was) |was| {
            if (layout.displaced(was.goal, self.goal(f))) return true;
        };
        return false;
    }

    fn setOff(self: *TabArea) void {
        for (self.frames.values()) |f| f.travel.leave(self.goal(f));
        for (self.handles.items) |h| h.travel.leave(self.handleGoal(h));
        self.keepPicture();
        c.adw_animation_reset(self.slide);
        c.adw_animation_play(self.slide);
    }

    fn keepPicture(self: *TabArea) void {
        for (self.frames.values()) |f| {
            if (!f.seen and !f.floating) break;
        } else return;
        const wh = self.size();
        const area = c.graphene_size_t{ .width = @floatCast(wh[0]), .height = @floatCast(wh[1]) };
        const snapshot = c.gtk_snapshot_new().?;
        const slide_drawn = c.adw_animation_get_value(self.slide) > 0;
        if (slide_drawn) if (c.gtk_picture_get_paintable(@ptrCast(self.gone))) |before| c.gdk_paintable_snapshot(before, @ptrCast(snapshot), wh[0], wh[1]);
        for (self.frames.values()) |f| {
            if (f.seen or f.floating) continue;
            var at: c.GdkRectangle = undefined;
            _ = allot(&at, f.travel.was.?.drawn);
            c.gtk_widget_size_allocate(f.root, &at, -1);
            c.gtk_widget_snapshot_child(self.overlay, f.root, snapshot);
        }
        const picture = c.gtk_snapshot_free_to_paintable(snapshot, &area) orelse return;
        defer g.unref(picture);
        c.gtk_picture_set_paintable(@ptrCast(self.gone), picture);
        c.gtk_widget_set_visible(self.gone, 1);
    }

    fn settle(self: *TabArea) void {
        if (self.sliding()) c.adw_animation_skip(self.slide);
        self.top = null;
    }

    fn arrived(_: *c.AdwAnimation, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        for (self.frames.values()) |f| f.travel.from = null;
        for (self.handles.items) |h| h.travel.from = null;
        self.top = null;
        c.gtk_picture_set_paintable(@ptrCast(self.gone), null);
        c.gtk_widget_set_visible(self.gone, 0);
        self.stackTiled();
        c.gtk_widget_queue_allocate(self.overlay);
    }

    fn slid(_: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        c.gtk_widget_queue_allocate(self.overlay);
    }

    pub fn clear(self: *TabArea) void {
        self.settle();
        self.window = null;
        for (self.frames.values()) |f| f.seen = false;
        self.dropUnseen();
        self.setHandles(&.{}, 0);
        self.focused = null;
        self.host = null;
        self.session = null;
    }

    pub fn showsOnly(self: *const TabArea, host: store.HostHandle, session: api.SessionId) bool {
        for (self.frames.values()) |f| if (f.term) |t| {
            if (self.host != host or !t.pane.session.eql(session)) return false;
        };
        return true;
    }

    pub fn terms(self: *const TabArea) []const *Frame {
        return self.frames.values();
    }

    fn place(self: *TabArea, host: *store.Host, placed: layout.Placed, prefer_generated: bool) void {
        const id = placed.block.block_id orelse return;
        const f = self.frames.get(id) orelse self.newFrame(id, placed.block) orelse return;
        f.seen = true;
        // rex laid the tab out again with this pane somewhere else: a split,
        // a close, a zoom, a float moved or a divider dragged, by any client.
        const moved = !std.meta.eql(f.rect, placed.rect) or !std.meta.eql(f.bounds, placed.layer.bounds) or f.floating != placed.floating;
        if (moved) {
            _ = self.cancelCarry();
            if (f.term) |t| t.resizeFor(.layout);
            c.gtk_widget_queue_allocate(f.root);
        }
        f.rect = placed.rect;
        if (f.term) |t| t.movable = layout.movable(f.rect);
        f.layer = placed.layer.layer_id;
        f.bounds = placed.layer.bounds;
        self.carry(f);
        if (f.floating != placed.floating) {
            f.floating = placed.floating;
            g.setClass(f.root, "nom-floating", placed.floating);
        }
        self.settleHeader(f);
        var buf: title.Buf = undefined;
        const facts = host.factsOf(id);
        f.header.set(title.pane(placed.block, facts, prefer_generated, &buf), title.paneIcon(facts));
        var buttons: [actions.max_buttons]actions.Button = undefined;
        f.header.setButtons(actions.paneButtons(&buttons, .{ .floating = placed.floating, .zoomed = placed.zoomed }));
        f.header.setMovable(!placed.floating);
    }

    fn carryBegin(gesture: *c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const f: *Frame = @ptrCast(@alignCast(data));
        const self = f.area;
        const pressed = c.gtk_widget_pick(f.root, x, y, c.GTK_PICK_DEFAULT) orelse return refuse(gesture);
        if (!layout.movable(f.rect) or (pressed != f.header.handle and !carryChord(gesture))) return refuse(gesture);
        const at = g.pointIn(f.root, .{ x, y }, self.overlay) orelse return refuse(gesture);
        self.carrying = .{ .block = f.block, .grip = g.ref(pressed), .from = at, .at = at };
    }

    fn carryUpdate(gesture: *c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const f: *Frame = @ptrCast(@alignCast(data));
        const self = f.area;
        const held = if (self.carrying) |*held| held else return;
        const picked_up = held.claimed;
        var pressed: [2]f64 = undefined;
        _ = c.gtk_gesture_drag_get_start_point(gesture, &pressed[0], &pressed[1]);
        held.at = g.pointIn(f.root, .{ pressed[0] + dx, pressed[1] + dy }, self.overlay) orelse return;
        if (!self.claimPast(gesture, &held.claimed, held.at[0] - held.from[0], held.at[1] - held.from[1], null)) return;
        if (!picked_up) self.pickUp(f, held);
        self.aim(held);
        c.gtk_widget_queue_allocate(c.gtk_widget_get_parent(self.label.box));
    }

    fn pickUp(self: *TabArea, f: *Frame, held: *Carry) void {
        if (c.gtk_widget_get_cursor(held.grip)) |cursor| held.cursor = g.ref(cursor);
        c.gtk_widget_set_cursor_from_name(held.grip, "grabbing");
        const icon = c.gtk_image_get_icon_name(@ptrCast(f.header.icon));
        g.setIcon(self.label.icon, if (icon != null) std.mem.span(icon) else "");
        g.setText(self.label.text, std.mem.span(c.gtk_label_get_text(@ptrCast(f.header.label))));
        c.gtk_widget_set_visible(self.label.box, 1);
    }

    fn aim(self: *TabArea, held: *Carry) void {
        const drawn = self.zoneDrawn();
        const was = held.over;
        held.over = self.under(held.*);
        g.setVisible(self.zone, held.over != null);
        const over = held.over orelse return;
        if (was) |o| if (std.meta.eql(o.zone, over.zone)) return;
        self.zone_from = drawn orelse over.zone;
        c.adw_animation_reset(self.zone_slide);
        c.adw_animation_play(self.zone_slide);
    }

    fn under(self: *TabArea, held: Carry) ?Over {
        const wh = self.size();
        for (self.frames.values()) |t| {
            if (t.floating or t.block.eql(held.block)) continue;
            const pane = layout.pixels(t.rect, wh[0], wh[1], self.gap());
            if (!holds(pane, held.at[0], held.at[1])) continue;
            const was = if (held.over) |o| (if (o.anchor.eql(t.block)) o.side else null) else null;
            const side = layout.dropAt(t.rect, held.at[0] / wh[0], held.at[1] / wh[1], was);
            return .{ .anchor = t.block, .side = side, .zone = layout.dropZone(pane, side) };
        }
        return null;
    }

    pub fn zoneDrawn(self: *TabArea) ?[4]i32 {
        const over = (self.carrying orelse return null).over orelse return null;
        return layout.between(self.zone_from, over.zone, c.adw_animation_get_value(self.zone_slide));
    }

    fn carryEnd(_: *c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const f: *Frame = @ptrCast(@alignCast(data));
        const self = f.area;
        const held = self.letGo() orelse return;
        if (held.over) |over| self.calls.drop(self.calls.ctx, held.block, over.anchor, over.side);
    }

    fn carryCancelled(_: *c.GtkGesture, _: ?*c.GdkEventSequence, data: ?*anyopaque) callconv(.c) void {
        const f: *Frame = @ptrCast(@alignCast(data));
        _ = f.area.cancelCarry();
    }

    pub fn cancelCarry(self: *TabArea) bool {
        const held = self.letGo() orelse return false;
        return held.claimed;
    }

    fn letGo(self: *TabArea) ?Carry {
        const held = self.carrying orelse return null;
        self.carrying = null;
        defer g.unref(held.grip);
        if (!held.claimed) return held;
        c.gtk_widget_set_cursor(held.grip, held.cursor);
        if (held.cursor) |cursor| g.unref(cursor);
        c.gtk_widget_set_visible(self.label.box, 0);
        c.gtk_widget_set_visible(self.zone, 0);
        c.adw_animation_skip(self.zone_slide);
        return held;
    }

    fn newFrame(self: *TabArea, id: api.BlockId, b: *const api.Block) ?*Frame {
        const f = self.alloc.create(Frame) catch return null;
        const root = c.gtk_overlay_new().?;
        c.gtk_widget_add_css_class(root, "nom-pane");
        c.gtk_widget_set_overflow(root, c.GTK_OVERFLOW_HIDDEN);
        const body = c.gtk_overlay_new().?;
        c.gtk_overlay_add_overlay(@ptrCast(root), body);
        g.connect(root, "get-child-position", &bodyPosition, f);
        const col = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_overlay_set_child(@ptrCast(body), col);
        const reveal = c.gtk_revealer_new().?;
        c.gtk_revealer_set_transition_type(@ptrCast(reveal), c.GTK_REVEALER_TRANSITION_TYPE_SLIDE_DOWN);
        f.* = .{ .area = self, .block = id, .root = root, .body = body, .col = col, .reveal = reveal };
        f.header.init(self.calls.header, id);
        c.gtk_revealer_set_child(@ptrCast(reveal), f.header.root);
        c.gtk_revealer_set_reveal_child(@ptrCast(reveal), 1);
        c.gtk_box_append(@ptrCast(col), reveal);
        const motion = c.gtk_event_controller_motion_new().?;
        g.connect(motion, "motion", &Frame.moved, f);
        g.connect(motion, "leave", &Frame.left, f);
        c.gtk_widget_add_controller(root, motion);
        const mover = c.gtk_gesture_drag_new().?;
        c.gtk_event_controller_set_propagation_phase(@ptrCast(mover), c.GTK_PHASE_CAPTURE);
        g.connect(mover, "drag-begin", &carryBegin, f);
        g.connect(mover, "drag-update", &carryUpdate, f);
        g.connect(mover, "drag-end", &carryEnd, f);
        g.connect(mover, "cancel", &carryCancelled, f);
        c.gtk_widget_add_controller(root, @ptrCast(mover));
        const press = c.gtk_gesture_click_new().?;
        g.connect(press, "pressed", &besideBody, f);
        c.gtk_widget_add_controller(root, @ptrCast(press));
        f.term = if (b.kind() == .terminal) self.calls.terminal(self.calls.ctx, id) else null;
        const content = if (f.term) |t| wrapped: {
            t.trail.crossing = &self.crossing;
            const wrap = c.gtk_overlay_new().?;
            c.gtk_widget_set_hexpand(wrap, 1);
            c.gtk_widget_set_vexpand(wrap, 1);
            c.gtk_overlay_set_child(@ptrCast(wrap), t.area);
            const corner = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 4).?;
            c.gtk_widget_set_halign(corner, c.GTK_ALIGN_END);
            c.gtk_widget_set_valign(corner, c.GTK_ALIGN_START);
            c.gtk_overlay_add_overlay(@ptrCast(wrap), corner);
            f.wrap = wrap;
            f.corner = corner;
            f.pill = .{ .overlay = wrap };
            f.copy_pill = .{ .overlay = wrap };
            f.find = .{ .corner = corner, .term = t };
            break :wrapped wrap;
        } else blk: {
            var buf: [160]u8 = undefined;
            const text = std.fmt.bufPrintSentinel(&buf, "{s}", .{if (b.flavor.len > 0) b.flavor else b.creator_name}, 0) catch "";
            const label = c.gtk_label_new(text.ptr).?;
            c.gtk_widget_add_css_class(label, "dim-label");
            c.gtk_widget_set_vexpand(label, 1);
            break :blk label;
        };
        c.gtk_widget_add_css_class(content, "nom-pane-body");
        c.gtk_box_append(@ptrCast(col), content);
        self.frames.put(self.alloc, id, f) catch {
            if (f.term) |t| t.destroy();
            self.alloc.destroy(f);
            return null;
        };
        c.gtk_overlay_add_overlay(@ptrCast(self.overlay), root);
        return f;
    }

    fn besideBody(_: *c.GtkGestureClick, _: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const f: *Frame = @ptrCast(@alignCast(data));
        const on_body = x < @as(f64, @floatFromInt(c.gtk_widget_get_width(f.body))) and y < @as(f64, @floatFromInt(c.gtk_widget_get_height(f.body)));
        if (!on_body) f.area.calls.focus(f.area.calls.ctx, f.block);
    }

    fn hasKeyboard(self: *TabArea, f: *const Frame) bool {
        const root = c.gtk_widget_get_root(self.overlay) orelse return false;
        return c.gtk_widget_is_ancestor(c.gtk_root_get_focus(root) orelse return false, f.root) != 0;
    }

    fn dropUnseen(self: *TabArea) void {
        var i: usize = self.frames.count();
        while (i > 0) {
            i -= 1;
            const f = self.frames.values()[i];
            if (f.seen) continue;
            if (std.meta.eql(self.focused, f.block) or self.hasKeyboard(f)) self.focused = null;
            if (f.term) |t| self.crossing.leave(&t.trail);
            c.gtk_overlay_remove_overlay(@ptrCast(self.overlay), f.root);
            f.header.deinit(c.gtk_widget_get_display(self.overlay).?);
            if (f.term) |t| t.destroy();
            self.alloc.destroy(f);
            self.frames.swapRemoveAt(i);
        }
    }

    fn setHandles(self: *TabArea, dividers: []const layout.Divider, revision: u64) void {
        var handles: std.ArrayList(*Handle) = .empty;
        handles.ensureTotalCapacity(self.alloc, dividers.len) catch return;
        for (dividers) |d| {
            const standing: ?*Handle = for (self.handles.items, 0..) |h, i| {
                if (h.divider.split == d.split and h.divider.vertical == d.vertical) break self.handles.orderedRemove(i);
            } else null;
            const h = standing orelse self.newHandle(d.vertical) orelse break;
            h.divider = d;
            if (self.session) |s| layout.Held.seen(&h.held, s, revision);
            handles.appendAssumeCapacity(h);
        }
        var gone = self.handles;
        defer gone.deinit(self.alloc);
        self.handles = handles;
        for (gone.items) |h| {
            if (h == self.dragging) self.dragging = null;
            c.gtk_overlay_remove_overlay(@ptrCast(self.overlay), h.widget);
            self.alloc.destroy(h);
        }
    }

    fn newHandle(self: *TabArea, vertical: bool) ?*Handle {
        const h = self.alloc.create(Handle) catch return null;
        h.* = .{ .widget = grip(vertical), .divider = undefined };
        c.gtk_overlay_add_overlay(@ptrCast(self.overlay), h.widget);
        return h;
    }

    fn restack(self: *TabArea, p: layout.Plan) void {
        self.stackTiled();
        for (p.panes) |placed| if (placed.floating) if (placed.block.block_id) |id| if (self.frames.get(id)) |f| {
            c.gtk_widget_insert_before(f.root, self.overlay, null);
        };
        for ([_]?*c.GtkWidget{ self.zone, self.chips, self.crossing.layer() }) |above| if (above) |w| c.gtk_widget_insert_before(w, self.overlay, null);
    }

    fn stackTiled(self: *TabArea) void {
        var below = self.gone;
        for (std.enums.values(Rank)) |rank| {
            for (self.frames.values()) |f| if (!f.floating and self.rankOf(f) == rank) {
                below = self.stackOver(f.root, below);
            };
            for (self.handles.items) |h| if (rank == @as(Rank, if (h.travel.from == null) .still else .leading)) {
                below = self.stackOver(h.widget, below);
            };
        }
    }

    fn rankOf(self: *const TabArea, f: *const Frame) Rank {
        if (f.travel.from == null) return .still;
        const leads = (self.top orelse self.focused) orelse return .travelling;
        return if (leads.eql(f.block)) .leading else .travelling;
    }

    fn stackOver(self: *TabArea, widget: *c.GtkWidget, below: *c.GtkWidget) *c.GtkWidget {
        c.gtk_widget_insert_after(widget, self.overlay, below);
        return widget;
    }

    fn focus(self: *TabArea, focused: ?api.BlockId) void {
        for (self.frames.values()) |f| {
            const is = focused != null and focused.?.eql(f.block);
            if (is != f.focused) {
                f.focused = is;
                f.header.focused = is;
                g.setClass(f.root, "nom-pane-focused", is);
            }
        }
        const changed = if (focused) |id| (self.focused == null or !self.focused.?.eql(id)) else self.focused != null;
        self.focused = focused;
        if (!changed) return;
        for (self.frames.values()) |f| if (f.revealed) {
            f.revealed = false;
            self.settleHeader(f);
        };
        self.grab();
    }

    /// Fade Inactive Panes, Highlight Active Pane Edges and Pane Style, which
    /// the style draws from these classes, and what the panes' other settings
    /// and the animation style change on screen.
    pub fn look(self: *TabArea, animation_ms: u32) void {
        const p = self.cfg.panes;
        g.setClass(self.overlay, "nom-fade-surface", p.fade == .surface or p.fade == .both);
        g.setClass(self.overlay, "nom-fade-content", p.fade == .content or p.fade == .both);
        g.setClass(self.overlay, "nom-fade-window", p.fade_inactive_window);
        g.setClass(self.overlay, "nom-highlight", p.highlight);
        self.margins();
        c.gtk_widget_queue_allocate(self.overlay);
        if (self.chip_drag == null) self.cornered(p.minimized_corner);
        if (animation_ms != self.animation_ms) {
            self.animation_ms = animation_ms;
            self.settle();
            g.unref(self.slide);
            self.slide = self.newSlide();
        }
        c.adw_timed_animation_set_duration(@ptrCast(self.zone_slide), animation_ms);
        for (self.frames.values()) |f| self.settleHeader(f);
    }

    pub fn askClipboard(self: *TabArea, block: api.BlockId, on: bool) void {
        const f = self.frames.get(block) orelse return;
        if (!on) {
            if (f.ask) |bar| c.gtk_box_remove(@ptrCast(f.corner.?), bar);
            f.ask = null;
            return;
        }
        if (f.ask != null) return;
        // In the terminal's top right corner, over it, so its grid stays as
        // it is.
        const corner = f.corner orelse return;
        const bar = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        c.gtk_widget_add_css_class(bar, "nom-ask");
        const label = c.gtk_label_new("A program in this pane wants to read the clipboard").?;
        c.gtk_widget_set_hexpand(label, 1);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        c.gtk_box_append(@ptrCast(bar), label);
        const deny = c.gtk_button_new_with_label("Deny").?;
        c.gtk_widget_set_focus_on_click(deny, 0);
        g.connect(deny, "clicked", &Frame.denied, f);
        c.gtk_box_append(@ptrCast(bar), deny);
        const allow = c.gtk_button_new_with_label("Allow").?;
        c.gtk_widget_set_focus_on_click(allow, 0);
        c.gtk_widget_add_css_class(allow, "suggested-action");
        g.connect(allow, "clicked", &Frame.allowed, f);
        c.gtk_box_append(@ptrCast(bar), allow);
        c.gtk_box_prepend(@ptrCast(corner), bar);
        f.ask = bar;
    }

    pub fn grab(self: *TabArea) void {
        const id = self.focused orelse return;
        if (self.calls.keyboardHeld(self.calls.ctx)) return;
        if (self.frames.get(id)) |f| if (f.term) |t| t.grabFocus();
    }

    pub fn size(self: *const TabArea) [2]f64 {
        return .{ @floatFromInt(c.gtk_widget_get_width(self.overlay)), @floatFromInt(c.gtk_widget_get_height(self.overlay)) };
    }

    fn position(_: *c.GtkOverlay, widget: *c.GtkWidget, out: *c.GdkRectangle, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *TabArea = @ptrCast(@alignCast(data));
        if (widget == self.zone) return allot(out, self.zoneDrawn() orelse return 0);
        return allot(out, for (self.frames.values()) |f| {
            if (f.root == widget) break self.drawnAt(f);
        } else for (self.handles.items) |h| {
            if (h.widget == widget) break self.handleDrawnAt(h);
        } else return 0);
    }

    fn bodyPosition(_: *c.GtkOverlay, _: *c.GtkWidget, out: *c.GdkRectangle, data: ?*anyopaque) callconv(.c) c.gboolean {
        const f: *Frame = @ptrCast(@alignCast(data));
        const goal_at = f.area.goal(f);
        var across: c_int = 0;
        var down: c_int = 0;
        c.gtk_widget_measure(f.root, c.GTK_ORIENTATION_HORIZONTAL, -1, &across, null, null, null);
        c.gtk_widget_measure(f.root, c.GTK_ORIENTATION_VERTICAL, -1, &down, null, null, null);
        return allot(out, .{ 0, 0, @max(goal_at[2] - across, 0), @max(goal_at[3] - down, 0) });
    }

    fn labelPosition(outer: *c.GtkWidget, widget: *c.GtkWidget, out: *c.GdkRectangle, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *TabArea = @ptrCast(@alignCast(data));
        if (widget != self.label.box) return 0;
        const pointed = g.pointIn(self.overlay, (self.carrying orelse return 0).at, outer) orelse return 0;
        var natural: c.GtkRequisition = undefined;
        c.gtk_widget_get_preferred_size(widget, null, &natural);
        return allot(out, layout.labelAt(.{ @intFromFloat(pointed[0]), @intFromFloat(pointed[1]) }, .{ natural.width, natural.height }, .{ c.gtk_widget_get_width(outer), c.gtk_widget_get_height(outer) }));
    }

    /// The float of the widget under x, y, whether that is on its header,
    /// and the edges of its bounds the point is on. A chip over it hides
    /// it, and a zoomed float covers the tab and isn't dragged.
    fn floatAt(self: *TabArea, x: f64, y: f64) ?struct { f: *Frame, header: bool, edge: float.Edge } {
        var header = false;
        var w = c.gtk_widget_pick(self.overlay, x, y, c.GTK_PICK_DEFAULT);
        while (w) |held| : (w = c.gtk_widget_get_parent(held)) {
            if (held == self.overlay) return null;
            for (self.frames.values()) |f| {
                header = header or held == f.header.root;
                if (held != f.root) continue;
                if (!f.floating or f.layer == null or !layout.movable(f.rect)) return null;
                const wh = self.size();
                const b = layout.pixels(f.bounds, wh[0], wh[1], self.gap());
                return .{ .f = f, .header = header, .edge = float.edgeAt(@floatFromInt(b[2]), @floatFromInt(b[3]), x - @as(f64, @floatFromInt(b[0])), y - @as(f64, @floatFromInt(b[1]))) };
            }
        }
        return null;
    }

    /// A frame of the float under a drag takes its provisional bounds.
    fn carry(self: *TabArea, f: *Frame) void {
        const m = self.moving orelse return;
        const id = f.layer orelse return;
        if (!id.eql(m.layer)) return;
        f.rect = float.carried(f.rect, f.bounds, m.now);
        f.bounds = m.now;
    }

    fn hovered(_: *c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        if (self.moving != null) return;
        const e = if (self.floatAt(x, y)) |hit| hit.edge else float.Edge{};
        if (e == self.edge) return;
        self.edge = e;
        c.gtk_widget_set_cursor_from_name(self.overlay, float.cursor(e));
    }

    fn floatBegin(gesture: *c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        self.moving = null;
        const hit = self.floatAt(x, y) orelse return refuse(gesture);
        const edged = @as(u4, @bitCast(hit.edge)) != 0;
        if (!edged and !hit.header and !carryChord(gesture)) return refuse(gesture);
        self.moving = .{ .layer = hit.f.layer.?, .block = hit.f.block, .edge = hit.edge, .from = hit.f.bounds, .now = hit.f.bounds };
        if (edged) self.claim(gesture, &self.moving.?.claimed, hit.f.block);
    }

    /// The drag takes the press from the widgets under it, and the pane
    /// it carries, if any, has the focus.
    fn claim(self: *TabArea, gesture: *c.GtkGestureDrag, claimed: *bool, pane: ?api.BlockId) void {
        _ = c.gtk_gesture_set_state(@ptrCast(gesture), c.GTK_EVENT_SEQUENCE_CLAIMED);
        claimed.* = true;
        if (pane) |b| self.calls.focus(self.calls.ctx, b);
    }

    /// Whether a press is a drag: claimed, or claimed now that it has moved
    /// past the drag threshold; short of it the press stays a press.
    fn claimPast(self: *TabArea, gesture: *c.GtkGestureDrag, claimed: *bool, dx: f64, dy: f64, pane: ?api.BlockId) bool {
        if (claimed.*) return true;
        if (c.gtk_drag_check_threshold(self.overlay, 0, 0, @intFromFloat(dx), @intFromFloat(dy)) == 0) return false;
        self.claim(gesture, claimed, pane);
        return true;
    }

    fn floatUpdate(gesture: *c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const m = if (self.moving) |*held| held else return;
        if (!self.claimPast(gesture, &m.claimed, dx, dy, m.block)) return;
        const wh = self.size();
        m.now = if (@as(u4, @bitCast(m.edge)) == 0) float.moved(m.from, dx / wh[0], dy / wh[1]) else float.resized(m.from, m.edge, dx / wh[0], dy / wh[1]);
        for (self.frames.values()) |f| self.carry(f);
        c.gtk_widget_queue_allocate(self.overlay);
    }

    fn floatEnd(_: *c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const m = self.moving orelse return;
        self.moving = null;
        if (m.claimed and !std.meta.eql(m.now, m.from)) self.calls.move(self.calls.ctx, m.layer, m.now);
    }

    fn dragBegin(gesture: *c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const pressed = c.gtk_widget_pick(self.overlay, x, y, c.GTK_PICK_DEFAULT);
        self.dragging = for (self.handles.items) |h| {
            if (pressed == h.widget) break h;
        } else null;
        if (self.dragging == null) return refuse(gesture);
        _ = c.gtk_gesture_set_state(@ptrCast(gesture), c.GTK_EVENT_SEQUENCE_CLAIMED);
        self.origin = .{ x, y };
    }

    fn dragUpdate(_: *c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const h = self.dragging orelse return;
        if (h.held == null and dx == 0 and dy == 0) return;
        const session = self.session orelse return;
        const wh = self.size();
        const shown = self.shownDivider(h.divider);
        self.drags.drag(&h.held, session, layout.ratioAt(shown, if (shown.vertical) self.origin[1] + dy else self.origin[0] + dx, wh[0], wh[1]));
        c.gtk_widget_queue_allocate(self.overlay);
    }

    fn dragEnd(_: *c.GtkGestureDrag, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *TabArea = @ptrCast(@alignCast(data));
        const h = self.dragging orelse return;
        self.dragging = null;
        const ask = self.drags.release(h.held) orelse return self.calls.letGo(self.calls.ctx);
        self.calls.resize(self.calls.ctx, ask, h.divider, h.held.?.ratio);
    }
};

fn allot(out: *c.GdkRectangle, r: [4]i32) c.gboolean {
    out.* = .{ .x = r[0], .y = r[1], .width = r[2], .height = r[3] };
    return 1;
}

fn carryChord(gesture: *c.GtkGestureDrag) bool {
    return pointer.carryChord(.left, modsOf(c.gtk_event_controller_get_current_event_state(@ptrCast(gesture))));
}

fn holds(r: [4]i32, x: f64, y: f64) bool {
    return x >= @as(f64, @floatFromInt(r[0])) and x < @as(f64, @floatFromInt(r[0] + r[2])) and y >= @as(f64, @floatFromInt(r[1])) and y < @as(f64, @floatFromInt(r[1] + r[3]));
}

pub fn refuse(gesture: *c.GtkGestureDrag) void {
    _ = c.gtk_gesture_set_state(@ptrCast(gesture), c.GTK_EVENT_SEQUENCE_DENIED);
}
