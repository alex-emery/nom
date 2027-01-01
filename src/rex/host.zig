//! One host's control connection on its own thread: dialling, backoff, pausing, requests and events; its TCP dial and the system's CA certificates; and DataWorker, a data stream's thread and its data connection.
//! Building block: A host's control connection, Backoff, the waits between dials that the host's line, a pane and an audio stream wait out, and DataWorker, the thread, dial, shared state and wake a download, an upload batch and an audio stream run their data connection on.
const std = @import("std");
const os = @import("../os.zig");
const wsc = @import("../ws/websocket_client.zig");
const control = @import("control.zig");
const endpoint = @import("endpoint.zig");
const ssh_tunnel = @import("ssh_tunnel.zig");
const api = @import("api.zig");
const data = @import("data.zig");
const Guarded = @import("../guarded.zig").Guarded;
const Thread = @import("thread.zig").Thread;
const stats = @import("../stats.zig");
const watch = @import("../watch.zig");

pub const backoff_ms = [_]i64{ 1000, 2000, 4000, 8000, 16_000, 30_000 };
pub const held_up_ms = 10_000;
const dial_timeout_ms = 10_000;
const hello_silence_ms = 8_000;
const ssh_open_ms = 30_000;

pub const DownReason = enum {
    no_route,
    host_unreachable,
    refused,
    timed_out,
    host_closed,
    protocol_error,
    incompatible,
    own_host,
    other_host,
    unknown_host,
    out_of_memory,
    system_error,
    /// The TLS handshake failed: the certificate, or no TLS at all.
    tls,
    /// The upgrade was refused with HTTP 401 or 403.
    rejected,
    ssh_unreachable,
    ssh_login,
    ssh_login_unfinished,
    ssh_answer_refused,
    ssh_cancelled,
    ssh_host_key,
    ssh_no_rex,
    ssh_no_server,
    ssh_needs_rex,
    ssh_failed,

    pub fn phrase(self: DownReason) []const u8 {
        return switch (self) {
            .no_route => "no route",
            .host_unreachable => "host unreachable",
            .refused => "refused",
            .timed_out => "timed out",
            .host_closed => "closed by the host",
            .protocol_error => "protocol error",
            .incompatible => "incompatible version",
            .own_host => "the window's own host",
            .other_host => "the address leads to another host",
            .unknown_host => "no host by that name",
            .out_of_memory => "out of memory",
            .system_error => "an unexpected system error",
            .tls => "no secure connection",
            .rejected => "rejected",
            .ssh_unreachable => "ssh couldn\u{2019}t connect",
            .ssh_login => "ssh couldn\u{2019}t log in",
            .ssh_login_unfinished => "the login didn\u{2019}t finish",
            .ssh_answer_refused => "ssh didn\u{2019}t accept the answer",
            .ssh_cancelled => "you canceled ssh\u{2019}s question",
            .ssh_host_key => "ssh doesn\u{2019}t trust the host key",
            .ssh_no_rex => "rex wasn\u{2019}t found on the host",
            .ssh_no_server => "rex isn\u{2019}t running on the host",
            .ssh_needs_rex => "the rex command isn\u{2019}t on PATH",
            .ssh_failed => "the ssh tunnel failed",
        };
    }

    /// The link broke, rather than rex or nom ending it: rex holds the
    /// client for a minute, and the token resumes it.
    pub fn linkBroke(self: DownReason) bool {
        return self == .host_closed or self == .timed_out;
    }

    pub fn retried(self: DownReason) bool {
        return switch (self) {
            .incompatible, .own_host, .ssh_login, .ssh_login_unfinished, .ssh_answer_refused, .ssh_cancelled, .ssh_host_key, .ssh_no_rex, .ssh_needs_rex => false,
            else => true,
        };
    }

    fn holdsHost(self: DownReason) bool {
        return self == .incompatible or self == .own_host;
    }

    pub fn fixesItself(self: DownReason) bool {
        return switch (self) {
            .incompatible, .own_host, .other_host, .rejected, .tls, .ssh_login, .ssh_login_unfinished, .ssh_answer_refused, .ssh_cancelled, .ssh_host_key, .ssh_no_rex, .ssh_needs_rex => false,
            else => true,
        };
    }

    pub fn of(err: anyerror) DownReason {
        // A TLS stream cut before close_notify is a cut link like any other.
        if (err == error.TlsConnectionTruncated) return .host_closed;
        const name = @errorName(err);
        if (std.mem.startsWith(u8, name, "Tls") or std.mem.startsWith(u8, name, "Certificate")) return .tls;
        return switch (err) {
            error.Forbidden => .rejected,
            error.ConnectionRefused, error.FileNotFound, error.AccessDenied, error.PermissionDenied => .refused,
            error.NetworkUnreachable, error.AddressNotAvailable => .no_route,
            error.HostUnreachable => .host_unreachable,
            error.DialTimedOut, error.ReadTimedOut, error.WriteStalled, error.WouldBlock => .timed_out,
            error.UnknownHost => .unknown_host,
            error.OutOfMemory => .out_of_memory,
            error.Closed, error.ConnectionResetByPeer, error.BrokenPipe, error.EndOfStream, error.ReadFailed, error.WriteFailed, error.SendFailed => .host_closed,
            error.Incompatible => .incompatible,
            error.OwnHost => .own_host,
            error.OtherHost => .other_host,
            error.SshUnreachable => .ssh_unreachable,
            error.SshLogin => .ssh_login,
            error.SshLoginUnfinished => .ssh_login_unfinished,
            error.SshAnswerRefused => .ssh_answer_refused,
            error.SshHostKey => .ssh_host_key,
            error.SshNoRex => .ssh_no_rex,
            error.SshNoServer => .ssh_no_server,
            error.SshNeedsRex => .ssh_needs_rex,
            error.SshFailed => .ssh_failed,
            error.MalformedMessage, error.UnknownMessageType, error.WelcomeExpected, error.HandshakeFailed, error.SyntaxError, error.UnexpectedToken => .protocol_error,
            else => .system_error,
        };
    }
};

pub const Backoff = struct {
    waits_ms: []const i64 = &backoff_ms,
    failures: usize = 0,
    up_since_ms: ?i64 = null,
    trying_since_ms: ?i64 = null,

    pub fn up(self: *Backoff, mono_ms: i64) void {
        self.up_since_ms = mono_ms;
        self.trying_since_ms = null;
    }

    pub fn dialling(self: *Backoff, mono_ms: i64) void {
        if (self.trying_since_ms == null) self.trying_since_ms = mono_ms;
    }

    pub fn hold(self: *Backoff, ms: i64) void {
        if (self.trying_since_ms) |*since| since.* += ms;
    }

    pub fn restart(self: *Backoff) void {
        self.failures = 0;
        self.trying_since_ms = null;
    }

    pub fn lost(self: *Backoff, mono_ms: i64) i64 {
        const held = if (self.up_since_ms) |since| mono_ms - since >= held_up_ms else false;
        self.up_since_ms = null;
        self.dialling(mono_ms);
        if (held) {
            self.failures = 0;
            return mono_ms;
        }
        const wait = self.waits_ms[@min(self.failures, self.waits_ms.len - 1)];
        self.failures += 1;
        return mono_ms + wait;
    }

    pub fn waitOut(self: *Backoff, waiter: anytype) bool {
        return self.waitUntil(self.lost(waiter.now()), waiter);
    }

    pub fn waitUntil(self: *Backoff, at: ?i64, waiter: anytype) bool {
        while (true) {
            const timeout: i32 = if (at) |due| blk: {
                const left = due - waiter.now();
                if (left <= 0) return true;
                break :blk @intCast(@min(left, 60_000));
            } else -1;
            if (!waiter.sleep(timeout)) return false;
            if (waiter.retried()) {
                self.restart();
                return true;
            }
        }
    }

    pub fn failedAt(self: Backoff) ?i64 {
        var at = self.trying_since_ms orelse return null;
        for (self.waits_ms) |wait| at += wait;
        return at;
    }

    pub fn failed(self: Backoff, mono_ms: i64) bool {
        return mono_ms >= self.failedAt() orelse return false;
    }
};

pub const Expect = struct {
    host_id: ?[]const u8 = null,
    not_host_id: ?[]const u8 = null,

    pub fn check(self: Expect, host_id: []const u8) error{ OwnHost, OtherHost }!void {
        if (self.not_host_id) |own| if (std.mem.eql(u8, own, host_id)) return error.OwnHost;
        if (self.host_id) |want| if (want.len > 0 and !std.mem.eql(u8, want, host_id)) return error.OtherHost;
    }
};

pub const Keepalive = struct {
    next_ping_ms: i64,
    waiting_since_ms: ?i64 = null,
    received: u64,

    pub const period_ms = 30_000;
    pub const answer_ms = 45_000;
    pub const Due = enum { ping, give_up };

    pub fn init(now_ms: i64, received: u64) Keepalive {
        return .{ .next_ping_ms = now_ms + period_ms, .received = received };
    }

    pub fn due(self: *Keepalive, now_ms: i64) ?Due {
        if (self.waiting_since_ms) |since| if (now_ms - since >= answer_ms) return .give_up;
        if (now_ms < self.next_ping_ms) return null;
        if (self.waiting_since_ms == null) self.waiting_since_ms = now_ms;
        self.next_ping_ms = now_ms + period_ms;
        return .ping;
    }

    pub fn pingNow(self: *Keepalive, now_ms: i64) void {
        self.next_ping_ms = now_ms;
    }

    pub fn linkUp(self: *Keepalive, now_ms: i64) void {
        if (self.waiting_since_ms != null) self.waiting_since_ms = now_ms - answer_ms else self.pingNow(now_ms);
    }

    pub fn heard(self: *Keepalive, received: u64) void {
        if (received == self.received) return;
        self.received = received;
        self.waiting_since_ms = null;
    }

    pub fn waitMs(self: Keepalive, now_ms: i64) i32 {
        const answer = if (self.waiting_since_ms) |since| since + answer_ms else self.next_ping_ms;
        return @intCast(@max(@min(self.next_ping_ms, answer) - now_ms, 0));
    }
};

pub const Wake = struct {
    ctx: ?*anyopaque = null,
    func: *const fn (?*anyopaque) void,
};

pub const Up = struct {
    gen: u64,
    try_index: usize,
    client_id: []u8,
    host_id: []u8,
    api_revision: u32,
    resumed: bool = false,
    bootstrap: []u8 = &.{},
    seq: u64 = 0,
};

pub const Start = struct { label: []const u8 = "", want: ?api.SessionId = null, paused: bool = false, watch: ?*watch.Entry = null, waits_ms: []const i64 = &backoff_ms };

pub const Message = struct { text: []u8, rx_ns: u64 };

