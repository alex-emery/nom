//! The desk's config file, config.toml: its tables and keys, a load that skips a bad line and says why, the held load a person's act edits at once with the writes it owes, and what a reload changes, with the sidebar's text size and Preserve Width, and what closing asks and how long it can be undone.
const std = @import("std");
const Theme = @import("theme.zig").Theme;
const themes = @import("themes.zig");
const kept_mod = @import("kept.zig");
const CursorShape = @import("../term/model.zig").CursorShape;
const Position = @import("toasts.zig").Position;
const os = @import("../os.zig");
const meta = @import("../meta.zig");
const endpoint = @import("../rex/endpoint.zig");
const fixture = @import("fixture.zig");

pub const MetricChange = union(enum) {
    pixels: i16,
    percent: i16,

    pub const expected = "from -10 to +50 pixels, or from -50% to +200%";

    /// `+2`, `-1` or `20%`; a zero is no change.
    pub fn parse(p: *Parser) error{Bad}!?MetricChange {
        const held = scan(p.source[p.pos..]) catch return error.Bad;
        p.pos += held.taken;
        return held.change;
    }

    pub fn format(self: MetricChange, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .pixels => |n| try w.print("{s}{d}", .{ if (n > 0) "+" else "", n }),
            .percent => |n| try w.print("{d}%", .{n}),
        }
    }
};

pub const min_metric_pixels: i16 = -10;
pub const max_metric_pixels: i16 = 50;

pub const min_metric_percent: i16 = -50;
pub const max_metric_percent: i16 = 200;

fn scan(text: []const u8) error{InvalidMetricChange}!Scan {
    var pos: usize = 0;
    const start = pos;
    if (std.mem.startsWith(u8, text[pos..], "-")) pos += "-".len;
    if (std.mem.startsWith(u8, text[pos..], "+")) pos += "+".len;
    const digits = pos;
    while (pos < text.len and std.ascii.isDigit(text[pos])) pos += 1;
    const digits_count = pos - digits;
    const percent = std.mem.startsWith(u8, text[pos..], "%");
    if (percent) pos += "%".len;
    if (digits_count == 0) return error.InvalidMetricChange;
    const text_end = if (percent) pos - 1 else pos;
    const value = std.fmt.parseInt(i32, text[start..text_end], 10) catch return error.InvalidMetricChange;
    if (value == 0) return .{ .taken = pos, .change = null };
    if (percent) {
        if (value < min_metric_percent or value > max_metric_percent) return error.InvalidMetricChange;
        return .{ .taken = pos, .change = .{ .percent = @intCast(value) } };
    }
    if (value < min_metric_pixels or value > max_metric_pixels) return error.InvalidMetricChange;
    return .{ .taken = pos, .change = .{ .pixels = @intCast(value) } };
}

const Scan = struct {
    taken: usize,
    change: ?MetricChange,
};
pub const max_config_bytes: usize = 64 * 1024;
pub const max_theme_bytes: usize = 64 * 1024;

pub const Scheme = enum { auto, light, dark };

pub const BoldItalic = enum { all, bold, italic, none };

pub const BlinkSpeed = enum { off, slow, normal, fast, custom };

pub const CursorShader = enum { off, stretch, glow, sparks };

pub const BoldBright = enum {
    off,
    always,
    light,
    dark,

    pub fn on(self: BoldBright, light_theme: bool) bool {
        return switch (self) {
            .off => false,
            .always => true,
            .light => light_theme,
            .dark => !light_theme,
        };
    }
};

/// A font size in points, in steps of 0.5 from 4 to 96, held in half points.
pub const Points = struct {
    halves: u16 = 24,

    pub const min = 8;
    pub const max = 192;
    pub const expected = "a number of points from 4 to 96 in steps of 0.5";

    pub fn parse(p: *Parser) error{Bad}!Points {
        return .{ .halves = try parseSteps(p, 2, min, max) };
    }

    pub fn format(self: Points, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d}", .{inUnits(self.halves, 2)});
    }
};

pub const Thickness = struct {
    quarters: u16 = 4,

    pub const min = 2;
    pub const max = 12;
    pub const expected = "a number of pixels from 0.5 to 3 in steps of 0.25";

    pub fn nearest(value: f64) Thickness {
        return .{ .quarters = @intFromFloat(@round(std.math.clamp(4 * value, min, max))) };
    }

    pub fn px(self: Thickness) f64 {
        return inUnits(self.quarters, 4);
    }

    pub fn parse(p: *Parser) error{Bad}!Thickness {
        return .{ .quarters = try parseSteps(p, 4, min, max) };
    }

    pub fn format(self: Thickness, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d}", .{self.px()});
    }
};

fn parseSteps(p: *Parser, per_unit: f64, min: f64, max: f64) error{Bad}!u16 {
    const start = p.pos;
    while (p.pos < p.source.len and (std.ascii.isDigit(p.source[p.pos]) or p.source[p.pos] == '.')) p.pos += 1;
    const steps = per_unit * (std.fmt.parseFloat(f64, p.source[start..p.pos]) catch return error.Bad);
    if (steps != @round(steps) or steps < min or steps > max) return error.Bad;
    return @intFromFloat(steps);
}

fn inUnits(steps: u16, per_unit: f64) f64 {
    return @as(f64, @floatFromInt(steps)) / per_unit;
}

pub const Font = struct {
    family: []const [:0]const u8 = &.{"monospace"},
    size: Points = .{},
    line_height: ?MetricChange = null,
    char_spacing: ?MetricChange = null,
    style: ?[]const u8 = null,
    weight: ?u16 = null,
    bold_italic: BoldItalic = .all,
    synthesize: bool = true,
    smoothing: bool = true,
    ligatures: bool = true,

    pub const ranges = .{ .weight = .{ 1, 1000 } };
    pub const max_len = .{ .style = 64 };
};

pub const CursorOptions = struct {
    style: CursorShape = .block,
    blink: BlinkSpeed = .normal,
    blink_interval_ms: u32 = 500,
    thickness: Thickness = .{},
    rounded: bool = false,
    smooth: bool = false,
    force_style: bool = false,
    shader: CursorShader = .off,

    pub const ranges = .{ .blink_interval_ms = .{ 100, 5000 } };
};

pub const ColorsOptions = struct {
    improve_contrast: bool = true,
    force_palette: bool = false,
    bold_bright: BoldBright = .off,
};

/// Each appearance's theme: a name, from the person's themes directory and then the
/// built-in ones, or a path with a slash, relative to the config directory
/// unless absolute; null is Rex.app's default. The extended palette is
/// colours 16-255 generated from the theme.
pub const Themes = struct {
    light: ?[]const u8 = null,
    dark: ?[]const u8 = null,
    light_extended: bool = true,
    dark_extended: bool = true,
};

/// How panes and the sidebar move: Snappy (150 ms), Natural (300 ms) or
/// Off; GTK's own animations off means Off.
pub const Animation = enum {
    snappy,
    natural,
    off,

    /// A revealer's duration in milliseconds. The toolkit's own animations
    /// off, as GNOME's Reduce Animation sets them, is Off.
    pub fn ms(self: Animation, system: bool) u32 {
        if (!system) return 0;
        return switch (self) {
            .snappy => 150,
            .natural => 300,
            .off => 0,
        };
    }
};

pub const Appearance = struct {
    scheme: Scheme = .auto,
    animation: Animation = .snappy,
    /// Tint with theme: the chrome takes the theme's colours.
    tint: bool = true,
};

/// Fill with program colors: never, while the alternate screen shows, or always.
pub const Fill = enum { off, automatic, always };

pub const Anchor = enum { top, bottom };

/// Rex.app's Interface › Panes › Padding, and Terminal Anchoring.
pub const WindowOptions = struct {
    /// Minimum size, in logical pixels: left and right of the text, and below it.
    padding_x: u16 = 10,
    padding_y: u16 = 6,
    fill: Fill = .automatic,
    /// Include pane header: it takes the program's colour while the padding fills.
    fill_header: bool = true,
    /// Pins the text to the top or the bottom of the pane.
    anchor: Anchor = .top,

    pub const ranges = .{ .padding_x = .{ 0, 32767 }, .padding_y = .{ 0, 32767 } };
};

/// Where a program status state shows: on tab rows, in system
/// notifications, in the badge, and as a sound.
pub const Where = enum { tabs, notifications, badge, sound };

/// One state's switches, written as a list: `blocked = ["tabs", "badge"]`.
/// An empty list switches the state off everywhere.
pub const Switches = struct {
    set: std.EnumSet(Where) = .empty,

    pub const all: Switches = .{ .set = .full };
    pub const expected = "a list of \"tabs\", \"notifications\", \"badge\" and \"sound\"";

    pub fn has(self: Switches, w: Where) bool {
        return self.set.contains(w);
    }

    pub fn parse(p: *Parser) error{Bad}!Switches {
        var out: Switches = .{};
        if (!p.take("[")) return error.Bad;
        p.space();
        while (!p.take("]")) {
            if (!p.take("\"")) return error.Bad;
            const word = p.word();
            if (!p.take("\"")) return error.Bad;
            out.set.insert(std.meta.stringToEnum(Where, word) orelse return error.Bad);
            p.space();
            if (p.take("]")) break;
            if (!p.take(",")) return error.Bad;
            p.space();
        }
        return out;
    }

    pub fn format(self: Switches, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll("[");
        var first = true;
        var it = self.set.iterator();
        while (it.next()) |where| {
            try w.print("{s}\"{t}\"", .{ if (first) "" else ", ", where });
            first = false;
        }
        try w.writeAll("]");
    }
};

/// Rex.app's Notifications › Program Activity and System Notifications.
pub const NotificationOptions = struct {
    /// Show Activity in Tabs.
    tabs: bool = true,
    /// System notifications for program status, while nom is in the background.
    system: bool = true,
    badge: bool = true,
    /// Play a sound for a state whose list has "sound".
    sounds: bool = true,
    /// Sound Volume, 0 to 100.
    volume: u7 = 75,
    /// Animate Blocked Tabs: a blocked or failed row's icon hops and its message scrolls.
    animate: bool = true,
    /// A program's own notifications (OSC 9 and 777).
    terminal: bool = true,
    /// Include Idle Processes in Activity.
    idle: bool = true,
    /// At most one notification per block in this many ms.
    throttle_ms: u32 = 5000,
    working: Switches = .{ .set = .initOne(.tabs) },
    blocked: Switches = .all,
    @"error": Switches = .all,
    done: Switches = .all,
    /// Where toasts sit in the window, the Notification Position.
    position: Position = .bottom_right,

    pub const ranges = .{ .throttle_ms = .{ 100, 60000 }, .volume = .{ 0, 100 } };
};

pub const TextSize = enum {
    system,
    @"11",
    @"12",
    @"13",
    @"14",
    @"15",
    @"16",
    @"17",
    @"18",
    @"19",
    @"20",

    pub fn px(self: TextSize) u8 {
        return if (self == .system) 0 else @as(u8, @backingInt(self)) + 10;
    }
};

/// Toolbar Behavior for the sidebar's title row, and Pane
/// Header Behavior for each pane's header: always there, shown while
/// the pointer is at the window's or the pane's top, or hidden until Reveal
/// Toolbar or Reveal Pane Header.
pub const TitleRow = enum { always, hover, hidden };

pub const ToolbarLayout = enum { above, left };

/// Use Color for Tab Icons: "active-panes" colours each tab's focused pane
/// icon, "active-tabs" the shown tab's icons.
pub const IconColor = enum { always, active_panes, active_tabs, never };

/// Shell Icon Theme: a shell's own tile, the theme's colours, or the accent.
pub const ShellIcons = enum { default, theme, accent };

/// Rex.app's Interface › Customize tabs, and the sidebar's size.
pub const SidebarOptions = struct {
    /// Show tab icons: how many of its panes' icons a tab row shows.
    tab_icons: u2 = 3,
    text_size: TextSize = .system,
    /// Preserve Width When Resizing Sidebar: showing or hiding the
    /// sidebar keeps the window's width; off, the window grows and shrinks
    /// by the sidebar's width.
    preserve_width: bool = true,
    icon_color: IconColor = .always,
    shell_icons: ShellIcons = .default,
    layout: ToolbarLayout = .left,
    title_row: TitleRow = .always,
    /// Show Back and Forward Buttons: the header's slot.
    back_forward_buttons: bool = false,
};

/// Rex.app's Interface › Titles.
pub const TitlesOptions = struct {
    /// Show the running program and its directory instead of titles that
    /// shells set.
    prefer_generated: bool = true,
};

