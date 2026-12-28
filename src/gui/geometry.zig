//! The vertex, rect and quad shapes the GL renderer draws.
pub const Vertex = extern struct { position: [2]f32, color: [4]f32, uv: [2]f32 };
pub const Rect = extern struct { x: i32, y: i32, w: i32, h: i32 };
pub const FRect = @import("../term/fit.zig").Rect;

pub const Quad = struct {
    position: [4]f32,
    uv: [4]f32,
    color: [4]u8,
    /// A band's: the right edge's alpha, and how far right its top sits.
    right_alpha: ?u8 = null,
    lean: f32 = 0,

    pub fn init(src: FRect, dst: FRect, rgb: u32, tw: u16, th: u16) Quad {
        const w: f32 = @floatFromInt(tw);
        const h: f32 = @floatFromInt(th);
        return .{ .position = .{ dst.x, dst.y, dst.x + dst.w, dst.y + dst.h }, .uv = .{ src.x / w, src.y / h, (src.x + src.w) / w, (src.y + src.h) / h }, .color = .{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb), 255 } };
    }
    pub fn vertices(self: Quad) [6]Vertex {
        const color: [4]f32 = .{ @as(f32, @floatFromInt(self.color[0])) / 255, @as(f32, @floatFromInt(self.color[1])) / 255, @as(f32, @floatFromInt(self.color[2])) / 255, @as(f32, @floatFromInt(self.color[3])) / 255 };
        var right = color;
        if (self.right_alpha) |alpha| right[3] = @as(f32, @floatFromInt(alpha)) / 255;
        const a: Vertex = .{ .position = .{ self.position[0] + self.lean, self.position[1] }, .color = color, .uv = .{ self.uv[0], self.uv[1] } };
        const b: Vertex = .{ .position = .{ self.position[2] + self.lean, self.position[1] }, .color = right, .uv = .{ self.uv[2], self.uv[1] } };
        const d: Vertex = .{ .position = .{ self.position[0], self.position[3] }, .color = color, .uv = .{ self.uv[0], self.uv[3] } };
        const e: Vertex = .{ .position = .{ self.position[2], self.position[3] }, .color = right, .uv = .{ self.uv[2], self.uv[3] } };
        return .{ a, b, e, a, e, d };
    }
};
