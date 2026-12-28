//! How a terminal's grid fits its pane: padding, anchoring, scale, letterbox, crop, where its rows sit while the pane's new size is on its way, the cell under a point, and where an image lands.
const std = @import("std");
const model = @import("model.zig");
const test_term = @import("test_term.zig");

pub const Cell = struct { col: u16 = 0, row: u16 = 0 };

pub const Edges = struct { left: u16, top: u16, right: u16, bottom: u16 };

pub const min_cell_height = 10;

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

pub fn floorCellHeight(scale_factor: u32) u32 {
    return min_cell_height * @max(scale_factor, 1);
}

pub const Fit = struct {
    mode: Mode,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    scale: f32,
    first_col: u16,
    first_row: u16,
    cols: u16,
    rows: u16,
    grid_cols: u16,
    grid_rows: u16,
    cell_w: u32,
    cell_h: u32,

    /// A frame point from the grid's top left, in the grid's own pixels
    /// (before the fit's scale).
    pub fn gridPoint(self: Fit, x: f64, y: f64) [2]f64 {
        return .{ (x - @as(f64, @floatFromInt(self.x))) / self.scale, (y - @as(f64, @floatFromInt(self.y))) / self.scale };
    }

    /// A frame point from the grid's top left in the engine's pixels: the
    /// grid's own pixel scaled by the engine's cell over the pane's, which
    /// differ while another client sizes the block. The grid's own pixel
    /// while the engine's cell is unknown.
    pub fn enginePoint(self: Fit, x: f64, y: f64, engine_cell: [2]u32) [2]f64 {
        const point = self.gridPoint(x, y);
        if (engine_cell[0] == 0 or engine_cell[1] == 0) return point;
        return .{
            point[0] * @as(f64, @floatFromInt(engine_cell[0])) / @as(f64, @floatFromInt(self.cell_w)),
            point[1] * @as(f64, @floatFromInt(engine_cell[1])) / @as(f64, @floatFromInt(self.cell_h)),
        };
    }

    pub fn cellAt(self: Fit, x: f64, y: f64) ?Cell {
        if (x < 0 or y < 0) return null;
        const col = @floor((x - @as(f64, @floatFromInt(self.x))) / (@as(f64, @floatFromInt(self.cell_w)) * self.scale));
        const row = @floor((y - @as(f64, @floatFromInt(self.y))) / (@as(f64, @floatFromInt(self.cell_h)) * self.scale));
        if (col < 0 or row < 0 or col >= self.grid_cols or row >= self.grid_rows) return null;
        return .{ .col = @intFromFloat(col), .row = @intFromFloat(row) };
    }

    /// The drawn grid, the cells the pane shows, in device pixels.
    pub fn drawn(self: Fit) Rect {
        const cw = @as(f32, @floatFromInt(self.cell_w)) * self.scale;
        const ch = @as(f32, @floatFromInt(self.cell_h)) * self.scale;
        return .{
            .x = @as(f32, @floatFromInt(self.x)) + @as(f32, @floatFromInt(self.first_col)) * cw,
            .y = @as(f32, @floatFromInt(self.y)) + @as(f32, @floatFromInt(self.first_row)) * ch,
            .w = @as(f32, @floatFromInt(self.cols)) * cw,
            .h = @as(f32, @floatFromInt(self.rows)) * ch,
        };
    }

    pub fn paddingEdges(self: Fit) Edges {
        if (self.mode == .fitted) return .{ .left = 0, .top = 0, .right = self.grid_cols, .bottom = self.grid_rows };
        return .{ .left = self.first_col, .top = self.first_row, .right = self.first_col + self.cols, .bottom = self.first_row + self.rows };
    }

    /// Where a placement lands, in the pane's device pixels: from its cell's
    /// corner on the grid, its engine pixels scaled by the pane's cell over
    /// the engine's, so it keeps its size against the text whoever sized the
    /// block. Null when none of it is on the drawn grid, or the engine's cell
    /// is unknown.
    pub fn imageRect(self: Fit, p: model.ImagePlacement, engine_cell: [2]u32) ?Rect {
        if (engine_cell[0] == 0 or engine_cell[1] == 0) return null;
        const cw = @as(f32, @floatFromInt(self.cell_w)) * self.scale;
        const ch = @as(f32, @floatFromInt(self.cell_h)) * self.scale;
        const kx = cw / @as(f32, @floatFromInt(engine_cell[0]));
        const ky = ch / @as(f32, @floatFromInt(engine_cell[1]));
        const dst: Rect = .{
            .x = @as(f32, @floatFromInt(self.x)) + @as(f32, @floatFromInt(p.col)) * cw + @as(f32, @floatFromInt(p.offset_x)) * kx,
            .y = @as(f32, @floatFromInt(self.y)) + @as(f32, @floatFromInt(p.row)) * ch + @as(f32, @floatFromInt(p.offset_y)) * ky,
            .w = @as(f32, @floatFromInt(p.width)) * kx,
            .h = @as(f32, @floatFromInt(p.height)) * ky,
        };
        const grid = self.drawn();
        if (dst.x >= grid.x + grid.w or dst.y >= grid.y + grid.h or dst.x + dst.w <= grid.x or dst.y + dst.h <= grid.y) return null;
        return dst;
    }
};

