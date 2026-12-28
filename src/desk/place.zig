//! The place: which host, session and tab the desk shows, the calls a change of place needs, the tabs owed a balance, the tab watched for others' changes, and the panes gone from each tab, which tell one back from Undo Close from a new one.
const std = @import("std");
const api = @import("../rex/api.zig");
const prefs = @import("prefs.zig");
const store = @import("store.zig");
const HostKey = store.HostKey;

/// A call the place asks for; the window sends it.
pub const Ask = union(enum) {
    none,
    focus_window: struct { session: api.SessionId, window: api.WindowId },
};

/// The place prefs.json keeps.
pub const Kept = struct {
    host: ?HostKey,
    session: ?api.SessionId,
};

/// A tab owed a balance: an act of this client's opened or closed a pane in
/// it, and rex answered at revision; no tab when it only moved a divider.
pub const Owed = struct { session: api.SessionId, window: ?api.WindowId, revision: u64 };

const Recent = struct { host: HostKey, session: api.SessionId };

pub const Place = struct {
    alloc: std.mem.Allocator,
    host: ?HostKey = null,
    session: ?api.SessionId = null,
    tabs: std.AutoHashMapUnmanaged(api.SessionId, api.WindowId) = .empty,
    saved_host: ?HostKey = null,
    saved_session: ?api.SessionId = null,
    /// The person's last pick, which a show by an agent or by default
    /// leaves alone.
    picked_host: ?HostKey = null,
    picked_session: ?api.SessionId = null,
    owed: std.ArrayList(Owed) = .empty,
    watched: ?api.WindowId = null,
    panes_gone: std.AutoHashMapUnmanaged(api.BlockId, api.WindowId) = .empty,
    recent: std.AutoArrayHashMapUnmanaged(Recent, void) = .empty,
    /// Moves when what `kept` answers changes; a load moves nothing.
    gen: u32 = 0,

    pub fn deinit(self: *Place) void {
        self.recent.deinit(self.alloc);
        self.owed.deinit(self.alloc);
        self.panes_gone.deinit(self.alloc);
        self.tabs.deinit(self.alloc);
    }

    /// The place is on the session of the host: never on a host whose key
    /// isn't known.
    pub fn isShown(self: *const Place, host: ?HostKey, session: api.SessionId) bool {
        const s = self.session orelse return false;
        return self.shownHost(host) and s.eql(session);
    }

    pub fn shownHost(self: *const Place, host: ?HostKey) bool {
        return host != null and self.host == host.?;
    }

    pub fn pageHost(self: *const Place, s: *const store.Store) ?*store.Host {
        for ([_]?HostKey{ self.host, self.saved_host }) |held| if (held) |key| if (s.hostByKey(key)) |h| return h;
        return s.ownHost();
    }

    pub fn tab(self: *const Place, view: *const api.View) ?api.WindowId {
        const s = view.session_id orelse return null;
        if (self.tabs.get(s)) |w| if (view.window(w) != null) return w;
        if (view.active_window_id) |w| if (view.window(w) != null) return w;
        const first = if (view.windowList().len > 0) view.windowList()[0].window_id else null;
        return first;
    }

    pub fn tabless(self: *const Place, view: ?*const api.View) bool {
        const v = view orelse return false;
        return self.tab(v) == null;
    }

    pub fn keepTab(self: *Place, view: *const api.View) void {
        const s = view.session_id orelse return;
        if (self.tabs.get(s)) |w| if (view.window(w) != null) return;
        const w = self.tab(view) orelse return self.tabGone(s);
        self.tabs.put(self.alloc, s, w) catch {};
    }

    pub fn show(self: *Place, host: HostKey, session: api.SessionId, picked: bool) !Ask {
        const before = self.kept();
        defer self.bumpFrom(before);
        self.host = host;
        self.session = session;
        try self.shows(host, session);
        if (picked) self.picks(host, session);
        if (self.tabs.get(session)) |w| return .{ .focus_window = .{ .session = session, .window = w } };
        return .none;
    }

    fn shows(self: *Place, host: HostKey, session: api.SessionId) !void {
        const shown: Recent = .{ .host = host, .session = session };
        _ = self.recent.orderedRemove(shown);
        try self.recent.put(self.alloc, shown, {});
    }

    fn picks(self: *Place, host: HostKey, session: api.SessionId) void {
        self.saved_host = null;
        self.saved_session = null;
        self.picked_host = host;
        self.picked_session = session;
    }

    pub fn lastShown(self: *const Place, host: HostKey, sessions: []const api.SessionId) ?api.SessionId {
        var it = std.mem.reverseIterator(self.recent.keys());
        while (it.next()) |r| if (r.host == host) for (sessions) |held| if (held.eql(r.session)) return held;
        return if (sessions.len > 0) sessions[0] else null;
    }

    /// Switch Host to a host with no session: its place has none to show,
    /// and no other host takes the place for it.
    pub fn showHost(self: *Place, host: HostKey) void {
        const before = self.kept();
        defer self.bumpFrom(before);
        self.host = host;
        self.session = null;
    }

    pub fn showTab(self: *Place, session: api.SessionId, window: api.WindowId, picked: bool) !Ask {
        const before = self.kept();
        defer self.bumpFrom(before);
        try self.tabs.put(self.alloc, session, window);
        if (picked) if (self.host) |h| if (self.isShown(h, session)) self.picks(h, session);
        return .{ .focus_window = .{ .session = session, .window = window } };
    }

    /// What prefs.json keeps: the saved place until a pick, then the
    /// person's last pick, else what is shown.
    pub fn kept(self: *const Place) Kept {
        if (self.saved_host != null) return .{ .host = self.saved_host, .session = self.saved_session };
        if (self.picked_host != null) return .{ .host = self.picked_host, .session = self.picked_session };
        return .{ .host = self.host, .session = self.session };
    }

    pub fn toPrefs(self: *const Place, s: *const store.Store, buf: []u8, p: *prefs.Prefs) void {
        const k = self.kept();
        p.host_key = s.keptText(k.host orelse return) orelse return;
        p.session = if (k.session) |id| std.fmt.bufPrint(buf, "{f}", .{id}) catch null else null;
    }

    pub fn tabGone(self: *Place, session: api.SessionId) void {
        _ = self.tabs.remove(session);
    }

    pub fn sessionGone(self: *Place, session: api.SessionId, next: ?api.SessionId) void {
        const before = self.kept();
        defer self.bumpFrom(before);
        _ = self.tabs.remove(session);
        self.oweNone(session);
        if (self.session) |s| if (s.eql(session)) {
            self.session = next;
            if (next) |n| if (self.host) |h| self.shows(h, n) catch {};
        };
        if (self.picked_session) |s| if (s.eql(session)) {
            self.picked_session = next;
        };
    }

    pub fn pick(self: *const Place, host: HostKey, sessions: []const api.SessionId) ?api.SessionId {
        if (self.saved_host == host) if (self.saved_session) |s| for (sessions) |held| if (held.eql(s)) return s;
        if (self.shownHost(host)) if (self.session) |s| for (sessions) |held| if (held.eql(s)) return s;
        return if (sessions.len > 0) sessions[0] else null;
    }

    /// The session to attach on a host as it is added: the saved one, else
    /// the one shown there.
    pub fn wanted(self: *const Place, host: HostKey) ?api.SessionId {
        if (self.saved_host) |h| return if (h == host) self.saved_session else null;
        return if (self.shownHost(host)) self.session else null;
    }

    pub fn takes(self: *const Place, host: HostKey) bool {
        if (self.saved_host) |h| return h == host;
        return self.host == null;
    }

    /// A listed id rex no longer names: the saved place on it goes too.
    pub fn drop(self: *Place, host: HostKey) void {
        const before = self.kept();
        defer self.bumpFrom(before);
        self.forget(host);
        if (self.saved_host != host) return;
        self.saved_host = null;
        self.saved_session = null;
    }

    /// A host removed: a pick on it goes, and the place leaves it if shown.
    pub fn forget(self: *Place, host: HostKey) void {
        const before = self.kept();
        defer self.bumpFrom(before);
        if (self.picked_host == host) {
            self.picked_host = null;
            self.picked_session = null;
        }
        var i = self.recent.count();
        while (i > 0) {
            i -= 1;
            if (self.recent.keys()[i].host == host) self.recent.orderedRemoveAt(i);
        }
        if (self.shownHost(host)) self.leave();
    }

    pub fn owe(self: *Place, session: api.SessionId, window: ?api.WindowId, revision: u64) void {
        for (self.owed.items) |*o| if (o.session.eql(session) and std.meta.eql(o.window, window)) {
            o.revision = @max(o.revision, revision);
            return;
        };
        self.owed.append(self.alloc, .{ .session = session, .window = window, .revision = revision }) catch {};
    }

    pub fn oweNone(self: *Place, session: api.SessionId) void {
        var i: usize = 0;
        while (i < self.owed.items.len) if (self.owed.items[i].session.eql(session)) {
            _ = self.owed.swapRemove(i);
        } else {
            i += 1;
        };
    }

    pub fn owes(self: *const Place, window: api.WindowId) bool {
        for (self.owed.items) |o| if (std.meta.eql(o.window, window)) return true;
        return false;
    }

    pub fn behind(self: *const Place, session: api.SessionId, revision: u64) bool {
        for (self.owed.items) |o| if (o.session.eql(session) and o.revision > revision) return true;
        return false;
    }

    pub fn watches(self: *Place, window: ?api.WindowId) bool {
        defer self.watched = window;
        return window != null and std.meta.eql(self.watched, window);
    }

    pub fn newPanes(self: *Place, a: std.mem.Allocator, win: *const api.Window, was: *const api.Window) !?[]const api.BlockId {
        const window = win.window_id orelse return null;
        var new: std.ArrayList(api.BlockId) = .empty;
        var changed = false;
        for (was.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (win.block(id) == null) {
            changed = true;
            try self.panes_gone.put(self.alloc, id, window);
        };
        for (win.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (was.block(id) == null) {
            changed = true;
            if (!std.meta.eql(self.panes_gone.get(id), window)) try new.append(a, id);
        };
        return if (changed) new.items else null;
    }

    pub fn leave(self: *Place) void {
        const before = self.kept();
        defer self.bumpFrom(before);
        self.host = null;
        self.session = null;
    }

    fn bumpFrom(self: *Place, before: Kept) void {
        if (!std.meta.eql(self.kept(), before)) self.gen +%= 1;
    }
};

const testing = std.testing;
const layout = @import("layout.zig");
const fixture = @import("fixture.zig");

test "first show takes rex's active window; a re-show asserts the remembered tab; a tab is watched from its second sight on; a pane that comes to a tab is new, from another tab too, unless it is back from Undo Close" {
    const ha: HostKey = @fromBackingInt(@intCast(0));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var p: Place = .{ .alloc = testing.allocator };
    defer p.deinit();
    const s = api.testId(api.SessionId, 1);
    var v = try fixture.testView(arena.allocator(), 2, &.{ 2, 3 });
    try testing.expectEqual(Ask.none, try p.show(ha, s, true));
    p.keepTab(&v);
    v.active_window_id = api.testId(api.WindowId, 3);
    p.keepTab(&v);
    try testing.expect(p.tab(&v).?.eql(api.testId(api.WindowId, 2)));
    _ = try p.showTab(s, api.testId(api.WindowId, 3), false);
    v.active_window_id = api.testId(api.WindowId, 2);
    try testing.expect(p.tab(&v).?.eql(api.testId(api.WindowId, 3)));
    const ask = try p.show(ha, s, true);
    try testing.expect(ask.focus_window.window.eql(api.testId(api.WindowId, 3)));
    v = try fixture.testView(arena.allocator(), 2, &.{2});
    try testing.expect(p.tab(&v).?.eql(api.testId(api.WindowId, 2)));
    try testing.expect(!p.tabless(&v));
    v = try fixture.testView(arena.allocator(), null, &.{});
    try testing.expect(p.tab(&v) == null);
    try testing.expect(p.tabless(&v) and !p.tabless(null));
    p.keepTab(&v);
    try testing.expectEqual(Ask.none, try p.show(ha, s, true));
    v = try fixture.testView(arena.allocator(), 9, &.{9});
    p.keepTab(&v);
    try testing.expect((try p.show(ha, s, true)).focus_window.window.eql(api.testId(api.WindowId, 9)));

    // Autobalance: a tab owed at revision 5 waits for a view at 5 or later.
    const w9 = api.testId(api.WindowId, 9);
    p.owe(s, w9, 5);
    p.owe(s, w9, 3);
    try testing.expect(p.behind(s, 4));
    try testing.expect(!p.behind(s, 5));
    try testing.expect(p.owes(w9));
    p.owe(s, null, 6);
    try testing.expect(p.behind(s, 5));
    p.oweNone(s);
    try testing.expect(!p.owes(w9));
    // A tab owed in a session that goes is owed no more.
    p.owe(api.testId(api.SessionId, 2), w9, 1);
    p.sessionGone(api.testId(api.SessionId, 2), null);
    try testing.expectEqual(@as(usize, 0), p.owed.items.len);

    const win: api.Window = .{ .window_id = w9 };
    const four = try layout.windowOf(arena.allocator(), "", "", 0.5);
    const last = four.layerList()[1].blockList()[0].block_id.?;
    var three = four.*;
    three.layers = four.layerList()[0..1];
    var other_tab = four.*;
    other_tab.window_id = w9;
    const a = arena.allocator();
    for ([_]?api.WindowId{ w9, w9, null, w9, w9, four.window_id }, [_]bool{ false, true, false, false, true, false }) |tab, watched| try testing.expectEqual(watched, p.watches(tab));
    try testing.expectEqual(null, try p.newPanes(a, four, four));
    try testing.expectEqualSlices(api.BlockId, &.{last}, (try p.newPanes(a, four, &three)).?);
    try testing.expectEqual(@as(usize, 0), (try p.newPanes(a, &win, &other_tab)).?.len);
    try testing.expectEqualSlices(api.BlockId, &.{last}, (try p.newPanes(a, four, &three)).?);
    try testing.expectEqual(@as(usize, 0), (try p.newPanes(a, &three, four)).?.len);
    try testing.expectEqual(@as(usize, 0), (try p.newPanes(a, four, &three)).?.len);
}

test "a destroyed shown session shows the one last shown on its host, else the first one left; the saved place wins until a pick, a tab the person picks in a session an agent showed among them, and is what a host added attaches; prefs keep the last pick until its host is removed, and only a change to what they keep moves the generation" {
    const ha: HostKey = @fromBackingInt(@intCast(0));
    const hb: HostKey = @fromBackingInt(@intCast(1));
    const hc: HostKey = @fromBackingInt(@intCast(2));
    const hd: HostKey = @fromBackingInt(@intCast(3));
    const he: HostKey = @fromBackingInt(@intCast(4));
    const hf: HostKey = @fromBackingInt(@intCast(5));
    const never: HostKey = @fromBackingInt(@intCast(6));
    var p: Place = .{ .alloc = testing.allocator };
    defer p.deinit();
    const s1 = api.testId(api.SessionId, 1);
    const s2 = api.testId(api.SessionId, 2);
    _ = try p.show(ha, s1, true);
    p.sessionGone(s1, s2);
    try testing.expect(p.session.?.eql(s2));
    p.saved_host = hb;
    p.saved_session = s2;
    try testing.expect(p.takes(hb));
    try testing.expect(!p.takes(ha));
    try testing.expect(p.wanted(hb).?.eql(s2) and p.wanted(ha) == null);
    p.leave();
    try testing.expect(p.takes(hb) and !p.takes(ha));
    try testing.expect(p.pick(hb, &.{ s1, s2 }).?.eql(s2));
    try testing.expect(p.pick(hc, &.{ s1, s2 }).?.eql(s1));
    _ = try p.show(ha, s1, true);
    try testing.expect(p.saved_host == null);
    try testing.expect(p.wanted(ha).?.eql(s1) and p.wanted(hb) == null);
    // A show by an agent changes what is shown, not what prefs.json keeps.
    const picked = p.gen;
    _ = try p.show(hb, s2, false);
    try testing.expect(p.gen == picked);
    try testing.expect(p.isShown(hb, s2) and p.kept().host == ha and p.kept().session.?.eql(s1));
    _ = try p.showTab(s2, api.testId(api.WindowId, 7), true);
    try testing.expect(p.gen != picked);
    try testing.expect(p.kept().host == hb);
    try testing.expect(p.kept().session.?.eql(s2));
    // A picked session destroyed leaves the first one left; its host
    // removed, shown or not, what is shown.
    p.sessionGone(s2, s1);
    try testing.expect(p.kept().session.?.eql(s1));
    _ = try p.show(ha, s2, false);
    // A host removed that holds no pick leaves what prefs.json keeps.
    const unpicked = p.gen;
    p.forget(ha);
    try testing.expect(p.gen == unpicked);
    try testing.expect(p.kept().host == hb and p.host == null);
    _ = try p.show(hc, s2, false);
    p.forget(hb);
    try testing.expect(p.kept().host == hc and p.isShown(hc, s2));
    // A listed id rex no longer names takes the saved place on it too.
    p.saved_host = hb;
    p.saved_session = s1;
    p.drop(ha);
    try testing.expect(p.kept().host == hb);
    p.drop(hb);
    try testing.expect(p.saved_host == null and p.kept().host == hc);
    // prefs.json keeps the place by its host's key and the session's id; a
    // run key's is never written.
    var s: store.Store = .{ .alloc = testing.allocator, .wake = .{ .func = @import("../rex/test_data.zig").noWake } };
    defer s.deinit();
    var buf: [64]u8 = undefined;
    var id: [64]u8 = undefined;
    var to: prefs.Prefs = .{};
    p.saved_host = (try s.keyOf("host:a")).?;
    p.saved_session = s1;
    p.toPrefs(&s, &buf, &to);
    try testing.expectEqualStrings("host:a", to.host_key.?);
    try testing.expectEqualStrings(try std.fmt.bufPrint(&id, "{f}", .{s1}), to.session.?);
    to = .{};
    p.saved_host = try s.runKey(null);
    p.toPrefs(&s, &buf, &to);
    try testing.expect(to.host_key == null and to.session == null);

    _ = try p.show(hd, s1, true);
    _ = try p.show(hd, s2, false);
    _ = try p.show(hc, s1, false);
    try testing.expect(p.lastShown(hd, &.{ s1, s2 }).?.eql(s2));
    try testing.expect(p.lastShown(hc, &.{ s2, s1 }).?.eql(s1));
    const s3 = api.testId(api.SessionId, 3);
    _ = try p.show(hd, s3, false);
    _ = try p.show(hd, s1, false);
    _ = try p.show(hd, s3, false);
    try testing.expectEqual(@as(?api.SessionId, s1), p.lastShown(hd, &.{ s2, s1 }));
    try testing.expectEqual(@as(?api.SessionId, s2), p.lastShown(hd, &.{s2}));
    try testing.expectEqual(@as(?api.SessionId, s2), p.lastShown(hc, &.{ s2, s3 }));
    p.sessionGone(s3, s2);
    try testing.expectEqual(@as(?api.SessionId, s2), p.lastShown(hd, &.{ s1, s2 }));
    _ = try p.show(hd, s2, false);
    try testing.expectEqual(@as(?api.SessionId, s1), p.lastShown(hd, &.{s1}));
    try testing.expectEqual(@as(?api.SessionId, s2), p.lastShown(never, &.{ s2, s1 }));
    try testing.expect(p.lastShown(hd, &.{}) == null);
    p.forget(hd);
    try testing.expect(p.lastShown(hd, &.{ s1, s2 }).?.eql(s1));
    p.showHost(he);
    try testing.expect(p.shownHost(he) and p.session == null and !p.takes(hf) and p.takes(hc) == false);
    _ = try p.show(hc, s1, false);
    p.sessionGone(s1, null);
    try testing.expect(!p.takes(hf));
    p.leave();
    try testing.expect(p.takes(hf));
}
