//! An ssh:// host's tunnel: this computer's `rex __internal ssh-tunnel`, run for one connection attempt, or kept across dropped links once the person has signed in through it, and read until the unix socket it serves is ready, the logins and questions it waits on meanwhile and the clock they stop, the sockets of the tunnels open now, which each dial of the host and each forward looks up, the stopped forwards a tunnel's close waits for, and the ssh agent the person chose, which the helper is given.
const std = @import("std");
const linux = std.os.linux;
const os = @import("../os.zig");
const log = @import("../log.zig");
const Thread = @import("thread.zig").Thread;
const endpoint = @import("endpoint.zig");
const Forwards = @import("forward.zig").Forwards;
const api = @import("api.zig");
const Guarded = @import("../guarded.zig").Guarded;

const max_line_bytes = 16 * 1024;
const close_within_ms = 1000;
const wait_limit_ms = 10 * std.time.ms_per_min;
pub const max_answer_bytes = 1000;
const max_id_bytes = 64;

pub const Socket = [endpoint.max_socket_path_bytes]u8;

const Live = struct { pid: linux.pid_t, address: []const u8, socket: Socket, socket_len: usize, closes_after: std.ArrayList(linux.pid_t) = .empty };

var live: Guarded(std.ArrayList(Live)) = .{ .value = .empty };

pub fn socketOf(address: []const u8, socket: *Socket) error{SshFailed}![]const u8 {
    defer live.unlock();
    for (live.lock().items) |held| if (std.mem.eql(u8, held.address, address)) {
        socket.* = held.socket;
        return socket[0..held.socket_len];
    };
    return error.SshFailed;
}

fn join(tunnel: *const Tunnel) !void {
    defer live.unlock();
    try live.lock().append(std.heap.page_allocator, .{ .pid = tunnel.pid, .address = tunnel.address, .socket = tunnel.socket, .socket_len = tunnel.socket_len });
}

pub fn closeAfter(socket: []const u8, child: linux.pid_t) void {
    defer live.unlock();
    for (live.lock().items) |*held| if (std.mem.eql(u8, held.socket[0..held.socket_len], socket)) held.closes_after.append(std.heap.page_allocator, child) catch {};
}

fn leave(pid: linux.pid_t) std.ArrayList(linux.pid_t) {
    defer live.unlock();
    const held = live.lock();
    for (held.items, 0..) |one, i| if (one.pid == pid) return held.swapRemove(i).closes_after;
    return .empty;
}

const Agent = struct { path: [endpoint.max_socket_path_bytes]u8 = undefined, len: usize = 0 };

var agent: Guarded(Agent) = .{ .value = .{} };

pub fn useAgent(path: []const u8) void {
    defer agent.unlock();
    const held = agent.lock();
    held.len = @min(path.len, held.path.len);
    @memcpy(held.path[0..held.len], path[0..held.len]);
}

pub fn agentSocket(a: std.mem.Allocator) !?[:0]u8 {
    defer agent.unlock();
    const held = agent.lock();
    if (held.len == 0) return null;
    return try os.expandHome(a, held.path[0..held.len]);
}

fn environment(a: std.mem.Allocator) ![*:null]const ?[*:0]const u8 {
    const own = std.mem.span(std.c.environ);
    const socket = try agentSocket(a) orelse return own.ptr;
    var env = try (std.process.Environ{ .block = .{ .slice = own } }).createMap(a);
    try env.put("SSH_AUTH_SOCK", socket);
    return (try env.createPosixBlock(a, .{})).slice.ptr;
}

