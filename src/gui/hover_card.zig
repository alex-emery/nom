//! The hover card's widgets, drawn from card.Card, and the progress pie a row's lead shares.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const card = @import("../desk/card.zig");
const row_cells = @import("row_cells.zig");

pub fn build(k: card.Card) *c.GtkWidget {
    const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 2).?;
    c.gtk_widget_add_css_class(box, "nom-card");
    c.gtk_box_append(@ptrCast(box), wrapped(label(k.title, "nom-card-title", 40), 2));
    if (k.place.len > 0) c.gtk_box_append(@ptrCast(box), label(k.place, "nom-card-place", 40));
    const grid = c.gtk_grid_new().?;
    c.gtk_widget_add_css_class(grid, "nom-card-lines");
    c.gtk_grid_set_column_spacing(@ptrCast(grid), 6);
    var y: c_int = 0;
    var more: usize = 0;
    for (k.lines, 0..) |line, i| {
        const text = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_hexpand(text, 1);
        c.gtk_box_append(@ptrCast(text), label(line.name, "nom-card-name", 36));
        if (line.msg.len > 0) c.gtk_box_append(@ptrCast(text), wrapped(label(line.msg, "nom-card-msg", 36), 3));
        if (line.dir.len > 0) {
            const dir = label(line.dir, "nom-card-dir", 36);
            c.gtk_label_set_ellipsize(@ptrCast(dir), c.PANGO_ELLIPSIZE_MIDDLE);
            c.gtk_box_append(@ptrCast(text), dir);
        }
        const icon = c.gtk_image_new_from_icon_name(line.icon.ptr).?;
        c.gtk_widget_set_valign(icon, c.GTK_ALIGN_START);
        if (line.depth == 0) {
            more = line.more;
            c.gtk_grid_attach(@ptrCast(grid), icon, 0, y, 1, 1);
            c.gtk_grid_attach(@ptrCast(grid), text, 1, y, 2, 1);
        } else {
            c.gtk_grid_attach(@ptrCast(grid), tree(), 0, y, 1, 1);
            c.gtk_grid_attach(@ptrCast(grid), icon, 1, y, 1, 1);
            c.gtk_grid_attach(@ptrCast(grid), text, 2, y, 1, 1);
        }
        c.gtk_grid_attach(@ptrCast(grid), state(line.state), 3, y, 1, 1);
        y += 1;
        const last = i + 1 == k.lines.len or k.lines[i + 1].depth == 0;
        if (last and more > 0) {
            var buf: [32]u8 = undefined;
            const words = std.fmt.bufPrint(&buf, "+{d} more", .{more}) catch unreachable;
            c.gtk_grid_attach(@ptrCast(grid), label(words, "nom-card-more", 0), 1, y, 3, 1);
            y += 1;
            more = 0;
        }
    }
    c.gtk_box_append(@ptrCast(box), grid);
    return box;
}

fn label(text: []const u8, class: [*:0]const u8, chars: c_int) *c.GtkWidget {
    const l = c.gtk_label_new("").?;
    g.setText(l, text);
    c.gtk_widget_add_css_class(l, class);
    c.gtk_label_set_xalign(@ptrCast(l), 0);
    if (chars > 0) {
        c.gtk_label_set_ellipsize(@ptrCast(l), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(l), chars);
    }
    return l;
}

fn wrapped(l: *c.GtkWidget, lines: c_int) *c.GtkWidget {
    c.gtk_label_set_wrap(@ptrCast(l), 1);
    c.gtk_label_set_wrap_mode(@ptrCast(l), c.PANGO_WRAP_WORD_CHAR);
    c.gtk_label_set_lines(@ptrCast(l), lines);
    return l;
}

fn tree() *c.GtkWidget {
    const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_add_css_class(line, "nom-card-tree");
    c.gtk_widget_set_halign(line, c.GTK_ALIGN_CENTER);
    c.gtk_widget_set_vexpand(line, 1);
    return line;
}

