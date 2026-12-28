//! The cursor trail's layer over a pane, or over the whole tab area while a trail crosses from the pane that had the focus: draws desk's pieces of it in the cursor's colour, takes no input, and is made at the first trail.
const g = @import("gobject.zig");
const c = g.c;
const desk = @import("../desk/trail.zig");
const CursorShader = @import("../desk/config.zig").CursorShader;
const Rect = @import("../term/fit.zig").Rect;
const Motion = @import("cursor_look.zig").Motion;
const rgbaOf = @import("settings_themes.zig").rgbaOf;

pub const Crossing = struct {
    area: *c.GtkWidget,
    holder: ?*CursorTrail = null,
    departure: ?desk.Departure = null,

    pub fn enter(self: *Crossing, trail: *CursorTrail) void {
        const before = self.holder;
        if (before == trail) return;
        if (before) |held| self.leave(held);
        self.holder = trail;
        trail.end();
    }

    pub fn leave(self: *Crossing, trail: *CursorTrail) void {
        if (self.holder != trail) return;
        self.holder = null;
        if (!trail.shown or c.gtk_widget_get_mapped(trail.pane) == 0) return;
        const at = trail.placeIn(self.area) orelse return;
        self.departure = .{ .shape = shifted(trail.cursor.shape, .{ 0, 0 }, at, one_px), .at_us = c.g_get_monotonic_time() };
    }

    pub fn layer(self: *const Crossing) ?*c.GtkWidget {
        const held = (self.holder orelse return null).layer orelse return null;
        return if (c.gtk_widget_get_parent(held) == self.area) held else null;
    }
};

pub const CursorTrail = struct {
    pane: *c.GtkWidget,
    crossing: *Crossing = undefined,
    trail: desk.Trail = .{},
    effect: CursorShader = .off,
    cursor: desk.Cursor = undefined,
    shown: bool = false,
    scale: f32 = 1,
    layer: ?*c.GtkWidget = null,
    crossed_us: i64 = 0,
    crossed_at: [2]f32 = undefined,

    pub fn start(self: *CursorTrail, burst_ns: u64, now_us: i64) void {
        if (self.crossingMove() != null and self.trail.runs(self.effect, now_us)) {
            self.trail.moves[0].to = self.cursor.shape;
            return;
        }
        self.trail.drop(burst_ns);
        var departure = self.crossing.departure orelse return;
        self.crossing.departure = null;
        self.crossed_at = self.placeIn(self.crossing.area) orelse return;
        self.crossed_us = now_us;
        departure.shape = shifted(departure.shape, self.crossed_at, .{ 0, 0 }, one_px);
        self.trail.cross(departure, self.cursor.shape, now_us);
    }

    fn crossingMove(self: *CursorTrail) ?*desk.Move {
        const oldest = self.trail.oldest() orelse return null;
        return if (oldest.at_us == self.crossed_us) oldest else null;
    }

    pub fn placeIn(self: *const CursorTrail, widget: *c.GtkWidget) ?[2]f32 {
        const at = g.pointIn(self.pane, .{ 0, 0 }, widget) orelse return null;
        return .{ @as(f32, @floatCast(at[0])) * self.scale, @as(f32, @floatCast(at[1])) * self.scale };
    }

    pub fn follow(self: *CursorTrail, motion: Motion, cell: [2]f32, burst_ns: u64, now_us: i64) void {
        const drawn_at = motion.at(now_us);
        self.trail.add(self.effect, .{
            .from = shifted(self.cursor.shape, drawn_at, motion.from, cell),
            .to = shifted(self.cursor.shape, drawn_at, motion.to, cell),
            .at_us = now_us,
        }, burst_ns);
    }

    pub fn tick(self: *CursorTrail, now_us: i64) bool {
        const running = self.trail.runs(self.effect, now_us);
        const box = if (self.crossingMove() != null) self.crossing.area else c.gtk_widget_get_parent(self.pane).?;
        if (self.layer) |layer| if (c.gtk_widget_get_parent(layer) != box) self.removeLayer();
        if (running and self.layer == null) self.layer = Layer.over(box, self);
        self.redraw();
        return running;
    }

    pub fn redraw(self: *CursorTrail) void {
        if (self.layer) |layer| c.gtk_widget_queue_draw(layer);
    }

    pub fn drop(self: *CursorTrail, burst_ns: u64) void {
        if (self.trail.count > 0) self.redraw();
        self.trail.drop(burst_ns);
    }

    pub fn end(self: *CursorTrail) void {
        self.trail.count = 0;
        self.removeLayer();
    }

    fn removeLayer(self: *CursorTrail) void {
        const layer = self.layer orelse return;
        self.layer = null;
        c.gtk_widget_unparent(layer);
        g.unref(layer);
    }
};

