//! The OS calls nom makes: io, clocks, file descriptors with a pipe's poke and drain, a child process that ends with the thread that spawned it, signals, directories, and a ~/ path made the home's.
//! Building block: The OS calls.
const std = @import("std");
const builtin = @import("builtin");
var startup_io: ?std.Io = null;

pub fn initIo(io_impl: std.Io) void {
    startup_io = io_impl;
}

pub fn io() std.Io {
    if (builtin.is_test) return std.testing.io;
    return startup_io orelse @panic("OS I/O used before startup initialization");
}
pub fn createTrustedDirPath(path: []const u8) !void {
    if (path.len == 0) return error.BadPathName;
    var current = try std.Io.Dir.cwd().openDir(io(), if (std.fs.path.isAbsolute(path)) "/" else ".", .{});
    defer current.close(io());
    var components = std.mem.tokenizeScalar(u8, path, '/');
    while (components.next()) |component| {
        const next = current.openDir(io(), component, .{}) catch |err| switch (err) {
            error.FileNotFound => blk: {
                current.createDir(io(), component, .default_dir) catch |create_err| switch (create_err) {
                    error.PathAlreadyExists => {},
                    else => return create_err,
                };
                break :blk try current.openDir(io(), component, .{});
            },
            else => return err,
        };
        current.close(io());
        current = next;
    }
}

test "trusted directory provisioning follows symlink ancestors for absolute and relative paths" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io(), "actual", .default_dir);
    try tmp.dir.symLink(io(), "actual", "link", .{ .is_directory = true });
    const root = try tmp.dir.realPathFileAlloc(io(), ".", a);
    defer a.free(root);
    const absolute = try std.fs.path.join(a, &.{ root, "link", "new", "nom" });
    defer a.free(absolute);
    try createTrustedDirPath(absolute);
    try createTrustedDirPath(absolute);
    const relative = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/link/../link/relative/nom", .{tmp.sub_path});
    defer a.free(relative);
    try createTrustedDirPath(relative);
    for ([_][]const u8{ "actual/new/nom", "actual/relative/nom" }) |path| {
        var dir = try tmp.dir.openDir(io(), path, .{});
        dir.close(io());
    }
}

pub const c = @import("os_c");
pub fn now() i64 {
    return @intCast(monotonicMs());
}

pub fn monotonicMs() u64 {
    return monotonicNs() / std.time.ns_per_ms;
}

pub fn monotonicNs() u64 {
    return clockNs(std.posix.CLOCK.MONOTONIC);
}

pub fn bootNs() u64 {
    return clockNs(std.posix.CLOCK.BOOTTIME);
}

pub fn cpuNs() u64 {
    return clockNs(std.posix.CLOCK.PROCESS_CPUTIME_ID);
}