pub const Tunnel = struct {
    pid: linux.pid_t,
    in: c_int,
    out: c_int,
    address: []const u8,
    state: enum { opening, ready, reconnecting, ended } = .opening,
    down_for: anyerror = error.SshUnreachable,
    stalled: bool = false,
    secret_given: bool = false,
    socket_forwarded: bool = false,
    socket: Socket = undefined,
    socket_len: usize = 0,
    said: [max_line_bytes]u8 = undefined,
    said_len: usize = 0,

    pub fn outlivesLink(self: *const Tunnel) bool {
        return self.secret_given and self.socket_forwarded and self.state != .ended;
    }

    pub fn close(self: *const Tunnel) void {
        self.closeWithin(close_within_ms);
    }

    fn closeWithin(self: *const Tunnel, limit_ms: i64) void {
        var children = leave(self.pid);
        defer children.deinit(std.heap.page_allocator);
        const children_by = os.now() + limit_ms;
        for (children.items) |child| awaitExit(child, children_by);
        os.close(self.in);
        if (!endsWithin(self.out, limit_ms)) _ = linux.kill(self.pid, .KILL);
        os.close(self.out);
        var status: i32 = undefined;
        _ = linux.waitpid(self.pid, &status, 0);
    }

    pub fn awaitReady(self: *Tunnel, a: std.mem.Allocator, thread: *const Thread, attempt: *Attempt, asker: anytype) !void {
        while (true) {
            while (std.mem.indexOfScalar(u8, self.said[0..self.said_len], '\n')) |end| {
                heard(a, self, self.said[0..end], attempt, asker) catch |err| return self.ended(err);
                std.mem.copyForwards(u8, &self.said, self.said[end + 1 .. self.said_len]);
                self.said_len -= end + 1;
                if (self.state != .ready) continue;
                attempt.lost = null;
                return;
            }
            const left = if (self.state == .ready) 0 else attempt.deadline() - os.now();
            if (left <= 0 and self.state != .ready) {
                if (self.state != .reconnecting or attempt.waits()) return attempt.failed(error.DialTimedOut);
                attempt.sshRestarts();
                return self.down_for;
            }
            var fds = [_]std.posix.pollfd{
                .{ .fd = self.out, .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = thread.ends[0], .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = try os.wait(&fds, std.math.lossyCast(i32, left));
            if (fds[1].revents != 0) return attempt.failed(error.Stopping);
            if (fds[2].revents != 0) {
                os.drain(thread.pipe);
                try self.reply(attempt, asker);
            }
            if (fds[0].revents != 0) {
                const n = os.read(self.out, self.said[self.said_len..]) catch |err| return self.ended(err);
                if (n == 0) return self.ended(attempt.failed(error.SshFailed));
                self.said_len += n;
            } else if (self.state == .ready) {
                if (!self.stalled) return;
                self.reconnecting(error.DialTimedOut);
                endChildren(self.pid);
            }
        }
    }

    fn reply(self: *Tunnel, attempt: *Attempt, asker: anytype) !void {
        const asked = if (attempt.question) |*held| held else return;
        var buf: [6 * (max_answer_bytes + max_id_bytes) + 64]u8 = undefined;
        defer std.crypto.secureZero(u8, &buf);
        var out: std.Io.Writer = .fixed(&buf);
        const given = try asker.reply(asked.idText(), &out) orelse return;
        asked.late = given == .answered_late;
        if (!asked.confirms) self.secret_given = true;
        attempt.questionEnded(os.now(), true);
        os.writeAll(self.in, out.buffered()) catch {};
    }

    fn ready(self: *Tunnel, mode: []const u8) !void {
        if (self.state != .ready) try join(self);
        self.state = .ready;
        self.socket_forwarded = std.mem.eql(u8, mode, "forward");
    }

    fn reconnecting(self: *Tunnel, down_for: anyerror) void {
        var children = leave(self.pid);
        children.deinit(std.heap.page_allocator);
        self.state = .reconnecting;
        self.down_for = down_for;
        self.stalled = false;
    }

    fn ended(self: *Tunnel, err: anyerror) anyerror {
        self.state = .ended;
        return err;
    }
};

fn endChildren(parent: linux.pid_t) void {
    var path: [64]u8 = undefined;
    var threads = std.Io.Dir.cwd().openDir(os.io(), std.fmt.bufPrint(&path, "/proc/{d}/task", .{parent}) catch return, .{ .iterate = true }) catch return;
    defer threads.close(os.io());
    var each = threads.iterate();
    while (each.next(os.io()) catch return) |thread| {
        var text: [4096]u8 = undefined;
        const children = os.readHead(std.fmt.bufPrint(&path, "/proc/{d}/task/{s}/children", .{ parent, thread.name }) catch continue, &text) orelse continue;
        var pids = std.mem.tokenizeScalar(u8, children, ' ');
        while (pids.next()) |pid| endChild(parent, std.fmt.parseInt(linux.pid_t, pid, 10) catch continue);
    }
}

fn endChild(parent: linux.pid_t, child: linux.pid_t) void {
    const held = holdProcess(child) orelse return;
    defer os.close(held);
    if (parentOf(child) == parent) _ = linux.pidfd_send_signal(held, .TERM, null, 0);
}

fn parentOf(pid: linux.pid_t) ?linux.pid_t {
    var path: [32]u8 = undefined;
    var text: [512]u8 = undefined;
    const stat = os.readHead(std.fmt.bufPrint(&path, "/proc/{d}/stat", .{pid}) catch return null, &text) orelse return null;
    var fields = std.mem.tokenizeScalar(u8, stat[(std.mem.lastIndexOfScalar(u8, stat, ')') orelse return null) + 1 ..], ' ');
    _ = fields.next();
    return std.fmt.parseInt(linux.pid_t, fields.next() orelse return null, 10) catch null;
}

pub fn holdProcess(pid: linux.pid_t) ?c_int {
    const rc = linux.pidfd_open(pid, 0);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else null;
}

pub const Login = struct { started: bool, text: []u8 };
pub const Why = enum { first, wrong_answer, timed_out, dropped };
pub const Question = struct { confirms: bool, why: Why, text: []u8 };
pub const Reply = enum { answered, answered_late };

pub const Asked = struct {
    id: [max_id_bytes]u8 = @splat(0),
    id_len: usize,
    pid: i64,
    text_hash: u64,
    confirms: bool,
    late: bool = false,

    fn idText(self: *const Asked) []const u8 {
        return self.id[0..self.id_len];
    }
};

pub const Attempt = struct {
    until_ms: i64,
    since_ms: ?i64 = null,
    held_ms: i64 = 0,
    login_waits: bool = false,
    unfinished: bool = false,
    question: ?Asked = null,
    answered: ?Asked = null,
    lost: ?Asked = null,

    fn loginStarted(self: *Attempt, now_ms: i64) void {
        self.login_waits = true;
        self.waitStarted(now_ms);
    }

    fn loginEnded(self: *Attempt, now_ms: i64, logged_in: bool) void {
        if (logged_in) self.unfinished = false;
        self.login_waits = false;
        self.waitEnded(now_ms);
    }

    fn questionAsked(self: *Attempt, now_ms: i64, asked: Asked) Why {
        self.question = asked;
        self.waitStarted(now_ms);
        if (self.answered) |last| if (last.pid == asked.pid and last.text_hash == asked.text_hash) return .wrong_answer;
        const lost = self.lost orelse return .first;
        if (lost.text_hash != asked.text_hash) return .first;
        self.lost = null;
        return if (lost.late) .timed_out else .dropped;
    }

    fn questionEnded(self: *Attempt, now_ms: i64, answered: bool) void {
        if (answered) {
            self.answered = self.question;
            self.unfinished = self.login_waits;
        }
        self.question = null;
        self.waitEnded(now_ms);
    }

    fn waitStarted(self: *Attempt, now_ms: i64) void {
        self.unfinished = true;
        if (self.since_ms == null) self.since_ms = now_ms;
    }

    fn waitEnded(self: *Attempt, now_ms: i64) void {
        if (self.waits()) return;
        const waited = now_ms - (self.since_ms orelse return);
        self.since_ms = null;
        self.held_ms += waited;
        self.until_ms +|= waited;
    }

    pub fn close(self: *Attempt, now_ms: i64) void {
        self.login_waits = false;
        self.question = null;
        self.waitEnded(now_ms);
    }

    fn sshRestarts(self: *Attempt) void {
        self.lost = self.answered orelse self.lost;
        self.answered = null;
    }

    pub fn waits(self: *const Attempt) bool {
        return self.login_waits or self.question != null;
    }

    fn deadline(self: Attempt) i64 {
        return if (self.since_ms) |since| since + wait_limit_ms - self.held_ms else self.until_ms;
    }

    fn failed(self: *Attempt, err: anyerror) anyerror {
        if (!self.unfinished and (err == error.SshUnreachable or err == error.DialTimedOut or err == error.Stopping)) self.lost = self.answered orelse self.lost;
        const refused = if (self.answered) |last| err == error.SshLogin and self.question == null and !last.confirms else false;
        if (refused) return error.SshAnswerRefused;
        return switch (err) {
            error.SshUnreachable, error.SshFailed, error.DialTimedOut, error.SshLogin => if (self.unfinished) error.SshLoginUnfinished else err,
            else => err,
        };
    }
};

pub fn open(a: std.mem.Allocator, address: []const u8, thread: *const Thread, attempt: *Attempt, asker: anytype) !Tunnel {
    var rex_buf: [4096]u8 = undefined;
    const rex = Forwards.rexPath(&rex_buf) orelse return error.SshNeedsRex;
    const address_arg = try a.dupeSentinel(u8, address, 0);
    defer a.free(address_arg);
    const argv = [_:null]?[*:0]const u8{ rex, "__internal", "ssh-tunnel", address_arg };
    var env_arena = std.heap.ArenaAllocator.init(a);
    defer env_arena.deinit();
    const child = try os.spawn(rex, &argv, .{ .pipe, .pipe, .nowhere }, try environment(env_arena.allocator()));
    var tunnel: Tunnel = .{ .pid = child.pid, .in = child.ends[0].?, .out = child.ends[1].?, .address = address };
    errdefer tunnel.close();
    try tunnel.awaitReady(a, thread, attempt, asker);
    return tunnel;
}

const Line = struct { type: []const u8, state: []const u8 = "", mode: []const u8 = "", network: []const u8 = "", socket: []const u8 = "", error_kind: []const u8 = "", id: []const u8 = "", step: []const u8 = "", result: []const u8 = "", kind: []const u8 = "", text: []const u8 = "", pid: i64 = 0, lines: []const []const u8 = &.{} };

fn heard(a: std.mem.Allocator, tunnel: *Tunnel, text: []const u8, attempt: *Attempt, asker: anytype) !void {
    const parsed = std.json.parseFromSlice(Line, a, text, .{ .ignore_unknown_fields = true }) catch return error.SshFailed;
    defer parsed.deinit();
    const line = parsed.value;
    if (std.mem.eql(u8, line.type, "exit")) {
        log.line(.nom, "ssh", "exit={f}", .{log.q(line.error_kind)});
        return attempt.failed(failureOf(line.error_kind));
    }
    if (std.mem.eql(u8, line.type, "prompt")) {
        log.line(.nom, "ssh", "question={f} kind={f}", .{ log.q(line.id), log.q(line.kind) });
        const said = try a.dupe(u8, line.text);
        if (std.mem.eql(u8, line.kind, "message")) {
            attempt.loginStarted(os.now());
            asker.login(.{ .started = true, .text = said });
            return;
        }
        errdefer a.free(said);
        if (line.id.len > max_id_bytes) return error.SshFailed;
        var asked: Asked = .{ .id_len = line.id.len, .pid = line.pid, .text_hash = std.hash.Wyhash.hash(0, line.text), .confirms = std.mem.eql(u8, line.kind, "confirm") };
        @memcpy(asked.id[0..line.id.len], line.id);
        if (tunnel.state == .reconnecting) if (attempt.answered) |last| if (last.pid != line.pid) attempt.sshRestarts();
        asker.question(.{ .confirms = asked.confirms, .why = attempt.questionAsked(os.now(), asked), .text = said });
        return;
    }
    if (std.mem.eql(u8, line.type, "done")) {
        const asked = if (attempt.question) |*held| held else return;
        if (!std.mem.eql(u8, asked.idText(), line.id)) return;
        attempt.questionEnded(os.now(), false);
        asker.question(null);
        return;
    }
    if (std.mem.eql(u8, line.type, "login_wait")) {
        log.line(.nom, "ssh", "login={f} step={f} result={f}", .{ log.q(line.id), log.q(line.step), log.q(line.result) });
        const started = std.mem.eql(u8, line.step, "started");
        if (started) attempt.loginStarted(os.now());
        if (std.mem.eql(u8, line.step, "ended")) {
            attempt.loginEnded(os.now(), std.mem.eql(u8, line.result, "logged_in"));
            asker.login(null);
        } else if (started or std.mem.eql(u8, line.step, "more")) asker.login(.{ .started = started, .text = try std.mem.join(a, "\n", line.lines) });
        return;
    }
    if (std.mem.eql(u8, line.type, "state") and tunnel.state != .opening) {
        log.line(.nom, "ssh", "state={f} why={f}", .{ log.q(line.state), log.q(line.error_kind) });
        if (std.mem.eql(u8, line.state, "ready")) return tunnel.ready(line.mode);
        const down_for = failureOf(line.error_kind);
        tunnel.reconnecting(down_for);
        return switch (down_for) {
            error.SshLogin, error.SshHostKey, error.SshNoRex => attempt.failed(down_for),
            else => {},
        };
    }
    if (!std.mem.eql(u8, line.type, "ready")) return;
    if (!std.mem.eql(u8, line.network, "unix") or line.socket.len == 0 or line.socket.len >= tunnel.socket.len) return error.SshFailed;
    @memcpy(tunnel.socket[0..line.socket.len], line.socket);
    tunnel.socket_len = line.socket.len;
    return tunnel.ready(line.mode);
}

fn failureOf(kind: []const u8) anyerror {
    const kinds = [_]struct { []const u8, anyerror }{
        .{ "connect", error.SshUnreachable },
        .{ "auth", error.SshLogin },
        .{ "host_key", error.SshHostKey },
        .{ "rex_not_found", error.SshNoRex },
        .{ "no_server", error.SshNoServer },
        .{ "timeout", error.DialTimedOut },
    };
    for (kinds) |known| if (std.mem.eql(u8, kind, known[0])) return known[1];
    return error.SshFailed;
}

fn endsWithin(out: c_int, within_ms: i64) bool {
    const deadline = os.now() + within_ms;
    var buf: [max_line_bytes]u8 = undefined;
    while (true) {
        const left = deadline - os.now();
        if (left <= 0) return false;
        var fds = [_]std.posix.pollfd{.{ .fd = out, .events = std.posix.POLL.IN, .revents = 0 }};
        _ = os.wait(&fds, @intCast(left)) catch return false;
        if (fds[0].revents == 0) continue;
        if ((os.read(out, &buf) catch return false) == 0) return true;
    }
}

fn awaitExit(child: linux.pid_t, deadline: i64) void {
    const exited = holdProcess(child) orelse return;
    defer os.close(exited);
    var fds = [_]std.posix.pollfd{.{ .fd = exited, .events = std.posix.POLL.IN, .revents = 0 }};
    while (fds[0].revents == 0) {
        const left = deadline - os.now();
        if (left <= 0) return;
        _ = os.wait(&fds, @intCast(left)) catch return;
    }
}

const testing = std.testing;
const test_log = @import("../test_log.zig");
const test_data = @import("test_data.zig");

inline fn exit(comptime kind: []const u8) []const u8 {
    return "{\"type\":\"exit\",\"reason\":\"why\\nnot\",\"error_kind\":\"" ++ kind ++ "\"}\n";
}

const Talk = struct {
    attempt: Attempt = .{ .until_ms = 0 },
    logins: std.ArrayList(u8) = .empty,
    answers: [128]u8 = undefined,
    answered: usize = 0,
    helper_gone: bool = false,
    questions: std.ArrayList(u8) = .empty,
    replies: []const Said = &.{},
    replied: usize = 0,
    thread: Thread = undefined,
    helper: c_int = -1,

    const Said = struct { text: []const u8, then: []const u8, late: bool = false, ends: bool = false };

    fn deinit(self: *Talk) void {
        self.logins.deinit(testing.allocator);
        self.questions.deinit(testing.allocator);
    }

    fn read(self: *Talk, text: []const u8, socket: *Socket) ![]const u8 {
        var helper_out: [2]c_int = undefined;
        try testing.expectEqual(@as(c_int, 0), std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM | std.posix.SOCK.NONBLOCK | std.posix.SOCK.CLOEXEC, 0, &helper_out));
        defer os.close(helper_out[0]);
        const in = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        defer os.close(in[1]);
        if (self.helper_gone) os.close(in[0]);
        defer if (!self.helper_gone) {
            self.answered = os.read(in[0], &self.answers) catch 0;
            os.close(in[0]);
        };
        self.thread = try .init();
        defer self.thread.close();
        try os.writeAll(helper_out[1], text);
        self.helper = helper_out[1];
        if (self.replies.len == 0) os.close(helper_out[1]);
        self.attempt.until_ms = os.now() + 5000;
        var tunnel: Tunnel = .{ .pid = 0, .in = in[1], .out = helper_out[0], .address = "" };
        defer _ = leave(0);
        try tunnel.awaitReady(testing.allocator, &self.thread, &self.attempt, self);
        socket.* = tunnel.socket;
        return socket[0..tunnel.socket_len];
    }

    pub fn question(self: *Talk, asked: ?Question) void {
        const said = asked orelse return self.questions.append(testing.allocator, '.') catch unreachable;
        defer testing.allocator.free(said.text);
        const why = switch (said.why) {
            .first => "",
            .wrong_answer => "again ",
            .timed_out => "late ",
            .dropped => "dropped ",
        };
        self.questions.print(testing.allocator, "{s}{s}{s}", .{ if (said.confirms) "?" else "*", why, said.text }) catch unreachable;
        if (self.replied < self.replies.len) self.thread.poke();
    }

    pub fn reply(self: *Talk, id: []const u8, out: *std.Io.Writer) !?Reply {
        if (self.replied == self.replies.len) return null;
        const said = self.replies[self.replied];
        self.replied += 1;
        try os.writeAll(self.helper, said.then);
        if (self.replied == self.replies.len) os.close(self.helper);
        if (said.ends) self.thread.end();
        try out.print("{s}={s}\n", .{ id, said.text });
        return if (said.late) .answered_late else .answered;
    }

    pub fn login(self: *Talk, heard_login: ?Login) void {
        const said = heard_login orelse return self.logins.append(testing.allocator, '.') catch unreachable;
        defer testing.allocator.free(said.text);
        self.logins.print(testing.allocator, "{s}{s}", .{ if (said.started) "!" else "+", said.text }) catch unreachable;
    }
};

fn tunnelAt(pid: linux.pid_t, address: []const u8, path: []const u8) Tunnel {
    var tunnel: Tunnel = .{ .pid = pid, .in = -1, .out = -1, .address = address, .socket_len = path.len };
    @memcpy(tunnel.socket[0..path.len], path);
    return tunnel;
}

fn readyFrom(text: []const u8, socket: *Socket) ![]const u8 {
    var talk: Talk = .{};
    defer talk.deinit();
    return talk.read(text, socket);
}

const login_started = "{\"type\":\"login_wait\",\"id\":\"1\",\"step\":\"started\",\"lines\":[\"# One.\",\"# Two: https://login.tailscale.com/a/example\"]}\n";
const login_ended = "{\"type\":\"login_wait\",\"id\":\"1\",\"step\":\"ended\",\"result\":\"logged_in\"}\n";
const login_failed = "{\"type\":\"login_wait\",\"id\":\"1\",\"step\":\"ended\",\"result\":\"failed\"}\n";

test "ssh_tunnel reads the helper's lines: the ready line's socket, past lines of other types; each exit's kind as its error; and a line too long, no line, no unix socket or an end with no kind as a failed tunnel" {
    const forward = "{\"type\":\"ready\",\"version\":1,\"network\":\"unix\",\"socket\":\"/run/x/rex/ssh/c2e7cd7b60abbda4.sock\",\"mode\":\"forward\",\"host\":\"ssh://nom-test@fwd.invalid\",\"remote_socket\":\"/run/x/rex.sock\"}\n";
    const state = "{\"type\":\"state\",\"state\":\"reconnecting\",\"mode\":\"forward\",\"reason\":\"ssh tunnel failed\",\"error_kind\":\"auth\"}\n";
    const long = "{\"type\":\"later\",\"reason\":\"" ++ @as([max_line_bytes]u8, @splat('x')) ++ "\"}\n";
    var socket: Socket = undefined;
    try testing.expectEqualStrings("/run/x/rex/ssh/c2e7cd7b60abbda4.sock", try readyFrom(forward, &socket));
    try testing.expectEqualStrings("/run/x/rex/ssh/c2e7cd7b60abbda4.sock", try readyFrom("{\"type\":\"later\",\"new\":[1]}\n" ++ state ++ forward, &socket));
    const cases = [_]struct { text: []const u8, err: anyerror }{
        .{ .text = exit("connect"), .err = error.SshUnreachable },
        .{ .text = exit("auth"), .err = error.SshLogin },
        .{ .text = exit("host_key"), .err = error.SshHostKey },
        .{ .text = exit("rex_not_found"), .err = error.SshNoRex },
        .{ .text = exit("no_server"), .err = error.SshNoServer },
        .{ .text = exit("timeout"), .err = error.DialTimedOut },
        .{ .text = exit("other"), .err = error.SshFailed },
        .{ .text = "{\"type\":\"exit\",\"reason\":\"standard input was closed\"}\n", .err = error.SshFailed },
        .{ .text = "{\"type\":\"ready\",\"network\":\"tcp\",\"socket\":\"127.0.0.1:1\"}\n", .err = error.SshFailed },
        .{ .text = "{\"type\":\"ready\",\"network\":\"unix\"}\n", .err = error.SshFailed },
        .{ .text = "{\"type\":\"ready\",\"network\":\"unix\",\"socket\":\"/" ++ @as([endpoint.max_socket_path_bytes - 1]u8, @splat('x')) ++ "\"}\n", .err = error.SshFailed },
        .{ .text = "rex: no\n" ++ forward, .err = error.SshFailed },
        .{ .text = long ++ forward, .err = error.SshFailed },
        .{ .text = "", .err = error.SshFailed },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("line case {d}\n", .{i});
        try testing.expectError(case.err, readyFrom(case.text, &socket));
    }
}

test "ssh_tunnel waits for the helper no longer than it is given, and a stop ends the wait at once" {
    const quiet = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(quiet);
    var thread: Thread = try .init();
    defer thread.close();
    var silent: Tunnel = .{ .pid = 0, .in = quiet[1], .out = quiet[0], .address = "" };
    var talk: Talk = .{};
    defer talk.deinit();
    talk.attempt = .{ .until_ms = os.now() + 50 };
    try testing.expectError(error.DialTimedOut, silent.awaitReady(testing.allocator, &thread, &talk.attempt, &talk));
    talk.attempt = .{ .until_ms = os.now() + 50, .since_ms = os.now() - wait_limit_ms, .login_waits = true, .unfinished = true };
    try testing.expectError(error.SshLoginUnfinished, silent.awaitReady(testing.allocator, &thread, &talk.attempt, &talk));
    const gone = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.close(gone[0]);
    os.close(gone[1]);
    talk.attempt = .{ .until_ms = os.now() + 5000 };
    var ended: Tunnel = .{ .pid = 0, .in = quiet[1], .out = gone[0], .address = "" };
    try testing.expectError(error.SshFailed, ended.awaitReady(testing.allocator, &thread, &talk.attempt, &talk));
    thread.end();
    talk.attempt = .{ .until_ms = os.now() + 60_000 };
    try testing.expectError(error.Stopping, silent.awaitReady(testing.allocator, &thread, &talk.attempt, &talk));
}

test "ssh_tunnel hears a login ssh waits on: its text, its later text and its end; a login that waited and then is refused, loses its connection, times out or fails without a reason is unfinished, but not once it logged in, nor for a host key; nom.log keeps the login's steps and the exit's kind, and none of ssh's text" {
    var out: test_log.Collect = .{};
    defer out.deinit();
    log.global.output = out.output();
    defer log.global.output = .{};
    const ready = "{\"type\":\"ready\",\"network\":\"unix\",\"socket\":\"/run/x.sock\"}\n";
    const more = "{\"type\":\"login_wait\",\"id\":\"1\",\"step\":\"more\",\"lines\":[\"# Three.\"]}\n";
    const refused = "{\"type\":\"exit\",\"reason\":\"ssh authentication failed (studio): Permission denied\\nssh printed:\\nhttps://login.tailscale.com/a/example\",\"error_kind\":\"auth\"}\n";
    const dropped = exit("connect");
    const heard_login = "!# One.\n# Two: https://login.tailscale.com/a/example";
    var socket: Socket = undefined;
    const cases = [_]struct { text: []const u8, err: ?anyerror = null, logins: []const u8 = "" }{
        .{ .text = login_started ++ more ++ login_ended ++ ready, .logins = "!# One.\n# Two: https://login.tailscale.com/a/example+# Three.." },
        .{ .text = login_started ++ refused, .err = error.SshLoginUnfinished, .logins = heard_login },
        .{ .text = login_started ++ login_failed ++ refused, .err = error.SshLoginUnfinished, .logins = heard_login ++ "." },
        .{ .text = login_started ++ login_failed ++ dropped, .err = error.SshLoginUnfinished, .logins = heard_login ++ "." },
        .{ .text = login_started ++ dropped, .err = error.SshLoginUnfinished, .logins = heard_login },
        .{ .text = login_started ++ login_ended ++ dropped, .err = error.SshUnreachable, .logins = heard_login ++ "." },
        .{ .text = login_started ++ login_failed ++ exit("other"), .err = error.SshLoginUnfinished, .logins = heard_login ++ "." },
        .{ .text = login_started ++ login_failed ++ exit("timeout"), .err = error.SshLoginUnfinished, .logins = heard_login ++ "." },
        .{ .text = login_started, .err = error.SshLoginUnfinished, .logins = heard_login },
        .{ .text = login_started ++ login_failed ++ exit("host_key"), .err = error.SshHostKey, .logins = heard_login ++ "." },
        .{ .text = login_started ++ login_ended ++ exit("other"), .err = error.SshFailed, .logins = heard_login ++ "." },
    };
    {
        try log.global.start();
        defer log.global.close();
        for (cases, 0..) |case, i| {
            errdefer std.debug.print("login case {d}\n", .{i});
            var talk: Talk = .{};
            defer talk.deinit();
            const got = talk.read(case.text, &socket);
            if (case.err) |err| try testing.expectError(err, got) else try testing.expectEqualStrings("/run/x.sock", try got);
            try testing.expectEqualStrings(case.logins, talk.logins.items);
        }
    }
    try testing.expect(std.mem.indexOf(u8, out.got.items, "step=started") != null);
    try testing.expect(std.mem.indexOf(u8, out.got.items, "exit=auth") != null);
    for ([_][]const u8{ "example", "One.", "Permission denied" }) |said| {
        errdefer std.debug.print("nom.log has {s}\n", .{said});
        try testing.expect(std.mem.indexOf(u8, out.got.items, said) == null);
    }

    const long = "{\"type\":\"login_wait\",\"step\":\"started\",\"lines\":[\"" ++ @as([12_000]u8, @splat('x')) ++ "\"]}\n";
    try testing.expectEqualStrings("/run/x.sock", try readyFrom(long ++ ready, &socket));
}

test "ssh_tunnel hears ssh's questions: each kind, a withdrawn one's end, and one asked again by the same ssh after an answer; an answer goes to the helper once, a helper already gone included; a refusal after an answer says so, but not after a host key's, and an unanswered question's end is unfinished; after an answer whose attempt then can't connect, runs out of time or is ended by nom, the same text asked by the next attempt says that the login timed out if the answer was late, else that the connection dropped, but not after a refusal or a question ssh asked since, and a tunnel that comes up forgets it; a message is a login's text, which its own end leaves; nom.log has no question or answer" {
    var out: test_log.Collect = .{};
    defer out.deinit();
    log.global.output = out.output();
    defer log.global.output = .{};
    const ready = "{\"type\":\"ready\",\"network\":\"unix\",\"socket\":\"/run/x.sock\"}\n";
    const first = "{\"type\":\"prompt\",\"id\":\"7\",\"kind\":\"secret\",\"text\":\"word:\",\"pid\":3}\n";
    const second = "{\"type\":\"prompt\",\"id\":\"8\",\"kind\":\"secret\",\"text\":\"word:\",\"pid\":3}\n";
    const other_ssh = "{\"type\":\"prompt\",\"id\":\"8\",\"kind\":\"secret\",\"text\":\"word:\",\"pid\":4}\n";
    const code = "{\"type\":\"prompt\",\"id\":\"8\",\"kind\":\"secret\",\"text\":\"code:\",\"pid\":3}\n";
    const trust = "{\"type\":\"prompt\",\"id\":\"7\",\"kind\":\"confirm\",\"text\":\"trust?\",\"pid\":3}\n";
    const touch = "{\"type\":\"prompt\",\"id\":\"9\",\"kind\":\"message\",\"text\":\"touch it\",\"pid\":3}\n";
    const touched = "{\"type\":\"done\",\"id\":\"9\",\"reason\":\"answered\"}\n";
    const withdrawn = "{\"type\":\"done\",\"id\":\"7\",\"reason\":\"withdrawn\"}\n";
    const answered = "{\"type\":\"done\",\"id\":\"7\",\"reason\":\"answered\"}\n";
    const refused = exit("auth");
    const Lost = struct { text: []const u8, late: bool = false };
    const cases = [_]struct { text: []const u8, replies: []const Talk.Said = &.{}, err: ?anyerror = null, questions: []const u8 = "", logins: []const u8 = "", sent: []const u8 = "", helper_gone: bool = false, lost: ?Lost = null, then_lost: ?Lost = null }{
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("connect"), .late = true }}, .err = error.SshUnreachable, .questions = "*word:", .sent = "7=aaa\n", .then_lost = .{ .text = "word:", .late = true } },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = refused, .late = true }}, .err = error.SshAnswerRefused, .questions = "*word:", .sent = "7=aaa\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = answered ++ second, .late = true }, .{ .text = "bbb", .then = exit("connect") } }, .err = error.SshUnreachable, .questions = "*word:*again word:", .sent = "7=aaa\n8=bbb\n", .then_lost = .{ .text = "word:" } },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ code ++ exit("connect"), .late = true }}, .err = error.SshLoginUnfinished, .questions = "*word:*code:", .sent = "7=aaa\n" },
        .{ .text = first, .lost = .{ .text = "word:", .late = true }, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*late word:", .sent = "7=aaa\n" },
        .{ .text = first, .lost = .{ .text = "word:", .late = true }, .replies = &.{ .{ .text = "aaa", .then = answered ++ second }, .{ .text = "bbb", .then = ready } }, .questions = "*late word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = exit("connect"), .lost = .{ .text = "word:", .late = true }, .err = error.SshUnreachable, .then_lost = .{ .text = "word:", .late = true } },
        .{ .text = first ++ exit("connect"), .lost = .{ .text = "word:", .late = true }, .err = error.SshLoginUnfinished, .questions = "*late word:" },
        .{ .text = code ++ exit("connect"), .lost = .{ .text = "word:", .late = true }, .err = error.SshLoginUnfinished, .questions = "*code:", .then_lost = .{ .text = "word:", .late = true } },
        .{ .text = ready, .lost = .{ .text = "word:", .late = true } },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*word:", .sent = "7=aaa\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*word:", .helper_gone = true },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = answered ++ second }, .{ .text = "bbb", .then = refused } }, .err = error.SshAnswerRefused, .questions = "*word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = other_ssh }, .{ .text = "bbb", .then = ready } }, .questions = "*word:*word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = code }, .{ .text = "bbb", .then = ready } }, .questions = "*word:*code:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = "", .ends = true }}, .err = error.Stopping, .questions = "*word:", .sent = "7=aaa\n", .then_lost = .{ .text = "word:" } },
        .{ .text = first, .lost = .{ .text = "word:" }, .replies = &.{ .{ .text = "aaa", .then = answered ++ second }, .{ .text = "bbb", .then = refused } }, .err = error.SshAnswerRefused, .questions = "*dropped word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .lost = .{ .text = "word:" }, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*dropped word:", .sent = "7=aaa\n" },
        .{ .text = trust, .replies = &.{.{ .text = "yes", .then = refused }}, .err = error.SshLogin, .questions = "?trust?", .sent = "7=yes\n" },
        .{ .text = trust, .replies = &.{.{ .text = "yes", .then = exit("host_key") }}, .err = error.SshHostKey, .questions = "?trust?", .sent = "7=yes\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("connect") }}, .err = error.SshUnreachable, .questions = "*word:", .sent = "7=aaa\n", .then_lost = .{ .text = "word:" } },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("timeout") }}, .err = error.DialTimedOut, .questions = "*word:", .sent = "7=aaa\n", .then_lost = .{ .text = "word:" } },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("timeout"), .late = true }}, .err = error.DialTimedOut, .questions = "*word:", .sent = "7=aaa\n", .then_lost = .{ .text = "word:", .late = true } },
        .{ .text = first ++ refused, .err = error.SshLoginUnfinished, .questions = "*word:" },
        .{ .text = first ++ withdrawn ++ exit("connect"), .err = error.SshLoginUnfinished, .questions = "*word:." },
        .{ .text = first ++ touched ++ exit("connect"), .err = error.SshLoginUnfinished, .questions = "*word:" },
        .{ .text = touch ++ touched ++ ready, .logins = "!touch it" },
    };
    {
        try log.global.start();
        defer log.global.close();
        for (cases, 0..) |case, i| {
            errdefer std.debug.print("question case {d}\n", .{i});
            var talk: Talk = .{ .helper_gone = case.helper_gone, .replies = case.replies };
            defer talk.deinit();
            if (case.lost) |lost| talk.attempt.lost = .{ .id_len = 0, .pid = 0, .text_hash = std.hash.Wyhash.hash(0, lost.text), .confirms = false, .late = lost.late };
            var socket: Socket = undefined;
            const got = talk.read(case.text, &socket);
            if (case.err) |err| try testing.expectError(err, got) else try testing.expectEqualStrings("/run/x.sock", try got);
            try testing.expectEqualStrings(case.questions, talk.questions.items);
            try testing.expectEqualStrings(case.logins, talk.logins.items);
            try testing.expectEqualStrings(case.sent, talk.answers[0..talk.answered]);
            try testing.expectEqual(if (case.then_lost) |lost| std.hash.Wyhash.hash(0, lost.text) else null, if (talk.attempt.lost) |held| held.text_hash else null);
            if (case.then_lost) |lost| try testing.expectEqual(lost.late, talk.attempt.lost.?.late);
        }
    }
    try testing.expect(std.mem.indexOf(u8, out.got.items, "kind=secret") != null);
    for ([_][]const u8{ "word:", "trust?", "touch it", "aaa", "bbb" }) |said| {
        errdefer std.debug.print("nom.log has {s}\n", .{said});
        try testing.expect(std.mem.indexOf(u8, out.got.items, said) == null);
    }
}