const one_px = [2]f32{ 1, 1 };

fn shifted(shape: Rect, from: [2]f32, to: [2]f32, cell: [2]f32) Rect {
    return .{ .x = shape.x + (to[0] - from[0]) * cell[0], .y = shape.y + (to[1] - from[1]) * cell[1], .w = shape.w, .h = shape.h };
}

const Layer = extern struct {
    widget: c.GtkWidget,
    trail: *CursorTrail,

    var kind: c.GType = 0;

    fn over(box: *c.GtkWidget, trail: *CursorTrail) *c.GtkWidget {
        if (kind == 0) kind = c.g_type_register_static_simple(c.gtk_widget_get_type(), "NomCursorTrail", @sizeOf(c.GtkWidgetClass), &setUp, @sizeOf(Layer), null, 0);
        const self: *Layer = @ptrCast(@alignCast(c.g_object_new(kind, null)));
        self.trail = trail;
        const widget = &self.widget;
        c.gtk_widget_set_can_target(widget, 0);
        c.gtk_widget_set_overflow(widget, c.GTK_OVERFLOW_HIDDEN);
        c.gtk_widget_insert_after(widget, box, if (box == trail.crossing.area) c.gtk_widget_get_last_child(box) else trail.pane);
        return g.ref(widget);
    }

    fn setUp(class: c.gpointer, _: c.gpointer) callconv(.c) void {
        const widget_class: *c.GtkWidgetClass = @ptrCast(@alignCast(class));
        widget_class.snapshot = &snapshot;
    }

    fn snapshot(widget: [*c]c.GtkWidget, to: ?*c.GtkSnapshot) callconv(.c) void {
        const self: *Layer = @ptrCast(@alignCast(widget));
        const trail = self.trail;
        const now_us = c.gdk_frame_clock_get_frame_time(c.gtk_widget_get_frame_clock(widget));
        const at = trail.placeIn(widget) orelse return;
        if (trail.crossingMove()) |move| {
            move.from = shifted(move.from, at, trail.crossed_at, one_px);
            trail.crossed_at = at;
        }
        var buf: [desk.max_pieces]desk.Piece = undefined;
        c.gtk_snapshot_scale(to, 1 / trail.scale, 1 / trail.scale);
        c.gtk_snapshot_translate(to, &.{ .x = at[0], .y = at[1] });
        for (trail.trail.pieces(trail.effect, now_us, trail.cursor, &buf)) |piece| {
            var color = rgbaOf(@truncate(trail.cursor.color));
            color.alpha = piece.alpha;
            const box: c.graphene_rect_t = .{ .origin = .{ .x = piece.box.x, .y = piece.box.y }, .size = .{ .width = piece.box.w, .height = piece.box.h } };
            const corners = piece.corners orelse {
                c.gtk_snapshot_append_color(to, &color, &box);
                continue;
            };
            const outline = c.gsk_path_builder_new();
            c.gsk_path_builder_move_to(outline, corners[0][0], corners[0][1]);
            for (corners[1..]) |corner| c.gsk_path_builder_line_to(outline, corner[0], corner[1]);
            c.gsk_path_builder_close(outline);
            const path = c.gsk_path_builder_free_to_path(outline);
            defer c.gsk_path_unref(path);
            c.gtk_snapshot_push_clip(to, &box);
            c.gtk_snapshot_append_fill(to, path, c.GSK_FILL_RULE_WINDING, &color);
            c.gtk_snapshot_pop(to);
        }
    }
};
