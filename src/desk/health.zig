//! Settings › Diagnostics and Copy Debug Info: a row for the Rex Server, each other connected host, nom and this computer, with their words and what counts as slow or busy.
const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const hosts = @import("hosts.zig");
const watch = @import("../watch.zig");

const busy_over_pct = 25;
const over_after_ns = 9 * 60 * diagnostics.s;

pub const Host = struct {
    link: diagnostics.Host,
    stage: hosts.Stage,
    own: bool,
    local: bool,
    slow: watch.Slow = .{},
    when: []const u8 = "",
};

pub const Facts = struct {
    now_ms: u32 = 0,
    hosts: []const Host = &.{},
    nom: watch.Slow = .{},
    nom_when: []const u8 = "",
    disk: ?u8 = null,
    now: watch.Usage,
    since: ?watch.Usage = null,
    noted: ?watch.Usage = null,
    oldest: ?watch.Usage = null,
    copied: bool = false,
};

pub const Row = struct {
    title: []const u8,
    value: []const u8 = "",
    warn: bool = false,
    line: []const u8 = "",
};

pub fn rows(a: std.mem.Allocator, facts: Facts) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    for (facts.hosts) |h| {
        if (h.stage != .paused) try out.append(a, try hostRow(a, h, facts));
    }
    try out.append(a, try nomRow(a, facts));
    try out.append(a, computerRow(facts));
    return out.items;
}

fn hostRow(a: std.mem.Allocator, h: Host, facts: Facts) !Row {
    var row: Row = .{
        .title = if (h.own) "Rex Server" else h.link.label,
        .value = hosts.flagOf(h.stage),
        .warn = h.stage == .reconnecting or h.stage == .failed,
        .line = try slowLine(a, "Slow", h.slow, h.when, h.own and h.local),
    };
    if (h.stage != .up) return row;
    const silent = diagnostics.silentNs(&h.link, facts.now_ms);
    if (silent >= watch.threshold(.pending).? * diagnostics.ms) {
        row.value = try std.fmt.allocPrint(a, "Not answering for {f}", .{diagnostics.ageOf(silent)});
        row.warn = true;
    } else if (answeredIn(h.link, facts.copied)) |took| {
        row.value = try std.fmt.allocPrint(a, "Answers in {f}", .{diagnostics.durOf(took)});
    }
    return row;
}

fn answeredIn(link: diagnostics.Host, copied: bool) ?u64 {
    if (!copied) return link.probe_ns;
    return if (link.answer_ns == 0) null else link.answer_ns;
}

fn nomRow(a: std.mem.Allocator, facts: Facts) !Row {
    var row: Row = .{ .title = "nom", .line = try slowLine(a, "Froze", facts.nom, facts.nom_when, true) };
    const over = overTenMinutes(facts);
    if (facts.copied) {
        if (over) |pct| row.value = try std.fmt.allocPrint(a, "{f} CPU over 10 min", .{Percent{ .of = pct }});
        return row;
    }
    const recent = facts.now.cpuPct(facts.since orelse return row) orelse return row;
    row.value = try std.fmt.allocPrint(a, "{f} CPU", .{Percent{ .of = recent }});
    if (over) |pct| row.value = try std.fmt.allocPrint(a, "{s}, {f} over 10 min", .{ row.value, Percent{ .of = pct } });
    return row;
}

fn overTenMinutes(facts: Facts) ?f64 {
    const oldest = facts.oldest orelse return null;
    if (facts.now.at_ns -| oldest.at_ns < over_after_ns) return null;
    return facts.now.cpuPct(oldest);
}

fn computerRow(facts: Facts) Row {
    var row: Row = .{ .title = "This Computer" };
    const since = facts.since orelse facts.noted orelse return row;
    const busy = busiest(facts.now.load.latePct(since.load), facts.disk);
    row.value = switch (busy) {
        .neither => "Not busy",
        .cpu => "CPU busy",
        .disk => "Disk busy",
    };
    row.warn = busy != .neither;
    return row;
}

