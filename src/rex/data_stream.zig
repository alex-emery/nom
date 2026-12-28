//! One terminal's data stream over a websocket: hello, resume after a drop, and the next data.
const std = @import("std");
const websocket = @import("../ws/websocket.zig");
const websocket_client = @import("../ws/websocket_client.zig");
const data = @import("data.zig");

pub const max_message_bytes: usize = 256 * 1024;

/// The close code rex ends a data stream with when its terminal is gone.
pub const stream_end_code: u16 = 4000;

pub const Next = union(enum) {
    data: []const data.StreamData,
    closed: websocket.Closed,
};

pub const Why = union(enum) {
    no_token,
    mid_snapshot,
    rejected: u8,
};

pub const ResumeOutcome = union(enum) {
    resumed,
    needs_fresh: Why,
};

pub const DataStream = struct {
    allocator: std.mem.Allocator,
    decoder: data.Decoder,

    welcome: ?data.Welcome = null,
    rejected_reason: ?u8 = null,
    close: ?websocket.Closed = null,

    pub fn init(allocator: std.mem.Allocator) DataStream {
        return .{
            .allocator = allocator,
            .decoder = data.Decoder.init(allocator),
        };
    }

    pub fn deinit(self: *DataStream) void {
        self.decoder.deinit();
        self.forgetClose();
    }

    pub fn hello(self: *DataStream, client: *websocket_client.Client, ticket: [16]u8) !void {
        self.rejected_reason = null;
        self.forgetClose();
        try client.sendBinary(&data.encodeHello(ticket));
        switch (try self.awaitReply(client)) {
            .welcome => |welcome| {
                self.decoder.start(welcome.nonce);
                self.welcome = welcome;
            },
            .reject => |reason| {
                self.rejected_reason = reason;
                return error.Rejected;
            },
        }
    }

    pub fn resumeOn(self: *DataStream, client: *websocket_client.Client) !ResumeOutcome {
        self.forgetClose();
        const kept = self.welcome orelse return .{ .needs_fresh = .no_token };
        if (!self.decoder.snapshotFinished()) return .{ .needs_fresh = .mid_snapshot };
        try client.sendBinary(&data.encodeResume(kept.token, self.decoder.offset()));
        switch (try self.awaitReply(client)) {
            .welcome => |welcome| {
                try self.decoder.resumed(welcome);
                self.welcome = welcome;
                return .resumed;
            },
            .reject => |reason| return .{ .needs_fresh = .{ .rejected = reason } },
        }
    }

    pub fn nextBefore(self: *DataStream, client: *websocket_client.Client, deadline_ms: i64) !?Next {
        const event = try client.receiveBefore(deadline_ms) orelse return null;
        return try self.take(event);
    }

    fn take(self: *DataStream, event: websocket.Event) !Next {
        switch (event) {
            .message => |message| {
                if (message.kind != .binary) return error.TextMessage;
                return .{ .data = try self.decoder.feed(message.payload) };
            },
            .closed => |closed| return .{ .closed = closed },
        }
    }

    fn awaitReply(self: *DataStream, client: *websocket_client.Client) !data.Reply {
        switch (try client.receive()) {
            .message => |message| {
                if (message.kind != .binary) return error.TextMessage;
                return data.decodeReply(message.payload);
            },
            .closed => |closed| {
                const reason = try self.allocator.dupe(u8, closed.reason);
                if (self.close) |old| self.allocator.free(old.reason);
                self.close = closed;
                self.close.?.reason = reason;
                return error.Closed;
            },
        }
    }

    fn forgetClose(self: *DataStream) void {
        if (self.close) |old| self.allocator.free(old.reason);
        self.close = null;
    }
};

const testing = std.testing;
const test_peer = @import("../ws/test_peer.zig");
const test_data = @import("test_data.zig");

test "data_stream fresh hello sends the recorded HELLO and decodes the stream to the block-closed end" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recording = try test_data.recorded.load(arena, @embedFile("testdata/data/fresh.jsonl"));
    const connection = recording.connections[0];

    var driven: test_peer.Driven = undefined;
    try driven.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, connection), .{ .max_message_bytes = max_message_bytes });
    defer driven.deinit();
    try driven.client.connect(data.data_path, "localhost", data.data_subprotocol);

    var stream = DataStream.init(a);
    defer stream.deinit();
    try stream.hello(&driven.client, connection.sent[1..17].*);

    const sent = try test_peer.unmaskClientFrames(arena, driven.writer.written(), 0x2);
    try testing.expectEqual(@as(usize, 1), sent.len);
    try testing.expectEqualStrings(connection.sent, sent[0]);
    const welcome = (try data.decodeReply(connection.reply)).welcome;
    try testing.expectEqual(welcome.token, stream.welcome.?.token);

    var seen: test_data.Seen = .{};
    const close = (try test_data.drain(&stream, &driven.client, arena, &seen)) orelse return error.TestUnexpectedResult;
    try testing.expect(seen.snapshot != null);
    try testing.expect(std.mem.startsWith(u8, seen.snapshot.?, "GHOSTSNP"));
    try testing.expect(std.mem.indexOf(u8, seen.live.items, "live line one") != null);
    try testing.expect(std.mem.indexOf(u8, seen.live.items, "live line two") != null);
    try testing.expectEqual(@as(usize, 2), seen.geometries.items.len);
    try testing.expectEqual(@as(u16, 90), seen.geometries.items[0].cols);
    try testing.expectEqual(@as(u16, 25), seen.geometries.items[0].rows);
    try testing.expectEqual(@as(u16, 120), seen.geometries.items[1].cols);
    try testing.expectEqual(@as(u16, 40), seen.geometries.items[1].rows);
    try testing.expectEqual(@as(?i32, 0), seen.ended);
    try testing.expectEqual(@as(u16, 4000), close.code.?);
    try testing.expectEqualStrings("block closed", close.reason);
}

