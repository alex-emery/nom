//! Test support for rex's connections: recordings of rex's data streams, the helpers data.zig's, data_stream.zig's and download.zig's tests drive the wire with, host.zig's fake rex, wake pipe, wait for what its thread says and peer that hears a HELLO or brings a link up, a data peer's side of the upgrade and WELCOME, and a wake that does nothing for the tests of a host, a store or a pane.
const std = @import("std");
const data = @import("data.zig");
const data_stream = @import("data_stream.zig");
const websocket = @import("../ws/websocket.zig");
const websocket_client = @import("../ws/websocket_client.zig");
const test_peer = @import("../ws/test_peer.zig");
const os = @import("../os.zig");
const test_log = @import("../test_log.zig");
const host = @import("host.zig");
const control = @import("control.zig");
const ssh_tunnel = @import("ssh_tunnel.zig");

const testing = std.testing;

pub fn noWake(_: ?*anyopaque) void {}

pub const test_nonce: u64 = 9540970037419969069;

pub const resize_json = "{\"type\":\"resize\",\"cols\":80,\"rows\":24,\"cell_width_px\":8,\"cell_height_px\":16,\"owner\":null}";

pub fn minimalSnapshot() [data.snapshot_envelope_len + data.record_header_len]u8 {
    var bytes: [data.snapshot_envelope_len + data.record_header_len]u8 = undefined;
    @memcpy(bytes[0..data.snapshot_envelope_len], "GHOSTSNP\x01\x00");
    const header = bytes[data.snapshot_envelope_len..][0..data.record_header_len];
    std.mem.writeInt(u16, header[0..2], data.finish_tag, .little);
    std.mem.writeInt(u32, header[2..6], 0, .little);
    std.mem.writeInt(u32, header[6..10], 0, .little);
    return bytes;
}

pub fn apc(a: std.mem.Allocator, nonce: u64, json: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "\x1b_rex1;{d};{s}\x1b\\", .{ nonce, json });
}

pub const Mark = union(enum) {
    geometry: data.Geometry,
    ended: i32,
};

pub const Run = struct {
    snapshot: ?[]u8,
    live: []u8,
    marks: []Mark,
};

pub fn run(a: std.mem.Allocator, decoder: *data.Decoder, messages: []const []const u8) !Run {
    var live: std.ArrayList(u8) = .empty;
    var marks: std.ArrayList(Mark) = .empty;
    var snapshot: ?[]u8 = null;
    errdefer {
        live.deinit(a);
        marks.deinit(a);
        if (snapshot) |bytes| a.free(bytes);
    }
    for (messages) |message| {
        for (try decoder.feed(message)) |event| switch (event) {
            .snapshot => |bytes| {
                try std.testing.expect(snapshot == null);
                snapshot = try a.dupe(u8, bytes);
            },
            .live => |bytes| try live.appendSlice(a, bytes),
            .geometry => |geometry| try marks.append(a, .{ .geometry = geometry }),
            .ended => |code| try marks.append(a, .{ .ended = code }),
        };
    }
    const live_bytes = try live.toOwnedSlice(a);
    errdefer a.free(live_bytes);
    return .{ .snapshot = snapshot, .live = live_bytes, .marks = try marks.toOwnedSlice(a) };
}

pub fn runFresh(a: std.mem.Allocator, messages: []const []const u8) !Run {
    var decoder = data.Decoder.init(a);
    defer decoder.deinit();
    decoder.start(test_nonce);
    return run(a, &decoder, messages);
}

pub fn freeRun(a: std.mem.Allocator, run_: Run) void {
    if (run_.snapshot) |bytes| a.free(bytes);
    a.free(run_.live);
    a.free(run_.marks);
}