pub const ConfirmClose = enum { automatic, always, never };

pub const UndoTime = enum {
    off,
    @"10s",
    @"30s",
    @"1m",
    @"2m",
    @"5m",
    @"10m",

    pub fn secs(self: UndoTime) u32 {
        return switch (self) {
            .off => 0,
            .@"10s" => 10,
            .@"30s" => 30,
            .@"1m" => 60,
            .@"2m" => 120,
            .@"5m" => 300,
            .@"10m" => 600,
        };
    }
};

pub const ClosingOptions = struct {
    confirm: ConfirmClose = .automatic,
    time_limit: UndoTime = .@"1m",
};

/// Links that open apps: Ask First, Always or Never.
pub const OpenApps = enum { ask, always, never };

/// Settings › Terminal › Links. Web, mail and file links open directly.
pub const LinksOptions = struct {
    open_apps: OpenApps = .ask,
};

pub const TerminalOptions = struct {
    default_folder: []const u8 = "~",
    startup_command: ?[]const [:0]const u8 = null,
};

pub const SshOptions = struct {
    agent_socket: []const u8 = "",

    pub const max_len = .{ .agent_socket = endpoint.max_socket_path_bytes - 1 };
};

pub const SelectionColor = struct {
    rgb: ?u24 = null,

    pub const expected = "\"theme\" or a colour \"#RRGGBB\"";

    pub fn parse(p: *Parser) error{Bad}!SelectionColor {
        if (p.take("\"theme\"")) return .{};
        if (!p.take("\"#") or p.pos + 7 > p.source.len or p.source[p.pos + 6] != '"') return error.Bad;
        const hex = p.source[p.pos..][0..6];
        for (hex) |ch| if (!std.ascii.isHex(ch)) return error.Bad;
        p.pos += 7;
        return .{ .rgb = std.fmt.parseUnsigned(u24, hex, 16) catch unreachable };
    }

    pub fn format(self: SelectionColor, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.rgb) |rgb| try w.print("\"#{x:0>6}\"", .{rgb}) else try w.writeAll("\"theme\"");
    }
};

/// Rex.app's Settings › Terminal › Selection.
pub const SelectionOptions = struct {
    foreground: SelectionColor = .{},
    background: SelectionColor = .{},
    rounded: bool = true,
    copy_on_select: bool = false,
    /// Play animation on copy: the shine.
    animate: bool = true,
};

/// Rex.app's Settings › Terminal › Integrated Path Browser.
pub const InsertPathOptions = struct {
    /// Show recently used paths: the paths chosen come first in Insert Path.
    recent: bool = true,
};

/// Rex.app's Settings › Terminal › Keyboard.
pub const KeyboardOptions = struct {
    /// Show the keys that can come next after a sequence's first key.
    sequence_hints: bool = true,
    /// Ctrl+J and Ctrl+K move the highlight in the palette and pickers.
    vim_motions: bool = true,
};

pub const ResizingOptions = struct {
    smooth: bool = true,
};

/// Fade Inactive Panes: an unfocused pane's surface (its header's title
/// and icon), its content (the terminal), both or neither.
pub const Fade = enum { off, surface, content, both };

/// Pane Style: separate rounded surfaces with gaps, or panes edge to edge
/// divided by 1 px lines.
pub const PaneStyle = enum { comfortable, compact };

/// The highlight's colour: the accent, the terminal's text colour, or one
/// of the terminal's sixteen palette colours by its index.
pub const HighlightColor = enum { accent, text, @"0", @"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"10", @"11", @"12", @"13", @"14", @"15" };

/// The corner of a tab where minimized floating windows line up.
pub const Corner = enum { bottom_right, bottom_left, top_right, top_left };

/// Rex.app's Settings › Interface › Panes, Splits & Focus, Active Pane
/// and Floating Windows.
pub const PanesOptions = struct {
    /// Evenly resize a tab's panes when one opens or closes, keeping
    /// dividers you drag.
    autobalance: bool = true,
    fade: Fade = .both,
    /// Fades every pane, as fade says, while the window isn't in front.
    fade_inactive_window: bool = true,
    /// Highlight Active Pane Edges.
    highlight: bool = false,
    highlight_color: HighlightColor = .accent,
    /// How strongly the highlight draws, in percent.
    highlight_opacity: u8 = 100,
    header: TitleRow = .always,
    style: PaneStyle = .comfortable,
    /// Focus a pane by moving the pointer over it.
    focus_follows_mouse: bool = false,
    minimized_corner: Corner = .bottom_right,

    pub const ranges = .{ .highlight_opacity = .{ 0, 100 } };
};

/// config.toml's shape. A field that is a struct is a table, `[font]`; any
/// other is a top-level key. A key is its field's name with _ written -,
/// and so is an enum's value; key_names keeps a key spelled otherwise.
pub const Config = struct {
    /// Lets other clients perform the desk's actions (rex do, agents).
    remote_control: bool = true,
    /// The client label rex shows for this desk, such as studio; none when unset.
    label: []const u8 = "",
    font: Font = .{},
    cursor: CursorOptions = .{},
    colors: ColorsOptions = .{},
    theme: Themes = .{},
    appearance: Appearance = .{},
    window: WindowOptions = .{},
    notifications: NotificationOptions = .{},
    links: LinksOptions = .{},
    terminal: TerminalOptions = .{},
    keyboard: KeyboardOptions = .{},
    resizing: ResizingOptions = .{},
    selection: SelectionOptions = .{},
    insert_path: InsertPathOptions = .{},
    panes: PanesOptions = .{},
    sidebar: SidebarOptions = .{},
    titles: TitlesOptions = .{},
    ssh: SshOptions = .{},
    closing: ClosingOptions = .{},

    pub const key_names = .{ .remote_control = "remote_control" };
    /// rex's bound on a client label.
    pub const max_len = .{ .label = 64 };
};

/// A line that was skipped, from 1; line 0 is the file as a whole.
pub const Problem = struct { line: u32, message: []const u8 };

/// One load of config.toml and the theme files it names, in one arena.
pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    config: Config = .{},
    /// What each appearance shows: the theme the config names, or nom's
    /// default, with its extended palette on or off.
    light: Theme = .{},
    dark: Theme = .{},
    problems: std.ArrayList(Problem) = .empty,
    /// Of config.toml's bytes and link target, the person's themes and the
    /// theme files read: an equal hash is no change.
    hash: u64 = 0,
    /// The text that was parsed.
    source: []const u8 = "",
    /// config.toml's text as nom last knew the file to hold it, read or
    /// written: what an unreadable file keeps, never a change not landed.
    disk: []const u8 = "",
    /// config.toml's link target, which a change writes.
    target: [:0]const u8 = "",
    /// Why config.toml couldn't be read: a change refuses while it is set.
    unreadable: ?[]const u8 = null,
    /// The person's themes directory, as read; at startup, only the themes
    /// the slots name (`startup`).
    themes: []const themes.File = &.{},
    /// Whether `themes` lists the whole directory.
    listed: bool = true,
    /// The theme files named by a path, as read or looked for: a missing
    /// one's fault is FileNotFound.
    paths: std.ArrayList(themes.File) = .empty,

    pub fn deinit(self: *Loaded) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn theme(self: *const Loaded, dark: bool) Theme {
        return if (dark) self.dark else self.light;
    }

    fn add(self: *Loaded, line: u32, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!void {
        const mem = self.arena.allocator();
        try self.problems.append(mem, .{ .line = line, .message = try std.fmt.allocPrint(mem, fmt, args) });
    }

    /// Takes each appearance's theme: the named one, found by its path, in
    /// the person's themes directory, then the built-in ones; or the
    /// default. A theme that can't be found or read is a problem on its
    /// line, and that appearance takes the default.
    fn resolveThemes(self: *Loaded, dir: ?[]const u8, lines: [slots]u32, hash: ?*std.hash.Wyhash, held: ?*const Loaded) error{OutOfMemory}!void {
        inline for (.{ "light", "dark" }) |side| {
            const default = themes.builtinNamed(themes.defaultName(comptime std.mem.eql(u8, side, "light"))).?;
            const found = if (@field(self.config.theme, side)) |name| try self.find(dir, name, lines[comptime slotOf("theme", side)], hash, held) orelse default else default;
            @field(self, side) = found.extended(@field(self.config.theme, side ++ "_extended"));
        }
    }

    fn find(self: *Loaded, dir: ?[]const u8, name: []const u8, at: u32, hash: ?*std.hash.Wyhash, held: ?*const Loaded) error{OutOfMemory}!?Theme {
        const mem = self.arena.allocator();
        const named = !themes.isPath(name);
        const root = dir orelse return if (named) themes.builtinNamed(name) orelse try self.missing(name, at, named) else null;
        const path = try if (!named and std.fs.path.isAbsolute(name)) mem.dupeSentinel(u8, name, 0) else if (named) std.fs.path.joinZ(mem, &.{ root, themes.dir_name, name }) else std.fs.path.joinZ(mem, &.{ root, name });
        const text = self.textOf(if (named) name else null, path, held) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.FileNotFound => themes.builtinNamed(name) orelse try self.missing(name, at, named),
            else => null: {
                try self.add(at, "theme file \"{s}\" can't be read: {s}", .{ name, why(err) });
                break :null null;
            },
        };
        if (hash) |h| if (!named) h.update(text);
        var fault: Theme.Fault = .{};
        return Theme.parseAt(text, &fault) catch |err| bad: {
            switch (err) {
                error.InvalidThemeColor => try self.add(at, "theme file \"{s}\" line {d}: \"{s}\" is not a colour", .{ name, fault.line, fault.text }),
                error.InvalidPaletteIndex => try self.add(at, "theme file \"{s}\" line {d}: \"{s}\" is not a palette index from 0 to 255", .{ name, fault.line, fault.text }),
                else => try self.add(at, "theme file \"{s}\" line {d}: \"{s}\" is not name = value", .{ name, fault.line, fault.text }),
            }
            break :bad null;
        };
    }

    /// A theme file's text: a named one from the themes directory as read,
    /// or at startup from the disk, held in `themes`; one named by a path
    /// from what `held` read, or else from the disk.
    fn textOf(self: *Loaded, name: ?[]const u8, path: [:0]const u8, held: ?*const Loaded) anyerror![]const u8 {
        const mem = self.arena.allocator();
        if (name) |n| {
            for (self.themes) |f| if (std.mem.eql(u8, f.name, n)) return f.fault orelse f.text;
            if (self.listed) return error.FileNotFound;
            const file = try readTheme(mem, n, path);
            if (file.fault) |err| if (err == error.FileNotFound) return err;
            const list = try mem.alloc(themes.File, self.themes.len + 1);
            @memcpy(list[0..self.themes.len], self.themes);
            list[self.themes.len] = file;
            self.themes = list;
            return file.fault orelse file.text;
        }
        var file: themes.File = .{ .name = path };
        if (held) |h| {
            const was = for (h.paths.items) |f| {
                if (std.mem.eql(u8, f.name, path)) break f;
            } else return error.FileNotFound;
            file.text = try mem.dupe(u8, was.text);
            file.fault = was.fault;
        } else file = try readTheme(mem, path, path);
        try self.paths.append(mem, file);
        return file.fault orelse file.text;
    }

    /// Parses source over the defaults and resolves the themes, from the
    /// themes directory as read and the paths read now or by `held`; the
    /// hash covers what was read, so the same files hash the same either way.
    fn assemble(self: *Loaded, dir: []const u8, source: []const u8, held: ?*const Loaded) error{OutOfMemory}!void {
        var hash = std.hash.Wyhash.init(0);
        hash.update(source);
        hash.update("\x00");
        hash.update(self.target);
        const lines = (try self.read(source)).seen;
        if (self.unreadable) |reason| {
            hash.update("\x00unreadable");
            try self.add(0, "config.toml can't be read: {s}", .{reason});
            std.mem.rotate(Problem, self.problems.items, self.problems.items.len - 1);
        }
        for (self.themes) |file| {
            hash.update(file.name);
            hash.update(if (file.fault) |err| @errorName(err) else file.text);
            hash.update("\x00");
        }
        try self.resolveThemes(dir, lines, &hash, held);
        self.hash = hash.final();
    }

    fn missing(self: *Loaded, name: []const u8, at: u32, named: bool) error{OutOfMemory}!?Theme {
        if (named) try self.add(at, "theme \"{s}\" was not found", .{name}) else try self.add(at, "theme file \"{s}\" was not found", .{name});
        return null;
    }

    /// Parses source into config, skipping each line that doesn't parse;
    /// returns where each key and table sits.
    fn read(self: *Loaded, source: []const u8) error{OutOfMemory}!Reader {
        self.source = try self.arena.allocator().dupe(u8, source);
        var r: Reader = .{ .p = .{ .source = self.source }, .out = self };
        const p = &r.p;
        while (true) {
            p.space();
            if (p.pos == p.source.len) break;
            const start = p.pos;
            r.statement() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Skip => {},
            };
            // On to the line after the statement's, or to the line a list
            // that never closed stopped at.
            if (p.pos >= p.source.len) {
                r.record(p.source.len);
                break;
            }
            const line_start = if (std.mem.lastIndexOfScalar(u8, p.source[0..p.pos], '\n')) |nl| nl + 1 else 0;
            const next = if (line_start > start) line_start else if (std.mem.indexOfScalarPos(u8, p.source, start, '\n')) |nl| nl + 1 else p.source.len;
            r.record(next);
            p.pos = next;
        }
        return r;
    }
};

