//! Diagnostics: one snapshot of nom's figures as plain values, the stats overlay's verdict and lines, and Check Pane's reading.
const std = @import("std");
const watch = @import("../watch.zig");
const rex = @import("../rex/host.zig");
const Step = @import("../term/pane.zig").Step;
const Method = @import("store.zig").Method;

pub const ms = std.time.ns_per_ms;
pub const s = std.time.ns_per_s;

/// Every figure the stats overlay and Rex Diagnostics show, read at one
/// moment. Ages are in ns before now; null is never.
pub const Snapshot = struct {
    /// The wall clock in ms and its UTC offset, for the clock.
    wall_ms: i64,
    offset_s: i32 = 0,
    /// The watch clock's now, which every mark's since_ms counts on.
    now_ms: u32,
    app: App,
    window: Window = .{},
    hosts: []const Host = &.{},
    panes: []const Pane = &.{},
};

/// The main thread: the stalls the watchdog saw.
pub const App = struct {
    stalls: u32 = 0,
    longest_ms: u32 = 0,
    longest_in: watch.Phase = .none,
    longest_at_ms: u32 = 0,
};

/// The desk's window: nom's own frames and the frame clock's figures.
pub const Window = struct {
    frames_per_s: f32 = 0,
    last_frame_ns: ?u64 = null,
    gdk_fps: f32 = 0,
    refresh_ns: u64 = 0,
    /// Presentation time less frame time; 0 when the backend gives none.
    delay_ns: u64 = 0,
    gl_vendor: []const u8 = "",
    gl_renderer: []const u8 = "",
};

pub const Conn = enum { connecting, up, down, paused };

pub const Host = struct {
    label: []const u8,
    conn: Conn,
    down: ?rex.DownReason = null,
    up_ns: ?u64 = null,
    event_ns: ?u64 = null,
    probe_ns: ?u64 = null,
    /// The probe outstanding this long.
    probe_wait_ns: ?u64 = null,
    answer_ns: u64 = 0,
    answer_max_ns: u64 = 0,
    lag_ns: u64 = 0,
    pending: u32 = 0,
    /// The oldest counted call's spell.
    pending_mark: watch.Word = .{},
};

/// The age of each path step, by Step; null for a step not reached.
pub const Steps = [std.enums.values(Step).len]?u64;

pub const Pane = struct {
    serial: u16,
    /// Its host in Snapshot.hosts.
    host: ?usize = null,
    open_ns: u64 = 0,
    rx_bytes: u64 = 0,
    last_byte_ns: ?u64 = null,
    /// The oldest byte received and not yet drawn.
    undrawn_ns: ?u64 = null,
    connects: u64 = 0,
    resumes: u64 = 0,
    fresh: u64 = 0,
    close_code: u16 = 0,
    reject: ?u16 = null,
    err: ?[]const u8 = null,
    stream_open: bool = false,
    tries: u32 = 0,
    worker: watch.Word = .{},
    hold: watch.Word = .{},
    steps: Steps = @splat(null),
    /// The largest drain since the last snapshot.
    drain_max_ns: u64 = 0,
    build_ns: u64 = 0,
    draw_ns: u64 = 0,
    cells: usize = 0,
    bytes_to_drawn_ns: u64 = 0,
    publish_to_drawn_ns: u64 = 0,
    draws_per_s: f32 = 0,

    pub fn step(self: *const Pane, s_: Step) ?u64 {
        return self.steps[@backingInt(s_)];
    }
};

fn age(now_ms: u32, w: watch.Word) u32 {
    return now_ms -% w.since_ms;
}

pub fn silentNs(h: *const Host, now_ms: u32) u64 {
    const pending_ns: u64 = if (h.pending_mark.outer == .pending) @as(u64, age(now_ms, h.pending_mark)) * ms else 0;
    return @max(pending_ns, h.probe_wait_ns orelse 0);
}

