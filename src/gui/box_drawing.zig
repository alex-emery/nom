//! Box-drawing and block characters, the branch drawing characters and braille, meeting at cell edges: lines, dashes and blocks as rectangles on whole pixels, arcs, diagonals, branch characters and braille's dots as coverage bitmaps, underlines in each style, and a rounded corner's pixel steps.
const std = @import("std");
const model = @import("../term/model.zig");
const test_render = @import("render/test_render.zig");

const Weight = enum(u8) { none = 'n', light = 'l', heavy = 'h', double = 'd' };
const Arms = [4]Weight;
const Dashes = struct { count: u3, vertical: bool, heavy: bool };

pub const Drawn = union(enum) { lines: Arms, dashes: Dashes, block: u21, smooth: u21 };

pub fn drawn(text: []const u8) ?Drawn {
    if (text.len != 3) return null;
    if (text[0] & 0xf0 != 0xe0) return null;
    const cp = std.unicode.utf8Decode3(text[0..3].*) catch return null;
    return switch (cp) {
        0x2504...0x250b, 0x254c...0x254f => .{ .dashes = .{ .count = if (cp >= 0x254c) 2 else if (cp < 0x2508) 3 else 4, .vertical = cp & 2 != 0, .heavy = cp & 1 != 0 } },
        0x256d...0x2573, 0x2800...0x28ff, 0xf5d0...0xf60d => .{ .smooth = cp },
        0x2580...0x259f => .{ .block = cp },
        0x2500...0x2503, 0x250c...0x254b, 0x2550...0x256c, 0x2574...0x257f => .{ .lines = @bitCast(line_arms[@as(usize, cp - 0x2500) * 5 ..][0..4].*) },
        else => null,
    };
}

const line_arms =
    "llnn hhnn nnll nnhh ---- ---- ---- ---- ---- ---- ---- ---- nlnl nhnl nlnh nhnh " ++
    "lnnl hnnl lnnh hnnh nlln nhln nlhn nhhn lnln hnln lnhn hnhn nlll nhll nlhl nllh " ++
    "nlhh nhhl nhlh nhhh lnll hnll lnhl lnlh lnhh hnhl hnlh hnhh llnl hlnl lhnl hhnl " ++
    "llnh hlnh lhnh hhnh llln hlln lhln hhln llhn hlhn lhhn hhhn llll hlll lhll hhll " ++
    "llhl lllh llhh hlhl lhhl hllh lhlh hhhl hhlh hlhh lhhh hhhh ---- ---- ---- ---- " ++
    "ddnn nndd ndnl nlnd ndnd dnnl lnnd dnnd ndln nldn nddn dnln lndn dndn ndll nldd " ++
    "nddd dnll lndd dndd ddnl llnd ddnd ddln lldn dddn ddll lldd dddd ---- ---- ---- " ++
    "---- ---- ---- ---- lnnn nnln nlnn nnnl hnnn nnhn nhnn nnnh lhnn nnlh hlnn nnhl ";

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

pub const Shape = struct {
    rects: [8]Rect = undefined,
    len: usize = 0,
    alpha: u8 = 255,

    fn add(self: *Shape, x0: f32, y0: f32, x1: f32, y1: f32) void {
        self.rects[self.len] = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
        self.len += 1;
    }
};

/// `d`'s rectangles in a cell `width` by `height` pixels, whole numbers.
pub fn shape(d: Drawn, width: f32, height: f32, line: f32) Shape {
    return switch (d) {
        .lines => |arms| lineShape(arms, width, height, line),
        .dashes => |dashes| dashShape(dashes, width, height, line),
        .block => |cp| blockShape(cp, width, height),
        .smooth => .{},
    };
}

const Band = struct { lo: f32, hi: f32 };

fn band(size: f32, weight: f32) Band {
    const thick = @min(size, weight);
    const lo = @floor((size - thick) / 2);
    return .{ .lo = lo, .hi = lo + thick };
}

const Axis = struct {
    size: f32,
    light: Band,
    heavy: Band,
    double: Band,

    fn of(size: f32, line: f32) Axis {
        const light = band(size, line);
        return .{ .size = size, .light = light, .heavy = band(size, line * 2), .double = .{ .lo = @max(0, light.lo - line), .hi = @min(size, light.hi + line) } };
    }

    fn meet(self: Axis, arm: Weight, opposite: Weight, sides: [2]Weight, from_end: bool) f32 {
        const reach = if (sides[0] == .heavy or sides[1] == .heavy)
            self.heavy
        else if (sides[0] != sides[1] or arm == opposite)
            if (sides[0] == .double or sides[1] == .double) self.double else self.light
        else if (sides[0] == .none)
            self.light
        else
            return if (from_end) self.light.hi else self.light.lo;
        return if (from_end) reach.lo else reach.hi;
    }
};

