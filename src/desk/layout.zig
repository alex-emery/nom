//! Where a window's blocks and borders go, from rex's view alone, the ratios that even or nudge its splits, where a pane carried over the others lands, and where one is on its way to a new place.
//! Rects are fractions of the window, layers go back to front, and rex's two
//! zooms decide what covers the window.
const std = @import("std");
const api = @import("../rex/api.zig");

pub const Rect = api.Rect;
pub const whole: Rect = .{ 0, 0, 1, 1 };

pub const Placed = struct {
    block: *const api.Block,
    rect: Rect,
    layer: *const api.Layer,
    floating: bool,
    /// One of rex's zooms covers the window with it.
    zoomed: bool = false,
    lone: bool = false,
};

/// A border between two parts of a split: before is a block on its left
/// or above it, after one on its right or below it; split is its key.
pub const Divider = struct {
    vertical: bool,
    node: Rect,
    edge: f64,
    before: api.BlockId,
    after: api.BlockId,
    split: u64 = 0,
    layer: ?api.LayerId = null,
};

/// A divider moved to ratio, as session.resize_pane names it: the
/// innermost split with before on its one side and after on the other.
pub const Resize = struct { vertical: bool, before: api.BlockId, after: api.BlockId, ratio: f64, split: u64 };

/// A split's key: its split_id hashed; 0 for none.
pub fn splitKey(split: *const api.Split) u64 {
    return if (split.split_id) |id| std.hash.Wyhash.hash(0, id) | 1 else 0;
}

pub const Plan = struct {
    panes: []Placed,
    dividers: []Divider,

    pub fn find(self: Plan, block: api.BlockId) ?Placed {
        for (self.panes) |p| if (p.block.block_id) |id| if (id.eql(block)) return p;
        return null;
    }
};

/// The panes to draw, back to front, and the borders between them. The
/// split layout's zoom covers the window behind the floating layers; a
/// floating block's zoom covers it in front of every layer. A minimized
/// layer draws nothing.
pub fn plan(a: std.mem.Allocator, win: *const api.Window) !Plan {
    var panes: std.ArrayList(Placed) = .empty;
    var dividers: std.ArrayList(Divider) = .empty;
    const tiled_zoom = win.tiled_zoomed_block_id;
    const float_zoom: ?api.BlockId = if (win.zoomed_block_id) |z|
        (if (tiled_zoom != null and tiled_zoom.?.eql(z)) null else z)
    else
        null;
    var front: ?Placed = null;
    for (win.layerList()) |*layer| {
        if (layer.minimized()) continue;
        const root = layer.layout orelse continue;
        const floating = !layer.isTiled();
        if (!floating) if (tiled_zoom) |z| if (root.holds(z)) {
            if (blockOf(layer, z)) |b| try panes.append(a, .{ .block = b, .rect = whole, .layer = layer, .floating = false, .zoomed = true });
            continue;
        };
        try walk(a, layer, root, floating, float_zoom, &panes, &dividers, &front);
    }
    if (front) |f| try panes.append(a, f);
    if (win.blockCount() == 1) for (panes.items) |*p| {
        p.lone = !p.floating;
    };
    return .{ .panes = try panes.toOwnedSlice(a), .dividers = try dividers.toOwnedSlice(a) };
}

fn walk(a: std.mem.Allocator, layer: *const api.Layer, node: *const api.Node, floating: bool, zoom: ?api.BlockId, panes: *std.ArrayList(Placed), dividers: *std.ArrayList(Divider), front: *?Placed) !void {
    if (node.block_id) |id| {
        const b = blockOf(layer, id) orelse return;
        if (zoom != null and zoom.?.eql(id) and floating) {
            front.* = .{ .block = b, .rect = whole, .layer = layer, .floating = true, .zoomed = true };
            return;
        }
        try panes.append(a, .{ .block = b, .rect = node.rect, .layer = layer, .floating = floating });
        return;
    }
    const split = node.split orelse return;
    const vertical = split.vertical();
    const b = split.before.rect;
    try dividers.append(a, .{
        .vertical = vertical,
        .node = node.rect,
        .edge = if (vertical) b[1] + b[3] else b[0] + b[2],
        .before = firstLeaf(split.before) orelse return,
        .after = firstLeaf(split.after) orelse return,
        .split = splitKey(split),
        .layer = layer.layer_id,
    });
    try walk(a, layer, split.before, floating, zoom, panes, dividers, front);
    try walk(a, layer, split.after, floating, zoom, panes, dividers, front);
}

fn firstLeaf(node: *const api.Node) ?api.BlockId {
    return firstLeafBut(node, &.{});
}

fn firstLeafBut(node: *const api.Node, left_out: []const api.BlockId) ?api.BlockId {
    if (node.block_id) |id| return if (among(left_out, id)) null else id;
    const split = node.split orelse return null;
    return firstLeafBut(split.before, left_out) orelse firstLeafBut(split.after, left_out);
}

fn among(ids: []const api.BlockId, id: api.BlockId) bool {
    for (ids) |held| if (held.eql(id)) return true;
    return false;
}

fn blockOf(layer: *const api.Layer, id: api.BlockId) ?*const api.Block {
    for (layer.blockList()) |*b| if (b.block_id) |held| if (held.eql(id)) return b;
    return null;
}

pub const Direction = enum { left, right, up, down };

pub fn neighbour(p: Plan, from: api.BlockId, dir: Direction) ?api.BlockId {
    const start = p.find(from) orelse return null;
    var best: ?api.BlockId = null;
    var best_score = std.math.inf(f64);
    for (p.panes) |q| {
        const id = q.block.block_id orelse continue;
        if (id.eql(from) or q.layer != start.layer) continue;
        const dx = (q.rect[0] + q.rect[2] / 2) - (start.rect[0] + start.rect[2] / 2);
        const dy = (q.rect[1] + q.rect[3] / 2) - (start.rect[1] + start.rect[3] / 2);
        const forward = switch (dir) {
            .left => -dx,
            .right => dx,
            .up => -dy,
            .down => dy,
        };
        if (forward <= 1e-9) continue;
        const s = forward + 3 * @abs(if (dir == .left or dir == .right) dy else dx);
        if (s < best_score) {
            best_score = s;
            best = id;
        }
    }
    return best;
}

