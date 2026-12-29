//! Test fixture: a store of hosts, sessions and tabs with no server behind it.
//! It also holds the rest of what `rows.build` reads, and the helpers the tests of rows, kept, status, card, config, hover, insert_path, iterm, keymap, layout, pane_paint, place, press, settings, title, toasts, typing and update check with.
//! Building block: The desk fixture.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const rex = @import("../rex/host.zig");
const endpoint = @import("../rex/endpoint.zig");
const test_store = @import("test_store.zig");
const place_mod = @import("place.zig");
const status = @import("status.zig");
const rows = @import("rows.zig");
const forwards = @import("forwards.zig");
const config = @import("config.zig");
const title = @import("title.zig");
const keymap = @import("keymap.zig");
const kept_mod = @import("kept.zig");
const insert_path = @import("insert_path.zig");
const update_mod = @import("update.zig");
const card = @import("card.zig");
const layout = @import("layout.zig");
const pane_paint = @import("pane_paint.zig");
const press = @import("press.zig");
const settings = @import("settings.zig");
const toasts = @import("toasts.zig");
const typing = @import("typing.zig");
const actions = @import("actions.zig");
const keys = @import("../term/keys.zig");

pub const release_feed = "https://example.com/o/nom/releases/latest";
pub const release_newest = "https://example.com/o/nom/releases/tag/v0.0.10";

const testing = std.testing;

/// A tab of the fixture: a window holding one block (both numbered n),
/// with the facts that decide what the tab shows. `label` names the window,
/// `block_label` the block, and `title` is the one its program set.
pub const TabSpec = struct {
    n: u48,
    label: []const u8 = "",
    block_label: []const u8 = "",
    creator: []const u8 = api.terminal_creator,
    drop: ?[]const []const u8 = null,
    availability: ?api.Availability = null,
    title: []const u8 = "",
    title_owner: []const u8 = "",
    process: []const u8 = "",
    cwd: []const u8 = "",
    state: ?store.Facts.State = null,
    unseen: bool = false,
    unread: bool = false,
    muted: bool = false,
    host_id: []const u8 = "",
    /// The root record's progress, app, kind, message and updated_at.
    progress: ?u7 = null,
    app: []const u8 = "",
    kind: store.Facts.Kind = .none,
    msg: []const u8 = "",
    updated_ms: i64 = 0,
    /// Child records of the block, after the root; each inherits the root's
    /// app, as effective_app does.
    children: []const Child = &.{},
    /// More panes in the tab after the first, each a block numbered n; only
    /// their block and facts fields are read.
    more_blocks: []const TabSpec = &.{},
    /// The block the tab focuses, by its n; 0 for its first.
    focus: u48 = 0,
};

pub const Child = struct {
    id: []const u8,
    state: store.Facts.State,
    msg: []const u8 = "",
    title: []const u8 = "",
    app: []const u8 = "",
    progress: ?u7 = null,
};

