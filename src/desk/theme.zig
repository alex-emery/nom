//! A terminal colour theme: its palette, its parsing, the chrome palette derived from it, the minimum contrast a cell's text keeps against its background, and set_theme's arguments.
//! Building block: The theme.
const std = @import("std");
const model = @import("../term/model.zig");
const api = @import("../rex/api.zig");
const ghostty_color = @import("ghostty-vt").color;

fn rgbOf(value: u24) ghostty_color.RGB {
    return .{ .r = @intCast(value >> 16), .g = @intCast((value >> 8) & 0xff), .b = @intCast(value & 0xff) };
}

pub const CellColor = union(enum) {
    rgb: u24,
    cell_foreground,
    cell_background,

    pub fn resolve(self: CellColor, fg: u24, bg: u24) u24 {
        return switch (self) {
            .rgb => |v| v,
            .cell_foreground => fg,
            .cell_background => bg,
        };
    }
};

pub const ChromePalette = struct {
    window: u24,
    sidebar: u24,
    surface: u24,
    surface_hover: u24,
    panel: u24,
    border: u24,
    divider: u24,
    text: u24,
    muted: u24,
    selected: u24,
    selected_text: u24,
    accent: u24,
    accent_text: u24,
    focus: u24,
    hint_border: u24,
    hint_surface: u24,
    online: u24,
    warning: u24,
    error_color: u24,
    /// The tab indicator's dot for attention you haven't seen and for a
    /// blocked program: the theme's blue, as rex's Mac app draws it.
    attention: u24,
    title: u24,
    soft: u24,
    quiet: u24,
    raised: u24,
    raised_line: u24,
    pill: u24,
    raised_pill: u24,
};

