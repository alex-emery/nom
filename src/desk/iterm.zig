//! Reads an iTerm colour file (a plist of colour dictionaries) and writes it as the Ghostty theme file nom keeps, so Import takes either.
const std = @import("std");

pub const Error = error{InvalidItermTheme};

/// Whether the bytes are a plist rather than a Ghostty theme.
pub fn isIterm(bytes: []const u8) bool {
    return std.mem.indexOf(u8, bytes[0..@min(bytes.len, 2048)], "<plist") != null;
}

/// The Ghostty theme keys iTerm's colours go to.
const Slot = union(enum) { ansi: u8, key: []const u8 };

fn slotOf(name: []const u8) ?Slot {
    if (std.mem.startsWith(u8, name, "Ansi ") and std.mem.endsWith(u8, name, " Color")) {
        const n = std.fmt.parseInt(u8, name["Ansi ".len .. name.len - " Color".len], 10) catch return null;
        return if (n < 16) .{ .ansi = n } else null;
    }
    const keys = [_][2][]const u8{
        .{ "Foreground Color", "foreground" },
        .{ "Background Color", "background" },
        .{ "Cursor Color", "cursor-color" },
        .{ "Cursor Text Color", "cursor-text" },
        .{ "Selection Color", "selection-background" },
        .{ "Selected Text Color", "selection-foreground" },
    };
    for (keys) |k| if (std.mem.eql(u8, k[0], name)) return .{ .key = k[1] };
    return null;
}

/// A theme file's text in Ghostty's form, from an iTerm colour file: the
/// sixteen "Ansi N Color" entries as palette lines, then foreground,
/// background, cursor, cursor text, selection and selected text. A colour
/// in another colour space is converted to sRGB; the rest of the file is skipped.
pub fn toGhostty(a: std.mem.Allocator, source: []const u8) (Error || error{OutOfMemory})![]u8 {
    var scan: PlistScan = .{ .source = source };
    try scan.expect("plist", false);
    try scan.expect("dict", false);
    var ansi: [16]?u24 = @splat(null);
    var named: [6]?u24 = @splat(null);
    const order = [_][]const u8{ "background", "foreground", "cursor-color", "cursor-text", "selection-background", "selection-foreground" };
    while (true) {
        const tag = try scan.next();
        if (tag.close) {
            if (!std.mem.eql(u8, tag.name, "dict")) return error.InvalidItermTheme;
            break;
        }
        if (!std.mem.eql(u8, tag.name, "key") or tag.empty) return error.InvalidItermTheme;
        const name = std.mem.trim(u8, try scan.text(), " \t\r\n");
        try scan.expect("key", true);
        const slot = slotOf(name) orelse {
            try scan.skipValue();
            continue;
        };
        const value = try scan.color();
        switch (slot) {
            .ansi => |n| ansi[n] = value,
            .key => |k| for (order, 0..) |o, i| if (std.mem.eql(u8, o, k)) {
                named[i] = value;
            },
        }
    }
    var out: std.ArrayList(u8) = .empty;
    for (ansi, 0..) |held, n| if (held) |v| try out.print(a, "palette = {d}=#{x:0>6}\n", .{ n, v });
    for (named, order) |held, key| if (held) |v| try out.print(a, "{s} = #{x:0>6}\n", .{ key, v });
    if (out.items.len == 0) return error.InvalidItermTheme;
    return out.items;
}

const ItermColorSpace = enum {
    srgb,
    p3,
    calibrated,

    fn named(text: []const u8) ItermColorSpace {
        if (std.mem.eql(u8, text, "sRGB")) return .srgb;
        if (std.mem.eql(u8, text, "P3")) return .p3;
        return .calibrated;
    }

    fn toSrgb(self: ItermColorSpace, components: [3]f64) [3]f64 {
        const linear: [3]f64, const matrix: Matrix3 = switch (self) {
            .srgb => return components,
            .p3 => .{ .{ srgbDecode(components[0]), srgbDecode(components[1]), srgbDecode(components[2]) }, p3_to_srgb },
            .calibrated => .{ .{
                std.math.pow(f64, components[0], generic_rgb_gamma),
                std.math.pow(f64, components[1], generic_rgb_gamma),
                std.math.pow(f64, components[2], generic_rgb_gamma),
            }, generic_rgb_to_srgb },
        };
        var result: [3]f64 = undefined;
        for (matrix, 0..) |row, index| {
            const mixed = row[0] * linear[0] + row[1] * linear[1] + row[2] * linear[2];
            result[index] = std.math.clamp(srgbEncode(mixed), 0, 1);
        }
        return result;
    }
};

