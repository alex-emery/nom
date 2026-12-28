//! Copy mode on a terminal's replica: a cursor over the screen and its scrollback, a selection kept from an anchor, and the motions and character finds that move them.
//! Building block: Copy mode, a keyboard cursor and selection over a terminal's replica.
const std = @import("std");
const ghostty = @import("ghostty-vt");
const model = @import("model.zig");

pub const Terminal = ghostty.Terminal;
const Pin = ghostty.Pin;
pub const Pos = model.Position;
pub const Kind = model.CopyKind;

pub const Motion = enum {
    left,
    right,
    up,
    down,
    word_next,
    word_back,
    word_end,
    big_next,
    big_back,
    big_end,
    line_start,
    line_first,
    line_end,
    view_top,
    view_middle,
    view_bottom,
    half_up,
    half_down,
    page_up,
    page_down,
    top,
    bottom,
    paragraph_back,
    paragraph_forward,
};

/// f, F, t and T: to the character, back to it, till it, back till it.
pub const FindKind = enum {
    to,
    back_to,
    till,
    back_till,

    fn reversed(self: FindKind) FindKind {
        return switch (self) {
            .to => .back_to,
            .back_to => .to,
            .till => .back_till,
            .back_till => .till,
        };
    }
};

pub const Op = union(enum) {
    move: Motion,
    /// Scroll the view a row up (-1) or down (1); the cursor stays in it.
    scroll: i8,
    /// Start a selection of this kind, change its kind, or end it when it
    /// is the kind held.
    select: Kind,
    swap_ends,
    yank,
    yank_line_end,
    exit,
    /// Enter in the search bar: the cursor goes to the next match, or the
    /// one before it when the search runs backward.
    jump: bool,
    /// n and N: the next match of the last search, or the one before it.
    search_again: bool,
    find_char: struct { kind: FindKind, ch: u21 },
    find_again: bool,
};

/// An op and its count, 0 for none.
pub const Cmd = struct { op: Op, count: u32 = 0 };

pub fn ends(cmd: Cmd) bool {
    return switch (cmd.op) {
        .exit, .yank, .yank_line_end => true,
        else => false,
    };
}

/// What an op ends in: copy mode stays, leaves, or leaves with a selection
/// to copy (none when nothing was selected).
pub const Result = union(enum) { stay, exit, yank: ?ghostty.Selection };

