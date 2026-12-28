//! The update notice: nom's version beside the newest release's tag, the newest release a toast announced, which prefs.json keeps, and what Settings › General › App Version and the toast say about it.
const std = @import("std");
const toasts = @import("toasts.zig");
const fixture = @import("fixture.zig");
const log = @import("../log.zig");
const test_log = @import("../test_log.zig");

pub const day_ms: i64 = 24 * 60 * 60 * 1000;
pub const view_release = 1;
pub const release_page = "https://github.com/alex-emery/nom/releases/latest";

pub const Answer = union(enum) { location: []const u8, failed: anyerror };

const Version = struct {
    parts: [3]u32,

    pub fn parse(text: []const u8) ?Version {
        var out: Version = .{ .parts = undefined };
        var it = std.mem.splitScalar(u8, text, '.');
        for (&out.parts) |*part| {
            const digits = it.next() orelse return null;
            for (digits) |ch| if (!std.ascii.isDigit(ch)) return null;
            part.* = std.fmt.parseInt(u32, digits, 10) catch return null;
        }
        return if (it.next() == null) out else null;
    }

    pub fn newer(self: Version, than: Version) bool {
        return std.mem.order(u32, &self.parts, &than.parts) == .gt;
    }
};

fn tagOf(url: []const u8) ?[]const u8 {
    const tag = namedTag(url) orelse return null;
    return if (tag.len > 1 and tag[0] == 'v' and Version.parse(tag[1..]) != null) tag else null;
}

fn namedTag(url: []const u8) ?[]const u8 {
    const uri = std.Uri.parse(url) catch return null;
    var segments = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, uri.path.percent_encoded, "/"), '/');
    const tag = segments.next() orelse return null;
    return if (std.mem.eql(u8, segments.next() orelse "", "tag")) tag else null;
}

pub fn toast(buf: []u8, tag: []const u8) toasts.Toast {
    return .{ .key = .update, .icon = .info, .title = std.fmt.bufPrint(buf, "nom {s} is available", .{tag[1..]}) catch "A newer nom is available", .buttons = .{ .{ .label = "View Release", .id = view_release }, null } };
}

fn sameHost(a: std.Uri, b: std.Uri) bool {
    var a_buf: [256]u8 = undefined;
    var b_buf: [256]u8 = undefined;
    const a_host = (a.host orelse return false).toRaw(&a_buf) catch return false;
    const b_host = (b.host orelse return false).toRaw(&b_buf) catch return false;
    return std.ascii.eqlIgnoreCase(a_host, b_host);
}