pub const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    store: store.Store,
    place: place_mod.Place,
    collapsed: rows.Collapsed = .{},
    attention: status.Attention = .{},
    cfg: config.Config = .{},
    own: []const forwards.Own = &.{},
    machine: []const u8 = "here",
    by: status.By = .priority,
    paused_open: bool = false,
    motion: bool = true,
    hosts: rows.HostFilter = .all,

    pub fn init(self: *Fixture) void {
        self.* = .{
            .arena = .init(testing.allocator),
            .store = .{ .alloc = testing.allocator, .wake = .{ .func = @import("../rex/test_data.zig").noWake } },
            .place = .{ .alloc = testing.allocator },
        };
        self.store.alloc = self.arena.allocator();
    }

    pub fn deinit(self: *Fixture) void {
        self.place.deinit();
        self.arena.deinit();
    }

    /// A host named `name`, whose key is "key:" and the name: never the name,
    /// so what is kept by name rather than key shows.
    pub fn host(self: *Fixture, name: []const u8, conn: store.Conn) !*store.Host {
        const a = self.arena.allocator();
        const link = try a.create(rex.Host);
        link.line.tries = try a.dupe(endpoint.Try, &test_store.nowhere);
        const h = try a.create(store.Host);
        h.* = .{ .store = &self.store, .name = try a.dupe(u8, name), .listed_id = &.{}, .key = try self.store.keyOf(try std.fmt.allocPrint(a, "key:{s}", .{name})), .handle = self.store.newHandle(), .link = link, .conn = conn, .ever_up = true };
        try self.store.hosts.append(a, h);
        return h;
    }

    pub fn session(self: *Fixture, h: *store.Host, n: u48, label: []const u8, specs: []const TabSpec) !api.SessionId {
        const a = self.arena.allocator();
        const id = api.testId(api.SessionId, n);
        try h.sessions.append(a, .{ .id = id, .label = try a.dupe(u8, label) });
        const windows = try a.alloc(api.Window, specs.len);
        for (specs, windows) |t, *w| {
            const b = api.testId(api.BlockId, t.n);
            const blocks = try a.alloc(api.Block, 1 + t.more_blocks.len);
            for (blocks, 0..) |*block, i| {
                const p = if (i == 0) t else t.more_blocks[i - 1];
                block.* = .{ .block_id = api.testId(api.BlockId, p.n), .label = p.block_label, .creator_name = p.creator, .host_id = p.host_id, .drop = p.drop, .availability = p.availability };
                try h.facts.put(a, block.block_id.?, try facts(a, p));
            }
            const layers = try a.dupe(api.Layer, &.{.{ .kind = "tiled", .blocks = blocks }});
            w.* = .{ .window_id = api.testId(api.WindowId, t.n), .label = t.label, .focused_block_id = if (t.focus != 0) api.testId(api.BlockId, t.focus) else b, .layers = layers };
            if (t.unseen) try self.attention.unseen.put(a, .{ .host = h.key.?, .block = b }, {});
            if (t.unread) try self.attention.unread.put(a, .{ .host = h.key.?, .window = w.window_id.? }, {});
            if (t.muted) try self.attention.muted.put(a, .{ .host = h.key.?, .window = w.window_id.? }, {});
        }
        const held = try a.create(store.HeldView);
        held.* = .{ .arena = undefined, .view = .{ .revision = 1, .session_id = id, .windows = windows } };
        try h.views.put(a, id, .{ .held = held });
        return id;
    }

    fn facts(a: std.mem.Allocator, p: TabSpec) !store.Facts {
        var f: store.Facts = .{ .title = @constCast(p.title), .title_owner = @constCast(p.title_owner), .process = @constCast(p.process), .cwd = @constCast(p.cwd), .home = @constCast("/home/a"), .status_known = true };
        if (p.state) |state| try f.status.append(a, .{ .id = @constCast(""), .state = state, .progress = p.progress, .app = @constCast(p.app), .effective_app = @constCast(p.app), .kind = p.kind, .msg = @constCast(p.msg), .updated_ms = p.updated_ms });
        for (p.children) |ch| try f.status.append(a, .{
            .id = @constCast(ch.id),
            .state = ch.state,
            .title = @constCast(ch.title),
            .progress = ch.progress,
            .app = @constCast(ch.app),
            .effective_app = @constCast(if (ch.app.len > 0) ch.app else p.app),
            .msg = @constCast(ch.msg),
        });
        return f;
    }

    pub fn input(self: *Fixture, mode: rows.Mode, query: []const u8) rows.Input {
        return .{ .store = &self.store, .place = &self.place, .collapsed = &self.collapsed, .attention = &self.attention, .cfg = &self.cfg, .mode = mode, .by = self.by, .query = query, .own = self.own, .machine = self.machine, .paused_open = self.paused_open, .hosts = self.hosts, .motion = self.motion };
    }

    pub fn list(self: *Fixture, mode: rows.Mode, query: []const u8) !rows.List {
        return rows.build(self.arena.allocator(), self.input(mode, query));
    }

    pub fn bar(self: *Fixture) !rows.List {
        return rows.bar(self.arena.allocator(), self.input(.tabs, ""));
    }
};

pub fn window(n: u48) api.WindowId {
    return api.testId(api.WindowId, n);
}

