//! The close question: whether closing a pane, tab or session asks first, and what it says; whether a close, or a program's exit, takes the session's last tab, and so ends it; and the hosts of the closes Undo Close can bring back, newest last.
//! It asks from the program status, never from a process ending.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const status = @import("status.zig");
const title_mod = @import("title.zig");
const notify = @import("notify.zig");
const audio = @import("audio.zig");
const failure = @import("failure.zig");
const config = @import("config.zig");

pub const Subject = enum { pane, tab, other_tabs, other_panes, session };

/// Why closing looks like a mistake, strongest first. Each names the
/// program, "" when no name is known.
pub const Reason = union(enum) {
    waiting: []const u8,
    working: []const u8,
    finished: []const u8,
    unseen: []const u8,
    marked,
};

/// One pane of what closes, as the store and Attention hold it.
pub const Pane = struct {
    block: api.BlockId,
    /// The block's most severe record; null with none.
    record: ?*const store.Facts.Status = null,
    summary: store.Facts.State = .idle,
    unseen: bool = false,
    icon: [:0]const u8 = title_mod.icons[0].icon,
};

pub const Question = struct {
    subject: Subject,
    reason: ?Reason,
    /// The pane the reason names, which the → button shows; null for a mark.
    block: ?api.BlockId,
    icon: [:0]const u8,
};

/// How long a done report reads "just finished".
pub const just_finished_ms = 10_000;

/// The question for closing `subject`, whose panes are `panes` in layer
/// order and whose tab, or a tab of it, is marked unread (`marked`). Null:
/// close at once. `now_ms` is the wall clock, in ms since the epoch.
pub fn ask(subject: Subject, panes: []const Pane, marked: bool, confirm: config.ConfirmClose, now_ms: i64) ?Question {
    if (confirm == .never) return null;
    var best: ?*const Pane = null;
    var rank: u3 = 0;
    for (panes) |*p| {
        const r = rankOf(p, now_ms);
        if (r <= rank) continue;
        rank = r;
        best = p;
    }
    const p = best orelse {
        const nothing_covered = panes.len == 0 and subject != .session;
        if (!marked and (confirm == .automatic or nothing_covered)) return null;
        return .{ .subject = subject, .reason = if (marked) .marked else null, .block = null, .icon = if (panes.len > 0) panes[0].icon else title_mod.icons[0].icon };
    };
    const name = notify.name(p.record);
    return .{
        .subject = subject,
        .reason = switch (rank) {
            4 => .{ .waiting = name },
            3 => .{ .working = name },
            2 => .{ .finished = name },
            else => .{ .unseen = name },
        },
        .block = p.block,
        .icon = p.icon,
    };
}

/// 4 waiting, 3 still working, 2 just finished, 1 unseen, 0 none. A seen
/// error, or a done reported 10 s or more ago and seen, is no reason.
fn rankOf(p: *const Pane, now_ms: i64) u3 {
    return switch (p.summary) {
        .blocked => 4,
        .working => 3,
        .done => if (p.record != null and now_ms - p.record.?.updated_ms < just_finished_ms) 2 else @intFromBool(p.unseen),
        .@"error" => @intFromBool(p.unseen),
        .idle => 0,
    };
}

pub fn title(subject: Subject) [:0]const u8 {
    return switch (subject) {
        .pane => "Did you mean to close this pane?",
        .tab => "Did you mean to close this tab?",
        .other_tabs => "Did you mean to close the other tabs?",
        .other_panes => "Did you mean to close the other panes?",
        .session => "Did you mean to close this session?",
    };
}

pub fn button(subject: Subject) [:0]const u8 {
    return switch (subject) {
        .pane => "Close Pane",
        .tab => "Close Tab",
        .other_tabs => "Close Tabs",
        .other_panes => "Close Panes",
        .session => "Close Session",
    };
}