fn state(s: card.State) *c.GtkWidget {
    return switch (s) {
        .none => c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?,
        .working => row_cells.workingMark(),
        .progress => |p| progress: {
            const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 4).?;
            var buf: [8]u8 = undefined;
            c.gtk_box_append(@ptrCast(box), label(std.fmt.bufPrint(&buf, "{d}%", .{p}) catch unreachable, "nom-card-percent", 0));
            c.gtk_box_append(@ptrCast(box), pie(14, p));
            c.gtk_widget_set_halign(box, c.GTK_ALIGN_END);
            c.gtk_widget_set_valign(box, c.GTK_ALIGN_START);
            break :progress box;
        },
        .blocked => atRight("Blocked", "nom-card-pill"),
        .failed => atRight("Failed", "nom-card-pill"),
        .done => atRight("Done", "nom-card-word"),
    };
}

fn atRight(text: []const u8, class: [*:0]const u8) *c.GtkWidget {
    const l = label(text, class, 0);
    c.gtk_widget_set_halign(l, c.GTK_ALIGN_END);
    c.gtk_widget_set_valign(l, c.GTK_ALIGN_START);
    return l;
}

/// The progress pie: a ring whose track is the dim foreground, filled
/// clockwise from 12 o'clock for `progress` percent of the turn in the
/// success colour (CSS `.nom-pie`), in the card and in place of a tab
/// row's first icon.
pub fn pie(size: c_int, progress: u7) *c.GtkWidget {
    const area = c.gtk_drawing_area_new().?;
    c.gtk_widget_add_css_class(area, "nom-pie");
    c.gtk_drawing_area_set_content_width(@ptrCast(area), size);
    c.gtk_drawing_area_set_content_height(@ptrCast(area), size);
    c.gtk_widget_set_valign(area, c.GTK_ALIGN_CENTER);
    c.gtk_drawing_area_set_draw_func(@ptrCast(area), &drawPie, null, null);
    setPie(area, progress);
    return area;
}

const pie_data = "nom-pie-progress";

pub fn setPie(area: *c.GtkWidget, progress: u7) void {
    const at: ?*anyopaque = @ptrFromInt(@as(usize, progress) + 1);
    if (c.g_object_get_data(@ptrCast(area), pie_data) == at) return;
    c.g_object_set_data(@ptrCast(area), pie_data, at);
    c.gtk_widget_queue_draw(area);
}

fn drawPie(area: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, width: c_int, height: c_int, _: ?*anyopaque) callconv(.c) void {
    const progress: f64 = @floatFromInt(@intFromPtr(c.g_object_get_data(@ptrCast(area), pie_data)) - 1);
    var fill: c.GdkRGBA = undefined;
    c.gtk_widget_get_color(@ptrCast(area), &fill);
    var track: c.GdkRGBA = undefined;
    c.gtk_widget_get_color(c.gtk_widget_get_parent(@ptrCast(area)), &track);
    const cx = @as(f64, @floatFromInt(width)) / 2;
    const cy = @as(f64, @floatFromInt(height)) / 2;
    const r = @min(cx, cy) - 1;
    const top = -std.math.pi / 2.0;
    c.cairo_set_line_width(cr, 1.5);
    c.cairo_set_source_rgba(cr, track.red, track.green, track.blue, track.alpha * 0.35);
    c.cairo_arc(cr, cx, cy, r, 0, 2 * std.math.pi);
    c.cairo_stroke(cr);
    if (progress <= 0) return;
    c.cairo_set_source_rgba(cr, fill.red, fill.green, fill.blue, fill.alpha);
    c.cairo_move_to(cr, cx, cy);
    c.cairo_arc(cr, cx, cy, r - 2, top, top + 2 * std.math.pi * progress / 100);
    c.cairo_close_path(cr);
    c.cairo_fill(cr);
    c.cairo_arc(cr, cx, cy, r, top, top + 2 * std.math.pi * progress / 100);
    c.cairo_stroke(cr);
}
