//! Insert Path's decisions: a listing's rows filtered by the typed name and sorted, the recent paths merged in, the folder and name a typed path means, and the text typed for a chosen path; and Go to Directory's reading of the same listing: its folders, what to say when there are none, a folder's parent and its path under ~.
const std = @import("std");
const prefs = @import("prefs.zig");
const store = @import("store.zig");

/// The most chosen paths kept per host.
pub const max_recent = 20;
/// The most entries asked of one listing, rex's own default.
pub const list_limit = 2000;

/// list_dir's reading of a directory.
pub const Status = enum { ok, missing, not_dir, denied };

pub const Entry = struct {
    name: []const u8,
    symlink: bool = false,
    file: bool = false,
};

/// list_dir's result: the directory as an absolute path, its home, and the
/// entries in the order the filesystem gave them.
pub const Listing = struct {
    path: []const u8 = "",
    home: []const u8 = "",
    status: Status = .ok,
    entries: ?[]const Entry = null,
    truncated: bool = false,
};

/// A typed path as the folder to list and the name begun in it. The folder
/// is "" for the foreground program's directory.
pub const Typed = struct { dir: []const u8, prefix: []const u8 };

pub fn split(typed: []const u8) Typed {
    if (std.mem.eql(u8, typed, "~")) return .{ .dir = "~", .prefix = "" };
    const slash = std.mem.lastIndexOfScalar(u8, typed, '/') orelse return .{ .dir = "", .prefix = typed };
    return .{ .dir = if (slash == 0) "/" else typed[0..slash], .prefix = typed[slash + 1 ..] };
}

pub const Kind = enum { folder, file, recent, notice };

/// One row of the list: what it says, and the absolute path it types.
pub const Row = struct { kind: Kind, label: []const u8, abs: []const u8 = "" };

/// The list's rows: the recent paths first, then the listing's entries
/// that start with `prefix`, ignoring case, folders before files and hidden
/// entries last (a prefix that starts with "." keeps the order among the
/// hidden), each group by name. A folder that couldn't be listed is one
/// row saying so.
pub fn rows(arena: std.mem.Allocator, listing: Listing, prefix: []const u8, recent: []const []const u8) ![]Row {
    var out: std.ArrayList(Row) = .empty;
    for (recent) |path| try out.append(arena, .{ .kind = .recent, .label = path, .abs = path });
    if (listing.status != .ok) {
        try out.append(arena, .{ .kind = .notice, .label = notice(listing) });
        return out.items;
    }
    const first = out.items.len;
    entries: for (listing.entries orelse &.{}) |entry| {
        if (!std.ascii.startsWithIgnoreCase(entry.name, prefix)) continue;
        const abs = try join(arena, listing.path, entry.name);
        for (recent) |path| if (std.mem.eql(u8, path, abs)) continue :entries;
        try out.append(arena, .{ .kind = if (entry.file) .file else .folder, .label = entry.name, .abs = abs });
    }
    std.mem.sort(Row, out.items[first..], {}, before);
    return out.items;
}

fn hidden(row: Row) bool {
    return row.label.len > 0 and row.label[0] == '.';
}

fn before(_: void, a: Row, b: Row) bool {
    if (hidden(a) != hidden(b)) return hidden(b);
    if ((a.kind == .file) != (b.kind == .file)) return b.kind == .file;
    return std.ascii.lessThanIgnoreCase(a.label, b.label);
}

/// Go to Directory's rows: the listing's folders, hidden ones last, each by name.
pub fn folders(arena: std.mem.Allocator, listing: Listing) ![]Row {
    var out: std.ArrayList(Row) = .empty;
    for (try rows(arena, listing, "", &.{})) |row| if (row.kind == .folder) try out.append(arena, row);
    return out.items;
}

/// What a listing says in place of its entries: why its folder couldn't be
/// read, or that it is empty.
pub fn notice(listing: Listing) []const u8 {
    return switch (listing.status) {
        .ok => "Empty folder",
        .denied => "Can't read this folder",
        .missing, .not_dir => "No such folder",
    };
}

/// The folder above an absolute path; null at the root, and for no path.
pub fn parent(path: []const u8) ?[]const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return null;
    const slash = std.mem.lastIndexOfScalar(u8, trimmed, '/') orelse return null;
    return if (slash == 0) "/" else trimmed[0..slash];
}