pub const recorded = struct {
    const Line = struct {
        kind: ?[]const u8 = null,
        dir: ?[]const u8 = null,
        opcode: ?[]const u8 = null,
        hex: ?[]const u8 = null,
        code: ?u16 = null,
        reason: ?[]const u8 = null,
    };

    pub const Close = struct { code: u16, reason: []const u8 };

    pub const Connection = struct {
        sent: []u8,
        reply: []u8,
        stream: [][]u8,
        close: ?Close = null,
    };

    pub fn load(a: std.mem.Allocator, jsonl: []const u8) !Recording {
        var connections: std.ArrayList(Connection) = .empty;
        var sent: ?[]u8 = null;
        var reply: ?[]u8 = null;
        var stream: std.ArrayList([]u8) = .empty;
        var close: ?Close = null;
        var lines = std.mem.splitScalar(u8, jsonl, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r\t");
            if (line.len == 0) continue;
            const parsed = try std.json.parseFromSliceLeaky(Line, a, line, .{ .ignore_unknown_fields = true });
            if (parsed.kind) |kind| {
                if (std.mem.eql(u8, kind, "reconnect")) {
                    try connections.append(a, try finish(a, sent, reply, &stream, close));
                    sent = null;
                    reply = null;
                    close = null;
                }
                continue;
            }
            const opcode = parsed.opcode orelse return error.BadRecording;
            if (std.mem.eql(u8, opcode, "close")) {
                close = .{
                    .code = parsed.code orelse return error.BadRecording,
                    .reason = parsed.reason orelse return error.BadRecording,
                };
                continue;
            }
            if (!std.mem.eql(u8, opcode, "binary")) return error.BadRecording;
            const bytes = try parseHex(a, parsed.hex orelse return error.BadRecording);
            if (std.mem.eql(u8, parsed.dir orelse return error.BadRecording, "c2s")) {
                if (sent == null) sent = bytes;
            } else if (reply == null) {
                reply = bytes;
            } else {
                try stream.append(a, bytes);
            }
        }
        if (sent != null or reply != null or stream.items.len > 0 or close != null)
            try connections.append(a, try finish(a, sent, reply, &stream, close));
        if (connections.items.len == 0) return error.BadRecording;
        return .{ .connections = try connections.toOwnedSlice(a) };
    }

    fn finish(
        a: std.mem.Allocator,
        sent: ?[]u8,
        reply: ?[]u8,
        stream: *std.ArrayList([]u8),
        close: ?Close,
    ) !Connection {
        return .{
            .sent = sent orelse return error.BadRecording,
            .reply = reply orelse return error.BadRecording,
            .stream = try stream.toOwnedSlice(a),
            .close = close,
        };
    }

    fn parseHex(a: std.mem.Allocator, text: []const u8) ![]u8 {
        const bytes = try a.alloc(u8, text.len / 2);
        return std.fmt.hexToBytes(bytes, text) catch return error.BadRecording;
    }

    pub const Recording = struct {
        connections: []Connection,
    };
};

pub const harness = struct {
    pub const key_seq = "nom data stream keys";

    pub fn peerStream(arena: std.mem.Allocator, connection: recorded.Connection) ![]u8 {
        var messages: std.ArrayList([]const u8) = .empty;
        try messages.append(arena, connection.reply);
        try messages.appendSlice(arena, connection.stream);
        return peer(arena, key_seq, data.data_subprotocol, messages.items, connection.close);
    }
};

pub const Seen = struct {
    snapshot: ?[]u8 = null,
    live: std.ArrayList(u8) = .empty,
    geometries: std.ArrayList(data.Geometry) = .empty,
    ended: ?i32 = null,

    fn take(self: *Seen, arena: std.mem.Allocator, events: []const data.StreamData) !void {
        for (events) |event| switch (event) {
            .snapshot => |bytes| self.snapshot = try arena.dupe(u8, bytes),
            .live => |bytes| try self.live.appendSlice(arena, bytes),
            .geometry => |geometry| try self.geometries.append(arena, geometry),
            .ended => |code| self.ended = code,
        };
    }
};

pub fn drain(stream: *data_stream.DataStream, client: *websocket_client.Client, arena: std.mem.Allocator, seen: *Seen) !?websocket.Closed {
    while (true) {
        const got = try stream.nextBefore(client, client.clock.monoMs()) orelse return null;
        switch (got) {
            .data => |events| try seen.take(arena, events),
            .closed => |close| return close,
        }
    }
}

pub fn welcome() [32]u8 {
    var w: [32]u8 = @splat(0);
    w[0] = 0x81;
    w[24] = 1;
    return w;
}

