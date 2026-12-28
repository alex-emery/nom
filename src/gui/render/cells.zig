//! A terminal viewport's cells as quads: colours, glyph runs, box drawing, the cursor, the selection's rounded outline, the copy shine and the program's images in their layers.
const std = @import("std");
const model = @import("../../term/model.zig");
const font = @import("../font.zig");
const glyph_quads = @import("glyph_quads.zig");
const draw = @import("../geometry.zig");
const boxes = @import("../box_drawing.zig");
const forced_palette = @import("../forced_palette.zig");
const config = @import("../../desk/config.zig");
const ColorsOptions = config.ColorsOptions;
const theme = @import("../../desk/theme.zig");
const fit = @import("../../term/fit.zig");
const pane_paint = @import("../../desk/pane_paint.zig");
const links = @import("../../term/links.zig");
const shine = @import("../../desk/shine.zig");
const PlacedCursor = @import("../../desk/trail.zig").Cursor;
const test_render = @import("test_render.zig");

/// How a selection draws: with rounded outer corners, and the copy shine's
/// moment while it runs.
pub const SelectionLook = struct { rounded: bool = true, shine_ms: ?u32 = null };

pub const CursorLook = struct {
    shape: model.CursorShape = .block,
    focused: bool = true,
    lit: bool = true,
    thickness: config.Thickness = .{},
    rounded: bool = false,
    at: ?[2]f32 = null,

    fn fillsCell(self: CursorLook) bool {
        return self.focused and self.lit and self.shape == .block;
    }
};

const corner_radius = 3;

fn stroke(painter: anytype, px: f64) f32 {
    return @floatCast(@max(@round(px * painter.scale), 1));
}

fn selectedSpan(v: *const model.Viewport, y: u32) ?[2]u16 {
    const sel = v.selection orelse return null;
    if (sel.rectangle) return if (y < @min(sel.start.y, sel.end.y) or y > @max(sel.start.y, sel.end.y)) null else .{ @min(sel.start.x, sel.end.x), @max(sel.start.x, sel.end.x) };
    const forward = sel.start.y < sel.end.y or (sel.start.y == sel.end.y and sel.start.x <= sel.end.x);
    const a = if (forward) sel.start else sel.end;
    const b = if (forward) sel.end else sel.start;
    if (y < a.y or y > b.y) return null;
    return .{ if (y == a.y) a.x else 0, if (y == b.y) b.x else v.cols - 1 };
}

/// Whether a selected run's corner at column c sticks out past the row
/// beside it, so rounds.
fn outer(c: u16, beside: ?[2]u16) bool {
    const o = beside orelse return true;
    return c < o[0] or c > o[1];
}

/// A rectangle with the corners asked for (top left, top right, bottom
/// left, bottom right) rounded as stepped 1 px rows.
fn roundedFill(painter: anytype, x: f32, y: f32, w: f32, h: f32, color: u32, radius: f32, corners: [4]bool) !void {
    const r = cornerRows(w, h, radius);
    const steps = boxes.cornerSteps(r);
    const top: f32 = if (corners[0] or corners[1]) @floatFromInt(r) else 0;
    const bottom: f32 = if (corners[2] or corners[3]) @floatFromInt(r) else 0;
    try painter.fill(x, y + top, w, h - top - bottom, color, 255);
    for (0..r) |i| {
        const in: f32 = @floatFromInt(steps[i]);
        const at: f32 = @floatFromInt(i);
        const l: [2]f32 = .{ if (corners[0]) in else 0, if (corners[2]) in else 0 };
        const rt: [2]f32 = .{ if (corners[1]) in else 0, if (corners[3]) in else 0 };
        if (top > 0) try painter.fill(x + l[0], y + at, w - l[0] - rt[0], 1, color, 255);
        if (bottom > 0) try painter.fill(x + l[1], y + h - 1 - at, w - l[1] - rt[1], 1, color, 255);
    }
}

fn cornerRows(w: f32, h: f32, radius: f32) u8 {
    return @intFromFloat(@max(@min(radius, @floor(@min(w, h) / 2)), 0));
}

fn outline(painter: anytype, x: f32, y: f32, w: f32, h: f32, color: u32, stroke_px: f32, radius: f32) !void {
    const line = @max(@min(stroke_px, @floor(@min(w, h) / 2)), 1);
    const r = cornerRows(w, h, radius);
    const steps = boxes.cornerSteps(r);
    for (0..r) |i| {
        const at: f32 = @floatFromInt(i);
        const in: f32 = @floatFromInt(steps[i]);
        const past_row_above: f32 = if (i > 0) @floatFromInt(steps[i - 1]) else 0;
        const run = if (at < line) w - 2 * in else @max(line, in + 1, past_row_above) - in;
        for ([_]f32{ y + at, y + h - 1 - at }) |top| {
            try painter.fill(x + in, top, run, 1, color, 255);
            if (at >= line) try painter.fill(x + w - in - run, top, run, 1, color, 255);
        }
    }
    const corner: f32 = @floatFromInt(r);
    if (line > corner) for ([_]f32{ y + corner, y + h - line }) |top| try painter.fill(x, top, w, line - corner, color, 255);
    const side = @max(line, corner);
    for ([_]f32{ x, x + w - line }) |left| try painter.fill(left, y + side, line, h - 2 * side, color, 255);
}

pub fn variant(flags: model.CellFlags) font.Variant {
    return if (flags.bold and flags.italic) .bold_italic else if (flags.bold) .bold else if (flags.italic) .italic else .regular;
}

fn hasGlyph(cell: *const model.Cell) bool {
    return cell.width != 0 and !cell.flags.invisible and cell.len != 0 and !(cell.len == 1 and cell.bytes[0] == ' ');
}

fn prepareCells(painter: anytype, cells: []const model.Cell) !usize {
    for (cells, 0..) |*cell, index| {
        if (!hasGlyph(cell) or boxes.drawn(cell.text()) != null) continue;
        painter.cache.prepare(cell.text(), variant(cell.flags)) catch |err| switch (err) {
            error.CacheFull, error.AtlasFull => {
                if (index != 0) return index;
                try painter.prepareGlyphs(cell.text(), variant(cell.flags));
            },
            else => return err,
        };
    }
    return cells.len;
}

