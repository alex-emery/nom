//! Sans-IO WebSocket framing (RFC 6455).
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const Opcode = enum(u4) {
    continuation = 0x0,
    text = 0x1,
    binary = 0x2,
    close = 0x8,
    ping = 0x9,
    pong = 0xA,
};

pub const MessageKind = enum { text, binary };

pub const Message = struct {
    kind: MessageKind,
    payload: []const u8,
};

pub const Closed = struct {
    code: ?u16,
    reason: []const u8,
};

pub const Event = union(enum) {
    message: Message,
    closed: Closed,
};

const fragment_bytes = 64 * 1024;

pub const Options = struct {
    max_message_bytes: usize,
    close_timeout_ms: i64 = 5000,
    write_timeout_ms: i64 = 10_000,
    random: std.Random,
};

fn closedEvent(code: ?u16, reason: []const u8) Event {
    return .{ .closed = .{ .code = code, .reason = reason } };
}

fn validCloseCode(code: u16) bool {
    return switch (code) {
        1000...1003, 1007...1014, 3000...4999 => true,
        else => false,
    };
}

const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

pub fn acceptForKey(key_b64: *const [24]u8) [28]u8 {
    var sha = std.crypto.hash.Sha1.init(.{});
    sha.update(key_b64);
    sha.update(guid);
    var digest: [20]u8 = undefined;
    sha.final(&digest);
    var accept: [28]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&accept, &digest);
    return accept;
}

pub const Handshake = struct {
    allocator: Allocator,
    request: []u8,
    accept: [28]u8,
    subprotocol: []const u8,
    response: std.ArrayList(u8) = .empty,
    status: u16 = 0,
    complete: bool = false,

    const max_response_bytes = 8192;

    pub const Error = error{
        UpgradeRefused,
        BadAccept,
        SubprotocolMismatch,
        MalformedResponse,
    } || Allocator.Error;

    pub fn init(
        allocator: Allocator,
        path: []const u8,
        host: []const u8,
        subprotocol: []const u8,
        key: [16]u8,
    ) Allocator.Error!Handshake {
        var key_b64: [24]u8 = undefined;
        _ = std.base64.standard.Encoder.encode(&key_b64, &key);
        var request: std.ArrayList(u8) = .empty;
        errdefer request.deinit(allocator);
        try request.appendSlice(allocator, "GET ");
        try request.appendSlice(allocator, path);
        try request.appendSlice(allocator, " HTTP/1.1\r\nHost: ");
        try request.appendSlice(allocator, host);
        try request.appendSlice(allocator, "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ");
        try request.appendSlice(allocator, &key_b64);
        try request.appendSlice(allocator, "\r\nSec-WebSocket-Version: 13");
        if (subprotocol.len > 0) {
            try request.appendSlice(allocator, "\r\nSec-WebSocket-Protocol: ");
            try request.appendSlice(allocator, subprotocol);
        }
        try request.appendSlice(allocator, "\r\n\r\n");
        return .{
            .allocator = allocator,
            .request = try request.toOwnedSlice(allocator),
            .accept = acceptForKey(&key_b64),
            .subprotocol = subprotocol,
        };
    }

    pub fn deinit(self: *Handshake) void {
        self.allocator.free(self.request);
        self.response.deinit(self.allocator);
    }

    pub fn feed(self: *Handshake, bytes: []const u8) Error!?[]const u8 {
        assert(!self.complete);
        if (self.response.items.len + bytes.len > max_response_bytes) return error.MalformedResponse;
        try self.response.appendSlice(self.allocator, bytes);
        const header_end = std.mem.indexOf(u8, self.response.items, "\r\n\r\n") orelse return null;
        self.complete = true;
        const leftover_len = self.response.items.len - (header_end + 4);
        try self.validate(header_end + 4);
        return bytes[bytes.len - leftover_len ..];
    }

    fn validate(self: *Handshake, header_block_len: usize) Error!void {
        const headers = self.response.items[0..header_block_len];
        var lines = std.mem.splitSequence(u8, headers, "\r\n");
        const status_line = lines.next() orelse return error.MalformedResponse;
        if (!std.mem.startsWith(u8, status_line, "HTTP/1.1 ") or status_line.len < 12)
            return error.MalformedResponse;
        const status = std.fmt.parseInt(u16, status_line[9..12], 10) catch
            return error.MalformedResponse;
        if (status != 101) {
            self.status = status;
            return error.UpgradeRefused;
        }
        var upgrade_ok = false;
        var connection_upgrade = false;
        var accept_value: ?[]const u8 = null;
        var protocol_value: ?[]const u8 = null;
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse
                return error.MalformedResponse;
            const name = std.mem.trim(u8, line[0..colon], " \t");
            const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
            if (std.ascii.eqlIgnoreCase(name, "upgrade")) {
                if (!std.ascii.eqlIgnoreCase(value, "websocket")) return error.MalformedResponse;
                upgrade_ok = true;
            } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
                var tokens = std.mem.splitScalar(u8, value, ',');
                while (tokens.next()) |token| {
                    if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, token, " \t"), "upgrade"))
                        connection_upgrade = true;
                }
            } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-accept")) {
                accept_value = value;
            } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-protocol")) {
                protocol_value = value;
            }
        }
        if (!upgrade_ok or !connection_upgrade) return error.MalformedResponse;
        const accept = accept_value orelse return error.BadAccept;
        if (!std.mem.eql(u8, accept, &self.accept)) return error.BadAccept;
        if (self.subprotocol.len > 0) {
            const protocol = protocol_value orelse return error.SubprotocolMismatch;
            if (!std.mem.eql(u8, protocol, self.subprotocol)) return error.SubprotocolMismatch;
        }
    }
};