pub const Theme = struct {
    foreground: u24 = 0xffffff,
    background: u24 = 0x000000,
    palette: [256]u24 = defaultPalette(),
    cursor: CellColor = .cell_foreground,
    cursor_text: CellColor = .cell_background,
    selection_foreground: ?CellColor = .cell_foreground,
    selection_background: ?CellColor = .{ .rgb = 0x41648c },
    /// The palette entries the file set itself: the extended palette keeps them.
    explicit: std.bit_set.Static(256) = .empty,
    bold_bright: bool = false,

    pub fn isLight(self: Theme) bool {
        return luma(self.background) > 150;
    }

    pub fn resolve(self: *const Theme, value: model.Color, fallback: u24) u24 {
        return switch (value) {
            .default => fallback,
            .rgb => |v| v,
            .palette => |i| self.palette[i],
        };
    }

    pub fn textOf(self: *const Theme, cell: *const model.Cell) model.Color {
        if (!self.bold_bright or !cell.flags.bold) return cell.fg;
        return switch (cell.fg) {
            .palette => |i| .{ .palette = if (i < 8) i + 8 else i },
            else => cell.fg,
        };
    }

    pub const ParseError = error{
        InvalidThemeColor,
        InvalidPaletteIndex,
        InvalidPaletteAssignment,
        InvalidThemeAssignment,
    };

    pub fn parse(source: []const u8) ParseError!Theme {
        var fault: Fault = .{};
        return parseAt(source, &fault);
    }

    /// Where a parse stopped: the line, from 1, and the text it couldn't read.
    pub const Fault = struct { line: u32 = 0, text: []const u8 = "" };

    pub fn parseAt(source: []const u8, fault: *Fault) ParseError!Theme {
        var result: Theme = .{ .selection_foreground = null, .selection_background = null };
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            fault.* = .{ .line = fault.line + 1, .text = line };
            if (line.len == 0 or line[0] == '#') continue;
            const equal = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidThemeAssignment;
            const key = std.mem.trim(u8, line[0..equal], " \t");
            const value = std.mem.trim(u8, line[equal + 1 ..], " \t");
            fault.text = value;
            if (std.mem.eql(u8, key, "palette")) {
                const split = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidPaletteAssignment;
                fault.text = std.mem.trim(u8, value[0..split], " \t");
                const index = std.fmt.parseInt(u8, fault.text, 0) catch return error.InvalidPaletteIndex;
                fault.text = std.mem.trim(u8, value[split + 1 ..], " \t");
                result.palette[index] = try parseRgb(fault.text);
                result.explicit.set(index);
            } else if (std.mem.eql(u8, key, "foreground")) {
                result.foreground = try parseRgb(value);
            } else if (std.mem.eql(u8, key, "background")) {
                result.background = try parseRgb(value);
            } else if (std.mem.eql(u8, key, "cursor-color")) {
                result.cursor = try parseCellColor(value);
            } else if (std.mem.eql(u8, key, "cursor-text")) {
                result.cursor_text = try parseCellColor(value);
            } else if (std.mem.eql(u8, key, "selection-foreground")) {
                result.selection_foreground = try parseCellColor(value);
            } else if (std.mem.eql(u8, key, "selection-background")) {
                result.selection_background = try parseCellColor(value);
            }
            // The rest is Ghostty config a theme file may hold, such as
            // split-divider-color and background-opacity: not read.
        }
        return result;
    }

    /// Colours 16-255 as Ghostty's palette-generate makes them from the
    /// theme's 0-15, background and foreground, keeping each entry the file
    /// set; or xterm's when off, whatever the file set.
    pub fn extended(self: Theme, on: bool) Theme {
        var out = self;
        const xterm = defaultPalette();
        if (!on) {
            @memcpy(out.palette[16..], xterm[16..]);
            return out;
        }
        var base: ghostty_color.Palette = undefined;
        for (self.palette, &base) |value, *rgb| rgb.* = rgbOf(value);
        const made = ghostty_color.generate256Color(base, self.explicit, rgbOf(self.background), rgbOf(self.foreground), false);
        for (made[16..], out.palette[16..]) |rgb, *value| value.* = (@as(u24, rgb.r) << 16) | (@as(u24, rgb.g) << 8) | rgb.b;
        return out;
    }

    /// The chrome with Tint with theme off: libadwaita's own window, text
    /// and blue accent: Rex.app's grey chrome and blue accent are the desktop's
    /// on GNOME.
    pub fn neutral(dark: bool) Theme {
        var out: Theme = .{
            .background = if (dark) 0x222226 else 0xfafafb,
            .foreground = if (dark) 0xffffff else 0x333338,
            .selection_background = .{ .rgb = 0x3584e4 },
            .selection_foreground = .{ .rgb = 0xffffff },
        };
        out.palette[4] = 0x3584e4;
        return out;
    }

    pub fn chromePalette(self: Theme) ChromePalette {
        const light = self.isLight();
        const window = self.background;
        const text = self.foreground;
        const sidebar = mix(window, text, if (light) 6 else 9);
        const surface = mix(window, text, if (light) 8 else 11);
        const panel = mix(window, text, if (light) 12 else 15);
        const selected = if (self.selection_background) |color|
            color.resolve(self.foreground, self.background)
        else
            mix(window, text, if (light) 18 else 24);
        var selected_text = if (self.selection_foreground) |color|
            color.resolve(self.foreground, self.background)
        else
            text;
        selected_text = contrastSafe(selected_text, selected, 4.5);
        const accent = if (contrastRatio(selected, panel) >= 3.0) selected else contrastSafe(self.palette[4], panel, 3.0);
        const accent_text = if (accent == selected) selected_text else contrastSafe(window, accent, 4.5);
        const muted = contrastSafe(mix(text, window, if (light) 46 else 48), surface, 3.0);
        const focus_base = mix(text, window, if (light) 20 else 24);
        const focus = contrastSafe(focus_base, panel, 3.0);
        const online_base: u24 = if (light) 0x087f5b else 0x55bd8b;
        const warning_base: u24 = if (light) 0x8a5a00 else 0xe7b75a;
        const error_base: u24 = if (light) 0xb42318 else 0xffb7a8;
        const online = contrastSafe(online_base, sidebar, 3.0);
        const warning = contrastSafe(warning_base, panel, 3.0);
        const error_color = contrastSafe(error_base, panel, 3.0);
        const raised = mix(window, text, if (light) 30 else 51);
        const raised_pill = mix(window, text, if (light) 43 else 64);
        return .{
            .title = if (light) contrastSafe(text, raised, 5.5) else text,
            .soft = if (light) contrastSafe(mix(text, window, 38), raised_pill, 4.5) else contrastSafe(mix(text, window, 64), sidebar, 3.5),
            .quiet = contrastSafe(mix(text, window, if (light) 89 else 107), sidebar, if (light) 4.5 else 3.5),
            .raised = raised,
            .raised_line = mix(window, text, if (light) 61 else 84),
            .pill = mix(window, text, if (light) 18 else 23),
            .raised_pill = raised_pill,
            .window = window,
            .sidebar = sidebar,
            .surface = surface,
            .surface_hover = mix(surface, text, if (light) 7 else 10),
            .panel = panel,
            .border = mix(window, text, if (light) 28 else 25),
            .divider = mix(window, text, if (light) 20 else 18),
            .text = text,
            .muted = muted,
            .selected = selected,
            .selected_text = selected_text,
            .accent = accent,
            .accent_text = accent_text,
            .focus = focus,
            .hint_border = mix(text, window, if (light) 35 else 32),
            .hint_surface = mix(window, text, if (light) 10 else 13),
            .online = online,
            .warning = warning,
            .error_color = error_color,
            .attention = contrastSafe(self.palette[4], sidebar, 3.0),
        };
    }
};

