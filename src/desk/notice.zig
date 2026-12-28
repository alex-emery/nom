//! What the desk says in a toast about a config file and keys: the files' problems, Reload Config's answer, Copy Config File Path's, an action that failed, and a split Autobalance evened out.
const std = @import("std");
const toasts = @import("toasts.zig");
const Diagnostic = @import("keymap.zig").Diagnostic;
const Toast = toasts.Toast;

/// The id of a problems toast's Open Config File button.
pub const open_file: u32 = 1;

/// "N problems in <file>", amber, as every problems toast; the
/// body is the first problem's line, as Rex.app shows one under "2
/// problems".
pub fn fileProblems(a: std.mem.Allocator, key: toasts.Key, file_name: []const u8, lines: []const []const u8, open: bool) error{OutOfMemory}!Toast {
    return .{
        .key = key,
        .kind = .warning,
        .icon = .warning,
        .title = try std.fmt.allocPrint(a, "{d} problem{s} in {s}", .{ lines.len, if (lines.len == 1) "" else "s", file_name }),
        .body = if (lines.len > 0) lines[0] else "",
        .buttons = .{ if (open) .{ .label = "Open Config File", .id = open_file } else null, null },
    };
}

/// config.toml's problems as lines: "config.toml:12: <message>", or
/// "config.toml: <message>" for the file as a whole.
pub fn configLines(a: std.mem.Allocator, problems: []const @import("config.zig").Problem) error{OutOfMemory}![]const []const u8 {
    const lines = try a.alloc([]const u8, problems.len);
    for (problems, lines) |p, *line| line.* = if (p.line == 0)
        try std.fmt.allocPrint(a, "config.toml: {s}", .{p.message})
    else
        try std.fmt.allocPrint(a, "config.toml:{d}: {s}", .{ p.line, p.message });
    return lines;
}

/// A problems toast shows when its lines differ from the last load's, so
/// the same problems don't reopen a dismissed toast.
pub fn linesHash(lines: []const []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    for (lines) |line| {
        h.update(line);
        h.update("\n");
    }
    return h.final();
}

/// rex's diagnostics as lines: "source: message", or the message alone.
pub fn diagnosticLines(a: std.mem.Allocator, list: []const Diagnostic) error{OutOfMemory}![]const []const u8 {
    const lines = try a.alloc([]const u8, list.len);
    for (list, lines) |d, *line| line.* = if (d.source.len == 0) d.message else try std.fmt.allocPrint(a, "{s}: {s}", .{ d.source, d.message });
    return lines;
}

/// init.lua's problems after Reload Config: the load's, then the keymap's
/// that the load hasn't named, as the keymap repeats the load's own
/// (Rex.app counted a syntax error and an unknown action together).
pub fn initLines(a: std.mem.Allocator, load: []const []const u8, keymap: []const []const u8) error{OutOfMemory}![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    try lines.appendSlice(a, load);
    for (keymap) |line| if (for (load) |held| {
        if (std.mem.eql(u8, held, line)) break false;
    } else true) try lines.append(a, line);
    return lines.items;
}

/// server.config_reload's answer.
pub const Reload = union(enum) {
    /// The load's generation, which the keymap of that load names, and one
    /// line per diagnostic.
    loaded: struct { generation: u64, lines: []const []const u8 },
    /// The call's error, as rex wrote it.
    failed: []const u8,
};

