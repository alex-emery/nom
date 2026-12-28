//! The copy shine: at each moment of its 400 ms, the selected text's scale and a leaning band's place and strength.
const std = @import("std");

pub const ms: u32 = 400;

/// The selection's box on screen, in pixels.
pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

/// One moment: the selected glyphs' scale about the box's centre, and the
/// band leaning like "/": its left and right at the box's bottom, its top
/// `lean` to the right, and its strength, a fraction of white at its peak.
pub const Frame = struct { scale: f32, band_x0: f32, band_x1: f32, lean: f32, alpha: f32 };

/// The shine t_ms after a copy of `cells` cells, or null once it is over:
/// the scale peaks at 102% halfway, the band sweeps once left to right at
/// 30% white, fading in over the first fifth and out over the last, half as
/// strong on a selection over 2,000 cells.
pub fn at(t_ms: u32, box: Box, cells: u64) ?Frame {
    if (t_ms >= ms) return null;
    const p = @as(f32, @floatFromInt(t_ms)) / ms;
    const width = @max(box.h, box.w / 4);
    const lean = box.h / 2;
    const x0 = box.x - width - lean + p * (box.w + width + lean);
    const strength: f32 = if (cells > 2000) 0.15 else 0.3;
    return .{ .scale = 1 + 0.02 * @sin(std.math.pi * p), .band_x0 = x0, .band_x1 = x0 + width, .lean = lean, .alpha = strength * @min(1, @min(p, 1 - p) * 5) };
}

test "the shine scales the selection to 102% at its middle while the band crosses it, fading in and out, half as strong on a large selection, and ends at 400 ms" {
    const box: Box = .{ .x = 100, .y = 50, .w = 200, .h = 20 };
    const start = at(0, box, 10).?;
    try std.testing.expectEqual(@as(f32, 1), start.scale);
    try std.testing.expectEqual(@as(f32, 0), start.alpha);
    // The band starts wholly left of the box, its top corner at the box's left.
    try std.testing.expectEqual(box.x, start.band_x1 + start.lean);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), at(80, box, 10).?.alpha, 1e-6);
    const middle = at(200, box, 10).?;
    try std.testing.expectApproxEqAbs(@as(f32, 1.02), middle.scale, 1e-6);
    try std.testing.expectApproxEqAbs(box.x + box.w / 2, (middle.band_x0 + middle.band_x1 + middle.lean) / 2, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), at(320, box, 10).?.alpha, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.15), at(200, box, 2001).?.alpha, 1e-6);
    try std.testing.expectEqual(@as(?Frame, null), at(400, box, 10));
}
