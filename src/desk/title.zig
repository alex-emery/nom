//! Tab and pane titles from rex's labels and a terminal's facts, and a program's icon.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const status = @import("status.zig");
const config = @import("config.zig");

pub const max_bytes = 256;
pub const Buf = [max_bytes]u8;

pub fn windowNamed(w: *const api.Window) bool {
    return w.label.len > 0 and !(if (w.window_id) |id| isDefault(w.label, "Window ", id) else false);
}

pub fn blockNamed(b: *const api.Block) bool {
    const short = b.flavor[if (std.mem.lastIndexOfScalar(u8, b.flavor, '.')) |dot| dot + 1 else 0..];
    if (b.label.len == 0 or std.mem.eql(u8, b.label, short)) return false;
    return !(if (b.block_id) |id| isDefault(b.label, "Block ", id) else false);
}

fn isDefault(label: []const u8, comptime noun: []const u8, id: anytype) bool {
    return label.len == noun.len + 8 and std.mem.startsWith(u8, label, noun) and std.mem.eql(u8, label[noun.len..], &id.short());
}

/// The terminal's title, or none while Prefer Generated Titles drops a
/// title a shell set. A title with no owner counts as the
/// program's.
pub fn termTitle(f: *const store.Facts, prefer_generated: bool) []const u8 {
    return if (prefer_generated and rowOf(f.title_owner) == 0) "" else f.title;
}

pub const Tab = struct { name: []const u8, dir: []const u8 = "" };

pub fn tabParts(w: *const api.Window, facts: ?*const store.Facts, prefer_generated: bool, buf: *Buf, dir_buf: *Buf) Tab {
    if (windowNamed(w)) return .{ .name = cut(w.label, buf) };
    if (running(facts, prefer_generated, buf, dir_buf)) |parts| return parts;
    const focused = if (w.focused_block_id) |id| w.block(id) else null;
    return named(focused, buf) orelse .{ .name = cut(w.label, buf) };
}

pub fn reportParts(w: *const api.Window, b: *const api.Block, facts: ?*const store.Facts, prefer_generated: bool, buf: *Buf, dir_buf: *Buf) Tab {
    if (w.blockCount() == 1) return tabParts(w, facts, prefer_generated, buf, dir_buf);
    return named(b, buf) orelse running(facts, prefer_generated, buf, dir_buf) orelse .{ .name = cut(b.label, buf) };
}

fn named(b: ?*const api.Block, buf: *Buf) ?Tab {
    const held = b orelse return null;
    return if (blockNamed(held)) .{ .name = cut(held.label, buf) } else null;
}

fn running(facts: ?*const store.Facts, prefer_generated: bool, buf: *Buf, dir_buf: *Buf) ?Tab {
    const f = facts orelse return null;
    if (titleOrProgram(f, prefer_generated, buf, dir_buf)) |parts| return parts;
    const dir = directory(f, dir_buf);
    return if (dir.len > 0) .{ .name = dir } else null;
}

fn titleOrProgram(f: *const store.Facts, prefer_generated: bool, buf: *Buf, dir_buf: *Buf) ?Tab {
    const set = termTitle(f, prefer_generated);
    if (set.len > 0) return .{ .name = cut(set, buf) };
    if (f.process.len == 0) return null;
    return .{ .name = cut(displayName(f.process), buf), .dir = directory(f, dir_buf) };
}

pub fn displayName(process: []const u8) []const u8 {
    return if (std.mem.eql(u8, icons[known(&.{process})].name, "neovim")) "Neovim" else process;
}

/// The two parts on one line, as a notification names the tab.
pub fn tab(w: *const api.Window, facts: ?*const store.Facts, prefer_generated: bool, buf: *Buf) []const u8 {
    var name_buf: Buf = undefined;
    var dir_buf: Buf = undefined;
    return line(tabParts(w, facts, prefer_generated, &name_buf, &dir_buf), buf);
}

pub fn line(parts: Tab, buf: *Buf) []const u8 {
    if (parts.dir.len == 0) return cut(parts.name, buf);
    return std.fmt.bufPrint(buf, "{s} {s}", .{ parts.name, parts.dir }) catch cut(parts.name, buf);
}