test "ssh_tunnel's clock stops while a login or a question waits, which have ten minutes in all, over every one of the attempt" {
    const min = std.time.ms_per_min;
    var attempt: Attempt = .{ .until_ms = 30_000 };
    try testing.expectEqual(@as(i64, 30_000), attempt.deadline());
    attempt.loginStarted(10_000);
    try testing.expectEqual(@as(i64, 10_000 + 10 * min), attempt.deadline());
    try testing.expectEqual(error.SshLoginUnfinished, attempt.failed(error.DialTimedOut));
    attempt.loginStarted(20_000);
    try testing.expectEqual(@as(i64, 10_000 + 10 * min), attempt.deadline());
    attempt.loginEnded(10_000 + 4 * min, true);
    try testing.expectEqual(@as(i64, 30_000 + 4 * min), attempt.deadline());
    try testing.expectEqual(error.DialTimedOut, attempt.failed(error.DialTimedOut));
    attempt.loginStarted(20_000 + 4 * min);
    try testing.expectEqual(@as(i64, 20_000 + 10 * min), attempt.deadline());
    attempt.loginEnded(20_000 + 5 * min, false);
    try testing.expectEqual(error.SshLoginUnfinished, attempt.failed(error.DialTimedOut));
    try testing.expectEqual(@as(i64, 5 * min), attempt.held_ms);
    try testing.expectEqual(@as(i64, 30_000 + 5 * min), attempt.deadline());
    const asked: Asked = .{ .id_len = 0, .pid = 3, .text_hash = 1, .confirms = false };
    try testing.expectEqual(Why.first, attempt.questionAsked(20_000 + 5 * min, asked));
    try testing.expectEqual(@as(i64, 20_000 + 10 * min), attempt.deadline());
    attempt.loginStarted(20_000 + 6 * min);
    attempt.questionEnded(20_000 + 6 * min, true);
    try testing.expectEqual(@as(i64, 20_000 + 10 * min), attempt.deadline());
    attempt.loginEnded(20_000 + 7 * min, true);
    try testing.expectEqual(@as(i64, 30_000 + 7 * min), attempt.deadline());
    try testing.expectEqual(error.DialTimedOut, attempt.failed(error.DialTimedOut));
}

