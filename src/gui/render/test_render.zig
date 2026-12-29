//! Test support for the renderer's tests: box_drawing.zig's shape check, and cells.zig's test cell, recording surface, a painter on one, the clip it saw and the pixels it filled.
const std = @import("std");
const model = @import("../../term/model.zig");
const fit = @import("../../term/fit.zig");
const draw = @import("../geometry.zig");
const atlas = @import("../atlas.zig");
const font = @import("../font.zig");
const box_drawing = @import("../box_drawing.zig");
const pane_paint = @import("../../desk/pane_paint.zig");
const links = @import("../../term/links.zig");
const ColorsOptions = @import("../../desk/config.zig").ColorsOptions;
const Painter = @import("terminal.zig").Painter;
const CursorLook = @import("cells.zig").CursorLook;

pub const R = struct { f32, f32, f32, f32 };

pub fn expectShape(want: []const R, alpha: u8, got: box_drawing.Shape) !void {
    try std.testing.expectEqual(want.len, got.len);
    try std.testing.expectEqual(alpha, got.alpha);
    for (want, got.rects[0..got.len]) |w, g| try std.testing.expectEqual(box_drawing.Rect{ .x = w[0], .y = w[1], .w = w[2], .h = w[3] }, g);
}

pub fn testCell(text: u8, bg: model.Color) model.Cell {
    var cell: model.Cell = .{ .bg = bg };
    cell.bytes[0] = text;
    return cell;
}

/// The clip set last before call `i`, or first after it.
pub fn clipBy(calls: []const RecordingSurface.Call, i: usize, after: bool) ?draw.Rect {
    if (after) {
        for (calls[i + 1 ..]) |call| if (call == .clip) return call.clip;
        return null;
    }
    var j = i;
    while (j > 0) {
        j -= 1;
        if (calls[j] == .clip) return calls[j].clip;
    }
    return null;
}

pub fn filled(calls: []const RecordingSurface.Call, color: u32, x: f32, y: f32) bool {
    for (calls) |call| if (call == .quad and call.quad.uv[0] < 0 and call.quad.color == color) {
        const r = call.quad.rect;
        if (x >= r[0] and x < r[2] and y >= r[1] and y < r[3]) return true;
    };
    return false;
}

pub fn expectOneFill(calls: []const RecordingSurface.Call, color: u32, want: [4]f32) !void {
    var drawn: usize = 0;
    for (calls) |call| if (call == .quad and call.quad.color == color) {
        try std.testing.expectEqual(want, call.quad.rect);
        drawn += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), drawn);
}

pub const RecordingSurface = struct {
    const Quad = struct {
        rect: [4]f32,
        uv: [4]f32,
        color: u32,
        sheet: atlas.Sheet,
    };
    const Call = union(enum) { quad: Quad, image: u64, clip: ?draw.Rect };

    calls: std.ArrayList(Call) = .empty,
    batches: usize = 0,
    alloc: std.mem.Allocator = undefined,

    pub fn init(alloc: std.mem.Allocator) !*RecordingSurface {
        const self = try alloc.create(RecordingSurface);
        self.* = .{};
        self.alloc = alloc;
        return self;
    }
    pub fn deinit(self: *RecordingSurface) void {
        self.calls.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    pub fn begin(self: *RecordingSurface, _: u32, _: u32) !void {
        self.calls.clearRetainingCapacity();
    }
    pub fn discard(_: *RecordingSurface) void {}
    pub fn setClip(self: *RecordingSurface, rect: ?*const draw.Rect) !void {
        try self.calls.append(self.alloc, .{ .clip = if (rect) |r| r.* else null });
    }
    pub fn append(self: *RecordingSurface, quads: []const draw.Quad) void {
        self.batches += 1;
        for (quads) |q| {
            const color: u32 = (@as(u32, q.color[0]) << 16) | (@as(u32, q.color[1]) << 8) | q.color[2];
            self.calls.append(self.alloc, .{ .quad = .{ .rect = q.position, .uv = q.uv, .color = color, .sheet = q.sheet } }) catch {};
        }
    }
    pub fn drawImage(self: *RecordingSurface, generation: u64, _: draw.FRect, _: draw.FRect) void {
        self.calls.append(self.alloc, .{ .image = generation }) catch {};
    }
    pub fn uploadAtlas(_: *RecordingSurface, _: atlas.Sheet, _: []const u8, _: u16, _: u16) !void {}
};

pub const Painting = struct {
    const px = 13;

    sets: font.Cache,
    fonts: font.Held,
    recording: *RecordingSurface,
    painter: Painter(*RecordingSurface),
    cols_cut_at_left: u16,
    fit_scale: f32,
    preedit: ?pane_paint.Preedit,
    text_colors: ColorsOptions,
    link: ?links.Span,

    pub fn open(self: *Painting, alloc: std.mem.Allocator) !void {
        self.sets = .{ .alloc = alloc };
        errdefer self.sets.deinit();
        self.fonts = try self.sets.acquire(px, &.{"monospace"}, .{});
        errdefer self.fonts.release();
        self.recording = try RecordingSurface.init(alloc);
        errdefer self.recording.deinit();
        self.painter = try Painter(*RecordingSurface).init(alloc, self.recording, &self.fonts);
        self.cols_cut_at_left = 0;
        self.fit_scale = 1;
        self.preedit = null;
        self.text_colors = .{};
        self.link = null;
    }

    pub fn close(self: *Painting) void {
        self.painter.deinit();
        self.recording.deinit();
        self.fonts.release();
        self.sets.deinit();
    }

    pub fn frame(self: *Painting, v: *const model.Viewport, scale: f32, cursor: CursorLook) ![]const RecordingSurface.Call {
        try self.painter.setScale(px, scale);
        const m = self.painter.metrics();
        const width = @as(u32, m.cell_w) * v.cols;
        const height = @as(u32, m.cell_h) * v.rows;
        var placement = fit.natural(v.cols, v.rows, m.cell_w, m.cell_h, width, height);
        placement.x = -@as(i32, self.cols_cut_at_left) * m.cell_w;
        placement.first_col = self.cols_cut_at_left;
        placement.cols -= self.cols_cut_at_left;
        placement.scale = self.fit_scale;
        _ = try self.painter.render(v, placement, width, height, px, scale, cursor, self.text_colors, self.preedit, self.link, .{}, .{});
        return self.recording.calls.items;
    }
};
