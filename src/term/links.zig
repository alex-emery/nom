//! Links in a terminal's viewport: OSC 8 spans, and plain URLs and paths found in a line's text over the rows the terminal wrapped it on, and the link or the word under a cell.
const std = @import("std");
const model = @import("model.zig");

pub const Span = struct {
    row: u16,
    x_start: u16,
    x_end: u16,
    rows: u16 = 1,
};

/// The link under a cell; the caller owns url.
pub const Link = struct { span: Span, url: []u8 };

/// A plain link in a row's text, by byte offsets.
pub const Match = struct { from: usize, to: usize };

const schemes = [_][]const u8{ "https://", "http://", "mailto:", "file://", "www." };

/// The plain links in text, in order: URLs first, then paths in the text
/// between them, so a URL's path is never a second link.
pub fn scan(a: std.mem.Allocator, text: []const u8, out: *std.ArrayList(Match)) error{OutOfMemory}!void {
    var i: usize = 0;
    var gap: usize = 0;
    while (i < text.len) {
        const end = urlAt(text, i) orelse {
            i += 1;
            continue;
        };
        try paths(a, text, gap, i, out);
        try out.append(a, .{ .from = i, .to = end });
        i = end;
        gap = end;
    }
    try paths(a, text, gap, text.len, out);
}

pub fn at(a: std.mem.Allocator, v: *const model.Viewport, col: u16, row: u16) error{OutOfMemory}!?Link {
    if (col >= v.cols or row >= v.rows) return null;
    const y = v.visible_offset + @as(u32, row);
    for (v.hyperlinks[0..v.hyperlink_count]) |s| if (s.y == y and col >= s.x_start and col < s.x_end)
        return .{ .span = .{ .row = row, .x_start = s.x_start, .x_end = s.x_end }, .url = try a.dupe(u8, s.uri) };
    var first = row;
    while (first > 0 and v.wraps[first - 1]) first -= 1;
    var last = row;
    while (last + 1 < v.rows and v.wraps[last]) last += 1;
    const above: []const u8 = if (first == 0) v.wrapped_above orelse "" else "";
    const cells = v.visibleCells()[@as(usize, first) * v.cols .. (@as(usize, last) + 1) * v.cols];
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.appendSlice(a, above);
    const offsets = try a.alloc(usize, cells.len);
    defer a.free(offsets);
    for (cells, offsets) |*cell, *offset| {
        offset.* = text.items.len;
        if (cell.width != 0) try text.appendSlice(a, cell.text());
    }
    const shown = text.items.len;
    if (last + 1 == v.rows) try text.appendSlice(a, v.wrapped_below orelse "");
    var matches: std.ArrayList(Match) = .empty;
    defer matches.deinit(a);
    try scan(a, text.items, &matches);
    const hit = @as(usize, row - first) * v.cols + col;
    const origin = (@as(u64, v.visible_offset) + first) * v.cols;
    for (matches.items) |m| {
        if (m.to <= above.len or m.from >= shown) continue;
        const start = columnAt(offsets, m.from);
        const head = columnAt(offsets, m.to - 1);
        const end = head + @max(cells[head].width, 1);
        if (hit < start or hit >= end) continue;
        for (v.hyperlinks[0..v.hyperlink_count]) |s| {
            const line = @as(u64, s.y) * v.cols;
            if (line + s.x_start < origin + end and origin + start < line + s.x_end) return null;
        }
        const tail = end - 1;
        return .{ .span = .{
            .row = @intCast(first + start / v.cols),
            .x_start = @intCast(start % v.cols),
            .x_end = @intCast(tail % v.cols + 1),
            .rows = @intCast(tail / v.cols - start / v.cols + 1),
        }, .url = try a.dupe(u8, text.items[m.from..m.to]) };
    }
    return null;
}