pub const Mode = enum { own, fitted };

/// The pane's padding in frame pixels: x left and right of the text, y
/// below it, and above it too with no pane header there. Bottom
/// anchoring puts the leftover height above the text.
pub const Pad = struct { x: u32 = 0, y: u32 = 0, header: bool = true, bottom: bool = false };

/// The frame inside the padding, its top's offset and size.
fn inner(frame_w: u32, frame_h: u32, pad: Pad) [3]u32 {
    const top = if (pad.header) 0 else pad.y;
    return .{ top, frame_w -| 2 * pad.x, frame_h -| pad.y -| top };
}

/// The grid a frame holds inside its padding: the size the pane asks of rex.
pub fn cellsIn(frame_w: u32, frame_h: u32, cell_w: u32, cell_h: u32, pad: Pad) [2]u16 {
    const in = inner(frame_w, frame_h, pad);
    return .{ @intCast(@max(in[1] / cell_w, 1)), @intCast(@max(in[2] / cell_h, 1)) };
}

fn cropAnchor(cursor: Cell, live: bool, cursor_visible: bool) Cell {
    if (live and cursor_visible) return cursor;
    return .{ .col = cursor.col, .row = 0 };
}

pub fn natural(cols: u16, rows: u16, cell_w: u32, cell_h: u32, frame_w: u32, frame_h: u32) Fit {
    return .{
        .mode = .own,
        .x = 0,
        .y = 0,
        .w = @intCast(@as(u64, cols) * cell_w),
        .h = @intCast(@as(u64, rows) * cell_h),
        .scale = 1,
        .first_col = 0,
        .first_row = 0,
        .cols = lastCell(frame_w, 0, cell_w, 1, cols),
        .rows = lastCell(frame_h, 0, cell_h, 1, rows),
        .grid_cols = cols,
        .grid_rows = rows,
        .cell_w = cell_w,
        .cell_h = cell_h,
    };
}

