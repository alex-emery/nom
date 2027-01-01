//! The sidebar's rows: one model for both lists, the hosts' tabs and Activity, and the palette's lists drawn from them, Go to Anything's segments, the commands and settings under every host's sessions and tabs, Change Session's sessions, a session's tabs for Go to Tab and a host's for Move Pane to Tab…, and the hosts a host action or New Session on Host… offers, each with what Return does, with a host row's mark and menu and the group that counts the disconnected hosts, the footer's host menu and filter choice, and where a dragged row would land.
//! Built in one place with the filter and Go to Tab's numbers.
//! Building block: The sidebar row.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const place_mod = @import("place.zig");
const title = @import("title.zig");
const status = @import("status.zig");
const keymap = @import("keymap.zig");
const press_mod = @import("press.zig");
const actions = @import("actions.zig");
const forwards = @import("forwards.zig");
const config = @import("config.zig");
const hosts = @import("hosts.zig");
const prefs = @import("prefs.zig");
const palette = @import("palette.zig");
const settings = @import("settings.zig");
const audio = @import("audio.zig");

pub const Kind = enum(u8) { host, session, tab, group, item, detached, forward, note, host_group };

/// A row's identity across refreshes: its kind and rex id (a host's key, a
/// group's program status).
pub const Key = struct { kind: Kind, id: [16]u8 };

/// Decided once per list. A column is there for every row of the list or
/// for none; a row has no say in it.
pub const Columns = struct {
    /// Line 1 (an Activity item's session): every item of an Activity list
    /// has it, no row of the tabs list does.
    second: bool = false,
    /// Rows can be dragged and dropped on: the tabs list, not Activity.
    drag: bool = false,
};

pub const List = struct { columns: Columns = .{}, rows: []const Row = &.{}, scope: ?u64 = null };

pub const Row = struct {
    key: Key,
    target: Target = .none,
    /// Column 0. Session, group and note rows have no lead: their title
    /// starts at the left edge.
    lead: Lead = .none,
    /// On the lead's top right corner; after the title on a group.
    dot: Dot = .none,
    /// Column 1, line 0.
    title: []const u8,
    /// Grey, after the title on line 0.
    dim: []const u8 = "",
    /// Column 1, line 1: an Activity row's session or status, the empty
    /// note's second line.
    second: []const u8 = "",
    /// Line 1, at the right: an Activity row's age ("now", "2m").
    age: []const u8 = "",
    also: []const u8 = "",
    chip: Chip = .{},
    /// Column 2, line 0, when no number takes it (see `end`).
    rest: Rest = .none,
    /// 1 to 9: the number Go to Tab knows the row by. 0 for none.
    ordinal: u4 = 0,
    shown: bool = false,
    menu: Menu = .none,
    /// A tab-level row (tab, item): its end shows the close x while hovered.
    closes: bool = false,
    trouble: bool = false,
    pill: hosts.Pill = .none,
    stale: bool = false,
    /// A host or session row: whether its end can show a chevron, and which
    /// way it points.
    fold: Fold = .none,
    /// A session heading: the ⊕ (New Tab in Session) beside its chevron.
    add: bool = false,
    /// A muted tab: its end shows the muted mark.
    muted: bool = false,
    /// Blocked or failed while Animate Blocked Tabs is on and the desktop
    /// allows motion: the lead's icon hops.
    hops: bool = false,
    scrolls_message: bool = false,
    /// The bytes of the title the filter's query matched.
    hit: ?Hit = null,
};

pub const Hit = struct { start: u16, len: u16 };

/// What a click on the row acts on.
pub const Target = union(enum) {
    none,
    host: store.HostHandle,
    session: struct { host: store.HostHandle, session: api.SessionId },
    tab: Tab,
    /// A detached block or a forward.
    block: struct { host: store.HostHandle, session: api.SessionId, block: api.BlockId },
};

pub const Tab = struct { host: store.HostHandle, session: api.SessionId, window: api.WindowId, block: ?api.BlockId = null };

pub const Lead = union(enum) {
    none,
    host: struct { mark: Mark, icon: [:0]const u8 },
    /// Up to three program icons, the focused pane's first; while the tab
    /// works with a progress, the pie in place of the first.
    icons: struct {
        names: [3][:0]const u8 = .{ "", "", "" },
        /// What each icon is drawn on: Use Color for Tab Icons and Shell Icon Theme.
        tile: [3]title.Tile = .{ .plain, .plain, .plain },
        n: u2 = 1,
        pie: ?u7 = null,
    },

    pub fn one(name: [:0]const u8) Lead {
        return .{ .icons = .{ .names = .{ name, "", "" } } };
    }
};
pub const Mark = enum { icon, dialling, failed };
pub const Dot = enum { none, unseen, blocked, failed, asking };
pub const Rest = enum { none, working };
pub const Chip = struct { kind: []const u8 = "", msg: []const u8 = "", shape: enum { pill, box } = .pill };
/// The row's menu: a tab row's, an Activity row's (its tab's, without the
/// moves in the session's order), a session heading's, and a host's.
pub const Menu = enum { none, tab, item, session, host };
pub const Fold = enum { none, open, closed };

/// The Go to Tab digits to show, 1 to 9: a toolkit fact the window reads
/// when it asks, never stored.
pub const NumberSet = std.bit_set.Integer(10);
pub const End = union(enum) { none, working: struct { muted: bool }, muted, close, fold: struct { open: bool, add: bool }, number: u4 };

/// The digits lit while `held` modifiers are down: N is lit when those
/// modifiers with Digit N run Go to Tab with index N, found by the lookup a
/// key press makes in `ctx` with the modes and sequence of `keys`, so a
/// digit shows exactly where its chord jumps. None when the chord can't
/// reach the window (`reach`).
pub fn lit(km: *const keymap.Keymap, keys: *const press_mod.State, held: keymap.Press, ctx: actions.Ctx, reach: bool) NumberSet {
    var digits: NumberSet = .empty;
    if (!reach) return digits;
    inline for (1..10) |n| {
        const typed = std.fmt.comptimePrint("{d}", .{n});
        var press = held;
        press.code = "Digit" ++ typed;
        press.name = typed;
        if (press_mod.runs(keys, km, press, ctx)) |binding| {
            if (std.mem.eql(u8, binding.action, actions.spec(.tab_goto).name) and binding.parsedArgs().index == @as(u32, n)) digits.set(n);
        }
    }
    return digits;
}

/// The one thing line 0 of the trail column shows: the row's number while
/// its digit is lit, else the close x on a hovered tab-level row, else the
/// chevron on a hovered or collapsed host or session, else the rest. The
/// rest comes back when the digits go and the pointer leaves. `hovered` is
/// GTK's, read when the row draws.
pub fn end(row: *const Row, digits: NumberSet, hovered: bool) End {
    if (row.ordinal != 0 and digits.isSet(row.ordinal)) return .{ .number = row.ordinal };
    if (row.pill != .none) return .none;
    if (row.fold != .none and (hovered or row.fold == .closed)) return .{ .fold = .{ .open = row.fold == .open, .add = row.add } };
    if (row.closes and hovered) return .close;
    return switch (row.rest) {
        .none => if (row.muted) .muted else .none,
        .working => .{ .working = .{ .muted = row.muted } },
    };
}

pub const Mode = enum { tabs, activity };

/// The hosts and sessions the person folded away: hosts by key, sessions
/// by id with their host's key, as prefs.json keeps them. A host's entries
/// go once it is synced and no longer has the session.
pub const Collapsed = struct {
    hosts: std.AutoHashMapUnmanaged(store.HostKey, void) = .empty,
    sessions: std.AutoHashMapUnmanaged(api.SessionId, store.HostKey) = .empty,
    /// Moves when a fold is made or undone; a load moves nothing.
    gen: u32 = 0,

    pub fn deinit(self: *Collapsed, a: std.mem.Allocator) void {
        self.hosts.deinit(a);
        self.sessions.deinit(a);
    }

    pub fn toggleHost(self: *Collapsed, a: std.mem.Allocator, host: store.HostKey) !void {
        if (!self.hosts.remove(host)) try self.hosts.put(a, host, {});
        self.gen +%= 1;
    }

    pub fn set(self: *Collapsed, a: std.mem.Allocator, host: store.HostKey, s: api.SessionId, folded: bool) !void {
        if (!folded) {
            if (self.sessions.remove(s)) self.gen +%= 1;
            return;
        }
        const held = try self.sessions.getOrPut(a, s);
        if (held.found_existing and held.value_ptr.* == host) return;
        held.value_ptr.* = host;
        self.gen +%= 1;
    }

    pub fn toggleSession(self: *Collapsed, a: std.mem.Allocator, host: store.HostKey, s: api.SessionId) !void {
        try self.set(a, host, s, !self.sessions.contains(s));
    }

    /// Collapse Other Sessions: every session of the host but `keep`.
    pub fn others(self: *Collapsed, a: std.mem.Allocator, h: *const store.Host, kept: api.SessionId) !void {
        const host = h.key orelse return;
        for (h.sessions.items) |sess| try self.set(a, host, sess.id, !sess.id.eql(kept));
    }

    pub fn load(self: *Collapsed, a: std.mem.Allocator, s: *store.Store, p: prefs.Prefs) !void {
        for (p.collapsed_host_keys) |text| if (try s.keyOf(text)) |host| try self.hosts.put(a, host, {});
        for (p.collapsed_sessions) |r| if (try s.keyOf(r.host_key)) |host| if (api.SessionId.parse(r.id)) |id| try self.sessions.put(a, id, host) else |_| {};
    }

    pub fn toPrefs(self: *const Collapsed, arena: std.mem.Allocator, s: *const store.Store, p: *prefs.Prefs) !void {
        var keys: std.ArrayList([]const u8) = .empty;
        var it = self.hosts.keyIterator();
        while (it.next()) |host| try keys.append(arena, s.keptText(host.*) orelse continue);
        var sessions: std.ArrayList(prefs.Ref) = .empty;
        var sit = self.sessions.iterator();
        while (sit.next()) |e| try sessions.append(arena, .{ .host_key = s.keptText(e.value_ptr.*) orelse continue, .id = try std.fmt.allocPrint(arena, "{f}", .{e.key_ptr.*}) });
        p.collapsed_host_keys = keys.items;
        p.collapsed_sessions = sessions.items;
    }

    /// A listed id rex no longer names: its host and sessions unfold.
    pub fn drop(self: *Collapsed, host: store.HostKey) void {
        var went = self.hosts.remove(host);
        var it = self.sessions.iterator();
        while (it.next()) |e| if (e.value_ptr.* == host) {
            self.sessions.removeByPtr(e.key_ptr);
            it = self.sessions.iterator();
            went = true;
        };
        if (went) self.gen +%= 1;
    }

    /// Drops the sessions a synced host no longer has.
    pub fn prune(self: *Collapsed, s: *const store.Store) void {
        var changed = false;
        for (s.hosts.items) |h| {
            if (!h.isUp() or !h.synced) continue;
            const host = h.key orelse continue;
            var it = self.sessions.iterator();
            while (it.next()) |e| if (e.value_ptr.* == host and h.session(e.key_ptr.*) == null) {
                self.sessions.removeByPtr(e.key_ptr);
                it = self.sessions.iterator();
                changed = true;
            };
        }
        if (changed) self.gen +%= 1;
    }
};

pub const Input = struct {
    store: *const store.Store,
    place: *const place_mod.Place,
    collapsed: *const Collapsed,
    attention: *const status.Attention,
    /// Show Activity in Tabs and the per-state switches.
    cfg: *const config.Config,
    mode: Mode,
    by: status.By = .priority,
    /// The wall clock, in ms since the epoch: Activity's ages.
    now_ms: i64 = 0,
    query: []const u8 = "",
    /// The forwards this run's children listen on.
    own: []const forwards.Own = &.{},
    /// This computer's hostname, as rex's CLI labels its clients.
    machine: []const u8 = "",
    /// The Disconnected Hosts group is open, which isn't kept.
    paused_open: bool = false,
    /// The hosts the footer's menu leaves in.
    hosts: HostFilter = .all,
    /// The desktop allows animation (GTK's gtk-enable-animations): a toolkit
    /// fact the window reads when it asks, never stored.
    motion: bool = true,
};

/// Which hosts the sidebar lists, as the footer's menu sets it: all of
/// them, those that are up, or the chosen ones, by key.
pub const HostFilter = union(enum) { all, online, chosen: []const store.HostKey };

/// What the footer's menu picks.
pub const HostPick = union(enum) { all, online, host: store.HostKey };

/// The filter after a pick. All Hosts and Online Hosts each replace it;
/// picking a host while either is ticked chooses that host alone, picking
/// another adds it, picking a chosen one takes it away, and taking away the
/// last goes back to All Hosts. The chosen keys are in
/// `a`; the caller frees the old filter with `freeFilter`.
pub fn pickHost(now: HostFilter, a: std.mem.Allocator, choice: HostPick) !HostFilter {
    const host = switch (choice) {
        .all => return .all,
        .online => return .online,
        .host => |host| host,
    };
    var keys: std.ArrayList(store.HostKey) = .empty;
    errdefer keys.deinit(a);
    if (now == .chosen) try keys.appendSlice(a, now.chosen);
    if (std.mem.indexOfScalar(store.HostKey, keys.items, host)) |i| _ = keys.orderedRemove(i) else try keys.append(a, host);
    if (keys.items.len == 0) {
        keys.deinit(a);
        return .all;
    }
    return .{ .chosen = try keys.toOwnedSlice(a) };
}

pub fn freeFilter(a: std.mem.Allocator, f: HostFilter) void {
    if (f == .chosen) a.free(f.chosen);
}

/// What prefs.json kept, in `a`: a choice whose keys are all empty is
/// All Hosts.
pub fn loadFilter(a: std.mem.Allocator, s: *store.Store, kept: prefs.HostFilter) !HostFilter {
    const texts = switch (kept) {
        .all => return .all,
        .online => return .online,
        .chosen => |texts| texts,
    };
    var keys: std.ArrayList(store.HostKey) = .empty;
    errdefer keys.deinit(a);
    for (texts) |text| if (try s.keyOf(text)) |host| try keys.append(a, host);
    if (keys.items.len == 0) {
        keys.deinit(a);
        return .all;
    }
    return .{ .chosen = try keys.toOwnedSlice(a) };
}

/// The filter as prefs.json keeps it, in `arena`: a run key is left out.
pub fn keptFilter(arena: std.mem.Allocator, s: *const store.Store, f: HostFilter) !prefs.HostFilter {
    return switch (f) {
        .all => .all,
        .online => .online,
        .chosen => |keys| blk: {
            var texts: std.ArrayList([]const u8) = .empty;
            for (keys) |host| try texts.append(arena, s.keptText(host) orelse continue);
            break :blk .{ .chosen = texts.items };
        },
    };
}

/// A host removed leaves the choice; the last to go leaves All Hosts.
pub fn dropChosen(a: std.mem.Allocator, f: *HostFilter, host: store.HostKey) void {
    if (f.* != .chosen or std.mem.indexOfScalar(store.HostKey, f.chosen, host) == null) return;
    const next = pickHost(f.*, a, .{ .host = host }) catch return;
    freeFilter(a, f.*);
    f.* = next;
}

fn shows(f: HostFilter, h: *const store.Host) bool {
    return switch (f) {
        .all => true,
        .online => h.conn == .up,
        .chosen => |keys| if (h.key) |host| std.mem.indexOfScalar(store.HostKey, keys, host) != null else false,
    };
}

/// A host the sidebar lists: one that has connected, or rests disconnected
/// (Rex.app lists no host that never connected), and that
/// the footer's menu leaves in.
fn lists(in: Input, h: *const store.Host) bool {
    return listable(h) and shows(in.hosts, h);
}

/// A host that has connected or rests disconnected: one the sidebar and the
/// footer's menu can list.
fn listable(h: *const store.Host) bool {
    return h.known() or h.conn == .paused;
}

/// The footer's menu: All Hosts and Online Hosts, then each
/// host that has connected or rests disconnected, in the sidebar's order,
/// with its icon, ticked where the filter holds it. A host item's index is
/// its place among those hosts, `filterHost` names it; the names are written
/// in `text`, and the hosts beyond the menu's room are left off.
pub fn filterMenu(buf: *[actions.max_menu]actions.MenuItem, text: []u8, s: *const store.Store, f: HostFilter) []const actions.MenuItem {
    var fba = std.heap.FixedBufferAllocator.init(text);
    buf[0] = .{ .do = .hosts_all, .label = "All Hosts", .icon = "network-workgroup-symbolic", .ticked = f == .all };
    buf[1] = .{ .do = .hosts_online, .label = "Online Hosts", .icon = "network-transmit-receive-symbolic", .ticked = f == .online };
    var n: usize = 2;
    var i: u8 = 0;
    for (s.hosts.items) |h| {
        if (!listable(h)) continue;
        defer i += 1;
        if (n == buf.len) continue;
        buf[n] = .{ .do = .{ .host_pick = i }, .label = fba.allocator().dupe(u8, hosts.shownName(h)) catch "", .ticked = f == .chosen and shows(f, h), .icon = hosts.iconOf(h), .section = 1 };
        n += 1;
    }
    return buf[0..n];
}

pub fn filterHost(s: *const store.Store, i: u8) ?*store.Host {
    var n: u8 = 0;
    for (s.hosts.items) |h| {
        if (!listable(h)) continue;
        if (n == i) return h;
        n += 1;
    }
    return null;
}

