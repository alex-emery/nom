//! Places one shaped glyph run's quads on the surface, clipped and scaled.
const geometry = @import("../geometry.zig");

pub fn appendRun(painter: anytype, run: anytype, x: f32, baseline: f32, fg: u32, clip: geometry.FRect, fit_scale: f32) !void {
    var pen = x;
    for (run) |glyph| {
        const entry = glyph.entry;
        const dx = pen + (@as(f32, @floatFromInt(entry.left)) + @as(f32, @floatFromInt(@divTrunc(glyph.x_offset, 64)))) * fit_scale;
        const dy = baseline - (@as(f32, @floatFromInt(entry.top)) + @as(f32, @floatFromInt(@divTrunc(glyph.y_offset, 64)))) * fit_scale;
        const dst: geometry.FRect = .{ .x = dx, .y = dy, .w = @as(f32, @floatFromInt(entry.w)) * fit_scale, .h = @as(f32, @floatFromInt(entry.h)) * fit_scale };
        const src: geometry.FRect = .{ .x = @floatFromInt(entry.x), .y = @floatFromInt(entry.y), .w = @floatFromInt(entry.w), .h = @floatFromInt(entry.h) };
        if (dst.x + dst.w >= clip.x and dst.x <= clip.x + clip.w and dst.y + dst.h >= clip.y and dst.y <= clip.y + clip.h) {
            painter.appendQuad(entry.sheet, src, dst, fg);
        }
        if (entry.sheet == .color) return;
        pen += @as(f32, @floatFromInt(glyph.x_advance)) / 64.0 * fit_scale;
    }
}
