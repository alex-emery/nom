//! Test support for nom's tests: a fake clock, an output that keeps what it is handed, the test's log files, a watch word, and a wait for a descriptor to be readable.
const std = @import("std");
const os = @import("os.zig");
const log_mod = @import("log.zig");
const watch = @import("watch.zig");

const testing = std.testing;

pub const FakeClock = struct {
    now: log_mod.Now,

    fn read(ctx: ?*anyopaque) log_mod.Now {
        const self: *FakeClock = @ptrCast(@alignCast(ctx.?));
        return self.now;
    }

    pub fn log(self: *FakeClock) log_mod.Log {
        return .{ .clock = .{ .ctx = self, .func = read } };
    }
};

pub fn tmpPath(tmp: *std.testing.TmpDir) ![:0]u8 {
    return tmp.dir.realPathFileAlloc(os.io(), ".", testing.allocator);
}

pub fn readLog(tmp: *std.testing.TmpDir, name: []const u8) ![]u8 {
    return tmp.dir.readFileAlloc(os.io(), name, testing.allocator, .limited(1 << 20));
}

pub fn logged(tmp: *std.testing.TmpDir, needle: []const u8) !void {
    const deadline = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (true) {
        if (readLog(tmp, "nom.log")) |text| {
            defer testing.allocator.free(text);
            if (std.mem.indexOf(u8, text, needle) != null) return;
        } else |err| if (err != error.FileNotFound) return err;
        if (os.monotonicNs() > deadline) return error.TestHung;
    }
}

pub fn readyWithin(fd: c_int, ms: i32) bool {
    var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
    return (os.wait(&fds, ms) catch .timed_out) == .ready;
}

/// A test's output, which keeps what it is handed. A held one's first call
/// says so on `entered` and waits for a byte on `gate`, or 5 s: then it
/// marks itself timed out and lets every call through, so a caller held
/// with the writer fails its test instead of hanging it.
pub const Collect = struct {
    got: std.ArrayList(u8) = .empty,
    gate: ?[2]c_int = null,
    entered: ?[2]c_int = null,
    passed: bool = false,
    timed_out: std.atomic.Value(bool) = .init(false),

    pub fn held() !Collect {
        const gate = try os.pipe2(.{ .CLOEXEC = true });
        errdefer os.closePipe(gate);
        return .{ .gate = gate, .entered = try os.pipe2(.{ .CLOEXEC = true }) };
    }

    pub fn deinit(self: *Collect) void {
        if (self.gate) |pipe| os.closePipe(pipe);
        if (self.entered) |pipe| os.closePipe(pipe);
        self.got.deinit(testing.allocator);
    }

    pub fn output(self: *Collect) log_mod.Output {
        return .{ .ctx = self, .func = take };
    }

    fn take(ctx: ?*anyopaque, bytes: []const u8) void {
        const self: *Collect = @ptrCast(@alignCast(ctx.?));
        if (self.gate) |gate| if (!self.passed) {
            self.passed = true;
            os.poke(self.entered.?);
            if (!readyWithin(gate[0], 5000)) self.timed_out.store(true, .release);
        };
        self.got.appendSlice(testing.allocator, bytes) catch {};
    }
};

pub fn wordOf(outer: watch.Phase, label: watch.Phase, since_ms: u32) u64 {
    return @bitCast(watch.Word{ .outer = outer, .label = label, .since_ms = since_ms });
}