/// com.superlogical.terminal.set_theme's arguments: the terminal's default
/// colours, which programs that ask for colours get. The palette lists only
/// the entries that differ from the built-in one, Ghostty's.
pub const SetTheme = struct {
    foreground: []const u8,
    background: []const u8,
    cursor: []const u8,
    palette: []const []const u8,
    scheme: []const u8,
};

pub fn setThemeArgs(a: std.mem.Allocator, theme: Theme) error{OutOfMemory}!SetTheme {
    const built_in = comptime defaultPalette();
    var palette: std.ArrayList([]const u8) = .empty;
    for (theme.palette, built_in, 0..) |mine, base, i| if (mine != base) {
        try palette.append(a, try std.fmt.allocPrint(a, "{d}=#{x:0>6}", .{ i, mine }));
    };
    return .{
        .foreground = try std.fmt.allocPrint(a, "#{x:0>6}", .{theme.foreground}),
        .background = try std.fmt.allocPrint(a, "#{x:0>6}", .{theme.background}),
        .cursor = try std.fmt.allocPrint(a, "#{x:0>6}", .{theme.cursor.resolve(theme.foreground, theme.background)}),
        .palette = try palette.toOwnedSlice(a),
        .scheme = if (theme.isLight()) "light" else "dark",
    };
}

/// The colours set_theme sends, as one number: a theme that sends the same
/// arguments has the same fingerprint.
pub fn fingerprint(theme: Theme) u64 {
    var h = std.hash.Wyhash.init(0);
    for ([_]u24{ theme.foreground, theme.background, theme.cursor.resolve(theme.foreground, theme.background) } ++ theme.palette) |v| {
        h.update(std.mem.asBytes(&@as(u32, v)));
    }
    return h.final();
}

fn channel(value: u24, shift: u5) u8 {
    return @intCast((value >> shift) & 0xff);
}

fn mix(first: u24, second: u24, amount: u8) u24 {
    var result: u24 = 0;
    for ([_]u5{ 16, 8, 0 }) |shift| {
        const a: i32 = channel(first, shift);
        const b: i32 = channel(second, shift);
        const value = @divTrunc(a * (255 - amount) + b * amount, 255);
        result |= @as(u24, @intCast(value)) << shift;
    }
    return result;
}

pub fn luma(value: u24) u16 {
    return @intCast((@as(u32, channel(value, 16)) * 299 + @as(u32, channel(value, 8)) * 587 + @as(u32, channel(value, 0)) * 114) / 1000);
}

fn relativeLuminance(value: u24) f64 {
    var result: f64 = 0;
    for ([_]u5{ 16, 8, 0 }, [_]f64{ 0.2126, 0.7152, 0.0722 }) |shift, weight| {
        const channel_value: f64 = @as(f64, @floatFromInt(channel(value, shift))) / 255.0;
        const linear = if (channel_value <= 0.03928) channel_value / 12.92 else std.math.pow(f64, (channel_value + 0.055) / 1.055, 2.4);
        result += linear * weight;
    }
    return result;
}

fn contrastRatio(first: u24, second: u24) f64 {
    const a = relativeLuminance(first) + 0.05;
    const b = relativeLuminance(second) + 0.05;
    return if (a > b) a / b else b / a;
}

