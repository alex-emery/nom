//! When the desk takes a block from its owner: once per act, until rex names this client the owner; a shown tab's blocks it takes when the person picked the tab, else requests; a pane sized by another client; whether this client's own size is on its way to a pane's terminal; and when a pane dropped on a new place is taken.
const std = @import("std");
const api = @import("../rex/api.zig");
const fit = @import("../term/fit.zig");
const Sent = @import("sent.zig").Sent;

pub const Mode = enum { take, request };

pub const Claimed = struct { ids: []const api.BlockId = &.{}, mode: Mode = .request };

pub const Claim = struct {
    active: bool = false,
    next_activation: enum { person, prompt } = .person,
    owed: bool = false,
    taking: ?struct { block: api.BlockId, client: api.ClientId } = null,
    requested: ?struct { window: api.WindowId, client: api.ClientId } = null,
    picked: ?struct { session: api.SessionId, up: u64 } = null,

    /// The window turned active or not. An activation by the person owes
    /// one take; one that ends before it is paid, as when the host was down
    /// or nothing was shown, owes nothing after.
    pub fn activation(self: *Claim, active: bool) void {
        if (active == self.active) return;
        self.active = active;
        self.owed = active and self.next_activation == .person;
    }

    pub fn wants(self: *const Claim, block: api.BlockId, owner: ?api.ClientId, me: ?api.ClientId) bool {
        const id = me orelse return false;
        if (owner) |o| if (o.eql(id)) return false;
        if (self.taking) |t| if (t.block.eql(block) and t.client.eql(id)) return false;
        return true;
    }

    pub fn sent(self: *Claim, block: api.BlockId, me: api.ClientId) void {
        self.taking = .{ .block = block, .client = me };
    }

    pub fn settled(self: *Claim) void {
        self.taking = null;
    }

    pub fn pick(self: *Claim, session: api.SessionId, up: ?u64) void {
        self.picked = if (up) |gen| .{ .session = session, .up = gen } else null;
    }

    pub fn shown(self: *Claim, a: std.mem.Allocator, session: api.SessionId, win: *const api.Window, me: api.ClientId, up: ?u64) !Claimed {
        const w = win.window_id orelse return .{};
        const picked = if (self.picked) |p| up != null and p.up == up.? and p.session.eql(session) else false;
        if (!picked) if (self.requested) |r| if (r.window.eql(w) and r.client.eql(me)) return .{};
        var ids: std.ArrayList(api.BlockId) = .empty;
        for (win.layerList()) |l| for (l.blockList()) |b| try ids.append(a, b.block_id orelse continue);
        self.requested = .{ .window = w, .client = me };
        if (picked) self.picked = null;
        return .{ .ids = ids.items, .mode = if (picked) .take else .request };
    }
};

/// Where "Sized by another client" sits: in the larger margin the fit
/// leaves, at the bottom when it leaves none.
pub const Side = enum { bottom, right };

/// A pane drawing another client's size: the block's owner isn't this
/// client and its grid is fitted into the pane.
pub fn sizedElsewhere(owner: ?api.ClientId, me: ?api.ClientId, placed: ?fit.Fit, frame_w: u32, frame_h: u32) ?Side {
    const o = owner orelse return null;
    if (me) |id| if (o.eql(id)) return null;
    const p = placed orelse return null;
    if (p.mode != .fitted) return null;
    return if (frame_w -| p.w > frame_h -| p.h) .right else .bottom;
}

pub const Answer = enum { owed, ok, failed };

pub const Sizing = struct {
    smooth: bool,
    up: bool,
    stream: bool,
    block: ?*const api.Block,
    me: ?api.ClientId,
    sent: ?Sent([4]u16),
    grid: [4]u16,
    answer: Answer,

    pub fn pending(self: Sizing) bool {
        const me = self.me orelse return false;
        const block = self.block orelse return false;
        if (!self.smooth or !self.up or !self.stream or self.answer == .failed) return false;
        if (Sent([4]u16).due(self.sent, .{ .client = me, .value = self.grid }) != null) return false;
        const owner = block.owner orelse return self.answer == .owed;
        return owner.eql(me);
    }
};

pub const Dropped = struct {
    block: api.BlockId,
    revision: ?u64 = null,

    pub fn due(self: Dropped, seen: u64, placed: bool, answer: Answer) bool {
        const landed = self.revision orelse return false;
        return seen >= landed and placed and answer != .owed;
    }
};

