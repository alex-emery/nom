//! Preview File's decisions: the file named at a cell, the servers that can open it, what its listing says it is, the tab's viewer that shows it next, and the notices.
const std = @import("std");
const api = @import("../rex/api.zig");
const failure = @import("failure.zig");
const insert_path = @import("insert_path.zig");
const links = @import("links.zig");
const status = @import("status.zig");
const store = @import("store.zig");
const toasts = @import("toasts.zig");
const transfers = @import("transfers.zig");
const model = @import("../term/model.zig");
const term_links = @import("../term/links.zig");

pub const nothing: toasts.Toast = .{ .key = .preview_nothing, .title = "Nothing to preview" };
pub const update_server = "Update the server to preview files.";

const viewer_flavor = "com.superlogical.viewer.file";

pub fn serves(api_revision: u32) bool {
    return api_revision >= 60;
}

pub fn name(a: std.mem.Allocator, v: *const model.Viewport, col: u16, row: u16) error{OutOfMemory}!?[]u8 {
    const link = try term_links.at(a, v, col, row) orelse return term_links.wordAt(a, v, col, row);
    defer a.free(link.url);
    if (links.kindOf(link.url) != .file) return null;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = transfers.downloadPath(&buf, link.url) orelse return null;
    return if (std.unicode.utf8ValidateSlice(path)) try a.dupe(u8, path) else null;
}

pub fn item(listing: insert_path.Listing) ?store.Item {
    return switch (listing.status) {
        .missing => null,
        .not_dir => .{ .kind = .file, .path = listing.path },
        .ok, .denied => .{ .kind = .directory, .path = listing.path },
    };
}

pub fn viewer(window: *const api.Window) ?api.BlockId {
    for (window.layerList()) |l| if (!l.minimized()) for (l.blockList()) |b| if (std.mem.eql(u8, b.flavor, viewer_flavor)) return b.block_id;
    return null;
}

pub fn unavailable(a: std.mem.Allocator, reason: []const u8) error{OutOfMemory}!toasts.Toast {
    var toast = try failure.toast(a, .preview, "", status.plain(try a.alloc(u8, reason.len), reason));
    toast.keeps_end = true;
    return toast;
}

pub fn missing(a: std.mem.Allocator, listing: insert_path.Listing) error{OutOfMemory}!toasts.Toast {
    const where = try insert_path.tilde(a, listing.home, listing.path);
    return unavailable(a, try std.fmt.allocPrint(a, "{s} doesn\u{2019}t exist.", .{where}));
}

pub fn refused(a: std.mem.Allocator, message: []const u8) error{OutOfMemory}!toasts.Toast {
    const rest = std.mem.cutPrefix(u8, message, "cannot open ") orelse return unavailable(a, message);
    const at = std.mem.lastIndexOf(u8, rest, ": ") orelse return unavailable(a, message);
    return unavailable(a, try std.fmt.allocPrint(a, "cannot open {s}: {s}", .{ std.fs.path.basename(rest[0..at]), rest[at + 2 ..] }));
}

const testing = std.testing;
const test_term = @import("../term/test_term.zig");

test "Preview File names a file link's path or the word under the cell and nothing for a link elsewhere, keeping a crafted name whole for rex to read" {
    const a = testing.allocator;
    var screen = try model.Viewport.init(a, .{ .cols = 30, .rows = 7, .buffer_len = 7 });
    defer screen.deinit();
    const linked = [_]struct { uri: []const u8, want: ?[]const u8 }{
        .{ .uri = "file://studio/tmp/a%0Ab%01", .want = "/tmp/a\nb\x01" },
        .{ .uri = "file:///tmp/%22%27%3B%20x", .want = "/tmp/\"'; x" },
        .{ .uri = "file:///tmp/%FF", .want = null },
        .{ .uri = "file:///tmp/%00", .want = null },
        .{ .uri = "vscode://open", .want = null },
    };
    try screen.ensureHyperlinks(a, linked.len);
    for (linked, 0..) |link, row| {
        test_term.put(&screen, row, 0, "name");
        screen.hyperlinks[row] = .{ .x_start = 0, .x_end = 4, .y = @intCast(row), .uri = try a.dupe(u8, link.uri) };
    }
    screen.hyperlink_count = linked.len;
    test_term.put(&screen, 5, 0, "https://example.org/a /tmp/b:3");
    test_term.put(&screen, 6, 0, "../d");
    const cells = [_]struct { col: u16, row: u16, want: ?[]const u8 }{
        .{ .col = 0, .row = 5, .want = null },
        .{ .col = 22, .row = 5, .want = "/tmp/b" },
        .{ .col = 0, .row = 6, .want = "../d" },
    };
    for (linked, 0..) |link, row| {
        errdefer std.debug.print("link {s}\n", .{link.uri});
        const got = try name(a, &screen, 0, @intCast(row));
        defer if (got) |held| a.free(held);
        try testing.expectEqualDeep(link.want, @as(?[]const u8, got));
    }
    for (cells) |cell| {
        errdefer std.debug.print("at ({d}, {d})\n", .{ cell.col, cell.row });
        const got = try name(a, &screen, cell.col, cell.row);
        defer if (got) |held| a.free(held);
        try testing.expectEqualDeep(cell.want, @as(?[]const u8, got));
    }
}