fn lineShape(arms: Arms, width: f32, height: f32, line: f32) Shape {
    const x = Axis.of(width, line);
    const y = Axis.of(height, line);
    var result: Shape = .{};
    for (arms, 0..) |arm, side| {
        if (arm == .none) continue;
        const vertical = side >= 2;
        const from_end = side % 2 == 1;
        const along = if (vertical) y else x;
        const across = if (vertical) x else y;
        const sides = if (vertical) arms[0..2].* else arms[2..4].*;
        const meet = along.meet(arm, arms[side ^ 1], sides, from_end);
        for (0..if (arm == .double) 2 else 1) |strip| {
            const at: Band = switch (arm) {
                .double => if (strip == 0) .{ .lo = across.double.lo, .hi = across.light.lo } else .{ .lo = across.light.hi, .hi = across.double.hi },
                .heavy => across.heavy,
                else => across.light,
            };
            const opening = if (from_end) along.light.hi else along.light.lo;
            const end = if (arm == .double and sides[strip] == .double) opening else meet;
            const run: Band = if (from_end) .{ .lo = end, .hi = along.size } else .{ .lo = 0, .hi = end };
            if (vertical) result.add(at.lo, run.lo, at.hi, run.hi) else result.add(run.lo, at.lo, run.hi, at.hi);
        }
    }
    return result;
}

fn dashShape(d: Dashes, width: f32, height: f32, line: f32) Shape {
    const along = if (d.vertical) height else width;
    const at = band(if (d.vertical) width else height, if (d.heavy) line * 2 else line);
    const count: f32 = @floatFromInt(d.count);
    const wanted = if (d.count > 2) @max(4, line) else if (d.vertical or d.heavy) line * 2 else line;
    const gap = @min(wanted, @floor(along / (2 * count)));
    const dash = @floor((along - count * gap) / count);
    var spare = along - count * (gap + dash);
    var start: f32 = if (d.vertical) 0 else @floor(gap / 2);
    var result: Shape = .{};
    for (0..d.count) |_| {
        const end = start + dash + @min(spare, 1);
        spare -= @min(spare, 1);
        if (d.vertical) result.add(at.lo, start, at.hi, end) else result.add(start, at.lo, end, at.hi);
        start = end + gap;
    }
    return result;
}

fn eighths(size: f32, k: f32) f32 {
    return @round(size * k / 8);
}

// Quadrants by bit: upper left 1, upper right 2, lower left 4, lower right 8.
const quadrant_blocks = [_]u4{ 4, 8, 1, 1 | 4 | 8, 1 | 8, 1 | 2 | 4, 1 | 2 | 8, 2, 2 | 4, 2 | 4 | 8 };

/// A block element: eighths at `round(size·k/8)`, so a half splits an odd
/// cell the same way in every cell and two halves meet with no gap.
fn blockShape(cp: u21, w: f32, h: f32) Shape {
    const x4 = eighths(w, 4);
    const y4 = eighths(h, 4);
    var result: Shape = .{};
    const quadrants: u4 = if (cp >= 0x2596) quadrant_blocks[cp - 0x2596] else 0;
    if (quadrants != 0) {
        if (quadrants & 1 != 0) result.add(0, 0, x4, y4);
        if (quadrants & 2 != 0) result.add(x4, 0, w, y4);
        if (quadrants & 4 != 0) result.add(0, y4, x4, h);
        if (quadrants & 8 != 0) result.add(x4, y4, w, h);
        return result;
    }
    switch (cp) {
        0x2580 => result.add(0, 0, w, y4),
        0x2581...0x2588 => result.add(0, eighths(h, @floatFromInt(0x2588 - cp)), w, h),
        0x2589...0x258f => result.add(0, 0, eighths(w, @floatFromInt(0x2590 - cp)), h),
        0x2590 => result.add(x4, 0, w, h),
        0x2591...0x2593 => {
            result.add(0, 0, w, h);
            result.alpha = @intCast(64 * (cp - 0x2590) - 1);
        },
        0x2594 => result.add(0, 0, w, eighths(h, 1)),
        0x2595 => result.add(eighths(w, 7), 0, w, h),
        else => {},
    }
    return result;
}

const Smooth = struct { arms: u4 = 0, arcs: u4 = 0, diagonals: u2 = 0, full_end: u4 = 0, filled: ?bool = null };