/// The stats overlay's first line: which side is stuck, the first rule
/// that holds. A stuck main thread draws nothing, so it is never one.
pub fn verdict(w: *std.Io.Writer, snap: *const Snapshot, p: *const Pane) !void {
    const host: ?*const Host = if (p.host) |i| &snap.hosts[i] else null;
    const worker_ms = age(snap.now_ms, p.worker);
    const outer = p.worker.outer;
    if (outer != .ticket) if (watch.threshold(outer)) |limit| if (worker_ms >= limit)
        return w.print("nom's pane worker: {t} for {f}", .{ p.worker.label, ageOf(@as(u64, worker_ms) * ms) });
    if (outer == .ticket and worker_ms >= watch.threshold(.ticket).?) {
        const asked = p.step(.connect_asked) orelse return w.print("waiting for data.connect: wanted {f} ago, not asked", .{ageOf(p.step(.ticket_wanted) orelse @as(u64, worker_ms) * ms)});
        const answered = for ([_]Step{ .connect_answered, .connect_failed }) |reply| {
            if (p.step(reply)) |at| if (at < asked) break true;
        } else false;
        return w.print("waiting for data.connect: asked {f} ago, {s}", .{ ageOf(asked), if (answered) "answered" else "not answered" });
    }
    const held_ms = age(snap.now_ms, p.hold);
    if (p.hold.outer == .held and held_ms >= watch.threshold(.held).?)
        return w.print("frames held: synchronized output on for {f}", .{ageOf(@as(u64, held_ms) * ms)});
    if (host) |h| {
        switch (h.conn) {
            .up => {},
            .connecting => return w.writeAll("host down: connecting"),
            .paused => return w.writeAll("host disconnected"),
            .down => return w.print("host down: {s}", .{if (h.down) |r| r.phrase() else "unknown"}),
        }
        const silent = silentNs(h, snap.now_ms);
        if (silent >= watch.threshold(.pending).? * ms) return w.print("rex not answering for {f}", .{ageOf(silent)});
    }
    if (outer == .ended) {
        if (p.close_code == 0) return w.writeAll("stream ended");
        return w.print("stream ended: close {d}", .{p.close_code});
    }
    if (!p.stream_open) {
        try w.writeAll(if (p.connects + p.resumes == 0) "stream connecting: " else "stream reconnecting: ");
        if (p.close_code != 0) {
            try w.print("close {d}", .{p.close_code});
        } else if (p.reject) |r| {
            try w.print("reject {d}", .{r});
        } else if (p.err) |e| try w.writeAll(e) else try w.writeAll("not open");
        return w.print(", {d} {s}", .{ p.tries, if (p.tries == 1) "try" else "tries" });
    }
    if (p.undrawn_ns) |undrawn| if (undrawn >= 250 * ms and outer == .socket)
        return w.print("received, not drawn for {f}", .{durOf(undrawn)});
    const quiet = p.last_byte_ns orelse p.open_ns;
    if (quiet >= s) return w.print("quiet: rex answers; the program wrote nothing for {f}", .{ageOf(quiet)});
    return w.writeAll("live");
}

/// The ui line: the window's frames and the main thread's stalls.
pub fn uiLine(w: *std.Io.Writer, snap: *const Snapshot) !void {
    const win = snap.window;
    try w.print("ui    frames {d:.0}/s, last {f} (gdk {d:.1}, refresh {f}, delay {f})  stalls {d}", .{ win.frames_per_s, optAge(win.last_frame_ns), win.gdk_fps, durOf(win.refresh_ns), durOf(win.delay_ns), snap.app.stalls });
    if (snap.app.stalls > 0) try w.print(", max {f} in {t}, {f} ago", .{ durOf(@as(u64, snap.app.longest_ms) * ms), snap.app.longest_in, ageOf(@as(u64, snap.now_ms -% snap.app.longest_at_ms) * ms) });
}

