//! Box-drawing and block characters as rectangles that meet at cell edges, and a rounded corner's pixel steps.
const std = @import("std");
const test_render = @import("render/test_render.zig");

const Strokes = struct { left: bool, right: bool, up: bool, down: bool, heavy: bool };

/// A character drawn as rectangles instead of from the font: a box-drawing
/// stroke set, or a block element (U+2580-259F), by its codepoint.
pub const Drawn = union(enum) { strokes: Strokes, block: u21 };

pub fn drawn(text: []const u8) ?Drawn {
    if (text.len != 3) return null;
    if (text[0] & 0xf0 != 0xe0) return null;
    const cp = std.unicode.utf8Decode3(text[0..3].*) catch return null;
    if (cp >= 0x2580 and cp <= 0x259f) return .{ .block = cp };
    return .{ .strokes = strokesOf(cp) orelse return null };
}

fn strokesOf(cp: u21) ?Strokes {
    const mask: u4 = switch (cp) {
        0x2500, 0x2501 => 3,
        0x2502, 0x2503 => 12,
        0x250c, 0x250f => 10,
        0x2510, 0x2513 => 9,
        0x2514, 0x2517 => 6,
        0x2518, 0x251b => 5,
        0x251c, 0x2523 => 14,
        0x2524, 0x252b => 13,
        0x252c, 0x2533 => 11,
        0x2534, 0x253b => 7,
        0x253c, 0x254b => 15,
        else => return null,
    };
    return .{ .left = mask & 1 != 0, .right = mask & 2 != 0, .up = mask & 4 != 0, .down = mask & 8 != 0, .heavy = switch (cp) {
        0x2501, 0x2503, 0x250f, 0x2513, 0x2517, 0x251b, 0x2523, 0x252b, 0x2533, 0x253b, 0x254b => true,
        else => false,
    } };
}

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };
pub const Shape = struct { rects: [4]Rect = undefined, len: usize = 0, alpha: u8 = 255 };

/// `d`'s rectangles in a cell `width` by `height` pixels, whole numbers.
pub fn shape(d: Drawn, width: f32, height: f32) Shape {
    return switch (d) {
        .strokes => |s| strokeShape(s, width, height),
        .block => |cp| blockShape(cp, width, height),
    };
}

fn strokeShape(s: Strokes, width: f32, height: f32) Shape {
    const thin = @max(1, @round(@min(width, height) / 8));
    const weight = @min(@min(width, height), thin * @as(f32, if (s.heavy) 2 else 1));
    const x = @floor((width - weight) / 2);
    const y = @floor((height - weight) / 2);
    var result: Shape = .{};
    const arms = [_]struct { enabled: bool, rect: Rect }{
        .{ .enabled = s.left, .rect = .{ .x = 0, .y = y, .w = x + weight, .h = weight } },
        .{ .enabled = s.right, .rect = .{ .x = x, .y = y, .w = width - x, .h = weight } },
        .{ .enabled = s.up, .rect = .{ .x = x, .y = 0, .w = weight, .h = y + weight } },
        .{ .enabled = s.down, .rect = .{ .x = x, .y = y, .w = weight, .h = height - y } },
    };
    for (arms) |arm| if (arm.enabled) {
        result.rects[result.len] = arm.rect;
        result.len += 1;
    };
    return result;
}

/// A block element: eighths at `round(size·k/8)`, so a half splits an odd
/// cell the same way in every cell and two halves meet with no gap.
fn blockShape(cp: u21, w: f32, h: f32) Shape {
    const xk = struct {
        fn at(size: f32, k: f32) f32 {
            return @round(size * k / 8);
        }
    }.at;
    const x4 = xk(w, 4);
    const y4 = xk(h, 4);
    var result: Shape = .{};
    const add = struct {
        fn rect(r: *Shape, x0: f32, y0: f32, x1: f32, y1: f32) void {
            r.rects[r.len] = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
            r.len += 1;
        }
    }.rect;
    // Quadrants by bit: upper left 1, upper right 2, lower left 4, lower right 8.
    const quadrants: u4 = switch (cp) {
        0x2596 => 4,
        0x2597 => 8,
        0x2598 => 1,
        0x2599 => 1 | 4 | 8,
        0x259a => 1 | 8,
        0x259b => 1 | 2 | 4,
        0x259c => 1 | 2 | 8,
        0x259d => 2,
        0x259e => 2 | 4,
        0x259f => 2 | 4 | 8,
        else => 0,
    };
    if (quadrants != 0) {
        if (quadrants & 1 != 0) add(&result, 0, 0, x4, y4);
        if (quadrants & 2 != 0) add(&result, x4, 0, w, y4);
        if (quadrants & 4 != 0) add(&result, 0, y4, x4, h);
        if (quadrants & 8 != 0) add(&result, x4, y4, w, h);
        return result;
    }
    switch (cp) {
        0x2580 => add(&result, 0, 0, w, y4),
        0x2581...0x2588 => add(&result, 0, xk(h, @floatFromInt(0x2588 - cp)), w, h),
        0x2589...0x258f => add(&result, 0, 0, xk(w, @floatFromInt(0x2590 - cp)), h),
        0x2590 => add(&result, x4, 0, w, h),
        0x2591...0x2593 => {
            add(&result, 0, 0, w, h);
            result.alpha = @intCast(64 * (cp - 0x2590) - 1);
        },
        0x2594 => add(&result, 0, 0, w, xk(h, 1)),
        0x2595 => add(&result, xk(w, 7), 0, w, h),
        else => {},
    }
    return result;
}