test "a dropped pane is taken once rex's view holds the drop, the pane is drawn there and rex has answered its size there" {
    const b = api.testId(api.BlockId, 7);
    const Row = struct { name: []const u8, revision: ?u64 = 5, seen: u64 = 5, placed: bool = true, answer: Answer = .ok, want: bool };
    const table = [_]Row{
        .{ .name = "in its new place, its size answered", .want = true },
        .{ .name = "a later view", .seen = 6, .want = true },
        .{ .name = "its size refused", .answer = .failed, .want = true },
        .{ .name = "the drop unanswered", .revision = null, .want = false },
        .{ .name = "a view from before the drop", .seen = 4, .want = false },
        .{ .name = "not drawn there yet", .placed = false, .want = false },
        .{ .name = "its size unanswered", .answer = .owed, .want = false },
    };
    for (table) |row| {
        errdefer std.debug.print("dropped row: {s}\n", .{row.name});
        const dropped: Dropped = .{ .block = b, .revision = row.revision };
        try std.testing.expectEqual(row.want, dropped.due(row.seen, row.placed, row.answer));
    }
}

test "this client's size is pending from its send until rex refuses or loses it, while the host is up, the pane's stream open and the block its own, or nobody's with no answer yet; never for another's or an unknown block, a size not sent as this client, or with smooth resizing off" {
    const me = api.testId(api.ClientId, 1);
    const other = api.testId(api.ClientId, 2);
    const mine: api.Block = .{ .owner = me };
    const theirs: api.Block = .{ .owner = other };
    const free: api.Block = .{};
    const grid: [4]u16 = .{ 80, 24, 8, 16 };
    const sent: Sent([4]u16) = .{ .client = me, .value = grid };
    const held: Sizing = .{ .smooth = true, .up = true, .stream = true, .block = &mine, .me = me, .sent = sent, .grid = grid, .answer = .owed };
    const Row = struct { name: []const u8, sizing: Sizing, want: bool };
    const table = [_]Row{
        .{ .name = "owned, unanswered", .sizing = held, .want = true },
        .{ .name = "owned, answered", .sizing = with(held, "answer", Answer.ok), .want = true },
        .{ .name = "owned, refused or lost", .sizing = with(held, "answer", Answer.failed), .want = false },
        .{ .name = "nobody's, unanswered", .sizing = with(held, "block", &free), .want = true },
        .{ .name = "nobody's, answered", .sizing = with(with(held, "block", &free), "answer", Answer.ok), .want = false },
        .{ .name = "another's", .sizing = with(held, "block", &theirs), .want = false },
        .{ .name = "an unknown block", .sizing = with(held, "block", null), .want = false },
        .{ .name = "no client id", .sizing = with(held, "me", null), .want = false },
        .{ .name = "the host down", .sizing = with(held, "up", false), .want = false },
        .{ .name = "the pane's stream down", .sizing = with(held, "stream", false), .want = false },
        .{ .name = "nothing sent", .sizing = with(held, "sent", null), .want = false },
        .{ .name = "sent as another client", .sizing = with(held, "sent", Sent([4]u16){ .client = other, .value = grid }), .want = false },
        .{ .name = "a size not sent yet", .sizing = with(held, "grid", [4]u16{ 81, 24, 8, 16 }), .want = false },
        .{ .name = "smooth resizing off", .sizing = with(held, "smooth", false), .want = false },
    };
    for (table) |row| {
        errdefer std.debug.print("sizing row: {s}\n", .{row.name});
        try std.testing.expectEqual(row.want, row.sizing.pending());
    }
}

fn with(sizing: Sizing, comptime field: []const u8, value: @FieldType(Sizing, field)) Sizing {
    var changed = sizing;
    @field(changed, field) = value;
    return changed;
}