pub fn compute(
    frame_w: u32,
    frame_h: u32,
    grid_cols: u16,
    grid_rows: u16,
    cell_w: u32,
    cell_h: u32,
    floor_cell_h: u32,
    anchor: Cell,
) ?Fit {
    if (frame_w == 0 or frame_h == 0 or grid_cols == 0 or grid_rows == 0 or cell_w == 0 or cell_h == 0) return null;
    const grid_w: f64 = @as(f64, @floatFromInt(grid_cols)) * @as(f64, @floatFromInt(cell_w));
    const grid_h: f64 = @as(f64, @floatFromInt(grid_rows)) * @as(f64, @floatFromInt(cell_h));
    const to_fit = @min(@as(f64, @floatFromInt(frame_w)) / grid_w, @as(f64, @floatFromInt(frame_h)) / grid_h);
    const floor = @as(f64, @floatFromInt(@min(floor_cell_h, cell_h))) / @as(f64, @floatFromInt(cell_h));
    const scale: f32 = @floatCast(if (to_fit < floor) floor else @min(to_fit, 1.0));
    const s: f64 = scale;
    const w: u32 = @intFromFloat(@round(grid_w * s));
    const h: u32 = @intFromFloat(@round(grid_h * s));
    var fit = natural(grid_cols, grid_rows, cell_w, cell_h, frame_w, frame_h);
    fit.mode = .fitted;
    fit.x = axis(frame_w, w, anchor.col, cell_w, s);
    fit.y = axis(frame_h, h, anchor.row, cell_h, s);
    fit.w = w;
    fit.h = h;
    fit.scale = scale;
    fit.first_col = firstCell(fit.x, cell_w, s);
    fit.first_row = firstCell(fit.y, cell_h, s);
    fit.cols = lastCell(frame_w, fit.x, cell_w, s, grid_cols) -| fit.first_col;
    fit.rows = lastCell(frame_h, fit.y, cell_h, s, grid_rows) -| fit.first_row;
    return fit;
}

pub fn placement(
    frame_w: u32,
    frame_h: u32,
    grid_cols: u16,
    grid_rows: u16,
    cell_w: u32,
    cell_h: u32,
    scale_factor: u32,
    cursor: Cell,
    live: bool,
    cursor_visible: bool,
    pad: Pad,
) Fit {
    const in = inner(frame_w, frame_h, pad);
    const own = std.mem.eql(u16, &cellsIn(frame_w, frame_h, cell_w, cell_h, pad), &.{ grid_cols, grid_rows });
    const anchor = cropAnchor(cursor, live, cursor_visible);
    const anchored: Cell = .{ .col = @min(anchor.col, grid_cols -| 1), .row = @min(anchor.row, grid_rows -| 1) };
    var fit = (if (own) null else compute(in[1], in[2], grid_cols, grid_rows, cell_w, cell_h, floorCellHeight(scale_factor), anchored)) orelse
        natural(grid_cols, grid_rows, cell_w, cell_h, in[1], in[2]);
    if (pad.bottom and fit.h <= in[2]) fit.y = @intCast(in[2] - fit.h);
    fit.x += @intCast(pad.x);
    fit.y += @intCast(in[0]);
    return fit;
}

pub fn rowShift(v: *const model.Viewport, rows: u16) i32 {
    const added = @as(i32, rows) - v.rows;
    if (added <= 0) return @min(0, @as(i32, rows) - 1 - v.kept_row);
    if (v.active_cursor_y + 1 < v.rows) return 0;
    return @intCast(@min(v.visible_offset, @as(u32, @intCast(added))));
}

pub fn pendingPlacement(frame_w: u32, frame_h: u32, v: *const model.Viewport, cell_w: u32, cell_h: u32, pad: Pad) Fit {
    const in = inner(frame_w, frame_h, pad);
    const asked = cellsIn(frame_w, frame_h, cell_w, cell_h, pad);
    const shift = rowShift(v, asked[1]);
    var fit = natural(v.cols, v.rows, cell_w, cell_h, in[1], in[2]);
    const asked_h = @as(u32, asked[1]) * cell_h;
    const top: i32 = if (pad.bottom and asked_h <= in[2]) @intCast(in[2] - asked_h) else 0;
    fit.x = @intCast(pad.x);
    fit.y = top + shift * @as(i32, @intCast(cell_h)) + @as(i32, @intCast(in[0]));
    fit.first_row = @intCast(@max(-shift, 0));
    fit.cols = @min(v.cols, asked[0]);
    fit.rows = @intCast(@max(@min(@as(i32, v.rows), asked[1] - shift) - fit.first_row, 0));
    return fit;
}