/// A host's line: its state and what its link and rex's answers have measured.
pub fn hostLine(w: *std.Io.Writer, h: *const Host) !void {
    try w.print("host  {s} ", .{h.label});
    switch (h.conn) {
        .up => try w.print("up {f}", .{optAge(h.up_ns)}),
        .connecting => try w.writeAll("connecting"),
        .paused => try w.writeAll("disconnected"),
        .down => try w.print("down ({s})", .{if (h.down) |r| r.phrase() else "unknown"}),
    }
    try w.print("  event {f}  probe ", .{optAge(h.event_ns)});
    if (h.probe_wait_ns) |wait| {
        try w.print("waiting {f}", .{ageOf(wait)});
    } else if (h.probe_ns) |rtt| try w.print("{f}", .{durOf(rtt)}) else try w.writeAll("-");
    try w.print("  answer {f} (max {f})  lag {f}  pending {d}", .{ durOf(h.answer_ns), durOf(h.answer_max_ns), durOf(h.lag_ns), h.pending });
}

/// The stats overlay's text for one pane: the clock and verdict, then the
/// ui, host, pane, work and draw lines, and a Check Pane reading for 30 s.
pub fn lines(w: *std.Io.Writer, snap: *const Snapshot, p: *const Pane, check: ?Shown) !void {
    try w.print("{f}  ", .{clockOf(snap.wall_ms, snap.offset_s)});
    try verdict(w, snap, p);
    try w.writeAll("\n");
    try uiLine(w, snap);
    if (p.host) |i| {
        try w.writeAll("\n");
        try hostLine(w, &snap.hosts[i]);
    }
    try w.print("\npane  {d} open {f}  rx {f}  last byte {f}  undrawn ", .{ p.serial, ageOf(p.open_ns), bytesOf(p.rx_bytes), optAge(p.last_byte_ns) });
    if (p.undrawn_ns) |undrawn| try w.print("{f}", .{durOf(undrawn)}) else try w.writeAll("none");
    try w.print("  resumes {d}  fresh {d}", .{ p.resumes, p.fresh });
    if (p.close_code != 0) try w.print(" ({d})", .{p.close_code});
    const shown_phase = if (watch.threshold(p.worker.outer) == null) p.worker.outer else p.worker.label;
    try w.print("\nwork  {t} {f}  drain max {f}  build {f}  sync ", .{ shown_phase, ageOf(@as(u64, age(snap.now_ms, p.worker)) * ms), durOf(p.drain_max_ns), durOf(p.build_ns) });
    if (p.hold.outer == .held) try w.print("held {f}", .{ageOf(@as(u64, age(snap.now_ms, p.hold)) * ms)}) else try w.writeAll("off");
    try w.print("\ndraw  {f}  cells {f}  bytes->drawn {f}  publish->drawn {f}  {d:.0}/s", .{ durOf(p.draw_ns), countOf(p.cells), durOf(p.bytes_to_drawn_ns), durOf(p.publish_to_drawn_ns), p.draws_per_s });
    if (check) |c| {
        try w.writeAll("\n");
        try checkLine(w, c.reading, c.age_ns);
    }
}

/// A Check Pane reading as the overlay shows it, with its age.
pub const Shown = struct { reading: Reading, age_ns: u64 };

/// rex's side of Check Pane, as plain values; null where it didn't answer.
pub const RexSide = struct {
    version_ns: ?u64 = null,
    sync: ?bool = null,
    alternate: ?bool = null,
    process: Method = .{},
    exit_code: ?i64 = null,
    hash: ?u64 = null,
    too_large: bool = false,
};

/// The worker's side: its replica's synchronized output and screen hash.
pub const NomSide = struct { sync: bool, alternate: bool, hash: u64 };

/// The worker's answer: null for no screen yet.
pub const NomAnswer = struct { side: ?NomSide };

pub const Reading = struct {
    sync: Sync,
    screen: Screen,
    /// The worker's phase when the screens differ: which side lags.
    worker: watch.Phase = .none,
    process: Method = .{},
    exit_code: ?i64 = null,
    version_ns: ?u64 = null,

    pub const Sync = enum { off, program_holds, nom_missed_reset, rex_only, unknown };
    pub const Screen = enum { in_sync, rex_ahead, moving, too_large, unanswered, no_screen, worker_busy };
};