fn prepareRowRuns(painter: anytype, cells: []const model.Cell, runs: *const RowRuns, first_run: usize, chunk_start: usize, row_base: usize, window_start: usize, row_end: usize) !usize {
    var k = first_run;
    if (chunk_start < window_start) {
        const cell = &cells[chunk_start];
        if (hasGlyph(cell) and boxes.drawn(cell.text()) == null) {
            painter.cache.prepare(cell.text(), variant(cell.flags)) catch |err| switch (err) {
                error.CacheFull, error.AtlasFull => try painter.prepareGlyphs(cell.text(), variant(cell.flags)),
                else => return err,
            };
        }
    }
    while (k < runs.run_count) : (k += 1) {
        const texts = runs.texts[runs.starts[k]..][0..runs.counts[k]];
        if (texts.len == 1) {
            painter.cache.prepare(texts[0], runs.variants[k]) catch |err| switch (err) {
                error.CacheFull, error.AtlasFull => {
                    if (k != first_run or chunk_start < window_start) return row_base + runs.cols[runs.starts[k]];
                    try painter.prepareGlyphs(texts[0], runs.variants[k]);
                },
                else => return err,
            };
        } else {
            runs.slices[k] = painter.cache.prepareRun(texts, runs.variants[k]) catch |err| switch (err) {
                error.CacheFull, error.AtlasFull => blk: {
                    if (k != first_run or chunk_start < window_start) return row_base + runs.cols[runs.starts[k]];
                    break :blk try painter.prepareRunGlyphs(texts, runs.variants[k]);
                },
                else => return err,
            };
        }
    }
    return row_end;
}

const CellColors = struct { fg: u24, bg: u24 };

fn cellColors(painter: anytype, cell: *const model.Cell, forced: ?*forced_palette.Nearest) CellColors {
    const fg = painter.theme.resolve(painter.theme.textOf(cell), painter.theme.foreground);
    const bg = painter.theme.resolve(cell.bg, painter.theme.background);
    const inverse = cell.flags.inverse;
    var colors: CellColors = if (inverse) .{ .fg = bg, .bg = fg } else .{ .fg = fg, .bg = bg };
    if (forced) |nearest| if (outsideThemePalette(if (inverse) cell.bg else cell.fg)) {
        colors.fg = nearest.map(colors.fg);
    };
    return colors;
}

fn outsideThemePalette(color: model.Color) bool {
    return switch (color) {
        .default => false,
        .rgb => true,
        .palette => |index| index >= 16,
    };
}

fn backgroundColor(painter: anytype, v: *const model.Viewport, cells: []const model.Cell, row: usize, col: usize, forced: ?*forced_palette.Nearest) u32 {
    const cell = &cells[row * v.cols + col];
    if (cell.width == 0) return v.background_override orelse painter.theme.background;
    const selected = if (v.selection) |selection| selection.contains(@intCast(col), v.visible_offset + @as(u32, @intCast(row))) else false;
    const colors = cellColors(painter, cell, if (selected) forced else null);
    if (findSelected(v, col, row)) return painter.theme.palette[11];
    return if (selected) (if (painter.theme.selection_background) |color| color.resolve(colors.fg, colors.bg) else painter.theme.foreground) else colors.bg;
}

pub fn cursorShown(v: *const model.Viewport) bool {
    return v.copy != null or (v.effective_distance == 0 and v.cursor_visible);
}

/// Whether the cell is in Find's selected match, whose spans come first.
fn findSelected(v: *const model.Viewport, col: usize, row: usize) bool {
    const f = if (v.find) |*held| held else return false;
    for (f.visible()) |sp| {
        if (!sp.selected) return false;
        if (sp.y == row and col >= sp.x_start and col < sp.x_end) return true;
    }
    return false;
}

fn firstCodepoint(cell: *const model.Cell) u21 {
    const text = cell.text();
    if (text.len == 0) return 0;
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return text[0];
    if (length > text.len) return text[0];
    return std.unicode.utf8Decode(text[0..length]) catch text[0];
}

const CellPaint = struct {
    fg: u32 = 0,
    variant: font.Variant = .regular,
    underline: bool = false,
    strike: bool = false,
    selected: bool = false,
};

fn cursorColor(painter: anytype, v: *const model.Viewport, colors: CellColors) u32 {
    return v.cursor_override orelse painter.theme.cursor.resolve(colors.fg, colors.bg);
}

fn paintCell(painter: anytype, v: *const model.Viewport, cells: []const model.Cell, index: usize, forced: ?*forced_palette.Nearest, cursor: CursorLook, text_colors: ColorsOptions) CellPaint {
    const col = index % v.cols;
    const row = index / v.cols;
    const cell = &cells[index];
    const colors = cellColors(painter, cell, forced);
    const selected = if (v.selection) |selection| selection.contains(@intCast(col), v.visible_offset + @as(u32, @intCast(row))) else false;
    var fg: u32 = if (selected) (if (painter.theme.selection_foreground) |color| color.resolve(colors.fg, colors.bg) else painter.theme.background) else colors.fg;
    if (findSelected(v, col, row)) fg = 0x000000;
    if (cell.flags.faint) fg = (fg >> 1) & 0x7f7f7f;
    const cursor_here = cursorShown(v) and cursor.at == null and v.cursor_x == col and v.cursor_y == row;
    fg = if (cursor_here and cursor.fillsCell())
        textOnBlock(painter, cell, forced, cursorColor(painter, v, colors), text_colors)
    else
        readable(cell, fg, backgroundColor(painter, v, cells, row, col, forced), text_colors);
    return .{ .fg = fg, .variant = variant(cell.flags), .underline = cell.flags.underline, .strike = cell.flags.strike, .selected = selected };
}

fn textOnBlock(painter: anytype, cell: *const model.Cell, forced: ?*forced_palette.Nearest, block: u32, text_colors: ColorsOptions) u32 {
    const colors = cellColors(painter, cell, forced);
    return readable(cell, painter.theme.cursor_text.resolve(colors.fg, colors.bg), block, text_colors);
}

fn readable(cell: *const model.Cell, fg: u32, bg: u32, text_colors: ColorsOptions) u32 {
    if (!(text_colors.improve_contrast or text_colors.force_palette) or theme.exempt(firstCodepoint(cell))) return fg;
    return theme.contrasted(@intCast(fg & 0xffffff), @intCast(bg & 0xffffff), theme.minimum_ratio);
}

const GlyphPass = struct {
    v: *const model.Viewport,
    clip: draw.FRect,
    x0: f32,
    y0: f32,
    cw: f32,
    ch: f32,
    s: f32,
    ascent: u16,
    cursor_h: f32,
    cursor_top: f32,
    cursor: CursorLook,
    /// The shine's scale of selected glyphs about a centre: x, y and scale.
    glow: ?[3]f32 = null,
};

const GlyphDraw = union(enum) {
    cell,
    run: struct { glyphs: []const font.quads.PositionedGlyph },
};

