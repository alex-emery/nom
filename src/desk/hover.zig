//! When the hover card shows: a delay after the pointer rests on a row, and none while it moves between rows; when the sidebar's title row or the tab bar shows under Toolbar Behavior, and where Toggle Sidebar sits.
const std = @import("std");
const rows = @import("rows.zig");
const config = @import("config.zig");

/// The rows with a card: a tab, in the tabs list or in Activity. Host,
/// session, group, note, detached and forward rows have none.
pub fn carded(kind: rows.Kind) bool {
    return kind == .tab or kind == .item;
}

/// The card's timing, on the injected monotonic clock in ms. The pointer
/// resting on a row shows its card after `delay_ms`; leaving the row hides
/// it, and entering another row within `warm_ms` shows that row's card at
/// once, as GTK's tooltips do.
pub const Hover = struct {
    delay_ms: u32 = 500,
    warm_ms: u32 = 300,
    fades: bool = false,
    state: State = .idle,

    pub const State = union(enum) {
        idle,
        waiting: struct { key: rows.Key, since: u64 },
        shown: rows.Key,
        /// A card closed by the pointer leaving its row: the next row's
        /// card shows at once until `until`.
        warm: struct { until: u64 },
    };

    pub fn enter(self: *Hover, key: rows.Key, now: u64) void {
        if (!carded(key.kind)) return;
        const warm = switch (self.state) {
            .warm => |w| now < w.until,
            else => false,
        };
        self.fades = !warm;
        self.state = if (warm) .{ .shown = key } else .{ .waiting = .{ .key = key, .since = now } };
    }

    pub fn leave(self: *Hover, now: u64) void {
        if (self.on() == null) return;
        self.state = if (self.shown(now) != null) .{ .warm = .{ .until = now + self.warm_ms } } else .idle;
    }

    /// A press, a key, a scroll, or a menu or question opening: no card
    /// until the pointer enters a row again.
    pub fn dismiss(self: *Hover) void {
        self.state = .idle;
    }

    pub fn shown(self: *const Hover, now: u64) ?rows.Key {
        return switch (self.state) {
            .shown => |key| key,
            .waiting => |w| if (now >= w.since + self.delay_ms) w.key else null,
            .idle, .warm => null,
        };
    }

    pub fn settle(self: *Hover, now: u64) void {
        if (self.shown(now)) |key| self.state = .{ .shown = key };
    }

    /// The row the pointer rests on, its card shown or not yet.
    pub fn on(self: *const Hover) ?rows.Key {
        return switch (self.state) {
            .waiting => |w| w.key,
            .shown => |key| key,
            .idle, .warm => null,
        };
    }

    /// When to ask `shown` again; null while nothing waits.
    pub fn next(self: *const Hover) ?u64 {
        return switch (self.state) {
            .waiting => |w| w.since + self.delay_ms,
            .idle, .shown, .warm => null,
        };
    }
};

/// The sidebar's title row under Toolbar Behavior, on the same
/// injected clock. "hover" slides it in when the pointer comes within
/// `grab_px` of the window's top and out `leave_ms` after the pointer leaves
/// it; "hidden" shows it only after Reveal Toolbar, until the pointer has
/// been in it and left, or `reveal_ms` after the reveal if it never enters.
pub const TitleRow = struct {
    pub const grab_px = 4;
    pub const leave_ms = 500;
    pub const reveal_ms = 3000;

    mode: config.TitleRow = .always,
    state: State = .away,
    held: bool = false,

    pub const State = union(enum) {
        away,
        /// The pointer is in the row.
        over,
        leaving: u64,
        revealed: u64,
    };

    /// A new mode starts with the row away; "always" shows it regardless.
    pub fn set(self: *TitleRow, mode: config.TitleRow) void {
        if (self.mode == mode) return;
        self.* = .{ .mode = mode, .held = self.held };
    }

    pub fn hold(self: *TitleRow, held: bool, now: u64) void {
        if (self.held == held) return;
        self.settle(now);
        self.held = held;
        if (!held and (self.state == .leaving or self.state == .revealed)) self.state = .{ .leaving = now };
    }

    /// The pointer is `y` pixels from the window's top (null: outside the
    /// window) and the row is `height` tall.
    pub fn pointer(self: *TitleRow, y: ?f64, height: u32, now: u64) void {
        self.settle(now);
        const inside = if (y) |held| held >= 0 and held < @as(f64, @floatFromInt(height)) else false;
        switch (self.state) {
            .away => if (self.mode == .hover and y != null and y.? >= 0 and y.? < grab_px) {
                self.state = .over;
            },
            .over => if (!inside) {
                self.state = .{ .leaving = now };
            },
            .leaving, .revealed => if (inside) {
                self.state = .over;
            },
        }
    }

    /// Reveal Toolbar: the row shows for `reveal_ms`, or until the pointer
    /// has been in it and left.
    pub fn reveal(self: *TitleRow, now: u64) void {
        if (self.mode == .always) return;
        self.state = .{ .revealed = now };
    }

    pub fn shown(self: *const TitleRow, now: u64) bool {
        if (self.mode == .always) return true;
        return if (self.next()) |at| now < at else self.state != .away;
    }

    pub fn settle(self: *TitleRow, now: u64) void {
        if (!self.shown(now)) self.state = .away;
    }

    /// When to ask `shown` again; null while nothing waits.
    pub fn next(self: *const TitleRow) ?u64 {
        if (self.mode == .always or self.held) return null;
        return switch (self.state) {
            .away, .over => null,
            .leaving => |since| since + leave_ms,
            .revealed => |since| since + reveal_ms,
        };
    }
};