pub fn readReload(a: std.mem.Allocator, ok: bool, text: []const u8) Reload {
    if (!ok) return .{ .failed = text };
    const answer = std.json.parseFromSliceLeaky(struct { generation: u64 = 0, diagnostics: ?[]const Diagnostic = null }, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return .{ .loaded = .{ .generation = 0, .lines = &.{} } };
    const lines = diagnosticLines(a, answer.diagnostics orelse &.{}) catch return .{ .failed = "out of memory" };
    return .{ .loaded = .{ .generation = answer.generation, .lines = lines } };
}

/// "Action failed": "<session>: <title> could not be completed." and the
/// first line of rex's message, red with no button. The
/// same session and title replace their own toast.
pub fn failed(a: std.mem.Allocator, session: []const u8, title: []const u8, message: []const u8) error{OutOfMemory}!Toast {
    const why = message[0 .. std.mem.indexOfScalar(u8, message, '\n') orelse message.len];
    return .{
        .key = .{ .action_failed = linesHash(&.{ session, title }) },
        .kind = .@"error",
        .icon = .@"error",
        .title = "Action failed",
        .body = if (session.len == 0)
            try std.fmt.allocPrint(a, "{s} could not be completed. {s}", .{ title, why })
        else
            try std.fmt.allocPrint(a, "{s}: {s} could not be completed. {s}", .{ session, title, why }),
    };
}

/// Rex.app's toasts for the two actions.
pub const reloaded: Toast = .{ .key = .config_reload, .title = "Config reloaded" };

pub fn reloadFailed(why: []const u8) Toast {
    return .{ .key = .config_reload, .kind = .@"error", .icon = .@"error", .title = "Couldn't reload config", .body = why };
}

/// For a desk whose own server isn't on a local socket: rex's docs say only
/// that a reload is refused over a remote connection.
pub const not_local = "init.lua reloads only over its server's local socket. Run rex config reload on that computer.";

/// The path as the body, and whether the file exists yet.
pub fn copiedPath(a: std.mem.Allocator, path: []const u8, exists: bool) error{OutOfMemory}!Toast {
    return .{ .key = .config_path, .title = "Copied config file path", .body = if (exists) path else try std.fmt.allocPrint(a, "{s} (it doesn't exist yet)", .{path}) };
}

pub const evened: Toast = .{ .key = .evened, .icon = .split, .title = "Autobalance evened out the new split", .body = "Turn off Autobalance splits in Settings to keep\nthe ratio a split asks for.", .two_lines = true };

/// Rex.app's words for the two copies.
pub const version_copied: Toast = .{ .key = .about_copied, .title = "Copied version info" };
pub const debug_copied: Toast = .{ .key = .about_copied, .title = "Copied debug info" };

pub const no_keymap: Toast = .{ .key = .config_path, .kind = .@"error", .icon = .@"error", .title = "Couldn't copy the config file path", .body = "The host hasn't sent its keymap yet." };

/// shortcuts.json couldn't be read, so it is ignored.
pub fn shortcutsUnreadable(a: std.mem.Allocator, why: []const u8, open: bool) error{OutOfMemory}!Toast {
    return fileProblems(a, .shortcuts_problems, "shortcuts.json", &.{why}, open);
}

/// A recorded shortcut that couldn't be written, or that would write over a
/// shortcuts.json that can't be read.
pub fn shortcutFailed(why: []const u8) Toast {
    return .{ .key = .config_save, .kind = .@"error", .icon = .@"error", .title = "Couldn't save the shortcut", .body = why };
}

/// Settings › Shortcuts' menu: the toasts are nom's words.
pub const shortcuts_copied: Toast = .{ .key = .shortcuts_done, .icon = .info, .title = "Copied shortcuts as Lua" };
pub const shortcuts_reset: Toast = .{ .key = .shortcuts_done, .icon = .info, .title = "Reset shortcuts" };

pub fn integrationFailed(title: []const u8, why: []const u8) Toast {
    return .{ .key = .integration, .kind = .@"error", .icon = .@"error", .title = title, .body = std.mem.trim(u8, std.mem.sliceTo(why, '\n'), " \t\r") };
}

/// A Settings or Change Theme write that failed.
pub fn saveFailed(why: []const u8) Toast {
    return .{ .key = .config_save, .kind = .@"error", .icon = .@"error", .title = "Couldn't save the setting", .body = why };
}

/// Import Theme File's toasts.
pub fn imported(a: std.mem.Allocator, name: []const u8, light: bool) error{OutOfMemory}!Toast {
    return .{ .key = .theme_import, .title = "Imported Theme", .body = try std.fmt.allocPrint(a, "{s} is now the {s} theme", .{ name, if (light) "Light" else "Dark" }) };
}

pub fn importFailed(a: std.mem.Allocator, why: []const u8) error{OutOfMemory}!Toast {
    return .{ .key = .theme_import, .kind = .@"error", .icon = .@"error", .title = "Couldn't import theme", .body = try std.fmt.allocPrint(a, "Couldn't read the theme file. {s}", .{why}) };
}

/// Why a theme file doesn't import, one sentence per `Theme.ParseError`, or the OS's word for a read.
pub fn importReason(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidThemeColor => "A colour isn't #RRGGBB.",
        error.InvalidPaletteIndex => "A palette index isn't 0 to 255.",
        error.InvalidPaletteAssignment, error.InvalidThemeAssignment => "A line isn't name = value.",
        error.InvalidItermTheme => "The iTerm colour file holds no colours nom can read.",
        else => @errorName(err),
    };
}