/// What Check Pane reads from rex's side and the worker's: `nom` is null
/// when the worker didn't answer in time.
pub fn read(r: RexSide, nom: ?NomAnswer, last_byte_ns: ?u64, worker: watch.Word) Reading {
    const side = if (nom) |n| n.side else null;
    const sync: Reading.Sync = if (r.sync == null or side == null) .unknown else switch (@as(u2, @intFromBool(r.sync.?)) << 1 | @intFromBool(side.?.sync)) {
        0b00 => .off,
        0b11 => .program_holds,
        0b01 => .nom_missed_reset,
        else => .rex_only,
    };
    const screen: Reading.Screen = if (nom == null) .worker_busy else if (side == null) .no_screen else if (r.too_large) .too_large else if (r.hash == null) .unanswered else if ((last_byte_ns orelse s) < s) .moving else if (r.hash.? == side.?.hash) .in_sync else .rex_ahead;
    const lagging: watch.Phase = if (watch.threshold(worker.outer) == null) worker.outer else worker.label;
    return .{ .sync = sync, .screen = screen, .worker = if (screen == .rex_ahead) lagging else .none, .process = r.process, .exit_code = r.exit_code, .version_ns = r.version_ns };
}

pub fn checkLine(w: *std.Io.Writer, r: Reading, age_ns: u64) !void {
    try w.print("check {f} ago  rex {f}  2026 {s}  screen ", .{ ageOf(age_ns), if (r.version_ns) |v| durOf(v) else durOf(0), switch (r.sync) {
        .off => "off",
        .program_holds => "on: the program holds it",
        .nom_missed_reset => "nom on, rex off: nom missed the reset",
        .rex_only => "rex on, nom off",
        .unknown => "not compared",
    } });
    switch (r.screen) {
        .in_sync => try w.writeAll("in sync, the program is quiet"),
        .rex_ahead => try w.print("rex ahead: {s} ({t})", .{ if (r.worker == .socket) "rex's stream" else "nom's worker", r.worker }),
        .moving => try w.writeAll("moving, not compared"),
        .too_large => try w.writeAll("too large, not compared"),
        .unanswered => try w.writeAll("rex didn't answer"),
        .no_screen => try w.writeAll("nom has no screen yet"),
        .worker_busy => try w.writeAll("worker busy: no answer"),
    }
    if (r.exit_code) |code| {
        try w.print("  exited {d}", .{code});
    } else if (r.process.len > 0) try w.print("  {s}", .{r.process.text()});
}

/// A duration: tenths of a ms under 10 ms, ms under a second, then as an age.
const Dur = struct {
    ns: u64,
    pub fn format(self: Dur, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.ns < 10 * ms) return w.print("{d}.{d} ms", .{ self.ns / ms, self.ns % ms / (ms / 10) });
        if (self.ns < s) return w.print("{d} ms", .{self.ns / ms});
        return (Age{ .ns = self.ns }).format(w);
    }
};

/// An age: tenths of a second under a minute, then minutes, hours, days.
const Age = struct {
    ns: u64,
    pub fn format(self: Age, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const secs = self.ns / s;
        if (secs < 60) return w.print("{d}.{d} s", .{ secs, self.ns % s / (s / 10) });
        if (secs < 3600) return w.print("{d} m", .{secs / 60});
        if (secs < 86400) return w.print("{d} h", .{secs / 3600});
        return w.print("{d} d", .{secs / 86400});
    }
};

const OptAge = struct {
    ns: ?u64,
    pub fn format(self: OptAge, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return if (self.ns) |n| (Age{ .ns = n }).format(w) else w.writeAll("-");
    }
};

pub const Bytes = struct {
    n: u64,
    pub fn format(self: Bytes, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const units = [_][]const u8{ "kB", "MB", "GB" };
        if (self.n < 1000) return w.print("{d} B", .{self.n});
        var scale: u64 = 1000;
        for (units) |unit| {
            if (self.n < scale * 1000 or std.mem.eql(u8, unit, "GB")) return w.print("{d}.{d} {s}", .{ self.n / scale, self.n % scale / (scale / 10), unit });
            scale *= 1000;
        }
        unreachable;
    }
};

