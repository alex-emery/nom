//! A real keyboard for the GTK window tests: the private compositor's virtual keyboard.
//! It is the rig's keyboard helper, which the headless display launcher builds
//! into its private root. A test presses and releases a key by its evdev code
//! with the modifier state the event carries, and waits on the state it
//! expects to change. It runs on the launcher's private compositor only.
const std = @import("std");
const test_pointer = @import("test_pointer.zig");

pub const Keyboard = struct {
    helper: test_pointer.Helper,

    pub fn start() !Keyboard {
        return .{ .helper = try test_pointer.Helper.launched("NOM_GUI_TEST_KEYBOARD") };
    }

    pub fn stop(self: Keyboard) void {
        self.helper.stop();
    }

    pub fn down(self: Keyboard, key: u32, mods: u32) !void {
        try self.send("down", key, mods);
    }

    pub fn up(self: Keyboard, key: u32, mods: u32) !void {
        try self.send("up", key, mods);
    }

    /// The helper answers once the compositor has the event; GTK's side
    /// comes after, so a test waits on the state it expects to change.
    fn send(self: Keyboard, verb: []const u8, key: u32, mods: u32) !void {
        var buffer: [64]u8 = undefined;
        try self.helper.say(try std.fmt.bufPrint(&buffer, "{s} {d} {d}\n", .{ verb, key, mods }), null);
    }

    pub fn hold(self: Keyboard, chord: []const u8) !void {
        const parsed = keymap.parseKey(chord) orelse return error.TestKeySyntax;
        const wanted = chordMods(parsed.mods);
        var held: u32 = 0;
        const key = try evdevOf(chord);
        for (chord_mods) |m| {
            if (wanted & m.bit == 0) continue;
            held |= m.bit;
            try self.down(m.key, held);
        }
        if (modifierKey(parsed.key)) |mod_key| {
            held |= modifierBit(mod_key) orelse 0;
            try self.down(mod_key, held);
            return;
        }
        try self.down(key, held);
    }

    /// Lets go of a chord `hold` pressed: its key, then its modifiers.
    pub fn lift(self: Keyboard, chord: []const u8) !void {
        const parsed = keymap.parseKey(chord) orelse return error.TestKeySyntax;
        const key = try evdevOf(chord);
        var held = chordMods(parsed.mods);
        if (modifierKey(parsed.key)) |mod_key| {
            held &= ~(modifierBit(mod_key) orelse 0);
            try self.up(mod_key, held);
            return;
        }
        try self.up(key, held);
        var i = chord_mods.len;
        while (i > 0) {
            i -= 1;
            const m = chord_mods[i];
            if (held & m.bit == 0) continue;
            held &= ~m.bit;
            try self.up(m.key, held);
        }
    }

    pub fn press(self: Keyboard, chord: []const u8) !void {
        try self.hold(chord);
        try self.lift(chord);
    }

    /// Types text as a US keyboard types it, one unshifted key at a time.
    pub fn typeText(self: Keyboard, text: []const u8) !void {
        for (text) |ch| {
            var one: [1]u8 = .{ch};
            switch (ch) {
                ' ' => try self.press("space"),
                'a'...'z', '0'...'9', '-', '=', '[', ']', ';', '\'', '`', ',', '.', '/' => try self.press(&one),
                else => return error.TestKeyUnknown,
            }
        }
    }
};

const keymap = @import("../desk/keymap.zig");
const key_names = @import("../term/keys.zig");

/// evdev's keycodes for the modifiers a chord can hold, in the order the
/// helper presses them, and its modifier bits (xkb's).
const chord_mods = [_]struct { key: u32, bit: u32 }{
    .{ .key = 29, .bit = 4 },
    .{ .key = 42, .bit = 1 },
    .{ .key = 56, .bit = 8 },
};

fn chordMods(mods: keymap.Mods) u32 {
    var held: u32 = 0;
    if (mods.ctrl) held |= 4;
    if (mods.shift) held |= 1;
    if (mods.alt) held |= 8;
    return held;
}

fn modifierBit(key: u32) ?u32 {
    for (chord_mods) |m| if (m.key == key) return m.bit;
    return null;
}

fn modifierKey(name: []const u8) ?u32 {
    if (std.ascii.eqlIgnoreCase(name, "ctrl")) return 29;
    if (std.ascii.eqlIgnoreCase(name, "alt")) return 56;
    return null;
}

pub fn code(chord: []const u8) u32 {
    return evdevOf(chord) catch @panic("unknown test key");
}

/// The evdev keycode a rex chord names, through keymap's parse and an
/// inversion of term/keys.zig's evdev table.
pub fn evdevOf(chord: []const u8) !u32 {
    const parsed = keymap.parseKey(chord) orelse return error.TestKeySyntax;
    if (modifierKey(parsed.key)) |key| return key;
    var buf: [24]u8 = undefined;
    const event = keymap.keyEvent(parsed, &buf) orelse return error.TestKeyUnknown;
    var keycode: u32 = 1;
    while (keycode < 256) : (keycode += 1) {
        var name_buf: [24]u8 = undefined;
        const evdev_name = key_names.nameOfEvdev(keycode, &name_buf);
        if (std.mem.eql(u8, evdev_name, event.key)) return keycode;
    }
    return error.TestKeyUnknown;
}
