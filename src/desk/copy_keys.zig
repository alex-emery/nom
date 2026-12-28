//! Copy mode's keys: the op each key is, a count typed before it, and a character find waiting for its character.
const std = @import("std");
const keys = @import("../term/keys.zig");
const copy_mode = @import("../term/copy_mode.zig");
const model = @import("../term/model.zig");

/// What copy mode has of the keys so far: the count typed, and a character
/// find that takes the next key's text.
pub const State = struct {
    count: u32 = 0,
    pending: ?copy_mode.FindKind = null,
};

/// A key's meaning in copy mode. Every key is swallowed: the program never
/// sees one while copy mode is on.
pub const Outcome = union(enum) {
    /// An op, with the count typed before it.
    cmd: copy_mode.Cmd,
    /// / or ?: the search bar opens, forward or backward.
    search: bool,
    /// A digit of the count, a key waiting for its character, a release or
    /// a key with no meaning.
    none,
};

const max_count = 99_999;

/// The pill copy mode shows at the pane's bottom right: its name, and the
/// cursor's line from the oldest line of history and its column, as
/// Rex.app's pill reads "VISUAL 7:9".
pub const Pill = struct { name: []const u8, place: []const u8 };

pub fn pill(view: model.CopyView, buf: *[24]u8) Pill {
    const name = if (view.kind) |kind| switch (kind) {
        .char => "VISUAL",
        .line => "V-LINE",
        .block => "V-BLOCK",
    } else "COPY";
    return .{ .name = name, .place = std.fmt.bufPrint(buf, "{d}:{d}", .{ view.line, view.col }) catch "" };
}

pub fn press(state: *State, e: keys.KeyEvent) Outcome {
    if (e.action == .release or keys.isModifier(e.key) or e.mods.alt or e.mods.super) return .none;
    if (state.pending) |kind| {
        state.pending = null;
        const text = std.unicode.Utf8View.init(e.text) catch return .none;
        var it = text.iterator();
        const ch = it.nextCodepoint() orelse return .none;
        return .{ .cmd = take(state, .{ .find_char = .{ .kind = kind, .ch = ch } }) };
    }
    const name = e.key;
    const named = std.mem.eql;
    const shift = e.mods.shift;
    const ctrl = e.mods.ctrl;
    const ch: u8 = if (e.unshifted_codepoint > 0 and e.unshifted_codepoint < 0x80) @intCast(e.unshifted_codepoint) else 0;
    // The keys that have a name, then the characters on the keycaps.
    const op: copy_mode.Op = if (named(u8, name, "escape")) .exit else if (named(u8, name, "enter") or named(u8, name, "numpad_enter")) .yank else if (named(u8, name, "arrow_left")) .{ .move = .left } else if (named(u8, name, "arrow_right")) .{ .move = .right } else if (named(u8, name, "arrow_up")) .{ .move = .up } else if (named(u8, name, "arrow_down")) .{ .move = .down } else if (named(u8, name, "home")) .{ .move = .line_start } else if (named(u8, name, "end")) .{ .move = .line_end } else if (named(u8, name, "page_up")) .{ .move = .page_up } else if (named(u8, name, "page_down")) .{ .move = .page_down } else if (ctrl) switch (ch) {
        'u' => .{ .move = .half_up },
        'd' => .{ .move = .half_down },
        'b' => .{ .move = .page_up },
        'f' => .{ .move = .page_down },
        'y' => .{ .scroll = -1 },
        'e' => .{ .scroll = 1 },
        'v' => .{ .select = .block },
        else => return .none,
    } else if (shift) switch (ch) {
        'w' => .{ .move = .big_next },
        'b' => .{ .move = .big_back },
        'e' => .{ .move = .big_end },
        '6' => .{ .move = .line_first },
        '4' => .{ .move = .line_end },
        'h' => .{ .move = .view_top },
        'm' => .{ .move = .view_middle },
        'l' => .{ .move = .view_bottom },
        'g' => .{ .move = .bottom },
        '[' => .{ .move = .paragraph_back },
        ']' => .{ .move = .paragraph_forward },
        'v' => .{ .select = .line },
        'd' => .yank_line_end,
        '/' => return .{ .search = false },
        'n' => .{ .search_again = true },
        'f' => return wait(state, .back_to),
        't' => return wait(state, .back_till),
        else => return .none,
    } else switch (ch) {
        'h' => .{ .move = .left },
        'l' => .{ .move = .right },
        'k' => .{ .move = .up },
        'j' => .{ .move = .down },
        'w' => .{ .move = .word_next },
        'b' => .{ .move = .word_back },
        'e' => .{ .move = .word_end },
        'g' => .{ .move = .top },
        'v' => .{ .select = .char },
        'o' => .swap_ends,
        'y' => .yank,
        'q' => .exit,
        'n' => .{ .search_again = false },
        ';' => .{ .find_again = false },
        ',' => .{ .find_again = true },
        '/' => return .{ .search = true },
        'f' => return wait(state, .to),
        't' => return wait(state, .till),
        '0' => if (state.count > 0) return digit(state, 0) else .{ .move = .line_start },
        '1'...'9' => return digit(state, ch - '0'),
        else => return .none,
    };
    return .{ .cmd = take(state, op) };
}

