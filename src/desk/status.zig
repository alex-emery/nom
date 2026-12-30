//! Program status across hosts: each tab's summary and status, what the person has seen, marked or muted, the badge, Activity's panes with the record each speaks by, a record's text and age, and a row's status in brief.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const config = @import("config.zig");
const prefs = @import("prefs.zig");
const title = @import("title.zig");
const layout = @import("layout.zig");
const fixture = @import("fixture.zig");

/// A block's program status: its most severe record's; with none, its OSC
/// 9;4 progress, which a terminal stops mapping once a program reports OSC 7501.
pub fn summary(facts: ?*const store.Facts) store.Facts.State {
    const f = facts orelse return .idle;
    if (record(f)) |r| return r.state;
    const p = f.osc94 orelse return .idle;
    return switch (p.state) {
        .set, .indeterminate, .pause => .working,
        .@"error" => .@"error",
    };
}

/// Done, error and blocked ask for the person.
fn attends(s: store.Facts.State) bool {
    return severity(s) >= severity(.done);
}

fn above(s: store.Facts.State, other: store.Facts.State) bool {
    return severity(s) > severity(other);
}

/// The block's most severe record, the first (root first) on a tie.
pub fn record(f: *const store.Facts) ?*const store.Facts.Status {
    var best: ?*const store.Facts.Status = null;
    for (f.status.items) |*s| if (best == null or above(s.state, best.?.state)) {
        best = s;
    };
    return best;
}

pub fn progress(f: *const store.Facts) ?u7 {
    return if (record(f)) |r| r.progress else if (f.osc94) |p| p.progress else null;
}

pub fn spoken(f: *const store.Facts, now_ms: i64) ?*const store.Facts.Status {
    var best = record(f) orelse return null;
    for (f.status.items) |*s| if (s.state == best.state and speaksOver(s, best, now_ms)) {
        best = s;
    };
    return best;
}

pub fn words(r: *const store.Facts.Status) []const u8 {
    return if (r.msg.len == 0 and r.id.len > 0) r.title else r.msg;
}

fn speaksOver(s: *const store.Facts.Status, best: *const store.Facts.Status, now_ms: i64) bool {
    if (s.id.len == 0) return false;
    if (best.id.len == 0) return true;
    const reported = settledTime(s.updated_ms, now_ms);
    const held = settledTime(best.updated_ms, now_ms);
    if (reported != held) return reported > held;
    return std.mem.lessThan(u8, s.id, best.id);
}

fn settledTime(updated_ms: i64, now_ms: i64) i64 {
    return @min(updated_ms, now_ms - std.time.ms_per_min);
}

/// The per-state switches config.toml sets for a summary; idle has none.
pub fn switches(n: *const config.NotificationOptions, s: store.Facts.State) config.Switches {
    return switch (s) {
        .idle => .{},
        .working => n.working,
        .done => n.done,
        .@"error" => n.@"error",
        .blocked => n.blocked,
    };
}

/// What a tab reports: its summary, the first pane in layer order holding
/// it, that pane's record, and the progress it carries.
pub const TabStatus = struct {
    summary: store.Facts.State = .idle,
    block: ?api.BlockId = null,
    record: ?*const store.Facts.Status = null,
    progress: ?u7 = null,

    /// Whether a tab row draws the status (the working mark, a blocked or
    /// failed dot): Show Activity in Tabs and the state's "tabs" switch.
    pub fn shows(self: TabStatus, n: *const config.NotificationOptions) bool {
        return n.tabs and switches(n, self.summary).has(.tabs);
    }
};

pub fn tabStatus(h: *const store.Host, w: *const api.Window) TabStatus {
    var out: TabStatus = .{};
    for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| {
        const f = h.factsOf(id) orelse continue;
        const v = summary(f);
        if (out.block != null and !above(v, out.summary)) continue;
        out.summary = v;
        out.block = id;
        out.record = record(f);
        out.progress = progress(f);
    };
    if (out.summary == .idle) out.block = null;
    return out;
}

pub const Key = struct { host: store.HostKey, block: api.BlockId };
pub const TabKey = struct { host: store.HostKey, window: api.WindowId };
pub const Front = struct { host: *const store.Host, window: *const api.Window };

pub const Item = struct {
    host: *store.Host,
    session: api.SessionId,
    window: api.WindowId,
    block: api.BlockId,
    summary: store.Facts.State,
    marked: bool,
    record: ?*const store.Facts.Status = null,
    only_unread: bool = false,

    pub fn message(self: *const Item) []const u8 {
        const r = self.record orelse return "";
        return switch (self.summary) {
            .blocked, .@"error", .working => words(r),
            .done, .idle => "",
        };
    }
};

/// Activity's grouping: by priority, or by host and session.
pub const By = enum { priority, session };