fn drawCell(painter: anytype, pass: *const GlyphPass, cells: []const model.Cell, index: usize, paint: CellPaint, glyph: GlyphDraw) !void {
    const v = pass.v;
    const col = index % v.cols;
    const row = index / v.cols;
    const cell = &cells[index];
    if (cell.width == 0) return;
    const x = boxes.edge(pass.x0, pass.cw, col);
    const y = boxes.edge(pass.y0, pass.ch, row);
    const width = boxes.edge(pass.x0, pass.cw, col + @max(cell.width, 1)) - x;
    const height = boxes.edge(pass.y0, pass.ch, row + 1) - y;
    if (hasGlyph(cell)) {
        var at: [3]f32 = .{ x, y + @as(f32, @floatFromInt(pass.ascent)) * pass.s, pass.s };
        if (paint.selected) if (pass.glow) |g| {
            at = .{ g[0] + (at[0] - g[0]) * g[2], g[1] + (at[1] - g[1]) * g[2], at[2] * g[2] };
        };
        if (boxes.drawn(cell.text())) |drawn| {
            const box_shape = boxes.shape(drawn, width, height);
            for (box_shape.rects[0..box_shape.len]) |r| try painter.fill(x + r.x, y + r.y, r.w, r.h, paint.fg, box_shape.alpha);
        } else switch (glyph) {
            .cell => try painter.preparedGlyphs(cell.text(), paint.variant, at[0], at[1], paint.fg, pass.clip, at[2]),
            .run => |run| try glyph_quads.appendRun(painter, run.glyphs, at[0], at[1], paint.fg, pass.clip, at[2]),
        }
    }
    if (paint.underline) try painter.fill(x, y + height - @max(2.0 * pass.s, 1.0), width, 1, paint.fg, 255);
    if (paint.strike) try painter.fill(x, y + @floor(height / 2), width, 1, paint.fg, 255);
}

pub const Drawn = struct { cells: usize, cursor: ?PlacedCursor };

fn placeCursor(painter: anytype, pass: *const GlyphPass, cells: []const model.Cell, forced: ?*forced_palette.Nearest, drawn_rows: [2]usize, drawn_cols: [2]usize) ?PlacedCursor {
    const v = pass.v;
    const row: usize = v.cursor_y;
    const col: usize = v.cursor_x;
    if (!cursorShown(v) or row < drawn_rows[0] or row >= drawn_rows[1] or col >= drawn_cols[1]) return null;
    const cut_at_left = drawn_cols[0] > 0 and cells[row * v.cols + drawn_cols[0]].width == 0;
    if (col + @intFromBool(cut_at_left) < drawn_cols[0]) return null;
    const cell = &cells[row * v.cols + col];
    if (cell.width == 0) return null;
    const at = pass.cursor.at orelse [2]f32{ @floatFromInt(col), @floatFromInt(row) };
    const box: draw.FRect = .{
        .x = @round(pass.x0 + at[0] * pass.cw),
        .y = @round(pass.y0 + at[1] * pass.ch) + pass.cursor_top,
        .w = boxes.edge(pass.x0, pass.cw, col + cell.width) - boxes.edge(pass.x0, pass.cw, col),
        .h = pass.cursor_h,
    };
    const line = stroke(painter, pass.cursor.thickness.px());
    return .{
        .box = box,
        .shape = switch (pass.cursor.shape) {
            .block => box,
            .bar => .{ .x = box.x, .y = box.y, .w = line, .h = box.h },
            .underline => .{ .x = box.x, .y = box.y + box.h - line, .w = box.w, .h = line },
        },
        .color = cursorColor(painter, v, cellColors(painter, cell, forced)),
    };
}

fn drawCursor(painter: anytype, cursor: CursorLook, placed: PlacedCursor) !void {
    const box = placed.box;
    if (!cursor.focused) return outline(painter, box.x, box.y, box.w, box.h, placed.color, stroke(painter, cursor.thickness.px()), cursorRadius(painter, cursor));
    const shape = placed.shape;
    if (cursor.lit) try fillCursor(painter, cursor, shape.x, shape.y, shape.w, shape.h, placed.color);
}

fn fillCursor(painter: anytype, cursor: CursorLook, x: f32, y: f32, w: f32, h: f32, color: u32) !void {
    try roundedFill(painter, x, y, w, h, color, cursorRadius(painter, cursor), @splat(true));
}

fn cursorRadius(painter: anytype, cursor: CursorLook) f32 {
    return if (cursor.rounded) corner_radius * painter.scale else 0;
}

pub const RowRuns = struct {
    cols: []u16,
    texts: [][]const u8,
    starts: []u16,
    counts: []u16,
    variants: []font.Variant,
    slices: [][]const font.quads.PositionedGlyph,
    run_count: usize = 0,
    text_count: usize = 0,

    pub fn init(alloc: std.mem.Allocator, window: usize) !RowRuns {
        var self: RowRuns = undefined;
        self.run_count = 0;
        self.text_count = 0;
        self.cols = try alloc.alloc(u16, window);
        errdefer alloc.free(self.cols);
        self.texts = try alloc.alloc([]const u8, window);
        errdefer alloc.free(self.texts);
        self.starts = try alloc.alloc(u16, window);
        errdefer alloc.free(self.starts);
        self.counts = try alloc.alloc(u16, window);
        errdefer alloc.free(self.counts);
        self.variants = try alloc.alloc(font.Variant, window);
        errdefer alloc.free(self.variants);
        self.slices = try alloc.alloc([]const font.quads.PositionedGlyph, window);
        return self;
    }
    pub fn deinit(self: *RowRuns, alloc: std.mem.Allocator) void {
        alloc.free(self.cols);
        alloc.free(self.texts);
        alloc.free(self.starts);
        alloc.free(self.counts);
        alloc.free(self.variants);
        alloc.free(self.slices);
    }
};

fn isBlank(cell: *const model.Cell) bool {
    return cell.width != 0 and !cell.flags.invisible and (cell.len == 0 or (cell.len == 1 and cell.bytes[0] == ' '));
}

fn startsRun(cell: *const model.Cell) bool {
    return hasGlyph(cell) and boxes.drawn(cell.text()) == null;
}

fn sameRunKey(a: CellPaint, b: CellPaint) bool {
    return a.fg == b.fg and a.variant == b.variant and a.underline == b.underline and a.strike == b.strike and a.selected == b.selected;
}

fn badPair(prev: *const model.Cell, cell: *const model.Cell) bool {
    const a = prev.text();
    const b = cell.text();
    if (a.len != 1 or b.len != 1) return false;
    return switch (a[0]) {
        'f' => b[0] == 'i' or b[0] == 'l',
        's' => b[0] == 't',
        else => false,
    };
}

pub fn buildRuns(runs: *RowRuns, window: []const model.Cell, paints: []const CellPaint, first_col: usize, cursor_col: ?u16) void {
    runs.run_count = 0;
    runs.text_count = 0;
    var i: usize = 0;
    while (i < window.len) {
        while (i < window.len and !startsRun(&window[i])) i += 1;
        if (i == window.len) return;
        const first_text = runs.text_count;
        const key = paints[i];
        var key_len: usize = 1;
        var cursor_taken = false;
        var j = i;
        while (j < window.len) {
            const cell = &window[j];
            if (cell.width == 0) {
                j += 1;
                continue;
            }
            if (cursor_taken) break;
            if (cell.flags.invisible) break;
            if (boxes.drawn(cell.text()) != null) break;
            const col: u16 = @intCast(first_col + j);
            if (j > i) {
                if (cursor_col == col) break;
                if (!sameRunKey(paints[j], key)) break;
                if (badPair(&window[j - 1], cell)) break;
            }
            const text = if (isBlank(cell)) " " else cell.text();
            if (key_len + 1 + text.len > font.GlyphCache.max_run_key) break;
            runs.cols[runs.text_count] = col;
            runs.texts[runs.text_count] = text;
            runs.text_count += 1;
            key_len += 1 + text.len;
            if (cursor_col == col) cursor_taken = true;
            j += 1;
        }
        while (runs.text_count > first_text and std.mem.eql(u8, runs.texts[runs.text_count - 1], " ")) runs.text_count -= 1;
        runs.starts[runs.run_count] = @intCast(first_text);
        runs.counts[runs.run_count] = @intCast(runs.text_count - first_text);
        runs.variants[runs.run_count] = key.variant;
        runs.run_count += 1;
        i = j;
    }
}

