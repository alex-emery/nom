//! What the desk keeps in prefs.json, held once by its owners: the person's choices, the owners as one value, and when the saver writes them, none while the file is one nom couldn't read and no choice has moved, and the config files, and when config.toml is read again.
//! Building block: What the desk keeps.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const place_mod = @import("place.zig");
const status = @import("status.zig");
const rows = @import("rows.zig");
const insert_path = @import("insert_path.zig");
const links = @import("links.zig");
const prefs = @import("prefs.zig");
const update_mod = @import("update.zig");

/// The person's choices gui draws: the sidebar shown and its width,
/// Activity and its grouping, the hosts the footer's menu lists, the font
/// step and the link schemes Always Open trusted. Each setter compares,
/// sets and moves the generation.
pub const Choices = struct {
    /// The choices `set` takes as they are.
    pub const Plain = enum { sidebar, width, mode, by, font_step };

    alloc: std.mem.Allocator,
    sidebar: bool = true,
    /// As the edge drag left it, taken when the drag ends.
    width: u16 = prefs.default_width,
    mode: rows.Mode = .tabs,
    by: status.By = .priority,
    /// Its chosen keys are in `alloc`.
    hosts: rows.HostFilter = .all,
    font_step: i16 = 0,
    /// Each scheme and app in `alloc`.
    trusted: std.ArrayList(prefs.Trusted) = .empty,
    gen: u32 = 0,

    pub fn deinit(self: *Choices) void {
        rows.freeFilter(self.alloc, self.hosts);
        self.hosts = .all;
        for (self.trusted.items) |t| freeTrusted(self.alloc, t);
        self.trusted.deinit(self.alloc);
    }

    pub fn set(self: *Choices, comptime field: Plain, value: @FieldType(Choices, @tagName(field))) void {
        if (@field(self, @tagName(field)) == value) return;
        @field(self, @tagName(field)) = value;
        self.gen +%= 1;
    }

    /// The footer's menu picked a choice (`rows.pickHost`).
    pub fn pickHost(self: *Choices, choice: rows.HostPick) !void {
        const old = self.hosts;
        defer rows.freeFilter(self.alloc, old);
        self.hosts = try rows.pickHost(old, self.alloc, choice);
        if (!sameFilter(old, self.hosts)) self.gen +%= 1;
    }

    /// A host removed leaves the choice (`rows.dropChosen`).
    pub fn dropChosen(self: *Choices, host: store.HostKey) void {
        if (self.hosts != .chosen or std.mem.indexOfScalar(store.HostKey, self.hosts.chosen, host) == null) return;
        rows.dropChosen(self.alloc, &self.hosts, host);
        self.gen +%= 1;
    }

    /// Adds a scheme to the trusted links, once.
    pub fn trust(self: *Choices, scheme: []const u8, app: []const u8) void {
        if (self.add(.{ .scheme = scheme, .app = app })) self.gen +%= 1;
    }

    /// Takes a scheme out of the trusted links: it asks again.
    pub fn untrust(self: *Choices, scheme: []const u8) void {
        for (self.trusted.items, 0..) |t, i| if (std.ascii.eqlIgnoreCase(t.scheme, scheme)) {
            freeTrusted(self.alloc, self.trusted.orderedRemove(i));
            self.gen +%= 1;
            return;
        };
    }

    /// What prefs.json held, into fresh choices, moving no generation.
    fn load(self: *Choices, s: *store.Store, p: prefs.Prefs) void {
        self.* = .{ .alloc = self.alloc, .sidebar = p.sidebar, .width = prefs.clampWidth(p.width), .mode = if (p.activity) .activity else .tabs, .by = p.by, .font_step = p.font_step };
        self.hosts = rows.loadFilter(self.alloc, s, p.host_filter) catch .all;
        for (p.trusted_links) |t| _ = self.add(t);
    }

    /// A copy of `t` in the trusted links, unless its scheme is there.
    fn add(self: *Choices, t: prefs.Trusted) bool {
        if (links.isTrusted(self.trusted.items, t.scheme)) return false;
        const scheme = self.alloc.dupe(u8, t.scheme) catch return false;
        const app = self.alloc.dupe(u8, t.app) catch {
            self.alloc.free(scheme);
            return false;
        };
        self.trusted.append(self.alloc, .{ .scheme = scheme, .app = app }) catch {
            freeTrusted(self.alloc, .{ .scheme = scheme, .app = app });
            return false;
        };
        return true;
    }

    fn sameFilter(x: rows.HostFilter, y: rows.HostFilter) bool {
        if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
        return x != .chosen or std.mem.eql(store.HostKey, x.chosen, y.chosen);
    }

    fn freeTrusted(a: std.mem.Allocator, t: prefs.Trusted) void {
        a.free(t.scheme);
        a.free(t.app);
    }
};

