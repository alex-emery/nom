//! One download on its own thread: a host file's bytes from a data connection into a local file.
//! main asks download_begin for the ticket on its own control connection,
//! which stays open (a ticket asked on a closed one is refused),
//! and opens the file; this thread sends HELLO and writes each binary
//! message to the file. One empty message ends the bytes, and rex's close
//! 1000 after it means the file arrived whole.
const std = @import("std");
const os = @import("../os.zig");
const data = @import("data.zig");
const endpoint = @import("endpoint.zig");
const rex = @import("host.zig");
const wsc = @import("../ws/websocket_client.zig");

pub const State = union(enum) { running, done, failed: []const u8 };

pub const Download = struct {
    /// The local file, written in place; closed by destroy.
    fd: c_int,
    ticket: [16]u8,
    worker: rex.DataWorker(struct { state: State = .running }),

    /// Takes fd; t is the endpoint the control connection used.
    pub fn create(a: std.mem.Allocator, fd: c_int, ticket: [16]u8, t: endpoint.Try, wake: rex.Wake) !*Download {
        return rex.startWorker(Download, run, a, t, wake, .{ .fd = fd, .ticket = ticket, .worker = undefined });
    }

    /// Stops the stream if it still runs, and closes the file; the caller
    /// unlinks a file that didn't arrive whole.
    pub fn destroy(self: *Download) void {
        self.worker.deinit();
        os.close(self.fd);
        self.worker.alloc.destroy(self);
    }

    pub fn outcome(self: *Download) State {
        defer self.worker.shared.unlock();
        return self.worker.shared.lock().state;
    }

    fn run(self: *Download) void {
        self.worker.tell("state", if (self.stream()) .done else |err| .{ .failed = @errorName(err) });
    }

    fn stream(self: *Download) !void {
        var conn: wsc.Connection = undefined;
        try self.worker.open(&conn, self.ticket, 1 << 20, data.tunnel_subprotocol);
        defer conn.deinit();
        try receive(&conn.client, self.fd, &self.worker.thread.stopping);
    }
};

/// Reads a download stream after HELLO and WELCOME into fd: the bytes, one
/// empty message, then close 1000. Anything else is an error, and the file
/// is incomplete.
pub fn receive(conn: anytype, fd: c_int, stopping: *const std.atomic.Value(bool)) !void {
    var ended = false;
    while (true) {
        if (stopping.load(.acquire)) return error.Stopped;
        switch (try conn.receive()) {
            .message => |m| {
                if (ended) return error.BytesAfterEnd;
                if (m.payload.len == 0) {
                    ended = true;
                    continue;
                }
                try os.writeAll(fd, m.payload);
            },
            .closed => |closed| {
                if (ended and closed.code == 1000) return;
                return error.Incomplete;
            },
        }
    }
}

const testing = std.testing;
const test_peer = @import("../ws/test_peer.zig");
const test_data = @import("test_data.zig");

test "a download is done at an empty message then close 1000, with the bytes in the file; with no empty message, another close or a REJECT it failed" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const key = "nom download test keys";
    const w = test_data.welcome();
    const Case = struct { messages: []const []const u8, close: ?test_data.recorded.Close, want: ?anyerror, bytes: []const u8 = "" };
    const cases = [_]Case{
        .{ .messages = &.{ &w, "abc", "def", "" }, .close = .{ .code = 1000, .reason = "" }, .want = null, .bytes = "abcdef" },
        .{ .messages = &.{ &w, "abc", "def" }, .close = .{ .code = 1000, .reason = "" }, .want = error.Incomplete, .bytes = "abcdef" },
        .{ .messages = &.{ &w, "abc", "" }, .close = .{ .code = 4000, .reason = "" }, .want = error.Incomplete, .bytes = "abc" },
        .{ .messages = &.{ &w, "abc", "", "late" }, .close = .{ .code = 1000, .reason = "" }, .want = error.BytesAfterEnd, .bytes = "abc" },
        .{ .messages = &.{&[_]u8{ 0x82, 0x01 }}, .close = null, .want = error.Refused },
        .{ .messages = &.{&[_]u8{ 0x82, 0x03 }}, .close = null, .want = error.Unavailable },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var driven: test_peer.Driven = undefined;
        try driven.initWith(testing.allocator, key, try test_data.peer(arena, key, data.tunnel_subprotocol, case.messages, case.close), .{ .max_message_bytes = 1 << 20 });
        defer driven.deinit();
        try driven.client.connect(data.data_path, "localhost", data.tunnel_subprotocol);
        const pipe = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        defer os.closePipe(pipe);
        const stopping: std.atomic.Value(bool) = .init(false);
        const opened = rex.acceptData(&driven.client, @as([16]u8, @splat(0)));
        const got = if (opened) |_| receive(&driven.client, pipe[1], &stopping) else |err| err;
        if (case.want) |want| try testing.expectError(want, got) else try got;
        var buf: [64]u8 = undefined;
        const n = os.read(pipe[0], &buf) catch 0;
        try testing.expectEqualStrings(case.bytes, buf[0..n]);
    }
}