/// The one owner of what the person has or hasn't seen, marked unread or
/// muted: each mark by host key and rex id, as prefs.json keeps it. A host's
/// marks wait out its reconnects and restarts, shown nowhere while it is
/// down; once it is up with every view held, those of the blocks and tabs it
/// no longer has go. A host whose key isn't known has none.
pub const Attention = struct {
    unseen: std.AutoHashMapUnmanaged(Key, void) = .empty,
    unread: std.AutoHashMapUnmanaged(TabKey, void) = .empty,
    muted: std.AutoHashMapUnmanaged(TabKey, void) = .empty,
    /// Blocks that fell into idle and haven't been seen since: Activity
    /// lists their tabs while Include Idle Processes is off. Not kept.
    idle_fresh: std.AutoHashMapUnmanaged(Key, void) = .empty,
    looked: ?TabKey = null,
    /// Hosts up and synced whose marks have been matched to their views
    /// since they came up, by handle.
    settled: std.AutoHashMapUnmanaged(store.HostHandle, void) = .empty,
    /// Moves when a kept mark is added or goes; a load moves nothing.
    gen: u32 = 0,

    pub fn deinit(self: *Attention, a: std.mem.Allocator) void {
        self.unseen.deinit(a);
        self.unread.deinit(a);
        self.muted.deinit(a);
        self.idle_fresh.deinit(a);
        self.settled.deinit(a);
    }

    pub fn load(self: *Attention, a: std.mem.Allocator, s: *store.Store, p: prefs.Prefs) !void {
        for (p.unseen) |r| if (try s.keyOf(r.host_key)) |host| if (api.BlockId.parse(r.id)) |block| {
            try self.unseen.put(a, .{ .host = host, .block = block }, {});
        } else |_| {};
        inline for (.{ .{ &self.unread, p.unread }, .{ &self.muted, p.muted } }) |pair| for (pair[1]) |r| if (try s.keyOf(r.host_key)) |host| if (api.WindowId.parse(r.id)) |window| {
            try pair[0].put(a, .{ .host = host, .window = window }, {});
        } else |_| {};
    }

    pub fn toPrefs(self: *const Attention, arena: std.mem.Allocator, s: *const store.Store, p: *prefs.Prefs) !void {
        p.unseen = try refs(arena, s, &self.unseen);
        p.unread = try refs(arena, s, &self.unread);
        p.muted = try refs(arena, s, &self.muted);
    }

    /// Follows the store: a block an event moved up into done, error or
    /// blocked is unseen until it is looked at, a key in it, Mark as Read or
    /// a fall, and is added to rises. The store lists each move as it applies the event, its
    /// program_status answer being the baseline, so what a block reported
    /// before nom looked is no rise; this is the moves' one reader, and takes
    /// them. A mark a block already had stands while it attends.
    pub fn observe(self: *Attention, a: std.mem.Allocator, s: *store.Store, rises: *std.ArrayList(Key)) !void {
        var changed = false;
        defer s.moves.clearRetainingCapacity();
        for (s.moves.items) |m| {
            const key: Key = .{ .host = m.host.key orelse continue, .block = m.block };
            if (m.now == .idle) try self.idle_fresh.put(a, key, {});
            if (!attends(m.now) or !above(m.now, m.before)) continue;
            if (!(try self.unseen.getOrPut(a, key)).found_existing) changed = true;
            try rises.append(a, key);
        }
        for (s.hosts.items) |h| {
            if (!h.isUp() or !h.synced) {
                _ = self.settled.remove(h.handle);
                continue;
            }
            const host = h.key orelse continue;
            if (!self.settled.contains(h.handle) and allHeld(h)) {
                try self.settled.put(a, h.handle, {});
                changed = self.settle(h, host) or changed;
            }
            var it = h.facts.iterator();
            while (it.next()) |e| if (e.value_ptr.status_known and !attends(summary(e.value_ptr))) {
                if (self.unseen.remove(.{ .host = host, .block = e.key_ptr.* })) changed = true;
            };
            if (!self.settled.contains(h.handle)) continue;
            // A block the host no longer has takes its marks with it.
            inline for (.{ .{ &self.unseen, true }, .{ &self.idle_fresh, false } }) |pair| {
                var gone = pair[0].keyIterator();
                while (gone.next()) |key| if (key.host == host and !h.facts.contains(key.block)) {
                    pair[0].removeByPtr(key);
                    gone = pair[0].keyIterator();
                    changed = changed or pair[1];
                };
            }
        }
        if (changed) self.gen +%= 1;
    }

    pub fn look(self: *Attention, a: std.mem.Allocator, front: ?Front) !void {
        const f = front orelse {
            self.looked = null;
            return;
        };
        const tab: TabKey = .{ .host = shown(f.host) orelse return, .window = f.window.window_id orelse return };
        var went = !std.meta.eql(self.looked, tab) and self.unread.remove(tab);
        self.looked = tab;
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        for ((try layout.plan(arena.allocator(), f.window)).panes) |p| if (p.block.block_id) |id| {
            const key: Key = .{ .host = tab.host, .block = id };
            went = self.unseen.remove(key) or went;
            _ = self.idle_fresh.remove(key);
        };
        if (went) self.gen +%= 1;
    }

    /// A host leaves the store: its marks wait for it by its key, and what
    /// this run saw of its blocks goes.
    pub fn forget(self: *Attention, h: *const store.Host) void {
        _ = self.settled.remove(h.handle);
        _ = dropFrom(&self.idle_fresh, h.key orelse return);
    }

    /// A listed id rex no longer names: every mark kept by its key goes.
    pub fn drop(self: *Attention, host: store.HostKey) void {
        _ = dropFrom(&self.idle_fresh, host);
        var held = false;
        inline for (.{ &self.unseen, &self.unread, &self.muted }) |map| held = dropFrom(map, host) or held;
        if (held) self.gen +%= 1;
    }

    /// The person typed in the block: it is seen, no longer freshly idle, and
    /// its tab is no longer marked unread. True when that changed anything;
    /// a down host's marks, shown nowhere, stay.
    pub fn typed(self: *Attention, h: *const store.Host, block: api.BlockId) bool {
        const host = shown(h) orelse return false;
        var kept = self.unseen.remove(.{ .host = host, .block = block });
        var vit = h.views.iterator();
        while (vit.next()) |e| if (e.value_ptr.held) |held| if (held.view.windowOf(block)) |w| if (w.window_id) |id| {
            kept = self.unread.remove(.{ .host = host, .window = id }) or kept;
        };
        if (kept) self.gen +%= 1;
        return self.idle_fresh.remove(.{ .host = host, .block = block }) or kept;
    }

    pub fn markUnread(self: *Attention, a: std.mem.Allocator, tab: TabKey) !void {
        if (!(try self.unread.getOrPut(a, tab)).found_existing) self.gen +%= 1;
    }

    /// Mark as Read: the tab's unread mark and every block's unseen go.
    pub fn markRead(self: *Attention, h: *const store.Host, w: *const api.Window) void {
        const host = shown(h) orelse return;
        var went = if (w.window_id) |id| self.unread.remove(.{ .host = host, .window = id }) else false;
        for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| {
            went = self.unseen.remove(.{ .host = host, .block = id }) or went;
        };
        if (went) self.gen +%= 1;
    }

    pub fn toggleMute(self: *Attention, a: std.mem.Allocator, h: *const store.Host, w: *const api.Window) !void {
        const tab: TabKey = .{ .host = h.key orelse return, .window = w.window_id orelse return };
        if (self.isMuted(h, w)) _ = self.muted.remove(tab) else try self.muted.put(a, tab, {});
        self.gen +%= 1;
    }

    pub fn isMuted(self: *const Attention, h: *const store.Host, w: *const api.Window) bool {
        return tabIn(&self.muted, h, w);
    }

    pub fn tabUnseen(self: *const Attention, h: *const store.Host, w: *const api.Window) bool {
        for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (self.blockUnseen(h, id)) return true;
        return false;
    }

    /// A block risen and not yet seen, as its tab shows it: while its host
    /// is up, once the block's status is known again.
    pub fn blockUnseen(self: *const Attention, h: *const store.Host, block: api.BlockId) bool {
        const host = shown(h) orelse return false;
        const f = h.factsOf(block) orelse return false;
        return f.status_known and self.unseen.contains(.{ .host = host, .block = block });
    }

    fn tabIn(map: *const std.AutoHashMapUnmanaged(TabKey, void), h: *const store.Host, w: *const api.Window) bool {
        return map.contains(.{ .host = shown(h) orelse return false, .window = w.window_id orelse return false });
    }

    /// Marked unread with Mark as Unread.
    pub fn unreadTab(self: *const Attention, h: *const store.Host, w: *const api.Window) bool {
        return tabIn(&self.unread, h, w);
    }
    /// Marked unread, or holding a block you haven't seen: the blue dot.
    pub fn marked(self: *const Attention, h: *const store.Host, w: *const api.Window) bool {
        return self.unreadTab(h, w) or self.tabUnseen(h, w);
    }

    /// Change Session's dot: a tab of the session is blocked, failed, unseen
    /// or marked unread, and isn't muted.
    pub fn sessionNeeds(self: *const Attention, h: *const store.Host, s: api.SessionId) bool {
        const v = h.view(s) orelse return false;
        for (v.windowList()) |*w| {
            if (self.isMuted(h, w)) continue;
            const state = tabStatus(h, w).summary;
            if (state == .blocked or state == .@"error" or self.marked(h, w)) return true;
        }
        return false;
    }

    /// Tabs on hosts that are up, not muted, and marked unread or holding an
    /// unseen block whose state counts in the badge.
    pub fn badge(self: *const Attention, s: *const store.Store, n: *const config.NotificationOptions) usize {
        if (!n.badge) return 0;
        var count: usize = 0;
        for (s.hosts.items) |h| {
            for (h.sessions.items) |sess| {
                const v = h.view(sess.id) orelse continue;
                for (v.windowList()) |*w| {
                    if (self.isMuted(h, w)) continue;
                    count += @intFromBool(self.unreadTab(h, w) or self.countsUnseen(h, w, n));
                }
            }
        }
        return count;
    }

    fn countsUnseen(self: *const Attention, h: *const store.Host, w: *const api.Window, n: *const config.NotificationOptions) bool {
        for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| {
            if (!self.blockUnseen(h, id)) continue;
            if (switches(n, summary(h.factsOf(id))).has(.badge)) return true;
        };
        return false;
    }

    pub fn activity(self: *const Attention, a: std.mem.Allocator, s: *const store.Store, n: *const config.NotificationOptions, now_ms: i64) ![]Item {
        var out: std.ArrayList(Item) = .empty;
        for (s.hosts.items) |h| {
            if (!h.isUp()) continue;
            for (h.sessions.items) |sess| {
                const v = h.view(sess.id) orelse continue;
                for (v.windowList()) |*w| {
                    const window = w.window_id orelse continue;
                    const unread = self.unreadTab(h, w);
                    const quiet_unread = if (unread and tabStatus(h, w).summary == .idle) w.focused_block_id else null;
                    for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| {
                        const only_unread = quiet_unread != null and quiet_unread.?.eql(id);
                        const facts = h.factsOf(id);
                        if (!only_unread and !self.reports(h, id, n)) continue;
                        try out.append(a, .{
                            .host = h,
                            .session = sess.id,
                            .window = window,
                            .block = id,
                            .summary = if (only_unread) .done else summary(facts),
                            .marked = unread or self.blockUnseen(h, id),
                            .record = if (only_unread) null else if (facts) |f| spoken(f, now_ms) else null,
                            .only_unread = only_unread,
                        });
                    };
                }
            }
        }
        std.sort.block(Item, out.items, now_ms, ranksBefore);
        return out.items;
    }

    fn reports(self: *const Attention, h: *const store.Host, block: api.BlockId, n: *const config.NotificationOptions) bool {
        const f = h.factsOf(block) orelse return false;
        const state = summary(f);
        if (state != .idle) return switches(n, state).set.count() > 0;
        if (f.status.items.len == 0) return false;
        return n.idle or self.idle_fresh.contains(.{ .host = h.key orelse return false, .block = block });
    }

    fn ranksBefore(now_ms: i64, x: Item, y: Item) bool {
        if (x.summary != y.summary) return rank(x.summary) < rank(y.summary);
        return reportedAt(x, now_ms) > reportedAt(y, now_ms);
    }

    fn reportedAt(it: Item, now_ms: i64) i64 {
        return settledTime(if (it.record) |r| r.updated_ms else 0, now_ms);
    }

    /// Matches the host's marks to its views, all held: those of a block or
    /// tab it no longer has go. A block's unseen waits for its status
    /// (observe).
    fn settle(self: *Attention, h: *const store.Host, host: store.HostKey) bool {
        var changed = false;
        var it = self.unseen.keyIterator();
        while (it.next()) |k| if (k.host == host and h.sessionOf(k.block) == null) {
            self.unseen.removeByPtr(k);
            it = self.unseen.keyIterator();
            changed = true;
        };
        inline for (.{ &self.unread, &self.muted }) |map| {
            var tabs = map.keyIterator();
            while (tabs.next()) |k| if (k.host == host and !windowHeld(h, k.window)) {
                map.removeByPtr(k);
                tabs = map.keyIterator();
                changed = true;
            };
        }
        return changed;
    }
};

