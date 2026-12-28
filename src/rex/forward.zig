//! The `rex forward open` children this run started, one per Forward Port target or forwarded localhost link.
//! Each makes its tunnel block, owns it, relays and reconnects on its own; nom
//! relays no bytes. A child prints the URL it listens on, and the desk knows
//! its forwards by that port and the hostname its client is labelled with. A child reads /dev/null and gets SIGTERM when
//! the desk dies (PR_SET_PDEATHSIG); a SIGTERM makes it close its blocks.
//! After a restart the desk reopens none.
const std = @import("std");
const linux = std.os.linux;
const api = @import("api.zig");
const endpoint = @import("endpoint.zig");
const os = @import("../os.zig");
const ssh_tunnel = @import("ssh_tunnel.zig");

pub const Child = struct {
    pid: linux.pid_t,
    /// The key of the host it forwards from, never its name, which rex may
    /// change.
    host: []u8,
    session: api.SessionId,
    /// What it forwards to, "HOST:PORT" or "scheme://host:port": the reuse
    /// key, never a path or query.
    target: []u8,
    /// The port it was asked to listen on, 0 for a free one.
    listen: u16,
    /// The read ends of the child's stdout and stderr; null once ended.
    out: ?c_int,
    err: ?c_int,
    out_watch: c_uint = 0,
    err_watch: c_uint = 0,
    /// Where the child listens, from the URL it printed.
    port: ?u16 = null,
    /// The line being read; once it listens, the URL it printed.
    line: [256]u8 = undefined,
    line_len: usize = 0,
    /// The last line it wrote to stderr: why it failed.
    err_tail: [512]u8 = undefined,
    err_len: usize = 0,
    err_line: usize = 0,
    /// A link waiting to open once it listens, owned; never logged.
    open_url: ?[]u8 = null,
    sign_in: ?SignIn = null,
    started_ms: u64,
    /// Sent SIGTERM: it ends with no failure to report, and isn't reused.
    stopped: bool = false,

    pub fn url(self: *const Child) []const u8 {
        return if (self.port != null) self.line[0..self.line_len] else "";
    }

    pub fn why(self: *const Child) []const u8 {
        return self.err_tail[0..self.err_len];
    }
};

pub const SignIn = struct { block: ?api.BlockId, seen: bool };

/// How long a child has to print where it listens.
pub const listen_within_ms = 30_000;

/// What a child's stdout said: it listens on a port, or it ended (the pipe
/// is closed then; `port` is null if it ended before listening).
pub const Event = union(enum) { listening: u16, ended: ?u16 };

