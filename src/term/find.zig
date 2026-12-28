//! Find in a terminal's replica: Ghostty's search of its screens, run a slice at a time, its count and the matches in view.
const std = @import("std");
const ghostty = @import("ghostty-vt");
const model = @import("model.zig");

/// A search of one terminal for a needle, ASCII case-insensitive as
/// Ghostty's search is.
pub const Find = struct {
    search: ghostty.search.Terminal,
    /// A new needle's bottom-most match is still to be selected.
    first: bool = true,
    /// Find Next (+1) and Previous (-1) given while `first` holds: they go
    /// on from the bottom-most once it is selected, since a typed needle and
    /// Enter can reach the worker together, before the search has run.
    held: i32 = 0,

    /// The ticks and feeds a step takes before the worker waits again.
    const budget = 64;

    pub fn init(alloc: std.mem.Allocator, needle: []const u8) !Find {
        return .{ .search = try .init(alloc, needle) };
    }

    pub fn deinit(self: *Find, t: *ghostty.Terminal) void {
        self.search.deinit(t);
    }

    /// Ghostty's search starts again, with none of its pins held, as it does
    /// itself after a resize.
    pub fn restart(self: *Find, t: *ghostty.Terminal) !void {
        const fresh: ghostty.search.Terminal = try .init(self.search.alloc, self.search.needle());
        self.search.deinit(t);
        self.search = fresh;
    }

    /// Output arrived: the search reads the screen again.
    pub fn changed(self: *Find, t: *ghostty.Terminal) void {
        self.search.feed(t, true);
    }

    /// Runs the search a while; a new needle's first match found, the
    /// bottom-most, is selected and scrolled to. True while it has more to do.
    pub fn step(self: *Find, t: *ghostty.Terminal) bool {
        // A feed first: it restarts a search a resize left behind.
        self.search.feed(t, false);
        for (0..budget) |_| switch (self.search.status()) {
            .complete => break,
            .feed_required => self.search.feed(t, false),
            .running => _ = self.search.tick(),
        };
        if (self.first) if (self.search.activeScreenSearch()) |ss| if (ss.matchesLen() > 0) {
            self.first = false;
            self.select(t, .next);
            while (self.held > 0) : (self.held -= 1) self.select(t, .next);
            while (self.held < 0) : (self.held += 1) self.select(t, .prev);
        };
        return self.search.status() != .complete;
    }

    /// Find Next, up to older output, or Find Previous; past the last it
    /// wraps, and the view scrolls to show the match. Before the bottom-most
    /// is selected, the step is held for it.
    pub fn move(self: *Find, t: *ghostty.Terminal, to: ghostty.search.Screen.Select) void {
        if (self.first) {
            self.held += if (to == .next) 1 else -1;
            return;
        }
        self.select(t, to);
    }

    fn select(self: *Find, t: *ghostty.Terminal, to: ghostty.search.Screen.Select) void {
        _ = self.search.select(t, to, .if_needed) catch {};
    }

    pub fn complete(self: *Find) bool {
        return self.search.status() == .complete;
    }

    /// The first match's start after `from` (or before it, going back),
    /// wrapping past the last; null with no match. Copy mode's n and N.
    pub fn nearest(self: *Find, t: *ghostty.Terminal, from: model.Position, forward: bool) ?model.Position {
        const ss = self.search.activeScreenSearch() orelse return null;
        const pages = &t.screens.active.pages;
        const at = key(from);
        var best: ?model.Position = null;
        var wrapped: ?model.Position = null;
        for (0..ss.matchesLen()) |i| {
            const hl = (ss.matchAt(i) orelse continue).untracked();
            const a = (pages.pointFromPin(.screen, hl.start) orelse continue).screen;
            const p: model.Position = .{ .x = a.x, .y = a.y };
            if (wrapped == null or (forward and key(p) < key(wrapped.?)) or (!forward and key(p) > key(wrapped.?))) wrapped = p;
            if (forward and key(p) > at and (best == null or key(p) < key(best.?))) best = p;
            if (!forward and key(p) < at and (best == null or key(p) > key(best.?))) best = p;
        }
        return best orelse wrapped;
    }

    fn key(p: model.Position) u64 {
        return @as(u64, p.y) << 16 | p.x;
    }

    /// The count, the selected match while it is in view, and the matches
    /// in view, a span per row, the selected match's first.
    pub fn report(self: *Find, t: *ghostty.Terminal) model.Find {
        self.search.feed(t, false);
        var out: model.Find = .{ .searching = self.search.status() != .complete };
        const ss = self.search.activeScreenSearch() orelse return out;
        out.total = @intCast(ss.matchesLen());
        const chosen = if (ss.selectedMatch()) |m| m.untracked() else null;
        const pages = &t.screens.active.pages;
        const top = (pages.pointFromPin(.screen, pages.getTopLeft(.viewport)) orelse return out).screen.y;
        for (self.search.viewportMatches() catch return out) |hl| {
            const u = hl.untracked();
            const a = (pages.pointFromPin(.screen, u.start) orelse continue).screen;
            const b = (pages.pointFromPin(.screen, u.end) orelse continue).screen;
            const selected = if (chosen) |held| held.eql(u) else false;
            var y = @max(a.y, top);
            while (y <= b.y and y < top + t.rows and out.len < model.max_find_spans) : (y += 1) {
                out.spans[out.len] = .{ .y = @intCast(y - top), .x_start = if (y == a.y) a.x else 0, .x_end = if (y == b.y) b.x + 1 else t.cols, .selected = selected };
                out.len += 1;
                if (selected) out.selected = @intCast(ss.selected.?.idx + 1);
            }
        }
        std.sort.insertion(model.FindSpan, out.spans[0..out.len], {}, selectedFirst);
        return out;
    }
};

