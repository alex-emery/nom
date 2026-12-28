//! Marks and the watchdog: each thread's word of what it is in and since when, and a thread that logs any spell past its threshold with the stalled thread's state from /proc, keeps each mark's slow moments that ended and how busy the computer was around them, and notes nom's CPU time once a minute.
//! Building block: Watch.
const std = @import("std");
const os = @import("os.zig");
const log = @import("log.zig");
const Guarded = @import("guarded.zig").Guarded;

/// What a thread is in. A rest is never logged; a spell is timed from its
/// begin; a label names what the thread is in within a spell.
pub const Phase = enum(u8) {
    none,
    idle,
    socket,
    retry,
    ended,
    off,
    dispatch,
    work,
    dial,
    handshake,
    ticket,
    held,
    pending,
    frame,
    pump,
    refresh,
    draw,
    input,
    action,
    config,
    drain,
    snapshot,
    feed,
    build,
    lock,
    command,
    save,
};

/// The table: how long a spell begun as `outer` runs before it is logged,
/// or null for a rest.
pub fn threshold(outer: Phase) ?u32 {
    return switch (outer) {
        .dispatch => 100,
        .work => 250,
        .dial, .handshake, .held => 1000,
        .pending => 2000,
        .ticket => 5000,
        else => null,
    };
}

/// A mark's word: the spell's phase, what the thread is in now, a pane
/// serial (0 for none), and the spell's start in ms (wrapping).
pub const Word = packed struct(u64) {
    outer: Phase = .none,
    label: Phase = .none,
    pane: u16 = 0,
    since_ms: u32 = 0,
};

pub const Label = struct { phase: Phase, pane: u16 };

/// One thread's word, written only by that thread.
pub const Mark = struct {
    word: std.atomic.Value(u64) = .init(0),

    pub fn read(self: *const Mark) Word {
        return @bitCast(self.word.load(.acquire));
    }

    fn put(self: *Mark, w: Word) void {
        self.word.store(@bitCast(w), .release);
    }

    pub fn begin(self: *Mark, outer: Phase, pane: u16, now_ms: u32) void {
        self.put(.{ .outer = outer, .label = outer, .pane = pane, .since_ms = now_ms });
    }

    pub fn rest(self: *Mark, phase: Phase, now_ms: u32) void {
        self.put(.{ .outer = phase, .label = phase, .since_ms = now_ms });
    }

    /// Renames what the thread is in, keeping the spell's start; returns
    /// the old label for `back`.
    pub fn label(self: *Mark, phase: Phase, pane: u16) Label {
        var w = self.read();
        const old: Label = .{ .phase = w.label, .pane = w.pane };
        w.label = phase;
        w.pane = pane;
        self.put(w);
        return old;
    }

    pub fn back(self: *Mark, old: Label) void {
        _ = self.label(old.phase, old.pane);
    }
};

/// ms on the monotonic clock, cut to 32 bits; compared by wrapping.
pub fn nowMs() u32 {
    return @truncate(os.monotonicNs() / std.time.ns_per_ms);
}

pub const Busy = struct {
    late: ?u8 = null,
    io: ?u8 = null,

    fn max(self: Busy, other: Busy) Busy {
        return .{ .late = larger(self.late, other.late), .io = larger(self.io, other.io) };
    }

    fn larger(a: ?u8, b: ?u8) ?u8 {
        return @max(a orelse return b, b orelse return a);
    }

    pub fn format(self: Busy, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.late) |late| try w.print(" late={d}", .{late});
        if (self.io) |io| try w.print(" io={d}", .{io});
    }
};

pub const Report = struct {
    kind: enum { stall, end },
    /// The spell's first report.
    first: bool = false,
    outer: Phase,
    label: Phase,
    pane: u16,
    ms: u32,
    busy: Busy = .{},
};

pub const Load = struct {
    waited_ns: u64 = 0,
    late_ns: u64 = 0,

    pub fn latePct(self: Load, from: Load) u8 {
        const waited = self.waited_ns -| from.waited_ns;
        return if (waited == 0) 0 else @intCast((self.late_ns -| from.late_ns) * 100 / waited);
    }
};

