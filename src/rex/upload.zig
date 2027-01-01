//! One upload batch on its own thread: each file's bytes, or each dropped item's tar, sent to the host on a data connection.
//! For each file it asks main for a ticket just before the file's stream
//! (a ticket expires), opens a rex.data.bytes.v1 data connection, sends
//! exactly the file's bytes, or the item's tar, in messages of at most 64 KiB
//! and an empty one, and waits for rex's close 1000. A failed file ends the
//! batch; rex types a terminal's paths once every file of its batch has
//! landed, and keeps what a drop had landed.
const std = @import("std");
const os = @import("../os.zig");
const endpoint = @import("endpoint.zig");
const api = @import("api.zig");
const data = @import("data.zig");
const rex = @import("host.zig");
const wsc = @import("../ws/websocket_client.zig");
const tar = @import("tar.zig");

pub const max_files = 16;
pub const max_file_bytes: u64 = 100 * 1024 * 1024;
const chunk_bytes = tar.chunk_bytes;
const progress_step_bytes = 250_000;
const progress_steps = 50;

pub const File = struct {
    name: []u8,
    source: tar.Source,
    size: u64,
    folder: bool = false,
    ref: []u8,

    pub fn fromTree(a: std.mem.Allocator, path: []const u8) !File {
        const fd = try os.open(path, .{ .CLOEXEC = true, .NONBLOCK = true }, 0);
        defer os.close(fd);
        const st = try os.fstat(fd);
        const folder = st.mode & 0o170000 == 0o040000;
        if (!folder and st.mode & 0o170000 != 0o100000) return error.NotAFile;
        const owned = try a.dupe(u8, path);
        errdefer a.free(owned);
        const name = try a.dupe(u8, std.fs.path.basename(path));
        errdefer a.free(name);
        return .{ .name = name, .source = .{ .path = owned }, .size = if (folder) 0 else st.size, .folder = folder, .ref = try a.dupe(u8, &newRef("upload:")) };
    }

    pub fn fromPath(a: std.mem.Allocator, path: []const u8) !File {
        var file = try fromTree(a, path);
        errdefer file.deinit(a);
        if (file.folder) return error.NotAFile;
        if (file.size > max_file_bytes) return error.TooLarge;
        return file;
    }

    /// Takes the bytes.
    pub fn fromBytes(a: std.mem.Allocator, name: []const u8, bytes: []u8) !File {
        if (bytes.len > max_file_bytes) return error.TooLarge;
        const owned = try a.dupe(u8, name);
        errdefer a.free(owned);
        return .{ .name = owned, .source = .{ .bytes = bytes }, .size = bytes.len, .ref = try a.dupe(u8, &newRef("upload:")) };
    }

    pub fn deinit(self: *File, a: std.mem.Allocator) void {
        a.free(self.name);
        a.free(self.ref);
        switch (self.source) {
            inline else => |owned| a.free(owned),
        }
    }
};

pub fn freeFiles(a: std.mem.Allocator, files: []File) void {
    for (files) |*f| f.deinit(a);
    a.free(files);
}

pub fn newRef(comptime prefix: []const u8) [prefix.len + 36]u8 {
    var out: [prefix.len + 36]u8 = undefined;
    @memcpy(out[0..prefix.len], prefix);
    uuid(out[prefix.len..]);
    return out;
}

fn uuid(out: *[36]u8) void {
    var b: [16]u8 = undefined;
    if (std.os.linux.getrandom(&b, b.len, 0) != b.len) {
        var prng = std.Random.DefaultPrng.init(os.monotonicNs());
        prng.random().bytes(&b);
    }
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    api.writeUuid(b, out);
}

/// Why a batch ended short, in the words the person needs: rex's own
/// message when it refused the upload.
pub const Failure = union(enum) { changed, terminal_closed, host_canceled, unreadable, refused: []const u8, other };

pub const State = union(enum) { running, done, failed: Failure };