fn axis(frame: u32, drawn: u32, anchor_cell: u16, cell: u32, s: f64) i32 {
    if (drawn <= frame) return @intCast((frame - drawn) / 2);
    const anchor_centre = (@as(f64, @floatFromInt(anchor_cell)) + 0.5) * @as(f64, @floatFromInt(cell)) * s;
    const view = std.math.clamp(anchor_centre - @as(f64, @floatFromInt(frame)) / 2, 0, @as(f64, @floatFromInt(drawn - frame)));
    return -@as(i32, @intFromFloat(@round(view)));
}

fn firstCell(origin: i32, cell: u32, s: f64) u16 {
    if (origin >= 0) return 0;
    return @intCast(@max(0, @as(i64, @intFromFloat(@floor(@as(f64, @floatFromInt(-origin)) / (@as(f64, @floatFromInt(cell)) * s))))));
}

fn lastCell(frame: u32, origin: i32, cell: u32, s: f64, grid: u16) u16 {
    const cells = @ceil(@as(f64, @floatFromInt(@as(i64, frame) - origin)) / (@as(f64, @floatFromInt(cell)) * s));
    return @intCast(@min(@as(i64, @intFromFloat(@max(cells, 0))), grid));
}

test "a natural placement's window names the cells the frame shows" {
    const clipped = natural(90, 40, 8, 16, 404, 320);
    try test_term.expectWindow(clipped, 0, 0, 51, 20);
    const letterboxed = natural(25, 10, 8, 16, 400, 300);
    try test_term.expectWindow(letterboxed, 0, 0, 25, 10);
}