pub fn wordAt(a: std.mem.Allocator, v: *const model.Viewport, col: u16, row: u16) error{OutOfMemory}!?[]u8 {
    if (col >= v.cols or row >= v.rows) return null;
    const cells = v.visibleCells()[@as(usize, row) * v.cols ..][0..v.cols];
    var from: usize = col;
    var to: usize = col;
    while (to < cells.len and inWord(&cells[to])) to += 1;
    if (to == col) return null;
    while (from > 0 and inWord(&cells[from - 1])) from -= 1;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    for (cells[from..to]) |*cell| try text.appendSlice(a, cell.text());
    const word = std.mem.sliceTo(text.items, ':');
    const name = word[0..trimmed(word)];
    return if (name.len > 0) try a.dupe(u8, name) else null;
}

/// The end of a URL starting at i, after trimming what reads as the
/// sentence's and not the URL's.
fn urlAt(text: []const u8, i: usize) ?usize {
    if (i > 0 and !urlBoundary(text[i - 1])) return null;
    for (schemes) |scheme| if (std.mem.startsWith(u8, text[i..], scheme)) {
        const body = i + scheme.len;
        if (body >= text.len) return null;
        const first = text[body];
        if (!std.ascii.isAlphanumeric(first) and !(first == '/' and std.mem.eql(u8, scheme, "file://"))) return null;
        var end = body;
        while (end < text.len and isUrlByte(text[end])) end += 1;
        end = i + trimmed(text[i..end]);
        return if (end > body) end else null;
    };
    return null;
}

/// Paths in text[from..to]: "/" or "~/" where a word starts, and at least
/// one path character after it.
fn paths(a: std.mem.Allocator, text: []const u8, from: usize, to: usize, out: *std.ArrayList(Match)) error{OutOfMemory}!void {
    var i = from;
    while (i < to) {
        const lead: usize = if (text[i] == '/') 1 else if (std.mem.startsWith(u8, text[i..to], "~/")) 2 else 0;
        if (lead == 0 or (i > 0 and !pathBoundary(text[i - 1]))) {
            i += 1;
            continue;
        }
        var end = i + lead;
        while (end < to and isPathByte(text[end])) end += 1;
        // "/http://x" is a URL that missed its word's start, not a path.
        const url_like = std.mem.startsWith(u8, text[end..to], "://");
        end = i + trimmed(text[i..end]);
        if (!url_like and std.mem.indexOfNone(u8, text[i + lead .. end], "/") != null) {
            try out.append(a, .{ .from = i, .to = end });
            i = end;
        } else i += 1;
    }
}

/// The length of a link with trailing punctuation trimmed: a closing
/// bracket stays when it closes one the link opened.
fn trimmed(link: []const u8) usize {
    var n = link.len;
    while (n > 0) : (n -= 1) {
        const last = link[n - 1];
        if (std.mem.indexOfScalar(u8, ".,;:!?'\"", last) != null) continue;
        const open: u8 = switch (last) {
            ')' => '(',
            ']' => '[',
            '}' => '{',
            else => break,
        };
        if (std.mem.count(u8, link[0..n], &.{last}) <= std.mem.count(u8, link[0..n], &.{open})) break;
    }
    return n;
}

fn urlBoundary(byte: u8) bool {
    return !isUrlByte(byte) or std.mem.indexOfScalar(u8, "([{'=", byte) != null;
}

fn pathBoundary(byte: u8) bool {
    return std.ascii.isWhitespace(byte) or std.mem.indexOfScalar(u8, "([{'\"=<,", byte) != null;
}

fn wordBoundary(byte: u8) bool {
    return pathBoundary(byte) or std.mem.indexOfScalar(u8, ")]}>|`", byte) != null;
}

fn inWord(cell: *const model.Cell) bool {
    return cell.width == 0 or (cell.len > 0 and !wordBoundary(cell.bytes[0]));
}

fn isUrlByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~:/?#[]@!$&'()*+,;=%", byte) != null;
}

/// A file name's bytes, without the ":12:3" a compiler adds after it.
fn isPathByte(byte: u8) bool {
    return byte >= 0x80 or std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~/+@%,()[]{}", byte) != null;
}

