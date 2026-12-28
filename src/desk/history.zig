//! Navigate Back and Forward: rex's focus history going back, and the client's own way forward.
const std = @import("std");
const api = @import("../rex/api.zig");

/// A pane to return to: its session, its tab and itself.
pub const Stop = struct { session: api.SessionId, window: api.WindowId, block: api.BlockId };

/// Back asks rex's focus_history.reverse, which keeps its cursor while Back
/// repeats; rex has no forward, so the way forward is the
/// client's: where each Back started, newest last, the oldest dropped when
/// full. One history, the shown host's.
pub const History = struct {
    cursor: ?i64 = null,
    forward: [32]Stop = undefined,
    forward_len: u8 = 0,
    /// Forward's pane, until its session's attach is answered: rex records
    /// the switch to another session as a focus change, so Forward's
    /// focus_block waits to be the newest (measured on a throwaway rex: one
    /// sent before landed the next Back on Forward's own pane).
    landing: ?Stop = null,
    /// rex answered a Back with `reversed: false`: there is nothing further
    /// back, and it can't know that ahead.
    at_start: bool = false,

    /// rex answered a Back that started at `from`: a move keeps its cursor
    /// for the next Back, and the way forward gains where it started.
    pub fn backed(self: *History, from: ?Stop, reversed: bool, cursor: ?i64) void {
        if (!reversed) {
            self.at_start = true;
            return;
        }
        self.cursor = cursor;
        const stop = from orelse return;
        if (self.forward_len == self.forward.len) {
            std.mem.copyForwards(Stop, self.forward[0 .. self.forward.len - 1], self.forward[1..]);
            self.forward_len -= 1;
        }
        self.forward[self.forward_len] = stop;
        self.forward_len += 1;
    }

    /// Forward's next pane, landing. Its focus_block leaves rex's cursor
    /// finding nothing, so the next Back starts from where Forward lands.
    pub fn takeForward(self: *History) ?Stop {
        if (self.forward_len == 0) return null;
        self.cursor = null;
        self.at_start = false;
        self.forward_len -= 1;
        self.landing = self.forward[self.forward_len];
        return self.landing;
    }

    /// The pane Forward focuses, once `joined` is its session.
    pub fn land(self: *History, joined: ?api.SessionId) ?Stop {
        const stop = self.landing orelse return null;
        if (joined == null or !joined.?.eql(stop.session)) return null;
        self.landing = null;
        return stop;
    }

    /// Back is lit until a Back finds nothing, and then until focus moves.
    pub fn canBack(self: *const History) bool {
        return !self.at_start;
    }

    pub fn canForward(self: *const History) bool {
        return self.forward_len > 0;
    }

    /// The person did something else: rex's cursor and the way forward go.
    pub fn moved(self: *History) void {
        self.* = .{};
    }
};

test "Back keeps rex's cursor and builds the way forward, Forward walks it and drops the cursor, anything else clears both" {
    const testing = std.testing;
    const s = api.testId(api.SessionId, 1);
    const w = api.testId(api.WindowId, 2);
    const at = struct {
        fn stop(s_: api.SessionId, w_: api.WindowId, n: u48) Stop {
            return .{ .session = s_, .window = w_, .block = api.testId(api.BlockId, n) };
        }
    }.stop;
    var h: History = .{};
    try testing.expectEqual(@as(?Stop, null), h.takeForward());
    // Two Backs from C then B: the second sends the first's cursor.
    h.backed(at(s, w, 3), true, 2);
    h.backed(at(s, w, 2), true, 1);
    try testing.expectEqual(@as(?i64, 1), h.cursor);
    try testing.expect(h.canBack() and h.canForward());
    // A Back that finds nothing changes nothing, and greys Back until focus moves.
    h.backed(at(s, w, 1), false, null);
    try testing.expectEqual(@as(?i64, 1), h.cursor);
    try testing.expectEqual(@as(u8, 2), h.forward_len);
    try testing.expect(!h.canBack() and h.canForward());
    // Forward comes back in order, and the next Back sends no cursor.
    try testing.expectEqual(at(s, w, 2), h.takeForward().?);
    try testing.expectEqual(@as(?i64, null), h.cursor);
    // Forward lands somewhere Back can leave from.
    try testing.expect(h.canBack());
    // It focuses once its session is joined.
    try testing.expectEqual(@as(?Stop, null), h.land(api.testId(api.SessionId, 9)));
    try testing.expectEqual(at(s, w, 2), h.land(s).?);
    try testing.expectEqual(@as(?Stop, null), h.land(s));
    try testing.expectEqual(at(s, w, 3), h.takeForward().?);
    try testing.expectEqual(@as(?Stop, null), h.takeForward());
    // A 33rd stop drops the oldest.
    for (1..34) |n| h.backed(at(s, w, @intCast(n)), true, 5);
    try testing.expectEqual(@as(u8, 32), h.forward_len);
    try testing.expectEqual(at(s, w, 2), h.forward[0]);
    try testing.expectEqual(at(s, w, 33), h.takeForward().?);
    h.backed(at(s, w, 1), false, null);
    try testing.expect(!h.canBack());
    h.moved();
    try testing.expect(h.cursor == null and h.takeForward() == null and h.canBack() and !h.canForward());
}