pub const Usage = struct {
    at_ns: u64,
    cpu_ns: u64,
    load: Load = .{},

    pub fn cpuPct(self: Usage, from: Usage) ?f64 {
        if (self.at_ns <= from.at_ns) return null;
        return @as(f64, @floatFromInt(self.cpu_ns -| from.cpu_ns)) * 100 / @as(f64, @floatFromInt(self.at_ns - from.at_ns));
    }
};

pub const Slow = struct {
    count: u32 = 0,
    since_ms: u32 = 0,
    ms: u32 = 0,
    wall_ms: i64 = 0,
    busy: Busy = .{},

    fn end(self: *Slow, next: Slow) void {
        const into = next.since_ms -% self.since_ms;
        if (self.count > 0 and into < self.ms) {
            self.ms = into +% next.ms;
            self.busy = self.busy.max(next.busy);
            return;
        }
        const count = self.count + 1;
        self.* = next;
        self.count = count;
    }
};

/// The watchdog's memory of one mark's spell.
pub const Tracked = struct {
    outer: Phase = .none,
    since_ms: u32 = 0,
    label: Phase = .none,
    pane: u16 = 0,
    next_ms: ?u32 = null,
    reported: bool = false,
    /// The last check's time: a spell replaced by one that began earlier
    /// (a host's next oldest call) ended after it.
    seen_ms: u32 = 0,
};

/// A spell past its threshold is reported, again at 1 s, 10 s and 60 s and
/// every 60 s after; its end, once reported, with its total and last label.
pub fn check(word: u64, now_ms: u32, tracked: *Tracked) ?Report {
    const w: Word = @bitCast(word);
    defer tracked.seen_ms = now_ms;
    if (w.outer != tracked.outer or w.since_ms != tracked.since_ms) {
        const span = now_ms -% tracked.since_ms;
        const to_new = w.since_ms -% tracked.since_ms;
        const to_seen = tracked.seen_ms -% tracked.since_ms;
        const total = @max(if (to_new <= span) to_new else 0, if (to_seen <= span) to_seen else 0);
        const end: ?Report = if (tracked.reported) .{ .kind = .end, .outer = tracked.outer, .label = tracked.label, .pane = tracked.pane, .ms = total } else null;
        tracked.* = .{ .outer = w.outer, .since_ms = w.since_ms, .label = w.label, .pane = w.pane, .next_ms = threshold(w.outer) };
        if (end) |e| return e;
    }
    tracked.label = w.label;
    tracked.pane = w.pane;
    const next = tracked.next_ms orelse return null;
    const age = now_ms -% w.since_ms;
    // A scan reads the clock once and its marks after, so a thread can
    // begin a spell after now_ms: a wrapped age past half the range is one.
    if (age > std.math.maxInt(u32) / 2 or age < next) return null;
    var after = next;
    while (after <= age) after = if (after < 1000) 1000 else if (after < 10_000) 10_000 else if (after < 60_000) 60_000 else after + 60_000;
    tracked.next_ms = after;
    defer tracked.reported = true;
    return .{ .kind = .stall, .first = !tracked.reported, .outer = w.outer, .label = w.label, .pane = w.pane, .ms = age };
}

/// A thread's stalls as the watchdog saw them, for the stats overlay.
pub const Stalls = struct {
    count: std.atomic.Value(u32) = .init(0),
    longest_ms: std.atomic.Value(u32) = .init(0),
    longest_label: std.atomic.Value(u8) = .init(0),
    longest_at_ms: std.atomic.Value(u32) = .init(0),
    slow: Slow = .{},

    fn note(self: *Stalls, r: Report, now_ms: u32) void {
        if (r.first) _ = self.count.fetchAdd(1, .monotonic);
        if (r.ms <= self.longest_ms.load(.monotonic)) return;
        self.longest_ms.store(r.ms, .monotonic);
        self.longest_label.store(@backingInt(r.label), .monotonic);
        self.longest_at_ms.store(now_ms, .monotonic);
    }
};

/// A registered mark: a pane, a host or the main thread. It joins the
/// registry when made and leaves before it is freed.
pub const Entry = struct {
    mark: Mark = .{},
    who: log.Who = .main,
    /// The thread whose state its stall lines carry, set by that thread; 0
    /// until then.
    tid: std.atomic.Value(std.Thread.Id) = .init(0),
    name_buf: [32]u8 = undefined,
    stalls: Stalls = .{},
    tracked: Tracked = .{},
    from: Load = .{},
    next: ?*Entry = null,

    /// Makes the calling thread the one whose state the stall lines carry.
    pub fn bindThread(self: *Entry) void {
        self.tid.store(std.Thread.getCurrentId(), .release);
    }

    pub fn nameHost(self: *Entry, name: []const u8) void {
        const len = @min(name.len, self.name_buf.len);
        @memcpy(self.name_buf[0..len], name[0..len]);
        self.who = .{ .host = self.name_buf[0..len] };
    }
};