pub fn tabKey(n: u48) rows.Key {
    return .{ .kind = .tab, .id = window(n).uuid };
}

pub fn itemKey(pane_n: u48) rows.Key {
    return .{ .kind = .item, .id = api.testId(api.BlockId, pane_n).uuid };
}

/// Checks a list row by row, each row whole: every field of `Row`, hosts by
/// identity.
pub fn expectRows(want: []const rows.Row, got: []const rows.Row) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len) {
            std.debug.print("row {d} (\"{s}\") is missing\n", .{ i, w.title });
            return error.TestExpectedEqual;
        }
        errdefer std.debug.print("row {d} (\"{s}\") differs\n", .{ i, w.title });
        try expectRow(w, got[i]);
    }
    try testing.expectEqual(want.len, got.len);
}

fn expectRow(want: rows.Row, got: rows.Row) !void {
    const info = @typeInfo(rows.Row).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        const w = @field(want, name);
        const g = @field(got, name);
        switch (T) {
            []const u8 => try testing.expectEqualStrings(w, g),
            rows.Chip => {
                inline for (.{ "kind", "msg" }) |f| try testing.expectEqualStrings(@field(w, f), @field(g, f));
                try testing.expectEqual(w.shape, g.shape);
            },
            rows.Lead => {
                try testing.expectEqual(std.meta.activeTag(w), std.meta.activeTag(g));
                switch (w) {
                    .icons => |s| {
                        try testing.expectEqual(s.n, g.icons.n);
                        try testing.expectEqual(s.pie, g.icons.pie);
                        try testing.expectEqualSlices(title.Tile, s.tile[0..s.n], g.icons.tile[0..s.n]);
                        for (s.names[0..s.n], g.icons.names[0..s.n]) |x, y| try testing.expectEqualStrings(x, y);
                    },
                    .host => |h| {
                        try testing.expectEqual(h.mark, g.host.mark);
                        try testing.expectEqualStrings(h.icon, g.host.icon);
                    },
                    .none => {},
                }
            },
            else => if (!std.meta.eql(w, g)) {
                std.debug.print("{s}: expected {any}, found {any}\n", .{ name, w, g });
                return error.TestExpectedEqual;
            },
        }
    }
}

/// A lead as the default config draws it: the program's own tile.
pub fn progLead(icon: [:0]const u8) rows.Lead {
    var lead = rows.Lead.one(icon);
    for (title.icons) |row| if (std.mem.eql(u8, row.icon, icon)) {
        lead.icons.tile[0] = row.tile;
    };
    return lead;
}

pub const neovim_icon = "nom-program-neovim-symbolic";
pub const shell_icon = "nom-program-shell-symbolic";
pub const build_icon = "nom-program-build-symbolic";
pub const rust_icon = "nom-program-rust-symbolic";
pub const zig_icon = "nom-program-zig-symbolic";
pub const claude_icon = "nom-program-claude-symbolic";
pub const forward_icon = "network-transmit-receive-symbolic";
pub const pager_icon = "nom-program-pager-symbolic";