fn fillPadding(painter: anytype, v: *const model.Viewport, cells: []const model.Cell, extend: pane_paint.Extend, edges: fit.Edges, x0: f32, y0: f32, cw: f32, ch: f32, clip: draw.FRect) !void {
    const end_row = @min(edges.bottom, cells.len / @max(v.cols, 1));
    if (edges.top >= end_row or edges.left >= edges.right or !extend.sides) return;
    const x_left = boxes.edge(x0, cw, edges.left);
    const x_right = boxes.edge(x0, cw, edges.right);
    const y_top = boxes.edge(y0, ch, edges.top);
    const y_bottom = boxes.edge(y0, ch, end_row);
    for (edges.top..end_row) |row| {
        const top = if (row == edges.top and extend.up) 0 else boxes.edge(y0, ch, row);
        const bottom = if (row + 1 == end_row and extend.down) clip.h else boxes.edge(y0, ch, row + 1);
        try strip(painter, 0, top, x_left, bottom - top, &cells[row * v.cols + edges.left]);
        try strip(painter, x_right, top, clip.w - x_right, bottom - top, &cells[row * v.cols + edges.right - 1]);
    }
    for (edges.left..edges.right) |col| {
        const left = boxes.edge(x0, cw, col);
        const w = boxes.edge(x0, cw, col + 1) - left;
        if (extend.up) try strip(painter, left, 0, w, y_top, &cells[@as(usize, edges.top) * v.cols + col]);
        if (extend.down) try strip(painter, left, y_bottom, w, clip.h - y_bottom, &cells[(@as(usize, end_row) - 1) * v.cols + col]);
    }
}

fn strip(painter: anytype, x: f32, y: f32, w: f32, h: f32, cell: *const model.Cell) !void {
    if (w > 0 and h > 0) try painter.fill(x, y, w, h, pane_paint.background(&painter.theme, cell), 255);
}

/// The frame's images in one layer, in its order (by z), clipped to the
/// drawn grid, so the pane's edge, the letterbox or a crop cuts them.
fn drawImages(painter: anytype, v: *const model.Viewport, placement: fit.Fit, layer: model.ImagePlacement.Layer, grid: *const draw.Rect, frame: *const draw.Rect) !void {
    var clipped = false;
    for (v.images) |p| {
        if (p.layer != layer) continue;
        const at = placement.imageRect(p, v.image_cell) orelse continue;
        if (!clipped) try painter.setClip(grid);
        clipped = true;
        const s = p.source;
        painter.drawImage(p.generation, at, .{ .x = @floatFromInt(s[0]), .y = @floatFromInt(s[1]), .w = @floatFromInt(s[2]), .h = @floatFromInt(s[3]) });
    }
    if (clipped) try painter.setClip(frame);
}

fn drawText(painter: anytype, pass: *const GlyphPass, cells: []const model.Cell, forced: ?*forced_palette.Nearest, text_colors: ColorsOptions, ligatures: bool, rows: [2]usize, cols: [2]usize, under_block: ?u32) !void {
    const v = pass.v;
    const c0 = cols[0];
    const c1 = cols[1];
    const cursor = pass.cursor;
    var row = rows[0];
    if (ligatures) {
        var runs = try RowRuns.init(painter.alloc, c1 - c0);
        defer runs.deinit(painter.alloc);
        const paints = try painter.alloc.alloc(CellPaint, c1 - c0);
        defer painter.alloc.free(paints);
        while (row < rows[1]) : (row += 1) {
            const row_base = row * v.cols;
            const window_start = row_base + c0;
            for (0..paints.len) |k| paints[k] = paintCell(painter, v, cells, window_start + k, forced, cursor, text_colors);
            const window = cells[window_start .. row_base + c1];
            const lead = c0 > 0 and cells[window_start].width == 0;
            const lead_paint = if (lead) paintCell(painter, v, cells, window_start - 1, forced, cursor, text_colors) else undefined;
            const cursor_col: ?u16 = if (cursorShown(v) and v.cursor_y == row) v.cursor_x else null;
            buildRuns(&runs, window, paints, c0, cursor_col);
            var run_i: usize = 0;
            var ci: usize = 0;
            var run_glyphs: []const font.quads.PositionedGlyph = &.{};
            var gi: usize = 0;
            var chunk_start = if (lead) window_start - 1 else window_start;
            while (chunk_start < row_base + c1) {
                const chunk_end = try prepareRowRuns(painter, cells, &runs, run_i, chunk_start, row_base, window_start, row_base + c1);
                try painter.ensureTexture();
                var index = chunk_start;
                while (index < chunk_end) : (index += 1) {
                    const col = index - row_base;
                    var paint = if (lead and col == c0 - 1) lead_paint else paints[col - c0];
                    if (under_block) |block| paint.fg = textOnBlock(painter, &cells[index], forced, block, text_colors);
                    var glyph: GlyphDraw = .cell;
                    if (ci < runs.text_count and runs.cols[ci] == col) {
                        if (runs.counts[run_i] > 1) {
                            if (ci == runs.starts[run_i]) {
                                run_glyphs = runs.slices[run_i];
                                gi = 0;
                            }
                            const sub_start = gi;
                            const wanted: u16 = @intCast(ci - runs.starts[run_i]);
                            while (gi < run_glyphs.len and run_glyphs[gi].cell == wanted) gi += 1;
                            glyph = .{ .run = .{ .glyphs = run_glyphs[sub_start..gi] } };
                        }
                        ci += 1;
                        if (ci == @as(usize, runs.starts[run_i]) + runs.counts[run_i]) run_i += 1;
                    }
                    try drawCell(painter, pass, cells, index, paint, glyph);
                }
                painter.flushGlyphs();
                chunk_start = chunk_end;
            }
        }
    } else {
        while (row < rows[1]) : (row += 1) {
            var start = row * v.cols + c0;
            if (c0 > 0 and cells[start].width == 0) start -= 1;
            const row_end = row * v.cols + c1;
            while (start < row_end) {
                const end = start + try prepareCells(painter, cells[start..row_end]);
                try painter.ensureTexture();
                for (start..end) |index| {
                    var paint = paintCell(painter, v, cells, index, forced, cursor, text_colors);
                    if (under_block) |block| paint.fg = textOnBlock(painter, &cells[index], forced, block, text_colors);
                    try drawCell(painter, pass, cells, index, paint, .cell);
                }
                painter.flushGlyphs();
                start = end;
            }
        }
    }
}

