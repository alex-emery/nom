//! The ghostty VT stream handler a terminal parses its program's bytes with.
const std = @import("std");
const ghostty = @import("ghostty-vt");

pub const Stream = ghostty.Stream(Handler);

pub fn addRowsFirst(engine: *const ghostty.Terminal, cols: u16, rows: u16) bool {
    return cols < engine.cols and rows > engine.rows;
}

pub const Handler = struct {
    terminal: ghostty.TerminalStream.Handler,

    pub fn init(engine: *ghostty.Terminal) Handler {
        return .{ .terminal = .init(engine) };
    }

    pub fn deinit(self: *Handler) void {
        self.terminal.deinit();
    }

    pub fn vt(self: *Handler, comptime action: ghostty.StreamAction.Tag, value: ghostty.StreamAction.Value(action)) void {
        switch (action) {
            .set_mode, .reset_mode, .save_mode, .restore_mode => if (value.mode == .enable_mode_3 or value.mode == .@"132_column") return,
            else => {},
        }
        self.terminal.vt(action, value);
    }
};

test "ordinary mode save and restore and RIS retain standard Ghostty semantics" {
    const a = std.testing.allocator;
    var engine = try ghostty.Terminal.init(std.testing.io, a, .{ .cols = 96, .rows = 6 });
    defer engine.deinit(a);
    var stream = Stream.init(.{ .allocator = a, .handler = .init(&engine) });
    defer stream.deinit();
    stream.nextSlice("\x1b[?1h\x1b[?1s\x1b[?1l\x1b[?1r");
    try std.testing.expect(engine.modes.get(.cursor_keys));
    try std.testing.expect(!engine.modes.getDefault(.cursor_keys));
    const restored = engine.modes;
    stream.nextSlice("\x1b[?1r");
    try std.testing.expectEqualDeep(restored, engine.modes);
    stream.nextSlice("\x1bc");
    try std.testing.expectEqualDeep(ghostty.modes.ModeState{}, engine.modes);
    try std.testing.expectEqual(96, engine.cols);
    try std.testing.expectEqual(6, engine.rows);
    try std.testing.expect(!stream.handler.terminal.semantic_failure);
}
