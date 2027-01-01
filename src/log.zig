//! The log file, nom.log: callers append lines in memory and one writer thread writes them, and a panic writes its line and stack trace straight to the file; one line per record of ids, counts, times and reasons, never terminal content; rotated at 4 MiB.
//! Building block: The log.
const std = @import("std");
const os = @import("os.zig");

pub const Who = union(enum) {
    nom,
    main,
    host: []const u8,
    pane: u16,

    pub fn format(self: Who, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .host => |label| try w.print("host:{s}", .{label}),
            .pane => |serial| try w.print("pane:{d}", .{serial}),
            else => try w.writeAll(@tagName(self)),
        }
    }
};

/// A value written bare, or in quotes when it holds a space, a quote, an
/// equals sign or a control character.
pub fn q(text: []const u8) Quoted {
    return .{ .text = text };
}

pub const Quoted = struct {
    text: []const u8,

    pub fn format(self: Quoted, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const bare = self.text.len > 0 and for (self.text) |b| {
            if (b <= ' ' or b == '"' or b == '=' or b == '\\' or b == 0x7f) break false;
        } else true;
        if (bare) return w.writeAll(self.text);
        try w.writeByte('"');
        for (self.text) |b| switch (b) {
            '"', '\\' => try w.print("\\{c}", .{b}),
            0...0x1f, 0x7f => try w.print("\\x{x:0>2}", .{b}),
            else => try w.writeByte(b),
        };
        try w.writeByte('"');
    }
};

pub const Now = struct { wall_ms: i64, offset_s: i32, mono_ns: u64 };

pub const Clock = struct {
    ctx: ?*anyopaque = null,
    func: *const fn (?*anyopaque) Now = systemNow,

    fn now(self: Clock) Now {
        return self.func(self.ctx);
    }
};

pub fn systemNow(_: ?*anyopaque) Now {
    const wall_ms = os.realNow();
    const secs: os.c.time_t = @intCast(@divFloor(wall_ms, 1000));
    var tm: os.c.struct_tm = undefined;
    const offset: i32 = if (os.c.localtime_r(&secs, &tm) != null) @intCast(tm.tm_gmtoff) else 0;
    return .{ .wall_ms = wall_ms, .offset_s = offset, .mono_ns = os.monotonicNs() };
}

/// Where the writer's bytes go instead of nom.log, or stderr's copies
/// instead of fd 2: tests inject one.
pub const Output = struct { ctx: ?*anyopaque = null, func: ?*const fn (?*anyopaque, []const u8) void = null };

pub const default_max_bytes: u64 = 4 * 1024 * 1024;
pub const default_per_second: u32 = 100;
const line_max = 1024;
/// Callers fill one buffer while the writer writes the other. Budgeted
/// lines fill it to `budgeted_bytes`; kept lines have the rest.
const buffer_bytes = 64 * 1024;
const budgeted_bytes = 48 * 1024;
/// stderr's copies of warnings and errors; a copy that doesn't fit is
/// dropped, since stderr is a courtesy.
const copy_bytes = 8 * 1024;
/// The sources with a budget of their own each second; the rest share one.
const sources_max = 16;

/// A source's lines this second, and its lines dropped since the writer
/// last wrote its count. A source is a line's event word, or a std.log
/// record's scope.
const Source = struct {
    name: [24]u8 = undefined,
    len: u8 = 0,
    used: u32 = 0,
    dropped: u64 = 0,

    fn named(self: *const Source) []const u8 {
        return self.name[0..self.len];
    }
};