pub const Copy = struct {
    cursor: *Pin,
    anchor: ?*Pin = null,
    kind: ?Kind = null,
    /// How far above the live screen the view was when copy mode began.
    from_bottom: usize,
    last_find: ?struct { kind: FindKind, ch: u21 } = null,
    /// The last search ran forward (down to newer output), or backward.
    forward: bool = true,
    /// A step of the search is waiting for Find to read everything: its
    /// direction.
    pending: ?bool = null,
    /// Find was started by this copy mode's search, so it ends with it.
    owns_find: bool = false,

    pub fn enter(t: *Terminal) !Copy {
        const pages = &t.screens.active.pages;
        const at = t.screens.active.cursor;
        const pin = pages.pin(.{ .active = .{ .x = at.x, .y = at.y } }) orelse return error.NoCursor;
        const bar = pages.scrollbar();
        return .{ .cursor = try pages.trackPin(pin), .from_bottom = bar.total -| bar.len -| bar.offset };
    }

    pub fn deinit(self: *Copy, t: *Terminal) void {
        const pages = &t.screens.active.pages;
        if (self.anchor) |a| pages.untrackPin(a);
        pages.untrackPin(self.cursor);
    }

    pub fn cursorAt(self: *const Copy, t: *Terminal) Pos {
        return Grid.of(t).pos(self.cursor.*);
    }

    /// Puts the cursor at p, and the view where it shows it.
    pub fn moveTo(self: *Copy, t: *Terminal, p: Pos) void {
        const g = Grid.of(t);
        self.cursor.* = g.pin(g.snap(p)) orelse return;
        self.follow(t);
    }

    /// Runs one op. A search's jump and step are Find's, which the terminal
    /// owns: they come back as stay and the terminal does them.
    pub fn do(self: *Copy, t: *Terminal, cmd: Cmd) Result {
        const g = Grid.of(t);
        const n = @max(cmd.count, 1);
        switch (cmd.op) {
            .move => |m| self.cursor.* = g.pin(g.snap(g.motion(self.cursorAt(t), m, cmd.count))) orelse self.cursor.*,
            .scroll => |d| {
                t.scrollViewport(.{ .delta = @as(isize, d) * n });
                self.clamp(t);
            },
            .select => |k| self.choose(t, k),
            .swap_ends => if (self.anchor) |a| std.mem.swap(Pin, a, self.cursor),
            .yank => return .{ .yank = self.selection(t) },
            .yank_line_end => {
                var end = self.cursor.*;
                end.x = t.cols - 1;
                return .{ .yank = ghostty.Selection.init(self.cursor.*, end, false) };
            },
            .exit => return .exit,
            .jump, .search_again => return .stay,
            .find_char => |f| {
                self.last_find = .{ .kind = f.kind, .ch = f.ch };
                self.findChar(t, f.kind, f.ch, n, false);
            },
            .find_again => |reverse| if (self.last_find) |f| self.findChar(t, if (reverse) f.kind.reversed() else f.kind, f.ch, n, true),
        }
        self.follow(t);
        return .stay;
    }

    fn choose(self: *Copy, t: *Terminal, k: Kind) void {
        if (self.kind == k) {
            if (self.anchor) |a| t.screens.active.pages.untrackPin(a);
            self.anchor = null;
            self.kind = null;
            return;
        }
        if (self.anchor == null) self.anchor = t.screens.active.pages.trackPin(self.cursor.*) catch return;
        self.kind = k;
    }

    fn findChar(self: *Copy, t: *Terminal, kind: FindKind, ch: u21, count: u32, again: bool) void {
        const g = Grid.of(t);
        const from = self.cursorAt(t);
        const forward = kind == .to or kind == .till;
        const till = kind == .till or kind == .back_till;
        // Repeating a till beside its character would stay where it is.
        const skip: i32 = if (again and till) 2 else 1;
        const dir: i32 = if (forward) 1 else -1;
        var left = count;
        var at: i32 = @as(i32, from.x) + dir * skip;
        var hit: i32 = 0;
        while (at >= 0 and at < t.cols) : (at += dir) {
            if (g.cp(.{ .x = @intCast(at), .y = from.y }) != ch) continue;
            hit = at;
            left -= 1;
            if (left == 0) break;
        }
        if (left != 0) return;
        if (till) hit -= dir;
        self.cursor.* = g.pin(g.snap(.{ .x = @intCast(hit), .y = from.y })) orelse return;
    }

    pub fn selection(self: *const Copy, t: *Terminal) ?ghostty.Selection {
        const g = Grid.of(t);
        const a = (self.anchor orelse return null).*;
        const c = self.cursor.*;
        const kind = self.kind orelse return null;
        if (kind == .block) return ghostty.Selection.init(a, c, true);
        const pa = g.pos(a);
        const pc = g.pos(c);
        const forward = pa.y < pc.y or (pa.y == pc.y and pa.x <= pc.x);
        var first = if (forward) a else c;
        var last = if (forward) c else a;
        if (kind == .line) {
            first.x = 0;
            last.x = t.cols - 1;
        }
        return ghostty.Selection.init(first, last, false);
    }

    /// What the selection draws as: each row it touches whole, or the block.
    pub fn range(self: *const Copy, t: *Terminal) ?model.SelectionRange {
        const a = Grid.of(t).pos((self.anchor orelse return null).*);
        const c = self.cursorAt(t);
        if (self.kind == .block) return .{ .start = .{ .x = @min(a.x, c.x), .y = @min(a.y, c.y) }, .end = .{ .x = @max(a.x, c.x), .y = @max(a.y, c.y) }, .rectangle = true };
        return .{ .start = .{ .x = 0, .y = @min(a.y, c.y) }, .end = .{ .x = t.cols - 1, .y = @max(a.y, c.y) } };
    }

    /// The cursor in the view and its place counted from the oldest line.
    pub fn view(self: *const Copy, t: *Terminal) model.CopyView {
        const c = self.cursorAt(t);
        return .{ .x = c.x, .y = @intCast(@min(c.y -| Grid.of(t).top(), t.rows - 1)), .kind = self.kind, .line = c.y + 1, .col = c.x + 1 };
    }

    /// Scrolls the view the least that shows the cursor.
    pub fn follow(self: *Copy, t: *Terminal) void {
        const y = self.cursorAt(t).y;
        const top = Grid.of(t).top();
        if (y < top) {
            t.scrollViewport(.{ .delta = -@as(isize, top - y) });
        } else if (y >= top + t.rows) {
            t.scrollViewport(.{ .delta = @as(isize, y - (top + t.rows - 1)) });
        }
    }

    /// The cursor into the view, after the view scrolled.
    pub fn clamp(self: *Copy, t: *Terminal) void {
        const g = Grid.of(t);
        const top = g.top();
        const at = self.cursorAt(t);
        const y = std.math.clamp(at.y, top, top + t.rows - 1);
        if (y != at.y) self.cursor.* = g.pin(g.snap(.{ .x = at.x, .y = y })) orelse return;
    }
};