/// What the desk keeps, as one value: its owners, each the one owner of
/// its facts. `Prefs` is the file's shape, built only in `snapshot`.
pub const Kept = struct {
    store: *store.Store,
    place: *place_mod.Place,
    attention: *status.Attention,
    collapsed: *rows.Collapsed,
    recents: *insert_path.Recents,
    choices: *Choices,
    update: *update_mod.Check,

    /// The owners' generations summed, wrapping: it moves whenever one does.
    pub fn gen(self: Kept) u32 {
        return self.place.gen +% self.attention.gen +% self.collapsed.gen +% self.recents.gen +% self.store.hostIdsGen() +% self.choices.gen +% self.update.gen;
    }

    /// prefs.json's bytes, in `arena`.
    pub fn snapshot(self: Kept, arena: std.mem.Allocator) ![]const u8 {
        const c = self.choices;
        var p: prefs.Prefs = .{ .sidebar = c.sidebar, .activity = c.mode == .activity, .by = c.by, .font_step = c.font_step, .width = c.width, .host_filter = try rows.keptFilter(arena, self.store, c.hosts), .trusted_links = c.trusted.items, .announced = self.update.announced };
        var session: [64]u8 = undefined;
        self.place.toPrefs(self.store, &session, &p);
        try self.attention.toPrefs(arena, self.store, &p);
        try self.collapsed.toPrefs(arena, self.store, &p);
        p.disconnected = try self.store.disconnected.toSlice(arena);
        p.host_order = try self.store.host_order.toSlice(arena);
        p.been_up = try self.store.been_up.toSlice(arena);
        try self.recents.toPrefs(arena, self.store, &p);
        return prefs.encode(arena, p);
    }

    /// What prefs.json held, into the owners, moving no generation. `a` is
    /// the owners' allocator.
    pub fn apply(self: Kept, a: std.mem.Allocator, p: prefs.Prefs) void {
        if (p.host_key) |text| if (self.store.keyOf(text) catch null) |host| if (p.session) |s| if (api.SessionId.parse(s)) |id| {
            self.place.saved_host = host;
            self.place.saved_session = id;
        } else |_| {};
        self.choices.load(self.store, p);
        self.update.load(p.announced);
        self.attention.load(a, self.store, p) catch |err| std.log.warn("preferences' marks not loaded: {s}", .{@errorName(err)});
        self.collapsed.load(a, self.store, p) catch |err| std.log.warn("preferences' collapsed rows not loaded: {s}", .{@errorName(err)});
        self.store.loadHostIds(p.disconnected, p.been_up, p.host_order);
        self.recents.load(p) catch |err| std.log.warn("preferences' recent paths not loaded: {s}", .{@errorName(err)});
    }
};

/// A file the saver writes: what it is picks GIO's flags and what a
/// failure says.
pub const Kind = enum {
    prefs,
    config,
    theme,
    import,
    shortcuts,

    /// A file a config load reads: its writes hold a load back, and a
    /// failed one owes a load.
    pub fn loads(kind: Kind) bool {
        return switch (kind) {
            .config, .theme, .import => true,
            .prefs, .shortcuts => false,
        };
    }
};

/// One write: bytes put whole at path, or no bytes to delete the file; the
/// saver numbers the act it belongs to.
pub const Put = struct { kind: Kind, path: []const u8, bytes: ?[]const u8, act: u32 = 0 };

/// Writes a put, which stays the saver's until its answer: gui's, which
/// answers `Saver.written` once the write lands or fails.
pub const Write = struct {
    ctx: ?*anyopaque,
    func: *const fn (?*anyopaque, Put) void,
};

