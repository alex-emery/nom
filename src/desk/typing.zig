//! Typed text: what client.key carries for a key the input method took, and for text it commits on its own.
const keys = @import("../term/keys.zig");

/// What a key press sends, from what the input method did with it.
pub const Send = union(enum) {
    /// The method left the key alone: it goes with its own text, after any
    /// text the method committed meanwhile, as a pending compose match
    /// that the key ends.
    key: []const u8,
    /// The method took the key and committed text: the key carries that
    /// text.
    committed: []const u8,
    /// The method took the key into a composition it shows: the key goes
    /// with no text, composing, and rex types nothing.
    composing,
    /// The method took the key and shows nothing after it.
    nothing,
};

/// `filtered`: the method took the key; `committed`: the text it committed
/// meanwhile; `preedit`: a composition shows after it.
pub fn resolve(filtered: bool, committed: []const u8, preedit: bool) Send {
    if (!filtered) return .{ .key = committed };
    if (committed.len > 0) return .{ .committed = committed };
    return if (preedit) .composing else .nothing;
}

/// The client.key events a press sends, in order: text committed ahead of
/// the key as unidentified presses, then the key once, carrying its text's
/// first chunk, then an unidentified press for each further chunk.
pub fn events(send: Send, key: keys.KeyEvent) Chunks {
    return switch (send) {
        .key => |ahead| .{ .ahead = valid(ahead), .key = key, .rest = valid(key.text) },
        .committed => |text| .{ .key = key, .rest = valid(text) },
        .composing => composing: {
            var held = key;
            held.composing = true;
            held.text = "";
            break :composing .{ .key = held };
        },
        .nothing => .{},
    };
}

/// Text the method commits outside any key, as an on-screen keyboard or a
/// late answer does: unidentified presses, a chunk each.
pub fn outside(text: []const u8) Chunks {
    return .{ .ahead = valid(text) };
}

fn valid(text: []const u8) []const u8 {
    return if (keys.validText(text)) text else "";
}

pub const Chunks = struct {
    ahead: []const u8 = "",
    key: ?keys.KeyEvent = null,
    rest: []const u8 = "",

    pub fn next(self: *Chunks) ?keys.KeyEvent {
        if (self.ahead.len > 0) {
            const chunk = keys.nextChunk(self.ahead);
            self.ahead = self.ahead[chunk.len..];
            return .{ .key = keys.unidentified, .text = chunk };
        }
        const chunk = keys.nextChunk(self.rest);
        self.rest = self.rest[chunk.len..];
        if (self.key) |key| {
            self.key = null;
            var first = key;
            first.text = chunk;
            return first;
        }
        if (chunk.len == 0) return null;
        return .{ .key = keys.unidentified, .text = chunk };
    }
};

const fixture = @import("fixture.zig");

test "typed text: a key the input method takes goes as one client.key with what it commits, and a commit of its own as unidentified" {
    const a: keys.KeyEvent = .{ .key = "key_a", .text = "a", .unshifted_codepoint = 'a' };
    const e: keys.KeyEvent = .{ .key = "key_e", .text = "e", .unshifted_codepoint = 'e' };
    const dead: keys.KeyEvent = .{ .key = "quote", .mods = .{ .shift = true }, .unshifted_codepoint = '\'' };
    const escape: keys.KeyEvent = .{ .key = "escape" };
    const enter: keys.KeyEvent = .{ .key = "enter" };
    // The method leaves the key alone: it goes with its own text.
    try fixture.expectEvents(events(resolve(false, "", false), a), &.{a});
    // A plain key the method commits itself: the key, with that text.
    try fixture.expectEvents(events(resolve(true, "a", false), a), &.{a});
    // A dead key: taken, nothing committed, a preedit shows. The key goes
    // composing, with no text.
    try fixture.expectEvents(events(resolve(true, "", true), dead), &.{.{ .key = "quote", .mods = .{ .shift = true }, .unshifted_codepoint = '\'', .composing = true }});
    // The e after it ends the composition: é goes with the e's key.
    try fixture.expectEvents(events(resolve(true, "\u{e9}", false), e), &.{.{ .key = "key_e", .text = "\u{e9}", .unshifted_codepoint = 'e' }});
    // Escape cancels it: taken, nothing committed, nothing shows. Nothing
    // goes.
    try fixture.expectEvents(events(resolve(true, "", false), escape), &.{});
    // A key that matches no compose sequence ends a pending match: the
    // method commits the match and leaves the key, which goes after it.
    try fixture.expectEvents(events(resolve(false, "\u{f6}", false), enter), &.{ .{ .key = keys.unidentified, .text = "\u{f6}" }, enter });
    // A commit longer than a chunk: the key carries the first, and each
    // further chunk goes unidentified, in order.
    const long: [keys.max_input_bytes + 904]u8 = @splat('x');
    try fixture.expectEvents(events(resolve(true, &long, false), a), &.{
        .{ .key = "key_a", .text = long[0..keys.max_input_bytes], .unshifted_codepoint = 'a' },
        .{ .key = keys.unidentified, .text = long[keys.max_input_bytes..] },
    });
    // A commit outside any key: unidentified, with no mods, as rex types it.
    try fixture.expectEvents(outside("\u{65e5}\u{672c}"), &.{.{ .key = keys.unidentified, .text = "\u{65e5}\u{672c}" }});
    try fixture.expectEvents(outside(""), &.{});
}