/// Table A's store: an up host with a shown session holding a tab in each
/// state (the named one's program and the agent's set titles, the agent's
/// block has a label, a shell set the idle one's title, and the working one
/// has four panes, the third focused, and a progress), a collapsed session,
/// an empty one, detached blocks and forwards, then a connecting host, a
/// down one whose session and tab stay listed, and a listed entry nom
/// can't dial.
pub const Desk = struct {
    fx: Fixture,
    box: *store.Host,
    far: *store.Host,
    rest: *store.Host,
    gone: *store.Host,
    old: api.SessionId,
    work: api.SessionId,
    logs: api.SessionId,
    empty: api.SessionId,

    pub fn init(self: *Desk) !void {
        self.fx.init();
        errdefer self.fx.deinit();
        const fx = &self.fx;
        self.box = try fx.host("box", .up);
        self.work = try fx.session(self.box, 1, "work", &.{
            .{ .n = 1, .label = "editor", .process = "nvim", .title = "notes.md" },
            .{ .n = 2, .process = "zsh", .cwd = "/home/a/src", .state = .idle, .title = "a@box: ~/src", .title_owner = "zsh" },
            .{ .n = 3, .process = "cargo", .state = .working, .msg = "Building", .progress = 40, .focus = 12, .more_blocks = &.{ .{ .n = 11, .process = "make", .title = "link step", .state = .working, .msg = "Linking" }, .{ .n = 12, .process = "nvim" }, .{ .n = 13, .process = "less" } } },
            .{ .n = 4, .block_label = "lane", .process = "claude", .title = "Fix the build", .state = .blocked, .progress = 70, .kind = .permission, .msg = " Allow\n\u{202e}edit? ", .updated_ms = -120_000 },
            .{ .n = 5, .process = "make", .state = .@"error", .msg = "2 tests failed" },
            .{ .n = 6, .process = "zig", .state = .done, .msg = "Built", .unseen = true, .updated_ms = -30_000 },
            .{ .n = 7, .process = "htop", .state = .done },
            .{ .n = 9, .process = "less", .unread = true, .muted = true },
        });
        const a = fx.arena.allocator();
        try self.box.facts.put(a, api.testId(api.BlockId, 20), .{ .title = @constCast("build log") });
        try self.box.facts.put(a, api.testId(api.BlockId, 21), .{ .tunnel = .{ .flavor = "dial", .client_address = "127.0.0.1:41183", .target = "db:5432" } });
        try self.box.facts.put(a, api.testId(api.BlockId, 22), .{ .tunnel = .{ .flavor = "dial" } });
        try self.box.facts.put(a, api.testId(api.BlockId, 23), .{ .tunnel = .{ .flavor = "dial", .client_address = "127.0.0.1:50023", .target = "db:5432", .last_owner = api.testId(api.ClientId, 10) } });
        try self.box.facts.put(a, api.testId(api.BlockId, 24), .{ .tunnel = .{ .flavor = "dial", .client_address = "127.0.0.1:50024", .target = "db:5432", .last_owner = api.testId(api.ClientId, 11) } });
        try self.box.facts.put(a, api.testId(api.BlockId, 25), .{ .tunnel = .{ .flavor = "dial", .client_address = "127.0.0.1:50025", .target = "db:6379", .last_owner = api.testId(api.ClientId, 12) } });
        try self.box.clients.put(a, api.testId(api.ClientId, 9), "here");
        try self.box.clients.put(a, api.testId(api.ClientId, 11), "");
        self.box.clients_known = true;
        self.fx.own = try a.dupe(forwards.Own, &.{.{ .host = "key:box", .session = api.testId(api.SessionId, 1), .port = 41183 }});
        const listed = try a.create(store.HeldListed);
        listed.* = .{
            .arena = undefined,
            .blocks = try a.dupe(api.ListedBlock, &.{
                .{ .block_id = api.testId(api.BlockId, 1), .creator_name = api.terminal_creator, .placement = "placed" },
                .{ .block_id = api.testId(api.BlockId, 20), .creator_name = api.terminal_creator, .label = "shell" },
                .{ .block_id = api.testId(api.BlockId, 21), .creator_name = api.tunnel_creator, .owner = api.testId(api.ClientId, 9) },
                .{ .block_id = api.testId(api.BlockId, 22), .creator_name = api.tunnel_creator, .label = "fwd -L 127.0.0.1:0:db:5432" },
                // Another client's live forward, an away one whose client is
                // still on the server, and an orphan whose client has left.
                .{ .block_id = api.testId(api.BlockId, 23), .creator_name = api.tunnel_creator, .owner = api.testId(api.ClientId, 10) },
                .{ .block_id = api.testId(api.BlockId, 24), .creator_name = api.tunnel_creator },
                .{ .block_id = api.testId(api.BlockId, 25), .creator_name = api.tunnel_creator },
                .{ .block_id = api.testId(api.BlockId, 26), .creator_name = api.audio_creator, .label = "microphone" },
                .{ .block_id = api.testId(api.BlockId, 27), .creator_name = api.audio_creator, .label = "speaker" },
                .{ .block_id = api.testId(api.BlockId, 28), .creator_name = api.terminal_creator, .placement = "placed" },
            }),
        };
        try self.box.listed.put(a, self.work, listed);
        self.logs = try fx.session(self.box, 2, "logs", &.{.{ .n = 8, .process = "tail" }});
        try fx.collapsed.set(a, self.box.key.?, self.logs, true);
        self.empty = try fx.session(self.box, 3, "empty", &.{});
        self.far = try fx.host("far", .connecting);
        self.far.listed_id = try a.dupe(u8, "host:far");
        self.far.icon = try a.dupe(u8, "server.rack");
        try fx.collapsed.toggleHost(a, self.far.key.?);
        self.gone = try fx.host("gone", .{ .down = .{ .reason = .refused, .since_wall_ms = 0, .failed = true } });
        self.gone.listed_id = try a.dupe(u8, "host:gone");
        self.rest = try fx.host("rest", .paused);
        self.rest.listed_id = try a.dupe(u8, "host:rest");
        self.rest.icon = try a.dupe(u8, "desktopcomputer");
        // A host that has never connected: no row.
        const never = try fx.host("never", .connecting);
        never.ever_up = false;
        never.listed_id = try a.dupe(u8, "host:never");
        // Its tab's marks wait while it is down, drawn nowhere.
        self.old = try fx.session(self.gone, 4, "old", &.{.{ .n = 10, .process = "zsh", .unseen = true, .unread = true, .muted = true }});
        try fx.store.refused.append(a, .{ .listed_id = try a.dupe(u8, "host:sock"), .label = try a.dupe(u8, "sock"), .why = .socket_only });
        _ = try fx.place.show(self.box.key.?, self.work, true);
        _ = try fx.place.showTab(self.work, window(2), false);
    }

    pub fn tab(self: *const Desk, n: u48) rows.Target {
        return .{ .tab = .{ .host = self.box.handle, .session = self.work, .window = window(n) } };
    }

    pub fn reported(self: *const Desk, n: u48) rows.Target {
        return self.reportedIn(n, n);
    }

    pub fn reportedIn(self: *const Desk, tab_n: u48, pane_n: u48) rows.Target {
        return .{ .tab = .{ .host = self.box.handle, .session = self.work, .window = window(tab_n), .block = api.testId(api.BlockId, pane_n) } };
    }

    pub fn detached(self: *const Desk, n: u48) rows.Target {
        return .{ .block = .{ .host = self.box.handle, .session = self.work, .block = api.testId(api.BlockId, n) } };
    }
};