/// Whose a session's tunnel block is: what lists it, opens its palette and
/// closes it. `machine`: this computer's hostname.
pub fn standing(h: *const store.Host, s: api.SessionId, b: *const api.ListedBlock, own: []const forwards.Own, machine: []const u8) forwards.Standing {
    const f = if (b.block_id) |id| h.factsOf(id) else null;
    const info: ?*const api.TunnelInfo = if (f) |held| if (held.tunnel) |*t| t else null else null;
    const here = if (info) |i| if (i.last_owner) |last| !h.clients_known or h.clients.contains(last) else false else false;
    const carrier = b.owner orelse if (info) |i| i.last_owner else null;
    const label = if (carrier) |id| h.clients.get(id) else null;
    return forwards.standing(.{ .host = if (h.key) |k| h.store.keyText(k) else "", .session = s, .owner = b.owner, .info = info, .last_owner_here = here, .from_here = if (label) |l| std.mem.eql(u8, l, machine) else false }, own);
}

/// A forward as the sidebar and Settings › Remote Hosts list it: the block
/// that carries it, what to call it, and whether this desk's own child holds
/// it (else no client relays it).
pub const Forward = struct { target: Target, title: []const u8, mine: bool, session: []const u8, host: []const u8 };

fn forwardOf(arena: std.mem.Allocator, h: *store.Host, sess: api.SessionId, b: *const api.ListedBlock, own: []const forwards.Own, machine: []const u8) !?Forward {
    const id = b.block_id orelse return null;
    const st = standing(h, sess, b, own, machine);
    if (st == .hidden) return null;
    const f = h.factsOf(id) orelse &store.Facts{};
    var route_buf: [256]u8 = undefined;
    const route = if (f.tunnel) |t| forwards.route(&route_buf, t) else "";
    return .{
        .target = .{ .block = .{ .host = h.handle, .session = sess, .block = id } },
        .title = try arena.dupe(u8, firstOf(&.{ route, b.label, "Detached pane" })),
        .mine = st == .mine,
        .session = "",
        .host = try arena.dupe(u8, hosts.shownName(h)),
    };
}

/// Every forward on the hosts that are up, host by host and session by session, as the sidebar lists them.
pub fn forwardList(arena: std.mem.Allocator, s: *const store.Store, own: []const forwards.Own, machine: []const u8) ![]const Forward {
    var out: std.ArrayList(Forward) = .empty;
    for (s.hosts.items) |h| {
        if (h.conn == .paused) continue;
        for (h.sessions.items) |sess| for (h.listedBlocks(sess.id)) |b| {
            if (!b.detached() or b.kind() != .tunnel) continue;
            var fw = (try forwardOf(arena, h, sess.id, &b, own, machine)) orelse continue;
            fw.session = try arena.dupe(u8, sess.label);
            try out.append(arena, fw);
        };
    }
    return out.items;
}

/// The list the sidebar shows: the mode's rows, those the query keeps, and
/// Go to Tab's numbers on the tab rows that are left.
pub fn build(arena: std.mem.Allocator, in: Input) !List {
    var out: std.ArrayList(Row) = .empty;
    switch (in.mode) {
        .tabs => try tabs(arena, &out, in),
        .activity => try activity(arena, &out, in),
    }
    const kept = try keep(arena, out.items, in.query);
    number(kept);
    const listed = if (in.store.ownHost()) |own| own.first_listed else false;
    return .{ .columns = .{ .second = in.mode == .activity, .drag = in.mode == .tabs }, .rows = kept, .scope = if (in.mode == .tabs and listed) scopeOf(in) else null };
}

fn number(list: []Row) void {
    var n: u4 = 0;
    for (list) |*row| if (goesTo(row)) {
        if (n == 9) break;
        n += 1;
        row.ordinal = n;
    };
}

pub fn bar(arena: std.mem.Allocator, in: Input) !List {
    var out: std.ArrayList(Row) = .empty;
    const h = in.place.pageHost(in.store) orelse return .{};
    var host = try hostRow(arena, h, false);
    if (host.dot == .none) for (try sessionPicks(arena, in)) |p| if (p.dot and !p.shown) {
        host.dot = .unseen;
    };
    try out.append(arena, host);
    for (h.sessions.items) |sess| if (in.place.isShown(h.key, sess.id)) {
        try out.append(arena, try sessionRow(arena, h, sess, true, false));
        if (h.view(sess.id)) |view| try tabRows(arena, &out, in, h, sess.id, view, true);
    };
    number(out.items);
    return .{ .columns = .{ .drag = true }, .rows = out.items, .scope = if (in.place.session) |s| std.hash.Wyhash.hash(0, &s.uuid) else null };
}

fn scopeOf(in: Input) u64 {
    var hasher = std.hash.Wyhash.init(0);
    std.hash.autoHashStrat(&hasher, .{ in.query, in.hosts }, .Deep);
    return hasher.final();
}

/// The rows Go to Tab counts, in the order the sidebar shows them: every
/// tab row of every host and session. `build` numbers the first nine and
/// `numbered` walks the same rows, so a digit can't name a row the chord
/// doesn't reach.
fn goesTo(row: *const Row) bool {
    return row.key.kind == .tab;
}

/// The nth row Go to Tab counts, from 1, counted on past nine.
pub fn numbered(list: List, n: u32) ?*const Row {
    var count: u32 = 0;
    for (list.rows) |*row| if (goesTo(row)) {
        count += 1;
        if (count == n) return row;
    };
    return null;
}

/// The row Go to Tab's `n` names. Activity numbers no row, so while it shows,
/// the jump counts the tabs list built under the same query.
pub fn goTo(arena: std.mem.Allocator, shown: List, in: Input, n: u32) !?*const Row {
    if (shown.columns.drag) return numbered(shown, n);
    var tabs_in = in;
    tabs_in.mode = .tabs;
    return numbered(try build(arena, tabs_in), n);
}

pub fn revealed(last: *?Key, list: List) ?Key {
    const now: ?Key = for (list.rows) |row| {
        if (row.shown and (row.key.kind == .tab or row.key.kind == .item)) break row.key;
    } else null;
    defer last.* = now;
    const key = now orelse return null;
    if (last.*) |held| if (std.meta.eql(held, key)) return null;
    return key;
}

/// The row Enter in the filter goes to: the first that leads to a tab or
/// a block.
pub fn pick(list: List) ?*const Row {
    for (list.rows) |*row| switch (row.target) {
        .tab, .block => return row,
        .none, .host, .session => {},
    };
    return null;
}

pub const Drop = union(enum) {
    move_window: struct { host: store.HostHandle, session: api.SessionId, window: api.WindowId, before: ?api.WindowId },
    transfer: struct { host: store.HostHandle, from: api.SessionId, to: api.SessionId, window: api.WindowId, before: ?api.WindowId },
    move_session: struct { host: store.HostHandle, session: api.SessionId, before: ?api.SessionId },
};

/// Whether the row can be picked up: a tab or a session heading of the tabs
/// list whose host is up. Activity, detached blocks, forwards, hosts and
/// notes take no part.
pub fn draggable(list: List, key: Key) bool {
    if (!list.columns.drag) return false;
    const row = find(list, key) orelse return false;
    return !row.stale and switch (row.target) {
        .tab, .session => true,
        .none, .host, .block => false,
    };
}

/// Where dropping `dragged` on `over` lands, above it or, with `below`,
/// below it; null where it can't, or where it would change nothing. The
/// order a drop is placed by is rex's, from the row's target, not the
/// list's, which a filter or a fold thins.
pub fn drop(st: *const store.Store, list: List, dragged: Key, over: Key, below: bool) ?Drop {
    if (!draggable(list, dragged)) return null;
    const from = find(list, dragged).?;
    const to = find(list, over) orelse return null;
    switch (from.target) {
        .tab => |t| switch (to.target) {
            .tab => |o| {
                if (o.host != t.host) return null;
                const h = st.host(t.host) orelse return null;
                const windows = (h.view(o.session) orelse return null).windowList();
                const at = (h.view(o.session) orelse return null).windowIndex(o.window) orelse return null;
                const next: ?api.WindowId = if (at + 1 < windows.len) windows[at + 1].window_id else null;
                return placed(h, t, o.session, if (below) next else o.window);
            },
            .session => |o| {
                if (o.host != t.host) return null;
                const h = st.host(t.host) orelse return null;
                const windows = (h.view(o.session) orelse return null).windowList();
                return placed(h, t, o.session, if (windows.len > 0) windows[0].window_id else null);
            },
            .none, .host, .block => return null,
        },
        .session => |s| {
            const o = switch (to.target) {
                .session => |held| held,
                .none, .host, .tab, .block => return null,
            };
            if (o.host != s.host or o.session.eql(s.session)) return null;
            const h = st.host(s.host) orelse return null;
            const sessions = h.sessions.items;
            const at = h.sessionIndex(o.session) orelse return null;
            const own = h.sessionIndex(s.session) orelse return null;
            const before: ?api.SessionId = if (below) (if (at + 1 < sessions.len) sessions[at + 1].id else null) else o.session;
            // Already just before the place it is going to: nothing moves.
            if (before) |b| {
                if (b.eql(s.session) or (own + 1 < sessions.len and sessions[own + 1].id.eql(b))) return null;
            } else if (own + 1 == sessions.len) return null;
            return .{ .move_session = .{ .host = h.handle, .session = s.session, .before = before } };
        },
        .none, .host, .block => return null,
    }
}

/// A tab put in `to`, before `before` or last: a move within its session,
/// null where it stays, else a transfer.
fn placed(host: *store.Host, t: anytype, to: api.SessionId, before: ?api.WindowId) ?Drop {
    if (!t.session.eql(to)) return .{ .transfer = .{ .host = host.handle, .from = t.session, .to = to, .window = t.window, .before = before } };
    const view = host.view(to) orelse return null;
    const windows = view.windowList();
    const i = view.windowIndex(t.window) orelse return null;
    if (before) |b| {
        if (b.eql(t.window) or (i + 1 < windows.len and windows[i + 1].window_id != null and windows[i + 1].window_id.?.eql(b))) return null;
    } else if (i + 1 == windows.len) return null;
    return .{ .move_window = .{ .host = host.handle, .session = to, .window = t.window, .before = before } };
}

/// A row of Change Session's list: a session of a host that is up, in the
/// sidebar's order across every host, ticked when shown, with the dot when
/// it needs attention. Neither the filter nor a collapse hides one.
pub const SessionPick = struct { host: *store.Host, session: api.SessionId, label: []const u8, shown: bool, dot: bool };

pub fn sessionPicks(arena: std.mem.Allocator, in: Input) ![]SessionPick {
    var out: std.ArrayList(SessionPick) = .empty;
    for (in.store.hosts.items) |h| if (h.isUp()) for (h.sessions.items) |s| try out.append(arena, .{
        .host = h,
        .session = s.id,
        .label = s.label,
        .shown = in.place.isShown(h.key, s.id),
        .dot = in.attention.sessionNeeds(h, s.id),
    });
    return out.items;
}

/// A session as the palette's lists show it: under its host's heading, with
/// the host's icon and New Session, found by the host's name too.
fn sessionItem(arena: std.mem.Allocator, p: SessionPick) !palette.Item {
    return .{ .title = p.label, .words = try std.fmt.allocPrint(arena, "{s} {s}", .{ p.host.name, hosts.shownName(p.host) }), .head = hosts.shownName(p.host), .head_icon = hosts.iconOf(p.host), .adds = true, .dot = p.dot, .group = .sessions };
}

/// Next or Previous Session: the pick after or before the shown one,
/// wrapping; the first or last when none is shown.
pub fn stepSession(picks: []const SessionPick, forward: bool) ?SessionPick {
    const n = picks.len;
    if (n == 0) return null;
    const i = for (picks, 0..) |p, i| {
        if (p.shown) break i;
    } else return picks[if (forward) 0 else n - 1];
    return picks[if (forward) (i + 1) % n else (i + n - 1) % n];
}

/// What Return on a row of a palette list does.
pub const Pick = union(enum) {
    go: Target,
    action: actions.Action,
    server: []const u8,
    /// A host action's pick: does that action to the host.
    host: store.HostHandle,
    /// New Session on Host…'s pick: makes a session on the host.
    new_session: store.HostHandle,
    setting: settings.Pick,
};

/// A palette list: its items, what Return on each does, and whether each
/// is ticked, from the first item for as many as can be.
pub const Picks = struct { items: []const palette.Item, targets: []const Pick, ticks: []const bool = &.{} };

/// A row the palette's lists draw from, under its headings: the host, with
/// its icon, or the group above it, and the session.
const Walked = struct { row: *const Row, head: []const u8, icon: [:0]const u8, sub: []const u8 };

/// One of the sidebar's lists as the palette's lists walk it: every host,
/// whatever the footer's filter leaves, nothing collapsed, no query,
/// Activity by priority, and no stale row.
fn walk(arena: std.mem.Allocator, in: Input, mode: Mode) ![]Walked {
    const open: Collapsed = .{};
    var all = in;
    all.collapsed = &open;
    all.query = "";
    all.hosts = .all;
    all.by = .priority;
    all.mode = mode;
    var out: std.ArrayList(Walked) = .empty;
    var head: []const u8 = "";
    var icon: [:0]const u8 = "";
    var sub: []const u8 = "";
    for ((try build(arena, all)).rows) |*row| {
        switch (row.key.kind) {
            .host, .group => {
                head = row.title;
                icon = if (row.lead == .host) row.lead.host.icon else "";
                sub = "";
            },
            .session => sub = row.title,
            else => {},
        }
        if (!row.stale) try out.append(arena, .{ .row = row, .head = head, .icon = icon, .sub = sub });
    }
    return out.items;
}