pub const Log = struct {
    mutex: std.Io.Mutex = .init,
    /// Whether the writer runs: a line pushed while it doesn't goes nowhere.
    on: std.atomic.Value(bool) = .init(false),
    closing: bool = false,
    bufs: [2][buffer_bytes]u8 = undefined,
    lens: [2]usize = .{ 0, 0 },
    copies: [2][copy_bytes]u8 = undefined,
    copy_lens: [2]usize = .{ 0, 0 },
    /// The buffers callers fill; the writer writes the others.
    pending: u1 = 0,
    /// The last is the one every source past the first 16 shares.
    sources: [sources_max + 1]Source = @splat(.{}),
    window_ns: u64 = 0,
    /// A second has ended since the writer last wrote the counts.
    due: bool = false,
    /// Callers between their push and their wake: close waits for them
    /// before it closes the pipe.
    waking: std.atomic.Value(u32) = .init(0),
    wake: [2]c_int = .{ -1, -1 },
    thread: std.Thread = undefined,
    clock: Clock = .{},
    start_ns: u64 = 0,
    max_bytes: u64 = default_max_bytes,
    per_second: u32 = default_per_second,
    output: Output = .{},
    stderr: Output = .{},
    path_buf: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    /// The writer's: nom.log, or -1 while it isn't open and lines go to
    /// stderr.
    fd: c_int = -1,
    size: u64 = 0,

    /// Starts the writer on dir/nom.log, which the writer makes and opens.
    pub fn openIn(self: *Log, dir: []const u8) !void {
        if (!self.on.load(.acquire)) self.path_len = (try std.fmt.bufPrint(&self.path_buf, "{s}/nom.log", .{dir})).len;
        try self.start();
    }

    /// Starts the writer, and the budget's first second with it. The writer
    /// writes to the injected output, else to nom.log, else to stderr after
    /// one notice.
    pub fn start(self: *Log) !void {
        if (self.on.load(.acquire)) return;
        const now = self.clock.now().mono_ns;
        self.start_ns = now;
        self.window_ns = now;
        self.sources = @splat(.{});
        self.wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer os.closePipe(self.wake);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        self.on.store(true, .release);
    }

    /// Stops the writer once it has written every line pushed and the
    /// counts; a line pushed after goes nowhere.
    pub fn close(self: *Log) void {
        self.mutex.lockUncancelable(os.io());
        self.closing = self.on.swap(false, .acq_rel);
        self.mutex.unlock(os.io());
        if (!self.closing) return;
        os.poke(self.wake);
        self.thread.join();
        while (self.waking.load(.acquire) != 0) std.atomic.spinLoopHint();
        os.closePipe(self.wake);
        self.closing = false;
    }

    /// A budgeted line past its source's budget this second, or past its
    /// share of the buffer, is dropped and counted, and the count follows
    /// once the second is over. A kept line comes only at a moment worth
    /// keeping, a stall or a lost call: it is never budgeted, and has the
    /// buffer's last 16 KiB besides.
    pub const Kind = enum { budgeted, kept };

    /// Formats one line on the caller's stack and queues it; it never waits
    /// on the writer.
    pub fn write(self: *Log, who: Who, event: []const u8, kind: Kind, comptime fmt: []const u8, args: anytype) void {
        if (!self.on.load(.acquire)) return;
        const now = self.clock.now();
        var buf: [line_max]u8 = undefined;
        self.queue(event, kind, false, now.mono_ns, formatLine(&buf, now, self.start_ns, who, event, fmt, args));
    }

    /// Appends a formatted line, with `copy` to stderr's buffer too, and
    /// wakes the writer when the buffer was empty. The lock covers memory
    /// and counters only.
    fn queue(self: *Log, source: []const u8, kind: Kind, copy: bool, now_ns: u64, text: []const u8) void {
        self.mutex.lockUncancelable(os.io());
        const wake = self.append(source, kind, copy, now_ns, text);
        if (wake) _ = self.waking.fetchAdd(1, .monotonic);
        self.mutex.unlock(os.io());
        if (!wake) return;
        os.poke(self.wake);
        _ = self.waking.fetchSub(1, .release);
    }

    /// Under the lock; true when the buffer was empty.
    fn append(self: *Log, source: []const u8, kind: Kind, copy: bool, now_ns: u64, text: []const u8) bool {
        if (!self.on.load(.monotonic)) return false;
        if (now_ns -| self.window_ns >= std.time.ns_per_s) {
            self.window_ns = now_ns;
            self.due = true;
            for (&self.sources) |*s| {
                s.used = 0;
                if (s.dropped == 0) s.len = 0;
            }
        }
        const s = self.sourceOf(source);
        const len = &self.lens[self.pending];
        const over = switch (kind) {
            .kept => len.* + text.len > buffer_bytes,
            .budgeted => s.used >= self.per_second or len.* + text.len > budgeted_bytes,
        };
        if (over) {
            s.dropped += 1;
            return false;
        }
        if (kind == .budgeted) s.used += 1;
        const was_empty = len.* == 0;
        @memcpy(self.bufs[self.pending][len.*..][0..text.len], text);
        len.* += text.len;
        const copied = &self.copy_lens[self.pending];
        if (copy and copied.* + text.len <= copy_bytes) {
            @memcpy(self.copies[self.pending][copied.*..][0..text.len], text);
            copied.* += text.len;
        }
        return was_empty;
    }

    /// The source's entry: its own among the first 16 this second, else
    /// the shared last one.
    fn sourceOf(self: *Log, name: []const u8) *Source {
        const key = name[0..@min(name.len, @as(Source, .{}).name.len)];
        var free: ?*Source = null;
        for (self.sources[0..sources_max]) |*s| {
            if (s.len == 0) {
                if (free == null) free = s;
            } else if (std.mem.eql(u8, s.named(), key)) return s;
        }
        const s = free orelse return &self.sources[sources_max];
        @memcpy(s.name[0..key.len], key);
        s.len = @intCast(key.len);
        return s;
    }

    fn run(self: *Log) void {
        if (self.output.func == null) self.fd = self.openFile() catch |err| blk: {
            refuse(err);
            break :blk -1;
        };
        while (true) {
            var fds = [_]std.posix.pollfd{.{ .fd = self.wake[0], .events = std.posix.POLL.IN, .revents = 0 }};
            _ = os.wait(&fds, -1) catch {};
            // Emptied before the swap: a wake after it stays for the next turn.
            os.drain(self.wake);
            if (self.drain()) break;
        }
        const fd = self.fd;
        self.fd = -1;
        if (fd >= 0) os.close(fd);
    }

    /// Swaps the buffers and writes the ones callers filled, then each
    /// source's count once its second is over, or at close. True at close.
    fn drain(self: *Log) bool {
        var counts: [sources_max + 1]Source = undefined;
        self.mutex.lockUncancelable(os.io());
        const w = self.pending;
        self.pending ^= 1;
        const closing = self.closing;
        const counting = self.due or closing;
        if (counting) {
            counts = self.sources;
            for (&self.sources) |*s| {
                s.dropped = 0;
                if (s.used == 0) s.len = 0;
            }
            self.due = false;
        }
        self.mutex.unlock(os.io());
        self.put(self.bufs[w][0..self.lens[w]]);
        self.copyOut(self.copies[w][0..self.copy_lens[w]]);
        self.lens[w] = 0;
        self.copy_lens[w] = 0;
        if (counting) for (counts, 0..) |s, i| if (s.dropped > 0) {
            var buf: [line_max]u8 = undefined;
            const name = if (i == sources_max) "other" else s.named();
            self.put(formatLine(&buf, self.clock.now(), self.start_ns, .nom, "dropped", "source={f} n={d}", .{ q(name), s.dropped }));
        };
        return closing;
    }

    /// Writes to the injected output, else to nom.log, cut after the line
    /// that brings it to its bound and rotated there, else to stderr.
    fn put(self: *Log, bytes: []const u8) void {
        if (self.output.func) |out| {
            if (bytes.len > 0) out(self.output.ctx, bytes);
            return;
        }
        var rest = bytes;
        while (rest.len > 0) {
            if (self.fd < 0) return os.writeAll(2, rest) catch {};
            const room = self.max_bytes -| self.size;
            const n = if (room >= rest.len) rest.len else (std.mem.indexOfScalarPos(u8, rest, @intCast(room -| 1), '\n') orelse rest.len - 1) + 1;
            os.writeAll(self.fd, rest[0..n]) catch {};
            self.size += n;
            rest = rest[n..];
            if (self.size >= self.max_bytes) self.rotate();
        }
    }

    /// stderr's copies, unless nom.log's own lines already go there.
    fn copyOut(self: *Log, bytes: []const u8) void {
        if (bytes.len == 0) return;
        if (self.stderr.func) |out| return out(self.stderr.ctx, bytes);
        if (self.fd >= 0 or self.output.func != null) os.writeAll(2, bytes) catch {};
    }

    /// Makes the log's directory and opens nom.log for appending.
    fn openFile(self: *Log) !c_int {
        if (self.path_len == 0) return error.HomeNotSet;
        const path = self.path_buf[0..self.path_len];
        try os.createTrustedDirPath(std.fs.path.dirname(path) orelse ".");
        const fd = try os.open(path, .{ .ACCMODE = .WRONLY, .APPEND = true, .CREAT = true, .CLOEXEC = true }, 0o600);
        self.size = (os.fstat(fd) catch return fd).size;
        return fd;
    }

    /// nom.log becomes nom.log.1, and a new one opens; when it can't, lines
    /// go to stderr.
    fn rotate(self: *Log) void {
        var old_buf: [std.fs.max_path_bytes + 3]u8 = undefined;
        const path = self.path_buf[0..self.path_len];
        const old = std.fmt.bufPrintSentinel(&old_buf, "{s}.1", .{path}, 0) catch return;
        var cur_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
        const cur = std.fmt.bufPrintSentinel(&cur_buf, "{s}", .{path}, 0) catch return;
        _ = std.c.rename(cur.ptr, old.ptr);
        self.reopen() catch {
            const was = self.fd;
            self.fd = -1;
            os.close(was);
        };
    }

    fn reopen(self: *Log) !void {
        const fresh = try self.openFile();
        defer os.close(fresh);
        try os.dup3(fresh, self.fd, .{ .CLOEXEC = true });
    }

    /// A panic's line and the stack trace from `first`, written straight
    /// to nom.log's open file without the lock, so a panic on the writer
    /// thread or under the lock lands too. Nothing while the file isn't
    /// open: the lines queued are lost, and stderr has the panic.
    fn writePanic(self: *Log, msg: []const u8, first: ?usize) void {
        if (self.fd < 0) return;
        var buf: [16 * 1024]u8 = undefined;
        const head = formatLine(buf[0..line_max], self.clock.now(), self.start_ns, .nom, "panic", "msg={f}", .{q(msg)});
        var w: std.Io.Writer = .fixed(buf[head.len..]);
        std.debug.writeCurrentStackTrace(.{ .first_address = first, .allow_unsafe_unwind = true }, .{ .writer = &w, .mode = .no_color }) catch {};
        os.writeAll(self.fd, buf[0 .. head.len + w.end]) catch {};
    }
};