pub fn pane(b: *const api.Block, facts: ?*const store.Facts, prefer_generated: bool, buf: *Buf, dir_buf: *Buf) Tab {
    if (named(b, buf)) |given| return given;
    if (facts) |f| if (titleOrProgram(f, prefer_generated, buf, dir_buf)) |parts| return parts;
    return .{ .name = cut(b.label, buf) };
}

pub fn directory(f: *const store.Facts, buf: *Buf) []const u8 {
    var path: []const u8 = f.cwd;
    if (f.pwd.len > 0) {
        if (std.mem.startsWith(u8, f.pwd, "file://")) {
            const rest = f.pwd["file://".len..];
            path = rest[(std.mem.indexOfScalar(u8, rest, '/') orelse rest.len)..];
        } else path = f.pwd;
    }
    if (path.len == 0) return "";
    if (f.home.len > 1 and std.mem.startsWith(u8, path, f.home) and (path.len == f.home.len or path[f.home.len] == '/'))
        return std.fmt.bufPrint(buf, "~{s}", .{path[f.home.len..]}) catch path;
    return cut(path, buf);
}

fn cut(text: []const u8, buf: *Buf) []const u8 {
    var end = @min(text.len, buf.len);
    while (end > 0 and !std.unicode.utf8ValidateSlice(text[0..end])) end -= 1;
    if (text.ptr != buf) std.mem.copyForwards(u8, buf[0..end], text[0..end]);
    return buf[0..end];
}

/// What an icon is drawn on, Use Color for Tab Icons' rounded tile:
/// one for each kind of program, the theme's colours, the accent (Shell
/// Icon Theme), or a grey outline (Never).
/// A row's icon that isn't a program's (a forward's) has none: plain. The
/// style draws each tile.
pub const Tile = enum { terminal, editor, remote, build, files, pager, agent, theme, accent, grey, plain };

/// The tile an icon is drawn on under the sidebar's settings: `first` is the
/// focused pane's, `shown` is whether the tab is the shown one. An icon the
/// setting leaves uncoloured is grey, shells included.
pub fn tileFor(tile: Tile, o: config.SidebarOptions, first: bool, shown: bool) Tile {
    const coloured = switch (o.icon_color) {
        .always => true,
        .active_panes => first,
        .active_tabs => shown,
        .never => false,
    };
    if (!coloured) return .grey;
    if (tile != .terminal) return tile;
    return switch (o.shell_icons) {
        .default => .terminal,
        .theme => .theme,
        .accent => .accent,
    };
}

/// The shells' row first: its icon is the terminal's, and its names are
/// the shells Prefer Generated Titles judges a title's owner by.
pub const icons = [_]Program{
    entry("shell", .terminal, &.{ "bash", "zsh", "fish", "sh", "dash", "ksh", "tcsh", "nu" }),
    entry("editor", .editor, &.{ "nano", "emacs", "hx", "helix", "kak", "micro" }),
    entry("vim", .editor, &.{ "vim", "vi" }),
    entry("neovim", .editor, &.{"nvim"}),
    entry("remote", .remote, &.{ "ssh", "mosh" }),
    entry("build", .build, &.{ "make", "just" }),
    entry("python", .build, &.{"python"}),
    entry("node", .build, &.{"node"}),
    entry("npm", .build, &.{"npm"}),
    entry("go", .build, &.{"go"}),
    entry("rust", .build, &.{ "cargo", "rustc", "rustup" }),
    entry("ruby", .build, &.{ "ruby", "irb", "rake", "bundle", "gem" }),
    entry("zig", .build, &.{"zig"}),
    entry("terraform", .build, &.{"terraform"}),
    entry("files", .files, &.{ "ranger", "lf", "yazi", "nnn", "mc" }),
    entry("pager", .pager, &.{ "less", "more", "man" }),
    entry("claude", .agent, &.{"claude"}),
    entry("pi", .agent, &.{"pi"}),
    entry("codex", .agent, &.{"codex"}),
    entry("agent", .agent, &.{"aider"}),
};

pub const Program = struct { name: []const u8, icon: [:0]const u8, tile: Tile, programs: []const []const u8 };

fn entry(comptime name: []const u8, tile: Tile, programs: []const []const u8) Program {
    return .{ .name = name, .icon = "nom-program-" ++ name ++ "-symbolic", .tile = tile, .programs = programs };
}

