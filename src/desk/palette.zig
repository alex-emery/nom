//! The command palette's ranking: which items hold the typed words, in the title, as its initials or in the hidden words, and which titles only match loosely, the letters each match marks, and the list, the rows under each group and heading together, the groups by their best row, Tabs ahead of those that hold the words as well, the Command Palette's shorter titles first, and the row a list highlights.
const std = @import("std");

pub const Group = enum { tabs, sessions, commands };

/// The title's matched byte positions, drawn bold.
pub const Hits = std.StaticBitSet(128);

pub const Item = struct {
    title: []const u8,
    /// Searched, never shown: an action's keywords and name.
    words: []const u8 = "",
    /// The second line: an action's description, a tab's host and session,
    /// a session's host, a pick's subtitle.
    detail: []const u8 = "",
    group: Group = .commands,
    /// At the right: a chord, or a pick's detail.
    chord: []const u8 = "",
    /// Opens a list: the › mark.
    opens: bool = false,
    icon: [:0]const u8 = "",
    /// The blue dot after the title of a session that needs attention.
    dot: bool = false,
    /// Grey, after the title: a tab's directory, an Activity row's session.
    dim: []const u8 = "",
    /// Go to Anything's: the segment the item lists in, and its headings, a
    /// host or a group, with the host's icon, then a session; `adds` puts New
    /// Session on the first.
    segment: u2 = 0,
    head: []const u8 = "",
    head_icon: [:0]const u8 = "",
    sub: []const u8 = "",
    adds: bool = false,
    setting: ?enum { flips, asks } = null,
};

const Match = struct { score: u32, hits: Hits };

/// How well a query matches a text: every query character in order, case
/// folded; a word's start and a run of matches score higher. Null when it
/// doesn't match.
pub fn score(query: []const u8, text: []const u8) ?u32 {
    return (match(query, text) orelse return null).score;
}

const title_holds = std.math.maxInt(u32);
const tier = 1 << 16;
const title_initials = title_holds - tier;
const words_hold = title_initials - tier;

fn found(query: []const u8, item: Item, inside: bool) ?Match {
    var m: Match = .{ .score = title_holds, .hits = .empty };
    var typed = std.mem.tokenizeScalar(u8, query, ' ');
    while (typed.next()) |word| {
        if (startOf(item.title, word)) |at| {
            m.hits.setRangeValue(.{ .start = @min(at, Hits.bit_length), .end = @min(at + word.len, Hits.bit_length) }, true);
        } else if (if (item.setting != null) null else initials(item.title, word)) |letters| {
            m.hits.setUnion(letters);
            m.score = @min(m.score, title_initials);
        } else if (startOf(item.words, word) != null) {
            m.score = @min(m.score, words_hold);
        } else if (inside and std.ascii.findIgnoreCase(item.words, word) != null) {
            m.score = 0;
        } else return if (item.setting != null) null else match(query, item.title);
    }
    return if (m.score > 0) m else match(query, item.title) orelse m;
}

fn initials(title: []const u8, word: []const u8) ?Hits {
    var letters: Hits = .empty;
    var n: usize = 0;
    for (title[0..@min(title.len, Hits.bit_length)], 0..) |ch, i| if (std.ascii.isAlphanumeric(ch) and wordStart(title, i)) {
        if (n == word.len) break;
        if (std.ascii.toLower(ch) != std.ascii.toLower(word[n])) return null;
        letters.set(i);
        n += 1;
    };
    return if (n == word.len) letters else null;
}

fn startOf(text: []const u8, word: []const u8) ?usize {
    var from: usize = 0;
    while (std.ascii.findIgnoreCasePos(text, from, word)) |at| : (from = at + 1) if (wordStart(text, at)) return at;
    return null;
}

pub fn hits(query: []const u8, item: Item) Hits {
    return (found(query, item, true) orelse return .empty).hits;
}

fn match(query: []const u8, text: []const u8) ?Match {
    const plain = pass(query, text, false) orelse return null;
    const starts = pass(query, text, true) orelse return plain;
    return if (starts.score > plain.score) starts else plain;
}

fn pass(query: []const u8, text: []const u8, starts: bool) ?Match {
    var m: Match = .{ .score = 0, .hits = .empty };
    var i: usize = 0;
    var last: ?usize = null;
    for (query) |q| {
        if (q == ' ') continue;
        const at = (if (starts) find(text, i, q, true) else null) orelse find(text, i, q, false) orelse return null;
        m.score += 1;
        if (wordStart(text, at)) m.score += 8;
        if (last != null and last.? + 1 == at) m.score += 4;
        if (at < Hits.bit_length) m.hits.set(at);
        last = at;
        i = at + 1;
    }
    return m;
}