const Busiest = enum { neither, cpu, disk };

fn busiest(late: ?u8, io: ?u8) Busiest {
    const cpu = late orelse 0;
    const disk = io orelse 0;
    if (@max(cpu, disk) <= busy_over_pct) return .neither;
    return if (disk >= cpu) .disk else .cpu;
}

fn slowLine(a: std.mem.Allocator, verb: []const u8, slow: watch.Slow, when: []const u8, here: bool) ![]const u8 {
    if (slow.count == 0) return "";
    const times = if (slow.count == 1) "once, " else try std.fmt.allocPrint(a, "{d} times, last ", .{slow.count});
    const ending = if (!here) "" else switch (busiest(slow.busy.late, slow.busy.io)) {
        .neither => "",
        .cpu => ", CPU busy",
        .disk => ", disk busy",
    };
    return std.fmt.allocPrint(a, "{s} {s}{s} for {f}{s}", .{ verb, times, when, diagnostics.durOf(@as(u64, slow.ms) * diagnostics.ms), ending });
}

const Percent = struct {
    of: f64,

    pub fn format(self: Percent, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.of < 9.95) try w.print("{d:.1}%", .{self.of}) else try w.print("{d:.0}%", .{self.of});
    }
};

const testing = std.testing;

fn expectRow(want: Row, got: Row) !void {
    try testing.expectEqualStrings(want.title, got.title);
    try testing.expectEqualStrings(want.value, got.value);
    try testing.expectEqual(want.warn, got.warn);
    try testing.expectEqualStrings(want.line, got.line);
}