/// The key a host's marks show by: none while it is down, when they wait
/// where nothing shows them.
fn shown(h: *const store.Host) ?store.HostKey {
    return if (h.isUp()) h.key else null;
}

/// True when the host held any.
fn dropFrom(map: anytype, host: store.HostKey) bool {
    var held = false;
    var it = map.keyIterator();
    while (it.next()) |k| if (k.host == host) {
        map.removeByPtr(k);
        it = map.keyIterator();
        held = true;
    };
    return held;
}

fn allHeld(h: *const store.Host) bool {
    for (h.sessions.items) |s| if (h.view(s.id) == null) return false;
    return true;
}

fn windowHeld(h: *const store.Host, id: api.WindowId) bool {
    for (h.sessions.items) |s| if (h.view(s.id)) |v| if (v.window(id) != null) return true;
    return false;
}

fn refs(arena: std.mem.Allocator, s: *const store.Store, map: anytype) ![]const prefs.Ref {
    var out: std.ArrayList(prefs.Ref) = .empty;
    var it = map.keyIterator();
    while (it.next()) |k| {
        const id = if (@hasField(@TypeOf(k.*), "block")) k.block else k.window;
        try out.append(arena, .{ .host_key = s.keptText(k.host) orelse continue, .id = try std.fmt.allocPrint(arena, "{f}", .{id}) });
    }
    return out.items;
}

