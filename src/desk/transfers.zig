//! Transfer text and names: a download's host path and local file name, and the download toasts' words.
const std = @import("std");
const toasts = @import("toasts.zig");
const Toast = toasts.Toast;
const upload = @import("../rex/upload.zig");
const Bytes = @import("diagnostics.zig").Bytes;

/// The host path download_begin asks for: a file link's path,
/// percent-decoded, or a plain path as printed (rex resolves ~ and a
/// relative path). Null for a link with no path or a bad escape.
pub fn downloadPath(buf: []u8, link: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(link, "file://")) return link;
    const rest = link["file://".len..];
    const path = rest[std.mem.indexOfScalar(u8, rest, '/') orelse return null ..];
    var n: usize = 0;
    var i: usize = 0;
    while (i < path.len) : (n += 1) {
        if (n == buf.len) return null;
        if (path[i] != '%') {
            buf[n] = path[i];
            i += 1;
            continue;
        }
        if (i + 3 > path.len) return null;
        buf[n] = std.fmt.parseInt(u8, path[i + 1 .. i + 3], 16) catch return null;
        if (buf[n] == 0) return null;
        i += 3;
    }
    return buf[0..n];
}

/// The local name for rex's name of the file: one that can't leave the
/// downloads directory.
pub fn fileName(name: []const u8) []const u8 {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or std.mem.indexOfAny(u8, name, "/\x00") != null) return "download";
    return name;
}

/// The nth name to try, so nothing is overwritten: "name", then
/// "name (1).ext", up to 99. The extension is after the last '.', unless
/// that '.' starts the name.
pub fn unique(buf: []u8, name: []const u8, n: usize) ?[]const u8 {
    if (n == 0) return name;
    if (n > max_unique) return null;
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse 0;
    const stem, const ext = if (dot == 0) .{ name, "" } else .{ name[0..dot], name[dot..] };
    return std.fmt.bufPrint(buf, "{s} ({d}){s}", .{ stem, n, ext }) catch null;
}

pub const max_unique = 99;

/// The download toasts' buttons.
pub const cancel: u32 = 1;
pub const show_in_folder: u32 = 2;

pub const incomplete = "The download stopped before the whole file arrived.";

/// "Downloading <name>" with Cancel, which stays while it runs.
pub fn downloading(serial: u64, name: []const u8, buf: []u8) Toast {
    const title = std.fmt.bufPrint(buf, "Downloading {s}", .{name}) catch "Downloading";
    return .{ .key = .{ .download = serial }, .icon = .info, .title = title, .buttons = .{ .{ .label = "Cancel", .id = cancel }, null }, .stays = true };
}

/// "Downloaded <name>" with Show in Folder, in its place.
pub fn downloaded(serial: u64, name: []const u8, buf: []u8) Toast {
    const title = std.fmt.bufPrint(buf, "Downloaded {s}", .{name}) catch "Downloaded";
    return .{ .key = .{ .download = serial }, .icon = .info, .title = title, .buttons = .{ .{ .label = "Show in Folder", .id = show_in_folder }, null } };
}

/// "Couldn't download" with rex's message or why the stream failed.
pub fn downloadFailed(serial: u64, body: []const u8) Toast {
    return .{ .key = .{ .download_failed = serial }, .kind = .@"error", .icon = .@"error", .title = "Couldn't download", .body = body };
}

/// "Uploading <name>" for one file, or "Uploading N files, K done", with Cancel; it stays while the batch runs.
pub fn uploading(serial: u64, name: []const u8, count: usize, landed: usize, buf: []u8) Toast {
    const title = (if (count == 1) std.fmt.bufPrint(buf, "Uploading {s}", .{name}) else std.fmt.bufPrint(buf, "Uploading {d} files, {d} done", .{ count, landed })) catch "Uploading";
    return .{ .key = .{ .upload = serial }, .icon = .info, .title = title, .buttons = .{ .{ .label = "Cancel", .id = cancel }, null }, .stays = true };
}

/// "Couldn't upload" with why, until closed.
pub fn uploadFailed(serial: u64, body: []const u8) Toast {
    return .{ .key = .{ .upload_failed = serial }, .kind = .@"error", .icon = .@"error", .title = "Couldn't upload", .body = body };
}

pub const host_dropped = "The connection to the host dropped.";
pub const pane_closed = "The pane closed before the files arrived.";
pub const too_many_items = "Too many items at once.";
const unreadable = "It can't be read.";