const testing = std.testing;

test "a file's problems: the count and the file in the title, the first line below, Open Config File when there's a file; Reload Config's answer and the keymap's problems as lines, the keymap's adding only what the load didn't name; the copied path; an action that failed, an unreadable shortcuts.json and a shortcut that couldn't be saved" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const one = try configLines(a, &.{.{ .line = 12, .message = "unknown setting \"szie\" in [font]" }});
    const t1 = try fileProblems(a, .config_problems_nom, "config.toml", one, true);
    try testing.expectEqualStrings("1 problem in config.toml", t1.title);
    try testing.expectEqualStrings("config.toml:12: unknown setting \"szie\" in [font]", t1.body);
    try testing.expectEqual(toasts.Kind.warning, t1.kind);
    try testing.expectEqualStrings("Open Config File", t1.buttons[0].?.label);
    try testing.expectEqual(open_file, t1.buttons[0].?.id);

    const three = try configLines(a, &.{
        .{ .line = 0, .message = "config.toml can't be read: access denied" },
        .{ .line = 3, .message = "[font] size is set twice; the first is used" },
        .{ .line = 7, .message = "unknown table [fonts]" },
    });
    const t3 = try fileProblems(a, .config_problems_nom, "config.toml", three, false);
    try testing.expectEqualStrings("3 problems in config.toml", t3.title);
    try testing.expectEqualStrings("config.toml: config.toml can't be read: access denied", t3.body);
    try testing.expectEqual(@as(?toasts.Button, null), t3.buttons[0]);
    try testing.expectEqual(linesHash(three), linesHash(try configLines(a, &.{ .{ .line = 0, .message = "config.toml can't be read: access denied" }, .{ .line = 3, .message = "[font] size is set twice; the first is used" }, .{ .line = 7, .message = "unknown table [fonts]" } })));
    try testing.expect(linesHash(three) != linesHash(three[0..2]));
    try testing.expect(linesHash(one) != linesHash(&.{}));

    const syntax = readReload(a, true,
        \\{"generation":2,"diagnostics":[{"severity":"error","message":"/r/init.lua at EOF:   syntax error"},
        \\{"severity":"warning","source":"init.lua:3","message":"unknown key \"hoem\""}]}
    ).loaded;
    try testing.expectEqual(@as(u64, 2), syntax.generation);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/r/init.lua at EOF:   syntax error", "init.lua:3: unknown key \"hoem\"" }), syntax.lines);
    // The keymap of that load repeats its problems and adds the bindings':
    // each is counted once.
    const keymap_lines = try diagnosticLines(a, &.{ .{ .message = "/r/init.lua at EOF:   syntax error" }, .{ .source = "init.lua:80", .message = "unknown action \"client.palette.opn\"" } });
    const both = try initLines(a, syntax.lines, keymap_lines);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/r/init.lua at EOF:   syntax error", "init.lua:3: unknown key \"hoem\"", "init.lua:80: unknown action \"client.palette.opn\"" }), both);
    try testing.expectEqualDeep(keymap_lines, try initLines(a, &.{}, keymap_lines));
    const clean = readReload(a, true, "{\"generation\":3,\"diagnostics\":[]}").loaded;
    try testing.expectEqual(@as(usize, 0), clean.lines.len);
    try testing.expectEqual(@as(usize, 0), readReload(a, true, "{\"generation\":3,\"diagnostics\":null}").loaded.lines.len);
    try testing.expectEqualStrings("forbidden", readReload(a, false, "forbidden").failed);
    try testing.expectEqualStrings("Couldn't reload config", reloadFailed("forbidden").title);
    try testing.expectEqual(@as(?u64, toasts.info_ms), toasts.lifetime(reloaded));

    try testing.expectEqualStrings("/h/init.lua", (try copiedPath(a, "/h/init.lua", true)).body);
    try testing.expectEqualStrings("/h/init.lua (it doesn't exist yet)", (try copiedPath(a, "/h/init.lua", false)).body);
    const unread = try shortcutsUnreadable(a, "shortcuts.json can't be read: AccessDenied", true);
    try testing.expectEqualStrings("1 problem in shortcuts.json", unread.title);
    try testing.expectEqualStrings("shortcuts.json can't be read: AccessDenied", unread.body);
    try testing.expect(unread.key.eql(.shortcuts_problems) and !unread.key.eql(.config_problems));
    try testing.expectEqualStrings("Couldn't save the shortcut", shortcutFailed("access denied").title);
    try testing.expectEqualStrings("Couldn't save the setting", saveFailed("access denied").title);
    try testing.expectEqual(toasts.Kind.@"error", saveFailed("access denied").kind);
    const imp = try imported(a, "Dusk", false);
    try testing.expectEqualStrings("Imported Theme", imp.title);
    try testing.expectEqualStrings("Dusk is now the Dark theme", imp.body);
    try testing.expectEqualStrings("Dusk is now the Light theme", (try imported(a, "Dusk", true)).body);
    const bad = try importFailed(a, importReason(error.InvalidThemeColor));
    try testing.expectEqualStrings("Couldn't import theme", bad.title);
    try testing.expectEqualStrings("Couldn't read the theme file. A colour isn't #RRGGBB.", bad.body);
    try testing.expectEqualStrings("A line isn't name = value.", importReason(error.InvalidThemeAssignment));
    try testing.expectEqualStrings("A palette index isn't 0 to 255.", importReason(error.InvalidPaletteIndex));
    try testing.expectEqualStrings("FileNotFound", importReason(error.FileNotFound));
    try testing.expectEqualStrings("The iTerm colour file holds no colours nom can read.", importReason(error.InvalidItermTheme));

    // A failed action names its session and title, then rex's message to
    // its first line; a key's failure names the key; no session, no prefix.
    const boom = try failed(a, "nomtest", "Raise an error", "init.lua:75: nomtest boom\nstack traceback:\n\t[G]: in function 'error'");
    try testing.expectEqualStrings("Action failed", boom.title);
    try testing.expectEqualStrings("nomtest: Raise an error could not be completed. init.lua:75: nomtest boom", boom.body);
    try testing.expectEqual(toasts.Kind.@"error", boom.kind);
    try testing.expectEqual(toasts.Icon.@"error", boom.icon);
    try testing.expectEqual(@as(?toasts.Button, null), boom.buttons[0]);
    try testing.expect(boom.key.eql((try failed(a, "nomtest", "Raise an error", "again")).key));
    try testing.expect(!boom.key.eql((try failed(a, "nomtest", "Ctrl+Shift+Y", "init.lua:1: boom")).key));
    try testing.expectEqualStrings("Dev Layout could not be completed. timeout", (try failed(a, "", "Dev Layout", "timeout")).body);
}