fn contrastSafe(preferred: u24, surface: u24, minimum: f64) u24 {
    if (contrastRatio(preferred, surface) >= minimum) return preferred;
    var black: u24 = 0;
    var white: u24 = 0xffffff;
    var black_step: usize = 256;
    var white_step: usize = 256;
    for (0..256) |step| {
        if (black_step == 256 and contrastRatio(mix(preferred, 0x000000, @intCast(step)), surface) >= minimum) {
            black = mix(preferred, 0x000000, @intCast(step));
            black_step = step;
        }
        if (white_step == 256 and contrastRatio(mix(preferred, 0xffffff, @intCast(step)), surface) >= minimum) {
            white = mix(preferred, 0xffffff, @intCast(step));
            white_step = step;
        }
        if (black_step != 256 and white_step != 256) break;
    }
    return if (black_step <= white_step) black else white;
}

pub const minimum_ratio: f64 = 1.1;

/// Minimum contrast: text whose ratio to its background is under minimum is
/// lifted to white or black, whichever stands out more there.
pub fn contrasted(fg: u24, bg: u24, minimum: f64) u24 {
    if (contrastRatio(fg, bg) < minimum) {
        return if (contrastRatio(0xffffff, bg) > contrastRatio(0x000000, bg)) 0xffffff else 0x000000;
    }
    return fg;
}

/// Ghostty's graphics ranges, whose cells keep their colour.
pub fn exempt(codepoint: u21) bool {
    return isBoxDrawing(codepoint) or isBlockElement(codepoint) or isLegacyComputing(codepoint) or isPowerline(codepoint);
}

fn isBoxDrawing(char: u21) bool {
    return switch (char) {
        0x2500...0x257F => true,
        else => false,
    };
}

fn isBlockElement(char: u21) bool {
    return switch (char) {
        0x2580...0x259F => true,
        else => false,
    };
}

fn isLegacyComputing(char: u21) bool {
    return switch (char) {
        0x1FB00...0x1FBFF => true,
        0x1CC00...0x1CEBF => true,
        else => false,
    };
}

fn isPowerline(char: u21) bool {
    return switch (char) {
        0xE0B0...0xE0D7 => true,
        else => false,
    };
}

fn parseCellColor(value: []const u8) !CellColor {
    if (std.mem.eql(u8, value, "cell-foreground")) return .cell_foreground;
    if (std.mem.eql(u8, value, "cell-background")) return .cell_background;
    return .{ .rgb = try parseRgb(value) };
}

fn parseRgb(value: []const u8) !u24 {
    const digits = if (std.mem.startsWith(u8, value, "#")) value[1..] else value;
    if (digits.len != 6) return error.InvalidThemeColor;
    for (digits) |ch| if (!std.ascii.isHex(ch)) return error.InvalidThemeColor;
    return std.fmt.parseInt(u24, digits, 16) catch return error.InvalidThemeColor;
}

fn defaultPalette() [256]u24 {
    var result: [256]u24 = undefined;
    result[0..16].* = .{ 0x1d1f21, 0xcc6666, 0xb5bd68, 0xf0c674, 0x81a2be, 0xb294bb, 0x8abeb7, 0xc5c8c6, 0x666666, 0xd54e53, 0xb9ca4a, 0xe7c547, 0x7aa6da, 0xc397d8, 0x70c0b1, 0xeaeaea };
    for (16..232) |i| {
        const n = i - 16;
        const levels = [_]u24{ 0, 95, 135, 175, 215, 255 };
        result[i] = (levels[n / 36] << 16) | (levels[n / 6 % 6] << 8) | levels[n % 6];
    }
    for (232..256) |i| result[i] = @as(u24, @intCast(8 + (i - 232) * 10)) * 0x010101;
    return result;
}