pub fn pixels(r: Rect, w: f64, h: f64, gap: f64) [4]i32 {
    const x0 = @round(r[0] * w) + gap / 2;
    const y0 = @round(r[1] * h) + gap / 2;
    const x1 = @round((r[0] + r[2]) * w) - gap / 2;
    const y1 = @round((r[1] + r[3]) * h) - gap / 2;
    return .{ @intFromFloat(x0), @intFromFloat(y0), @intFromFloat(@max(x1 - x0, 1)), @intFromFloat(@max(y1 - y0, 1)) };
}

pub fn handle(d: Divider, w: f64, h: f64, gap: f64) [4]i32 {
    const n = d.node;
    if (d.vertical) return .{ @intFromFloat(@round(n[0] * w)), @intFromFloat(@round(d.edge * h - gap / 2)), @intFromFloat(@round(n[2] * w)), @intFromFloat(gap) };
    return .{ @intFromFloat(@round(d.edge * w - gap / 2)), @intFromFloat(@round(n[1] * h)), @intFromFloat(gap), @intFromFloat(@round(n[3] * h)) };
}

pub fn boundary(x: f64, gap: f64, grip: f64, h: f64) [4]i32 {
    return .{ @intFromFloat(@round(x + (gap - grip) / 2)), 0, @intFromFloat(grip), @intFromFloat(@round(h)) };
}

pub fn carries(r: Rect, floating: bool) bool {
    return !floating and @abs(r[0]) < 1e-9 and @abs(r[1]) < 1e-9;
}

pub const Ask = struct { session: api.SessionId, sent: u32 };

pub const Held = struct {
    session: api.SessionId,
    ratio: f64,
    sent: u32,
    revision: ?u64 = null,

    pub fn answered(held: *?Held, ask: Ask, revision: ?u64) void {
        const h = if (held.*) |*h| h else return;
        if (!h.session.eql(ask.session) or h.sent != ask.sent) return;
        if (revision) |r| h.revision = r else held.* = null;
    }

    pub fn seen(held: *?Held, session: api.SessionId, view_revision: u64) void {
        const h = held.* orelse return;
        const r = h.revision orelse return;
        if (h.session.eql(session) and r <= view_revision) held.* = null;
    }
};

pub const Drags = struct {
    sent: u32 = 0,

    pub fn drag(self: Drags, held: *?Held, session: api.SessionId, ratio: f64) void {
        held.* = .{ .session = session, .ratio = ratio, .sent = self.sent + 1 };
    }

    pub fn release(self: *Drags, held: ?Held) ?Ask {
        const h = held orelse return null;
        if (h.sent <= self.sent) return null;
        self.sent = h.sent;
        return .{ .session = h.session, .sent = h.sent };
    }
};

pub const Pull = struct { divider: Divider, ratio: f64 };

pub fn pullsOf(a: std.mem.Allocator, lines: anytype) ![]Pull {
    var out: std.ArrayList(Pull) = .empty;
    errdefer out.deinit(a);
    for (lines) |line| if (line.held) |held| try out.append(a, .{ .divider = line.divider, .ratio = held.ratio });
    for (out.items, 0..) |*p, i| p.divider = pulledDivider(p.divider, out.items[0..i]);
    return out.toOwnedSlice(a);
}

pub fn pulled(r: Rect, layer: ?api.LayerId, pulls: []const Pull) Rect {
    var out = r;
    for (pulls) |p| out = dragged(out, layer, p.divider, p.ratio);
    return out;
}

pub fn pulledDivider(e: Divider, pulls: []const Pull) Divider {
    var out = e;
    for (pulls) |p| out = draggedDivider(out, p.divider, p.ratio);
    return out;
}

pub fn dragged(r: Rect, layer: ?api.LayerId, d: Divider, ratio: f64) Rect {
    if (!std.meta.eql(layer, d.layer) or !within(r, d.node)) return r;
    const axis: usize = @intFromBool(d.vertical);
    const start = stretched(r[axis], d, ratio);
    var out = r;
    out[axis] = start;
    out[axis + 2] = stretched(r[axis] + r[axis + 2], d, ratio) - start;
    return out;
}

pub fn draggedDivider(e: Divider, d: Divider, ratio: f64) Divider {
    var out = e;
    out.node = dragged(e.node, e.layer, d, ratio);
    if (e.vertical == d.vertical and std.meta.eql(e.layer, d.layer) and within(e.node, d.node)) out.edge = stretched(e.edge, d, ratio);
    return out;
}

fn within(r: Rect, n: Rect) bool {
    const eps = 1e-9;
    return r[0] >= n[0] - eps and r[1] >= n[1] - eps and r[0] + r[2] <= n[0] + n[2] + eps and r[1] + r[3] <= n[1] + n[3] + eps;
}

fn stretched(x: f64, d: Divider, ratio: f64) f64 {
    const axis: usize = @intFromBool(d.vertical);
    const lo = d.node[axis];
    const hi = lo + d.node[axis + 2];
    const to = lo + d.node[axis + 2] * ratio;
    return if (x <= d.edge) lo + (x - lo) * (to - lo) / (d.edge - lo) else to + (x - d.edge) * (hi - to) / (hi - d.edge);
}