pub const Connection = struct {
    allocator: Allocator,
    options: Options,
    input: std.ArrayList(u8) = .empty,
    outbox: std.ArrayList(u8) = .empty,
    message: std.ArrayList(u8) = .empty,
    message_kind: ?MessageKind = null,
    state: State = .open,
    write_failed: ?WriteError = null,
    close_deadline: ?i64 = null,
    received: u64 = 0,
    local_close: ?struct {
        code: u16,
        reason_buf: [123]u8,
        reason_len: u8,
    } = null,
    peer_reason_buf: [123]u8 = undefined,

    const State = enum { open, closing, closed };

    pub const SendError = error{Closed} || Allocator.Error || WriteError;

    pub const WriteError = error{ WriteStalled, SendFailed, WaitFailed, Stopping };

    pub fn init(allocator: Allocator, options: Options) Connection {
        return .{
            .allocator = allocator,
            .options = options,
        };
    }

    pub fn deinit(self: *Connection) void {
        self.input.deinit(self.allocator);
        self.outbox.deinit(self.allocator);
        self.message.deinit(self.allocator);
    }

    pub fn feed(self: *Connection, bytes: []const u8) Allocator.Error!void {
        if (self.state == .closed) return;
        self.received += bytes.len;
        try self.input.appendSlice(self.allocator, bytes);
    }

    pub fn next(self: *Connection, now_ms: i64) Allocator.Error!?Event {
        if (try self.step()) |event| return event;
        if (self.state == .closed) return null;
        if (self.state == .closing) {
            if (self.close_deadline) |deadline| {
                if (now_ms >= deadline) {
                    self.state = .closed;
                    return closedEvent(null, "close timeout");
                }
            }
        }
        return null;
    }

    pub fn outbound(self: *Connection) []const u8 {
        return self.outbox.items;
    }

    pub fn consumed(self: *Connection, n: usize) void {
        assert(n <= self.outbox.items.len);
        const items = self.outbox.items;
        std.mem.copyForwards(u8, items[0 .. items.len - n], items[n..]);
        self.outbox.items.len -= n;
    }

    pub fn sendText(self: *Connection, payload: []const u8) SendError!void {
        try self.sendData(.text, payload);
    }

    pub fn sendBinary(self: *Connection, payload: []const u8) SendError!void {
        try self.sendData(.binary, payload);
    }

    pub fn ping(self: *Connection, payload: []const u8) SendError!void {
        if (self.state != .open) return error.Closed;
        if (self.write_failed) |err| return err;
        assert(payload.len <= 125);
        try self.appendFrame(.ping, payload);
    }

    pub fn close(self: *Connection, code: u16, reason: []const u8, now_ms: i64) SendError!void {
        if (self.state != .open) return error.Closed;
        if (self.write_failed) |err| return err;
        assert(reason.len <= 123);
        try self.appendCloseFrame(code, reason);
        var reason_buf: [123]u8 = undefined;
        @memcpy(reason_buf[0..reason.len], reason);
        self.local_close = .{
            .code = code,
            .reason_buf = reason_buf,
            .reason_len = @intCast(reason.len),
        };
        self.state = .closing;
        self.close_deadline = now_ms +| self.options.close_timeout_ms;
    }

    pub fn failWrites(self: *Connection, err: WriteError) void {
        self.write_failed = err;
    }

    pub fn isClosed(self: *Connection) bool {
        return self.state == .closed;
    }

    pub fn canAct(self: *const Connection) bool {
        if (self.state == .closed) return true;
        return switch (self.parseFront(self.input.items)) {
            .short => false,
            .bad => true,
            .frame => |frame| frame.whole,
        };
    }

    const Front = union(enum) {
        short,
        bad: struct { code: u16, reason: []const u8 },
        frame: struct {
            opcode: Opcode,
            fin: bool,
            idx: usize,
            length: u64,
            whole: bool,
        },
    };

    fn parseFront(self: *const Connection, in: []const u8) Front {
        if (in.len < 2) return .short;
        const b0 = in[0];
        const b1 = in[1];
        if (b0 & 0x70 != 0) return .{ .bad = .{ .code = 1002, .reason = "rsv bits set" } };
        const opcode = std.enums.fromInt(Opcode, b0 & 0x0F) orelse
            return .{ .bad = .{ .code = 1002, .reason = "unknown opcode" } };
        const fin = b0 & 0x80 != 0;
        if (b1 & 0x80 != 0) return .{ .bad = .{ .code = 1002, .reason = "masked peer frame" } };
        const len7 = b1 & 0x7F;
        var idx: usize = 2;
        var length: u64 = len7;
        switch (len7) {
            126 => {
                if (in.len < 4) return .short;
                length = (@as(u64, in[2]) << 8) | in[3];
                idx = 4;
            },
            127 => {
                if (in.len < 10) return .short;
                length = 0;
                for (in[2..10]) |b| length = (length << 8) | b;
                idx = 10;
            },
            else => {},
        }
        switch (opcode) {
            .close, .ping, .pong => {
                if (!fin) return .{ .bad = .{ .code = 1002, .reason = "fragmented control frame" } };
                if (length > 125) return .{ .bad = .{ .code = 1002, .reason = "control frame over 125 bytes" } };
            },
            .text, .binary, .continuation => {
                if (opcode == .continuation) {
                    if (self.message_kind == null)
                        return .{ .bad = .{ .code = 1002, .reason = "continuation with no message open" } };
                } else if (self.message_kind != null) {
                    return .{ .bad = .{ .code = 1002, .reason = "data frame during fragmented message" } };
                }
                const already: u64 = if (self.message_kind == null) 0 else self.message.items.len;
                if (already +| length > self.options.max_message_bytes)
                    return .{ .bad = .{ .code = 1009, .reason = "message too large" } };
            },
        }
        const have: u64 = in.len - idx;
        return .{ .frame = .{
            .opcode = opcode,
            .fin = fin,
            .idx = idx,
            .length = length,
            .whole = have >= length,
        } };
    }

    fn sendData(self: *Connection, opcode: Opcode, payload: []const u8) SendError!void {
        if (self.state != .open) return error.Closed;
        if (self.write_failed) |err| return err;
        var kind = opcode;
        var rest = payload;
        while (rest.len > fragment_bytes) : (rest = rest[fragment_bytes..]) {
            try self.appendPart(kind, rest[0..fragment_bytes], false);
            try self.appendFrame(.ping, "");
            kind = .continuation;
        }
        try self.appendPart(kind, rest, true);
    }

    fn step(self: *Connection) Allocator.Error!?Event {
        while (true) {
            if (self.state == .closed) return null;
            const frame = switch (self.parseFront(self.input.items)) {
                .short => return null,
                .bad => |bad| return try self.fail(bad.code, bad.reason),
                .frame => |frame| frame,
            };
            if (!frame.whole) return null;
            const in = self.input.items;
            const total = frame.idx + @as(usize, @intCast(frame.length));
            const payload = in[frame.idx..total];
            switch (frame.opcode) {
                .ping => {
                    try self.appendFrame(.pong, payload);
                    self.consumeInput(total);
                    continue;
                },
                .pong => {
                    self.consumeInput(total);
                    continue;
                },
                .close => return try self.handlePeerClose(payload, total),
                .text, .binary, .continuation => {
                    if (self.message_kind == null) {
                        self.message.clearRetainingCapacity();
                        self.message_kind = if (frame.opcode == .text) .text else .binary;
                    }
                    try self.message.appendSlice(self.allocator, payload);
                    self.consumeInput(total);
                    if (!frame.fin) continue;
                    const done = self.message_kind.?;
                    self.message_kind = null;
                    if (done == .text and !std.unicode.utf8ValidateSlice(self.message.items))
                        return try self.fail(1007, "invalid utf-8 in text message");
                    return .{ .message = .{ .kind = done, .payload = self.message.items } };
                },
            }
        }
    }

    fn handlePeerClose(self: *Connection, payload: []const u8, total: usize) Allocator.Error!Event {
        var code: ?u16 = null;
        var reason: []const u8 = "";
        if (payload.len == 1) return try self.fail(1002, "close payload of 1 byte");
        if (payload.len >= 2) {
            const c = (@as(u16, payload[0]) << 8) | payload[1];
            if (!validCloseCode(c)) return try self.fail(1002, "invalid close code");
            if (!std.unicode.utf8ValidateSlice(payload[2..])) return try self.fail(1007, "invalid utf-8 in close reason");
            code = c;
            reason = payload[2..];
        }
        if (self.state == .closing) {
            self.state = .closed;
            self.consumeInput(total);
            const lc = &self.local_close.?;
            return closedEvent(lc.code, lc.reason_buf[0..lc.reason_len]);
        }
        try self.appendCloseFrame(code orelse 1000, "");
        @memcpy(self.peer_reason_buf[0..reason.len], reason);
        self.state = .closed;
        self.consumeInput(total);
        return closedEvent(code, self.peer_reason_buf[0..reason.len]);
    }

    fn fail(self: *Connection, code: u16, reason: []const u8) Allocator.Error!Event {
        try self.appendCloseFrame(code, reason);
        self.state = .closed;
        return closedEvent(code, reason);
    }

    fn consumeInput(self: *Connection, n: usize) void {
        const items = self.input.items;
        std.mem.copyForwards(u8, items[0 .. items.len - n], items[n..]);
        self.input.items.len -= n;
    }

    fn appendFrame(self: *Connection, opcode: Opcode, payload: []const u8) Allocator.Error!void {
        try self.appendPart(opcode, payload, true);
    }

    fn appendPart(self: *Connection, opcode: Opcode, payload: []const u8, fin: bool) Allocator.Error!void {
        var mask: [4]u8 = undefined;
        self.options.random.bytes(&mask);
        const out = &self.outbox;
        try out.append(self.allocator, @as(u8, if (fin) 0x80 else 0) | @as(u8, @backingInt(opcode)));
        if (payload.len < 126) {
            try out.append(self.allocator, 0x80 | @as(u8, @intCast(payload.len)));
        } else if (payload.len <= 0xFFFF) {
            try out.append(self.allocator, 0x80 | 126);
            try out.append(self.allocator, @intCast(payload.len >> 8));
            try out.append(self.allocator, @truncate(payload.len));
        } else {
            try out.append(self.allocator, 0x80 | 127);
            var shift: u6 = 56;
            while (true) {
                try out.append(self.allocator, @truncate(payload.len >> shift));
                if (shift == 0) break;
                shift -= 8;
            }
        }
        try out.appendSlice(self.allocator, &mask);
        const start = out.items.len;
        try out.appendSlice(self.allocator, payload);
        for (out.items[start..], 0..) |*b, i| b.* ^= mask[i & 3];
    }

    fn appendCloseFrame(self: *Connection, code: u16, reason: []const u8) Allocator.Error!void {
        var body: [125]u8 = undefined;
        body[0] = @truncate(code >> 8);
        body[1] = @truncate(code);
        @memcpy(body[2..][0..reason.len], reason);
        try self.appendFrame(.close, body[0 .. 2 + reason.len]);
    }
};