/// How severe a state is, rex's Mac app's: a block shows its most severe
/// record, and a rise is a move up this order.
fn severity(s: store.Facts.State) u3 {
    return switch (s) {
        .idle => 0,
        .working => 1,
        .done => 2,
        .@"error" => 3,
        .blocked => 4,
    };
}

/// Activity's order, rex's Mac app's: Blocked, Failed, Working, Done.
fn rank(s: store.Facts.State) u3 {
    return switch (s) {
        .blocked => 0,
        .@"error" => 1,
        .working => 2,
        .done => 3,
        .idle => 4,
    };
}

/// Go to Anything's status at a row's right: the most urgent
/// of the tabs in Activity's order, the newest on a tie, as the working dots
/// or its label and age; nothing while idle.
pub fn brief(buf: []u8, h: *const store.Host, tabs: []const api.Window, now_ms: i64) []const u8 {
    var best: TabStatus = .{};
    for (tabs) |*w| {
        const ts = tabStatus(h, w);
        const newer = ts.record != null and (best.record == null or ts.record.?.updated_ms > best.record.?.updated_ms);
        if (rank(ts.summary) < rank(best.summary) or (ts.summary == best.summary and newer)) best = ts;
    }
    if (best.summary == .idle) return "";
    if (best.summary == .working) return "\u{2022}\u{2022}\u{2022}";
    const r = best.record orelse return label(best.summary);
    if (r.updated_ms == 0) return label(best.summary);
    var age_buf: [16]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} {s}", .{ label(best.summary), age(&age_buf, now_ms, r.updated_ms) }) catch label(best.summary);
}

/// Rex.app's Activity label for a state; it has none for done and idle,
/// which read as their group headings.
pub fn label(s: store.Facts.State) []const u8 {
    return switch (s) {
        .blocked => "Waiting for you",
        .@"error" => "Failed",
        .working => "Working",
        .done => "Done",
        .idle => "Idle",
    };
}

/// What a blocked program waits for, in Activity's chip.
pub fn waitsFor(k: store.Facts.Kind) []const u8 {
    return switch (k) {
        .none => "",
        .permission => "Waiting for permission",
        .question => "Waiting for an answer",
        .auth => "Waiting to sign in",
    };
}

/// One line of a program's text that is safe to show outside the grid:
/// controls and line separators become a space, bidi controls and invisible
/// formatting characters go, runs of spaces close up, the ends are trimmed,
/// and it is cut at a character boundary to fit buf.
pub fn plain(buf: []u8, text: []const u8) []const u8 {
    var n: usize = 0;
    var space = false;
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        const decoded: ?u21 = if (len > 0 and i + len <= text.len) std.unicode.utf8Decode(text[i..][0..len]) catch null else null;
        const at = i;
        // A byte that isn't UTF-8 reads as a space.
        const bytes: usize = if (decoded != null) len else 1;
        i += bytes;
        switch (decoded orelse 0) {
            0...0x20, 0x7f...0x9f, 0x2028, 0x2029 => {
                space = n > 0;
                continue;
            },
            0x200b...0x200f, 0x202a...0x202e, 0x2060...0x2064, 0x2066...0x2069, 0xfeff => continue,
            else => {},
        }
        const want = @as(usize, @intFromBool(space)) + bytes;
        if (n + want > buf.len) break;
        if (space) {
            buf[n] = ' ';
            n += 1;
            space = false;
        }
        @memcpy(buf[n..][0..bytes], text[at..][0..bytes]);
        n += bytes;
    }
    return buf[0..n];
}

pub fn plainIn(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    return plain(try arena.alloc(u8, title.max_bytes), text);
}

/// How long ago a record was updated, as Rex.app writes it: "now", "2m",
/// "17h", "3d". A time ahead of now (the server's clock is ahead) is "now".
pub fn age(buf: []u8, now_ms: i64, then_ms: i64) []const u8 {
    const d = now_ms - then_ms;
    if (d < std.time.ms_per_min) return "now";
    const unit: struct { i64, u8 } = if (d < std.time.ms_per_hour) .{ std.time.ms_per_min, 'm' } else if (d < std.time.ms_per_day) .{ std.time.ms_per_hour, 'h' } else .{ std.time.ms_per_day, 'd' };
    return std.fmt.bufPrint(buf, "{d}{c}", .{ @divFloor(d, unit[0]), unit[1] }) catch "";
}

const testing = std.testing;