pub fn peer(arena: std.mem.Allocator, key: []const u8, subprotocol: []const u8, messages: []const []const u8, close: ?recorded.Close) ![]u8 {
    var stream: std.ArrayList(u8) = .empty;
    try stream.appendSlice(arena, try test_peer.accept101(arena, key[0..16].*, subprotocol));
    for (messages) |m| try stream.appendSlice(arena, try test_peer.peerFrame(arena, 0x82, m));
    if (close) |c| {
        const payload = try std.mem.concat(arena, u8, &.{ &.{ @intCast(c.code >> 8), @truncate(c.code) }, c.reason });
        try stream.appendSlice(arena, try test_peer.peerFrame(arena, 0x88, payload));
    }
    return stream.items;
}

pub const FakeRex = struct {
    tmp: testing.TmpDir,
    dir: [:0]u8,
    path: [:0]u8,

    pub const own_agent = "/nom-test/own.sock";

    const script =
        \\#!/bin/sh
        \\host=${3#ssh://}
        \\echo >>"${0%/*}/$host"
        \\printf '%s\n' "$SSH_AUTH_SOCK" >>"${0%/*}/agent"
        \\case $host in
        \\--color=never) echo "$1" ;;
        \\waits*) echo '{"type":"login_wait","id":"1","step":"started","lines":["One."]}'; read -r _ ;;
        \\slow*) echo '{"type":"login_wait","id":"1","step":"started","lines":["One."]}'; /bin/sleep 0.5; echo '{"type":"ready","network":"unix","socket":"/nonexistent/nom-test/tunnel.sock"}'; read -r _ ;;
        \\asks*) echo '{"type":"prompt","id":"q\"7","kind":"secret","text":"word:","pid":3}'; read -r said; [ "$said" = '{"type":"answer","id":"q\"7","text":"a\"b"}' ] && echo '{"type":"exit","error_kind":"auth"}' ;;
        \\drops*) echo '{"type":"prompt","id":"q","kind":"secret","text":"word:","pid":3}'; read -r _; echo '{"type":"exit","error_kind":"connect"}' ;;
        \\keeps*) echo '{"type":"prompt","id":"q","kind":"secret","text":"word:","pid":3}'; read -r _; echo $$ >"${0%/*}/helper"; echo '{"type":"login_wait","id":"1","step":"started","lines":["One."]}'; read -r _ ;;
        \\serves*) echo '{"type":"prompt","id":"q","kind":"secret","text":"word:","pid":3}'; read -r _; echo '{"type":"ready","network":"unix","socket":"'"${0%/*}"'/s"}'; read -r _ ;;
        \\stays*) echo $$ >"${0%/*}/helper"; /bin/sleep 600 </dev/null >/dev/null & echo $! >"${0%/*}/child"; echo '{"type":"prompt","id":"q","kind":"secret","text":"word:","pid":3}'; read -r _; echo '{"type":"ready","network":"unix","mode":"forward","socket":"'"${0%/*}"'/s"}'; while read -r _; do /bin/cat "${0%/*}/after_answer"; done; kill $! 2>/dev/null ;;
        \\keyed*) echo $$ >"${0%/*}/helper"; echo '{"type":"ready","network":"unix","mode":"forward","socket":"'"${0%/*}"'/s"}'; read -r _ ;;
        \\login*) echo '{"type":"exit","error_kind":"auth"}' ;;
        \\*) echo '{"type":"ready","network":"unix","socket":"/nonexistent/nom-test/tunnel.sock"}'; read -r _ ;;
        \\esac
        \\
    ;

    pub fn install() !FakeRex {
        try testing.expect(os.getenv("SSH_AUTH_SOCK") == null);
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        try tmp.dir.writeFile(os.io(), .{ .sub_path = "rex", .data = script, .flags = .{ .permissions = .executable_file } });
        const dir = try test_log.tmpPath(&tmp);
        errdefer testing.allocator.free(dir);
        const path = try testing.allocator.dupeSentinel(u8, std.mem.span(std.c.getenv("PATH") orelse ""), 0);
        errdefer testing.allocator.free(path);
        try testing.expectEqual(@as(c_int, 0), os.c.setenv("SSH_AUTH_SOCK", own_agent, 1));
        try testing.expectEqual(@as(c_int, 0), os.c.setenv("PATH", dir, 1));
        return .{ .tmp = tmp, .dir = dir, .path = path };
    }

    pub fn remove(self: *FakeRex) void {
        _ = os.c.setenv("PATH", self.path, 1);
        _ = os.c.unsetenv("SSH_AUTH_SOCK");
        testing.allocator.free(self.path);
        testing.allocator.free(self.dir);
        self.tmp.cleanup();
    }

    pub fn takeAgent(self: *FakeRex, buf: []u8) ![]const u8 {
        const heard = try self.tmp.dir.readFile(os.io(), "agent", buf);
        try self.tmp.dir.deleteFile(os.io(), "agent");
        var latest_first = std.mem.splitBackwardsScalar(u8, heard[0..heard.len -| 1], '\n');
        return latest_first.first();
    }

    pub fn pid(self: *FakeRex, name: []const u8) !std.os.linux.pid_t {
        var buf: [32]u8 = undefined;
        return std.fmt.parseInt(std.os.linux.pid_t, std.mem.trimEnd(u8, try self.tmp.dir.readFile(os.io(), name, &buf), "\n"), 10);
    }

    pub fn exited(held: std.os.linux.pid_t) bool {
        return std.os.linux.errno(std.os.linux.kill(held, @fromBackingInt(0))) == .SRCH;
    }

    pub fn gone(self: *FakeRex, name: []const u8) !bool {
        return exited(try self.pid(name));
    }

    pub fn childEnded(self: *FakeRex, within_ms: i32) !bool {
        const held = ssh_tunnel.holdProcess(try self.pid("child")) orelse return true;
        defer os.close(held);
        return test_log.readyWithin(held, within_ms);
    }

    pub inline fn reconnecting(comptime kind: []const u8) []const u8 {
        return "{\"type\":\"state\",\"state\":\"reconnecting\",\"mode\":\"forward\",\"error_kind\":\"" ++ kind ++ "\"}\n";
    }

    pub fn say(self: *FakeRex, text: []const u8) !void {
        var path: [64]u8 = undefined;
        const out = try os.open(try std.fmt.bufPrint(&path, "/proc/{d}/fd/1", .{try self.pid("helper")}), .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        defer os.close(out);
        try os.writeAll(out, text);
    }

    pub fn starts(self: *FakeRex, address: []const u8) !usize {
        var buf: [4096]u8 = undefined;
        return (try self.tmp.dir.readFile(os.io(), address["ssh://".len..], &buf)).len;
    }
};

