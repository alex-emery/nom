//! The text Copy Version Info and Copy Debug Info put on the clipboard: nom's and each host's version, then the app, system, host and pane state the stats overlay measures and Settings › Diagnostics' rows.
const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const health = @import("health.zig");
const server = @import("server.zig");

/// What the running app is built from and on.
pub const Build = struct {
    /// What nom sends rex as its client version.
    nom: []const u8,
    gtk: []const u8,
    adw: []const u8,
    /// `rex version`'s first answer on PATH, when it ran.
    installed: ?[]const u8 = null,
};

/// One host's server.version answer as rex wrote it, empty until it comes.
pub const Version = struct { label: []const u8, answer: []const u8 };

/// The version report: nom, then each host's running server.
pub fn version(w: *std.Io.Writer, a: std.mem.Allocator, b: Build, hosts: []const Version) !void {
    try w.print("nom {s} (linux)\n", .{b.nom});
    for (hosts) |h| {
        const lines = try server.info(a, h.answer, null);
        if (h.answer.len == 0) {
            try w.print("{s}: version not received\n", .{h.label});
            continue;
        }
        try w.print("{s}:", .{h.label});
        for (lines, 0..) |l, i| try w.print("{s}{s}: {s}", .{ if (i == 0) " " else ", ", l.label, l.value });
        try w.writeAll("\n");
    }
}

/// The debug report: the version report, the toolkit, the window's frames, each
/// host's link and each pane's verdict, from one snapshot.
pub fn debug(w: *std.Io.Writer, a: std.mem.Allocator, b: Build, hosts: []const Version, snap: *const diagnostics.Snapshot, performance: []const health.Row) !void {
    try version(w, a, b, hosts);
    if (b.installed) |text| try w.print("rex on PATH: {s}\n", .{text});
    try w.print("GTK {s}, libadwaita {s}\n", .{ b.gtk, b.adw });
    if (snap.window.gl_renderer.len > 0) try w.print("GL {s}, {s}\n", .{ snap.window.gl_vendor, snap.window.gl_renderer });
    try w.print("{f}\n", .{diagnostics.clockOf(snap.wall_ms, snap.offset_s)});
    try diagnostics.uiLine(w, snap);
    for (snap.hosts) |*h| {
        try w.writeAll("\n");
        try diagnostics.hostLine(w, h);
    }
    try w.writeAll("\nPerformance");
    for (performance) |row| {
        try w.print("\n{s}: {s}", .{ row.title, if (row.value.len == 0) "-" else row.value });
        if (row.line.len > 0) try w.print("\n  {s}", .{row.line});
    }
    try w.print("\n{d} {s}\n", .{ snap.panes.len, if (snap.panes.len == 1) "pane" else "panes" });
    for (snap.panes) |*p| {
        try w.print("pane  {d}: ", .{p.serial});
        try diagnostics.verdict(w, snap, p);
        try w.writeAll("\n");
    }
}

const testing = std.testing;

test "the version report names nom and each host's server, the debug report adds the toolkit, the frames, each host's link and each pane's verdict" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const b: Build = .{ .nom = "0.1", .gtk = "4.20.0", .adw = "1.8.0", .installed = "1.0.2" };
    const hosts = [_]Version{
        .{ .label = "home", .answer = "{\"rex_version\":\"1.0.2\",\"commit\":\"0123456789abcdef\",\"api_revision\":7,\"api_min_revision\":3}" },
        .{ .label = "box", .answer = "" },
    };
    try version(&w, a, b, &hosts);
    try testing.expectStringStartsWith(w.buffered(), "nom 0.1 (linux)\nhome: Running Server: 1.0.2");
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "Commit: 0123456789ab") != null);
    try testing.expect(std.mem.endsWith(u8, w.buffered(), "box: version not received\n"));

    w = .fixed(&buf);
    const snap: diagnostics.Snapshot = .{
        .wall_ms = 0,
        .now_ms = 1000,
        .app = .{},
        .window = .{ .gl_vendor = "Mesa", .gl_renderer = "llvmpipe" },
        .hosts = &.{.{ .label = "home", .conn = .up }},
        .panes = &.{.{ .serial = 3, .host = 0, .stream_open = true, .open_ns = 5 * std.time.ns_per_s }},
    };
    try debug(&w, a, b, hosts[0..1], &snap, &.{
        .{ .title = "Rex Server", .value = "Answers in 0.4 ms", .line = "Slow once, 14:03 for 8.2 s" },
        .{ .title = "nom" },
    });
    const out = w.buffered();
    for ([_][]const u8{ "rex on PATH: 1.0.2", "GTK 4.20.0, libadwaita 1.8.0", "GL Mesa, llvmpipe", "ui    frames", "host  home up", "\nPerformance\nRex Server: Answers in 0.4 ms\n  Slow once, 14:03 for 8.2 s\nnom: -\n1 pane\n", "pane  3: " }) |want|
        try testing.expect(std.mem.indexOf(u8, out, want) != null);
}