fn pixelRect(r: draw.FRect) draw.Rect {
    return .{
        .x = @intFromFloat(@round(r.x)),
        .y = @intFromFloat(@round(r.y)),
        .w = @intFromFloat(@round(r.x + r.w) - @round(r.x)),
        .h = @intFromFloat(@round(r.y + r.h) - @round(r.y)),
    };
}

pub fn drawViewport(painter: anytype, v: *const model.Viewport, placement: fit.Fit, framebuffer_w: u32, framebuffer_h: u32, cursor: CursorLook, text_colors: ColorsOptions, ligatures: bool, preedit: ?pane_paint.Preedit, link: ?links.Span, look: SelectionLook, padding: pane_paint.Extend) !Drawn {
    const m = painter.metrics();
    try painter.ensureTexture();
    const clip: draw.FRect = .{ .x = 0, .y = 0, .w = @floatFromInt(framebuffer_w), .h = @floatFromInt(framebuffer_h) };
    const clip_rect: draw.Rect = .{ .x = 0, .y = 0, .w = @intCast(framebuffer_w), .h = @intCast(framebuffer_h) };
    try painter.setClip(&clip_rect);
    const pane_bg = v.background_override orelse painter.theme.background;
    try painter.fill(clip.x, clip.y, clip.w, clip.h, pane_bg, 255);
    const cells = v.visibleCells();
    var forced: ?forced_palette.Nearest = if (text_colors.force_palette) .init(painter.theme.palette[0..16]) else null;
    const nearest: ?*forced_palette.Nearest = if (forced) |*table| table else null;
    const x0: f32 = @floatFromInt(placement.x);
    const y0: f32 = @floatFromInt(placement.y);
    const s = placement.scale;
    const cw: f32 = @as(f32, @floatFromInt(m.cell_w)) * s;
    const ch: f32 = @as(f32, @floatFromInt(m.cell_h)) * s;
    const cursor_h = @as(f32, @floatFromInt(m.font_h)) * s;
    const cursor_top = @as(f32, @floatFromInt(@divTrunc(@as(i32, m.cell_h) - @as(i32, m.font_h), 2))) * s;
    var pass = GlyphPass{ .v = v, .clip = clip, .x0 = x0, .y0 = y0, .cw = cw, .ch = ch, .s = s, .ascent = m.ascent, .cursor_h = cursor_h, .cursor_top = cursor_top, .cursor = cursor };
    try fillPadding(painter, v, cells, padding, placement.paddingEdges(), x0, y0, cw, ch, clip);
    const grid_rect = pixelRect(placement.drawn());
    // Ghostty's order: images under the cell backgrounds, which skip the
    // pane's own colour so these show through; under the text; over it.
    try drawImages(painter, v, placement, .below_background, &grid_rect, &clip_rect);
    const r0: usize = placement.first_row;
    const c0: usize = placement.first_col;
    const r1 = @min(r0 + placement.rows, @min(@as(usize, v.rows), cells.len / @max(@as(usize, v.cols), 1)));
    const c1 = @min(c0 + placement.cols, @as(usize, v.cols));
    var box: ?shine.Box = null;
    for (r0..r1) |row| {
        const y = v.visible_offset + @as(u32, @intCast(row));
        const span = selectedSpan(v, y);
        if (span) |sp| {
            const left = boxes.edge(x0, cw, sp[0]);
            const right = boxes.edge(x0, cw, @as(usize, sp[1]) + 1);
            const top = boxes.edge(y0, ch, row);
            const b = box orelse shine.Box{ .x = left, .y = top, .w = 0, .h = 0 };
            const x = @min(b.x, left);
            box = .{ .x = x, .y = b.y, .w = @max(b.x + b.w, right) - x, .h = boxes.edge(y0, ch, row + 1) - b.y };
        }
        var col = if (c0 > 0 and cells[row * v.cols + c0].width == 0) c0 - 1 else c0;
        while (col < c1) {
            const start = col;
            const bg = backgroundColor(painter, v, cells, row, col, nearest);
            col += @max(cells[row * v.cols + col].width, 1);
            while (col < c1 and backgroundColor(painter, v, cells, row, col, nearest) == bg)
                col += @max(cells[row * v.cols + col].width, 1);
            col = @min(col, c1);
            const left = boxes.edge(x0, cw, start);
            const top = boxes.edge(y0, ch, row);
            if (bg == pane_bg) continue;
            const w = boxes.edge(x0, cw, col) - left;
            const h = boxes.edge(y0, ch, row + 1) - top;
            if (span) |sp| if (look.rounded and start <= sp[1] and col > sp[0]) {
                const above = if (y > 0) selectedSpan(v, y - 1) else null;
                const below = selectedSpan(v, y + 1);
                const first = start <= sp[0];
                const last = col > sp[1];
                try roundedFill(painter, left, top, w, h, bg, corner_radius * painter.scale, .{ first and outer(sp[0], above), last and outer(sp[1], above), first and outer(sp[0], below), last and outer(sp[1], below) });
                continue;
            };
            try painter.fill(left, top, w, h, bg, 255);
        }
    }
    try drawImages(painter, v, placement, .below_text, &grid_rect, &clip_rect);
    const placed = placeCursor(painter, &pass, cells, nearest, .{ r0, r1 }, .{ c0, c1 });
    const glides_over_text = cursor.at != null and cursor.fillsCell();
    if (!glides_over_text) if (placed) |under_text| try drawCursor(painter, cursor, under_text);
    const frame: ?shine.Frame = if (look.shine_ms) |ms| if (box) |b| shine.at(ms, b, selectedCells(v)) else null else null;
    if (frame) |f| pass.glow = .{ box.?.x + box.?.w / 2, box.?.y + box.?.h / 2, f.scale };
    const text_rows: [2]usize = .{ r0, r1 };
    const text_cols: [2]usize = .{ c0, c1 };
    try drawText(painter, &pass, cells, nearest, text_colors, ligatures, text_rows, text_cols, null);
    if (glides_over_text) if (placed) |block| {
        try drawCursor(painter, cursor, block);
        const top = @max(@floor((block.box.y - y0) / ch), 0);
        const bottom = @ceil((block.box.y + block.box.h - y0) / ch);
        const covered_rows: [2]usize = .{ @max(r0, @as(usize, @intFromFloat(top))), @min(r1, @as(usize, @intFromFloat(bottom))) };
        try painter.setClip(&pixelRect(block.box));
        try drawText(painter, &pass, cells, nearest, text_colors, ligatures, covered_rows, text_cols, block.color);
        try painter.setClip(&clip_rect);
    };
    try drawImages(painter, v, placement, .above_text, &grid_rect, &clip_rect);
    if (link) |span| if (span.row >= r0 and span.row < r1) {
        // The link under the pointer while ctrl is held: a 1 px line in the
        // foreground colour, where an underline sits.
        const left = boxes.edge(x0, cw, span.x_start);
        try painter.fill(left, boxes.edge(y0, ch, span.row + 1) - @max(2.0 * s, 1.0), boxes.edge(x0, cw, span.x_end) - left, 1, painter.theme.foreground, 255);
    };
    // Find's matches in view, outlined in the palette's yellow.
    if (v.find) |*found| for (found.visible()) |sp| if (sp.y >= r0 and sp.y < r1) {
        const left = boxes.edge(x0, cw, sp.x_start);
        const top = boxes.edge(y0, ch, sp.y);
        try outline(painter, left, top, boxes.edge(x0, cw, sp.x_end) - left, boxes.edge(y0, ch, @as(usize, sp.y) + 1) - top, painter.theme.palette[3], stroke(painter, 1), 0);
    };
    if (frame) |f| {
        // The band, clipped to the selection's box, fading in toward its
        // middle and out after it.
        const b = box.?;
        const alpha: u8 = @intFromFloat(f.alpha * 255);
        const mid = (f.band_x0 + f.band_x1) / 2;
        try painter.setClip(&.{ .x = @intFromFloat(b.x), .y = @intFromFloat(b.y), .w = @intFromFloat(b.w), .h = @intFromFloat(b.h) });
        try painter.band(f.band_x0, mid, b.y, b.h, f.lean, 0, alpha);
        try painter.band(mid, f.band_x1, b.y, b.h, f.lean, alpha, 0);
        try painter.setClip(&clip_rect);
    }
    if (preedit) |held| if (v.cursor_y >= r0 and v.cursor_y < r1) try drawPreedit(painter, &pass, v.cursor_y, held, v.cursor_override);
    try painter.setClip(null);
    return .{ .cells = (r1 -| r0) * (c1 -| c0), .cursor = placed };
}

