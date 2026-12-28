//! Test support for term's tests: copy mode's fixture, fit's checks, a client terminal from a snapshot, and a viewport's cells written for links.
const std = @import("std");
const ghostty = @import("ghostty-vt");
const model = @import("model.zig");
const copy_mode = @import("copy_mode.zig");
const fit_mod = @import("fit.zig");
const terminal = @import("terminal.zig");
const terminal_stream = @import("stream.zig");

const testing = std.testing;

pub const Fixture = struct {
    t: copy_mode.Terminal,
    copy: copy_mode.Copy,

    pub fn init(text: []const u8) !*Fixture {
        const a = testing.allocator;
        const self = try a.create(Fixture);
        self.t = try .init(testing.io, a, .{ .cols = 20, .rows = 4 });
        var s = self.t.vtStream();
        defer s.deinit();
        s.nextSlice(text);
        self.copy = try copy_mode.Copy.enter(&self.t);
        return self;
    }

    pub fn deinit(self: *Fixture) void {
        self.copy.deinit(&self.t);
        self.t.deinit(testing.allocator);
        testing.allocator.destroy(self);
    }

    pub fn go(self: *Fixture, op: copy_mode.Op, count: u32) copy_mode.Pos {
        _ = self.copy.do(&self.t, .{ .op = op, .count = count });
        return self.copy.cursorAt(&self.t);
    }

    pub fn at(self: *Fixture, p: copy_mode.Pos) void {
        self.copy.moveTo(&self.t, p);
    }

    pub fn textOf(self: *Fixture, sel: ?ghostty.Selection) ![]u8 {
        const out = try self.t.screens.active.selectionString(testing.allocator, .{ .sel = sel orelse return testing.allocator.dupe(u8, ""), .trim = true });
        defer testing.allocator.free(out);
        return testing.allocator.dupe(u8, out);
    }

    pub fn expectSelected(self: *Fixture, want: []const u8) !void {
        const got = try self.textOf(self.copy.selection(&self.t));
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }
};

pub fn expectPlacement(fit: fit_mod.Fit, x: i32, y: i32, w: u32, h: u32) !void {
    try std.testing.expectEqual(x, fit.x);
    try std.testing.expectEqual(y, fit.y);
    try std.testing.expectEqual(w, fit.w);
    try std.testing.expectEqual(h, fit.h);
}

pub fn expectWindow(fit: fit_mod.Fit, first_col: u16, first_row: u16, cols: u16, rows: u16) !void {
    try std.testing.expectEqual(first_col, fit.first_col);
    try std.testing.expectEqual(first_row, fit.first_row);
    try std.testing.expectEqual(cols, fit.cols);
    try std.testing.expectEqual(rows, fit.rows);
}

pub fn expectScale(fit: fit_mod.Fit, expected: f32) !void {
    try std.testing.expectApproxEqAbs(expected, fit.scale, 1e-6);
}

pub fn image(col: i32, row: i32, offset: [2]u32, size: [2]u32) model.ImagePlacement {
    return .{ .image_id = 1, .generation = 1, .layer = .above_text, .z = 0, .col = col, .row = row, .offset_x = offset[0], .offset_y = offset[1], .width = size[0], .height = size[1], .source = .{ 0, 0, 8, 8 } };
}

pub fn expectRect(want: [4]f32, got: fit_mod.Rect) !void {
    for (want, [4]f32{ got.x, got.y, got.w, got.h }) |w, g| try std.testing.expectApproxEqAbs(w, g, 1e-4);
}

