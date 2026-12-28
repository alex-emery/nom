//! Test support for shortcuts.zig's tests: a row by its title, and a layer's text.
const std = @import("std");
const shortcuts = @import("shortcuts.zig");
const keymap = @import("keymap.zig");

pub fn layerText(a: std.mem.Allocator, layer: keymap.Layer) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    var json: std.json.Stringify = .{ .writer = &aw.writer };
    try keymap.writeLayer(&json, layer);
    return aw.toOwnedSlice();
}

pub fn rowTitled(list: []const shortcuts.Row, title: []const u8) shortcuts.Row {
    for (list) |row| if (std.mem.eql(u8, row.title, title)) return row;
    unreachable;
}
