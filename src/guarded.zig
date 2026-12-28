//! A value guarded by a mutex, for state shared between threads.
//! Building block: Guarded.
const std = @import("std");
const os = @import("os.zig");

pub fn Guarded(comptime T: type) type {
    return struct {
        mutex: std.Io.Mutex = .init,
        value: T,

        const Self = @This();

        pub fn lock(self: *Self) *T {
            self.mutex.lockUncancelable(os.io());
            return &self.value;
        }

        pub fn unlock(self: *Self) void {
            self.mutex.unlock(os.io());
        }
    };
}

test "two threads adding under the lock lose no update" {
    const Count = Guarded(u64);
    const adds = 10_000;
    const Adder = struct {
        fn run(count: *Count) void {
            for (0..adds) |_| {
                const n = count.lock();
                n.* += 1;
                count.unlock();
            }
        }
    };
    var count: Count = .{ .value = 0 };
    const other = try std.Thread.spawn(.{}, Adder.run, .{&count});
    Adder.run(&count);
    other.join();
    try std.testing.expectEqual(@as(u64, 2 * adds), count.lock().*);
    count.unlock();
}