const Class = enum { space, word, punct };

/// The screen's cells by place, scrollback included.
const Grid = struct {
    t: *Terminal,

    fn of(t: *Terminal) Grid {
        return .{ .t = t };
    }

    fn pages(self: Grid) *ghostty.PageList {
        return &self.t.screens.active.pages;
    }

    fn pin(self: Grid, p: Pos) ?Pin {
        return self.pages().pin(.{ .screen = .{ .x = p.x, .y = p.y } });
    }

    fn pos(self: Grid, p: Pin) Pos {
        const at = (self.pages().pointFromPin(.screen, p) orelse return .{ .x = 0, .y = 0 }).screen;
        return .{ .x = @intCast(at.x), .y = at.y };
    }

    fn top(self: Grid) u32 {
        return self.pos(self.pages().getTopLeft(.viewport)).y;
    }

    fn total(self: Grid) u32 {
        return self.pos(self.pages().getBottomRight(.screen).?).y + 1;
    }

    fn cell(self: Grid, p: Pos) ?ghostty.Cell {
        const found = self.pin(p) orelse return null;
        return found.rowAndCell().cell.*;
    }

    fn cp(self: Grid, p: Pos) u21 {
        const c = self.cell(p) orelse return 0;
        return c.codepoint();
    }

    /// A place on a wide character's second cell is on its first.
    fn snap(self: Grid, p: Pos) Pos {
        var q: Pos = .{ .x = @min(p.x, self.t.cols - 1), .y = @min(p.y, self.total() - 1) };
        if (q.x > 0) if (self.cell(q)) |c| if (c.wide == .spacer_tail) {
            q.x -= 1;
        };
        return q;
    }

    fn width(self: Grid, p: Pos) u16 {
        const c = self.cell(p) orelse return 1;
        return if (c.wide == .wide) 2 else 1;
    }

    fn class(self: Grid, p: Pos, big: bool) Class {
        const c = self.cp(self.snap(p));
        if (c == 0 or c == ' ' or c == '\t' or c == 0xa0) return .space;
        if (big or c >= 0x80 or c == '_' or std.ascii.isAlphanumeric(@intCast(c))) return .word;
        return .punct;
    }

    /// The next place, or the previous one, wrapping across rows.
    fn step(self: Grid, p: Pos, forward: bool) ?Pos {
        if (forward) {
            if (p.x + 1 < self.t.cols) return .{ .x = p.x + 1, .y = p.y };
            return if (p.y + 1 < self.total()) .{ .x = 0, .y = p.y + 1 } else null;
        }
        if (p.x > 0) return .{ .x = p.x - 1, .y = p.y };
        return if (p.y > 0) .{ .x = self.t.cols - 1, .y = p.y - 1 } else null;
    }

    fn rowBlank(self: Grid, y: u32) bool {
        return self.firstNonBlank(y) == null;
    }

    fn firstNonBlank(self: Grid, y: u32) ?u16 {
        for (0..self.t.cols) |x| if (self.class(.{ .x = @intCast(x), .y = y }, true) != .space) return @intCast(x);
        return null;
    }

    fn lastNonBlank(self: Grid, y: u32) u16 {
        var x: u16 = self.t.cols;
        while (x > 0) : (x -= 1) if (self.class(.{ .x = x - 1, .y = y }, true) != .space) return x - 1;
        return 0;
    }

    fn motion(self: Grid, from: Pos, m: Motion, count: u32) Pos {
        const n = @max(count, 1);
        const rows: u32 = self.t.rows;
        const last = self.total() - 1;
        var p = from;
        switch (m) {
            .left => for (0..n) |_| {
                p.x -|= 1;
                p = self.snap(p);
            },
            .right => for (0..n) |_| {
                p.x = @min(p.x + self.width(p), self.t.cols - 1);
            },
            .up => p.y -|= n,
            .down => p.y = @min(p.y +| n, last),
            .word_next, .big_next => for (0..n) |_| {
                p = self.wordNext(p, m == .big_next);
            },
            .word_back, .big_back => for (0..n) |_| {
                p = self.wordBack(p, m == .big_back);
            },
            .word_end, .big_end => for (0..n) |_| {
                p = self.wordEnd(p, m == .big_end);
            },
            .line_start => p.x = 0,
            .line_first => p.x = self.firstNonBlank(p.y) orelse 0,
            .line_end => p.x = self.lastNonBlank(p.y),
            .view_top => p.y = @min(self.top() + n - 1, last),
            .view_middle => p.y = @min(self.top() + (rows - 1) / 2, last),
            .view_bottom => p.y = @min(self.top() + rows - 1, last) -| (n - 1),
            .half_up => p.y -|= n * (rows / 2),
            .page_up => p.y -|= n * rows,
            .half_down => p.y = @min(p.y +| n * (rows / 2), last),
            .page_down => p.y = @min(p.y +| n * rows, last),
            .top => p.y = if (count > 0) @min(count - 1, last) else 0,
            .bottom => p.y = if (count > 0) @min(count - 1, last) else last,
            .paragraph_back => for (0..n) |_| {
                var y = p.y;
                while (y > 0 and self.rowBlank(y)) y -= 1;
                while (y > 0 and !self.rowBlank(y)) y -= 1;
                p = .{ .x = 0, .y = y };
            },
            .paragraph_forward => for (0..n) |_| {
                var y = p.y;
                while (y < last and self.rowBlank(y)) y += 1;
                while (y < last and !self.rowBlank(y)) y += 1;
                p = .{ .x = 0, .y = y };
            },
        }
        return p;
    }

    /// w: the start of the next word. A row's end ends a word.
    fn wordNext(self: Grid, from: Pos, big: bool) Pos {
        var q = from;
        const c = self.class(q, big);
        if (c != .space) {
            while (self.step(q, true)) |next| {
                q = next;
                if (q.x == 0 or self.class(q, big) != c) break;
            } else return q;
        }
        while (self.class(q, big) == .space) q = self.step(q, true) orelse return q;
        return q;
    }

    /// e: the end of this word, or of the next when it is at one.
    fn wordEnd(self: Grid, from: Pos, big: bool) Pos {
        var q = self.step(from, true) orelse return from;
        while (self.class(q, big) == .space) q = self.step(q, true) orelse return q;
        const c = self.class(q, big);
        while (self.step(q, true)) |next| {
            if (next.x == 0 or self.class(next, big) != c) break;
            q = next;
        }
        return q;
    }

    /// b: the start of this word, or of the one before it when at a start.
    fn wordBack(self: Grid, from: Pos, big: bool) Pos {
        var q = self.step(from, false) orelse return from;
        while (self.class(q, big) == .space) q = self.step(q, false) orelse return q;
        const c = self.class(q, big);
        while (q.x > 0) {
            const before = self.step(q, false).?;
            if (self.class(before, big) != c) break;
            q = before;
        }
        return q;
    }
};