fn find(text: []const u8, from: usize, q: u8, start: bool) ?usize {
    for (text[@min(from, text.len)..], from..) |ch, i| {
        if (std.ascii.toLower(ch) == std.ascii.toLower(q) and (!start or wordStart(text, i))) return i;
    }
    return null;
}

fn wordStart(text: []const u8, i: usize) bool {
    if (i == 0 or !std.ascii.isAlphanumeric(text[i - 1]) or !std.ascii.isAlphanumeric(text[i])) return true;
    return (std.ascii.isUpper(text[i]) and !std.ascii.isUpper(text[i - 1])) or (std.ascii.isDigit(text[i]) and !std.ascii.isDigit(text[i - 1]));
}

/// A heading's rows, and a session's under it, stay together, each
/// run placed by its best match, Tabs ahead of those that hold the words as well, and rows under no heading follow the
/// headed ones (gui/palette.zig header). With no segment, the Command Palette's list, an empty query
/// keeps the commands only; with one, Go to Anything's,
/// Change Session's or Change Shortcut's, it keeps that segment's items,
/// and an empty query keeps them all, in list order.
pub fn rank(a: std.mem.Allocator, query: []const u8, items: []const Item, segment: ?u2) ![]usize {
    const Hit = struct { index: usize, score: u32, best: [2]u32 = .{ 0, 0 }, first: [2]usize = .{ std.math.maxInt(usize), std.math.maxInt(usize) } };
    var kept: std.ArrayList(Hit) = .empty;
    defer kept.deinit(a);
    for (items, 0..) |item, i| {
        if (if (segment) |held| item.segment != held else query.len == 0 and (item.group != .commands or item.setting != null)) continue;
        const m = found(query, item, segment != null and item.group != .commands) orelse continue;
        const length: u32 = if (segment == null and item.head.len > 0 and m.score == title_holds) @intCast(@min(std.unicode.utf8CountCodepoints(item.title) catch item.title.len, tier - 1)) else 0;
        try kept.append(a, .{ .index = i, .score = m.score - length });
    }
    // Each hit's runs, its heading's and its session's: their best score
    // and their first item.
    for (kept.items) |*h| {
        for (kept.items) |k| for (0..2) |level| if (sameRun(items[h.index], items[k.index], level)) {
            h.best[level] = @max(h.best[level], k.score);
            h.first[level] = @min(h.first[level], k.index);
        };
    }
    if (segment != null or query.len > 0) std.sort.insertion(Hit, kept.items, items, struct {
        fn lessThan(all: []const Item, x: Hit, y: Hit) bool {
            const ix = all[x.index];
            const iy = all[y.index];
            if ((ix.head.len == 0) != (iy.head.len == 0)) return iy.head.len == 0;
            const xt = tierTabsFirst(ix.group, x.best[0]);
            const yt = tierTabsFirst(iy.group, y.best[0]);
            if (xt != yt) return xt > yt;
            for (x.best, y.best, x.first, y.first) |xb, yb, xf, yf| {
                if (xb != yb) return xb > yb;
                if (xf != yf) return xf < yf;
            }
            return x.score > y.score;
        }
    }.lessThan);
    if (kept.items.len > 0 and items[kept.items[0].index].setting == .flips) for (kept.items, 0..) |h, at| if (h.score >= words_hold and items[h.index].setting != .flips) {
        var end = at + 1;
        while (h.first[0] != kept.items[0].first[0] and end < kept.items.len and kept.items[end].first[0] == h.first[0]) end += 1;
        std.mem.rotate(Hit, kept.items[0..end], at);
        break;
    };
    const out = try a.alloc(usize, kept.items.len);
    for (kept.items, out) |h, *o| o.* = h.index;
    return out;
}

fn tierTabsFirst(group: Group, best: u32) u32 {
    if (best < words_hold) return 0;
    const tier_top = if (best > title_initials) title_holds else best;
    return tier_top - @intFromBool(group != .tabs);
}

/// Whether two items share a run: level 0 their group and heading, level 1
/// their session under it too.
fn sameRun(x: Item, y: Item, level: usize) bool {
    return x.group == y.group and std.mem.eql(u8, x.head, y.head) and (level == 0 or std.mem.eql(u8, x.sub, y.sub));
}

/// The row a list highlights, a position in `shown`: with no query, the
/// first shown item that is ticked, as Rex.app opens Change Session and Go
/// to Anything on the shown session's or tab's row; else the first.
pub fn highlight(query: []const u8, shown: []const usize, ticked: []const bool) usize {
    if (query.len > 0) return 0;
    for (shown, 0..) |item, row| if (item < ticked.len and ticked[item]) return row;
    return 0;
}