/// Split Pane Best Fit: right when the pane is at least as wide as it is
/// tall in a w by h area, else down, as Ghostty's new_split:auto splits
/// along the longer side.
pub fn bestFit(p: Plan, b: api.BlockId, w: f64, h: f64) ?Direction {
    const r = (p.find(b) orelse return null).rect;
    return if (r[2] * w >= r[3] * h) .right else .down;
}

pub fn movable(r: Rect) bool {
    return !std.meta.eql(r, whole);
}

pub const Drop = enum { left, right, up, down, middle };

const side_band = 0.25;
const side_hold = 0.02;

pub fn dropAt(r: Rect, x: f64, y: f64, held: ?Drop) Drop {
    const u = (x - r[0]) / r[2];
    const v = (y - r[1]) / r[3];
    var at: Drop = .middle;
    var nearest: f64 = if (held == .middle) side_band - side_hold else side_band;
    for ([_]Drop{ .left, .right, .up, .down }, [_]f64{ u, 1 - u, v, 1 - v }) |side, depth| {
        const reach = if (held == side) depth - side_hold else depth;
        if (reach >= nearest) continue;
        nearest = reach;
        at = side;
    }
    return at;
}

pub fn dropZone(pane: [4]i32, drop: Drop) [4]i32 {
    const half_w = @divTrunc(pane[2], 2);
    const half_h = @divTrunc(pane[3], 2);
    return switch (drop) {
        .left => .{ pane[0], pane[1], half_w, pane[3] },
        .right => .{ pane[0] + half_w, pane[1], pane[2] - half_w, pane[3] },
        .up => .{ pane[0], pane[1], pane[2], half_h },
        .down => .{ pane[0], pane[1] + half_h, pane[2], pane[3] - half_h },
        .middle => pane,
    };
}

pub fn dropChanges(win: *const api.Window, moved: api.BlockId, anchor: api.BlockId, drop: Drop) bool {
    if (drop == .middle) return true;
    const first = drop == .left or drop == .up;
    const vertical = drop == .up or drop == .down;
    var node = (win.layerOf(anchor) orelse return true).layout orelse return true;
    while (node.split) |split| {
        const lands = if (first) split.before else split.after;
        const stays = if (first) split.after else split.before;
        if (split.vertical() == vertical and isLeaf(lands, moved) and isLeaf(stays, anchor)) return false;
        node = if (split.before.holds(anchor)) split.before else split.after;
    }
    return true;
}

fn isLeaf(node: *const api.Node, id: api.BlockId) bool {
    return node.block_id != null and node.holds(id);
}

pub fn between(from: [4]i32, to: [4]i32, progress: f64) [4]i32 {
    const left = along(from[0], to[0], progress);
    const top = along(from[1], to[1], progress);
    const right = along(from[0] + from[2], to[0] + to[2], progress);
    const bottom = along(from[1] + from[3], to[1] + to[3], progress);
    return .{ left, top, @max(right - left, 1), @max(bottom - top, 1) };
}

fn along(from: i32, to: i32, progress: f64) i32 {
    return from + @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(to - from)) * progress)));
}

pub fn inside(r: [4]i32, area: [4]i32) [4]i32 {
    const left = @max(r[0], area[0]);
    const top = @max(r[1], area[1]);
    const right = @min(r[0] + r[2], area[0] + area[2]);
    const bottom = @min(r[1] + r[3], area[1] + area[3]);
    return .{ left, top, @max(right - left, 1), @max(bottom - top, 1) };
}

const rounding = 1;

pub fn displaced(from: [4]i32, to: [4]i32) bool {
    for ([_]usize{ 0, 1 }) |axis| {
        if (@abs(from[axis] - to[axis]) > rounding) return true;
        if (@abs(from[axis] + from[axis + 2] - to[axis] - to[axis + 2]) > rounding) return true;
    }
    return false;
}

const label_below = 16;

pub fn labelAt(pointer: [2]i32, size: [2]i32, area: [2]i32) [4]i32 {
    const x = std.math.clamp(pointer[0] - @divTrunc(size[0], 2), 0, @max(0, area[0] - size[0]));
    const y = std.math.clamp(pointer[1] + label_below, 0, @max(0, area[1] - size[1]));
    return .{ x, y, size[0], size[1] };
}

const even_within = 0.001;
const about_even = 0.01;

/// Balance: even sizes in every layer, minimized and zoomed ones too, so
/// each split's before side gets its share of the panes laid along the
/// split's direction, as Ghostty's equalize_splits. Given
/// the tab as it was, only the splits about even in it and the new panes'.
pub fn balance(a: std.mem.Allocator, win: *const api.Window, was: ?*const api.Window, new: []const api.BlockId) ![]Resize {
    var out: std.ArrayList(Resize) = .empty;
    for (win.layerList()) |layer| if (layer.layout) |root| try even(a, root, was, new, &out);
    return out.toOwnedSlice(a);
}

fn even(a: std.mem.Allocator, node: *const api.Node, was: ?*const api.Window, new: []const api.BlockId, out: *std.ArrayList(Resize)) !void {
    const split = node.split orelse return;
    const ratio = evenShare(split);
    if (@abs(ratio - split.ratio) > even_within and (was == null or evens(split, was.?, new)))
        try out.append(a, .{ .vertical = split.vertical(), .before = firstLeaf(split.before) orelse return, .after = firstLeaf(split.after) orelse return, .ratio = ratio, .split = splitKey(split) });
    try even(a, split.before, was, new, out);
    try even(a, split.after, was, new, out);
}

fn evens(split: *const api.Split, was: *const api.Window, new: []const api.BlockId) bool {
    for (was.layerList()) |layer| if (splitIn(layer.layout orelse continue, splitKey(split))) |then| return @abs(split.ratio - evenShare(then)) < about_even;
    return firstLeafBut(split.before, new) == null or firstLeafBut(split.after, new) == null;
}