fn failureOf(err: anyerror) Failure {
    return switch (err) {
        error.ChangedWhileUploading => .changed,
        error.TerminalClosed => .terminal_closed,
        error.HostCanceled => .host_canceled,
        error.Unreadable => .unreadable,
        else => .other,
    };
}

fn closedAs(code: u16) error{ ChangedWhileUploading, TerminalClosed, HostCanceled, NotLanded }!void {
    return switch (code) {
        1000 => {},
        4006 => error.ChangedWhileUploading,
        4000 => error.TerminalClosed,
        1001 => error.HostCanceled,
        else => error.NotLanded,
    };
}

pub const Kind = enum { raw, tar };

pub const Progress = struct { done: usize = 0, sent: u64 = 0 };

pub const Batch = struct {
    files: []File,
    kind: Kind,
    id: [36]u8,
    canceled: std.atomic.Value(bool) = .init(false),
    told_bytes: u64 = 0,
    worker: rex.DataWorker(Shared),

    pub const Shared = struct {
        want: ?usize = null,
        ticket: ?[16]u8 = null,
        refused: bool = false,
        /// rex's message for a refusal, as far as it fits.
        why: [200]u8 = undefined,
        why_len: usize = 0,
        progress: Progress = .{},
        state: State = .running,
    };

    /// Takes the files; t is the endpoint the control connection used.
    pub fn create(a: std.mem.Allocator, kind: Kind, files: []File, t: endpoint.Try, wake: rex.Wake) !*Batch {
        if (files.len == 0 or (kind == .raw and files.len > max_files)) return error.BadBatch;
        return rex.startWorker(Batch, run, a, t, wake, .{ .files = files, .kind = kind, .id = newRef(""), .worker = undefined });
    }

    pub fn cancel(self: *Batch) void {
        self.canceled.store(true, .release);
        self.worker.thread.poke();
    }

    pub fn destroy(self: *Batch) void {
        self.worker.deinit();
        freeFiles(self.worker.alloc, self.files);
        self.worker.alloc.destroy(self);
    }

    pub fn takeWant(self: *Batch) ?usize {
        const shared = self.worker.shared.lock();
        defer self.worker.shared.unlock();
        const w = shared.want;
        shared.want = null;
        return w;
    }

    /// upload_begin's ticket, or null when rex refused it, with its message.
    pub fn give(self: *Batch, ticket: ?[16]u8, why: []const u8) void {
        const shared = self.worker.shared.lock();
        if (ticket) |t| shared.ticket = t else {
            shared.refused = true;
            shared.why_len = @min(why.len, shared.why.len);
            @memcpy(shared.why[0..shared.why_len], why[0..shared.why_len]);
        }
        self.worker.shared.unlock();
        self.worker.thread.poke();
    }

    pub fn progress(self: *Batch) Progress {
        defer self.worker.shared.unlock();
        return self.worker.shared.lock().progress;
    }

    /// A refusal's message points into the batch, which lives until destroy.
    pub fn outcome(self: *Batch) State {
        defer self.worker.shared.unlock();
        const shared = self.worker.shared.lock();
        return switch (shared.state) {
            .failed => |f| if (f == .refused) .{ .failed = .{ .refused = shared.why[0..shared.why_len] } } else shared.state,
            else => shared.state,
        };
    }

    fn run(self: *Batch) void {
        for (self.files, 0..) |*f, i| {
            const ticket = self.awaitTicket(i) orelse return self.end(.{ .failed = .{ .refused = "" } });
            self.stream(f, ticket) catch |err| return self.end(.{ .failed = failureOf(err) });
            self.worker.shared.lock().progress.done = i + 1;
            self.worker.shared.unlock();
            self.worker.wake.func(self.worker.wake.ctx);
        }
        self.end(.done);
    }

    fn end(self: *Batch, state: State) void {
        self.worker.tell("state", if (self.canceled.load(.acquire)) .done else state);
    }

    fn awaitTicket(self: *Batch, index: usize) ?[16]u8 {
        self.worker.tell("want", index);
        while (true) {
            if (!self.worker.thread.sleep(-1) or self.ended()) return null;
            const shared = self.worker.shared.lock();
            defer self.worker.shared.unlock();
            if (shared.ticket) |t| {
                shared.ticket = null;
                return t;
            }
            if (shared.refused) return null;
        }
    }

    fn stream(self: *Batch, f: *File, ticket: [16]u8) !void {
        var conn: wsc.Connection = undefined;
        self.worker.open(&conn, ticket, 1 << 20, data.tunnel_subprotocol) catch |err| return if (self.kind == .raw or err == error.Refused) err else if (err == error.Unavailable) error.TerminalClosed else error.HostCanceled;
        defer conn.deinit();
        switch (self.kind) {
            .raw => try self.sendBytes(&conn.client, f),
            .tar => try self.sendTar(&conn.client, f),
        }
    }

    fn sendBytes(self: *Batch, client: *wsc.Client, f: *File) !void {
        switch (f.source) {
            .bytes => |bytes| {
                var rest: []const u8 = bytes;
                while (rest.len > 0) {
                    const n = @min(chunk_bytes, rest.len);
                    try client.sendBinary(rest[0..n]);
                    self.count(n);
                    rest = rest[n..];
                    if (self.worker.thread.stopped()) return error.Stopped;
                }
            },
            .path => |path| {
                const fd = try os.open(path, .{ .CLOEXEC = true }, 0);
                defer os.close(fd);
                var buf: [chunk_bytes]u8 = undefined;
                var sent: u64 = 0;
                while (true) {
                    const n = try os.read(fd, &buf);
                    if (n == 0) break;
                    sent += n;
                    if (sent > f.size) return error.ChangedWhileUploading;
                    try client.sendBinary(buf[0..n]);
                    self.count(n);
                    if (self.worker.thread.stopped()) return error.Stopped;
                }
                if (sent != f.size) return error.ChangedWhileUploading;
            },
        }
        try client.sendBinary("");
        switch (try client.receive()) {
            .message => return error.UnexpectedData,
            .closed => |closed| try closedAs(closed.code orelse 0),
        }
    }

    fn ended(self: *Batch) bool {
        return self.canceled.load(.acquire) or self.worker.thread.stopped();
    }

    const Sink = struct {
        batch: *Batch,
        client: *wsc.Client,
        landed: anyerror!bool = false,

        pub fn sendBinary(self: *Sink, message: []const u8) !void {
            if (self.batch.ended()) return error.Stopped;
            self.landed = heard(self.client);
            if (self.landed catch true) return error.Closed;
            try self.client.sendBinary(message);
            self.batch.count(message.len);
        }
    };

    fn count(self: *Batch, n: usize) void {
        const shared = self.worker.shared.lock();
        shared.progress.sent += n;
        const sent = shared.progress.sent;
        self.worker.shared.unlock();
        if (sent - self.told_bytes < @max(progress_step_bytes, sent / progress_steps)) return;
        self.told_bytes = sent;
        self.worker.wake.func(self.worker.wake.ctx);
    }

    fn sendTar(self: *Batch, client: *wsc.Client, f: *const File) !void {
        client.conn.options.write_timeout_ms = rex.Keepalive.answer_ms;
        var sink: Sink = .{ .batch = self, .client = client };
        var buffer: [chunk_bytes]u8 = undefined;
        var out: tar.Out(Sink) = .init(&sink, &buffer);
        tar.write(self.worker.alloc, os.io(), &out.writer, f.name, f.source) catch |err| {
            if (err != error.WriteFailed or self.ended()) {
                closeEarly(client);
                return err;
            }
            return if (try sink.landed) {} else error.HostCanceled;
        };
        client.sendBinary("") catch return error.HostCanceled;
        try self.awaitLanded(client);
    }

    fn awaitLanded(self: *Batch, client: *wsc.Client) !void {
        var keepalive = rex.Keepalive.init(client.clock.monoMs(), client.conn.received);
        while (!self.ended()) {
            keepalive.heard(client.conn.received);
            if (keepalive.due(client.clock.monoMs())) |due| switch (due) {
                .ping => client.ping("") catch return error.HostCanceled,
                .give_up => if (client.silent() catch return error.HostCanceled) return error.HostCanceled,
            };
            var extra = [_]std.posix.pollfd{.{ .fd = self.worker.thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
            switch (client.waitReadable(&extra, keepalive.waitMs(client.clock.monoMs())) catch return error.HostCanceled) {
                .timeout => {},
                .extra => os.drain(self.worker.thread.pipe),
                .buffered, .socket, .socket_and_extra => {
                    os.drain(self.worker.thread.pipe);
                    if (try heard(client)) return;
                },
            }
        }
        closeEarly(client);
        return error.Stopped;
    }

    fn heard(client: *wsc.Client) !bool {
        if (client.silent() catch return error.HostCanceled) return false;
        while (client.receiveBefore(client.clock.monoMs() + 1) catch return error.HostCanceled) |event| switch (event) {
            .message => |m| if (m.payload.len != 0) return error.UnexpectedData,
            .closed => |closed| {
                try closedAs(closed.code orelse 0);
                return true;
            },
        };
        return false;
    }

    fn closeEarly(client: *wsc.Client) void {
        client.close(1000, "") catch return;
        while (true) switch (client.receive() catch return) {
            .message => {},
            .closed => return,
        };
    }
};

const testing = std.testing;
const test_peer = @import("../ws/test_peer.zig");
const test_data = @import("test_data.zig");

test "a ref is upload: and a lower-case v4 UUID; a large or odd file is refused" {
    const r = newRef("upload:");
    try testing.expectEqualStrings("upload:", r[0..7]);
    for (r[7..], 0..) |ch, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) try testing.expectEqual(@as(u8, '-'), ch) else try testing.expect(std.ascii.isDigit(ch) or (ch >= 'a' and ch <= 'f'));
    }
    try testing.expectEqual(@as(u8, '4'), r[7 + 14]);
    try testing.expect(std.mem.indexOfScalar(u8, "89ab", r[7 + 19]) != null);
    try testing.expectError(error.NotAFile, File.fromPath(testing.allocator, "/"));
    var f = try File.fromPath(testing.allocator, "/etc/hostname");
    defer f.deinit(testing.allocator);
    try testing.expectEqualStrings("hostname", f.name);
    var folder = try File.fromTree(testing.allocator, "/etc");
    defer folder.deinit(testing.allocator);
    try testing.expect(folder.folder);
    try testing.expectError(error.NotAFile, File.fromTree(testing.allocator, "/dev/null"));
}