test "a rise marks a block unseen until it is looked at, a key, Mark as Read or a fall; unread and mute; the badge counts tabs; Activity lists panes, ranked, then newest first with those under a minute old in the tabs' order, Idle last; a host's marks wait out a reconnect and a restart, showing nowhere while it is down; only a change to a kept mark moves the generation; looking at a tab of a host that is up sees the panes it draws, and clears its unread mark only on coming back to it" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const arena = fx.arena.allocator();
    const ta = testing.allocator;
    const s = &fx.store;
    const h = try fx.host("box", .up);
    h.synced = true;
    const s1 = try fx.session(h, 1, "work", &.{
        .{ .n = 1, .more_blocks = &.{.{ .n = 2 }} },
        .{ .n = 3 },
        .{ .n = 4 },
    });
    const b = [_]api.BlockId{ api.testId(api.BlockId, 1), api.testId(api.BlockId, 2), api.testId(api.BlockId, 3), api.testId(api.BlockId, 4) };
    const wid = [_]api.WindowId{ api.testId(api.WindowId, 1), api.testId(api.WindowId, 3), api.testId(api.WindowId, 4) };
    const windows = h.view(s1).?.windows.?;
    // What the block reported before nom looked is no rise: an event that came
    // ahead of its answer, and one after it before nom looked, among it.
    h.facts.getPtr(b[0]).?.status_known = false;
    try h.pending.put(arena, 1, .{ .purpose = .{ .fact = .{ .block = b[0], .kind = .program_status } }, .sent_ns = 0, .method = .of("terminal.program_status"), .counted = false });
    try fixture.report(s, h, b[0], 2, "progress_report", "{\"state\":\"error\"}");
    try s.message(h, "{\"type\":\"response\",\"id\":\"1\",\"seq\":1,\"payload\":{\"records\":[{\"state\":\"done\"}]}}", 1);
    try fixture.setState(s, h, b[0], .done, true);
    const tab = struct {
        fn of(host: *const store.Host, w: api.WindowId) TabKey {
            return .{ .host = host.key.?, .window = w };
        }
    }.of;
    const now: i64 = 1_791_028_800_000;
    var n: config.NotificationOptions = .{};
    var att: Attention = .{};
    defer att.deinit(ta);
    var rises: std.ArrayList(Key) = .empty;
    defer rises.deinit(ta);

    try att.observe(ta, s, &rises);
    try testing.expectEqual(@as(usize, 0), rises.items.len);
    try testing.expectEqual(@as(usize, 0), att.badge(s, &n));

    // Two rises, one in the pane that would be focused: both unseen, and a
    // second look clears neither. A host rex reports no host_id for marks
    // its rise beside them by its run key, which prefs.json never keeps; a
    // listed id rex no longer names takes its key's marks with it.
    const bare = try fx.host("bare", .up);
    bare.synced = true;
    bare.key = try s.runKey(null);
    _ = try fx.session(bare, 9, "bare", &.{.{ .n = 30 }});
    try fixture.setState(s, bare, api.testId(api.BlockId, 30), .done, true);
    try fixture.setState(s, h, b[1], .blocked, true);
    try fixture.setState(s, h, b[2], .@"error", true);
    var gen = att.gen;
    try att.observe(ta, s, &rises);
    try testing.expect(att.gen != gen);
    try testing.expectEqual(@as(usize, 3), rises.items.len);
    try testing.expectEqual(@as(usize, 3), att.unseen.count());
    var unkept: prefs.Prefs = .{};
    try att.toPrefs(arena, s, &unkept);
    try testing.expectEqual(@as(usize, 2), unkept.unseen.len);
    gen = att.gen;
    att.drop(bare.key.?);
    try testing.expect(att.gen != gen);
    try testing.expectEqual(@as(usize, 2), att.unseen.count());
    _ = fx.store.hosts.pop();
    rises.clearRetainingCapacity();
    gen = att.gen;
    try att.observe(ta, s, &rises);
    try testing.expect(att.gen == gen);
    try testing.expectEqual(@as(usize, 0), rises.items.len);
    try testing.expectEqual(@as(usize, 2), att.badge(s, &n));
    const ts = tabStatus(h, &windows[0]);
    try testing.expect(ts.summary == .blocked and ts.block.?.eql(b[1]) and ts.record.?.state == .blocked);

    const Listed = struct { api.WindowId, api.BlockId, store.Facts.State, bool };
    const expectListed = struct {
        fn of(want: []const Listed, got: []const Item) !void {
            try testing.expectEqual(want.len, got.len);
            for (want, got, 0..) |w, it, i| {
                errdefer std.debug.print("item {d}\n", .{i});
                try testing.expect(it.window.eql(w[0]));
                try testing.expect(it.block.eql(w[1]));
                try testing.expectEqual(w[2], it.summary);
                try testing.expectEqual(w[3], it.marked);
            }
        }
    }.of;
    try expectListed(&.{ .{ wid[0], b[1], .blocked, true }, .{ wid[1], b[2], .@"error", true }, .{ wid[0], b[0], .done, false } }, try att.activity(arena, s, &n, now));

    // A key in the blocked pane sees it; a second key changes nothing.
    try testing.expect(att.typed(h, b[1]));
    try testing.expect(att.gen != gen);
    gen = att.gen;
    try testing.expect(!att.typed(h, b[1]));
    try testing.expect(att.gen == gen);

    // Mark as Unread counts the tab; a key in any of its panes clears it.
    try att.markUnread(ta, tab(h, wid[0]));
    try testing.expect(att.gen != gen);
    gen = att.gen;
    try att.markUnread(ta, tab(h, wid[0]));
    try testing.expect(att.gen == gen);
    try testing.expect(att.marked(h, &windows[0]));
    try expectListed(&.{ .{ wid[0], b[1], .blocked, true }, .{ wid[1], b[2], .@"error", true }, .{ wid[0], b[0], .done, true } }, try att.activity(arena, s, &n, now));
    try testing.expectEqual(@as(usize, 2), att.badge(s, &n));
    try testing.expect(att.typed(h, b[0]));
    try testing.expect(!att.marked(h, &windows[0]));

    // An unread tab with no status sits in Done.
    try att.markUnread(ta, tab(h, wid[2]));
    try expectListed(&.{ .{ wid[0], b[1], .blocked, false }, .{ wid[1], b[2], .@"error", true }, .{ wid[0], b[0], .done, false }, .{ wid[2], b[3], .done, true } }, try att.activity(arena, s, &n, now));
    // Mark as Read clears the unread mark and every block's unseen.
    gen = att.gen;
    att.markRead(h, &windows[2]);
    att.markRead(h, &windows[1]);
    try testing.expect(att.gen != gen);
    gen = att.gen;
    att.markRead(h, &windows[1]);
    try testing.expect(att.gen == gen);
    try testing.expect(!att.marked(h, &windows[1]));

    // A muted tab keeps its dot and its Activity row, and leaves the badge.
    try fixture.setState(s, h, b[2], .working, true);
    try att.observe(ta, s, &rises);
    try fixture.setState(s, h, b[2], .blocked, true);
    try att.observe(ta, s, &rises);
    try testing.expectEqual(@as(usize, 1), att.badge(s, &n));
    gen = att.gen;
    try att.toggleMute(ta, h, &windows[1]);
    try testing.expect(att.gen != gen);
    try testing.expectEqual(@as(usize, 0), att.badge(s, &n));
    try testing.expect(att.marked(h, &windows[1]) and att.isMuted(h, &windows[1]));
    try expectListed(&.{ .{ wid[0], b[1], .blocked, false }, .{ wid[1], b[2], .blocked, true }, .{ wid[0], b[0], .done, false } }, try att.activity(arena, s, &n, now));
    gen = att.gen;
    try att.toggleMute(ta, h, &windows[1]);
    try testing.expect(att.gen != gen);
    try testing.expectEqual(@as(usize, 1), att.badge(s, &n));

    // The switches: badge off counts nothing; a state without "badge" isn't
    // counted; one with no switch leaves Activity; one without "tabs" draws
    // nothing on its row, nor does any with Show Activity in Tabs off.
    n.badge = false;
    try testing.expectEqual(@as(usize, 0), att.badge(s, &n));
    n.badge = true;
    n.blocked = .{ .set = .initMany(&.{ .tabs, .notifications }) };
    try testing.expectEqual(@as(usize, 0), att.badge(s, &n));
    try testing.expect(tabStatus(h, &windows[1]).shows(&n));
    n.blocked = .{};
    for (try att.activity(arena, s, &n, now)) |it| try testing.expect(!it.window.eql(wid[1]));
    try testing.expect(!tabStatus(h, &windows[1]).shows(&n));
    n = .{};
    n.tabs = false;
    try testing.expect(!tabStatus(h, &windows[1]).shows(&n));
    n = .{};

    // OSC 9;4 stands for a block with no record, and only then.
    const fc = h.facts.getPtr(b[3]).?;
    fc.osc94 = .{ .state = .set, .progress = 40 };
    const pc = tabStatus(h, &windows[2]);
    try testing.expect(pc.summary == .working and pc.progress.? == 40 and pc.record == null);
    fc.osc94 = .{ .state = .@"error" };
    try testing.expectEqual(store.Facts.State.@"error", summary(fc));
    try fixture.setState(s, h, b[3], .idle, true);
    try testing.expectEqual(store.Facts.State.idle, summary(fc));

    // Include Idle Processes: a tab that reported idle is listed last, under
    // Idle. Off, it is listed only once a block of it falls into idle, until
    // a key in it; a tab with no record is listed under neither.
    fc.osc94 = null;
    const idle_last = [_]Listed{ .{ wid[0], b[1], .blocked, false }, .{ wid[1], b[2], .blocked, true }, .{ wid[0], b[0], .done, false }, .{ wid[2], b[3], .idle, false } };
    try expectListed(&idle_last, try att.activity(arena, s, &n, now));
    n.idle = false;
    for (try att.activity(arena, s, &n, now)) |it| try testing.expect(!it.window.eql(wid[2]));
    try fixture.setState(s, h, b[3], .working, true);
    try att.observe(ta, s, &rises);
    try fixture.setState(s, h, b[3], .idle, true);
    try att.observe(ta, s, &rises);
    try expectListed(&idle_last, try att.activity(arena, s, &n, now));
    // A key in a block only freshly idle changes nothing prefs.json keeps.
    gen = att.gen;
    try testing.expect(att.typed(h, b[3]));
    try testing.expect(att.gen == gen);
    for (try att.activity(arena, s, &n, now)) |it| try testing.expect(!it.window.eql(wid[2]));
    try fixture.setState(s, h, b[3], .working, true);
    try att.observe(ta, s, &rises);
    fc.status.clearRetainingCapacity();
    try att.observe(ta, s, &rises);
    n = .{};
    for (try att.activity(arena, s, &n, now)) |it| try testing.expect(!it.window.eql(wid[2]));

    try fixture.setState(s, h, b[1], .done, true);
    try fixture.setState(s, h, b[2], .done, true);
    const newest_first = [_]struct { [3]i64, [3]Listed }{
        .{ .{ 59, 30, 5 }, .{ .{ wid[0], b[0], .done, false }, .{ wid[0], b[1], .done, false }, .{ wid[1], b[2], .done, true } } },
        .{ .{ 300, 5, 59 }, .{ .{ wid[0], b[1], .done, false }, .{ wid[1], b[2], .done, true }, .{ wid[0], b[0], .done, false } } },
        .{ .{ 90, 300, 61 }, .{ .{ wid[1], b[2], .done, true }, .{ wid[0], b[0], .done, false }, .{ wid[0], b[1], .done, false } } },
    };
    for (newest_first, 0..) |case, i| {
        errdefer std.debug.print("ages {d}\n", .{i});
        for (case[0], b[0..3]) |ago_s, block| h.facts.getPtr(block).?.status.items[0].updated_ms = now - ago_s * std.time.ms_per_s;
        try expectListed(&case[1], try att.activity(arena, s, &n, now));
    }

    try fixture.setState(s, h, b[2], .working, true);
    try att.observe(ta, s, &rises);
    try testing.expect(!att.unseen.contains(.{ .host = h.key.?, .block = b[2] }));
    try fixture.setState(s, h, b[2], .done, true);
    try att.observe(ta, s, &rises);

    // A reconnect: the host's marks wait out its down by its key, counting
    // nowhere, and are still its own when it is back, though rex's list
    // renamed it meanwhile; they come back with its blocks, without a rise.
    try att.markUnread(ta, tab(h, wid[0]));
    try att.toggleMute(ta, h, &windows[1]);
    h.conn = .connecting;
    h.synced = false;
    gen = att.gen;
    try att.observe(ta, s, &rises);
    try testing.expect(att.gen == gen);
    try testing.expectEqual(@as(usize, 3), att.unseen.count() + att.unread.count() + att.muted.count());
    try testing.expectEqual(@as(usize, 0), att.badge(s, &n));
    try testing.expect(!att.marked(h, &windows[0]) and !att.marked(h, &windows[1]) and !att.isMuted(h, &windows[1]));
    try testing.expect(!att.typed(h, b[2]));
    // Mute Tab on it mutes, as its tab shows no mute.
    try att.toggleMute(ta, h, &windows[1]);
    try testing.expect(att.muted.contains(tab(h, wid[1])));
    h.name = try arena.dupe(u8, "box-renamed");
    // prefs.json keeps them by the host's key, not its name.
    var down: prefs.Prefs = .{};
    try att.toPrefs(arena, s, &down);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{f}", .{b[2]}), down.unseen[0].id);
    try testing.expect(down.unseen.len == 1 and down.unread.len == 1 and down.muted.len == 1);
    try testing.expectEqualStrings("key:box", down.unread[0].host_key);
    rises.clearRetainingCapacity();
    h.conn = .up;
    h.synced = true;
    h.facts.getPtr(b[2]).?.status_known = false;
    try att.observe(ta, s, &rises);
    // Back, the tabs show them again; a block's unseen waits for its status.
    try testing.expect(att.unseen.contains(.{ .host = h.key.?, .block = b[2] }));
    try testing.expect(att.marked(h, &windows[0]) and att.isMuted(h, &windows[1]) and !att.marked(h, &windows[1]));
    h.facts.getPtr(b[2]).?.status_known = true;
    try att.observe(ta, s, &rises);
    try testing.expect(att.marked(h, &windows[1]));
    try testing.expectEqual(@as(usize, 0), rises.items.len);

    // A restart: prefs.json's lists. A block still done is unseen, one now
    // idle or gone is dropped, and a gone tab's mark too.
    var p: prefs.Prefs = .{};
    try att.toPrefs(arena, s, &p);
    const gone_block = try std.fmt.allocPrint(arena, "{f}", .{api.testId(api.BlockId, 9)});
    const gone_window = try std.fmt.allocPrint(arena, "{f}", .{api.testId(api.WindowId, 9)});
    const idle_block = try std.fmt.allocPrint(arena, "{f}", .{b[1]});
    p.unseen = &.{ p.unseen[0], .{ .host_key = "key:box", .id = gone_block }, .{ .host_key = "key:box", .id = idle_block }, .{ .host_key = "key:far", .id = gone_block } };
    p.unread = &.{ p.unread[0], .{ .host_key = "key:box", .id = gone_window } };
    try fixture.setState(s, h, b[1], .idle, false);
    var again: Attention = .{};
    defer again.deinit(ta);
    try again.load(ta, s, p);
    try testing.expectEqual(@as(usize, 2), again.unread.count());
    // A load moves no generation; the marks it drops on settling do.
    try testing.expect(again.gen == 0);
    try again.observe(ta, s, &rises);
    try testing.expect(again.gen != 0);
    try testing.expectEqual(@as(usize, 0), rises.items.len);
    try testing.expect(again.unseen.contains(.{ .host = h.key.?, .block = b[2] }));
    try testing.expect(again.unread.contains(tab(h, wid[0])) and again.unread.count() == 1);
    try testing.expect(again.muted.contains(tab(h, wid[1])));
    // Only the host that never came up keeps its other entry.
    try testing.expectEqual(@as(usize, 2), again.unseen.count());
    try testing.expect(again.unseen.contains(.{ .host = s.knownKey("key:far").?, .block = api.testId(api.BlockId, 9) }));

    _ = h.facts.remove(b[2]);
    try again.observe(ta, s, &rises);
    try testing.expect(!again.unseen.contains(.{ .host = h.key.?, .block = b[2] }));

    const front = try layout.windowOf(arena, "", "", 0.5);
    const zoomed = try layout.windowOf(arena, "", ",\"tiled_zoomed_block_id\":\"block:00000000-0000-0000-0000-000000000001\"", 0.5);
    const minimized = try layout.windowOf(arena, ",\"state\":\"minimized\"", "", 0.5);
    const looked_tab = tab(h, front.window_id.?);
    const elsewhere: Front = .{ .host = h, .window = &windows[1] };
    var seen: Attention = .{};
    defer seen.deinit(ta);
    for (b) |id| try seen.unseen.put(ta, .{ .host = h.key.?, .block = id }, {});
    try seen.idle_fresh.put(ta, .{ .host = h.key.?, .block = b[0] }, {});

    try seen.look(ta, .{ .host = h, .window = zoomed });
    try testing.expect(!seen.unseen.contains(.{ .host = h.key.?, .block = b[0] }));
    try testing.expect(!seen.idle_fresh.contains(.{ .host = h.key.?, .block = b[0] }));
    try testing.expect(seen.unseen.contains(.{ .host = h.key.?, .block = b[1] }));
    try testing.expect(!seen.unseen.contains(.{ .host = h.key.?, .block = b[3] }));
    try seen.unseen.put(ta, .{ .host = h.key.?, .block = b[3] }, {});
    gen = seen.gen;
    try seen.look(ta, .{ .host = h, .window = minimized });
    try testing.expect(seen.gen != gen);
    try testing.expect(!seen.unseen.contains(.{ .host = h.key.?, .block = b[2] }));
    try testing.expect(seen.unseen.contains(.{ .host = h.key.?, .block = b[3] }));

    try seen.markUnread(ta, looked_tab);
    try seen.look(ta, .{ .host = h, .window = front });
    try testing.expect(seen.unread.contains(looked_tab));
    h.conn = .connecting;
    try seen.look(ta, .{ .host = h, .window = front });
    h.conn = .up;
    try seen.look(ta, .{ .host = h, .window = front });
    try testing.expect(seen.unread.contains(looked_tab));
    try seen.look(ta, elsewhere);
    try seen.look(ta, .{ .host = h, .window = front });
    try testing.expect(!seen.unread.contains(looked_tab));
    try seen.markUnread(ta, looked_tab);
    try seen.look(ta, null);
    try testing.expect(seen.unread.contains(looked_tab));
    h.conn = .connecting;
    try seen.unseen.put(ta, .{ .host = h.key.?, .block = b[0] }, {});
    try seen.look(ta, .{ .host = h, .window = front });
    try testing.expect(seen.unread.contains(looked_tab));
    try testing.expect(seen.unseen.contains(.{ .host = h.key.?, .block = b[0] }));
    h.conn = .up;
    try seen.look(ta, .{ .host = h, .window = front });
    try testing.expect(!seen.unread.contains(looked_tab));
    try testing.expect(!seen.unseen.contains(.{ .host = h.key.?, .block = b[0] }));
}