test "compute fits a grid into the frame: at scale 1 when it is the frame's size or smaller, centred, shrunk onto the frame when larger, and past the floor cropped round the cursor's cell, its padding still facing the whole grid's edges" {
    const Probe = struct { at: [2]f64, grid: [2]f64, cell: Cell };
    const Row = struct {
        name: []const u8,
        frame: [2]u32,
        grid: [2]u16,
        floor: u32,
        cursor: Cell = .{},
        scale: f32,
        at: [2]i32,
        size: [2]u32,
        first: [2]u16 = .{ 0, 0 },
        cells: [2]u16,
        // The cursor's cell, drawn at the scale, lies in the frame.
        in_frame: bool = false,
        // A frame point is the grid's own pixel before the scale, and in this cell.
        probe: ?Probe = null,
    };
    const rows = [_]Row{
        .{ .name = "exactly the frame's size", .frame = .{ 400, 320 }, .grid = .{ 50, 20 }, .floor = 10, .scale = 1.0, .at = .{ 0, 0 }, .size = .{ 400, 320 }, .cells = .{ 50, 20 } },
        .{ .name = "one col larger", .frame = .{ 400, 320 }, .grid = .{ 51, 20 }, .floor = 10, .scale = 400.0 / 408.0, .at = .{ 0, 3 }, .size = .{ 400, 314 }, .cells = .{ 51, 20 } },
        .{ .name = "one row larger", .frame = .{ 400, 320 }, .grid = .{ 50, 21 }, .floor = 10, .scale = 320.0 / 336.0, .at = .{ 9, 0 }, .size = .{ 381, 320 }, .cells = .{ 50, 21 } },
        .{ .name = "one col smaller", .frame = .{ 400, 320 }, .grid = .{ 49, 20 }, .floor = 10, .scale = 1.0, .at = .{ 4, 0 }, .size = .{ 392, 320 }, .cells = .{ 49, 20 } },
        .{ .name = "one row smaller", .frame = .{ 400, 320 }, .grid = .{ 50, 19 }, .floor = 10, .scale = 1.0, .at = .{ 0, 8 }, .size = .{ 400, 304 }, .cells = .{ 50, 19 } },
        .{ .name = "much larger, centred on the free axis", .frame = .{ 400, 300 }, .grid = .{ 100, 50 }, .floor = 4, .scale = 0.375, .at = .{ 50, 0 }, .size = .{ 300, 300 }, .cells = .{ 100, 50 }, .probe = .{ .at = .{ 80, 12 }, .grid = .{ 80, 32 }, .cell = .{ .col = 10, .row = 2 } } },
        .{ .name = "smaller, centred on both axes", .frame = .{ 400, 300 }, .grid = .{ 25, 10 }, .floor = 10, .scale = 1.0, .at = .{ 100, 70 }, .size = .{ 200, 160 }, .cells = .{ 25, 10 } },
        .{ .name = "extremely wide", .frame = .{ 400, 300 }, .grid = .{ 400, 1 }, .floor = 2, .scale = 0.125, .at = .{ 0, 149 }, .size = .{ 400, 2 }, .cells = .{ 400, 1 } },
        .{ .name = "extremely tall", .frame = .{ 400, 300 }, .grid = .{ 2, 100 }, .floor = 2, .scale = 0.1875, .at = .{ 198, 0 }, .size = .{ 3, 300 }, .cells = .{ 2, 100 } },
        .{ .name = "past the floor, cursor at the top left", .frame = .{ 400, 300 }, .grid = .{ 200, 50 }, .floor = 8, .cursor = .{ .col = 0, .row = 0 }, .scale = 0.5, .at = .{ 0, 0 }, .size = .{ 800, 400 }, .cells = .{ 100, 38 }, .in_frame = true },
        .{ .name = "past the floor, cursor at the top right", .frame = .{ 400, 300 }, .grid = .{ 200, 50 }, .floor = 8, .cursor = .{ .col = 199, .row = 0 }, .scale = 0.5, .at = .{ -400, 0 }, .size = .{ 800, 400 }, .first = .{ 100, 0 }, .cells = .{ 100, 38 }, .in_frame = true },
        .{ .name = "past the floor, cursor at the bottom left", .frame = .{ 400, 300 }, .grid = .{ 200, 50 }, .floor = 8, .cursor = .{ .col = 0, .row = 49 }, .scale = 0.5, .at = .{ 0, -100 }, .size = .{ 800, 400 }, .first = .{ 0, 12 }, .cells = .{ 100, 38 }, .in_frame = true },
        .{ .name = "past the floor, cursor at the bottom right", .frame = .{ 400, 300 }, .grid = .{ 200, 50 }, .floor = 8, .cursor = .{ .col = 199, .row = 49 }, .scale = 0.5, .at = .{ -400, -100 }, .size = .{ 800, 400 }, .first = .{ 100, 12 }, .cells = .{ 100, 38 }, .in_frame = true },
        .{ .name = "past the floor, cursor in the middle", .frame = .{ 400, 300 }, .grid = .{ 200, 50 }, .floor = 8, .cursor = .{ .col = 100, .row = 25 }, .scale = 0.5, .at = .{ -202, -54 }, .size = .{ 800, 400 }, .first = .{ 50, 6 }, .cells = .{ 101, 39 }, .in_frame = true },
        .{ .name = "at the floor exactly, no crop", .frame = .{ 400, 300 }, .grid = .{ 100, 20 }, .floor = 8, .cursor = .{ .col = 99, .row = 19 }, .scale = 0.5, .at = .{ 0, 70 }, .size = .{ 400, 160 }, .cells = .{ 100, 20 } },
    };
    for (rows) |row| {
        errdefer std.debug.print("fit row: {s}\n", .{row.name});
        const fit = compute(row.frame[0], row.frame[1], row.grid[0], row.grid[1], 8, 16, row.floor, row.cursor) orelse return error.TestNoFit;
        try test_term.expectScale(fit, row.scale);
        try test_term.expectPlacement(fit, row.at[0], row.at[1], row.size[0], row.size[1]);
        try test_term.expectWindow(fit, row.first[0], row.first[1], row.cells[0], row.cells[1]);
        try std.testing.expectEqual(Edges{ .left = 0, .top = 0, .right = row.grid[0], .bottom = row.grid[1] }, fit.paddingEdges());
        if (row.in_frame) {
            const cursor_x = fit.x + @as(i32, row.cursor.col) * 4;
            const cursor_y = fit.y + @as(i32, row.cursor.row) * 8;
            try std.testing.expect(cursor_x >= 0);
            try std.testing.expect(cursor_x + 4 <= row.frame[0]);
            try std.testing.expect(cursor_y >= 0);
            try std.testing.expect(cursor_y + 8 <= row.frame[1]);
        }
        if (row.probe) |probe| {
            try std.testing.expectEqual(probe.grid, fit.gridPoint(probe.at[0], probe.at[1]));
            try std.testing.expectEqual(probe.cell, fit.cellAt(probe.at[0], probe.at[1]).?);
            // In the engine's pixels: another owner's 10x20 cells, or the
            // grid's own while the engine's cell is unknown.
            try std.testing.expectEqual([2]f64{ probe.grid[0] * 10 / 8, probe.grid[1] * 20 / 16 }, fit.enginePoint(probe.at[0], probe.at[1], .{ 10, 20 }));
            try std.testing.expectEqual(probe.grid, fit.enginePoint(probe.at[0], probe.at[1], .{ 0, 0 }));
        }
    }
}