test "what a listing says is opened: a file, a folder, one rex may not read, or nothing where nothing is; and the server opens items from revision 60" {
    const path = "/home/me/a";
    try testing.expectEqualDeep(store.Item{ .kind = .file, .path = path }, item(.{ .path = path, .status = .not_dir }).?);
    try testing.expectEqualDeep(store.Item{ .kind = .directory, .path = path }, item(.{ .path = path, .status = .ok }).?);
    try testing.expectEqualDeep(store.Item{ .kind = .directory, .path = path }, item(.{ .path = path, .status = .denied }).?);
    try testing.expect(item(.{ .path = path, .status = .missing }) == null);
    try testing.expect(!serves(59));
    try testing.expect(serves(60));
}

test "the tab's viewer is used again, one in a minimized float is not, and a tab with none has none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const Attached = struct { window: api.Window };
    const cases = [_]struct { flavor: []const u8, state: []const u8, found: bool }{
        .{ .flavor = "com.superlogical.viewer.file", .state = "normal", .found = true },
        .{ .flavor = "com.superlogical.viewer.file", .state = "minimized", .found = false },
        .{ .flavor = "com.superlogical.fs.browser", .state = "normal", .found = false },
    };
    for (cases) |case| {
        const text = try std.fmt.allocPrint(arena.allocator(),
            \\{{"window":{{"window_id":"window:00000000-0000-0000-0000-000000000001","layers":[{{"layer_id":"layer:00000000-0000-0000-0000-000000000002","state":"{s}","blocks":[{{"block_id":"block:00000000-0000-0000-0000-000000000003","flavor":"{s}"}}]}}]}}}}
        , .{ case.state, case.flavor });
        const window = (try api.parse(Attached, arena.allocator(), text)).window;
        try testing.expectEqual(case.found, viewer(&window) != null);
    }
}

test "each notice: the path rex looked at under ~, rex's reason under the file's name in one wording however rex refused, a name's control characters shown as spaces, and a long line cut in its middle" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const gone = try missing(a, .{ .path = "/home/me/report/old.md", .home = "/home/me", .status = .missing });
    try testing.expectEqualStrings("~/report/old.md doesn\u{2019}t exist.", gone.body);
    try testing.expect(gone.keeps_end);
    const wording = "cannot open secret.key: permission denied";
    const by_viewer = try refused(a, "cannot open /home/me/secret.key: open /home/me/secret.key: permission denied");
    try testing.expectEqualStrings(wording, by_viewer.body);
    try testing.expectEqualStrings(wording, (try refused(a, wording)).body);
    try testing.expectEqualStrings("block not found: block:1", (try refused(a, "block not found: block:1")).body);
    try testing.expectEqualStrings("/tmp/a b [0m\u{e9} doesn\u{2019}t exist.", (try missing(a, .{ .path = "/tmp/a\nb\x1b[0m\u{202e}\u{e9}", .status = .missing })).body);
    try testing.expectEqualStrings("cannot open a b [31m: gone", (try refused(a, "cannot open /tmp/a\nb\x1b[31m: gone")).body);
    try testing.expectEqualStrings("Nothing to preview", nothing.title);
    try testing.expectEqual(@as(?u64, toasts.info_ms), toasts.lifetime(nothing));
    try testing.expect(toasts.lifetime(gone) == null);
}