pub fn groupKey(summary: store.Facts.State) rows.Key {
    return rowKey(.group, @backingInt(summary));
}

/// Rewrites the binding on a physical digit key.
pub fn rebind(km: *keymap.Keymap, code: []const u8, action: []const u8, args: ?[]const u8) !void {
    for (km.bindings) |*b| if (b.keys[0].code and std.mem.eql(u8, b.keys[0].key, code)) {
        b.action = action;
        b.args = if (args) |text| try std.json.parseFromSliceLeaky(std.json.Value, km.arena.allocator(), text, .{}) else null;
    };
}

pub const Owners = struct {
    fx: Fixture = undefined,
    recents: insert_path.Recents = .{},
    choices: kept_mod.Choices = .{ .alloc = testing.allocator },
    update: update_mod.Check = .{ .alloc = testing.allocator, .version = "0.0.9", .feed = release_feed },

    pub fn init(self: *Owners) void {
        self.* = .{};
        self.fx.init();
    }

    pub fn deinit(self: *Owners) void {
        self.choices.deinit();
        self.update.deinit();
        self.recents.deinit();
        self.fx.attention.deinit(testing.allocator);
        self.fx.collapsed.deinit(testing.allocator);
        self.fx.deinit();
    }

    pub fn kept(self: *Owners) kept_mod.Kept {
        return .{ .store = &self.fx.store, .place = &self.fx.place, .attention = &self.fx.attention, .collapsed = &self.fx.collapsed, .recents = &self.recents, .choices = &self.choices, .update = &self.update };
    }

    pub fn setMoves(self: *Owners, last: *u32, comptime field: kept_mod.Choices.Plain, value: @FieldType(kept_mod.Choices, @tagName(field))) !void {
        self.choices.set(field, value);
        try testing.expect(self.moved(last));
        self.choices.set(field, value);
        try testing.expect(!self.moved(last));
    }

    pub fn moved(self: *Owners, last: *u32) bool {
        const now = self.kept().gen();
        defer last.* = now;
        return now != last.*;
    }
};