/// How many cells the selection holds, on screen or not.
fn selectedCells(v: *const model.Viewport) u64 {
    const sel = v.selection orelse return 0;
    if (sel.rectangle) return (@as(u64, @max(sel.start.x, sel.end.x)) - @min(sel.start.x, sel.end.x) + 1) * (@as(u64, @max(sel.start.y, sel.end.y)) - @min(sel.start.y, sel.end.y) + 1);
    const a = @as(u64, sel.start.y) * v.cols + sel.start.x;
    const b = @as(u64, sel.end.y) * v.cols + sel.end.x;
    return @max(a, b) - @min(a, b) + 1;
}

/// The input method's preedit over the cursor's row: each cell on the
/// theme's background, its text in the foreground and underlined, and a bar
/// cursor where the method's cursor is.
fn drawPreedit(painter: anytype, pass: *const GlyphPass, row: usize, preedit: pane_paint.Preedit, cursor_override: ?u24) !void {
    const fg = painter.theme.foreground;
    const bg = painter.theme.background;
    const y = boxes.edge(pass.y0, pass.ch, row);
    const height = boxes.edge(pass.y0, pass.ch, row + 1) - y;
    for (preedit.cells) |cell| {
        const x = boxes.edge(pass.x0, pass.cw, cell.col);
        const width = boxes.edge(pass.x0, pass.cw, @as(usize, cell.col) + cell.width) - x;
        try painter.fill(x, y, width, height, bg, 255);
        try painter.prepareGlyphs(cell.text, .regular);
        try painter.ensureTexture();
        try painter.preparedGlyphs(cell.text, .regular, x, y + @as(f32, @floatFromInt(pass.ascent)) * pass.s, fg, pass.clip, pass.s);
        try painter.fill(x, y + height - @max(2.0 * pass.s, 1.0), width, 1, fg, 255);
    }
    const color = cursor_override orelse painter.theme.cursor.resolve(fg, bg);
    try fillCursor(painter, pass.cursor, boxes.edge(pass.x0, pass.cw, preedit.cursor), y + pass.cursor_top, stroke(painter, pass.cursor.thickness.px()), pass.cursor_h, color);
}

test "while bold is bright, bold text in colours 0-7 is drawn in 8-15, its letter and its reverse-video background alike" {
    var painting: test_render.Painting = undefined;
    try painting.open(std.testing.allocator);
    defer painting.close();
    painting.painter.theme.bold_bright = true;
    const palette = painting.painter.theme.palette;
    var row: [3]model.Cell = @splat(test_render.testCell('A', .default));
    for (&row) |*cell| cell.fg = .{ .palette = 1 };
    row[0].flags = .{ .bold = true };
    row[1].flags = .{ .bold = true, .inverse = true };
    const v: model.Viewport = .{ .cols = 3, .rows = 1, .buffer_len = 1, .buffer_cells = &row, .cursor_visible = false };
    var letters: [3]u32 = undefined;
    var drawn: usize = 0;
    var bright_fills: usize = 0;
    for (try painting.frame(&v, 1, .{})) |call| if (call == .quad) {
        if (call.quad.uv[0] < 0) {
            bright_fills += @intFromBool(call.quad.color == palette[9]);
            continue;
        }
        letters[drawn] = call.quad.color;
        drawn += 1;
    };
    try std.testing.expectEqualSlices(u32, &.{ palette[9], painting.painter.theme.background, palette[1] }, letters[0..drawn]);
    try std.testing.expectEqual(@as(usize, 1), bright_fills);
}