test "compute fits nothing into a frame, a grid or a cell of no size" {
    try std.testing.expect(compute(0, 320, 50, 20, 8, 16, 10, .{}) == null);
    try std.testing.expect(compute(400, 320, 0, 20, 8, 16, 10, .{}) == null);
    try std.testing.expect(compute(400, 320, 50, 20, 0, 16, 10, .{}) == null);
}

test "a view scrolled back or a hidden cursor anchors the floor crop on its first row" {
    const cursor: Cell = .{ .col = 199, .row = 49 };
    const live = placement(400, 300, 200, 50, 8, 16, 1, cursor, true, true, .{});
    try test_term.expectWindow(live, 120, 20, 80, 30);
    const scrolled = placement(400, 300, 200, 50, 8, 16, 1, cursor, false, true, .{});
    try test_term.expectWindow(scrolled, 120, 0, 80, 30);
    const hidden = placement(400, 300, 200, 50, 8, 16, 1, cursor, true, false, .{});
    try test_term.expectWindow(hidden, 120, 0, 80, 30);
}

test "padding keeps the text off the sides and the bottom, and the top with no header; the leftover goes right and down, or up when anchored to the bottom" {
    const pad: Pad = .{ .x = 10, .y = 6 };
    // Exactly 50 by 20 cells of 8 by 16 inside the padding.
    try std.testing.expectEqual([2]u16{ 50, 20 }, cellsIn(420, 326, 8, 16, pad));
    const exact = placement(420, 326, 50, 20, 8, 16, 1, .{}, true, true, pad);
    try test_term.expectPlacement(exact, 10, 0, 400, 320);
    try test_term.expectScale(exact, 1);
    try test_term.expectWindow(exact, 0, 0, 50, 20);
    try test_term.expectPlacement(placement(420, 332, 50, 20, 8, 16, 1, .{}, true, true, .{ .x = 10, .y = 6, .header = false }), 10, 6, 400, 320);
    // 5 px across and 9 down past the last cell.
    try std.testing.expectEqual([2]u16{ 50, 20 }, cellsIn(425, 335, 8, 16, pad));
    try test_term.expectPlacement(placement(425, 335, 50, 20, 8, 16, 1, .{}, true, true, pad), 10, 0, 400, 320);
    try test_term.expectPlacement(placement(425, 335, 50, 20, 8, 16, 1, .{}, true, true, .{ .x = 10, .y = 6, .bottom = true }), 10, 9, 400, 320);
    // Rows rex hasn't grown into yet sit above the text when anchored to the bottom.
    try test_term.expectPlacement(placement(425, 335, 50, 18, 8, 16, 1, .{}, true, true, .{ .x = 10, .y = 6, .bottom = true }), 12, 41, 400, 288);
    // Another owner's larger grid scales down inside the padding.
    const scaled = placement(420, 326, 60, 24, 8, 16, 1, .{}, true, true, pad);
    try test_term.expectScale(scaled, 400.0 / 480.0);
    try test_term.expectPlacement(scaled, 10, 0, 400, 320);
    // A frame smaller than the padding shows no cells.
    const tiny = placement(15, 4, 50, 20, 8, 16, 1, .{}, true, true, pad);
    try test_term.expectWindow(tiny, 0, 0, 0, 0);
}

