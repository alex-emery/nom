//! The themes nom ships and the person's own: their names, where each is read from, and the lists Change Theme shows.
const std = @import("std");
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const os = @import("../os.zig");

pub const Builtin = struct { name: []const u8, theme: Theme };

/// Each shipped file is parsed at compile time, so a bad one fails the
/// build. In alphabetical order.
pub const builtin = blk: {
    @setEvalBranchQuota(10_000_000);
    const files = .{
        .{ "Catppuccin Frappe", @embedFile("themes/catppuccin-frappe") },
        .{ "Catppuccin Latte", @embedFile("themes/catppuccin-latte") },
        .{ "Catppuccin Macchiato", @embedFile("themes/catppuccin-macchiato") },
        .{ "Catppuccin Mocha", @embedFile("themes/catppuccin-mocha") },
        .{ "Nord", @embedFile("themes/nord") },
        .{ "Rose Pine", @embedFile("themes/rose-pine") },
        .{ "Rose Pine Dawn", @embedFile("themes/rose-pine-dawn") },
        .{ "Solarized Dark", @embedFile("themes/solarized-dark") },
        .{ "Solarized Light", @embedFile("themes/solarized-light") },
        .{ "Tokyo Night", @embedFile("themes/tokyo-night") },
        .{ "Tokyo Night Day", @embedFile("themes/tokyo-night-day") },
    };
    var out: [files.len]Builtin = undefined;
    for (files, &out) |file, *slot| slot.* = .{ .name = file[0], .theme = Theme.parse(file[1]) catch @compileError("the bundled " ++ file[0] ++ " does not parse") };
    break :blk out;
};

pub const default_light = "Catppuccin Latte";
pub const default_dark = "Catppuccin Mocha";

/// Where the person's own themes are, under the config directory.
pub const dir_name = "themes";

pub fn defaultName(light: bool) []const u8 {
    return if (light) default_light else default_dark;
}

pub fn builtinNamed(name: []const u8) ?Theme {
    for (builtin) |b| if (std.mem.eql(u8, b.name, name)) return b.theme;
    return null;
}

/// A theme is named, or it is a path: a value with a slash is read from
/// that path, relative to the config directory unless absolute.
pub fn isPath(value: []const u8) bool {
    return std.mem.indexOfScalar(u8, value, '/') != null;
}

/// A person's theme: its file's name, the side its background puts it on, and what it holds.
pub const User = struct { name: []const u8, light: bool, theme: Theme = .{} };

/// A file in the person's themes directory: its name, and its text or why
/// it couldn't be read.
pub const File = struct { name: []const u8, text: []const u8 = "", fault: ?anyerror = null };

/// The files in dir/themes, by name, read in a: the config load's.
pub fn readDir(a: std.mem.Allocator, dir: []const u8) error{OutOfMemory}![]const File {
    var out: std.ArrayList(File) = .empty;
    var themes = std.Io.Dir.cwd().openDir(os.io(), try std.fs.path.join(a, &.{ dir, dir_name }), .{ .iterate = true }) catch return &.{};
    defer themes.close(os.io());
    var it = themes.iterate();
    while (it.next(os.io()) catch null) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        var file: File = .{ .name = try a.dupe(u8, entry.name) };
        if (themes.readFileAlloc(os.io(), entry.name, a, .limited(max_bytes + 1))) |text| {
            if (text.len > max_bytes) file.fault = error.FileTooBig else file.text = text;
        } else |err| file.fault = if (err == error.OutOfMemory) return error.OutOfMemory else err;
        try out.append(a, file);
    }
    std.mem.sort(File, out.items, {}, fileBefore);
    return out.items;
}

const max_bytes = @import("config.zig").max_theme_bytes;

pub fn fileBefore(_: void, x: File, y: File) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The files that parse, as the person's themes, alphabetical.
pub fn userThemes(a: std.mem.Allocator, files: []const File) error{OutOfMemory}![]const User {
    var out: std.ArrayList(User) = .empty;
    for (files) |file| {
        if (file.fault != null) continue;
        const t = Theme.parse(file.text) catch continue;
        try out.append(a, .{ .name = try a.dupe(u8, file.name), .light = t.isLight(), .theme = t });
    }
    std.mem.sort(User, out.items, {}, userBefore);
    return out.items;
}

fn userBefore(_: void, x: User, y: User) bool {
    return std.ascii.lessThanIgnoreCase(x.name, y.name);
}

