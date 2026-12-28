//! The cursor's trail's tests.
const std = @import("std");
const Rect = @import("../term/fit.zig").Rect;
const Shader = @import("config.zig").CursorShader;
const trail_mod = @import("trail.zig");
const Trail = trail_mod.Trail;
const Piece = trail_mod.Piece;
const Cursor = trail_mod.Cursor;
const Tally = @import("../term/pane.zig").Tally;
const testing = std.testing;

const ms = std.time.us_per_ms;
const start: i64 = 1000 * ms;

fn cell(col: f32, row: f32) Rect {
    return .{ .x = col * 8, .y = row * 16, .w = 8, .h = 16 };
}

fn block(col: f32, row: f32) Cursor {
    return at(cell(col, row));
}

fn at(box: Rect) Cursor {
    return .{ .shape = box, .box = box, .color = 0 };
}

fn expectClearOf(clear: Rect, pieces: []const Piece) !void {
    for (pieces) |piece| {
        const box = piece.box;
        errdefer std.debug.print("{any} covers {any}\n", .{ box, clear });
        const slack = 0.01;
        try testing.expect(box.x + box.w <= clear.x + slack or box.x >= clear.x + clear.w - slack or box.y + box.h <= clear.y + slack or box.y >= clear.y + clear.h - slack);
    }
}

fn apart(a: Rect, b: Rect) f32 {
    return @abs(a.x - b.x) + @abs(a.y - b.y);
}

test "each effect draws until it ends on time, and Off never runs; a trail crosses from the pane that had the focus only when the new cursor is drawn within 250 ms" {
    var buf: [trail_mod.max_pieces]Piece = undefined;
    for ([_]Shader{ .off, .stretch, .glow, .sparks }, [_]i64{ 0, 140, 320, 420 }) |effect, ends| {
        errdefer std.debug.print("{t}\n", .{effect});
        var trail: Trail = .{};
        trail.add(effect, .{ .from = cell(0, 0), .to = cell(1, 0), .at_us = start }, 1);
        if (ends > 0) {
            try testing.expect(trail.pieces(effect, start + @divExact(ends, 2) * ms, block(1, 0), &buf).len > 0);
            try testing.expect(trail.runs(effect, start + ends * ms - 1));
        }
        try testing.expect(!trail.runs(effect, start + ends * ms));
    }

    const right_pane = cell(90, 4);
    for ([_]i64{ 0, 249, 250 }, [_]bool{ true, true, false }) |late_ms, crosses| {
        errdefer std.debug.print("{d} ms late\n", .{late_ms});
        const drawn_us = start + late_ms * ms;
        var trail: Trail = .{};
        trail.cross(.{ .shape = cell(2, 9), .at_us = start }, right_pane, drawn_us);
        try testing.expectEqual(crosses, trail.runs(.stretch, drawn_us));
        try testing.expectEqual(crosses, trail.pieces(.stretch, drawn_us, at(right_pane), &buf).len > 0);
    }
}