fn selectedFirst(_: void, a: model.FindSpan, b: model.FindSpan) bool {
    return a.selected and !b.selected;
}

const testing = std.testing;
const test_term = @import("test_term.zig");

test "a needle counts its matches and selects the bottom-most; Find Next moves up to the oldest, scrolling to it, and wraps, and given before the search has run waits for it; output while open counts; the count says when none is in view" {
    const a = testing.allocator;
    var t: ghostty.Terminal = try .init(testing.io, a, .{ .cols = 20, .rows = 3 });
    defer t.deinit(a);
    var s = t.vtStream();
    defer s.deinit();
    // Three rows in view: "match two", "MATCH three" and "end"; "match one"
    // is in the scrollback. Case doesn't count, as in Ghostty's search.
    s.nextSlice("match one\r\nmatch two\r\nMATCH three\r\nend");
    var f = try Find.init(a, "match");
    defer f.deinit(&t);
    while (f.step(&t)) {}
    var buf: [32]u8 = undefined;
    const Want = struct { words: []const u8, spans: []const model.FindSpan };
    const expect = struct {
        fn report(find: *Find, term: *ghostty.Terminal, want: Want, b: []u8) !void {
            const got = find.report(term);
            try testing.expectEqualStrings(want.words, got.words(b));
            try testing.expectEqualSlices(model.FindSpan, want.spans, got.visible());
        }
    }.report;
    const two: model.FindSpan = .{ .y = 0, .x_start = 0, .x_end = 5, .selected = false };
    const three: model.FindSpan = .{ .y = 1, .x_start = 0, .x_end = 5, .selected = false };
    try expect(&f, &t, .{ .words = "1/3", .spans = &.{ .{ .y = 1, .x_start = 0, .x_end = 5, .selected = true }, two } }, &buf);
    f.move(&t, .next);
    try expect(&f, &t, .{ .words = "2/3", .spans = &.{ .{ .y = 0, .x_start = 0, .x_end = 5, .selected = true }, three } }, &buf);
    // A typed needle and Enter can reach the worker together: Find Next
    // given before the search has run goes on from the bottom-most.
    var quick: ghostty.Terminal = try .init(testing.io, a, .{ .cols = 20, .rows = 3 });
    defer quick.deinit(a);
    var qs = quick.vtStream();
    defer qs.deinit();
    qs.nextSlice("match one\r\nmatch two\r\nMATCH three\r\nend");
    var early = try Find.init(a, "match");
    defer early.deinit(&quick);
    early.move(&quick, .next);
    while (early.step(&quick)) {}
    try expect(&early, &quick, .{ .words = "2/3", .spans = &.{ .{ .y = 0, .x_start = 0, .x_end = 5, .selected = true }, three } }, &buf);
    // The oldest is above the view: the view scrolls to show it.
    f.move(&t, .next);
    try expect(&f, &t, .{ .words = "3/3", .spans = &.{ .{ .y = 0, .x_start = 0, .x_end = 5, .selected = true }, .{ .y = 1, .x_start = 0, .x_end = 5, .selected = false }, .{ .y = 2, .x_start = 0, .x_end = 5, .selected = false } } }, &buf);
    // Off the selected match, the count says none is selected; Find Next
    // wraps to the bottom-most.
    t.scrollViewport(.bottom);
    try expect(&f, &t, .{ .words = "No match selected", .spans = &.{ two, three } }, &buf);
    f.move(&t, .next);
    try expect(&f, &t, .{ .words = "1/3", .spans = &.{ .{ .y = 1, .x_start = 0, .x_end = 5, .selected = true }, two } }, &buf);
    s.nextSlice("\r\na match four");
    f.changed(&t);
    while (f.step(&t)) {}
    try testing.expectEqual(@as(u32, 4), f.report(&t).total);

    // A resize restarts Ghostty's search: its steps find every match again,
    // the one pages up in the scrollback too.
    var big: ghostty.Terminal = try .init(testing.io, a, .{ .cols = 20, .rows = 3, .max_scrollback_bytes = null });
    defer big.deinit(a);
    var bs = big.vtStream();
    defer bs.deinit();
    bs.nextSlice("match\r\n");
    for (0..3000) |_| bs.nextSlice("filler\r\n");
    bs.nextSlice("match");
    var far = try Find.init(a, "match");
    defer far.deinit(&big);
    while (far.step(&big)) {}
    try testing.expectEqual(@as(u32, 2), far.report(&big).total);
    try big.resize(a, .{ .cols = 30, .rows = 3 });
    while (far.step(&big)) {}
    try testing.expectEqual(@as(u32, 2), far.report(&big).total);

    var none = try Find.init(a, "absent");
    defer none.deinit(&t);
    while (none.step(&t)) {}
    try testing.expectEqualStrings("No match", none.report(&t).words(&buf));
    try testing.expectEqualStrings("Searching, no matches yet", (model.Find{ .searching = true }).words(&buf));
}