test "a query keeps the rows it spells in order, word starts and title matches first, a title that holds the typed words above one whose initials they are, then hidden words, then a title that only matches loosely, hidden words matching only from a word's start as typed but in Go to Anything and Change Session, where a word's middle matches last, a setting only by its words and last on a tie, a switch never first while another row holds the words, the groups go by their best row, Tabs ahead of those holding the words as well but not of better loose matches, one with only loose matches last, a shorter title first under headings, counted in characters, among long ones too and never below a keyword match, but in no segment, an empty query lists the commands in list order, the winning pass's letters are marked, a segment ranks its matches under their headings, and a list highlights its first ticked row while the query is empty" {
    const items = [_]Item{
        .{ .title = "Show Previous Tab", .words = "client.tab.previous" },
        .{ .title = "Split Pane Right", .words = "pane split terminal divide new right pane.split.right" },
        .{ .title = "Rename Pane", .words = "pane.rename" },
        .{ .title = "Close Tab", .words = "client.tab.close" },
        .{ .title = "nom-bench", .detail = "rig", .group = .sessions },
        .{ .title = "bench49 log watch", .detail = "rig › nom-bench", .words = "rig", .group = .tabs },
        .{ .title = "Change Animation Style", .words = "spring preset srgb", .setting = .asks },
    };
    const a = std.testing.allocator;
    const Ranked = struct {
        fn is(query: []const u8, list: []const Item, segment: ?u2, want: []const usize) !void {
            const got = try rank(a, query, list, segment);
            defer a.free(got);
            try std.testing.expectEqualSlices(usize, want, got);
        }
    };
    try Ranked.is("sp", &items, null, &.{ 1, 0, 6 });
    try Ranked.is("spr", &items, null, &.{ 1, 6, 0 });
    try Ranked.is("pr", &items, null, &.{ 0, 6, 1 });
    try Ranked.is("sr", &items, null, &.{ 6, 1, 0 });
    try Ranked.is("gh", &items, null, &.{ 1, 5 });
    try Ranked.is("close tab", &items, null, &.{3});
    try Ranked.is("client", &items, null, &.{ 0, 3 });
    try Ranked.is("", &items, null, &.{ 0, 1, 2, 3 });
    try std.testing.expect(score("xyz", "Zoom Pane") == null);
    try Ranked.is("divide", &items, null, &.{1});
    try Ranked.is("bench", &items, null, &.{ 5, 4 });
    const headed = [_]Item{
        .{ .title = "Split Pane Best Fit", .head = "Pane" },
        .{ .title = "Enable Dark", .head = "Commands", .setting = .flips },
        .{ .title = "Balance Splits", .head = "Pane" },
        .{ .title = "split notes from monday", .words = "box ~/dark", .head = "Tabs", .group = .tabs },
        .{ .title = "Show Dark Folders", .head = "Files" },
        .{ .title = "Reveal", .words = "dark", .head = "Files" },
        .{ .title = "Undo", .words = "split", .head = "Pane" },
        .{ .title = "Switch Host", .head = "Commands" },
        .{ .title = "Edit Host…", .head = "Commands" },
    };
    try Ranked.is("split", &headed, null, &.{ 3, 2, 0, 6 });
    try Ranked.is("dark", &headed, null, &.{ 4, 5, 1, 3 });
    try Ranked.is("host", &headed, null, &.{ 8, 7 });
    try Ranked.is("", &headed, null, &.{ 0, 2, 4, 5, 6, 7, 8 });
    const long = [_]Item{
        .{ .title = "Undo", .words = "zebra", .head = "Commands" },
        .{ .title = "Walk the zebra home across the busy main road", .head = "Commands" },
        .{ .title = "Feed the otter from the far bank of the old river", .head = "Commands" },
        .{ .title = "Watch the otter from the old stone bridge", .head = "Commands" },
    };
    try Ranked.is("zebra", &long, null, &.{ 1, 0 });
    try Ranked.is("otter", &long, null, &.{ 3, 2 });
    const jumps = [_]Item{
        .{ .title = "notes archive", .head = "box", .segment = 1, .group = .tabs },
        .{ .title = "notes", .head = "box", .segment = 1, .group = .tabs },
    };
    try Ranked.is("notes", &jumps, 1, &.{ 0, 1 });
    const typed = [_]Item{
        .{ .title = "Focus Next Pane", .words = "pane navigate" },
        .{ .title = "Reload Config", .words = "config configuration reload reread apply init.lua lua keybindings shortcuts settings client.config.reload" },
        .{ .title = "Increase Font Size", .words = "zoom bigger" },
        .{ .title = "Change Ligatures", .words = "font fira", .setting = .asks },
        .{ .title = "Enter Copy Mode", .words = "cursor" },
        .{ .title = "Change Cursor Style", .words = "font block", .setting = .asks },
        .{ .title = "zsh", .words = "studio ~/code/palette-work/readNotes.md bench49" },
        .{ .title = "Fix port on tty", .group = .tabs },
        .{ .title = "Disable Vim Motions in List Search Fields", .setting = .flips },
        .{ .title = "Disable Search Sounds", .setting = .flips },
        .{ .title = "Find…", .words = "search" },
        .{ .title = "Go to Anything…", .words = "search" },
    };
    try Ranked.is("font", &typed, null, &.{ 2, 3, 5, 0, 7 });
    try Ranked.is("cursor", &typed, null, &.{ 5, 4 });
    try Ranked.is("ccs", &typed, null, &.{});
    try Ranked.is("style change", &typed, null, &.{5});
    try Ranked.is("font style", &typed, null, &.{5});
    try Ranked.is("search", &typed, null, &.{ 10, 8, 9, 11 });
    try Ranked.is("fie", &typed, null, &.{ 8, 2 });
    try Ranked.is("", &typed, null, &.{ 0, 1, 2, 4, 6, 10, 11 });
    for ([_][]const u8{ "studio", "~/code", "/pal", "palette-work", "work", "notes", ".md", "49", "work stud" }) |word| {
        errdefer std.debug.print("{s}\n", .{word});
        try Ranked.is(word, &typed, null, &.{6});
    }
    for ([_][]const u8{ "tudio", "alette", "otes", "palread" }) |inside| {
        errdefer std.debug.print("{s}\n", .{inside});
        for ([_]?u2{ null, 0 }) |segment| try Ranked.is(inside, &typed, segment, &.{});
    }
    const Marked = struct { query: []const u8, item: Item, letters: []const usize };
    for ([_]Marked{
        .{ .query = "bench", .item = items[4], .letters = &.{ 4, 5, 6, 7, 8 } },
        .{ .query = "sp", .item = items[1], .letters = &.{ 0, 1 } },
        .{ .query = "spr", .item = items[1], .letters = &.{ 0, 6, 11 } },
        .{ .query = "pane spr", .item = items[1], .letters = &.{ 0, 6, 7, 8, 9, 11 } },
        .{ .query = "size inc", .item = typed[2], .letters = &.{ 0, 1, 2, 14, 15, 16, 17 } },
        .{ .query = "font change", .item = typed[3], .letters = &.{ 0, 1, 2, 3, 4, 5 } },
        .{ .query = "xyz", .item = items[2], .letters = &.{} },
    }) |marked| {
        errdefer std.debug.print("{s}\n", .{marked.query});
        var want: Hits = .empty;
        for (marked.letters) |at| want.set(at);
        try std.testing.expectEqual(want, hits(marked.query, marked.item));
    }
    // A segment, Go to Anything's, keeps its items under their headings: an
    // empty query keeps them all in list order, and a query also matches the
    // hidden words, such as a pane's title.
    const any = [_]Item{
        .{ .title = "work", .segment = 0, .group = .sessions },
        .{ .title = "zsh", .words = "box work vim notes.md", .segment = 1, .group = .tabs, .head = "box", .sub = "work" },
        .{ .title = "cargo", .words = "box work cargo", .segment = 1, .group = .tabs, .head = "box", .sub = "work" },
        .{ .title = "docs", .words = "box mail", .segment = 1, .group = .tabs, .head = "box", .sub = "mail" },
        .{ .title = "Building", .segment = 2, .group = .tabs },
    };
    try Ranked.is("", &any, 1, &.{ 1, 2, 3 });
    try Ranked.is("notes", &any, 1, &.{1});
    try Ranked.is("w", &any, 1, &.{ 1, 2 });
    try Ranked.is("o", &any, 1, &.{ 2, 1, 3 });
    try Ranked.is("otes", &any, 1, &.{1});
    try Ranked.is("cargo ork", &any, 1, &.{2});
    try Ranked.is("notes", &any, 2, &.{});
    // A list highlights the row of its first shown item that is ticked while
    // the query is empty, and its first row once there is one.
    const ticked = [_]bool{ false, true, true, false };
    try std.testing.expectEqual(@as(usize, 1), highlight("", &.{ 3, 2, 1 }, &ticked));
    try std.testing.expectEqual(@as(usize, 0), highlight("z", &.{ 3, 2, 1 }, &ticked));
}
