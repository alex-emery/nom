//! Terminal key input: rex's key names from Linux key codes, client.key requests and text limits.
const std = @import("std");

pub const max_input_bytes: usize = 4096;
pub const max_clipboard_bytes: usize = 16 * 1024;

pub fn validClipboardText(text: []const u8) bool {
    return text.len <= max_clipboard_bytes and std.unicode.utf8ValidateSlice(text) and std.mem.indexOfScalar(u8, text, 0) == null;
}

pub fn validText(text: []const u8) bool {
    return text.len > 0 and std.unicode.utf8ValidateSlice(text) and std.mem.indexOfScalar(u8, text, 0) == null;
}

pub fn nextChunk(text: []const u8) []const u8 {
    if (text.len <= max_input_bytes) return text;
    var end = max_input_bytes;
    while (end > 0 and (text[end] & 0xc0) == 0x80) end -= 1;
    return text[0..end];
}

/// rex's modifiers, in rex's order: the locks are on, and a _side is the
/// right-hand key of its pair held.
pub const Mods = packed struct(u10) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    caps_lock: bool = false,
    num_lock: bool = false,
    shift_side: bool = false,
    ctrl_side: bool = false,
    alt_side: bool = false,
    super_side: bool = false,

    pub const max_text = "shift+ctrl+alt+super+caps_lock+num_lock+shift_side+ctrl_side+alt_side+super_side".len;

    pub fn text(self: Mods, buf: *[max_text]u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        inline for (@typeInfo(Mods).@"struct".field_names) |name| if (@field(self, name)) {
            if (w.end > 0) w.writeByte('+') catch unreachable;
            w.writeAll(name) catch unreachable;
        };
        return w.buffered();
    }

    /// Those of self that `held` holds too: consumed modifiers are held ones.
    pub fn within(self: Mods, held: Mods) Mods {
        return @bitCast(@as(u10, @bitCast(self)) & @as(u10, @bitCast(held)));
    }

    /// self with each _side set while the right-hand key of its pair is
    /// down and its modifier is held: AltGr, the right alt key on many
    /// layouts, holds no alt.
    pub fn sided(self: Mods, down: *const Held) Mods {
        var out = self;
        out.shift_side = self.shift and down.isSet(54);
        out.ctrl_side = self.ctrl and down.isSet(97);
        out.alt_side = self.alt and down.isSet(100);
        out.super_side = self.super and down.isSet(126);
        return out;
    }
};

/// The keys held down, by evdev code.
pub const Held = std.StaticBitSet(1024);

/// rex's name for a key it doesn't name.
pub const unidentified = "unidentified";

pub fn isModifier(name: []const u8) bool {
    inline for (.{ "shift", "control", "alt", "meta" }) |pair| inline for (.{ "_left", "_right" }) |side| {
        if (std.mem.eql(u8, name, pair ++ side)) return true;
    };
    return std.mem.eql(u8, name, "caps_lock") or std.mem.eql(u8, name, "num_lock");
}

pub const Action = enum { press, repeat, release };

pub const KeyEvent = struct {
    key: []const u8,
    mods: Mods = .{},
    consumed: Mods = .{},
    text: []const u8 = "",
    unshifted_codepoint: u21 = 0,
    composing: bool = false,
    action: Action = .press,
};

/// rex's KeyEvent object, as client.key and block.event key both take it.
pub const Payload = struct {
    key: []const u8,
    mods: []const u8,
    consumed_mods: []const u8,
    text: []const u8,
    unshifted_codepoint: u21,
    composing: bool,
    action: []const u8,
};

pub fn payload(event: KeyEvent, mods: *[Mods.max_text]u8, consumed: *[Mods.max_text]u8) Payload {
    return .{
        .key = event.key,
        .mods = event.mods.text(mods),
        .consumed_mods = event.consumed.text(consumed),
        .text = event.text,
        .unshifted_codepoint = event.unshifted_codepoint,
        .composing = event.composing,
        .action = @tagName(event.action),
    };
}