pub fn pipeWake(ctx: ?*anyopaque) void {
    const pipe: *[2]std.posix.fd_t = @ptrCast(@alignCast(ctx.?));
    os.poke(pipe.*);
}

pub fn nthDown(h: *host.Host, wake: [2]std.posix.fd_t, seen: *std.ArrayList(host.In.Down), n: usize) !host.In.Down {
    var items: std.ArrayList(host.In) = .empty;
    defer items.deinit(testing.allocator);
    for (0..50) |_| {
        if (seen.items.len > n) return seen.items[n];
        _ = test_log.readyWithin(wake[0], 100);
        os.drain(wake);
        items.clearRetainingCapacity();
        try h.take(&items);
        for (items.items) |in| {
            defer in.deinit(testing.allocator);
            if (in == .down) try seen.append(testing.allocator, in.down);
        }
    }
    return error.TestNeverDown;
}

pub fn awaitHeard(h: *host.Host, wake: [2]std.posix.fd_t, heard: *std.ArrayList(u8), want: []const u8) !void {
    var items: std.ArrayList(host.In) = .empty;
    defer items.deinit(testing.allocator);
    for (0..50) |_| {
        if (heard.items.len >= want.len) break;
        _ = test_log.readyWithin(wake[0], 100);
        os.drain(wake);
        items.clearRetainingCapacity();
        try h.take(&items);
        for (items.items) |in| {
            defer in.deinit(testing.allocator);
            try heard.append(testing.allocator, switch (in) {
                .login => |login| if (login == null) '.' else '!',
                .question => |question| if (question == null) ',' else '0' + @as(u8, @intCast(question.?.serial)),
                .paused => 'p',
                .down => |down| if (down.reason == .ssh_cancelled) 'c' else 'd',
                else => '?',
            });
            if (in == .question) if (in.question) |question| switch (question.asked.why) {
                .first, .wrong_answer => {},
                .timed_out => try heard.append(testing.allocator, 't'),
                .dropped => try heard.append(testing.allocator, 'x'),
            };
        }
    }
    try testing.expectEqualStrings(want, heard.items);
}