pub const Check = struct {
    alloc: std.mem.Allocator,
    version: []const u8,
    feed: []const u8,
    checking: bool = false,
    failed: bool = false,
    release: ?[]u8 = null,
    answered_ms: ?i64 = null,
    checked_s: ?i64 = null,
    announced: ?[]u8 = null,
    gen: u32 = 0,

    pub fn deinit(self: *Check) void {
        if (self.release) |url| self.alloc.free(url);
        if (self.announced) |tag| self.alloc.free(tag);
    }

    pub fn load(self: *Check, tag: ?[]const u8) void {
        if (self.announced) |held| self.alloc.free(held);
        self.announced = if (tag) |t| self.alloc.dupe(u8, t) catch null else null;
    }

    pub fn announce(self: *Check, tag: []const u8) void {
        if (self.announced) |held| if (std.mem.eql(u8, held, tag)) return;
        const copy = self.alloc.dupe(u8, tag) catch return;
        if (self.announced) |held| self.alloc.free(held);
        self.announced = copy;
        self.gen +%= 1;
    }

    pub fn checks(self: *const Check) bool {
        return Version.parse(self.version) != null;
    }

    pub fn canCheck(self: *const Check) bool {
        return self.checks() and !self.checking;
    }

    pub fn dueIn(self: *const Check, wall_ms: i64) ?u64 {
        if (!self.canCheck()) return null;
        const since = wall_ms - (self.answered_ms orelse return 0);
        return if (since < 0) 0 else @intCast(@max(day_ms - since, 0));
    }

    pub fn asked(self: *Check) void {
        self.checking = true;
    }

    pub fn answered(self: *Check, wall_ms: i64, answer: Answer) ?[]const u8 {
        self.answered_ms = wall_ms;
        self.checking = false;
        const location = switch (answer) {
            .location => |url| url,
            .failed => |err| return self.fail(err),
        };
        const release = self.releaseOf(location) catch |err| return self.fail(err);
        if (self.release) |url| self.alloc.free(url);
        self.release = null;
        self.failed = false;
        self.checked_s = @divFloor(wall_ms, 1000);
        const tag = tagOf(release).?;
        if (!Version.parse(tag[1..]).?.newer(Version.parse(self.version).?)) {
            self.alloc.free(release);
            return null;
        }
        self.release = release;
        if (self.announced) |was| if (std.mem.eql(u8, was, tag)) return null;
        return tag;
    }

    fn releaseOf(self: *Check, location: []const u8) ![]u8 {
        var buf: [2048]u8 = undefined;
        if (location.len > buf.len / 2) return error.NoSpaceLeft;
        @memcpy(buf[0..location.len], location);
        var aux: []u8 = &buf;
        const page = try std.Uri.parse(self.feed);
        const uri = try page.resolveInPlace(location.len, &aux);
        if (!std.mem.eql(u8, uri.scheme, "https") or !sameHost(uri, page)) return error.Elsewhere;
        const url = try std.fmt.allocPrint(self.alloc, "{f}", .{uri});
        errdefer self.alloc.free(url);
        _ = namedTag(url) orelse return error.NoRelease;
        _ = tagOf(url) orelse return error.NotAVersion;
        return url;
    }

    fn fail(self: *Check, err: anyerror) ?[]const u8 {
        log.line(.main, "update-failed", "err={t}", .{err});
        self.failed = true;
        return null;
    }

    pub fn title(self: *const Check, buf: []u8) []const u8 {
        if (self.release) |url| return std.fmt.bufPrint(buf, "nom {s} → {s}", .{ self.version, tagOf(url).?[1..] }) catch "nom";
        return std.fmt.bufPrint(buf, "nom {s}", .{self.version}) catch "nom";
    }

    pub const Lines = struct { failure: []const u8 = "", status: []const u8 = "" };

    pub fn rowLines(self: *const Check, buf: []u8, checked: ?[]const u8) Lines {
        const failure = if (self.failed) "Couldn't check for updates." else "";
        const when = checked orelse return .{ .failure = failure };
        const found = std.fmt.bufPrint(buf, "{s}Last checked {s}", .{ if (self.release == null) "Up to date. " else "", when });
        return .{ .failure = failure, .status = found catch "" };
    }
};

const testing = std.testing;

test "versions compare part by part as numbers of digits alone, a development build's version is none, and a release's tag is the last segment of its page's path, after tag/, v and three numbers" {
    try testing.expect(Version.parse("0.0.10").?.newer(Version.parse("0.0.9").?));
    try testing.expect(Version.parse("1.0.0").?.newer(Version.parse("0.9.9").?));
    try testing.expect(!Version.parse("0.0.9").?.newer(Version.parse("0.0.9").?));
    try testing.expect(!Version.parse("0.0.9").?.newer(Version.parse("0.0.10").?));
    try testing.expect(Version.parse("0.1.0-dev") == null);
    try testing.expect(Version.parse("0.1") == null);
    try testing.expect(Version.parse("0.0.1_0") == null);
    try testing.expect(Version.parse("+0.0.1") == null);
    try testing.expectEqualStrings("v0.0.10", tagOf(fixture.release_newest) orelse "");
    try testing.expectEqualStrings("v0.0.10", tagOf(fixture.release_newest ++ "/") orelse "");
    try testing.expectEqualStrings("v0.0.10", tagOf(fixture.release_newest ++ "?from=latest#notes") orelse "");
    try testing.expect(tagOf("https://example.com/o/nom/releases") == null);
    try testing.expect(tagOf("https://example.com/o/nom/releases/tag/0.0.10") == null);
}