test "a take goes once per act until rex names this client; a new connection takes again" {
    const me = api.testId(api.ClientId, 1);
    const other = api.testId(api.ClientId, 2);
    const again = api.testId(api.ClientId, 3);
    const b = api.testId(api.BlockId, 7);
    var c: Claim = .{};
    try std.testing.expect(!c.wants(b, null, null));
    try std.testing.expect(c.wants(b, other, me));
    c.sent(b, me);
    try std.testing.expect(!c.wants(b, other, me));
    try std.testing.expect(c.wants(b, other, again));
    c.settled();
    try std.testing.expect(!c.wants(b, me, me));
    try std.testing.expect(c.wants(b, null, me));
    // Another client's size shows only on a block it owns, fitted, its
    // label in the larger margin.
    const own = fit.natural(80, 24, 8, 16, 640, 384);
    const tall = fit.compute(640, 600, 80, 24, 8, 16, 10, .{}).?;
    const wide = fit.compute(900, 384, 80, 24, 8, 16, 10, .{}).?;
    try std.testing.expectEqual(@as(?Side, null), sizedElsewhere(null, me, tall, 640, 600));
    try std.testing.expectEqual(@as(?Side, null), sizedElsewhere(me, me, tall, 640, 600));
    try std.testing.expectEqual(@as(?Side, null), sizedElsewhere(other, me, own, 640, 384));
    try std.testing.expectEqual(@as(?Side, .bottom), sizedElsewhere(other, me, tall, 640, 600));
    try std.testing.expectEqual(@as(?Side, .right), sizedElsewhere(other, me, wide, 900, 384));
}

test "showing a tab requests every block of every layer, once per tab and connection; a tab the person picked takes them, once, on the host's up it was picked on" {
    const block = struct {
        fn of(n: u48) api.Block {
            return .{ .block_id = api.testId(api.BlockId, n) };
        }
    }.of;
    const tiled = [_]api.Block{ block(2), block(3) };
    const floating = [_]api.Block{block(4)};
    const layers = [_]api.Layer{ .{ .kind = "tiled", .blocks = &tiled }, .{ .blocks = &floating } };
    const win: api.Window = .{ .window_id = api.testId(api.WindowId, 1), .layers = &layers };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const me = api.testId(api.ClientId, 1);
    const s = api.testId(api.SessionId, 9);
    var c: Claim = .{};
    const first = try c.shown(arena.allocator(), s, &win, me, 1);
    try std.testing.expectEqual(Mode.request, first.mode);
    try std.testing.expectEqual(@as(usize, 3), first.ids.len);
    for (first.ids, [_]u48{ 2, 3, 4 }) |id, n| try std.testing.expect(id.eql(api.testId(api.BlockId, n)));
    try std.testing.expectEqual(@as(usize, 0), (try c.shown(arena.allocator(), s, &win, me, 1)).ids.len);
    try std.testing.expectEqual(@as(usize, 3), (try c.shown(arena.allocator(), s, &win, api.testId(api.ClientId, 3), 1)).ids.len);
    c.pick(s, 1);
    const picked = try c.shown(arena.allocator(), s, &win, me, 1);
    try std.testing.expectEqual(Mode.take, picked.mode);
    try std.testing.expectEqual(@as(usize, 3), picked.ids.len);
    try std.testing.expectEqual(@as(usize, 0), (try c.shown(arena.allocator(), s, &win, me, 1)).ids.len);
    c.pick(api.testId(api.SessionId, 8), 1);
    const elsewhere = try c.shown(arena.allocator(), s, &win, api.testId(api.ClientId, 4), 1);
    try std.testing.expectEqual(Mode.request, elsewhere.mode);
    try std.testing.expectEqual(@as(usize, 3), elsewhere.ids.len);
    c.pick(s, 1);
    const later_up = try c.shown(arena.allocator(), s, &win, api.testId(api.ClientId, 5), 2);
    try std.testing.expectEqual(Mode.request, later_up.mode);
    try std.testing.expectEqual(@as(usize, 3), later_up.ids.len);
    c.pick(s, null);
    const while_down = try c.shown(arena.allocator(), s, &win, api.testId(api.ClientId, 6), 1);
    try std.testing.expectEqual(Mode.request, while_down.mode);
    try std.testing.expectEqual(@as(usize, 3), while_down.ids.len);
}

test "each activation owes one take until it ends, unless a host's prompt raised the window" {
    var c: Claim = .{};
    c.activation(true);
    try std.testing.expect(c.owed);
    c.owed = false;
    c.activation(true);
    try std.testing.expect(!c.owed);
    c.activation(false);
    // An activation that ends unpaid owes nothing once the window is behind.
    c.activation(true);
    try std.testing.expect(c.owed);
    c.activation(false);
    try std.testing.expect(!c.owed);
    c.next_activation = .prompt;
    c.activation(true);
    try std.testing.expect(!c.owed);
}
