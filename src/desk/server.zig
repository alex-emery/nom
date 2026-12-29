//! The Server page's words: how long the local Rex Server has run, the lines its version popover lists, the notice that the installed rex isn't the running one, what Stop and Restart ask, and the exit_empty warning.
const std = @import("std");
const api = @import("../rex/api.zig");
const toasts = @import("toasts.zig");
const control = @import("../rex/control.zig");

/// "Running for 5d 13h", "2h 5m", "3m 20s" or "40s" (Rex.app shows the
/// first; the others follow its two largest units). With
/// no start known, just "Running".
pub fn uptime(buf: []u8, started_ms: ?i64, now_ms: i64) []const u8 {
    const start = started_ms orelse return "Running";
    const s: u64 = @intCast(@max(@divFloor(now_ms - start, 1000), 0));
    const d = s / 86400;
    const h = s % 86400 / 3600;
    const m = s % 3600 / 60;
    return (if (d > 0)
        std.fmt.bufPrint(buf, "Running for {d}d {d}h", .{ d, h })
    else if (h > 0)
        std.fmt.bufPrint(buf, "Running for {d}h {d}m", .{ h, m })
    else if (m > 0)
        std.fmt.bufPrint(buf, "Running for {d}m {d}s", .{ m, s % 60 })
    else
        std.fmt.bufPrint(buf, "Running for {d}s", .{s})) catch "Running";
}

/// The running server's row: its uptime, and what exit_empty adds.
pub fn rowText(buf: []u8, started_ms: ?i64, now_ms: i64, exit_empty: bool) []const u8 {
    var first: [64]u8 = undefined;
    const up = uptime(&first, started_ms, now_ms);
    return std.fmt.bufPrint(buf, "{s}{s}", .{ up, if (exit_empty) " \u{b7} Exits when empty" else "" }) catch up;
}

pub const Line = struct { label: []const u8, value: []const u8 };

/// The version popover's lines: the running server, what a
/// restart would run, and the API revision; the rest of server.version's
/// answer follows. `version` is the answer as rex
/// wrote it, empty until it comes; `installed` is the rex on PATH.
pub fn info(a: std.mem.Allocator, version: []const u8, installed: ?[]const u8) ![]const Line {
    var out: std.ArrayList(Line) = .empty;
    const v: api.ServerVersion = if (version.len > 0) api.parse(api.ServerVersion, a, version) catch .{} else .{};
    if (v.rex_version.len > 0) try out.append(a, .{ .label = "Running Server", .value = v.rex_version });
    if (installed) |text| try out.append(a, .{ .label = "After Restart", .value = text });
    try out.append(a, .{ .label = "API Revision", .value = if (v.api_revision == 0)
        try std.fmt.allocPrint(a, "{d}", .{control.api_revision})
    else
        try std.fmt.allocPrint(a, "{d}, server {d}-{d}", .{ control.api_revision, v.api_min_revision, v.api_revision }) });
    if (v.commit.len > 0) try out.append(a, .{ .label = "Commit", .value = try std.fmt.allocPrint(a, "{s}{s}", .{ v.commit[0..@min(v.commit.len, 12)], if (v.dirty) " (modified)" else "" }) });
    if (v.built_at) |at| try out.append(a, .{ .label = "Built", .value = at });
    if (v.platform.len > 0) try out.append(a, .{ .label = "Platform", .value = v.platform });
    return out.items;
}

/// The version `rex version` prints on its first line, "rex 1.0.2-snapshot.2949".
pub fn installedOf(output: []const u8) ?[]const u8 {
    const first = std.mem.trim(u8, std.mem.sliceTo(output, '\n'), " \r\t");
    if (!std.mem.startsWith(u8, first, "rex ")) return null;
    const version = std.mem.trim(u8, first["rex ".len..], " ");
    return if (version.len > 0) version else null;
}

pub const Notice = struct { title: []const u8, body: []const u8 };

/// Stands in for Rex.app's "Rex.app includes a newer Rex Server": the rex
/// on PATH isn't the one running, and a restart would run it. The running
/// version comes from the server.version answer.
pub fn notice(a: std.mem.Allocator, version: []const u8, installed: ?[]const u8) !?Notice {
    const have = installed orelse return null;
    if (version.len == 0) return null;
    const v = api.parse(api.ServerVersion, a, version) catch return null;
    if (v.rex_version.len == 0 or std.mem.eql(u8, v.rex_version, have)) return null;
    return .{ .title = "A different rex is installed", .body = try std.fmt.allocPrint(a, "Rex Server {s} is running; the installed rex is {s}.", .{ v.rex_version, have }) };
}

