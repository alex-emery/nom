//! A floating window's bounds as the person drags it: moved, resized by an edge, kept inside the tab; the resize pointer over an edge; which float a press raises; and Minimize All's toggle.
const std = @import("std");
const api = @import("../rex/api.zig");
const config = @import("config.zig");

/// x, y, w, h: fractions of the tab, as rex's bounds.
pub const Bounds = api.Rect;
pub const Edge = packed struct { left: bool = false, right: bool = false, top: bool = false, bottom: bool = false };
/// The edge's grab width in pixels, and the least share of the tab a float
/// keeps each way.
pub const band_px = 6;
pub const min_size = 0.1;

pub fn edgeAt(w: f64, h: f64, x: f64, y: f64) Edge {
    return .{ .left = x < band_px, .right = x >= w - band_px, .top = y < band_px, .bottom = y >= h - band_px };
}

/// The pointer over an edge: null on none.
pub fn cursor(e: Edge) ?[*:0]const u8 {
    const across = e.left or e.right;
    const down = e.top or e.bottom;
    if (across and down) return if (e.left == e.top) "nwse-resize" else "nesw-resize";
    return if (across) "ew-resize" else if (down) "ns-resize" else null;
}

/// Moved by dx, dy (fractions of the tab), the whole float kept inside.
pub fn moved(b: Bounds, dx: f64, dy: f64) Bounds {
    return .{ within(b[0] + dx, 0, 1 - b[2]), within(b[1] + dy, 0, 1 - b[3]), b[2], b[3] };
}

/// The grabbed edges moved by dx, dy, inside the tab and at least min_size.
pub fn resized(b: Bounds, e: Edge, dx: f64, dy: f64) Bounds {
    var x0 = b[0];
    var y0 = b[1];
    var x1 = b[0] + b[2];
    var y1 = b[1] + b[3];
    if (e.left) x0 = within(x0 + dx, 0, x1 - min_size);
    if (e.right) x1 = @min(@max(x1 + dx, x0 + min_size), 1);
    if (e.top) y0 = within(y0 + dy, 0, y1 - min_size);
    if (e.bottom) y1 = @min(@max(y1 + dy, y0 + min_size), 1);
    return .{ x0, y0, x1 - x0, y1 - y0 };
}

fn within(v: f64, lo: f64, hi: f64) f64 {
    return @max(lo, @min(v, hi));
}

/// A rect inside from, at the same place inside to: a block of a float
/// while the float is dragged.
pub fn carried(r: api.Rect, from: Bounds, to: Bounds) api.Rect {
    const sx = to[2] / from[2];
    const sy = to[3] / from[3];
    return .{ to[0] + (r[0] - from[0]) * sx, to[1] + (r[1] - from[1]) * sy, r[2] * sx, r[3] * sy };
}

/// The corner of a w by h tab nearest the point x, y: where the minimized
/// floats' chips go when they are dragged there.
pub fn cornerAt(w: f64, h: f64, x: f64, y: f64) config.Corner {
    const right = x >= w / 2;
    return if (y >= h / 2) (if (right) .bottom_right else .bottom_left) else (if (right) .top_right else .top_left);
}

/// Whether a press on a block of layer raises it: a float that isn't the
/// front-most shown one.
pub fn raises(win: *const api.Window, layer: *const api.Layer) bool {
    if (layer.isTiled()) return false;
    var front: ?*const api.Layer = null;
    for (win.layerList()) |*l| if (!l.isTiled() and !l.minimized()) {
        front = l;
    };
    return front != layer;
}

/// Minimize All hides the floats while any is shown, else shows them all.
pub fn hidesAll(win: *const api.Window) bool {
    for (win.layerList()) |l| if (!l.isTiled() and !l.minimized()) return true;
    return false;
}

const testing = std.testing;