/// `<local time with offset> <seconds since start> <who> <event> <fields>`,
/// ending in a newline; a line too long for the buffer is cut.
pub fn formatLine(buf: []u8, now: Now, start_ns: u64, who: Who, event: []const u8, comptime fmt: []const u8, args: anytype) []const u8 {
    var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
    writeHead(&w, now, start_ns, who, event) catch {};
    if (fmt.len > 0) {
        w.writeByte(' ') catch {};
        w.print(fmt, args) catch {};
    }
    const len = w.end;
    buf[len] = '\n';
    return buf[0 .. len + 1];
}

fn writeHead(w: *std.Io.Writer, now: Now, start_ns: u64, who: Who, event: []const u8) !void {
    const local_ms = now.wall_ms + @as(i64, now.offset_s) * 1000;
    const secs: u64 = @intCast(@max(@divFloor(local_ms, 1000), 0));
    const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    const off: u32 = @abs(now.offset_s);
    try w.print("{d}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}{c}{d:0>2}:{d:0>2}", .{
        yd.year,                                  @backingInt(md.month),                       @as(u8, md.day_index) + 1,
        ds.getHoursIntoDay(),                     ds.getMinutesIntoHour(),                     ds.getSecondsIntoMinute(),
        @as(u64, @intCast(@mod(local_ms, 1000))), @as(u8, if (now.offset_s < 0) '-' else '+'), off / 3600,
        (off % 3600) / 60,
    });
    const since = now.mono_ns -| start_ns;
    try w.print(" {d}.{d:0>3} {f} {s}", .{ since / std.time.ns_per_s, (since % std.time.ns_per_s) / std.time.ns_per_ms, who, event });
}

