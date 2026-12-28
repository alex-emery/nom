//! What a pane paints besides its grid's cells: the input method's preedit at the cursor, the padding's fill and the pane header's tint.
const std = @import("std");
const model = @import("../term/model.zig");
const config = @import("config.zig");
const fit = @import("../term/fit.zig");
const Theme = @import("theme.zig").Theme;

fn paddingFill(mode: config.Fill, screen: model.ScreenMode) bool {
    return mode == .always or (mode == .automatic and screen == .alternate);
}

pub const Extend = struct { sides: bool = false, up: bool = false, down: bool = false };

pub fn paddingExtend(t: *const Theme, v: *const model.Viewport, mode: config.Fill, edges: fit.Edges) Extend {
    if (!paddingFill(mode, v.screen_mode)) return .{};
    if (mode == .always) return .{ .sides = true, .up = true, .down = true };
    const plain = v.background_override orelse t.background;
    return .{ .sides = true, .up = rowExtends(t, plain, rowBetween(v, edges, edges.top)), .down = rowExtends(t, plain, rowBetween(v, edges, edges.bottom -| 1)) };
}

fn rowBetween(v: *const model.Viewport, edges: fit.Edges, row: u16) []const model.Cell {
    const cells = v.visibleCells();
    const start = @as(usize, row) * v.cols;
    return cells[@min(start + edges.left, cells.len)..@min(start + edges.right, cells.len)];
}

fn rowExtends(t: *const Theme, plain: u24, row: []const model.Cell) bool {
    for (row) |*cell| if (t.resolve(cell.bg, t.background) == plain or powerline(cell)) return false;
    return true;
}

fn powerline(cell: *const model.Cell) bool {
    const text = cell.text();
    if (text.len < 3 or text[0] & 0xf0 != 0xe0) return false;
    return switch (std.unicode.utf8Decode3(text[0..3].*) catch return false) {
        0xE0B0...0xE0C8, 0xE0CA, 0xE0CC...0xE0D2, 0xE0D4 => true,
        else => false,
    };
}

/// A cell's own background: the program's colour, before selection and find.
pub fn background(t: *const Theme, cell: *const model.Cell) u24 {
    return if (cell.flags.inverse) t.resolve(t.textOf(cell), t.foreground) else t.resolve(cell.bg, t.background);
}

/// Include pane header: while the padding fills, the header takes the
/// program's background, the OSC 11 override; null leaves it the
/// theme's.
pub fn headerTint(v: *const model.Viewport, window: config.WindowOptions) ?u24 {
    if (!window.fill_header or !paddingFill(window.fill, v.screen_mode)) return null;
    return v.background_override;
}

/// Where a pane's header sits: above the terminal, taking its space, or
/// over its top while it shows. Floats keep theirs above under every setting,
/// since it is how a float moves.
pub const Seat = enum { above, over };

pub fn headerSeat(mode: config.TitleRow, floating: bool) Seat {
    return if (mode == .always or floating) .above else .over;
}

/// Whether a header is out now: one above always is; one over shows while
/// the pointer is at the pane's top under Show on hover, or while Reveal Pane
/// Header holds it, under hover or hidden alike.
pub fn headerShows(mode: config.TitleRow, floating: bool, pointer_at_top: bool, revealed: bool) bool {
    return headerSeat(mode, floating) == .above or revealed or (mode == .hover and pointer_at_top);
}

/// The active pane highlight's colour and its strength in percent.
pub const Highlight = struct { rgb: u24, percent: u8 };

/// The highlight drawn from its settings: the chrome's accent, the
/// terminal's text colour, or a palette colour.
pub fn highlight(t: *const Theme, accent: u24, p: config.PanesOptions) Highlight {
    const rgb = switch (p.highlight_color) {
        .accent => accent,
        .text => t.foreground,
        else => |n| t.palette[std.fmt.parseInt(u8, @tagName(n), 10) catch unreachable],
    };
    return .{ .rgb = rgb, .percent = p.highlight_opacity };
}

/// The strength in a window that isn't in front: half, as rex's docs say
/// inactive windows dim it further.
pub fn backdrop(h: Highlight) u8 {
    return h.percent / 2;
}

pub const Cell = struct { col: u16, text: []const u8, width: u2 };

/// The preedit's cells and the column its cursor is drawn at.
pub const Preedit = struct { cells: []const Cell, cursor: u16 };