const testing = std.testing;
const test_term = @import("test_term.zig");

test "motions move by character, word, line, view and paragraph, with counts" {
    // Rows: 0 "alpha beta, gamma", 1 "", 2 "x one", 3 "  tail": all four of
    // the screen's rows, with the cursor after "tail".
    const f = try test_term.Fixture.init("alpha beta, gamma\r\n\r\nx one\r\n  tail");
    defer f.deinit();
    const Row = struct { from: Pos, op: Op, count: u32 = 0, want: Pos };
    const rows = [_]Row{
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .right }, .count = 3, .want = .{ .x = 3, .y = 0 } },
        .{ .from = .{ .x = 3, .y = 0 }, .op = .{ .move = .left }, .count = 9, .want = .{ .x = 0, .y = 0 } },
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .down }, .count = 2, .want = .{ .x = 0, .y = 2 } },
        .{ .from = .{ .x = 0, .y = 2 }, .op = .{ .move = .up }, .count = 9, .want = .{ .x = 0, .y = 0 } },
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .word_next }, .want = .{ .x = 6, .y = 0 } },
        // "beta," ends at the comma, which is a word of its own.
        .{ .from = .{ .x = 6, .y = 0 }, .op = .{ .move = .word_next }, .want = .{ .x = 10, .y = 0 } },
        .{ .from = .{ .x = 10, .y = 0 }, .op = .{ .move = .word_next }, .want = .{ .x = 12, .y = 0 } },
        .{ .from = .{ .x = 6, .y = 0 }, .op = .{ .move = .big_next }, .want = .{ .x = 12, .y = 0 } },
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .word_end }, .want = .{ .x = 4, .y = 0 } },
        .{ .from = .{ .x = 4, .y = 0 }, .op = .{ .move = .word_end }, .want = .{ .x = 9, .y = 0 } },
        .{ .from = .{ .x = 9, .y = 0 }, .op = .{ .move = .big_end }, .want = .{ .x = 10, .y = 0 } },
        .{ .from = .{ .x = 12, .y = 0 }, .op = .{ .move = .word_back }, .want = .{ .x = 10, .y = 0 } },
        .{ .from = .{ .x = 12, .y = 0 }, .op = .{ .move = .big_back }, .want = .{ .x = 6, .y = 0 } },
        // A word ends at its row's end, and a blank row holds none.
        .{ .from = .{ .x = 12, .y = 0 }, .op = .{ .move = .word_next }, .want = .{ .x = 0, .y = 2 } },
        .{ .from = .{ .x = 0, .y = 2 }, .op = .{ .move = .word_back }, .want = .{ .x = 12, .y = 0 } },
        .{ .from = .{ .x = 7, .y = 0 }, .op = .{ .move = .line_start }, .want = .{ .x = 0, .y = 0 } },
        .{ .from = .{ .x = 5, .y = 3 }, .op = .{ .move = .line_first }, .want = .{ .x = 2, .y = 3 } },
        .{ .from = .{ .x = 3, .y = 2 }, .op = .{ .move = .line_end }, .want = .{ .x = 4, .y = 2 } },
        .{ .from = .{ .x = 3, .y = 1 }, .op = .{ .move = .line_end }, .want = .{ .x = 0, .y = 1 } },
        .{ .from = .{ .x = 4, .y = 3 }, .op = .{ .move = .view_top }, .want = .{ .x = 4, .y = 0 } },
        .{ .from = .{ .x = 4, .y = 3 }, .op = .{ .move = .view_top }, .count = 2, .want = .{ .x = 4, .y = 1 } },
        .{ .from = .{ .x = 4, .y = 0 }, .op = .{ .move = .view_middle }, .want = .{ .x = 4, .y = 1 } },
        .{ .from = .{ .x = 4, .y = 0 }, .op = .{ .move = .view_bottom }, .want = .{ .x = 4, .y = 3 } },
        .{ .from = .{ .x = 4, .y = 0 }, .op = .{ .move = .view_bottom }, .count = 2, .want = .{ .x = 4, .y = 2 } },
        .{ .from = .{ .x = 4, .y = 0 }, .op = .{ .move = .bottom }, .want = .{ .x = 4, .y = 3 } },
        .{ .from = .{ .x = 4, .y = 3 }, .op = .{ .move = .top }, .want = .{ .x = 4, .y = 0 } },
        .{ .from = .{ .x = 4, .y = 3 }, .op = .{ .move = .top }, .count = 3, .want = .{ .x = 4, .y = 2 } },
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .paragraph_forward }, .want = .{ .x = 0, .y = 1 } },
        .{ .from = .{ .x = 0, .y = 1 }, .op = .{ .move = .paragraph_forward }, .want = .{ .x = 0, .y = 3 } },
        .{ .from = .{ .x = 5, .y = 3 }, .op = .{ .move = .paragraph_back }, .want = .{ .x = 0, .y = 1 } },
        .{ .from = .{ .x = 0, .y = 0 }, .op = .{ .move = .half_down }, .want = .{ .x = 0, .y = 2 } },
        .{ .from = .{ .x = 0, .y = 3 }, .op = .{ .move = .page_up }, .want = .{ .x = 0, .y = 0 } },
    };
    for (rows) |row| {
        f.at(row.from);
        try testing.expectEqual(row.want, f.go(row.op, row.count));
    }
}