pub fn awaitIn(h: *host.Host, wake: [2]std.posix.fd_t, wanted: std.meta.Tag(host.In)) !void {
    var items: std.ArrayList(host.In) = .empty;
    defer {
        for (items.items) |in| in.deinit(testing.allocator);
        items.deinit(testing.allocator);
    }
    for (0..50) |_| {
        _ = test_log.readyWithin(wake[0], 100);
        os.drain(wake);
        try h.take(&items);
        for (items.items) |in| {
            if (in == .up) h.up_gen = in.up.gen;
            if (in == wanted) return;
        }
    }
    return error.TestNeverCame;
}

pub const welcome_text = "{\"type\":\"welcome\",\"protocol\":\"rex.control.v1\",\"api_revision\":75,\"limits\":{\"max_message_bytes\":16777216},\"client\":{\"id\":\"client:x\",\"reconnect_token\":\"kept\"}}";

pub fn bringUp(arena: std.mem.Allocator, server: *std.Io.net.Server, h: *host.Host, wake: [2]std.posix.fd_t) !std.Io.net.Stream {
    const link = try server.accept(os.io());
    errdefer link.close(os.io());
    const fd = link.socket.handle;
    _ = try hearHello(arena, fd);
    try os.writeAll(fd, try test_peer.peerFrame(arena, 0x81, welcome_text));
    var bootstrap: [4096]u8 = undefined;
    _ = try readSome(fd, &bootstrap);
    try os.writeAll(fd, try test_peer.peerFrame(arena, 0x81, "{\"type\":\"response\",\"id\":\"0\",\"seq\":1,\"payload\":{}}"));
    try awaitIn(h, wake, .up);
    return link;
}

pub fn hearHello(arena: std.mem.Allocator, fd: std.posix.fd_t) ![]const u8 {
    var heard: std.ArrayList(u8) = .empty;
    var upgraded = false;
    while (true) {
        var buf: [4096]u8 = undefined;
        const n = try readSome(fd, &buf);
        try heard.appendSlice(arena, buf[0..n]);
        const head = "Sec-WebSocket-Key: ";
        const at = (std.mem.indexOf(u8, heard.items, head) orelse continue) + head.len;
        if (std.mem.indexOf(u8, heard.items, "\r\n\r\n") == null) continue;
        if (!upgraded) {
            var key: [16]u8 = undefined;
            try std.base64.standard.Decoder.decode(&key, heard.items[at..][0..24]);
            try os.writeAll(fd, try test_peer.accept101(arena, key, control.subprotocol));
            upgraded = true;
        }
        const frames = test_peer.unmaskClientFrames(arena, heard.items, 0x1) catch continue;
        if (frames.len > 0) return frames[0];
    }
}

pub fn readSome(fd: std.posix.fd_t, buf: []u8) !usize {
    if (!test_log.readyWithin(fd, 5000)) return error.TestPeerWaited;
    const n = try os.read(fd, buf);
    if (n == 0) return error.EndOfStream;
    return n;
}

pub fn readExactly(fd: std.posix.fd_t, buf: []u8) !void {
    var n: usize = 0;
    while (n < buf.len) n += try readSome(fd, buf[n..]);
}

pub fn readRequest(fd: std.posix.fd_t, buf: []u8) ![]const u8 {
    var n: usize = 0;
    while (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") == null) n += try readSome(fd, buf[n..]);
    return buf[0..n];
}

pub fn welcomeData(a: std.mem.Allocator, fd: std.posix.fd_t, request: []const u8, subprotocol: []const u8) !void {
    const field = "Sec-WebSocket-Key: ";
    const at = (std.mem.indexOf(u8, request, field) orelse return error.TestNoKey) + field.len;
    var key: [16]u8 = undefined;
    try std.base64.standard.Decoder.decode(&key, request[at..][0..24]);
    const upgrade = try test_peer.accept101(a, key, subprotocol);
    defer a.free(upgrade);
    try os.writeAll(fd, upgrade);
    var hello: [2 + 4 + 17]u8 = undefined;
    try readExactly(fd, &hello);
    const w = welcome();
    try os.writeAll(fd, &[_]u8{ 0x82, w.len } ++ w);
}