/// The reason's line, Rex.app's words, the name made plain text.
pub fn line(buf: []u8, reason: ?Reason) [:0]const u8 {
    var plain_buf: [256]u8 = undefined;
    switch (reason orelse return "") {
        .marked => return "You marked this as unread to come back to",
        inline else => |name, tag| {
            if (name.len > 0) return std.fmt.bufPrintSentinel(buf, "{s}" ++ comptime suffix(tag), .{status.plain(&plain_buf, name)}, 0) catch "";
            return if (tag == .unseen) "There\u{2019}s a response you haven\u{2019}t seen" else "A program" ++ comptime suffix(tag);
        },
    }
}

fn suffix(comptime tag: std.meta.Tag(Reason)) []const u8 {
    return switch (tag) {
        .waiting => " is waiting on a response",
        .working => " is still working",
        .finished => " just finished",
        .unseen => " has a response you haven\u{2019}t seen",
        .marked => unreachable,
    };
}

/// The windows closing `subject` touches in a view, one `next` at a time,
/// and `takes`: which of such a window's panes it closes. `window` and
/// `block` are the tab and pane the close was asked of; a subject without the
/// one it needs covers nothing.
pub const Covered = struct {
    windows: []const api.Window,
    subject: Subject,
    window: ?api.WindowId,
    block: ?api.BlockId,

    pub fn next(self: *Covered) ?*const api.Window {
        while (self.windows.len > 0) {
            const w = &self.windows[0];
            self.windows = self.windows[1..];
            const id = w.window_id orelse continue;
            const hit = switch (self.subject) {
                .pane => w.block(self.block orelse return null) != null,
                .tab, .other_panes => id.eql(self.window orelse return null),
                .other_tabs => !id.eql(self.window orelse return null),
                .session => true,
            };
            if (hit) return w;
        }
        return null;
    }

    pub fn takes(self: Covered, b: api.BlockId) bool {
        return switch (self.subject) {
            .pane => b.eql(self.block orelse return false),
            .other_panes => !b.eql(self.block orelse return false),
            .tab, .other_tabs, .session => true,
        };
    }
};

pub fn covered(v: *const api.View, subject: Subject, window: ?api.WindowId, block: ?api.BlockId) Covered {
    return .{ .windows = v.windowList(), .subject = subject, .window = window, .block = block };
}