/// The process's log. Until `open` it writes nothing.
pub var global: Log = .{};

/// This thread is in `panic`: a panic inside its writing goes straight to
/// Zig's handler, as Zig's own does for a panic while it prints.
threadlocal var panicking = false;

/// nom-gui's panic handler: the panic to nom.log, then Zig's default handler,
/// which writes it to stderr and aborts.
pub fn panic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    @branchHint(.cold);
    const first = first_trace_addr orelse @returnAddress();
    if (!panicking) {
        panicking = true;
        global.writePanic(msg, first);
    }
    std.debug.defaultPanic(msg, first);
}

/// Starts the log's writer on $XDG_STATE_HOME/nom/nom.log, else
/// ~/.local/state/nom/nom.log. When neither opens, the writer writes the
/// lines to stderr, after one notice.
pub fn open() void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const started = if (stateDir(&buf)) |dir| global.openIn(dir) else |_| global.start();
    started catch |err| std.debug.print("nom: no log ({t})\n", .{err});
}

fn refuse(err: anyerror) void {
    var buf: [128]u8 = undefined;
    os.writeAll(2, std.fmt.bufPrint(&buf, "nom: no log file ({s}); logging to stderr\n", .{@errorName(err)}) catch return) catch {};
}

pub fn stateDir(buf: []u8) ![]const u8 {
    if (os.getenv("XDG_STATE_HOME")) |base| {
        const value = std.mem.span(base);
        if (std.fs.path.isAbsolute(value)) return std.fmt.bufPrint(buf, "{s}/nom", .{value});
    }
    const home = os.getenv("HOME") orelse return error.HomeNotSet;
    return std.fmt.bufPrint(buf, "{s}/.local/state/nom", .{std.mem.span(home)});
}