pub const In = union(enum) {
    up: Up,
    down: Down,
    message: Message,
    login: ?ssh_tunnel.Login,
    question: ?Question,
    /// The thread has ended its connection at pause() and rests: nothing
    /// it sent before this is current.
    paused,

    pub const Question = struct { serial: u32, try_index: usize, asked: ssh_tunnel.Question };

    pub const Down = struct {
        reason: DownReason,
        since_wall_ms: i64,
        failed: bool = false,
        retried: u32 = 0,
        try_index: usize = 0,
        needs_retry: bool = false,
        /// rex's close reason for an incompatible revision, which names the
        /// side to update; empty otherwise.
        said: [max_said]u8 = undefined,
        said_len: u8 = 0,

        pub const max_said = 123;

        pub fn saidText(self: *const Down) []const u8 {
            return self.said[0..self.said_len];
        }
    };

    pub fn deinit(self: In, a: std.mem.Allocator) void {
        switch (self) {
            .up => |u| {
                a.free(u.client_id);
                a.free(u.host_id);
                a.free(u.bootstrap);
            },
            .down, .paused => {},
            .message => |m| a.free(m.text),
            .login => |held| if (held) |login| a.free(login.text),
            .question => |held| if (held) |question| a.free(question.asked.text),
        }
    }
};

pub const Link = struct {
    ups: stats.Count = .init(0),
    downs: stats.Count = .init(0),
    up_since: stats.Stamp = .{},
};

const Out = struct { gen: u64, id: u64, text: []u8 };

pub const Host = struct {
    line: Line,
    next_id: u64 = 1,
    up_gen: ?u64 = null,
    resumed: bool = false,
    api_revision: u32 = control.api_revision,

    pub fn create(a: std.mem.Allocator, tries: []const endpoint.Try, expect: Expect, wake: Wake, start: Start) !*Host {
        const self = try a.create(Host);
        errdefer a.destroy(self);
        const thread: Thread = try .init();
        errdefer thread.close();
        const copies = try a.alloc(endpoint.Try, tries.len);
        errdefer a.free(copies);
        var copied: usize = 0;
        errdefer for (copies[0..copied]) |t| t.free(a);
        for (tries, copies) |t, *copy| {
            copy.* = try t.dupe(a);
            copied += 1;
        }
        self.* = .{ .line = .{
            .alloc = a,
            .tries = copies,
            .expect = .{
                .host_id = if (expect.host_id) |h| try a.dupe(u8, h) else null,
                .not_host_id = if (expect.not_host_id) |h| try a.dupe(u8, h) else null,
            },
            .wake = wake,
            .thread = thread,
            .watch = start.watch,
            .waits_ms = start.waits_ms,
        } };
        self.setLabel(start.label);
        self.want(start.want);
        self.line.paused.store(start.paused, .release);
        try self.line.thread.start(Line.run, .{&self.line});
        return self;
    }

    pub fn destroy(self: *Host) void {
        const line = &self.line;
        const a = line.alloc;
        line.thread.stop();
        const queues = line.shared.lock();
        for (queues.outbox.items) |o| a.free(o.text);
        queues.outbox.deinit(a);
        for (queues.inbox.items) |in| in.deinit(a);
        queues.inbox.deinit(a);
        line.shared.unlock();
        for (line.tries) |t| t.free(a);
        a.free(line.tries);
        if (line.expect.host_id) |h| a.free(h);
        if (line.expect.not_host_id) |h| a.free(h);
        line.forgetToken();
        line.thread.close();
        a.destroy(self);
    }

    pub fn retryNow(self: *Host, asked: Asked) void {
        self.line.retryNow(asked);
    }

    pub fn pingNow(self: *Host) void {
        self.line.ping_now.store(true, .release);
        self.line.thread.poke();
    }

    pub fn pause(self: *Host) void {
        self.line.paused.store(true, .release);
        self.line.thread.cut();
    }

    pub fn resumeLink(self: *Host) void {
        os.drain(self.line.thread.halt);
        self.line.paused.store(false, .release);
        self.line.thread.poke();
    }

    pub fn answer(self: *Host, serial: u32, text: []const u8, late: bool) void {
        const queues = self.line.shared.lock();
        const waits = queues.asked == serial;
        if (waits) queues.answer.put(text, late);
        self.line.shared.unlock();
        if (waits) self.line.thread.poke();
    }

    pub fn cancelLogin(self: *Host) void {
        const queues = self.line.shared.lock();
        defer self.line.shared.unlock();
        if (queues.login != .asked) return;
        queues.login = .cancelled;
        self.line.thread.end();
        self.line.thread.poke();
    }

    pub fn want(self: *Host, session: ?api.SessionId) void {
        self.line.shared.lock().want = session;
        self.line.shared.unlock();
    }

    pub fn setLabel(self: *Host, label: []const u8) void {
        const fit = control.fitLabel(label);
        const queues = self.line.shared.lock();
        defer self.line.shared.unlock();
        @memcpy(queues.label[0..fit.len], fit);
        queues.label_len = @intCast(fit.len);
    }

    pub fn send(self: *Host, method: []const u8, payload_json: []const u8) ?u64 {
        const gen = self.up_gen orelse return null;
        const id = self.next_id;
        const line = &self.line;
        const text = control.encodeRequest(line.alloc, id, method, payload_json) catch return null;
        const queues = line.shared.lock();
        queues.outbox.append(line.alloc, .{ .gen = gen, .id = id, .text = text }) catch {
            line.shared.unlock();
            line.alloc.free(text);
            return null;
        };
        line.shared.unlock();
        self.next_id += 1;
        line.thread.poke();
        return id;
    }

    pub fn take(self: *Host, out: *std.ArrayList(In)) !void {
        const queues = self.line.shared.lock();
        defer self.line.shared.unlock();
        queues.wake_pending = false;
        try out.appendSlice(self.line.alloc, queues.inbox.items);
        queues.inbox.clearRetainingCapacity();
    }
};

pub const Asked = enum { by_person, by_wake };

const Answer = struct {
    given: ?ssh_tunnel.Reply = null,
    text: [ssh_tunnel.max_answer_bytes]u8 = undefined,
    len: usize = 0,

    fn put(self: *Answer, text: []const u8, late: bool) void {
        self.wipe();
        self.given = if (late) .answered_late else .answered;
        self.len = text.len;
        @memcpy(self.text[0..text.len], text);
    }

    fn wipe(self: *Answer) void {
        std.crypto.secureZero(u8, &self.text);
        self.given = null;
        self.len = 0;
    }
};