test "Stretch reaches from the old cell to the cursor and closes on it, a move while it runs goes on from where its tail is, and a bar's leaves the whole cell clear" {
    var buf: [trail_mod.max_pieces]Piece = undefined;
    var along_row: Trail = .{};
    along_row.add(.stretch, .{ .from = cell(0, 0), .to = cell(10, 0), .at_us = start }, 1);
    const whole = along_row.pieces(.stretch, start, block(10, 0), &buf);
    try testing.expectEqual(@as(usize, 1), whole.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 80, .h = 16 }, whole[0].box);
    try testing.expectEqual(Rect{ .x = 70, .y = 0, .w = 10, .h = 16 }, along_row.pieces(.stretch, start + 70 * ms, block(10, 0), &buf)[0].box);
    along_row.add(.stretch, .{ .from = cell(10, 0), .to = cell(11, 0), .at_us = start + 70 * ms }, 2);
    try testing.expectEqual(Rect{ .x = 70, .y = 0, .w = 18, .h = 16 }, along_row.pieces(.stretch, start + 70 * ms, block(11, 0), &buf)[0].box);

    for ([_][2]f32{ .{ 10, 5 }, .{ -10, 5 }, .{ 10, -5 }, .{ -10, -5 } }) |jump| {
        const from = cell(20, 20);
        const to = cell(20 + jump[0], 20 + jump[1]);
        var slanted: Trail = .{};
        slanted.add(.stretch, .{ .from = from, .to = to, .at_us = start }, 1);
        const drawn = slanted.pieces(.stretch, start, at(to), &buf);
        try testing.expect(drawn.len > 0);
        const corners = drawn[0].corners.?;
        for ([_]Rect{ from, to }) |end| for ([_][2]f32{ .{ end.x, end.y }, .{ end.x + 8, end.y }, .{ end.x + 8, end.y + 16 }, .{ end.x, end.y + 16 } }) |corner| {
            var area: f32 = 0;
            var around: f32 = 0;
            for (corners, 0..) |a, i| {
                const b = corners[(i + 1) % corners.len];
                area += a[0] * b[1] - b[0] * a[1];
                around += @abs((a[0] - corner[0]) * (b[1] - corner[1]) - (b[0] - corner[0]) * (a[1] - corner[1]));
            }
            try testing.expectApproxEqAbs(@abs(area), around, 1);
        };
    }

    const bar: Rect = .{ .x = 80, .y = 0, .w = 1, .h = 16 };
    var typed_back: Trail = .{};
    typed_back.add(.stretch, .{ .from = .{ .x = 160, .y = 0, .w = 1, .h = 16 }, .to = bar, .at_us = start }, 1);
    const behind = typed_back.pieces(.stretch, start, .{ .shape = bar, .box = cell(10, 0), .color = 0 }, &buf);
    try testing.expectEqual(@as(usize, 1), behind.len);
    try testing.expectEqual(Rect{ .x = 88, .y = 0, .w = 73, .h = 16 }, behind[0].box);
}

test "Glow lights whole cells the cursor crossed, the oldest out first, either way along a row and over any length, and a cell crossed again is lit once, by the stronger" {
    var buf: [trail_mod.max_pieces]Piece = undefined;
    for ([_][2]Rect{ .{ cell(2, 0), cell(8, 0) }, .{ cell(8, 0), cell(2, 0) }, .{ cell(2, 0), cell(2, 6) }, .{ cell(300, 40), cell(0, 0) } }) |ends| {
        var trail: Trail = .{};
        trail.add(.glow, .{ .from = ends[0], .to = ends[1], .at_us = start }, 1);
        const lit = trail.pieces(.glow, start + 10 * ms, at(ends[1]), &buf);
        try testing.expect(lit.len >= 6);
        try testing.expect(lit.len <= 64);
        try testing.expect(lit[0].alpha > lit[lit.len - 1].alpha);
        try testing.expect(apart(lit[0].box, ends[1]) < apart(lit[lit.len - 1].box, ends[1]));
    }

    const now = start + 170 * ms;
    const there: trail_mod.Move = .{ .from = cell(0, 0), .to = cell(10, 0), .at_us = start };
    const back: trail_mod.Move = .{ .from = cell(10, 0), .to = cell(0, 0), .at_us = start + 130 * ms };
    var both: Trail = .{};
    both.add(.glow, there, 1);
    both.add(.glow, back, 2);
    const lit = both.pieces(.glow, now, block(0, 0), &buf);
    try testing.expectEqual(@as(usize, 10), lit.len);
    for (lit, 0..) |piece, i| try expectClearOf(piece.box, lit[i + 1 ..]);
    for ([_]trail_mod.Move{ there, back }) |move| {
        var alone: Trail = .{};
        alone.add(.glow, move, 1);
        var alone_buf: [trail_mod.max_pieces]Piece = undefined;
        const by_itself = alone.pieces(.glow, now, at(move.to), &alone_buf);
        try testing.expect(by_itself.len > 5);
        for (by_itself) |piece| for (lit) |shown| {
            if (apart(shown.box, piece.box) < 1) try testing.expect(shown.alpha >= piece.alpha);
        };
    }
}