pub const Forwards = struct {
    alloc: std.mem.Allocator,
    children: std.ArrayList(Child) = .empty,

    pub fn rexPath(buf: *[4096]u8) ?[:0]const u8 {
        const path = std.c.getenv("PATH") orelse return null;
        var it = std.mem.tokenizeScalar(u8, std.mem.span(path), ':');
        while (it.next()) |dir| {
            const full = std.fmt.bufPrintSentinel(buf, "{s}/rex", .{dir}, 0) catch continue;
            if (linux.errno(linux.access(full, linux.X_OK)) == .SUCCESS) return full;
        }
        return null;
    }

    pub fn rexFound() bool {
        var buf: [4096]u8 = undefined;
        return rexPath(&buf) != null;
    }

    /// Starts a child forwarding `target` and listening on `listen`, and
    /// returns its index; the caller watches its out and err and hands them
    /// to `read`.
    pub fn open(self: *Forwards, rex: [:0]const u8, host: []const u8, server: endpoint.Try, session: api.SessionId, target: []const u8, bind: []const u8, listen: u16, now_ms: u64) !usize {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        var server_arg: std.Io.Writer.Allocating = .init(a);
        try server_arg.writer.writeAll("--server=");
        try endpoint.writeServer(&server_arg.writer, server);
        const server_arg_z = try server_arg.toOwnedSliceSentinel(0);
        const session_arg = try std.fmt.allocPrintSentinel(a, "--session={f}", .{session}, 0);
        const port_arg = try std.fmt.allocPrintSentinel(a, "--port={d}", .{listen}, 0);
        const bind_arg = try std.fmt.allocPrintSentinel(a, "--bind={s}", .{bind}, 0);
        const argv = [_:null]?[*:0]const u8{ rex, server_arg_z, "--autostart=false", "--color=never", "forward", "open", "--url-only", session_arg, bind_arg, port_arg, try a.dupeSentinel(u8, target, 0) };
        const name = try self.alloc.dupe(u8, host);
        errdefer self.alloc.free(name);
        const held_target = try self.alloc.dupe(u8, target);
        errdefer self.alloc.free(held_target);
        try self.children.ensureUnusedCapacity(self.alloc, 1);
        const child = try os.spawn(rex, &argv, .{ .nowhere, .pipe, .pipe }, try ssh_tunnel.environment(a));
        self.children.appendAssumeCapacity(.{ .pid = child.pid, .host = name, .session = session, .target = held_target, .listen = listen, .out = child.ends[1], .err = child.ends[2], .started_ms = now_ms });
        return self.children.items.len - 1;
    }

    pub fn childOf(self: *const Forwards, fd: c_int) ?usize {
        for (self.children.items, 0..) |ch, i| if (ch.out == fd or ch.err == fd) return i;
        return null;
    }

    pub const Heard = struct { event: ?Event, open: bool };

    pub fn read(self: *Forwards, i: usize, fd: c_int) Heard {
        const event = self.readEvent(i, fd);
        const ch = &self.children.items[i];
        return .{ .event = event, .open = ch.out == fd or ch.err == fd };
    }

    /// Reads what child i wrote on fd: the port of the first full stdout
    /// line that names one, or the end of its stdout, after the rest of its
    /// stderr. Null while there is nothing to say; stderr only keeps its
    /// last line.
    fn readEvent(self: *Forwards, i: usize, fd: c_int) ?Event {
        const ch = &self.children.items[i];
        if (ch.err == fd) {
            readErr(ch, .close_at_end);
            return null;
        }
        if (ch.out != fd) return null;
        var buf: [256]u8 = undefined;
        while (true) {
            const n = os.read(fd, &buf) catch |err| switch (err) {
                error.WouldBlock => return null,
                else => 0,
            };
            if (n == 0) {
                os.close(fd);
                ch.out = null;
                ch.out_watch = 0;
                readErr(ch, .keep_open);
                return .{ .ended = ch.port };
            }
            if (ch.port != null) continue;
            for (buf[0..n]) |byte| {
                if (byte != '\n') {
                    if (ch.line_len < ch.line.len) ch.line[ch.line_len] = byte;
                    ch.line_len += 1;
                    continue;
                }
                const line = ch.line[0..@min(ch.line_len, ch.line.len)];
                if (listenPort(line)) |p| {
                    ch.port = p;
                    ch.line_len = line.len;
                    return .{ .listening = p };
                }
                ch.line_len = 0;
            }
        }
    }

    /// Reads what stderr holds now, keeping its last non-empty line. Only
    /// its own watch's read closes it at its end.
    fn readErr(ch: *Child, at_end: enum { close_at_end, keep_open }) void {
        const fd = ch.err orelse return;
        var buf: [256]u8 = undefined;
        while (true) {
            const n = os.read(fd, &buf) catch |err| switch (err) {
                error.WouldBlock => return,
                else => 0,
            };
            if (n == 0) {
                if (at_end == .keep_open) return;
                os.close(fd);
                ch.err = null;
                ch.err_watch = 0;
                return;
            }
            for (buf[0..n]) |byte| {
                if (byte == '\n') {
                    if (ch.err_line > 0) ch.err_len = ch.err_line;
                    ch.err_line = 0;
                    continue;
                }
                if (ch.err_line == 0) ch.err_len = 0;
                if (ch.err_line < ch.err_tail.len) ch.err_tail[ch.err_line] = byte;
                ch.err_line = @min(ch.err_line + 1, ch.err_tail.len);
                ch.err_len = ch.err_line;
            }
        }
    }

    /// The live child forwarding target for this host and session, listening
    /// or still starting: a second ask reuses it (rex doesn't).
    pub fn findTarget(self: *const Forwards, host: []const u8, session: api.SessionId, target: []const u8) ?usize {
        for (self.children.items, 0..) |ch, i| {
            if (ch.stopped or ch.out == null) continue;
            if (ch.session.eql(session) and std.mem.eql(u8, ch.host, host) and serves(ch.target, target)) return i;
        }
        return null;
    }

    pub fn findPid(self: *const Forwards, pid: i32) ?usize {
        for (self.children.items, 0..) |ch, i| if (ch.pid == pid) return i;
        return null;
    }

    /// The first child still starting past its time, which the caller
    /// stops with a failure, or none.
    pub fn late(self: *const Forwards, now_ms: u64) ?usize {
        for (self.children.items, 0..) |ch, i| {
            if (ch.port == null and !ch.stopped and ch.out != null and now_ms >= ch.started_ms + listen_within_ms) return i;
        }
        return null;
    }

    pub fn nextDeadline(self: *const Forwards) ?u64 {
        var next: ?u64 = null;
        for (self.children.items) |ch| if (ch.port == null and !ch.stopped and ch.out != null) {
            const at = ch.started_ms + listen_within_ms;
            next = if (next) |n| @min(n, at) else at;
        };
        return next;
    }

    pub fn findPort(self: *const Forwards, host: []const u8, session: api.SessionId, port: u16) ?usize {
        for (self.children.items, 0..) |ch, i| {
            if (ch.port == port and ch.session.eql(session) and std.mem.eql(u8, ch.host, host)) return i;
        }
        return null;
    }

    /// SIGTERM: the child closes its blocks and exits; reap collects it.
    pub fn stop(self: *Forwards, i: usize) void {
        self.children.items[i].stopped = true;
        _ = linux.kill(self.children.items[i].pid, .TERM);
    }

    /// Collects the children that have exited and whose stdout and stderr
    /// have ended.
    pub fn reap(self: *Forwards) void {
        var i: usize = 0;
        while (i < self.children.items.len) {
            if (self.children.items[i].out != null or self.children.items[i].err != null) {
                i += 1;
                continue;
            }
            var status: i32 = 0;
            const rc = linux.waitpid(self.children.items[i].pid, &status, linux.W.NOHANG);
            if (linux.errno(rc) == .SUCCESS and rc == 0) {
                i += 1;
                continue;
            }
            const ch = self.children.swapRemove(i);
            self.alloc.free(ch.host);
            self.alloc.free(ch.target);
            if (ch.open_url) |u| self.alloc.free(u);
        }
    }

    pub fn stopHost(self: *Forwards, host: []const u8) void {
        for (self.children.items, 0..) |ch, i| if (std.mem.eql(u8, ch.host, host)) self.stop(i);
    }

    pub fn stopAll(self: *Forwards) void {
        for (self.children.items, 0..) |_, i| self.stop(i);
    }
};