test "a wide character is one step, and f t ; , find in the line" {
    const f = try test_term.Fixture.init("a日b c日d c\r\n");
    defer f.deinit();
    f.at(.{ .x = 0, .y = 0 });
    try testing.expectEqual(Pos{ .x = 1, .y = 0 }, f.go(.{ .move = .right }, 0));
    try testing.expectEqual(Pos{ .x = 3, .y = 0 }, f.go(.{ .move = .right }, 0));
    // The second cell of the wide character reads as its first.
    f.at(.{ .x = 2, .y = 0 });
    try testing.expectEqual(Pos{ .x = 1, .y = 0 }, f.copy.cursorAt(&f.t));
    try testing.expectEqual(Pos{ .x = 0, .y = 0 }, f.go(.{ .move = .left }, 0));
    try testing.expectEqual(Pos{ .x = 3, .y = 0 }, f.go(.{ .find_char = .{ .kind = .to, .ch = 'b' } }, 0));
    try testing.expectEqual(Pos{ .x = 5, .y = 0 }, f.go(.{ .find_char = .{ .kind = .to, .ch = 'c' } }, 0));
    try testing.expectEqual(Pos{ .x = 3, .y = 0 }, f.go(.{ .find_char = .{ .kind = .back_to, .ch = 'b' } }, 0));
    // Till stops before the character, here on the wide one's first cell.
    f.at(.{ .x = 0, .y = 0 });
    try testing.expectEqual(Pos{ .x = 1, .y = 0 }, f.go(.{ .find_char = .{ .kind = .till, .ch = 'b' } }, 0));
    try testing.expectEqual(Pos{ .x = 4, .y = 0 }, f.go(.{ .find_char = .{ .kind = .till, .ch = 'c' } }, 0));
    // ; goes on to the next c rather than staying beside this one; , goes back.
    try testing.expectEqual(Pos{ .x = 9, .y = 0 }, f.go(.{ .find_again = false }, 0));
    try testing.expectEqual(Pos{ .x = 6, .y = 0 }, f.go(.{ .find_again = true }, 0));
    // No such character in the line, or too few: the cursor stays.
    f.at(.{ .x = 0, .y = 0 });
    try testing.expectEqual(Pos{ .x = 0, .y = 0 }, f.go(.{ .find_char = .{ .kind = .back_to, .ch = 'a' } }, 0));
    try testing.expectEqual(Pos{ .x = 0, .y = 0 }, f.go(.{ .find_char = .{ .kind = .to, .ch = 'z' } }, 0));
    try testing.expectEqual(Pos{ .x = 0, .y = 0 }, f.go(.{ .find_char = .{ .kind = .to, .ch = 'c' } }, 3));
    try testing.expectEqual(Pos{ .x = 10, .y = 0 }, f.go(.{ .find_char = .{ .kind = .to, .ch = 'c' } }, 2));
}