const Line = struct {
    alloc: std.mem.Allocator,
    tries: []endpoint.Try,
    expect: Expect,
    wake: Wake,
    thread: Thread,
    shared: Guarded(Queues) = .{ .value = .{} },
    stats: Link = .{},
    /// The last welcome's reconnect token: the thread's alone, never logged.
    token: ?[]u8 = null,
    retry_now: std.atomic.Value(bool) = .init(false),
    retry_refused: std.atomic.Value(bool) = .init(false),
    retries: std.atomic.Value(u32) = .init(0),
    retries_taken: u32 = 0,
    questions: u32 = 0,
    asked_try: usize = 0,
    lost_answer: ?ssh_tunnel.Asked = null,
    ping_now: std.atomic.Value(bool) = .init(false),
    paused: std.atomic.Value(bool) = .init(false),
    watch: ?*watch.Entry = null,
    waits_ms: []const i64 = &backoff_ms,
    waiting: [endpoint.max_listed]?DownReason = @splat(null),
    tunnels: [endpoint.max_listed]?ssh_tunnel.Tunnel = @splat(null),
    lost_try: usize = 0,
    said: [In.Down.max_said]u8 = undefined,
    said_len: u8 = 0,

    const Queues = struct {
        outbox: std.ArrayList(Out) = .empty,
        inbox: std.ArrayList(In) = .empty,
        wake_pending: bool = false,
        want: ?api.SessionId = null,
        label: [control.max_label_bytes]u8 = undefined,
        label_len: u8 = 0,
        asked: ?u32 = null,
        answer: Answer = .{},
        login: enum { none, asked, cancelled } = .none,
    };

    fn forgetToken(self: *Line) void {
        const t = self.token orelse return;
        std.crypto.secureZero(u8, t);
        self.alloc.free(t);
        self.token = null;
    }

    fn retryNow(self: *Line, asked: Asked) void {
        if (asked == .by_person) self.retry_refused.store(true, .release);
        _ = self.retries.fetchAdd(1, .release);
        self.retry_now.store(true, .release);
        self.thread.end();
        self.thread.poke();
    }

    fn retried(self: *Line) bool {
        os.drain(self.thread.ends);
        const ended = self.cancelled();
        if (!self.retry_now.swap(false, .acq_rel)) return ended;
        if (self.retry_refused.swap(false, .acq_rel)) {
            self.waiting = @splat(null);
            self.closeTunnels(null);
        }
        self.retries_taken = self.retries.load(.acquire);
        os.drain(self.thread.pipe);
        return true;
    }

    fn cancelled(self: *Line) bool {
        const queues = self.shared.lock();
        const asked = queues.login == .cancelled;
        if (asked) queues.login = .none;
        self.shared.unlock();
        if (!asked) return false;
        self.waiting[self.asked_try] = .ssh_cancelled;
        self.closeTunnel(self.asked_try);
        self.lost_answer = null;
        return true;
    }

    fn refusedWith(self: *Line, reason: []const u8) error{Incompatible} {
        const n: u8 = @intCast(@min(reason.len, self.said.len));
        @memcpy(self.said[0..n], reason[0..n]);
        self.said_len = n;
        return error.Incompatible;
    }

    fn push(self: *Line, in: In) void {
        const queues = self.shared.lock();
        queues.inbox.append(self.alloc, in) catch {
            self.shared.unlock();
            in.deinit(self.alloc);
            return;
        };
        const wake = !queues.wake_pending;
        queues.wake_pending = true;
        self.shared.unlock();
        if (wake) self.wake.func(self.wake.ctx);
    }

    fn run(self: *Line) void {
        if (self.watch) |e| e.bindThread();
        defer self.closeTunnels(null);
        var backoff: Backoff = .{ .waits_ms = self.waits_ms };
        var down_since: ?i64 = null;
        var gen: u64 = 0;
        while (!self.thread.stopped()) {
            if (self.paused.load(.acquire)) {
                self.rest();
                self.waiting = @splat(null);
                self.lost_answer = null;
                backoff = .{ .waits_ms = self.waits_ms };
                down_since = null;
                continue;
            }
            self.said_len = 0;
            const reason = self.attempt(&backoff, &gen) orelse {
                if (self.retried()) backoff.restart();
                continue;
            };
            if (self.thread.stopped()) break;
            if (self.paused.load(.acquire)) continue;
            if (backoff.up_since_ms != null) down_since = null;
            const since = down_since orelse os.realNow();
            down_since = since;
            const pressed = self.retried();
            if (pressed) backoff.restart();
            const lost_at = os.now();
            const retry_at = backoff.lost(lost_at);
            _ = self.stats.downs.fetchAdd(1, .monotonic);
            self.stats.up_since.clear();
            const every_try_waits = std.mem.indexOfScalar(?DownReason, self.waiting[0..self.tries.len], null) == null;
            var down: In.Down = .{ .reason = reason, .since_wall_ms = since, .failed = !reason.fixesItself() or backoff.failed(lost_at), .retried = self.retries_taken, .try_index = self.lost_try, .needs_retry = reason.holdsHost() or every_try_waits };
            if (reason == .incompatible) {
                down.said = self.said;
                down.said_len = self.said_len;
            }
            if (down.needs_retry) self.closeTunnels(null);
            self.push(.{ .down = down });
            if (!pressed) _ = backoff.waitUntil(if (down.needs_retry) null else retry_at, self);
        }
    }

    fn rest(self: *Line) void {
        os.drain(self.thread.ends);
        self.closeTunnels(null);
        self.shared.lock().login = .none;
        self.shared.unlock();
        self.forgetToken();
        self.push(.paused);
        while (self.paused.load(.acquire) and self.thread.sleep(-1)) {}
    }

    fn sleep(self: *Line, timeout_ms: i32) bool {
        if (self.paused.load(.acquire)) return false;
        return self.thread.sleep(timeout_ms) and !self.paused.load(.acquire);
    }

    fn now(_: *Line) i64 {
        return os.now();
    }

    fn attempt(self: *Line, backoff: *Backoff, gen: *u64) ?DownReason {
        var last: DownReason = .refused;
        backoff.dialling(os.now());
        const judged = backoff.failed(os.now());
        for (self.tries, 0..) |t, index| {
            if (self.thread.stopped()) return .host_closed;
            if (self.waiting[index] != null) continue;
            if (!judged and backoff.failed(os.now())) break;
            self.lost_try = index;
            var prng = std.Random.DefaultPrng.init(os.monotonicNs());
            var conn: wsc.Connection = undefined;
            self.reach(t, index, &conn, prng.random(), backoff, judged) catch |err| {
                self.linkEnded(index, .of(err));
                if (err == error.Stopping) return null;
                last = DownReason.of(err);
                if (last.holdsHost()) return last;
                if (!last.retried()) self.waiting[index] = last;
                continue;
            };
            defer conn.deinit();
            const up_gen = self.hello(&conn.client, index, gen) catch |err| {
                self.linkEnded(index, .of(err));
                if (err == error.Stopping) return null;
                last = DownReason.of(err);
                if (last.holdsHost()) return last;
                continue;
            };
            backoff.up(os.now());
            _ = self.stats.ups.fetchAdd(1, .monotonic);
            self.stats.up_since.set(os.monotonicNs());
            self.closeTunnels(index);
            const reason = self.serve(&conn.client, up_gen);
            self.retry_refused.store(false, .release);
            self.linkEnded(index, reason);
            return reason;
        }
        for (self.waiting, 0..) |waiting, index| if (waiting) |reason| {
            self.lost_try = index;
            return reason;
        };
        return last;
    }

    fn reach(self: *Line, t: endpoint.Try, index: usize, conn: *wsc.Connection, random: std.Random, backoff: *Backoff, judged: bool) !void {
        if (t == .ssh) try self.openTunnel(index, t.ssh, backoff, if (judged) null else backoff.failedAt());
        const failed_at = if (judged) null else backoff.failedAt();
        try dialWs(self.alloc, t, conn, random, control.path, control.subprotocol, &self.thread, 1 << 20, failed_at);
    }

    fn openTunnel(self: *Line, index: usize, address: []const u8, backoff: *Backoff, failed_at: ?i64) !void {
        const helper_redials = self.tunnels[index] != null and self.tries.len == 1;
        var opening: ssh_tunnel.Attempt = .{ .until_ms = if (helper_redials) failed_at orelse std.math.maxInt(i64) else os.now() + before(failed_at, ssh_open_ms), .lost = self.lost_answer };
        defer {
            if (opening.login_waits) self.login(null);
            if (opening.question != null) self.question(null);
            opening.close(os.now());
            backoff.hold(opening.held_ms);
            self.lost_answer = opening.lost;
        }
        if (self.tunnels[index]) |*held| {
            errdefer if (!held.outlivesLink() or opening.waits()) self.closeTunnel(index);
            try held.awaitReady(self.alloc, &self.thread, &opening, self);
        } else self.tunnels[index] = try ssh_tunnel.open(self.alloc, address, &self.thread, &opening, self);
    }

    fn linkEnded(self: *Line, index: usize, reason: DownReason) void {
        const held = if (self.tunnels[index]) |*tunnel| tunnel else return;
        if (!held.outlivesLink()) return self.closeTunnel(index);
        held.stalled = reason == .timed_out and held.state == .ready;
    }

    fn closeTunnel(self: *Line, index: usize) void {
        if (self.tunnels[index]) |*held| held.close();
        self.tunnels[index] = null;
    }

    fn closeTunnels(self: *Line, but: ?usize) void {
        for (0..self.tunnels.len) |index| if (index != but) self.closeTunnel(index);
    }

    pub fn question(self: *Line, heard: ?ssh_tunnel.Question) void {
        if (heard != null) {
            self.questions += 1;
            self.asked_try = self.lost_try;
        }
        const queues = self.shared.lock();
        queues.answer.wipe();
        queues.asked = if (heard != null) self.questions else null;
        if (heard != null and queues.login == .none) queues.login = .asked;
        self.shared.unlock();
        self.push(.{ .question = if (heard) |asked| .{ .serial = self.questions, .try_index = self.lost_try, .asked = asked } else null });
    }

    pub fn reply(self: *Line, id: []const u8, out: *std.Io.Writer) !?ssh_tunnel.Reply {
        const queues = self.shared.lock();
        defer self.shared.unlock();
        const given = queues.answer.given orelse return null;
        defer queues.answer.wipe();
        queues.asked = null;
        try std.json.Stringify.value(.{ .type = "answer", .id = id, .text = queues.answer.text[0..queues.answer.len] }, .{}, out);
        try out.writeByte('\n');
        return given;
    }

    pub fn login(self: *Line, heard: ?ssh_tunnel.Login) void {
        self.push(.{ .login = heard });
    }

    fn hello(self: *Line, client: *wsc.Client, try_index: usize, gen: *u64) !u64 {
        var label: [control.max_label_bytes]u8 = undefined;
        const queues = self.shared.lock();
        const label_len = queues.label_len;
        @memcpy(label[0..label_len], queues.label[0..label_len]);
        const want = queues.want;
        self.shared.unlock();
        const text = try control.encodeHello(self.alloc, .{ .token = self.token, .label = label[0..label_len] });
        defer {
            std.crypto.secureZero(u8, text);
            self.alloc.free(text);
        }
        try client.sendText(text);
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const welcome = switch (try client.receive()) {
            .message => |m| switch (try control.decode(arena.allocator(), m.payload)) {
                .welcome => |w| w,
                else => return error.WelcomeExpected,
            },
            .closed => |closed| return if (control.refusalIsIncompatible(closed.reason)) self.refusedWith(closed.reason) else error.Closed,
        };
        // Each welcome's token replaces the last; a drop before one keeps it.
        if (welcome.reconnect_token.len > 0) {
            const token = try self.alloc.dupe(u8, welcome.reconnect_token);
            self.forgetToken();
            self.token = token;
        }
        client.conn.options.max_message_bytes = welcome.max_message_bytes;
        const request = try bootstrapRequest(self.alloc, want);
        defer self.alloc.free(request);
        try client.sendText(request);
        return self.boot(client, try_index, gen, welcome) catch |err| {
            const cut = err == error.Stopping and !self.paused.load(.acquire) and !self.thread.stopped();
            if (!cut and !DownReason.of(err).linkBroke()) {
                client.close(1000, "") catch {};
                self.forgetToken();
            }
            return err;
        };
    }

    fn boot(self: *Line, client: *wsc.Client, try_index: usize, gen: *u64, welcome: control.Welcome) !u64 {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        var held: std.ArrayList(Message) = .empty;
        defer {
            for (held.items) |m| self.alloc.free(m.text);
            held.deinit(self.alloc);
        }
        const answer = while (true) {
            const m = switch (try client.receive()) {
                .message => |m| m,
                .closed => return error.Closed,
            };
            switch (try control.decode(arena.allocator(), m.payload)) {
                .response => |r| if (std.mem.eql(u8, r.id, "0")) switch (r.body) {
                    .ok => |body| break .{ .body = body, .seq = r.seq },
                    .err => return error.MalformedMessage,
                },
                else => {
                    const rx_ns = os.monotonicNs();
                    const text = try self.alloc.dupe(u8, m.payload);
                    try held.append(self.alloc, .{ .text = text, .rx_ns = rx_ns });
                },
            }
        };
        const status = try std.json.parseFromSliceLeaky(struct { server_status: struct { host_id: []const u8 = "" } = .{} }, arena.allocator(), answer.body, .{ .ignore_unknown_fields = true });
        const host_id = status.server_status.host_id;
        try self.expect.check(host_id);
        client.quiet = null;
        const queues = self.shared.lock();
        for (queues.outbox.items) |o| self.alloc.free(o.text);
        queues.outbox.clearRetainingCapacity();
        queues.login = .none;
        self.shared.unlock();
        const bootstrap = try self.alloc.dupe(u8, answer.body);
        errdefer self.alloc.free(bootstrap);
        const client_id = try self.alloc.dupe(u8, welcome.client_id);
        errdefer self.alloc.free(client_id);
        const own_id = try self.alloc.dupe(u8, host_id);
        gen.* += 1;
        self.push(.{ .up = .{ .gen = gen.*, .try_index = try_index, .client_id = client_id, .host_id = own_id, .api_revision = welcome.api_revision, .resumed = welcome.resumed, .bootstrap = bootstrap, .seq = answer.seq } });
        for (held.items) |m| self.push(.{ .message = m });
        held.clearRetainingCapacity();
        return gen.*;
    }

    fn halted(self: *const Line) bool {
        return self.thread.stopped() or self.paused.load(.acquire);
    }

    fn serve(self: *Line, client: *wsc.Client, gen: u64) DownReason {
        return self.carry(client, gen) catch |err| {
            if (!self.halted()) return DownReason.of(err);
            client.close(1000, "") catch {};
            return .host_closed;
        };
    }

    fn carry(self: *Line, client: *wsc.Client, gen: u64) !DownReason {
        var keepalive = Keepalive.init(client.clock.monoMs(), client.conn.received);
        self.ping_now.store(false, .release);
        while (true) {
            keepalive.heard(client.conn.received);
            if (keepalive.due(client.clock.monoMs())) |due| switch (due) {
                .ping => try client.ping(""),
                .give_up => if (try client.silent()) return .timed_out,
            };
            var extra = [_]std.posix.pollfd{.{ .fd = self.thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
            const readied = try client.waitReadable(&extra, keepalive.waitMs(client.clock.monoMs()));
            if (readied == .timeout) continue;
            if (readied == .extra or readied == .socket_and_extra) {
                os.drain(self.thread.pipe);
                if (self.halted()) return error.Stopping;
                if (self.ping_now.swap(false, .acq_rel)) keepalive.pingNow(client.clock.monoMs());
                try self.flush(client, gen);
            }
            if (readied == .extra) continue;
            while (true) {
                const event = try client.receiveBefore(client.clock.monoMs() + 1) orelse break;
                switch (event) {
                    .message => |m| {
                        const rx_ns = os.monotonicNs();
                        const text = try self.alloc.dupe(u8, m.payload);
                        self.push(.{ .message = .{ .text = text, .rx_ns = rx_ns } });
                    },
                    .closed => |closed| return if (closed.code == 1008 and control.refusalIsIncompatible(closed.reason)) DownReason.of(self.refusedWith(closed.reason)) else .host_closed,
                }
            }
        }
    }

    fn flush(self: *Line, client: *wsc.Client, gen: u64) !void {
        const queues = self.shared.lock();
        const items = queues.outbox.toOwnedSlice(self.alloc) catch {
            self.shared.unlock();
            return error.OutOfMemory;
        };
        self.shared.unlock();
        defer {
            for (items) |o| self.alloc.free(o.text);
            self.alloc.free(items);
        }
        const limit = client.conn.options.max_message_bytes;
        for (items) |o| if (o.gen == gen) {
            if (o.text.len <= limit) try client.sendText(o.text) else self.push(.{ .message = .{ .text = try control.tooLarge(self.alloc, o.id, limit), .rx_ns = os.monotonicNs() } });
        };
    }
};

fn bootstrapRequest(a: std.mem.Allocator, want: ?api.SessionId) ![]u8 {
    var one: [1]api.SessionId = undefined;
    const ids: []const api.SessionId = if (want) |w| blk: {
        one[0] = w;
        break :blk &one;
    } else &.{};
    const payload = try api.payload(a, .{
        .event_scope = "all",
        .attach_session_ids = ids,
        .data_tickets = &[_]struct { creator_name: []const u8, data_ref_id: []const u8, subprotocol: []const u8 }{.{ .creator_name = api.terminal_creator, .data_ref_id = "terminal", .subprotocol = data.data_subprotocol }},
    });
    defer a.free(payload);
    return control.encodeRequest(a, 0, "session.bootstrap", payload);
}

const SystemClock = struct {
    ahead_ms: std.atomic.Value(i64) = .init(0),

    fn mono(self: *SystemClock) i64 {
        return os.now() + self.ahead_ms.load(.monotonic);
    }
};

pub var clock_state: SystemClock = .{};
pub const system_clock: wsc.Clock = .init(&clock_state, SystemClock.mono);

pub fn dialWs(a: std.mem.Allocator, t: endpoint.Try, conn: *wsc.Connection, random: std.Random, path: []const u8, subprotocol: []const u8, thread: *const Thread, max_message_bytes: usize, failed_at: ?i64) !void {
    var socket: ssh_tunnel.Socket = undefined;
    const stream = switch (t) {
        .unix => |p| try (try std.Io.net.UnixAddress.init(p)).connect(os.io()),
        .ssh => |address| try (try std.Io.net.UnixAddress.init(try ssh_tunnel.socketOf(address, &socket))).connect(os.io()),
        .tcp => |tcp| try dialTcp(tcp.host, tcp.port, thread.ends[0], failed_at),
    };
    const tls: ?wsc.Tls = switch (t) {
        .tcp => |tcp| if (tcp.tls) tlsFor(tcp.host) else null,
        .unix, .ssh => null,
    };
    var header: [endpoint.max_host_header_bytes]u8 = undefined;
    try wsc.upgrade(os.io(), a, conn, stream, .{ .max_message_bytes = max_message_bytes, .random = random }, system_clock, path, endpoint.hostHeader(t, &header), subprotocol, .{ .silence_ms = before(failed_at, hello_silence_ms), .stop_fd = thread.ends[0], .halt_fd = thread.halt[0] }, tls);
}

fn before(failed_at: ?i64, bound_ms: i64) i64 {
    return @min(bound_ms, (failed_at orelse return bound_ms) - os.now());
}

pub fn DataWorker(comptime Shared: type) type {
    return struct {
        alloc: std.mem.Allocator,
        dial: endpoint.Try,
        wake: Wake,
        thread: Thread,
        shared: Guarded(Shared) = .{ .value = .{} },
        prng: std.Random.DefaultPrng = undefined,

        const Self = @This();

        pub fn deinit(self: *Self) void {
            self.thread.stop();
            self.thread.close();
            self.dial.free(self.alloc);
        }

        pub fn tell(self: *Self, comptime field: []const u8, value: @FieldType(Shared, field)) void {
            @field(self.shared.lock(), field) = value;
            self.shared.unlock();
            self.wake.func(self.wake.ctx);
        }

        pub fn open(self: *Self, conn: *wsc.Connection, ticket: [16]u8, max_message_bytes: usize, subprotocol: []const u8) !void {
            self.prng = .init(os.monotonicNs());
            try dialWs(self.alloc, self.dial, conn, self.prng.random(), data.data_path, subprotocol, &self.thread, max_message_bytes, null);
            acceptData(&conn.client, ticket) catch |err| {
                conn.deinit();
                return err;
            };
        }
    };
}

pub fn startWorker(comptime T: type, comptime run: fn (*T) void, a: std.mem.Allocator, t: endpoint.Try, wake: Wake, owner: T) !*T {
    const self = try a.create(T);
    errdefer a.destroy(self);
    const dial = try t.dupe(a);
    errdefer dial.free(a);
    self.* = owner;
    self.worker = .{ .alloc = a, .dial = dial, .wake = wake, .thread = try .init() };
    errdefer self.worker.thread.close();
    try self.worker.thread.start(run, .{self});
    return self;
}

pub fn acceptData(conn: anytype, ticket: [16]u8) !void {
    try conn.sendBinary(&data.encodeHello(ticket));
    switch (try conn.receive()) {
        .message => |m| switch (try data.decodeReply(m.payload)) {
            .welcome => {},
            .reject => |reason| return if (reason == 0x03) error.Unavailable else error.Refused,
        },
        .closed => return error.Closed,
    }
}

/// The system's CA certificates, and SSL_CERT_FILE's as Linux tools honour
/// it, read once per process on the first TLS dial.
const ca = struct {
    var lock: std.Io.RwLock = .init;
    var bundle: std.crypto.Certificate.Bundle = .empty;
    var read: std.atomic.Value(bool) = .init(false);

    fn loaded() *std.crypto.Certificate.Bundle {
        if (read.load(.acquire)) return &bundle;
        const io = os.io();
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        if (!read.load(.acquire)) load(io);
        read.store(true, .release);
        return &bundle;
    }

    fn load(io: std.Io) void {
        const gpa = std.heap.page_allocator;
        const now = std.Io.Clock.real.now(io);
        bundle.rescan(gpa, io, now) catch |err| std.log.warn("tls: the system's certificates: {t}", .{err});
        const extra = std.mem.span(os.getenv("SSL_CERT_FILE") orelse return);
        if (!std.fs.path.isAbsolute(extra)) return;
        bundle.addCertsFromFilePathAbsolute(gpa, io, now, extra) catch |err| std.log.warn("tls: SSL_CERT_FILE: {t}", .{err});
    }
};

pub fn tlsFor(name: []const u8) wsc.Tls {
    return .{ .host = name, .ca = .{ .bundle = .{ .gpa = std.heap.page_allocator, .io = os.io(), .lock = &ca.lock, .bundle = ca.loaded() } } };
}

pub fn dialTcp(host: []const u8, port: u16, stop_fd: std.posix.fd_t, failed_at: ?i64) !std.Io.net.Stream {
    var node: [256]u8 = undefined;
    if (host.len >= node.len) return error.UnknownHost;
    @memcpy(node[0..host.len], host);
    node[host.len] = 0;
    var service: [8]u8 = undefined;
    const service_z = std.fmt.bufPrintSentinel(&service, "{d}", .{port}, 0) catch unreachable;
    const hints: std.c.addrinfo = .{ .flags = .{ .ADDRCONFIG = true }, .family = std.posix.AF.UNSPEC, .socktype = std.posix.SOCK.STREAM, .protocol = 0, .addrlen = 0, .canonname = null, .addr = null, .next = null };
    var answer: ?*std.c.addrinfo = null;
    const rc = std.c.getaddrinfo(node[0..host.len :0].ptr, service_z.ptr, &hints, &answer);
    if (@backingInt(rc) != 0) return switch (rc) {
        .MEMORY => error.OutOfMemory,
        else => error.UnknownHost,
    };
    defer std.c.freeaddrinfo(answer.?);
    var last: anyerror = error.ConnectionRefused;
    var it: ?*std.c.addrinfo = answer;
    while (it) |info| : (it = info.next) {
        const fd = std.c.socket(@intCast(info.family), std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC | std.posix.SOCK.NONBLOCK, 0);
        if (fd < 0) continue;
        connectWithin(fd, info.addr.?, info.addrlen, stop_fd, before(failed_at, dial_timeout_ms)) catch |err| {
            os.close(fd);
            if (err == error.Stopping) return err;
            last = err;
            continue;
        };
        const flags = std.c.fcntl(fd, std.posix.F.GETFL, @as(c_int, 0));
        _ = std.c.fcntl(fd, std.posix.F.SETFL, flags & ~@as(c_int, @bitCast(std.posix.O{ .NONBLOCK = true })));
        return .{ .socket = .{ .handle = fd, .address = .{ .ip4 = .loopback(port) } } };
    }
    return last;
}

fn connectWithin(fd: std.posix.fd_t, address: *const std.posix.sockaddr, len: std.posix.socklen_t, stop_fd: std.posix.fd_t, timeout_ms: i64) !void {
    switch (std.posix.errno(std.c.connect(fd, address, len))) {
        .SUCCESS => return,
        .INPROGRESS, .AGAIN, .INTR => {},
        .NETUNREACH => return error.NetworkUnreachable,
        .HOSTUNREACH => return error.HostUnreachable,
        else => return error.ConnectionRefused,
    }
    const deadline = os.now() + timeout_ms;
    while (true) {
        const left = deadline - os.now();
        if (left <= 0) return error.DialTimedOut;
        var fds = [_]std.posix.pollfd{
            .{ .fd = fd, .events = std.posix.POLL.OUT, .revents = 0 },
            .{ .fd = stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
        };
        if (std.c.poll(&fds, 2, @intCast(left)) <= 0) continue;
        if (fds[1].revents != 0) return error.Stopping;
        if (fds[0].revents == 0) continue;
        var err: c_int = 0;
        var err_len: std.posix.socklen_t = @sizeOf(c_int);
        _ = std.c.getsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.ERROR, @ptrCast(&err), &err_len);
        return switch (@as(std.posix.E, @fromBackingInt(@intCast(err)))) {
            .SUCCESS => {},
            .NETUNREACH => error.NetworkUnreachable,
            .HOSTUNREACH => error.HostUnreachable,
            .TIMEDOUT => error.DialTimedOut,
            else => error.ConnectionRefused,
        };
    }
}

const testing = std.testing;
const test_data = @import("test_data.zig");
const test_log = @import("../test_log.zig");
const test_peer = @import("../ws/test_peer.zig");

test "backoff waits 1, 2, 4, 8, 16 and 30 s, then every 30 s; trying is failed 61 s after the first loss, or after a first connection's first dial, with no up between; the first loss after a 10 s up dials again at once and starts the waits over, and any up the trying; a restart starts both over; its wait, on its waiter's clock, sleeps at most 60 s at a time, again for what is left while the wait isn't out and none at once when it is, until a retry with no end, is false once a sleep says stopped, and ends at once at a retry, starting the waits over" {
    const s = 1000;
    var b: Backoff = .{};
    try testing.expect(!b.failed(0));
    try testing.expectEqual(@as(i64, 1 * s), b.lost(0));
    try testing.expectEqual(@as(i64, 3 * s), b.lost(1 * s));
    try testing.expectEqual(@as(i64, 7 * s), b.lost(3 * s));
    try testing.expectEqual(@as(i64, 15 * s), b.lost(7 * s));
    try testing.expectEqual(@as(i64, 31 * s), b.lost(15 * s));
    try testing.expectEqual(@as(i64, 61 * s), b.lost(31 * s));
    try testing.expect(!b.failed(61 * s - 1));
    try testing.expectEqual(@as(i64, 91 * s), b.lost(61 * s));
    try testing.expect(b.failed(61 * s));
    try testing.expectEqual(@as(i64, 121 * s), b.lost(91 * s));
    b.up(100 * s);
    try testing.expect(!b.failed(100 * s));
    try testing.expectEqual(@as(i64, 135 * s), b.lost(105 * s));
    try testing.expect(!b.failed(160 * s));
    try testing.expect(b.failed(166 * s));
    b.up(200 * s);
    try testing.expectEqual(@as(i64, 210 * s), b.lost(210 * s));
    try testing.expectEqual(@as(i64, 211 * s), b.lost(210 * s));
    b.restart();
    try testing.expect(!b.failed(300 * s));
    try testing.expectEqual(@as(i64, 301 * s), b.lost(300 * s));
    try testing.expect(!b.failed(360 * s));
    try testing.expect(b.failed(361 * s));
    var quick: Backoff = .{ .waits_ms = &.{ 1, 2 } };
    try testing.expectEqual(@as(i64, 1), quick.lost(0));
    try testing.expectEqual(@as(i64, 3), quick.lost(1));
    try testing.expectEqual(@as(i64, 5), quick.lost(3));
    try testing.expect(quick.failed(3));
    var first: Backoff = .{};
    first.dialling(500 * s);
    try testing.expect(!first.failed(561 * s - 1));
    try testing.expect(first.failed(561 * s));
    first.hold(600 * s);
    try testing.expect(!first.failed(1161 * s - 1));
    try testing.expect(first.failed(1161 * s));

    const Waiter = struct {
        asked: [2]i32 = .{ 0, 0 },
        sleeps: usize = 0,
        retry_after: ?usize = null,
        at: i64 = 0,

        fn sleep(self: *@This(), timeout_ms: i32) bool {
            self.asked[self.sleeps] = timeout_ms;
            self.sleeps += 1;
            self.at += @max(timeout_ms, 0);
            return self.sleeps < self.asked.len;
        }

        fn now(self: *@This()) i64 {
            return self.at;
        }

        fn retried(self: *@This()) bool {
            return self.retry_after == self.sleeps;
        }
    };
    var long: Backoff = .{ .waits_ms = &.{90 * s} };
    var stopped: Waiter = .{};
    try testing.expect(!long.waitOut(&stopped));
    try testing.expectEqual(@as(i32, 60 * s), stopped.asked[0]);
    try testing.expectEqual(@as(i32, 30 * s), stopped.asked[1]);
    var due: Backoff = .{ .waits_ms = &.{0} };
    var idle: Waiter = .{};
    try testing.expect(due.waitOut(&idle));
    try testing.expectEqual(@as(usize, 0), idle.sleeps);
    var retried: Backoff = .{ .waits_ms = &.{60 * s} };
    var pressed: Waiter = .{ .retry_after = 1 };
    try testing.expect(retried.waitOut(&pressed));
    try testing.expectEqual(@as(usize, 1), pressed.sleeps);
    try testing.expectEqual(@as(usize, 0), retried.failures);
    var endless: Backoff = .{};
    var waiting: Waiter = .{ .retry_after = 1 };
    try testing.expect(endless.waitUntil(null, &waiting));
    try testing.expectEqual(@as(i32, -1), waiting.asked[0]);
}

test "keepalive pings every 30 s and gives up 45 s after the first ping with nothing received since, bytes of any kind counting as an answer and a count that didn't move as none; a ping asked for now is due at once, one out or not, and however often it is asked for doesn't put off the giving up; the link up again gives up an unanswered ping at once, unless an answer was heard, and else pings; a silent control link ends as timed out with no close frame, and one woken with an answer already in reads it, as does one whose answer came in during a send that outlasts the wait for it; a send the peer takes none of ends the link as timed out after 10 s, a Retry or a pause already resumed meanwhile or not, and at once when the host is paused or stopped; a request over the host's limit isn't sent and is answered too_large" {
    const s = 1000;
    var k = Keepalive.init(0, 0);
    try testing.expectEqual(@as(i32, 30 * s), k.waitMs(0));
    try testing.expectEqual(@as(?Keepalive.Due, null), k.due(30 * s - 1));
    try testing.expectEqual(@as(?Keepalive.Due, .ping), k.due(30 * s));
    try testing.expectEqual(@as(?Keepalive.Due, .ping), k.due(60 * s));
    try testing.expectEqual(@as(i32, 15 * s), k.waitMs(60 * s));
    k.heard(0);
    try testing.expectEqual(@as(?Keepalive.Due, null), k.due(75 * s - 1));
    var answered = k;
    try testing.expectEqual(@as(?Keepalive.Due, .give_up), k.due(75 * s));
    answered.heard(1);
    try testing.expectEqual(@as(?Keepalive.Due, null), answered.due(75 * s));
    try testing.expectEqual(@as(?Keepalive.Due, .ping), answered.due(90 * s));

    var now = Keepalive.init(0, 0);
    now.pingNow(10 * s);
    try testing.expectEqual(@as(?Keepalive.Due, .ping), now.due(10 * s));
    for ([_]i64{ 20, 30, 40, 50 }) |at| {
        now.pingNow(at * s);
        try testing.expectEqual(@as(?Keepalive.Due, .ping), now.due(at * s));
    }
    try testing.expectEqual(@as(?Keepalive.Due, null), now.due(55 * s - 1));
    try testing.expectEqual(@as(?Keepalive.Due, .give_up), now.due(55 * s));

    var back = Keepalive.init(0, 0);
    back.linkUp(10 * s);
    try testing.expectEqual(@as(?Keepalive.Due, .ping), back.due(10 * s));
    var answers = back;
    back.linkUp(11 * s);
    try testing.expectEqual(@as(?Keepalive.Due, .give_up), back.due(11 * s));
    answers.linkUp(11 * s);
    answers.heard(1);
    try testing.expectEqual(@as(?Keepalive.Due, null), answers.due(11 * s));

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const key = "nom host serve keys!";
    const accepted = try test_peer.accept101(arena, key[0..16].*, control.subprotocol);
    var line: Line = .{ .alloc = testing.allocator, .tries = &.{}, .expect = .{}, .wake = .{ .func = test_data.noWake }, .thread = try .init() };
    defer line.thread.close();
    var silent: test_peer.Driven = undefined;
    try silent.initWith(testing.allocator, key, accepted, .{});
    defer silent.deinit();
    try silent.client.connect("/api/control", "localhost", control.subprotocol);
    silent.wait.most_calls = 20;
    try testing.expectEqual(DownReason.timed_out, line.serve(&silent.client, 1));
    const closes = try test_peer.unmaskClientFrames(arena, silent.writer.written(), 0x8);
    try testing.expectEqual(@as(usize, 0), closes.len);

    const pong = try test_peer.peerFrame(arena, 0x8A, "");
    var reader = test_peer.ChunkedReader.init(&.{try std.mem.concat(arena, u8, &.{ accepted, pong })});
    var asked: test_peer.Driven = undefined;
    try asked.initReader(testing.allocator, key, &reader.interface, .{});
    defer asked.deinit();
    try asked.client.connect("/api/control", "localhost", control.subprotocol);
    asked.wait.ready_result = .extra;
    asked.wait.most_calls = 20;
    try testing.expectEqual(DownReason.host_closed, line.serve(&asked.client, 1));

    const SlowSend = struct {
        driven: *test_peer.Driven,
        waits: usize = 0,
        const paste: [200]u8 = @splat('x');

        fn sendNow(self: *@This(), bytes: []const u8) wsc.Send.Error!usize {
            if (bytes.len > paste.len) self.driven.clock.mono_ms += Keepalive.answer_ms;
            return self.driven.send.sendNow(bytes);
        }
        fn ready(self: *@This(), extra: []std.posix.pollfd, timeout_ms: i32) wsc.Wait.Error!wsc.Readiness {
            self.waits += 1;
            if (self.waits > 2) return .readable;
            if (self.waits == 2) {
                for (extra) |*fd| fd.revents = fd.events;
                return .extra;
            }
            self.driven.clock.mono_ms += timeout_ms;
            return .timed_out;
        }
        fn writable(_: *@This(), _: []std.posix.pollfd, _: i32) wsc.Wait.Error!wsc.Writability {
            return .timed_out;
        }
    };
    var late = test_peer.ChunkedReader.init(&.{ accepted, pong });
    var sending: test_peer.Driven = undefined;
    try sending.initReader(testing.allocator, key, &late.interface, .{});
    defer sending.deinit();
    try sending.client.connect("/api/control", "localhost", control.subprotocol);
    var slow: SlowSend = .{ .driven = &sending };
    sending.client.send = wsc.Send.init(&slow, SlowSend.sendNow);
    sending.client.wait = wsc.Wait.init(&slow, SlowSend.ready, SlowSend.writable);
    defer line.shared.value.outbox.deinit(testing.allocator);
    try line.shared.value.outbox.append(testing.allocator, .{ .gen = 1, .id = 1, .text = try testing.allocator.dupe(u8, &SlowSend.paste) });
    const over_the_limit: [1025]u8 = @splat('x');
    try line.shared.value.outbox.append(testing.allocator, .{ .gen = 1, .id = 2, .text = try testing.allocator.dupe(u8, &over_the_limit) });
    defer line.shared.value.inbox.deinit(testing.allocator);
    try testing.expectEqual(DownReason.host_closed, line.serve(&sending.client, 1));
    const told = line.shared.value.inbox.pop().?;
    defer told.deinit(testing.allocator);
    const refused = (try control.decode(arena, told.message.text)).response;
    try testing.expectEqualStrings("2", refused.id);
    try testing.expectEqual(control.ErrorCode.too_large, refused.body.err.code);

    const FullSocket = struct {
        clock: *test_peer.FakeClock,
        host: *Host,
        meanwhile: Meanwhile,

        const Meanwhile = enum { nothing, retry, pause_and_resume, pause, stop };

        fn sendNow(_: *@This(), _: []const u8) wsc.Send.Error!usize {
            return 0;
        }
        fn ready(self: *@This(), _: []std.posix.pollfd, timeout_ms: i32) wsc.Wait.Error!wsc.Readiness {
            self.clock.mono_ms += timeout_ms;
            return .timed_out;
        }
        fn writable(self: *@This(), extra: []std.posix.pollfd, timeout_ms: i32) wsc.Wait.Error!wsc.Writability {
            switch (self.meanwhile) {
                .nothing => {},
                .retry => self.host.retryNow(.by_person),
                .pause_and_resume => {
                    self.host.pause();
                    self.host.resumeLink();
                },
                .pause => self.host.pause(),
                .stop => {
                    self.host.line.thread.stopping.store(true, .release);
                    self.host.line.thread.cut();
                },
            }
            if ((os.wait(extra, 0) catch return error.WaitFailed) == .ready) return .extra;
            self.clock.mono_ms += timeout_ms;
            return .timed_out;
        }
    };
    const stalls = [_]struct { meanwhile: FullSocket.Meanwhile, want: DownReason, waited_ms: i64 }{
        .{ .meanwhile = .nothing, .want = .timed_out, .waited_ms = 10 * s },
        .{ .meanwhile = .retry, .want = .timed_out, .waited_ms = 10 * s },
        .{ .meanwhile = .pause_and_resume, .want = .timed_out, .waited_ms = 10 * s },
        .{ .meanwhile = .pause, .want = .host_closed, .waited_ms = 0 },
        .{ .meanwhile = .stop, .want = .host_closed, .waited_ms = 0 },
    };
    for (stalls) |case| {
        errdefer std.debug.print("a full socket, meanwhile {t}\n", .{case.meanwhile});
        var stalled: Host = .{ .line = .{ .alloc = testing.allocator, .tries = &.{}, .expect = .{}, .wake = .{ .func = test_data.noWake }, .thread = try .init() } };
        defer stalled.line.thread.close();
        var full: test_peer.Driven = undefined;
        try full.initWith(testing.allocator, key, accepted, .{});
        defer full.deinit();
        try full.client.connect("/api/control", "localhost", control.subprotocol);
        full.client.halt_fd = stalled.line.thread.halt[0];
        var socket: FullSocket = .{ .clock = &full.clock, .host = &stalled, .meanwhile = case.meanwhile };
        full.client.send = .init(&socket, FullSocket.sendNow);
        full.client.wait = .init(&socket, FullSocket.ready, FullSocket.writable);
        const began = full.clock.mono_ms + Keepalive.period_ms;
        try testing.expectEqual(case.want, stalled.line.serve(&full.client, 1));
        try testing.expectEqual(case.waited_ms, full.clock.mono_ms - began);
    }
}

test "Retry ends the wait between attempts at once and starts the backoff over, and a pause ends it; a Retry during a dial or a bootstrap dials again at once with no down and the same token, and the waits after it run from the first; a poke alone ends no dial; a host that never answers is failed at its deadline, not at its dial's timeout" {
    var line: Line = .{ .alloc = testing.allocator, .tries = &.{}, .expect = .{}, .wake = .{ .func = test_data.noWake }, .thread = try .init() };
    defer line.thread.close();
    var backoff: Backoff = .{ .failures = 3, .trying_since_ms = 0 };
    line.thread.poke();
    var t0 = os.now();
    _ = backoff.waitUntil(t0 + 150, &line);
    try testing.expect(os.now() - t0 >= 150);
    try testing.expectEqual(@as(usize, 3), backoff.failures);
    line.retryNow(.by_person);
    t0 = os.now();
    _ = backoff.waitUntil(t0 + 60_000, &line);
    try testing.expect(os.now() - t0 < 1000);
    try testing.expectEqual(@as(usize, 0), backoff.failures);
    try testing.expectEqual(@as(?i64, null), backoff.trying_since_ms);
    try testing.expect(!line.retry_now.load(.acquire));
    line.retryNow(.by_person);
    _ = backoff.waitUntil(null, &line);
    line.paused.store(true, .release);
    line.thread.poke();
    t0 = os.now();
    try testing.expect(!backoff.waitUntil(t0 + 1500, &line));
    try testing.expect(os.now() - t0 < 1000);
    line.paused.store(false, .release);

    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const waits = [_]i64{ 50, 100, 200 };
    const h = try Host.create(testing.allocator, &.{.{ .unix = "/nonexistent/nom-test/server.sock" }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &waits });
    defer h.destroy();
    var seen: std.ArrayList(In.Down) = .empty;
    defer seen.deinit(testing.allocator);
    const trying = try test_data.nthDown(h, wake, &seen, 0);
    try testing.expect(!trying.failed);
    try testing.expectEqual(DownReason.refused, trying.reason);
    var n: usize = 0;
    while (n < 50 and !(try test_data.nthDown(h, wake, &seen, n)).failed) n += 1;
    try testing.expect(n >= 3);
    try testing.expect(seen.items[n].failed);
    try testing.expectEqual(trying.since_wall_ms, seen.items[n].since_wall_ms);
    try testing.expect((try test_data.nthDown(h, wake, &seen, n + 1)).failed);
    h.retryNow(.by_person);
    const pressed = seen.items.len;
    n = pressed;
    while (n < pressed + 4 and (try test_data.nthDown(h, wake, &seen, n)).failed) n += 1;
    try testing.expect(!(try test_data.nthDown(h, wake, &seen, n)).failed);
    try testing.expectEqual(trying.since_wall_ms, seen.items[n].since_wall_ms);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mute_server = try address.listen(os.io(), .{});
    defer mute_server.socket.close(os.io());
    var mute_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(mute_wake);
    const mute = try Host.create(testing.allocator, &.{.{ .tcp = .{ .host = "127.0.0.1", .port = mute_server.socket.address.getPort(), .tls = false } }}, .{}, .{ .ctx = &mute_wake, .func = test_data.pipeWake }, .{ .waits_ms = &waits });
    defer mute.destroy();
    var mute_seen: std.ArrayList(In.Down) = .empty;
    defer mute_seen.deinit(testing.allocator);
    const dialled = os.now();
    try testing.expect((try test_data.nthDown(mute, mute_wake, &mute_seen, 0)).failed);
    try testing.expect(os.now() - dialled < 4000);

    var held_server = try address.listen(os.io(), .{});
    var listening = true;
    defer if (listening) held_server.socket.close(os.io());
    var held_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(held_wake);
    const stepped = [_]i64{ 400, 2000, 60_000 };
    const held = try Host.create(testing.allocator, &.{.{ .tcp = .{ .host = "127.0.0.1", .port = held_server.socket.address.getPort(), .tls = false } }}, .{}, .{ .ctx = &held_wake, .func = test_data.pipeWake }, .{ .waits_ms = &stepped });
    defer held.destroy();
    try testing.expect(test_log.readyWithin(held_server.socket.handle, 5000));
    var first_dial = try held_server.accept(os.io());
    defer first_dial.close(os.io());
    held.pingNow();
    try testing.expect(!test_log.readyWithin(held_server.socket.handle, 300));
    try testing.expect(!test_log.readyWithin(held_wake[0], 0));
    held.retryNow(.by_person);
    try testing.expect(test_log.readyWithin(held_server.socket.handle, 1000));
    try testing.expect(!test_log.readyWithin(held_wake[0], 300));
    held_server.socket.close(os.io());
    listening = false;
    var held_seen: std.ArrayList(In.Down) = .empty;
    defer held_seen.deinit(testing.allocator);
    _ = try test_data.nthDown(held, held_wake, &held_seen, 0);
    const lost_at = os.now();
    _ = try test_data.nthDown(held, held_wake, &held_seen, 1);
    const first_wait = os.now() - lost_at;
    _ = try test_data.nthDown(held, held_wake, &held_seen, 2);
    const second_wait = os.now() - lost_at - first_wait;
    try testing.expect(first_wait >= 200);
    try testing.expect(first_wait < 2000);
    try testing.expect(second_wait >= 1600);

    var booting_server = try address.listen(os.io(), .{});
    defer booting_server.socket.close(os.io());
    var booting_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(booting_wake);
    const long = [_]i64{60_000};
    const booting = try Host.create(testing.allocator, &.{.{ .tcp = .{ .host = "127.0.0.1", .port = booting_server.socket.address.getPort(), .tls = false } }}, .{}, .{ .ctx = &booting_wake, .func = test_data.pipeWake }, .{ .waits_ms = &long });
    defer booting.destroy();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var welcomed = try booting_server.accept(os.io());
    defer welcomed.close(os.io());
    _ = try test_data.hearHello(arena.allocator(), welcomed.socket.handle);
    try os.writeAll(welcomed.socket.handle, try test_peer.peerFrame(arena.allocator(), 0x81, test_data.welcome_text));
    try testing.expect(test_log.readyWithin(welcomed.socket.handle, 5000));
    booting.retryNow(.by_person);
    try testing.expect(test_log.readyWithin(booting_server.socket.handle, 5000));
    var again = try booting_server.accept(os.io());
    defer again.close(os.io());
    const hello = try test_data.hearHello(arena.allocator(), again.socket.handle);
    try testing.expect(std.mem.indexOf(u8, hello, "\"reconnect_token\":\"kept\"") != null);
    try testing.expect(!test_log.readyWithin(booting_wake[0], 0));
}

test "a host with several addresses: one whose failure waits for the person is started once, by the schedule or by a wake, until a Retry or a pause's end starts it again, and every down says its reason and its try, whether it is first or second, while the other is dialled on; the host needs a Retry only once every address does; a tunnel whose socket can't be dialled is closed" {
    var fake = try test_data.FakeRex.install();
    defer fake.remove();
    var found: [4096]u8 = undefined;
    try testing.expect(std.mem.startsWith(u8, @import("forward.zig").Forwards.rexPath(&found).?, fake.dir));
    const login = "ssh://login.invalid";
    const far = "ssh://far.invalid";
    const quick = [_]i64{ 20, 20, 20, 60_000 };
    const pressed = struct {
        fn next(h: *Host, wake: [2]std.posix.fd_t, seen: *std.ArrayList(In.Down), retried: u32) !In.Down {
            var n = seen.items.len;
            while ((try test_data.nthDown(h, wake, seen, n)).retried < retried) n += 1;
            return test_data.nthDown(h, wake, seen, n + 1);
        }
    }.next;
    var lone_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(lone_wake);
    const lone = try Host.create(testing.allocator, &.{.{ .ssh = "ssh://lone.invalid" }}, .{}, .{ .ctx = &lone_wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{60_000} });
    defer lone.destroy();
    var lone_seen: std.ArrayList(In.Down) = .empty;
    defer lone_seen.deinit(testing.allocator);
    try testing.expectEqual(DownReason.refused, (try test_data.nthDown(lone, lone_wake, &lone_seen, 0)).reason);
    var socket: ssh_tunnel.Socket = undefined;
    try testing.expectError(error.SshFailed, ssh_tunnel.socketOf(lone.line.tries[0].ssh, &socket));

    for ([_][2][]const u8{ .{ login, far }, .{ far, login } }, 0..) |addresses, at| {
        errdefer std.debug.print("login at {d}\n", .{at});
        var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        defer os.closePipe(wake);
        const h = try Host.create(testing.allocator, &.{ .{ .ssh = addresses[0] }, .{ .ssh = addresses[1] } }, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &quick });
        defer h.destroy();
        var seen: std.ArrayList(In.Down) = .empty;
        defer seen.deinit(testing.allocator);
        _ = try test_data.nthDown(h, wake, &seen, 2);
        try testing.expectEqual(@as(usize, 1), try fake.starts(login));
        try testing.expect(try fake.starts(far) >= 3);
        for (seen.items) |down| {
            try testing.expectEqual(DownReason.ssh_login, down.reason);
            try testing.expectEqual(at, down.try_index);
            try testing.expect(!down.needs_retry);
        }
        h.retryNow(.by_wake);
        try testing.expectEqual(DownReason.ssh_login, (try pressed(h, wake, &seen, 1)).reason);
        try testing.expectEqual(@as(usize, 1), try fake.starts(login));
        h.retryNow(.by_person);
        _ = try pressed(h, wake, &seen, 2);
        try testing.expect(try fake.starts(login) > 1);
        try fake.tmp.dir.deleteFile(os.io(), login["ssh://".len..]);
        try fake.tmp.dir.deleteFile(os.io(), far["ssh://".len..]);
    }

    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const locked = try Host.create(testing.allocator, &.{ .{ .ssh = login }, .{ .ssh = "ssh://login2.invalid" } }, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &quick });
    defer locked.destroy();
    var locked_seen: std.ArrayList(In.Down) = .empty;
    defer locked_seen.deinit(testing.allocator);
    try testing.expect((try test_data.nthDown(locked, wake, &locked_seen, 0)).needs_retry);
    try testing.expect(!test_log.readyWithin(wake[0], 300));
    locked.pause();
    try test_data.awaitIn(locked, wake, .paused);
    locked.resumeLink();
    _ = try test_data.nthDown(locked, wake, &locked_seen, 1);
    try testing.expectEqual(@as(usize, 2), try fake.starts(login));
}