fn take(state: *State, op: copy_mode.Op) copy_mode.Cmd {
    defer state.count = 0;
    return .{ .op = op, .count = state.count };
}

fn wait(state: *State, kind: copy_mode.FindKind) Outcome {
    state.pending = kind;
    return .none;
}

fn digit(state: *State, d: u32) Outcome {
    state.count = @min(state.count * 10 + d, max_count);
    return .none;
}

const testing = std.testing;
const test_copy_keys = @import("test_copy_keys.zig");

test "the pill names the selection's kind and the cursor's line and column" {
    var buf: [24]u8 = undefined;
    for ([_]struct { kind: ?model.CopyKind, name: []const u8 }{ .{ .kind = null, .name = "COPY" }, .{ .kind = .char, .name = "VISUAL" }, .{ .kind = .line, .name = "V-LINE" }, .{ .kind = .block, .name = "V-BLOCK" } }) |row| {
        const got = pill(.{ .x = 8, .y = 2, .kind = row.kind, .line = 7, .col = 9 }, &buf);
        try testing.expectEqualStrings(row.name, got.name);
        try testing.expectEqualStrings("7:9", got.place);
    }
}

test "every chord of the copy mode actions is its op, with a count before it and a character after f and t" {
    const Row = struct { e: keys.KeyEvent, want: copy_mode.Op };
    const none: keys.Mods = .{};
    const shift: keys.Mods = .{ .shift = true };
    const ctrl: keys.Mods = .{ .ctrl = true };
    const rows = [_]Row{
        .{ .e = test_copy_keys.event('h', none), .want = .{ .move = .left } },
        .{ .e = test_copy_keys.namedKey("arrow_left"), .want = .{ .move = .left } },
        .{ .e = test_copy_keys.event('l', none), .want = .{ .move = .right } },
        .{ .e = test_copy_keys.namedKey("arrow_right"), .want = .{ .move = .right } },
        .{ .e = test_copy_keys.event('k', none), .want = .{ .move = .up } },
        .{ .e = test_copy_keys.namedKey("arrow_up"), .want = .{ .move = .up } },
        .{ .e = test_copy_keys.event('j', none), .want = .{ .move = .down } },
        .{ .e = test_copy_keys.namedKey("arrow_down"), .want = .{ .move = .down } },
        .{ .e = test_copy_keys.event('w', none), .want = .{ .move = .word_next } },
        .{ .e = test_copy_keys.event('b', none), .want = .{ .move = .word_back } },
        .{ .e = test_copy_keys.event('e', none), .want = .{ .move = .word_end } },
        .{ .e = test_copy_keys.event('w', shift), .want = .{ .move = .big_next } },
        .{ .e = test_copy_keys.event('b', shift), .want = .{ .move = .big_back } },
        .{ .e = test_copy_keys.event('e', shift), .want = .{ .move = .big_end } },
        .{ .e = test_copy_keys.event('0', none), .want = .{ .move = .line_start } },
        .{ .e = test_copy_keys.namedKey("home"), .want = .{ .move = .line_start } },
        .{ .e = test_copy_keys.event('6', shift), .want = .{ .move = .line_first } },
        .{ .e = test_copy_keys.event('4', shift), .want = .{ .move = .line_end } },
        .{ .e = test_copy_keys.namedKey("end"), .want = .{ .move = .line_end } },
        .{ .e = test_copy_keys.event('h', shift), .want = .{ .move = .view_top } },
        .{ .e = test_copy_keys.event('m', shift), .want = .{ .move = .view_middle } },
        .{ .e = test_copy_keys.event('l', shift), .want = .{ .move = .view_bottom } },
        .{ .e = test_copy_keys.event('u', ctrl), .want = .{ .move = .half_up } },
        .{ .e = test_copy_keys.event('d', ctrl), .want = .{ .move = .half_down } },
        .{ .e = test_copy_keys.event('b', ctrl), .want = .{ .move = .page_up } },
        .{ .e = test_copy_keys.namedKey("page_up"), .want = .{ .move = .page_up } },
        .{ .e = test_copy_keys.event('f', ctrl), .want = .{ .move = .page_down } },
        .{ .e = test_copy_keys.namedKey("page_down"), .want = .{ .move = .page_down } },
        .{ .e = test_copy_keys.event('y', ctrl), .want = .{ .scroll = -1 } },
        .{ .e = test_copy_keys.event('e', ctrl), .want = .{ .scroll = 1 } },
        .{ .e = test_copy_keys.event('g', none), .want = .{ .move = .top } },
        .{ .e = test_copy_keys.event('g', shift), .want = .{ .move = .bottom } },
        .{ .e = test_copy_keys.event('[', shift), .want = .{ .move = .paragraph_back } },
        .{ .e = test_copy_keys.event(']', shift), .want = .{ .move = .paragraph_forward } },
        .{ .e = test_copy_keys.event('v', none), .want = .{ .select = .char } },
        .{ .e = test_copy_keys.event('v', shift), .want = .{ .select = .line } },
        .{ .e = test_copy_keys.event('v', ctrl), .want = .{ .select = .block } },
        .{ .e = test_copy_keys.event('o', none), .want = .swap_ends },
        .{ .e = test_copy_keys.event('y', none), .want = .yank },
        .{ .e = test_copy_keys.namedKey("enter"), .want = .yank },
        .{ .e = test_copy_keys.event('d', shift), .want = .yank_line_end },
        .{ .e = test_copy_keys.namedKey("escape"), .want = .exit },
        .{ .e = test_copy_keys.event('q', none), .want = .exit },
        .{ .e = test_copy_keys.event('n', none), .want = .{ .search_again = false } },
        .{ .e = test_copy_keys.event('n', shift), .want = .{ .search_again = true } },
        .{ .e = test_copy_keys.event(';', none), .want = .{ .find_again = false } },
        .{ .e = test_copy_keys.event(',', none), .want = .{ .find_again = true } },
    };
    for (rows) |row| {
        var state: State = .{};
        const got = press(&state, row.e);
        try testing.expect(got == .cmd);
        try testing.expectEqualDeep(copy_mode.Cmd{ .op = row.want }, got.cmd);
    }
    // / and ? open the search bar, forward and backward.
    var state: State = .{};
    try testing.expectEqualDeep(Outcome{ .search = true }, press(&state, test_copy_keys.event('/', none)));
    try testing.expectEqualDeep(Outcome{ .search = false }, press(&state, test_copy_keys.event('/', shift)));
    // A count is typed first and goes to the next op only; 0 is the line's
    // start while none is pending and a digit once one is.
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('1', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('0', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('2', none)));
    try testing.expectEqualDeep(Outcome{ .cmd = .{ .op = .{ .move = .down }, .count = 102 } }, press(&state, test_copy_keys.event('j', none)));
    try testing.expectEqualDeep(Outcome{ .cmd = .{ .op = .{ .move = .line_start } } }, press(&state, test_copy_keys.event('0', none)));
    // f, F, t and T wait for the next key's text, which an unprintable key
    // or a release gives none of; the count goes with the find.
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('3', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('t', shift)));
    try testing.expectEqualDeep(Outcome{ .cmd = .{ .op = .{ .find_char = .{ .kind = .back_till, .ch = 'x' } }, .count = 3 } }, press(&state, test_copy_keys.event('x', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('f', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.namedKey("arrow_left")));
    try testing.expectEqualDeep(Outcome{ .cmd = .{ .op = .{ .move = .left } } }, press(&state, test_copy_keys.namedKey("arrow_left")));
    // Keys with no meaning, modifiers, other chords and releases do nothing.
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('z', none)));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.event('h', .{ .alt = true })));
    try testing.expectEqualDeep(Outcome.none, press(&state, test_copy_keys.namedKey("shift_left")));
    try testing.expectEqualDeep(Outcome.none, press(&state, .{ .key = "key", .unshifted_codepoint = 'h', .action = .release }));
}
