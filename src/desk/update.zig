//! The update: nom's version beside the newest release's tag, the newest release a toast announced, which prefs.json keeps, whether nom can replace its own file, how far the release's download is, and what Settings › General › App Version and the toast say and offer.
const std = @import("std");
const build_options = @import("build_options");
const signature = @import("signature.zig");
const toasts = @import("toasts.zig");
const fixture = @import("fixture.zig");
const log = @import("../log.zig");
const test_log = @import("../test_log.zig");

pub const day_ms: i64 = 24 * 60 * 60 * 1000;
pub const view_release = 1;
pub const install = 2;
pub const cancel = 3;
pub const relaunch = 4;
pub const check_now = 5;
pub const release_page = "https://github.com/alex-emery/nom/releases/latest";

pub const release_key: ?signature.Key = if (build_options.update_key.len == 0) null else signature.keyOf(build_options.update_key) catch @compileError("-Dupdate-key takes an Ed25519 public key, 64 hex digits");

pub const Answer = struct { location: anyerror![]const u8, replaceable: bool = false };
pub const Outcome = union(enum) { installed, stopped, failed: anyerror };
pub const Step = enum { none, downloading, ready, failed, unverified };
pub const Offer = struct { button: toasts.Button, enabled: bool = true, accent: bool = true };
pub const Download = struct { version: []const u8, url: []const u8 };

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