/// Go to Anything's lists: Sessions, Blocks and
/// Activity, each item with the target Return shows and whether it's shown.
pub fn anything(arena: std.mem.Allocator, in: Input) !Picks {
    var items: std.ArrayList(palette.Item) = .empty;
    var targets: std.ArrayList(Pick) = .empty;
    var ticks: std.ArrayList(bool) = .empty;
    var buf: [64]u8 = undefined;
    for (try sessionPicks(arena, in)) |p| {
        const v = p.host.view(p.session);
        const brief = status.brief(&buf, p.host, if (v) |held| held.windowList() else &.{}, in.now_ms);
        var it = try sessionItem(arena, p);
        it.chord = try arena.dupe(u8, brief);
        try items.append(arena, it);
        try targets.append(arena, .{ .go = .{ .session = .{ .host = p.host.handle, .session = p.session } } });
        try ticks.append(arena, p.shown);
    }
    // Blocks and Activity: the sidebar's two lists.
    for ([_]Mode{ .tabs, .activity }, [_]u2{ 1, 2 }) |mode, segment| {
        for (try walk(arena, in, mode)) |at| switch (at.row.key.kind) {
            .tab, .item, .detached, .forward => {
                const row = at.row;
                const host, const s, const window_id = switch (row.target) {
                    .tab => |t| .{ t.host, t.session, t.window },
                    .block => |b| .{ b.host, b.session, null },
                    else => continue,
                };
                const h = in.store.host(host).?;
                const w = if (window_id) |id| if (h.view(s)) |v| v.window(id) else null else null;
                var words: std.ArrayList(u8) = .empty;
                try words.print(arena, "{s} {s} {s}", .{ h.name, hosts.shownName(h), if (h.session(s)) |held| held.label else "" });
                try words.appendSlice(arena, row.also);
                const pane = if (row.target == .tab) row.target.tab.block else null;
                if (w) |win| for (win.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (h.factsOf(id)) |f| {
                    if (pane != null and !pane.?.eql(id)) continue;
                    const set = title.termTitle(f, in.cfg.titles.prefer_generated);
                    if (set.len > 0) try words.print(arena, " {s}", .{set});
                };
                const blocks = mode == .tabs;
                try items.append(arena, .{
                    .title = row.title,
                    .dim = if (blocks) row.dim else row.second,
                    .icon = if (row.lead == .icons) row.lead.icons.names[0] else "",
                    .dot = row.dot == .unseen,
                    .words = words.items,
                    .chord = if (!blocks) row.age else if (w) |win| try arena.dupe(u8, status.brief(&buf, h, win[0..1], in.now_ms)) else "",
                    .segment = segment,
                    .group = .tabs,
                    .head = at.head,
                    .head_icon = at.icon,
                    .sub = at.sub,
                    .adds = blocks,
                });
                try targets.append(arena, .{ .go = row.target });
                try ticks.append(arena, row.shown);
            },
            else => {},
        };
    }
    return .{ .items = items.items, .targets = targets.items, .ticks = ticks.items };
}

pub fn root(arena: std.mem.Allocator, in: Input, shown: actions.Ctx, km: *const keymap.Keymap) !Picks {
    var items: std.ArrayList(palette.Item) = .empty;
    var targets: std.ArrayList(Pick) = .empty;
    for (try walk(arena, in, .tabs)) |at| {
        const row = at.row;
        const h = in.store.host(switch (row.target) {
            .session => |s| s.host,
            .tab => |t| t.host,
            else => continue,
        }).?;
        try items.append(arena, switch (row.target) {
            .session => .{ .title = row.title, .detail = hosts.shownName(h), .words = try std.fmt.allocPrint(arena, "{s} {s}", .{ h.name, hosts.shownName(h) }), .group = .sessions, .head = "Sessions" },
            .tab => .{ .title = row.title, .detail = try std.fmt.allocPrint(arena, "{s} \u{203a} {s}", .{ hosts.shownName(h), at.sub }), .words = try std.mem.concat(arena, u8, &.{ row.dim, row.also }), .group = .tabs, .head = "Tabs", .icon = if (row.lead == .icons) row.lead.icons.names[0] else "" },
            else => unreachable,
        });
        try targets.append(arena, .{ .go = row.target });
    }
    for (actions.table) |spec| {
        if (spec.action == .palette_toggle or spec.hidden or actions.under(in.cfg.sidebar.layout, spec.action) == null or !spec.needs.listed(shown) or (shown.theirs and actions.personal(spec.action))) continue;
        const words = try std.fmt.allocPrint(arena, "{s} {s}", .{ spec.keywords, spec.name });
        try items.append(arena, .{ .title = spec.title, .words = words, .detail = spec.description, .chord = try chordIn(arena, km, spec.name), .opens = spec.opens, .head = if (std.mem.eql(u8, spec.category, "Pane")) "Pane" else "" });
        try targets.append(arena, .{ .action = spec.action });
    }
    const creator = if (in.place.host) |key| if (in.store.hostByKey(key)) |h| h.creatorTitle(arena, shown.focused_creator orelse "") else "" else "";
    for (km.server_actions) |sa| {
        if (sa.title.len == 0 or sa.no_palette or (std.mem.indexOfScalar(u8, sa.name, '.') != null and (!keymap.Keymap.ofFocused(sa.name, shown) or keymap.requiresArgs(sa)))) continue;
        const words = try std.fmt.allocPrint(arena, "{s} {s}", .{ sa.keywords, sa.name });
        const head = if (std.mem.eql(u8, sa.category, "Pane")) "Pane" else if (sa.category.len == 0 and keymap.Keymap.ofFocused(sa.name, shown)) creator else "";
        try items.append(arena, .{ .title = sa.title, .words = words, .detail = sa.description, .chord = try chordIn(arena, km, sa.name), .head = head });
        try targets.append(arena, .{ .server = sa.name });
    }
    if (!shown.theirs) {
        const listed = try settings.commands(arena, in.cfg);
        try items.appendSlice(arena, listed.items);
        try targets.appendSlice(arena, listed.targets);
    }
    for (items.items) |*it| if (it.head.len == 0) {
        it.head = "Commands";
    };
    return .{ .items = items.items, .targets = targets.items };
}

fn chordIn(arena: std.mem.Allocator, km: *const keymap.Keymap, action: []const u8) ![]const u8 {
    return km.chordOf(action, try arena.alloc(u8, 48));
}

pub fn hostPick(arena: std.mem.Allocator, s: *const store.Store, action: actions.Action) !Picks {
    return hostList(arena, try hosts.candidates(arena, s, action), .host);
}

pub fn audioPick(arena: std.mem.Allocator, lines: *audio.Lines, flavor: audio.Flavor) !Picks {
    var offering: std.ArrayList(*store.Host) = .empty;
    var ticks: std.ArrayList(bool) = .empty;
    for (lines.store.hosts.items) |h| if (lines.item(h, flavor)) |on| {
        try offering.append(arena, h);
        try ticks.append(arena, on);
    };
    var picks = try hostList(arena, offering.items, .host);
    picks.ticks = ticks.items;
    return picks;
}

/// New Session on Host…'s pick, a session action's and no host action's
/// (the Session list in rex's docs): the hosts that are up.
pub fn upHosts(arena: std.mem.Allocator, s: *const store.Store) !Picks {
    var up: std.ArrayList(*store.Host) = .empty;
    for (s.hosts.items) |h| if (h.isUp()) try up.append(arena, h);
    return hostList(arena, up.items, .new_session);
}

/// Hosts in the sidebar's order, each by the name it shows, Return doing
/// `does` to it.
fn hostList(arena: std.mem.Allocator, list: []const *store.Host, comptime does: std.meta.Tag(Pick)) !Picks {
    const items = try arena.alloc(palette.Item, list.len);
    const targets = try arena.alloc(Pick, list.len);
    for (list, items, targets) |h, *it, *t| {
        it.* = .{ .title = hosts.shownName(h) };
        t.* = @unionInit(Pick, @tagName(does), h.handle);
    }
    return .{ .items = items, .targets = targets };
}

/// Change Session…: the session picks under their hosts'
/// headings, each with its icon and New Session, the shown one ticked and
/// those needing attention dotted, then, under no heading, New Session and
/// New Session on Host… with their chords.
pub fn sessionList(arena: std.mem.Allocator, in: Input, km: *const keymap.Keymap) !Picks {
    const picks = try sessionPicks(arena, in);
    var items: std.ArrayList(palette.Item) = .empty;
    var targets: std.ArrayList(Pick) = .empty;
    const ticks = try arena.alloc(bool, picks.len);
    for (picks, ticks) |p, *tick| {
        try items.append(arena, try sessionItem(arena, p));
        try targets.append(arena, .{ .go = .{ .session = .{ .host = p.host.handle, .session = p.session } } });
        tick.* = p.shown;
    }
    for ([_]actions.Action{ .session_new, .session_new_on_host }) |action| {
        const spec = actions.spec(action);
        try items.append(arena, .{ .title = spec.title, .chord = try chordIn(arena, km, spec.name), .opens = spec.opens });
        try targets.append(arena, .{ .action = action });
    }
    return .{ .items = items.items, .targets = targets.items, .ticks = ticks };
}

pub fn tabList(arena: std.mem.Allocator, h: *const store.Host, s: api.SessionId, moving_from: ?api.WindowId, prefer_generated: bool) !Picks {
    var items: std.ArrayList(palette.Item) = .empty;
    var targets: std.ArrayList(Pick) = .empty;
    for ([_]bool{ true, false }) |own| for (h.sessions.items) |session| {
        if (session.id.eql(s) != own or (!own and moving_from == null)) continue;
        const v = h.view(session.id) orelse continue;
        const head = if (moving_from != null and h.sessions.items.len > 1) session.label else "";
        for (v.windowList()) |*w| {
            const id = w.window_id orelse continue;
            if (moving_from) |held| if (held.eql(id)) continue;
            var buf: title.Buf = undefined;
            const shown = title.tab(w, if (w.focused_block_id) |b| h.factsOf(b) else null, prefer_generated, &buf);
            try items.append(arena, .{ .title = try arena.dupe(u8, shown), .words = try std.mem.concat(arena, u8, &.{ head, try alsoNamed(arena, h, w, null, "") }), .head = head });
            try targets.append(arena, .{ .go = .{ .tab = .{ .host = h.handle, .session = session.id, .window = id } } });
        }
    };
    return .{ .items = items.items, .targets = targets.items };
}

pub fn find(list: List, key: Key) ?*const Row {
    for (list.rows) |*row| if (std.meta.eql(row.key, key)) return row;
    return null;
}

pub fn ofTab(list: List, tab: api.WindowId) ?*const Row {
    for (list.rows) |*row| if (row.target == .tab and row.target.tab.window.eql(tab)) return row;
    return null;
}

/// A host row's identity: the host's key, or until that is known its
/// handle, which no other host has.
pub fn hostKey(h: *const store.Host) Key {
    var id: [16]u8 = @splat(0);
    if (h.key) |k| {
        std.mem.writeInt(u32, id[0..4], @backingInt(k), .little);
    } else {
        id[4] = 1;
        std.mem.writeInt(u32, id[8..12], @backingInt(h.handle), .little);
    }
    return .{ .kind = .host, .id = id };
}

/// A listed entry nom can't dial, by its id in the own host's list.
pub fn refusedKey(listed_id: []const u8) Key {
    var id: [16]u8 = undefined;
    std.mem.writeInt(u64, id[0..8], std.hash.Wyhash.hash(3, listed_id), .little);
    std.mem.writeInt(u64, id[8..16], std.hash.Wyhash.hash(4, listed_id), .little);
    return .{ .kind = .host, .id = id };
}

fn tabs(arena: std.mem.Allocator, out: *std.ArrayList(Row), in: Input) !void {
    // A query lists collapsed hosts and sessions as if open, so no match
    // hides.
    const folds = in.query.len == 0;
    var paused: usize = 0;
    for (in.store.hosts.items) |h| {
        if (!lists(in, h)) continue;
        // A disconnected host waits in the group after the others.
        if (h.conn == .paused) {
            paused += 1;
            continue;
        }
        const host_closed = if (h.key) |k| in.collapsed.hosts.contains(k) else false;
        try out.append(arena, try hostRow(arena, h, host_closed));
        const stale = h.conn != .up;
        if (host_closed and folds) continue;
        for (h.sessions.items) |sess| {
            const shown = in.place.isShown(h.key, sess.id);
            const closed = in.collapsed.sessions.contains(sess.id);
            try out.append(arena, try sessionRow(arena, h, sess, shown, closed));
            if (closed and folds) continue;
            const view = h.view(sess.id) orelse continue;
            try tabRows(arena, out, in, h, sess.id, view, shown);
            for (h.listedBlocks(sess.id)) |b| {
                const id = b.block_id orelse continue;
                if (!b.detached() or b.kind() == .audio) continue;
                const f = h.factsOf(id) orelse &store.Facts{};
                const target: Target = .{ .block = .{ .host = h.handle, .session = sess.id, .block = id } };
                if (b.kind() == .tunnel) {
                    const fw = (try forwardOf(arena, h, sess.id, &b, in.own, in.machine)) orelse continue;
                    try out.append(arena, .{
                        .key = .{ .kind = .forward, .id = id.uuid },
                        .target = fw.target,
                        .lead = iconLead(in, "network-transmit-receive-symbolic", .plain),
                        .title = fw.title,
                        .dim = if (fw.mine) "forward" else "no client relays it",
                        .stale = stale,
                    });
                    continue;
                }
                try out.append(arena, .{
                    .key = .{ .kind = .detached, .id = id.uuid },
                    .target = target,
                    .lead = iconLead(in, title.paneIcon(f), title.tileFor(title.paneTile(f), in.cfg.sidebar, true, false)),
                    .title = try arena.dupe(u8, firstOf(&.{ title.termTitle(f, in.cfg.titles.prefer_generated), title.displayName(f.process), b.label, "Detached pane" })),
                    .dim = "detached",
                    .stale = stale,
                });
            }
        }
    }
    // A listed entry nom can't dial is no host the footer's menu names.
    if (in.hosts == .all) for (in.store.refused.items) |r| try out.append(arena, .{
        .key = refusedKey(r.listed_id),
        .lead = .{ .host = .{ .mark = .failed, .icon = hosts.icon("") } },
        .title = try arena.dupe(u8, r.label),
        .dim = "not dialled",
        .trouble = true,
    });
    if (paused == 0) return;
    const open = in.paused_open or !folds;
    try out.append(arena, .{
        .key = host_group_key,
        .title = try std.fmt.allocPrint(arena, "{d} Disconnected Host{s}", .{ paused, if (paused == 1) "" else "s" }),
        .fold = if (open) .open else .closed,
    });
    if (!open) return;
    for (in.store.hosts.items) |h| if (h.conn == .paused and lists(in, h)) try out.append(arena, .{
        .key = hostKey(h),
        .target = .{ .host = h.handle },
        .lead = hostLead(h),
        .title = try arena.dupe(u8, h.name),
        .menu = .host,
        .stale = true,
    });
}

/// The row after the connected hosts that counts the disconnected ones.
pub const host_group_key: Key = .{ .kind = .host_group, .id = @splat(0) };

fn hostRow(arena: std.mem.Allocator, h: *const store.Host, closed: bool) !Row {
    return .{
        .key = hostKey(h),
        .target = .{ .host = h.handle },
        .lead = hostLead(h),
        .dot = if (h.question != null) .asking else .none,
        .title = try arena.dupe(u8, hosts.shownName(h)),
        .pill = hosts.pillOf(h),
        .trouble = h.waits() or h.conn == .down,
        .menu = .host,
        .fold = if (closed) .closed else .open,
    };
}

fn sessionRow(arena: std.mem.Allocator, h: *const store.Host, sess: anytype, shown: bool, closed: bool) !Row {
    return .{
        .key = .{ .kind = .session, .id = sess.id.uuid },
        .target = .{ .session = .{ .host = h.handle, .session = sess.id } },
        .title = try arena.dupe(u8, sess.label),
        .shown = shown,
        .menu = .session,
        .stale = h.conn != .up,
        .fold = if (closed) .closed else .open,
        .add = true,
    };
}

fn tabRows(arena: std.mem.Allocator, out: *std.ArrayList(Row), in: Input, h: *store.Host, session: api.SessionId, view: *const api.View, shown: bool) !void {
    const shown_tab = if (shown) in.place.tab(view) else null;
    for (view.windowList()) |*w| {
        const wid = w.window_id orelse continue;
        var row = try tabRow(arena, h, w, in, shown_tab != null and shown_tab.?.eql(wid), .{ .kind = .tab, .id = wid.uuid }, .{ .tab = .{ .host = h.handle, .session = session, .window = wid } });
        row.menu = .tab;
        try out.append(arena, row);
    }
}

fn hostLead(h: *const store.Host) Lead {
    return .{ .host = .{ .mark = if (h.question != null) .icon else markOf(hosts.stage(h)), .icon = hosts.iconOf(h) } };
}

fn markOf(stage: hosts.Stage) Mark {
    return switch (stage) {
        .up, .paused => .icon,
        .connecting, .reconnecting => .dialling,
        .failed => .failed,
    };
}

fn activity(arena: std.mem.Allocator, out: *std.ArrayList(Row), in: Input) !void {
    const all = try in.attention.activity(arena, in.store, &in.cfg.notifications, in.now_ms);
    var kept: std.ArrayList(status.Item) = .empty;
    for (all) |it| if (shows(in.hosts, it.host)) try kept.append(arena, it);
    const items = kept.items;
    if (items.len == 0) return out.append(arena, .{ .key = .{ .kind = .note, .id = @splat(0) }, .title = "No Activity", .second = "No processes are reporting activity" });
    if (in.by == .session) return for (in.store.hosts.items) |h| {
        if (!h.isUp() or !shows(in.hosts, h)) continue;
        try out.append(arena, .{ .key = hostKey(h), .lead = hostLead(h), .title = try arena.dupe(u8, hosts.shownName(h)) });
        for (h.sessions.items) |sess| {
            try out.append(arena, .{ .key = .{ .kind = .session, .id = sess.id.uuid }, .target = .{ .session = .{ .host = h.handle, .session = sess.id } }, .title = try arena.dupe(u8, sess.label), .shown = in.place.isShown(h.key, sess.id), .menu = .session });
            for ((h.view(sess.id) orelse continue).windowList()) |w| for (w.layerList()) |l| for (l.blockList()) |b| for (items) |it| if (it.host == h and b.block_id != null and it.block.eql(b.block_id.?)) {
                var row = try item(arena, in, it) orelse continue;
                const msg = try status.plainIn(arena, it.message());
                row.second = if (msg.len > 0) msg else if (it.only_unread) "Unread" else status.label(it.summary);
                row.scrolls_message = msg.len > 0 and mayScroll(in, it);
                try out.append(arena, row);
            };
        }
    };
    for (items, 0..) |it, i| {
        if (i == 0 or items[i - 1].summary != it.summary) {
            var id: [16]u8 = @splat(0);
            id[0] = @backingInt(it.summary);
            try out.append(arena, .{
                .key = .{ .kind = .group, .id = id },
                .title = if (it.summary == .blocked) "Blocked" else status.label(it.summary),
                .dot = if (it.summary == .blocked) .blocked else .none,
            });
        }
        var row = try item(arena, in, it) orelse continue;
        row.second = if (it.host.session(it.session)) |s| try arena.dupe(u8, s.label) else "";
        const msg = try status.plainIn(arena, it.message());
        if (msg.len > 0) {
            row.chip = .{
                .kind = status.waitsFor(it.record.?.kind),
                .msg = msg,
                .shape = if (it.summary == .working) .pill else .box,
            };
            row.scrolls_message = mayScroll(in, it);
        }
        try out.append(arena, row);
    }
}

fn mayScroll(in: Input, it: status.Item) bool {
    return in.motion and (it.summary == .working or in.cfg.notifications.animate);
}

fn item(arena: std.mem.Allocator, in: Input, it: status.Item) !?Row {
    const view = it.host.view(it.session) orelse return null;
    const w = view.window(it.window) orelse return null;
    const facts = it.host.factsOf(it.block);
    const focused = w.focused_block_id != null and w.focused_block_id.?.eql(it.block);
    const shown_tab = if (in.place.isShown(it.host.key, it.session)) in.place.tab(view) else null;
    const shown = focused and shown_tab != null and shown_tab.?.eql(it.window);
    var name_buf: title.Buf = undefined;
    var dir_buf: title.Buf = undefined;
    const name = title.reportParts(w, w.block(it.block) orelse return null, facts, in.cfg.titles.prefer_generated, &name_buf, &dir_buf);
    var row = withStatus(in, .{
        .key = .{ .kind = .item, .id = it.block.uuid },
        .target = .{ .tab = .{ .host = it.host.handle, .session = it.session, .window = it.window, .block = it.block } },
        .lead = iconLead(in, title.paneIcon(facts), title.tileFor(title.paneTile(facts), in.cfg.sidebar, focused, shown)),
        .title = try arena.dupe(u8, name.name),
        .dim = try arena.dupe(u8, name.dir),
        .shown = shown,
        .also = try alsoNamed(arena, it.host, w, it.block, if (title.windowNamed(w)) w.label else ""),
        .menu = .item,
        .closes = true,
        .stale = it.host.conn != .up,
        .muted = in.attention.isMuted(it.host, w),
    }, it.summary, if (it.record) |r| r.progress else if (facts) |f| status.progress(f) else null, it.marked);
    var buf: [16]u8 = undefined;
    if (it.record) |r| if (r.updated_ms != 0) {
        row.age = try arena.dupe(u8, status.age(&buf, in.now_ms, r.updated_ms));
    };
    return row;
}

fn withStatus(in: Input, bare: Row, summary: store.Facts.State, progress: ?u7, marked: bool) Row {
    var row = bare;
    row.hops = !row.stale and in.motion and in.cfg.notifications.animate and (summary == .blocked or summary == .@"error");
    if (summary == .working) row.lead.icons.pie = progress;
    row.dot = switch (summary) {
        .blocked => .blocked,
        .@"error" => .failed,
        .idle, .working, .done => if (marked) .unseen else .none,
    };
    row.rest = if (summary == .working) .working else .none;
    return row;
}

fn iconLead(in: Input, name: [:0]const u8, tile: title.Tile) Lead {
    var lead = Lead.one(name);
    lead.icons.tile[0] = tile;
    lead.icons.n = @min(lead.icons.n, in.cfg.sidebar.tab_icons);
    return lead;
}

fn tabRow(arena: std.mem.Allocator, h: *store.Host, w: *const api.Window, in: Input, shown: bool, key: Key, target: Target) !Row {
    const facts = if (w.focused_block_id) |b| h.factsOf(b) else null;
    var name_buf: title.Buf = undefined;
    var dir_buf: title.Buf = undefined;
    const name = title.tabParts(w, facts, in.cfg.titles.prefer_generated, &name_buf, &dir_buf);
    const ts = status.tabStatus(h, w);
    const summary = if (ts.shows(&in.cfg.notifications)) ts.summary else .idle;
    // The focused pane's icon, then the others' in layer order, duplicates
    // kept, as many as Tab Icon Count allows.
    var lead = iconLead(in, title.paneIcon(facts), title.tileFor(title.paneTile(facts), in.cfg.sidebar, true, shown));
    for (w.layerList()) |l| for (l.blockList()) |b| {
        const id = b.block_id orelse continue;
        if (lead.icons.n >= in.cfg.sidebar.tab_icons or (w.focused_block_id != null and id.eql(w.focused_block_id.?))) continue;
        lead.icons.names[lead.icons.n] = title.paneIcon(h.factsOf(id));
        lead.icons.tile[lead.icons.n] = title.tileFor(title.paneTile(h.factsOf(id)), in.cfg.sidebar, false, shown);
        lead.icons.n += 1;
    };
    var row = withStatus(in, .{
        .key = key,
        .target = target,
        .lead = lead,
        .title = try arena.dupe(u8, name.name),
        .dim = try arena.dupe(u8, name.dir),
        .also = try alsoNamed(arena, h, w, null, ""),
        .shown = shown,
        .closes = true,
        .stale = h.conn != .up,
        .muted = in.attention.isMuted(h, w),
    }, summary, ts.progress, in.attention.marked(h, w));
    if (row.hops and in.query.len == 0) if (status.spoken(h.factsOf(ts.block.?).?, in.now_ms)) |r| {
        row.chip.msg = try status.plainIn(arena, status.words(r));
    };
    return row;
}

fn alsoNamed(arena: std.mem.Allocator, h: *const store.Host, w: *const api.Window, only: ?api.BlockId, tab_name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (tab_name.len > 0) try out.print(arena, " {s}", .{tab_name});
    for (w.layerList()) |l| for (l.blockList()) |*b| if (b.block_id) |id| {
        if (only != null and !only.?.eql(id)) continue;
        if (title.blockNamed(b)) try out.print(arena, " {s}", .{b.label});
        const process = if (h.factsOf(id)) |f| f.process else "";
        if (!std.mem.eql(u8, title.displayName(process), process)) try out.print(arena, " {s}", .{process});
    };
    return out.items;
}

/// The rows a query keeps: each tab-level row whose title, other names, grey
/// text, second line or a heading above it holds the query, and the headings
/// above a kept row.
fn keep(arena: std.mem.Allocator, list: []Row, query: []const u8) ![]Row {
    if (query.len == 0) return list;
    var out: std.ArrayList(Row) = .empty;
    var heads: [2]?Row = .{ null, null };
    var named: [2][]const u8 = .{ "", "" };
    for (list) |row| switch (row.key.kind) {
        .host, .group, .note, .host_group => {
            heads = .{ row, null };
            named = .{ row.title, "" };
        },
        .session => {
            heads[1] = row;
            named[1] = row.title;
        },
        .tab, .item, .detached, .forward => {
            const names = [_][]const u8{ row.title, row.also, row.dim, row.second, named[0], named[1] };
            const hit = for (names) |n| {
                if (std.ascii.findIgnoreCase(n, query) != null) break true;
            } else false;
            if (!hit) continue;
            for (&heads) |*head| if (head.*) |held| {
                var shown = held;
                shown.hit = hitOf(held.title, query);
                try out.append(arena, shown);
                head.* = null;
            };
            var shown = row;
            shown.hit = hitOf(row.title, query);
            try out.append(arena, shown);
        },
    };
    return out.items;
}

/// The first place `query` is in `text`, in either case, which the row's title
/// draws in the accent colour. A match in the grey text or a heading above
/// colours nothing on the row itself.
fn hitOf(text: []const u8, query: []const u8) ?Hit {
    const at = std.ascii.findIgnoreCase(text, query) orelse return null;
    return .{ .start = @intCast(at), .len = @intCast(query.len) };
}

fn firstOf(texts: []const []const u8) []const u8 {
    for (texts) |t| if (t.len > 0) return t;
    return "";
}

const testing = std.testing;
const fixture = @import("fixture.zig");
const test_store = @import("test_store.zig");

fn rowNamed(items: []const palette.Item, wanted: []const u8) ?palette.Item {
    for (items) |it| if (std.mem.eql(u8, it.title, wanted)) return it;
    return null;
}

fn listsTitle(items: []const palette.Item, wanted: []const u8) bool {
    return rowNamed(items, wanted) != null;
}

test "rows: each kind and program status fills its slots, in the tabs list and in Activity" {
    var desk: fixture.Desk = undefined;
    try desk.init();
    defer desk.fx.deinit();
    const box = desk.box;
    const tabs_list = try desk.fx.list(.tabs, "");
    try testing.expectEqual(Columns{ .drag = true }, tabs_list.columns);
    var last: ?Key = null;
    try testing.expectEqual(@as(?Key, fixture.tabKey(2)), revealed(&last, tabs_list));
    try testing.expectEqual(@as(?Key, null), revealed(&last, tabs_list));
    try testing.expectEqual(@as(?Key, null), revealed(&last, .{}));
    try testing.expectEqual(@as(?Key, fixture.tabKey(2)), revealed(&last, tabs_list));
    // The working tab: its focused pane's icon first, then two of its other
    // three panes' in layer order, a repeated icon kept, and the pie in
    // place of the first. The blocked tab's progress draws no pie.
    const stack: Lead = .{ .icons = .{ .names = .{ fixture.neovim_icon, fixture.rust_icon, fixture.build_icon }, .tile = .{ .editor, .build, .build }, .n = 3, .pie = 40 } };
    try fixture.expectRows(&.{
        .{ .key = hostKey(box), .target = .{ .host = box.handle }, .lead = hostLead(box), .title = "This Computer", .menu = .host, .fold = .open },
        .{ .key = .{ .kind = .session, .id = desk.work.uuid }, .target = .{ .session = .{ .host = box.handle, .session = desk.work } }, .title = "work", .shown = true, .menu = .session, .fold = .open, .add = true },
        .{ .key = fixture.tabKey(1), .target = desk.tab(1), .lead = fixture.progLead(fixture.neovim_icon), .title = "editor", .also = " nvim", .ordinal = 1, .menu = .tab, .closes = true },
        .{ .key = fixture.tabKey(2), .target = desk.tab(2), .lead = fixture.progLead(fixture.shell_icon), .title = "zsh", .dim = "~/src", .ordinal = 2, .shown = true, .menu = .tab, .closes = true },
        .{ .key = fixture.tabKey(3), .target = desk.tab(3), .lead = stack, .title = "Neovim", .also = " nvim", .rest = .working, .ordinal = 3, .menu = .tab, .closes = true },
        .{ .key = fixture.tabKey(4), .target = desk.tab(4), .lead = fixture.progLead(fixture.claude_icon), .title = "Fix the build", .also = " lane", .dot = .blocked, .chip = .{ .msg = "Allow edit?" }, .ordinal = 4, .menu = .tab, .closes = true, .hops = true },
        .{ .key = fixture.tabKey(5), .target = desk.tab(5), .lead = fixture.progLead(fixture.build_icon), .title = "make", .dot = .failed, .chip = .{ .msg = "2 tests failed" }, .ordinal = 5, .menu = .tab, .closes = true, .hops = true },
        .{ .key = fixture.tabKey(6), .target = desk.tab(6), .lead = fixture.progLead(fixture.zig_icon), .title = "zig", .dot = .unseen, .ordinal = 6, .menu = .tab, .closes = true },
        .{ .key = fixture.tabKey(7), .target = desk.tab(7), .lead = fixture.progLead(fixture.shell_icon), .title = "htop", .ordinal = 7, .menu = .tab, .closes = true },
        .{ .key = fixture.tabKey(9), .target = desk.tab(9), .lead = fixture.progLead(fixture.pager_icon), .title = "less", .dot = .unseen, .ordinal = 8, .menu = .tab, .closes = true, .muted = true },
        .{ .key = .{ .kind = .detached, .id = api.testId(api.BlockId, 20).uuid }, .target = desk.detached(20), .lead = fixture.progLead(fixture.shell_icon), .title = "build log", .dim = "detached" },
        .{ .key = .{ .kind = .forward, .id = api.testId(api.BlockId, 21).uuid }, .target = desk.detached(21), .lead = .one(fixture.forward_icon), .title = "127.0.0.1:41183 \u{2192} db:5432", .dim = "forward" },
        .{ .key = .{ .kind = .forward, .id = api.testId(api.BlockId, 22).uuid }, .target = desk.detached(22), .lead = .one(fixture.forward_icon), .title = "fwd -L 127.0.0.1:0:db:5432", .dim = "no client relays it" },
        .{ .key = .{ .kind = .forward, .id = api.testId(api.BlockId, 25).uuid }, .target = desk.detached(25), .lead = .one(fixture.forward_icon), .title = "127.0.0.1:50025 \u{2192} db:6379", .dim = "no client relays it" },
        .{ .key = .{ .kind = .session, .id = desk.logs.uuid }, .target = .{ .session = .{ .host = box.handle, .session = desk.logs } }, .title = "logs", .menu = .session, .fold = .closed, .add = true },
        .{ .key = .{ .kind = .session, .id = desk.empty.uuid }, .target = .{ .session = .{ .host = box.handle, .session = desk.empty } }, .title = "empty", .menu = .session, .fold = .open, .add = true },
        .{ .key = hostKey(desk.far), .target = .{ .host = desk.far.handle }, .lead = hostLead(desk.far), .title = "far", .menu = .host, .fold = .closed },
        .{ .key = hostKey(desk.gone), .target = .{ .host = desk.gone.handle }, .lead = hostLead(desk.gone), .title = "gone", .trouble = true, .menu = .host, .fold = .open },
        .{ .key = .{ .kind = .session, .id = desk.old.uuid }, .target = .{ .session = .{ .host = desk.gone.handle, .session = desk.old } }, .title = "old", .menu = .session, .stale = true, .fold = .open, .add = true },
        .{ .key = fixture.tabKey(10), .target = .{ .tab = .{ .host = desk.gone.handle, .session = desk.old, .window = fixture.window(10) } }, .lead = fixture.progLead(fixture.shell_icon), .title = "zsh", .ordinal = 9, .menu = .tab, .closes = true, .stale = true },
        .{ .key = refusedKey("host:sock"), .lead = .{ .host = .{ .mark = .failed, .icon = hosts.icon("") } }, .title = "sock", .dim = "not dialled", .trouble = true },
        // A disconnected host waits in a group after the others, counted and
        // closed until it is opened, then lists it dimmed with its own menu.
        .{ .key = host_group_key, .title = "1 Disconnected Host", .fold = .closed },
    }, tabs_list.rows);
    const above = try desk.fx.bar();
    try testing.expectEqual(Columns{ .drag = true }, above.columns);
    try fixture.expectRows(tabs_list.rows[0..10], above.rows);
    const slot = desk.box.views.getPtr(desk.work).?;
    const view = slot.held;
    slot.held = null;
    const unviewed = try desk.fx.list(.tabs, "");
    slot.held = view;
    try testing.expectEqual(null, find(unviewed, .{ .kind = .detached, .id = api.testId(api.BlockId, 20).uuid }));
    try testing.expectEqualStrings("nom-prompt-server-symbolic", find(tabs_list, hostKey(desk.far)).?.lead.host.icon);
    try testing.expectEqual(Mark.icon, tabs_list.rows[0].lead.host.mark);
    try testing.expectEqual(Mark.dialling, find(tabs_list, hostKey(desk.far)).?.lead.host.mark);
    try testing.expectEqual(Mark.failed, find(tabs_list, hostKey(desk.gone)).?.lead.host.mark);
    desk.gone.conn.down.failed = false;
    const dialling_list = try desk.fx.list(.tabs, "");
    desk.gone.ever_up = false;
    try desk.fx.store.added.add(desk.fx.store.alloc, "host:gone");
    const first_list = try desk.fx.list(.tabs, "");
    const tried = desk.gone.conn;
    desk.gone.conn = .connecting;
    const untried_list = try desk.fx.list(.tabs, "");
    desk.gone.conn = tried;
    desk.gone.login = .{ .text = &.{}, .since_ns = 0 };
    const login_list = try desk.fx.list(.tabs, "");
    desk.gone.login = null;
    try testing.expect(find(login_list, hostKey(desk.gone)).?.trouble);
    try testing.expectEqual(Dot.none, find(login_list, hostKey(desk.gone)).?.dot);
    desk.gone.question = .{ .serial = 1, .address = "", .asks = .password, .why = .first, .asked_ns = 0, .text = &.{} };
    const asking_list = try desk.fx.list(.tabs, "");
    const was_on = desk.fx.place.host;
    desk.fx.place.host = desk.gone.key;
    const asking_bar = try desk.fx.bar();
    desk.fx.place.host = was_on;
    try testing.expectEqual(@as(usize, 1), asking_bar.rows.len);
    try testing.expectEqual(Dot.asking, asking_bar.rows[0].dot);
    desk.gone.question = null;
    const asking = find(asking_list, hostKey(desk.gone)).?;
    try testing.expect(asking.trouble);
    try testing.expectEqual(Dot.asking, asking.dot);
    try testing.expectEqual(Mark.icon, asking.lead.host.mark);
    try testing.expectEqual(hosts.Pill.sign_in, asking.pill);
    try testing.expectEqual(End.none, end(asking, .full, true));
    desk.gone.conn.down.failed = true;
    desk.gone.link.line.tries[0] = .{ .ssh = "ssh://gone.invalid" };
    try testing.expectEqual(hosts.Pill.retry, hosts.pillOf(desk.gone));
    try testing.expectEqual(Mark.dialling, find(dialling_list, hostKey(desk.gone)).?.lead.host.mark);
    try testing.expect(find(dialling_list, hostKey(desk.gone)).?.trouble);
    try testing.expectEqual(Mark.dialling, find(first_list, hostKey(desk.gone)).?.lead.host.mark);
    try testing.expect(find(first_list, hostKey(desk.gone)).?.trouble);
    try testing.expect(!find(untried_list, hostKey(desk.gone)).?.trouble);
    desk.fx.paused_open = true;
    const opened = try desk.fx.list(.tabs, "");
    try fixture.expectRows(&.{
        .{ .key = host_group_key, .title = "1 Disconnected Host", .fold = .open },
        .{ .key = hostKey(desk.rest), .target = .{ .host = desk.rest.handle }, .lead = .{ .host = .{ .mark = .icon, .icon = "computer-symbolic" } }, .title = "rest", .menu = .host, .stale = true },
    }, opened.rows[opened.rows.len - 2 ..]);
    // A query lists nothing of a group, whose host has no tab to match.
    for ((try desk.fx.list(.tabs, "rest")).rows) |row| try testing.expect(row.key.kind != .host_group);

    const activity_list = try desk.fx.list(.activity, "");
    try testing.expectEqual(Columns{ .second = true }, activity_list.columns);
    const itemRow = struct {
        fn of(d: *const fixture.Desk, n: u48, icon: [:0]const u8, name: []const u8, second: []const u8) Row {
            return .{ .key = fixture.itemKey(n), .target = d.reported(n), .lead = fixture.progLead(icon), .title = name, .second = second, .closes = true, .menu = .item };
        }
    }.of;
    var blocked = itemRow(&desk, 4, fixture.claude_icon, "Fix the build", "work");
    blocked.also = " lane";
    blocked.dot = .blocked;
    blocked.hops = true;
    blocked.age = "2m";
    blocked.chip = .{ .kind = "Waiting for permission", .msg = "Allow edit?", .shape = .box };
    blocked.scrolls_message = true;
    var failed = itemRow(&desk, 5, fixture.build_icon, "make", "work");
    failed.dot = .failed;
    failed.hops = true;
    failed.chip = .{ .msg = "2 tests failed", .shape = .box };
    failed.scrolls_message = true;
    var working = itemRow(&desk, 3, fixture.rust_icon, "cargo", "work");
    working.lead.icons.pie = 40;
    working.rest = .working;
    working.chip = .{ .msg = "Building" };
    working.scrolls_message = true;
    var linking = itemRow(&desk, 11, fixture.build_icon, "link step", "work");
    linking.target = desk.reportedIn(3, 11);
    linking.rest = .working;
    linking.chip = .{ .msg = "Linking" };
    linking.scrolls_message = true;
    var done = itemRow(&desk, 6, fixture.zig_icon, "zig", "work");
    done.dot = .unseen;
    done.age = "now";
    var htop = itemRow(&desk, 7, fixture.shell_icon, "htop", "work");
    var unread = itemRow(&desk, 9, fixture.pager_icon, "less", "work");
    unread.dot = .unseen;
    unread.muted = true;
    var idle = itemRow(&desk, 2, fixture.shell_icon, "zsh", "work");
    idle.dim = "~/src";
    idle.shown = true;
    try fixture.expectRows(&.{
        .{ .key = fixture.groupKey(.blocked), .title = "Blocked", .dot = .blocked }, blocked,
        .{ .key = fixture.groupKey(.@"error"), .title = "Failed" },                  failed,
        .{ .key = fixture.groupKey(.working), .title = "Working" },                  working,
        linking,                                                                     .{ .key = fixture.groupKey(.done), .title = "Done" },
        done,                                                                        htop,
        unread,                                                                      .{ .key = fixture.groupKey(.idle), .title = "Idle" },
        idle,
    }, activity_list.rows);
    const held = &box.facts.getPtr(api.testId(api.BlockId, 4)).?.status.items[0];
    const said = held.msg;
    held.msg = &.{};
    const wordless = find(try desk.fx.list(.activity, ""), fixture.itemKey(4)).?;
    const wordless_tab = find(try desk.fx.list(.tabs, ""), fixture.tabKey(4)).?;
    held.msg = said;
    try testing.expectEqualStrings("", wordless.chip.kind);
    try testing.expectEqualStrings("", wordless.chip.msg);
    try testing.expectEqualStrings("", wordless_tab.chip.msg);
    try testing.expect(wordless_tab.hops);
    try testing.expectEqual(fixture.itemKey(3), ofTab(activity_list, fixture.window(3)).?.key);
    try testing.expectEqual(fixture.tabKey(3), ofTab(tabs_list, fixture.window(3)).?.key);
    try testing.expectEqual(@as(?*const Row, null), ofTab(activity_list, fixture.window(8)));

    const busy_tab: *api.Window = @constCast(box.view(desk.work).?.window(fixture.window(3)).?);
    _ = try desk.fx.place.showTab(desk.work, fixture.window(3), false);
    const unreported_focus = try desk.fx.list(.activity, "");
    for ([_]u48{ 2, 3, 11 }) |n| try testing.expect(!find(unreported_focus, fixture.itemKey(n)).?.shown);
    busy_tab.focused_block_id = api.testId(api.BlockId, 11);
    const reported_focus = try desk.fx.list(.activity, "");
    try testing.expect(find(reported_focus, fixture.itemKey(11)).?.shown);
    try testing.expect(!find(reported_focus, fixture.itemKey(3)).?.shown);
    busy_tab.focused_block_id = api.testId(api.BlockId, 12);
    _ = try desk.fx.place.showTab(desk.work, fixture.window(2), false);

    desk.fx.by = .session;
    const heading = struct {
        fn of(h: *store.Host, s: api.SessionId, name: []const u8, shown: bool) Row {
            return .{ .key = .{ .kind = .session, .id = s.uuid }, .target = .{ .session = .{ .host = h.handle, .session = s } }, .title = name, .shown = shown, .menu = .session };
        }
    }.of;
    inline for (.{ &blocked, &working, &linking, &done, &failed, &htop, &unread, &idle }, .{ "Allow edit?", "Building", "Linking", "Done", "2 tests failed", "Done", "Unread", "Idle" }) |row, word| {
        row.chip = .{};
        row.second = word;
    }
    try fixture.expectRows(&.{
        .{ .key = hostKey(box), .lead = hostLead(box), .title = "This Computer" },
        heading(box, desk.work, "work", true),
        idle,
        working,
        linking,
        blocked,
        failed,
        done,
        htop,
        unread,
        heading(box, desk.logs, "logs", false),
        heading(box, desk.empty, "empty", false),
    }, (try desk.fx.list(.activity, "")).rows);
    const second_pane = &box.facts.getPtr(api.testId(api.BlockId, 11)).?.status.items[0];
    second_pane.state = .blocked;
    const urgent_second = (try desk.fx.list(.activity, "")).rows;
    const speaks_unfocused = find(try desk.fx.list(.tabs, ""), fixture.tabKey(3)).?;
    second_pane.state = .working;
    try testing.expectEqualStrings("Linking", speaks_unfocused.chip.msg);
    try testing.expectEqual(fixture.itemKey(3), urgent_second[3].key);
    try testing.expectEqual(fixture.itemKey(11), urgent_second[4].key);

    const records = &box.facts.getPtr(api.testId(api.BlockId, 3)).?.status;
    try records.append(desk.fx.arena.allocator(), .{ .id = @constCast("t1"), .state = .working, .title = @constCast("Compile"), .progress = 70 });
    const spoken_for = find(try desk.fx.list(.activity, ""), fixture.itemKey(3)).?;
    try testing.expectEqualStrings("Compile", spoken_for.second);
    try testing.expectEqual(@as(?u7, 70), spoken_for.lead.icons.pie);
    records.items[1].progress = null;
    try testing.expectEqual(@as(?u7, null), find(try desk.fx.list(.activity, ""), fixture.itemKey(3)).?.lead.icons.pie);
    records.items.len = 1;

    // Go to Anything, whatever the sidebar shows: Sessions lists each up
    // host's sessions with the dot, the tick and the most urgent status in
    // Activity's order; Blocks the tabs list's rows, collapsed ones too, under
    // their host and session, each tab with its status; Activity by priority,
    // the session in grey and the age at the right. A tab's words hold its
    // host, session and panes' titles.
    const any = try anything(desk.fx.arena.allocator(), desk.fx.input(.activity, "zzz"));
    desk.fx.by = .priority;
    const Any = struct { u2, []const u8, []const u8, []const u8, []const u8, []const u8, bool };
    const wanted = [_]Any{
        .{ 0, "This Computer", "", "work", "", "Waiting for you 2m", true },
        .{ 0, "This Computer", "", "logs", "", "", false },
        .{ 0, "This Computer", "", "empty", "", "", false },
        .{ 1, "This Computer", "work", "editor", "", "", false },
        .{ 1, "This Computer", "work", "zsh", "~/src", "", true },
        .{ 1, "This Computer", "work", "Neovim", "", "•••", false },
        .{ 1, "This Computer", "work", "Fix the build", "", "Waiting for you 2m", false },
        .{ 1, "This Computer", "work", "make", "", "Failed", false },
        .{ 1, "This Computer", "work", "zig", "", "Done now", false },
        .{ 1, "This Computer", "work", "htop", "", "Done", false },
        .{ 1, "This Computer", "work", "less", "", "", false },
        .{ 1, "This Computer", "work", "build log", "detached", "", false },
        .{ 1, "This Computer", "work", "127.0.0.1:41183 → db:5432", "forward", "", false },
        .{ 1, "This Computer", "work", "fwd -L 127.0.0.1:0:db:5432", "no client relays it", "", false },
        .{ 1, "This Computer", "work", "127.0.0.1:50025 → db:6379", "no client relays it", "", false },
        .{ 1, "This Computer", "logs", "tail", "", "", false },
        .{ 2, "Blocked", "", "Fix the build", "work", "2m", false },
        .{ 2, "Failed", "", "make", "work", "", false },
        .{ 2, "Working", "", "cargo", "work", "", false },
        .{ 2, "Working", "", "link step", "work", "", false },
        .{ 2, "Done", "", "zig", "work", "now", false },
        .{ 2, "Done", "", "htop", "work", "", false },
        .{ 2, "Done", "", "less", "work", "", false },
        .{ 2, "Idle", "", "zsh", "work", "", true },
    };
    try testing.expectEqual(wanted.len, any.items.len);
    for (wanted, any.items, any.ticks) |w, it, tick| {
        errdefer std.debug.print("Go to Anything's {s}\n", .{it.title});
        try testing.expectEqual(w[0], it.segment);
        inline for (.{ w[1], w[2], w[3], w[4], w[5] }, .{ it.head, it.sub, it.title, it.dim, it.chord }) |want, got| try testing.expectEqualStrings(want, got);
        try testing.expectEqual(w[6], tick);
        try testing.expectEqual(w[0] != 2, it.adds);
    }
    try testing.expect(any.items[0].dot and !any.items[1].dot);
    // A host's heading carries its icon in Sessions and in Blocks; a group's
    // heading in Activity carries none.
    try testing.expectEqualStrings("nom-host-laptop-symbolic", any.items[0].head_icon);
    try testing.expectEqualStrings("", any.items[16].head_icon);
    try testing.expectEqualStrings("box This Computer work nvim notes.md", any.items[3].words);
    try testing.expectEqualStrings("box This Computer work lane Fix the build", any.items[6].words);
    try testing.expectEqualStrings("box This Computer work lane Fix the build", any.items[16].words);
    // Prefer Generated Titles drops the title a shell set from them, as from the row.
    try testing.expectEqualStrings("box This Computer work", any.items[4].words);
    try testing.expectEqualStrings("box This Computer work nvim link step", any.items[5].words);
    try testing.expectEqualStrings("box This Computer work", any.items[18].words);
    try testing.expectEqual(Pick{ .go = desk.tab(2) }, any.targets[4]);
    try testing.expectEqual(Pick{ .go = desk.reported(4) }, any.targets[16]);
    try testing.expectEqual(Pick{ .go = .{ .session = .{ .host = box.handle, .session = desk.logs } } }, any.targets[1]);

    // The palette, the footer's filter leaving only far: the own host's
    // sessions and tabs still, as Go to Anything lists them, named "This Computer" under each, then the commands.
    const a = desk.fx.arena.allocator();
    var km = try keymap.Keymap.defaults(testing.allocator);
    defer km.deinit();
    const only_far = [_]store.HostKey{desk.far.key.?};
    desk.fx.hosts = .{ .chosen = &only_far };
    const commands = try root(a, desk.fx.input(.tabs, ""), .{}, &km);
    desk.fx.hosts = .all;
    try testing.expectEqualStrings("This Computer", commands.items[0].detail);
    try testing.expectEqualStrings("This Computer \u{203a} work", commands.items[1].detail);
    try testing.expectEqual(Pick{ .go = .{ .session = .{ .host = box.handle, .session = desk.work } } }, commands.targets[0]);
    try testing.expectEqual(Pick{ .go = desk.tab(1) }, commands.targets[1]);
    // A search for the machine's name finds the own host's session.
    try testing.expect(std.mem.indexOfScalar(usize, try palette.rank(a, "box", commands.items, null), 0) != null);
    for ([_][2][]const u8{ .{ "spr", "Split Pane Right" }, .{ "search", "Find…" }, .{ "dark", "Switch Appearance Mode" }, .{ "light", "Switch Appearance Mode" }, .{ "palette", "Change Theme…" }, .{ "rounded cursor", "Enable Rounded Cursor" }, .{ "lane", "Fix the build" } }) |leads| {
        errdefer std.debug.print("{s}\n", .{leads[0]});
        try testing.expectEqualStrings(leads[1], commands.items[(try palette.rank(a, leads[0], commands.items, null))[0]].title);
    }
    for ([_][]const u8{ "Microphone…", "Speaker…", "Change Shortcut…", "Install Rex for Agents", "Enable Rounded Cursor" }) |personal| {
        try testing.expect(listsTitle(commands.items, personal));
        try testing.expect(!listsTitle((try root(a, desk.fx.input(.tabs, ""), .{ .theirs = true }, &km)).items, personal));
    }
    const first_setting = for (commands.items, 0..) |it, i| {
        if (it.setting != null) break i;
    } else return error.TestNoSetting;
    for (commands.items[first_setting..]) |it| try testing.expect(it.setting != null);
    // Enter Mode, which can't ask which mode, isn't listed; Exit Mode is.
    try testing.expect(!listsTitle(commands.items, "Enter Mode"));
    try testing.expect(listsTitle(commands.items, "Exit Mode"));
    var served = try keymap.Keymap.parse(testing.allocator,
        \\{"actions":[{"name":"mylayout","title":"Dev Layout","args":{"required":["name"]}},{"name":"com.superlogical.fs.rename","title":"Rename","args":{"required":["name"]},"keys":[{"key":"r"}]},
        \\{"name":"com.superlogical.fs.copy_folder_path","title":"Copy Folder Path","args":{"type":"object"},"keys":[{"key":"Y"},{"key":"f2"}]},{"name":"com.superlogical.fs.copy_path","title":"Copy Path","args":{"properties":{"path":{}}},"keys":[{"key":"y"}]},
        \\{"name":"com.superlogical.fs.page_down","title":"Page Down","no_palette":true},{"name":"com.superlogical.terminal.clear","title":"Clear Terminal","category":"Pane"},{"name":"com.superlogical.fs.sort","title":"Sort by Name","category":"View"}]}
    );
    defer served.deinit();
    box.creators = @constCast("{\"creators\":[{\"name\":\"com.superlogical.fs\",\"title\":\"Files\"}]}");
    const browsing = try root(a, desk.fx.input(.tabs, ""), .{ .host_up = true, .focused_creator = "com.superlogical.fs" }, &served);
    for ([_][2][]const u8{ .{ "work", "Sessions" }, .{ "Neovim", "Tabs" }, .{ "Copy Path", "Files" }, .{ "Sort by Name", "Commands" }, .{ "Dev Layout", "Commands" }, .{ "Split Pane Right", "Pane" }, .{ "Reload Config", "Commands" }, .{ "Enable Rounded Cursor", "Commands" } }) |under| {
        errdefer std.debug.print("{s}\n", .{under[0]});
        try testing.expectEqualStrings(under[1], (rowNamed(browsing.items, under[0]) orelse return error.TestNoRow).head);
    }
    desk.far.creators = @constCast("{\"creators\":[{\"name\":\"com.superlogical.fs\",\"title\":\"Far Files\"}]}");
    desk.fx.place.host = desk.far.key;
    const away = try root(a, desk.fx.input(.tabs, ""), .{ .host_up = true, .focused_creator = "com.superlogical.fs" }, &served);
    try testing.expectEqualStrings("Far Files", (rowNamed(away.items, "Copy Path") orelse return error.TestNoRow).head);
    desk.fx.place.host = box.key;
    const terminal = try root(a, desk.fx.input(.tabs, ""), .{ .host_up = true, .focused_creator = "com.superlogical.terminal" }, &served);
    try testing.expectEqualStrings("Pane", (rowNamed(terminal.items, "Clear Terminal") orelse return error.TestNoRow).head);
    const first_insert = for (terminal.items) |it| {
        if (std.mem.startsWith(u8, it.title, "Insert ") and !std.mem.eql(u8, it.title, "Insert Path…")) break it.title;
    } else return error.TestNoRow;
    try testing.expectEqualStrings("Insert Photo…", first_insert);
    box.creators = @constCast("{\"creators\":[{\"name\":\"com.superlogical.fs\"}]}");
    const untitled = try root(a, desk.fx.input(.tabs, ""), .{ .host_up = true, .focused_creator = "com.superlogical.fs" }, &served);
    try testing.expectEqualStrings("Commands", (rowNamed(untitled.items, "Copy Path") orelse return error.TestNoRow).head);
    for ([_][2][]const u8{ .{ "Copy Path", "Y" }, .{ "Copy Folder Path", "Shift+Y" } }) |keyed| try testing.expectEqualStrings(keyed[1], (rowNamed(browsing.items, keyed[0]) orelse return error.TestNoRow).chord);
    try testing.expect(!listsTitle(browsing.items, "Rename"));
    try testing.expect(!listsTitle(browsing.items, "Page Down"));
    try testing.expect(!listsTitle(browsing.items, "Clear Terminal"));
    try testing.expect(!listsTitle((try root(a, desk.fx.input(.tabs, ""), .{}, &served)).items, "Copy Path"));
    // Switch Host's pick names the own host "This Computer" too; New
    // Session on Host…'s lists only it, the one host up. Change Session
    // lists each session by its name, and ends with New Session and New
    // Session on Host….
    try testing.expectEqualStrings("This Computer", (try hostPick(a, &desk.fx.store, .host_switch)).items[0].title);
    try testing.expectEqual(@as(usize, 1), (try upHosts(a, &desk.fx.store)).items.len);
    const named = [_][]const u8{ "work", "logs", "empty", "New Session", "New Session on Host\u{2026}" };
    const sessions = try sessionList(a, desk.fx.input(.tabs, ""), &km);
    try testing.expectEqual(named.len, sessions.items.len);
    for (named, sessions.items) |want, it| try testing.expectEqualStrings(want, it.title);
    // Go to Tab lists the shown session's tabs by the titles the sidebar
    // shows, a shell's directory after its name on one line; Move Pane to
    // Tab… leaves out the pane's own tab.
    const titled = [_][]const u8{ "editor", "zsh ~/src", "Neovim", "Fix the build", "make", "zig", "htop", "less" };
    const in_work = try tabList(a, box, desk.work, null, desk.fx.cfg.titles.prefer_generated);
    try testing.expectEqual(titled.len, in_work.items.len);
    for (titled, in_work.items) |want, it| try testing.expectEqualStrings(want, it.title);
    for (in_work.items) |it| try testing.expectEqualStrings("", it.head);
    try testing.expectEqualDeep(Pick{ .go = desk.tab(2) }, in_work.targets[1]);
    const moving = try tabList(a, box, desk.work, fixture.window(2), desk.fx.cfg.titles.prefer_generated);
    try testing.expectEqualStrings("Neovim", moving.items[1].title);
    try testing.expectEqual(titled.len, moving.items.len);
    for (moving.items[0 .. titled.len - 1]) |it| try testing.expectEqualStrings("work", it.head);
    for (moving.items[0 .. titled.len - 1]) |it| try testing.expect(std.mem.startsWith(u8, it.words, "work"));
    try testing.expectEqualStrings("work lane", moving.items[2].words);
    const elsewhere = moving.items[titled.len - 1];
    try testing.expectEqualStrings("tail", elsewhere.title);
    try testing.expectEqualStrings("logs", elsewhere.head);
    try testing.expectEqualStrings("logs", elsewhere.words);
    try testing.expectEqualDeep(Pick{ .go = .{ .tab = .{ .host = box.handle, .session = desk.logs, .window = fixture.window(8) } } }, moving.targets[titled.len - 1]);
    const from_logs = try tabList(a, box, desk.logs, fixture.window(99), desk.fx.cfg.titles.prefer_generated);
    try testing.expectEqualStrings("logs", from_logs.items[0].head);
    try testing.expectEqualStrings("work", from_logs.items[1].head);
    const lone = try tabList(a, desk.gone, desk.old, fixture.window(99), desk.fx.cfg.titles.prefer_generated);
    try testing.expectEqualStrings("", lone.items[0].head);

    // Show Activity in Tabs off: tab rows draw no status, a marked tab keeps
    // its dot, and Activity's rows still draw theirs.
    desk.fx.cfg.notifications.tabs = false;
    const quiet = try desk.fx.list(.tabs, "");
    try testing.expectEqual(Rest.none, find(quiet, fixture.tabKey(3)).?.rest);
    try testing.expectEqual(@as(?u7, null), find(quiet, fixture.tabKey(3)).?.lead.icons.pie);
    try testing.expectEqual(Dot.none, find(quiet, fixture.tabKey(4)).?.dot);
    try testing.expectEqual(Dot.none, find(quiet, fixture.tabKey(5)).?.dot);
    try testing.expectEqualStrings("", find(quiet, fixture.tabKey(4)).?.chip.msg);
    try testing.expectEqual(Dot.unseen, find(quiet, fixture.tabKey(6)).?.dot);
    try testing.expectEqual(Dot.unseen, find(quiet, fixture.tabKey(9)).?.dot);
    try testing.expectEqual(Dot.blocked, find(try desk.fx.list(.activity, ""), fixture.itemKey(4)).?.dot);
    // A state without "tabs" draws nothing on its row; one with no switch
    // leaves Activity.
    desk.fx.cfg.notifications = .{ .working = .{}, .blocked = .{ .set = .initOne(.badge) } };
    const switched = try desk.fx.list(.tabs, "");
    try testing.expectEqual(Rest.none, find(switched, fixture.tabKey(3)).?.rest);
    try testing.expectEqual(Dot.none, find(switched, fixture.tabKey(4)).?.dot);
    try testing.expectEqual(Dot.failed, find(switched, fixture.tabKey(5)).?.dot);
    try testing.expectEqualStrings("", find(switched, fixture.tabKey(4)).?.chip.msg);
    try testing.expectEqualStrings("2 tests failed", find(switched, fixture.tabKey(5)).?.chip.msg);
    const no_working = try desk.fx.list(.activity, "");
    try testing.expectEqual(@as(?*const Row, null), find(no_working, fixture.groupKey(.working)));
    try testing.expect(find(no_working, fixture.itemKey(4)) != null);

    // A program's new title shows on the next build, in both lists.
    box.facts.getPtr(api.testId(api.BlockId, 7)).?.title = @constCast("Review the fix");
    try testing.expectEqualStrings("Review the fix", find(try desk.fx.list(.tabs, ""), fixture.tabKey(7)).?.title);
    try testing.expectEqualStrings("Review the fix", find(try desk.fx.list(.activity, ""), fixture.itemKey(7)).?.title);
    // Prefer Generated Titles off: the title the shell set shows.
    desk.fx.cfg.titles.prefer_generated = false;
    try testing.expectEqualStrings("a@box: ~/src", find(try desk.fx.list(.tabs, ""), fixture.tabKey(2)).?.title);
    try testing.expectEqualStrings("box This Computer work a@box: ~/src", (try anything(desk.fx.arena.allocator(), desk.fx.input(.tabs, ""))).items[4].words);

    // Settings › Remote Hosts lists the same forwards, host by host: nom's
    // own, then the orphans, none of another live client's.
    {
        const listing = try forwardList(desk.fx.arena.allocator(), &desk.fx.store, desk.fx.own, desk.fx.machine);
        try testing.expectEqual(@as(usize, 3), listing.len);
        try testing.expectEqualStrings("127.0.0.1:41183 \u{2192} db:5432", listing[0].title);
        try testing.expect(listing[0].mine and !listing[1].mine and !listing[2].mine);
        try testing.expectEqualStrings("work", listing[0].session);
        try testing.expectEqualStrings("This Computer", listing[0].host);
        try testing.expect(listing[0].target.block.host == box.handle and listing[0].target.block.block.eql(api.testId(api.BlockId, 21)));
        // At nom's port but carried by another computer's client, or by one
        // whose label isn't known, it isn't the desk's.
        const carrier = api.testId(api.ClientId, 9);
        box.clients.getPtr(carrier).?.* = "studio";
        try testing.expectEqual(@as(usize, 2), (try forwardList(desk.fx.arena.allocator(), &desk.fx.store, desk.fx.own, desk.fx.machine)).len);
        _ = box.clients.remove(carrier);
        try testing.expectEqual(@as(usize, 2), (try forwardList(desk.fx.arena.allocator(), &desk.fx.store, desk.fx.own, desk.fx.machine)).len);
    }

    // Until client.list answers, a forward with a last owner may be away:
    // the orphan goes, the one with none stays.
    box.clients_known = false;
    const unknown = try desk.fx.list(.tabs, "");
    try testing.expectEqual(@as(?*const Row, null), find(unknown, .{ .kind = .forward, .id = api.testId(api.BlockId, 25).uuid }));
    try testing.expect(find(unknown, .{ .kind = .forward, .id = api.testId(api.BlockId, 22).uuid }) != null);

    // A session's status is its most urgent tab's in Activity's order, so
    // working beats done.
    for ([_]u48{ 4, 5 }) |n| box.facts.getPtr(api.testId(api.BlockId, n)).?.status.items[0].state = .idle;
    try testing.expectEqualStrings("\u{2022}\u{2022}\u{2022}", (try anything(desk.fx.arena.allocator(), desk.fx.input(.tabs, ""))).items[0].chord);

    desk.fx.cfg.notifications = .{};
    box.facts.getPtr(api.testId(api.BlockId, 4)).?.status.items[0].state = .blocked;
    try desk.fx.attention.muted.put(desk.fx.arena.allocator(), .{ .host = box.key.?, .window = fixture.window(4) }, {});
    const muted_blocked = find(try desk.fx.list(.tabs, ""), fixture.tabKey(4)).?;
    try testing.expect(muted_blocked.muted);
    try testing.expectEqualStrings("Allow edit?", muted_blocked.chip.msg);

    const agent = api.testId(api.BlockId, 7);
    box.synced = true;
    try fixture.report(&desk.fx.store, box, agent, 2, "program_status_changed", "{\"id\":\"\",\"record\":{\"state\":\"blocked\",\"msg\":\"Continue?\"}}");
    try fixture.report(&desk.fx.store, box, agent, 3, "program_status_changed", "{\"id\":\"lint\",\"record\":{\"state\":\"blocked\",\"msg\":\"Which rule?\"}}");
    try testing.expectEqualStrings("Which rule?", find(try desk.fx.list(.tabs, ""), fixture.tabKey(7)).?.chip.msg);
    try testing.expectEqualStrings("Which rule?", find(try desk.fx.list(.activity, ""), fixture.itemKey(7)).?.chip.msg);
    try fixture.report(&desk.fx.store, box, agent, 4, "program_status_changed", "{\"id\":\"lint\",\"record\":{\"state\":\"blocked\",\"title\":\"Lint\"}}");
    try testing.expectEqualStrings("Lint", find(try desk.fx.list(.tabs, ""), fixture.tabKey(7)).?.chip.msg);

    box.conn = desk.gone.conn;
    const down = find(try desk.fx.list(.tabs, ""), fixture.tabKey(7)).?;
    try testing.expectEqual(Dot.blocked, down.dot);
    try testing.expect(!down.hops);
    try testing.expectEqualStrings("", down.chip.msg);
}

test "rows: the end shows the number while its digit is lit, else the close x on a hovered tab-level row, else the chevron on a hovered or collapsed host or session, else the working mark, else the muted mark" {
    const Case = struct { kind: Kind = .tab, ordinal: u4, rest: Rest = .none, closes: bool = false, fold: Fold = .none, add: bool = false, muted: bool = false, hovered: bool = false, digits: []const u4, want: End };
    const dots: End = .{ .working = .{ .muted = false } };
    const speaker_and_dots: End = .{ .working = .{ .muted = true } };
    const cases = [_]Case{
        .{ .ordinal = 3, .rest = .working, .digits = &.{}, .want = dots },
        .{ .ordinal = 3, .rest = .working, .digits = &.{ 1, 2, 3 }, .want = .{ .number = 3 } },
        .{ .ordinal = 3, .digits = &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 }, .want = .{ .number = 3 } },
        .{ .ordinal = 4, .digits = &.{3}, .want = .none },
        .{ .ordinal = 4, .rest = .working, .digits = &.{3}, .want = dots },
        .{ .ordinal = 0, .rest = .working, .digits = &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 }, .want = dots },
        .{ .kind = .session, .ordinal = 0, .digits = &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 }, .want = .none },
        // The x takes the end from the working mark while hovered, and gives
        // way to a lit digit; a row that doesn't close never shows it.
        .{ .ordinal = 3, .rest = .working, .closes = true, .hovered = true, .digits = &.{}, .want = .close },
        .{ .ordinal = 3, .rest = .working, .closes = true, .digits = &.{}, .want = dots },
        .{ .ordinal = 3, .closes = true, .hovered = true, .digits = &.{3}, .want = .{ .number = 3 } },
        .{ .kind = .item, .ordinal = 0, .closes = true, .hovered = true, .digits = &.{1}, .want = .close },
        .{ .kind = .session, .ordinal = 0, .hovered = true, .digits = &.{}, .want = .none },
        // A heading's chevron and ⊕ show while hovered, and stay while it is
        // collapsed; a host's chevron has no ⊕.
        .{ .kind = .session, .ordinal = 0, .fold = .open, .add = true, .digits = &.{}, .want = .none },
        .{ .kind = .session, .ordinal = 0, .fold = .open, .add = true, .hovered = true, .digits = &.{ 1, 2, 3 }, .want = .{ .fold = .{ .open = true, .add = true } } },
        .{ .kind = .session, .ordinal = 0, .fold = .closed, .add = true, .digits = &.{}, .want = .{ .fold = .{ .open = false, .add = true } } },
        .{ .kind = .host, .ordinal = 0, .fold = .open, .hovered = true, .digits = &.{}, .want = .{ .fold = .{ .open = true, .add = false } } },
        .{ .kind = .host, .ordinal = 0, .fold = .closed, .digits = &.{}, .want = .{ .fold = .{ .open = false, .add = false } } },
        .{ .ordinal = 3, .rest = .working, .closes = true, .muted = true, .digits = &.{}, .want = speaker_and_dots },
        .{ .kind = .item, .ordinal = 0, .rest = .working, .closes = true, .muted = true, .digits = &.{}, .want = speaker_and_dots },
        .{ .ordinal = 3, .rest = .working, .closes = true, .muted = true, .digits = &.{3}, .want = .{ .number = 3 } },
        .{ .ordinal = 3, .closes = true, .muted = true, .digits = &.{}, .want = .muted },
        .{ .ordinal = 3, .rest = .working, .closes = true, .muted = true, .hovered = true, .digits = &.{}, .want = .close },
        .{ .ordinal = 3, .closes = true, .muted = true, .digits = &.{3}, .want = .{ .number = 3 } },
        .{ .kind = .item, .ordinal = 0, .closes = true, .muted = true, .digits = &.{1}, .want = .muted },
    };
    for (cases, 0..) |case, i| {
        var digits: NumberSet = .empty;
        for (case.digits) |n| digits.set(n);
        const row: Row = .{ .key = .{ .kind = case.kind, .id = @splat(0) }, .title = "", .ordinal = case.ordinal, .rest = case.rest, .closes = case.closes, .fold = case.fold, .add = case.add, .muted = case.muted };
        errdefer std.debug.print("case {d}\n", .{i});
        try testing.expectEqual(case.want, end(&row, digits, case.hovered));
    }
}