test "ssh_tunnel socketOf: a tunnel that closes takes only its own socket, another to the same address staying, and one with none open has none" {
    const address = "ssh://me@twice.invalid";
    var buf: Socket = undefined;
    for ([_]linux.pid_t{ -11, -12 }, [_][]const u8{ "/run/first.sock", "/run/second.sock" }) |pid, path| {
        try join(&tunnelAt(pid, address, path));
    }
    _ = leave(-11);
    try testing.expectEqualStrings("/run/second.sock", try socketOf(address, &buf));
    try testing.expectError(error.SshFailed, socketOf("ssh://me@other.invalid", &buf));
    _ = leave(-12);
    try testing.expectError(error.SshFailed, socketOf(address, &buf));
}

test "ssh_tunnel gives its helper the chosen agent, a ~/ path from the home, and with none chosen nom's own; a forward's rex gets nom's own and the open tunnel's socket, and with none open doesn't start" {
    var fake = try test_data.FakeRex.install();
    defer fake.remove();
    const home = try testing.allocator.dupeSentinel(u8, std.mem.span(os.getenv("HOME") orelse ""), 0);
    defer testing.allocator.free(home);
    defer _ = os.c.setenv("HOME", home, 1);
    try testing.expectEqual(@as(c_int, 0), os.c.setenv("HOME", "/nom-test/home", 1));
    defer useAgent("");
    var rex_buf: [4096]u8 = undefined;
    const rex = Forwards.rexPath(&rex_buf).?;
    const literal = "/nom-test/a b's $x \"y\".sock";
    for ([_][2][]const u8{ .{ "", test_data.FakeRex.own_agent }, .{ literal, literal }, .{ "~/keys/agent.sock", "/nom-test/home/keys/agent.sock" } }) |case| {
        useAgent(case[0]);
        var given: [256]u8 = undefined;

        var thread: Thread = try .init();
        defer thread.close();
        var talk: Talk = .{};
        defer talk.deinit();
        var attempt: Attempt = .{ .until_ms = os.now() + 5000 };
        const tunnel = try open(testing.allocator, "ssh://ready.invalid", &thread, &attempt, &talk);
        defer tunnel.close();
        try testing.expectEqualStrings(case[1], try fake.takeAgent(&given));

        var forwards: Forwards = .{ .alloc = testing.allocator };
        defer forwards.children.deinit(testing.allocator);
        _ = try forwards.open(rex, "box", .{ .ssh = "ssh://ready.invalid" }, api.testId(api.SessionId, 1), "127.0.0.1:9", "127.0.0.1", 0, 0);
        const child = forwards.children.items[0];
        defer {
            var status: i32 = undefined;
            _ = linux.waitpid(child.pid, &status, 0);
            os.close(child.out.?);
            os.close(child.err.?);
            testing.allocator.free(child.host);
            testing.allocator.free(child.target);
            testing.allocator.free(child.tunnel_socket);
            testing.allocator.free(child.bind);
        }
        try testing.expect(test_log.readyWithin(child.out.?, 5000));
        var said: [256]u8 = undefined;
        try testing.expectEqualStrings("--server=unix:///nonexistent/nom-test/tunnel.sock\n", said[0..try os.read(child.out.?, &said)]);
        try testing.expectEqualStrings(test_data.FakeRex.own_agent, try fake.takeAgent(&given));
    }
    var forwards: Forwards = .{ .alloc = testing.allocator };
    try testing.expectError(error.SshFailed, forwards.open(rex, "box", .{ .ssh = "ssh://ready.invalid" }, api.testId(api.SessionId, 1), "127.0.0.1:9", "127.0.0.1", 0, 0));
    try testing.expectEqual(@as(usize, 0), forwards.children.items.len);
}

