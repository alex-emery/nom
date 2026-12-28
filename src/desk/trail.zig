//! The cursor's trail: what Stretch, Glow and Sparks draw behind it at each moment after it moves, clear of the cell it is in, and when that ends.
const std = @import("std");
const Rect = @import("../term/fit.zig").Rect;
const Shader = @import("config.zig").CursorShader;

pub const Move = struct { from: Rect, to: Rect, at_us: i64, gone: f32 = 1 };

pub const Cursor = struct { box: Rect, shape: Rect, color: u32 };

pub const Departure = struct { shape: Rect, at_us: i64 };

pub const Piece = struct { box: Rect, corners: ?[6][2]f32 = null, alpha: f32 };

pub const max_pieces = 512;
const max_slices = 64;
const sparks_each = 16;
const strength = 0.55;
const least_side = 0.5;
const latest_arrival_us = 250 * std.time.us_per_ms;

fn lengthUs(effect: Shader) i64 {
    return std.time.us_per_ms * @as(i64, switch (effect) {
        .off => 0,
        .stretch => 140,
        .glow => 320,
        .sparks => 420,
    });
}

pub fn eased(part_gone: f32) f32 {
    const left = 1 - part_gone;
    return 1 - left * left * left;
}

pub const Trail = struct {
    moves: [8]Move = undefined,
    count: usize = 0,
    burst_ns: u64 = 0,

    pub fn add(self: *Trail, effect: Shader, move: Move, burst_ns: u64) void {
        const running = self.runs(effect, move.at_us);
        if (burst_ns == self.burst_ns) {
            if (running) self.moves[0].to = move.to;
            return;
        }
        self.burst_ns = burst_ns;
        var added = move;
        if (running) {
            self.moves[0].gone = share(self.moves[0], move.from);
            if (effect == .stretch) added.from = tail(self.moves[0], move.at_us);
        }
        std.mem.copyBackwards(Move, self.moves[1..], self.moves[0 .. self.moves.len - 1]);
        self.moves[0] = added;
        self.count = @min(self.count + 1, self.moves.len);
    }

    pub fn drop(self: *Trail, burst_ns: u64) void {
        self.count = 0;
        self.burst_ns = burst_ns;
    }

    pub fn cross(self: *Trail, from: Departure, to: Rect, now_us: i64) void {
        if (now_us - from.at_us >= latest_arrival_us) return;
        self.moves[0] = .{ .from = from.shape, .to = to, .at_us = now_us };
        self.count = 1;
    }

    pub fn oldest(self: *Trail) ?*Move {
        return if (self.count > 0) &self.moves[self.count - 1] else null;
    }

    pub fn runs(self: *Trail, effect: Shader, now_us: i64) bool {
        while (self.count > 0 and now_us - self.moves[self.count - 1].at_us >= lengthUs(effect)) self.count -= 1;
        return self.count > 0;
    }

    pub fn pieces(self: *Trail, effect: Shader, now_us: i64, cursor: Cursor, out: *[max_pieces]Piece) []const Piece {
        if (!self.runs(effect, now_us)) return out[0..0];
        self.moves[0].gone = share(self.moves[0], cursor.shape);
        var list: std.ArrayList(Piece) = .initBuffer(out);
        list.appendAssumeCapacity(.{ .box = cursor.box, .alpha = 0 });
        switch (effect) {
            .off => {},
            .stretch => stretch(&list, tail(self.moves[0], now_us), cursor.shape),
            .glow => glow(&list, self.moves[0..self.count], now_us),
            .sparks => for (self.moves[0..self.count]) |m| sparks(&list, m, now_us),
        }
        return list.items[1..];
    }
};

fn part(m: Move, now_us: i64, effect: Shader) f32 {
    return @as(f32, @floatFromInt(now_us - m.at_us)) / @as(f32, @floatFromInt(lengthUs(effect)));
}

fn share(m: Move, reached: Rect) f32 {
    const dx = m.to.x - m.from.x;
    const dy = m.to.y - m.from.y;
    if (dx == 0 and dy == 0) return 1;
    const gone = if (@abs(dx) >= @abs(dy)) (reached.x - m.from.x) / dx else (reached.y - m.from.y) / dy;
    return std.math.clamp(gone, 0, 1);
}

fn along(m: Move, p: f32) Rect {
    return .{ .x = std.math.lerp(m.from.x, m.to.x, p), .y = std.math.lerp(m.from.y, m.to.y, p), .w = m.to.w, .h = m.to.h };
}

fn tail(m: Move, now_us: i64) Rect {
    return along(m, eased(part(m, now_us, .stretch)));
}