test "rows: Go to Tab numbers the first nine tab rows across hosts and sessions, and none a collapsed host or session hides; a fold made or undone moves the generation, one to the state it has doesn't" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const a = try fx.host("a", .up);
    const one = try fx.session(a, 1, "one", &.{
        .{ .n = 1, .label = "t1" }, .{ .n = 2, .label = "t2", .state = .working }, .{ .n = 3, .label = "t3" },
        .{ .n = 4, .label = "t4" }, .{ .n = 5, .label = "t5" },                    .{ .n = 6, .label = "t6" },
    });
    const b = try fx.host("b", .up);
    _ = try fx.session(b, 2, "two", &.{
        .{ .n = 7, .label = "t7" }, .{ .n = 8, .label = "t8" }, .{ .n = 9, .label = "t9" }, .{ .n = 10, .label = "t10" }, .{ .n = 11, .label = "t11" },
    });
    const Expect = struct {
        fn ordinals(list: List, want: []const struct { u48, u4 }) !void {
            var tab_rows: usize = 0;
            for (list.rows) |row| {
                if (row.key.kind != .tab) {
                    try testing.expectEqual(@as(u4, 0), row.ordinal);
                    continue;
                }
                try testing.expectEqual(fixture.tabKey(want[tab_rows][0]), row.key);
                try testing.expectEqual(want[tab_rows][1], row.ordinal);
                tab_rows += 1;
            }
            try testing.expectEqual(want.len, tab_rows);
        }
    };
    const all = try fx.list(.tabs, "");
    try Expect.ordinals(all, &.{ .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 }, .{ 4, 4 }, .{ 5, 5 }, .{ 6, 6 }, .{ 7, 7 }, .{ 8, 8 }, .{ 9, 9 }, .{ 10, 0 }, .{ 11, 0 } });
    try testing.expectEqual(@as(?*const Row, null), numbered(all, 0));

    const ar = fx.arena.allocator();
    try fx.collapsed.toggleSession(ar, a.key.?, one);
    const collapsed = try fx.list(.tabs, "");
    try Expect.ordinals(collapsed, &.{ .{ 7, 1 }, .{ 8, 2 }, .{ 9, 3 }, .{ 10, 4 }, .{ 11, 5 } });
    try fx.collapsed.toggleSession(ar, a.key.?, one);
    // A collapsed host lists its row and nothing under it.
    try fx.collapsed.toggleHost(ar, b.key.?);
    const folded_host = try fx.list(.tabs, "");
    try Expect.ordinals(folded_host, &.{ .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 }, .{ 4, 4 }, .{ 5, 5 }, .{ 6, 6 } });
    try testing.expectEqual(hostKey(b), folded_host.rows[folded_host.rows.len - 1].key);
    try fx.collapsed.toggleHost(ar, b.key.?);
    // Collapse Other Sessions folds every session of the host but the one
    // kept, and opens that one.
    const three = try fx.session(a, 3, "three", &.{.{ .n = 12, .label = "t12" }});
    try fx.collapsed.toggleSession(ar, a.key.?, three);
    try fx.collapsed.others(ar, a, three);
    try Expect.ordinals(try fx.list(.tabs, ""), &.{ .{ 12, 1 }, .{ 7, 2 }, .{ 8, 3 }, .{ 9, 4 }, .{ 10, 5 }, .{ 11, 6 } });
    // A synced host's gone sessions leave the collapsed set; a host not yet
    // synced keeps its own.
    var gen = fx.collapsed.gen;
    try fx.collapsed.set(ar, a.key.?, three, true);
    try testing.expect(fx.collapsed.gen != gen);
    gen = fx.collapsed.gen;
    try fx.collapsed.set(ar, a.key.?, three, true);
    try testing.expect(fx.collapsed.gen == gen);
    try fx.collapsed.set(ar, b.key.?, api.testId(api.SessionId, 40), true);
    a.synced = true;
    gen = fx.collapsed.gen;
    fx.collapsed.prune(&fx.store);
    try testing.expect(fx.collapsed.gen == gen);
    a.sessions.items.len -= 1;
    fx.collapsed.prune(&fx.store);
    try testing.expect(fx.collapsed.gen != gen);
    try testing.expect(fx.collapsed.sessions.contains(one) and !fx.collapsed.sessions.contains(three));
    try testing.expect(fx.collapsed.sessions.contains(api.testId(api.SessionId, 40)));
    // prefs.json keeps them, by host key and rex id.
    gen = fx.collapsed.gen;
    try fx.collapsed.toggleHost(ar, b.key.?);
    try testing.expect(fx.collapsed.gen != gen);
    var p: prefs.Prefs = .{};
    try fx.collapsed.toPrefs(ar, &fx.store, &p);
    var again: Collapsed = .{};
    try again.load(ar, &fx.store, p);
    try testing.expect(again.hosts.contains(b.key.?) and again.hosts.count() == 1 and again.sessions.count() == 2 and again.gen == 0);
    try testing.expectEqual(a.key.?, again.sessions.get(one).?);
    try testing.expectEqual(b.key.?, again.sessions.get(api.testId(api.SessionId, 40)).?);
    // A run key's fold is never written; a listed id rex no longer names
    // takes its host's and its sessions' folds with it.
    const run = try fx.store.runKey(null);
    try fx.collapsed.toggleHost(ar, run);
    var unkept: prefs.Prefs = .{};
    try fx.collapsed.toPrefs(ar, &fx.store, &unkept);
    try testing.expectEqual(@as(usize, 1), unkept.collapsed_host_keys.len);
    fx.collapsed.drop(run);
    gen = fx.collapsed.gen;
    fx.collapsed.drop(b.key.?);
    try testing.expect(fx.collapsed.gen != gen);
    gen = fx.collapsed.gen;
    fx.collapsed.drop(b.key.?);
    try testing.expect(fx.collapsed.gen == gen);
    try testing.expect(fx.collapsed.hosts.count() == 0 and !fx.collapsed.sessions.contains(api.testId(api.SessionId, 40)));
    _ = fx.collapsed.sessions.remove(one);

    const filtered = try fx.list(.tabs, "t1");
    try Expect.ordinals(filtered, &.{ .{ 1, 1 }, .{ 10, 2 }, .{ 11, 3 } });

    const activity_list = try fx.list(.activity, "");
    try testing.expectEqual(@as(usize, 2), activity_list.rows.len);
    for (activity_list.rows) |row| try testing.expectEqual(@as(u4, 0), row.ordinal);

    try testing.expectEqual(fixture.tabKey(10), (try goTo(ar, filtered, fx.input(.tabs, "t1"), 2)).?.key);
    try testing.expectEqual(fixture.tabKey(3), (try goTo(ar, activity_list, fx.input(.activity, ""), 3)).?.key);
    try testing.expectEqual(fixture.tabKey(11), (try goTo(ar, activity_list, fx.input(.activity, ""), 11)).?.key);
    try testing.expectEqual(fixture.tabKey(10), (try goTo(ar, activity_list, fx.input(.activity, "t1"), 2)).?.key);
    try testing.expectEqual(@as(?*const Row, null), try goTo(ar, activity_list, fx.input(.activity, ""), 12));

    // Change Session and Next and Previous Session walk the sessions of
    // every host that is up, in this order, wrapping: a down host's session
    // is left out, and the filter and a collapse hide none.
    const other = try fx.session(b, 3, "other", &.{});
    const down = try fx.host("c", .{ .down = .{ .reason = .refused, .since_wall_ms = 0 } });
    _ = try fx.session(down, 4, "four", &.{});
    try fx.collapsed.set(ar, b.key.?, other, true);
    _ = try fx.place.show(b.key.?, api.testId(api.SessionId, 2), true);
    try fx.attention.unseen.put(ar, .{ .host = b.key.?, .block = api.testId(api.BlockId, 7) }, {});
    const picks = try sessionPicks(ar, fx.input(.tabs, "t1"));
    try testing.expectEqual(@as(usize, 3), picks.len);
    for (picks, [_]u48{ 1, 2, 3 }, [_]bool{ false, true, false }) |sp, n, shown| {
        try testing.expect(sp.session.eql(api.testId(api.SessionId, n)));
        try testing.expectEqual(shown, sp.shown);
        try testing.expectEqual(shown, sp.dot);
    }
    try testing.expect(stepSession(picks, true).?.session.eql(other));
    try testing.expect(stepSession(picks, false).?.session.eql(one));
    try testing.expectEqual(Dot.none, (try fx.bar()).rows[0].dot);
    _ = try fx.place.show(b.key.?, other, true);
    try testing.expectEqual(Dot.unseen, (try fx.bar()).rows[0].dot);
    const at_end = try sessionPicks(ar, fx.input(.tabs, ""));
    try testing.expect(stepSession(at_end, true).?.session.eql(one));
    _ = try fx.place.show(a.key.?, one, true);
    try testing.expect(stepSession(try sessionPicks(ar, fx.input(.tabs, "")), false).?.session.eql(other));
    fx.place.leave();
    try testing.expect(stepSession(try sessionPicks(ar, fx.input(.tabs, "")), true).?.session.eql(one));
    try fx.attention.muted.put(ar, .{ .host = b.key.?, .window = fixture.window(7) }, {});
    try testing.expect(!(try sessionPicks(ar, fx.input(.tabs, "")))[1].dot);
    // Change Session lists each up host's sessions under its heading, which
    // carries the host's icon and New Session; a down host gets none, and the
    // two commands sit under no heading.
    b.listed_id = try ar.dupe(u8, "host:b");
    down.listed_id = try ar.dupe(u8, "host:c");
    var km = try keymap.Keymap.defaults(testing.allocator);
    defer km.deinit();
    const listed = try sessionList(ar, fx.input(.tabs, ""), &km);
    try testing.expectEqualStrings("This Computer", listed.items[0].head);
    try testing.expectEqualStrings("b", listed.items[1].head);
    try testing.expectEqualStrings("b", listed.items[2].head);
    try testing.expectEqualStrings("nom-host-laptop-symbolic", listed.items[0].head_icon);
    try testing.expectEqualStrings("nom-prompt-globe-symbolic", listed.items[1].head_icon);
    try testing.expectEqualStrings("", listed.items[3].head);
    try testing.expectEqualSlices(usize, &.{ 0, 2 }, try palette.rank(ar, "th", listed.items, 0));
    try testing.expectEqualSlices(usize, &.{0}, try palette.rank(ar, "omputer", listed.items, 0));
    try testing.expectEqualSlices(usize, &.{ 0, 3, 4 }, try palette.rank(ar, "ne", listed.items, 0));
}