test "ssh_tunnel waits at close for a child told to stop, and no longer than its limit, then kills a helper that outlives its closed stdin; a child stopped twice is signalled once" {
    const the = struct {
        fn shell(command: [*:0]const u8, stdio: os.Stdio) !os.Child {
            return os.spawn("/bin/sh", &[_:null]?[*:0]const u8{ "sh", "-c", command }, .{ stdio, stdio, .nowhere }, std.c.environ);
        }

        fn tunnelOf(helper: os.Child, path: []const u8) !Tunnel {
            var tunnel = tunnelAt(helper.pid, "ssh://close.invalid", path);
            tunnel.in = helper.ends[0].?;
            tunnel.out = helper.ends[1].?;
            try join(&tunnel);
            return tunnel;
        }

        fn reapedNow(child: os.Child) bool {
            var status: i32 = undefined;
            return linux.waitpid(child.pid, &status, linux.W.NOHANG) != 0;
        }

        fn killAndReap(child: os.Child) void {
            _ = linux.kill(child.pid, .KILL);
            var status: i32 = undefined;
            _ = linux.waitpid(child.pid, &status, 0);
            for (child.ends) |end| if (end) |fd| os.close(fd);
        }
    };
    const closing = try the.shell("exec sleep 0.2", .nowhere);
    const waits = try the.tunnelOf(try the.shell("read -r _", .pipe), "/nom-test/waits.sock");
    closeAfter("/nom-test/waits.sock", closing.pid);
    waits.closeWithin(5000);
    try testing.expect(the.reapedNow(closing));

    const helper = try the.shell("sleep 60 & echo $!; wait $!; echo $?; read -r _", .pipe);
    defer the.killAndReap(helper);
    var child_text: [16]u8 = undefined;
    try testing.expect(test_log.readyWithin(helper.ends[1].?, 5000));
    const its_child = try std.fmt.parseInt(linux.pid_t, std.mem.trimEnd(u8, child_text[0..try os.read(helper.ends[1].?, &child_text)], "\n"), 10);
    endChild(helper.pid, linux.getpid());
    endChild(linux.getpid(), its_child);
    try testing.expectEqual(helper.pid, parentOf(its_child).?);
    endChildren(helper.pid);
    try testing.expect(test_log.readyWithin(helper.ends[1].?, 5000));
    try testing.expectEqualStrings("143\n", child_text[0..try os.read(helper.ends[1].?, &child_text)]);
    try testing.expect(!the.reapedNow(helper));

    const deaf = try the.shell("exec sleep 3", .nowhere);
    defer the.killAndReap(deaf);
    const stuck = try the.tunnelOf(try the.shell("exec sleep 3", .pipe), "/nom-test/stuck.sock");
    closeAfter("/nom-test/stuck.sock", deaf.pid);
    const t0 = os.now();
    stuck.closeWithin(50);
    try testing.expect(os.now() - t0 < 2000);

    const counting = try the.shell("trap 'echo term' TERM; echo ready; until read -r _; do :; done; echo end", .pipe);
    defer the.killAndReap(counting);
    var host = "box".*;
    var target = "localhost:9".*;
    var forwards: Forwards = .{ .alloc = testing.allocator };
    defer forwards.children.deinit(testing.allocator);
    try forwards.children.append(testing.allocator, .{ .pid = counting.pid, .host = &host, .session = api.testId(api.SessionId, 1), .target = &target, .listen = 9, .out = null, .err = null, .started_ms = 0 });
    const out = counting.ends[1].?;
    var said: [64]u8 = undefined;
    try testing.expect(test_log.readyWithin(out, 5000));
    try testing.expectEqualStrings("ready\n", said[0..try os.read(out, &said)]);
    forwards.stop(0);
    try testing.expect(test_log.readyWithin(out, 5000));
    try testing.expectEqualStrings("term\n", said[0..try os.read(out, &said)]);
    forwards.stop(0);
    try os.writeAll(counting.ends[0].?, "\n");
    awaitExit(counting.pid, os.now() + 5000);
    try testing.expectEqualStrings("end\n", said[0..try os.read(out, &said)]);
}