/// When nom's files are written: in the order the writes were put, one in
/// flight, a burst on one file costing the write in flight and one more,
/// and never bytes the file will hold already. One person's act is its
/// writes, in order, and stops at the first that fails. prefs.json is
/// offered at most once a generation.
pub const Saver = struct {
    alloc: std.mem.Allocator,
    write: Write,
    /// The generation last offered.
    offered: u32 = 0,
    /// The write in flight, then the writes waiting, in the order put.
    flight: ?Put = null,
    waiting: std.ArrayList(Put) = .empty,
    /// prefs.json's bytes that last landed.
    landed: ?[]const u8 = null,
    /// The write last answered, until the next answer.
    last: ?Put = null,
    /// Acts put so far, which number their writes.
    acts: u32 = 0,
    /// Acts put with a write a config load reads: a load started at one
    /// count applies only at the same (`Reload`).
    loads: u32 = 0,
    unreadable: bool = false,

    pub fn deinit(self: *Saver) void {
        if (self.flight) |p| self.free(p);
        if (self.last) |p| self.free(p);
        for (self.waiting.items) |p| self.free(p);
        self.waiting.deinit(self.alloc);
        if (self.landed) |bytes| self.alloc.free(bytes);
    }

    pub fn due(self: *const Saver, kept: Kept) bool {
        return kept.gen() != self.offered and !(self.unreadable and kept.choices.gen == 0);
    }

    /// Takes the owners' bytes now, on the caller's thread, for prefs.json
    /// at path. A snapshot that fails leaves the generation offered, so
    /// nothing asks again until the next change.
    pub fn offer(self: *Saver, kept: Kept, path: []const u8) void {
        self.offered = kept.gen();
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const bytes = kept.snapshot(arena.allocator()) catch |err| return std.log.warn("preferences not saved: {s}", .{@errorName(err)});
        self.put(.{ .kind = .prefs, .path = path, .bytes = bytes }) catch |err| std.log.warn("preferences not saved: {s}", .{@errorName(err)});
    }

    pub fn put(self: *Saver, p: Put) error{OutOfMemory}!void {
        return self.putAct(&.{p});
    }

    /// One person's act: its writes in order, after every write put before
    /// them. Bytes equal to the newest the file will hold write nothing; an
    /// act of one write to the file the last one waiting writes takes its
    /// place, in that one's act.
    pub fn putAct(self: *Saver, writes: []const Put) error{OutOfMemory}!void {
        self.acts +%= 1;
        var loads = false;
        for (writes) |p| {
            if (self.newest(p)) |held| if (sameBytes(held, p.bytes)) continue;
            loads = loads or p.kind.loads();
            const path = try self.alloc.dupe(u8, p.path);
            errdefer self.alloc.free(path);
            const bytes = if (p.bytes) |held| try self.alloc.dupe(u8, held) else null;
            errdefer if (bytes) |held| self.alloc.free(held);
            var copy: Put = .{ .kind = p.kind, .path = path, .bytes = bytes, .act = self.acts };
            if (self.waiting.items.len > 0) {
                const last = &self.waiting.items[self.waiting.items.len - 1];
                if (writes.len == 1 and std.mem.eql(u8, last.path, p.path)) {
                    copy.act = last.act;
                    self.free(last.*);
                    last.* = copy;
                } else try self.waiting.append(self.alloc, copy);
            } else if (self.flight != null) try self.waiting.append(self.alloc, copy) else {
                self.flight = copy;
                self.write.func(self.write.ctx, copy);
            }
        }
        if (loads) self.loads +%= 1;
    }

    /// The write's answer, kept as `last`; the next waiting goes out. A
    /// failure drops the rest of its act and forgets the failed bytes, so
    /// the same put again is written; prefs.json's bytes equal to those
    /// that just landed are dropped.
    pub fn written(self: *Saver, ok: bool) void {
        const done = self.flight orelse return;
        self.flight = null;
        if (self.last) |p| self.free(p);
        self.last = done;
        if (ok and done.kind == .prefs and done.bytes != null) {
            if (self.landed) |old| self.alloc.free(old);
            self.landed = done.bytes;
            self.last.?.bytes = null;
        }
        if (!ok) {
            var i: usize = 0;
            while (i < self.waiting.items.len) {
                if (self.waiting.items[i].act == done.act) self.free(self.waiting.orderedRemove(i)) else i += 1;
            }
        }
        while (self.waiting.items.len > 0) {
            const next = self.waiting.orderedRemove(0);
            if (next.kind == .prefs and self.landed != null and sameBytes(self.landed, next.bytes)) {
                self.free(next);
                continue;
            }
            self.flight = next;
            return self.write.func(self.write.ctx, next);
        }
    }

    pub fn holds(self: *const Saver, path: []const u8) bool {
        if (self.flight) |p| if (std.mem.eql(u8, p.path, path)) return true;
        for (self.waiting.items) |p| if (std.mem.eql(u8, p.path, path)) return true;
        return false;
    }

    pub fn holdsLoad(self: *const Saver) bool {
        if (self.flight) |p| if (p.kind.loads()) return true;
        for (self.waiting.items) |p| if (p.kind.loads()) return true;
        return false;
    }

    /// What path will hold once the writes put have landed: its bytes, or
    /// null for none; unknown when nothing is put for it.
    fn newest(self: *const Saver, p: Put) ??[]const u8 {
        var i = self.waiting.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.waiting.items[i].path, p.path)) return self.waiting.items[i].bytes;
        }
        if (self.flight) |f| if (std.mem.eql(u8, f.path, p.path)) return f.bytes;
        if (p.kind == .prefs) if (self.landed) |bytes| return bytes;
        return null;
    }

    fn sameBytes(x: ?[]const u8, y: ?[]const u8) bool {
        return if (x != null and y != null) std.mem.eql(u8, x.?, y.?) else x == null and y == null;
    }

    fn free(self: *Saver, p: Put) void {
        self.alloc.free(p.path);
        if (p.bytes) |bytes| self.alloc.free(bytes);
    }
};