test "the cursor draws under its letter: a bar and an underline as wide as the thickness at the display's scale and at least 1 px, rounded or square, an unfocused pane's as an unbroken outline of that width, blinking or not, only a focused block inverts its letter, or as it glides the part of each letter it covers, a double-width letter cut at the pane's left keeps its cursor, and the composing text's cursor has the same thickness and corners" {
    const green = 0x00ff00;
    var painting: test_render.Painting = undefined;
    try painting.open(std.testing.allocator);
    defer painting.close();
    const painter = &painting.painter;
    var row = [_]model.Cell{ test_render.testCell(' ', .default), test_render.testCell('A', .default), test_render.testCell(' ', .default) };
    const v: model.Viewport = .{ .cols = 3, .rows = 1, .buffer_len = 1, .buffer_cells = &row, .cursor_x = 1, .cursor_override = green };

    const strokes = [_]struct { scale: f32, quarters: u16, px: f32 }{
        .{ .scale = 1, .quarters = 2, .px = 1 },
        .{ .scale = 1, .quarters = 4, .px = 1 },
        .{ .scale = 1, .quarters = 6, .px = 2 },
        .{ .scale = 1, .quarters = 12, .px = 3 },
        .{ .scale = 2, .quarters = 2, .px = 1 },
        .{ .scale = 2, .quarters = 4, .px = 2 },
        .{ .scale = 2, .quarters = 12, .px = 6 },
    };
    for (strokes) |case| for ([_]model.CursorShape{ .bar, .underline }) |shape| {
        const calls = try painting.frame(&v, case.scale, .{ .shape = shape, .thickness = .{ .quarters = case.quarters } });
        const m = painter.metrics();
        const left: f32 = @floatFromInt(m.cell_w);
        const top: f32 = @floatFromInt((m.cell_h - m.font_h) / 2);
        const bottom = top + @as(f32, @floatFromInt(m.font_h));
        const want: [4]f32 = if (shape == .bar) .{ left, top, left + case.px, bottom } else .{ left, bottom - case.px, 2 * left, bottom };
        try test_render.expectOneFill(calls, green, want);
    };

    const looks = [_]struct { focused: bool, lit: bool, shape: model.CursorShape, at: ?[2]f32 = null, drawn: bool, letter: u24 }{
        .{ .focused = true, .lit = true, .shape = .block, .drawn = true, .letter = painter.theme.background },
        .{ .focused = true, .lit = false, .shape = .block, .drawn = false, .letter = painter.theme.foreground },
        .{ .focused = true, .lit = true, .shape = .bar, .drawn = true, .letter = painter.theme.foreground },
        .{ .focused = true, .lit = true, .shape = .bar, .at = .{ 0.25, 0 }, .drawn = true, .letter = painter.theme.foreground },
        .{ .focused = true, .lit = true, .shape = .block, .at = .{ 0.25, 0 }, .drawn = true, .letter = painter.theme.background },
        .{ .focused = false, .lit = true, .shape = .block, .drawn = true, .letter = painter.theme.foreground },
        .{ .focused = false, .lit = false, .shape = .block, .drawn = true, .letter = painter.theme.foreground },
    };
    for (looks) |case| {
        const calls = try painting.frame(&v, 1, .{ .focused = case.focused, .lit = case.lit, .shape = case.shape, .at = case.at });
        var last_of_cursor: ?usize = null;
        var left: f32 = std.math.inf(f32);
        var letter: ?usize = null;
        for (calls, 0..) |call, i| if (call == .quad) {
            if (call.quad.color == green) {
                last_of_cursor = i;
                left = @min(left, call.quad.rect[0]);
            }
            if (call.quad.uv[0] >= 0) letter = i;
        };
        try std.testing.expectEqual(case.drawn, last_of_cursor != null);
        if (last_of_cursor) |at| {
            const col = if (case.at) |gliding| gliding[0] else 1;
            try std.testing.expect(at < letter.?);
            try std.testing.expectEqual(@round(col * @as(f32, @floatFromInt(painter.metrics().cell_w))), left);
        }
        try std.testing.expectEqual(@as(u32, case.letter), calls[letter.?].quad.color);
    }

    var letters: [6]model.Cell = @splat(test_render.testCell('A', .default));
    const cursor_in_text_color: model.Viewport = .{ .cols = 3, .rows = 2, .buffer_len = 2, .buffer_cells = &letters, .cursor_x = 2, .cursor_y = 1 };
    for ([_]struct { at: [2]f32, covered_rows: usize }{
        .{ .at = .{ 0.5, 1 }, .covered_rows = 1 },
        .{ .at = .{ 2, 0.5 }, .covered_rows = 2 },
    }) |glide| for ([_]bool{ false, true }) |ligatures| {
        painter.ligatures = ligatures;
        const calls = try painting.frame(&cursor_in_text_color, 1, .{ .at = glide.at });
        const m = painter.metrics();
        const cell_w: f32 = @floatFromInt(m.cell_w);
        const cell_h: f32 = @floatFromInt(m.cell_h);
        const block: draw.Rect = .{
            .x = @intFromFloat(@round(glide.at[0] * cell_w)),
            .y = @as(i32, @intFromFloat(@round(glide.at[1] * cell_h))) + (m.cell_h - m.font_h) / 2,
            .w = m.cell_w,
            .h = m.font_h,
        };
        var block_drawn = false;
        var redrawn: usize = 0;
        var last: usize = 0;
        for (calls, 0..) |call, i| if (call == .quad) {
            if (call.quad.uv[0] < 0) {
                block_drawn = block_drawn or call.quad.color == painter.theme.foreground;
                continue;
            }
            try std.testing.expectEqual(@as(u32, if (block_drawn) painter.theme.background else painter.theme.foreground), call.quad.color);
            if (!block_drawn) continue;
            try std.testing.expectEqual(@as(?draw.Rect, block), test_render.clipBy(calls, i, false));
            redrawn += 1;
            last = i;
        };
        try std.testing.expectEqual(glide.covered_rows * 3, redrawn);
        try std.testing.expectEqual(@as(?draw.Rect, .{ .x = 0, .y = 0, .w = 3 * m.cell_w, .h = 2 * m.cell_h }), test_render.clipBy(calls, last, true));
    };
    painter.ligatures = false;

    const corners = [_]struct { scale: f32 = 1, quarters: u16 = 4, rounded: bool = true, focused: bool = false, corner: []const []const u8 }{
        .{ .rounded = false, .corner = &.{ "####", "#...", "#..." } },
        .{ .corner = &.{ ".###", "#...", "#..." } },
        .{ .quarters = 12, .corner = &.{ ".###", "####", "####", "###.", "###." } },
        .{ .scale = 2, .quarters = 2, .corner = &.{ "....###", "..##...", ".#.....", ".#.....", "#......", "#......", "#......" } },
        .{ .scale = 2, .quarters = 12, .corner = &.{ "....###", "..#####", ".######", ".######", "#######", "#######", "######.", "######." } },
        .{ .focused = true, .rounded = false, .corner = &.{ "####", "####" } },
        .{ .focused = true, .corner = &.{ ".###", "####", "####" } },
        .{ .scale = 2, .focused = true, .corner = &.{ "....###", "..#####", ".######", ".######", "#######" } },
    };
    for (corners, 0..) |case, n| {
        const calls = try painting.frame(&v, case.scale, .{ .focused = case.focused, .rounded = case.rounded, .thickness = .{ .quarters = case.quarters } });
        const m = painter.metrics();
        const left: usize = m.cell_w;
        const top: usize = (m.cell_h - m.font_h) / 2;
        for (case.corner, 0..) |pixels, down| for (pixels, 0..) |pixel, in| {
            errdefer std.debug.print("corner {d}, pixel {d},{d}\n", .{ n, in, down });
            for ([_]usize{ left + in, left + m.cell_w - 1 - in }) |x| for ([_]usize{ top + down, top + m.font_h - 1 - down }) |y| {
                try std.testing.expectEqual(pixel == '#', test_render.filled(calls, green, @floatFromInt(x), @floatFromInt(y)));
            };
        };
    }

    var wide = [_]model.Cell{ test_render.testCell('W', .default), test_render.testCell(' ', .default), test_render.testCell(' ', .default) };
    wide[0].width = 2;
    wide[1].width = 0;
    const on_wide: model.Viewport = .{ .cols = 3, .rows = 1, .buffer_len = 1, .buffer_cells = &wide, .cursor_override = green };
    painting.cols_cut_at_left = 1;
    const cut = try painting.frame(&on_wide, 1, .{});
    const m = painter.metrics();
    const cell_w: f32 = @floatFromInt(m.cell_w);
    const top: f32 = @floatFromInt((m.cell_h - m.font_h) / 2);
    const bottom = top + @as(f32, @floatFromInt(m.font_h));
    try test_render.expectOneFill(cut, green, .{ -cell_w, top, cell_w, bottom });
    painting.cols_cut_at_left = 0;

    var composed: [1]pane_paint.Cell = undefined;
    painting.preedit = pane_paint.preeditCells("a", 1, 1, 3, &composed);
    const composing: model.Viewport = .{ .cols = 3, .rows = 1, .buffer_len = 1, .buffer_cells = &row, .cursor_visible = false, .cursor_override = green };
    try test_render.expectOneFill(try painting.frame(&composing, 1, .{ .thickness = .{ .quarters = 12 } }), green, .{ 2 * cell_w, top, 2 * cell_w + 3, bottom });
    const rounded = try painting.frame(&composing, 2, .{ .thickness = .{ .quarters = 12 }, .rounded = true });
    const doubled = painter.metrics();
    const corner: [2]f32 = .{ @floatFromInt(2 * doubled.cell_w), @floatFromInt((doubled.cell_h - doubled.font_h) / 2) };
    try std.testing.expect(!test_render.filled(rounded, green, corner[0], corner[1]));
    try std.testing.expect(test_render.filled(rounded, green, corner[0] + 1, corner[1]));
}