const Matrix3 = [3][3]f64;

fn multiply(a: Matrix3, b: Matrix3) Matrix3 {
    var out: Matrix3 = undefined;
    for (0..3) |i| {
        for (0..3) |j| out[i][j] = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    }
    return out;
}

fn invert(m: Matrix3) Matrix3 {
    const cofactor = struct {
        fn of(n: Matrix3, r: usize, c: usize) f64 {
            const r0 = (r + 1) % 3;
            const r1 = (r + 2) % 3;
            const c0 = (c + 1) % 3;
            const c1 = (c + 2) % 3;
            return n[r0][c0] * n[r1][c1] - n[r0][c1] * n[r1][c0];
        }
    }.of;
    const determinant = m[0][0] * cofactor(m, 0, 0) + m[0][1] * cofactor(m, 0, 1) + m[0][2] * cofactor(m, 0, 2);
    var out: Matrix3 = undefined;
    for (0..3) |i| {
        for (0..3) |j| out[i][j] = cofactor(m, j, i) / determinant;
    }
    return out;
}

fn colorants(red: [3]u32, green: [3]u32, blue: [3]u32) Matrix3 {
    var out: Matrix3 = undefined;
    for (0..3) |i| out[i] = .{ fixed(red[i]), fixed(green[i]), fixed(blue[i]) };
    return out;
}

fn fixed(value: u32) f64 {
    return @as(f64, @floatFromInt(value)) / 65536.0;
}

fn fromChromaticities(primaries: [3][2]f64, white: [2]f64) Matrix3 {
    var columns: Matrix3 = undefined;
    for (primaries, 0..) |xy, j| {
        columns[0][j] = xy[0] / xy[1];
        columns[1][j] = 1;
        columns[2][j] = (1 - xy[0] - xy[1]) / xy[1];
    }
    const white_xyz = [3]f64{ white[0] / white[1], 1, (1 - white[0] - white[1]) / white[1] };
    const inverse = invert(columns);
    var out: Matrix3 = undefined;
    for (0..3) |j| {
        const scale = inverse[j][0] * white_xyz[0] + inverse[j][1] * white_xyz[1] + inverse[j][2] * white_xyz[2];
        for (0..3) |i| out[i][j] = columns[i][j] * scale;
    }
    return out;
}

const generic_rgb_gamma: f64 = 1.80078125;
const generic_rgb_d50 = colorants(.{ 0x744d, 0x3dee, 0x03d0 }, .{ 0x5a75, 0xac73, 0x1734 }, .{ 0x281a, 0x159f, 0xb836 });
const srgb_d50 = colorants(.{ 0x6fa2, 0x38f5, 0x0390 }, .{ 0x6299, 0xb785, 0x18da }, .{ 0x24a0, 0x0f84, 0xb6cf });
const generic_rgb_to_srgb = multiply(invert(srgb_d50), generic_rgb_d50);

const d65_white = [2]f64{ 0.3127, 0.3290 };
const p3_to_srgb = multiply(
    invert(fromChromaticities(.{ .{ 0.640, 0.330 }, .{ 0.300, 0.600 }, .{ 0.150, 0.060 } }, d65_white)),
    fromChromaticities(.{ .{ 0.680, 0.320 }, .{ 0.265, 0.690 }, .{ 0.150, 0.060 } }, d65_white),
);

fn srgbDecode(value: f64) f64 {
    if (value <= 0.04045) return value / 12.92;
    return std.math.pow(f64, (value + 0.055) / 1.055, 2.4);
}

fn srgbEncode(value: f64) f64 {
    if (value <= 0.0031308) return value * 12.92;
    return 1.055 * std.math.pow(f64, value, 1.0 / 2.4) - 0.055;
}