/// A path as the person reads it: under ~ when inside the home.
pub fn tilde(arena: std.mem.Allocator, home: []const u8, abs: []const u8) ![]u8 {
    if (under(home, abs)) |rest| return if (rest.len == 0) arena.dupe(u8, "~") else std.fmt.allocPrint(arena, "~/{s}", .{rest});
    return arena.dupe(u8, abs);
}

pub fn join(arena: std.mem.Allocator, dir: []const u8, name: []const u8) ![]u8 {
    if (std.mem.eql(u8, dir, "/")) return std.fmt.allocPrint(arena, "/{s}", .{name});
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, name });
}

/// What is under `base`: "" for base itself, null for a path outside it.
fn under(base: []const u8, path: []const u8) ?[]const u8 {
    if (base.len == 0) return null;
    const root = if (base.len > 1) std.mem.trimEnd(u8, base, "/") else base;
    if (std.mem.eql(u8, path, root)) return "";
    if (std.mem.eql(u8, root, "/")) return if (path.len > 1 and path[0] == '/') path[1..] else null;
    if (path.len > root.len and std.mem.startsWith(u8, path, root) and path[root.len] == '/') return path[root.len + 1 ..];
    return null;
}

/// The text typed for a path: relative to the start directory when inside
/// it, under ~ when inside the home, and absolute otherwise, single-quoted
/// where it holds a shell special character.
pub fn typedText(arena: std.mem.Allocator, start: []const u8, home: []const u8, abs: []const u8) ![]u8 {
    if (under(start, abs)) |rest| return quote(arena, if (rest.len == 0) "." else rest);
    if (under(home, abs)) |rest| {
        if (rest.len == 0) return arena.dupe(u8, "~");
        const quoted = try quote(arena, rest);
        return std.fmt.allocPrint(arena, "~/{s}", .{quoted});
    }
    return quote(arena, abs);
}

fn plain(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "_@%+=:,./-", ch) == null) return false;
    return true;
}

pub fn quote(arena: std.mem.Allocator, text: []const u8) ![]u8 {
    if (plain(text)) return arena.dupe(u8, text);
    var out: std.ArrayList(u8) = .empty;
    try out.append(arena, '\'');
    for (text) |ch| {
        if (ch == '\'') try out.appendSlice(arena, "'\\''") else try out.append(arena, ch);
    }
    try out.append(arena, '\'');
    return out.items;
}

/// The recent paths with `path` first, the earlier mention of it gone, and no
/// more than max_recent.
pub fn addRecent(arena: std.mem.Allocator, recent: []const []const u8, path: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(arena, path);
    for (recent) |held| {
        if (out.items.len == max_recent) break;
        if (!std.mem.eql(u8, held, path)) try out.append(arena, held);
    }
    return out.items;
}