test "data_stream a drop resumes on a new client with the recorded RESUME" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recording = try test_data.recorded.load(arena, @embedFile("testdata/data/resume.jsonl"));
    const first = recording.connections[0];
    const second = recording.connections[1];

    var driven: test_peer.Driven = undefined;
    try driven.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, first), .{ .max_message_bytes = max_message_bytes });
    defer driven.deinit();
    try driven.client.connect(data.data_path, "localhost", data.data_subprotocol);
    var stream = DataStream.init(a);
    defer stream.deinit();
    try stream.hello(&driven.client, first.sent[1..17].*);

    var dropped: test_data.Seen = .{};
    try testing.expect((try test_data.drain(&stream, &driven.client, arena, &dropped)) == null);
    try testing.expect(dropped.snapshot != null);
    try testing.expect(std.mem.indexOf(u8, dropped.live.items, "resume line one") != null);

    var again: test_peer.Driven = undefined;
    try again.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, second), .{ .max_message_bytes = max_message_bytes });
    defer again.deinit();
    try again.client.connect(data.data_path, "localhost", data.data_subprotocol);
    const outcome = try stream.resumeOn(&again.client);
    try testing.expect(outcome == .resumed);

    const sent = try test_peer.unmaskClientFrames(arena, again.writer.written(), 0x2);
    try testing.expectEqual(@as(usize, 1), sent.len);
    try testing.expectEqualStrings(second.sent, sent[0]);
    const rotated = (try data.decodeReply(second.reply)).welcome;
    try testing.expectEqual(rotated.token, stream.welcome.?.token);
    const before = (try data.decodeReply(first.reply)).welcome;
    try testing.expect(!std.mem.eql(u8, &before.token, &rotated.token));

    var resumed: test_data.Seen = .{};
    try testing.expect((try test_data.drain(&stream, &again.client, arena, &resumed)) == null);
    try testing.expect(resumed.snapshot == null);
    try testing.expect(std.mem.indexOf(u8, resumed.live.items, "resume line two") != null);
    try testing.expect(resumed.ended == null);
}

test "data_stream a rejected resume needs fresh, and a new hello recovers" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recording = try test_data.recorded.load(arena, @embedFile("testdata/data/resume_rejected.jsonl"));
    const first = recording.connections[0];
    const second = recording.connections[1];

    var driven: test_peer.Driven = undefined;
    try driven.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, first), .{ .max_message_bytes = max_message_bytes });
    defer driven.deinit();
    try driven.client.connect(data.data_path, "localhost", data.data_subprotocol);
    var stream = DataStream.init(a);
    defer stream.deinit();
    try stream.hello(&driven.client, first.sent[1..17].*);
    var dropped: test_data.Seen = .{};
    try testing.expect((try test_data.drain(&stream, &driven.client, arena, &dropped)) == null);

    var refused: test_peer.Driven = undefined;
    try refused.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, second), .{ .max_message_bytes = max_message_bytes });
    defer refused.deinit();
    try refused.client.connect(data.data_path, "localhost", data.data_subprotocol);
    const outcome = try stream.resumeOn(&refused.client);
    try testing.expect(outcome == .needs_fresh);
    try testing.expectEqual(@as(u8, 3), outcome.needs_fresh.rejected);
    const sent = try test_peer.unmaskClientFrames(arena, refused.writer.written(), 0x2);
    try testing.expectEqual(@as(usize, 1), sent.len);
    const welcome = (try data.decodeReply(first.reply)).welcome;
    try testing.expectEqualStrings(&data.encodeResume(welcome.token, stream.decoder.offset()), sent[0]);
    const recorded_offset = std.mem.readInt(u64, second.sent[17..25], .little);
    try testing.expectEqual(recorded_offset + 1, stream.decoder.offset());

    const fresh = try test_data.recorded.load(arena, @embedFile("testdata/data/fresh.jsonl"));
    const fresh_connection = fresh.connections[0];
    var recovered: test_peer.Driven = undefined;
    try recovered.initWith(a, test_data.harness.key_seq, try test_data.harness.peerStream(arena, fresh_connection), .{ .max_message_bytes = max_message_bytes });
    defer recovered.deinit();
    try recovered.client.connect(data.data_path, "localhost", data.data_subprotocol);
    try stream.hello(&recovered.client, fresh_connection.sent[1..17].*);
    var seen: test_data.Seen = .{};
    const close = (try test_data.drain(&stream, &recovered.client, arena, &seen)) orelse return error.TestUnexpectedResult;
    try testing.expect(seen.snapshot != null);
    try testing.expect(std.mem.startsWith(u8, seen.snapshot.?, "GHOSTSNP"));
    try testing.expectEqual(@as(u16, 4000), close.code.?);
}
