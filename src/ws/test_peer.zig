//! Test support for the websocket client: a fake peer, clock, wait, sender and a reader that hands out one chunk a read.
//! Building block: The fake websocket peer.
const std = @import("std");
const websocket = @import("websocket.zig");
const websocket_client = @import("websocket_client.zig");

pub const FakeClock = struct {
    mono_ms: i64 = 1_000,

    pub fn monoMs(self: *FakeClock) i64 {
        return self.mono_ms;
    }
};

pub const FixedRandom = struct {
    seq: []const u8,
    drawn: usize = 0,

    pub fn fill(self: *FixedRandom, buf: []u8) void {
        for (buf) |*byte| {
            byte.* = self.seq[self.drawn % self.seq.len];
            self.drawn += 1;
        }
    }
};

pub const FakeWait = struct {
    clock: *FakeClock,
    ready_result: websocket_client.Readiness = .timed_out,
    calls: usize = 0,
    /// Past this many waits for reading the wait fails: a loop that stops
    /// reading ends at once rather than spinning on the fake waits.
    most_calls: usize = std.math.maxInt(usize),

    pub fn ready(self: *FakeWait, extra: []std.posix.pollfd, timeout_ms: i32) websocket_client.Wait.Error!websocket_client.Readiness {
        self.calls += 1;
        if (self.calls > self.most_calls) return error.WaitFailed;
        self.clock.mono_ms += timeout_ms;
        if (self.ready_result == .readable or self.ready_result == .extra) {
            for (extra) |*fd| {
                if (fd.fd >= 0) fd.revents = fd.events;
            }
        }
        return self.ready_result;
    }

    pub fn writable(self: *FakeWait, _: []std.posix.pollfd, timeout_ms: i32) websocket_client.Wait.Error!websocket_client.Writability {
        self.calls += 1;
        self.clock.mono_ms += timeout_ms;
        return .timed_out;
    }
};

pub const WriterSend = struct {
    writer: *std.Io.Writer,

    pub fn sendNow(self: *WriterSend, bytes: []const u8) websocket_client.Send.Error!usize {
        self.writer.writeAll(bytes) catch return error.SendFailed;
        self.writer.flush() catch return error.SendFailed;
        return bytes.len;
    }
};

/// RFC 6455's sample key's accept, and with the sample nonce the control
/// connection's upgrade request and rex's 101 answer to it.
pub const sample_accept = "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=";

pub const golden_request =
    "GET /api/control HTTP/1.1\r\n" ++
    "Host: localhost\r\n" ++
    "Upgrade: websocket\r\n" ++
    "Connection: Upgrade\r\n" ++
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
    "Sec-WebSocket-Version: 13\r\n" ++
    "Sec-WebSocket-Protocol: rex.control.v1\r\n" ++
    "\r\n";

pub const response_101 =
    "HTTP/1.1 101 Switching Protocols\r\n" ++
    "Connection: Upgrade\r\n" ++
    "Sec-Websocket-Accept: " ++ sample_accept ++ "\r\n" ++
    "Sec-Websocket-Protocol: rex.control.v1\r\n" ++
    "Upgrade: websocket\r\n" ++
    "Date: Sun, 22 Nov 2026 16:45:09 GMT\r\n" ++
    "\r\n";

pub fn accept101(allocator: std.mem.Allocator, key: [16]u8, subprotocol: []const u8) ![]u8 {
    var key_b64: [24]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&key_b64, &key);
    const accept = websocket.acceptForKey(&key_b64);
    return std.fmt.allocPrint(allocator, "HTTP/1.1 101 Switching Protocols\r\n" ++
        "Connection: Upgrade\r\n" ++
        "Sec-Websocket-Accept: {s}\r\n" ++
        "Sec-Websocket-Protocol: {s}\r\n" ++
        "Upgrade: websocket\r\n" ++
        "\r\n", .{ &accept, subprotocol });
}

pub fn peerFrame(allocator: std.mem.Allocator, b0: u8, payload: []const u8) ![]u8 {
    var frame: std.ArrayList(u8) = .empty;
    errdefer frame.deinit(allocator);
    try frame.append(allocator, b0);
    if (payload.len < 126) {
        try frame.append(allocator, @intCast(payload.len));
    } else if (payload.len <= 0xFFFF) {
        try frame.append(allocator, 126);
        try frame.append(allocator, @intCast(payload.len >> 8));
        try frame.append(allocator, @truncate(payload.len));
    } else {
        try frame.append(allocator, 127);
        var shift: u6 = 56;
        while (true) {
            try frame.append(allocator, @truncate(payload.len >> shift));
            if (shift == 0) break;
            shift -= 8;
        }
    }
    try frame.appendSlice(allocator, payload);
    return frame.toOwnedSlice(allocator);
}

