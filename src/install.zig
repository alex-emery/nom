//! One update on its own thread: the found release's nom-gui and its signature, fetched into an unnamed file in the running nom-gui's folder, verified, started once with --version, and put in that nom-gui's place; and whether nom can replace its own file at all.
const std = @import("std");
const os = @import("os.zig");
const release = @import("release.zig");
const rex = @import("rex/host.zig");
const signature = @import("desk/signature.zig");
const update = @import("desk/update.zig");
const Guarded = @import("guarded.zig").Guarded;
const Thread = @import("rex/thread.zig").Thread;
const linux = std.os.linux;
const Dir = std.Io.Dir;
const File = std.Io.File;

pub const From = struct {
    key: ?signature.Key = update.release_key,
    exe: []const u8 = "/proc/self/exe",
    start_ms: i64 = 10_000,
    file_ms: i64 = release.file_ms,
};

pub fn replaceable(from: From) bool {
    if (from.key == null) return false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var made = unnamed(ownFile(from.exe, &buf) catch return false) catch return false;
    made.deinit(os.io());
    return true;
}

fn ownFile(exe: []const u8, buf: []u8) ![]const u8 {
    const path = buf[0..try Dir.cwd().readLink(os.io(), exe, buf)];
    Dir.cwd().access(os.io(), path, .{}) catch return error.Replaced;
    return path;
}

fn unnamed(path: []const u8) !File.Atomic {
    var made = try Dir.cwd().createFileAtomic(os.io(), path, .{ .permissions = .fromMode(0o600) });
    if (!made.file_exists) return made;
    made.deinit(os.io());
    return error.NoUnnamedFiles;
}

