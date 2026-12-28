//! One audio block's data stream on its own thread: this desk's microphone sent as 20 ms messages, or the host's speaker handed on as it arrives.
const std = @import("std");
const os = @import("../os.zig");
const endpoint = @import("endpoint.zig");
const rex = @import("host.zig");
const wsc = @import("../ws/websocket_client.zig");
const Guarded = @import("../guarded.zig").Guarded;

pub const data_ref_id = "audio";
pub const speaker_revision: u32 = 41;

pub const Flavor = enum {
    microphone,
    speaker,

    pub fn name(self: Flavor) []const u8 {
        return switch (self) {
            .microphone => "com.superlogical.audio.microphone",
            .speaker => "com.superlogical.audio.speaker",
        };
    }

    pub fn subprotocol(self: Flavor) []const u8 {
        return switch (self) {
            .microphone => "rex.data.audio.microphone.pcm16k.v1",
            .speaker => "rex.data.audio.speaker.pcm48k.stereo.v1",
        };
    }

    pub fn format(self: Flavor) Format {
        return switch (self) {
            .microphone => .{ .rate = 16_000, .channels = 1 },
            .speaker => .{ .rate = 48_000, .channels = 2 },
        };
    }

    pub fn reopens(self: Flavor) bool {
        return self == .speaker;
    }

    pub fn of(flavor_name: []const u8) ?Flavor {
        inline for (.{ Flavor.microphone, Flavor.speaker }) |f| if (std.mem.eql(u8, flavor_name, f.name())) return f;
        return null;
    }
};

pub const Format = struct {
    rate: u32,
    channels: u8,

    pub fn bytesPerSecond(self: Format) u32 {
        return self.rate * self.channels * 2;
    }
};

pub const message_bytes = Flavor.microphone.format().bytesPerSecond() / 50;

pub const End = enum { stopped, taken, device_busy, closed, unavailable, failed_here, dropped, turned_off, host_lost, host_removed, session_gone, block_gone, asleep };

pub fn endOf(code: ?u16) End {
    return switch (code orelse 0) {
        4000 => .closed,
        4257 => .taken,
        4258 => .device_busy,
        1008, 4001...4256, 4259...4999 => .unavailable,
        else => .dropped,
    };
}

pub const Queue = struct {
    buf: [Flavor.microphone.format().bytesPerSecond() / 2]u8 = undefined,
    len: usize = 0,
    dropped: u64 = 0,

    pub fn push(self: *Queue, bytes: []const u8) void {
        const keep = bytes[bytes.len - @min(bytes.len, self.buf.len) ..];
        self.dropped += bytes.len - keep.len;
        const room = self.buf.len - self.len;
        if (keep.len > room) {
            const cut = keep.len - room + (keep.len - room) % 2;
            const gone = @min(cut, self.len);
            std.mem.copyForwards(u8, self.buf[0 .. self.len - gone], self.buf[gone..self.len]);
            self.len -= gone;
            self.dropped += gone;
        }
        const n = @min(keep.len, self.buf.len - self.len);
        @memcpy(self.buf[self.len..][0..n], keep[keep.len - n ..]);
        self.len += n;
    }

    pub fn take(self: *Queue, out: *[message_bytes]u8) bool {
        if (self.len < message_bytes) return false;
        @memcpy(out, self.buf[0..message_bytes]);
        std.mem.copyForwards(u8, self.buf[0 .. self.len - message_bytes], self.buf[message_bytes..self.len]);
        self.len -= message_bytes;
        return true;
    }
};

pub const Pcm = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, []const u8) void,
};

pub const Grant = union(enum) { ticket: [16]u8, refused };

pub const News = struct { ended: ?End = null, dropped: bool = false, wants_ticket: bool = false };

const Shared = struct {
    ended: ?End = null,
    dropped: bool = false,
    wants: bool = false,
    granted: ?Grant = null,
    retry: bool = false,
};

