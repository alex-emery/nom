//! The audio stream's tests: what it sends and hands on over a fake peer, how it stops, its keepalive, and a real connection that opens while the microphone is already giving.
const std = @import("std");
const os = @import("../os.zig");
const test_log = @import("../test_log.zig");
const audio = @import("audio.zig");
const test_peer = @import("../ws/test_peer.zig");
const test_data = @import("test_data.zig");
const data = @import("data.zig");

const testing = std.testing;
const End = audio.End;
const Flavor = audio.Flavor;
const Stream = audio.Stream;

const Heard = struct {
    bytes: std.ArrayList(u8) = .empty,

    fn take(ctx: *anyopaque, b: []const u8) void {
        const self: *Heard = @ptrCast(@alignCast(ctx));
        self.bytes.appendSlice(testing.allocator, b) catch {};
    }
};

fn testStream(flavor: Flavor, pcm: ?audio.Pcm) !Stream {
    return .{ .flavor = flavor, .ticket = @splat(0), .pcm = pcm, .worker = .{ .alloc = testing.allocator, .dial = .{ .unix = "/nonexistent" }, .wake = .{ .ctx = null, .func = test_data.noWake }, .thread = try .init() } };
}

fn driven(d: *test_peer.Driven, arena: std.mem.Allocator, flavor: Flavor, messages: []const []const u8, close: ?test_data.recorded.Close) !void {
    const key = "nom audio test keys!";
    try d.initWith(testing.allocator, key, try test_data.peer(arena, key, flavor.subprotocol(), messages, close), .{ .max_message_bytes = 1 << 16 });
    try d.client.connect(data.data_path, "localhost", flavor.subprotocol());
    d.wait.most_calls = 8;
}

test "a microphone stream sends what was given as whole 640-byte messages until rex closes it, here with device_busy" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var d: test_peer.Driven = undefined;
    try driven(&d, arena_state.allocator(), .microphone, &.{}, .{ .code = 4258, .reason = "data stream ended" });
    defer d.deinit();
    var s = try testStream(.microphone, null);
    defer s.worker.thread.close();
    const given: [1500]u8 = @splat(3);
    s.give(&given);
    try testing.expectEqual(End.device_busy, try audio.stream(&d.client, &s));
    const sent = try test_peer.unmaskClientFrames(arena_state.allocator(), d.writer.written(), 0x2);
    try testing.expectEqual(@as(usize, 2), sent.len);
    for (sent) |m| try testing.expectEqual(@as(usize, 640), m.len);
    try testing.expectEqual(@as(u64, 1280), s.sent.load(.monotonic));
}

test "a stopped stream half-closes with one empty message, then closes 1000" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var d: test_peer.Driven = undefined;
    try driven(&d, arena_state.allocator(), .microphone, &.{}, null);
    defer d.deinit();
    var s = try testStream(.microphone, null);
    defer s.worker.thread.close();
    s.worker.thread.stopping.store(true, .release);
    s.worker.thread.poke();
    try testing.expectEqual(End.stopped, try audio.stream(&d.client, &s));
    const a = arena_state.allocator();
    const sent = try test_peer.unmaskClientFrames(a, d.writer.written(), 0x2);
    try testing.expectEqual(@as(usize, 1), sent.len);
    try testing.expectEqual(@as(usize, 0), sent[0].len);
    const closes = try test_peer.unmaskClientFrames(a, d.writer.written(), 0x8);
    try testing.expectEqualSlices(u8, &.{ 0x03, 0xe8 }, closes[0]);
}

test "a speaker stream rex stops answering pings ends as dropped 45 s after its first unanswered ping, and one asked to ping at once pings before it first waits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var d: test_peer.Driven = undefined;
    try driven(&d, arena_state.allocator(), .speaker, &.{}, null);
    defer d.deinit();
    d.wait.most_calls = 20;
    var s = try testStream(.speaker, null);
    defer s.worker.thread.close();
    try testing.expectEqual(End.dropped, try audio.stream(&d.client, &s));
    const pings = try test_peer.unmaskClientFrames(arena_state.allocator(), d.writer.written(), 0x9);
    try testing.expectEqual(@as(usize, 2), pings.len);
    var asked: test_peer.Driven = undefined;
    try driven(&asked, arena_state.allocator(), .speaker, &.{}, null);
    defer asked.deinit();
    asked.wait.most_calls = 0;
    var now = try testStream(.speaker, null);
    defer now.worker.thread.close();
    now.retry();
    try testing.expectError(error.WaitFailed, audio.stream(&asked.client, &now));
    const at_once = try test_peer.unmaskClientFrames(arena_state.allocator(), asked.writer.written(), 0x9);
    try testing.expectEqual(@as(usize, 1), at_once.len);
}
test "a speaker stream hands each message on as it arrives, in order, until another client takes the block" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const read: [8192]u8 = blk: {
        var b: [8192]u8 = undefined;
        for (&b, 0..) |*x, i| x.* = @truncate(i *% 7);
        break :blk b;
    };
    var d: test_peer.Driven = undefined;
    try driven(&d, a, .speaker, &.{ read[0..3840], read[3840..7680], read[7680..] }, .{ .code = 4257, .reason = "data stream ended" });
    defer d.deinit();
    var heard: Heard = .{};
    defer heard.bytes.deinit(testing.allocator);
    var s = try testStream(.speaker, .{ .ctx = &heard, .func = Heard.take });
    defer s.worker.thread.close();
    try testing.expectEqual(End.taken, try audio.stream(&d.client, &s));
    try testing.expectEqualSlices(u8, &read, heard.bytes.items);
    try testing.expectEqual(@as(u64, 8192), s.received.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), (try test_peer.unmaskClientFrames(a, d.writer.written(), 0x2)).len);
}

