//! Desktop notifications: whether one posts, its text, id and click target, and the rate limit; a program status rise, or a program's own.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const status = @import("status.zig");
const config = @import("config.zig");
const fixture = @import("fixture.zig");

pub const Text = struct { title: []const u8, body: []const u8 };

pub const Buf = [1024]u8;

pub const From = union(enum) { rise: store.Facts.State, program };

/// Whether a notification posts: only while nom is in the background, never
/// for a muted tab, and for a rise only with system notifications on and
/// "notifications" in its state's switches; a program's own only with
/// Terminal Notifications on.
pub fn posts(n: *const config.NotificationOptions, from: From, active: bool, muted: bool) bool {
    if (active or muted) return false;
    return switch (from) {
        .rise => |s| n.system and status.switches(n, s).has(.notifications),
        .program => n.terminal,
    };
}

/// The sound a rise plays, from the freedesktop sound theme:
/// only with Play sounds on, "sound" in its state's switches, the tab not
/// muted and a volume above 0. It plays in front too.
pub fn sound(n: *const config.NotificationOptions, summary: store.Facts.State, muted: bool) ?[:0]const u8 {
    if (muted or !n.sounds or n.volume == 0 or !status.switches(n, summary).has(.sound)) return null;
    return switch (summary) {
        .blocked => "dialog-warning",
        .@"error" => "dialog-error",
        .done => "complete",
        .working, .idle => null,
    };
}

/// The program's name for a record: its effective_app, else the process
/// that reported it; empty when rex knows neither.
pub fn name(r: ?*const store.Facts.Status) []const u8 {
    const held = r orelse return "";
    return if (held.effective_app.len > 0) held.effective_app else held.owner;
}

/// A rise: the program's name, else the tab's title; its message, else the
/// state's word; then which terminal it came from.
pub fn rise(buf: *Buf, summary: store.Facts.State, r: ?*const store.Facts.Status, session: []const u8, tab: []const u8) Text {
    const word = if (summary == .working or summary == .idle) "" else status.label(summary);
    return compose(buf, name(r), if (r) |held| held.msg else "", word, session, tab);
}

/// A program's own notification (OSC 9 and 777); OSC 9 sends no title, so
/// the tab names it.
pub fn program(buf: *Buf, title: []const u8, body: []const u8, session: []const u8, tab: []const u8) Text {
    return compose(buf, title, body, "", session, tab);
}

/// Every part a program wrote goes through status.plain; the body's last
/// line says which terminal it came from.
fn compose(buf: *Buf, title: []const u8, body: []const u8, word: []const u8, session: []const u8, tab: []const u8) Text {
    const own = status.plain(buf[0..200], title);
    const head = if (own.len > 0) own else status.plain(buf[0..200], tab);
    var at = head.len;
    const start = at;
    at += status.plain(buf[at..][0..512], body).len;
    if (at == start) {
        @memcpy(buf[at..][0..word.len], word);
        at += word.len;
    }
    if (at > start) {
        buf[at] = '\n';
        at += 1;
    }
    at += status.plain(buf[at..][0..120], session).len;
    const dot = " \u{b7} ";
    @memcpy(buf[at..][0..dot.len], dot);
    at += dot.len;
    at += status.plain(buf[at..][0..120], tab).len;
    return .{ .title = head, .body = buf[start..at] };
}

/// The rate limit on side effects: at most one per block per gap; a later
/// one is dropped, not queued.
pub const Throttle = struct {
    last: std.AutoHashMapUnmanaged(status.Key, u64) = .empty,

    pub fn deinit(self: *Throttle, a: std.mem.Allocator) void {
        self.last.deinit(a);
    }

    /// True when the block posted nothing in the last gap_ms; then records now.
    pub fn allow(self: *Throttle, a: std.mem.Allocator, key: status.Key, now_ms: u64, gap_ms: u32) !bool {
        const gop = try self.last.getOrPut(a, key);
        if (gop.found_existing and now_ms -| gop.value_ptr.* < gap_ms) return false;
        gop.value_ptr.* = now_ms;
        return true;
    }

    pub fn forget(self: *Throttle, host: store.HostKey) void {
        var it = self.last.keyIterator();
        while (it.next()) |k| if (k.host == host) {
            self.last.removeByPtr(k);
            it = self.last.keyIterator();
        };
    }
};

pub fn id(buf: *[64]u8, block: api.BlockId) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "nom-{f}", .{block}, 0) catch unreachable;
}

/// The block and the host's key: a host whose key isn't known has no target.
pub fn target(buf: []u8, h: *const store.Host, block: api.BlockId) ?[:0]const u8 {
    const key = h.key orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{f}\n{s}", .{ block, h.store.keyText(key) }, 0) catch null;
}

pub const Clicked = struct { host: *store.Host, block: api.BlockId };

/// The host and block a notification's click target names, while the host
/// is in the store.
pub fn clicked(s: *const store.Store, text: []const u8) ?Clicked {
    const nl = std.mem.indexOfScalar(u8, text, '\n') orelse return null;
    const block = api.BlockId.parse(text[0..nl]) catch return null;
    const host = s.hostByKey(s.knownKey(text[nl + 1 ..]) orelse return null) orelse return null;
    return .{ .host = host, .block = block };
}