test "a pane's pending size keeps the replica's cells at their own size on the grid asked for: a shorter one lifts them by what the lowest kept row needs, a taller one with the cursor on the last row brings history down, and a replica already that size sits as placed; its padding faces the edges of the cells that show" {
    const pad: Pad = .{ .x = 10, .y = 6 };
    const Row = struct {
        name: []const u8,
        grid: [2]u16 = .{ 50, 20 },
        kept: u16 = 0,
        cursor: u16 = 0,
        history: u32 = 0,
        frame: [2]u32 = .{ 420, 326 },
        pad: Pad = pad,
        at: [2]i32 = .{ 10, 0 },
        first: u16 = 0,
        cells: [2]u16 = .{ 50, 20 },
    };
    const rows = [_]Row{
        .{ .name = "shorter, the kept row still fits", .frame = .{ 420, 166 }, .kept = 9, .cells = .{ 50, 10 } },
        .{ .name = "shorter, lifted", .frame = .{ 420, 166 }, .kept = 14, .at = .{ 10, -80 }, .first = 5, .cells = .{ 50, 10 } },
        .{ .name = "shorter, lifted from the last row", .frame = .{ 420, 166 }, .kept = 19, .at = .{ 10, -160 }, .first = 10, .cells = .{ 50, 10 } },
        .{ .name = "taller, the cursor above the last row", .frame = .{ 420, 486 }, .cursor = 18, .history = 30, .cells = .{ 50, 20 } },
        .{ .name = "taller, history comes down", .frame = .{ 420, 486 }, .cursor = 19, .history = 30, .at = .{ 10, 160 } },
        .{ .name = "taller, with less history than rows added", .frame = .{ 420, 486 }, .cursor = 19, .history = 3, .at = .{ 10, 48 } },
        .{ .name = "taller, with no history", .frame = .{ 420, 486 }, .cursor = 19 },
        .{ .name = "narrower, cut at the right", .frame = .{ 260, 326 }, .cells = .{ 30, 20 } },
        .{ .name = "wider, blank at the right", .frame = .{ 500, 326 } },
        .{ .name = "no header, the padding above too", .frame = .{ 420, 172 }, .pad = .{ .x = 10, .y = 6, .header = false }, .kept = 14, .at = .{ 10, -74 }, .first = 5, .cells = .{ 50, 10 } },
        .{ .name = "anchored to the bottom, shorter", .frame = .{ 420, 175 }, .pad = .{ .x = 10, .y = 6, .bottom = true }, .kept = 14, .at = .{ 10, -71 }, .first = 5, .cells = .{ 50, 10 } },
        .{ .name = "anchored to the bottom, taller, the cursor high", .frame = .{ 420, 495 }, .pad = .{ .x = 10, .y = 6, .bottom = true }, .at = .{ 10, 9 } },
    };
    for (rows) |row| {
        errdefer std.debug.print("pending row: {s}\n", .{row.name});
        const v: model.Viewport = .{ .cols = row.grid[0], .rows = row.grid[1], .kept_row = row.kept, .active_cursor_y = row.cursor, .visible_offset = row.history };
        const fit = pendingPlacement(row.frame[0], row.frame[1], &v, 8, 16, row.pad);
        try test_term.expectScale(fit, 1);
        try std.testing.expectEqual(Mode.own, fit.mode);
        try test_term.expectPlacement(fit, row.at[0], row.at[1], @as(u32, row.grid[0]) * 8, @as(u32, row.grid[1]) * 16);
        try test_term.expectWindow(fit, 0, row.first, row.cells[0], row.cells[1]);
        try std.testing.expectEqual(Edges{ .left = 0, .top = row.first, .right = row.cells[0], .bottom = row.first + row.cells[1] }, fit.paddingEdges());
    }
    for ([_]Pad{ pad, .{ .x = 10, .y = 6, .header = false }, .{ .x = 10, .y = 6, .bottom = true } }) |p| {
        const v: model.Viewport = .{ .cols = 50, .rows = 20, .kept_row = 19, .active_cursor_y = 19, .visible_offset = 30 };
        const height: u32 = if (p.header) 335 else 341;
        try std.testing.expectEqual(placement(425, height, 50, 20, 8, 16, 1, .{}, true, true, p), pendingPlacement(425, height, &v, 8, 16, p));
    }
}