/// client.key's arguments; `prefix` holds a sequence's earlier keys, as
/// the server spells them, when `event` ends one.
pub fn clientKey(a: std.mem.Allocator, session_id: anytype, block_id: anytype, event: KeyEvent, prefix: ?[]const []const u8) ![]u8 {
    var mods: [Mods.max_text]u8 = undefined;
    var consumed: [Mods.max_text]u8 = undefined;
    const key = payload(event, &mods, &consumed);
    if (prefix) |keys| return std.json.Stringify.valueAlloc(a, .{ .session_id = session_id, .block_id = block_id, .key = key, .prefix = keys }, .{});
    return std.json.Stringify.valueAlloc(a, .{ .session_id = session_id, .block_id = block_id, .key = key }, .{});
}

/// rex's name for the key with this evdev code, unidentified for a key
/// rex doesn't name.
pub fn nameOfEvdev(keycode: u32, buf: *[24]u8) []const u8 {
    return snake(codeOfEvdev(keycode) orelse return unidentified, buf);
}

pub fn codeOfEvdev(keycode: u32) ?[]const u8 {
    const i = std.sort.binarySearch(Evdev, &evdev_codes, keycode, orderEvdev) orelse return null;
    return evdev_codes[i].code;
}

/// rex's key name for a W3C code, such as key_a for KeyA.
pub fn snake(code: []const u8, buf: *[24]u8) []const u8 {
    var n: usize = 0;
    for (code, 0..) |ch, i| {
        const boundary = i > 0 and (std.ascii.isUpper(ch) or (std.ascii.isDigit(ch) and !std.ascii.isDigit(code[i - 1]) and !(i == 1 and code[0] == 'F')));
        if (boundary) {
            buf[n] = '_';
            n += 1;
        }
        buf[n] = std.ascii.toLower(ch);
        n += 1;
    }
    return buf[0..n];
}

const Evdev = struct { keycode: u32, code: []const u8 };

fn orderEvdev(keycode: u32, held: Evdev) std.math.Order {
    return std.math.order(keycode, held.keycode);
}