test "an Activity row speaks by the most severe state's record, a child before the root and the newest child, those under a minute old by id; it says its message, else a child's title, and nothing once done or idle" {
    const now: i64 = 1_791_028_800_000;
    const Said = struct { id: []const u8 = "", state: store.Facts.State = .working, msg: []const u8 = "", title: []const u8 = "", ago_s: i64 = 0 };
    const Case = struct { said: []const Said, by: []const u8, want: []const u8 };
    const cases = [_]Case{
        .{ .said = &.{.{ .msg = "Reading" }}, .by = "", .want = "Reading" },
        .{ .said = &.{.{ .title = "the root's title" }}, .by = "", .want = "" },
        .{ .said = &.{ .{ .msg = "Reading" }, .{ .id = "t1", .msg = "Fixing", .ago_s = 7200 } }, .by = "t1", .want = "Fixing" },
        .{ .said = &.{ .{ .msg = "Reading" }, .{ .id = "t1", .title = "Fix the parser" } }, .by = "t1", .want = "Fix the parser" },
        .{ .said = &.{ .{ .msg = "Reading" }, .{ .id = "t1" } }, .by = "t1", .want = "" },
        .{ .said = &.{ .{ .state = .blocked, .msg = "Allow edit?", .ago_s = 7200 }, .{ .id = "t1", .msg = "Fixing" } }, .by = "", .want = "Allow edit?" },
        .{ .said = &.{ .{ .msg = "Reading" }, .{ .id = "t1", .msg = "older", .ago_s = 120 }, .{ .id = "t2", .msg = "newer", .ago_s = 61 } }, .by = "t2", .want = "newer" },
        .{ .said = &.{ .{ .id = "t2", .msg = "just now", .ago_s = 1 }, .{ .id = "t1", .msg = "a while ago", .ago_s = 59 } }, .by = "t1", .want = "a while ago" },
        .{ .said = &.{ .{ .id = "t1", .msg = "a while ago", .ago_s = 59 }, .{ .id = "t2", .msg = "just now", .ago_s = 1 } }, .by = "t1", .want = "a while ago" },
        .{ .said = &.{ .{ .state = .done, .msg = "Wrote the plan" }, .{ .id = "t1", .state = .idle } }, .by = "", .want = "" },
        .{ .said = &.{.{ .state = .idle, .msg = "Ready" }}, .by = "", .want = "" },
        .{ .said = &.{.{ .state = .@"error", .msg = "2 tests failed" }}, .by = "", .want = "2 tests failed" },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var f: store.Facts = .{};
        defer f.status.deinit(testing.allocator);
        for (case.said) |r| try f.status.append(testing.allocator, .{ .id = @constCast(r.id), .state = r.state, .msg = @constCast(r.msg), .title = @constCast(r.title), .updated_ms = now - r.ago_s * std.time.ms_per_s });
        const r = spoken(&f, now).?;
        try testing.expectEqualStrings(case.by, r.id);
        const it: Item = .{ .host = undefined, .session = undefined, .window = undefined, .block = undefined, .summary = r.state, .marked = false, .record = r };
        try testing.expectEqualStrings(case.want, it.message());
    }
    try testing.expectEqual(@as(?*const store.Facts.Status, null), spoken(&.{}, now));
}