const Peer = struct {
    server: std.Io.net.Server,
    go: [2]std.posix.fd_t,
    asked: [2]std.posix.fd_t,
    ponged: [2]std.posix.fd_t,
    got: usize = 0,
    first: u8 = 0,

    const Frame = struct { op: u8, len: usize, first: u8 };

    fn run(self: *Peer) void {
        self.serve() catch {};
    }

    fn readFrame(fd: std.posix.fd_t) !Frame {
        var head: [2]u8 = undefined;
        try test_data.readExactly(fd, &head);
        var len: usize = head[1] & 0x7f;
        if (len == 126) {
            var wide: [2]u8 = undefined;
            try test_data.readExactly(fd, &wide);
            len = std.mem.readInt(u16, &wide, .big);
        }
        var mask: [4]u8 = undefined;
        try test_data.readExactly(fd, &mask);
        var payload: [audio.message_bytes]u8 = undefined;
        try test_data.readExactly(fd, payload[0..len]);
        return .{ .op = head[0] & 0x0f, .len = len, .first = if (len > 0) payload[0] ^ mask[0] else 0 };
    }

    fn serve(self: *Peer) !void {
        const conn = try self.server.accept(os.io());
        defer conn.close(os.io());
        const fd = conn.socket.handle;
        var buf: [4096]u8 = undefined;
        const request = try test_data.readRequest(fd, &buf);
        os.poke(self.asked);
        _ = test_log.readyWithin(self.go[0], 5000);
        try test_data.welcomeData(testing.allocator, fd, request, Flavor.microphone.subprotocol());
        try os.writeAll(fd, &.{ 0x89, 0 });
        while (true) {
            const frame = try readFrame(fd);
            if (frame.op == 0xa) {
                os.poke(self.ponged);
                continue;
            }
            self.got = frame.len;
            self.first = frame.first;
            break;
        }
        try os.writeAll(fd, &.{ 0x88, 2, 0x10, 0xa2 });
        var rest: [64]u8 = undefined;
        _ = test_data.readSome(fd, &rest) catch 0;
    }
};

test "a microphone given audio while its connection opens still opens, as a poke ends no dial, and sends none of it: its queue empties at WELCOME, which comes in a read of its own and marks it up on its schedule; a ping from rex is answered and holds no read, so audio given after it goes" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var peer: Peer = .{ .server = try address.listen(os.io(), .{}), .go = try os.pipe2(.{ .CLOEXEC = true }), .asked = try os.pipe2(.{ .CLOEXEC = true }), .ponged = try os.pipe2(.{ .CLOEXEC = true }) };
    defer peer.server.socket.close(os.io());
    defer os.closePipe(peer.go);
    defer os.closePipe(peer.asked);
    defer os.closePipe(peer.ponged);
    const port = peer.server.socket.address.getPort();
    const serving = try std.Thread.spawn(.{}, Peer.run, .{&peer});
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const s = try Stream.create(testing.allocator, .microphone, @splat(1), .{ .tcp = .{ .host = "127.0.0.1", .port = port, .tls = false } }, .{ .ctx = &wake, .func = test_data.pipeWake }, null, &.{60_000});
    _ = test_log.readyWithin(peer.asked[0], 5000);
    const stale: [audio.message_bytes]u8 = @splat(5);
    s.give(&stale);
    os.poke(peer.go);
    _ = test_log.readyWithin(peer.ponged[0], 5000);
    const fresh: [audio.message_bytes]u8 = @splat(7);
    s.give(&fresh);
    _ = test_log.readyWithin(wake[0], 5000);
    const end = s.news().ended;
    const up_since = s.backoff.up_since_ms;
    s.destroy();
    serving.join();
    try testing.expectEqual(@as(?End, .device_busy), end);
    try testing.expect(up_since != null);
    try testing.expectEqual(@as(usize, audio.message_bytes), peer.got);
    try testing.expectEqual(@as(u8, 7), peer.first);
}

