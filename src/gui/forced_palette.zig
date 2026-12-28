//! The forced palette: maps any colour to the nearest of the theme's 16.
const std = @import("std");

pub const Nearest = struct {
    colors: [16]u24,
    last_rgb: ?u24 = null,
    last: u24 = 0,

    pub fn init(palette: *const [16]u24) Nearest {
        return .{ .colors = palette.* };
    }

    pub fn map(self: *Nearest, rgb: u24) u24 {
        if (self.last_rgb) |held| if (held == rgb) return self.last;
        var best: usize = 0;
        var best_distance: u32 = std.math.maxInt(u32);
        for (self.colors, 0..) |candidate, index| {
            const distance = distanceSquared(rgb, candidate);
            if (distance < best_distance) {
                best = index;
                best_distance = distance;
            }
        }
        self.last_rgb = rgb;
        self.last = self.colors[best];
        return self.last;
    }
};

fn distanceSquared(a: u24, b: u24) u32 {
    var sum: u32 = 0;
    inline for (.{ 16, 8, 0 }) |shift| {
        const delta = @as(i32, @intCast((a >> shift) & 0xff)) - @as(i32, @intCast((b >> shift) & 0xff));
        sum += @intCast(delta * delta);
    }
    return sum;
}

test "forced palette maps a colour to the nearest of the theme's 16" {
    const palette = @import("../desk/theme.zig").Theme{};
    var nearest = Nearest.init(palette.palette[0..16]);
    for (palette.palette[0..16]) |color| try std.testing.expectEqual(color, nearest.map(color));
    for (palette.palette[0..16]) |color| {
        const off: u24 = if (color & 0xff == 0xff) color - 1 else color + 1;
        try std.testing.expectEqual(color, nearest.map(off));
    }
    try std.testing.expectEqual(palette.palette[0], nearest.map(0x050505));
    try std.testing.expectEqual(palette.palette[15], nearest.map(0xfafafa));
}

test "forced palette keeps Theme{}'s six saturated primaries in their own hue slots" {
    const palette = @import("../desk/theme.zig").Theme{};
    var nearest = Nearest.init(palette.palette[0..16]);
    const primaries = [_]u24{ 0xff0000, 0x00ff00, 0xffff00, 0x0000ff, 0xff00ff, 0x00ffff };
    for (primaries, 9..) |primary, slot| try std.testing.expectEqual(palette.palette[slot], nearest.map(primary));
}

test "forced palette answers a duplicate colour once, and the memo answers only a repeat" {
    var palette: [16]u24 = @splat(0x000000);
    palette[1] = 0xff0000;
    palette[4] = 0x0000ff;
    palette[9] = 0xff0000;
    var nearest = Nearest.init(&palette);
    try std.testing.expectEqual(@as(u24, 0xff0000), nearest.map(0xff8000));
    try std.testing.expectEqual(@as(u24, 0x0000ff), nearest.map(0x2020ff));
    try std.testing.expectEqual(@as(u24, 0x0000ff), nearest.map(0x2020ff));
    try std.testing.expectEqual(@as(u24, 0xff0000), nearest.map(0xff8000));
}