/// A report copied out of the registry, with its host label held here.
pub const Found = struct {
    report: Report,
    who: log.Who,
    tid: std.Thread.Id = 0,
    label_buf: [32]u8 = undefined,
    entry: ?*const Entry = null,
};

pub const Registry = struct {
    head: Guarded(?*Entry) = .{ .value = null },
    load: Load = .{},
    before_wait: Load = .{},
    notes: [10]Usage = undefined,
    noted: usize = 0,
    disk: *const fn () ?u8 = &diskPressure,
    wall: *const fn () i64 = &os.realNow,

    const note_every_ns = 60 * std.time.ns_per_s;

    pub fn waited(self: *Registry, took_ns: u64, asked_ns: u64) void {
        _ = self.head.lock();
        defer self.head.unlock();
        self.before_wait = self.load;
        self.load.waited_ns += took_ns;
        self.load.late_ns += took_ns -| asked_ns;
    }

    pub fn usage(self: *Registry, at_ns: u64, cpu_ns: u64) Usage {
        _ = self.head.lock();
        defer self.head.unlock();
        return .{ .at_ns = at_ns, .cpu_ns = cpu_ns, .load = self.load };
    }

    pub fn due(self: *Registry, at_ns: u64) bool {
        const last = self.newest() orelse return true;
        return at_ns -| last.at_ns >= note_every_ns;
    }

    pub fn note(self: *Registry, now: Usage) void {
        _ = self.head.lock();
        defer self.head.unlock();
        self.notes[self.noted % self.notes.len] = now;
        self.noted += 1;
    }

    pub fn newest(self: *Registry) ?Usage {
        _ = self.head.lock();
        defer self.head.unlock();
        return if (self.noted == 0) null else self.notes[(self.noted - 1) % self.notes.len];
    }

    pub fn oldest(self: *Registry) ?Usage {
        _ = self.head.lock();
        defer self.head.unlock();
        return if (self.noted == 0) null else self.notes[(self.noted -| self.notes.len) % self.notes.len];
    }

    pub fn slowOf(self: *Registry, e: *const Entry) Slow {
        _ = self.head.lock();
        defer self.head.unlock();
        return e.stalls.slow;
    }

    pub fn join(self: *Registry, e: *Entry) void {
        const head = self.head.lock();
        defer self.head.unlock();
        e.tracked = .{};
        e.next = head.*;
        head.* = e;
    }

    pub fn rename(self: *Registry, e: *Entry, name: []const u8) void {
        _ = self.head.lock();
        defer self.head.unlock();
        e.nameHost(name);
    }

    pub fn leave(self: *Registry, e: *Entry) void {
        const head = self.head.lock();
        defer self.head.unlock();
        var at: *?*Entry = head;
        while (at.*) |held| : (at = &held.next) if (held == e) {
            at.* = held.next;
            return;
        };
    }

    /// Checks marks until `out` is full; the rest wait for the next scan.
    pub fn scan(self: *Registry, now_ms: u32, out: []Found) usize {
        const n = self.checkMarks(now_ms, out);
        for (out[0..n]) |f| if (f.report.kind == .end) {
            self.keep(out[0..n], self.disk());
            break;
        };
        return n;
    }

    fn keep(self: *Registry, found: []Found, io: ?u8) void {
        const head = self.head.lock();
        defer self.head.unlock();
        var it = head.*;
        while (it) |e| : (it = e.next) for (found) |*f| {
            if (f.entry != e or f.report.kind != .end) continue;
            f.report.busy.io = io;
            e.stalls.slow.busy = e.stalls.slow.busy.max(.{ .io = io });
        };
    }

    fn checkMarks(self: *Registry, now_ms: u32, out: []Found) usize {
        const head = self.head.lock();
        defer self.head.unlock();
        var n: usize = 0;
        var it = head.*;
        while (it) |e| : (it = e.next) {
            if (n == out.len) break;
            const before = e.tracked;
            const from = e.from;
            const reported = check(e.mark.word.load(.acquire), now_ms, &e.tracked);
            if (e.tracked.outer != before.outer or e.tracked.since_ms != before.since_ms) e.from = self.before_wait;
            var r = reported orelse continue;
            e.stalls.note(r, now_ms);
            if (r.kind == .end) {
                r.busy.late = self.load.latePct(from);
                e.stalls.slow.end(.{ .since_ms = before.since_ms, .ms = r.ms, .wall_ms = self.wall() - (now_ms -% before.since_ms), .busy = r.busy });
            }
            out[n] = .{ .report = r, .who = e.who, .tid = e.tid.load(.acquire), .entry = e };
            if (e.who == .host) {
                const len = @min(e.who.host.len, out[n].label_buf.len);
                @memcpy(out[n].label_buf[0..len], e.who.host[0..len]);
                out[n].who = .{ .host = out[n].label_buf[0..len] };
            }
            n += 1;
        }
        return n;
    }
};