fn splitIn(node: *const api.Node, key: u64) ?*const api.Split {
    const split = node.split orelse return null;
    if (splitKey(split) == key) return split;
    return splitIn(split.before, key) orelse splitIn(split.after, key);
}

fn evenShare(split: *const api.Split) f64 {
    const before = weight(split.before, split.vertical());
    return before / (before + weight(split.after, split.vertical()));
}

pub const Joined = struct {
    split: *const api.Split,
    beside: api.BlockId,

    pub fn lostRatio(self: Joined, moved: []const Resize) bool {
        if (@abs(self.split.ratio - 0.5) <= even_within) return false;
        for (moved) |r| if (r.split == splitKey(self.split)) return true;
        return false;
    }
};

pub fn joined(a: std.mem.Allocator, win: *const api.Window, new: []const api.BlockId) ![]Joined {
    var out: std.ArrayList(Joined) = .empty;
    for (win.layerList()) |layer| if (layer.layout) |root| try joinedUnder(a, root, new, &out);
    return out.toOwnedSlice(a);
}

fn joinedUnder(a: std.mem.Allocator, node: *const api.Node, new: []const api.BlockId, out: *std.ArrayList(Joined)) !void {
    const split = node.split orelse return;
    const before = firstLeafBut(split.before, new);
    const after = firstLeafBut(split.after, new);
    const beside = before orelse after orelse return;
    if (before == null or after == null) try out.append(a, .{ .split = split, .beside = beside });
    try joinedUnder(a, split.before, new, out);
    try joinedUnder(a, split.after, new, out);
}

/// The panes laid along a direction: a split that way adds its sides, one
/// across it counts its larger side.
fn weight(node: *const api.Node, vertical: bool) f64 {
    const split = node.split orelse return 1;
    const before = weight(split.before, vertical);
    const after = weight(split.after, vertical);
    return if (split.vertical() == vertical) before + after else @max(before, after);
}

/// Resize Pane: the innermost split along dir's axis holding the pane moves
/// its divider amount percent of the split toward dir, as Ghostty's
/// resize_split, within 0.05 to 0.95; null with none.
pub fn nudge(win: *const api.Window, from: api.BlockId, dir: Direction, amount: u8) ?Resize {
    const vertical = dir == .up or dir == .down;
    var node = (win.layerOf(from) orelse return null).layout orelse return null;
    var found: ?*const api.Split = null;
    while (node.split) |split| {
        if (split.vertical() == vertical) found = split;
        node = if (split.before.holds(from)) split.before else split.after;
    }
    const split = found orelse return null;
    const step = @as(f64, @floatFromInt(amount)) / 100;
    const ratio = std.math.clamp(if (dir == .left or dir == .up) split.ratio - step else split.ratio + step, 0.05, 0.95);
    return .{ .vertical = vertical, .before = firstLeaf(split.before) orelse return null, .after = firstLeaf(split.after) orelse return null, .ratio = ratio, .split = splitKey(split) };
}

/// The ratio a drag to at (pixels in a w by h area) asks of a divider.
pub fn ratioAt(d: Divider, at: f64, w: f64, h: f64) f64 {
    const start = if (d.vertical) d.node[1] * h else d.node[0] * w;
    const span = if (d.vertical) d.node[3] * h else d.node[2] * w;
    if (span <= 0) return 0.5;
    return std.math.clamp((at - start) / span, 0.05, 0.95);
}

const testing = std.testing;
const fixture_mod = @import("fixture.zig");

const fixture =
    \\{"windows":[{"window_id":"window:01a23687-30aa-721b-9493-29b229266aca","focused_block_id":"block:00000000-0000-0000-0000-000000000003",
    \\"layers":[{"layer_id":"layer:00000000-0000-0000-0000-00000000000a","kind":"tiled","bounds":[0,0,1,1],
    \\"layout":{"rect":[0,0,1,1],"split":{"split_id":"split:a","direction":"horizontal","ratio":0.5,
    \\"before":{"rect":[0,0,0.5,1],"block_id":"block:00000000-0000-0000-0000-000000000001"},
    \\"after":{"rect":[0.5,0,0.5,1],"split":{"split_id":"split:b","direction":"vertical","ratio":0.5,
    \\"before":{"rect":[0.5,0,0.5,0.5],"block_id":"block:00000000-0000-0000-0000-000000000002"},
    \\"after":{"rect":[0.5,0.5,0.5,0.5],"block_id":"block:00000000-0000-0000-0000-000000000003"}}}}},
    \\"blocks":[{"block_id":"block:00000000-0000-0000-0000-000000000001"},{"block_id":"block:00000000-0000-0000-0000-000000000002"},{"block_id":"block:00000000-0000-0000-0000-000000000003"}]},
    \\{"layer_id":"layer:00000000-0000-0000-0000-00000000000b","kind":"floating","bounds":[0.55,0.1,0.4,0.5]STATE,
    \\"layout":{"rect":[0.55,0.1,0.4,0.5],"block_id":"block:00000000-0000-0000-0000-000000000004"},
    \\"blocks":[{"block_id":"block:00000000-0000-0000-0000-000000000004"}]}]ZOOM}],"revision":1}
;

pub fn windowOf(a: std.mem.Allocator, state: []const u8, zoom: []const u8, ratio: f64) !*const api.Window {
    var text = try std.mem.replaceOwned(u8, a, fixture, "STATE", state);
    text = try std.mem.replaceOwned(u8, a, text, "ZOOM", zoom);
    text = try std.mem.replaceOwned(u8, a, text, "\"ratio\":0.5", try std.fmt.allocPrint(a, "\"ratio\":{d}", .{ratio}));
    const view = try std.json.parseFromSliceLeaky(api.View, a, text, .{ .ignore_unknown_fields = true });
    return &view.windowList()[0];
}