pub const Stream = struct {
    flavor: Flavor,
    ticket: [16]u8,
    pcm: ?Pcm,
    worker: rex.DataWorker(Shared),
    backoff: rex.Backoff = .{},
    queue: Guarded(Queue) = .{ .value = .{} },
    sent: std.atomic.Value(u64) = .init(0),
    received: std.atomic.Value(u64) = .init(0),

    pub fn create(a: std.mem.Allocator, flavor: Flavor, ticket: [16]u8, t: endpoint.Try, wake: rex.Wake, pcm: ?Pcm, waits_ms: []const i64) !*Stream {
        return rex.startWorker(Stream, run, a, t, wake, .{ .flavor = flavor, .ticket = ticket, .pcm = pcm, .worker = undefined, .backoff = .{ .waits_ms = waits_ms } });
    }

    pub fn destroy(self: *Stream) void {
        self.worker.deinit();
        self.worker.alloc.destroy(self);
    }

    pub fn give(self: *Stream, bytes: []const u8) void {
        self.queue.lock().push(bytes);
        self.queue.unlock();
        self.worker.thread.poke();
    }

    pub fn retry(self: *Stream) void {
        self.worker.shared.lock().retry = true;
        self.worker.shared.unlock();
        if (self.flavor.reopens()) self.worker.thread.end();
        self.worker.thread.poke();
    }

    pub fn grant(self: *Stream, ticket: ?[16]u8) void {
        self.worker.shared.lock().granted = if (ticket) |t| .{ .ticket = t } else .refused;
        self.worker.shared.unlock();
        self.worker.thread.poke();
    }

    pub fn news(self: *Stream) News {
        const s = self.worker.shared.lock();
        defer self.worker.shared.unlock();
        defer s.dropped = false;
        defer s.wants = false;
        return .{ .ended = s.ended, .dropped = s.dropped, .wants_ticket = s.wants };
    }

    pub fn into(self: *Stream) Pcm {
        return .{ .ctx = self, .func = given };
    }

    fn given(ctx: *anyopaque, bytes: []const u8) void {
        const self: *Stream = @ptrCast(@alignCast(ctx));
        self.give(bytes);
    }

    fn run(self: *Stream) void {
        var held: ?[16]u8 = self.ticket;
        while (true) {
            const ticket = held orelse switch (self.awaitGrant() orelse return self.worker.tell("ended", .stopped)) {
                .ticket => |t| t,
                .refused => {
                    if (!self.backoff.waitOut(self)) return self.worker.tell("ended", .stopped);
                    continue;
                },
            };
            held = null;
            const how = self.carry(ticket) catch |err| blk: {
                if (err == error.Stopping and !self.worker.thread.stopped() and self.retried()) {
                    self.backoff.restart();
                    continue;
                }
                break :blk .dropped;
            };
            if (how != .dropped) return self.worker.tell("ended", how);
            self.worker.tell("dropped", true);
            if (!self.flavor.reopens()) return self.worker.tell("ended", .dropped);
            if (!self.backoff.waitOut(self)) return self.worker.tell("ended", .stopped);
        }
    }

    pub fn retried(self: *Stream) bool {
        const s = self.worker.shared.lock();
        defer self.worker.shared.unlock();
        defer s.retry = false;
        return s.retry;
    }

    fn awaitGrant(self: *Stream) ?Grant {
        self.worker.tell("wants", true);
        while (true) {
            const s = self.worker.shared.lock();
            const granted = s.granted;
            s.granted = null;
            self.worker.shared.unlock();
            if (granted) |g| return g;
            if (!self.worker.thread.sleep(-1)) return null;
            _ = self.retried();
        }
    }

    pub fn sleep(self: *Stream, timeout_ms: i32) bool {
        return self.worker.thread.sleep(timeout_ms);
    }

    pub fn now(_: *Stream) i64 {
        return os.now();
    }

    fn carry(self: *Stream, ticket: [16]u8) !End {
        os.drain(self.worker.thread.ends);
        if (self.worker.thread.stopped()) return .stopped;
        var conn: wsc.Connection = undefined;
        self.worker.open(&conn, ticket, 1 << 16, self.flavor.subprotocol()) catch |err| return if (self.worker.thread.stopped()) .stopped else err;
        defer conn.deinit();
        conn.client.quiet = null;
        self.queue.lock().len = 0;
        self.queue.unlock();
        self.backoff.up(os.now());
        return stream(&conn.client, self);
    }

    fn nextFrame(self: *Stream, out: *[message_bytes]u8) bool {
        defer self.queue.unlock();
        return self.queue.lock().take(out);
    }

    fn heard(self: *Stream, bytes: []const u8) void {
        _ = self.received.fetchAdd(bytes.len, .monotonic);
        if (self.pcm) |p| p.func(p.ctx, bytes);
    }
};