const branch_lines = lines: {
    const flat = 0x03;
    const upright = 0x0c;
    const tl = 0x10;
    const tr = 0x20;
    const bl = 0x40;
    const br = 0x80;
    break :lines [_]u8{
        flat,           upright,        flat,              flat,              upright,           upright,
        br,             bl,             tr,                tl,                upright | tr,      upright | br,
        tr | br,        upright | tl,   upright | bl,      tl | bl,           bl | flat,         br | flat,
        br | bl,        tl | flat,      tr | flat,         tr | tl,           upright | tl | tr, upright | bl | br,
        flat | bl | tl, flat | tr | br, upright | tl | br, upright | tr | bl, flat | tl | br,    flat | tr | bl,
    };
};

const node_arms = [_]u4{ 0, 2, 1, 3, 8, 4, 12, 10, 9, 6, 5, 14, 13, 11, 7, 15 };

fn smoothOf(cp: u21) Smooth {
    if (cp >= 0xf5ee) return .{ .arms = node_arms[(cp - 0xf5ee) / 2], .filled = cp % 2 == 0 };
    if (cp >= 0x2571 and cp <= 0x2573) return .{ .diagonals = @intCast(cp - 0x2570) };
    if (cp < 0xf5d0) return .{ .arcs = ([_]u4{ 8, 4, 1, 2 })[cp - 0x256d] };
    const line = branch_lines[cp - 0xf5d0];
    const fades = cp >= 0xf5d2 and cp <= 0xf5d5;
    return .{ .arms = @truncate(line), .arcs = @intCast(line >> 4), .full_end = if (fades) @as(u4, 1) << @intCast(cp - 0xf5d2) else 0 };
}

fn arcCurve(t: f32) f32 {
    return t * t * (3 + t) / 4;
}

fn arcDistance(at: [2]f32, radius: f32) f32 {
    if (at[0] >= radius - 1) return @abs(at[1]);
    if (at[1] >= radius - 1) return @abs(at[0]);
    var nearest: f32 = std.math.floatMax(f32);
    for (0..129) |k| {
        const t = @as(f32, @floatFromInt(k)) / 128;
        nearest = @min(nearest, std.math.hypot(at[0] - radius * arcCurve(t), at[1] - radius * arcCurve(1 - t)));
    }
    return nearest;
}

fn taken(spare: *u16, wanted: u16) u16 {
    if (spare.* < wanted) return 0;
    spare.* -= wanted;
    return 1;
}

fn brailleDots(pattern: u8, width: u16, height: u16, out: []u8) void {
    var gap = [2]u16{ width / 4, height / 8 };
    var margin = [2]u16{ gap[0] / 2, gap[1] / 2 };
    var dot = @min(gap[0], gap[1]);
    var spare = [2]u16{ width - 2 * margin[0] - gap[0] - 2 * dot, height - 2 * margin[1] - 3 * gap[1] - 4 * dot };
    if (dot == 0 and spare[0] >= 2 and spare[1] >= 4) {
        dot = 1;
        spare = .{ spare[0] - 2, spare[1] - 4 };
    }
    for (&margin, &gap, &spare, [_]u16{ 1, 3 }) |*edge_gap, *between, *left, gaps| {
        if (edge_gap.* == 0) edge_gap.* = taken(left, 2);
        between.* += taken(left, gaps);
        edge_gap.* += taken(left, 2);
    }
    dot += @intFromBool(spare[0] >= 2 and spare[1] >= 4);
    @memset(out, 0);
    for (0..8) |bit| {
        if (pattern >> @intCast(bit) & 1 == 0) continue;
        const column = if (bit < 6) bit / 3 else bit - 6;
        const row = if (bit < 6) bit % 3 else 3;
        const left = margin[0] + column * (dot + gap[0]);
        const top = margin[1] + row * (dot + gap[1]);
        for (top..top + dot) |y| @memset(out[y * width + left ..][0..dot], 255);
    }
}

const Strip = struct { drawing: u21, y: f32, height: f32 };
const Underline = struct { shape: Shape = .{}, strip: ?Strip = null };

const curly_strips = 0x110000;
const dotted_strips = 0x120000;