const evdev_codes = [_]Evdev{
    .{ .keycode = 1, .code = "Escape" },
    .{ .keycode = 2, .code = "Digit1" },
    .{ .keycode = 3, .code = "Digit2" },
    .{ .keycode = 4, .code = "Digit3" },
    .{ .keycode = 5, .code = "Digit4" },
    .{ .keycode = 6, .code = "Digit5" },
    .{ .keycode = 7, .code = "Digit6" },
    .{ .keycode = 8, .code = "Digit7" },
    .{ .keycode = 9, .code = "Digit8" },
    .{ .keycode = 10, .code = "Digit9" },
    .{ .keycode = 11, .code = "Digit0" },
    .{ .keycode = 12, .code = "Minus" },
    .{ .keycode = 13, .code = "Equal" },
    .{ .keycode = 14, .code = "Backspace" },
    .{ .keycode = 15, .code = "Tab" },
    .{ .keycode = 16, .code = "KeyQ" },
    .{ .keycode = 17, .code = "KeyW" },
    .{ .keycode = 18, .code = "KeyE" },
    .{ .keycode = 19, .code = "KeyR" },
    .{ .keycode = 20, .code = "KeyT" },
    .{ .keycode = 21, .code = "KeyY" },
    .{ .keycode = 22, .code = "KeyU" },
    .{ .keycode = 23, .code = "KeyI" },
    .{ .keycode = 24, .code = "KeyO" },
    .{ .keycode = 25, .code = "KeyP" },
    .{ .keycode = 26, .code = "BracketLeft" },
    .{ .keycode = 27, .code = "BracketRight" },
    .{ .keycode = 28, .code = "Enter" },
    .{ .keycode = 29, .code = "ControlLeft" },
    .{ .keycode = 30, .code = "KeyA" },
    .{ .keycode = 31, .code = "KeyS" },
    .{ .keycode = 32, .code = "KeyD" },
    .{ .keycode = 33, .code = "KeyF" },
    .{ .keycode = 34, .code = "KeyG" },
    .{ .keycode = 35, .code = "KeyH" },
    .{ .keycode = 36, .code = "KeyJ" },
    .{ .keycode = 37, .code = "KeyK" },
    .{ .keycode = 38, .code = "KeyL" },
    .{ .keycode = 39, .code = "Semicolon" },
    .{ .keycode = 40, .code = "Quote" },
    .{ .keycode = 41, .code = "Backquote" },
    .{ .keycode = 42, .code = "ShiftLeft" },
    .{ .keycode = 43, .code = "Backslash" },
    .{ .keycode = 44, .code = "KeyZ" },
    .{ .keycode = 45, .code = "KeyX" },
    .{ .keycode = 46, .code = "KeyC" },
    .{ .keycode = 47, .code = "KeyV" },
    .{ .keycode = 48, .code = "KeyB" },
    .{ .keycode = 49, .code = "KeyN" },
    .{ .keycode = 50, .code = "KeyM" },
    .{ .keycode = 51, .code = "Comma" },
    .{ .keycode = 52, .code = "Period" },
    .{ .keycode = 53, .code = "Slash" },
    .{ .keycode = 54, .code = "ShiftRight" },
    .{ .keycode = 55, .code = "NumpadMultiply" },
    .{ .keycode = 56, .code = "AltLeft" },
    .{ .keycode = 57, .code = "Space" },
    .{ .keycode = 58, .code = "CapsLock" },
    .{ .keycode = 59, .code = "F1" },
    .{ .keycode = 60, .code = "F2" },
    .{ .keycode = 61, .code = "F3" },
    .{ .keycode = 62, .code = "F4" },
    .{ .keycode = 63, .code = "F5" },
    .{ .keycode = 64, .code = "F6" },
    .{ .keycode = 65, .code = "F7" },
    .{ .keycode = 66, .code = "F8" },
    .{ .keycode = 67, .code = "F9" },
    .{ .keycode = 68, .code = "F10" },
    .{ .keycode = 69, .code = "NumLock" },
    .{ .keycode = 70, .code = "ScrollLock" },
    .{ .keycode = 71, .code = "Numpad7" },
    .{ .keycode = 72, .code = "Numpad8" },
    .{ .keycode = 73, .code = "Numpad9" },
    .{ .keycode = 74, .code = "NumpadSubtract" },
    .{ .keycode = 75, .code = "Numpad4" },
    .{ .keycode = 76, .code = "Numpad5" },
    .{ .keycode = 77, .code = "Numpad6" },
    .{ .keycode = 78, .code = "NumpadAdd" },
    .{ .keycode = 79, .code = "Numpad1" },
    .{ .keycode = 80, .code = "Numpad2" },
    .{ .keycode = 81, .code = "Numpad3" },
    .{ .keycode = 82, .code = "Numpad0" },
    .{ .keycode = 83, .code = "NumpadDecimal" },
    .{ .keycode = 86, .code = "IntlBackslash" },
    .{ .keycode = 87, .code = "F11" },
    .{ .keycode = 88, .code = "F12" },
    .{ .keycode = 89, .code = "IntlRo" },
    .{ .keycode = 92, .code = "Convert" },
    .{ .keycode = 93, .code = "KanaMode" },
    .{ .keycode = 94, .code = "NonConvert" },
    .{ .keycode = 96, .code = "NumpadEnter" },
    .{ .keycode = 97, .code = "ControlRight" },
    .{ .keycode = 98, .code = "NumpadDivide" },
    .{ .keycode = 99, .code = "PrintScreen" },
    .{ .keycode = 100, .code = "AltRight" },
    .{ .keycode = 102, .code = "Home" },
    .{ .keycode = 103, .code = "ArrowUp" },
    .{ .keycode = 104, .code = "PageUp" },
    .{ .keycode = 105, .code = "ArrowLeft" },
    .{ .keycode = 106, .code = "ArrowRight" },
    .{ .keycode = 107, .code = "End" },
    .{ .keycode = 108, .code = "ArrowDown" },
    .{ .keycode = 109, .code = "PageDown" },
    .{ .keycode = 110, .code = "Insert" },
    .{ .keycode = 111, .code = "Delete" },
    .{ .keycode = 113, .code = "AudioVolumeMute" },
    .{ .keycode = 114, .code = "AudioVolumeDown" },
    .{ .keycode = 115, .code = "AudioVolumeUp" },
    .{ .keycode = 116, .code = "Power" },
    .{ .keycode = 117, .code = "NumpadEqual" },
    .{ .keycode = 119, .code = "Pause" },
    .{ .keycode = 121, .code = "NumpadComma" },
    .{ .keycode = 124, .code = "IntlYen" },
    .{ .keycode = 125, .code = "MetaLeft" },
    .{ .keycode = 126, .code = "MetaRight" },
    .{ .keycode = 127, .code = "ContextMenu" },
    .{ .keycode = 128, .code = "BrowserStop" },
    .{ .keycode = 133, .code = "Copy" },
    .{ .keycode = 135, .code = "Paste" },
    .{ .keycode = 137, .code = "Cut" },
    .{ .keycode = 138, .code = "Help" },
    .{ .keycode = 140, .code = "LaunchApp2" },
    .{ .keycode = 142, .code = "Sleep" },
    .{ .keycode = 143, .code = "WakeUp" },
    .{ .keycode = 144, .code = "LaunchApp1" },
    .{ .keycode = 155, .code = "LaunchMail" },
    .{ .keycode = 156, .code = "BrowserFavorites" },
    .{ .keycode = 158, .code = "BrowserBack" },
    .{ .keycode = 159, .code = "BrowserForward" },
    .{ .keycode = 161, .code = "Eject" },
    .{ .keycode = 163, .code = "MediaTrackNext" },
    .{ .keycode = 164, .code = "MediaPlayPause" },
    .{ .keycode = 165, .code = "MediaTrackPrevious" },
    .{ .keycode = 166, .code = "MediaStop" },
    .{ .keycode = 171, .code = "MediaSelect" },
    .{ .keycode = 172, .code = "BrowserHome" },
    .{ .keycode = 173, .code = "BrowserRefresh" },
    .{ .keycode = 179, .code = "NumpadParenLeft" },
    .{ .keycode = 180, .code = "NumpadParenRight" },
    .{ .keycode = 183, .code = "F13" },
    .{ .keycode = 184, .code = "F14" },
    .{ .keycode = 185, .code = "F15" },
    .{ .keycode = 186, .code = "F16" },
    .{ .keycode = 187, .code = "F17" },
    .{ .keycode = 188, .code = "F18" },
    .{ .keycode = 189, .code = "F19" },
    .{ .keycode = 190, .code = "F20" },
    .{ .keycode = 191, .code = "F21" },
    .{ .keycode = 192, .code = "F22" },
    .{ .keycode = 193, .code = "F23" },
    .{ .keycode = 194, .code = "F24" },
    .{ .keycode = 217, .code = "BrowserSearch" },
};