test "rows: a digit is lit while the held modifiers plus it would run Go to Tab with its number" {
    var defaults = try keymap.Keymap.defaults(testing.allocator);
    defer defaults.deinit();
    var zoom_on_3 = try keymap.Keymap.defaults(testing.allocator);
    defer zoom_on_3.deinit();
    try fixture.rebind(&zoom_on_3, "Digit3", actions.spec(.zoom).name, null);
    var goto_5_on_3 = try keymap.Keymap.defaults(testing.allocator);
    defer goto_5_on_3.deinit();
    try fixture.rebind(&goto_5_on_3, "Digit3", actions.spec(.tab_goto).name, "{\"index\":5}");
    var lone_goto_5_on_3 = try keymap.Keymap.parse(testing.allocator,
        \\{"bindings":[{"keys":["alt+[Digit3]"],"action":"client.tab.goto","args":{"index":5},"source":"nom-defaults"}]}
    );
    defer lone_goto_5_on_3.deinit();
    var on_ctrl_shift = try keymap.Keymap.defaults(testing.allocator);
    defer on_ctrl_shift.deinit();
    for (on_ctrl_shift.bindings) |*b| if (std.mem.eql(u8, b.action, actions.spec(.tab_goto).name)) {
        const moved = try on_ctrl_shift.arena.allocator().dupe(keymap.Key, b.keys);
        moved[0].mods = .{ .ctrl = true, .shift = true };
        b.keys = moved;
    };
    // A mode rebinds Alt+2; an exclusive one binds no digit; a sequence
    // waits for its next key.
    var moded = try keymap.Keymap.parse(testing.allocator,
        \\{"bindings":[{"keys":["alt+[Digit1]"],"action":"client.tab.goto","args":{"index":1}},{"keys":["alt+[Digit2]"],"action":"client.tab.goto","args":{"index":2}},
        \\{"keys":["alt+[Digit2]"],"action":"pane.zoom","mode":"nav"},{"keys":["q"],"action":"client.mode.exit","mode":"lock"},{"keys":["ctrl+b","c"],"action":"client.tab.new"}],
        \\"modes":[{"name":"lock","exclusive":true},{"name":"nav","exclusive":false}]}
    );
    defer moded.deinit();
    const idle: press_mod.State = .{};
    var in_nav: press_mod.State = .{};
    try testing.expect(in_nav.enter(&moded, "nav", false));
    var in_lock: press_mod.State = .{};
    try testing.expect(in_lock.enter(&moded, "lock", false));
    var waiting: press_mod.State = .{};
    try testing.expectEqual(press_mod.Outcome.wait, press_mod.decide(&waiting, &moded, .{ .ctrl = true, .name = "b" }, false, .{ .host_up = true, .session = true }));
    const alt: keymap.Press = .{ .alt = true };
    const ctrl_shift: keymap.Press = .{ .ctrl = true, .shift = true };
    const all = [_]u4{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    const Case = struct { km: *const keymap.Keymap, keys: *const press_mod.State = &idle, held: keymap.Press, ctx: actions.Ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.terminal" }, reach: bool = true, want: []const u4 };
    const cases = [_]Case{
        .{ .km = &defaults, .held = alt, .want = &all },
        .{ .km = &defaults, .held = ctrl_shift, .want = &.{} },
        .{ .km = &defaults, .held = .{ .ctrl = true, .shift = true, .alt = true }, .want = &.{} },
        .{ .km = &defaults, .held = .{ .ctrl = true }, .want = &.{} },
        .{ .km = &defaults, .held = .{}, .want = &.{} },
        .{ .km = &defaults, .held = alt, .reach = false, .want = &.{} },
        .{ .km = &defaults, .held = alt, .ctx = .{}, .want = &.{} },
        .{ .km = &defaults, .held = alt, .ctx = .{ .other_host_up = true }, .want = &all },
        .{ .km = &zoom_on_3, .held = alt, .want = &.{ 1, 2, 4, 5, 6, 7, 8, 9 } },
        .{ .km = &goto_5_on_3, .held = alt, .want = &.{ 1, 2, 4, 5, 6, 7, 8, 9 } },
        .{ .km = &lone_goto_5_on_3, .held = alt, .want = &.{} },
        .{ .km = &on_ctrl_shift, .held = ctrl_shift, .want = &all },
        .{ .km = &on_ctrl_shift, .held = alt, .want = &.{} },
        .{ .km = &moded, .held = alt, .want = &.{ 1, 2 } },
        .{ .km = &moded, .keys = &in_nav, .held = alt, .want = &.{1} },
        .{ .km = &moded, .keys = &in_lock, .held = alt, .want = &.{} },
        .{ .km = &moded, .keys = &waiting, .held = alt, .want = &.{} },
    };
    for (cases, 0..) |case, i| {
        var want: NumberSet = .empty;
        for (case.want) |n| want.set(n);
        errdefer std.debug.print("case {d}\n", .{i});
        try testing.expectEqual(want, lit(case.km, case.keys, case.held, case.ctx, case.reach));
    }
}

test "rows: tab icons follow the configured count, shell icon theme and colours" {
    var desk: fixture.Desk = undefined;
    try desk.init();
    defer desk.fx.deinit();
    desk.fx.cfg.sidebar.tab_icons = 0;
    const no_icons = try desk.fx.list(.tabs, "");
    try testing.expectEqual(Dot.blocked, find(no_icons, fixture.tabKey(4)).?.dot);
    try testing.expectEqual(@as(u2, 0), find(no_icons, fixture.tabKey(3)).?.lead.icons.n);
    try testing.expectEqual(@as(?u7, 40), find(no_icons, fixture.tabKey(3)).?.lead.icons.pie);
    try testing.expectEqual(@as(u2, 0), find(no_icons, .{ .kind = .detached, .id = api.testId(api.BlockId, 20).uuid }).?.lead.icons.n);
    try testing.expectEqual(Mark.failed, find(no_icons, hostKey(desk.gone)).?.lead.host.mark);
    // 1 shows the focused pane's icon alone.
    desk.fx.cfg.sidebar.tab_icons = 1;
    try testing.expectEqual(@as(u2, 1), find(try desk.fx.list(.tabs, ""), fixture.tabKey(3)).?.lead.icons.n);
    desk.fx.cfg.sidebar.tab_icons = 3;
    // Use Color for Tab Icons and Shell Icon Theme: the tile each icon is
    // drawn on. The shown tab is 2, a shell; 3 is a stack, its focused
    // pane an editor with two build panes behind it.
    const Tiles = struct {
        fn of(d: *fixture.Desk, key: Key) ![3]title.Tile {
            return find(try d.fx.list(.tabs, ""), key).?.lead.icons.tile;
        }
    };
    desk.fx.cfg.sidebar.shell_icons = .accent;
    try testing.expectEqual(title.Tile.accent, (try Tiles.of(&desk, fixture.tabKey(2)))[0]);
    try testing.expectEqual(title.Tile.editor, (try Tiles.of(&desk, fixture.tabKey(1)))[0]);
    desk.fx.cfg.sidebar.icon_color = .active_panes;
    try testing.expectEqual([3]title.Tile{ .editor, .grey, .grey }, try Tiles.of(&desk, fixture.tabKey(3)));
    desk.fx.cfg.sidebar.icon_color = .active_tabs;
    try testing.expectEqual([3]title.Tile{ .accent, .plain, .plain }, try Tiles.of(&desk, fixture.tabKey(2)));
    try testing.expectEqual([3]title.Tile{ .grey, .grey, .grey }, try Tiles.of(&desk, fixture.tabKey(3)));
    desk.fx.cfg.sidebar.icon_color = .never;
    try testing.expectEqual(title.Tile.grey, (try Tiles.of(&desk, fixture.tabKey(2)))[0]);
    // A forward's icon isn't a program's: it has no tile.
    try testing.expectEqual(title.Tile.plain, find(try desk.fx.list(.tabs, ""), .{ .kind = .forward, .id = api.testId(api.BlockId, 21).uuid }).?.lead.icons.tile[0]);
    const Moves = struct {
        fn row(d: *fixture.Desk, mode: Mode, key: Key) !Row {
            return find(try d.fx.list(mode, ""), key).?.*;
        }
    };
    const blocked_item: Key = fixture.itemKey(4);
    const working_item: Key = fixture.itemKey(3);
    desk.fx.cfg.notifications.animate = false;
    try testing.expect(!(try Moves.row(&desk, .tabs, fixture.tabKey(4))).hops);
    try testing.expectEqualStrings("", (try Moves.row(&desk, .tabs, fixture.tabKey(4))).chip.msg);
    for ([_]status.By{ .priority, .session }) |by| {
        desk.fx.by = by;
        try testing.expect(!(try Moves.row(&desk, .activity, blocked_item)).hops);
        try testing.expect(!(try Moves.row(&desk, .activity, blocked_item)).scrolls_message);
        try testing.expect((try Moves.row(&desk, .activity, working_item)).scrolls_message);
    }
    desk.fx.cfg.notifications.animate = true;
    desk.fx.motion = false;
    try testing.expect(!(try Moves.row(&desk, .tabs, fixture.tabKey(4))).hops);
    try testing.expectEqualStrings("", (try Moves.row(&desk, .tabs, fixture.tabKey(4))).chip.msg);
    for ([_]status.By{ .priority, .session }) |by| {
        desk.fx.by = by;
        try testing.expect(!(try Moves.row(&desk, .activity, blocked_item)).hops);
        try testing.expect(!(try Moves.row(&desk, .activity, blocked_item)).scrolls_message);
        try testing.expect(!(try Moves.row(&desk, .activity, working_item)).scrolls_message);
    }
    // Nothing on a row can add or take away a column: no field of a row is
    // a column's.
    const info = @typeInfo(Row).@"struct";
    inline for (info.field_names, info.field_types) |name, T| comptime std.debug.assert(T != Columns and !std.mem.eql(u8, name, "icons"));
}

test "rows: the filter keeps a match and the headings above it, collapsed or not; pick takes the first tab or block" {
    var desk: fixture.Desk = undefined;
    try desk.init();
    defer desk.fx.deinit();
    const Expect = struct {
        fn titles(list: List, want: []const []const u8) !void {
            try testing.expectEqual(want.len, list.rows.len);
            for (want, list.rows) |w, row| try testing.expectEqualStrings(w, row.title);
        }
    };
    try Expect.titles(try desk.fx.list(.tabs, "NVI"), &.{ "This Computer", "work", "editor", "Neovim" });
    try Expect.titles(try desk.fx.list(.tabs, "lane"), &.{ "This Computer", "work", "Fix the build" });
    try Expect.titles(try desk.fx.list(.activity, "lane"), &.{ "Blocked", "Fix the build" });
    const cargo = try desk.fx.list(.tabs, "EOV");
    try Expect.titles(cargo, &.{ "This Computer", "work", "Neovim" });
    // The match is the title's first, case-folded; a heading has none unless
    // its own name holds the query, and a match in the grey text marks nothing.
    try testing.expectEqual(@as(?Hit, .{ .start = 1, .len = 3 }), cargo.rows[2].hit);
    try testing.expectEqual(@as(?Hit, null), cargo.rows[0].hit);
    try testing.expectEqual(@as(?Hit, null), (try desk.fx.list(.tabs, "src")).rows[2].hit);
    try testing.expectEqual(@as(?Hit, .{ .start = 1, .len = 2 }), (try desk.fx.list(.tabs, "or")).rows[1].hit);
    try testing.expectEqual(fixture.tabKey(3), pick(cargo).?.key);
    try Expect.titles(try desk.fx.list(.tabs, "src"), &.{ "This Computer", "work", "zsh" });
    try Expect.titles(try desk.fx.list(.tabs, "build log"), &.{ "This Computer", "work", "build log" });
    // A query lists a collapsed session's tabs as if it were open, so no
    // match hides.
    try Expect.titles(try desk.fx.list(.tabs, "tail"), &.{ "This Computer", "logs", "tail" });
    try testing.expectEqual(Kind.detached, pick(try desk.fx.list(.tabs, "build log")).?.key.kind);
    try testing.expectEqual(@as(usize, 14), (try desk.fx.list(.tabs, "work")).rows.len);
    try testing.expectEqual(@as(usize, 0), (try desk.fx.list(.tabs, "nothing")).rows.len);
    const unfiltered = try desk.fx.list(.tabs, "");
    try testing.expectEqual(fixture.tabKey(1), pick(unfiltered).?.key);
    try testing.expectEqualStrings("", find(try desk.fx.list(.tabs, "lane"), fixture.tabKey(4)).?.chip.msg);

    try Expect.titles(try desk.fx.list(.activity, "blocked"), &.{ "Blocked", "Fix the build" });
    try Expect.titles(try desk.fx.list(.activity, "htop"), &.{ "Done", "htop" });
    const split_tab: *api.Window = @constCast(desk.box.view(desk.work).?.window(fixture.window(3)).?);
    const unnamed = split_tab.label;
    split_tab.label = "release";
    const by_tab_name = try desk.fx.list(.activity, "Release");
    try Expect.titles(by_tab_name, &.{ "Working", "cargo", "link step" });
    try testing.expectEqual(@as(?Hit, null), by_tab_name.rows[1].hit);
    const picks = try anything(desk.fx.arena.allocator(), desk.fx.input(.tabs, ""));
    var found_by_tab: usize = 0;
    for (picks.items) |it| found_by_tab += @intFromBool(it.segment == 2 and std.mem.endsWith(u8, it.words, " work release") or std.mem.endsWith(u8, it.words, " work release link step"));
    try testing.expectEqual(@as(usize, 2), found_by_tab);
    for ([_]u2{ 1, 2 }) |segment| {
        errdefer std.debug.print("segment {d}\n", .{segment});
        try testing.expect((try palette.rank(desk.fx.arena.allocator(), "elease", picks.items, segment)).len > 0);
    }
    split_tab.label = unnamed;
    const reported = pick(try desk.fx.list(.activity, ""));
    try testing.expect(std.meta.eql(desk.reported(4), reported.?.target));

    var bare: fixture.Fixture = undefined;
    bare.init();
    defer bare.deinit();
    const nothing = try bare.list(.activity, "");
    const note: Row = .{ .key = .{ .kind = .note, .id = @splat(0) }, .title = "No Activity", .second = "No processes are reporting activity" };
    try fixture.expectRows(&.{note}, nothing.rows);
    try testing.expectEqual(@as(?*const Row, null), pick(nothing));
    _ = try bare.session(try bare.host("quiet", .up), 1, "idle", &.{.{ .n = 1, .process = "zsh" }});
    try fixture.expectRows(&.{note}, (try bare.list(.activity, "")).rows);
    bare.by = .session;
    try fixture.expectRows(&.{note}, (try bare.list(.activity, "")).rows);
}

test "rows: a drop lands a tab before or after another, in another session, or a session before another, only within one up host, and only from the tabs list" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const a = try fx.host("a", .up);
    const b = try fx.host("b", .up);
    const c = try fx.host("c", .{ .down = .{ .reason = .refused, .since_wall_ms = 0 } });
    const s1 = try fx.session(a, 1, "one", &.{ .{ .n = 1, .process = "zsh", .state = .blocked }, .{ .n = 2, .process = "zsh" }, .{ .n = 3, .process = "zsh" } });
    const s2 = try fx.session(a, 2, "two", &.{.{ .n = 4, .process = "zsh" }});
    const s3 = try fx.session(a, 3, "three", &.{});
    _ = try fx.session(b, 4, "other", &.{.{ .n = 5, .process = "zsh" }});
    _ = try fx.session(c, 5, "down", &.{.{ .n = 6, .process = "zsh" }});
    try fx.store.refused.append(fx.arena.allocator(), .{ .listed_id = try fx.arena.allocator().dupe(u8, "host:sock"), .label = try fx.arena.allocator().dupe(u8, "sock"), .why = .socket_only });
    const list = try fx.list(.tabs, "");
    const sess = struct {
        fn key(id: api.SessionId) Key {
            return .{ .kind = .session, .id = id.uuid };
        }
    }.key;
    // Within a session: before the tab dropped on, or before the one after
    // it from below; null on itself and where the tab would stay.
    const m = Drop{ .move_window = .{ .host = a.handle, .session = s1, .window = fixture.window(1), .before = fixture.window(3) } };
    try testing.expectEqual(@as(?Drop, m), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(3), false));
    try testing.expectEqual(@as(?Drop, .{ .move_window = .{ .host = a.handle, .session = s1, .window = fixture.window(1), .before = null } }), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(3), true));
    try testing.expectEqual(@as(?Drop, .{ .move_window = .{ .host = a.handle, .session = s1, .window = fixture.window(3), .before = fixture.window(1) } }), drop(&fx.store, list, fixture.tabKey(3), fixture.tabKey(1), false));
    try testing.expectEqual(@as(?Drop, .{ .move_window = .{ .host = a.handle, .session = s1, .window = fixture.window(3), .before = fixture.window(2) } }), drop(&fx.store, list, fixture.tabKey(3), fixture.tabKey(1), true));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(1), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(2), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(2), fixture.tabKey(1), true));
    // On a heading: the session's first place, in its own session too.
    try testing.expectEqual(@as(?Drop, .{ .move_window = .{ .host = a.handle, .session = s1, .window = fixture.window(3), .before = fixture.window(1) } }), drop(&fx.store, list, fixture.tabKey(3), sess(s1), true));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), sess(s1), false));
    // Another session of the host: a transfer, before the tab, after it, or
    // at an empty session's end.
    try testing.expectEqual(@as(?Drop, .{ .transfer = .{ .host = a.handle, .from = s1, .to = s2, .window = fixture.window(2), .before = fixture.window(4) } }), drop(&fx.store, list, fixture.tabKey(2), fixture.tabKey(4), false));
    try testing.expectEqual(@as(?Drop, .{ .transfer = .{ .host = a.handle, .from = s1, .to = s2, .window = fixture.window(2), .before = null } }), drop(&fx.store, list, fixture.tabKey(2), fixture.tabKey(4), true));
    try testing.expectEqual(@as(?Drop, .{ .transfer = .{ .host = a.handle, .from = s1, .to = s2, .window = fixture.window(2), .before = fixture.window(4) } }), drop(&fx.store, list, fixture.tabKey(2), sess(s2), false));
    try testing.expectEqual(@as(?Drop, .{ .transfer = .{ .host = a.handle, .from = s2, .to = s3, .window = fixture.window(4), .before = null } }), drop(&fx.store, list, fixture.tabKey(4), sess(s3), true));
    // The order a drop is placed by is rex's, not the list's: a fold hides
    // the tab it lands before.
    try fx.collapsed.set(fx.arena.allocator(), a.key.?, s2, true);
    try testing.expectEqual(@as(?Drop, .{ .transfer = .{ .host = a.handle, .from = s1, .to = s2, .window = fixture.window(2), .before = fixture.window(4) } }), drop(&fx.store, try fx.list(.tabs, ""), fixture.tabKey(2), sess(s2), true));
    // A session before another, or last; null on itself and in place.
    try testing.expectEqual(@as(?Drop, .{ .move_session = .{ .host = a.handle, .session = s1, .before = s3 } }), drop(&fx.store, list, sess(s1), sess(s3), false));
    try testing.expectEqual(@as(?Drop, .{ .move_session = .{ .host = a.handle, .session = s1, .before = null } }), drop(&fx.store, list, sess(s1), sess(s3), true));
    try testing.expectEqual(@as(?Drop, .{ .move_session = .{ .host = a.handle, .session = s3, .before = s1 } }), drop(&fx.store, list, sess(s3), sess(s1), false));
    try testing.expectEqual(@as(?Drop, .{ .move_session = .{ .host = a.handle, .session = s3, .before = s2 } }), drop(&fx.store, list, sess(s3), sess(s1), true));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, sess(s1), sess(s1), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, sess(s1), sess(s2), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, sess(s3), sess(s2), true));
    // Nowhere else: another host's tab or heading, a host that isn't up, a
    // heading on a tab and a tab on a host row, a block that isn't a tab, and
    // Activity, which takes no drop.
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(5), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), sess(api.testId(api.SessionId, 4)), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, sess(s1), sess(api.testId(api.SessionId, 4)), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(6), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, sess(s1), fixture.tabKey(2), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), hostKey(a), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), refusedKey("host:sock"), false));
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, list, fixture.tabKey(1), fixture.tabKey(99), false));
    try testing.expect(!draggable(list, fixture.tabKey(6)));
    try testing.expect(!draggable(list, hostKey(a)));
    try testing.expect(!draggable(list, fixture.tabKey(99)));
    fx.by = .session;
    const by_session = try fx.list(.activity, "");
    try testing.expect(find(by_session, sess(s1)) != null);
    try testing.expect(find(by_session, sess(s3)) != null);
    try testing.expectEqual(@as(?Drop, null), drop(&fx.store, by_session, sess(s1), sess(s3), false));
}