test "a login ssh waits on ends with its attempt, at a Retry and at a pause, and the schedule starts no other meanwhile; the time it waited counts neither against the attempt nor against the host's trying" {
    var fake = try test_data.FakeRex.install();
    defer fake.remove();
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const waits = "ssh://waits.invalid";
    const h = try Host.create(testing.allocator, &.{.{ .ssh = waits }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{250} });
    defer h.destroy();
    var heard: std.ArrayList(u8) = .empty;
    defer heard.deinit(testing.allocator);
    try test_data.awaitHeard(h, wake, &heard, "!");
    try testing.expect(!test_log.readyWithin(wake[0], 400));
    h.retryNow(.by_person);
    try test_data.awaitHeard(h, wake, &heard, "!.!");
    try testing.expectEqual(@as(usize, 2), try fake.starts(waits));
    h.pause();
    try test_data.awaitHeard(h, wake, &heard, "!.!.p");

    const slow = try Host.create(testing.allocator, &.{.{ .ssh = "ssh://slow.invalid" }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{300} });
    defer slow.destroy();
    var seen: std.ArrayList(In.Down) = .empty;
    defer seen.deinit(testing.allocator);
    const down = try test_data.nthDown(slow, wake, &seen, 0);
    try testing.expectEqual(DownReason.refused, down.reason);
    try testing.expect(!down.failed);
}