/// The defaults with source's lines over them; no theme file is read.
pub fn parse(a: std.mem.Allocator, source: []const u8) error{OutOfMemory}!Loaded {
    var out: Loaded = .{ .arena = .init(a) };
    errdefer out.arena.deinit();
    const read = try out.read(source);
    try out.resolveThemes(null, read.seen, null, null);
    out.hash = std.hash.Wyhash.hash(0, source);
    return out;
}

/// Reads dir/config.toml through its link, the person's themes and the
/// theme files it names. A bad line or theme is a problem and the rest
/// loads; a missing file is the defaults; an unreadable one keeps `kept`,
/// the text the file last held, and says why.
pub fn load(a: std.mem.Allocator, dir: []const u8, kept: []const u8) error{OutOfMemory}!Loaded {
    return loadWith(a, dir, kept, true);
}

/// The startup load, before the first frame: config.toml and the themes
/// its slots name, not the whole themes directory, which the first load
/// after it lists.
pub fn startup(a: std.mem.Allocator, dir: []const u8) error{OutOfMemory}!Loaded {
    return loadWith(a, dir, "", false);
}

fn loadWith(a: std.mem.Allocator, dir: []const u8, kept: []const u8, listed: bool) error{OutOfMemory}!Loaded {
    var out: Loaded = .{ .arena = .init(a), .listed = listed };
    errdefer out.arena.deinit();
    const mem = out.arena.allocator();
    const path = try std.fs.path.joinZ(mem, &.{ dir, "config.toml" });
    out.target = if (std.Io.Dir.cwd().realPathFileAlloc(os.io(), path, mem)) |real| try mem.dupeSentinel(u8, real, 0) else |_| path;
    const source = readFile(mem, path, max_config_bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => "",
        else => unreadable: {
            out.unreadable = why(err);
            break :unreadable kept;
        },
    };
    if (listed) out.themes = try themes.readDir(mem, dir);
    try out.assemble(dir, source, null);
    out.disk = out.source;
    return out;
}

/// The load that follows `held` once nom's own writes land: a new text, a
/// new themes list, or both, from what is held, reading nothing. It hashes
/// as `load` would read the same files.
pub fn edited(a: std.mem.Allocator, dir: []const u8, held: *const Loaded, source: ?[]const u8, files: ?[]const themes.File) error{OutOfMemory}!Loaded {
    var out: Loaded = .{ .arena = .init(a) };
    errdefer out.arena.deinit();
    const mem = out.arena.allocator();
    out.target = try mem.dupeSentinel(u8, held.target, 0);
    out.disk = try mem.dupe(u8, held.disk);
    if (source == null) if (held.unreadable) |reason| {
        out.unreadable = try mem.dupe(u8, reason);
    };
    const copies = try mem.alloc(themes.File, (files orelse held.themes).len);
    for (files orelse held.themes, copies) |file, *copy| copy.* = .{ .name = try mem.dupe(u8, file.name), .text = try mem.dupe(u8, file.text), .fault = file.fault };
    std.mem.sort(themes.File, copies, {}, themes.fileBefore);
    out.themes = copies;
    try out.assemble(dir, source orelse held.source, held);
    return out;
}

/// Why a change is refused without a config directory.
pub const no_dir = "nom has no config directory: HOME is not set.";

/// One person's act on the config family, as desk decides it: its writes,
/// in order, and the text and themes held once they land; or why it is
/// refused.
pub const Act = struct {
    writes: []const kept_mod.Put = &.{},
    text: ?[]const u8 = null,
    files: ?[]const themes.File = null,
    refused: ?[]const u8 = null,
};

/// A setting's act: config.toml's text with the setting's line made, from
/// what is held. Refused without a config directory, or while the file
/// couldn't be read: an unreadable file is never taken for empty and
/// written over.
pub fn settingAct(a: std.mem.Allocator, held: *const Loaded, dir: ?[]const u8, text: []const u8) error{OutOfMemory}!Act {
    if (dir == null) return .{ .refused = no_dir };
    if (held.unreadable) |why_not| return .{ .refused = why_not };
    return .{ .writes = try a.dupe(kept_mod.Put, &.{.{ .kind = .config, .path = held.target, .bytes = text }}), .text = text };
}

/// A change to the person's themes, as one act: a theme file written under
/// `name`, and the file `delete` names deleted.
pub const ThemeChange = struct {
    name: ?[]const u8 = null,
    text: []const u8 = "",
    /// What a failed write of `name` says it was.
    kind: kept_mod.Kind = .theme,
    /// Each slot that named it names `name` instead, or its default.
    delete: ?[]const u8 = null,
    /// `name` selected for the Light slot, or the Dark.
    light: ?bool = null,
};

/// A theme change's act: the theme file written, then the one deleted,
/// then config.toml when a slot changes; the themes held after it. Refused
/// without a config directory, or when a slot changes while config.toml
/// couldn't be read.
pub fn themeAct(a: std.mem.Allocator, held: *const Loaded, dir: ?[]const u8, change: ThemeChange) error{OutOfMemory}!Act {
    const root = dir orelse return .{ .refused = no_dir };
    var writes: std.ArrayList(kept_mod.Put) = .empty;
    var files: std.ArrayList(themes.File) = .empty;
    const deleted = if (change.delete) |old| if (change.name != null and std.mem.eql(u8, old, change.name.?)) null else old else null;
    for (held.themes) |file| {
        const gone = deleted != null and std.mem.eql(u8, file.name, deleted.?);
        if (!gone and !(change.name != null and std.mem.eql(u8, file.name, change.name.?))) try files.append(a, file);
    }
    if (change.name) |name| {
        try writes.append(a, .{ .kind = change.kind, .path = try std.fs.path.join(a, &.{ root, themes.dir_name, name }), .bytes = change.text });
        try files.append(a, .{ .name = name, .text = change.text });
    }
    var text = held.source;
    if (deleted) |old| {
        try writes.append(a, .{ .kind = .theme, .path = try std.fs.path.join(a, &.{ root, themes.dir_name, old }), .bytes = null });
        inline for (.{ "light", "dark" }) |side| if (@field(held.config.theme, side)) |slot| if (std.mem.eql(u8, slot, old)) {
            text = try edit(a, text, "theme." ++ side, change.name);
        };
    }
    if (change.light) |light| if (change.name) |name| {
        text = try if (light) edit(a, text, "theme.light", name) else edit(a, text, "theme.dark", name);
    };
    if (std.mem.eql(u8, text, held.source)) return .{ .writes = writes.items, .files = files.items };
    if (held.unreadable) |why_not| return .{ .refused = why_not };
    try writes.append(a, .{ .kind = .config, .path = held.target, .bytes = text });
    return .{ .writes = writes.items, .text = text, .files = files.items };
}

fn readTheme(mem: std.mem.Allocator, name: []const u8, path: []const u8) error{OutOfMemory}!themes.File {
    var file: themes.File = .{ .name = try mem.dupe(u8, name) };
    if (readFile(mem, path, max_theme_bytes)) |text| file.text = text else |err| file.fault = if (err == error.OutOfMemory) return error.OutOfMemory else err;
    return file;
}

fn readFile(mem: std.mem.Allocator, path: []const u8, max: usize) ![]u8 {
    const text = try std.Io.Dir.cwd().readFileAlloc(os.io(), path, mem, .limited(max + 1));
    if (text.len > max) return error.FileTooBig;
    return text;
}

pub fn why(err: anyerror) []const u8 {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => "access denied",
        error.FileTooBig, error.StreamTooLong => "it is over 64 KiB",
        error.IsDir => "it is a directory",
        else => @errorName(err),
    };
}

/// What a new load asks to be redone; the rest is read where it's used.
pub const Changes = packed struct {
    scheme: bool = false,
    theme: bool = false,
    fonts: bool = false,
    /// The rows, the pane headers, the badge and Activity are built again.
    rows: bool = false,
};

pub fn changes(old: *const Loaded, new: *const Loaded) Changes {
    return .{
        .scheme = old.config.appearance.scheme != new.config.appearance.scheme,
        .theme = !std.meta.eql(old.light, new.light) or !std.meta.eql(old.dark, new.dark) or old.config.appearance.tint != new.config.appearance.tint,
        .fonts = !same(Font, old.config.font, new.config.font),
        .rows = !std.meta.eql(old.config.notifications, new.config.notifications) or !std.meta.eql(old.config.sidebar, new.config.sidebar) or !std.meta.eql(old.config.titles, new.config.titles),
    };
}

/// Equal by content, strings and lists included.
pub fn same(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .@"struct" => {
            inline for (meta.fields(T)) |f| if (!same(f.type, @field(a, f.name), @field(b, f.name))) return false;
            return true;
        },
        .optional => |o| return if (a) |x| (if (b) |y| same(o.child, x, y) else false) else b == null,
        .pointer => |ptr| {
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!same(ptr.child, x, y)) return false;
            return true;
        },
        else => return std.meta.eql(a, b),
    }
}

fn isTable(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and !parses(T);
}

fn dashed(comptime name: []const u8) []const u8 {
    comptime {
        var out: [name.len]u8 = name[0..name.len].*;
        for (&out) |*ch| if (ch.* == '_') {
            ch.* = '-';
        };
        const final = out;
        return &final;
    }
}

fn keyOf(comptime S: type, comptime field: []const u8) []const u8 {
    if (@hasDecl(S, "key_names") and @hasField(@TypeOf(S.key_names), field)) return @field(S.key_names, field);
    return dashed(field);
}

/// Every key has a slot: a top-level key one, a table one per key in it.
fn slotBase(comptime index: usize) usize {
    @setEvalBranchQuota(10_000);
    var n: usize = 0;
    for (meta.fields(Config)[0..index]) |f| n += if (isTable(f.type)) meta.fields(f.type).len else 1;
    return n;
}

const slots = slotBase(meta.fields(Config).len);

fn slotOf(comptime table: []const u8, comptime key: []const u8) usize {
    return slotBase(std.meta.fieldIndex(Config, table).?) + std.meta.fieldIndex(@FieldType(Config, table), key).?;
}

fn rangeOf(comptime S: type, comptime field: []const u8, comptime T: type) [2]T {
    if (@hasDecl(S, "ranges") and @hasField(@TypeOf(S.ranges), field)) return .{ @field(S.ranges, field)[0], @field(S.ranges, field)[1] };
    return .{ std.math.minInt(T), std.math.maxInt(T) };
}

fn maxLen(comptime S: type, comptime field: []const u8) usize {
    if (@hasDecl(S, "max_len") and @hasField(@TypeOf(S.max_len), field)) return @field(S.max_len, field);
    return 1024;
}

fn parses(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union" => @hasDecl(T, "parse"),
        else => false,
    };
}

/// What a value of the key must be, for its problem.
fn expected(comptime S: type, comptime field: []const u8, comptime T: type) []const u8 {
    return comptime switch (@typeInfo(T)) {
        .bool => "true or false",
        .int => std.fmt.comptimePrint("a whole number from {d} to {d}", .{ rangeOf(S, field, T)[0], rangeOf(S, field, T)[1] }),
        .@"enum" => words: {
            const names = std.meta.fieldNames(T);
            var text: []const u8 = "";
            for (names, 0..) |name, i| text = text ++ (if (i == 0) "" else if (i + 1 == names.len) " or " else ", ") ++ "\"" ++ dashed(name) ++ "\"";
            break :words text;
        },
        .optional => |o| if (parses(o.child)) o.child.expected else expected(S, field, o.child),
        .@"struct" => if (parses(T)) T.expected else @compileError("no config value of type " ++ @typeName(T)),
        .pointer => if (T == []const u8) std.fmt.comptimePrint("a quoted name of at most {d} bytes", .{maxLen(S, field)}) else "a list of quoted names",
        else => @compileError("no config value of type " ++ @typeName(T)),
    };
}

