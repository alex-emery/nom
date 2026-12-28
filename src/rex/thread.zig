//! A worker thread and its stop: the pipe that wakes it, the pipe that ends its dials, the pipe only its stop or a host's pause pokes, the flag it stops at, and its join.
//! Building block: A worker thread: a poke wakes it, only its stop or its owner's end ends a dial, and only its stop or a host's pause ends a read or a write for good.
const std = @import("std");
const os = @import("../os.zig");

pub const Thread = struct {
    pipe: [2]std.posix.fd_t,
    ends: [2]std.posix.fd_t,
    halt: [2]std.posix.fd_t,
    stopping: std.atomic.Value(bool) = .init(false),
    handle: std.Thread = undefined,

    pub fn init() !Thread {
        const pipe = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer os.closePipe(pipe);
        const ends = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer os.closePipe(ends);
        return .{ .pipe = pipe, .ends = ends, .halt = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true }) };
    }

    pub fn close(self: *const Thread) void {
        os.closePipe(self.pipe);
        os.closePipe(self.ends);
        os.closePipe(self.halt);
    }

    pub fn start(self: *Thread, comptime func: anytype, args: anytype) !void {
        self.handle = try std.Thread.spawn(.{}, func, args);
    }

    pub fn stop(self: *Thread) void {
        self.stopping.store(true, .release);
        self.cut();
        self.handle.join();
    }

    pub fn cut(self: *Thread) void {
        self.end();
        os.poke(self.halt);
        self.poke();
    }

    pub fn poke(self: *Thread) void {
        os.poke(self.pipe);
    }

    pub fn end(self: *Thread) void {
        os.poke(self.ends);
    }

    pub fn stopped(self: *const Thread) bool {
        return self.stopping.load(.acquire);
    }

    /// Waits up to timeout_ms, or for good at -1, for a poke and reads the
    /// pipe empty; false once stopped. A stop already seen is never waited
    /// out: its poke may have been drained.
    pub fn sleep(self: *Thread, timeout_ms: i32) bool {
        if (self.stopped()) return false;
        var fds = [_]std.posix.pollfd{.{ .fd = self.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
        _ = os.wait(&fds, timeout_ms) catch {};
        os.drain(self.pipe);
        return !self.stopped();
    }
};

test "a stop whose poke was drained is not waited out" {
    var t: Thread = try .init();
    defer t.close();
    t.stopping.store(true, .release);
    t.poke();
    os.drain(t.pipe);
    const t0 = os.now();
    try std.testing.expect(!t.sleep(60_000));
    try std.testing.expect(os.now() - t0 < 1000);
}