test "Find finds its match or none on a pane made taller than it opened, for text shorter than, as long as and longer than what its last page holds, and a match that starts on a page read after the rest of it" {
    const a = testing.allocator;
    const taller = try test_term.clientAt(a, 10, 2, 8, 16, "one\r\n");
    defer taller.deinit();
    try taller.applyServerGeometry(10, 4, 8, 16);
    try taller.feedVT("two\r\nthree");
    try testing.expectEqual(@as(usize, 2), taller.engine.screens.active.pages.totalPages());
    const last_page = "three\n";
    const expect = struct {
        fn found(client: *@import("terminal.zig").ClientTerminal, needle: []const u8, words: []const u8) !void {
            var buf: [32]u8 = undefined;
            client.findSet(needle);
            while (client.findStep()) {}
            try testing.expectEqualStrings(words, client.find.?.report(&client.engine).words(&buf));
        }
    };
    for ([_][]const u8{ "hree", "three", "tree", "trees", "street", "streets", "streeted" }, [_][]const u8{ "1/1", "1/1", "No match", "No match", "No match", "No match", "No match" }, [_]i8{ -2, -1, -2, -1, 0, 1, 2 }) |needle, words, longer| {
        errdefer std.debug.print("Find {s}\n", .{needle});
        try testing.expectEqual(@as(isize, @intCast(needle.len)), @as(isize, last_page.len) + longer);
        try expect.found(taller, needle, words);
    }

    const wrapped = try test_term.clientAt(a, 6, 1, 8, 16, "xxxxxabcdefghijklmnop");
    defer wrapped.deinit();
    const pages = &wrapped.engine.screens.active.pages;
    for (1..4) |y| try pages.split(pages.pin(.{ .screen = .{ .y = @intCast(y) } }).?);
    try testing.expectEqual(@as(usize, 4), pages.totalPages());
    try expect.found(wrapped, "abcdefg", "1/1");
}