fn parseValue(comptime S: type, comptime field: []const u8, comptime T: type, p: *Parser, mem: std.mem.Allocator) error{ Bad, OutOfMemory }!T {
    switch (@typeInfo(T)) {
        .bool => return if (p.take("true")) true else if (p.take("false")) false else error.Bad,
        .int => {
            const start = p.pos;
            while (p.pos < p.source.len and std.ascii.isDigit(p.source[p.pos])) p.pos += 1;
            const value = std.fmt.parseInt(T, p.source[start..p.pos], 10) catch return error.Bad;
            const range = rangeOf(S, field, T);
            return if (value < range[0] or value > range[1]) error.Bad else value;
        },
        .@"enum" => {
            const text = try p.string(mem);
            inline for (comptime std.meta.fieldNames(T)) |name| if (std.mem.eql(u8, text, comptime dashed(name))) return @field(T, name);
            return error.Bad;
        },
        .optional => |o| {
            if (comptime parses(o.child)) return o.child.parse(p);
            const value = try parseValue(S, field, o.child, p, mem);
            if (comptime o.child == []const u8) if (value.len == 0) return null;
            return value;
        },
        .@"struct" => return if (comptime parses(T)) T.parse(p) else @compileError("no config value of type " ++ @typeName(T)),
        .pointer => {
            if (T == []const u8) {
                const text = try p.string(mem);
                return if (text.len > maxLen(S, field) or std.mem.indexOfScalar(u8, text, 0) != null) error.Bad else text;
            }
            if (!p.take("[")) return error.Bad;
            var items: std.ArrayList([:0]const u8) = .empty;
            p.space();
            const is_command = comptime std.mem.eql(u8, field, "startup_command");
            while (!p.take("]")) {
                const name = try p.string(mem);
                const empty_argument = is_command and items.items.len > 0;
                if ((name.len == 0 and !empty_argument) or std.mem.indexOfScalar(u8, name, 0) != null) return error.Bad;
                try items.append(mem, try mem.dupeSentinel(u8, name, 0));
                p.space();
                if (p.take("]")) break;
                if (!p.take(",")) return error.Bad;
                p.space();
            }
            return if (items.items.len == 0) error.Bad else items.items;
        },
        else => @compileError("no config value of type " ++ @typeName(T)),
    }
}

/// The tables, and the top-level keys as one more.
const tables = meta.fields(Config).len;

/// Where one key's first line is: its start, its value's bytes, and the start of the next line.
const Span = struct { line: usize = 0, value: usize = 0, value_end: usize = 0, end: usize = 0, found: bool = false };

const Touch = struct { table: usize, slot: usize, line: usize, value: usize, value_end: ?usize = null };

/// What edit needs of a read: each key's first line, and per table where
/// its header line and its last key's line end (0 for none); the top-level
/// keys count as the last table.
const Layout = struct {
    keys: [slots]Span = @splat(.{}),
    head_end: [tables + 1]usize = @splat(0),
    last_end: [tables + 1]usize = @splat(0),
    /// Where the first [table] line starts.
    first_header: ?usize = null,
};

const Reader = struct {
    p: Parser,
    out: *Loaded,
    /// The table the lines are in: Config's field index, null at the top.
    table: ?usize = null,
    /// Inside an unknown table, whose keys are skipped without a problem each.
    unknown: bool = false,
    seen: [slots]u32 = @splat(0),
    lay: Layout = .{},
    /// The key line being read, until record notes where it ended.
    touch: ?Touch = null,

    fn lineStart(self: *const Reader, at: usize) usize {
        return if (std.mem.lastIndexOfScalar(u8, self.p.source[0..at], '\n')) |nl| nl + 1 else 0;
    }

    /// Notes where the key line just read ended, `next` being the start of the
    /// line after it. A key's first line is the one edit changes, rejected or
    /// not; a value that didn't read runs to the end of its line.
    fn record(self: *Reader, next: usize) void {
        const t = self.touch orelse return;
        self.touch = null;
        const span = &self.lay.keys[t.slot];
        if (!span.found) {
            const source = self.p.source;
            const content_end = if (next > 0 and source[next - 1] == '\n') next - 1 else next;
            span.* = .{ .line = t.line, .value = t.value, .value_end = t.value_end orelse content_end, .end = next, .found = true };
        }
        self.lay.last_end[t.table] = next;
    }

    fn lineOf(self: *const Reader, at: usize) u32 {
        return @intCast(std.mem.count(u8, self.p.source[0..at], "\n") + 1);
    }

    fn fail(self: *Reader, at: usize, comptime fmt: []const u8, args: anytype) error{ Skip, OutOfMemory } {
        try self.out.add(self.lineOf(at), fmt, args);
        return error.Skip;
    }

    fn statement(self: *Reader) error{ Skip, OutOfMemory }!void {
        const p = &self.p;
        const start = p.pos;
        if (p.take("[")) {
            if (self.lay.first_header == null) self.lay.first_header = self.lineStart(start);
            const name = p.word();
            if (!p.take("]")) return self.fail(start, "a table is written [name]", .{});
            p.lineEnd() catch return self.fail(start, "unexpected text after the table name", .{});
            inline for (meta.fields(Config), 0..) |f, i| if (comptime isTable(f.type)) if (std.mem.eql(u8, name, comptime keyOf(Config, f.name))) {
                self.table = i;
                self.unknown = false;
                self.lay.head_end[i] = p.pos;
                return;
            };
            self.table = null;
            self.unknown = true;
            return self.fail(start, "unknown table [{s}]", .{name});
        }
        const key = p.word();
        p.horizontal();
        if (key.len == 0 or !p.take("=")) return self.fail(start, "expected a line setting = value", .{});
        p.horizontal();
        if (self.unknown) return p.skipValue(self.out.arena.allocator());
        inline for (meta.fields(Config), 0..) |f, i| if (comptime isTable(f.type)) if (self.table == i)
            return self.set(f.type, &@field(self.out.config, f.name), "[" ++ comptime keyOf(Config, f.name) ++ "] ", comptime slotBase(i), key, start);
        return self.set(Config, &self.out.config, "", 0, key, start);
    }

    /// Sets key in s, a table or, with prefix "", the top-level keys.
    fn set(self: *Reader, comptime S: type, s: *S, comptime prefix: []const u8, comptime base: usize, key: []const u8, start: usize) error{ Skip, OutOfMemory }!void {
        const p = &self.p;
        const mem = self.out.arena.allocator();
        inline for (meta.fields(S), 0..) |f, j| if (comptime !isTable(f.type)) if (std.mem.eql(u8, key, comptime keyOf(S, f.name))) {
            const slot = comptime if (S == Config) slotBase(j) else base + j;
            const label = prefix ++ comptime keyOf(S, f.name);
            self.touch = .{ .table = self.table orelse tables, .slot = slot, .line = self.lineStart(start), .value = p.pos };
            const value = parseValue(S, f.name, f.type, p, mem) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Bad => return if (self.seen[slot] != 0) self.fail(start, label ++ " is set twice; the first is used", .{}) else self.fail(start, label ++ " must be " ++ comptime expected(S, f.name, f.type), .{}),
            };
            if (self.seen[slot] != 0) return self.fail(start, label ++ " is set twice; the first is used", .{});
            const value_end = p.pos;
            p.lineEnd() catch return self.fail(start, "unexpected text after the value", .{});
            self.touch.?.value_end = value_end;
            self.seen[slot] = self.lineOf(start);
            @field(s, f.name) = value;
            return;
        };
        p.skipValue(mem);
        self.touch = null;
        return if (prefix.len == 0) self.fail(start, "unknown setting \"{s}\"", .{key}) else self.fail(start, "unknown setting \"{s}\" in {s}", .{ key, prefix[0 .. prefix.len - 1] });
    }
};

const Place = struct { table: ?[]const u8, field: []const u8 };

/// A setting is named by its field: "font.size", or "remote_control" at the top.
fn placeOf(comptime path: []const u8) Place {
    if (std.mem.indexOfScalar(u8, path, '.')) |dot| return .{ .table = path[0..dot], .field = path[dot + 1 ..] };
    return .{ .table = null, .field = path };
}

pub fn Value(comptime path: []const u8) type {
    const place = placeOf(path);
    return if (place.table) |t| @FieldType(@FieldType(Config, t), place.field) else @FieldType(Config, place.field);
}

pub fn get(comptime path: []const u8, c: *const Config) Value(path) {
    const place = comptime placeOf(path);
    return if (place.table) |t| @field(@field(c, t), place.field) else @field(c, place.field);
}

/// A setting's key and table as written in config.toml.
pub fn spelled(comptime path: []const u8) struct { table: ?[]const u8, key: []const u8 } {
    const place = placeOf(path);
    if (place.table) |t| return .{ .table = keyOf(Config, t), .key = keyOf(@FieldType(Config, t), place.field) };
    return .{ .table = null, .key = keyOf(Config, place.field) };
}

/// Writes a value as config.toml reads it back: `true`, `14`, `"dark"`,
/// `"active-panes"`, `["JetBrains Mono", "Symbols"]`, `+2`, `20%`, `12.5`.
pub fn format(comptime T: type, v: T, w: *std.Io.Writer) std.Io.Writer.Error!void {
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(if (v) "true" else "false"),
        .int => try w.print("{d}", .{v}),
        .@"enum" => switch (v) {
            inline else => |tag| try w.print("\"{s}\"", .{comptime dashed(@tagName(tag))}),
        },
        .optional => |o| try format(o.child, v.?, w),
        .@"struct", .@"union" => try v.format(w),
        .pointer => if (T == []const u8) try std.json.Stringify.value(v, .{}, w) else {
            try w.writeAll("[");
            for (v, 0..) |item, i| {
                if (i > 0) try w.writeAll(", ");
                try std.json.Stringify.value(@as([]const u8, item), .{}, w);
            }
            try w.writeAll("]");
        },
        else => @compileError("no config value of type " ++ @typeName(T)),
    }
}

/// A setting's whole range, for a spin row.
pub fn rangeOfSetting(comptime path: []const u8) [2]i64 {
    const r = rangeOf(Holder(path), placeOf(path).field, Value(path));
    return .{ r[0], r[1] };
}

fn Holder(comptime path: []const u8) type {
    return if (placeOf(path).table) |t| @FieldType(Config, t) else Config;
}

pub fn reads(comptime path: []const u8, text: []const u8, mem: std.mem.Allocator) bool {
    var p: Parser = .{ .source = text };
    _ = parseValue(Holder(path), comptime placeOf(path).field, Value(path), &p, mem) catch return false;
    return p.pos == text.len;
}

pub fn wanted(comptime path: []const u8) []const u8 {
    return switch (Value(path)) {
        []const u8, ?[]const u8 => std.fmt.comptimePrint("at most {d} bytes", .{maxLen(Holder(path), placeOf(path).field)}),
        SelectionColor => "theme or a color such as #1E90FF",
        else => |T| expected(Holder(path), placeOf(path).field, T),
    };
}

/// source with the setting set to `value`, or, for a setting that may be
/// unset, taken out when it is null. The key's first line keeps its place
/// and its comment; with no line it is added after its table's last key,
/// the table after the last. Everything else stays as it was.
pub fn edit(a: std.mem.Allocator, source: []const u8, comptime path: []const u8, value: Value(path)) error{OutOfMemory}![]u8 {
    const V = Value(path);
    if (@typeInfo(V) == .optional and value == null) return editRaw(a, source, path, null);
    var w: std.Io.Writer.Allocating = .init(a);
    defer w.deinit();
    format(V, value, &w.writer) catch return error.OutOfMemory;
    return editRaw(a, source, path, w.written());
}