/// The column holding byte index: a wide cell's second column shares its
/// first's text, so the last column at or before the byte.
fn columnAt(offsets: []const usize, byte_index: usize) usize {
    var low: usize = 0;
    var high = offsets.len;
    while (low + 1 < high) {
        const mid = (low + high) / 2;
        if (offsets[mid] <= byte_index) low = mid else high = mid;
    }
    return low;
}

const testing = std.testing;
const test_term = @import("test_term.zig");

test "the scan finds web, mail and file URLs and paths at a word's start, and trims what belongs to the sentence" {
    const rows = [_]struct { text: []const u8, want: []const []const u8 }{
        .{ .text = "see https://example.org/a, docs", .want = &.{"https://example.org/a"} },
        .{ .text = "(https://en.wikipedia.org/wiki/Foo_(bar)) and https://example.org/a(b)c.", .want = &.{ "https://en.wikipedia.org/wiki/Foo_(bar)", "https://example.org/a(b)c" } },
        .{ .text = "foohttps://example.org xwww.example.org https:// http://-x /http://example.org", .want = &.{} },
        .{ .text = "go to www.example.org/x. or url=https://a.example/b?c=d&e#f", .want = &.{ "www.example.org/x", "https://a.example/b?c=d&e#f" } },
        .{ .text = "write mailto:me@example.org.", .want = &.{"mailto:me@example.org"} },
        .{ .text = "open file:///etc/hosts or file://host/share now", .want = &.{ "file:///etc/hosts", "file://host/share" } },
        .{ .text = "src/a.zig:3 at /home/u/a.zig:12:3: and ~/notes.txt.", .want = &.{ "/home/u/a.zig", "~/notes.txt" } },
        .{ .text = "a/b and 1/2 and / alone and ~/ and ~x and //", .want = &.{} },
        .{ .text = "'/tmp/a b' (/var/log) \"~/x\"", .want = &.{ "/tmp/a", "/var/log", "~/x" } },
        .{ .text = "https://a.example/b/c /tmp/x", .want = &.{ "https://a.example/b/c", "/tmp/x" } },
        .{ .text = "'https://q.example/' [https://r.example]", .want = &.{ "https://q.example/", "https://r.example" } },
    };
    var found: std.ArrayList(Match) = .empty;
    defer found.deinit(testing.allocator);
    for (rows) |row| {
        found.clearRetainingCapacity();
        try scan(testing.allocator, row.text, &found);
        errdefer std.debug.print("in \"{s}\": found {d}\n", .{ row.text, found.items.len });
        try testing.expectEqual(row.want.len, found.items.len);
        for (row.want, found.items) |want, m| try testing.expectEqualStrings(want, row.text[m.from..m.to]);
    }
}