fn putAround(list: *std.ArrayList(Piece), piece: Piece, checked: usize) void {
    const box = piece.box;
    const right = box.x + box.w;
    const bottom = box.y + box.h;
    for (list.items[checked..], checked + 1..) |drawn, next| {
        const taken = drawn.box;
        const x: [2]f32 = .{ std.math.clamp(taken.x, box.x, right), std.math.clamp(taken.x + taken.w, box.x, right) };
        const y: [2]f32 = .{ std.math.clamp(taken.y, box.y, bottom), std.math.clamp(taken.y + taken.h, box.y, bottom) };
        if (x[0] == x[1] or y[0] == y[1]) continue;
        const around = [_]Rect{
            .{ .x = box.x, .y = box.y, .w = box.w, .h = y[0] - box.y },
            .{ .x = box.x, .y = y[0], .w = x[0] - box.x, .h = y[1] - y[0] },
            .{ .x = x[1], .y = y[0], .w = right - x[1], .h = y[1] - y[0] },
            .{ .x = box.x, .y = y[1], .w = box.w, .h = bottom - y[1] },
        };
        for (around) |r| if (r.w >= least_side and r.h >= least_side) {
            putAround(list, .{ .box = r, .corners = piece.corners, .alpha = piece.alpha }, next);
        };
        return;
    }
    list.appendBounded(piece) catch {};
}

fn stretch(list: *std.ArrayList(Piece), end: Rect, head: Rect) void {
    const box: Rect = .{ .x = @min(end.x, head.x), .y = @min(end.y, head.y), .w = @abs(end.x - head.x) + head.w, .h = @abs(end.y - head.y) + head.h };
    const straight = end.x == head.x or end.y == head.y;
    putAround(list, .{ .box = box, .corners = if (straight) null else swept(end, head), .alpha = strength }, 0);
}

fn swept(a: Rect, b: Rect) [6][2]f32 {
    const top = if (a.y < b.y) a else b;
    const low = if (a.y < b.y) b else a;
    const w = b.w;
    const h = b.h;
    if (top.x < low.x) return .{ .{ top.x, top.y }, .{ top.x + w, top.y }, .{ low.x + w, low.y }, .{ low.x + w, low.y + h }, .{ low.x, low.y + h }, .{ top.x, top.y + h } };
    return .{ .{ top.x, top.y }, .{ top.x + w, top.y }, .{ top.x + w, top.y + h }, .{ low.x + w, low.y + h }, .{ low.x, low.y + h }, .{ low.x, low.y } };
}

fn glow(list: *std.ArrayList(Piece), moves: []const Move, now_us: i64) void {
    var buf: [max_pieces]Piece = undefined;
    var lit: std.ArrayList(Piece) = .initBuffer(&buf);
    for (moves) |m| light(&lit, m, now_us);
    std.mem.sort(Piece, lit.items, {}, stronger);
    for (lit.items) |piece| putAround(list, piece, 0);
}

fn stronger(_: void, a: Piece, b: Piece) bool {
    return a.alpha > b.alpha;
}

fn light(lit: *std.ArrayList(Piece), m: Move, now_us: i64) void {
    const dx = m.to.x - m.from.x;
    const dy = m.to.y - m.from.y;
    const across = @abs(dx) / m.to.w >= @abs(dy) / m.to.h;
    const travel = if (across) dx else dy;
    const extent = if (across) m.to.w else m.to.h;
    const n = std.math.clamp(@ceil(@abs(travel) / extent), 1, max_slices);
    const step = @abs(travel) / n;
    const lines = @round(if (across) @abs(dy) / m.to.h else @abs(dx) / m.to.w);
    for (0..@intFromFloat(n)) |i| {
        const at = @as(f32, @floatFromInt(i)) / n;
        const left = 1 - part(m, now_us, .glow) / (0.4 + 0.6 * (at + 1 / n));
        if (left <= 0 or at >= m.gone) continue;
        const on = along(m, at);
        const line = along(m, if (lines > 0) @round(at * lines) / lines else 0);
        const back = if (travel < 0) extent - step else 0;
        const box: Rect = if (across) .{ .x = on.x + back, .y = line.y, .w = step, .h = on.h } else .{ .x = line.x, .y = on.y + back, .w = on.w, .h = step };
        lit.appendAssumeCapacity(.{ .box = box, .alpha = strength * left });
    }
}

fn sparks(list: *std.ArrayList(Piece), m: Move, now_us: i64) void {
    const p = part(m, now_us, .sparks);
    const t = @as(f32, @floatFromInt(now_us - m.at_us)) / std.time.us_per_s;
    const unit = @max(m.to.w, m.to.h);
    const side = @max(@round(unit / 5 * (1 - 0.6 * p)), 1);
    for (0..sparks_each) |i| {
        const back = @as(f32, @floatFromInt(i)) / sparks_each;
        const from = along(m, @min(1 - back * back * back * back, m.gone));
        const angle = std.math.pi * (1 + chance(m.at_us, i, 31));
        const speed = unit * (2 + 5 * chance(m.at_us, i, 17));
        const x = from.x + from.w / 2 + @cos(angle) * speed * t;
        const y = from.y + from.h / 2 + @sin(angle) * speed * t + unit * 14 * t * t;
        putAround(list, .{ .box = .{ .x = x - side / 2, .y = y - side / 2, .w = side, .h = side }, .alpha = 1 - p * p }, 0);
    }
}

fn chance(at_us: i64, i: usize, salt: u64) f32 {
    return @as(f32, @floatFromInt((@as(u64, @intCast(at_us)) * 7 + (i + 1) * salt * salt) % 101)) / 100;
}