/// A write that keeps each put it is handed and answers only when the
/// test answers `Saver.written`.
pub const Recorder = struct {
    arena: std.mem.Allocator,
    writes: std.ArrayList(kept_mod.Put) = .empty,

    pub fn write(ctx: ?*anyopaque, p: kept_mod.Put) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx.?));
        const bytes = if (p.bytes) |held| self.arena.dupe(u8, held) catch @panic("oom") else null;
        self.writes.append(self.arena, .{ .kind = p.kind, .path = self.arena.dupe(u8, p.path) catch @panic("oom"), .bytes = bytes }) catch @panic("oom");
    }

    pub fn last(self: *const Recorder) []const u8 {
        return self.writes.items[self.writes.items.len - 1].bytes.?;
    }

    /// The paths and bytes written from the nth write on, as "path=bytes"
    /// lines, a delete as "path=-".
    pub fn since(self: *const Recorder, n: usize) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (self.writes.items[n..]) |p| try out.print(self.arena, "{s}={s}\n", .{ p.path, p.bytes orelse "-" });
        return out.items;
    }
};

/// A block's root record: as its answer had it, or reported by an event
/// through the store.
pub fn setState(s: *store.Store, h: *store.Host, block: api.BlockId, state: store.Facts.State, event: bool) !void {
    var buf: [96]u8 = undefined;
    if (event) return report(s, h, block, 1, "program_status_changed", try std.fmt.bufPrint(&buf, "{{\"id\":\"\",\"record\":{{\"state\":\"{t}\"}}}}", .{state}));
    const f = h.facts.getPtr(block).?;
    if (f.status.items.len == 0) try f.status.append(s.alloc, .{ .id = @constCast(""), .state = state }) else f.status.items[0].state = state;
    f.status_known = true;
}

/// A block event as rex sends it, through the store.
pub fn report(s: *store.Store, h: *store.Host, block: api.BlockId, seq: u64, name: []const u8, payload: []const u8) !void {
    var buf: [512]u8 = undefined;
    try s.message(h, try std.fmt.bufPrint(&buf, "{{\"type\":\"event\",\"seq\":{d},\"payload\":{{\"type\":\"session_event\",\"payload\":{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"block_event\",\"payload\":{{\"block_id\":\"{f}\",\"name\":\"{s}\",\"payload\":{s}}}}}}}}}}}", .{ seq, h.sessionOf(block).?, block, name, payload }), 1);
}

pub fn expectLine(want: card.Line, got: card.Line) !void {
    try testing.expectEqual(want.depth, got.depth);
    try testing.expectEqualStrings(want.icon, got.icon);
    try testing.expectEqualStrings(want.name, got.name);
    try testing.expectEqualStrings(want.dir, got.dir);
    try testing.expectEqualStrings(want.msg, got.msg);
    try testing.expectEqual(want.state, got.state);
    try testing.expectEqual(want.more, got.more);
}

pub fn expectEdit(want: []const u8, source: []const u8, comptime path: []const u8, value: config.Value(path)) !void {
    const got = try config.edit(std.testing.allocator, source, path, value);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(want, got);
}

pub fn expectRoundTrip(comptime path: []const u8, value: config.Value(path)) !void {
    const a = std.testing.allocator;
    const text = try config.edit(a, "", path, value);
    defer a.free(text);
    var loaded = try config.parse(a, text);
    defer loaded.deinit();
    errdefer std.debug.print("{s}\n", .{text});
    try std.testing.expectEqual(@as(usize, 0), loaded.problems.items.len);
    try std.testing.expect(config.same(config.Value(path), config.get(path, &loaded.config), value));
}

pub fn rowKey(kind: rows.Kind, n: u8) rows.Key {
    var id: [16]u8 = @splat(0);
    id[0] = n;
    return .{ .kind = kind, .id = id };
}