test "Ghostty assignments preserve palette, explicit RGB and cell-relative colours, and bold text in colours 0-7 takes 8-15 while bold is bright" {
    const t = try Theme.parse("# theme\nbackground = #123456\nforeground=abcdef\npalette=0x1=#ff0000\npalette=1=00ff00\ncursor-color=cell-background\nselection-background=345678\n");
    try std.testing.expectEqual(@as(u24, 0x123456), t.background);
    try std.testing.expectEqual(@as(u24, 0x00ff00), t.resolve(.{ .palette = 1 }, t.foreground));
    try std.testing.expectEqual(@as(u24, 0xabcdef), t.resolve(.default, t.foreground));
    try std.testing.expectEqual(@as(u24, 0x987654), t.resolve(.{ .rgb = 0x987654 }, t.foreground));
    try std.testing.expectEqual(@as(u24, 2), t.cursor.resolve(1, 2));
    try std.testing.expectError(error.InvalidPaletteIndex, Theme.parse("palette=256=123456"));
    // Ghostty config a theme file may hold is not read, and is no error.
    const ignored = try Theme.parse("background-opacity=0.5\nsplit-divider-color=#112233\nbackground=#123456\n");
    try std.testing.expectEqual(@as(u24, 0x123456), ignored.background);
    try std.testing.expectError(error.InvalidThemeColor, Theme.parse("background-opacity=0.5\nbackground=#12345z"));

    const rows = [_]struct { bright: bool = true, bold: bool = true, fg: model.Color, text: model.Color }{
        .{ .fg = .{ .palette = 0 }, .text = .{ .palette = 8 } },
        .{ .fg = .{ .palette = 7 }, .text = .{ .palette = 15 } },
        .{ .fg = .{ .palette = 8 }, .text = .{ .palette = 8 } },
        .{ .fg = .{ .palette = 100 }, .text = .{ .palette = 100 } },
        .{ .fg = .{ .rgb = 0x00ff00 }, .text = .{ .rgb = 0x00ff00 } },
        .{ .fg = .default, .text = .default },
        .{ .bold = false, .fg = .{ .palette = 1 }, .text = .{ .palette = 1 } },
        .{ .bright = false, .fg = .{ .palette = 1 }, .text = .{ .palette = 1 } },
    };
    for (rows) |row| {
        const bright: Theme = .{ .bold_bright = row.bright };
        const cell: model.Cell = .{ .fg = row.fg, .flags = .{ .bold = row.bold } };
        try std.testing.expectEqual(row.text, bright.textOf(&cell));
    }
}

test "the extended palette keeps the file's entries and Ghostty's generation fills the rest; off, 16-255 are xterm's and 0-15 never change" {
    const t = try Theme.parse("background=#101418\nforeground=#e0e4e8\npalette=1=#cc3333\npalette=100=#123456\n");
    try std.testing.expect(t.explicit.isSet(100) and t.explicit.isSet(1) and !t.explicit.isSet(101));
    const on = t.extended(true);
    const off = t.extended(false);
    const xterm = defaultPalette();
    var base: ghostty_color.Palette = undefined;
    for (t.palette, &base) |value, *rgb| rgb.* = rgbOf(value);
    const made = ghostty_color.generate256Color(base, t.explicit, rgbOf(t.background), rgbOf(t.foreground), false);
    try std.testing.expectEqual(@as(u24, 0x123456), on.palette[100]);
    try std.testing.expectEqual(@as(u24, (@as(u24, made[101].r) << 16) | (@as(u24, made[101].g) << 8) | made[101].b), on.palette[101]);
    try std.testing.expect(on.palette[101] != xterm[101]);
    // 232 is the grey ramp's first step: bg to fg, so it is near the background.
    try std.testing.expect(luma(on.palette[232]) < 60 and luma(off.palette[232]) == 8);
    try std.testing.expectEqual(xterm[100], off.palette[100]);
    try std.testing.expectEqual(xterm[101], off.palette[101]);
    for (0..16) |i| try std.testing.expectEqual(t.palette[i], on.palette[i]);
    for (0..16) |i| try std.testing.expectEqual(t.palette[i], off.palette[i]);
    try std.testing.expectEqual(@as(u24, 0xcc3333), on.palette[1]);
}

test "Tint with theme off: the chrome is libadwaita's window, text and blue accent" {
    const dark = Theme.neutral(true).chromePalette();
    try std.testing.expectEqual(@as(u24, 0x222226), dark.window);
    try std.testing.expectEqual(@as(u24, 0xffffff), dark.text);
    try std.testing.expect(contrastRatio(dark.accent, dark.panel) >= 3.0);
    const light = Theme.neutral(false).chromePalette();
    try std.testing.expectEqual(@as(u24, 0xfafafb), light.window);
    try std.testing.expectEqual(@as(u24, 0x333338), light.text);
    try std.testing.expect(contrastRatio(light.accent, light.panel) >= 3.0);
}