const Count = struct {
    n: u64,
    pub fn format(self: Count, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.n < 1000) return w.print("{d}", .{self.n});
        try (Count{ .n = self.n / 1000 }).format(w);
        return w.print(",{d:0>3}", .{self.n % 1000});
    }
};

/// The local time of day, to a tenth of a second.
const Clock = struct {
    local_ms: i64,
    pub fn format(self: Clock, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const day_ms: u64 = @intCast(@mod(self.local_ms, std.time.ms_per_day));
        return w.print("{d:0>2}:{d:0>2}:{d:0>2}.{d}", .{ day_ms / 3_600_000, day_ms / 60_000 % 60, day_ms / 1000 % 60, day_ms % 1000 / 100 });
    }
};

pub fn durOf(ns: u64) Dur {
    return .{ .ns = ns };
}

pub fn ageOf(ns: u64) Age {
    return .{ .ns = ns };
}

fn optAge(ns: ?u64) OptAge {
    return .{ .ns = ns };
}

fn bytesOf(n: u64) Bytes {
    return .{ .n = n };
}

fn countOf(n: u64) Count {
    return .{ .n = n };
}

pub fn clockOf(wall_ms: i64, offset_s: i32) Clock {
    return .{ .local_ms = wall_ms + @as(i64, offset_s) * 1000 };
}

const testing = std.testing;
const fixture_diagnostics = @import("fixture_diagnostics.zig");

test "the verdict is the first rule that holds, and each rule's negative falls through to the next" {
    var f: fixture_diagnostics.Fixture = .{};
    // 8: the last byte over a second ago; at 999 ms it is still live.
    f.pane.last_byte_ns = 999 * ms;
    try testing.expectEqualStrings("live", try f.verdictOf());
    f.pane.last_byte_ns = 8100 * ms;
    try testing.expectEqualStrings("quiet: rex answers; the program wrote nothing for 8.1 s", try f.verdictOf());
    f.pane.undrawn_ns = 300 * ms;
    try testing.expectEqualStrings("received, not drawn for 300 ms", try f.verdictOf());
    f.pane.worker = .{ .outer = .work, .label = .drain, .since_ms = 908_000 };
    try testing.expectEqualStrings("quiet: rex answers; the program wrote nothing for 8.1 s", try f.verdictOf());
    f.pane.worker = .{ .outer = .socket, .label = .socket, .since_ms = 900_000 };
    f.pane.undrawn_ns = null;
    // 6: the stream not open, with what closed it.
    f.pane.stream_open = false;
    f.pane.tries = 3;
    try testing.expectEqualStrings("stream reconnecting: close 1006, 3 tries", try f.verdictOf());
    f.pane.close_code = 0;
    f.pane.err = "ConnectionRefused";
    f.pane.tries = 1;
    try testing.expectEqualStrings("stream reconnecting: ConnectionRefused, 1 try", try f.verdictOf());
    // A first connect isn't a reconnect, and an ended stream neither.
    f.pane.resumes = 0;
    f.pane.err = null;
    try testing.expectEqualStrings("stream connecting: not open, 1 try", try f.verdictOf());
    f.pane.worker = .{ .outer = .ended, .label = .ended, .since_ms = 900_000 };
    try testing.expectEqualStrings("stream ended", try f.verdictOf());
    f.pane.close_code = 1000;
    try testing.expectEqualStrings("stream ended: close 1000", try f.verdictOf());
    f.pane.worker = .{ .outer = .socket, .label = .socket, .since_ms = 900_000 };
    // 5: a quiet stream with the probe outstanding is rex not answering,
    // not quiet; at 1.9 s it is not yet.
    f.pane.stream_open = true;
    f.hosts[0].probe_wait_ns = 1900 * ms;
    try testing.expectEqualStrings("quiet: rex answers; the program wrote nothing for 8.1 s", try f.verdictOf());
    f.hosts[0].probe_wait_ns = 2500 * ms;
    try testing.expectEqualStrings("rex not answering for 2.5 s", try f.verdictOf());
    f.hosts[0].probe_wait_ns = null;
    f.hosts[0].pending_mark = .{ .outer = .pending, .label = .pending, .since_ms = 905_000 };
    try testing.expectEqualStrings("rex not answering for 3.1 s", try f.verdictOf());
    // 4: the host down outranks a call it can't answer.
    f.hosts[0].conn = .down;
    f.hosts[0].down = .refused;
    try testing.expectEqualStrings("host down: refused", try f.verdictOf());
    f.hosts[0].conn = .connecting;
    try testing.expectEqualStrings("host down: connecting", try f.verdictOf());
    // 3: frames held past a second, not at 999 ms.
    f.pane.hold = .{ .outer = .held, .label = .held, .since_ms = 907_101 };
    try testing.expectEqualStrings("host down: connecting", try f.verdictOf());
    f.pane.hold.since_ms = 906_000;
    try testing.expectEqualStrings("frames held: synchronized output on for 2.1 s", try f.verdictOf());
    // 2: waiting for a ticket past 5 s: not asked, asked, answered.
    f.pane.worker = .{ .outer = .ticket, .label = .ticket, .since_ms = 903_101 };
    try testing.expectEqualStrings("frames held: synchronized output on for 2.1 s", try f.verdictOf());
    f.pane.worker.since_ms = 902_100;
    f.pane.steps[@backingInt(Step.ticket_wanted)] = 6 * s;
    try testing.expectEqualStrings("waiting for data.connect: wanted 6.0 s ago, not asked", try f.verdictOf());
    f.pane.steps[@backingInt(Step.connect_asked)] = 5900 * ms;
    f.pane.steps[@backingInt(Step.connect_failed)] = 6 * s;
    try testing.expectEqualStrings("waiting for data.connect: asked 5.9 s ago, not answered", try f.verdictOf());
    f.pane.steps[@backingInt(Step.connect_failed)] = 5 * s;
    try testing.expectEqualStrings("waiting for data.connect: asked 5.9 s ago, answered", try f.verdictOf());
    // 1: a work spell past its threshold names what the worker is in.
    f.pane.worker = .{ .outer = .work, .label = .snapshot, .since_ms = 907_851 };
    try testing.expectEqualStrings("frames held: synchronized output on for 2.1 s", try f.verdictOf());
    f.pane.worker.since_ms = 907_850;
    try testing.expectEqualStrings("nom's pane worker: snapshot for 0.2 s", try f.verdictOf());
    f.pane.worker = .{ .outer = .dial, .label = .dial, .since_ms = 900_000 };
    try testing.expectEqualStrings("nom's pane worker: dial for 8.1 s", try f.verdictOf());
}