/// The same with the value's text as the file should hold it, or null to take the line out.
pub fn editRaw(a: std.mem.Allocator, source: []const u8, comptime path: []const u8, text: ?[]const u8) error{OutOfMemory}![]u8 {
    const place = comptime placeOf(path);
    var scratch: Loaded = .{ .arena = .init(a) };
    defer scratch.arena.deinit();
    const read = try scratch.read(source);
    const slot = comptime if (place.table) |t| slotOf(t, place.field) else slotBase(std.meta.fieldIndex(Config, place.field).?);
    const table = comptime if (place.table) |t| std.meta.fieldIndex(Config, t).? else tables;
    const names = comptime spelled(path);
    const span = read.lay.keys[slot];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (span.found) {
        if (text) |t| {
            try out.appendSlice(a, source[0..span.value]);
            try out.appendSlice(a, t);
            try out.appendSlice(a, source[span.value_end..]);
        } else {
            try out.appendSlice(a, source[0..span.line]);
            try out.appendSlice(a, source[span.end..]);
        }
        return out.toOwnedSlice(a);
    }
    const t = text orelse return a.dupe(u8, source);
    const line = try std.fmt.allocPrint(a, "{s} = {s}\n", .{ names.key, t });
    defer a.free(line);
    const mark: ?usize = if (place.table == null)
        (if (read.lay.last_end[table] != 0) read.lay.last_end[table] else read.lay.first_header orelse source.len)
    else if (@max(read.lay.last_end[table], read.lay.head_end[table]) != 0)
        @max(read.lay.last_end[table], read.lay.head_end[table])
    else
        null;
    if (mark) |at| {
        try out.appendSlice(a, source[0..at]);
        if (at > 0 and source[at - 1] != '\n') try out.append(a, '\n');
        try out.appendSlice(a, line);
        try out.appendSlice(a, source[at..]);
    } else {
        try out.appendSlice(a, source);
        if (source.len > 0) try out.appendSlice(a, if (source[source.len - 1] == '\n') "\n" else "\n\n");
        try out.print(a, "[{s}]\n{s}", .{ names.table.?, line });
    }
    return out.toOwnedSlice(a);
}

pub fn configDir(a: std.mem.Allocator) ![]u8 {
    if (os.getenv("XDG_CONFIG_HOME")) |base| {
        const value = std.mem.span(base);
        if (std.fs.path.isAbsolute(value)) return std.fs.path.join(a, &.{ value, "nom" });
    }
    const home = os.getenv("HOME") orelse return error.HomeNotSet;
    return std.fs.path.join(a, &.{ std.mem.span(home), ".config", "nom" });
}