test "a gliding cursor has its whole trail behind it and its cell clear, and one that turns on the way leaves none past the turn" {
    var buf: [trail_mod.max_pieces]Piece = undefined;
    for ([_]Shader{ .stretch, .glow, .sparks }) |effect| {
        errdefer std.debug.print("{t}\n", .{effect});
        var trail: Trail = .{};
        trail.add(effect, .{ .from = cell(0, 0), .to = cell(20, 0), .at_us = start }, 1);
        const spread: f32 = if (effect == .sparks) 16 else 0;
        const passing = trail.pieces(effect, start + 10 * ms, block(6.5, 0), &buf);
        try testing.expect(passing.len > 0);
        try expectClearOf(cell(6.5, 0), passing);
        for (passing) |piece| try testing.expect(piece.box.x + piece.box.w <= 7.5 * 8 + spread);

        trail.add(effect, .{ .from = cell(15, 0), .to = cell(15, 4), .at_us = start + 30 * ms }, 2);
        const turned = trail.pieces(effect, start + 40 * ms, block(15, 2), &buf);
        try testing.expect(turned.len > 0);
        for (turned) |piece| try testing.expect(piece.box.x + piece.box.w <= 16 * 8 + spread);
    }
}

test "output without a pause gets one trail that ends, however the cursor jumps inside a frame, and a held key's or typing's keeps going, eight moves at most" {
    const Output = struct { every_ms: []const i64, ends: bool };
    for ([_]Output{
        .{ .every_ms = &.{ 1, 2, 1, 3, 1 }, .ends = true },
        .{ .every_ms = &.{ 9, 4, 17, 2, 12 }, .ends = true },
        .{ .every_ms = &.{ 19, 20, 20, 19, 20, 21, 27 }, .ends = true },
        .{ .every_ms = &.{ 33, 30, 36 }, .ends = false },
        .{ .every_ms = &.{ 110, 1, 2, 130, 1 }, .ends = false },
    }) |output| for ([_]i64{ 50, 60, 144 }) |hz| for ([_]Shader{ .glow, .sparks }) |effect| {
        errdefer std.debug.print("{t} at {d} Hz, bytes every {any} ms\n", .{ effect, hz, output.every_ms });
        var tally: Tally = .{};
        var trail: Trail = .{};
        var drawn: f32 = 0;
        var wrote: usize = 0;
        var next = start;
        var frame = start;
        while (frame < start + 2000 * ms) : (frame += @divTrunc(std.time.us_per_s, hz)) {
            while (next <= frame) : (next += output.every_ms[wrote % output.every_ms.len] * ms) {
                tally.received(@intCast(next * std.time.ns_per_us));
                wrote += 1;
            }
            const col: f32 = @floatFromInt(wrote % 4 * 10);
            if (col != drawn) trail.add(effect, .{ .from = cell(drawn, 0), .to = cell(col, 0), .at_us = frame }, tally.published(@intCast(frame * std.time.ns_per_us)).burst);
            drawn = col;
            if (frame > start + 500 * ms) try testing.expectEqual(!output.ends, trail.runs(effect, frame));
        }
    };

    var trail: Trail = .{};
    for (0..60) |i| {
        const col: f32 = @floatFromInt(i);
        trail.add(.sparks, .{ .from = cell(col, 0), .to = cell(col + 1, 0), .at_us = start + @as(i64, @intCast(i)) * 33 * ms }, i + 1);
    }
    try testing.expectEqual(trail.moves.len, trail.count);
    trail.drop(61);
    trail.add(.sparks, .{ .from = cell(0, 0), .to = cell(9, 0), .at_us = start + 2000 * ms }, 61);
    try testing.expect(!trail.runs(.sparks, start + 2000 * ms));
}