test "splits and a floating layer place every block at rex's rects, back to front, and dragged dividers move them, each over the drags before it in any order, each held until rex's view reaches the answer to its own numbered resize; a pane new to the tab names the pane it was split from and whether the ratio it asked for is lost" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const p = try fixture_mod.planOf(arena.allocator(), "", "");
    try testing.expectEqual(@as(usize, 4), p.panes.len);
    for (p.panes, [_]u8{ 1, 2, 3, 4 }) |pane, n| try testing.expectEqual(n, fixture_mod.blockNumber(pane));
    try testing.expect(p.panes[3].floating and !p.panes[0].floating);
    try testing.expectEqual(@as(f64, 0.55), p.panes[3].rect[0]);
    try testing.expectEqual(@as(usize, 2), p.dividers.len);
    try testing.expect(!p.dividers[0].vertical and p.dividers[1].vertical);
    try testing.expectEqual(@as(f64, 0.5), p.dividers[1].edge);
    try testing.expectEqual(@as(u8, 2), p.dividers[0].after.uuid[15]);
    try testing.expectEqual(@as(f64, 0.25), ratioAt(p.dividers[0], 250, 1000, 600));
    try testing.expectEqual([4]i32{ 495, 0, 10, 600 }, handle(p.dividers[0], 1000, 600, 10));
    try testing.expectEqual([4]i32{ 5, 5, 490, 590 }, pixels(p.panes[0].rect, 1000, 600, 10));
    try testing.expectEqual([4]i32{ 240, 0, 10, 600 }, boundary(240, 10, 10, 600));
    try testing.expectEqual([4]i32{ 237, 0, 6, 600 }, boundary(240, 0, 6, 600));
    try testing.expect(carries(p.panes[0].rect, false));
    try testing.expect(!carries(p.panes[1].rect, false));
    try testing.expect(!carries(whole, true));
    const root = p.dividers[0];
    try testing.expectEqual(Rect{ 0.25, 0, 0.75, 0.5 }, dragged(p.panes[1].rect, p.panes[1].layer.layer_id, root, 0.25));
    try testing.expectEqual(p.panes[3].rect, dragged(p.panes[3].rect, p.panes[3].layer.layer_id, root, 0.25));
    try testing.expectEqual(@as(f64, 0.25), draggedDivider(root, root, 0.25).edge);
    try testing.expectEqual(@as(f64, 0.5), draggedDivider(p.dividers[1], root, 0.25).edge);
    const s = api.testId(api.SessionId, 1);
    const other = api.testId(api.SessionId, 2);
    var held: ?Held = .{ .session = s, .ratio = 0.25, .sent = 2 };
    Held.answered(&held, .{ .session = s, .sent = 1 }, 7);
    try testing.expectEqual(@as(?u64, null), held.?.revision);
    Held.answered(&held, .{ .session = other, .sent = 2 }, 7);
    try testing.expectEqual(@as(?u64, null), held.?.revision);
    Held.seen(&held, s, 9);
    try testing.expect(held != null);
    Held.answered(&held, .{ .session = s, .sent = 1 }, null);
    try testing.expect(held != null);
    Held.answered(&held, .{ .session = s, .sent = 2 }, 8);
    Held.seen(&held, other, 8);
    try testing.expect(held != null);
    Held.seen(&held, s, 7);
    try testing.expect(held != null);
    Held.seen(&held, s, 8);
    try testing.expect(held == null);
    held = .{ .session = s, .ratio = 0.25, .sent = 3 };
    Held.answered(&held, .{ .session = s, .sent = 3 }, null);
    try testing.expect(held == null);
    var drags: Drags = .{};
    var line: ?Held = null;
    try testing.expectEqual(@as(?Ask, null), drags.release(line));
    drags.drag(&line, s, 0.3);
    try testing.expectEqual(@as(?Ask, .{ .session = s, .sent = 1 }), drags.release(line));
    try testing.expectEqual(@as(?Ask, null), drags.release(line));
    drags.drag(&line, s, 0.4);
    try testing.expectEqual(@as(u32, 2), line.?.sent);
    const Line = struct { divider: Divider, held: ?Held };
    const lines = [_]Line{
        .{ .divider = p.dividers[1], .held = .{ .session = s, .ratio = 0.25, .sent = 2 } },
        .{ .divider = root, .held = .{ .session = s, .ratio = 0.25, .sent = 1 } },
    };
    for ([_][2]Line{ lines, .{ lines[1], lines[0] } }) |order| {
        const pulls = try pullsOf(testing.allocator, &order);
        defer testing.allocator.free(pulls);
        try testing.expectEqual(Rect{ 0.25, 0, 0.75, 0.25 }, pulled(p.panes[1].rect, p.panes[1].layer.layer_id, pulls));
        try testing.expectEqual(Rect{ 0.25, 0.25, 0.75, 0.75 }, pulled(p.panes[2].rect, p.panes[2].layer.layer_id, pulls));
        try testing.expectEqual(Rect{ 0, 0, 0.25, 1 }, pulled(p.panes[0].rect, p.panes[0].layer.layer_id, pulls));
        try testing.expectEqual(@as(f64, 0.25), pulledDivider(p.dividers[1], pulls).edge);
        try testing.expectEqual(Rect{ 0.25, 0, 0.75, 1 }, pulledDivider(p.dividers[1], pulls).node);
    }
    const one = p.panes[0].block.block_id.?;
    try testing.expectEqual(@as(u8, 2), neighbour(p, one, .right).?.uuid[15]);
    try testing.expectEqual(@as(u8, 2), neighbour(p, p.panes[2].block.block_id.?, .up).?.uuid[15]);
    try testing.expect(neighbour(p, one, .left) == null);
    try testing.expect(neighbour(p, p.panes[3].block.block_id.?, .left) == null);
    // Best Fit: the left pane is wide in a wide area, tall in a narrow one;
    // the floating one, square at 1000 by 800, splits right.
    try testing.expectEqual(Direction.right, bestFit(p, one, 1400, 600).?);
    try testing.expectEqual(Direction.down, bestFit(p, one, 1000, 600).?);
    try testing.expectEqual(Direction.right, bestFit(p, p.panes[3].block.block_id.?, 1000, 800).?);
    try testing.expect(movable(p.panes[0].rect));
    try testing.expect(!movable(whole));
    const Aim = struct { x: f64, y: f64, held: ?Drop = null, want: Drop };
    for ([_]Aim{
        .{ .x = 0.48, .y = 0.5, .want = .right },
        .{ .x = 0.25, .y = 0.97, .want = .down },
        .{ .x = 0.02, .y = 0.1, .want = .left },
        .{ .x = 0.04, .y = 0.02, .want = .up },
        .{ .x = 0.13, .y = 0.5, .want = .middle },
        .{ .x = 0.13, .y = 0.5, .held = .left, .want = .left },
        .{ .x = 0.14, .y = 0.5, .held = .left, .want = .middle },
        .{ .x = 0.12, .y = 0.5, .want = .left },
        .{ .x = 0.12, .y = 0.5, .held = .middle, .want = .middle },
        .{ .x = 0.11, .y = 0.5, .held = .middle, .want = .left },
        .{ .x = 0.05, .y = 0.09, .want = .up },
        .{ .x = 0.05, .y = 0.09, .held = .left, .want = .left },
    }) |aim| try testing.expectEqual(aim.want, dropAt(p.panes[0].rect, aim.x, aim.y, aim.held));
    const odd: [4]i32 = .{ 100, 40, 301, 201 };
    try testing.expectEqual([4]i32{ 100, 40, 150, 201 }, dropZone(odd, .left));
    try testing.expectEqual([4]i32{ 250, 40, 151, 201 }, dropZone(odd, .right));
    try testing.expectEqual([4]i32{ 100, 40, 301, 100 }, dropZone(odd, .up));
    try testing.expectEqual([4]i32{ 100, 140, 301, 101 }, dropZone(odd, .down));
    try testing.expectEqual(odd, dropZone(odd, .middle));
    try testing.expectEqual([4]i32{ 175, 40, 226, 201 }, between(odd, .{ 250, 40, 151, 201 }, 0.5));
    try testing.expectEqual([4]i32{ 250, 40, 151, 201 }, between(odd, .{ 250, 40, 151, 201 }, 1));

    const left_half: [4]i32 = .{ 5, 5, 490, 590 };
    const right_half: [4]i32 = .{ 505, 5, 490, 590 };
    const left_third: [4]i32 = .{ 5, 5, 323, 590 };
    const middle_third: [4]i32 = .{ 108, 5, 320, 590 };
    const beyond: [4]i32 = .{ 438, 5, 557, 590 };
    var progress: f64 = 0;
    while (progress <= 1.1) : (progress += 0.01) {
        const l_at = between(left_half, middle_third, progress);
        const r_at = between(right_half, beyond, progress);
        try testing.expectEqual(10, r_at[0] - l_at[0] - l_at[2]);
    }
    const past = between(right_half, .{ 5, 5, 990, 590 }, 1.02);
    try testing.expectEqual([4]i32{ -5, 5, 1000, 590 }, past);
    try testing.expectEqual([4]i32{ 5, 5, 990, 590 }, inside(past, .{ 5, 5, 990, 590 }));
    try testing.expectEqual(left_third, inside(left_third, .{ 5, 5, 990, 590 }));
    try testing.expectEqual([4]i32{ 125, 5, 1, 590 }, between(.{ 5, 5, 11, 590 }, .{ 105, 5, 1, 590 }, 1.2));
    try testing.expect(displaced(left_half, left_third));
    try testing.expect(displaced(left_half, right_half));
    try testing.expect(displaced(left_half, .{ 5, 5, 490, 290 }));
    try testing.expect(!displaced(left_half, .{ 6, 5, 488, 590 }));
    try testing.expectEqual([4]i32{ 340, 216, 120, 30 }, labelAt(.{ 400, 200 }, .{ 120, 30 }, .{ 800, 600 }));
    try testing.expectEqual([4]i32{ 0, 216, 120, 30 }, labelAt(.{ 10, 200 }, .{ 120, 30 }, .{ 800, 600 }));
    try testing.expectEqual([4]i32{ 680, 570, 120, 30 }, labelAt(.{ 795, 595 }, .{ 120, 30 }, .{ 800, 600 }));

    const a = arena.allocator();
    const win = try windowOf(a, "", "", 0.5);
    const Dropped = struct { moved: usize, anchor: usize, side: Drop, changes: bool };
    for ([_]Dropped{
        .{ .moved = 1, .anchor = 2, .side = .up, .changes = false },
        .{ .moved = 2, .anchor = 1, .side = .down, .changes = false },
        .{ .moved = 1, .anchor = 2, .side = .down, .changes = true },
        .{ .moved = 1, .anchor = 2, .side = .left, .changes = true },
        .{ .moved = 0, .anchor = 1, .side = .left, .changes = true },
        .{ .moved = 1, .anchor = 2, .side = .middle, .changes = true },
    }) |d| try testing.expectEqual(d.changes, dropChanges(win, p.panes[d.moved].block.block_id.?, p.panes[d.anchor].block.block_id.?, d.side));
    try testing.expectEqual(@as(usize, 0), (try balance(a, win, null, &.{})).len);
    const skew = try windowOf(a, "", "", 0.94);
    const both = try balance(a, skew, null, &.{});
    try testing.expectEqual(@as(usize, 2), both.len);
    try testing.expect(!both[0].vertical and both[0].ratio == 0.5 and both[0].before.uuid[15] == 1 and both[0].after.uuid[15] == 2);
    try testing.expect(both[1].vertical and both[1].ratio == 0.5 and both[1].before.uuid[15] == 2 and both[1].after.uuid[15] == 3);
    const third = 1.0 / 3.0;
    const Row = struct { name: []const u8, at: []const f64 = &.{third}, was: ?[]const u8, now: []const u8, new: []const u48 = &.{}, moved: []const struct { []const u8, f64 } = &.{} };
    for ([_]Row{
        .{ .name = "Balance Splits", .was = null, .now = "r| 1 s| 2 3 0.5 0.5", .moved = &.{.{ "r|", third }} },
        .{ .name = "Balance Splits, nested first", .was = null, .now = "r| s| 1 2 0.5 3 0.5", .moved = &.{.{ "r|", 2 * third }} },
        .{ .name = "Balance Splits, a split across counts its larger side", .was = null, .now = "r| 1 s- t| 2 3 0.5 4 0.5 0.5", .moved = &.{.{ "r|", third }} },
        .{ .name = "about even", .at = &.{ 0.4925, 0.5, 0.503, 0.504, 0.505, 0.506, 0.508 }, .was = "r| 1 2 at", .now = "r| s| 1 3 0.5 2 at", .new = &.{3}, .moved = &.{.{ "r|", 2 * third }} },
        .{ .name = "not even", .at = &.{ third, 0.46, 0.49, 0.51, 0.52, 0.54, 0.55, 0.6, 0.7, 0.7037 }, .was = "r| 1 2 at", .now = "r| s| 1 3 0.5 2 at", .new = &.{3} },
        .{ .name = "another client's 30%", .was = "r| 1 2 0.5", .now = "r| 1 s| 2 3 0.7 0.5", .new = &.{3}, .moved = &.{ .{ "r|", third }, .{ "s|", 0.5 } } },
        .{ .name = "78/11/11 splits the last", .was = "r| 1 s| 2 3 0.5 0.78", .now = "r| 1 s| 2 t| 3 4 0.5 0.5 0.78", .new = &.{4}, .moved = &.{.{ "s|", third }} },
        .{ .name = "78/7/7/7 closes the last", .was = "r| 1 s| 2 t| 3 4 0.5 at 0.78", .now = "r| 1 s| 2 3 at 0.78", .moved = &.{.{ "s|", 0.5 }} },
        .{ .name = "46/18/18/18 closes the middle", .was = "r| 1 s| 2 t| 3 4 0.5 at 0.46", .now = "r| 1 s| 2 4 at 0.46", .moved = &.{.{ "s|", 0.5 }} },
        .{ .name = "50/25/25 splits the first", .was = "r| 1 s| 2 3 0.5 0.5", .now = "r| t| 1 4 0.5 s| 2 3 0.5 0.5", .new = &.{4} },
        .{ .name = "50/25/25 splits the last", .was = "r| 1 s| 2 3 0.5 0.5", .now = "r| 1 s| 2 t| 3 4 0.5 0.5 0.5", .new = &.{4}, .moved = &.{.{ "s|", third }} },
        .{ .name = "50/25/25 closes the last", .was = "r| 1 s| 2 3 0.5 0.5", .now = "r| 1 2 0.5" },
        .{ .name = "thirds close the last", .was = "r| 1 s| 2 3 0.5 at", .now = "r| 1 2 at", .moved = &.{.{ "r|", 0.5 }} },
        .{ .name = "thirds nested first close the first", .at = &.{2 * third}, .was = "r| s| 1 2 0.5 3 at", .now = "r| 2 3 at", .moved = &.{.{ "r|", 0.5 }} },
        .{ .name = "a script's ratio loses the pane beside it", .at = &.{ 0.7, 2 * third }, .was = "r| 1 s| 2 3 0.5 at", .now = "r| 1 2 at" },
        .{ .name = "quarters lose two", .was = "r| 1 s| 2 t| 3 4 0.5 at 0.25", .now = "r| 1 2 0.25", .moved = &.{.{ "r|", 0.5 }} },
        .{ .name = "three splits in one view", .was = "1", .now = "r| 1 s| 2 t| 3 4 0.5 0.5 0.5", .new = &.{ 2, 3, 4 }, .moved = &.{ .{ "r|", 0.25 }, .{ "s|", third } } },
        .{ .name = "a split while an evening was on its way", .was = "r| 1 s| 2 3 0.5 0.5", .now = "r| 1 s| 2 t| 3 4 0.5 0.5 at", .new = &.{4}, .moved = &.{ .{ "r|", 0.25 }, .{ "s|", third } } },
        .{ .name = "a row in a stack", .was = "r- s| 1 2 0.5 3 0.6", .now = "r- s| 1 t| 2 4 0.5 0.5 3 0.6", .new = &.{4}, .moved = &.{.{ "s|", third }} },
        .{ .name = "a stack in a row", .was = "r| 1 2 0.5", .now = "r| s- 1 3 0.5 2 0.5", .new = &.{3} },
        .{ .name = "78/22 back from Undo Close", .was = "1", .now = "r| 1 2 0.78" },
        .{ .name = "a third back from Undo Close", .was = "r| 1 2 0.5", .now = "r| 1 s| 2 3 0.5 0.5", .moved = &.{.{ "r|", third }} },
        .{ .name = "the third of three dropped under the first", .was = "r| 1 s| 2 3 0.5 at", .now = "r| t- 1 3 0.5 2 at", .moved = &.{.{ "r|", 0.5 }} },
        .{ .name = "the same drop beside a divider that wasn't even", .at = &.{ 0.32, 0.37, 0.6 }, .was = "r| 1 s| 2 3 0.5 at", .now = "r| t- 1 3 0.5 2 at" },
        .{ .name = "a pane swapped in", .was = "r| 1 2 0.78", .now = "r| 1 5 0.78", .new = &.{5} },
    }) |row| for (row.at) |at| {
        errdefer std.debug.print("{s}, at {d}\n", .{ row.name, at });
        const new = try a.alloc(api.BlockId, row.new.len);
        for (new, row.new) |*id, n| id.* = api.testId(api.BlockId, n);
        const got = try balance(a, try fixture_mod.tabOf(a, row.now, at), if (row.was) |was| try fixture_mod.tabOf(a, was, at) else null, new);
        try testing.expectEqual(row.moved.len, got.len);
        for (row.moved, got) |want, resize| {
            try testing.expectEqual(splitKey(&.{ .split_id = want[0], .before = undefined, .after = undefined }), resize.split);
            try testing.expectApproxEqAbs(want[1], resize.ratio, 1e-9);
        }
    };

    // Resize Pane: the divider moves the way named, 5% of its split a step,
    // within 0.05 to 0.95; with no split on that axis, nothing.
    const two = p.panes[1].block.block_id.?;
    try testing.expectApproxEqAbs(0.55, nudge(win, one, .right, 5).?.ratio, 1e-9);
    try testing.expectApproxEqAbs(0.45, nudge(win, two, .left, 5).?.ratio, 1e-9);
    const up = nudge(win, p.panes[2].block.block_id.?, .up, 10).?;
    try testing.expect(up.vertical and @abs(up.ratio - 0.4) < 1e-9 and up.before.eql(two));
    try testing.expectEqual(@as(f64, 0.95), nudge(skew, one, .right, 5).?.ratio);
    try testing.expect(nudge(win, one, .up, 5) == null);

    const three = p.panes[2].block.block_id.?;
    const below_two = try joined(a, skew, &.{three});
    try testing.expectEqual(@as(usize, 1), below_two.len);
    try testing.expectEqual(two, below_two[0].beside);
    try testing.expectEqual(both[1].split, splitKey(below_two[0].split));
    try testing.expect(below_two[0].lostRatio(both));
    try testing.expect(!below_two[0].lostRatio(both[0..1]));
    try testing.expect(!(try joined(a, win, &.{three}))[0].lostRatio(both));
    const above_three = try joined(a, skew, &.{two});
    try testing.expectEqual(@as(usize, 1), above_three.len);
    try testing.expectEqual(three, above_three[0].beside);
    const pair = try joined(a, skew, &.{ two, three });
    try testing.expectEqual(@as(usize, 1), pair.len);
    try testing.expectEqual(one, pair[0].beside);
    try testing.expectEqual(both[0].split, splitKey(pair[0].split));
    const apart = try joined(a, skew, &.{ one, three });
    try testing.expectEqual(@as(usize, 2), apart.len);
    try testing.expectEqual(two, apart[0].beside);
    try testing.expectEqual(two, apart[1].beside);
    try testing.expectEqual(@as(usize, 0), (try joined(a, skew, &.{p.panes[3].block.block_id.?})).len);
}