pub const max_corner = 16;

/// A rounded corner of radius r as 1 px rows, from its edge in: each row's
/// inset is a quarter circle's x at the row's middle.
pub fn cornerSteps(r: u8) [max_corner]u8 {
    var out: [max_corner]u8 = @splat(0);
    const rf: f32 = @floatFromInt(r);
    for (out[0..@min(r, max_corner)], 0..) |*step, i| {
        const d = rf - @as(f32, @floatFromInt(i)) - 0.5;
        step.* = @intFromFloat(@round(rf - @sqrt(rf * rf - d * d)));
    }
    return out;
}

pub fn edge(origin: f32, step: f32, index: usize) f32 {
    return @round(origin + @as(f32, @floatFromInt(index)) * step);
}

test "a corner's rows step in along a quarter circle" {
    for ([_]struct { r: u8, steps: []const u8 }{
        .{ .r = 1, .steps = &.{0} },
        .{ .r = 3, .steps = &.{ 1, 0, 0 } },
        .{ .r = 6, .steps = &.{ 4, 2, 1, 1, 0, 0 } },
    }) |case| try std.testing.expectEqualSlices(u8, case.steps, cornerSteps(case.r)[0..case.r]);
}

test "solid boxes connect at cell edges at odd and even sizes" {
    for ([_]f32{ 7, 8, 15, 32 }) |w| {
        const line = shape(drawn("─").?, w, w * 2);
        try std.testing.expectEqual(@as(f32, 0), line.rects[0].x);
        try std.testing.expectEqual(w, line.rects[1].x + line.rects[1].w);
        try std.testing.expectEqual(line.rects[0].y, line.rects[1].y);
        const corner = shape(drawn("┌").?, w, w * 2);
        try std.testing.expectEqual(w, corner.rects[0].x + corner.rects[0].w);
        try std.testing.expectEqual(w * 2, corner.rects[1].y + corner.rects[1].h);
    }
    try std.testing.expect(drawn("═") == null);
    try std.testing.expect(drawn("a") == null);
    try std.testing.expect(drawn("─́") == null);
    try std.testing.expect(drawn("á") == null);
    try std.testing.expect(drawn("éa") == null);
    try std.testing.expect(drawn("\u{257f}") == null);
    try std.testing.expect(drawn("\u{25a0}") == null);

    // Each block element's rects at an even cell (8 by 16) and an odd one
    // (9 by 17), where a half is round(4.5) = 5 and round(8.5) = 9.
    const Row = struct { cp: u21, even: []const test_render.R, odd: []const test_render.R, alpha: u8 = 255 };
    const rows = [_]Row{
        .{ .cp = 0x2580, .even = &.{.{ 0, 0, 8, 8 }}, .odd = &.{.{ 0, 0, 9, 9 }} },
        .{ .cp = 0x2581, .even = &.{.{ 0, 14, 8, 2 }}, .odd = &.{.{ 0, 15, 9, 2 }} },
        .{ .cp = 0x2582, .even = &.{.{ 0, 12, 8, 4 }}, .odd = &.{.{ 0, 13, 9, 4 }} },
        .{ .cp = 0x2583, .even = &.{.{ 0, 10, 8, 6 }}, .odd = &.{.{ 0, 11, 9, 6 }} },
        .{ .cp = 0x2584, .even = &.{.{ 0, 8, 8, 8 }}, .odd = &.{.{ 0, 9, 9, 8 }} },
        .{ .cp = 0x2585, .even = &.{.{ 0, 6, 8, 10 }}, .odd = &.{.{ 0, 6, 9, 11 }} },
        .{ .cp = 0x2586, .even = &.{.{ 0, 4, 8, 12 }}, .odd = &.{.{ 0, 4, 9, 13 }} },
        .{ .cp = 0x2587, .even = &.{.{ 0, 2, 8, 14 }}, .odd = &.{.{ 0, 2, 9, 15 }} },
        .{ .cp = 0x2588, .even = &.{.{ 0, 0, 8, 16 }}, .odd = &.{.{ 0, 0, 9, 17 }} },
        .{ .cp = 0x2589, .even = &.{.{ 0, 0, 7, 16 }}, .odd = &.{.{ 0, 0, 8, 17 }} },
        .{ .cp = 0x258a, .even = &.{.{ 0, 0, 6, 16 }}, .odd = &.{.{ 0, 0, 7, 17 }} },
        .{ .cp = 0x258b, .even = &.{.{ 0, 0, 5, 16 }}, .odd = &.{.{ 0, 0, 6, 17 }} },
        .{ .cp = 0x258c, .even = &.{.{ 0, 0, 4, 16 }}, .odd = &.{.{ 0, 0, 5, 17 }} },
        .{ .cp = 0x258d, .even = &.{.{ 0, 0, 3, 16 }}, .odd = &.{.{ 0, 0, 3, 17 }} },
        .{ .cp = 0x258e, .even = &.{.{ 0, 0, 2, 16 }}, .odd = &.{.{ 0, 0, 2, 17 }} },
        .{ .cp = 0x258f, .even = &.{.{ 0, 0, 1, 16 }}, .odd = &.{.{ 0, 0, 1, 17 }} },
        .{ .cp = 0x2590, .even = &.{.{ 4, 0, 4, 16 }}, .odd = &.{.{ 5, 0, 4, 17 }} },
        .{ .cp = 0x2591, .even = &.{.{ 0, 0, 8, 16 }}, .odd = &.{.{ 0, 0, 9, 17 }}, .alpha = 63 },
        .{ .cp = 0x2592, .even = &.{.{ 0, 0, 8, 16 }}, .odd = &.{.{ 0, 0, 9, 17 }}, .alpha = 127 },
        .{ .cp = 0x2593, .even = &.{.{ 0, 0, 8, 16 }}, .odd = &.{.{ 0, 0, 9, 17 }}, .alpha = 191 },
        .{ .cp = 0x2594, .even = &.{.{ 0, 0, 8, 2 }}, .odd = &.{.{ 0, 0, 9, 2 }} },
        .{ .cp = 0x2595, .even = &.{.{ 7, 0, 1, 16 }}, .odd = &.{.{ 8, 0, 1, 17 }} },
        .{ .cp = 0x2596, .even = &.{.{ 0, 8, 4, 8 }}, .odd = &.{.{ 0, 9, 5, 8 }} },
        .{ .cp = 0x2597, .even = &.{.{ 4, 8, 4, 8 }}, .odd = &.{.{ 5, 9, 4, 8 }} },
        .{ .cp = 0x2598, .even = &.{.{ 0, 0, 4, 8 }}, .odd = &.{.{ 0, 0, 5, 9 }} },
        .{ .cp = 0x2599, .even = &.{ .{ 0, 0, 4, 8 }, .{ 0, 8, 4, 8 }, .{ 4, 8, 4, 8 } }, .odd = &.{ .{ 0, 0, 5, 9 }, .{ 0, 9, 5, 8 }, .{ 5, 9, 4, 8 } } },
        .{ .cp = 0x259a, .even = &.{ .{ 0, 0, 4, 8 }, .{ 4, 8, 4, 8 } }, .odd = &.{ .{ 0, 0, 5, 9 }, .{ 5, 9, 4, 8 } } },
        .{ .cp = 0x259b, .even = &.{ .{ 0, 0, 4, 8 }, .{ 4, 0, 4, 8 }, .{ 0, 8, 4, 8 } }, .odd = &.{ .{ 0, 0, 5, 9 }, .{ 5, 0, 4, 9 }, .{ 0, 9, 5, 8 } } },
        .{ .cp = 0x259c, .even = &.{ .{ 0, 0, 4, 8 }, .{ 4, 0, 4, 8 }, .{ 4, 8, 4, 8 } }, .odd = &.{ .{ 0, 0, 5, 9 }, .{ 5, 0, 4, 9 }, .{ 5, 9, 4, 8 } } },
        .{ .cp = 0x259d, .even = &.{.{ 4, 0, 4, 8 }}, .odd = &.{.{ 5, 0, 4, 9 }} },
        .{ .cp = 0x259e, .even = &.{ .{ 4, 0, 4, 8 }, .{ 0, 8, 4, 8 } }, .odd = &.{ .{ 5, 0, 4, 9 }, .{ 0, 9, 5, 8 } } },
        .{ .cp = 0x259f, .even = &.{ .{ 4, 0, 4, 8 }, .{ 0, 8, 4, 8 }, .{ 4, 8, 4, 8 } }, .odd = &.{ .{ 5, 0, 4, 9 }, .{ 0, 9, 5, 8 }, .{ 5, 9, 4, 8 } } },
    };
    for (rows) |row| {
        var text: [3]u8 = undefined;
        _ = try std.unicode.utf8Encode(row.cp, &text);
        const d = drawn(&text) orelse return error.TestNotDrawn;
        try test_render.expectShape(row.even, row.alpha, shape(d, 8, 16));
        try test_render.expectShape(row.odd, row.alpha, shape(d, 9, 17));
    }

    const step: f32 = 8.4;
    for (0..40) |col| try std.testing.expectEqual(edge(0.3, step, col + 1) - edge(0.3, step, col), @round(edge(0.3, step, col + 1) - edge(0.3, step, col)));
}
