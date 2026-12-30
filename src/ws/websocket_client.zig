//! A websocket client: handshake, messages, ping and close, with an injected clock and wait; and TLS over a stream.
//! Building block: The websocket client.
const std = @import("std");
const os = @import("../os.zig");
const websocket = @import("websocket.zig");
const Allocator = std.mem.Allocator;

pub const Clock = struct {
    ptr: *anyopaque,
    mono_ms_fn: *const fn (*anyopaque) i64,

    pub fn monoMs(clock: Clock) i64 {
        return clock.mono_ms_fn(clock.ptr);
    }

    pub fn init(pointer: anytype, comptime mono_ms_fn: fn (@TypeOf(pointer)) i64) Clock {
        const Ptr = @TypeOf(pointer);
        const gen = struct {
            fn mono(ptr: *anyopaque) i64 {
                const self: Ptr = @ptrCast(@alignCast(ptr));
                return mono_ms_fn(self);
            }
        };
        return .{ .ptr = pointer, .mono_ms_fn = gen.mono };
    }
};

pub const Readiness = enum {
    readable,
    extra,
    timed_out,
    interrupted,
};

pub const Writability = enum {
    writable,
    extra,
    timed_out,
    interrupted,
};

pub const Readied = enum {
    buffered,
    socket,
    socket_and_extra,
    extra,
    timeout,
};

pub const Wait = struct {
    ptr: *anyopaque,
    wait_ready_fn: *const fn (*anyopaque, []std.posix.pollfd, timeout_ms: i32) Error!Readiness,
    wait_writable_fn: *const fn (*anyopaque, []std.posix.pollfd, timeout_ms: i32) Error!Writability,

    pub const Error = error{WaitFailed};

    pub fn ready(self: Wait, extra: []std.posix.pollfd, timeout_ms: i32) Error!Readiness {
        return self.wait_ready_fn(self.ptr, extra, timeout_ms);
    }

    pub fn writable(self: Wait, extra: []std.posix.pollfd, timeout_ms: i32) Error!Writability {
        return self.wait_writable_fn(self.ptr, extra, timeout_ms);
    }

    pub fn init(
        pointer: anytype,
        comptime wait_ready_fn: fn (@TypeOf(pointer), []std.posix.pollfd, i32) Error!Readiness,
        comptime wait_writable_fn: fn (@TypeOf(pointer), []std.posix.pollfd, i32) Error!Writability,
    ) Wait {
        const Ptr = @TypeOf(pointer);
        const gen = struct {
            fn ready(ptr: *anyopaque, extra: []std.posix.pollfd, timeout_ms: i32) Error!Readiness {
                const self: Ptr = @ptrCast(@alignCast(ptr));
                return wait_ready_fn(self, extra, timeout_ms);
            }
            fn writable(ptr: *anyopaque, extra: []std.posix.pollfd, timeout_ms: i32) Error!Writability {
                const self: Ptr = @ptrCast(@alignCast(ptr));
                return wait_writable_fn(self, extra, timeout_ms);
            }
        };
        return .{ .ptr = pointer, .wait_ready_fn = gen.ready, .wait_writable_fn = gen.writable };
    }
};

pub const Send = struct {
    ptr: *anyopaque,
    send_now_fn: *const fn (*anyopaque, []const u8) Error!usize,

    pub const Error = websocket.Connection.WriteError;

    pub fn sendNow(self: Send, bytes: []const u8) Error!usize {
        return self.send_now_fn(self.ptr, bytes);
    }

    pub fn init(
        pointer: anytype,
        comptime send_now_fn: fn (@TypeOf(pointer), []const u8) Error!usize,
    ) Send {
        const Ptr = @TypeOf(pointer);
        const gen = struct {
            fn now(ptr: *anyopaque, bytes: []const u8) Error!usize {
                const self: Ptr = @ptrCast(@alignCast(ptr));
                return send_now_fn(self, bytes);
            }
        };
        return .{ .ptr = pointer, .send_now_fn = gen.now };
    }
};

pub const Quiet = struct {
    silence_ms: i64,
    stop_fd: std.posix.fd_t = -1,
    halt_fd: std.posix.fd_t = -1,
};