test "a frame's images draw in their layers: under the cell backgrounds, between them and the text, and over the text and the cursor, each clipped to the drawn grid, a painter made again at scale 2 keeps the pane's own font size, and a pane of more than 65,535 cells before its last row pads from that row" {
    const a = std.testing.allocator;
    const families = [_][:0]const u8{"monospace"};
    var sets: font.Cache = .{ .alloc = a };
    defer sets.deinit();
    var fonts = try sets.acquire(13, &families, .{});
    defer fonts.release();
    const recording = try test_render.RecordingSurface.init(a);
    defer recording.deinit();
    var painter = try @import("terminal.zig").Painter(*test_render.RecordingSurface).init(a, recording, &fonts);
    defer painter.deinit();
    const m = painter.metrics();
    var row = [_]model.Cell{ test_render.testCell(' ', .{ .rgb = 0xff0000 }), test_render.testCell('A', .{ .rgb = 0xff0000 }), test_render.testCell(' ', .default), test_render.testCell(' ', .default) };
    var images: [3]model.ImagePlacement = undefined;
    for (&images, [_]model.ImagePlacement.Layer{ .below_background, .below_text, .above_text }, 1..) |*image, layer, generation|
        image.* = .{ .image_id = 1, .generation = generation, .layer = layer, .z = 0, .col = 0, .row = 0, .offset_x = 0, .offset_y = 0, .width = @as(u32, m.cell_w) * 5, .height = m.cell_h, .source = .{ 0, 0, 1, 1 } };
    const v: model.Viewport = .{ .cols = 4, .rows = 1, .buffer_len = 1, .buffer_cells = &row, .cursor_x = 2, .cursor_override = 0x00ff00, .images = &images, .image_cell = .{ m.cell_w, m.cell_h } };
    const fw = @as(u32, m.cell_w) * 6;
    const fh = @as(u32, m.cell_h) * 2;
    _ = try painter.render(&v, fit.natural(4, 1, m.cell_w, m.cell_h, fw, fh), fw, fh, 13, 1, .{}, .{}, null, null, .{}, .{});
    // Where each image was drawn, and the first and last red cell, glyph and
    // cursor quads; a glyph samples the atlas, a fill doesn't.
    var at: [3]usize = undefined;
    var red: [2]?usize = .{ null, null };
    var glyph: [2]?usize = .{ null, null };
    var cursor: ?usize = null;
    var reds: usize = 0;
    var images_drawn: usize = 0;
    for (recording.calls.items, 0..) |call, i| switch (call) {
        .image => |generation| {
            at[@intCast(generation - 1)] = i;
            images_drawn += 1;
        },
        .quad => |q| {
            reds += @intFromBool(q.color == 0xff0000);
            if (q.color == 0xff0000) red = .{ red[0] orelse i, i };
            if (q.uv[0] >= 0) glyph = .{ glyph[0] orelse i, i };
            if (q.color == 0x00ff00) cursor = i;
        },
        .clip => {},
    };
    try std.testing.expectEqual(@as(usize, 3), images_drawn);
    try std.testing.expectEqual(@as(usize, 1), reds);
    try std.testing.expect(at[0] > 0 and at[0] < red[0].?);
    try std.testing.expect(at[1] > red[1].? and at[1] < glyph[0].?);
    try std.testing.expect(at[2] > glyph[1].? and at[2] > cursor.?);
    // Each is drawn under the clip of the drawn grid, which cuts it at the
    // grid's right edge, and the frame's clip is back after its layer.
    const grid: draw.Rect = .{ .x = 0, .y = 0, .w = @intCast(@as(u32, m.cell_w) * 4), .h = @intCast(m.cell_h) };
    const frame: draw.Rect = .{ .x = 0, .y = 0, .w = @intCast(fw), .h = @intCast(fh) };
    for (at) |i| {
        try std.testing.expectEqual(@as(?draw.Rect, grid), test_render.clipBy(recording.calls.items, i, false));
        try std.testing.expectEqual(@as(?draw.Rect, frame), test_render.clipBy(recording.calls.items, i, true));
    }
    // At scale 2 the painter takes the pane's size scaled. A painter made
    // again, as at the area's next realize, is given the pane's size, not
    // the set's, so it asks for the same set: one open, not two.
    try painter.setScale(13, 2);
    const scaled = fonts.set;
    try std.testing.expectEqual(@as(u16, 26), scaled.primary().pixels);
    painter.deinit();
    painter = try @import("terminal.zig").Painter(*test_render.RecordingSurface).init(a, recording, &fonts);
    try painter.setScale(13, 2);
    try std.testing.expectEqual(scaled, fonts.set);
    const wide = 545;
    const tall = 140;
    const many = try a.alloc(model.Cell, wide * tall);
    defer a.free(many);
    @memset(many, test_render.testCell(' ', .default));
    many[wide * tall - 1] = test_render.testCell(' ', .{ .rgb = 0x0000ff });
    const large: model.Viewport = .{ .cols = wide, .rows = tall, .buffer_len = tall, .buffer_cells = many };
    recording.calls.clearRetainingCapacity();
    try fillPadding(&painter, &large, many, .{ .sides = true, .up = true, .down = true }, .{ .left = 0, .top = tall - 1, .right = wide, .bottom = tall }, 1, 1, 1, 1, .{ .x = 0, .y = 0, .w = wide + 2, .h = tall + 2 });
    var blues: usize = 0;
    for (recording.calls.items) |call| blues += @intFromBool(call == .quad and call.quad.color == 0x0000ff);
    try std.testing.expectEqual(@as(usize, 3), blues);
}