pub const Parser = struct {
    source: []const u8,
    pos: usize = 0,
    fn take(self: *Parser, value: []const u8) bool {
        if (!std.mem.startsWith(u8, self.source[self.pos..], value)) return false;
        self.pos += value.len;
        return true;
    }
    fn word(self: *Parser) []const u8 {
        const start = self.pos;
        while (self.pos < self.source.len and (std.ascii.isAlphanumeric(self.source[self.pos]) or self.source[self.pos] == '-' or self.source[self.pos] == '_')) self.pos += 1;
        return self.source[start..self.pos];
    }
    fn horizontal(self: *Parser) void {
        while (self.pos < self.source.len and (self.source[self.pos] == ' ' or self.source[self.pos] == '\t' or self.source[self.pos] == '\r')) self.pos += 1;
    }
    fn space(self: *Parser) void {
        while (self.pos < self.source.len) {
            self.horizontal();
            if (self.take("#")) {
                while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
            }
            if (!self.take("\n")) break;
        }
    }
    fn lineEnd(self: *Parser) error{Trailing}!void {
        self.horizontal();
        if (self.take("#")) while (self.pos < self.source.len and self.source[self.pos] != '\n') {
            self.pos += 1;
        };
        if (self.pos < self.source.len and !self.take("\n")) return error.Trailing;
    }
    /// A quoted string on one line, with JSON's escapes.
    fn string(self: *Parser, a: std.mem.Allocator) error{ Bad, OutOfMemory }![]const u8 {
        const start = self.pos;
        if (!self.take("\"")) return error.Bad;
        while (self.pos < self.source.len and self.source[self.pos] != '\n') {
            if (self.take("\\")) {
                if (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
            } else if (self.take("\"")) {
                const parsed = std.json.parseFromSliceLeaky([]const u8, a, self.source[start..self.pos], .{ .allocate = .alloc_always }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Bad;
                return parsed;
            } else self.pos += 1;
        }
        return error.Bad;
    }
    /// Passes over the value of a key that isn't read, to the next line: a
    /// list may run over several. A list that never closes stops where it
    /// broke off.
    fn skipValue(self: *Parser, a: std.mem.Allocator) void {
        if (self.source.len > self.pos and self.source[self.pos] == '[') _ = parseValue(Config, "", []const [:0]const u8, self, a) catch return;
        while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
        _ = self.take("\n");
    }
};

test "remote_control is a top-level switch, on by default, and label a top-level name, font style and the theme slots optional ones, each unset by default or by \"\"" {
    var on = try parse(std.testing.allocator, "");
    defer on.deinit();
    try std.testing.expect(on.config.remote_control);
    try std.testing.expectEqualStrings("", on.config.label);
    var long = try parse(std.testing.allocator, "label = \"0123456789012345678901234567890123456789012345678901234567890123456789\"\n");
    defer long.deinit();
    try std.testing.expectEqualStrings("", long.config.label);
    try std.testing.expectEqual(@as(usize, 1), long.problems.items.len);
    var cleared = try parse(std.testing.allocator, "label = \"\"\n[font]\nstyle = \"\"\n[theme]\nlight = \"\"\ndark = \"\"\n");
    defer cleared.deinit();
    try std.testing.expectEqual(@as(usize, 0), cleared.problems.items.len);
    try std.testing.expectEqual(@as(?[]const u8, null), cleared.config.font.style);
    try std.testing.expectEqual(@as(?[]const u8, null), cleared.config.theme.light);
    try std.testing.expectEqual(@as(?[]const u8, null), cleared.config.theme.dark);
}

test "defaults and ordered font preferences with comments and multiline array" {
    var defaults = try parse(std.testing.allocator, "# defaults\n");
    defer defaults.deinit();
    try std.testing.expectEqual(Points{ .halves = 24 }, defaults.config.font.size);
    const w = defaults.config.window;
    try std.testing.expect(w.padding_x == 10 and w.padding_y == 6 and w.fill == .automatic and w.fill_header and w.anchor == .top);
    try std.testing.expectEqual(CursorOptions{ .style = .block, .blink = .normal, .blink_interval_ms = 500, .thickness = .{ .quarters = 4 }, .rounded = false, .smooth = false, .force_style = false, .shader = .off }, defaults.config.cursor);
    try std.testing.expectEqualStrings("~", defaults.config.terminal.default_folder);
    try std.testing.expect(defaults.config.terminal.startup_command == null);
    try std.testing.expectEqual(ColorsOptions{ .improve_contrast = true, .force_palette = false, .bold_bright = .off }, defaults.config.colors);
    try std.testing.expect(defaults.config.keyboard.sequence_hints and defaults.config.keyboard.vim_motions);
    try std.testing.expect(defaults.config.resizing.smooth);
    try std.testing.expectEqual(PanesOptions{ .autobalance = true, .fade = .both, .fade_inactive_window = true, .highlight = false, .highlight_color = .accent, .highlight_opacity = 100, .header = .always, .style = .comfortable, .focus_follows_mouse = false, .minimized_corner = .bottom_right }, defaults.config.panes);
    try std.testing.expectEqual(Animation.snappy, defaults.config.appearance.animation);
    try std.testing.expect(Animation.snappy.ms(true) == 150 and Animation.natural.ms(true) == 300 and Animation.off.ms(true) == 0 and Animation.natural.ms(false) == 0);
    for ([_]struct { bold: BoldBright, light: bool, dark: bool }{
        .{ .bold = .off, .light = false, .dark = false },
        .{ .bold = .always, .light = true, .dark = true },
        .{ .bold = .light, .light = true, .dark = false },
        .{ .bold = .dark, .light = false, .dark = true },
    }) |row| {
        try std.testing.expectEqual(row.light, row.bold.on(true));
        try std.testing.expectEqual(row.dark, row.bold.on(false));
    }
    const font = defaults.config.font;
    try std.testing.expect(font.line_height == null and font.char_spacing == null and font.style == null and font.weight == null);
    try std.testing.expectEqual(BoldItalic.all, font.bold_italic);
    try std.testing.expect(font.synthesize and font.smoothing and font.ligatures);
    // Rex.app's Program Activity defaults: working shows on tabs only.
    const n = defaults.config.notifications;
    try std.testing.expect(n.tabs and n.system and n.badge and n.terminal and n.idle and n.throttle_ms == 5000);
    try std.testing.expect(n.sounds and n.animate and n.volume == 75);
    try std.testing.expect(n.working.has(.tabs) and !n.working.has(.notifications) and !n.working.has(.badge) and !n.working.has(.sound));
    inline for (.{ n.blocked, n.@"error", n.done }) |sw| try std.testing.expect(sw.set.eql(.full));
    var loaded = try parse(std.testing.allocator, "[font]\nfamily = [\n\"Mono #1\", # primary\n\"Symbols\",\n]\nsize = 12.5 # points\nline-height = +2\nchar-spacing = 20%\nstyle = \"Heavy\"\nweight = 700\nbold-italic = \"bold\"\nsynthesize = false\nsmoothing = false\nligatures = false\n[cursor]\nstyle = \"bar\"\nblink-interval-ms = 700\nthickness = 2.25\nrounded = true\nsmooth = true\nshader = \"glow\"\n[colors]\nbold-bright = \"light\"\n[window]\npadding-x = 4\nfill = \"always\"\nfill-header = false\nanchor = \"bottom\"\n[notifications]\ntabs = false\nsystem = false\nbadge = false\nsounds = false\nvolume = 40\nanimate = false\nterminal = false\nidle = false\nthrottle-ms = 250\nworking = []\nblocked = [\n\"tabs\", # the row\n\"badge\",\n\"sound\",\n]\nerror = [\"notifications\"]\n[keyboard]\nsequence-hints = false\nvim-motions = false\n[resizing]\nsmooth = false\n[panes]\nautobalance = false\nfade = \"content\"\nfade-inactive-window = false\nhighlight = true\nhighlight-color = \"12\"\nhighlight-opacity = 40\nheader = \"hover\"\nstyle = \"compact\"\nfocus-follows-mouse = true\nminimized-corner = \"top-left\"\n[appearance]\nanimation = \"off\"\n[sidebar]\ntab-icons = 0\ntext-size = \"14\"\npreserve-width = false\nicon-color = \"active-tabs\"\nshell-icons = \"accent\"\ntitle-row = \"hover\"\nlayout = \"above\"\nback-forward-buttons = true\n[titles]\nprefer-generated = false\n[closing]\nconfirm = \"never\"\ntime-limit = \"5m\"\n");
    defer loaded.deinit();
    try std.testing.expectEqual(@as(usize, 0), loaded.problems.items.len);
    const set = loaded.config.font;
    try std.testing.expectEqualStrings("Mono #1", set.family[0]);
    try std.testing.expectEqualStrings("Symbols", set.family[1]);
    try std.testing.expectEqual(Points{ .halves = 25 }, set.size);
    try std.testing.expectEqualStrings("Heavy", set.style.?);
    try std.testing.expectEqual(BoldItalic.bold, set.bold_italic);
    try std.testing.expect(!set.synthesize and !set.smoothing and !set.ligatures);
    try std.testing.expectEqual(CursorShape.bar, loaded.config.cursor.style);
    try std.testing.expectEqual(@as(u32, 700), loaded.config.cursor.blink_interval_ms);
    try std.testing.expectEqual(Thickness{ .quarters = 9 }, loaded.config.cursor.thickness);
    try std.testing.expect(loaded.config.cursor.rounded);
    try std.testing.expect(loaded.config.cursor.smooth);
    try std.testing.expectEqual(CursorShader.glow, loaded.config.cursor.shader);
    try std.testing.expectEqual(BoldBright.light, loaded.config.colors.bold_bright);
    try std.testing.expectEqual(WindowOptions{ .padding_x = 4, .fill = .always, .fill_header = false, .anchor = .bottom }, loaded.config.window);
    try std.testing.expect(!loaded.config.keyboard.sequence_hints and !loaded.config.keyboard.vim_motions);
    try std.testing.expect(!loaded.config.resizing.smooth);
    try std.testing.expectEqual(PanesOptions{ .autobalance = false, .fade = .content, .fade_inactive_window = false, .highlight = true, .highlight_color = .@"12", .highlight_opacity = 40, .header = .hover, .style = .compact, .focus_follows_mouse = true, .minimized_corner = .top_left }, loaded.config.panes);
    try std.testing.expectEqual(Animation.off, loaded.config.appearance.animation);
    try std.testing.expect(defaults.config.sidebar.tab_icons == 3 and loaded.config.sidebar.tab_icons == 0);
    try std.testing.expect(defaults.config.sidebar.text_size == .system and defaults.config.sidebar.preserve_width);
    try std.testing.expect(loaded.config.sidebar.text_size == .@"14" and !loaded.config.sidebar.preserve_width);
    try std.testing.expectEqual(ClosingOptions{ .confirm = .automatic, .time_limit = .@"1m" }, defaults.config.closing);
    try std.testing.expectEqual(ClosingOptions{ .confirm = .never, .time_limit = .@"5m" }, loaded.config.closing);
    for (std.enums.values(TextSize), [_]u8{ 0, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 }) |size, want| try std.testing.expectEqual(want, size.px());
    for (std.enums.values(UndoTime), [_]u32{ 0, 10, 30, 60, 120, 300, 600 }) |time, want| try std.testing.expectEqual(want, time.secs());
    try std.testing.expect(defaults.config.sidebar.icon_color == .always and defaults.config.sidebar.shell_icons == .default and defaults.config.sidebar.title_row == .always and !defaults.config.sidebar.back_forward_buttons);
    try std.testing.expect(loaded.config.sidebar.icon_color == .active_tabs and loaded.config.sidebar.shell_icons == .accent and loaded.config.sidebar.title_row == .hover and loaded.config.sidebar.back_forward_buttons);
    try std.testing.expectEqual(ToolbarLayout.left, defaults.config.sidebar.layout);
    try std.testing.expectEqual(ToolbarLayout.above, loaded.config.sidebar.layout);
    try std.testing.expect(defaults.config.titles.prefer_generated and !loaded.config.titles.prefer_generated);
    var bad = try parse(std.testing.allocator, "[panes]\nautobalance = 3\nfade = \"dim\"\nhighlight-color = \"16\"\nhighlight-opacity = 101\nheader = \"never\"\nstyle = \"tight\"\nminimized-corner = \"middle\"\n[appearance]\nanimation = \"bouncy\"\n");
    defer bad.deinit();
    try std.testing.expect(bad.problems.items.len == 8 and bad.config.panes.autobalance and bad.config.panes.fade == .both);
    try std.testing.expectEqual(PanesOptions{}, bad.config.panes);
    try std.testing.expectEqual(Animation.snappy, bad.config.appearance.animation);
    try std.testing.expectEqual(Position.bottom_right, defaults.config.notifications.position);
    try std.testing.expectEqual(OpenApps.ask, defaults.config.links.open_apps);
    try std.testing.expectEqual(SelectionOptions{}, defaults.config.selection);
    try std.testing.expect(defaults.config.insert_path.recent);
    try std.testing.expect(defaults.config.selection.rounded and !defaults.config.selection.copy_on_select and defaults.config.selection.animate);
    var placed = try parse(std.testing.allocator, "[notifications]\nposition = \"top-left\"\n[links]\nopen-apps = \"never\"\n[selection]\nforeground = \"theme\"\nbackground = \"#c8a2f0\"\nrounded = false\ncopy-on-select = true\nanimate = false\n[insert-path]\nrecent = false\n");
    defer placed.deinit();
    try std.testing.expect(!placed.config.insert_path.recent);
    try std.testing.expectEqual(@as(usize, 0), placed.problems.items.len);
    try std.testing.expectEqual(OpenApps.never, placed.config.links.open_apps);
    try std.testing.expectEqual(SelectionOptions{ .background = .{ .rgb = 0xc8a2f0 }, .rounded = false, .copy_on_select = true, .animate = false }, placed.config.selection);
    const set_n = loaded.config.notifications;
    try std.testing.expect(!set_n.tabs and !set_n.system and !set_n.badge and !set_n.terminal and !set_n.idle and set_n.throttle_ms == 250);
    try std.testing.expect(!set_n.sounds and !set_n.animate and set_n.volume == 40);
    try std.testing.expect(set_n.working.set.count() == 0 and set_n.blocked.set.eql(.initMany(&.{ .tabs, .badge, .sound })) and set_n.@"error".set.eql(.initOne(.notifications)) and set_n.done.set.eql(.full));
    for ([_][]const u8{ "[font]\nline-height = 0\nchar-spacing = 0%\n", "[font]\nline-height = +0%\nchar-spacing = -0\n" }) |text| {
        var zero = try parse(std.testing.allocator, text);
        defer zero.deinit();
        try std.testing.expect(zero.config.font.line_height == null);
        try std.testing.expect(zero.config.font.char_spacing == null);
    }
}

test "a bad line is skipped and reported, and the lines after it load" {
    const too_long_style: [65]u8 = @splat('A');
    const too_long_agent: [108]u8 = @splat('x');
    const metric = "from -10 to +50 pixels, or from -50% to +200%";
    const text_sizes = "\"system\", \"11\", \"12\", \"13\", \"14\", \"15\", \"16\", \"17\", \"18\", \"19\" or \"20\"";
    const cases = .{
        .{ "[font]\nsize = 3.5", 2, "[font] size must be " ++ Points.expected },
        .{ "[font]\nsize = 96.5", 2, "[font] size must be " ++ Points.expected },
        .{ "[font]\nsize = 12.3", 2, "[font] size must be " ++ Points.expected },
        .{ "[font]\nsize = 13\nsize = 14", 3, "[font] size is set twice; the first is used" },
        .{ "[font]\nfamily = []", 2, "[font] family must be a list of quoted names" },
        .{ "[font]\nfamily = [\"\"]", 2, "[font] family must be a list of quoted names" },
        .{ "[font]\nsize = 12oops", 2, "unexpected text after the value" },
        .{ "[font]\nszie = 14", 2, "unknown setting \"szie\" in [font]" },
        .{ "[font]\nline-height = tall", 2, "[font] line-height must be " ++ metric },
        .{ "[font]\nline-height = +51", 2, "[font] line-height must be " ++ metric },
        .{ "[sidebar]\ntab-icons = 4", 2, "[sidebar] tab-icons must be a whole number from 0 to 3" },
        .{ "[sidebar]\ntext-size = 14", 2, "[sidebar] text-size must be " ++ text_sizes },
        .{ "[sidebar]\ntext-size = \"21\"", 2, "[sidebar] text-size must be " ++ text_sizes },
        .{ "[closing]\nconfirm = \"nevr\"", 2, "[closing] confirm must be \"automatic\", \"always\" or \"never\"" },
        .{ "[closing]\ntime-limit = 0", 2, "[closing] time-limit must be \"off\", \"10s\", \"30s\", \"1m\", \"2m\", \"5m\" or \"10m\"" },
        .{ "[terminal]\nstartup-command = []", 2, "[terminal] startup-command must be a list of quoted names" },
        .{ "[terminal]\nstartup-command = [\"\"]", 2, "[terminal] startup-command must be a list of quoted names" },
        .{ "[terminal]\nstartup-command = \"fish -C zz-marker\"", 2, "[terminal] startup-command must be a list of quoted names" },
        .{ "[font]\nfamily = [\"A\", \"\"]", 2, "[font] family must be a list of quoted names" },
        .{ "[font]\nline-height = -11", 2, "[font] line-height must be " ++ metric },
        .{ "[font]\nchar-spacing = 201%", 2, "[font] char-spacing must be " ++ metric },
        .{ "[font]\nchar-spacing = -51%", 2, "[font] char-spacing must be " ++ metric },
        .{ "[font]\nfamily = [\"unfinished", 2, "[font] family must be a list of quoted names" },
        .{ "[font]\nstyle = \"\\q\"", 2, "[font] style must be a quoted name of at most 64 bytes" },
        .{ "[font]\nstyle = \"" ++ too_long_style[0..] ++ "\"", 2, "[font] style must be a quoted name of at most 64 bytes" },
        .{ "[ssh]\nagent-socket = \"" ++ too_long_agent[0..] ++ "\"", 2, "[ssh] agent-socket must be a quoted name of at most 107 bytes" },
        .{ "[font]\nbold-italic = \"both\"", 2, "[font] bold-italic must be \"all\", \"bold\", \"italic\" or \"none\"" },
        .{ "[font]\nsynthesize = maybe", 2, "[font] synthesize must be true or false" },
        .{ "remote_control = maybe", 1, "remote_control must be true or false" },
        .{ "[font]\nsmoothing = \"false\"", 2, "[font] smoothing must be true or false" },
        .{ "[font]\nligatures = 1", 2, "[font] ligatures must be true or false" },
        .{ "[font]\nweight = 0", 2, "[font] weight must be a whole number from 1 to 1000" },
        .{ "[font]\nweight = \"700\"", 2, "[font] weight must be a whole number from 1 to 1000" },
        .{ "[cursor]\nstyle = \"box\"", 2, "[cursor] style must be \"block\", \"bar\" or \"underline\"" },
        .{ "[cursor]\nblink = \"quick\"", 2, "[cursor] blink must be \"off\", \"slow\", \"normal\", \"fast\" or \"custom\"" },
        .{ "[cursor]\nblink-interval-ms = 99", 2, "[cursor] blink-interval-ms must be a whole number from 100 to 5000" },
        .{ "[cursor]\nforce-style = maybe", 2, "[cursor] force-style must be true or false" },
        .{ "[cursor]\nthickness = 0.25", 2, "[cursor] thickness must be " ++ Thickness.expected },
        .{ "[cursor]\nthickness = 3.25", 2, "[cursor] thickness must be " ++ Thickness.expected },
        .{ "[cursor]\nthickness = 1.1", 2, "[cursor] thickness must be " ++ Thickness.expected },
        .{ "[cursor]\nrounded = 1", 2, "[cursor] rounded must be true or false" },
        .{ "[cursor]\nsmooth = \"on\"", 2, "[cursor] smooth must be true or false" },
        .{ "[cursor]\nshader = \"comet\"", 2, "[cursor] shader must be \"off\", \"stretch\", \"glow\" or \"sparks\"" },
        .{ "[colors]\nimprove-contrast = TRUE", 2, "[colors] improve-contrast must be true or false" },
        .{ "[colors]\nforce-palette = yes", 2, "[colors] force-palette must be true or false" },
        .{ "[colors]\nbold-bright = true", 2, "[colors] bold-bright must be \"off\", \"always\", \"light\" or \"dark\"" },
        .{ "[theme]\nfile = \"a\"", 2, "unknown setting \"file\" in [theme]" },
        .{ "[window]\npadding-y = 32768", 2, "[window] padding-y must be a whole number from 0 to 32767" },
        .{ "[window]\nfill = \"auto\"", 2, "[window] fill must be \"off\", \"automatic\" or \"always\"" },
        .{ "[appearance]\nscheme = \"dim\"", 2, "[appearance] scheme must be \"auto\", \"light\" or \"dark\"" },
        .{ "[notifications]\nbell = true", 2, "unknown setting \"bell\" in [notifications]" },
        .{ "[notifications]\nposition = \"middle\"", 2, "[notifications] position must be \"top-left\", \"top-center\", \"top-right\", \"bottom-left\", \"bottom-center\" or \"bottom-right\"" },
        .{ "[notifications]\nposition = \"bottom_right\"", 2, "[notifications] position must be \"top-left\", \"top-center\", \"top-right\", \"bottom-left\", \"bottom-center\" or \"bottom-right\"" },
        .{ "[notifications]\nenabled = false", 2, "unknown setting \"enabled\" in [notifications]" },
        .{ "[notifications]\nblocked = true", 2, "[notifications] blocked must be " ++ Switches.expected },
        .{ "[notifications]\ndone = [\"tabs\", \"chime\"]", 2, "[notifications] done must be " ++ Switches.expected },
        .{ "[notifications]\nvolume = 101", 2, "[notifications] volume must be a whole number from 0 to 100" },
        .{ "[sidebar]\nicon-color = \"colour\"", 2, "[sidebar] icon-color must be \"always\", \"active-panes\", \"active-tabs\" or \"never\"" },
        .{ "[sidebar]\nlayout = \"below\"", 2, "[sidebar] layout must be \"above\" or \"left\"" },
        .{ "[sidebar]\ntitle-row = true", 2, "[sidebar] title-row must be \"always\", \"hover\" or \"hidden\"" },
        .{ "[notifications]\nthrottle-ms = 99", 2, "[notifications] throttle-ms must be a whole number from 100 to 60000" },
        .{ "[links]\nopen-apps = \"sometimes\"", 2, "[links] open-apps must be \"ask\", \"always\" or \"never\"" },
        .{ "[links]\nopen_apps = \"never\"", 2, "unknown setting \"open_apps\" in [links]" },
        .{ "[keyboard]\nsequence-hints = 1", 2, "[keyboard] sequence-hints must be true or false" },
        .{ "[keyboard]\nvim-motions = \"yes\"", 2, "[keyboard] vim-motions must be true or false" },
        .{ "[selection]\nbackground = \"#12345\"", 2, "[selection] background must be \"theme\" or a colour \"#RRGGBB\"" },
        .{ "[selection]\nforeground = \"#12345g\"", 2, "[selection] foreground must be \"theme\" or a colour \"#RRGGBB\"" },
        .{ "[selection]\nforeground = theme", 2, "[selection] foreground must be \"theme\" or a colour \"#RRGGBB\"" },
        .{ "[selection]\nanimate = 1", 2, "[selection] animate must be true or false" },
        .{ "[insert-path]\nrecent = \"yes\"", 2, "[insert-path] recent must be true or false" },
        .{ "[resizing]\nsmooth = \"yes\"", 2, "[resizing] smooth must be true or false" },
        .{ "[keyboard]\noption = \"alt\"", 2, "unknown setting \"option\" in [keyboard]" },
        .{ "[clipboard]\nread = \"ask\"", 1, "unknown table [clipboard]" },
        .{ "[fonts]\nsize = 14\nfamily = [\n\"A\"\n]", 1, "unknown table [fonts]" },
        .{ "[font]\nfamily = [\n\"A\",\n\"B\"", 2, "[font] family must be a list of quoted names" },
        .{ "size = 14", 1, "unknown setting \"size\"" },
        .{ "[font]\nsize 14", 2, "expected a line setting = value" },
    };
    inline for (cases) |case| {
        var loaded = try parse(std.testing.allocator, case[0] ++ "\n[colors]\nforce-palette = true\n");
        defer loaded.deinit();
        errdefer std.debug.print("in {s}\n", .{case[0]});
        try std.testing.expectEqual(@as(usize, 1), loaded.problems.items.len);
        try std.testing.expectEqual(@as(u32, case[1]), loaded.problems.items[0].line);
        try std.testing.expectEqualStrings(case[2], loaded.problems.items[0].message);
        try std.testing.expect(loaded.config.colors.force_palette);
    }
    // A skipped value leaves its setting at the default; a duplicate keeps the first.
    var skipped = try parse(std.testing.allocator, "[closing]\nconfirm = \"nevr\"\ntime-limit = \"1h\"\n[font]\nsize = 0\nfamily = [\n\"A\",\n\"B\"\n[cursor]\nstyle = \"bar\"\nstyle = \"underline\"\n");
    defer skipped.deinit();
    try std.testing.expectEqual(Points{}, skipped.config.font.size);
    try std.testing.expectEqualStrings("monospace", skipped.config.font.family[0]);
    try std.testing.expectEqual(CursorShape.bar, skipped.config.cursor.style);
    try std.testing.expectEqual(ConfirmClose.automatic, skipped.config.closing.confirm);
    try std.testing.expectEqual(UndoTime.@"1m", skipped.config.closing.time_limit);
    try std.testing.expectEqual(@as(usize, 5), skipped.problems.items.len);
}

test "defaults are Catppuccin Latte and Mocha with the extended palette; a theme is a name, the person's before the built-ins, or a path; a missing theme or config.toml, and an unreadable one" {
    const a = std.testing.allocator;
    var defaults = try parse(a, "");
    defer defaults.deinit();
    try std.testing.expectEqualDeep(themes.builtinNamed("Catppuccin Mocha").?.extended(true), defaults.dark);
    try std.testing.expectEqualDeep(themes.builtinNamed("Catppuccin Latte").?.extended(true), defaults.light);
    try std.testing.expect(defaults.config.theme.light_extended and defaults.config.theme.dark_extended and defaults.config.appearance.tint);
    try std.testing.expectEqual(Scheme.auto, defaults.config.appearance.scheme);
    // The extended palette off: 16-255 are xterm's.
    var plain = try parse(a, "[theme]\ndark-extended = false\n");
    defer plain.deinit();
    try std.testing.expectEqual((Theme{}).palette[100], plain.dark.palette[100]);
    try std.testing.expect(defaults.dark.palette[100] != plain.dark.palette[100]);
    // A name is a built-in; an unknown one is a problem on its line.
    var named = try parse(a, "[theme]\ndark = \"Nord\"\nlight = \"Nord Darker\"\n");
    defer named.deinit();
    try std.testing.expectEqualDeep(themes.builtinNamed("Nord").?.extended(true), named.dark);
    try std.testing.expectEqualDeep(defaults.light, named.light);
    try std.testing.expectEqual(@as(usize, 1), named.problems.items.len);
    try std.testing.expectEqual(@as(u32, 3), named.problems.items[0].line);
    try std.testing.expectEqualStrings("theme \"Nord Darker\" was not found", named.problems.items[0].message);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = os.io();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(root);
    var acts = std.heap.ArenaAllocator.init(a);
    defer acts.deinit();
    const aa = acts.allocator();
    // No config.toml: the defaults, and nothing to report.
    var missing = try load(a, root, "");
    defer missing.deinit();
    try std.testing.expectEqualDeep(defaults.dark, missing.dark);
    try std.testing.expectEqualDeep(defaults.light, missing.light);
    try std.testing.expectEqual(@as(usize, 0), missing.problems.items.len);
    // A name the person's themes directory holds shadows the built-in one.
    try tmp.dir.createDirPath(io, "themes");
    try tmp.dir.writeFile(io, .{ .sub_path = "themes/Nord", .data = "background = #010203\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "[theme]\ndark = \"Nord\"\n" });
    var shadowed = try load(a, root, "");
    defer shadowed.deinit();
    try std.testing.expectEqual(@as(u24, 0x010203), shadowed.dark.background);
    try std.testing.expectEqual(@as(usize, 0), shadowed.problems.items.len);
    try std.testing.expect(shadowed.themes.len == 1 and std.mem.eql(u8, shadowed.themes[0].name, "Nord"));
    // At startup only the themes the slots name are read: the first load
    // after it lists the rest. What is held then still finds the named one.
    try tmp.dir.writeFile(io, .{ .sub_path = "themes/Other", .data = "background = #040506\n" });
    var started = try startup(a, root);
    defer started.deinit();
    try std.testing.expect(started.themes.len == 1 and started.dark.background == 0x010203 and started.problems.items.len == 0);
    const started_text = try edit(a, started.source, "font.size", .{ .halves = 30 });
    defer a.free(started_text);
    var started_edit = try edited(a, root, &started, started_text, null);
    defer started_edit.deinit();
    try std.testing.expect(started_edit.dark.background == 0x010203 and started_edit.problems.items.len == 0);
    var listed = try load(a, root, "");
    defer listed.deinit();
    try std.testing.expect(listed.themes.len == 2 and listed.hash != started.hash);
    try tmp.dir.deleteFile(io, "themes/Other");
    // A path that isn't there: a problem on its line, and that side's default.
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "[font]\nsize = 15\n[theme]\ndark = \"themes/none\"\n" });
    var no_theme = try load(a, root, "");
    defer no_theme.deinit();
    try std.testing.expectEqualDeep(defaults.dark, no_theme.dark);
    try std.testing.expectEqual(@as(usize, 1), no_theme.problems.items.len);
    try std.testing.expectEqual(@as(u32, 4), no_theme.problems.items[0].line);
    try std.testing.expectEqualStrings("theme file \"themes/none\" was not found", no_theme.problems.items[0].message);
    // A missing one is still listed, for its monitor.
    try std.testing.expect(no_theme.paths.items.len == 1 and no_theme.paths.items[0].fault.? == error.FileNotFound);
    // A theme with a bad colour: said by its own line.
    try tmp.dir.writeFile(io, .{ .sub_path = "themes/none", .data = "foreground = #ffffff\nbackground = #12345z\n" });
    var bad_theme = try load(a, root, no_theme.source);
    defer bad_theme.deinit();
    try std.testing.expectEqualStrings("theme file \"themes/none\" line 2: \"#12345z\" is not a colour", bad_theme.problems.items[0].message);
    // An unreadable config.toml keeps the last load's settings.
    try tmp.dir.deleteFile(io, "config.toml");
    try tmp.dir.createDirPath(io, "config.toml");
    var unreadable = try load(a, root, no_theme.source);
    defer unreadable.deinit();
    try std.testing.expectEqual(Points{ .halves = 30 }, unreadable.config.font.size);
    const last = unreadable.problems.items[0];
    try std.testing.expectEqual(@as(u32, 0), last.line);
    try std.testing.expectEqualStrings("config.toml can't be read: it is a directory", last.message);
    try std.testing.expect(unreadable.hash != no_theme.hash and unreadable.unreadable != null);
    // What is held keeps saying so, and hashes the same, until a load reads it.
    var still = try edited(a, root, &unreadable, null, unreadable.themes);
    defer still.deinit();
    try std.testing.expect(still.unreadable != null and still.hash == unreadable.hash);
    // A change refuses: a setting, a theme selected; one without a config
    // directory too.
    try std.testing.expectEqualStrings(unreadable.unreadable.?, (try settingAct(aa, &unreadable, root, "x = 1\n")).refused.?);
    try std.testing.expectEqualStrings(unreadable.unreadable.?, (try themeAct(aa, &unreadable, root, .{ .name = "X", .text = "background = #ffffff\n", .light = true })).refused.?);
    try std.testing.expectEqualStrings(no_dir, (try settingAct(aa, &no_theme, null, "x = 1\n")).refused.?);
    // config.toml is read through its link, whose target a change writes.
    try tmp.dir.deleteDir(io, "config.toml");
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = "[theme]\ndark = \"Nord\"\n" });
    try tmp.dir.symLink(io, "dotfiles.toml", "config.toml", .{});
    var linked = try load(a, root, "");
    defer linked.deinit();
    try std.testing.expect(std.mem.endsWith(u8, linked.target, "/dotfiles.toml") and linked.unreadable == null);
    // A link moved to another file with the same bytes is a change: the
    // target a change writes, and its monitor, follow it.
    try tmp.dir.writeFile(io, .{ .sub_path = "other.toml", .data = "[theme]\ndark = \"Nord\"\n" });
    try tmp.dir.deleteFile(io, "config.toml");
    try tmp.dir.symLink(io, "other.toml", "config.toml", .{});
    var relinked = try load(a, root, "");
    defer relinked.deinit();
    try std.testing.expect(std.mem.endsWith(u8, relinked.target, "/other.toml") and relinked.hash != linked.hash);
    try tmp.dir.deleteFile(io, "config.toml");
    try tmp.dir.symLink(io, "dotfiles.toml", "config.toml", .{});
    // What is held, changed by nom's own acts, hashes as the load of the
    // same files once they land, so that load applies nothing: a line
    // edited; a theme saved and selected; that theme deleted and its slot
    // cleared.
    const sized = try edit(a, linked.source, "font.size", .{ .halves = 30 });
    defer a.free(sized);
    var held_edit = try edited(a, root, &linked, sized, null);
    defer held_edit.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = sized });
    var read_edit = try load(a, root, "");
    defer read_edit.deinit();
    try std.testing.expect(read_edit.hash == held_edit.hash and held_edit.hash != linked.hash);
    // What is held keeps what the file last held, for a load that can't
    // read it: never the change before it lands.
    try std.testing.expectEqualStrings(linked.source, held_edit.disk);
    const saved = try themeAct(aa, &held_edit, root, .{ .name = "Dawn", .text = "background = #f0f0f0\n", .light = true });
    try std.testing.expect(saved.writes.len == 2 and std.mem.endsWith(u8, saved.writes[0].path, "/themes/Dawn") and saved.writes[1].kind == .config);
    try std.testing.expectEqualStrings(held_edit.target, saved.writes[1].path);
    const selected = saved.text.?;
    try std.testing.expect(std.mem.indexOf(u8, selected, "light = \"Dawn\"") != null and saved.files.?.len == 3);
    var held_saved = try edited(a, root, &held_edit, selected, saved.files);
    defer held_saved.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "themes/Dawn", .data = "background = #f0f0f0\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = selected });
    var read_saved = try load(a, root, "");
    defer read_saved.deinit();
    try std.testing.expect(read_saved.hash == held_saved.hash and held_saved.light.background == 0xf0f0f0);
    // Renamed: the new file, then the old one's delete, then the slot that
    // named it, as one act.
    const renamed = try themeAct(aa, &held_saved, root, .{ .name = "Dusk", .text = "background = #f0f0f0\n", .delete = "Dawn", .light = true });
    try std.testing.expect(renamed.writes.len == 3 and std.mem.endsWith(u8, renamed.writes[0].path, "/themes/Dusk") and std.mem.endsWith(u8, renamed.writes[1].path, "/themes/Dawn") and renamed.writes[1].bytes == null and renamed.writes[2].kind == .config);
    try std.testing.expect(std.mem.indexOf(u8, renamed.text.?, "Dusk") != null and std.mem.indexOf(u8, renamed.text.?, "Dawn") == null);
    const deleted = try themeAct(aa, &held_saved, root, .{ .delete = "Dawn" });
    try std.testing.expect(deleted.writes.len == 2 and deleted.writes[0].bytes == null and deleted.files.?.len == 2);
    const cleared = deleted.text.?;
    var held_deleted = try edited(a, root, &held_saved, cleared, deleted.files);
    defer held_deleted.deinit();
    try tmp.dir.deleteFile(io, "themes/Dawn");
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = cleared });
    var read_deleted = try load(a, root, "");
    defer read_deleted.deinit();
    try std.testing.expect(read_deleted.hash == held_deleted.hash and held_deleted.hash == read_edit.hash);
    // A theme added by hand, which no slot names, moves the hash: the
    // person's themes are listed again.
    try tmp.dir.writeFile(io, .{ .sub_path = "themes/Zed", .data = "background = #000000\n" });
    var added = try load(a, root, "");
    defer added.deinit();
    try std.testing.expect(added.hash != read_deleted.hash and added.themes.len == 3);
    // A theme named by a path is taken from what is held: a line edited
    // beside it hashes as the load that reads the same files.
    try tmp.dir.createDirPath(io, "paths");
    try tmp.dir.writeFile(io, .{ .sub_path = "paths/mine", .data = "background = #0a0b0c\n" });
    const pathed = try edit(a, cleared, "theme.dark", @as(?[]const u8, "paths/mine"));
    defer a.free(pathed);
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = pathed });
    var read_path = try load(a, root, "");
    defer read_path.deinit();
    const resized = try edit(a, pathed, "font.size", .{ .halves = 32 });
    defer a.free(resized);
    var held_path = try edited(a, root, &read_path, resized, null);
    defer held_path.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "dotfiles.toml", .data = resized });
    var read_resized = try load(a, root, "");
    defer read_resized.deinit();
    try std.testing.expect(read_resized.hash == held_path.hash and held_path.dark.background == 0x0a0b0c);
}