test "char, line and block selections copy their text, swap ends and end on their key" {
    const f = try test_term.Fixture.init("alpha beta\r\ngamma delta\r\nzeta eta");
    defer f.deinit();
    f.at(.{ .x = 6, .y = 0 });
    _ = f.go(.{ .select = .char }, 0);
    _ = f.go(.{ .move = .word_end }, 0);
    try f.expectSelected("beta");
    try testing.expectEqual(model.SelectionRange{ .start = .{ .x = 0, .y = 0 }, .end = .{ .x = 19, .y = 0 } }, f.copy.range(&f.t).?);
    _ = f.go(.{ .move = .down }, 0);
    try f.expectSelected("beta\ngamma delt");
    // The anchor and the cursor swap, and the key that began it ends it.
    _ = f.go(.swap_ends, 0);
    try testing.expectEqual(Pos{ .x = 6, .y = 0 }, f.copy.cursorAt(&f.t));
    _ = f.go(.{ .select = .char }, 0);
    try testing.expect(f.copy.kind == null and f.copy.range(&f.t) == null and f.copy.selection(&f.t) == null);
    // A line selection holds whole rows, from either end; another key
    // changes its kind.
    f.at(.{ .x = 3, .y = 1 });
    _ = f.go(.{ .select = .line }, 0);
    _ = f.go(.{ .move = .up }, 0);
    try f.expectSelected("alpha beta\ngamma delta");
    _ = f.go(.{ .select = .char }, 0);
    try testing.expect(f.copy.kind.? == .char);
    _ = f.go(.{ .select = .char }, 0);
    // A block is the columns between the corners.
    f.at(.{ .x = 2, .y = 0 });
    _ = f.go(.{ .select = .block }, 0);
    _ = f.go(.{ .move = .down }, 2);
    _ = f.go(.{ .move = .right }, 2);
    try f.expectSelected("pha\nmma\nta");
    try testing.expectEqual(model.SelectionRange{ .start = .{ .x = 2, .y = 0 }, .end = .{ .x = 4, .y = 2 }, .rectangle = true }, f.copy.range(&f.t).?);
    // y with nothing selected has nothing to copy; D copies to the row's end.
    _ = f.go(.{ .select = .block }, 0);
    const none = f.copy.do(&f.t, .{ .op = .yank });
    try testing.expect(none == .yank and none.yank == null);
    f.at(.{ .x = 6, .y = 1 });
    const rest = f.copy.do(&f.t, .{ .op = .yank_line_end });
    const rest_text = try f.textOf(rest.yank);
    defer testing.allocator.free(rest_text);
    try testing.expectEqualStrings("delta", rest_text);
}