/// The table's row for the first of `names` it knows, else the terminal's.
fn known(names: []const []const u8) usize {
    for (names) |name| if (rowOf(name)) |i| return i;
    return 0;
}

pub fn icon(names: []const []const u8) [:0]const u8 {
    return icons[known(names)].icon;
}

fn paneRow(f: ?*const store.Facts) usize {
    const held = f orelse return 0;
    const r = status.record(held) orelse return known(&.{ held.process, held.argv0 });
    return known(&.{ r.effective_app, r.app, held.process, held.argv0 });
}

pub fn paneIcon(f: ?*const store.Facts) [:0]const u8 {
    return icons[paneRow(f)].icon;
}

pub fn paneTile(f: ?*const store.Facts) Tile {
    return icons[paneRow(f)].tile;
}

fn rowOf(program: []const u8) ?usize {
    var base = program[0 .. std.mem.indexOfScalar(u8, program, ' ') orelse program.len];
    if (std.mem.lastIndexOfScalar(u8, base, '/')) |slash| base = base[slash + 1 ..];
    while (base.len != 0 and (std.ascii.isDigit(base[base.len - 1]) or base[base.len - 1] == '.')) base = base[0 .. base.len - 1];
    for (icons, 0..) |row, i| for (row.programs) |name| if (std.ascii.eqlIgnoreCase(name, base)) return i;
    return null;
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "a tab's title: its name, else the focused pane's title, else process and directory, else that pane's name, else the default" {
    var buf: Buf = undefined;
    const default = fixture.testWindow("Window abcdef12");
    var f: store.Facts = .{ .process = @constCast("zsh"), .cwd = @constCast("/home/a/src"), .home = @constCast("/home/a") };
    try testing.expectEqualStrings("zsh ~/src", tab(&default, &f, true, &buf));
    var dir_buf: Buf = undefined;
    const parts = tabParts(&default, &f, true, &buf, &dir_buf);
    try testing.expectEqualStrings("zsh", parts.name);
    try testing.expectEqualStrings("~/src", parts.dir);
    f.process = @constCast("");
    try testing.expectEqualStrings("~/src", tabParts(&default, &f, true, &buf, &dir_buf).name);
    try testing.expectEqualStrings("", tabParts(&default, &f, true, &buf, &dir_buf).dir);
    f.process = @constCast("zsh");
    f.pwd = @constCast("file://box/srv/www");
    try testing.expectEqualStrings("zsh /srv/www", tab(&default, &f, true, &buf));
    f.title = @constCast("vim notes.md");
    try testing.expectEqualStrings("vim notes.md", tab(&default, &f, true, &buf));
    f.title_owner = @constCast("zsh");
    try testing.expectEqualStrings("zsh /srv/www", tab(&default, &f, true, &buf));
    try testing.expectEqualStrings("vim notes.md", tab(&default, &f, false, &buf));
    f.title_owner = @constCast("nvim");
    try testing.expectEqualStrings("vim notes.md", tab(&default, &f, true, &buf));
    f.process = @constCast("nvim");
    f.title_owner = @constCast("");
    f.title = @constCast("");
    try testing.expectEqualStrings("Neovim /srv/www", tab(&default, &f, true, &buf));
    f.process = @constCast("zsh");
    f.title_owner = @constCast("nvim");
    f.title = @constCast("vim notes.md");
    // The focused pane's title beats its given name; rex's defaults are no name.
    var blocks = [_]api.Block{ .{ .block_id = api.testId(api.BlockId, 1), .label = "lane" }, .{ .block_id = api.testId(api.BlockId, 0xabcdef12), .label = "shell", .flavor = "com.superlogical.terminal.shell" } };
    const layers = [_]api.Layer{.{ .kind = "tiled", .blocks = &blocks }};
    var split = fixture.testWindow("Window abcdef12");
    split.layers = &layers;
    split.focused_block_id = blocks[1].block_id;
    try testing.expectEqualStrings("vim notes.md", tab(&split, &f, true, &buf));
    blocks[1].label = "Block abcdef12";
    try testing.expectEqualStrings("vim notes.md", tab(&split, &f, true, &buf));
    split.focused_block_id = blocks[0].block_id;
    try testing.expectEqualStrings("vim notes.md", tab(&split, &f, true, &buf));
    f.title = @constCast("");
    try testing.expectEqualStrings("zsh /srv/www", tab(&split, &f, true, &buf));
    try testing.expectEqualStrings("lane", tab(&split, &.{}, true, &buf));
    try testing.expectEqualStrings("lane", tab(&split, null, true, &buf));
    f.title = @constCast("vim notes.md");
    split.label = "editor";
    var pane_dir: Buf = undefined;
    try testing.expectEqualStrings("lane", reportParts(&split, &blocks[0], &f, true, &buf, &pane_dir).name);
    try testing.expectEqualStrings("vim notes.md", reportParts(&split, &blocks[1], &f, true, &buf, &pane_dir).name);
    try testing.expectEqualStrings("Block abcdef12", reportParts(&split, &blocks[1], null, true, &buf, &pane_dir).name);
    const alone = [_]api.Layer{.{ .kind = "tiled", .blocks = blocks[1..] }};
    split.layers = &alone;
    try testing.expectEqualStrings("editor", reportParts(&split, &blocks[1], &f, true, &buf, &pane_dir).name);
    try testing.expectEqualStrings("Window abcdef12", tab(&default, null, true, &buf));
}

test "a pane's title: the name given it alone, else its terminal's title alone, else its program and directory, else its label; a program's icon" {
    var buf: Buf = undefined;
    var dir_buf: Buf = undefined;
    var b: api.Block = .{ .block_id = api.testId(api.BlockId, 0xabcdef12), .label = "shell", .flavor = "com.superlogical.terminal.shell" };
    try testing.expectEqualStrings("shell", pane(&b, null, true, &buf, &dir_buf).name);
    var f: store.Facts = .{ .process = @constCast("ssh"), .cwd = @constCast("/home/a/src"), .home = @constCast("/home/a"), .title = @constCast("deploy"), .title_owner = @constCast("bash") };
    const program = pane(&b, &f, true, &buf, &dir_buf);
    try testing.expectEqualStrings("ssh", program.name);
    try testing.expectEqualStrings("~/src", program.dir);
    const titled = pane(&b, &f, false, &buf, &dir_buf);
    try testing.expectEqualStrings("deploy", titled.name);
    try testing.expectEqualStrings("", titled.dir);
    b.label = "lane";
    const given = pane(&b, &f, true, &buf, &dir_buf);
    try testing.expectEqualStrings("lane", given.name);
    try testing.expectEqualStrings("", given.dir);
    try testing.expectEqualStrings("lane", pane(&b, &f, false, &buf, &dir_buf).name);
    b.label = "shell";
    const nvim = pane(&b, &.{ .process = @constCast("nvim"), .cwd = @constCast("/srv/www") }, true, &buf, &dir_buf);
    try testing.expectEqualStrings("Neovim", nvim.name);
    try testing.expectEqualStrings("/srv/www", nvim.dir);
    const bare = pane(&b, &.{ .cwd = @constCast("/srv/www") }, true, &buf, &dir_buf);
    try testing.expectEqualStrings("shell", bare.name);
    try testing.expectEqualStrings("", bare.dir);
    const Case = struct { argv0: []const u8 = "", process: []const u8, want: []const u8 };
    const cases = [_]Case{
        .{ .process = "ssh", .want = "nom-program-remote-symbolic" },
        .{ .process = "/usr/bin/python3.12", .want = "nom-program-python-symbolic" },
        .{ .process = "unknown", .want = "nom-program-shell-symbolic" },
        .{ .argv0 = "-zsh", .process = "zsh", .want = "nom-program-shell-symbolic" },
        .{ .argv0 = "python3", .process = "job.py", .want = "nom-program-python-symbolic" },
        .{ .argv0 = "node", .process = "node", .want = "nom-program-node-symbolic" },
        .{ .argv0 = "npm run s", .process = "npm run s", .want = "nom-program-npm-symbolic" },
        .{ .process = "cargo", .want = "nom-program-rust-symbolic" },
        .{ .process = "go", .want = "nom-program-go-symbolic" },
        .{ .process = "zig", .want = "nom-program-zig-symbolic" },
        .{ .process = "ruby", .want = "nom-program-ruby-symbolic" },
        .{ .process = "terraform", .want = "nom-program-terraform-symbolic" },
        .{ .process = "make", .want = "nom-program-build-symbolic" },
        .{ .process = "just", .want = "nom-program-build-symbolic" },
        .{ .argv0 = "pi", .process = "pi", .want = "nom-program-pi-symbolic" },
        .{ .argv0 = "pip", .process = "pip", .want = "nom-program-shell-symbolic" },
        .{ .process = "ping", .want = "nom-program-shell-symbolic" },
        .{ .process = "claude", .want = "nom-program-claude-symbolic" },
        .{ .process = "codex", .want = "nom-program-codex-symbolic" },
        .{ .argv0 = "vim", .process = "vim", .want = "nom-program-vim-symbolic" },
        .{ .process = "vi", .want = "nom-program-vim-symbolic" },
        .{ .process = "nvim", .want = "nom-program-neovim-symbolic" },
        .{ .process = "emacs", .want = "nom-program-editor-symbolic" },
        .{ .argv0 = "python3", .process = "aider", .want = "nom-program-agent-symbolic" },
        .{ .argv0 = "python3", .process = "ranger", .want = "nom-program-files-symbolic" },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const p: store.Facts = .{ .argv0 = @constCast(case.argv0), .process = @constCast(case.process) };
        try testing.expectEqualStrings(case.want, paneIcon(&p));
    }
    try testing.expectEqualStrings("nom-program-shell-symbolic", paneIcon(null));
    defer f.status.deinit(testing.allocator);
    try f.status.append(testing.allocator, .{ .id = @constCast(""), .state = .working, .effective_app = @constCast("claude") });
    f.process = @constCast("node");
    try testing.expectEqualStrings("nom-program-claude-symbolic", paneIcon(&f));
    f.status.items[0].effective_app = @constCast("deploy-bot");
    f.status.items[0].app = @constCast("terraform");
    f.process = @constCast("htop");
    try testing.expectEqualStrings("nom-program-terraform-symbolic", paneIcon(&f));
    f.status.items[0].app = @constCast("");
    f.process = @constCast("ssh");
    try testing.expectEqualStrings("nom-program-remote-symbolic", paneIcon(&f));
    try testing.expectEqual(Tile.remote, paneTile(&f));
    f.status.items[0].effective_app = @constCast("claude");
    f.process = @constCast("node");
    try testing.expectEqual(Tile.agent, paneTile(&f));
    try testing.expectEqual(Tile.terminal, paneTile(null));
}

test "Use Color for Tab Icons and Shell Icon Theme: which tile each icon is drawn on" {
    const Case = struct { color: config.IconColor, shells: config.ShellIcons = .default, tile: Tile, first: bool, shown: bool, want: Tile };
    const cases = [_]Case{
        .{ .color = .always, .tile = .agent, .first = false, .shown = false, .want = .agent },
        .{ .color = .always, .tile = .terminal, .first = false, .shown = false, .want = .terminal },
        .{ .color = .always, .shells = .theme, .tile = .terminal, .first = true, .shown = true, .want = .theme },
        .{ .color = .always, .shells = .accent, .tile = .terminal, .first = true, .shown = true, .want = .accent },
        // Shell Icon Theme touches shells only.
        .{ .color = .always, .shells = .accent, .tile = .editor, .first = true, .shown = true, .want = .editor },
        .{ .color = .active_panes, .tile = .editor, .first = true, .shown = false, .want = .editor },
        .{ .color = .active_panes, .tile = .editor, .first = false, .shown = true, .want = .grey },
        .{ .color = .active_tabs, .tile = .editor, .first = false, .shown = true, .want = .editor },
        .{ .color = .active_tabs, .tile = .editor, .first = true, .shown = false, .want = .grey },
        // An icon the colour setting greys stays grey, a shell's too.
        .{ .color = .never, .shells = .accent, .tile = .terminal, .first = true, .shown = true, .want = .grey },
        .{ .color = .active_tabs, .shells = .accent, .tile = .terminal, .first = true, .shown = false, .want = .grey },
        .{ .color = .never, .tile = .agent, .first = true, .shown = true, .want = .grey },
    };
    for (cases) |case| try testing.expectEqual(case.want, tileFor(case.tile, .{ .icon_color = case.color, .shell_icons = case.shells }, case.first, case.shown));
}
