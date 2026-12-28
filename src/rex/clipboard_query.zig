//! OSC 52 clipboard reads: finds a program's query in its bytes and holds each ask until answered.
const std = @import("std");
const api = @import("api.zig");

pub const Terminator = enum { bel, st };

pub const Scanner = struct {
    state: State = .ground,

    const State = enum { ground, escape, bracket, five, two, selection, question, end, maybe_st };

    /// Feeds live bytes; the last query they completed, if any. A copy
    /// (its third field is base64, never ?) is no query.
    pub fn feed(self: *Scanner, bytes: []const u8) ?Terminator {
        var found: ?Terminator = null;
        var i: usize = 0;
        while (i < bytes.len) {
            const again = self.step(bytes[i], &found);
            if (!again) i += 1;
        }
        return found;
    }

    fn step(self: *Scanner, b: u8, found: *?Terminator) bool {
        const next: ?State = switch (self.state) {
            .ground => {
                self.state = if (b == 0x1b) .escape else .ground;
                return false;
            },
            .escape => if (b == ']') .bracket else null,
            .bracket => if (b == '5') .five else null,
            .five => if (b == '2') .two else null,
            .two => if (b == ';') .selection else null,
            .selection => if (std.ascii.isAlphanumeric(b)) .selection else if (b == ';') .question else null,
            .question => if (b == '?') .end else null,
            .end => if (b == 0x07) end: {
                found.* = .bel;
                break :end .ground;
            } else if (b == 0x1b) .maybe_st else null,
            .maybe_st => if (b == '\\') end: {
                found.* = .st;
                break :end .ground;
            } else null,
        };
        if (next) |n| {
            self.state = n;
            return false;
        }
        self.state = .ground;
        return true;
    }
};

/// The reply to a query: the text in base64, empty for a refusal, ended as
/// the query was.
pub fn reply(a: std.mem.Allocator, text: []const u8, t: Terminator) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const tail: []const u8 = if (t == .bel) "\x07" else "\x1b\\";
    const n = enc.calcSize(text.len);
    const out = try a.alloc(u8, 7 + n + tail.len);
    @memcpy(out[0..7], "\x1b]52;c;");
    _ = enc.encode(out[7..][0..n], text);
    @memcpy(out[7 + n ..], tail);
    return out;
}

pub const timeout_ms: i64 = 60_000;

/// Each program's ask until it is answered, with the host it came from;
/// `Host` is the caller's.
pub fn Asks(comptime Host: type) type {
    return struct {
        list: std.ArrayList(Ask) = .empty,

        const Self = @This();
        pub const Ask = struct { host: Host, session: api.SessionId, block: api.BlockId, terminator: Terminator, deadline_ms: i64, allowed: bool = false };

        pub fn deinit(self: *Self, a: std.mem.Allocator) void {
            self.list.deinit(a);
        }

        pub fn open(self: *Self, a: std.mem.Allocator, host: Host, session: api.SessionId, block: api.BlockId, t: Terminator, now_ms: i64) !void {
            _ = self.take(block);
            try self.list.append(a, .{ .host = host, .session = session, .block = block, .terminator = t, .deadline_ms = now_ms + timeout_ms });
        }

        pub fn take(self: *Self, block: api.BlockId) ?Ask {
            for (self.list.items, 0..) |ask, i| if (ask.block.eql(block)) return self.list.orderedRemove(i);
            return null;
        }

        /// The person allowed `block`'s ask: it stays, so whatever ends an
        /// ask ends it, until the clipboard's read takes it.
        pub fn allow(self: *Self, block: api.BlockId) bool {
            for (self.list.items) |*ask| if (ask.block.eql(block)) {
                ask.allowed = true;
                return true;
            };
            return false;
        }

        pub fn takeAllowed(self: *Self, block: api.BlockId) ?Ask {
            for (self.list.items, 0..) |ask, i| if (ask.block.eql(block) and ask.allowed) return self.list.orderedRemove(i);
            return null;
        }

        pub fn expired(self: *Self, now_ms: i64) ?Ask {
            for (self.list.items, 0..) |ask, i| if (now_ms >= ask.deadline_ms) return self.list.orderedRemove(i);
            return null;
        }

        pub fn nextDeadline(self: *const Self) ?i64 {
            if (self.list.items.len == 0) return null;
            var next = self.list.items[0].deadline_ms;
            for (self.list.items[1..]) |ask| next = @min(next, ask.deadline_ms);
            return next;
        }

        pub fn of(self: *Self, host: Host) ?Ask {
            for (self.list.items, 0..) |ask, i| if (ask.host == host) return self.list.orderedRemove(i);
            return null;
        }
    };
}