test "rows: the footer's menu picks and leaves out hosts, and a host that never connected has no row" {
    const a = testing.allocator;
    // All and Online replace the filter; a host picked while either is
    // ticked is chosen alone; another adds, a chosen one is taken away, and
    // the last taken away goes back to All Hosts.
    const far: store.HostKey = @fromBackingInt(@intCast(0));
    const box: store.HostKey = @fromBackingInt(@intCast(1));
    var f = try pickHost(.online, a, .{ .host = far });
    defer freeFilter(a, f);
    try testing.expectEqualSlices(store.HostKey, &.{far}, f.chosen);
    const two = try pickHost(f, a, .{ .host = box });
    freeFilter(a, f);
    f = two;
    try testing.expectEqualSlices(store.HostKey, &.{ far, box }, f.chosen);
    const one = try pickHost(f, a, .{ .host = far });
    freeFilter(a, f);
    f = one;
    try testing.expectEqualSlices(store.HostKey, &.{box}, f.chosen);
    const none = try pickHost(f, a, .{ .host = box });
    freeFilter(a, f);
    f = none;
    f = try pickHost(f, a, .{ .host = box });
    try testing.expect((try pickHost(f, a, .online)) == .online and (try pickHost(f, a, .all)) == .all);
    // A host removed that isn't chosen leaves the choice as it is; a chosen
    // one leaves it, and the last to go leaves All Hosts.
    dropChosen(a, &f, far);
    try testing.expectEqualSlices(store.HostKey, &.{box}, f.chosen);
    dropChosen(a, &f, box);
    try testing.expect(f == .all);

    var desk: fixture.Desk = undefined;
    try desk.init();
    defer desk.fx.deinit();
    const run = try desk.fx.store.runKey(null);
    const kept = try keptFilter(desk.fx.arena.allocator(), &desk.fx.store, .{ .chosen = &.{ desk.far.key.?, run } });
    try testing.expect(kept.chosen.len == 1 and std.mem.eql(u8, kept.chosen[0], "key:far"));
    // Never connected: left out of both lists and of the menu; a disconnected
    // host that never was up this run is still listed.
    var items: [actions.max_menu]actions.MenuItem = undefined;
    var text: [256]u8 = undefined;
    const menu = filterMenu(&items, &text, &desk.fx.store, .{ .chosen = &.{desk.far.key.?} });
    try testing.expectEqual(@as(usize, 6), menu.len);
    try testing.expect(std.mem.eql(u8, menu[0].label.?, "All Hosts") and menu[0].ticked == false and menu[1].ticked == false);
    try testing.expectEqualStrings("network-workgroup-symbolic", menu[0].icon);
    try testing.expectEqualStrings("network-transmit-receive-symbolic", menu[1].icon);
    try testing.expect(std.mem.eql(u8, menu[2].label.?, "This Computer") and menu[2].ticked == false and menu[2].section == 1 and std.mem.eql(u8, menu[2].icon, "nom-host-laptop-symbolic"));
    try testing.expect(std.mem.eql(u8, menu[3].label.?, "far") and menu[3].ticked == true and std.mem.eql(u8, menu[3].icon, "nom-prompt-server-symbolic"));
    try testing.expectEqual(desk.far, filterHost(&desk.fx.store, 1).?);
    try testing.expect(filterMenu(&items, &text, &desk.fx.store, .all)[0].ticked == true and filterMenu(&items, &text, &desk.fx.store, .online)[1].ticked == true);
    // Online: the hosts that are up, with no group of disconnected ones and
    // no listed entry nom can't dial. A chosen host alone: its rows only.
    desk.fx.hosts = .all;
    desk.box.first_listed = true;
    const every_host = try desk.fx.list(.tabs, "");
    try testing.expect(every_host.scope.? != (try desk.fx.list(.tabs, "src")).scope.?);
    try testing.expectEqual(@as(?u64, null), (try desk.fx.list(.activity, "")).scope);
    desk.fx.hosts = .online;
    const online = try desk.fx.list(.tabs, "");
    try testing.expect(online.scope.? != every_host.scope.?);
    for (online.rows) |row| try testing.expect(row.key.kind != .host_group and row.key.kind != .host or std.mem.eql(u8, row.title, "This Computer"));
    try testing.expect(find(online, hostKey(desk.far)) == null and find(online, refusedKey("host:sock")) == null and find(online, fixture.tabKey(1)) != null);
    desk.fx.hosts = .{ .chosen = &.{desk.rest.key.?} };
    const chosen = try desk.fx.list(.tabs, "");
    desk.fx.hosts = .{ .chosen = &.{desk.far.key.?} };
    try testing.expect((try desk.fx.list(.tabs, "")).scope.? != chosen.scope.?);
    desk.fx.hosts = .{ .chosen = &.{desk.rest.key.?} };
    try testing.expect(chosen.rows.len == 1 and chosen.rows[0].key.kind == .host_group and chosen.rows[0].fold == .closed and std.mem.eql(u8, chosen.rows[0].title, "1 Disconnected Host"));
    desk.fx.hosts = .{ .chosen = &.{desk.far.key.?} };
    try testing.expect(find(try desk.fx.list(.tabs, ""), fixture.tabKey(1)) == null and find(try desk.fx.list(.tabs, ""), hostKey(desk.far)) != null);
    // Activity leaves out what the filter does: the host's rows and groups.
    try testing.expect(find(try desk.fx.list(.activity, ""), fixture.itemKey(4)) == null);
}