test "a program's text is made plain and an age written" {
    var buf: [16]u8 = undefined;
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "  a\tb\r\nc  ", "a b c" },
        .{ "a\x00\x1b[31mb", "a [31mb" },
        .{ "a\u{85}b\u{9b}c", "a b c" },
        .{ "a\u{2028}b\u{2029}c", "a b c" },
        .{ "\u{202e}evil\u{202c}\u{2066}x\u{2069}", "evilx" },
        .{ "in\u{200b}vi\u{200f}si\u{2060}b\u{2064}le\u{feff}", "invisible" },
        .{ "bad\xffbyte", "bad byte" },
        .{ "0123456789abcde\u{e9}", "0123456789abcde" },
        .{ "0123456789abcd\u{e9}", "0123456789abcd\u{e9}" },
    };
    for (cases) |case| try testing.expectEqualStrings(case[1], plain(&buf, case[0]));

    const t: i64 = 1791028800000;
    const ages = [_]struct { i64, []const u8 }{
        .{ 0, "now" },        .{ 59_999, "now" },             .{ 60_000, "1m" },     .{ 59 * 60_000, "59m" },
        .{ 3_600_000, "1h" }, .{ 23 * 3_600_000 + 1, "23h" }, .{ 86_400_000, "1d" }, .{ 40 * 86_400_000, "40d" },
        .{ -30_000, "now" },
    };
    for (ages) |case| try testing.expectEqualStrings(case[1], age(&buf, t + case[0], t));
}