const testing = std.testing;
const test_peer = @import("test_peer.zig");

test "websocket handshake split across feeds" {
    var hs = try Handshake.init(testing.allocator, "/api/control", "localhost", "rex.control.v1", "the sample nonce".*);
    defer hs.deinit();
    const response = test_peer.response_101 ++ "\x82\x01x";
    const split = 40;
    try testing.expect((try hs.feed(response[0..split])) == null);
    const leftover = (try hs.feed(response[split..])).?;
    try testing.expectEqualStrings("\x82\x01x", leftover);
}

test "websocket handshake header names and values are case-insensitive" {
    var hs = try Handshake.init(testing.allocator, "/api/data", "localhost", "rex.data.terminal.v1", "the sample nonce".*);
    defer hs.deinit();
    const response = "HTTP/1.1 101 Switching Protocols\r\n" ++
        "UPGRADE: WebSocket\r\n" ++
        "cOnNeCtIoN: keep-alive, UPGRADE\r\n" ++
        "SEC-WEBSOCKET-ACCEPT: " ++ test_peer.sample_accept ++ "\r\n" ++
        "sEc-WeBsOcKeT-pRoToCoL: rex.data.terminal.v1\r\n" ++
        "\r\n";
    try testing.expectEqual(@as(usize, 0), (try hs.feed(response)).?.len);
}