test "set_theme sends the colours, the palette entries that differ from Ghostty's, and the scheme; two themes that send the same have one fingerprint" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    // nom's built-in palette is Ghostty's, so a theme that keeps it sends
    // no palette.
    for (defaultPalette(), ghostty_color.default) |mine, theirs| try std.testing.expectEqual(mine, (@as(u24, theirs.r) << 16) | (@as(u24, theirs.g) << 8) | theirs.b);
    const plain = try setThemeArgs(arena.allocator(), .{});
    try std.testing.expectEqual(@as(usize, 0), plain.palette.len);
    try std.testing.expectEqualStrings("#ffffff", plain.foreground);
    try std.testing.expectEqualStrings("#000000", plain.background);
    try std.testing.expectEqualStrings("#ffffff", plain.cursor);
    try std.testing.expectEqualStrings("dark", plain.scheme);

    const t = try Theme.parse("background=#eeeeee\nforeground=#222222\npalette=1=#00ff00\npalette=200=#123456\ncursor-color=cell-background\n");
    const args = try setThemeArgs(arena.allocator(), t);
    const payload = try api.payload(arena.allocator(), args);
    try std.testing.expectEqualStrings("{\"foreground\":\"#222222\",\"background\":\"#eeeeee\",\"cursor\":\"#eeeeee\",\"palette\":[\"1=#00ff00\",\"200=#123456\"],\"scheme\":\"light\"}", payload);

    try std.testing.expect(fingerprint(t) != fingerprint(.{}));
    try std.testing.expectEqual(fingerprint(t), fingerprint(try Theme.parse("background=#eeeeee\nforeground=#222222\npalette=1=#00ff00\npalette=200=#123456\ncursor-color=cell-background\n")));
}

test "built-in and parsed selection defaults remain distinct" {
    const built_in: Theme = .{};
    try std.testing.expectEqual(@as(u24, 0x41648c), built_in.selection_background.?.rgb);
    try std.testing.expectEqual(CellColor.cell_foreground, built_in.selection_foreground.?);

    const parsed = try Theme.parse("foreground=#abcdef\n");
    try std.testing.expect(parsed.selection_background == null);
    try std.testing.expect(parsed.selection_foreground == null);
}

test "the chrome keeps the theme's background as its window and its selection's text readable" {
    for ([_]Theme{
        .{ .foreground = 0xd8dee9, .background = 0x222629 },
        .{ .foreground = 0xe6dfee, .background = 0x17131d },
        .{ .foreground = 0x222222, .background = 0xeeeeee },
        .{ .foreground = 0x222222, .background = 0xeeeeee, .selection_foreground = null, .selection_background = null },
        .{ .foreground = 0x808080, .background = 0x808080, .selection_foreground = .{ .rgb = 0x858585 }, .selection_background = .{ .rgb = 0x808080 } },
    }) |theme| {
        const chrome = theme.chromePalette();
        try std.testing.expectEqual(theme.background, chrome.window);
        try std.testing.expect(contrastRatio(chrome.selected_text, chrome.selected) >= 4.5);
    }
}