test "a float moves and resizes inside the tab by its header and every edge, keeps a tenth of it, carries its blocks, and a press raises it unless it is in front" {
    const b: Bounds = .{ 0.25, 0.25, 0.5, 0.5 };
    try testing.expectEqual(Bounds{ 0.5, 0.125, 0.5, 0.5 }, moved(b, 0.375, -0.125));
    try testing.expectEqual(Bounds{ 0, 0.5, 0.5, 0.5 }, moved(b, -1, 2));
    try testing.expectEqual(Bounds{ 0.25, 0.25, 0.75, 0.5 }, resized(b, .{ .right = true }, 0.5, 0.5));
    try testing.expectEqual(Bounds{ 0, 0.25, 0.75, 0.5 }, resized(b, .{ .left = true }, -0.5, 0));
    try testing.expectEqual(Bounds{ 0.25, 0.25, 0.5, 0.5 }, resized(b, .{}, 0.5, 0.5));
    const corner = resized(b, .{ .left = true, .top = true }, 1, 1);
    try testing.expectApproxEqAbs(0.65, corner[0], 1e-9);
    try testing.expectApproxEqAbs(min_size, corner[2], 1e-9);
    try testing.expectApproxEqAbs(min_size, corner[3], 1e-9);
    const low = resized(b, .{ .right = true, .bottom = true }, -1, 1);
    try testing.expect(@abs(low[2] - min_size) < 1e-9 and low[1] + low[3] == 1);
    for ([_]Bounds{ moved(b, 1, 1), resized(b, .{ .right = true, .bottom = true }, 1, 1), resized(b, .{ .left = true, .top = true }, -1, -1) }) |r|
        try testing.expect(r[0] >= 0 and r[1] >= 0 and r[0] + r[2] <= 1 and r[1] + r[3] <= 1);
    // The 6 px band in a 200 by 100 float: an edge, a corner, the middle.
    try testing.expectEqual(Edge{ .right = true }, edgeAt(200, 100, 197, 50));
    try testing.expectEqual(Edge{ .left = true, .bottom = true }, edgeAt(200, 100, 2, 99));
    try testing.expectEqual(Edge{}, edgeAt(200, 100, 6, 50));
    try testing.expectEqualStrings("nesw-resize", std.mem.span(cursor(.{ .left = true, .bottom = true }).?));
    try testing.expectEqualStrings("nwse-resize", std.mem.span(cursor(.{ .right = true, .bottom = true }).?));
    try testing.expectEqualStrings("ns-resize", std.mem.span(cursor(.{ .top = true }).?));
    try testing.expect(cursor(.{}) == null);
    // A chip dragged to a quadrant of a 200 by 100 tab goes to its corner.
    try testing.expectEqual(config.Corner.top_left, cornerAt(200, 100, 10, 10));
    try testing.expectEqual(config.Corner.top_right, cornerAt(200, 100, 100, 49));
    try testing.expectEqual(config.Corner.bottom_left, cornerAt(200, 100, 99, 50));
    try testing.expectEqual(config.Corner.bottom_right, cornerAt(200, 100, 199, 99));
    // A block in the float's right half stays its right half.
    try testing.expectEqual(api.Rect{ 0.5, 0, 0.5, 1 }, carried(.{ 0.5, 0.25, 0.25, 0.5 }, b, .{ 0, 0, 1, 1 }));

    // Raise: the float behind, not the front one, nor the tiled layer, nor
    // past a minimized one; Minimize All hides while one shows.
    const layers = [_]api.Layer{ .{ .kind = "tiled" }, .{}, .{}, .{ .state = "minimized" } };
    const win: api.Window = .{ .layers = &layers };
    try testing.expect(raises(&win, &layers[1]) and !raises(&win, &layers[2]) and !raises(&win, &layers[0]));
    try testing.expect(hidesAll(&win));
    const hidden = [_]api.Layer{ .{ .kind = "tiled" }, .{ .state = "minimized" } };
    try testing.expect(!hidesAll(&.{ .layers = &hidden }));
}