pub var registry: Registry = .{};
/// The main thread's mark, which application.zig's poll hook moves.
pub var main: Entry = .{ .who = .main };

var stop_pipe: ?[2]c_int = null;
var thread: std.Thread = undefined;

/// Joins the main thread's mark and starts the watchdog; a second call
/// does nothing.
pub fn start() !void {
    if (stop_pipe != null) return;
    const pipe = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    errdefer os.closePipe(pipe);
    main.bindThread();
    registry.join(&main);
    errdefer registry.leave(&main);
    thread = try std.Thread.spawn(.{}, run, .{pipe[0]});
    stop_pipe = pipe;
}

pub fn stop() void {
    const pipe = stop_pipe orelse return;
    os.poke(pipe);
    thread.join();
    os.closePipe(pipe);
    registry.leave(&main);
    stop_pipe = null;
}

const wait_ms = 25;

fn run(stop_fd: c_int) void {
    var found: [32]Found = undefined;
    while (true) {
        var fds = [_]std.posix.pollfd{.{ .fd = stop_fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const began_ns = os.monotonicNs();
        if ((os.wait(&fds, wait_ms) catch .timed_out) == .ready) return;
        const now_ns = os.monotonicNs();
        registry.waited(now_ns - began_ns, wait_ms * std.time.ns_per_ms);
        if (registry.due(now_ns)) registry.note(registry.usage(now_ns, os.cpuNs()));
        const n = registry.scan(nowMs(), &found);
        for (found[0..n]) |*f| {
            const r = f.report;
            const event = if (r.kind == .stall) "stall" else "stall-end";
            const p = readProc(f.tid);
            if (r.pane != 0) {
                log.kept(f.who, event, "phase={t} in={t} pane={d} ms={d}{f}{f}", .{ r.outer, r.label, r.pane, r.ms, r.busy, p });
            } else log.kept(f.who, event, "phase={t} in={t} ms={d}{f}{f}", .{ r.outer, r.label, r.ms, r.busy, p });
        }
    }
}

/// A thread's state as the kernel has it: its state letter, its wait
/// channel and its count of major faults. They tell a wait on a write, a
/// page read back from the disk and a lock apart.
pub const Proc = struct {
    state: u8 = 0,
    majflt: u64 = 0,
    wchan_buf: [64]u8 = undefined,
    wchan_len: usize = 0,

    pub fn format(self: Proc, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.state == 0) return;
        try w.print(" state={c} wchan={f} majflt={d}", .{ self.state, log.q(self.wchan_buf[0..self.wchan_len]), self.majflt });
    }
};

/// The state letter and major faults of a /proc stat line: the fields after
/// the last ')', since the thread's name before it may hold a space or a ')'.
pub fn parseStat(text: []const u8) ?Proc {
    const name_end = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    var fields = std.mem.tokenizeScalar(u8, text[name_end + 1 ..], ' ');
    const state = fields.next() orelse return null;
    // ppid, pgrp, session, tty_nr, tpgid, flags, minflt and cminflt.
    for (0..8) |_| _ = fields.next() orelse return null;
    const majflt = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
    return .{ .state = state[0], .majflt = majflt };
}

/// The thread's state, read on the watchdog's thread from procfs, which
/// never touches the disk; none for no thread, or a read that failed.
fn readProc(tid: std.Thread.Id) Proc {
    if (tid == 0) return .{};
    var stat_buf: [512]u8 = undefined;
    var p = parseStat(readTask(tid, "stat", &stat_buf) orelse return .{}) orelse return .{};
    if (readTask(tid, "wchan", &p.wchan_buf)) |wchan| p.wchan_len = wchan.len;
    return p;
}

fn readTask(tid: std.Thread.Id, name: []const u8, buf: []u8) ?[]const u8 {
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/proc/self/task/{d}/{s}", .{ tid, name }) catch return null;
    return readFile(path, buf);
}

pub fn diskPressure() ?u8 {
    return pressureAt("/proc/pressure/io");
}

fn pressureAt(path: []const u8) ?u8 {
    var buf: [128]u8 = undefined;
    return parsePressure(readFile(path, &buf) orelse return null);
}

fn parsePressure(text: []const u8) ?u8 {
    const figures = std.mem.cutPrefix(u8, text, "some avg10=") orelse return null;
    const share = std.fmt.parseFloat(f32, std.mem.sliceTo(figures, ' ')) catch return null;
    return std.math.lossyCast(u8, @round(share));
}

fn readFile(path: []const u8, buf: []u8) ?[]const u8 {
    const fd = os.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer os.close(fd);
    return buf[0 .. os.read(fd, buf) catch return null];
}

const testing = std.testing;
const test_log = @import("test_log.zig");

test "each spell reports just past its threshold, and a rest never" {
    for (0..@typeInfo(Phase).@"enum".field_names.len) |i| {
        const phase: Phase = @fromBackingInt(@intCast(i));
        var t: Tracked = .{};
        const w = test_log.wordOf(phase, phase, 1000);
        if (threshold(phase)) |ms| {
            try testing.expectEqual(@as(?Report, null), check(w, 1000 + ms - 1, &t));
            try testing.expectEqual(@as(u32, ms), check(w, 1000 + ms, &t).?.ms);
        } else {
            try testing.expectEqual(@as(?Report, null), check(w, 1000 + 3_600_000, &t));
        }
    }
}

test "a spell reports again at 1 s, 10 s, 60 s and every 60 s, and its end carries its total and last label, even when the next spell began earlier" {
    var t: Tracked = .{};
    const w = test_log.wordOf(.dispatch, .draw, 0);
    try testing.expectEqual(@as(u32, 100), check(w, 100, &t).?.ms);
    try testing.expectEqual(@as(?Report, null), check(w, 999, &t));
    try testing.expectEqual(@as(u32, 1000), check(w, 1000, &t).?.ms);
    try testing.expectEqual(@as(?Report, null), check(w, 9999, &t));
    try testing.expectEqual(@as(u32, 10_000), check(w, 10_000, &t).?.ms);
    try testing.expectEqual(@as(u32, 60_000), check(w, 60_000, &t).?.ms);
    try testing.expectEqual(@as(?Report, null), check(w, 119_999, &t));
    try testing.expectEqual(@as(u32, 120_000), check(w, 120_000, &t).?.ms);
    try testing.expectEqual(@as(?Report, null), check(test_log.wordOf(.dispatch, .frame, 0), 120_100, &t));
    const end = check(test_log.wordOf(.idle, .idle, 120_500), 120_510, &t).?;
    try testing.expectEqual(Report{ .kind = .end, .outer = .dispatch, .label = .frame, .pane = 0, .ms = 120_500 }, end);
    try testing.expectEqual(@as(?Report, null), check(test_log.wordOf(.idle, .idle, 120_500), 999_999, &t));
    var host: Tracked = .{};
    try testing.expect(check(test_log.wordOf(.pending, .pending, 0), 2000, &host).?.first);
    const moved = check(test_log.wordOf(.pending, .pending, 500), 3000, &host).?;
    try testing.expectEqual(Report{ .kind = .end, .outer = .pending, .label = .pending, .pane = 0, .ms = 2000 }, moved);
    const next = check(test_log.wordOf(.pending, .pending, 500), 3025, &host).?;
    try testing.expect(next.first and next.ms == 2525);
}

test "two 60 ms labels in one spell report at 100 ms, a label change never ends it, and the ms wrap" {
    var m: Mark = .{};
    var t: Tracked = .{};
    m.begin(.dispatch, 0, 0);
    _ = m.label(.frame, 0);
    try testing.expectEqual(@as(?Report, null), check(m.word.load(.acquire), 60, &t));
    const old = m.label(.draw, 7);
    try testing.expectEqual(Label{ .phase = .frame, .pane = 0 }, old);
    const r = check(m.word.load(.acquire), 120, &t).?;
    try testing.expectEqual(Report{ .kind = .stall, .first = true, .outer = .dispatch, .label = .draw, .pane = 7, .ms = 120 }, r);
    m.back(old);
    try testing.expectEqual(@as(?Report, null), check(m.word.load(.acquire), 130, &t));
    m.rest(.idle, 200);
    _ = m.label(.draw, 7);
    try testing.expectEqual(Phase.idle, m.read().outer);
    var wrapped: Tracked = .{};
    const since = std.math.maxInt(u32) - 49;
    try testing.expectEqual(@as(?Report, null), check(test_log.wordOf(.work, .drain, since), 199, &wrapped));
    try testing.expectEqual(@as(u32, 250), check(test_log.wordOf(.work, .drain, since), 200, &wrapped).?.ms);
    // A spell another thread began after the scan read the clock is no
    // age yet, not one that wrapped round.
    var early: Tracked = .{};
    try testing.expectEqual(@as(?Report, null), check(test_log.wordOf(.work, .drain, 1000), 995, &early));
    try testing.expectEqual(@as(u32, 250), check(test_log.wordOf(.work, .drain, 1000), 1250, &early).?.ms);
}

test "the registry reports each joined mark's stall once with its who and its thread, counts the main thread's stalls, and forgets a mark that left; it keeps the slow moments that ended, one that began before the last ended joined to it, with how late its waits were, the one it began in among them, and the disk's share, none on a kernel without pressure figures, and notes nom's CPU once a minute, ten kept; a stall's state is read past a thread name holding a space and a ')'" {
    const Figures = struct {
        var io: ?u8 = null;
        var asked: *Registry = undefined;
        var read_under_lock = false;
        fn disk() ?u8 {
            if (asked.head.mutex.tryLock()) asked.head.mutex.unlock(os.io()) else read_under_lock = true;
            return io;
        }
        fn wall() i64 {
            return 1_000_000;
        }
    };
    const ms = std.time.ns_per_ms;
    var reg: Registry = .{ .disk = &Figures.disk, .wall = &Figures.wall };
    Figures.asked = &reg;
    var pane: Entry = .{ .who = .{ .pane = 3 } };
    var host: Entry = .{ .who = .{ .host = "rig" } };
    reg.join(&pane);
    reg.join(&host);
    pane.bindThread();
    pane.mark.begin(.work, 3, 0);
    host.mark.begin(.pending, 0, 0);
    reg.waited(100 * ms, 80 * ms);
    var out: [4]Found = undefined;
    try testing.expectEqual(@as(usize, 1), reg.scan(300, &out));
    try testing.expectEqual(@as(u16, 3), out[0].who.pane);
    try testing.expectEqual(std.Thread.getCurrentId(), out[0].tid);
    try testing.expectEqual(@as(usize, 2), reg.scan(2000, &out));
    try testing.expectEqualStrings("rig", out[0].who.host);
    try testing.expectEqual(@as(std.Thread.Id, 0), out[0].tid);
    try testing.expect(out[0].report.first and !out[1].report.first);
    try testing.expectEqual(@as(u32, 1), pane.stalls.count.load(.monotonic));
    try testing.expectEqual(@as(u32, 2000), pane.stalls.longest_ms.load(.monotonic));
    reg.leave(&host);
    reg.waited(75 * ms, 25 * ms);
    Figures.io = 40;
    pane.mark.rest(.socket, 2500);
    try testing.expectEqual(@as(usize, 1), reg.scan(2600, &out));
    try testing.expectEqual(Report{ .kind = .end, .outer = .work, .label = .work, .pane = 3, .ms = 2500, .busy = .{ .late = 40, .io = 40 } }, out[0].report);
    try testing.expectEqual(Slow{ .count = 1, .ms = 2500, .wall_ms = 997_400, .busy = .{ .late = 40, .io = 40 } }, reg.slowOf(&pane));
    try testing.expectEqual(@as(usize, 0), reg.scan(99_999, &out));
    reg.join(&host);
    Figures.io = 70;
    reg.waited(25 * ms, 25 * ms);
    host.mark.begin(.pending, 0, 100_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(102_000, &out));
    host.mark.begin(.pending, 0, 100_500);
    try testing.expectEqual(@as(usize, 1), reg.scan(103_000, &out));
    try testing.expectEqual(Slow{ .count = 1, .since_ms = 100_000, .ms = 2000, .wall_ms = 997_000, .busy = .{ .late = 0, .io = 70 } }, reg.slowOf(&host));
    try testing.expectEqual(@as(usize, 1), reg.scan(103_025, &out));
    Figures.io = 60;
    reg.waited(40 * ms, 25 * ms);
    host.mark.rest(.none, 105_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(105_000, &out));
    try testing.expectEqual(Slow{ .count = 1, .since_ms = 100_000, .ms = 5000, .wall_ms = 997_000, .busy = .{ .late = 23, .io = 70 } }, reg.slowOf(&host));
    var line: [32]u8 = undefined;
    try testing.expectEqualStrings(" late=23 io=70", try std.fmt.bufPrint(&line, "{f}", .{reg.slowOf(&host).busy}));
    Figures.io = null;
    reg.waited(325 * ms, 25 * ms);
    host.mark.begin(.pending, 0, 200_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(202_000, &out));
    host.mark.rest(.none, 203_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(203_000, &out));
    try testing.expectEqualStrings(" late=92", try std.fmt.bufPrint(&line, "{f}", .{out[0].report.busy}));
    try testing.expectEqual(Slow{ .count = 2, .since_ms = 200_000, .ms = 3000, .wall_ms = 997_000, .busy = .{ .late = 92 } }, reg.slowOf(&host));
    host.mark.begin(.pending, 0, 203_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(206_000, &out));
    host.mark.rest(.none, 206_000);
    try testing.expectEqual(@as(usize, 1), reg.scan(206_000, &out));
    try testing.expectEqual(@as(u32, 3), reg.slowOf(&host).count);
    try testing.expect(!Figures.read_under_lock);
    try testing.expectEqual(@as(u8, 0), (Load{}).latePct(.{ .waited_ns = 100, .late_ns = 50 }));
    try testing.expectEqual(@as(?u8, 27), parsePressure("some avg10=26.51 avg60=4.00 avg300=1.00 total=12\nfull avg10=90.00 avg60=0.00 avg300=0.00 total=1\n"));
    try testing.expectEqual(@as(?u8, null), parsePressure("full avg10=1.00 avg60=0.00 avg300=0.00 total=1\n"));
    try testing.expectEqual(@as(?u8, null), pressureAt("/proc/pressure/nom-has-none"));
    var noted: Registry = .{};
    const minute = 60 * std.time.ns_per_s;
    try testing.expectEqual(@as(?Usage, null), noted.oldest());
    for (0..12) |i| noted.note(.{ .at_ns = i * minute, .cpu_ns = i * 6 * std.time.ns_per_s });
    try testing.expect(!noted.due(12 * minute - 1));
    try testing.expect(noted.due(12 * minute));
    try testing.expectEqual(@as(u64, 2 * minute), noted.oldest().?.at_ns);
    try testing.expectEqual(@as(u64, 11 * minute), noted.newest().?.at_ns);
    try testing.expectEqual(@as(?f64, 10), noted.newest().?.cpuPct(noted.oldest().?));
    var p = parseStat("4242 (pane 3) up) D 1 4242 4242 0 -1 4194560 917 0 212 0 3 1 0 0 20 0 9 0").?;
    const wchan = "balance_dirty_pages";
    @memcpy(p.wchan_buf[0..wchan.len], wchan);
    p.wchan_len = wchan.len;
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(" state=D wchan=balance_dirty_pages majflt=212", try std.fmt.bufPrint(&buf, "{f}", .{p}));
    try testing.expectEqual(@as(?Proc, null), parseStat("4242 (pane 3) up) D 1 4242"));
    try testing.expectEqualStrings("", try std.fmt.bufPrint(&buf, "{f}", .{readProc(0)}));
    // A thread reading its own state is running.
    try testing.expectEqual(@as(u8, 'R'), readProc(std.Thread.getCurrentId()).state);
}