/// A line within its source's budget a second.
pub fn line(who: Who, event: []const u8, comptime fmt: []const u8, args: anytype) void {
    global.write(who, event, .budgeted, fmt, args);
}

/// A line never budgeted: stall and stall-end, and each call a connection
/// took with it.
pub fn kept(who: Who, event: []const u8, comptime fmt: []const u8, args: anytype) void {
    global.write(who, event, .kept, fmt, args);
}

/// The lowest level each std.log scope reaches nom.log at: every record of
/// nom's own, at .default; a ghostty scope's from warn unless named here.
const floors = .{ .default = std.log.Level.debug, .kitty_gfx = std.log.Level.err };

/// std.log's records land in the log, each scope a source of its own. A
/// record below its scope's floor compiles to nothing, and a ghostty record
/// is written as its format text, never the program's bytes in its
/// arguments. The writer copies warnings and errors to stderr.
pub fn logFn(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    const floor: std.log.Level = if (@hasField(@TypeOf(floors), @tagName(scope))) @field(floors, @tagName(scope)) else .warn;
    if (@backingInt(level) > @backingInt(floor) or !global.on.load(.acquire)) return;
    var msg_buf: [line_max - 128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&msg_buf);
    const msg = if (scope == .default) formatted: {
        w.print(format, args) catch {};
        break :formatted w.buffered();
    } else format;
    _ = record(level, if (scope == .default) "" else @tagName(scope), msg);
}

/// A record of std.log's, or GLib's by its domain: a budgeted line whose
/// source is its scope, nom's own ("") under "default". The writer copies
/// warnings and errors to stderr. False while the log isn't open.
pub fn record(level: std.log.Level, scope: []const u8, msg: []const u8) bool {
    if (!global.on.load(.acquire)) return false;
    const now = global.clock.now();
    var buf: [line_max]u8 = undefined;
    const text = formatLine(&buf, now, global.start_ns, .nom, switch (level) {
        inline else => |l| l.asText(),
    }, "scope={f} msg={f}", .{ q(scope), q(msg) });
    global.queue(if (scope.len == 0) "default" else scope, .budgeted, @backingInt(level) <= @backingInt(std.log.Level.warn), now.mono_ns, text);
    return true;
}

const testing = std.testing;
const test_log = @import("test_log.zig");