/// The paths chosen on each host, newest first, as prefs.json keeps them:
/// shared by every session on the host, so kept by the host's key.
pub const Recents = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    list: []const prefs.Recent = &.{},
    /// Moves when a path is added or a host's paths go; a load moves nothing.
    gen: u32 = 0,

    pub fn deinit(self: *Recents) void {
        self.arena.deinit();
    }

    /// prefs.json's lists, each kept to max_recent.
    pub fn load(self: *Recents, p: prefs.Prefs) !void {
        var next = std.heap.ArenaAllocator.init(self.arena.child_allocator);
        errdefer next.deinit();
        var out: std.ArrayList(prefs.Recent) = .empty;
        for (p.recent_paths) |held| {
            const kept = try copy(next.allocator(), held.paths[0..@min(held.paths.len, max_recent)]);
            try out.append(next.allocator(), .{ .host_key = try next.allocator().dupe(u8, held.host_key), .paths = kept });
        }
        self.arena.deinit();
        self.arena = next;
        self.list = out.items;
    }

    pub fn paths(self: *const Recents, host: []const u8) []const []const u8 {
        for (self.list) |held| if (std.mem.eql(u8, held.host_key, host)) return held.paths;
        return &.{};
    }

    /// Puts `path` first on the host's list.
    pub fn add(self: *Recents, host: []const u8, path: []const u8) !void {
        var next = std.heap.ArenaAllocator.init(self.arena.child_allocator);
        errdefer next.deinit();
        const a = next.allocator();
        var out: std.ArrayList(prefs.Recent) = .empty;
        try out.append(a, .{ .host_key = try a.dupe(u8, host), .paths = try copy(a, try addRecent(a, self.paths(host), path)) });
        for (self.list) |held| if (!std.mem.eql(u8, held.host_key, host)) try out.append(a, .{ .host_key = try a.dupe(u8, held.host_key), .paths = try copy(a, held.paths) });
        self.arena.deinit();
        self.arena = next;
        self.list = out.items;
        self.gen +%= 1;
    }

    /// A listed id rex no longer names: the host's paths go.
    pub fn drop(self: *Recents, host: []const u8) !void {
        var out: std.ArrayList(prefs.Recent) = .empty;
        for (self.list) |held| if (!std.mem.eql(u8, held.host_key, host)) try out.append(self.arena.allocator(), held);
        if (out.items.len != self.list.len) self.gen +%= 1;
        self.list = out.items;
    }

    pub fn toPrefs(self: *const Recents, arena: std.mem.Allocator, s: *const store.Store, p: *prefs.Prefs) !void {
        var out: std.ArrayList(prefs.Recent) = .empty;
        for (self.list) |held| if (s.keeps(held.host_key)) try out.append(arena, held);
        p.recent_paths = out.items;
    }

    fn copy(a: std.mem.Allocator, paths_: []const []const u8) ![]const []const u8 {
        const out = try a.alloc([]const u8, paths_.len);
        for (out, paths_) |*to, from| to.* = try a.dupe(u8, from);
        return out;
    }
};

const testing = std.testing;
const fixture = @import("fixture.zig");
const api = @import("../rex/api.zig");

test "a typed path splits into the folder to list and the name begun in it" {
    for ([_]struct { typed: []const u8, dir: []const u8, prefix: []const u8 }{
        .{ .typed = "", .dir = "", .prefix = "" },
        .{ .typed = "sr", .dir = "", .prefix = "sr" },
        .{ .typed = "src/", .dir = "src", .prefix = "" },
        .{ .typed = "src/de", .dir = "src", .prefix = "de" },
        .{ .typed = "/", .dir = "/", .prefix = "" },
        .{ .typed = "/et", .dir = "/", .prefix = "et" },
        .{ .typed = "/etc/ng", .dir = "/etc", .prefix = "ng" },
        .{ .typed = "~", .dir = "~", .prefix = "" },
        .{ .typed = "~/co", .dir = "~", .prefix = "co" },
        .{ .typed = "../x", .dir = "..", .prefix = "x" },
    }) |row| {
        const got = split(row.typed);
        try testing.expectEqualStrings(row.dir, got.dir);
        try testing.expectEqualStrings(row.prefix, got.prefix);
    }
}

test "rows are filtered by prefix ignoring case, folders before files, hidden ones last, and a folder that can't be read is one row saying so" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listing: Listing = .{ .path = "/w", .home = "/home/u", .entries = &.{
        .{ .name = ".git" },
        .{ .name = "src" },
        .{ .name = "README", .file = true },
        .{ .name = "alpha.txt", .file = true },
        .{ .name = "Zed" },
        .{ .name = ".env", .file = true },
        .{ .name = "link", .symlink = true },
    } };
    try testing.expectEqualStrings("link/ src/ Zed/ alpha.txt README .git/ .env", try fixture.labels(a, listing, "", &.{}));
    try testing.expectEqualStrings(".git/ .env", try fixture.labels(a, listing, ".", &.{}));
    try testing.expectEqualStrings("src/", try fixture.labels(a, listing, "S", &.{}));
    try testing.expectEqualStrings("alpha.txt", try fixture.labels(a, listing, "AL", &.{}));
    try testing.expectEqualStrings("", try fixture.labels(a, listing, "nothing", &.{}));
    try testing.expectEqualStrings("No such folder!", try fixture.labels(a, .{ .path = "/w/x", .status = .missing }, "", &.{}));
    try testing.expectEqualStrings("No such folder!", try fixture.labels(a, .{ .path = "/w/f", .status = .not_dir }, "", &.{}));
    try testing.expectEqualStrings("Can't read this folder!", try fixture.labels(a, .{ .path = "/root", .status = .denied }, "", &.{}));
    const parsed = try api.parse(Listing, a, "{\"path\":\"/w\",\"home\":\"/h\",\"status\":\"ok\",\"entries\":[{\"name\":\"a\",\"file\":true},{\"name\":\"b\",\"symlink\":true}],\"truncated\":true,\"more\":1}");
    try testing.expect(parsed.truncated and parsed.entries.?.len == 2 and parsed.entries.?[0].file and parsed.entries.?[1].symlink);
    try testing.expectEqual(Status.denied, (try api.parse(Listing, a, "{\"path\":\"/r\",\"home\":\"\",\"status\":\"denied\",\"entries\":null,\"truncated\":false}")).status);
}