test "a reload says what to redo: the scheme, a theme, the fonts, or nothing" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = os.io();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(root);
    try tmp.dir.createDirPath(io, "themes");
    const Row = struct { before: []const u8, after: []const u8, theme_after: ?[]const u8 = null, redo: Changes };
    const rows = [_]Row{
        .{ .before = "", .after = "[appearance]\nscheme = \"dark\"\n", .redo = .{ .scheme = true } },
        .{ .before = "", .after = "[theme]\ndark = \"themes/dark\"\n", .redo = .{ .theme = true } },
        .{ .before = "[theme]\ndark = \"themes/dark\"\n", .after = "[theme]\ndark = \"themes/dark\"\n", .theme_after = "background = #202020\n", .redo = .{ .theme = true } },
        .{ .before = "", .after = "[theme]\ndark = \"Nord\"\n", .redo = .{ .theme = true } },
        .{ .before = "", .after = "[theme]\nlight-extended = false\n", .redo = .{ .theme = true } },
        .{ .before = "", .after = "[appearance]\ntint = false\n", .redo = .{ .theme = true } },
        .{ .before = "[font]\nfamily = [\"A\"]\n", .after = "[font]\nfamily = [ \"A\" ]\n", .redo = .{} },
        .{ .before = "[font]\nfamily = [\"A\"]\n", .after = "[font]\nfamily = [\"B\"]\n", .redo = .{ .fonts = true } },
        .{ .before = "", .after = "[cursor]\nstyle = \"bar\"\n", .redo = .{} },
        .{ .before = "", .after = "[notifications]\ndone = [\"tabs\"]\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[sidebar]\ntab-icons = 1\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[sidebar]\ntext-size = \"16\"\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[closing]\nconfirm = \"always\"\ntime-limit = \"off\"\n", .redo = .{} },
        .{ .before = "", .after = "[sidebar]\npreserve-width = false\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[titles]\nprefer-generated = false\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[sidebar]\nicon-color = \"never\"\nshell-icons = \"theme\"\ntitle-row = \"hidden\"\nback-forward-buttons = true\n", .redo = .{ .rows = true } },
        .{ .before = "", .after = "[notifications]\nanimate = false\nsounds = false\nvolume = 10\n", .redo = .{ .rows = true } },
    };
    for (rows) |row| {
        try tmp.dir.writeFile(io, .{ .sub_path = "themes/dark", .data = "background = #101010\n" });
        try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = row.before });
        var old = try load(a, root, "");
        defer old.deinit();
        if (row.theme_after) |text| try tmp.dir.writeFile(io, .{ .sub_path = "themes/dark", .data = text });
        try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = row.after });
        var new = try load(a, root, old.source);
        defer new.deinit();
        try std.testing.expectEqual(row.redo, changes(&old, &new));
    }
}