pub fn underline(style: model.Underline, cell: u16, width: f32, height: f32, position: f32, line: f32) Underline {
    const lowest = height + @floor(height / 4);
    const top = @min(position, lowest - line);
    var result: Underline = .{};
    switch (style) {
        .none => {},
        .single => result.shape.add(0, top, width, top + line),
        .double => {
            const between = @min(position, lowest - 2 * line);
            result.shape.add(0, between - line, width, between);
            result.shape.add(0, between + line, width, between + 2 * line);
        },
        .dashed => {
            const dash: f32 = @floatFromInt(cell / 3 + 1);
            result.shape.add(0, top, @min(dash, width), top + line);
            if (2 * dash < width) result.shape.add(2 * dash, top, width, top + line);
        },
        .curly => {
            const above = @ceil(line / 2);
            const crest = @floor(@min(position, lowest - waveHeight(cell) - line));
            result.strip = .{ .drawing = curly_strips + @as(u21, cell), .y = crest - above, .height = @ceil(above + waveHeight(cell) + line / 2) };
        },
        .dotted => {
            const beyond = @ceil(dotRadius(line) - line / 2);
            result.strip = .{ .drawing = dotted_strips + @as(u21, cell), .y = @min(position, lowest - line - beyond) - beyond, .height = line + 2 * beyond };
        },
    }
    return result;
}

fn waveHeight(cell: u16) f32 {
    return @as(f32, @floatFromInt(cell)) / std.math.pi;
}

fn dotRadius(line: f32) f32 {
    return line * std.math.sqrt1_2;
}

fn waveDistance(from_middle: f32, below_crest: f32, half_width: f32, amplitude: f32) f32 {
    var nearest: f32 = std.math.floatMax(f32);
    for (0..129) |k| {
        const t = @as(f32, @floatFromInt(k)) / 128;
        const s = 1 - t;
        const x = half_width * (t * t * t + 3 * t * t * s * 0.6 + 3 * t * s * s * 0.4);
        const y = amplitude * (t * t * t + 3 * t * t * s);
        nearest = @min(nearest, std.math.hypot(from_middle - x, below_crest - y));
    }
    return nearest;
}

fn underlineStrip(drawing: u21, width: u16, height: u16, line: u16, out: []u8) void {
    const cell: u16 = @truncate(drawing);
    const w: f32 = @floatFromInt(width);
    const thick: f32 = @floatFromInt(line);
    const radius = dotRadius(thick);
    const nominal: f32 = @floatFromInt(cell);
    const dots = @max(1, @min(@ceil(nominal / (4 * radius)), @floor(nominal / (3 * radius)), @floor(nominal / (2 * radius + 1))));
    for (out, 0..) |*pixel, i| {
        const px = @as(f32, @floatFromInt(i % width)) + 0.5;
        const py = @as(f32, @floatFromInt(i / width)) + 0.5;
        const ink = if (drawing >= dotted_strips)
            radius + 0.5 - std.math.hypot(@mod(px, w / dots) - w / dots / 2, py - @as(f32, @floatFromInt(height)) / 2)
        else
            thick / 2 + 0.5 - waveDistance(@abs(px - w / 2), py - @ceil(thick / 2), w / 2, waveHeight(cell));
        pixel.* = @intFromFloat(@round(std.math.clamp(ink, 0, 1) * 255));
    }
}