test "a question ssh asks takes one answer, for its own serial, wiped once it is sent; a refusal waits for a Retry, and a Retry ends the question; a cancel ends the login, with its helper, while the question waits, once it is answered and between tries, and holds only the address that asked, but does nothing to a host that is up; after an answer ssh can't connect after, the next attempt's question says the login timed out if it was late, else that the connection dropped, until a cancel or a disconnect; a helper given an answer stays across dropped and frozen links, a network change and a later question, and a changed host key, Retry, a cancel, a pause and the host's removal each end it, while one that asked nothing is replaced at each drop" {
    var fake = try test_data.FakeRex.install();
    defer fake.remove();
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const asks = "ssh://asks.invalid";
    const h = try Host.create(testing.allocator, &.{.{ .ssh = asks }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    defer h.destroy();
    var heard: std.ArrayList(u8) = .empty;
    defer heard.deinit(testing.allocator);
    try test_data.awaitHeard(h, wake, &heard, "1");
    h.answer(9, "stale", false);
    const untaken = h.line.shared.lock().answer.given;
    h.line.shared.unlock();
    try testing.expectEqual(@as(?ssh_tunnel.Reply, null), untaken);
    h.answer(1, "a\"b", false);
    try test_data.awaitHeard(h, wake, &heard, "1d");
    const sent = h.line.shared.lock().answer.text;
    h.line.shared.unlock();
    try testing.expect(std.mem.allEqual(u8, &sent, 0));
    h.retryNow(.by_person);
    try test_data.awaitHeard(h, wake, &heard, "1d2");
    h.retryNow(.by_person);
    try test_data.awaitHeard(h, wake, &heard, "1d2,3");
    h.cancelLogin();
    try test_data.awaitHeard(h, wake, &heard, "1d2,3,c");
    try testing.expect(!test_log.readyWithin(wake[0], 100));
    try testing.expectEqual(@as(usize, 3), try fake.starts(asks));

    const kept = try Host.create(testing.allocator, &.{.{ .ssh = "ssh://keeps.invalid" }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    defer kept.destroy();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(kept, wake, &heard, "1");
    kept.answer(1, "x", false);
    try test_data.awaitHeard(kept, wake, &heard, "1!");
    kept.cancelLogin();
    try test_data.awaitHeard(kept, wake, &heard, "1!.c");
    try testing.expect(try fake.gone("helper"));
    kept.cancelLogin();
    try testing.expect(!test_log.readyWithin(wake[0], 100));

    const drops = "ssh://drops.invalid";
    const far = "ssh://far.invalid";
    const between = try Host.create(testing.allocator, &.{ .{ .ssh = drops }, .{ .ssh = far } }, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{60_000} });
    defer between.destroy();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(between, wake, &heard, "1");
    between.answer(1, "x", false);
    try test_data.awaitHeard(between, wake, &heard, "1d");
    between.cancelLogin();
    try test_data.awaitHeard(between, wake, &heard, "1dc");
    try testing.expectEqual(@as(usize, 1), try fake.starts(drops));
    try testing.expectEqual(@as(usize, 2), try fake.starts(far));
    between.retryNow(.by_person);
    try test_data.awaitHeard(between, wake, &heard, "1dc2");

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const address = try std.Io.net.UnixAddress.init(try std.fs.path.join(arena.allocator(), &.{ fake.dir, "s" }));
    var server = try address.listen(os.io(), .{});
    defer server.socket.close(os.io());
    const served = try Host.create(testing.allocator, &.{.{ .ssh = "ssh://serves.invalid" }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    defer served.destroy();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(served, wake, &heard, "1");
    served.answer(1, "x", false);
    const link = try test_data.bringUp(arena.allocator(), &server, served, wake);
    served.cancelLogin();
    link.close(os.io());
    try test_data.awaitHeard(served, wake, &heard, "1d2");

    const stays = "ssh://stays.invalid";
    const back = "{\"type\":\"state\",\"state\":\"ready\",\"mode\":\"forward\"}\n";
    const signed_in = try Host.create(testing.allocator, &.{.{ .ssh = stays }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    var listed = true;
    defer if (listed) signed_in.destroy();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "1");
    signed_in.answer(1, "x", false);
    for (0..2) |_| {
        const up = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
        try fake.say(test_data.FakeRex.reconnecting("connect"));
        signed_in.retryNow(.by_person);
        up.close(os.io());
        try testing.expect(!test_log.readyWithin(server.socket.handle, 200));
        signed_in.retryNow(.by_wake);
        try testing.expect(!test_log.readyWithin(server.socket.handle, 100));
        try testing.expectEqual(@as(usize, 1), try fake.starts(stays));
        try fake.say(back);
    }
    const frozen = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
    for (0..50) |_| {
        signed_in.pingNow();
        if (test_log.readyWithin(frozen.socket.handle, 100)) break;
    } else return error.TestNeverPinged;
    try testing.expect(!try fake.childEnded(0));
    _ = clock_state.ahead_ms.fetchAdd(Keepalive.answer_ms, .monotonic);
    defer clock_state.ahead_ms.store(0, .monotonic);
    signed_in.pingNow();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "d");
    try testing.expect(try fake.childEnded(5000));
    try testing.expect(!test_log.readyWithin(server.socket.handle, 200));
    try testing.expect(!try fake.gone("helper"));
    try fake.say(test_data.FakeRex.reconnecting("connect") ++ "{\"type\":\"prompt\",\"id\":\"9\",\"kind\":\"secret\",\"text\":\"code:\",\"pid\":4}\n");
    frozen.close(os.io());
    try test_data.awaitHeard(signed_in, wake, &heard, "d2");
    try fake.tmp.dir.writeFile(os.io(), .{ .sub_path = "after_answer", .data = test_data.FakeRex.reconnecting("other") ++ "{\"type\":\"prompt\",\"id\":\"10\",\"kind\":\"secret\",\"text\":\"code:\",\"pid\":5}\n" });
    signed_in.answer(2, "x", true);
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "3t");
    try fake.tmp.dir.writeFile(os.io(), .{ .sub_path = "after_answer", .data = "{\"type\":\"prompt\",\"id\":\"11\",\"kind\":\"secret\",\"text\":\"code:\",\"pid\":6}\n{\"type\":\"done\",\"id\":\"11\"}\n" });
    signed_in.answer(3, "x", true);
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "4t,");
    signed_in.retryNow(.by_wake);
    try testing.expect(!test_log.readyWithin(server.socket.handle, 100));
    try testing.expectEqual(@as(usize, 1), try fake.starts(stays));
    try fake.say(back);
    const last = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
    try fake.say(test_data.FakeRex.reconnecting("host_key"));
    last.close(os.io());
    var ends: std.ArrayList(In.Down) = .empty;
    defer ends.deinit(testing.allocator);
    while ((try test_data.nthDown(signed_in, wake, &ends, ends.items.len)).reason != .ssh_host_key) {}
    try testing.expect(try fake.gone("helper"));

    signed_in.retryNow(.by_person);
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "5");
    signed_in.answer(5, "x", false);
    const dropped = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
    const waiting = try fake.pid("helper");
    try fake.say(test_data.FakeRex.reconnecting("connect"));
    heard.clearRetainingCapacity();
    dropped.close(os.io());
    try test_data.awaitHeard(signed_in, wake, &heard, "d");
    signed_in.retryNow(.by_person);
    try test_data.awaitHeard(signed_in, wake, &heard, "d6");
    try testing.expect(test_data.FakeRex.exited(waiting));
    signed_in.answer(6, "x", false);
    const resting = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
    defer resting.close(os.io());
    signed_in.pause();
    try test_data.awaitIn(signed_in, wake, .paused);
    try testing.expect(try fake.gone("helper"));
    signed_in.resumeLink();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(signed_in, wake, &heard, "7");
    signed_in.answer(7, "x", false);
    const removed = try test_data.bringUp(arena.allocator(), &server, signed_in, wake);
    defer removed.close(os.io());
    signed_in.destroy();
    listed = false;
    try testing.expect(try fake.gone("helper"));

    const both = try Host.create(testing.allocator, &.{ .{ .ssh = stays }, .{ .ssh = "ssh://away" } }, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(both, wake, &heard, "1");
    both.answer(1, "x", false);
    const greeting = try server.accept(os.io());
    defer greeting.close(os.io());
    both.cancelLogin();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(both, wake, &heard, "c");
    try testing.expect(try fake.gone("helper"));
    both.destroy();

    const keyed = try Host.create(testing.allocator, &.{.{ .ssh = "ssh://keyed" }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{20} });
    defer keyed.destroy();
    for (1..3) |logins| {
        const up = try test_data.bringUp(arena.allocator(), &server, keyed, wake);
        try testing.expectEqual(logins, try fake.starts("ssh://keyed"));
        up.close(os.io());
    }

    const late = try Host.create(testing.allocator, &.{.{ .ssh = drops }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .waits_ms = &.{60_000} });
    defer late.destroy();
    heard.clearRetainingCapacity();
    try test_data.awaitHeard(late, wake, &heard, "1");
    late.answer(1, "x", true);
    try test_data.awaitHeard(late, wake, &heard, "1d");
    late.retryNow(.by_person);
    try test_data.awaitHeard(late, wake, &heard, "1d2t");
    late.answer(2, "x", false);
    try test_data.awaitHeard(late, wake, &heard, "1d2td");
    late.retryNow(.by_person);
    try test_data.awaitHeard(late, wake, &heard, "1d2td3x");
    late.answer(3, "x", true);
    try test_data.awaitHeard(late, wake, &heard, "1d2td3xd");
    late.pause();
    try test_data.awaitHeard(late, wake, &heard, "1d2td3xdp");
    late.cancelLogin();
    late.resumeLink();
    try test_data.awaitHeard(late, wake, &heard, "1d2td3xdp4");
}

test "a host started paused dials nothing and says paused, dials once resumed, and a pause ends its connection and rests it again; a pause and a destroy end one whose peer reads nothing at once, its socket full" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try address.listen(os.io(), .{});
    defer server.socket.close(os.io());
    const port = server.socket.address.getPort();
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const h = try Host.create(testing.allocator, &.{.{ .tcp = .{ .host = "127.0.0.1", .port = port, .tls = false } }}, .{}, .{ .ctx = &wake, .func = test_data.pipeWake }, .{ .paused = true });
    var held = true;
    defer if (held) h.destroy();
    try test_data.awaitIn(h, wake, .paused);
    try testing.expect(!test_log.readyWithin(server.socket.handle, 250));
    h.resumeLink();
    try testing.expect(test_log.readyWithin(server.socket.handle, 5000));
    h.pause();
    try test_data.awaitIn(h, wake, .paused);
    var unanswered = try server.accept(os.io());
    unanswered.close(os.io());

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const more_than_fits = try arena.allocator().alloc(u8, 8 << 20);
    @memset(more_than_fits, '1');
    h.resumeLink();
    var paused = try test_data.bringUp(arena.allocator(), &server, h, wake);
    defer paused.close(os.io());
    _ = h.send("fill", more_than_fits);
    try testing.expect(test_log.readyWithin(paused.socket.handle, 5000));
    var t0 = os.now();
    h.pause();
    try test_data.awaitIn(h, wake, .paused);
    try testing.expect(os.now() - t0 < 1000);
    h.resumeLink();
    var destroyed = try test_data.bringUp(arena.allocator(), &server, h, wake);
    defer destroyed.close(os.io());
    _ = h.send("fill", more_than_fits);
    try testing.expect(test_log.readyWithin(destroyed.socket.handle, 5000));
    held = false;
    t0 = os.now();
    h.destroy();
    try testing.expect(os.now() - t0 < 1000);
}

test "a TLS handshake the server never answers ends at once when the host is destroyed" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try address.listen(os.io(), .{});
    defer server.socket.close(os.io());
    const port = server.socket.address.getPort();
    const h = try Host.create(testing.allocator, &.{.{ .tcp = .{ .host = "127.0.0.1", .port = port, .tls = true } }}, .{}, .{ .func = test_data.noWake }, .{});
    try testing.expect(test_log.readyWithin(server.socket.handle, 5000));
    const t0 = os.now();
    h.destroy();
    try testing.expect(os.now() - t0 < 1000);
}

test "a listed try refuses the window's own host and a host other than listed" {
    const e: Expect = .{ .host_id = "b", .not_host_id = "a" };
    try testing.expectError(error.OwnHost, e.check("a"));
    try testing.expectError(error.OtherHost, e.check("c"));
    try e.check("b");
    try (Expect{}).check("anything");
    try testing.expectEqual(DownReason.unknown_host, DownReason.of(error.UnknownHost));
    try testing.expectEqualStrings("no host by that name", DownReason.unknown_host.phrase());
    try testing.expect(!DownReason.of(error.OtherHost).linkBroke() and !DownReason.of(error.MalformedMessage).linkBroke());
    try testing.expect(DownReason.of(error.EndOfStream).linkBroke() and DownReason.of(error.ReadTimedOut).linkBroke());
    const cases = [_]struct { err: anyerror, want: DownReason }{
        .{ .err = error.TlsAlert, .want = .tls },
        .{ .err = error.CertificateIssuerNotFound, .want = .tls },
        .{ .err = error.Forbidden, .want = .rejected },
        .{ .err = error.TlsConnectionTruncated, .want = .host_closed },
        .{ .err = error.WriteStalled, .want = .timed_out },
        .{ .err = error.NetworkUnreachable, .want = .no_route },
        .{ .err = error.HostUnreachable, .want = .host_unreachable },
        .{ .err = error.SshUnreachable, .want = .ssh_unreachable },
        .{ .err = error.SshLogin, .want = .ssh_login },
        .{ .err = error.SshAnswerRefused, .want = .ssh_answer_refused },
        .{ .err = error.SshHostKey, .want = .ssh_host_key },
        .{ .err = error.SshNoRex, .want = .ssh_no_rex },
        .{ .err = error.SshNoServer, .want = .ssh_no_server },
        .{ .err = error.SshNeedsRex, .want = .ssh_needs_rex },
        .{ .err = error.SshFailed, .want = .ssh_failed },
    };
    for (cases) |case| try testing.expectEqual(case.want, DownReason.of(case.err));
    try testing.expect(DownReason.tls.retried() and DownReason.rejected.retried());
    const by_hand = [_]struct { reason: DownReason, retried: bool }{
        .{ .reason = .ssh_unreachable, .retried = true },
        .{ .reason = .ssh_login, .retried = false },
        .{ .reason = .ssh_answer_refused, .retried = false },
        .{ .reason = .ssh_cancelled, .retried = false },
        .{ .reason = .ssh_host_key, .retried = false },
        .{ .reason = .ssh_no_rex, .retried = false },
        .{ .reason = .ssh_no_server, .retried = true },
        .{ .reason = .ssh_needs_rex, .retried = false },
        .{ .reason = .ssh_failed, .retried = true },
    };
    for (by_hand) |case| {
        try testing.expectEqual(case.retried, case.reason.retried());
        try testing.expectEqual(case.retried, case.reason.fixesItself());
    }
    const fixed = [_]struct { reason: DownReason, fixes: bool }{
        .{ .reason = .refused, .fixes = true },
        .{ .reason = .host_closed, .fixes = true },
        .{ .reason = .timed_out, .fixes = true },
        .{ .reason = .no_route, .fixes = true },
        .{ .reason = .host_unreachable, .fixes = true },
        .{ .reason = .unknown_host, .fixes = true },
        .{ .reason = .incompatible, .fixes = false },
        .{ .reason = .own_host, .fixes = false },
        .{ .reason = .other_host, .fixes = false },
        .{ .reason = .rejected, .fixes = false },
        .{ .reason = .tls, .fixes = false },
    };
    for (fixed) |case| try testing.expectEqual(case.fixes, case.reason.fixesItself());
}
