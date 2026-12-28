//! Test support for nom_icons.zig's tests: whether the display's icon theme resolves a name.
const std = @import("std");
const c = @import("gobject.zig").c;

pub fn resolves(theme: *c.GtkIconTheme, name: [:0]const u8) bool {
    if (c.gtk_icon_theme_has_icon(theme, name.ptr) != 0) return true;
    std.debug.print("no icon named {s} in the display's icon theme\n", .{name});
    return false;
}