/// The name an imported file takes: its base name less .conf or .itermcolors, with " 2",
/// " 3" and so on added while another of the person's files holds it, so
/// importing the same file twice keeps one theme.
pub fn importName(a: std.mem.Allocator, files: []const File, path: []const u8, bytes: []const u8) error{ OutOfMemory, NoName }![]const u8 {
    const base = std.fs.path.basename(path);
    var stem = base;
    for ([_][]const u8{ ".conf", ".itermcolors" }) |ext| if (std.mem.endsWith(u8, stem, ext)) {
        stem = stem[0 .. stem.len - ext.len];
    };
    if (stem.len == 0 or stem[0] == '.') return error.NoName;
    var n: u32 = 1;
    while (true) : (n += 1) {
        const name = if (n == 1) try a.dupe(u8, stem) else try std.fmt.allocPrint(a, "{s} {d}", .{ stem, n });
        const held = for (files) |file| {
            if (std.mem.eql(u8, file.name, name)) break file;
        } else return name;
        if (held.fault == null and std.mem.eql(u8, held.text, bytes)) return name;
    }
}

pub const Kind = enum { default, custom, builtin };

/// A row of Change Theme…'s list.
pub const Entry = struct { name: []const u8, kind: Kind };

/// What Change Theme… lists for an appearance: its default first, then the
/// person's themes, then the built-in ones, each alphabetical; a theme is
/// on the side its background puts it.
pub fn list(a: std.mem.Allocator, users: []const User, light: bool) error{OutOfMemory}![]const Entry {
    var out: std.ArrayList(Entry) = .empty;
    try out.append(a, .{ .name = defaultName(light), .kind = .default });
    for (users) |u| if (u.light == light) try out.append(a, .{ .name = u.name, .kind = .custom });
    for (builtin) |b| if (b.theme.isLight() == light and !std.mem.eql(u8, b.name, defaultName(light))) try out.append(a, .{ .name = b.name, .kind = .builtin });
    return out.items;
}

/// A card of Settings › Themes: a theme as a preview, in the group it sits in.
pub const Card = struct {
    name: []const u8,
    theme: Theme,
    kind: Kind,
};

/// What the Light Mode or Dark Mode strip shows, in `list`'s order.
pub fn cards(a: std.mem.Allocator, users: []const User, light: bool) error{OutOfMemory}![]const Card {
    const entries = try list(a, users, light);
    const out = try a.alloc(Card, entries.len);
    for (entries, out) |entry, *card| {
        const theme = if (entry.kind == .custom) for (users) |u| {
            if (std.mem.eql(u8, u.name, entry.name)) break u.theme;
        } else Theme{} else builtinNamed(entry.name) orelse Theme{};
        card.* = .{ .name = entry.name, .theme = theme, .kind = entry.kind };
    }
    return out;
}

/// Why a name can't be a theme's: Rex.app's sentence for a taken one, the rest nom's.
pub const NameProblem = enum {
    empty,
    slash,
    dot,
    taken,

    pub fn sentence(self: NameProblem) []const u8 {
        return switch (self) {
            .empty => "Name the theme.",
            .slash => "A name can't hold a slash.",
            .dot => "A name can't start with a dot.",
            .taken => "A theme with this name already exists.",
        };
    }
};

/// The built-in names and the person's, but for the one being edited, are taken.
pub fn nameProblem(users: []const User, name: []const u8, editing: ?[]const u8) ?NameProblem {
    if (name.len == 0) return .empty;
    if (std.mem.indexOfScalar(u8, name, '/') != null) return .slash;
    if (name[0] == '.') return .dot;
    if (editing) |own| if (std.mem.eql(u8, own, name)) return null;
    if (builtinNamed(name) != null) return .taken;
    for (users) |u| if (std.mem.eql(u8, u.name, name)) return .taken;
    return null;
}

/// Duplicate Theme's name: " Copy", then " Copy 2" and so on.
pub fn copyName(a: std.mem.Allocator, users: []const User, name: []const u8) error{OutOfMemory}![]const u8 {
    var n: u32 = 1;
    while (true) : (n += 1) {
        const made = if (n == 1) try std.fmt.allocPrint(a, "{s} Copy", .{name}) else try std.fmt.allocPrint(a, "{s} Copy {d}", .{ name, n });
        if (nameProblem(users, made, null) == null) return made;
    }
}

/// A theme as the Ghostty file it is kept in: the palette's first sixteen
/// and any entry the theme set itself, then the base colours.
pub fn render(a: std.mem.Allocator, t: Theme) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (t.palette, 0..) |value, i| if (i < 16 or t.explicit.isSet(i)) try out.print(a, "palette = {d}=#{x:0>6}\n", .{ i, value });
    try out.print(a, "background = #{x:0>6}\nforeground = #{x:0>6}\n", .{ t.background, t.foreground });
    const cells = [_]struct { key: []const u8, value: ?theme_mod.CellColor }{
        .{ .key = "cursor-color", .value = t.cursor },
        .{ .key = "cursor-text", .value = t.cursor_text },
        .{ .key = "selection-foreground", .value = t.selection_foreground },
        .{ .key = "selection-background", .value = t.selection_background },
    };
    for (cells) |cell| if (cell.value) |v| switch (v) {
        .cell_foreground => try out.print(a, "{s} = cell-foreground\n", .{cell.key}),
        .cell_background => try out.print(a, "{s} = cell-background\n", .{cell.key}),
        .rgb => |rgb| try out.print(a, "{s} = #{x:0>6}\n", .{ cell.key, rgb }),
    };
    return out.items;
}