test "an image lands from its cell's corner, scaled by the pane's cell over the engine's, through a fit and a crop; none of it on the grid or no engine cell draws nothing" {
    // Its own size: an engine cell of 8 by 16 is the pane's.
    const own = natural(16, 4, 8, 16, 128, 64);
    try test_term.expectRect(.{ 19, 20, 16, 32 }, own.imageRect(test_term.image(2, 1, .{ 3, 4 }, .{ 16, 32 }), .{ 8, 16 }).?);
    try test_term.expectRect(.{ 0, 0, 128, 64 }, own.drawn());
    // Partly above the top: its rows there are cut by the clip, not here.
    try test_term.expectRect(.{ 0, -16, 16, 32 }, own.imageRect(test_term.image(0, -1, .{ 0, 0 }, .{ 16, 32 }), .{ 8, 16 }).?);
    // Another owner's cells of 10 by 20, fitted at half scale: the image keeps
    // its size against the text.
    const fitted = compute(400, 300, 100, 20, 8, 16, 8, .{}).?;
    try test_term.expectRect(.{ 18, 90, 16, 16 }, fitted.imageRect(test_term.image(4, 2, .{ 5, 10 }, .{ 40, 40 }), .{ 10, 20 }).?);
    // Cropped round the cursor: a cell in view lands in the frame.
    const crop = compute(400, 300, 200, 50, 8, 16, 8, .{ .col = 199, .row = 49 }).?;
    try test_term.expectRect(.{ 200, 140, 8, 8 }, crop.imageRect(test_term.image(150, 30, .{ 0, 0 }, .{ 16, 16 }), .{ 8, 16 }).?);
    // Wholly off the drawn grid: left of the crop, right of the grid, above it.
    try std.testing.expect(crop.imageRect(test_term.image(10, 30, .{ 0, 0 }, .{ 16, 16 }), .{ 8, 16 }) == null);
    try std.testing.expect(own.imageRect(test_term.image(16, 0, .{ 0, 0 }, .{ 8, 16 }), .{ 8, 16 }) == null);
    try std.testing.expect(own.imageRect(test_term.image(0, -2, .{ 0, 0 }, .{ 8, 32 }), .{ 8, 16 }) == null);
    // The engine's cell unknown.
    try std.testing.expect(own.imageRect(test_term.image(0, 0, .{ 0, 0 }, .{ 8, 16 }), .{ 0, 16 }) == null);
}