test "a notification posts only in the background, as its switches allow; a rise names the program, its message or its state, and the terminal; the throttle drops what comes inside its gap; a click target comes back whole" {
    const t = std.testing;
    var n: config.NotificationOptions = .{};
    const Case = struct { from: From, active: bool = false, muted: bool = false, want: bool };
    const cases = [_]Case{
        .{ .from = .{ .rise = .blocked }, .want = true },
        .{ .from = .{ .rise = .blocked }, .active = true, .want = false },
        .{ .from = .{ .rise = .blocked }, .muted = true, .want = false },
        .{ .from = .{ .rise = .done }, .want = true },
        .{ .from = .{ .rise = .working }, .want = false },
        .{ .from = .program, .want = true },
        .{ .from = .program, .active = true, .want = false },
        .{ .from = .program, .muted = true, .want = false },
    };
    for (cases) |case| try t.expectEqual(case.want, posts(&n, case.from, case.active, case.muted));
    n.system = false;
    try t.expect(!posts(&n, .{ .rise = .blocked }, false, false) and posts(&n, .program, false, false));
    n = .{};
    n.terminal = false;
    try t.expect(posts(&n, .{ .rise = .blocked }, false, false) and !posts(&n, .program, false, false));
    n = .{};
    n.done = .{ .set = .initOne(.tabs) };
    try t.expect(!posts(&n, .{ .rise = .done }, false, false) and posts(&n, .{ .rise = .@"error" }, false, false));

    n = .{};
    // Sounds: blocked, error and done play their theme's sound, in front or
    // not; working and idle none; mute, Play sounds, the volume and the
    // state's list each silence it.
    try t.expectEqualStrings("dialog-warning", sound(&n, .blocked, false).?);
    try t.expectEqualStrings("dialog-error", sound(&n, .@"error", false).?);
    try t.expectEqualStrings("complete", sound(&n, .done, false).?);
    try t.expect(sound(&n, .working, false) == null and sound(&n, .idle, false) == null);
    try t.expect(sound(&n, .blocked, true) == null);
    n.sounds = false;
    try t.expect(sound(&n, .blocked, false) == null);
    n = .{};
    n.volume = 0;
    try t.expect(sound(&n, .blocked, false) == null);
    n = .{};
    n.blocked = .{ .set = .initMany(&.{ .tabs, .notifications, .badge }) };
    try t.expect(sound(&n, .blocked, false) == null and sound(&n, .done, false) != null);
    n.working = .all;
    try t.expect(sound(&n, .working, false) == null);

    var buf: Buf = undefined;
    var rec: store.Facts.Status = .{ .id = @constCast(""), .state = .blocked, .effective_app = @constCast("claude"), .owner = @constCast("node"), .msg = @constCast("Allow\u{202e} edit?\n") };
    var got = rise(&buf, .blocked, &rec, "work", "infra");
    try t.expectEqualStrings("claude", got.title);
    try t.expectEqualStrings("Allow edit?\nwork \u{b7} infra", got.body);
    rec.effective_app = @constCast("");
    rec.msg = @constCast("");
    got = rise(&buf, .blocked, &rec, "work", "infra");
    try t.expectEqualStrings("node", got.title);
    try t.expectEqualStrings("Waiting for you\nwork \u{b7} infra", got.body);
    got = rise(&buf, .done, null, "work", "infra");
    try t.expectEqualStrings("infra", got.title);
    try t.expectEqualStrings("Done\nwork \u{b7} infra", got.body);
    try t.expectEqualStrings("Failed\nwork \u{b7} infra", rise(&buf, .@"error", null, "work", "infra").body);
    // OSC 9 sends no title: the tab names it.
    got = program(&buf, "", "build\x1b finished", "work", "infra");
    try t.expectEqualStrings("infra", got.title);
    try t.expectEqualStrings("build finished\nwork \u{b7} infra", got.body);
    got = program(&buf, "make", "", "work", "infra");
    try t.expectEqualStrings("make", got.title);
    try t.expectEqualStrings("work \u{b7} infra", got.body);

    const h: store.HostKey = @fromBackingInt(@intCast(0));
    var throttle: Throttle = .{};
    defer throttle.deinit(t.allocator);
    const one: status.Key = .{ .host = h, .block = api.testId(api.BlockId, 1) };
    const two: status.Key = .{ .host = h, .block = api.testId(api.BlockId, 2) };
    try t.expect(try throttle.allow(t.allocator, one, 10_000, 5000));
    try t.expect(!try throttle.allow(t.allocator, one, 14_999, 5000));
    try t.expect(try throttle.allow(t.allocator, two, 14_999, 5000));
    try t.expect(try throttle.allow(t.allocator, one, 15_000, 5000));
    throttle.forget(h);
    try t.expectEqual(@as(usize, 0), throttle.last.count());

    // A click finds the host and block it was posted for, though rex's list
    // renamed the host in between; a host no longer in the store is none.
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const box = try fx.host("box", .up);
    const b = api.testId(api.BlockId, 9);
    var ib: [64]u8 = undefined;
    try std.testing.expect(std.mem.startsWith(u8, id(&ib, b), "nom-block:"));
    var tb: [256]u8 = undefined;
    const text = target(&tb, box, b).?;
    box.name = try fx.arena.allocator().dupe(u8, "box-renamed");
    const back = clicked(&fx.store, text) orelse return error.TestClickLost;
    try std.testing.expect(back.host == box and back.block.eql(b));
    _ = fx.store.hosts.pop();
    try std.testing.expect(clicked(&fx.store, text) == null);
}