test "the cursor keeps in view as it moves, and the view scrolls under the keys that scroll it" {
    var lines: std.Io.Writer.Allocating = .init(testing.allocator);
    defer lines.deinit();
    for (0..30) |i| try lines.writer.print("line {d}\r\n", .{i});
    const f = try test_term.Fixture.init(lines.written());
    defer f.deinit();
    const g = Grid.of(&f.t);
    // Entered at the live cursor, on the 31st row of the 31.
    try testing.expectEqual(@as(u32, 31), f.copy.view(&f.t).line);
    _ = f.go(.{ .move = .up }, 10);
    try testing.expectEqual(@as(u32, 21), f.copy.view(&f.t).line);
    try testing.expectEqual(@as(u32, 21), g.top() + f.copy.view(&f.t).y + 1);
    try testing.expectEqual(@as(u16, 0), f.copy.view(&f.t).y);
    // gg: the top of the history, and G back to the bottom.
    _ = f.go(.{ .move = .top }, 0);
    try testing.expectEqual(@as(u32, 0), g.top());
    _ = f.go(.{ .move = .bottom }, 0);
    try testing.expectEqual(@as(u32, 31), f.copy.view(&f.t).line);
    // Ctrl+y scrolls the view up a row and the cursor stays in it.
    _ = f.go(.{ .scroll = -1 }, 3);
    try testing.expectEqual(@as(u16, 3), f.copy.view(&f.t).y);
    try testing.expectEqual(@as(u32, 28), f.copy.view(&f.t).line);
    // With no blank row between, { reaches the first line.
    f.at(.{ .x = 0, .y = 27 });
    _ = f.go(.{ .move = .paragraph_back }, 0);
    try testing.expectEqual(@as(u32, 1), f.copy.view(&f.t).line);
}