pub fn snapshotBytesAt(allocator: std.mem.Allocator, cols: u16, rows: u16, cell_width_px: u32, cell_height_px: u32, prefix: []const u8) ![]u8 {
    var source = try ghostty.Terminal.init(std.testing.io, allocator, .{ .cols = cols, .rows = rows });
    defer source.deinit(allocator);
    if (cell_width_px > 0 and cell_height_px > 0)
        try source.resize(allocator, .{ .cols = cols, .rows = rows, .cell_size_px = .{ .width = cell_width_px, .height = cell_height_px } });
    var stream = terminal_stream.Stream.init(.{ .allocator = allocator, .handler = .init(&source), .continuation_max_bytes = terminal.continuation_max_bytes });
    defer stream.deinit();
    stream.nextSlice(prefix);
    var tail: std.Io.Writer.Allocating = .init(allocator);
    defer tail.deinit();
    try stream.writeContinuation(&tail.writer);
    var encoded: std.Io.Writer.Allocating = .init(allocator);
    defer encoded.deinit();
    try terminal.snapshot.encode(allocator, &encoded.writer, &source, .{ .continuation = .{ .bytes = tail.written() } });
    return allocator.dupe(u8, encoded.written());
}

pub fn clientAt(a: std.mem.Allocator, cols: u16, rows: u16, cell_width_px: u32, cell_height_px: u32, prefix: []const u8) !*terminal.ClientTerminal {
    const bytes = try snapshotBytesAt(a, cols, rows, cell_width_px, cell_height_px, prefix);
    defer a.free(bytes);
    return terminal.ClientTerminal.createFromSnapshot(a, std.testing.io, bytes);
}

pub fn kittyImage(a: std.mem.Allocator, control: []const u8, width: u32, height: u32) ![]u8 {
    const pixels = try a.alloc(u8, width * height * 4);
    defer a.free(pixels);
    for (0..width * height) |i| pixels[i * 4 ..][0..4].* = .{ 255, 0, 0, 255 };
    const encoded = try a.alloc(u8, std.base64.standard.Encoder.calcSize(pixels.len));
    defer a.free(encoded);
    _ = std.base64.standard.Encoder.encode(encoded, pixels);
    return std.fmt.allocPrint(a, "\x1b_G{s};{s}\x1b\\", .{ control, encoded });
}

pub fn feedImage(client: *terminal.ClientTerminal, a: std.mem.Allocator, control: []const u8, width: u32, height: u32) !void {
    const apc = try kittyImage(a, control, width, height);
    defer a.free(apc);
    try client.feedVT(apc);
}

pub fn expectText(client: *terminal.ClientTerminal, expected: []const u8) !void {
    const text = try client.engine.plainString(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(expected, text);
}

pub fn expectReadonly(client: *terminal.ClientTerminal) !void {
    try std.testing.expectEqualDeep(ghostty.TerminalStream.Handler.Effects.readonly, client.stream.handler.base.terminal.effects);
    try std.testing.expect(!client.stream.handler.base.terminal.semantic_failure);
    try std.testing.expectEqual(&client.engine, client.stream.handler.base.terminal.terminal);
}

pub fn rowText(v: *const model.Viewport, row: usize, buf: []u8) []const u8 {
    var len: usize = 0;
    for (v.visibleCells()[row * v.cols ..][0..v.cols]) |*cell| {
        @memcpy(buf[len..][0..cell.text().len], cell.text());
        len += cell.text().len;
    }
    return buf[0..len];
}

pub fn put(v: *model.Viewport, row: usize, col: usize, text: []const u8) void {
    const cells = v.buffer_cells[(v.visible_offset - v.buffer_start) * v.cols ..];
    var x = col;
    var it = (std.unicode.Utf8View.init(text) catch unreachable).iterator();
    while (it.nextCodepointSlice()) |cp| {
        const wide = cp.len == 3;
        var cell: model.Cell = .{ .len = @intCast(cp.len), .width = if (wide) 2 else 1 };
        @memcpy(cell.bytes[0..cp.len], cp);
        cells[row * v.cols + x] = cell;
        x += 1;
        if (wide) {
            cells[row * v.cols + x] = .{ .len = 0, .width = 0 };
            x += 1;
        }
    }
}