pub fn resolved(alloc: std.mem.Allocator, from: []const u8, location: []const u8) ![]u8 {
    var buf: [8192]u8 = undefined;
    if (location.len > buf.len / 2) return error.NoSpaceLeft;
    @memcpy(buf[0..location.len], location);
    var aux: []u8 = &buf;
    const uri = try (try std.Uri.parse(from)).resolveInPlace(location.len, &aux);
    if (!std.mem.eql(u8, uri.scheme, "https")) return error.NotHttps;
    return std.fmt.allocPrint(alloc, "{f}", .{uri});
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
    replaceable: bool = false,
    step: Step = .none,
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
        const under_way = self.step == .downloading or self.step == .ready;
        if (!under_way) {
            self.replaceable = answer.replaceable;
            if (!self.replaceable) self.step = .none;
        }
        const release = self.releaseOf(answer.location catch |err| return self.fail(err)) catch |err| return self.fail(err);
        self.failed = false;
        self.checked_s = @divFloor(wall_ms, 1000);
        if (under_way) {
            self.alloc.free(release);
            return null;
        }
        if (!std.mem.eql(u8, self.release orelse "", release)) self.step = .none;
        if (self.release) |url| self.alloc.free(url);
        self.release = null;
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
        const url = try resolved(self.alloc, self.feed, location);
        errdefer self.alloc.free(url);
        if (!sameHost(try std.Uri.parse(url), try std.Uri.parse(self.feed))) return error.Elsewhere;
        _ = namedTag(url) orelse return error.NoRelease;
        _ = tagOf(url) orelse return error.NotAVersion;
        return url;
    }

    fn fail(self: *Check, err: anyerror) ?[]const u8 {
        log.line(.main, "update-failed", "err={t}", .{err});
        self.failed = true;
        return null;
    }

    pub fn download(self: *const Check, alloc: std.mem.Allocator) !Download {
        const url = self.release orelse return error.NoRelease;
        const tag = tagOf(url).?;
        const name = try signature.fileName(alloc, tag[1..]);
        const releases = url[0 .. tag.ptr - url.ptr - "tag/".len];
        return .{ .version = try alloc.dupe(u8, tag[1..]), .url = try std.fmt.allocPrint(alloc, "{s}download/{s}/{s}", .{ releases, tag, name }) };
    }

    pub fn ended(self: *Check, outcome: Outcome) void {
        self.step = switch (outcome) {
            .installed => .ready,
            .stopped => .none,
            .failed => |err| switch (err) {
                error.WrongSignature => .unverified,
                error.Replaced => .none,
                else => .failed,
            },
        };
        switch (outcome) {
            .failed => |err| {
                if (err == error.Replaced) self.replaceable = false;
                log.line(.main, "install-failed", "err={t}", .{err});
            },
            else => log.line(.main, "install-ended", "step={t}", .{self.step}),
        }
    }

    pub fn offer(self: *const Check) ?Offer {
        const update: toasts.Button = .{ .label = "Update", .id = install };
        return switch (self.step) {
            .none => if (self.release != null and self.replaceable) .{ .button = update } else null,
            .downloading => .{ .button = update, .enabled = false },
            .ready => .{ .button = .{ .label = "Relaunch", .id = relaunch } },
            .failed, .unverified => .{ .button = .{ .label = "Try Again", .id = install }, .accent = false },
        };
    }

    pub fn rowButton(self: *const Check) ?Offer {
        if (self.offer()) |held| return held;
        return if (self.checks()) .{ .button = .{ .label = "Check Now", .id = check_now }, .enabled = self.canCheck(), .accent = false } else null;
    }

    pub fn viewsRelease(self: *const Check) bool {
        return self.release != null and self.step != .ready;
    }

    pub fn toast(self: *const Check, buf: []u8) toasts.Toast {
        const version = tagOf(self.release.?).?[1..];
        const view: toasts.Button = .{ .label = "View Release", .id = view_release };
        const offered = if (self.offer()) |held| held.button else view;
        return switch (self.step) {
            .none => .{ .key = .update, .icon = .info, .title = std.fmt.bufPrint(buf, "nom {s} is available", .{version}) catch "A newer nom is available", .buttons = .{ offered, if (self.replaceable) view else null } },
            .downloading => .{ .key = .update, .icon = .info, .title = std.fmt.bufPrint(buf, "Downloading nom {s}", .{version}) catch "Downloading nom", .buttons = .{ .{ .label = "Cancel", .id = cancel }, null }, .stays = true },
            .ready => .{ .key = .update, .icon = .info, .title = std.fmt.bufPrint(buf, "nom {s} is ready", .{version}) catch "The newer nom is ready", .buttons = .{ offered, null }, .stays = true },
            .failed, .unverified => .{ .key = .update, .kind = .@"error", .icon = .@"error", .title = "Couldn't update nom", .buttons = .{ offered, view } },
        };
    }

    pub fn title(self: *const Check, buf: []u8) []const u8 {
        if (self.release) |url| return std.fmt.bufPrint(buf, "nom {s} → {s}", .{ self.version, tagOf(url).?[1..] }) catch "nom";
        return std.fmt.bufPrint(buf, "nom {s}", .{self.version}) catch "nom";
    }

    pub const Lines = struct { failure: []const u8 = "", status: []const u8 = "" };

    pub fn rowLines(self: *const Check, buf: []u8, checked: ?[]const u8) Lines {
        const failure = switch (self.step) {
            .none => if (self.failed) "Couldn't check for updates." else "",
            .downloading => return .{ .status = "Downloading…" },
            .ready => return .{ .status = "Relaunch to finish updating." },
            .failed => "Couldn't update.",
            .unverified => "The download couldn't be verified.",
        };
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
    _ = u.answered(at, .{ .location = error.UnknownHost });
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
    try testing.expect(u.answered(at * 1000, .{ .location = error.UnknownHost }) == null);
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
    try testing.expect(u.answered(at * 1000, .{ .location = error.ConnectionRefused }) == null);
    try testing.expectEqualStrings(fixture.release_newest, u.release orelse "");
    try testing.expectEqualStrings(couldnt, u.rowLines(&buf, "07:12").failure);
    try testing.expect(u.answered(at * 1000, .{ .location = "https://elsewhere.example/o/nom/releases/tag/v0.0.11" }) == null);
    try testing.expect(u.answered(at * 1000, .{ .location = "http://example.com/o/nom/releases/tag/v0.0.11" }) == null);
    try testing.expect(u.answered(at * 1000, .{ .location = fixture.release_newest }) == null);
    try testing.expectEqualStrings("Last checked 07:12", u.rowLines(&buf, "07:12").status);
    try testing.expectEqualStrings("v0.0.11", u.answered(at * 1000, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.11" }).?);
    log.global.close();
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out.got.items, "\n"), '\n');
    inline for ([_][]const u8{ "UnknownHost", "NoRelease", "NotAVersion", "ConnectionRefused", "Elsewhere", "NotHttps" }) |err| try testing.expect(std.mem.endsWith(u8, lines.next().?, " main update-failed err=" ++ err));
    try testing.expectEqual(@as(?[]const u8, null), lines.next());
    const t = u.toast(&buf);
    try testing.expectEqualStrings("nom 0.0.11 is available", t.title);
    try testing.expectEqualStrings("View Release", t.buttons[0].?.label);
    try testing.expectEqual(@as(?toasts.Button, null), t.buttons[1]);
    try testing.expectEqual(@as(?Offer, null), u.offer());
}