pub fn labels(arena: std.mem.Allocator, listing: insert_path.Listing, prefix: []const u8, recent: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (try insert_path.rows(arena, listing, prefix, recent)) |row| {
        if (out.items.len > 0) try out.append(arena, ' ');
        const mark = switch (row.kind) {
            .folder => "/",
            .file => "",
            .recent => "*",
            .notice => "!",
        };
        try out.appendSlice(arena, row.label);
        try out.appendSlice(arena, mark);
    }
    return out.items;
}

pub fn colorDict(a: std.mem.Allocator, space: []const u8, r: []const u8, g: []const u8, b: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "<dict><key>Alpha Component</key><real>1</real><key>Blue Component</key><real>{s}</real><key>Color Space</key><string>{s}</string><key>Green Component</key><real>{s}</real><key>Red Component</key><real>{s}</real></dict>", .{ b, space, g, r });
}

/// Every action available.
pub const anywhere: actions.Ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.terminal", .screen = true, .floating = true };

pub fn planOf(a: std.mem.Allocator, state: []const u8, zoom: []const u8) !layout.Plan {
    return layout.plan(a, try layout.windowOf(a, state, zoom, 0.5));
}

pub fn tabOf(a: std.mem.Allocator, text: []const u8, at: f64) !*const api.Window {
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    const layers = try a.dupe(api.Layer, &.{.{ .kind = "tiled", .layout = try nodeOf(a, &words, at) }});
    const win = try a.create(api.Window);
    win.* = .{ .layers = layers };
    return win;
}

fn nodeOf(a: std.mem.Allocator, words: *std.mem.TokenIterator(u8, .scalar), at: f64) !*const api.Node {
    const word = words.next().?;
    const node = try a.create(api.Node);
    node.* = .{ .rect = layout.whole };
    if (std.fmt.parseInt(u48, word, 10)) |n| {
        node.block_id = api.testId(api.BlockId, n);
    } else |_| {
        const split = try a.create(api.Split);
        split.* = .{ .split_id = word, .direction = if (word[1] == '-') "vertical" else "horizontal", .before = try nodeOf(a, words, at), .after = try nodeOf(a, words, at) };
        split.ratio = std.fmt.parseFloat(f64, words.next().?) catch at;
        node.split = split;
    }
    return node;
}

pub fn blockNumber(p: layout.Placed) u8 {
    return p.block.block_id.?.uuid[15];
}

pub fn expectCells(got: pane_paint.Preedit, want: []const pane_paint.Cell, cursor: u16) !void {
    try testing.expectEqual(want.len, got.cells.len);
    for (want, got.cells) |w, g| {
        try testing.expectEqual(w.col, g.col);
        try testing.expectEqualStrings(w.text, g.text);
        try testing.expectEqual(w.width, g.width);
    }
    try testing.expectEqual(cursor, got.cursor);
}

pub fn testView(arena: std.mem.Allocator, active: ?u48, windows: []const u48) !api.View {
    var list = try arena.alloc(api.Window, windows.len);
    for (windows, 0..) |w, i| list[i] = .{ .window_id = api.testId(api.WindowId, w) };
    return .{ .revision = 1, .session_id = api.testId(api.SessionId, 1), .active_window_id = if (active) |a| api.testId(api.WindowId, a) else null, .windows = list };
}