fn serves(child: []const u8, asked: []const u8) bool {
    if (std.mem.eql(u8, child, asked)) return true;
    return std.mem.eql(u8, localhostPort(child) orelse return false, localhostPort(asked) orelse return false);
}

fn localhostPort(target: []const u8) ?[]const u8 {
    for ([_][]const u8{ "localhost:", "http://localhost:", "http://127.0.0.1:" }) |lead| {
        if (std.mem.cutPrefix(u8, target, lead)) |port| return port;
    }
    return null;
}

/// The port a URL that `rex forward open` printed listens on: the digits
/// after the last ':' of its authority.
pub fn listenPort(line: []const u8) ?u16 {
    const start = (std.mem.indexOf(u8, line, "://") orelse return null) + 3;
    const end = std.mem.indexOfAnyPos(u8, line, start, "/?#") orelse line.len;
    const authority = line[start..end];
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':') orelse return null;
    if (std.mem.indexOfScalar(u8, authority[colon..], ']') != null) return null;
    return std.fmt.parseInt(u16, authority[colon + 1 ..], 10) catch null;
}

test "read says whether the fd it was given is still open, and a closed fd's watch is forgotten" {
    const out_pipe = try os.pipe2(.{ .NONBLOCK = true });
    const err_pipe = try os.pipe2(.{ .NONBLOCK = true });
    var host = "box".*;
    var target = "localhost:80".*;
    var fwd: Forwards = .{ .alloc = std.testing.allocator };
    defer fwd.children.deinit(std.testing.allocator);
    try fwd.children.append(std.testing.allocator, .{ .pid = 1, .host = &host, .session = api.testId(api.SessionId, 1), .target = &target, .listen = 80, .out = out_pipe[0], .err = err_pipe[0], .out_watch = 7, .err_watch = 8, .started_ms = 0 });
    os.close(out_pipe[1]);
    const ended = fwd.read(0, out_pipe[0]);
    try std.testing.expectEqual(@as(?Event, .{ .ended = null }), ended.event);
    try std.testing.expect(!ended.open);
    try std.testing.expectEqual(@as(c_uint, 0), fwd.children.items[0].out_watch);
    const quiet = fwd.read(0, err_pipe[0]);
    try std.testing.expect(quiet.open);
    try std.testing.expectEqual(@as(c_uint, 8), fwd.children.items[0].err_watch);
    os.close(err_pipe[1]);
    const closed = fwd.read(0, err_pipe[0]);
    try std.testing.expect(!closed.open);
    try std.testing.expectEqual(@as(c_uint, 0), fwd.children.items[0].err_watch);
}