pub const ToggleSeat = enum { sidebar, pane, corner, away };

pub fn toggleSeat(layout: config.ToolbarLayout, sidebar: bool, row: bool, carried: bool) ToggleSeat {
    if (layout == .above) return .away;
    if (sidebar) return .sidebar;
    if (!carried) return .corner;
    return if (row) .pane else .away;
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "the card shows 500 ms after the pointer rests on a tab or Activity row, and never for a leave before then" {
    const tab = fixture.rowKey(.tab, 1);
    var h: Hover = .{};
    h.enter(tab, 1000);
    try testing.expect(h.fades);
    try testing.expectEqual(@as(?u64, 1500), h.next());
    try testing.expectEqual(@as(?rows.Key, null), h.shown(1499));
    try testing.expectEqual(@as(?rows.Key, tab), h.shown(1500));
    try testing.expectEqual(@as(?rows.Key, tab), h.on());
    h.settle(1499);
    try testing.expectEqual(@as(?u64, 1500), h.next());
    h.settle(1500);
    try testing.expectEqual(@as(?rows.Key, tab), h.shown(1500));
    try testing.expectEqual(@as(?u64, null), h.next());

    const item = fixture.rowKey(.item, 2);
    h = .{};
    h.enter(item, 0);
    try testing.expectEqual(@as(?rows.Key, item), h.shown(500));

    // A leave before the delay shows nothing, at the delay or after, and
    // the next row waits its own delay: nothing was shown to warm it.
    h = .{};
    h.enter(tab, 1000);
    h.leave(1200);
    try testing.expectEqual(@as(?rows.Key, null), h.shown(1500));
    try testing.expectEqual(@as(?u64, null), h.next());
    h.enter(item, 1250);
    try testing.expectEqual(@as(?rows.Key, null), h.shown(1250));
    try testing.expectEqual(@as(?rows.Key, item), h.shown(1750));

    // Host, session, group, note, detached and forward rows have no card,
    // past the delay too.
    for ([_]rows.Kind{ .host, .session, .group, .note, .detached, .forward }) |kind| {
        h = .{};
        h.enter(fixture.rowKey(kind, 3), 0);
        try testing.expectEqual(@as(?rows.Key, null), h.shown(10_000));
        try testing.expectEqual(@as(?u64, null), h.next());
    }
}

test "moving to another tab row within 300 ms of leaving a shown card shows its card at once, and later waits the delay" {
    const one = fixture.rowKey(.tab, 1);
    const two = fixture.rowKey(.tab, 2);
    var h: Hover = .{};
    h.enter(one, 0);
    h.leave(600);
    try testing.expectEqual(@as(?rows.Key, null), h.shown(600));
    h.enter(two, 899);
    try testing.expect(!h.fades);
    try testing.expectEqual(@as(?rows.Key, two), h.shown(899));
    try testing.expectEqual(@as(?u64, null), h.next());

    h = .{};
    h.enter(one, 0);
    h.leave(600);
    h.enter(two, 900);
    try testing.expect(h.fades);
    try testing.expectEqual(@as(?rows.Key, null), h.shown(900));
    try testing.expectEqual(@as(?rows.Key, two), h.shown(1400));

    h = .{};
    h.enter(one, 0);
    h.leave(600);
    h.enter(fixture.rowKey(.session, 3), 850);
    h.enter(two, 899);
    try testing.expectEqual(@as(?rows.Key, two), h.shown(899));
}

test "a dismissed card stays shut until the pointer enters a row again" {
    const one = fixture.rowKey(.tab, 1);
    var h: Hover = .{};
    h.enter(one, 0);
    try testing.expectEqual(@as(?rows.Key, one), h.shown(500));
    h.dismiss();
    try testing.expectEqual(@as(?rows.Key, null), h.shown(10_000));
    try testing.expectEqual(@as(?u64, null), h.next());
    h.enter(one, 20_000);
    h.dismiss();
    try testing.expectEqual(@as(?rows.Key, null), h.shown(20_500));
    h.enter(fixture.rowKey(.tab, 2), 20_600);
    try testing.expectEqual(@as(?rows.Key, null), h.shown(20_600));
    try testing.expectEqual(@as(?rows.Key, fixture.rowKey(.tab, 2)), h.shown(21_100));
}

test "the title row: always shows; hover slides in at the window's top and out 500 ms after the pointer leaves it; hidden shows after Reveal Toolbar for 3 s, or until the pointer has been in it and left; held, it stays until 500 ms after it's let go; with the sidebar hidden its toggle rides the top-left pane's header while the row would show, or the corner with no tiled pane, and is nowhere with the toolbar above" {
    const height = 38;
    var t: TitleRow = .{};
    try testing.expect(t.shown(0) and t.next() == null);
    t.reveal(0);
    t.pointer(null, height, 10);
    try testing.expect(t.shown(10) and t.next() == null);

    // Hover: the row is away until the pointer is within 4 px of the top.
    t.set(.hover);
    try testing.expect(!t.shown(0));
    t.pointer(4, height, 100);
    try testing.expect(!t.shown(100));
    t.pointer(3.9, height, 200);
    try testing.expect(t.shown(200) and t.next() == null);
    // In the row, it stays; leaving starts the 500 ms.
    t.pointer(30, height, 300);
    try testing.expect(t.shown(300));
    t.pointer(60, height, 400);
    try testing.expect(t.shown(899) and !t.shown(900));
    try testing.expectEqual(@as(?u64, 900), t.next());
    t.pointer(10, height, 800);
    try testing.expect(t.shown(5000) and t.next() == null);
    // Out of the window altogether is a leave too; a late settle takes it away.
    t.pointer(null, height, 1000);
    t.settle(1500);
    try testing.expect(!t.shown(1500) and t.state == .away and t.next() == null);
    t.pointer(20, height, 1600);
    try testing.expect(!t.shown(1600));

    // Hidden: the top does nothing; Reveal Toolbar shows it for 3 s.
    t.set(.hidden);
    t.pointer(0, height, 2000);
    try testing.expect(!t.shown(2000));
    t.reveal(2000);
    try testing.expect(t.shown(4999) and !t.shown(5000));
    try testing.expectEqual(@as(?u64, 5000), t.next());
    // The pointer entering it takes over from the 3 s: it hides as hover does.
    t.reveal(6000);
    t.pointer(10, height, 8000);
    try testing.expect(t.shown(20_000) and t.next() == null);
    t.pointer(80, height, 8100);
    try testing.expect(t.shown(8599) and !t.shown(8600));
    // A reveal under hover shows it too.
    t.set(.hover);
    t.reveal(9000);
    try testing.expect(t.shown(9000) and !t.shown(12_000));

    t.settle(12_000);
    t.hold(true, 12_000);
    try testing.expect(!t.shown(12_000));
    t.pointer(0, height, 12_100);
    t.pointer(null, height, 12_200);
    try testing.expect(t.shown(60_000));
    try testing.expectEqual(@as(?u64, null), t.next());
    t.hold(false, 60_000);
    try testing.expect(t.shown(60_499));
    try testing.expect(!t.shown(60_500));
    t.settle(60_500);
    t.set(.hidden);
    t.reveal(61_000);
    t.hold(true, 61_100);
    try testing.expect(t.shown(70_000));
    t.hold(false, 70_000);
    try testing.expectEqual(@as(?u64, 70_500), t.next());

    try testing.expectEqual(ToggleSeat.sidebar, toggleSeat(.left, true, false, true));
    try testing.expectEqual(ToggleSeat.pane, toggleSeat(.left, false, true, true));
    try testing.expectEqual(ToggleSeat.away, toggleSeat(.left, false, false, true));
    try testing.expectEqual(ToggleSeat.corner, toggleSeat(.left, false, false, false));
    for ([_]bool{ true, false }) |sidebar| try testing.expectEqual(ToggleSeat.away, toggleSeat(.above, sidebar, true, sidebar));
}