/// When the desk's window reads config.toml again around nom's own writes
/// of the files it reads: none starts while one is in flight or waiting,
/// one runs at a time, and one answered after one was put since it started
/// doesn't apply. Each leaves one load owed, which starts once those writes
/// drain; a failed one owes one too. prefs.json's and shortcuts.json's
/// writes count for nothing here.
pub const Reload = struct {
    loading: bool = false,
    owed: bool = false,
    /// The saver's `loads` when the load in flight started.
    since: u32 = 0,

    /// A load is asked for: true to start one now.
    pub fn ask(self: *Reload, saver: *const Saver) bool {
        if (self.loading or saver.holdsLoad()) {
            self.owed = true;
            return false;
        }
        self.* = .{ .loading = true, .since = saver.loads };
        return true;
    }

    pub fn notStarted(self: *Reload) void {
        self.loading = false;
    }

    /// The load's answer: true to apply it.
    pub fn answered(self: *Reload, saver: *const Saver) bool {
        self.loading = false;
        if (saver.loads == self.since) return true;
        self.owed = true;
        return false;
    }

    /// After a load's answer: true to start the owed load now.
    pub fn next(self: *Reload, saver: *const Saver) bool {
        return self.owed and self.ask(saver);
    }

    /// A write's answer: a failed write of a file a load reads owes a load,
    /// so what the file holds replaces what didn't land; true to start the
    /// owed load now.
    pub fn written(self: *Reload, saver: *const Saver, kind: Kind, ok: bool) bool {
        if (!ok and kind.loads()) self.owed = true;
        return self.next(saver);
    }
};

const testing = std.testing;
const fixture = @import("fixture.zig");