/// The cells `text` covers from column `start` of a grid `cols` wide, with
/// the cursor after `cursor` characters, the input method's index. A
/// character that would pass the right edge, and all after it, are not
/// drawn, and a cursor past the edge stays on the last column.
pub fn preeditCells(text: []const u8, cursor: usize, start: u16, cols: u16, buf: []Cell) Preedit {
    const last = cols -| 1;
    var n: usize = 0;
    var col = start;
    var at: ?u16 = if (cursor == 0) start else null;
    var chars: usize = 0;
    var cell_from: usize = 0;
    const view = std.unicode.Utf8View.init(text) catch return .{ .cells = buf[0..0], .cursor = @min(start, last) };
    var it = view.iterator();
    while (true) {
        const from = it.i;
        const cp = it.nextCodepoint() orelse break;
        const width = @import("ghostty-vt").unicode.codepointWidth(cp);
        if (width == 0) {
            if (n > 0) buf[n - 1].text = text[cell_from..it.i];
        } else {
            if (@as(u32, col) + width > cols or n == buf.len) break;
            cell_from = from;
            buf[n] = .{ .col = col, .text = text[from..it.i], .width = width };
            n += 1;
            col += width;
        }
        chars += 1;
        if (chars == cursor) at = col;
    }
    return .{ .cells = buf[0..n], .cursor = @min(at orelse last, last) };
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "the preedit's cells sit at the cursor, a wide character takes two, and none passes the right edge" {
    var buf: [16]Cell = undefined;
    // Two wide characters at column 3 of 10, the cursor after both or
    // between them.
    try fixture.expectCells(preeditCells("\u{65e5}\u{672c}", 2, 3, 10, &buf), &.{ .{ .col = 3, .text = "\u{65e5}", .width = 2 }, .{ .col = 5, .text = "\u{672c}", .width = 2 } }, 7);
    try fixture.expectCells(preeditCells("\u{65e5}\u{672c}", 1, 3, 10, &buf), &.{ .{ .col = 3, .text = "\u{65e5}", .width = 2 }, .{ .col = 5, .text = "\u{672c}", .width = 2 } }, 5);
    // A combining mark joins its character's cell.
    try fixture.expectCells(preeditCells("e\u{301}x", 2, 0, 10, &buf), &.{ .{ .col = 0, .text = "e\u{301}", .width = 1 }, .{ .col = 1, .text = "x", .width = 1 } }, 1);
    // At the right edge: the wide character that doesn't fit and all after
    // it go, and the cursor stays on the last column.
    try fixture.expectCells(preeditCells("abc\u{65e5}d", 5, 7, 10, &buf), &.{ .{ .col = 7, .text = "a", .width = 1 }, .{ .col = 8, .text = "b", .width = 1 }, .{ .col = 9, .text = "c", .width = 1 } }, 9);
    try fixture.expectCells(preeditCells("\u{65e5}", 1, 9, 10, &buf), &.{}, 9);
    // An empty preedit draws nothing, its cursor where the terminal's is.
    try fixture.expectCells(preeditCells("", 0, 4, 10, &buf), &.{}, 4);
}

test "a header sits above the terminal under Always show and on a float, and over it otherwise, out only while the pointer is at its top or Reveal Pane Header holds it; the highlight takes its colour from its setting and halves in a backdrop window" {
    const rows = [_]struct { mode: config.TitleRow, floating: bool = false, top: bool = false, revealed: bool = false, seat: Seat, shows: bool }{
        .{ .mode = .always, .seat = .above, .shows = true },
        .{ .mode = .hover, .seat = .over, .shows = false },
        .{ .mode = .hover, .top = true, .seat = .over, .shows = true },
        .{ .mode = .hover, .revealed = true, .seat = .over, .shows = true },
        .{ .mode = .hidden, .top = true, .seat = .over, .shows = false },
        .{ .mode = .hidden, .revealed = true, .seat = .over, .shows = true },
        .{ .mode = .hidden, .floating = true, .seat = .above, .shows = true },
        .{ .mode = .hover, .floating = true, .seat = .above, .shows = true },
    };
    for (rows) |row| {
        try testing.expectEqual(row.seat, headerSeat(row.mode, row.floating));
        try testing.expectEqual(row.shows, headerShows(row.mode, row.floating, row.top, row.revealed));
    }
    var t: Theme = .{ .foreground = 0xe0e0e0 };
    t.palette[12] = 0x5c5cff;
    t.palette[1] = 0xcd0000;
    try testing.expectEqual(Highlight{ .rgb = 0x3584e4, .percent = 100 }, highlight(&t, 0x3584e4, .{}));
    try testing.expectEqual(Highlight{ .rgb = 0xe0e0e0, .percent = 60 }, highlight(&t, 0x3584e4, .{ .highlight_color = .text, .highlight_opacity = 60 }));
    const blue = highlight(&t, 0x3584e4, .{ .highlight_color = .@"12", .highlight_opacity = 40 });
    try testing.expectEqual(Highlight{ .rgb = 0x5c5cff, .percent = 40 }, blue);
    try testing.expectEqual(@as(u8, 20), backdrop(blue));
    try testing.expectEqual(@as(u24, 0xcd0000), highlight(&t, 0, .{ .highlight_color = .@"1" }).rgb);
}

test "the padding fills with the edge cells' colours in the alternate screen under automatic, on either under always, never under off, and above or below only when the first or last row facing the padding has no cell there in the program's background and no powerline glyph; the header takes the program's background while it fills, not a cell's" {
    const green: model.Cell = .{ .bg = .{ .rgb = 0x00a000 } };
    const blue: model.Cell = .{ .bg = .{ .palette = 4 } };
    const grey: model.Cell = .{ .bg = .{ .rgb = 0x373737 } };
    var arrow: model.Cell = .{ .bg = .{ .rgb = 0x00a000 }, .len = 3 };
    @memcpy(arrow.bytes[0..3], "\u{E0B0}");
    var emoji: model.Cell = .{ .bg = .{ .rgb = 0x00a000 }, .len = 4 };
    @memcpy(emoji.bytes[0..4], "\u{1F600}");
    var accent: model.Cell = .{ .bg = .{ .rgb = 0x00a000 }, .len = 3 };
    @memcpy(accent.bytes[0..3], "e\u{301}");
    const reverse: model.Cell = .{ .fg = .{ .rgb = 0x00a000 }, .flags = .{ .inverse = true } };
    const all: Extend = .{ .sides = true, .up = true, .down = true };
    const sides_up: Extend = .{ .sides = true, .up = true };
    const t: Theme = .{};
    const rows = [_]struct { fill: config.Fill, screen: model.ScreenMode, header: bool = true, cols: u16 = 2, top: [2]model.Cell = .{ green, blue }, last: [2]model.Cell = .{ green, blue }, edges: ?fit.Edges = null, program: ?u24 = null, extend: Extend, tint: ?u24 }{
        .{ .fill = .off, .screen = .alternate, .program = 0x102030, .extend = .{}, .tint = null },
        .{ .fill = .automatic, .screen = .primary, .program = 0x102030, .extend = .{}, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .extend = all, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .program = 0x102030, .extend = all, .tint = 0x102030 },
        .{ .fill = .always, .screen = .primary, .program = 0x102030, .extend = all, .tint = 0x102030 },
        .{ .fill = .always, .screen = .primary, .header = false, .program = 0x102030, .extend = all, .tint = null },
        .{ .fill = .always, .screen = .alternate, .cols = 1, .program = 0x102030, .extend = all, .tint = 0x102030 },
        .{ .fill = .automatic, .screen = .alternate, .last = .{ grey, .{} }, .extend = sides_up, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .top = .{ grey, .{} }, .extend = .{ .sides = true, .down = true }, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .program = 0x102030, .last = .{ grey, .{ .bg = .{ .rgb = 0x102030 } } }, .extend = sides_up, .tint = 0x102030 },
        .{ .fill = .automatic, .screen = .alternate, .last = .{ arrow, blue }, .extend = sides_up, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .last = .{ emoji, accent }, .extend = all, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .last = .{ reverse, reverse }, .extend = sides_up, .tint = null },
        .{ .fill = .always, .screen = .alternate, .top = .{ grey, .{} }, .last = .{ grey, .{} }, .extend = all, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .last = .{ grey, .{} }, .edges = .{ .left = 0, .top = 0, .right = 2, .bottom = 1 }, .extend = all, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .top = .{ grey, .{} }, .edges = .{ .left = 0, .top = 1, .right = 2, .bottom = 2 }, .extend = all, .tint = null },
        .{ .fill = .automatic, .screen = .alternate, .top = .{ green, .{} }, .last = .{ green, .{} }, .edges = .{ .left = 0, .top = 0, .right = 1, .bottom = 2 }, .extend = all, .tint = null },
    };
    for (rows) |row| {
        var grid = row.top ++ row.last;
        const v: model.Viewport = .{ .cols = row.cols, .rows = 2, .buffer_cells = &grid, .screen_mode = row.screen, .background_override = row.program };
        const edges = row.edges orelse fit.Edges{ .left = 0, .top = 0, .right = row.cols, .bottom = 2 };
        try testing.expectEqual(row.extend, paddingExtend(&t, &v, row.fill, edges));
        try testing.expectEqual(row.tint, headerTint(&v, .{ .fill = row.fill, .fill_header = row.header }));
    }
    var cells = [_]model.Cell{ green, blue };
    cells[0].flags.inverse = true;
    try testing.expectEqual(t.foreground, background(&t, &cells[0]));
    const bright: Theme = .{ .bold_bright = true };
    const inverse_bold: model.Cell = .{ .fg = .{ .palette = 1 }, .flags = .{ .bold = true, .inverse = true } };
    try testing.expectEqual(bright.palette[9], background(&bright, &inverse_bold));
}