pub fn copying(serial: u64, name: []const u8, count: usize, sent: ?upload.Progress, buf: []u8) Toast {
    const head = buf[0..32];
    const rest = buf[head.len..];
    const title = (if (count == 1) std.fmt.bufPrint(rest, "Copying {s}", .{name}) else if (sent) |p| std.fmt.bufPrint(rest, "Copying {d} items, {d} done", .{ count, p.done }) else std.fmt.bufPrint(rest, "Copying {d} items", .{count})) catch "Copying";
    var toast: Toast = .{ .key = .{ .upload = serial }, .icon = .info, .title = title, .stays = true };
    if (sent) |p| {
        toast.body = std.fmt.bufPrint(head, "{f} copied", .{Bytes{ .n = p.sent }}) catch "";
        toast.buttons = .{ .{ .label = "Cancel", .id = cancel }, null };
    }
    return toast;
}

pub fn copyFailed(serial: u64, name: ?[]const u8, body: []const u8, buf: []u8) Toast {
    const title = if (name) |n| std.fmt.bufPrint(buf, "Couldn't copy {s}", .{n}) catch "Couldn't copy" else "Couldn't copy";
    return .{ .key = .{ .upload_failed = serial }, .kind = .@"error", .icon = .@"error", .title = title, .body = body };
}

pub fn copyFailure(f: upload.Failure) []const u8 {
    return switch (f) {
        .terminal_closed => pane_closed,
        .host_canceled => host_dropped,
        .unreadable => unreadable,
        .refused => |why| if (paneGone(why)) pane_closed else why,
        .changed, .other => "",
    };
}

pub fn paneGone(message: []const u8) bool {
    return std.mem.startsWith(u8, message, "block not found");
}

/// A batch's failure in words: Rex.app's for a file that changed and for the
/// rest, rex's own message when it refused the upload.
pub fn uploadFailure(f: upload.Failure) []const u8 {
    return switch (f) {
        .changed => "The terminal refused the file. It may have changed while it was uploading.",
        .refused => |why| if (why.len > 0) why else "Something went wrong",
        .terminal_closed => "The terminal closed before the files arrived.",
        .host_canceled => host_dropped,
        .unreadable, .other => "Something went wrong",
    };
}

/// Copy Block ID's confirmation.
pub const block_id_copied: Toast = .{ .key = .block_id_copied, .icon = .info, .title = "Copied block ID" };

pub const Refusal = enum { not_regular, too_large, too_many, unreadable };

/// Why a drop or paste sends nothing: Rex.app's sentence for a folder or
/// anything that isn't a regular file; nom's own limits in its own words.
pub fn uploadRefusal(buf: []u8, name: []const u8, why: Refusal) []const u8 {
    return (switch (why) {
        .not_regular => std.fmt.bufPrint(buf, "{s} can't be uploaded. Try a selection of regular files.", .{name}),
        .too_large => std.fmt.bufPrint(buf, "{s} is over the {d} MB upload limit.", .{ name, upload.max_file_bytes >> 20 }),
        .too_many => std.fmt.bufPrint(buf, "Up to {d} files upload at once.", .{upload.max_files}),
        .unreadable => return unreadable,
    }) catch "Some files can't be uploaded.";
}

const testing = std.testing;