test "a line carries the local time with its offset, the seconds since start, who and the quoted fields" {
    var buf: [256]u8 = undefined;
    const now: Now = .{ .wall_ms = 1_796_392_985_123, .offset_s = 3600, .mono_ns = 112_345_000_000 };
    const text = formatLine(&buf, now, 100 * std.time.ns_per_s, .{ .pane = 7 }, "close", "code={d} reason={f} why={f}", .{ 1006, q(""), q("going away") });
    try testing.expectEqualStrings("2026-12-04T15:03:05.123+01:00 12.345 pane:7 close code=1006 reason=\"\" why=\"going away\"\n", text);
    const west = formatLine(&buf, .{ .wall_ms = 1_796_392_985_123, .offset_s = -(5 * 3600 + 30 * 60), .mono_ns = 0 }, 0, .{ .host = "rig" }, "start", "", .{});
    try testing.expectEqualStrings("2026-12-04T08:33:05.123-05:30 0.000 host:rig start\n", west);
    var small: [24]u8 = undefined;
    try testing.expect(std.mem.endsWith(u8, formatLine(&small, now, 0, .main, "stall", "ms={d}", .{1}), "\n"));
}

test "the log rotates to nom.log.1 at its bound and starts a new file, and the descriptor the writer had keeps writing to it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try test_log.tmpPath(&tmp);
    defer testing.allocator.free(dir);
    var clock: test_log.FakeClock = .{ .now = .{ .wall_ms = 0, .offset_s = 0, .mono_ns = 0 } };
    var l = clock.log();
    l.max_bytes = 200;
    try l.openIn(dir);
    l.write(.main, "stall", .budgeted, "n=0", .{});
    try test_log.logged(&tmp, "n=0\n");
    const fd = l.fd;
    for (1..6) |i| l.write(.main, "stall", .budgeted, "n={d}", .{i});
    try test_log.logged(&tmp, "n=5\n");
    try os.writeAll(fd, "after the rotation\n");
    try testing.expect(os.c.fcntl(fd, os.c.F_GETFD) & os.c.FD_CLOEXEC != 0);
    l.close();
    const old = try test_log.readLog(&tmp, "nom.log.1");
    defer testing.allocator.free(old);
    const new = try test_log.readLog(&tmp, "nom.log");
    defer testing.allocator.free(new);
    try testing.expect(old.len >= 200 and old.len < 260);
    try testing.expect(std.mem.indexOf(u8, old, "n=0") != null);
    try testing.expect(std.mem.indexOf(u8, new, "n=5") != null and std.mem.indexOf(u8, new, "n=0") == null);
    try testing.expect(std.mem.endsWith(u8, new, "after the rotation\n"));
}

test "a panic's line and its stack trace land in nom.log, without the lock" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try test_log.tmpPath(&tmp);
    defer testing.allocator.free(dir);
    var clock: test_log.FakeClock = .{ .now = .{ .wall_ms = 0, .offset_s = 0, .mono_ns = 0 } };
    var l = clock.log();
    try l.openIn(dir);
    l.write(.main, "path", .budgeted, "n=0", .{});
    try test_log.logged(&tmp, "n=0\n");
    // Held as another thread would hold it mid-push.
    l.mutex.lockUncancelable(os.io());
    l.writePanic("index out of bounds: index 8, len 4", null);
    l.mutex.unlock(os.io());
    l.close();
    const text = try test_log.readLog(&tmp, "nom.log");
    defer testing.allocator.free(text);
    const head = " nom panic msg=\"index out of bounds: index 8, len 4\"\n";
    const at = std.mem.indexOf(u8, text, head) orelse return error.TestNoPanicLine;
    try testing.expect(std.mem.indexOf(u8, text[at..], "/src/log.zig:") != null);
}

test "past its budget a source's lines are dropped and counted, while another source's and kept lines past the budget are written; opening again after a close begins a new second's budget, and each count follows on a line of its own" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try test_log.tmpPath(&tmp);
    defer testing.allocator.free(dir);
    var clock: test_log.FakeClock = .{ .now = .{ .wall_ms = 0, .offset_s = 0, .mono_ns = 5 * std.time.ns_per_s } };
    var l = clock.log();
    l.per_second = 2;
    try l.openIn(dir);
    for (0..5) |i| l.write(.main, "path", .budgeted, "n={d}", .{i});
    // One budget for every source would drop these after path's.
    for (0..3) |i| l.write(.main, "view", .budgeted, "n={d}", .{i});
    // Kept lines past a source's budget in the same second are all written.
    for (0..l.per_second + 1) |i| l.write(.main, "stall", .kept, "ms={d}", .{100 + i});
    l.close();
    try l.openIn(dir);
    l.write(.main, "path", .budgeted, "n=5", .{});
    try test_log.logged(&tmp, "main path n=5\n");
    clock.now.mono_ns += std.time.ns_per_s;
    l.write(.main, "path", .budgeted, "n=9", .{});
    l.close();
    const text = try test_log.readLog(&tmp, "nom.log");
    defer testing.allocator.free(text);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    const want = [_][]const u8{ "main path n=0", "main path n=1", "main view n=0", "main view n=1", "main stall ms=100", "main stall ms=101", "main stall ms=102", "nom dropped source=path n=3", "nom dropped source=view n=1", "main path n=5", "main path n=9" };
    for (want) |tail| try testing.expect(std.mem.endsWith(u8, lines.next().?, tail));
    try testing.expectEqual(@as(?[]const u8, null), lines.next());
}