pub fn ends(v: *const api.View, listed: []const api.ListedBlock, cover: Covered) bool {
    if (cover.subject == .session) return true;
    if (anyLeftBehind(listed)) return false;
    var rest = cover;
    if (rest.next() == null or v.windowList().len != 1) return false;
    for (v.windowList()[0].layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (!cover.takes(id)) return false;
    return true;
}

fn anyLeftBehind(listed: []const api.ListedBlock) bool {
    for (listed) |*b| if (b.detached() and audio.Flavor.of(b.flavor) == null) return true;
    return false;
}

pub fn takeExited(h: *store.Host, shown: ?api.SessionId) ?api.SessionId {
    const s = h.exited orelse return null;
    if (h.asking(.view, s) != null or h.viewBehind(s) or h.asking(.list_blocks, s) != null) return null;
    h.exited = null;
    const v = h.view(s) orelse return null;
    return if (shown != null and shown.?.eql(s) and v.windowList().len == 0 and !anyLeftBehind(h.listedBlocks(s))) s else null;
}

pub fn act(subject: Subject) failure.Act {
    return switch (subject) {
        .pane, .other_panes => .pane,
        .tab, .other_tabs => .tab_close,
        .session => .session_close,
    };
}

pub const Closed = struct { host: store.HostHandle, at_ns: u64 };

pub fn takeUndoHost(closed_on: *std.ArrayList(Closed), pressed_ns: u64, s: *const store.Store) ?*store.Host {
    var i = closed_on.items.len;
    while (i > 0) {
        i -= 1;
        const h = s.host(closed_on.items[i].host);
        const newer = for (closed_on.items[i..]) |later| {
            if (later.host == closed_on.items[i].host and later.at_ns > pressed_ns) break true;
        } else false;
        if (newer or (h != null and h.?.conn != .paused and !h.?.isUp())) continue;
        _ = closed_on.orderedRemove(i);
        if (h != null and h.?.isUp()) return h;
    }
    return null;
}

pub fn undoSpent(closed_on: *std.ArrayList(Closed), host: store.HostHandle, asked_ns: u64) void {
    while (for (closed_on.items, 0..) |c, i| {
        if (c.host == host and c.at_ns <= asked_ns) break i;
    } else null) |i| _ = closed_on.orderedRemove(i);
}

/// The panes of `w`, a window `cover` gave, that closing takes, in layer order.
pub fn panesOf(out: *std.ArrayList(Pane), a: std.mem.Allocator, h: *const store.Host, cover: Covered, w: *const api.Window, att: *const status.Attention) !void {
    for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (cover.takes(id)) try out.append(a, paneOf(h, id, att));
}

fn paneOf(h: *const store.Host, id: api.BlockId, att: *const status.Attention) Pane {
    const f = h.factsOf(id);
    return .{
        .block = id,
        .record = if (f) |held| status.record(held) else null,
        .summary = status.summary(f),
        .unseen = att.blockUnseen(h, id),
        .icon = title_mod.paneIcon(f),
    };
}

const testing = std.testing;
const fixture = @import("fixture.zig");
const test_store = @import("test_store.zig");

test "close: closing asks from the program status, names the strongest reason, and closes at once with none; one that takes the last tab ends the session, unless a detached block other than a microphone or speaker block is left, and so does its program's exit while the session is shown, once rex's answers say so; Undo Close goes to the newest close whose host is up, leaves one that is down for later and drops one disconnected or gone, then to the shown host, once; a host with none left is asked no more, and a close made after the press is left for the next" {
    const now: i64 = 1_800_000_000_000;
    const rec = struct {
        fn of(state: store.Facts.State, app: []const u8, owner: []const u8, updated_ms: i64) store.Facts.Status {
            return .{ .id = @constCast(""), .state = state, .effective_app = @constCast(app), .owner = @constCast(owner), .updated_ms = updated_ms };
        }
    };
    const blocked = rec.of(.blocked, "", "bash", now - 60_000);
    const working = rec.of(.working, "Claude Code", "claude", now - 60_000);
    const fresh = rec.of(.done, "Claude Code", "claude", now - 9_999);
    const stale = rec.of(.done, "Claude Code", "claude", now - 10_000);
    const future = rec.of(.done, "", "", now + 5_000);
    const failed = rec.of(.@"error", "", "make", now - 60_000);
    const idle = rec.of(.idle, "", "zsh", now);
    const Case = struct { panes: []const Pane, marked: bool = false, want: ?Reason, block: ?u48 = null, icon: []const u8 = "" };
    const cases = [_]Case{
        // vim reports no status: no record, nothing to ask.
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .icon = "nom-program-vim-symbolic" }}, .want = null },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &idle, .summary = .idle }}, .want = null },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &blocked, .summary = .blocked }}, .want = .{ .waiting = "bash" }, .block = 1, .icon = "nom-program-shell-symbolic" },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &working, .summary = .working, .icon = "nom-program-claude-symbolic" }}, .want = .{ .working = "Claude Code" }, .block = 1, .icon = "nom-program-claude-symbolic" },
        // OSC 9;4 alone: working, with no record to name the program.
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .summary = .working }}, .want = .{ .working = "" }, .block = 1 },
        // The 10 s edge, and a record dated ahead of nom's clock.
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &fresh, .summary = .done }}, .want = .{ .finished = "Claude Code" }, .block = 1 },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &stale, .summary = .done }}, .want = null },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &stale, .summary = .done, .unseen = true }}, .want = .{ .unseen = "Claude Code" }, .block = 1 },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &future, .summary = .done }}, .want = .{ .finished = "" }, .block = 1 },
        // A seen error asks nothing; an unseen one asks.
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &failed, .summary = .@"error" }}, .want = null },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &failed, .summary = .@"error", .unseen = true }}, .want = .{ .unseen = "make" }, .block = 1 },
        // Marked unread, with no pane's reason; a pane's reason wins over it.
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .icon = "nom-program-vim-symbolic" }}, .marked = true, .want = .marked, .icon = "nom-program-vim-symbolic" },
        .{ .panes = &.{.{ .block = api.testId(api.BlockId, 1), .record = &fresh, .summary = .done }}, .marked = true, .want = .{ .finished = "Claude Code" }, .block = 1 },
        // The strongest of two panes, wherever it sits; on a tie the first.
        .{ .panes = &.{ .{ .block = api.testId(api.BlockId, 1), .record = &fresh, .summary = .done, .icon = "nom-program-claude-symbolic" }, .{ .block = api.testId(api.BlockId, 2), .record = &blocked, .summary = .blocked } }, .want = .{ .waiting = "bash" }, .block = 2, .icon = "nom-program-shell-symbolic" },
        .{ .panes = &.{ .{ .block = api.testId(api.BlockId, 1), .record = &working, .summary = .working }, .{ .block = api.testId(api.BlockId, 2), .record = &working, .summary = .working } }, .want = .{ .working = "Claude Code" }, .block = 1 },
        .{ .panes = &.{ .{ .block = api.testId(api.BlockId, 1), .record = &stale, .summary = .done, .unseen = true }, .{ .block = api.testId(api.BlockId, 2), .record = &fresh, .summary = .done } }, .want = .{ .finished = "Claude Code" }, .block = 2 },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        for (std.enums.values(Subject)) |subject| {
            try testing.expectEqual(@as(?Question, null), ask(subject, case.panes, case.marked, .never, now));
            const always = ask(subject, case.panes, case.marked, .always, now) orelse return error.TestExpectedQuestion;
            const got = ask(subject, case.panes, case.marked, .automatic, now);
            const want = case.want orelse {
                try testing.expectEqual(@as(?Question, null), got);
                try testing.expectEqual(@as(?Reason, null), always.reason);
                try testing.expectEqual(@as(?api.BlockId, null), always.block);
                continue;
            };
            const q = got orelse return error.TestExpectedQuestion;
            try testing.expectEqualDeep(q, always);
            try testing.expectEqual(subject, q.subject);
            try testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(q.reason.?));
            switch (want) {
                .marked => {},
                inline else => |name, tag| try testing.expectEqualStrings(name, @field(q.reason.?, @tagName(tag))),
            }
            try testing.expectEqual(if (case.block) |n| @as(?api.BlockId, api.testId(api.BlockId, n)) else null, q.block);
            if (case.icon.len > 0) try testing.expectEqualStrings(case.icon, q.icon);
        }
    }

    for (std.enums.values(Subject)) |subject| {
        const nothing = ask(subject, &.{}, false, .always, now);
        try testing.expectEqual(subject == .session, nothing != null);
    }

    var buf: [300]u8 = undefined;
    try testing.expectEqualStrings("", line(&buf, null));
    try testing.expectEqualStrings("bash is waiting on a response", line(&buf, .{ .waiting = "bash" }));
    try testing.expectEqualStrings("Claude Code is still working", line(&buf, .{ .working = "Claude Code" }));
    try testing.expectEqualStrings("Claude Code just finished", line(&buf, .{ .finished = "Claude Code" }));
    try testing.expectEqualStrings("A program just finished", line(&buf, .{ .finished = "" }));
    try testing.expectEqualStrings("A program is waiting on a response", line(&buf, .{ .waiting = "" }));
    try testing.expectEqualStrings("make has a response you haven\u{2019}t seen", line(&buf, .{ .unseen = "make" }));
    try testing.expectEqualStrings("There\u{2019}s a response you haven\u{2019}t seen", line(&buf, .{ .unseen = "" }));
    try testing.expectEqualStrings("You marked this as unread to come back to", line(&buf, .marked));
    // A program's name is plain text: a control character is a space.
    try testing.expectEqualStrings("evil app just finished", line(&buf, .{ .finished = "evil\x1b app" }));
    const words = [_][2][]const u8{
        .{ "Did you mean to close this pane?", "Close Pane" },
        .{ "Did you mean to close this tab?", "Close Tab" },
        .{ "Did you mean to close the other tabs?", "Close Tabs" },
        .{ "Did you mean to close the other panes?", "Close Panes" },
        .{ "Did you mean to close this session?", "Close Session" },
    };
    for (std.enums.values(Subject), words) |subject, word| {
        try testing.expectEqualStrings(word[0], title(subject));
        try testing.expectEqualStrings(word[1], button(subject));
    }

    // From the store: a tab's panes in layer order, with Attention's unseen.
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const h = try fx.host("box", .up);
    const s = try fx.session(h, 1, "work", &.{ .{ .n = 1, .process = "vim" }, .{ .n = 2, .process = "make", .state = .@"error", .unseen = true } });
    const v = h.view(s).?;
    var out: std.ArrayList(Pane) = .empty;
    var cover = covered(v, .session, null, null);
    while (cover.next()) |w| try panesOf(&out, fx.arena.allocator(), h, cover, w, &fx.attention);
    try testing.expectEqual(@as(usize, 2), out.items.len);
    try testing.expectEqual(@as(?Question, null), ask(.tab, out.items[0..1], false, .automatic, now));
    const q = ask(.session, out.items, false, .automatic, now).?;
    try testing.expectEqual(@as(?api.BlockId, api.testId(api.BlockId, 2)), q.block);
    try testing.expectEqualStrings("nom-program-build-symbolic", q.icon);
    try testing.expectEqualStrings("There\u{2019}s a response you haven\u{2019}t seen", line(&buf, q.reason));

    // What each subject covers, asked of pane 10, the first of a tab of two
    // panes (10, 11) beside a second tab (20): the panes it takes.
    const two = h.view(try fx.session(h, 2, "two", &.{ .{ .n = 10, .more_blocks = &.{.{ .n = 11 }} }, .{ .n = 20 } })).?;
    const taken = [_][]const u48{ &.{10}, &.{ 10, 11 }, &.{20}, &.{11}, &.{ 10, 11, 20 } };
    for (std.enums.values(Subject), taken) |subject, blocks| {
        var panes: std.ArrayList(Pane) = .empty;
        var asked = covered(two, subject, api.testId(api.WindowId, 10), api.testId(api.BlockId, 10));
        while (asked.next()) |w| try panesOf(&panes, fx.arena.allocator(), h, asked, w, &fx.attention);
        try testing.expectEqual(blocks.len, panes.items.len);
        for (blocks, panes.items) |want, pane| try testing.expectEqual(api.testId(api.BlockId, want), pane.block);
    }

    const sound = comptime [_]api.ListedBlock{
        .{ .block_id = api.testId(api.BlockId, 50), .creator_name = api.audio_creator, .flavor = audio.Flavor.microphone.name() },
        .{ .block_id = api.testId(api.BlockId, 51), .creator_name = api.audio_creator, .flavor = audio.Flavor.speaker.name() },
    };
    const terminal_too = sound ++ [_]api.ListedBlock{.{ .block_id = api.testId(api.BlockId, 40), .creator_name = api.terminal_creator }};
    const forward_too = sound ++ [_]api.ListedBlock{.{ .block_id = api.testId(api.BlockId, 41), .creator_name = api.tunnel_creator }};
    const unknown_too = sound ++ [_]api.ListedBlock{.{ .block_id = api.testId(api.BlockId, 42), .creator_name = api.audio_creator, .flavor = "com.superlogical.audio.unknown" }};
    const other_too = sound ++ [_]api.ListedBlock{.{ .block_id = api.testId(api.BlockId, 43), .creator_name = "other" }};
    const placed = [_]api.ListedBlock{.{ .block_id = api.testId(api.BlockId, 30), .placement = "placed" }};
    const sole = h.view(try fx.session(h, 3, "sole", &.{.{ .n = 10 }})).?;
    const split = h.view(try fx.session(h, 4, "split", &.{.{ .n = 10, .more_blocks = &.{.{ .n = 11 }} }})).?;
    const empty = h.view(try fx.session(h, 5, "empty", &.{})).?;
    var layers = [_]api.Layer{ split.windowList()[0].layerList()[0], .{ .kind = "floating", .blocks = &.{.{ .block_id = api.testId(api.BlockId, 11) }} } };
    layers[0].blocks = split.windowList()[0].layerList()[0].blockList()[0..1];
    const floated: api.View = .{ .revision = 1, .windows = &.{.{ .window_id = api.testId(api.WindowId, 10), .layers = &layers }} };
    const Ending = struct { []const u8, *const api.View, []const api.ListedBlock, []const Subject };
    for ([_]Ending{
        .{ "one tab of one pane", sole, &placed, &.{ .pane, .tab, .session } },
        .{ "two tabs", two, &.{}, &.{.session} },
        .{ "a split", split, &.{}, &.{ .tab, .session } },
        .{ "a float", &floated, &.{}, &.{ .tab, .session } },
        .{ "only the microphone and speaker", sole, &sound, &.{ .pane, .tab, .session } },
        .{ "a detached terminal", sole, &terminal_too, &.{.session} },
        .{ "a port forward", sole, &forward_too, &.{.session} },
        .{ "an audio block of an unknown flavor", sole, &unknown_too, &.{.session} },
        .{ "a block of another creator", sole, &other_too, &.{.session} },
        .{ "no tab left", empty, &.{}, &.{.session} },
    }) |case| for (std.enums.values(Subject)) |subject| {
        errdefer std.debug.print("{s}: {t}\n", .{ case[0], subject });
        const asked = covered(case[1], subject, api.testId(api.WindowId, 10), api.testId(api.BlockId, 10));
        try testing.expectEqual(std.mem.indexOfScalar(Subject, case[3], subject) != null, ends(case[1], case[2], asked));
    };

    var live = store.Store.init(testing.allocator, .{ .func = @import("../rex/test_data.zig").noWake });
    defer live.deinit();
    const box = try live.addHost("box", "", &test_store.nowhere, .{});
    const a = fx.arena.allocator();
    const on = api.testId(api.SessionId, 1);
    var clock: test_store.FakeNs = .{ .ns = std.time.ns_per_hour };
    live.clock = .{ .ctx = &clock, .func = test_store.FakeNs.read };
    const Exit = struct { of: []const u8, reason: []const u8 = "exit", typed: ?u48 = 1, ago_ms: u64 = 0, windows: []const u8 = "", listed: []const api.ListedBlock = &.{}, shown: bool = true, down: bool = false, view_first: bool = false, beside: bool = false, kept: bool = false, early: bool = false, dropped: bool = false, fails: bool = false, ends: bool = false };
    for ([_]Exit{
        .{ .of = "typed just before", .ends = true },
        .{ .of = "typed 2 s before", .ago_ms = 2000, .ends = true },
        .{ .of = "typed a little over 2 s before", .ago_ms = 2001 },
        .{ .of = "typed in another pane", .typed = 4 },
        .{ .of = "nobody typed", .typed = null },
        .{ .of = "another client closes it", .reason = "request" },
        .{ .of = "the session or its server ends", .reason = "session" },
        .{ .of = "rex keeps the pane", .kept = true },
        .{ .of = "another tab is left", .windows = "{\"window_id\":\"window:00000000-0000-7000-8000-000000000009\",\"layers\":[]}" },
        .{ .of = "a detached terminal is left", .listed = &terminal_too, .view_first = true },
        .{ .of = "a port forward is left", .listed = &forward_too },
        .{ .of = "an audio block of an unknown flavor is left", .listed = &unknown_too },
        .{ .of = "a block of another creator is left", .listed = &other_too },
        .{ .of = "only the microphone and speaker are left", .listed = &sound, .ends = true },
        .{ .of = "a placed block is still listed", .listed = &placed, .ends = true },
        .{ .of = "the session isn't shown", .shown = false },
        .{ .of = "the link drops first", .down = true },
        .{ .of = "the pane beside it, typed in, exits first", .typed = 4, .beside = true },
        .{ .of = "the view comes before block_closed", .early = true, .view_first = true, .ends = true },
        .{ .of = "the view's first fetch fails", .fails = true, .ends = true },
        .{ .of = "the view is read again without its change event", .dropped = true, .ends = true },
    }, 1..) |case, gen| {
        errdefer std.debug.print("{s}\n", .{case.of});
        const boot = "{{\"server_status\":{{\"instance_id\":\"i\"}},\"attach_all\":{{\"sessions\":[{{\"session_id\":\"{f}\",\"label\":\"work\"}}]}},\"attached_sessions\":[{{\"session\":{{\"session_id\":\"{f}\",\"label\":\"work\"}},\"view\":{{\"revision\":{d},\"session_id\":\"{f}\",\"windows\":[{s}]}}}}]}}";
        const tab = try std.fmt.allocPrint(a, "{{\"window_id\":\"{f}\",\"layers\":[{{\"kind\":\"tiled\",\"blocks\":[{{\"block_id\":\"{f}\"}},{{\"block_id\":\"{f}\"}}]}}]}}", .{ api.testId(api.WindowId, 1), api.testId(api.BlockId, 1), api.testId(api.BlockId, 4) });
        test_store.upWith(&live, box, .{ .gen = 2 * gen, .body = try std.fmt.allocPrint(a, boot, .{ on, on, 3 * gen, on, tab }) });
        box.typed = null;
        if (case.typed) |b| live.typedIn(box, api.testId(api.BlockId, b));
        clock.ns += case.ago_ms * std.time.ns_per_ms;
        const event = "{{\"type\":\"event\",\"seq\":9,\"payload\":{{\"type\":\"session_event\",\"payload\":{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"{s}\",\"payload\":{s}}}}}}}}}";
        const closed = "{{\"block_id\":\"{f}\",\"reason\":\"{s}\"}}";
        const response = "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":10,\"payload\":{s}}}";
        const view = try std.fmt.allocPrint(a, "{{\"revision\":{d},\"session_id\":\"{f}\",\"windows\":[{s}]}}", .{ 3 * gen + 1, on, case.windows });
        const changed = try std.fmt.allocPrint(a, event, .{ on, "session_view_changed", try std.fmt.allocPrint(a, "{{\"revision\":{d}}}", .{3 * gen + 1}) });
        if (case.dropped) live.fetchView(box, on) else try live.message(box, changed, 1);
        if (case.early) try live.message(box, try std.fmt.allocPrint(a, response, .{ box.asking(.view, on).?.key_ptr.*, view }), 1);
        if (case.beside) try live.message(box, try std.fmt.allocPrint(a, event, .{ on, "block_closed", try std.fmt.allocPrint(a, closed, .{ api.testId(api.BlockId, 4), "exit" }) }), 1);
        if (!case.kept) try live.message(box, try std.fmt.allocPrint(a, event, .{ on, "block_closed", try std.fmt.allocPrint(a, closed, .{ api.testId(api.BlockId, 1), case.reason }) }), 1);
        clock.ns += std.time.ns_per_min;
        const shown = if (case.shown) on else null;
        try testing.expectEqual(@as(?api.SessionId, null), takeExited(box, shown));
        if (case.down) {
            live.apply(box, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
            test_store.upWith(&live, box, .{ .gen = 2 * gen + 1, .body = try std.fmt.allocPrint(a, boot, .{ on, on, 3 * gen + 1, on, "" }) });
        }
        const listed = try std.json.Stringify.valueAlloc(a, case.listed, .{ .emit_null_optional_fields = false });
        for ([_]bool{ case.view_first, !case.view_first }, 0..) |of_view, answered| {
            if (answered == 1 and !case.down) try testing.expectEqual(@as(?api.SessionId, null), takeExited(box, shown));
            if (of_view) {
                if (case.fails) {
                    try live.message(box, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":10,\"error\":{{\"code\":\"internal\",\"message\":\"m\",\"status\":500}}}}", .{box.asking(.view, on).?.key_ptr.*}), 1);
                    try testing.expectEqual(@as(?api.SessionId, null), takeExited(box, shown));
                    live.fetchView(box, on);
                }
                if (box.asking(.view, on)) |asked| try live.message(box, try std.fmt.allocPrint(a, response, .{ asked.key_ptr.*, view }), 1);
            } else while (box.asking(.list_blocks, on)) |asked| try live.message(box, try std.fmt.allocPrint(a, response, .{ asked.key_ptr.*, try std.fmt.allocPrint(a, "{{\"blocks\":{s}}}", .{listed}) }), 1);
        }
        try testing.expectEqual(if (case.ends) @as(?api.SessionId, on) else null, takeExited(box, shown));
        try testing.expectEqual(@as(?api.SessionId, null), takeExited(box, on));
        if (case.ends) {
            errdefer std.debug.print("then a second session empties, with no key\n", .{});
            const next = api.testId(api.SessionId, 2);
            try live.message(box, try std.fmt.allocPrint(a, "{{\"type\":\"event\",\"seq\":11,\"payload\":{{\"type\":\"session_created\",\"payload\":{{\"session\":{{\"session_id\":\"{f}\",\"label\":\"next\"}}}}}}}}", .{next}), 1);
            live.typedIn(box, api.testId(api.BlockId, 1));
            try live.message(box, try std.fmt.allocPrint(a, event, .{ next, "block_closed", try std.fmt.allocPrint(a, closed, .{ api.testId(api.BlockId, 7), "exit" }) }), 1);
            try live.message(box, try std.fmt.allocPrint(a, response, .{ box.asking(.view, next).?.key_ptr.*, try std.fmt.allocPrint(a, "{{\"revision\":1,\"session_id\":\"{f}\",\"windows\":[]}}", .{next}) }), 1);
            while (box.asking(.list_blocks, next)) |asked| try live.message(box, try std.fmt.allocPrint(a, response, .{ asked.key_ptr.*, "{\"blocks\":[]}" }), 1);
            try testing.expectEqual(@as(?api.SessionId, null), takeExited(box, next));
        }
        live.apply(box, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    }

    const far = try fx.host("far", .up);
    const resting = try fx.host("resting", .paused);
    const a2 = fx.arena.allocator();
    var closed_on: std.ArrayList(Closed) = .empty;
    try closed_on.appendSlice(a2, &.{ .{ .host = far.handle, .at_ns = 0 }, .{ .host = h.handle, .at_ns = 1 }, .{ .host = far.handle, .at_ns = 2 }, .{ .host = h.handle, .at_ns = 3 }, .{ .host = resting.handle, .at_ns = 4 }, .{ .host = fx.store.newHandle(), .at_ns = 5 } });
    try testing.expectEqual(@as(?*store.Host, h), takeUndoHost(&closed_on, 9, &fx.store));
    far.conn = .connecting;
    try testing.expectEqual(@as(?*store.Host, h), takeUndoHost(&closed_on, 9, &fx.store));
    try testing.expectEqual(@as(?*store.Host, null), takeUndoHost(&closed_on, 9, &fx.store));
    try testing.expectEqualSlices(Closed, &.{ .{ .host = far.handle, .at_ns = 0 }, .{ .host = far.handle, .at_ns = 2 } }, closed_on.items);
    far.conn = .up;
    for (0..2) |_| try testing.expectEqual(@as(?*store.Host, far), takeUndoHost(&closed_on, 9, &fx.store));
    try testing.expectEqual(@as(?*store.Host, null), takeUndoHost(&closed_on, 9, &fx.store));
    const kept = [_]Closed{ .{ .host = h.handle, .at_ns = 6 }, .{ .host = far.handle, .at_ns = 8 }, .{ .host = h.handle, .at_ns = 10 } };
    try closed_on.appendSlice(a2, &kept);
    try testing.expectEqual(@as(?*store.Host, far), takeUndoHost(&closed_on, 9, &fx.store));
    try testing.expectEqual(@as(?*store.Host, null), takeUndoHost(&closed_on, 9, &fx.store));
    undoSpent(&closed_on, far.handle, 10);
    try testing.expectEqualSlices(Closed, &.{ kept[0], kept[2] }, closed_on.items);
    undoSpent(&closed_on, h.handle, 9);
    try testing.expectEqualSlices(Closed, kept[2..], closed_on.items);
}