pub const Client = struct {
    conn: websocket.Connection,
    reader: *std.Io.Reader,
    clock: Clock,
    wait: Wait,
    send: Send,
    quiet: ?Quiet = null,
    halt_fd: std.posix.fd_t = -1,
    last_progress_ms: i64 = 0,
    refused_status: u16 = 0,

    pub fn init(
        allocator: Allocator,
        options: websocket.Options,
        reader: *std.Io.Reader,
        clock: Clock,
        wait: Wait,
        send: Send,
    ) Client {
        return .{
            .conn = websocket.Connection.init(allocator, options),
            .reader = reader,
            .clock = clock,
            .wait = wait,
            .send = send,
        };
    }

    pub fn deinit(self: *Client) void {
        self.conn.deinit();
    }

    pub fn connect(self: *Client, path: []const u8, host: []const u8, subprotocol: []const u8) !void {
        var key: [16]u8 = undefined;
        self.conn.options.random.bytes(&key);
        var hs = try websocket.Handshake.init(self.conn.allocator, path, host, subprotocol, key);
        defer hs.deinit();
        var sent: usize = 0;
        try self.push(hs.request, &sent);
        var handoff = Handoff{ .handshake = &hs, .core = &self.conn };
        defer self.refused_status = hs.status;
        while (true) {
            try self.pull(&handoff);
            if (handoff.done) return;
        }
    }

    pub fn receive(self: *Client) !websocket.Event {
        while (true) {
            const event = try self.conn.next(self.clock.monoMs());
            try self.drain();
            if (event) |e| return e;
            if (self.conn.isClosed()) return error.Closed;
            try self.pull(&self.conn);
            try self.drain();
        }
    }

    pub fn receiveBefore(self: *Client, deadline_ms: i64) !?websocket.Event {
        while (true) {
            const now = self.clock.monoMs();
            if (try self.conn.next(now)) |event| {
                try self.drain();
                return event;
            }
            try self.drain();
            if (self.conn.isClosed()) return error.Closed;
            if (self.reader.bufferedLen() > 0) {
                try self.pull(&self.conn);
                continue;
            }
            if (now >= deadline_ms) return null;
            const timeout_ms: i32 = @intCast(@min(deadline_ms - now, max_wait_ms));
            var no_extra = [_]std.posix.pollfd{};
            const readiness = try self.wait.ready(&no_extra, timeout_ms);
            const after = self.clock.monoMs();
            if (try self.conn.next(after)) |event| {
                try self.drain();
                return event;
            }
            try self.drain();
            if (self.conn.isClosed()) return error.Closed;
            switch (readiness) {
                .readable, .extra => {},
                .interrupted => continue,
                .timed_out => return null,
            }
            try self.pull(&self.conn);
        }
    }

    pub fn waitReadable(self: *Client, extra: []std.posix.pollfd, timeout_ms: i32) Wait.Error!Readied {
        if (self.conn.canAct() or self.reader.bufferedLen() > 0) {
            if (extra.len > 0) {
                switch (try self.wait.ready(extra, 0)) {
                    .readable, .extra => {
                        for (extra) |fd| if (fd.revents != 0) return .socket_and_extra;
                    },
                    .timed_out, .interrupted => {},
                }
            }
            return .buffered;
        }
        const deadline = self.clock.monoMs() +| timeout_ms;
        var remaining = timeout_ms;
        while (true) {
            const readiness = try self.wait.ready(extra, remaining);
            switch (readiness) {
                .readable => {
                    for (extra) |fd| if (fd.revents != 0) return .socket_and_extra;
                    return .socket;
                },
                .extra => return .extra,
                .timed_out => return .timeout,
                .interrupted => {
                    if (remaining < 0) continue;
                    const now = self.clock.monoMs();
                    if (now >= deadline) return .timeout;
                    remaining = @intCast(@min(deadline - now, max_wait_ms));
                },
            }
        }
    }

    pub fn silent(self: *Client) Wait.Error!bool {
        var none = [_]std.posix.pollfd{};
        return switch (try self.waitReadable(&none, 0)) {
            .buffered, .socket, .socket_and_extra => false,
            .extra, .timeout => true,
        };
    }

    pub fn sendText(self: *Client, payload: []const u8) !void {
        try self.conn.sendText(payload);
        try self.drain();
    }

    pub fn sendBinary(self: *Client, payload: []const u8) !void {
        try self.conn.sendBinary(payload);
        try self.drain();
    }

    pub fn ping(self: *Client, payload: []const u8) !void {
        try self.conn.ping(payload);
        try self.drain();
    }

    pub fn close(self: *Client, code: u16, reason: []const u8) !void {
        try self.conn.close(code, reason, self.clock.monoMs());
        try self.drain();
    }

    fn pull(self: *Client, sink: anytype) !void {
        while (true) {
            const buffered = self.reader.buffered();
            if (buffered.len > 0) {
                const take = @min(buffered.len, read_chunk_bytes);
                self.reader.toss(take);
                self.last_progress_ms = self.clock.monoMs();
                try sink.feed(buffered[0..take]);
                return;
            }
            if (self.quiet) |quiet| try self.awaitBytes(quiet);
            var buf: [read_chunk_bytes]u8 = undefined;
            var data: [1][]u8 = .{&buf};
            const n = try self.reader.readVec(&data);
            if (n > 0) {
                self.last_progress_ms = self.clock.monoMs();
                try sink.feed(buf[0..n]);
                return;
            }
            // A TLS record with no data for us (a session ticket, a key
            // update): back to the caller's wait, never a blocking read.
            if (self.reader.bufferedLen() == 0) return;
        }
    }

    fn awaitBytes(self: *Client, quiet: Quiet) !void {
        const deadline = self.last_progress_ms +| quiet.silence_ms;
        while (true) {
            const slice: i32 = @intCast(std.math.clamp(deadline - self.clock.monoMs(), 0, read_slice_ms));
            var extra = [_]std.posix.pollfd{.{ .fd = quiet.stop_fd, .events = std.posix.POLL.IN, .revents = 0 }};
            const readiness = try self.wait.ready(&extra, slice);
            if (extra[0].revents != 0) return error.Stopping;
            switch (readiness) {
                .readable => return,
                .extra, .interrupted => continue,
                .timed_out => if (slice == 0) return error.ReadTimedOut,
            }
        }
    }

    fn drain(self: *Client) !void {
        const pending = self.conn.outbound().len;
        if (pending == 0) return;
        var sent: usize = 0;
        self.push(self.conn.outbound(), &sent) catch |err| {
            self.conn.consumed(sent);
            return err;
        };
        self.conn.consumed(pending);
    }

    fn push(self: *Client, bytes: []const u8, sent: *usize) !void {
        if (self.conn.write_failed) |err| return err;
        self.sendBounded(bytes, sent) catch |err| {
            self.conn.failWrites(err);
            return err;
        };
    }

    fn sendBounded(self: *Client, bytes: []const u8, sent: *usize) websocket.Connection.WriteError!void {
        var deadline = self.clock.monoMs() +| self.conn.options.write_timeout_ms;
        while (sent.* < bytes.len) {
            const t = self.clock.monoMs();
            const n = try self.send.sendNow(bytes[sent.*..]);
            sent.* += n;
            if (n > 0) self.last_progress_ms = t;
            if (sent.* >= bytes.len) return;
            if (n > 0) deadline = t +| self.conn.options.write_timeout_ms;
            try self.awaitWritable(deadline);
        }
    }

    fn awaitWritable(self: *Client, deadline_ms: i64) websocket.Connection.WriteError!void {
        while (true) {
            const now = self.clock.monoMs();
            if (now >= deadline_ms) return error.WriteStalled;
            const slice: i32 = @intCast(@min(deadline_ms - now, write_slice_ms));
            const stop_fd = if (self.quiet) |quiet| quiet.stop_fd else self.halt_fd;
            var extra = [_]std.posix.pollfd{.{ .fd = stop_fd, .events = std.posix.POLL.IN, .revents = 0 }};
            const writability = try self.wait.writable(&extra, slice);
            if (extra[0].revents != 0) return error.Stopping;
            switch (writability) {
                .writable => return,
                .extra, .interrupted => continue,
                .timed_out => {},
            }
        }
    }
};

