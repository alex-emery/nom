//! An ssh:// host's tunnel: this computer's `rex __internal ssh-tunnel`, run for one connection attempt and read until the unix socket it serves is ready, the logins and questions it waits on meanwhile and the clock they stop, the sockets of the tunnels open now, which each dial of the host looks up, and the ssh agent the person chose, which the helper and a forward's rex are given.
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

const Live = struct { pid: linux.pid_t, address: []const u8, socket: Socket, socket_len: usize };

var live: Guarded(std.ArrayList(Live)) = .{ .value = .empty };

pub fn socketOf(address: []const u8, socket: *Socket) error{SshFailed}![]const u8 {
    defer live.unlock();
    for (live.lock().items) |held| if (std.mem.eql(u8, held.address, address)) {
        socket.* = held.socket;
        return socket[0..held.socket_len];
    };
    return error.SshFailed;
}

fn join(pid: linux.pid_t, address: []const u8, socket: Socket, socket_len: usize) !void {
    defer live.unlock();
    try live.lock().append(std.heap.page_allocator, .{ .pid = pid, .address = address, .socket = socket, .socket_len = socket_len });
}

fn leave(pid: linux.pid_t) void {
    defer live.unlock();
    const held = live.lock();
    for (held.items, 0..) |one, i| if (one.pid == pid) {
        _ = held.swapRemove(i);
        return;
    };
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

pub fn environment(a: std.mem.Allocator) ![*:null]const ?[*:0]const u8 {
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

    pub fn close(self: Tunnel) void {
        self.closeWithin(close_within_ms);
    }

    fn closeWithin(self: Tunnel, limit_ms: i64) void {
        leave(self.pid);
        os.close(self.in);
        if (!endsWithin(self.out, limit_ms)) _ = linux.kill(self.pid, .KILL);
        os.close(self.out);
        var status: i32 = undefined;
        _ = linux.waitpid(self.pid, &status, 0);
    }
};

pub const Login = struct { started: bool, text: []u8 };
pub const Why = enum { first, wrong_answer, timed_out };
pub const Question = struct { confirms: bool, why: Why, text: []u8 };
pub const Reply = enum { answered, answered_late, cancelled };

const Asked = struct {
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
    expired: ?u64 = null,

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
        if (self.expired != asked.text_hash) return .first;
        self.expired = null;
        return .timed_out;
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
        if (self.login_waits or self.question != null) return;
        const waited = now_ms - (self.since_ms orelse return);
        self.since_ms = null;
        self.held_ms += waited;
        self.until_ms += waited;
    }

    pub fn close(self: *Attempt, now_ms: i64) void {
        self.login_waits = false;
        self.question = null;
        self.waitEnded(now_ms);
    }

    fn deadline(self: Attempt) i64 {
        return if (self.since_ms) |since| since + wait_limit_ms - self.held_ms else self.until_ms;
    }

    fn failed(self: *Attempt, err: anyerror) anyerror {
        if (self.answered) |last| if (last.late and !self.unfinished and err == error.SshUnreachable) {
            self.expired = last.text_hash;
        };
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
    const tunnel: Tunnel = .{ .pid = child.pid, .in = child.ends[0].?, .out = child.ends[1].? };
    errdefer tunnel.close();
    var socket: Socket = undefined;
    const ready = try awaitReady(a, tunnel, thread, attempt, asker, &socket);
    try join(tunnel.pid, address, socket, ready.len);
    return tunnel;
}

fn awaitReady(a: std.mem.Allocator, tunnel: Tunnel, thread: *const Thread, attempt: *Attempt, asker: anytype, socket: *Socket) ![]const u8 {
    var buf: [max_line_bytes]u8 = undefined;
    var len: usize = 0;
    while (true) {
        const left = attempt.deadline() - os.now();
        if (left <= 0) return attempt.failed(error.DialTimedOut);
        var fds = [_]std.posix.pollfd{
            .{ .fd = tunnel.out, .events = std.posix.POLL.IN, .revents = 0 },
            .{ .fd = thread.ends[0], .events = std.posix.POLL.IN, .revents = 0 },
            .{ .fd = thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
        };
        _ = try os.wait(&fds, @intCast(left));
        if (fds[1].revents != 0) return error.Stopping;
        if (fds[2].revents != 0) {
            os.drain(thread.pipe);
            try reply(tunnel.in, attempt, asker);
        }
        if (fds[0].revents == 0) continue;
        const n = try os.read(tunnel.out, buf[len..]);
        if (n == 0) return attempt.failed(error.SshFailed);
        len += n;
        while (std.mem.indexOfScalar(u8, buf[0..len], '\n')) |end| {
            if (try heard(a, buf[0..end], attempt, asker, socket)) |ready| return ready;
            std.mem.copyForwards(u8, &buf, buf[end + 1 .. len]);
            len -= end + 1;
        }
    }
}

fn reply(in: c_int, attempt: *Attempt, asker: anytype) !void {
    const asked = if (attempt.question) |*held| held else return;
    var buf: [6 * (max_answer_bytes + max_id_bytes) + 64]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    var out: std.Io.Writer = .fixed(&buf);
    const given = try asker.reply(asked.idText(), &out) orelse return;
    if (given == .cancelled) return error.SshCancelled;
    asked.late = given == .answered_late;
    attempt.questionEnded(os.now(), true);
    os.writeAll(in, out.buffered()) catch {};
}

const Line = struct { type: []const u8, network: []const u8 = "", socket: []const u8 = "", error_kind: []const u8 = "", id: []const u8 = "", step: []const u8 = "", result: []const u8 = "", kind: []const u8 = "", text: []const u8 = "", pid: i64 = 0, lines: []const []const u8 = &.{} };

fn heard(a: std.mem.Allocator, text: []const u8, attempt: *Attempt, asker: anytype, socket: *Socket) !?[]const u8 {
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
            return null;
        }
        errdefer a.free(said);
        if (line.id.len > max_id_bytes) return error.SshFailed;
        var asked: Asked = .{ .id_len = line.id.len, .pid = line.pid, .text_hash = std.hash.Wyhash.hash(0, line.text), .confirms = std.mem.eql(u8, line.kind, "confirm") };
        @memcpy(asked.id[0..line.id.len], line.id);
        asker.question(.{ .confirms = asked.confirms, .why = attempt.questionAsked(os.now(), asked), .text = said });
        return null;
    }
    if (std.mem.eql(u8, line.type, "done")) {
        const asked = if (attempt.question) |*held| held else return null;
        if (!std.mem.eql(u8, asked.idText(), line.id)) return null;
        attempt.questionEnded(os.now(), false);
        asker.question(null);
        return null;
    }
    if (std.mem.eql(u8, line.type, "login_wait")) {
        log.line(.nom, "ssh", "login={f} step={f} result={f}", .{ log.q(line.id), log.q(line.step), log.q(line.result) });
        const started = std.mem.eql(u8, line.step, "started");
        if (started) attempt.loginStarted(os.now());
        if (std.mem.eql(u8, line.step, "ended")) {
            attempt.loginEnded(os.now(), std.mem.eql(u8, line.result, "logged_in"));
            asker.login(null);
        } else if (started or std.mem.eql(u8, line.step, "more")) asker.login(.{ .started = started, .text = try std.mem.join(a, "\n", line.lines) });
        return null;
    }
    if (!std.mem.eql(u8, line.type, "ready")) return null;
    if (!std.mem.eql(u8, line.network, "unix") or line.socket.len == 0 or line.socket.len >= socket.len) return error.SshFailed;
    @memcpy(socket[0..line.socket.len], line.socket);
    attempt.expired = null;
    return socket[0..line.socket.len];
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

    const Said = struct { text: ?[]const u8, then: []const u8, late: bool = false };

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
        return awaitReady(testing.allocator, .{ .pid = 0, .in = in[1], .out = helper_out[0] }, &self.thread, &self.attempt, self, socket);
    }

    pub fn question(self: *Talk, asked: ?Question) void {
        const said = asked orelse return self.questions.append(testing.allocator, '.') catch unreachable;
        defer testing.allocator.free(said.text);
        const why = switch (said.why) {
            .first => "",
            .wrong_answer => "again ",
            .timed_out => "late ",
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
        try out.print("{s}={s}\n", .{ id, said.text orelse return .cancelled });
        return if (said.late) .answered_late else .answered;
    }

    pub fn login(self: *Talk, heard_login: ?Login) void {
        const said = heard_login orelse return self.logins.append(testing.allocator, '.') catch unreachable;
        defer testing.allocator.free(said.text);
        self.logins.print(testing.allocator, "{s}{s}", .{ if (said.started) "!" else "+", said.text }) catch unreachable;
    }
};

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
    const silent: Tunnel = .{ .pid = 0, .in = quiet[1], .out = quiet[0] };
    var talk: Talk = .{};
    defer talk.deinit();
    var socket: Socket = undefined;
    talk.attempt = .{ .until_ms = os.now() + 50 };
    try testing.expectError(error.DialTimedOut, awaitReady(testing.allocator, silent, &thread, &talk.attempt, &talk, &socket));
    talk.attempt = .{ .until_ms = os.now() + 50, .since_ms = os.now() - wait_limit_ms, .login_waits = true, .unfinished = true };
    try testing.expectError(error.SshLoginUnfinished, awaitReady(testing.allocator, silent, &thread, &talk.attempt, &talk, &socket));
    const gone = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.close(gone[0]);
    os.close(gone[1]);
    talk.attempt = .{ .until_ms = os.now() + 5000 };
    try testing.expectError(error.SshFailed, awaitReady(testing.allocator, .{ .pid = 0, .in = quiet[1], .out = gone[0] }, &thread, &talk.attempt, &talk, &socket));
    thread.end();
    talk.attempt = .{ .until_ms = os.now() + 60_000 };
    try testing.expectError(error.Stopping, awaitReady(testing.allocator, silent, &thread, &talk.attempt, &talk, &socket));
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