const testing = std.testing;

test "rex's key names, mods and text limits" {
    var buf: [24]u8 = undefined;
    try testing.expectEqualStrings("key_a", nameOfEvdev(30, &buf));
    try testing.expectEqualStrings("digit_1", nameOfEvdev(2, &buf));
    try testing.expectEqualStrings("f11", nameOfEvdev(87, &buf));
    try testing.expectEqualStrings("arrow_up", nameOfEvdev(103, &buf));
    try testing.expectEqualStrings("numpad_subtract", nameOfEvdev(74, &buf));
    try testing.expectEqualStrings("bracket_left", nameOfEvdev(26, &buf));
    // Every key rex names that evdev has, from each family; any other is
    // unidentified.
    const named = [_]struct { u32, []const u8 }{
        .{ 29, "control_left" },      .{ 54, "shift_right" },        .{ 126, "meta_right" },
        .{ 58, "caps_lock" },         .{ 69, "num_lock" },           .{ 55, "numpad_multiply" },
        .{ 117, "numpad_equal" },     .{ 179, "numpad_paren_left" }, .{ 183, "f13" },
        .{ 194, "f24" },              .{ 99, "print_screen" },       .{ 119, "pause" },
        .{ 164, "media_play_pause" }, .{ 115, "audio_volume_up" },   .{ 144, "launch_app_1" },
        .{ 158, "browser_back" },     .{ 116, "power" },             .{ 143, "wake_up" },
        .{ 133, "copy" },             .{ 138, "help" },              .{ 89, "intl_ro" },
        .{ 93, "kana_mode" },         .{ 94, "non_convert" },        .{ 84, "unidentified" },
        .{ 240, "unidentified" },
    };
    for (named) |row| try testing.expectEqualStrings(row[1], nameOfEvdev(row[0], &buf));
    try testing.expect(isModifier(nameOfEvdev(56, &buf)) and isModifier("meta_right") and isModifier("shift_left"));
    try testing.expect(isModifier("caps_lock"));
    try testing.expect(isModifier("num_lock"));
    try testing.expect(!isModifier("key_a") and !isModifier(unidentified));
    for (evdev_codes[1..], evdev_codes[0 .. evdev_codes.len - 1]) |code, before| try testing.expect(code.keycode > before.keycode);
    var m: [Mods.max_text]u8 = undefined;
    try testing.expectEqualStrings("shift+ctrl+super", (Mods{ .shift = true, .ctrl = true, .super = true }).text(&m));
    try testing.expectEqualStrings("", (Mods{}).text(&m));
    try testing.expectEqual(Mods.max_text, (@as(Mods, @bitCast(@as(u10, 0x3ff)))).text(&m).len);
    // A side only with its modifier held: a right alt that is AltGr holds
    // no alt. Consumed modifiers are among those held.
    var down: Held = .empty;
    down.set(54);
    down.set(100);
    try testing.expectEqual(Mods{ .shift = true, .ctrl = true, .shift_side = true }, (Mods{ .shift = true, .ctrl = true }).sided(&down));
    try testing.expectEqual(Mods{ .shift = true }, (Mods{ .shift = true, .caps_lock = true }).within(.{ .shift = true, .alt = true }));
    var long: [6000]u8 = undefined;
    for (0..3000) |i| long[2 * i ..][0..2].* = "\u{e9}".*;
    const first = nextChunk(&long);
    try testing.expect(first.len <= max_input_bytes and std.unicode.utf8ValidateSlice(first));
    try testing.expect(!validText("a\x00b"));
    const json = try clientKey(testing.allocator, "session:x", @as(?[]const u8, null), .{ .key = "key_a", .text = "a", .unshifted_codepoint = 'a' }, null);
    defer testing.allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"mods\":\"\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"block_id\":null") != null);
    // Every field rex reads: consumed_mods, a lock, a side, composing.
    const full = try clientKey(testing.allocator, "session:x", "block:y", .{ .key = "key_a", .mods = .{ .shift = true, .caps_lock = true, .shift_side = true }, .consumed = .{ .shift = true }, .text = "A", .unshifted_codepoint = 'a', .composing = true }, null);
    defer testing.allocator.free(full);
    try testing.expectEqualStrings(
        \\{"session_id":"session:x","block_id":"block:y","key":{"key":"key_a","mods":"shift+caps_lock+shift_side","consumed_mods":"shift","text":"A","unshifted_codepoint":97,"composing":true,"action":"press"}}
    , full);
    // A sequence's last key carries the keys before it.
    const last = try clientKey(testing.allocator, "session:x", "block:y", .{ .key = "key_c", .text = "c", .unshifted_codepoint = 'c' }, &.{ "ctrl+b", "x" });
    defer testing.allocator.free(last);
    try testing.expect(std.mem.endsWith(u8, last, "\"action\":\"press\"},\"prefix\":[\"ctrl+b\",\"x\"]}"));
}