test "rows: the tabs list has no scope for rows to travel in until this computer's sessions, tabs and hosts have each been answered, whichever comes last, and keeps one from then on" {
    const Boot = struct {
        const Asked = enum { first_blocks, second_view, second_blocks, hosts };

        fn run(order: [4]Asked) !void {
            var fx: fixture.Fixture = undefined;
            fx.init();
            defer fx.deinit();
            defer fx.store.deinit();
            const a = fx.arena.allocator();
            const own = try fx.store.addHost("box", "", &test_store.nowhere, .{});
            own.link.up_gen = 1;
            const first = api.testId(api.SessionId, 1);
            const second = api.testId(api.SessionId, 2);
            const tab =
                \\{{"revision":1,"session_id":"{f}","label":"{s}","windows":[{{"window_id":"{f}","layers":[{{"kind":"tiled","blocks":[]}}]}}]}}
            ;

            test_store.upWith(&fx.store, own, .{ .gen = 1, .body = try std.fmt.allocPrint(a,
                \\{{"attach_all":{{"sessions":[{{"session_id":"{f}","label":"main"}},{{"session_id":"{f}","label":"work"}}]}},
                \\"attached_sessions":[{{"session":{{"session_id":"{f}","label":"main"}},"view":{s}}}]}}
            , .{ first, second, first, try std.fmt.allocPrint(a, tab, .{ first, "main", api.testId(api.WindowId, 1) }) }) });
            for (order) |asked| {
                try testing.expectEqual(@as(?u64, null), (try fx.list(.tabs, "")).scope);
                switch (asked) {
                    .first_blocks => try answer(&fx, own, own.asking(.list_blocks, first).?.key_ptr.*, "\"payload\":{\"blocks\":[]}"),
                    .second_view => try answer(&fx, own, own.asking(.view, second).?.key_ptr.*, try std.fmt.allocPrint(a, "\"payload\":" ++ tab, .{ second, "work", api.testId(api.WindowId, 2) })),
                    .second_blocks => try answer(&fx, own, own.asking(.list_blocks, second).?.key_ptr.*, "\"error\":{\"code\":\"internal\",\"message\":\"m\",\"status\":500}"),
                    .hosts => try answer(&fx, own, test_store.pendingId(own, "hosts.list").?, "\"payload\":{\"hosts\":[]}"),
                }
            }
            const listed = (try fx.list(.tabs, "")).scope orelse return error.TestNoScope;
            fx.store.fetchView(own, second);
            try testing.expect(own.asking(.view, second) != null);
            try answer(&fx, own, test_store.pendingId(own, "client.list").?, "\"payload\":{}");
            try testing.expectEqual(listed, (try fx.list(.tabs, "")).scope);
        }

        fn answer(fx: *fixture.Fixture, h: *store.Host, id: u64, outcome: []const u8) !void {
            const text = try std.fmt.allocPrint(fx.arena.allocator(), "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":2,{s}}}", .{ id, outcome });
            fx.store.apply(h, .{ .message = .{ .text = text, .rx_ns = 0 } });
        }
    };
    for ([_][4]Boot.Asked{
        .{ .first_blocks, .second_view, .second_blocks, .hosts },
        .{ .first_blocks, .second_blocks, .hosts, .second_view },
        .{ .first_blocks, .second_view, .hosts, .second_blocks },
    }) |order| try Boot.run(order);
}