test "Go to Directory lists a listing's folders, says why there are none, and goes up a folder and under ~" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listing: Listing = .{ .path = "/w", .home = "/home/u", .entries = &.{ .{ .name = ".git" }, .{ .name = "src" }, .{ .name = "a.txt", .file = true }, .{ .name = "Zed" } } };
    const got = try folders(a, listing);
    try testing.expectEqual(@as(usize, 3), got.len);
    try testing.expectEqualStrings("src", got[0].label);
    try testing.expectEqualStrings("/w/Zed", got[1].abs);
    try testing.expectEqualStrings(".git", got[2].label);
    try testing.expectEqual(@as(usize, 0), (try folders(a, .{ .path = "/w", .entries = &.{.{ .name = "a", .file = true }} })).len);
    try testing.expectEqualStrings("Empty folder", notice(.{ .path = "/w" }));
    try testing.expectEqual(@as(usize, 0), (try folders(a, .{ .path = "/r", .status = .denied })).len);
    for ([_]struct { path: []const u8, up: ?[]const u8 }{
        .{ .path = "/home/u/code", .up = "/home/u" },
        .{ .path = "/home/u/code/", .up = "/home/u" },
        .{ .path = "/home", .up = "/" },
        .{ .path = "/", .up = null },
        .{ .path = "", .up = null },
    }) |row| try testing.expectEqualStrings(row.up orelse "-", parent(row.path) orelse "-");
    try testing.expectEqualStrings("~/code/x", try tilde(a, "/home/u", "/home/u/code/x"));
    try testing.expectEqualStrings("~", try tilde(a, "/home/u", "/home/u"));
    try testing.expectEqualStrings("/etc", try tilde(a, "/home/u", "/etc"));
    try testing.expectEqualStrings("/home/ux", try tilde(a, "/home/u", "/home/ux"));
}

test "recent paths come first, and an entry already among them is not listed twice" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listing: Listing = .{ .path = "/w", .entries = &.{ .{ .name = "src" }, .{ .name = "a", .file = true }, .{ .name = "b", .file = true } } };
    try testing.expectEqualStrings("/w/src* /etc/hosts* a b", try fixture.labels(a, listing, "", &.{ "/w/src", "/etc/hosts" }));
    const rows_got = try rows(a, listing, "", &.{"/w/src"});
    try testing.expectEqualStrings("/w/src", rows_got[0].abs);
    // The newest comes first, a repeat moves up rather than twice, and 20 stay.
    var held: []const []const u8 = &.{};
    var buf: [64]u8 = undefined;
    for (0..25) |i| held = try addRecent(a, held, try a.dupe(u8, try std.fmt.bufPrint(&buf, "/p/{d}", .{i})));
    try testing.expectEqual(@as(usize, max_recent), held.len);
    try testing.expectEqualStrings("/p/24", held[0]);
    try testing.expectEqualStrings("/p/5", held[max_recent - 1]);
    held = try addRecent(a, held, "/p/10");
    try testing.expectEqualStrings("/p/10", held[0]);
    try testing.expectEqualStrings("/p/24", held[1]);
    try testing.expectEqual(@as(usize, max_recent), held.len);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, try std.mem.join(a, " ", held), "/p/10 "));
}