test "edit changes one setting and keeps every other byte of the file" {
    try fixture.expectEdit("# mine\n[font]\nsize = 12.5 # points\nligatures = true\n", "# mine\n[font]\nsize = 12 # points\nligatures = true\n", "font.size", .{ .halves = 25 });
    try fixture.expectEdit("[font]\nfamily = [\"JetBrains Mono\", \"Symbols\"]\nsize = 12\n", "[font]\nfamily = [\n\"A\",\n\"B\"\n]\nsize = 12\n", "font.family", &[_][:0]const u8{ "JetBrains Mono", "Symbols" });
    try fixture.expectEdit("[cursor]\nthickness = 2.25 # px\n", "[cursor]\nthickness = 1 # px\n", "cursor.thickness", .{ .quarters = 9 });
    // With no line, the key goes after its table's last key, or right after an empty table's header.
    try fixture.expectEdit("[font]\nsize = 12\nligatures = false\n\n[cursor]\nstyle = \"bar\"\n", "[font]\nsize = 12\n\n[cursor]\nstyle = \"bar\"\n", "font.ligatures", false);
    try fixture.expectEdit("[font]\nsize = 14\n\n[cursor]\n", "[font]\n\n[cursor]\n", "font.size", .{ .halves = 28 });
    // A table the file hasn't gets appended; so does the first line of an empty file.
    try fixture.expectEdit("[font]\nsize = 12\n\n[cursor]\nstyle = \"bar\"\n", "[font]\nsize = 12\n", "cursor.style", .bar);
    try fixture.expectEdit("[font]\nsize = 12\n", "", "font.size", .{ .halves = 24 });
    // A top-level key goes before the first table, or after the last top-level key.
    try fixture.expectEdit("# c\nremote_control = false\n[font]\nsize = 12\n", "# c\n[font]\nsize = 12\n", "remote_control", false);
    try fixture.expectEdit("label = \"a\"\nremote_control = false\n\n[font]\nsize = 12\n", "label = \"a\"\n\n[font]\nsize = 12\n", "remote_control", false);
    try fixture.expectEdit("[font]\nsize = 12\nligatures = false\n", "[font]\nsize = 12", "font.ligatures", false);
    // A line that was rejected is still the key's first line: the commit replaces it.
    try fixture.expectEdit("[font]\nsize = 12\nligatures = false\n", "[font]\nsize = 99 # too big\nligatures = false\n", "font.size", .{ .halves = 24 });
    try fixture.expectEdit("[font]\nsize = 15\nsize = 13\n", "[font]\nsize = 12\nsize = 13\n", "font.size", .{ .halves = 30 });
    // An unset setting takes its line out; an unset one that isn't there changes nothing.
    try fixture.expectEdit("[font]\nsize = 12\n", "[font]\nstyle = \"Heavy\" # x\nsize = 12\n", "font.style", null);
    try fixture.expectEdit("[font]\nsize = 12\n", "[font]\nsize = 12\n", "font.style", null);
    try fixture.expectEdit("[cursor]\nstyle = \"bar\"\n[font]\nstyle = \"Book\"\n", "[cursor]\nstyle = \"bar\"\n[font]\n", "font.style", @as(?[]const u8, "Book"));
    try fixture.expectEdit("[terminal]\nstartup-command = [\"fish\", \"-C\", \"echo hello\"]\n", "[terminal]\n", "terminal.startup_command", @as(?[]const [:0]const u8, &.{ "fish", "-C", "echo hello" }));
    try fixture.expectEdit("[terminal]\n", "[terminal]\nstartup-command = [\"sh\"]\n", "terminal.startup_command", null);
}

test "a value written reads back as it was, for every kind of value" {
    try fixture.expectRoundTrip("font.size", .{ .halves = 25 });
    try fixture.expectRoundTrip("font.line_height", @as(?MetricChange, .{ .pixels = 2 }));
    try fixture.expectRoundTrip("font.line_height", @as(?MetricChange, .{ .pixels = -3 }));
    try fixture.expectRoundTrip("font.char_spacing", @as(?MetricChange, .{ .percent = 20 }));
    try fixture.expectRoundTrip("font.char_spacing", @as(?MetricChange, .{ .percent = -20 }));
    try fixture.expectRoundTrip("font.style", @as(?[]const u8, "Heavy \"x\" \\ y"));
    try fixture.expectRoundTrip("font.weight", @as(?u16, 700));
    try fixture.expectRoundTrip("font.family", &[_][:0]const u8{ "JetBrains Mono", "Symbols #1" });
    try fixture.expectRoundTrip("label", "studio");
    try fixture.expectRoundTrip("selection.background", .{ .rgb = 0xc8a2f0 });
    try fixture.expectRoundTrip("selection.foreground", .{});
    try fixture.expectRoundTrip("notifications.blocked", .{ .set = .initMany(&.{ .tabs, .badge }) });
    try fixture.expectRoundTrip("notifications.working", .{});
    try fixture.expectRoundTrip("notifications.position", .top_left);
    try fixture.expectRoundTrip("cursor.thickness", .{ .quarters = 3 });
    try fixture.expectRoundTrip("panes.fade", .content);
    try fixture.expectRoundTrip("panes.highlight_color", .@"9");
    try fixture.expectRoundTrip("panes.highlight_opacity", 40);
    try fixture.expectRoundTrip("panes.header", .hover);
    try fixture.expectRoundTrip("panes.style", .compact);
    try fixture.expectRoundTrip("panes.minimized_corner", .top_left);
    try fixture.expectRoundTrip("appearance.animation", .natural);
    try fixture.expectRoundTrip("window.padding_x", 4);
    try fixture.expectRoundTrip("sidebar.tab_icons", 2);
    try fixture.expectRoundTrip("sidebar.icon_color", .active_panes);
    try fixture.expectRoundTrip("sidebar.shell_icons", .accent);
    try fixture.expectRoundTrip("sidebar.title_row", .hidden);
    try fixture.expectRoundTrip("sidebar.layout", .above);
    try fixture.expectRoundTrip("notifications.volume", 30);
    try fixture.expectRoundTrip("notifications.done", .{ .set = .initMany(&.{ .tabs, .sound }) });
    try fixture.expectRoundTrip("sidebar.text_size", .@"16");
    try fixture.expectRoundTrip("sidebar.text_size", .system);
    try fixture.expectRoundTrip("closing.confirm", .always);
    try fixture.expectRoundTrip("closing.time_limit", .off);
    try fixture.expectRoundTrip("closing.time_limit", .@"10m");
    try fixture.expectRoundTrip("sidebar.preserve_width", false);
    try fixture.expectRoundTrip("appearance.tint", false);
    try fixture.expectRoundTrip("theme.light", @as(?[]const u8, "Tokyo Night Day"));
    try fixture.expectRoundTrip("theme.dark_extended", false);
    try fixture.expectRoundTrip("remote_control", false);
    try fixture.expectRoundTrip("ssh.agent_socket", "~/keys/a b's $x \"y\".sock");
    try fixture.expectRoundTrip("ssh.agent_socket", &@as([107]u8, @splat('x')));
    try fixture.expectRoundTrip("terminal.default_folder", "~/a b's $x \"y\"");
    try fixture.expectRoundTrip("terminal.startup_command", @as(?[]const [:0]const u8, &.{ "fish", "-C", "echo \"hi\" \\ 'x'", "" }));
    try fixture.expectRoundTrip("terminal.startup_command", null);
}