const max_plist_nesting = 32;

const PlistScan = struct {
    source: []const u8,
    at: usize = 0,
    depth: usize = 0,

    const Tag = struct { name: []const u8, close: bool, empty: bool };

    fn inert(self: *PlistScan) Error!void {
        while (self.at < self.source.len) {
            const rest = self.source[self.at..];
            if (std.ascii.isWhitespace(rest[0])) {
                self.at += 1;
            } else if (std.mem.startsWith(u8, rest, "<!--")) {
                self.at = (std.mem.indexOfPos(u8, self.source, self.at, "-->") orelse return error.InvalidItermTheme) + 3;
            } else if (std.mem.startsWith(u8, rest, "<?")) {
                self.at = (std.mem.indexOfPos(u8, self.source, self.at, "?>") orelse return error.InvalidItermTheme) + 2;
            } else if (std.mem.startsWith(u8, rest, "<!")) {
                self.at = (std.mem.indexOfScalarPos(u8, self.source, self.at, '>') orelse return error.InvalidItermTheme) + 1;
            } else break;
        }
    }

    fn next(self: *PlistScan) Error!Tag {
        try self.inert();
        if (self.at >= self.source.len or self.source[self.at] != '<') return error.InvalidItermTheme;
        self.at += 1;
        var close = false;
        if (self.at < self.source.len and self.source[self.at] == '/') {
            close = true;
            self.at += 1;
        }
        const start = self.at;
        while (self.at < self.source.len and isNameByte(self.source[self.at])) self.at += 1;
        const name = self.source[start..self.at];
        if (name.len == 0) return error.InvalidItermTheme;
        var empty = false;
        while (self.at < self.source.len) : (self.at += 1) {
            const held = self.source[self.at];
            if (held == '>') {
                empty = self.source[self.at - 1] == '/';
                self.at += 1;
                return .{ .name = name, .close = close, .empty = empty };
            }
            if (held == '<') return error.InvalidItermTheme;
        }
        return error.InvalidItermTheme;
    }

    fn text(self: *PlistScan) Error![]const u8 {
        try self.inert();
        const end = std.mem.indexOfScalarPos(u8, self.source, self.at, '<') orelse return error.InvalidItermTheme;
        const held = self.source[self.at..end];
        self.at = end;
        return held;
    }

    fn expect(self: *PlistScan, name: []const u8, closing: bool) Error!void {
        const tag = try self.next();
        if (tag.close != closing or tag.empty or !std.mem.eql(u8, tag.name, name)) return error.InvalidItermTheme;
    }

    fn color(self: *PlistScan) Error!u24 {
        try self.expect("dict", false);
        var channels: [3]?f64 = .{ null, null, null };
        var space: ItermColorSpace = .calibrated;
        while (true) {
            const tag = try self.next();
            if (tag.close) {
                if (!std.mem.eql(u8, tag.name, "dict")) return error.InvalidItermTheme;
                break;
            }
            if (!std.mem.eql(u8, tag.name, "key")) return error.InvalidItermTheme;
            const name = std.mem.trim(u8, try self.text(), " \t\r\n");
            try self.expect("key", true);
            const value = try self.next();
            if (value.close or value.empty) return error.InvalidItermTheme;
            const held_text = try self.text();
            const digits = std.mem.trim(u8, held_text, " \t\r\n");
            try self.expect(value.name, true);
            if (std.mem.eql(u8, name, "Color Space")) {
                if (std.mem.eql(u8, value.name, "string")) space = ItermColorSpace.named(held_text);
                continue;
            }
            if (!std.mem.eql(u8, value.name, "real") and !std.mem.eql(u8, value.name, "integer")) continue;
            const component = std.fmt.parseFloat(f64, digits) catch return error.InvalidItermTheme;
            if (!std.math.isFinite(component)) return error.InvalidItermTheme;
            if (std.mem.eql(u8, name, "Red Component")) {
                channels[0] = component;
            } else if (std.mem.eql(u8, name, "Green Component")) {
                channels[1] = component;
            } else if (std.mem.eql(u8, name, "Blue Component")) {
                channels[2] = component;
            }
        }
        var bounded: [3]f64 = undefined;
        for (channels, &bounded) |component, *held| {
            held.* = std.math.clamp(component orelse return error.InvalidItermTheme, 0, 1);
        }
        var result: u24 = 0;
        for (space.toSrgb(bounded), [_]u5{ 16, 8, 0 }) |component, shift| {
            result |= @as(u24, @intFromFloat(@round(component * 255))) << shift;
        }
        return result;
    }

    fn skipValue(self: *PlistScan) Error!void {
        const open = try self.next();
        if (open.close) return error.InvalidItermTheme;
        if (!open.empty) try self.skipThrough(open.name);
    }

    fn skipThrough(self: *PlistScan, name: []const u8) Error!void {
        if (self.depth >= max_plist_nesting) return error.InvalidItermTheme;
        self.depth += 1;
        defer self.depth -= 1;
        while (true) {
            _ = try self.text();
            const tag = try self.next();
            if (tag.close) {
                if (!std.mem.eql(u8, tag.name, name)) return error.InvalidItermTheme;
                return;
            }
            if (tag.empty) continue;
            try self.skipThrough(tag.name);
        }
    }
};