test "a download's host path from a file link or a path, its local name, the next free name, and its toasts" {
    var buf: [64]u8 = undefined;
    const paths = [_]struct { link: []const u8, want: ?[]const u8 }{
        .{ .link = "file:///a%20b", .want = "/a b" },
        .{ .link = "file://host/x/y", .want = "/x/y" },
        .{ .link = "FILE:///etc/hosts", .want = "/etc/hosts" },
        .{ .link = "~/x", .want = "~/x" },
        .{ .link = "rel/x", .want = "rel/x" },
        .{ .link = "/abs/x", .want = "/abs/x" },
        .{ .link = "file://host", .want = null },
        .{ .link = "file:///a%2", .want = null },
        .{ .link = "file:///a%zz", .want = null },
        .{ .link = "file:///a%00", .want = null },
    };
    for (paths) |row| {
        errdefer std.debug.print("{s}\n", .{row.link});
        const got = downloadPath(&buf, row.link);
        if (row.want) |want| try testing.expectEqualStrings(want, got.?) else try testing.expect(got == null);
    }
    for ([_][]const u8{ "", ".", "..", "a/b", "a\x00b" }) |bad| try testing.expectEqualStrings("download", fileName(bad));
    try testing.expectEqualStrings("report.pdf", fileName("report.pdf"));

    const names = [_]struct { name: []const u8, n: usize, want: ?[]const u8 }{
        .{ .name = "report.pdf", .n = 0, .want = "report.pdf" },
        .{ .name = "report.pdf", .n = 1, .want = "report (1).pdf" },
        .{ .name = "report.pdf", .n = 2, .want = "report (2).pdf" },
        .{ .name = ".zshrc", .n = 1, .want = ".zshrc (1)" },
        .{ .name = "archive.tar.gz", .n = 1, .want = "archive.tar (1).gz" },
        .{ .name = "notes", .n = 99, .want = "notes (99)" },
        .{ .name = "notes", .n = 100, .want = null },
    };
    for (names) |row| {
        const got = unique(&buf, row.name, row.n);
        if (row.want) |want| try testing.expectEqualStrings(want, got.?) else try testing.expect(got == null);
    }

    const running = downloading(3, "nom-dl.bin", &buf);
    try testing.expectEqualStrings("Downloading nom-dl.bin", running.title);
    try testing.expectEqualStrings("Cancel", running.buttons[0].?.label);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(running));
    const done = downloaded(3, "nom-dl.bin", &buf);
    try testing.expectEqualStrings("Downloaded nom-dl.bin", done.title);
    try testing.expect(done.key.eql(running.key));
    try testing.expectEqual(show_in_folder, done.buttons[0].?.id);
    try testing.expectEqual(@as(?u64, toasts.info_button_ms), toasts.lifetime(done));
    const up = uploading(4, "a.txt", 1, 0, &buf);
    try testing.expectEqualStrings("Uploading a.txt", up.title);
    try testing.expectEqualStrings("Cancel", up.buttons[0].?.label);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(up));
    const several = uploading(4, "a.txt", 3, 2, &buf);
    try testing.expectEqualStrings("Uploading 3 files, 2 done", several.title);
    try testing.expect(several.key.eql(up.key));
    try testing.expectEqualStrings("Couldn't upload", uploadFailed(4, "x").title);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(uploadFailed(4, "x")));
    const failures = [_]struct { f: upload.Failure, want: []const u8 }{
        .{ .f = .changed, .want = "The terminal refused the file. It may have changed while it was uploading." },
        .{ .f = .{ .refused = "no such block" }, .want = "no such block" },
        .{ .f = .{ .refused = "" }, .want = "Something went wrong" },
        .{ .f = .terminal_closed, .want = "The terminal closed before the files arrived." },
        .{ .f = .host_canceled, .want = "The connection to the host dropped." },
        .{ .f = .other, .want = "Something went wrong" },
    };
    for (failures) |row| try testing.expectEqualStrings(row.want, uploadFailure(row.f));
    try testing.expectEqualStrings("src can't be uploaded. Try a selection of regular files.", uploadRefusal(&buf, "src", .not_regular));
    try testing.expectEqualStrings("big.iso is over the 100 MB upload limit.", uploadRefusal(&buf, "big.iso", .too_large));
    try testing.expectEqualStrings("Up to 16 files upload at once.", uploadRefusal(&buf, "x", .too_many));
    const failure = downloadFailed(3, incomplete);
    try testing.expectEqualStrings("Couldn't download", failure.title);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(failure));

    var copy_buf: [600]u8 = undefined;
    const one = copying(5, "movie.mkv", 1, .{ .sent = 1_200_000_000 }, &copy_buf);
    try testing.expectEqualStrings("Copying movie.mkv", one.title);
    try testing.expectEqualStrings("1.2 GB copied", one.body);
    try testing.expectEqualStrings("Cancel", one.buttons[0].?.label);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(one));
    const items = copying(5, "movie.mkv", 3, .{ .done = 1, .sent = 1_200_000_000 }, &copy_buf);
    try testing.expectEqualStrings("Copying 3 items, 1 done", items.title);
    try testing.expectEqualStrings("1.2 GB copied", items.body);
    const by_path = copying(5, "movie.mkv", 1, null, &copy_buf);
    try testing.expectEqualStrings("Copying movie.mkv", by_path.title);
    try testing.expectEqualStrings("", by_path.body);
    try testing.expect(by_path.buttons[0] == null);
    try testing.expectEqualStrings("Copying 3 items", copying(5, "movie.mkv", 3, null, &copy_buf).title);
    const refused = copyFailed(6, null, too_many_items, &copy_buf);
    try testing.expectEqualStrings("Couldn't copy", refused.title);
    try testing.expectEqualStrings("Too many items at once.", refused.body);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(refused));
    try testing.expectEqualStrings("Couldn't copy movie.mkv", copyFailed(6, "movie.mkv", "", &copy_buf).title);
    const stopped = [_]struct { f: upload.Failure, want: []const u8 }{
        .{ .f = .changed, .want = "" },
        .{ .f = .other, .want = "" },
        .{ .f = .host_canceled, .want = "The connection to the host dropped." },
        .{ .f = .terminal_closed, .want = "The pane closed before the files arrived." },
        .{ .f = .unreadable, .want = "It can't be read." },
        .{ .f = .{ .refused = "no room" }, .want = "no room" },
        .{ .f = .{ .refused = "block not found: block:x" }, .want = "The pane closed before the files arrived." },
    };
    for (stopped) |row| try testing.expectEqualStrings(row.want, copyFailure(row.f));
    try testing.expectEqualStrings("It can't be read.", uploadRefusal(&buf, "secret.key", .unreadable));
}
