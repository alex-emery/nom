//! Counters any thread adds to without a lock: a timing's maximum, last and recent maximum, and a stamp's age.
//! Building block: Stats.
const std = @import("std");

/// A count that any thread adds to; a reader may see two counts one event apart.
pub const Count = std.atomic.Value(u64);

/// Durations in nanoseconds. `recent` is the largest since the last
/// `takeRecent`, which the snapshot reads.
pub const Timing = struct {
    max: Count = .init(0),
    last: Count = .init(0),
    recent: Count = .init(0),

    pub const Read = struct { max: u64, last: u64 };

    pub fn add(self: *Timing, ns: u64) void {
        _ = self.max.fetchMax(ns, .monotonic);
        _ = self.recent.fetchMax(ns, .monotonic);
        self.last.store(ns, .monotonic);
    }

    pub fn since(self: *Timing, start_ns: u64, now_ns: u64) void {
        self.add(now_ns -| start_ns);
    }

    pub fn read(self: *const Timing) Read {
        return .{ .max = self.max.load(.monotonic), .last = self.last.load(.monotonic) };
    }

    /// The largest since the last call; the next call counts from here.
    pub fn takeRecent(self: *Timing) u64 {
        return self.recent.swap(0, .monotonic);
    }
};

/// A moment on the monotonic clock, in nanoseconds; 0 is never.
pub const Stamp = struct {
    ns: Count = .init(0),

    pub fn set(self: *Stamp, now_ns: u64) void {
        self.ns.store(now_ns, .monotonic);
    }

    pub fn clear(self: *Stamp) void {
        self.ns.store(0, .monotonic);
    }

    pub fn get(self: *const Stamp) ?u64 {
        const at = self.ns.load(.monotonic);
        return if (at == 0) null else at;
    }

    pub fn age(self: *const Stamp, now_ns: u64) ?u64 {
        return now_ns -| (self.get() orelse return null);
    }
};

const testing = std.testing;

test "a timing keeps its maximum and last, and its recent maximum starts over when read" {
    var t: Timing = .{};
    t.add(10);
    t.add(30);
    t.since(100, 120);
    try testing.expectEqual(Timing.Read{ .max = 30, .last = 20 }, t.read());
    try testing.expectEqual(@as(u64, 30), t.takeRecent());
    try testing.expectEqual(@as(u64, 0), t.takeRecent());
    t.add(5);
    try testing.expectEqual(@as(u64, 5), t.takeRecent());
    try testing.expectEqual(@as(u64, 30), t.read().max);
}

test "a stamp has no age until set, then its age counts from it" {
    var s: Stamp = .{};
    try testing.expectEqual(@as(?u64, null), s.age(500));
    s.set(200);
    try testing.expectEqual(@as(?u64, 300), s.age(500));
    try testing.expectEqual(@as(?u64, 0), s.age(100));
    s.clear();
    try testing.expectEqual(@as(?u64, null), s.get());
}