test "each choice moves the generation on a new value and never on the one it has; the owners' generation moves with another owner's and the store's host lists'" {
    var o: fixture.Owners = undefined;
    o.init();
    defer o.deinit();
    const box = try o.fx.host("box", .up);
    const far = try o.fx.host("far", .up);
    const c = &o.choices;
    var last = o.kept().gen();
    try o.setMoves(&last, .sidebar, false);
    try o.setMoves(&last, .width, 300);
    try o.setMoves(&last, .mode, .activity);
    try o.setMoves(&last, .by, .session);
    try o.setMoves(&last, .font_step, 2);
    try c.pickHost(.online);
    try testing.expect(o.moved(&last));
    try c.pickHost(.online);
    try testing.expect(!o.moved(&last));
    try c.pickHost(.{ .host = box.key.? });
    try testing.expect(o.moved(&last));
    // Dropping a host the choice doesn't hold leaves it.
    c.dropChosen(far.key.?);
    try testing.expect(!o.moved(&last));
    c.dropChosen(box.key.?);
    try testing.expect(o.moved(&last) and c.hosts == .all);
    c.trust("ssh", "org.gnome.Terminal.desktop");
    try testing.expect(o.moved(&last));
    c.trust("SSH", "other.desktop");
    try testing.expect(!o.moved(&last));
    c.untrust("vscode");
    try testing.expect(!o.moved(&last));
    c.untrust("ssh");
    try testing.expect(o.moved(&last) and c.trusted.items.len == 0);
    o.update.announce("v0.0.10");
    try testing.expect(o.moved(&last));
    o.update.announce("v0.0.10");
    try testing.expect(!o.moved(&last));
    // Another owner's change moves the sum, the store's host lists' too;
    // each owner's own tests cover its generation.
    _ = try o.fx.place.show(box.key.?, api.testId(api.SessionId, 1), true);
    try testing.expect(o.moved(&last));
    try o.fx.attention.markUnread(testing.allocator, .{ .host = box.key.?, .window = api.testId(api.WindowId, 2) });
    try testing.expect(o.moved(&last));
    try o.fx.collapsed.set(testing.allocator, box.key.?, api.testId(api.SessionId, 4), true);
    try testing.expect(o.moved(&last));
    try o.recents.add("key:box", "/w/a");
    try testing.expect(o.moved(&last));
    try o.fx.store.host_order.add(o.fx.arena.allocator(), "host:far");
    try testing.expect(o.moved(&last));
    try o.fx.store.disconnected.add(o.fx.arena.allocator(), "host:near");
    try testing.expect(o.moved(&last));
    try o.fx.store.been_up.add(o.fx.arena.allocator(), "host:near");
    try testing.expect(o.moved(&last));
}

test "what the desk keeps goes to prefs.json's bytes and back into fresh owners, the same bytes again, and the load moves no generation" {
    var o: fixture.Owners = undefined;
    o.init();
    defer o.deinit();
    const box = try o.fx.host("box", .up);
    const a = o.fx.arena.allocator();
    o.choices.set(.sidebar, false);
    o.choices.set(.width, 300);
    o.choices.set(.mode, .activity);
    o.choices.set(.by, .session);
    o.choices.set(.font_step, -2);
    try o.choices.pickHost(.{ .host = box.key.? });
    o.choices.trust("ssh", "org.gnome.Terminal.desktop");
    o.update.announce("v0.0.10");
    _ = try o.fx.place.show(box.key.?, api.testId(api.SessionId, 1), true);
    try o.fx.attention.markUnread(testing.allocator, .{ .host = box.key.?, .window = api.testId(api.WindowId, 2) });
    try o.fx.attention.unseen.put(testing.allocator, .{ .host = box.key.?, .block = api.testId(api.BlockId, 3) }, {});
    try o.fx.collapsed.set(testing.allocator, box.key.?, api.testId(api.SessionId, 4), true);
    try o.fx.store.disconnected.add(a, "host:far");
    try o.recents.add("key:box", "/w/a");
    const bytes = try o.kept().snapshot(a);
    try testing.expect(std.mem.indexOf(u8, bytes, "\"width\":300") != null);

    var back: fixture.Owners = undefined;
    back.init();
    defer back.deinit();
    back.kept().apply(testing.allocator, try prefs.parse(back.fx.arena.allocator(), bytes));
    try testing.expectEqual(@as(u32, 0), back.kept().gen());
    const c = back.choices;
    try testing.expect(!c.sidebar and c.width == 300 and c.mode == .activity and c.by == .session and c.font_step == -2);
    try testing.expect(c.hosts.chosen.len == 1 and c.trusted.items.len == 1);
    try testing.expectEqualStrings("org.gnome.Terminal.desktop", c.trusted.items[0].app);
    try testing.expectEqualStrings("v0.0.10", back.update.announced orelse "");
    try testing.expect(back.fx.place.saved_session.?.eql(api.testId(api.SessionId, 1)));
    try testing.expectEqual(@as(usize, 1), back.fx.attention.unread.count() + back.fx.attention.muted.count());
    try testing.expectEqual(@as(usize, 1), back.fx.attention.unseen.count());
    try testing.expectEqual(@as(usize, 1), back.fx.collapsed.sessions.count());
    try testing.expect(back.fx.store.disconnected.has("host:far"));
    try testing.expectEqualStrings("/w/a", back.recents.paths("key:box")[0]);
    try testing.expectEqualStrings(bytes, try back.kept().snapshot(back.fx.arena.allocator()));
}