pub fn unmaskClientFrames(allocator: std.mem.Allocator, written: []const u8, opcode: u8) ![]const []const u8 {
    var i = std.mem.indexOf(u8, written, "\r\n\r\n") orelse return error.MissingUpgradeRequest;
    i += 4;
    var payloads: std.ArrayList([]const u8) = .empty;
    while (i < written.len) {
        if (i + 2 > written.len) return error.TruncatedFrame;
        const op = written[i] & 0x0F;
        if ((written[i] & 0x80) == 0) return error.ExpectedFin;
        if ((written[i + 1] & 0x80) == 0) return error.ExpectedMask;
        var length: usize = written[i + 1] & 0x7F;
        var header: usize = 2;
        if (length == 126) {
            if (i + 4 > written.len) return error.TruncatedFrame;
            length = (@as(usize, written[i + 2]) << 8) | written[i + 3];
            header = 4;
        } else if (length == 127) {
            if (i + 10 > written.len) return error.TruncatedFrame;
            length = 0;
            for (written[i + 2 ..][0..8]) |byte| length = (length << 8) | byte;
            header = 10;
        }
        if (i + header + 4 + length > written.len) return error.TruncatedFrame;
        const mask = written[i + header ..][0..4];
        const start = i + header + 4;
        i = start + length;
        if (op != opcode) continue;
        const payload = try allocator.dupe(u8, written[start..][0..length]);
        for (payload, 0..) |*byte, j| byte.* ^= mask[j & 3];
        try payloads.append(allocator, payload);
    }
    return payloads.items;
}

pub const ChunkedReader = struct {
    chunks: []const []const u8,
    next: usize = 0,
    interface: std.Io.Reader,

    pub fn init(chunks: []const []const u8) ChunkedReader {
        return .{
            .chunks = chunks,
            .interface = .{ .vtable = &.{ .stream = stream }, .buffer = &.{}, .seek = 0, .end = 0 },
        };
    }

    fn stream(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *ChunkedReader = @alignCast(@fieldParentPtr("interface", r));
        if (self.next >= self.chunks.len) return error.ReadFailed;
        const chunk = self.chunks[self.next];
        self.next += 1;
        const dest = limit.slice(try w.writableSliceGreedy(1));
        const n = @min(chunk.len, dest.len);
        const written = try w.write(chunk[0..n]);
        return written;
    }
};

pub const Driven = struct {
    arena_state: std.heap.ArenaAllocator,
    random_state: FixedRandom,
    clock: FakeClock,
    wait: FakeWait,
    send: WriterSend,
    reader: std.Io.Reader,
    writer: std.Io.Writer.Allocating,
    client: websocket_client.Client,

    pub const Options = struct {
        max_message_bytes: usize = 1024,
    };

    pub fn initWith(self: *Driven, allocator: std.mem.Allocator, key: []const u8, stream: []const u8, options: Options) !void {
        try self.initInner(allocator, key, stream, null, options);
    }

    pub fn initReader(self: *Driven, allocator: std.mem.Allocator, key: []const u8, reader: *std.Io.Reader, options: Options) !void {
        try self.initInner(allocator, key, "", reader, options);
    }

    fn initInner(self: *Driven, allocator: std.mem.Allocator, key: []const u8, stream: []const u8, reader: ?*std.Io.Reader, options: Options) !void {
        self.arena_state = std.heap.ArenaAllocator.init(allocator);
        errdefer self.arena_state.deinit();
        const arena = self.arena_state.allocator();
        self.random_state = .{ .seq = try arena.dupe(u8, key) };
        self.clock = .{};
        self.wait = .{ .clock = &self.clock };
        if (reader == null) self.reader = std.Io.Reader.fixed(try arena.dupe(u8, stream)) else self.reader = undefined;
        self.writer = std.Io.Writer.Allocating.init(allocator);
        errdefer self.writer.deinit();
        self.send = .{ .writer = &self.writer.writer };
        self.client = websocket_client.Client.init(allocator, .{
            .max_message_bytes = options.max_message_bytes,
            .random = std.Random.init(&self.random_state, FixedRandom.fill),
        }, reader orelse &self.reader, websocket_client.Clock.init(&self.clock, FakeClock.monoMs), websocket_client.Wait.init(&self.wait, FakeWait.ready, FakeWait.writable), websocket_client.Send.init(&self.send, WriterSend.sendNow));
    }

    pub fn deinit(self: *Driven) void {
        self.client.deinit();
        self.writer.deinit();
        self.arena_state.deinit();
    }
};

pub fn testConnection(max_message_bytes: usize, random: std.Random) websocket.Connection {
    return websocket.Connection.init(std.testing.allocator, .{
        .max_message_bytes = max_message_bytes,
        .random = random,
    });
}

const handshake_key_bytes = 16;

fn maskAt(seq: []const u8, frame: usize) [4]u8 {
    var mask: [4]u8 = undefined;
    for (&mask, 0..) |*b, i| b.* = seq[(handshake_key_bytes + frame * 4 + i) % seq.len];
    return mask;
}

pub fn maskedFrame(allocator: std.mem.Allocator, b0: u8, frame: usize, seq: []const u8, payload: []const u8) ![]u8 {
    const mask = maskAt(seq, frame);
    const buf = try allocator.alloc(u8, 6 + payload.len);
    buf[0] = b0;
    buf[1] = 0x80 | @as(u8, @intCast(payload.len));
    @memcpy(buf[2..6], &mask);
    for (payload, 0..) |b, i| buf[6 + i] = b ^ mask[i & 3];
    return buf;
}

pub fn expectWritten(aw: *std.Io.Writer.Allocating, frames: []const []const u8) !void {
    const want = try std.mem.concat(std.testing.allocator, u8, frames);
    defer std.testing.allocator.free(want);
    try std.testing.expectEqualStrings(want, aw.written());
}