test "websocket a response that is not rex's upgrade is refused with its error, and a non-101's status is kept" {
    const upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n";
    const connection = "Connection: Upgrade\r\n";
    const accept = "Sec-WebSocket-Accept: " ++ test_peer.sample_accept ++ "\r\n";
    const cases = [_]struct { response: []const u8, want: anyerror, status: u16 = 0 }{
        .{ .response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", .want = error.UpgradeRefused, .status = 404 },
        .{ .response = "not http\r\n\r\n", .want = error.MalformedResponse },
        .{ .response = upgrade ++ connection ++ "\r\n", .want = error.BadAccept },
        .{ .response = upgrade ++ connection ++ "Sec-WebSocket-Accept: mUfx8Sj0cykp9aWLyKT+qRFX2Uw=\r\n\r\n", .want = error.BadAccept },
        .{ .response = upgrade ++ connection ++ accept ++ "Sec-WebSocket-Protocol: rex.data.terminal.v1\r\n\r\n", .want = error.SubprotocolMismatch },
        .{ .response = upgrade ++ connection ++ accept ++ "\r\n", .want = error.SubprotocolMismatch },
        .{ .response = upgrade ++ accept ++ "\r\n", .want = error.MalformedResponse },
    };
    for (cases, 0..) |case, i| {
        var hs = try Handshake.init(testing.allocator, "/", "localhost", "rex.control.v1", "the sample nonce".*);
        defer hs.deinit();
        errdefer std.debug.print("case {d}\n", .{i});
        try testing.expectError(case.want, hs.feed(case.response));
        if (case.status != 0) try testing.expectEqual(case.status, hs.status);
    }
}

test "websocket masked frame matches the RFC example" {
    var mask_state = test_peer.FixedRandom{ .seq = "\x37\xfa\x21\x3d" };
    var conn = test_peer.testConnection(1024, std.Random.init(&mask_state, test_peer.FixedRandom.fill));
    defer conn.deinit();
    try conn.sendText("Hello");
    try testing.expectEqualStrings("\x81\x85\x37\xfa\x21\x3d\x7f\x9f\x4d\x51\x58", conn.outbound());
}

test "websocket frame length encodings at 125, 126, 65535 and 65536, and a longer message goes in parts with a ping after each but the last" {
    var mask_state = test_peer.FixedRandom{ .seq = "\x37\xfa\x21\x3d" };
    var conn = test_peer.testConnection(100_000, std.Random.init(&mask_state, test_peer.FixedRandom.fill));
    defer conn.deinit();
    for ([_]usize{ 125, 126, 65535, 65536 }) |n| {
        const payload = try testing.allocator.alloc(u8, n);
        defer testing.allocator.free(payload);
        @memset(payload, 0xAA);
        try conn.sendBinary(payload);
        const out = conn.outbound();
        try testing.expectEqual(@as(u8, 0x82), out[0]);
        const header_len: usize = switch (n) {
            0...125 => 2,
            126...65535 => 4,
            else => 10,
        };
        try testing.expectEqual(header_len + 4 + n, out.len);
        switch (n) {
            125 => try testing.expectEqual(@as(u8, 0x80 | 125), out[1]),
            126 => {
                try testing.expectEqual(@as(u8, 0x80 | 126), out[1]);
                try testing.expectEqual(@as(u8, 0), out[2]);
                try testing.expectEqual(@as(u8, 126), out[3]);
            },
            65535 => {
                try testing.expectEqual(@as(u8, 0x80 | 126), out[1]);
                try testing.expectEqual(@as(u8, 0xFF), out[2]);
                try testing.expectEqual(@as(u8, 0xFF), out[3]);
            },
            else => {
                try testing.expectEqual(@as(u8, 0x80 | 127), out[1]);
                try testing.expectEqualSlices(u8, &[_]u8{ 0, 0, 0, 0, 0, 1, 0, 0 }, out[2..10]);
            },
        }
        conn.consumed(out.len);
        const frame = try test_peer.peerFrame(testing.allocator, 0x82, payload);
        defer testing.allocator.free(frame);
        try conn.feed(frame);
        const event = (try conn.next(0)).?;
        try testing.expectEqual(n, event.message.payload.len);
        try testing.expectEqual(@as(u8, 0xAA), event.message.payload[n - 1]);
    }
    const long: [fragment_bytes + 1]u8 = @splat(0xAA);
    try conn.sendText(&long);
    const parts = conn.outbound();
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x80 | 127 }, parts[0..2]);
    const rest = parts[14 + fragment_bytes ..];
    try testing.expectEqualSlices(u8, &.{ 0x89, 0x80 }, rest[0..2]);
    try testing.expectEqualSlices(u8, &.{ 0x80, 0x80 | 1 }, rest[6..8]);
    try testing.expectEqual(@as(usize, 13), rest.len);
}

test "websocket decoding fed one byte at a time, canAct false until the front frame is whole" {
    var mask_state = test_peer.FixedRandom{ .seq = "\x37\xfa\x21\x3d" };
    var conn = test_peer.testConnection(1024, std.Random.init(&mask_state, test_peer.FixedRandom.fill));
    defer conn.deinit();
    const frame = "\x81\x05Hello";
    try testing.expect(!conn.canAct());
    for (frame[0 .. frame.len - 1], 0..) |_, i| {
        try conn.feed(frame[i .. i + 1]);
        try testing.expect(!conn.canAct());
        try testing.expect((try conn.next(0)) == null);
    }
    try conn.feed(frame[frame.len - 1 ..]);
    try testing.expect(conn.canAct());
    const event = (try conn.next(0)).?;
    try testing.expectEqualStrings("Hello", event.message.payload);
    try testing.expectEqual(MessageKind.text, event.message.kind);
    try testing.expect(!conn.canAct());
}