test "the saver is due when the generation moves, keeps one write in flight with the newest bytes pending, never writes bytes the file will hold, and writes them again after a failure" {
    var o: fixture.Owners = undefined;
    o.init();
    defer o.deinit();
    var rec: fixture.Recorder = .{ .arena = o.fx.arena.allocator() };
    var saver: Saver = .{ .alloc = testing.allocator, .write = .{ .ctx = &rec, .func = fixture.Recorder.write } };
    defer saver.deinit();
    const kept = o.kept();
    try testing.expect(!saver.due(kept));
    var held_rec: fixture.Recorder = .{ .arena = o.fx.arena.allocator() };
    var held: Saver = .{ .alloc = testing.allocator, .write = .{ .ctx = &held_rec, .func = fixture.Recorder.write }, .unreadable = true };
    defer held.deinit();
    const box = try o.fx.host("box", .up);
    _ = try o.fx.place.show(box.key.?, api.testId(api.SessionId, 1), true);
    o.update.announce("v0.0.10");
    try testing.expect(saver.due(kept));
    try testing.expect(!held.due(kept));

    // One change, one write; then nothing is due.
    o.choices.set(.sidebar, false);
    try testing.expect(saver.due(kept));
    try testing.expect(held.due(kept));
    held.offer(kept, "prefs.json");
    try testing.expect(std.mem.indexOf(u8, held_rec.last(), "\"announced\":\"v0.0.10\"") != null);
    try testing.expect(std.mem.indexOf(u8, held_rec.last(), "\"session\":") != null);
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 1), rec.writes.items.len);
    try testing.expect(!saver.due(kept));
    // Offered again, the bytes equal the write in flight's: nothing.
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 1), rec.writes.items.len);
    saver.written(true);
    try testing.expect(saver.flight == null);
    // A change back and forth leaves the bytes the file holds: nothing.
    o.choices.set(.sidebar, true);
    o.choices.set(.sidebar, false);
    try testing.expect(saver.due(kept));
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 1), rec.writes.items.len);

    // Three changes while a write is in flight: the held one and the newest.
    o.choices.set(.font_step, 1);
    saver.offer(kept, "prefs.json");
    o.choices.set(.font_step, 2);
    saver.offer(kept, "prefs.json");
    o.choices.set(.font_step, 3);
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 2), rec.writes.items.len);
    saver.written(true);
    try testing.expectEqual(@as(usize, 3), rec.writes.items.len);
    try testing.expect(std.mem.indexOf(u8, rec.last(), "\"font_step\":3") != null);
    saver.written(true);

    // Shown, hidden and shown on a slow disk: one write, the one held.
    o.choices.set(.sidebar, true);
    saver.offer(kept, "prefs.json");
    o.choices.set(.sidebar, false);
    saver.offer(kept, "prefs.json");
    o.choices.set(.sidebar, true);
    saver.offer(kept, "prefs.json");
    saver.written(true);
    try testing.expectEqual(@as(usize, 4), rec.writes.items.len);
    try testing.expect(saver.flight == null);

    // A failure forgets its bytes: the same offered again are written.
    o.choices.set(.font_step, 4);
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 5), rec.writes.items.len);
    saver.written(false);
    // Nothing pending: nothing more until the next change.
    try testing.expect(saver.flight == null);
    try testing.expect(!saver.due(kept));
    try testing.expectEqual(@as(usize, 5), rec.writes.items.len);
    o.choices.set(.font_step, 3);
    o.choices.set(.font_step, 4);
    saver.offer(kept, "prefs.json");
    try testing.expectEqual(@as(usize, 6), rec.writes.items.len);
    try testing.expectEqualStrings(rec.writes.items[4].bytes.?, rec.last());
    saver.written(true);

    // The config family goes out in the order put, behind prefs.json's
    // write in flight: a theme file before the config.toml that selects it.
    o.choices.set(.font_step, 5);
    saver.offer(kept, "prefs.json");
    const n = rec.writes.items.len;
    try saver.put(.{ .kind = .theme, .path = "themes/T", .bytes = "t1" });
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "a" });
    // A second change to config.toml takes the place of the last waiting.
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "b" });
    // The theme deleted and its slot cleared: one act, behind the rest, as
    // the last waiting is another file's; then bytes config.toml will hold
    // write nothing.
    try saver.put(.{ .kind = .theme, .path = "themes/T", .bytes = null });
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "c" });
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "c" });
    try testing.expectEqual(n, rec.writes.items.len);
    saver.written(true);
    saver.written(true);
    // config.toml's write fails: the next goes out all the same.
    saver.written(false);
    saver.written(true);
    try testing.expect(saver.flight != null);
    saver.written(true);
    try testing.expect(saver.flight == null);
    try testing.expectEqualStrings("themes/T=t1\nconfig.toml=b\nthemes/T=-\nconfig.toml=c\n", try rec.since(n));
    // config.toml is the person's too, so a hand edit may stand between:
    // the bytes that landed, put again, are written.
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "c" });
    try testing.expectEqualStrings("config.toml=c\n", try rec.since(n + 4));
    saver.written(true);

    // An act stops at its first failed write: a rename whose new file isn't
    // written deletes nothing and leaves config.toml as it is. A change put
    // behind it to config.toml joins it, as it takes the act's last write's
    // place; the next act goes out.
    const m = rec.writes.items.len;
    try saver.putAct(&.{ .{ .kind = .theme, .path = "themes/New", .bytes = "n" }, .{ .kind = .theme, .path = "themes/Old", .bytes = null }, .{ .kind = .config, .path = "config.toml", .bytes = "d" } });
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "e" });
    try saver.put(.{ .kind = .shortcuts, .path = "shortcuts.json", .bytes = "s" });
    saver.written(false);
    try testing.expectEqualStrings("themes/New", saver.last.?.path);
    saver.written(true);
    try testing.expect(saver.flight == null);
    try testing.expectEqualStrings("themes/New=n\nshortcuts.json=s\n", try rec.since(m));
}