test "the stats overlay's lines for one pane" {
    var f: fixture_diagnostics.Fixture = .{};
    f.pane.last_byte_ns = 8100 * ms;
    f.snap.hosts = &f.hosts;
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try lines(&w, &f.snap, &f.pane, null);
    try testing.expectEqualStrings(
        \\14:03:05.1  quiet: rex answers; the program wrote nothing for 8.1 s
        \\ui    frames 2/s, last 0.3 s (gdk 59.9, refresh 16 ms, delay 0.0 ms)  stalls 2, max 340 ms in draw, 2 m ago
        \\host  rig up 2 h  event 0.4 s  probe 3.0 ms  answer 4.0 ms (max 120 ms)  lag 1.0 ms  pending 0
        \\pane  7 open 41 m  rx 12.3 MB  last byte 8.1 s  undrawn none  resumes 1  fresh 2 (1006)
        \\work  socket 8.1 s  drain max 2.0 ms  build 0.4 ms  sync off
        \\draw  1.1 ms  cells 9,600  bytes->drawn 6.0 ms  publish->drawn 3.0 ms  0/s
    , w.buffered());
    // The oldest undrawn byte, a held frame, a probe outstanding and a reading.
    f.pane.undrawn_ns = 450 * ms;
    f.pane.hold = .{ .outer = .held, .label = .held, .since_ms = 906_900 };
    f.hosts[0].probe_wait_ns = 1200 * ms;
    w = .fixed(&buf);
    try lines(&w, &f.snap, &f.pane, .{ .reading = .{ .sync = .program_holds, .screen = .in_sync, .process = .of("zsh"), .version_ns = 3 * ms }, .age_ns = 2 * s });
    var it = std.mem.splitScalar(u8, w.buffered(), '\n');
    try testing.expectEqualStrings("14:03:05.1  frames held: synchronized output on for 1.2 s", it.next().?);
    _ = it.next();
    try testing.expect(std.mem.indexOf(u8, it.next().?, "probe waiting 1.2 s  answer") != null);
    try testing.expect(std.mem.endsWith(u8, it.next().?, "undrawn 450 ms  resumes 1  fresh 2 (1006)"));
    try testing.expect(std.mem.endsWith(u8, it.next().?, "sync held 1.2 s"));
    _ = it.next();
    try testing.expectEqualStrings("check 2.0 s ago  rex 3.0 ms  2026 on: the program holds it  screen in sync, the program is quiet  zsh", it.next().?);
}

