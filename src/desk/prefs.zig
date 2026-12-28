//! The preferences file: the last host and session, the sidebar's state with its width, host filter and collapsed hosts and sessions, the hosts the person disconnected, the order they gave the hosts and which have been up, the font step, the muted, unread and unseen marks, the trusted link schemes, Insert Path's recent paths, and the newest release a toast announced.
const std = @import("std");
const os = @import("../os.zig");
const config = @import("config.zig");
const status = @import("status.zig");
const log = @import("../log.zig");

pub const Prefs = struct {
    /// The host shown last, by its key (store.HostKey).
    host_key: ?[]const u8 = null,
    session: ?[]const u8 = null,
    sidebar: bool = true,
    activity: bool = false,
    /// Activity's grouping.
    by: status.By = .priority,
    font_step: i16 = 0,
    /// What the person has muted, marked unread and not yet seen: tabs,
    /// tabs and blocks, kept by host key and rex id (status.Attention).
    muted: []const Ref = &.{},
    unread: []const Ref = &.{},
    unseen: []const Ref = &.{},
    /// The hosts, by key, and sessions folded away in the sidebar
    /// (rows.Collapsed).
    collapsed_host_keys: []const []const u8 = &.{},
    collapsed_sessions: []const Ref = &.{},
    /// The sidebar's width in pixels, as the person dragged it (`clampWidth`).
    width: u16 = default_width,
    /// The hosts the footer's menu lists.
    host_filter: HostFilter = .all,
    /// The listed ids of the hosts the person disconnected (Disconnect
    /// Host…), which wait until they are connected: rex has no field for it,
    /// so it is this device's choice.
    disconnected: []const []const u8 = &.{},
    /// The listed ids of the hosts in the order the person gave them
    /// (Settings › Remote Hosts), the sidebar's order after the own host.
    host_order: []const []const u8 = &.{},
    /// The listed ids of the hosts that have been up, on any run, which the
    /// sidebar lists even while they are down.
    been_up: []const []const u8 = &.{},
    /// The link schemes Always Open trusted, each with the app that opens it.
    trusted_links: []const Trusted = &.{},
    /// The paths Insert Path typed, newest first, for each host by its key.
    recent_paths: []const Recent = &.{},
    announced: ?[]const u8 = null,
};

/// A host's recent paths (desk/insert_path.zig), by the host's key.
pub const Recent = struct { host_key: []const u8, paths: []const []const u8 };

/// Which hosts the sidebar lists: all of them, those that are up, or the
/// chosen ones, by key.
pub const HostFilter = union(enum) { all, online, chosen: []const []const u8 };

/// The sidebar's width: 240 px at first, and between about 170 and 485 pt
/// as Rex.app lets it be dragged (a logical pixel stands in for a point).
pub const default_width = 240;
pub const min_width = 170;
pub const max_width = 485;

pub fn clampWidth(w: i32) u16 {
    return @intCast(std.math.clamp(w, min_width, max_width));
}

/// A link scheme that opens without asking, and the app it opened in.
pub const Trusted = struct { scheme: []const u8, app: []const u8 };

/// A rex id on a host, as rex writes it on the wire, and the host's key.
pub const Ref = struct { host_key: []const u8, id: []const u8 };

/// The most entries a list keeps; a longer one drops its first on save.
pub const max_refs = 256;

/// The font's pixels before the display scale: its size stepped by whole
/// points within config's range, at 96/72 as Ghostty and Pango turn points
/// into pixels on Linux.
pub fn fontPixels(size: config.Points, step: i16) u16 {
    const halves = std.math.clamp(@as(i32, size.halves) + 2 * @as(i32, step), config.Points.min, config.Points.max);
    return @intFromFloat(@round(@as(f32, @floatFromInt(halves)) * 2 / 3));
}

/// A font step kept within config's sizes, so one saved past them walks back.
pub fn fontStep(size: config.Points, want: i16) i16 {
    const halves: i32 = size.halves;
    return @intCast(std.math.clamp(want, @divFloor(config.Points.min - halves + 1, 2), @divFloor(config.Points.max - halves, 2)));
}

const max_bytes = 64 * 1024;

pub fn path(a: std.mem.Allocator) ![:0]u8 {
    if (os.getenv("XDG_STATE_HOME")) |base| {
        const value = std.mem.span(base);
        if (std.fs.path.isAbsolute(value)) return std.fs.path.joinZ(a, &.{ value, "nom", "prefs.json" });
    }
    const home = os.getenv("HOME") orelse return error.HomeNotSet;
    return std.fs.path.joinZ(a, &.{ std.mem.span(home), ".local", "state", "nom", "prefs.json" });
}