pub fn coverage(cp: u21, width: u16, height: u16, line: u16, out: []u8) void {
    if (cp >= curly_strips) return underlineStrip(cp, width, height, line, out);
    if (cp >= 0x2800 and cp <= 0x28ff) return brailleDots(@truncate(cp), width, height, out);
    const smooth = smoothOf(cp);
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const thin: f32 = @floatFromInt(@min(line, width, height));
    const half = thin / 2;
    const cx = band(w, thin).lo + half;
    const cy = band(h, thin).lo + half;
    const radius = @min(cx, cy, w - cx, h - cy);
    const arm_start = if (smooth.filled == null) -half else radius - half;
    const bend = @min(w, h) / 2;
    const slant = std.math.hypot(w, h);
    for (out, 0..) |*pixel, i| {
        const px = @as(f32, @floatFromInt(i % width)) + 0.5;
        const py = @as(f32, @floatFromInt(i / width)) + 0.5;
        const dx = px - cx;
        const dy = py - cy;
        var ink: f32 = 0;
        for ([_][2]f32{ .{ -dx, dy }, .{ dx, dy }, .{ -dy, dx }, .{ dy, dx } }, 0..) |arm, side| {
            if (smooth.arms >> @intCast(side) & 1 != 0 and arm[0] > arm_start) ink = @max(ink, half + 0.5 - @abs(arm[1]));
        }
        for ([_][2]f32{ .{ -dx, -dy }, .{ dx, -dy }, .{ -dx, dy }, .{ dx, dy } }, 0..) |toward, corner| {
            if (smooth.arcs >> @intCast(corner) & 1 != 0) ink = @max(ink, half + 0.5 - arcDistance(toward, bend));
        }
        if (smooth.diagonals & 1 != 0) ink = @max(ink, half + 0.5 - @abs(h * px + w * py - w * h) / slant);
        if (smooth.diagonals & 2 != 0) ink = @max(ink, half + 0.5 - @abs(h * px - w * py) / slant);
        if (smooth.filled) |filled| {
            const from_centre = std.math.hypot(dx, dy);
            ink = @max(ink, if (filled) radius + 0.5 - from_centre else half + 0.5 - @abs(from_centre - radius + half));
        }
        const strength: f32 = switch (smooth.full_end) {
            1 => (w + 0.5 - px) / w,
            2 => (px + 0.5) / w,
            4 => (h + 0.5 - py) / h,
            8 => (py + 0.5) / h,
            else => 1,
        };
        pixel.* = @intFromFloat(@round(std.math.clamp(ink, 0, 1) * strength * 255));
    }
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

test "an underline's lines, dashes, dots and wave are Ghostty's, meet the next cell's, and stay within a quarter cell of their own" {
    const Lines = struct { style: model.Underline, width: f32 = 18, position: f32 = 36, rects: []const test_render.R };
    for ([_]Lines{
        .{ .style = .none, .rects = &.{} },
        .{ .style = .single, .rects = &.{.{ 0, 36, 18, 2 }} },
        .{ .style = .double, .rects = &.{ .{ 0, 34, 18, 2 }, .{ 0, 38, 18, 2 } } },
        .{ .style = .dashed, .rects = &.{ .{ 0, 36, 7, 2 }, .{ 14, 36, 4, 2 } } },
        .{ .style = .dashed, .width = 19, .rects = &.{ .{ 0, 36, 7, 2 }, .{ 14, 36, 5, 2 } } },
        .{ .style = .single, .position = 60, .rects = &.{.{ 0, 48, 18, 2 }} },
        .{ .style = .double, .position = 60, .rects = &.{ .{ 0, 44, 18, 2 }, .{ 0, 48, 18, 2 } } },
        .{ .style = .dashed, .position = 60, .rects = &.{ .{ 0, 48, 7, 2 }, .{ 14, 48, 4, 2 } } },
    }) |case| try test_render.expectShape(case.rects, 255, underline(case.style, 18, case.width, 40, case.position, 2).shape);

    var out: [20 * 20]u8 = undefined;
    const Strips = struct { style: model.Underline, position: f32 = 36, y: f32, height: u16 };
    for ([_]Strips{
        .{ .style = .curly, .y = 35, .height = 8 },
        .{ .style = .curly, .position = 60, .y = 41, .height = 8 },
        .{ .style = .dotted, .y = 35, .height = 4 },
        .{ .style = .dotted, .position = 60, .y = 46, .height = 4 },
    }) |case| for ([_]u16{ 17, 18, 19 }) |w| {
        errdefer std.debug.print("{t} at {d}, {d} px wide\n", .{ case.style, case.position, w });
        const strip = underline(case.style, 18, @floatFromInt(w), 40, case.position, 2).strip.?;
        try std.testing.expectEqual(case.y, strip.y);
        try std.testing.expectEqual(@as(f32, @floatFromInt(case.height)), strip.height);
        const pixels = out[0 .. @as(usize, w) * case.height];
        coverage(strip.drawing, w, case.height, 2, pixels);
        for (0..case.height) |y| for (0..w) |x| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(pixels[y * w + x])), @as(f32, @floatFromInt(pixels[y * w + w - 1 - x])), 1);
        if (case.style == .curly) {
            const trough = [_]usize{ 0, w - 1 };
            for (trough) |x| try std.testing.expect(pixels[6 * w + x] > 200);
            for (trough) |x| try std.testing.expectEqual(@as(u8, 0), pixels[w + x]);
            try std.testing.expect(pixels[w + w / 2] > 200);
            try std.testing.expectEqual(@as(u8, 0), pixels[6 * w + w / 2]);
        } else {
            var dots: usize = 0;
            for (1..w) |x| dots += @intFromBool(pixels[w + x] > 127 and pixels[w + x - 1] <= 127);
            dots += @intFromBool(pixels[w] > 127);
            try std.testing.expectEqual(@as(usize, 4), dots);
        }
    };
}