test "Check Pane reads each mix of modes and hashes" {
    const socket: watch.Word = .{ .outer = .socket, .label = .socket };
    const draining: watch.Word = .{ .outer = .work, .label = .drain };
    const nom_off: NomAnswer = .{ .side = .{ .sync = false, .alternate = false, .hash = 1 } };
    const nom_on: NomAnswer = .{ .side = .{ .sync = true, .alternate = false, .hash = 1 } };
    const quiet = 5 * s;
    const cases = [_]struct { rex: RexSide, nom: ?NomAnswer, last_byte: ?u64 = quiet, worker: watch.Word = socket, sync: Reading.Sync, screen: Reading.Screen, lag: watch.Phase = .none }{
        .{ .rex = .{ .sync = false, .hash = 1 }, .nom = nom_off, .sync = .off, .screen = .in_sync },
        .{ .rex = .{ .sync = true, .hash = 1 }, .nom = nom_on, .sync = .program_holds, .screen = .in_sync },
        .{ .rex = .{ .sync = false, .hash = 1 }, .nom = nom_on, .sync = .nom_missed_reset, .screen = .in_sync },
        .{ .rex = .{ .sync = true, .hash = 1 }, .nom = nom_off, .sync = .rex_only, .screen = .in_sync },
        // Hashes differ on a quiet stream: the worker's phase says which side.
        .{ .rex = .{ .sync = false, .hash = 2 }, .nom = nom_off, .sync = .off, .screen = .rex_ahead, .lag = .socket },
        .{ .rex = .{ .sync = false, .hash = 2 }, .nom = nom_off, .worker = draining, .sync = .off, .screen = .rex_ahead, .lag = .drain },
        // Bytes still arriving: not compared, whatever the hashes.
        .{ .rex = .{ .sync = false, .hash = 2 }, .nom = nom_off, .last_byte = 999 * ms, .sync = .off, .screen = .moving },
        .{ .rex = .{ .sync = false, .too_large = true }, .nom = nom_off, .sync = .off, .screen = .too_large },
        .{ .rex = .{}, .nom = nom_off, .sync = .unknown, .screen = .unanswered },
        .{ .rex = .{ .sync = false, .hash = 1 }, .nom = .{ .side = null }, .sync = .unknown, .screen = .no_screen },
        .{ .rex = .{ .sync = false, .hash = 1 }, .nom = null, .sync = .unknown, .screen = .worker_busy },
    };
    for (cases) |case| {
        const r = read(case.rex, case.nom, case.last_byte, case.worker);
        try testing.expectEqual(case.sync, r.sync);
        try testing.expectEqual(case.screen, r.screen);
        try testing.expectEqual(case.lag, r.worker);
    }
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try checkLine(&w, read(.{ .sync = false, .hash = 2, .exit_code = 1, .version_ns = 12 * ms }, nom_off, quiet, draining), 30 * s);
    try testing.expectEqualStrings("check 30.0 s ago  rex 12 ms  2026 off  screen rex ahead: nom's worker (drain)  exited 1", w.buffered());
}