pub const Loaded = struct { prefs: Prefs = .{}, unreadable: bool = false };

pub fn load(arena: std.mem.Allocator, file_path: []const u8) Loaded {
    const bytes = std.Io.Dir.cwd().readFileAlloc(os.io(), file_path, arena, .limited(max_bytes)) catch |err| return if (err == error.FileNotFound) .{} else unreadable(err);
    return .{ .prefs = parse(arena, bytes) catch |err| return unreadable(err) };
}

fn unreadable(err: anyerror) Loaded {
    log.line(.main, "prefs-unreadable", "err={t}", .{err});
    return .{ .unreadable = true };
}

pub fn parse(arena: std.mem.Allocator, bytes: []const u8) !Prefs {
    return std.json.parseFromSliceLeaky(Prefs, arena, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

/// The file's bytes, in `arena`: each list kept to its last `max_refs`.
pub fn encode(arena: std.mem.Allocator, prefs: Prefs) ![]const u8 {
    var kept = prefs;
    inline for (.{ "muted", "unread", "unseen", "collapsed_host_keys", "collapsed_sessions", "disconnected", "host_order", "been_up", "recent_paths" }) |name| {
        const list = @field(kept, name);
        @field(kept, name) = list[list.len -| max_refs..];
    }
    return std.json.Stringify.valueAlloc(arena, kept, .{ .emit_null_optional_fields = false });
}

test "preferences round-trip through the file's bytes, collapsed hosts and sessions and recent paths too; a file that can't be read or parsed gives the defaults, is unreadable and logs its error's name, and a missing one does neither" {
    const test_log = @import("../test_log.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: test_log.Collect = .{};
    defer out.deinit();
    log.global.output = out.output();
    defer log.global.output = .{};
    try log.global.start();
    defer log.global.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try std.fs.path.join(arena.allocator(), &.{ try tmp.dir.realPathFileAlloc(os.io(), ".", arena.allocator()), "prefs.json" });
    try std.testing.expect(!load(arena.allocator(), file).unreadable);
    try tmp.dir.writeFile(os.io(), .{ .sub_path = "prefs.json", .data = try encode(arena.allocator(), .{ .width = 300 }) });
    try std.testing.expect(!load(arena.allocator(), file).unreadable);
    try tmp.dir.writeFile(os.io(), .{ .sub_path = "prefs.json", .data = "{\"sidebar\": 3}" });
    const bad = load(arena.allocator(), file);
    try std.testing.expect(bad.unreadable);
    try std.testing.expect(bad.prefs.sidebar);
    try tmp.dir.writeFile(os.io(), .{ .sub_path = "prefs.json", .data = &@as([max_bytes + 1]u8, @splat(' ')) });
    try std.testing.expect(load(arena.allocator(), file).unreadable);
    log.global.close();
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out.got.items, "\n"), '\n');
    try std.testing.expect(std.mem.endsWith(u8, lines.next().?, " main prefs-unreadable err=UnexpectedToken"));
    try std.testing.expect(std.mem.endsWith(u8, lines.next() orelse "", " main prefs-unreadable err=StreamTooLong"));
    try std.testing.expectEqual(@as(?[]const u8, null), lines.next());
    try std.testing.expectError(error.SyntaxError, parse(arena.allocator(), "{not json"));
    const got = try parse(arena.allocator(), try encode(arena.allocator(), .{ .host_key = "host:b", .session = "session:01a236e1-513b-7ccb-adfa-42fdef68b2a1", .sidebar = false, .activity = true, .by = .session, .font_step = -2, .width = 300, .host_filter = .{ .chosen = &.{ "host:far", "host:box" } }, .trusted_links = &.{ .{ .scheme = "ssh", .app = "org.gnome.Terminal.desktop" }, .{ .scheme = "vscode", .app = "code.desktop" } }, .recent_paths = &.{.{ .host_key = "own-id", .paths = &.{ "/w/b", "/w/a" } }}, .announced = "v0.0.10" }));
    try std.testing.expectEqual(@as(u16, 300), got.width);
    try std.testing.expectEqualStrings("host:box", got.host_filter.chosen[1]);
    try std.testing.expectEqual(@as(u16, default_width), (Prefs{}).width);
    try std.testing.expectEqual(@as(u16, min_width), clampWidth(-40));
    try std.testing.expectEqual(@as(u16, 300), clampWidth(300));
    try std.testing.expectEqual(@as(u16, max_width), clampWidth(9000));
    try std.testing.expectEqualStrings("host:b", got.host_key.?);
    try std.testing.expectEqualStrings("session:01a236e1-513b-7ccb-adfa-42fdef68b2a1", got.session.?);
    try std.testing.expect(!got.sidebar and got.activity and got.by == .session);
    try std.testing.expectEqual(@as(i16, -2), got.font_step);
    try std.testing.expectEqual(@as(usize, 2), got.trusted_links.len);
    try std.testing.expectEqualStrings("ssh", got.trusted_links[0].scheme);
    try std.testing.expectEqualStrings("org.gnome.Terminal.desktop", got.trusted_links[0].app);
    try std.testing.expectEqualStrings("vscode", got.trusted_links[1].scheme);
    try std.testing.expectEqualStrings("code.desktop", got.trusted_links[1].app);
    try std.testing.expectEqualStrings("own-id", got.recent_paths[0].host_key);
    try std.testing.expectEqualStrings("/w/a", got.recent_paths[0].paths[1]);
    try std.testing.expectEqualStrings("v0.0.10", got.announced.?);
    try std.testing.expectEqual(@as(u16, 16), fontPixels(.{}, 0));
    try std.testing.expectEqual(@as(u16, 17), fontPixels(.{ .halves = 25 }, 0));
    try std.testing.expectEqual(@as(u16, 13), fontPixels(.{}, got.font_step));
    try std.testing.expectEqual(@as(u16, 5), fontPixels(.{ .halves = 10 }, -4));
    try std.testing.expectEqual(@as(u16, 128), fontPixels(.{ .halves = 191 }, 1));
    // Steps stay within 4 to 96 points: a step saved past them walks back.
    try std.testing.expectEqual(@as(i16, -2), fontStep(.{}, got.font_step));
    try std.testing.expectEqual(@as(i16, 84), fontStep(.{}, 90 - 1));
    try std.testing.expectEqual(@as(i16, -8), fontStep(.{ .halves = 25 }, -100));
    // The attention lists round-trip, and a long one keeps its last entries.
    var many: [max_refs + 44]Ref = undefined;
    const ids = try arena.allocator().alloc([8]u8, many.len);
    for (&many, ids, 0..) |*r, *id, i| r.* = .{ .host_key = "host:b", .id = std.fmt.bufPrint(id, "{d}", .{i}) catch unreachable };
    const lists = try parse(arena.allocator(), try encode(arena.allocator(), .{ .muted = &.{.{ .host_key = "host:b", .id = "window:01" }}, .unread = &.{.{ .host_key = "host:c", .id = "window:02" }}, .unseen = &many, .collapsed_host_keys = &.{"host:c"}, .collapsed_sessions = many[0 .. max_refs + 1], .disconnected = &.{ "host:0199abcd-1234-7abc-8def-0123456789ab", "host:b" }, .host_order = &.{ "host:b", "host:0199abcd-1234-7abc-8def-0123456789ab" }, .been_up = &.{ "host:b", "host:c" } }));
    try std.testing.expectEqualStrings("host:c", lists.collapsed_host_keys[0]);
    try std.testing.expectEqual(@as(usize, 2), lists.disconnected.len);
    try std.testing.expectEqualStrings("host:0199abcd-1234-7abc-8def-0123456789ab", lists.disconnected[0]);
    try std.testing.expectEqual(@as(usize, 2), lists.host_order.len);
    try std.testing.expectEqualStrings("host:b", lists.host_order[0]);
    try std.testing.expectEqual(@as(usize, 2), lists.been_up.len);
    try std.testing.expectEqual(@as(usize, max_refs), lists.collapsed_sessions.len);
    try std.testing.expectEqualStrings("1", lists.collapsed_sessions[0].id);
    try std.testing.expectEqualStrings("window:01", lists.muted[0].id);
    try std.testing.expectEqualStrings("host:c", lists.unread[0].host_key);
    try std.testing.expectEqual(@as(usize, max_refs), lists.unseen.len);
    try std.testing.expectEqualStrings("44", lists.unseen[0].id);
    try std.testing.expectEqualStrings("299", lists.unseen[max_refs - 1].id);
    try std.testing.expectError(error.MissingField, parse(arena.allocator(), "{\"host\":\"box\",\"hosts\":{\"chosen\":[\"box\"]},\"collapsed_hosts\":[\"box\"],\"unread\":[{\"host\":\"box\",\"id\":\"window:02\"}]}"));
}