const read_chunk_bytes = 4096;
const send_timeout_ms = 10_000;
const stream_buffer_bytes = 4096;
const max_wait_ms: i64 = std.math.maxInt(i32);
const write_slice_ms: i64 = 100;
const read_slice_ms: i64 = 100;

const Handoff = struct {
    handshake: *websocket.Handshake,
    core: *websocket.Connection,
    done: bool = false,

    fn feed(self: *Handoff, bytes: []const u8) !void {
        if (try self.handshake.feed(bytes)) |leftover| {
            try self.core.feed(leftover);
            self.done = true;
        }
    }
};

const max_extra_fds = 4;

const PollWait = struct {
    stream: std.Io.net.Stream,

    fn ready(self: *PollWait, extra: []std.posix.pollfd, timeout_ms: i32) Wait.Error!Readiness {
        if (extra.len > max_extra_fds) return error.WaitFailed;
        var fds: [1 + max_extra_fds]std.posix.pollfd = undefined;
        fds[0] = .{ .fd = self.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 };
        for (extra, 0..) |fd, i| fds[1 + i] = fd;
        const waited = os.wait(fds[0 .. 1 + extra.len], timeout_ms) catch return error.WaitFailed;
        for (extra, 0..) |*fd, i| fd.revents = fds[1 + i].revents;
        return switch (waited) {
            .ready => if (fds[0].revents != 0) .readable else .extra,
            .timed_out => .timed_out,
            .interrupted => .interrupted,
        };
    }

    fn writable(self: *PollWait, extra: []std.posix.pollfd, timeout_ms: i32) Wait.Error!Writability {
        if (extra.len > max_extra_fds) return error.WaitFailed;
        var fds: [1 + max_extra_fds]std.posix.pollfd = undefined;
        fds[0] = .{ .fd = self.stream.socket.handle, .events = std.posix.POLL.OUT, .revents = 0 };
        for (extra, 0..) |fd, i| fds[1 + i] = fd;
        const waited = os.wait(fds[0 .. 1 + extra.len], timeout_ms) catch return error.WaitFailed;
        for (extra, 0..) |*fd, i| fd.revents = fds[1 + i].revents;
        return switch (waited) {
            .ready => if (fds[0].revents != 0) .writable else .extra,
            .timed_out => .timed_out,
            .interrupted => .interrupted,
        };
    }

    fn sendNow(self: *PollWait, bytes: []const u8) Send.Error!usize {
        return os.sendNow(self.stream.socket.handle, bytes);
    }
};

