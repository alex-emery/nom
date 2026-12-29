//! The keyboard's held modifiers and the press a key event is, read from GTK when the desk asks.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const keymap = @import("../desk/keymap.zig");
const keys = @import("../term/keys.zig");

/// The press a key event is: its modifiers, the physical key's W3C code,
/// and the name rex gives it: a named key's, else the character the key
/// types with no modifier on the layout it was pressed in, and the one it
/// types as pressed. `buf` holds the bytes of both.
pub fn pressOf(ctrl: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, buf: *[8]u8) keymap.Press {
    const code = keys.codeOfEvdev(keycode -% 8) orelse "";
    var name: []const u8 = keymap.nameOfCode(code) orelse "";
    if (name.len == 0) {
        var base: c.guint = keyval;
        if (c.gtk_event_controller_get_current_event(@ptrCast(ctrl))) |event| {
            _ = c.gdk_display_translate_key(c.gdk_event_get_display(event), keycode, 0, @intCast(c.gdk_key_event_get_layout(event)), &base, null, null, null);
        }
        var cp: u21 = @intCast(@min(c.gdk_keyval_to_unicode(base), 0x10ffff));
        if (cp < 128) cp = std.ascii.toLower(@intCast(cp));
        if (cp != 0) name = buf[0 .. std.unicode.utf8Encode(cp, buf) catch 0];
    }
    const typed = c.gdk_keyval_to_unicode(keyval);
    var out = press(state);
    if (typed > ' ') out.typed = buf[4..][0 .. std.unicode.utf8Encode(@intCast(@min(typed, 0x10ffff)), buf[4..]) catch 0];
    out.code = code;
    out.name = name;
    return out;
}

pub fn press(state: c.GdkModifierType) keymap.Press {
    return .{
        .ctrl = state & c.GDK_CONTROL_MASK != 0,
        .alt = state & c.GDK_ALT_MASK != 0,
        .shift = state & c.GDK_SHIFT_MASK != 0,
        .super = state & c.GDK_SUPER_MASK != 0,
    };
}

pub fn held(display: *c.GdkDisplay) keymap.Press {
    const keyboard = seatKeyboard(display) orelse return .{};
    return press(c.gdk_device_get_modifier_state(keyboard));
}

pub fn watch(display: *c.GdkDisplay, func: *const fn (*c.GObject, ?*c.GParamSpec, ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void {
    const keyboard = seatKeyboard(display) orelse return;
    g.connect(keyboard, "notify::modifier-state", func, data);
}

/// Stops every watch made with `data`: the keyboard outlives the windows
/// that watch it.
pub fn unwatch(display: *c.GdkDisplay, data: ?*anyopaque) void {
    const keyboard = seatKeyboard(display) orelse return;
    _ = c.g_signal_handlers_disconnect_matched(@ptrCast(keyboard), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, data);
}

fn seatKeyboard(display: *c.GdkDisplay) ?*c.GdkDevice {
    const seat = c.gdk_display_get_default_seat(display) orelse return null;
    return c.gdk_seat_get_keyboard(seat);
}