test "a config load waits for nom's writes: none starts while one is in flight or waiting, one runs at a time, one answered after a write was put doesn't apply, and the owed load starts once they drain or a write fails" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rec: fixture.Recorder = .{ .arena = arena.allocator() };
    var saver: Saver = .{ .alloc = testing.allocator, .write = .{ .ctx = &rec, .func = fixture.Recorder.write } };
    defer saver.deinit();
    var reload: Reload = .{};
    try testing.expect(reload.ask(&saver));
    // One at a time: a second ask is owed, and starts after the answer.
    try testing.expect(!reload.ask(&saver));
    try testing.expect(reload.answered(&saver));
    try testing.expect(reload.next(&saver));
    // A write put while it loads: its answer doesn't apply, and the owed
    // load waits for the write.
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "a" });
    try testing.expect(!reload.answered(&saver));
    try testing.expect(!reload.next(&saver));
    try testing.expect(!reload.ask(&saver));
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "b" });
    saver.written(true);
    try testing.expect(!reload.written(&saver, .config, true));
    saver.written(true);
    try testing.expect(reload.written(&saver, .config, true));
    try testing.expect(reload.answered(&saver));
    // Nothing owed: a landed write starts none; a failed one owes one.
    try testing.expect(!reload.next(&saver));
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "c" });
    saver.written(true);
    try testing.expect(!reload.written(&saver, .config, true));
    try saver.put(.{ .kind = .config, .path = "config.toml", .bytes = "d" });
    saver.written(false);
    try testing.expect(reload.written(&saver, .config, false));
    try testing.expect(reload.answered(&saver));
    // No load reads prefs.json or shortcuts.json: their writes don't hold
    // a load back or discard its answer, and a failed one owes none; a
    // failed theme write owes one.
    try saver.put(.{ .kind = .prefs, .path = "prefs.json", .bytes = "p" });
    try testing.expect(reload.ask(&saver));
    try saver.put(.{ .kind = .shortcuts, .path = "shortcuts.json", .bytes = "s" });
    try testing.expect(reload.answered(&saver));
    saver.written(false);
    try testing.expect(!reload.written(&saver, .prefs, false));
    saver.written(false);
    try testing.expect(!reload.written(&saver, .shortcuts, false) and !reload.owed);
    try saver.put(.{ .kind = .theme, .path = "themes/T", .bytes = "t" });
    saver.written(false);
    try testing.expect(reload.written(&saver, .theme, false));
    try testing.expect(reload.answered(&saver));
    // A load that couldn't start leaves none running.
    try testing.expect(reload.ask(&saver));
    reload.notStarted();
    try testing.expect(!reload.loading and reload.ask(&saver));
}