fn clockNs(clock: std.posix.clockid_t) u64 {
    var ts: std.posix.timespec = undefined;
    const rc = std.posix.system.clock_gettime(clock, &ts);
    if (std.posix.errno(rc) != .SUCCESS) unreachable;
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

pub fn realNow() i64 {
    var ts: std.posix.timespec = undefined;
    const rc = std.posix.system.clock_gettime(std.posix.CLOCK.REALTIME, &ts);
    if (std.posix.errno(rc) != .SUCCESS) unreachable;
    return ts.sec * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

pub fn close(fd: c_int) void {
    _ = c.close(fd);
}

pub fn write(fd: c_int, bytes: []const u8) !usize {
    if (bytes.len == 0) return 0;
    while (true) {
        const written = c.write(fd, bytes.ptr, bytes.len);
        switch (std.posix.errno(written)) {
            .SUCCESS => return @intCast(written),
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .BADF => return error.NotOpenForWriting,
            .PIPE => return error.BrokenPipe,
            .IO => return error.InputOutput,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub fn writeAll(fd: c_int, bytes: []const u8) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        const n = try write(fd, bytes[written..]);
        if (n == 0) return error.WriteZero;
        written += n;
    }
}

pub fn sendNow(fd: std.posix.fd_t, bytes: []const u8) error{SendFailed}!usize {
    if (bytes.len == 0) return 0;
    const rc = std.c.send(fd, bytes.ptr, bytes.len, std.posix.MSG.DONTWAIT | std.posix.MSG.NOSIGNAL);
    if (rc >= 0) return @intCast(rc);
    return switch (std.posix.errno(rc)) {
        .AGAIN, .INTR => 0,
        else => error.SendFailed,
    };
}

pub fn read(fd: c_int, bytes: []u8) !usize {
    if (bytes.len == 0) return 0;
    while (true) {
        const count = c.read(fd, bytes.ptr, bytes.len);
        switch (std.posix.errno(count)) {
            .SUCCESS => return @intCast(count),
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            .BADF => return error.NotOpenForReading,
            .IO => return error.InputOutput,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub const Stdio = enum { nowhere, pipe };

pub const Child = struct { pid: std.os.linux.pid_t, ends: [3]?c_int };

pub fn spawn(path: [:0]const u8, argv: [*:null]const ?[*:0]const u8, stdio: [3]Stdio, env: [*:null]const ?[*:0]const u8) !Child {
    const linux = std.os.linux;
    var ours: [3]?c_int = @splat(null);
    errdefer for (ours) |end| if (end) |fd| close(fd);
    var theirs: [3]c_int = undefined;
    var opened: usize = 0;
    defer for (theirs[0..opened]) |fd| close(fd);
    for (stdio, 0..) |how, i| {
        switch (how) {
            .nowhere => theirs[i] = try open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0),
            .pipe => {
                const fds = try pipe2(.{ .CLOEXEC = true });
                const kept: usize = if (i == 0) 1 else 0;
                ours[i] = fds[kept];
                theirs[i] = fds[1 - kept];
            },
        }
        opened += 1;
    }
    const parent = linux.getpid();
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) return error.ForkFailed;
    if (rc == 0) {
        _ = linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), @backingInt(linux.SIG.TERM), 0, 0, 0);
        if (linux.getppid() != parent) linux.exit(1);
        for (theirs, 0..) |fd, at| _ = linux.dup2(fd, @intCast(at));
        _ = linux.execve(path, argv, env);
        linux.exit(127);
    }
    for (ours[1..]) |end| if (end) |fd| {
        _ = linux.fcntl(fd, linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
    };
    return .{ .pid = @intCast(rc), .ends = ours };
}

test "a spawned child reads and writes its pipes, has the environment it was given, and gets SIGTERM once the thread that spawned it ends, never while it lives" {
    const linux = std.os.linux;
    const test_log = @import("test_log.zig");
    const Cat = struct {
        child: Child = undefined,
        echoed: [8]u8 = undefined,
        len: usize = 0,

        fn start(self: *@This()) !void {
            self.child = try spawn("/bin/cat", &[_:null]?[*:0]const u8{"cat"}, .{ .pipe, .pipe, .nowhere }, std.c.environ);
            try self.echo();
        }

        fn echo(self: *@This()) !void {
            try writeAll(self.child.ends[0].?, "echo\n");
            self.len = if (test_log.readyWithin(self.child.ends[1].?, 5000)) try read(self.child.ends[1].?, &self.echoed) else 0;
        }

        fn end(self: *@This()) void {
            for (self.child.ends[0..2]) |fd| close(fd.?);
        }

        fn reap(self: *@This()) u32 {
            var status: i32 = undefined;
            _ = linux.waitpid(self.child.pid, &status, 0);
            return @bitCast(status);
        }
    };
    var kept: Cat = .{};
    try kept.start();
    defer {
        kept.end();
        _ = kept.reap();
    }
    var orphan: Cat = .{};
    const thread = try std.Thread.spawn(.{}, Cat.start, .{&orphan});
    thread.join();
    defer orphan.end();
    try std.testing.expectEqualStrings("echo\n", orphan.echoed[0..orphan.len]);
    try std.testing.expect(test_log.readyWithin(orphan.child.ends[1].?, 5000));
    const status = orphan.reap();
    try std.testing.expect(linux.W.IFSIGNALED(status));
    try std.testing.expectEqual(linux.SIG.TERM, linux.W.TERMSIG(status));
    try kept.echo();
    try std.testing.expectEqualStrings("echo\n", kept.echoed[0..kept.len]);
    try std.testing.expectEqual(@as(?c_int, null), kept.child.ends[2]);
    const given = try spawn("/bin/sh", &[_:null]?[*:0]const u8{ "sh", "-c", "printf %s \"$NOM_SPAWNED\"" }, .{ .nowhere, .pipe, .nowhere }, &[_:null]?[*:0]const u8{"NOM_SPAWNED=given"});
    defer {
        close(given.ends[1].?);
        var reaped: i32 = undefined;
        _ = linux.waitpid(given.pid, &reaped, 0);
    }
    try std.testing.expect(test_log.readyWithin(given.ends[1].?, 5000));
    var said: [8]u8 = undefined;
    try std.testing.expectEqualStrings("given", said[0..try read(given.ends[1].?, &said)]);
}

const OpenError = error{
    AccessDenied,
    PermissionDenied,
    SymLinkLoop,
    ProcessFdQuotaExceeded,
    SystemFdQuotaExceeded,
    NoDevice,
    FileNotFound,
    NameTooLong,
    SystemResources,
    FileTooBig,
    IsDir,
    NoSpaceLeft,
    NotDir,
    PathAlreadyExists,
    DeviceBusy,
    ProcessNotFound,
    BadPathName,
} || std.posix.UnexpectedError;

pub fn open(path: []const u8, flags: std.posix.O, mode: std.posix.mode_t) OpenError!c_int {
    const path_z = try std.posix.toPosixPath(path);
    while (true) {
        const fd = c.open(&path_z, @bitCast(flags), mode);
        switch (std.posix.errno(fd)) {
            .SUCCESS => return fd,
            .INTR => continue,
            .INVAL => return error.BadPathName,
            .ACCES => return error.AccessDenied,
            .PERM => return error.PermissionDenied,
            .FBIG, .OVERFLOW => return error.FileTooBig,
            .ISDIR => return error.IsDir,
            .LOOP => return error.SymLinkLoop,
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NAMETOOLONG => return error.NameTooLong,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NODEV => return error.NoDevice,
            .NOENT => return error.FileNotFound,
            .SRCH => return error.ProcessNotFound,
            .NOMEM => return error.SystemResources,
            .NOSPC => return error.NoSpaceLeft,
            .NOTDIR => return error.NotDir,
            .EXIST => return error.PathAlreadyExists,
            .BUSY => return error.DeviceBusy,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub fn readHead(path: []const u8, buf: []u8) ?[]const u8 {
    const fd = open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer close(fd);
    return buf[0 .. read(fd, buf) catch return null];
}

pub const FdStat = struct {
    mode: u16,
    size: u64,
};
const FstatError = error{ BadFileDescriptor, AccessDenied, OperationNotSupported } || std.posix.UnexpectedError;

pub fn fstat(fd: std.posix.fd_t) FstatError!FdStat {
    if (builtin.os.tag != .linux) @compileError("os.fstat currently requires Linux statx");
    const linux = std.os.linux;
    var stat: linux.Statx = std.mem.zeroes(linux.Statx);
    while (true) {
        const rc = linux.statx(fd, "", linux.AT.EMPTY_PATH, .BASIC_STATS, &stat);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (!stat.mask.TYPE or !stat.mask.MODE or !stat.mask.INO or !stat.mask.UID or !stat.mask.SIZE) return error.OperationNotSupported;
                return .{
                    .mode = stat.mode,
                    .size = stat.size,
                };
            },
            .INTR => continue,
            .BADF => return error.BadFileDescriptor,
            .ACCES => return error.AccessDenied,
            .NOSYS => return error.OperationNotSupported,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub const PipeError = error{ SystemFdQuotaExceeded, ProcessFdQuotaExceeded } || std.posix.UnexpectedError;

pub fn pipe2(flags: std.posix.O) PipeError![2]c_int {
    var fds: [2]c_int = undefined;
    while (true) {
        const rc = c.pipe2(&fds, @bitCast(flags));
        switch (std.posix.errno(rc)) {
            .SUCCESS => return fds,
            .INTR => continue,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub fn dup3(old: c_int, new: c_int, flags: std.posix.O) !void {
    while (true) {
        const rc = c.dup3(old, new, @bitCast(flags));
        switch (std.posix.errno(rc)) {
            .SUCCESS => return,
            .INTR => continue,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

pub fn closePipe(fds: [2]c_int) void {
    close(fds[0]);
    close(fds[1]);
}

pub fn poke(fds: [2]c_int) void {
    _ = write(fds[1], "x") catch {};
}

pub fn drain(fds: [2]c_int) void {
    var buf: [64]u8 = undefined;
    while ((read(fds[0], &buf) catch 0) > 0) {}
}

/// This computer's hostname, which rex's CLI gives its clients as their
/// label; "" when it can't be read.
pub fn hostname(buf: *[std.posix.HOST_NAME_MAX]u8) []const u8 {
    return std.posix.gethostname(buf) catch "";
}

pub fn getenv(name: [:0]const u8) ?[*:0]u8 {
    return c.getenv(name);
}

pub fn expandHome(a: std.mem.Allocator, path: []const u8) ![:0]u8 {
    if (std.mem.startsWith(u8, path, "~/")) if (getenv("HOME")) |home| return std.fs.path.joinZ(a, &.{ std.mem.span(home), path[2..] });
    return a.dupeSentinel(u8, path, 0);
}

pub const Waited = enum { ready, timed_out, interrupted };

pub fn wait(fds: []std.posix.pollfd, timeout_ms: i32) !Waited {
    const ns: i64 = @as(i64, timeout_ms) * std.time.ns_per_ms;
    const timeout = std.posix.timespec{ .sec = @divTrunc(ns, std.time.ns_per_s), .nsec = @rem(ns, std.time.ns_per_s) };
    const ready_count = std.posix.ppoll(fds, if (timeout_ms < 0) null else &timeout, null) catch |err| switch (err) {
        error.SignalInterrupt => return .interrupted,
        else => return err,
    };
    return if (ready_count > 0) .ready else .timed_out;
}

test "a negative timeout waits for a ready fd instead of failing" {
    const pipe = try pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer closePipe(pipe);
    _ = try write(pipe[1], "x");
    var fds = [_]std.posix.pollfd{.{ .fd = pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
    try std.testing.expectEqual(Waited.ready, try wait(&fds, -1));
    try std.testing.expect(fds[0].revents & std.posix.POLL.IN != 0);
}
