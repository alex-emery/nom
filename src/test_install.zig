//! Test support for nom's update: a copy of cat that runs as a nom-gui in its own folder, the key pair its releases are signed with, and a check of what that folder holds.
const std = @import("std");
const os = @import("os.zig");
const install = @import("install.zig");
const signature = @import("desk/signature.zig");
const test_log = @import("test_log.zig");
const linux = std.os.linux;
const Dir = std.Io.Dir;

const testing = std.testing;

pub const Running = struct {
    tmp: std.testing.TmpDir,
    folder: [:0]u8,
    path: [:0]u8,
    exe: []u8,
    child: os.Child,
    pair: signature.KeyPair,
    was: []u8,

    pub fn init(self: *Running) !void {
        const a = testing.allocator;
        self.tmp = testing.tmpDir(.{ .iterate = true });
        try Dir.cwd().copyFile("/bin/cat", self.tmp.dir, "nom-gui", os.io(), .{});
        try self.tmp.dir.setFilePermissions(os.io(), "nom-gui", .fromMode(0o770), .{});
        self.was = try self.tmp.dir.readFileAlloc(os.io(), "nom-gui", a, .unlimited);
        self.folder = try test_log.tmpPath(&self.tmp);
        self.path = try std.fs.path.joinZ(a, &.{ self.folder, "nom-gui" });
        self.child = try os.spawn(self.path, &[_:null]?[*:0]const u8{"nom-gui"}, .{ .pipe, .pipe, .nowhere }, std.c.environ);
        try os.writeAll(self.child.ends[0].?, "up");
        try testing.expect(test_log.readyWithin(self.child.ends[1].?, 5000));
        self.exe = try std.fmt.allocPrint(a, "/proc/{d}/exe", .{self.child.pid});
        self.pair = .generate(testing.io);
    }

    pub fn deinit(self: *Running) void {
        for (self.child.ends[0..2]) |end| os.close(end.?);
        var status: i32 = undefined;
        _ = linux.waitpid(self.child.pid, &status, 0);
        for ([_][]u8{ self.was, self.exe }) |held| testing.allocator.free(held);
        for ([_][:0]u8{ self.folder, self.path }) |held| testing.allocator.free(held);
        self.tmp.cleanup();
    }

    pub fn from(self: *const Running) install.From {
        return .{ .key = self.pair.public_key.toBytes(), .exe = self.exe };
    }

    pub fn other(self: *Running) !void {
        testing.allocator.free(self.was);
        self.was = try testing.allocator.dupe(u8, "another nom-gui");
        try self.tmp.dir.writeFile(os.io(), .{ .sub_path = "other", .data = self.was });
        try self.tmp.dir.setFilePermissions(os.io(), "other", .fromMode(0o770), .{});
    }

    pub fn replace(self: *Running) !void {
        try self.other();
        try self.tmp.dir.rename("other", self.tmp.dir, "nom-gui", os.io());
    }

    pub fn ran(self: *Running) bool {
        self.tmp.dir.access(os.io(), "ran", .{}) catch return false;
        return true;
    }

    pub fn holds(self: *Running, want: []const u8, others: []const []const u8) !void {
        const held = try self.tmp.dir.readFileAlloc(os.io(), "nom-gui", testing.allocator, .unlimited);
        defer testing.allocator.free(held);
        try testing.expect(std.mem.eql(u8, want, held));
        const mode: std.posix.mode_t = if (std.mem.eql(u8, want, self.was)) 0o770 else 0o750;
        try testing.expectEqual(mode, (try self.tmp.dir.statFile(os.io(), "nom-gui", .{})).permissions.toMode() & 0o7777);
        var files = self.tmp.dir.iterate();
        var n: usize = 0;
        while (try files.next(os.io())) |entry| : (n += 1) {
            if (std.mem.eql(u8, entry.name, "nom-gui")) continue;
            for (others) |name| {
                if (std.mem.eql(u8, entry.name, name)) break;
            } else return error.TestLeftover;
        }
        try testing.expectEqual(1 + others.len, n);
    }
};