const testing = std.testing;

test "a query split anywhere is found once; a copy is not a query; the reply ends as the query did" {
    const query = "ab\x1b]52;c;?\x07cd";
    for (1..query.len) |cut| {
        var s: Scanner = .{};
        const first = s.feed(query[0..cut]);
        const second = s.feed(query[cut..]);
        try testing.expectEqual(@as(?Terminator, .bel), first orelse second);
        try testing.expect(first == null or second == null);
    }
    var s: Scanner = .{};
    try testing.expectEqual(@as(?Terminator, .st), s.feed("\x1b]52;;?\x1b\\"));
    try testing.expect(s.feed("\x1b]52;c;aGk=\x07") == null);
    try testing.expectEqual(@as(?Terminator, .bel), s.feed("\x1b\x1b]52;p;?\x07"));
    const r = try reply(testing.allocator, "hi", .bel);
    defer testing.allocator.free(r);
    try testing.expectEqualStrings("\x1b]52;c;aGk=\x07", r);
    const empty = try reply(testing.allocator, "", .st);
    defer testing.allocator.free(empty);
    try testing.expectEqualStrings("\x1b]52;c;\x1b\\", empty);
}

test "an ask lasts 60 s, a newer query for its block replaces it, each is answered once, each keeps its host, and an allowed one stays until its read takes it" {
    var asks: Asks(u8) = .{};
    defer asks.deinit(testing.allocator);
    const s = api.testId(api.SessionId, 1);
    const b1 = api.testId(api.BlockId, 1);
    const b2 = api.testId(api.BlockId, 2);
    const b3 = api.testId(api.BlockId, 3);
    try testing.expectEqual(@as(?i64, null), asks.nextDeadline());
    try asks.open(testing.allocator, 1, s, b1, .bel, 1000);
    try asks.open(testing.allocator, 2, s, b2, .bel, 5000);
    try asks.open(testing.allocator, 1, s, b1, .st, 2000);
    try testing.expectEqual(@as(usize, 2), asks.list.items.len);
    try testing.expectEqual(@as(?i64, 2000 + timeout_ms), asks.nextDeadline());
    try testing.expect(asks.expired(61_999) == null);
    const due = asks.expired(62_000).?;
    try testing.expect(due.block.eql(b1));
    try testing.expect(due.terminator == .st);
    try testing.expect(due.host == 1);
    try testing.expect(asks.take(b1) == null);
    try asks.open(testing.allocator, 1, s, b3, .bel, 3000);
    try testing.expect(asks.of(1).?.block.eql(b3));
    try testing.expect(asks.of(1) == null);
    try testing.expect(asks.take(b2).?.host == 2);
    try testing.expect(asks.of(2) == null);
    // An allowed ask stays until its read takes it; a newer query for its
    // block replaces it unallowed.
    try asks.open(testing.allocator, 1, s, b1, .bel, 4000);
    try testing.expect(asks.takeAllowed(b1) == null);
    try testing.expect(asks.allow(b1));
    try testing.expect(!asks.allow(b2));
    const allowed = asks.takeAllowed(b1).?;
    try testing.expect(allowed.allowed);
    try testing.expect(asks.take(b1) == null);
    try asks.open(testing.allocator, 1, s, b1, .bel, 4000);
    try testing.expect(asks.allow(b1));
    try asks.open(testing.allocator, 1, s, b1, .st, 4000);
    try testing.expect(asks.takeAllowed(b1) == null);
    try testing.expect(asks.allow(b1));
}