test "a release build checks at launch, one check at a time, and again a day after its last answer by the wall clock, which sleep doesn't stop, and at once when the clock was set back before that answer; a development build never does" {
    const at: i64 = 1_797_405_120_000;
    const next = at + day_ms;
    var u: Check = .{ .alloc = testing.allocator, .version = "0.0.9", .feed = fixture.release_feed };
    defer u.deinit();
    try testing.expect(u.canCheck());
    try testing.expectEqual(@as(?u64, 0), u.dueIn(at));
    u.asked();
    try testing.expect(!u.canCheck());
    try testing.expectEqual(@as(?u64, null), u.dueIn(at));
    _ = u.answered(at, .{ .failed = error.UnknownHost });
    try testing.expect(u.canCheck());
    try testing.expectEqual(@as(?u64, day_ms), u.dueIn(at));
    try testing.expectEqual(@as(?u64, 1), u.dueIn(next - 1));
    try testing.expectEqual(@as(?u64, 0), u.dueIn(next));
    _ = u.answered(next, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.9" });
    try testing.expectEqual(@as(?u64, std.time.ms_per_hour), u.dueIn(next + day_ms - std.time.ms_per_hour));
    try testing.expectEqual(@as(?u64, 0), u.dueIn(next - std.time.ms_per_hour));
    const dev: Check = .{ .alloc = testing.allocator, .version = "0.1.0-dev", .feed = fixture.release_feed };
    try testing.expect(!dev.canCheck());
    try testing.expectEqual(@as(?u64, null), dev.dueIn(at));
}

test "the App Version row says on one line that the last check failed and on the next what the last check that worked found and when; a newer release is announced once, with its page resolved against the feed, and a failed check keeps it" {
    var buf: [160]u8 = undefined;
    const at: i64 = 1_797_405_120;
    const couldnt = "Couldn't check for updates.";
    var out: test_log.Collect = .{};
    defer out.deinit();
    log.global.output = out.output();
    defer log.global.output = .{};
    try log.global.start();
    defer log.global.close();
    var u: Check = .{ .alloc = testing.allocator, .version = "0.0.9", .feed = fixture.release_feed };
    defer u.deinit();
    try testing.expectEqualStrings("nom 0.0.9", u.title(&buf));
    try testing.expectEqualStrings("", u.rowLines(&buf, null).failure);
    try testing.expectEqualStrings("", u.rowLines(&buf, null).status);
    u.asked();
    try testing.expect(u.answered(at * 1000, .{ .failed = error.UnknownHost }) == null);
    try testing.expectEqualStrings(couldnt, u.rowLines(&buf, null).failure);
    try testing.expectEqual(@as(?i64, null), u.checked_s);
    try testing.expect(u.answered(at * 1000, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.9" }) == null);
    try testing.expectEqualStrings("", u.rowLines(&buf, "07:12").failure);
    try testing.expectEqualStrings("Up to date. Last checked 07:12", u.rowLines(&buf, "07:12").status);
    try testing.expect(u.answered(0, .{ .location = "https://example.com/o/nom/releases" }) == null);
    try testing.expectEqual(@as(?i64, at), u.checked_s);
    u.asked();
    try testing.expectEqualStrings(couldnt, u.rowLines(&buf, "07:12").failure);
    try testing.expectEqualStrings("Up to date. Last checked 07:12", u.rowLines(&buf, "07:12").status);
    try testing.expect(u.answered(at * 1000, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.11-rc1" }) == null);
    try testing.expectEqualStrings("v0.0.10", u.answered(at * 1000, .{ .location = "/o/nom/releases/tag/v0.0.10" }) orelse "");
    u.announce("v0.0.10");
    try testing.expectEqualStrings("Last checked 07:12", u.rowLines(&buf, "07:12").status);
    try testing.expectEqualStrings("nom 0.0.9 → 0.0.10", u.title(&buf));
    try testing.expect(u.answered(at * 1000, .{ .failed = error.ConnectionRefused }) == null);
    try testing.expectEqualStrings(fixture.release_newest, u.release orelse "");
    try testing.expectEqualStrings(couldnt, u.rowLines(&buf, "07:12").failure);
    try testing.expect(u.answered(at * 1000, .{ .location = "https://elsewhere.example/o/nom/releases/tag/v0.0.11" }) == null);
    try testing.expect(u.answered(at * 1000, .{ .location = "http://example.com/o/nom/releases/tag/v0.0.11" }) == null);
    try testing.expect(u.answered(at * 1000, .{ .location = fixture.release_newest }) == null);
    try testing.expectEqualStrings("Last checked 07:12", u.rowLines(&buf, "07:12").status);
    try testing.expectEqualStrings("v0.0.11", u.answered(at * 1000, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.11" }).?);
    log.global.close();
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out.got.items, "\n"), '\n');
    inline for ([_][]const u8{ "UnknownHost", "NoRelease", "NotAVersion", "ConnectionRefused", "Elsewhere", "Elsewhere" }) |err| try testing.expect(std.mem.endsWith(u8, lines.next().?, " main update-failed err=" ++ err));
    try testing.expectEqual(@as(?[]const u8, null), lines.next());
    const t = toast(&buf, "v0.0.11");
    try testing.expectEqualStrings("nom 0.0.11 is available", t.title);
    try testing.expectEqualStrings("View Release", t.buttons[0].?.label);
}