test "chrome palette follows dark and light themes" {
    const dark = (Theme{ .foreground = 0xe8edf3, .background = 0x101318 }).chromePalette();
    try std.testing.expect(dark.sidebar != 0x191c22);
    try std.testing.expect(dark.panel != dark.window);
    try std.testing.expect(dark.online != dark.error_color);
    try std.testing.expect(contrastRatio(dark.attention, dark.sidebar) >= 3.0);
    try std.testing.expect(dark.attention != dark.error_color);

    const light = (Theme{ .foreground = 0x1b2430, .background = 0xf4f6f8 }).chromePalette();
    try std.testing.expect(light.sidebar != 0x191c22);
    try std.testing.expect(contrastRatio(light.attention, light.sidebar) >= 3.0);

    const themes = @import("themes.zig");
    const Greys = struct { name: []const u8, title: u24, soft: u24, quiet: u24 };
    for ([_]Greys{
        .{ .name = "Catppuccin Mocha", .title = 0xcdd6f4, .soft = 0xa1a7c2, .quiet = 0x8388a0 },
        .{ .name = "Catppuccin Latte", .title = 0x4c4f69, .soft = 0x595b6f, .quiet = 0x696b79 },
        .{ .name = "Rose Pine Dawn", .title = 0x575279, .soft = 0x615c78, .quiet = 0x6f6b7d },
        .{ .name = "Solarized Light", .title = 0x4c5d63, .soft = 0x596669, .quiet = 0x697170 },
        .{ .name = "Tokyo Night Day", .title = 0x2a4a95, .soft = 0x3b5592, .quiet = 0x4f628e },
    }) |want| {
        errdefer std.debug.print("{s}\n", .{want.name});
        const chrome = themes.builtinNamed(want.name).?.chromePalette();
        try std.testing.expectEqual(want.title, chrome.title);
        try std.testing.expectEqual(want.soft, chrome.soft);
        try std.testing.expectEqual(want.quiet, chrome.quiet);
    }
    const tint_off = [_]themes.Builtin{
        .{ .name = "Tint off, dark", .theme = .neutral(true) },
        .{ .name = "Tint off, light", .theme = .neutral(false) },
    };
    for (themes.builtin ++ tint_off) |named| {
        errdefer std.debug.print("{s}\n", .{named.name});
        const chrome = named.theme.chromePalette();
        const on_list: f64 = if (named.theme.isLight()) 4.5 else 3.5;
        try std.testing.expect(contrastRatio(chrome.quiet, chrome.sidebar) >= on_list);
        try std.testing.expect(contrastRatio(chrome.soft, chrome.sidebar) >= on_list);
        try std.testing.expect(contrastRatio(chrome.title, chrome.raised) > contrastRatio(chrome.soft, chrome.raised));
        try std.testing.expect(chrome.raised != chrome.sidebar);
        try std.testing.expect(chrome.raised_pill != chrome.raised);
        try std.testing.expect(chrome.pill != chrome.sidebar);
        if (!named.theme.isLight()) continue;
        try std.testing.expect(contrastRatio(chrome.title, chrome.raised) >= 5.5);
        try std.testing.expect(contrastRatio(chrome.soft, chrome.raised) >= 4.5);
        try std.testing.expect(contrastRatio(chrome.soft, chrome.raised_pill) >= 4.5);
    }
}

test "chrome palette resolves absent and cell-relative selections" {
    const theme: Theme = .{
        .foreground = 0xeeeeee,
        .background = 0x202020,
        .selection_foreground = .cell_foreground,
        .selection_background = .cell_background,
    };
    const chrome = theme.chromePalette();
    try std.testing.expectEqual(theme.foreground, chrome.selected_text);
    try std.testing.expectEqual(theme.background, chrome.selected);
}

test "contrast lifts a low ratio to white on a dark background and black on a light one" {
    try std.testing.expectEqual(@as(u24, 0xffffff), contrasted(0x1e1e2e, 0x1e1e2e, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0xffffff), contrasted(0x000000, 0x000000, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0x000000), contrasted(0xffffff, 0xffffff, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0x000000), contrasted(0xdce0e8, 0xdce0e8, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0xffffff), contrasted(0x1f1f2f, 0x1e1e2e, minimum_ratio));
}

test "contrast leaves exactly the minimum and everything above untouched" {
    try std.testing.expectEqual(@as(u24, 0x123456), contrasted(0x123456, 0x123456, 1.0));
    try std.testing.expectEqual(@as(u24, 0x89b4fa), contrasted(0x89b4fa, 0x1e1e2e, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0xffffff), contrasted(0xffffff, 0x000000, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0x000000), contrasted(0x000000, 0xffffff, minimum_ratio));
}

test "contrast lifts pure yellow on white, whose ratio is under the minimum" {
    try std.testing.expectEqual(@as(u24, 0x000000), contrasted(0xffff00, 0xffffff, minimum_ratio));
    try std.testing.expectEqual(@as(u24, 0xffff00), contrasted(0xffff00, 0xffffff, 1.0));
}

test "contrast exempts ghostty's graphics ranges, one codepoint inside and one just outside each" {
    try std.testing.expect(exempt(0x2500));
    try std.testing.expect(!exempt(0x24FF));
    try std.testing.expect(exempt(0x2580));
    try std.testing.expect(!exempt(0x25A0));
    try std.testing.expect(exempt(0x1FB00));
    try std.testing.expect(!exempt(0x1FAFF));
    try std.testing.expect(exempt(0x1CC00));
    try std.testing.expect(!exempt(0x1CEC0));
    try std.testing.expect(exempt(0xE0B0));
    try std.testing.expect(!exempt(0xE0D8));
    try std.testing.expect(!exempt('A'));
    try std.testing.expect(!exempt(0x2022));
}
