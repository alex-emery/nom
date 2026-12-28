//! The user cache directory where nom keeps the files it hands to the display.
//! They are its icons (nom_icons.zig).
const std = @import("std");
const os = @import("../os.zig");

const alloc = std.heap.c_allocator;

/// The user cache directory nom's files live under: XDG_CACHE_HOME when it is
/// absolute, else HOME/.cache. The caller frees it.
pub fn root() ![]u8 {
    if (os.getenv("XDG_CACHE_HOME")) |path| {
        if (std.fs.path.isAbsolute(std.mem.span(path))) return alloc.dupe(u8, std.mem.span(path));
    }
    const home = os.getenv("HOME") orelse return error.HomeNotSet;
    return std.fs.path.join(alloc, &.{ std.mem.span(home), ".cache" });
}

/// Writes `bytes` as `name` in `dir` unless `name` is already there. A
/// temporary file and an atomic rename keep another client from opening an
/// incomplete file.
pub fn storeOnce(dir: std.Io.Dir, name: []const u8, bytes: []const u8) !void {
    const io = os.io();
    dir.access(io, name, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            var random_bytes: [8]u8 = undefined;
            io.random(&random_bytes);
            const temporary = try std.fmt.allocPrint(alloc, ".{s}-{x}.tmp", .{ name, std.mem.readInt(u64, &random_bytes, .little) });
            defer alloc.free(temporary);
            errdefer dir.deleteFile(io, temporary) catch {};
            const file = try dir.createFile(io, temporary, .{ .exclusive = true });
            defer file.close(io);
            try file.writeStreamingAll(io, bytes);
            try dir.rename(temporary, dir, name, io);
        },
        else => return err,
    };
}