test "ssh_tunnel hears ssh's questions: each kind, a withdrawn one's end, and one asked again by the same ssh after an answer; an answer goes to the helper once, a helper already gone included, and a cancel ends the attempt unsent; a refusal after an answer says so, but not after a host key's, and an unanswered question's end is unfinished; a late answer ssh then can't connect after is the login timing out, so the same text asked by the next attempt says so, but not after a fresh answer, a refusal, or a question ssh asked since, and a tunnel that comes up forgets it; a message is a login's text, which its own end leaves; nom.log has no question or answer" {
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
    const cases = [_]struct { text: []const u8, replies: []const Talk.Said = &.{}, err: ?anyerror = null, questions: []const u8 = "", logins: []const u8 = "", sent: []const u8 = "", helper_gone: bool = false, timed_out: ?[]const u8 = null, then_timed_out: ?[]const u8 = null }{
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("connect"), .late = true }}, .err = error.SshUnreachable, .questions = "*word:", .sent = "7=aaa\n", .then_timed_out = "word:" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = refused, .late = true }}, .err = error.SshAnswerRefused, .questions = "*word:", .sent = "7=aaa\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = answered ++ second, .late = true }, .{ .text = "bbb", .then = exit("connect") } }, .err = error.SshUnreachable, .questions = "*word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ code ++ exit("connect"), .late = true }}, .err = error.SshLoginUnfinished, .questions = "*word:*code:", .sent = "7=aaa\n" },
        .{ .text = first, .timed_out = "word:", .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*late word:", .sent = "7=aaa\n" },
        .{ .text = first, .timed_out = "word:", .replies = &.{ .{ .text = "aaa", .then = answered ++ second }, .{ .text = "bbb", .then = ready } }, .questions = "*late word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = exit("connect"), .timed_out = "word:", .err = error.SshUnreachable, .then_timed_out = "word:" },
        .{ .text = first ++ exit("connect"), .timed_out = "word:", .err = error.SshLoginUnfinished, .questions = "*late word:" },
        .{ .text = code ++ exit("connect"), .timed_out = "word:", .err = error.SshLoginUnfinished, .questions = "*code:", .then_timed_out = "word:" },
        .{ .text = ready, .timed_out = "word:" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*word:", .sent = "7=aaa\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = answered ++ ready }}, .questions = "*word:", .helper_gone = true },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = answered ++ second }, .{ .text = "bbb", .then = refused } }, .err = error.SshAnswerRefused, .questions = "*word:*again word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = other_ssh }, .{ .text = "bbb", .then = ready } }, .questions = "*word:*word:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{ .{ .text = "aaa", .then = code }, .{ .text = "bbb", .then = ready } }, .questions = "*word:*code:", .sent = "7=aaa\n8=bbb\n" },
        .{ .text = first, .replies = &.{.{ .text = null, .then = "" }}, .err = error.SshCancelled, .questions = "*word:" },
        .{ .text = trust, .replies = &.{.{ .text = "yes", .then = refused }}, .err = error.SshLogin, .questions = "?trust?", .sent = "7=yes\n" },
        .{ .text = trust, .replies = &.{.{ .text = "yes", .then = exit("host_key") }}, .err = error.SshHostKey, .questions = "?trust?", .sent = "7=yes\n" },
        .{ .text = first, .replies = &.{.{ .text = "aaa", .then = exit("connect") }}, .err = error.SshUnreachable, .questions = "*word:", .sent = "7=aaa\n" },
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
            if (case.timed_out) |text| talk.attempt.expired = std.hash.Wyhash.hash(0, text);
            var socket: Socket = undefined;
            const got = talk.read(case.text, &socket);
            if (case.err) |err| try testing.expectError(err, got) else try testing.expectEqualStrings("/run/x.sock", try got);
            try testing.expectEqualStrings(case.questions, talk.questions.items);
            try testing.expectEqualStrings(case.logins, talk.logins.items);
            try testing.expectEqualStrings(case.sent, talk.answers[0..talk.answered]);
            try testing.expectEqual(if (case.then_timed_out) |text| std.hash.Wyhash.hash(0, text) else null, talk.attempt.expired);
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
        var socket: Socket = undefined;
        @memcpy(socket[0..path.len], path);
        try join(pid, address, socket, path.len);
    }
    leave(-11);
    try testing.expectEqualStrings("/run/second.sock", try socketOf(address, &buf));
    try testing.expectError(error.SshFailed, socketOf("ssh://me@other.invalid", &buf));
    leave(-12);
    try testing.expectError(error.SshFailed, socketOf(address, &buf));
}

test "ssh_tunnel gives its helper and a forward's rex the chosen agent, a ~/ path from the home, and with none chosen nom's own" {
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
        tunnel.close();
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
        }
        try testing.expect(test_log.readyWithin(child.out.?, 5000));
        try testing.expectEqualStrings(case[1], try fake.takeAgent(&given));
    }
}

test "ssh_tunnel kills a helper that outlives its closed stdin by the limit" {
    const child = try os.spawn("/bin/sh", &[_:null]?[*:0]const u8{ "sh", "-c", "exec sleep 3" }, .{ .pipe, .pipe, .nowhere }, std.c.environ);
    const stuck: Tunnel = .{ .pid = child.pid, .in = child.ends[0].?, .out = child.ends[1].? };
    const t0 = os.now();
    stuck.closeWithin(50);
    try testing.expect(os.now() - t0 < 2000);
}
