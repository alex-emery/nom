//! Test support for copy_keys.zig's tests: the key events they press.
const keys = @import("../term/keys.zig");

pub fn event(ch: u8, mods: keys.Mods) keys.KeyEvent {
    return .{ .key = "key", .mods = mods, .unshifted_codepoint = ch, .text = &.{ch} };
}

pub fn namedKey(key: []const u8) keys.KeyEvent {
    return .{ .key = key };
}
