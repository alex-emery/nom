//! The icons nom ships, under `nom-` names that shadow no icon theme's own.
//! Licences are in icons/LICENSE.md. A display's icon theme finds them through
//! a search path, so they follow no icon theme.
const std = @import("std");
const os = @import("../os.zig");
const c = @import("gobject.zig").c;
const title = @import("../desk/title.zig");
const prompts = @import("../desk/prompts.zig");
const display_guard = @import("test_display_guard.zig");
const user_cache = @import("user_cache.zig");
const Style = @import("style.zig").Style;

const alloc = std.heap.c_allocator;

const Icon = struct {
    file: []const u8,
    svg: []const u8,
};

const icons = [_]Icon{
    .{ .file = "nom-insert-text-symbolic.svg", .svg = @embedFile("icons/nom-insert-text-symbolic.svg") },
} ++ named("nom-program-", &programNames()) ++ named("nom-prompt-", &prompts.icons) ++ named("nom-", &.{ "split-right", "split-down", "float", "zoom", "host-add", "host-laptop", "host-failed", "host-cant-connect", "key", "command", "filter", "new-session", "unread", "read", "move-to", "uploads", "move" });

fn programNames() [title.icons.len][]const u8 {
    var names: [title.icons.len][]const u8 = undefined;
    for (title.icons, &names) |row, *name| name.* = row.name;
    return names;
}

fn named(comptime prefix: []const u8, comptime names: []const []const u8) [names.len]Icon {
    var out: [names.len]Icon = undefined;
    inline for (names, &out) |name, *icon| icon.* = .{ .file = prefix ++ name ++ "-symbolic.svg", .svg = @embedFile("icons/" ++ prefix ++ name ++ "-symbolic.svg") };
    return out;
}

/// Adds nom's icons to the display's icon theme, once per display: they are
/// written to a directory named by their content, so a changed icon never
/// meets a stale copy, and the directory joins the theme's search path unless
/// it is there already.
pub fn ensureIcons(display: *c.GdkDisplay) !void {
    const theme = c.gtk_icon_theme_get_for_display(display) orelse return error.IconTheme;
    const directory = try iconDirectory();
    defer alloc.free(directory);
    if (searchPathHolds(theme, directory)) return;
    try store(directory);
    const directory_z = try alloc.dupeSentinel(u8, directory, 0);
    defer alloc.free(directory_z);
    c.gtk_icon_theme_add_search_path(theme, directory_z.ptr);
}

fn searchPathHolds(theme: *c.GtkIconTheme, directory: []const u8) bool {
    const held = c.gtk_icon_theme_get_search_path(theme) orelse return false;
    defer c.g_strfreev(held);
    var index: usize = 0;
    while (held[index]) |entry| : (index += 1) {
        if (std.mem.eql(u8, std.mem.span(entry), directory)) return true;
    }
    return false;
}

/// <cache>/nom/icons/<hex sha256 over each icon's name and bytes>. The caller
/// frees it.
fn iconDirectory() ![]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for (icons) |icon| {
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, icon.svg.len, .little);
        hash.update(icon.file);
        hash.update("\x00");
        hash.update(&length);
        hash.update(icon.svg);
    }
    var digest: [32]u8 = undefined;
    hash.final(&digest);
    const cache = try user_cache.root();
    defer alloc.free(cache);
    const hex = std.fmt.bytesToHex(digest, .lower);
    return std.fs.path.join(alloc, &.{ cache, "nom", "icons", &hex });
}

fn store(directory: []const u8) !void {
    const io = os.io();
    try std.Io.Dir.cwd().createDirPath(io, directory);
    var dir = try std.Io.Dir.cwd().openDir(io, directory, .{});
    defer dir.close(io);
    for (icons) |icon| try user_cache.storeOnce(dir, icon.file, icon.svg);
}

const test_icons = @import("test_icons.zig");

test "every icon the desk names for a program, and the pane header's Uploads button and move handle, is in the display's icon theme once a window's style is set up" {
    try display_guard.requireOwnedDisplay();
    c.adw_init();
    const window = c.gtk_window_new().?;
    defer c.gtk_window_destroy(@ptrCast(window));
    _ = Style.init(window);
    const theme = c.gtk_icon_theme_get_for_display(c.gtk_widget_get_display(window)).?;
    var unresolved: usize = 0;
    for (title.icons) |row| for (row.programs) |program| {
        if (!test_icons.resolves(theme, title.icon(&.{program}))) unresolved += 1;
    };
    if (!test_icons.resolves(theme, title.icon(&.{}))) unresolved += 1;
    for ([_][:0]const u8{ "nom-uploads-symbolic", "nom-move-symbolic" }) |name| {
        if (!test_icons.resolves(theme, name)) unresolved += 1;
    }
    try std.testing.expectEqual(0, unresolved);
}