test "a row for the Rex Server, each connected host, nom and this computer: how it is now, in the warning colour when wrong, and when it was last slow, saying busy over a quarter only of this computer; nom's ten minutes only once its notes span nine, and a copy with nothing that was only read while the page showed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = diagnostics.s;
    const own: Host = .{ .link = .{ .label = "laptop", .conn = .up, .probe_ns = 400_000, .answer_ns = 2 * diagnostics.ms }, .stage = .up, .own = true, .local = true };
    const studio: Host = .{ .link = .{ .label = "studio", .conn = .up, .probe_ns = 24 * diagnostics.ms }, .stage = .up, .own = false, .local = false };
    const quiet: watch.Usage = .{ .at_ns = 600 * s, .cpu_ns = 4200 * diagnostics.ms };
    const second_ago: watch.Usage = .{ .at_ns = 599 * s, .cpu_ns = 4194 * diagnostics.ms };
    const ten_minutes_ago: watch.Usage = .{ .at_ns = 0, .cpu_ns = 0 };
    var facts: Facts = .{ .hosts = &.{ own, studio }, .now = quiet, .since = second_ago, .oldest = ten_minutes_ago };
    var out = try rows(a, facts);
    try testing.expectEqual(@as(usize, 4), out.len);
    try expectRow(.{ .title = "Rex Server", .value = "Answers in 0.4 ms" }, out[0]);
    try expectRow(.{ .title = "studio", .value = "Answers in 24 ms" }, out[1]);
    try expectRow(.{ .title = "nom", .value = "0.6% CPU, 0.7% over 10 min" }, out[2]);
    try expectRow(.{ .title = "This Computer", .value = "Not busy" }, out[3]);

    facts.since = null;
    try expectRow(.{ .title = "nom" }, (try rows(a, facts))[2]);
    facts.copied = true;
    out = try rows(a, facts);
    try expectRow(.{ .title = "Rex Server", .value = "Answers in 2.0 ms" }, out[0]);
    try expectRow(.{ .title = "studio" }, out[1]);
    try expectRow(.{ .title = "nom", .value = "0.7% CPU over 10 min" }, out[2]);
    facts.copied = false;
    facts.since = second_ago;

    var silent = own;
    silent.link.probe_wait_ns = 4200 * diagnostics.ms;
    silent.slow = .{ .count = 3, .ms = 8200, .busy = .{ .late = 25, .io = 25 } };
    silent.when = "14:03";
    var busy_studio = studio;
    busy_studio.slow = .{ .count = 1, .ms = 2100, .busy = .{ .late = 90, .io = 90 } };
    busy_studio.when = "23 Dec, 06:09";
    facts.hosts = &.{ silent, busy_studio };
    facts.nom = .{ .count = 2, .ms = 340, .busy = .{ .late = 26, .io = 3 } };
    facts.nom_when = "14:01";
    facts.disk = 26;
    facts.now.cpu_ns = 84 * s;
    facts.since.?.cpu_ns = 84 * s - 6 * diagnostics.ms;
    out = try rows(a, facts);
    try expectRow(.{ .title = "Rex Server", .value = "Not answering for 4.2 s", .warn = true, .line = "Slow 3 times, last 14:03 for 8.2 s" }, out[0]);
    try expectRow(.{ .title = "studio", .value = "Answers in 24 ms", .line = "Slow once, 23 Dec, 06:09 for 2.1 s" }, out[1]);
    try expectRow(.{ .title = "nom", .value = "0.6% CPU, 14% over 10 min", .line = "Froze 2 times, last 14:01 for 340 ms, CPU busy" }, out[2]);
    try expectRow(.{ .title = "This Computer", .value = "Disk busy", .warn = true }, out[3]);

    var slow_own = own;
    slow_own.slow = .{ .count = 1, .ms = 8200, .busy = .{ .late = 30, .io = 40 } };
    slow_own.when = "14:03";
    var remote_socket = slow_own;
    remote_socket.local = false;
    var reconnecting = slow_own;
    reconnecting.stage = .reconnecting;
    reconnecting.slow = .{};
    var failed = busy_studio;
    failed.stage = .failed;
    var connecting = studio;
    connecting.stage = .connecting;
    var disconnected = studio;
    disconnected.stage = .paused;
    facts.hosts = &.{ slow_own, remote_socket, reconnecting, failed, connecting, disconnected };
    facts.disk = null;
    facts.since.?.load = .{};
    facts.now.load = .{ .waited_ns = 100, .late_ns = 26 };
    facts.oldest = .{ .at_ns = 61 * s, .cpu_ns = 0 };
    out = try rows(a, facts);
    try testing.expectEqual(@as(usize, 7), out.len);
    try expectRow(.{ .title = "Rex Server", .value = "Answers in 0.4 ms", .line = "Slow once, 14:03 for 8.2 s, disk busy" }, out[0]);
    try expectRow(.{ .title = "Rex Server", .value = "Answers in 0.4 ms", .line = "Slow once, 14:03 for 8.2 s" }, out[1]);
    try expectRow(.{ .title = "Rex Server", .value = "Reconnecting\u{2026}", .warn = true }, out[2]);
    try expectRow(.{ .title = "studio", .value = "Couldn\u{2019}t connect", .warn = true, .line = "Slow once, 23 Dec, 06:09 for 2.1 s" }, out[3]);
    try expectRow(.{ .title = "studio", .value = "Connecting\u{2026}" }, out[4]);
    try expectRow(.{ .title = "nom", .value = "0.6% CPU", .line = "Froze 2 times, last 14:01 for 340 ms, CPU busy" }, out[5]);
    try expectRow(.{ .title = "This Computer", .value = "CPU busy", .warn = true }, out[6]);

    facts.since = null;
    facts.hosts = &.{};
    facts.nom = .{};
    facts.noted = .{ .at_ns = 590 * s, .cpu_ns = 0 };
    out = try rows(a, facts);
    try expectRow(.{ .title = "nom" }, out[0]);
    try expectRow(.{ .title = "This Computer", .value = "CPU busy", .warn = true }, out[1]);
    facts.noted = null;
    out = try rows(a, facts);
    try expectRow(.{ .title = "This Computer" }, out[1]);
}