test "a drop's stream is the item's tar and an empty message, rex's ping answered while it is sent, done at rex's close 1000 after rex's own empty message, however long rex takes to write the item while it answers nom's pings, unless it answers nothing for 75 s; its other closes say why it failed, one that comes while nom sends ending the sending; cancelled while it sends or waits, or with a file it can't read, nom closes it with 1000; one cancelled as its ticket comes sends nothing; an upload's file, from memory or disk, is sent as its bytes and counted as they go" {
    const FakeRex = struct {
        driven: *test_peer.Driven,
        reader: *test_peer.ChunkedReader,
        batch: *Batch,
        case: Case,
        takes_from_ms: i64,
        pings: usize = 0,
        finished_ms: ?i64 = null,

        const Case = struct {
            messages: []const []const u8 = &.{""},
            code: u16 = 1000,
            chunks_while_sending: usize = 1,
            pongs: usize = 0,
            takes_after_ms: i64 = 0,
            closes_after_ms: i64 = 0,
            cancel: enum { never, sending, waiting } = .never,
            raw: enum { no, bytes, path } = .no,
            gone: bool = false,
            finishes: bool = true,
            want: ?anyerror = null,
        };

        fn sendNow(self: *@This(), bytes: []const u8) wsc.Send.Error!usize {
            if (self.driven.clock.mono_ms < self.takes_from_ms) return 0;
            if (bytes.len == 6 and bytes[0] == 0x82) self.finished_ms = self.driven.clock.mono_ms;
            if (bytes[0] == 0x89) self.pings += 1;
            return self.driven.send.sendNow(bytes);
        }

        fn writable(self: *@This(), _: []std.posix.pollfd, timeout_ms: i32) wsc.Wait.Error!wsc.Writability {
            self.driven.clock.mono_ms += timeout_ms;
            return .writable;
        }

        fn ready(self: *@This(), extra: []std.posix.pollfd, timeout_ms: i32) wsc.Wait.Error!wsc.Readiness {
            if (self.case.cancel == .waiting and self.finished_ms != null and extra.len > 0) {
                self.case.cancel = .never;
                self.batch.cancel();
                extra[0].revents = std.posix.POLL.IN;
                return .extra;
            }
            const clock = &self.driven.clock;
            const sent_chunks = self.case.chunks_while_sending + @min(self.pings, self.case.pongs);
            const comes_ms = if (self.reader.next <= sent_chunks) clock.mono_ms else if (self.finished_ms) |at| at + self.case.closes_after_ms else std.math.maxInt(i64);
            if (comes_ms > clock.mono_ms + timeout_ms) {
                clock.mono_ms += timeout_ms;
                return .timed_out;
            }
            clock.mono_ms = @max(clock.mono_ms, comes_ms);
            return .readable;
        }
    };
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const key = "nom drop upload keys";
    const s = std.time.ms_per_s;
    const cases = [_]FakeRex.Case{
        .{},
        .{ .messages = &.{} },
        .{ .takes_after_ms = 40 * s, .closes_after_ms = 60 * s },
        .{ .takes_after_ms = 50 * s, .finishes = false, .want = error.HostCanceled },
        .{ .closes_after_ms = 100 * s, .pongs = 3 },
        .{ .closes_after_ms = 80 * s, .want = error.HostCanceled },
        .{ .code = 4000, .want = error.TerminalClosed },
        .{ .code = 4006, .want = error.ChangedWhileUploading },
        .{ .code = 1001, .want = error.HostCanceled },
        .{ .code = 1011, .want = error.NotLanded },
        .{ .messages = &.{"late"}, .want = error.UnexpectedData },
        .{ .code = 4000, .chunks_while_sending = 2, .finishes = false, .want = error.TerminalClosed },
        .{ .code = 4006, .cancel = .sending, .finishes = false, .want = error.WriteFailed },
        .{ .code = 4006, .cancel = .waiting, .want = error.Stopped },
        .{ .code = 4006, .gone = true, .finishes = false, .want = error.Unreadable },
        .{ .messages = &.{}, .raw = .bytes },
        .{ .messages = &.{}, .raw = .path },
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.txt", .data = "abc" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const on_disk = path_buf[0..try tmp.dir.realPathFile(testing.io, "a.txt", &path_buf)];
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const upgrade = try test_peer.accept101(arena, key[0..16].*, data.tunnel_subprotocol);
        const rest = (try test_data.peer(arena, key, data.tunnel_subprotocol, case.messages, .{ .code = case.code, .reason = "" }))[upgrade.len..];
        const pongs_sent: [3][]const u8 = @splat(try test_peer.peerFrame(arena, 0x8A, ""));
        const ping = try test_peer.peerFrame(arena, 0x89, "here");
        var reader: test_peer.ChunkedReader = .init(try std.mem.concat(arena, []const u8, &.{ &.{ upgrade, ping }, pongs_sent[0..case.pongs], &.{rest} }));
        var driven: test_peer.Driven = undefined;
        try driven.initReader(testing.allocator, key, &reader.interface, .{ .max_message_bytes = 1 << 20 });
        defer driven.deinit();
        try driven.client.connect(data.data_path, "localhost", data.tunnel_subprotocol);
        var files = [_]File{try File.fromBytes(testing.allocator, "a.txt", try testing.allocator.dupe(u8, "abc"))};
        defer files[0].deinit(testing.allocator);
        var batch: Batch = .{ .files = &files, .kind = if (case.raw == .no) .tar else .raw, .id = newRef(""), .worker = .{ .alloc = testing.allocator, .dial = .{ .unix = "" }, .wake = .{ .func = test_data.noWake, .ctx = null }, .thread = try .init() } };
        defer batch.worker.thread.close();
        var fake: FakeRex = .{ .driven = &driven, .reader = &reader, .batch = &batch, .case = case, .takes_from_ms = driven.clock.mono_ms + case.takes_after_ms };
        driven.client.wait = .init(&fake, FakeRex.ready, FakeRex.writable);
        driven.client.send = .init(&fake, FakeRex.sendNow);
        if (case.cancel == .sending) {
            batch.cancel();
            batch.give(@as([16]u8, @splat('t')), "");
            try testing.expect(batch.awaitTicket(0) == null);
        }
        var absent: File = files[0];
        if (case.gone) absent.source = .{ .path = "/nom-no-such-file" };
        if (case.raw == .path) absent.source = .{ .path = on_disk };
        const got = switch (batch.kind) {
            .raw => batch.sendBytes(&driven.client, &absent),
            .tar => batch.sendTar(&driven.client, &absent),
        };
        if (case.want) |want| try testing.expectError(want, got) else try got;
        const sent = try test_peer.unmaskClientFrames(arena, driven.writer.written(), 0x2);
        const closes = try test_peer.unmaskClientFrames(arena, driven.writer.written(), 0x8);
        if (case.cancel != .never or case.gone) {
            try testing.expectEqual(@as(usize, 1), closes.len);
            try testing.expectEqualStrings("\x03\xe8", closes[0]);
        }
        try testing.expectEqual(case.finishes, fake.finished_ms != null);
        if (!case.finishes) {
            try testing.expectEqual(@as(usize, 0), sent.len);
            continue;
        }
        const pongs = try test_peer.unmaskClientFrames(arena, driven.writer.written(), 0xA);
        try testing.expectEqualStrings("here", pongs[0]);
        try testing.expectEqualStrings("", sent[sent.len - 1]);
        var total: u64 = 0;
        for (sent) |message| total += message.len;
        try testing.expectEqual(total, batch.progress().sent);
        if (batch.kind == .raw) {
            try testing.expectEqualStrings("abc", sent[0]);
            continue;
        }
        var tar_reader: std.Io.Reader = .fixed(try std.mem.concat(arena, u8, sent));
        var names: [2][std.fs.max_path_bytes]u8 = undefined;
        var it: std.tar.Iterator = .init(&tar_reader, .{ .file_name_buffer = &names[0], .link_name_buffer = &names[1] });
        const entry = (try it.next()).?;
        try testing.expectEqualStrings("a.txt", entry.name);
        try testing.expectEqual(@as(u64, 3), entry.size);
    }
}

test "a copy's progress wakes the window at each 250 kB, and at each fiftieth of what is sent once that is more" {
    const Wakes = struct {
        n: usize = 0,

        fn wake(ctx: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.n += 1;
        }
    };
    var wakes: Wakes = .{};
    var batch: Batch = .{ .files = &.{}, .kind = .tar, .id = newRef(""), .worker = .{ .alloc = testing.allocator, .dial = .{ .unix = "" }, .wake = .{ .func = Wakes.wake, .ctx = &wakes }, .thread = try .init() } };
    defer batch.worker.thread.close();
    for (0..100) |_| batch.count(100_000);
    try testing.expectEqual(@as(usize, 33), wakes.n);
    wakes.n = 0;
    batch.told_bytes = 1_000_000_000;
    batch.worker.shared.value.progress.sent = 1_000_000_000;
    for (0..200) |_| batch.count(100_000);
    try testing.expectEqual(@as(usize, 0), wakes.n);
    for (0..10) |_| batch.count(100_000);
    try testing.expectEqual(@as(usize, 1), wakes.n);
}