test "a caller never waits on a stalled writer: budgeted lines past the buffer are dropped and counted, and a kept line has its reserve" {
    var clock: test_log.FakeClock = .{ .now = .{ .wall_ms = 0, .offset_s = 0, .mono_ns = 0 } };
    var l = clock.log();
    l.per_second = std.math.maxInt(u32);
    var out = try test_log.Collect.held();
    defer out.deinit();
    l.output = out.output();
    try l.start();
    defer l.close();
    l.write(.main, "path", .budgeted, "n=first", .{});
    if (!test_log.readyWithin(out.entered.?[0], 5000)) return error.TestHung;
    const sent = 2000;
    for (0..sent) |i| l.write(.main, "path", .budgeted, "n={d}", .{i});
    l.write(.main, "stall", .kept, "ms=100", .{});
    // Every call above returned while the writer was held.
    try testing.expect(!out.timed_out.load(.acquire));
    _ = try os.write(out.gate.?[1], "x");
    l.close();
    const got = out.got.items;
    try testing.expect(std.mem.indexOf(u8, got, " main stall ms=100\n") != null);
    try testing.expect(std.mem.indexOf(u8, got, " main path n=1999\n") == null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, got, " dropped "));
    const count = "nom dropped source=path n=";
    const at = std.mem.lastIndexOf(u8, got, count) orelse return error.TestNoCount;
    const dropped = try std.fmt.parseInt(usize, std.mem.trimEnd(u8, got[at + count.len ..], "\n"), 10);
    try testing.expectEqual(sent + 1, std.mem.count(u8, got, " main path n=") + dropped);
}

test "a std.log record lands in the log through logFn, a ghostty record as its format text and only from its scope's floor, a GLib record by its domain, a warning's copy goes to stderr, and a log never opened writes nothing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try test_log.tmpPath(&tmp);
    defer testing.allocator.free(dir);
    var copies: test_log.Collect = .{};
    defer copies.deinit();
    global.stderr = copies.output();
    defer global.stderr = .{};
    global.write(.main, "path", .budgeted, "unseen", .{});
    try global.openIn(dir);
    logFn(.info, .default, "{s}: not dialled: {s}", .{ "a", "no endpoint" });
    logFn(.info, .stream, "invalid CUP command: {s}", .{"held"});
    logFn(.warn, .kitty_gfx, "erroneous kitty graphics response: {s}", .{"held"});
    // GLib's records come in by their domain, through the same entry.
    try testing.expect(record(.warn, "Gtk", "a \"quoted\" warning"));
    logFn(.warn, .stream, "invalid CUP command: {s}", .{"held"});
    global.close();
    const text = try test_log.readLog(&tmp, "nom.log");
    defer testing.allocator.free(text);
    const warned = " nom warning scope=stream msg=\"invalid CUP command: {s}\"\n";
    try testing.expect(std.mem.indexOf(u8, text, " nom info scope=\"\" msg=\"a: not dialled: no endpoint\"\n") != null);
    const glib = " nom warning scope=Gtk msg=\"a \\\"quoted\\\" warning\"\n";
    try testing.expect(std.mem.indexOf(u8, text, glib) != null);
    try testing.expect(std.mem.endsWith(u8, text, warned));
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, text, "\n"));
    try testing.expect(std.mem.indexOf(u8, copies.got.items, glib) != null);
    try testing.expect(std.mem.endsWith(u8, copies.got.items, warned));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, copies.got.items, "\n"));
}