pub const fixture =
    \\{"bindings":[
    \\{"keys":["ctrl+a"],"action":"client.sidebar.toggle","source":"init.lua:1"},
    \\{"keys":["ctrl+a","b"],"action":"pane.zoom","source":"init.lua:2"},
    \\{"keys":["ctrl+q","b"],"action":"pane.zoom","source":"init.lua:3"},
    \\{"keys":["ctrl+q"],"action":"client.sidebar.toggle","source":"init.lua:4"},
    \\{"keys":["ctrl+b","c"],"action":"client.tab.new","source":"init.lua:5"},
    \\{"keys":["ctrl+b","x","y"],"action":"pane.zoom","source":"init.lua:6"},
    \\{"keys":["ctrl+b","f"],"action":"client.key.forward","source":"init.lua:7"},
    \\{"keys":["ctrl+m"],"action":"client.mode.enter","args":{"name":"resize"},"source":"init.lua:8"},
    \\{"keys":["ctrl+g"],"action":"client.mode.enter","args":{"name":"view"},"source":"init.lua:9"},
    \\{"keys":["ctrl+o"],"action":"client.mode.enter","args":{"name":"pick","once":true},"source":"init.lua:10"},
    \\{"keys":["ctrl+e"],"action":"client.mode.enter","args":{"name":"nosuch"},"source":"init.lua:11"},
    \\{"keys":["left"],"action":"pane.focus.left","mode":"resize","source":"init.lua:12"},
    \\{"keys":["h"],"action":"pane.focus","args":{"direction":"left"},"mode":"resize","source":"init.lua:13"},
    \\{"keys":["q"],"action":"client.mode.exit","mode":"resize","source":"init.lua:14"},
    \\{"keys":["j"],"action":"client.tab.next","mode":"view","source":"init.lua:15"},
    \\{"keys":["n"],"action":"client.tab.new","mode":"pick","source":"init.lua:16"},
    \\{"keys":["q"],"action":"client.mode.exit","mode":"pick","source":"init.lua:17"},
    \\{"keys":["m"],"action":"client.mode.enter","args":{"name":"resize"},"mode":"pick","source":"init.lua:18"},
    \\{"keys":["escape"],"action":"client.tab.previous","mode":"pick","source":"init.lua:19"},
    \\{"keys":["ctrl+shift+/"],"action":"client.sidebar.toggle","source":"nom-defaults"},
    \\{"keys":["ctrl+shift+="],"action":"client.font.increase","source":"nom-defaults"},
    \\{"keys":["ctrl+shift+t"],"action":"client.tab.new","source":"nom-defaults"},
    \\{"keys":["ctrl+U"],"action":"com.superlogical.terminal.clear","block_type":"com.superlogical.terminal","source":"init.lua:20"},
    \\{"keys":["ctrl+shift+u","x"],"action":"pane.zoom","source":"init.lua:21"}],
    \\"actions":[{"name":"com.superlogical.terminal.clear"}],
    \\"modes":[{"name":"pick","exclusive":false},{"name":"resize","exclusive":true},{"name":"view","exclusive":false,"blocked":[["ctrl+shift+/"]]}],
    \\"config":{"path":"/x/init.lua","exists":true,"generation":1,"instance_id":"i","hash":""}}
;

pub fn plain(name: []const u8) press.Press {
    return .{ .name = name };
}

pub fn ctrl(name: []const u8) press.Press {
    return .{ .ctrl = true, .name = name };
}

pub fn rowOf(key: []const u8) usize {
    for (settings.rows, 0..) |row, i| if (std.mem.eql(u8, row.key, key)) return i;
    unreachable;
}

pub fn rowFor(comptime key: []const u8) settings.Row {
    @setEvalBranchQuota(100_000);
    for (settings.rows) |row| if (std.mem.eql(u8, row.key, key)) return row;
    @compileError("no row for " ++ key);
}

pub fn testWindow(label: []const u8) api.Window {
    return .{ .window_id = api.testId(api.WindowId, 0xabcdef12), .label = label };
}

pub fn titles(q: *const toasts.Queue, buf: *[toasts.shown_max][]const u8) []const []const u8 {
    const shown = q.visible();
    for (shown, 0..) |t, i| buf[i] = t.title;
    return buf[0..shown.len];
}

pub fn expectEvents(chunks: typing.Chunks, want: []const keys.KeyEvent) !void {
    var it = chunks;
    for (want) |w| {
        const got = it.next() orelse return error.TestTooFewEvents;
        try testing.expectEqualStrings(w.key, got.key);
        try testing.expectEqual(w.mods, got.mods);
        try testing.expectEqualStrings(w.text, got.text);
        try testing.expectEqual(w.unshifted_codepoint, got.unshifted_codepoint);
        try testing.expectEqual(w.composing, got.composing);
        try testing.expectEqual(w.action, got.action);
    }
    try testing.expect(it.next() == null);
}