pub const restart_label = "Restart Server\u{2026}";
pub const stop_label = "Stop Server\u{2026}";
/// The questions, under Rex.app's headings.
pub const stop_heading = "Stop the Rex Server?";
pub const stop_confirm = "Stop Server";
pub const restart_heading = "Restart the Rex Server?";
pub const restart_confirm = "Restart Server";
pub const confirm_body = "Any work in progress will be lost.";

/// The warning for a server that stops on its own, shown once per server
/// process.
pub fn exitsEmpty() toasts.Toast {
    return .{
        .key = .exits_empty,
        .kind = .warning,
        .icon = .warning,
        .title = "Rex Server exits when empty",
        .body = "This server stops on its own once its last session and connection close. Run rex server start for one that stays.",
    };
}

const testing = std.testing;

test "the server's row says how long it has run, in its two largest units, and when it exits when empty" {
    var buf: [64]u8 = undefined;
    const start: i64 = 1_000_000;
    const cases = [_]struct { ago_s: i64, want: []const u8 }{
        .{ .ago_s = 40, .want = "Running for 40s" },
        .{ .ago_s = 200, .want = "Running for 3m 20s" },
        .{ .ago_s = 2 * 3600 + 5 * 60 + 9, .want = "Running for 2h 5m" },
        .{ .ago_s = (5 * 24 + 13) * 3600 + 59, .want = "Running for 5d 13h" },
        // A clock behind the start reads as none has passed.
        .{ .ago_s = -30, .want = "Running for 0s" },
    };
    for (cases) |case| try testing.expectEqualStrings(case.want, uptime(&buf, start, start + case.ago_s * 1000));
    try testing.expectEqualStrings("Running", uptime(&buf, null, start));
    try testing.expectEqualStrings("Running for 40s \u{b7} Exits when empty", rowText(&buf, start, start + 40_000, true));
    try testing.expectEqualStrings("Running for 40s", rowText(&buf, start, start + 40_000, false));
}

test "the version popover lists what rex says of the server and the rex a restart would run; the notice appears only when they differ" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const answer =
        \\{"rex_version":"1.0.2","platform":"linux_amd64","commit":"011bcfc14e4af31f1b737aaca6ebdf8f99917eca","built_at":"2026-12-03T19:40:05Z","dirty":true,"api_revision":32}
    ;
    const lines = try info(a, answer, "1.0.3");
    const want = [_]Line{
        .{ .label = "Running Server", .value = "1.0.2" },
        .{ .label = "After Restart", .value = "1.0.3" },
        .{ .label = "API Revision", .value = "75, server 0-32" },
        .{ .label = "Commit", .value = "011bcfc14e4a (modified)" },
        .{ .label = "Built", .value = "2026-12-03T19:40:05Z" },
        .{ .label = "Platform", .value = "linux_amd64" },
    };
    try testing.expectEqual(want.len, lines.len);
    for (want, lines) |w, got| {
        try testing.expectEqualStrings(w.label, got.label);
        try testing.expectEqualStrings(w.value, got.value);
    }
    // Before the answer, and for a server that doesn't say its revisions.
    const early = try info(a, "", null);
    try testing.expectEqual(@as(usize, 1), early.len);
    try testing.expectEqualStrings("75", early[0].value);
    try testing.expectEqualStrings("75", (try info(a, "{\"rex_version\":\"0.9\"}", null))[1].value);

    const n = (try notice(a, answer, "1.0.3")).?;
    try testing.expectEqualStrings("Rex Server 1.0.2 is running; the installed rex is 1.0.3.", n.body);
    try testing.expectEqual(@as(?Notice, null), try notice(a, answer, "1.0.2"));
    try testing.expectEqual(@as(?Notice, null), try notice(a, answer, null));
    try testing.expectEqual(@as(?Notice, null), try notice(a, "", "1.0.3"));
    try testing.expectEqualStrings("1.0.2-snapshot.2949", installedOf("rex 1.0.2-snapshot.2949\ncommit: 011b\n").?);
    try testing.expectEqual(@as(?[]const u8, null), installedOf("error: no such command\n"));
    try testing.expectEqual(@as(?[]const u8, null), installedOf(""));
}