test "the link under a cell: a plain URL over every column it covers, wide cells too; one wrapped over rows or out of view whole, but not over a line's end; an OSC 8 span's target, which wins over a plain URL it shares cells with; and the word under one, without its quotes, brackets, punctuation or anything from its first colon, and none on a cell with no text" {
    const a = testing.allocator;
    // Scrolled back a row: the spans' rows count from the buffer's start.
    var view = try model.Viewport.init(a, .{ .cols = 40, .rows = 2, .visible_offset = 1 });
    defer view.deinit();
    test_term.put(&view, 0, 0, "日 https://example.org/a, docs");
    test_term.put(&view, 1, 0, "manual https://x.example/y ~/z");
    try view.ensureHyperlinks(a, 2);
    view.hyperlinks[0] = .{ .x_start = 0, .x_end = 6, .y = 2, .uri = try a.dupe(u8, "mailto:admin@example.org") };
    view.hyperlinks[1] = .{ .x_start = 7, .x_end = 12, .y = 2, .uri = try a.dupe(u8, "https://osc.example") };
    view.hyperlink_count = 2;
    const rows = [_]struct { col: u16, row: u16, want: ?[]const u8, span: Span = undefined }{
        .{ .col = 3, .row = 0, .want = "https://example.org/a", .span = .{ .row = 0, .x_start = 3, .x_end = 24 } },
        .{ .col = 23, .row = 0, .want = "https://example.org/a", .span = .{ .row = 0, .x_start = 3, .x_end = 24 } },
        .{ .col = 1, .row = 0, .want = null },
        .{ .col = 2, .row = 0, .want = null },
        .{ .col = 24, .row = 0, .want = null },
        .{ .col = 0, .row = 1, .want = "mailto:admin@example.org", .span = .{ .row = 1, .x_start = 0, .x_end = 6 } },
        .{ .col = 6, .row = 1, .want = null },
        .{ .col = 11, .row = 1, .want = "https://osc.example", .span = .{ .row = 1, .x_start = 7, .x_end = 12 } },
        .{ .col = 20, .row = 1, .want = null },
        .{ .col = 28, .row = 1, .want = "~/z", .span = .{ .row = 1, .x_start = 27, .x_end = 30 } },
        .{ .col = 0, .row = 2, .want = null },
        .{ .col = 40, .row = 0, .want = null },
    };
    for (rows) |row| {
        errdefer std.debug.print("at ({d}, {d})\n", .{ row.col, row.row });
        const got = try at(a, &view, row.col, row.row);
        defer if (got) |held| a.free(held.url);
        const want = row.want orelse {
            try testing.expect(got == null);
            continue;
        };
        try testing.expectEqualStrings(want, got.?.url);
        try testing.expectEqual(row.span, got.?.span);
    }
    var wrapped = try model.Viewport.init(a, .{ .cols = 10, .rows = 12 });
    defer wrapped.deinit();
    for ([_][]const u8{ "https://ex", "ample.org/", "abc done", "go /tmp/aa", "bb and /va", "r/log", "see /tmp/", "日本 end", "https://os", "c.example", "https://t.", "example x" }, 0..) |text, y|
        test_term.put(&wrapped, y, 0, text);
    for ([_]usize{ 0, 1, 4, 6, 8, 10 }) |y| wrapped.wraps[y] = true;
    wrapped.buffer_cells[6 * 10 + 9].len = 0;
    try wrapped.ensureHyperlinks(a, 1);
    wrapped.hyperlinks[0] = .{ .x_start = 0, .x_end = 2, .y = 9, .uri = try a.dupe(u8, "https://target.example") };
    wrapped.hyperlink_count = 1;
    const three: Span = .{ .row = 0, .x_start = 0, .x_end = 3, .rows = 3 };
    const path: Span = .{ .row = 4, .x_start = 7, .x_end = 5, .rows = 2 };
    const wide: Span = .{ .row = 6, .x_start = 4, .x_end = 4, .rows = 2 };
    const two: Span = .{ .row = 10, .x_start = 0, .x_end = 7, .rows = 2 };
    for ([_]struct { col: u16, row: u16, want: ?[]const u8, span: Span = undefined }{
        .{ .col = 0, .row = 0, .want = "https://example.org/abc", .span = three },
        .{ .col = 5, .row = 1, .want = "https://example.org/abc", .span = three },
        .{ .col = 2, .row = 2, .want = "https://example.org/abc", .span = three },
        .{ .col = 3, .row = 2, .want = null },
        .{ .col = 9, .row = 3, .want = "/tmp/aa", .span = .{ .row = 3, .x_start = 3, .x_end = 10 } },
        .{ .col = 0, .row = 4, .want = null },
        .{ .col = 7, .row = 4, .want = "/var/log", .span = path },
        .{ .col = 4, .row = 5, .want = "/var/log", .span = path },
        .{ .col = 4, .row = 6, .want = "/tmp/日本", .span = wide },
        .{ .col = 9, .row = 6, .want = "/tmp/日本", .span = wide },
        .{ .col = 3, .row = 7, .want = "/tmp/日本", .span = wide },
        .{ .col = 0, .row = 8, .want = null },
        .{ .col = 5, .row = 9, .want = null },
        .{ .col = 0, .row = 9, .want = "https://target.example", .span = .{ .row = 9, .x_start = 0, .x_end = 2 } },
        .{ .col = 0, .row = 10, .want = "https://t.example", .span = two },
        .{ .col = 6, .row = 11, .want = "https://t.example", .span = two },
    }) |row| {
        errdefer std.debug.print("wrapped at ({d}, {d})\n", .{ row.col, row.row });
        const got = try at(a, &wrapped, row.col, row.row);
        defer if (got) |held| a.free(held.url);
        const want = row.want orelse {
            try testing.expect(got == null);
            continue;
        };
        try testing.expectEqualStrings(want, got.?.url);
        try testing.expectEqual(row.span, got.?.span);
    }
    var cells: [10]model.Cell = undefined;
    var wraps = [_]bool{true};
    var middle: model.Viewport = .{ .cols = 10, .rows = 1, .buffer_cells = &cells, .wraps = &wraps };
    for ([_]struct { col: u16 = 0, shown: []const u8 = "ample.org/", above: ?[:0]const u8 = null, below: ?[:0]const u8 = null, want: ?[]const u8 }{
        .{ .above = "go https://ex", .below = "abc done", .want = "https://example.org/abc" },
        .{ .shown = "plain text", .above = "https://a.example ", .want = null },
        .{ .col = 9, .shown = "plain text", .below = " https://b.example", .want = null },
    }) |case| {
        errdefer std.debug.print("off view: \"{?s}\" then \"{?s}\"\n", .{ case.above, case.below });
        test_term.put(&middle, 0, 0, case.shown);
        middle.wrapped_above = case.above;
        middle.wrapped_below = case.below;
        const got = try at(a, &middle, case.col, 0);
        defer if (got) |held| a.free(held.url);
        try testing.expectEqualDeep(case.want, if (got) |held| @as(?[]const u8, held.url) else null);
        if (got) |held| try testing.expectEqual(Span{ .row = 0, .x_start = 0, .x_end = 10 }, held.span);
    }
    var screen = try model.Viewport.init(a, .{ .cols = 40, .rows = 4 });
    defer screen.deinit();
    test_term.put(&screen, 0, 0, "notes.md  src/a.zig:3  -rf");
    test_term.put(&screen, 1, 0, "Update(src/a.zig) \"in b.zig\" p=c.zig|d");
    test_term.put(&screen, 2, 0, "a.zig:12:3: e.zig:const see f.md.");
    test_term.put(&screen, 3, 0, "日本.txt `g.sh` [h.c] :7");
    screen.buffer_cells[26].len = 0;
    const words = [_]struct { col: u16, row: u16, want: ?[]const u8 }{
        .{ .col = 0, .row = 0, .want = "notes.md" },
        .{ .col = 8, .row = 0, .want = null },
        .{ .col = 20, .row = 0, .want = "src/a.zig" },
        .{ .col = 24, .row = 0, .want = "-rf" },
        .{ .col = 26, .row = 0, .want = null },
        .{ .col = 39, .row = 0, .want = null },
        .{ .col = 2, .row = 1, .want = "Update" },
        .{ .col = 10, .row = 1, .want = "src/a.zig" },
        .{ .col = 16, .row = 1, .want = null },
        .{ .col = 23, .row = 1, .want = "b.zig" },
        .{ .col = 32, .row = 1, .want = "c.zig" },
        .{ .col = 37, .row = 1, .want = "d" },
        .{ .col = 3, .row = 2, .want = "a.zig" },
        .{ .col = 14, .row = 2, .want = "e.zig" },
        .{ .col = 29, .row = 2, .want = "f.md" },
        .{ .col = 3, .row = 3, .want = "日本.txt" },
        .{ .col = 11, .row = 3, .want = "g.sh" },
        .{ .col = 17, .row = 3, .want = "h.c" },
        .{ .col = 22, .row = 3, .want = null },
        .{ .col = 40, .row = 0, .want = null },
        .{ .col = 0, .row = 4, .want = null },
    };
    for (words) |row| {
        errdefer std.debug.print("word at ({d}, {d})\n", .{ row.col, row.row });
        const got = try wordAt(a, &screen, row.col, row.row);
        defer if (got) |held| a.free(held);
        try testing.expectEqualDeep(row.want, @as(?[]const u8, got));
    }
}