test "a newer release nom can put in its own place is offered, then followed on the toast and the App Version row through its download to Relaunch or a failure; a check answered meanwhile changes neither, a stopped download is offered again, and one that found nom's own file replaced is not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Seen = struct {
        toast: []const u8,
        kind: toasts.Kind = .info,
        first: toasts.Button,
        second: ?[]const u8 = null,
        stays: bool = false,
        row: Offer,
        failure: []const u8 = "",
        status: []const u8,
        views: bool = true,

        fn expect(want: @This(), check: *const Check) !void {
            var buf: [160]u8 = undefined;
            const t = check.toast(&buf);
            try testing.expectEqualStrings(want.toast, t.title);
            try testing.expectEqual(want.kind, t.kind);
            try testing.expectEqualDeep(@as(?toasts.Button, want.first), t.buttons[0]);
            try testing.expectEqualDeep(want.second, if (t.buttons[1]) |held| @as(?[]const u8, held.label) else null);
            try testing.expectEqual(want.stays, t.stays);
            try testing.expectEqualDeep(@as(?Offer, want.row), check.rowButton());
            const lines = check.rowLines(&buf, "07:12");
            try testing.expectEqualStrings(want.failure, lines.failure);
            try testing.expectEqualStrings(want.status, lines.status);
            try testing.expectEqual(want.views, check.viewsRelease());
        }
    };
    const update: toasts.Button = .{ .label = "Update", .id = install };
    const again: toasts.Button = .{ .label = "Try Again", .id = install };
    const relaunches: toasts.Button = .{ .label = "Relaunch", .id = relaunch };
    const found: Seen = .{ .toast = "nom 0.0.10 is available", .first = update, .second = "View Release", .row = .{ .button = update }, .status = "Last checked 07:12" };
    const downloading: Seen = .{ .toast = "Downloading nom 0.0.10", .first = .{ .label = "Cancel", .id = cancel }, .stays = true, .row = .{ .button = update, .enabled = false }, .status = "Downloading…" };
    const ready: Seen = .{ .toast = "nom 0.0.10 is ready", .first = relaunches, .stays = true, .row = .{ .button = relaunches }, .status = "Relaunch to finish updating.", .views = false };
    const failed: Seen = .{ .toast = "Couldn't update nom", .kind = .@"error", .first = again, .second = "View Release", .row = .{ .button = again, .accent = false }, .failure = "Couldn't update.", .status = "Last checked 07:12" };
    const elsewhere: Seen = .{ .toast = "nom 0.0.11 is available", .first = .{ .label = "View Release", .id = view_release }, .row = .{ .button = .{ .label = "Check Now", .id = check_now }, .accent = false }, .status = "Last checked 07:12" };
    const newer: Answer = .{ .location = "https://example.com/o/nom/releases/tag/v0.0.11", .replaceable = true };

    var u: Check = .{ .alloc = testing.allocator, .version = "0.0.9", .feed = fixture.release_feed };
    defer u.deinit();
    try testing.expectError(error.NoRelease, u.download(arena));
    _ = u.answered(0, .{ .location = "https://example.com/o/nom/releases/tag/v0.0.8", .replaceable = true });
    try testing.expectEqual(@as(?Offer, null), u.offer());
    try testing.expectError(error.NoRelease, u.download(arena));

    _ = u.answered(0, .{ .location = fixture.release_newest, .replaceable = true });
    try found.expect(&u);
    try testing.expectEqualDeep(Download{ .version = "0.0.10", .url = "https://example.com/o/nom/releases/download/v0.0.10/nom-gui-v0.0.10-linux-x86_64" }, try u.download(arena));

    u.step = .downloading;
    try downloading.expect(&u);
    try testing.expectEqual(@as(?[]const u8, null), u.answered(0, newer));
    _ = u.answered(0, .{ .location = error.UnknownHost });
    try downloading.expect(&u);
    try testing.expectEqualStrings(fixture.release_newest, u.release.?);
    _ = u.answered(0, .{ .location = fixture.release_newest });
    u.ended(.stopped);
    try found.expect(&u);

    u.ended(.{ .failed = error.Truncated });
    try failed.expect(&u);
    _ = u.answered(0, .{ .location = error.UnknownHost, .replaceable = true });
    try failed.expect(&u);
    u.ended(.{ .failed = error.WrongSignature });
    var unverified = failed;
    unverified.failure = "The download couldn't be verified.";
    try unverified.expect(&u);
    _ = u.answered(0, .{ .location = fixture.release_newest, .replaceable = true });
    try unverified.expect(&u);
    _ = u.answered(0, .{ .location = error.UnknownHost });
    try testing.expectEqual(@as(?Offer, null), u.offer());
    try testing.expectEqual(Step.none, u.step);

    u.ended(.installed);
    _ = u.answered(0, newer);
    try ready.expect(&u);
    u.ended(.{ .failed = error.Truncated });
    try testing.expectEqualStrings("v0.0.11", u.answered(0, newer).?);
    try testing.expectEqual(Step.none, u.step);
    u.ended(.{ .failed = error.Replaced });
    try elsewhere.expect(&u);
}

test "a redirect is resolved against the page that named it, and one that leaves https is refused" {
    const cases = [_]struct { location: []const u8, want: anyerror![]const u8 }{
        .{ .location = "https://assets.example.net/f?sig=a%2Fb&x=1", .want = "https://assets.example.net/f?sig=a%2Fb&x=1" },
        .{ .location = "/o/nom/f", .want = "https://example.com/o/nom/f" },
        .{ .location = "http://example.com/f", .want = error.NotHttps },
        .{ .location = &@as([5000]u8, @splat('a')), .want = error.NoSpaceLeft },
    };
    for (cases) |case| {
        const got = resolved(testing.allocator, fixture.release_feed, case.location);
        defer if (got) |url| testing.allocator.free(url) else |_| {};
        if (case.want) |want| try testing.expectEqualStrings(want, try got) else |err| try testing.expectError(err, got);
    }
}