test "box-drawing, block and branch characters connect at cell edges at odd and even sizes, and braille's dots are square and evenly spaced from cell to cell" {
    for ([_]f32{ 7, 8, 15, 32 }) |w| {
        const line = shape(drawn("─").?, w, w * 2, 1);
        try std.testing.expectEqual(@as(f32, 0), line.rects[0].x);
        try std.testing.expectEqual(w, line.rects[1].x + line.rects[1].w);
        try std.testing.expectEqual(line.rects[0].y, line.rects[1].y);
        const corner = shape(drawn("┌").?, w, w * 2, 1);
        try std.testing.expectEqual(w, corner.rects[0].x + corner.rects[0].w);
        try std.testing.expectEqual(w * 2, corner.rects[1].y + corner.rects[1].h);
    }
    try std.testing.expect(drawn("a") == null);
    try std.testing.expect(drawn("─́") == null);
    try std.testing.expect(drawn("éa") == null);
    try std.testing.expect(drawn("\u{24ff}") == null);
    try std.testing.expect(drawn("\u{25a0}") == null);
    try std.testing.expect(drawn("\u{27ff}") == null);
    try std.testing.expect(drawn("\u{2900}") == null);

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
        try test_render.expectShape(row.even, row.alpha, shape(d, 8, 16, 1));
        try test_render.expectShape(row.odd, row.alpha, shape(d, 9, 17, 1));
    }

    const step: f32 = 8.4;
    for (0..40) |col| try std.testing.expectEqual(edge(0.3, step, col + 1) - edge(0.3, step, col), @round(edge(0.3, step, col + 1) - edge(0.3, step, col)));

    try std.testing.expect(drawn("\u{f5cf}") == null);
    try std.testing.expect(drawn("\u{f60e}") == null);
    var out: [36 * 36]u8 = undefined;
    const raster = struct {
        fn of(cp: u21, width: u16, height: u16, line: u16, pixels: []u8) !Drawn {
            var text: [3]u8 = undefined;
            _ = try std.unicode.utf8Encode(cp, &text);
            const d = drawn(&text) orelse return error.TestNotDrawn;
            if (d == .smooth) {
                coverage(cp, width, height, line, pixels);
                return d;
            }
            @memset(pixels, 0);
            const s = shape(d, @floatFromInt(width), @floatFromInt(height), @floatFromInt(line));
            for (s.rects[0..s.len]) |r| for (@intFromFloat(r.y)..@intFromFloat(r.y + r.h)) |y| @memset(pixels[y * width ..][@intFromFloat(r.x)..@intFromFloat(r.x + r.w)], 255);
            return d;
        }
    }.of;
    const pictures =
        "0007c000007fe0042108406318c6000000000000000000000000000000000000000000000000000000000427000042738006378000637bc0" ++
        "0421c000421ce00631c000631ce00007084000738400078c60007bc60001c840001ce40001cc60001ce60427084042738404278c60637884" ++
        "06378c60427bc60637bc40637bc60421c840421ce40421cc60631c840631cc60421ce60631ce40631ce60427c000427ce00427f800427fe0" ++
        "0637c000637ce00637fc00637fe00007c840007ce40007f840007fe40007cc60007ce60007fc60007fe60427c840427ce40427f840427fe4" ++
        "0427cc60637c840637cc60427ce60427fc60637ce40637fc40427fe60637fe40637ce60637fc60637fe60000000000000000000000000000" ++
        "00f83e00a5294a04e13800a578000ad0bc004390e00a53c000a5a1e000e1384000794a00f0b4a00390e40003d4a007a16a04e13840a5694a" ++
        "0ad0b4a04390e40a52d4a0a5a16a04f83e00a57c000ad83e000f83e40007d4a00f836a04f93e40a57d4a0ad836a000000000000000000000" ++
        "00000000000000000000000000000001c000001084000700004210000001ce000018c6000738006318000007f8006318840007ce004218c6";
    for (0x2500..0x2580) |cp| {
        errdefer std.debug.print("U+{X}\n", .{cp});
        const d = try raster(@intCast(cp), 5, 5, 1, out[0..25]);
        var sides: [4]u5 = @splat(0);
        if (d == .lines) {
            var picture: u25 = 0;
            for (out[0..25], 0..) |pixel, i| picture |= @as(u25, @intFromBool(pixel == 255)) << @intCast(i);
            try std.testing.expectEqual(try std.fmt.parseInt(u25, pictures[(cp - 0x2500) * 7 ..][0..7], 16), picture);
            for (0..5) |k| for ([_]usize{ k * 5, k * 5 + 4, k, 20 + k }, &sides) |i, *side| {
                side.* |= @as(u5, @intFromBool(out[i] == 255)) << @intCast(k);
            };
        } else if (cp >= 0x256d and cp <= 0x2570) {
            sides = ([_][4]u5{ .{ 0, 4, 0, 4 }, .{ 4, 0, 0, 4 }, .{ 4, 0, 4, 0 }, .{ 0, 4, 4, 0 } })[cp - 0x256d];
        } else continue;
        for ([_][3]u16{ .{ 8, 16, 1 }, .{ 9, 17, 1 }, .{ 16, 33, 2 }, .{ 15, 32, 2 }, .{ 13, 7, 1 } }) |size| {
            const w: usize = size[0];
            const h: usize = size[1];
            const t: usize = size[2];
            _ = try raster(@intCast(cp), size[0], size[1], size[2], out[0 .. w * h]);
            for (sides, 0..) |weight, side| {
                const n = if (side < 2) h else w;
                const light = (n - t) / 2;
                const heavy = (n - 2 * t) / 2;
                for (0..n) |k| {
                    const inked = switch (weight) {
                        4 => k >= light and k < light + t,
                        6 => k >= heavy and k < heavy + 2 * t,
                        10 => (k >= light - t and k < light) or (k >= light + t and k < light + 2 * t),
                        else => false,
                    };
                    const at = if (side < 2) k * w + side * (w - 1) else (side - 2) * (h - 1) * w + k;
                    try std.testing.expectEqual(@as(u8, if (inked) 255 else 0), out[at]);
                }
            }
        }
    }
    for ([_]u21{ 0x2504, 0x2505, 0x2506, 0x2507, 0x2508, 0x2509, 0x250a, 0x250b, 0x254c, 0x254d, 0x254e, 0x254f }, [_][2][]const u8{
        .{ ".####..###..###.", "..#######.....#######.....#######..." },
        .{ ".####..###..###.", "..#######.....#######.....#######..." },
        .{ "#######....#######....######....", "#######.....#######.....#######....." },
        .{ "#######....#######....######....", "#######.....#######.....#######....." },
        .{ ".##..##..##..##.", "..#####....#####....#####....#####.." },
        .{ ".##..##..##..##.", "..#####....#####....#####....#####.." },
        .{ "####....####....####....####....", "#####....#####....#####....#####...." },
        .{ "####....####....####....####....", "#####....#####....#####....#####...." },
        .{ "#######.#######.", "..#############.....#############..." },
        .{ ".######..######.", "....#########.........#########....." },
        .{ "##############..##############..", "#########.........#########........." },
        .{ "##############..##############..", "#########.........#########........." },
    }) |cp, runs| {
        errdefer std.debug.print("U+{X}\n", .{cp});
        const vertical = cp & 2 != 0;
        for ([_][3]u16{ .{ 16, 32, 1 }, .{ 36, 36, 5 } }, runs) |size, run| {
            const w: usize, const h: usize, const t: usize = .{ size[0], size[1], size[2] };
            _ = try raster(cp, size[0], size[1], size[2], out[0 .. w * h]);
            const thick = t * (1 + (cp & 1));
            const lo = ((if (vertical) w else h) - thick) / 2;
            for (0..h) |y| for (0..w) |x| {
                const across = if (vertical) x else y;
                const inked = run[if (vertical) y else x] == '#' and across >= lo and across < lo + thick;
                try std.testing.expectEqual(@as(u8, if (inked) 255 else 0), out[y * w + x]);
            };
        }
    }
    for ([_]u4{ 0b0110, 0b1001, 0b1111 }, 0x2571..) |corners, cp| {
        _ = try raster(@intCast(cp), 9, 17, 1, out[0 .. 9 * 17]);
        for ([_]usize{ 0, 8, 16 * 9, 16 * 9 + 8 }, 0..) |at, corner| try std.testing.expectEqual(corners >> @intCast(corner) & 1 != 0, out[at] > 127);
    }
    for ([_][2]usize{ .{ 10, 18 }, .{ 6, 18 }, .{ 6, 14 }, .{ 10, 14 } }, [_]u21{ 0xf5d6, 0xf5d7, 0xf5d9, 0xf5d8 }, 0x256d..) |bend, branch, cp| {
        _ = try raster(@intCast(cp), 17, 33, 1, out[0 .. 17 * 33]);
        try std.testing.expectEqual(@as(u8, 0), out[16 * 17 + 8]);
        try std.testing.expect(out[bend[1] * 17 + bend[0]] > 127);
        var same: [17 * 33]u8 = undefined;
        coverage(branch, 17, 33, 1, &same);
        try std.testing.expectEqualSlices(u8, &same, out[0 .. 17 * 33]);
    }
    var large: [256 * 256]u8 = undefined;
    coverage(0x256d, 256, 256, 1, &large);
    try std.testing.expect(large[154 * 256 + 156] > 127);
    const touched_edges = "3c1248a965eeedddbbb777ffffffff00221133884" ++ "4ccaa996655eeddbb77ff";
    for (touched_edges, 0xf5d0..0xf60e) |hex, cp| {
        var text: [3]u8 = undefined;
        _ = try std.unicode.utf8Encode(@intCast(cp), &text);
        const branch = drawn(&text).?.smooth;
        const want = try std.fmt.charToDigit(hex, 16);
        const faint: usize = if (cp >= 0xf5d2 and cp <= 0xf5d5) ([_]usize{ 1, 0, 3, 2 })[cp - 0xf5d2] else 4;
        for ([_][3]u16{ .{ 32, 16, 2 }, .{ 17, 33, 2 }, .{ 20, 8, 1 }, .{ 8, 20, 1 }, .{ 19, 7, 1 }, .{ 7, 19, 1 } }) |size| {
            const w: usize = size[0];
            const h: usize = size[1];
            coverage(branch, size[0], size[1], size[2], out[0 .. w * h]);
            const cross = shape(drawn("┼").?, @floatFromInt(w), @floatFromInt(h), @floatFromInt(size[2]));
            for (0..4) |side| if (cp < 0xf5ee or (side < 2) == (w > h)) for (0..if (side < 2) h else w) |k| {
                const i = if (side < 2) k * w + side * (w - 1) else (side - 2) * (h - 1) * w + k;
                const line = if (side < 2) cross.rects[0].y else cross.rects[2].x;
                const at: f32 = @floatFromInt(k);
                const full = want >> @intCast(side) & 1 != 0 and at >= line and at < line + cross.rects[0].h;
                errdefer std.debug.print("U+{X} {d}x{d} side {d} pixel {d}: {d}\n", .{ cp, w, h, side, k, out[i] });
                try std.testing.expectEqual(@as(u8, if (full) 255 else 0), if (side == faint) out[i] >> 6 else out[i]);
            };
        }
    }
    const inked_corners = "0000008421" ++ "28a14548c1233c5a9696" ++ "f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0";
    for (inked_corners, 0xf5d0..) |hex, cp| {
        coverage(@intCast(cp), 17, 17, 2, out[0 .. 17 * 17]);
        const want = try std.fmt.charToDigit(hex, 16);
        for (0..4) |corner| try std.testing.expectEqual(want >> @intCast(corner) & 1 != 0, out[(6 + 3 * (corner >> 1)) * 17 + 6 + 3 * (corner & 1)] > 127);
        if (cp >= 0xf5d2 and cp <= 0xf5d5) try std.testing.expectEqual(@as(u8, 135), out[8 * 17 + 8]);
        if (cp >= 0xf5ee) try std.testing.expectEqual(@as(u8, 1), out[3 * 17 + 3] >> 7);
    }

    const Braille = struct { size: [2]u16, dot: usize, columns: [2]usize, rows: [4]usize };
    for ([_]Braille{
        .{ .size = .{ 18, 40 }, .dot = 4, .columns = .{ 2, 11 }, .rows = .{ 3, 13, 23, 33 } },
        .{ .size = .{ 10, 21 }, .dot = 2, .columns = .{ 1, 6 }, .rows = .{ 2, 7, 12, 17 } },
        .{ .size = .{ 8, 17 }, .dot = 2, .columns = .{ 1, 5 }, .rows = .{ 1, 5, 9, 13 } },
        .{ .size = .{ 7, 14 }, .dot = 1, .columns = .{ 1, 4 }, .rows = .{ 2, 5, 8, 11 } },
        .{ .size = .{ 3, 7 }, .dot = 1, .columns = .{ 0, 2 }, .rows = .{ 1, 2, 3, 4 } },
    }) |case| for ([_]u21{ 0x2800, 0x2801, 0x2802, 0x2804, 0x2808, 0x2810, 0x2820, 0x2840, 0x2880, 0x28ff }) |cp| {
        errdefer std.debug.print("U+{X} at {d}x{d}\n", .{ cp, case.size[0], case.size[1] });
        const w: usize = case.size[0];
        const h: usize = case.size[1];
        try std.testing.expect(try raster(cp, case.size[0], case.size[1], 1, out[0..720]) == .smooth);
        for (0..h) |y| for (0..w) |x| {
            var inked = false;
            for ([_][2]usize{ .{ 0, 0 }, .{ 0, 1 }, .{ 0, 2 }, .{ 1, 0 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 3 }, .{ 1, 3 } }, 0..) |place, bit| {
                const left = case.columns[place[0]];
                const top = case.rows[place[1]];
                if (cp >> @intCast(bit) & 1 != 0 and x >= left and x < left + case.dot and y >= top and y < top + case.dot) inked = true;
            }
            try std.testing.expectEqual(@as(u8, if (inked) 255 else 0), out[y * w + x]);
        };
    };
}