pub const Install = struct {
    alloc: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    from: From,
    wake: rex.Wake,
    thread: Thread,
    download: update.Download = undefined,
    file: ?[:0]const u8 = null,
    shared: Guarded(?update.Outcome) = .{ .value = null },

    pub fn create(alloc: std.mem.Allocator, from: From, check: *const update.Check, wake: rex.Wake) !*Install {
        const self = try alloc.create(Install);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .arena = .init(alloc), .from = from, .wake = wake, .thread = try .init() };
        errdefer self.thread.close();
        errdefer self.arena.deinit();
        self.download = try check.download(self.arena.allocator());
        try self.thread.start(run, .{self});
        return self;
    }

    pub fn destroy(self: *Install) void {
        self.thread.stop();
        self.thread.close();
        self.arena.deinit();
        self.alloc.destroy(self);
    }

    pub fn cancel(self: *Install) void {
        self.thread.stopping.store(true, .release);
        self.thread.cut();
    }

    pub fn outcome(self: *Install) ?update.Outcome {
        defer self.shared.unlock();
        return self.shared.lock().*;
    }

    fn run(self: *Install) void {
        const got: update.Outcome = if (self.install()) .installed else |err| if (self.thread.stopped()) .stopped else .{ .failed = err };
        self.shared.lock().* = got;
        self.shared.unlock();
        self.wake.func(self.wake.ctx);
    }

    fn install(self: *Install) !void {
        const a = self.arena.allocator();
        const path = try ownFile(self.from.exe, try a.alloc(u8, std.fs.max_path_bytes));
        var signed_buf: [@sizeOf(signature.Signature) + 1]u8 = undefined;
        var signed: std.Io.Writer = .fixed(&signed_buf);
        try release.fetch(a, try std.mem.concat(a, u8, &.{ self.download.url, ".sig" }), &signed, @sizeOf(signature.Signature), release.page_ms, &self.thread);
        const file = try self.fetched(path);
        defer file.close(os.io());
        try self.place(file, signed.buffered(), path);
    }

    fn fetched(self: *Install, path: []const u8) !File {
        const a = self.arena.allocator();
        var made = try unnamed(path);
        defer made.deinit(os.io());
        var out = made.file.writerStreaming(os.io(), try a.alloc(u8, 1 << 16));
        release.fetch(a, self.download.url, &out.interface, signature.most_bytes, self.from.file_ms, &self.thread) catch |err| return if (err == error.WriteFailed) out.err orelse err else err;
        out.interface.flush() catch |err| return out.err orelse err;
        return readOnly(made.file);
    }

    fn place(self: *Install, file: File, signed: []const u8, path: []const u8) !void {
        const io = os.io();
        const a = self.arena.allocator();
        try signature.check(self.from.key orelse return error.NoKey, signed, self.download.version, try digestOf(file));
        const mode = (try Dir.cwd().statFile(io, self.from.exe, .{})).permissions.toMode();
        try file.setPermissions(io, .fromMode(mode & 0o755));
        try file.sync(io);
        try self.starts(file);
        if (self.thread.stopped()) return error.Stopping;
        var name: [8]u8 = undefined;
        io.random(&name);
        const linked = try std.fmt.allocPrint(a, "{s}.{x}", .{ path, &name });
        const placed = try a.dupeSentinel(u8, path, 0);
        try file.hardLink(io, .cwd(), linked, .{});
        errdefer Dir.cwd().deleteFile(io, linked) catch {};
        if (!std.mem.eql(u8, path, try ownFile(self.from.exe, try a.alloc(u8, std.fs.max_path_bytes)))) return error.Replaced;
        try Dir.cwd().rename(linked, .cwd(), placed, io);
        self.file = placed;
    }

    fn starts(self: *Install, file: File) !void {
        var path_buf: [48]u8 = undefined;
        const path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/fd/{d}", .{ linux.getpid(), file.handle }, 0);
        const child = try os.spawn(path, &[_:null]?[*:0]const u8{ "nom-gui", "--version" }, .{ .nowhere, .pipe, .nowhere }, std.c.environ);
        defer os.close(child.ends[1].?);
        const ended = self.awaited(child.pid);
        if (ended) |_| {} else |_| _ = linux.kill(child.pid, .KILL);
        var status: i32 = undefined;
        _ = linux.waitpid(child.pid, &status, 0);
        try ended;
        if (status != 0) return error.WouldNotStart;
        var said: [64]u8 = undefined;
        const n = try os.read(child.ends[1].?, &said);
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, said[0..n], "\n"), self.download.version)) return error.OtherVersion;
    }

    fn awaited(self: *Install, pid: linux.pid_t) !void {
        const rc = linux.pidfd_open(pid, 0);
        if (linux.errno(rc) != .SUCCESS) return error.NoPidfd;
        defer os.close(@intCast(rc));
        const deadline = os.now() + self.from.start_ms;
        while (true) {
            const left = deadline - os.now();
            if (left <= 0) return error.StartTimedOut;
            var fds = [_]std.posix.pollfd{
                .{ .fd = @intCast(rc), .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = self.thread.halt[0], .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = try os.wait(&fds, @intCast(left));
            if (fds[1].revents != 0) return error.Stopping;
            if (fds[0].revents != 0) return;
        }
    }
};

fn readOnly(file: File) !File {
    var buf: [48]u8 = undefined;
    return Dir.cwd().openFile(os.io(), try std.fmt.bufPrint(&buf, "/proc/self/fd/{d}", .{file.handle}), .{});
}

fn digestOf(file: File) !signature.Digest {
    var in_buf: [1 << 16]u8 = undefined;
    var in = file.reader(os.io(), &in_buf);
    var out_buf: [1 << 12]u8 = undefined;
    var hashed: std.Io.Writer.Hashing(signature.Sha256) = .init(&out_buf);
    _ = in.interface.streamRemaining(&hashed.writer) catch |err| return in.err orelse err;
    try hashed.writer.flush();
    return hashed.hasher.finalResult();
}

const testing = std.testing;
const test_install = @import("test_install.zig");

test "a download is put in the running nom-gui's place, with its mode less group and other write, only when it is signed for its version, starts as that version and that place still holds the running file; else what is there is untouched, nothing is left beside it, and an unverified one never runs" {
    const Case = struct {
        does: []const u8 = "echo 0.0.10",
        changed: bool = false,
        signed_for: []const u8 = "0.0.10",
        others_key: bool = false,
        start_ms: i64 = 10_000,
        replaced: bool = false,
        want: ?anyerror,
        ran: bool = false,
    };
    for ([_]Case{
        .{ .others_key = true, .want = error.WrongSignature },
        .{ .changed = true, .want = error.WrongSignature },
        .{ .signed_for = "0.0.11", .want = error.WrongSignature },
        .{ .signed_for = "0.0.8", .want = error.WrongSignature },
        .{ .does = "echo 0.0.10; exit 1", .want = error.WouldNotStart, .ran = true },
        .{ .does = "echo 0.0.9", .want = error.OtherVersion, .ran = true },
        .{ .does = "exec sleep 60", .start_ms = 1000, .want = error.StartTimedOut, .ran = true },
        .{ .does = "mv other nom-gui; echo 0.0.10", .replaced = true, .want = error.Replaced, .ran = true },
        .{ .want = null, .ran = true },
    }, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var running: test_install.Running = undefined;
        try running.init();
        defer running.deinit();
        var job: Install = .{ .alloc = testing.allocator, .arena = .init(testing.allocator), .from = running.from(), .wake = undefined, .thread = try .init(), .download = .{ .version = "0.0.10", .url = "" } };
        defer job.arena.deinit();
        defer job.thread.close();
        job.from.start_ms = case.start_ms;
        const script = try std.fmt.allocPrint(job.arena.allocator(), "#!/bin/sh\n[ \"$*\" = --version ] || exit 2\ncd '{s}'\n: > ran\n{s}\n", .{ running.folder, case.does });
        var digest: signature.Digest = undefined;
        signature.Sha256.hash(script, &digest, .{});
        const signed = try signature.sign(if (case.others_key) .generate(testing.io) else running.pair, case.signed_for, digest);
        if (case.changed) script[script.len - 1] = ' ';
        const file = opened: {
            var made = try unnamed(running.path);
            defer made.deinit(os.io());
            try made.file.writeStreamingAll(os.io(), script);
            break :opened try readOnly(made.file);
        };
        defer file.close(os.io());
        try testing.expectEqual(@as(std.posix.mode_t, 0o600), (try file.stat(os.io())).permissions.toMode() & 0o7777);
        if (case.replaced) try running.other();
        const placed = job.place(file, &signed, running.path);
        if (case.want) |want| try testing.expectError(want, placed) else try placed;
        try running.holds(if (case.want == null) script else running.was, if (case.ran) &.{"ran"} else &.{});
        try testing.expectEqual(case.want != null and !case.replaced, replaceable(running.from()));
        if (case.want == null) try testing.expectEqualStrings(running.path, job.file.?);
    }
}

test "nom can replace its own file with a public key built in, a folder it can write to and the file still there" {
    var running: test_install.Running = undefined;
    try running.init();
    defer running.deinit();
    var keyless = running.from();
    keyless.key = null;
    try testing.expect(!replaceable(keyless));
    try testing.expect(replaceable(running.from()));
    try running.tmp.dir.setPermissions(os.io(), .fromMode(0o500));
    const shut = replaceable(running.from());
    try running.tmp.dir.setPermissions(os.io(), .fromMode(0o700));
    try testing.expect(!shut);
    try running.holds(running.was, &.{});
    try running.replace();
    try testing.expect(!replaceable(running.from()));
    try running.tmp.dir.deleteFile(os.io(), "nom-gui");
    try testing.expect(!replaceable(running.from()));
    try testing.expect(!replaceable(.{ .key = running.from().key, .exe = "/proc/self/none" }));
}