test "a strip's cards, a theme's name and the file a theme is kept in" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dusk: Theme = .{ .background = 0x101820, .foreground = 0xe0e0e0 };
    dusk.palette[1] = 0xc01020;
    dusk.palette[40] = 0x123456;
    dusk.explicit.set(40);
    dusk.cursor = .{ .rgb = 0xff8800 };
    const users = [_]User{.{ .name = "Dusk", .light = false, .theme = dusk }};
    const dark = try cards(a, &users, false);
    try std.testing.expectEqualStrings("Catppuccin Mocha", dark[0].name);
    try std.testing.expect(dark[0].kind == .default and dark[0].theme.background == 0x1e1e2e);
    try std.testing.expect(dark[1].kind == .custom and dark[1].theme.background == 0x101820);
    try std.testing.expect(dark[2].kind == .builtin and dark[2].theme.background == builtinNamed(dark[2].name).?.background);
    // Names: Rex.app's sentence for a taken one, the editing theme's own is free, and a copy takes the next free name.
    try std.testing.expect(nameProblem(&users, "Fresh", null) == null);
    try std.testing.expect(nameProblem(&users, "", null) == .empty and nameProblem(&users, "a/b", null) == .slash and nameProblem(&users, ".x", null) == .dot);
    try std.testing.expect(nameProblem(&users, "Dusk", null) == .taken and nameProblem(&users, "Nord", null) == .taken);
    try std.testing.expect(nameProblem(&users, "Dusk", "Dusk") == null and nameProblem(&users, "Nord", "Dusk") == .taken);
    try std.testing.expectEqualStrings("A theme with this name already exists.", NameProblem.taken.sentence());
    try std.testing.expectEqualStrings("Dusk Copy", try copyName(a, &users, "Dusk"));
    const more = [_]User{ users[0], .{ .name = "Dusk Copy", .light = false } };
    try std.testing.expectEqualStrings("Dusk Copy 2", try copyName(a, &more, "Dusk"));
    // The file reads back as the theme: the palette's sixteen, its own entries, the base colours and the cells.
    const back = try Theme.parse(try render(a, dusk));
    try std.testing.expectEqualSlices(u24, dusk.palette[0..16], back.palette[0..16]);
    try std.testing.expect(back.explicit.isSet(40) and back.palette[40] == 0x123456 and !back.explicit.isSet(41));
    try std.testing.expectEqual(dusk.background, back.background);
    try std.testing.expectEqual(dusk.cursor, back.cursor);
    try std.testing.expectEqual(dusk.cursor_text, back.cursor_text);
    try std.testing.expectEqual(dusk.selection_background, back.selection_background);
    try std.testing.expectEqual(dusk.selection_foreground, back.selection_foreground);
}

test "a name is a built-in or the person's, a path has a slash, and every shipped theme is on the side its background says" {
    try std.testing.expect(builtinNamed("Nord") != null and builtinNamed("Nord Darker") == null);
    try std.testing.expect(isPath("themes/x") and isPath("/abs/x") and !isPath("Tokyo Night"));
    try std.testing.expect(builtinNamed(default_light).?.isLight() and !builtinNamed(default_dark).?.isLight());
    try std.testing.expectEqual(@as(u24, 0xeff1f5), builtinNamed("Catppuccin Latte").?.background);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const users = [_]User{ .{ .name = "Ash", .light = false }, .{ .name = "Daylight", .light = true }, .{ .name = "Zed", .light = false } };
    for ([_]bool{ true, false }) |light| {
        const rows = try list(arena.allocator(), &users, light);
        try std.testing.expectEqualStrings(defaultName(light), rows[0].name);
        try std.testing.expectEqual(Kind.default, rows[0].kind);
        // The person's, then the built-ins, none twice and none on the other side.
        var seen_builtin = false;
        for (rows[1..]) |row| {
            try std.testing.expect(row.kind != .default);
            if (row.kind == .builtin) seen_builtin = true else try std.testing.expect(!seen_builtin);
            if (row.kind == .builtin) try std.testing.expectEqual(light, builtinNamed(row.name).?.isLight());
            for (rows[1..]) |other| if (other.name.ptr != row.name.ptr) try std.testing.expect(!std.mem.eql(u8, other.name, row.name));
        }
    }
    const dark = try list(arena.allocator(), &users, false);
    try std.testing.expectEqualStrings("Ash", dark[1].name);
    try std.testing.expectEqualStrings("Zed", dark[2].name);
    try std.testing.expectEqualStrings("Catppuccin Frappe", dark[3].name);
    const light = try list(arena.allocator(), &users, true);
    try std.testing.expectEqualStrings("Daylight", light[1].name);
}