const Asked = struct {
    dropped: usize = 0,

    fn ticket(self: *Asked, s: *Stream, wake: [2]std.posix.fd_t, ms: i64) !void {
        const by = os.now() + ms;
        while (os.now() < by) {
            const news = s.news();
            if (news.dropped) self.dropped += 1;
            if (news.wants_ticket) return;
            _ = test_log.readyWithin(wake[0], 20);
            os.drain(wake);
        }
        return error.TestNeverAsked;
    }
};

test "a speaker's stream whose dial fails says it dropped, waits its schedule's waits before it asks for a new ticket, waits again when none is granted, and a retry ends a long wait at once; a retry ends a dial at once, which asks for a ticket again, with no drop said, and starts the waits over; a retry taken while it waits for its ticket asks for no other and cuts no dial" {
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const waits = [_]i64{ 5, 10, 60_000 };
    const s = try Stream.create(testing.allocator, .speaker, @splat(1), .{ .unix = "/nonexistent/nom-test.sock" }, .{ .ctx = &wake, .func = test_data.pipeWake }, null, &waits);
    defer s.destroy();
    var asked: Asked = .{};
    try asked.ticket(s, wake, 1500);
    try testing.expectEqual(@as(usize, 1), asked.dropped);
    s.grant(@splat(2));
    try asked.ticket(s, wake, 1500);
    try testing.expectEqual(@as(usize, 2), asked.dropped);
    s.grant(null);
    try testing.expectError(error.TestNeverAsked, asked.ticket(s, wake, 100));
    s.retry();
    try asked.ticket(s, wake, 1500);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mute = try address.listen(os.io(), .{});
    defer mute.socket.close(os.io());
    var mute_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(mute_wake);
    const one_short = [_]i64{ 5, 60_000 };
    const dialling = try Stream.create(testing.allocator, .speaker, @splat(1), .{ .tcp = .{ .host = "127.0.0.1", .port = mute.socket.address.getPort(), .tls = false } }, .{ .ctx = &mute_wake, .func = test_data.pipeWake }, null, &one_short);
    defer dialling.destroy();
    try testing.expect(test_log.readyWithin(mute.socket.handle, 5000));
    var refused = try mute.accept(os.io());
    refused.close(os.io());
    var cut: Asked = .{};
    try cut.ticket(dialling, mute_wake, 1000);
    try testing.expectEqual(@as(usize, 1), cut.dropped);
    dialling.grant(@splat(1));
    try testing.expect(test_log.readyWithin(mute.socket.handle, 5000));
    var held = try mute.accept(os.io());
    defer held.close(os.io());
    dialling.retry();
    try cut.ticket(dialling, mute_wake, 1000);
    try testing.expectEqual(@as(usize, 1), cut.dropped);
    dialling.retry();
    try testing.expectError(error.TestNeverAsked, cut.ticket(dialling, mute_wake, 300));
    dialling.grant(@splat(2));
    try testing.expect(test_log.readyWithin(mute.socket.handle, 5000));
    var last = try mute.accept(os.io());
    try testing.expectError(error.TestNeverAsked, cut.ticket(dialling, mute_wake, 300));
    try testing.expectEqual(@as(usize, 1), cut.dropped);
    last.close(os.io());
    try cut.ticket(dialling, mute_wake, 1000);
    try testing.expectEqual(@as(usize, 2), cut.dropped);
}

test "a microphone's stream that drops ends there: it asks for no other ticket and dials no more, and a retry neither ends its dial nor starts another" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mute = try address.listen(os.io(), .{});
    defer mute.socket.close(os.io());
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const s = try Stream.create(testing.allocator, .microphone, @splat(1), .{ .tcp = .{ .host = "127.0.0.1", .port = mute.socket.address.getPort(), .tls = false } }, .{ .ctx = &wake, .func = test_data.pipeWake }, null, &.{5});
    defer s.destroy();
    try testing.expect(test_log.readyWithin(mute.socket.handle, 5000));
    var only = try mute.accept(os.io());
    var asked: Asked = .{};
    s.retry();
    try testing.expectError(error.TestNeverAsked, asked.ticket(s, wake, 200));
    try testing.expectEqual(@as(?End, null), s.news().ended);
    only.close(os.io());
    try testing.expectError(error.TestNeverAsked, asked.ticket(s, wake, 200));
    try testing.expectEqual(@as(usize, 1), asked.dropped);
    try testing.expectEqual(@as(?End, .dropped), s.news().ended);
    s.retry();
    s.grant(@splat(2));
    try testing.expect(!test_log.readyWithin(mute.socket.handle, 200));
}