test "each host keeps its own recent paths in the preferences, and a list loaded past the cap keeps its newest; an add or a drop that took paths moves the generation" {
    var recents: Recents = .{};
    defer recents.deinit();
    try recents.add("host-a", "/a/1");
    try testing.expect(recents.gen != 0);
    try recents.add("host-b", "/b/1");
    try recents.add("host-a", "/a/2");
    try recents.add("host-a", "/a/1");
    try testing.expectEqual(@as(usize, 2), recents.paths("host-a").len);
    try testing.expectEqualStrings("/a/1", recents.paths("host-a")[0]);
    try testing.expectEqualStrings("/a/2", recents.paths("host-a")[1]);
    try testing.expectEqualStrings("/b/1", recents.paths("host-b")[0]);
    try testing.expectEqual(@as(usize, 0), recents.paths("host-c").len);
    // A host rex reports no host_id for keeps its paths by its run key, which
    // prefs.json never keeps.
    var s: store.Store = .{ .alloc = testing.allocator, .wake = .{ .func = @import("../rex/test_data.zig").noWake } };
    defer s.deinit();
    const run = s.keyText(try s.runKey(null));
    try recents.add(run, "/r/1");
    try testing.expectEqualStrings("/r/1", recents.paths(run)[0]);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var p: prefs.Prefs = .{};
    try recents.toPrefs(arena.allocator(), &s, &p);
    try testing.expectEqual(@as(usize, 2), p.recent_paths.len);
    var back: Recents = .{};
    defer back.deinit();
    try back.load(p);
    try testing.expect(back.gen == 0);
    try testing.expectEqualStrings("/a/2", back.paths("host-a")[1]);
    // A listed id rex no longer names takes its paths with it; one with no
    // paths moves nothing.
    try back.drop("host-b");
    try testing.expect(back.gen != 0);
    const dropped = back.gen;
    try back.drop("host-c");
    try testing.expect(back.gen == dropped);
    try testing.expect(back.paths("host-b").len == 0 and back.paths("host-a").len == 2);
    var long: [max_recent + 5][]const u8 = undefined;
    for (&long) |*slot| slot.* = "/p";
    try back.load(.{ .recent_paths = &.{.{ .host_key = "h", .paths = &long }} });
    try testing.expectEqual(@as(usize, max_recent), back.paths("h").len);
}

test "the text typed is relative inside the start directory, under ~ inside the home and absolute otherwise, quoted when it holds a special character" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { start: []const u8, home: []const u8, abs: []const u8, want: []const u8 }{
        .{ .start = "/w", .home = "/home/u", .abs = "/w/src/main.zig", .want = "src/main.zig" },
        .{ .start = "/w", .home = "/home/u", .abs = "/w", .want = "." },
        .{ .start = "/w/", .home = "/home/u", .abs = "/w/a", .want = "a" },
        .{ .start = "/w", .home = "/home/u", .abs = "/wx/y", .want = "/wx/y" },
        .{ .start = "/w", .home = "/home/u", .abs = "/home/u/code/x", .want = "~/code/x" },
        .{ .start = "/w", .home = "/home/u", .abs = "/home/u", .want = "~" },
        .{ .start = "/w", .home = "/home/u", .abs = "/etc/passwd", .want = "/etc/passwd" },
        .{ .start = "/w", .home = "", .abs = "/home/u/x", .want = "/home/u/x" },
        .{ .start = "/", .home = "/home/u", .abs = "/etc", .want = "etc" },
        .{ .start = "", .home = "", .abs = "/etc/x", .want = "/etc/x" },
        .{ .start = "/w", .home = "/home/u", .abs = "/w/a b", .want = "'a b'" },
        .{ .start = "/w", .home = "/home/u", .abs = "/w/it's", .want = "'it'\\''s'" },
        .{ .start = "/w", .home = "/home/u", .abs = "/home/u/my docs/x", .want = "~/'my docs/x'" },
        .{ .start = "/w", .home = "/home/u", .abs = "/etc/$HOME;x", .want = "'/etc/$HOME;x'" },
        .{ .start = "/w", .home = "/home/u", .abs = "/w/~x", .want = "'~x'" },
        .{ .start = "/w", .home = "/home/u", .abs = "/w/a-b_c.d+e@f", .want = "a-b_c.d+e@f" },
    }) |row| try testing.expectEqualStrings(row.want, try typedText(a, row.start, row.home, row.abs));
}