pub fn stream(client: anytype, s: *Stream) !End {
    var frame: [message_bytes]u8 = undefined;
    var keepalive = rex.Keepalive.init(client.clock.monoMs(), client.conn.received);
    while (true) {
        if (s.worker.thread.stopped()) return halfClose(client);
        if (s.flavor == .microphone) while (s.nextFrame(&frame)) {
            try client.sendBinary(&frame);
            _ = s.sent.fetchAdd(frame.len, .monotonic);
        };
        keepalive.heard(client.conn.received);
        if (s.retried()) keepalive.pingNow(client.clock.monoMs());
        if (keepalive.due(client.clock.monoMs())) |due| switch (due) {
            .ping => try client.ping(""),
            .give_up => if (try client.silent()) return .dropped,
        };
        var extra = [_]std.posix.pollfd{.{ .fd = s.worker.thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
        switch (try client.waitReadable(&extra, keepalive.waitMs(client.clock.monoMs()))) {
            .extra => os.drain(s.worker.thread.pipe),
            .timeout => {},
            .socket, .socket_and_extra, .buffered => {
                os.drain(s.worker.thread.pipe);
                while (try client.receiveBefore(client.clock.monoMs() + 1)) |event| switch (event) {
                    .message => |m| if (s.flavor == .speaker and m.payload.len > 0) s.heard(m.payload),
                    .closed => |closed| return endOf(closed.code),
                };
            },
        }
    }
}

fn halfClose(client: anytype) End {
    client.sendBinary("") catch return .stopped;
    client.close(1000, "") catch {};
    return .stopped;
}

const testing = std.testing;

test "rex's flavors, subprotocols and formats are the ones measured: 16 kHz mono and 48 kHz stereo" {
    try testing.expectEqualStrings("rex.data.audio.speaker.pcm48k.stereo.v1", Flavor.speaker.subprotocol());
    try testing.expectEqual(@as(u32, 192_000), Flavor.speaker.format().bytesPerSecond());
    try testing.expectEqual(@as(?Flavor, null), Flavor.of("com.superlogical.audio.pcm24k"));
}

test "a stream's close says how it ended: 4000 its block closed, 4256 its device unavailable, 4257 taken, 4258 device busy, 1008 and any other 4xxx unavailable, and 1000 or anything else dropped" {
    const cases = [_]struct { code: ?u16, want: End }{
        .{ .code = 1000, .want = .dropped },
        .{ .code = 1008, .want = .unavailable },
        .{ .code = 1011, .want = .dropped },
        .{ .code = 4000, .want = .closed },
        .{ .code = 4001, .want = .unavailable },
        .{ .code = 4256, .want = .unavailable },
        .{ .code = 4257, .want = .taken },
        .{ .code = 4258, .want = .device_busy },
        .{ .code = 4259, .want = .unavailable },
        .{ .code = 4999, .want = .unavailable },
        .{ .code = null, .want = .dropped },
    };
    for (cases) |case| try testing.expectEqual(case.want, endOf(case.code));
}

test "the microphone's queue hands out whole 640-byte messages, keeps the rest for the next, and past half a second drops the oldest" {
    var q: Queue = .{};
    var out: [message_bytes]u8 = undefined;
    var bytes: [1000]u8 = undefined;
    for (&bytes, 0..) |*b, i| b.* = @truncate(i);
    q.push(&bytes);
    try testing.expect(q.take(&out));
    try testing.expectEqualSlices(u8, bytes[0..640], &out);
    try testing.expect(!q.take(&out));
    try testing.expectEqual(@as(usize, 360), q.len);
    q.push(bytes[0..280]);
    try testing.expect(q.take(&out));
    try testing.expectEqualSlices(u8, bytes[640..1000], out[0..360]);
    var second: [20_000]u8 = @splat(7);
    q.push(&second);
    q.push(&second);
    try testing.expectEqual(@as(usize, q.buf.len), q.len);
    try testing.expectEqual(@as(u64, 2 * second.len - q.buf.len), q.dropped);
    try testing.expectEqual(@as(u8, 7), q.buf[0]);
}