test "a minimized layer draws nothing and the two zooms cover the window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const minimized = try fixture_mod.planOf(a, ",\"state\":\"minimized\"", "");
    try testing.expectEqual(@as(usize, 3), minimized.panes.len);

    const tiled = try fixture_mod.planOf(a, "", ",\"tiled_zoomed_block_id\":\"block:00000000-0000-0000-0000-000000000002\",\"zoomed_block_id\":\"block:00000000-0000-0000-0000-000000000002\"");
    try testing.expectEqual(@as(usize, 2), tiled.panes.len);
    try testing.expectEqual(@as(u8, 2), fixture_mod.blockNumber(tiled.panes[0]));
    try testing.expectEqual(whole, tiled.panes[0].rect);
    try testing.expectEqual(@as(u8, 4), fixture_mod.blockNumber(tiled.panes[1]));
    try testing.expectEqual(@as(usize, 0), tiled.dividers.len);

    const floating = try fixture_mod.planOf(a, "", ",\"tiled_zoomed_block_id\":\"block:00000000-0000-0000-0000-000000000001\",\"zoomed_block_id\":\"block:00000000-0000-0000-0000-000000000004\"");
    try testing.expectEqual(@as(usize, 2), floating.panes.len);
    try testing.expectEqual(@as(u8, 1), fixture_mod.blockNumber(floating.panes[0]));
    try testing.expectEqual(@as(u8, 4), fixture_mod.blockNumber(floating.panes[1]));
    try testing.expectEqual(whole, floating.panes[1].rect);
    try testing.expect(tiled.panes[0].zoomed and !tiled.panes[1].zoomed and floating.panes[1].zoomed and !minimized.panes[0].zoomed);

    const blocks = [_]api.Block{.{ .block_id = api.testId(api.BlockId, 1) }};
    const floats = [_]api.Block{.{ .block_id = api.testId(api.BlockId, 4) }};
    const leaf: api.Node = .{ .rect = whole, .block_id = blocks[0].block_id };
    const over: api.Node = .{ .rect = whole, .block_id = floats[0].block_id };
    const one: api.Layer = .{ .kind = "tiled", .layout = &leaf, .blocks = &blocks };
    const float: api.Layer = .{ .kind = "floating", .layout = &over, .blocks = &floats };
    const only = try plan(a, &.{ .layers = &.{one} });
    try testing.expect(only.panes[0].lone);
    const only_zoomed = try plan(a, &.{ .layers = &.{one}, .tiled_zoomed_block_id = blocks[0].block_id });
    try testing.expect(only_zoomed.panes[0].lone and only_zoomed.panes[0].zoomed);
    const under_float = try plan(a, &.{ .layers = &.{ one, float } });
    try testing.expect(!under_float.panes[0].lone);
    try testing.expect(!under_float.panes[1].lone);
    const only_float = try plan(a, &.{ .layers = &.{ .{ .kind = "tiled" }, float } });
    try testing.expect(!only_float.panes[0].lone);
}