test "listenPort reads the port from the URL a forward prints; a target's live child is reused, and one starting past its time is late" {
    try std.testing.expectEqual(@as(?u16, 42239), listenPort("http://localhost:42239/a/b?q=1#f"));
    try std.testing.expectEqual(@as(?u16, 42705), listenPort("http://localhost:42705"));
    try std.testing.expectEqual(@as(?u16, 8080), listenPort("http://[::1]:8080"));
    try std.testing.expectEqual(@as(?u16, null), listenPort("http://[::1]"));
    try std.testing.expectEqual(@as(?u16, null), listenPort("garbage"));

    const s = api.testId(api.SessionId, 1);
    var host = "box".*;
    var t1 = "http://localhost:3000".*;
    var t2 = "localhost:8080".*;
    var fwd: Forwards = .{ .alloc = std.testing.allocator };
    defer fwd.children.deinit(std.testing.allocator);
    try fwd.children.appendSlice(std.testing.allocator, &.{
        .{ .pid = 1, .host = &host, .session = s, .target = &t1, .listen = 3000, .out = 10, .err = 11, .started_ms = 1000 },
        .{ .pid = 2, .host = &host, .session = s, .target = &t2, .listen = 8080, .out = 12, .err = 13, .started_ms = 5000, .port = 42705 },
    });
    var t3 = "http://127.0.0.1:5173".*;
    var t4 = "http://127.0.0.2:5174".*;
    var t5 = "https://localhost:5175".*;
    try fwd.children.appendSlice(std.testing.allocator, &.{
        .{ .pid = 3, .host = &host, .session = s, .target = &t3, .listen = 5173, .out = 14, .err = 15, .started_ms = 5000, .port = 5173 },
        .{ .pid = 4, .host = &host, .session = s, .target = &t4, .listen = 5174, .out = 16, .err = 17, .started_ms = 5000, .port = 5174 },
        .{ .pid = 5, .host = &host, .session = s, .target = &t5, .listen = 5175, .out = 18, .err = 19, .started_ms = 5000, .port = 5175 },
    });
    const Typed = struct { target: []const u8, child: ?usize };
    for ([_]Typed{
        .{ .target = "localhost:3000", .child = 0 },
        .{ .target = "localhost:5173", .child = 2 },
        .{ .target = "localhost:300", .child = null },
        .{ .target = "db:3000", .child = null },
        .{ .target = "localhost:5174", .child = null },
        .{ .target = "localhost:5175", .child = null },
        .{ .target = "http://localhost:8080", .child = 1 },
        .{ .target = "https://localhost:8080", .child = null },
    }) |typed| {
        errdefer std.debug.print("{s}\n", .{typed.target});
        try std.testing.expectEqual(typed.child, fwd.findTarget("box", s, typed.target));
    }
    try std.testing.expectEqual(@as(?usize, 0), fwd.findTarget("box", s, "http://localhost:3000"));
    try std.testing.expectEqual(@as(?usize, 1), fwd.findTarget("box", s, "localhost:8080"));
    try std.testing.expectEqual(@as(?usize, null), fwd.findTarget("far", s, "localhost:8080"));
    try std.testing.expectEqual(@as(?usize, 1), fwd.childOf(13));
    // Only the starting child has a deadline; it is late at 30 s, not before.
    try std.testing.expectEqual(@as(?u64, 1000 + listen_within_ms), fwd.nextDeadline());
    try std.testing.expectEqual(@as(?usize, null), fwd.late(1000 + listen_within_ms - 1));
    try std.testing.expectEqual(@as(?usize, 0), fwd.late(1000 + listen_within_ms));
    fwd.children.items[0].stopped = true;
    try std.testing.expectEqual(@as(?usize, null), fwd.findTarget("box", s, "http://localhost:3000"));
    try std.testing.expectEqual(@as(?usize, null), fwd.late(std.math.maxInt(u32)));
    try std.testing.expectEqual(@as(?u64, null), fwd.nextDeadline());
}