fn isNameByte(held: u8) bool {
    return std.ascii.isAlphanumeric(held) or held == '-' or held == '_' or held == ':' or held == '.';
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "an iTerm colour file is read key by key into a Ghostty theme: sRGB as written, other colour spaces converted and clamped, other keys and nesting skipped, and a file that isn't a plist of colours says so" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict>\n<!-- a comment -->";
    const text = try std.fmt.allocPrint(a, "{s}<key>Ansi 1 Color</key>{s}<key>Badge Color</key><dict><key>Nested</key><array><true/><string>x</string></array></dict><key>Ansi 0 Color</key>{s}<key>Ansi 16 Color</key>{s}<key>Background Color</key>{s}<key>Foreground Color</key>{s}<key>Cursor Color</key>{s}<key>Selected Text Color</key>{s}<key>Cursor Guide Color</key><true/></dict></plist>", .{
        head,
        try fixture.colorDict(a, "sRGB", "1", "0", "0"),
        try fixture.colorDict(a, "sRGB", "0", "0", "0"),
        try fixture.colorDict(a, "sRGB", "1", "1", "1"),
        try fixture.colorDict(a, "sRGB", "0.0627450980392157", "0.0941176470588235", "0.125490196078431"),
        try fixture.colorDict(a, "P3", "1", "1", "1"),
        try fixture.colorDict(a, "P3", "1", "0", "0"),
        try fixture.colorDict(a, "Calibrated", "1", "1", "1"),
    });
    const got = try toGhostty(a, text);
    // Palette lines in order, Ansi 16 is not a palette entry, and the keys follow.
    try testing.expectEqualStrings("palette = 0=#000000\npalette = 1=#ff0000\nbackground = #101820\nforeground = #ffffff\ncursor-color = #ff0000\nselection-foreground = #ffffff\n", got);
    // What it writes is a theme Ghostty's reader takes.
    const Theme = @import("theme.zig").Theme;
    const theme = try Theme.parse(got);
    try testing.expectEqual(@as(u24, 0x101820), theme.background);
    try testing.expectEqual(@as(u24, 0xff0000), theme.palette[1]);
    try testing.expect(isIterm(text) and !isIterm("background = #101820\n"));
    // Not a plist, a plist with no colours of ours, and a cut one.
    try testing.expectError(error.InvalidItermTheme, toGhostty(a, "background = #101820\n"));
    try testing.expectError(error.InvalidItermTheme, toGhostty(a, "<plist version=\"1.0\"><dict><key>Badge Color</key><true/></dict></plist>"));
    try testing.expectError(error.InvalidItermTheme, toGhostty(a, text[0 .. text.len / 2]));
    try testing.expectError(error.InvalidItermTheme, toGhostty(a, "<plist><dict><key>Background Color</key><dict><key>Red Component</key><real>x</real></dict></dict></plist>"));
}