/// What a TLS connection checks the server's certificate against.
pub const Tls = struct {
    /// The name the certificate must be for.
    host: []const u8,
    ca: @FieldType(std.crypto.tls.Client.Options, "ca"),
};

const tls_buffer_bytes = std.crypto.tls.Client.min_buffer_len;
pub const head_bytes = 32 << 10;

/// The socket's bytes, read only once poll says they are there, and
/// within silence_ms.
const SocketReader = struct {
    fd: std.posix.fd_t,
    stop_fd: std.posix.fd_t,
    silence_ms: i64,
    clock: Clock,
    until_ms: i64,
    err: ?anyerror = null,
    interface: std.Io.Reader,

    fn stream(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *SocketReader = @alignCast(@fieldParentPtr("interface", r));
        const dest = limit.slice(try w.writableSliceGreedy(1));
        const deadline = @min(self.clock.monoMs() + self.silence_ms, self.until_ms);
        while (true) {
            const left = deadline - self.clock.monoMs();
            if (left <= 0) return self.fail(error.ReadTimedOut);
            var fds = [_]std.posix.pollfd{
                .{ .fd = self.fd, .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = self.stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = os.wait(&fds, @intCast(@min(left, read_slice_ms))) catch |err| return self.fail(err);
            if (fds[0].revents == 0) {
                if (fds[1].revents != 0) return self.fail(error.Stopping);
                continue;
            }
            const n = os.read(self.fd, dest) catch |err| return self.fail(err);
            if (n == 0) return error.EndOfStream;
            w.advance(n);
            return n;
        }
    }

    fn fail(self: *SocketReader, err: anyerror) error{ReadFailed} {
        self.err = err;
        return error.ReadFailed;
    }
};

const SocketWriter = struct {
    fd: std.posix.fd_t,
    stop_fd: std.posix.fd_t,
    stall_ms: i64 = send_timeout_ms,
    err: ?websocket.Connection.WriteError = null,
    interface: std.Io.Writer,

    fn init(fd: std.posix.fd_t, stop_fd: std.posix.fd_t, buffer: []u8) SocketWriter {
        return .{ .fd = fd, .stop_fd = stop_fd, .interface = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
    }

    fn drain(w: *std.Io.Writer, parts: []const []const u8, _: usize) std.Io.Writer.Error!usize {
        const self: *SocketWriter = @alignCast(@fieldParentPtr("interface", w));
        const bytes = if (w.end > 0) w.buffered() else for (parts) |part| {
            if (part.len > 0) break part;
        } else return 0;
        const deadline = os.now() + self.stall_ms;
        while (true) {
            const n = os.sendNow(self.fd, bytes) catch |err| return self.fail(err);
            if (n > 0) return w.consume(n);
            const left = deadline - os.now();
            if (left <= 0) return self.fail(error.WriteStalled);
            var fds = [_]std.posix.pollfd{
                .{ .fd = self.fd, .events = std.posix.POLL.OUT, .revents = 0 },
                .{ .fd = self.stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
            };
            const waited = os.wait(&fds, @intCast(left)) catch return self.fail(error.WaitFailed);
            if (fds[1].revents != 0) return self.fail(error.Stopping);
            if (waited == .timed_out) return self.fail(error.WriteStalled);
        }
    }

    fn fail(self: *SocketWriter, err: websocket.Connection.WriteError) error{WriteFailed} {
        self.err = err;
        return error.WriteFailed;
    }
};

pub const Secure = struct {
    input: SocketReader,
    output: SocketWriter,
    client: std.crypto.tls.Client,
    in_buffer: [tls_buffer_bytes]u8,
    out_buffer: [tls_buffer_bytes]u8,
    plain_in: [tls_buffer_bytes + head_bytes]u8,
    plain_out: [tls_buffer_bytes]u8,
    poll: PollWait,

    /// Readable at once while a whole record waits in the input's buffer,
    /// which no poll of the socket sees; else as the socket polls.
    fn ready(self: *Secure, extra: []std.posix.pollfd, timeout_ms: i32) Wait.Error!Readiness {
        if (!wholeRecord(self.input.interface.buffered())) return self.poll.ready(extra, timeout_ms);
        if (extra.len > 0) _ = try self.poll.ready(extra, 0);
        return .readable;
    }

    fn writable(self: *Secure, extra: []std.posix.pollfd, timeout_ms: i32) Wait.Error!Writability {
        return self.poll.writable(extra, timeout_ms);
    }

    pub fn sendNow(self: *Secure, bytes: []const u8) Send.Error!usize {
        self.sealAll(bytes) catch return self.output.err.?;
        return bytes.len;
    }

    fn sealAll(self: *Secure, bytes: []const u8) std.Io.Writer.Error!void {
        try self.client.writer.writeAll(bytes);
        try self.client.writer.flush();
        try self.output.interface.flush();
    }
};

fn wholeRecord(buffered: []const u8) bool {
    if (buffered.len < 5) return false;
    return buffered.len >= 5 + @as(usize, std.mem.readInt(u16, buffered[3..5], .big));
}

pub const Connection = struct {
    allocator: Allocator,
    io: std.Io,
    stream: std.Io.net.Stream,
    reader: std.Io.net.Stream.Reader,
    wait_source: PollWait,
    client: Client,
    read_buffer: []u8,
    secure: ?*Secure = null,

    pub fn deinit(self: *Connection) void {
        self.stream.close(self.io);
        self.client.deinit();
        self.allocator.free(self.read_buffer);
        if (self.secure) |s| self.allocator.destroy(s);
    }
};

pub fn upgrade(
    io: std.Io,
    allocator: Allocator,
    out: *Connection,
    stream: std.Io.net.Stream,
    options: websocket.Options,
    clock: Clock,
    path: []const u8,
    host: []const u8,
    subprotocol: []const u8,
    quiet: Quiet,
    tls: ?Tls,
) !void {
    errdefer stream.close(io);
    const read_buffer = try allocator.alloc(u8, stream_buffer_bytes);
    errdefer allocator.free(read_buffer);
    out.* = .{
        .allocator = allocator,
        .io = io,
        .stream = stream,
        .reader = undefined,
        .wait_source = .{ .stream = stream },
        .client = undefined,
        .read_buffer = read_buffer,
    };
    out.reader = std.Io.net.Stream.Reader.init(stream, io, read_buffer);
    var reader = &out.reader.interface;
    var wait = Wait.init(&out.wait_source, PollWait.ready, PollWait.writable);
    var send = Send.init(&out.wait_source, PollWait.sendNow);
    if (tls) |t| {
        const s = try secureOver(allocator, io, stream, t, quiet, clock, std.math.maxInt(i64));
        out.secure = s;
        reader = &s.client.reader;
        wait = Wait.init(s, Secure.ready, Secure.writable);
        send = Send.init(s, Secure.sendNow);
    }
    errdefer if (out.secure) |s| allocator.destroy(s);
    out.client = Client.init(allocator, options, reader, clock, wait, send);
    errdefer out.client.deinit();
    out.client.quiet = quiet;
    out.client.halt_fd = quiet.halt_fd;
    out.client.connect(path, host, subprotocol) catch |err| return if (err == error.UpgradeRefused and refusedAccess(out.client.refused_status)) error.Forbidden else err;
}

pub fn secureOver(allocator: Allocator, io: std.Io, stream: std.Io.net.Stream, t: Tls, quiet: Quiet, clock: Clock, until_ms: i64) !*Secure {
    const s = try allocator.create(Secure);
    errdefer allocator.destroy(s);
    const fd = stream.socket.handle;
    s.input = .{ .fd = fd, .stop_fd = quiet.stop_fd, .silence_ms = quiet.silence_ms, .clock = clock, .until_ms = until_ms, .interface = .{ .vtable = &.{ .stream = SocketReader.stream }, .buffer = &s.in_buffer, .seek = 0, .end = 0 } };
    s.output = .init(fd, quiet.stop_fd, &s.out_buffer);
    s.poll = .{ .stream = stream };
    var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = undefined;
    io.random(&entropy);
    s.client = std.crypto.tls.Client.init(&s.input.interface, &s.output.interface, .{
        .host = .{ .explicit = t.host },
        .ca = t.ca,
        .read_buffer = &s.plain_in,
        .write_buffer = &s.plain_out,
        .entropy = &entropy,
        .realtime_now = std.Io.Clock.real.now(io),
    }) catch |err| return switch (err) {
        error.ReadFailed => s.input.err orelse err,
        error.WriteFailed => s.output.err orelse err,
        else => err,
    };
    s.input.stop_fd = quiet.halt_fd;
    s.output.stop_fd = quiet.halt_fd;
    return s;
}

fn refusedAccess(status: u16) bool {
    return status == 401 or status == 403;
}

const testing = std.testing;

const test_peer = @import("test_peer.zig");
const test_log = @import("../test_log.zig");
const seq = "the sample nonce" ++ "\x37\xfa\x21\x3d";

test "websocket client handshake, message, ping and pong" {
    const pong = try test_peer.peerFrame(testing.allocator, 0x8A, "x");
    defer testing.allocator.free(pong);
    const ping = try test_peer.peerFrame(testing.allocator, 0x89, "hb");
    defer testing.allocator.free(ping);
    const text = try test_peer.peerFrame(testing.allocator, 0x81, "hi");
    defer testing.allocator.free(text);
    const close = try test_peer.peerFrame(testing.allocator, 0x88, "\x03\xe8");
    defer testing.allocator.free(close);
    const stream = try std.mem.concat(testing.allocator, u8, &.{ test_peer.response_101, pong, ping, text, close });
    defer testing.allocator.free(stream);
    var driven: test_peer.Driven = undefined;
    try driven.initWith(testing.allocator, seq, stream, .{ .max_message_bytes = 1024 });
    defer driven.deinit();
    const client = &driven.client;

    try client.connect("/api/control", "localhost", "rex.control.v1");

    try client.ping("x");
    const ping_frame = try test_peer.maskedFrame(testing.allocator, 0x89, 0, seq, "x");
    defer testing.allocator.free(ping_frame);
    try test_peer.expectWritten(&driven.writer, &.{ test_peer.golden_request, ping_frame });

    const event = try client.receive();
    try testing.expectEqualStrings("hi", event.message.payload);
    try testing.expectEqual(websocket.MessageKind.text, event.message.kind);
    const pong_frame = try test_peer.maskedFrame(testing.allocator, 0x8A, 1, seq, "hb");
    defer testing.allocator.free(pong_frame);
    try test_peer.expectWritten(&driven.writer, &.{ test_peer.golden_request, ping_frame, pong_frame });
    try testing.expectEqual(@as(u64, pong.len + ping.len + text.len + close.len), client.conn.received);

    try client.ping("y");
    const ping_y = try test_peer.maskedFrame(testing.allocator, 0x89, 2, seq, "y");
    defer testing.allocator.free(ping_y);

    _ = try client.receive();
    const echo = try test_peer.maskedFrame(testing.allocator, 0x88, 3, seq, "\x03\xe8");
    defer testing.allocator.free(echo);
    try test_peer.expectWritten(&driven.writer, &.{ test_peer.golden_request, ping_frame, pong_frame, ping_y, echo });

    try testing.expectError(error.Closed, client.sendText("late"));
    try testing.expectError(error.Closed, client.receive());
}

test "websocket client peer close mid-stream" {
    const text = try test_peer.peerFrame(testing.allocator, 0x81, "partial");
    defer testing.allocator.free(text);
    const reason = "no common API revision: want 19, have 20";
    const close = try test_peer.peerFrame(testing.allocator, 0x88, "\x03\xf0" ++ reason);
    defer testing.allocator.free(close);
    const stream = try std.mem.concat(testing.allocator, u8, &.{ test_peer.response_101, text, close });
    defer testing.allocator.free(stream);
    var driven: test_peer.Driven = undefined;
    try driven.initWith(testing.allocator, seq, stream, .{ .max_message_bytes = 1024 });
    defer driven.deinit();
    const client = &driven.client;

    try client.connect("/api/control", "localhost", "rex.control.v1");
    const event = try client.receive();
    try testing.expectEqualStrings("partial", event.message.payload);
    const closed = try client.receive();
    try testing.expectEqual(@as(u16, 1008), closed.closed.code.?);
    try testing.expectEqualStrings(reason, closed.closed.reason);
    const echo = try test_peer.maskedFrame(testing.allocator, 0x88, 0, seq, "\x03\xf0");
    defer testing.allocator.free(echo);
    try test_peer.expectWritten(&driven.writer, &.{ test_peer.golden_request, echo });
}

test "a TLS connection's reader gives up at its deadline, however steadily the peer trickles" {
    const pipe = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(pipe);
    try os.writeAll(pipe[1], "trickled");
    var clock: test_peer.FakeClock = .{};
    var byte: [1]u8 = undefined;
    var in: SocketReader = .{ .fd = pipe[0], .stop_fd = -1, .silence_ms = 10_000, .clock = .init(&clock, test_peer.FakeClock.monoMs), .until_ms = clock.mono_ms + 60_000, .interface = .{ .vtable = &.{ .stream = SocketReader.stream }, .buffer = &byte, .seek = 0, .end = 0 } };
    for ("trickle") |want| {
        try testing.expectEqual(want, try in.interface.takeByte());
        clock.mono_ms += 9_000;
    }
    try testing.expectError(error.ReadFailed, in.interface.takeByte());
    try testing.expectEqual(error.ReadTimedOut, in.err.?);
}

test "a TLS connection's writer sends no more than the peer takes, and waiting for room ends as stalled at its limit, however little the peer takes meanwhile, and at once at its stop" {
    const SlowPeer = struct {
        fn run(fd: std.posix.fd_t, stop_fd: std.posix.fd_t) void {
            var piece: [stream_buffer_bytes]u8 = undefined;
            while (!test_log.readyWithin(stop_fd, 5)) _ = os.read(fd, &piece) catch return;
        }
        fn fill(out: *SocketWriter) !void {
            const piece: [stream_buffer_bytes]u8 = @splat('x');
            for (0..100) |_| try out.interface.writeAll(&piece);
        }
    };
    var pair: [2]std.posix.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &pair));
    defer os.closePipe(pair);
    const stop = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(stop);
    var buffer: [stream_buffer_bytes]u8 = undefined;
    var out: SocketWriter = .init(pair[0], stop[0], &buffer);
    const peer = try std.Thread.spawn(.{}, SlowPeer.run, .{ pair[1], stop[0] });
    defer peer.join();
    defer os.poke(stop);
    out.stall_ms = 20;
    try testing.expectError(error.WriteFailed, SlowPeer.fill(&out));
    try testing.expectEqual(error.WriteStalled, out.err.?);
    out.stall_ms = 1000;
    os.poke(stop);
    try testing.expectError(error.WriteFailed, SlowPeer.fill(&out));
    try testing.expectEqual(error.Stopping, out.err.?);
}
