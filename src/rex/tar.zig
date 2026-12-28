//! One dropped item as an uncompressed tar with one top-level entry, written out as a data stream's binary messages.
const std = @import("std");

pub const chunk_bytes = 64 * 1024;

pub fn Out(comptime Conn: type) type {
    return struct {
        conn: *Conn,
        writer: std.Io.Writer,

        const Self = @This();

        pub fn init(conn: *Conn, buffer: *[chunk_bytes]u8) Self {
            return .{ .conn = conn, .writer = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
        }

        fn drain(w: *std.Io.Writer, parts: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
            const self: *Self = @alignCast(@fieldParentPtr("writer", w));
            try self.send(w.buffered());
            w.end = 0;
            var n: usize = 0;
            for (parts[0 .. parts.len - 1]) |part| {
                try self.send(part);
                n += part.len;
            }
            const last = parts[parts.len - 1];
            for (0..splat) |_| try self.send(last);
            return n + splat * last.len;
        }

        fn send(self: *Self, bytes: []const u8) std.Io.Writer.Error!void {
            var rest = bytes;
            while (rest.len > 0) {
                const n = @min(chunk_bytes, rest.len);
                self.conn.sendBinary(rest[0..n]) catch return error.WriteFailed;
                rest = rest[n..];
            }
        }
    };
}

pub const Source = union(enum) { path: []const u8, bytes: []const u8 };

pub const Error = error{ Unreadable, OutOfMemory } || std.Io.Writer.Error || std.Io.Reader.StreamError || std.tar.Writer.WriteFileStreamError;

const Header = std.tar.Writer.Header;
const largest_octal_size = std.math.maxInt(u33);
const base_256: u96 = 0x80 << 88;

pub fn write(a: std.mem.Allocator, io: std.Io, out: *std.Io.Writer, name: []const u8, source: Source) Error!void {
    var tar: std.tar.Writer = .{ .underlying_writer = out };
    switch (source) {
        .bytes => |bytes| try tar.writeFileBytes(name, bytes, .{ .mode = 0o644 }),
        .path => |path| {
            const cwd = std.Io.Dir.cwd();
            const st = cwd.statFile(io, path, .{}) catch return error.Unreadable;
            switch (st.kind) {
                .directory => try writeDir(a, io, &tar, path, name, st),
                .file => try writeFile(a, io, &tar, cwd, path, name, .{}),
                else => return error.Unreadable,
            }
        },
    }
    try tar.finishPedantically();
    try out.flush();
}

fn writeDir(a: std.mem.Allocator, io: std.Io, tar: *std.tar.Writer, path: []const u8, name: []const u8, root: std.Io.File.Stat) Error!void {
    try tar.writeDir(name, meta(root));
    tar.prefix = name;
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return error.Unreadable;
    defer dir.close(io);
    var walker = try dir.walkSelectively(a);
    defer {
        while (walker.stack.items.len > 1) walker.leave(io);
        walker.deinit();
    }
    while (walker.next(io) catch return error.Unreadable) |e| {
        const st = e.dir.statFile(io, e.basename, .{ .follow_symlinks = false }) catch return error.Unreadable;
        switch (st.kind) {
            .directory => {
                var inner = e.dir.openDir(io, e.basename, .{ .follow_symlinks = false }) catch return error.Unreadable;
                defer inner.close(io);
                try tar.writeDir(e.path, meta(st));
                walker.enter(io, .{ .dir = inner, .basename = ".", .path = e.path, .kind = .directory }) catch return error.Unreadable;
            },
            .file => try writeFile(a, io, tar, e.dir, e.basename, e.path, .{ .follow_symlinks = false }),
            .sym_link => {
                var target: [std.fs.max_path_bytes]u8 = undefined;
                const len = e.dir.readLink(io, e.basename, &target) catch return error.Unreadable;
                try tar.writeLink(e.path, target[0..len], .{});
            },
            else => {},
        }
    }
}

fn writeFile(a: std.mem.Allocator, io: std.Io, tar: *std.tar.Writer, dir: std.Io.Dir, path: []const u8, name: []const u8, options: std.Io.Dir.OpenFileOptions) Error!void {
    const file = dir.openFile(io, path, options) catch return error.Unreadable;
    defer file.close(io);
    const st = file.stat(io) catch return error.Unreadable;
    var buf: [chunk_bytes]u8 = undefined;
    var in = file.reader(io, &buf);
    const written = if (st.size > largest_octal_size) writeLargeFile(a, tar, name, st.size, &in.interface, meta(st)) else tar.writeFileStream(name, st.size, &in.interface, meta(st));
    written catch |err| return if (err == error.ReadFailed) error.Unreadable else err;
}

fn writeLargeFile(a: std.mem.Allocator, tar: *std.tar.Writer, name: []const u8, size: u64, in: *std.Io.Reader, options: std.tar.Writer.Options) Error!void {
    var head: std.Io.Writer.Allocating = .init(a);
    defer head.deinit();
    var empty: std.tar.Writer = .{ .underlying_writer = &head.writer, .prefix = tar.prefix };
    empty.writeFileBytes(name, "", options) catch |err| return if (err == error.WriteFailed) error.OutOfMemory else err;
    const written = head.written();
    const header: *Header = @ptrCast(written[written.len - @sizeOf(Header) ..][0..@sizeOf(Header)]);
    std.mem.writeInt(u96, std.mem.asBytes(header)[@offsetOf(Header, "size")..][0..12], base_256 | size, .big);
    @memset(&header.checksum, ' ');
    try header.updateChecksum();
    try tar.underlying_writer.writeAll(written);
    try in.streamExact64(tar.underlying_writer, size);
    try tar.underlying_writer.splatByteAll(0, @intCast(std.mem.alignForward(u64, size, @sizeOf(Header)) - size));
}

fn meta(st: std.Io.File.Stat) std.tar.Writer.Options {
    return .{ .mode = st.permissions.toMode() & 0o777, .mtime = @intCast(@max(0, st.mtime.toSeconds())) };
}

const testing = std.testing;

test "a folder whose copy ends early, nested folders deep, leaves none of them open: a file in it can't be read, or the stream takes no more" {
    const Full = struct {
        fn sendBinary(_: *@This(), _: []const u8) !void {
            return error.Closed;
        }

        fn openFiles() !usize {
            var dir = try std.Io.Dir.cwd().openDir(testing.io, "/proc/self/fd", .{ .iterate = true });
            defer dir.close(testing.io);
            var it = dir.iterate();
            var n: usize = 0;
            while (try it.next(testing.io)) |_| n += 1;
            return n;
        }
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "locked/one/two");
    try tmp.dir.writeFile(io, .{ .sub_path = "locked/one/two/secret", .data = "no" });
    try tmp.dir.setFilePermissions(io, "locked/one/two/secret", .fromMode(0), .{});
    try tmp.dir.createDirPath(io, "large/one/two");
    try tmp.dir.writeFile(io, .{ .sub_path = "large/one/two/big.bin", .data = &@as([200_000]u8, @splat('b')) });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    for ([_]struct { name: []const u8, want: Error }{
        .{ .name = "locked", .want = error.Unreadable },
        .{ .name = "large", .want = error.WriteFailed },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        const path = try std.fs.path.join(testing.allocator, &.{ root, case.name });
        defer testing.allocator.free(path);
        var full: Full = .{};
        var buffer: [chunk_bytes]u8 = undefined;
        var out: Out(Full) = .init(&full, &buffer);
        const open = try Full.openFiles();
        try testing.expectError(case.want, write(testing.allocator, io, &out.writer, case.name, .{ .path = path }));
        try testing.expectEqual(open, try Full.openFiles());
    }
}

test "a folder or a file in a dropped folder that is swapped for a link once nom has looked at it is refused, and the link isn't followed" {
    const Swapping = struct {
        fn statFile(userdata: ?*anyopaque, dir: std.Io.Dir, path: []const u8, options: std.Io.Dir.StatFileOptions) std.Io.Dir.StatFileError!std.Io.File.Stat {
            const st = try testing.io.vtable.dirStatFile(userdata, dir, path, options);
            if (std.mem.eql(u8, path, "inner")) {
                dir.rename(path, dir, "looked-at", testing.io) catch {};
                dir.symLink(testing.io, if (st.kind == .directory) "../outside" else "../outside/kept-out.txt", path, .{}) catch {};
            }
            return st;
        }
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/kept-out.txt", .data = "no" });
    try tmp.dir.createDirPath(io, "holds-folder/inner");
    try tmp.dir.createDirPath(io, "holds-file");
    try tmp.dir.writeFile(io, .{ .sub_path = "holds-file/inner", .data = "yes" });
    var vtable = io.vtable.*;
    vtable.dirStatFile = Swapping.statFile;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    for ([_][]const u8{ "holds-folder", "holds-file" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const path = try std.fs.path.join(testing.allocator, &.{ root, name });
        defer testing.allocator.free(path);
        var out: std.Io.Writer.Discarding = .init(&.{});
        try testing.expectError(error.Unreadable, write(testing.allocator, .{ .userdata = io.userdata, .vtable = &vtable }, &out.writer, name, .{ .path = path }));
        const inner = try std.fs.path.join(testing.allocator, &.{ name, "inner" });
        defer testing.allocator.free(inner);
        var target: [64]u8 = undefined;
        try testing.expect(std.mem.startsWith(u8, target[0..try tmp.dir.readLink(io, inner, &target)], "../outside"));
    }
}

test "a file's header gives its whole size, from 8 GiB too, where tar's octal runs out, and beside a name too long for the header" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    for ([_]struct { name: []const u8, size: u64 }{
        .{ .name = "under.mkv", .size = (8 << 30) - 1 },
        .{ .name = "movie.mkv", .size = 8 << 30 },
        .{ .name = &@as([150]u8, @splat('m')), .size = 9 << 30 },
    }) |case| {
        errdefer std.debug.print("{s} {d}\n", .{ case.name, case.size });
        const file = try tmp.dir.createFile(io, case.name, .{});
        defer file.close(io);
        try file.setLength(io, case.size);
        const path = try std.fs.path.join(testing.allocator, &.{ root, case.name });
        defer testing.allocator.free(path);
        var start: [4096]u8 = undefined;
        var out: std.Io.Writer = .fixed(&start);
        try testing.expectError(error.WriteFailed, write(testing.allocator, io, &out, case.name, .{ .path = path }));
        var reader: std.Io.Reader = .fixed(&start);
        var names: [2][std.fs.max_path_bytes]u8 = undefined;
        var it: std.tar.Iterator = .init(&reader, .{ .file_name_buffer = &names[0], .link_name_buffer = &names[1] });
        const entry = (try it.next()).?;
        try testing.expectEqualStrings(case.name, entry.name);
        try testing.expectEqual(case.size, entry.size);
    }
}

test "an item is one tar entry named for it: a file's bytes, bytes with no file, and a folder with its files, links and modes, through a dropped link as rex copies it; two zero blocks end it and no message is over 64 KiB" {
    const long: []const u8 = &@as([150]u8, @splat('d'));
    const Kept = struct {
        bytes: std.ArrayList(u8) = .empty,
        largest: usize = 0,

        fn sendBinary(self: *@This(), message: []const u8) !void {
            self.largest = @max(self.largest, message.len);
            try self.bytes.appendSlice(testing.allocator, message);
        }
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "photos/" ++ long);
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/kept-out.txt", .data = "no" });
    try tmp.dir.writeFile(io, .{ .sub_path = "photos/" ++ long ++ "/two.png", .data = "2" });
    try tmp.dir.symLink(io, "../outside", "photos/link", .{ .is_directory = true });
    try tmp.dir.symLink(io, "photos", "dropped-link", .{ .is_directory = true });
    try tmp.dir.setFilePermissions(io, "photos", .fromMode(0o700), .{});
    try tmp.dir.writeFile(io, .{ .sub_path = "big.bin", .data = &@as([200_000]u8, @splat('b')) });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    for ([_]struct { name: []const u8, entries: []const []const u8 }{
        .{ .name = "photos", .entries = &.{ "photos", "photos/" ++ long, "photos/" ++ long ++ "/two.png", "photos/link" } },
        .{ .name = "dropped-link", .entries = &.{ "dropped-link", "dropped-link/" ++ long, "dropped-link/" ++ long ++ "/two.png", "dropped-link/link" } },
        .{ .name = "big.bin", .entries = &.{"big.bin"} },
        .{ .name = "pasted-image.png", .entries = &.{"pasted-image.png"} },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        var kept: Kept = .{};
        defer kept.bytes.deinit(testing.allocator);
        var buffer: [chunk_bytes]u8 = undefined;
        var out: Out(Kept) = .init(&kept, &buffer);
        const path = try std.fs.path.join(testing.allocator, &.{ root, case.name });
        defer testing.allocator.free(path);
        try write(testing.allocator, io, &out.writer, case.name, if (std.mem.startsWith(u8, case.name, "pasted")) .{ .bytes = "png" } else .{ .path = path });
        try testing.expect(kept.largest <= chunk_bytes);
        try testing.expect(std.mem.allEqual(u8, kept.bytes.items[kept.bytes.items.len - 1024 ..], 0));
        var reader: std.Io.Reader = .fixed(kept.bytes.items);
        var names: [2][std.fs.max_path_bytes]u8 = undefined;
        var it: std.tar.Iterator = .init(&reader, .{ .file_name_buffer = &names[0], .link_name_buffer = &names[1] });
        var seen: usize = 0;
        while (try it.next()) |entry| : (seen += 1) {
            try testing.expect(for (case.entries) |want| {
                if (std.mem.eql(u8, want, entry.name)) break true;
            } else false);
            if (entry.kind == .sym_link) try testing.expectEqualStrings("../outside", entry.link_name);
            if (entry.kind == .directory and std.mem.eql(u8, entry.name, case.name)) try testing.expectEqual(@as(u32, 0o700), entry.mode & 0o777);
        }
        try testing.expectEqual(case.entries.len, seen);
    }
}
