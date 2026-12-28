//! The display tests' gate: they run only on the headless launcher's private compositor.
const std = @import("std");
const os = @import("../os.zig");

fn ownsDisplay(marker: ?[]const u8, runtime_dir: ?[]const u8) bool {
    const held = marker orelse return false;
    const owner = runtime_dir orelse return false;
    return held.len > 0 and std.mem.eql(u8, held, owner);
}

fn env(name: [:0]const u8) ?[]const u8 {
    const value = os.getenv(name) orelse return null;
    return std.mem.span(value);
}

/// Fails the calling test unless the launcher's marker names the runtime
/// dir the display lives in. The GUI root's whole value is that its windows
/// never reach a display nobody owns, so this is an error, not a skip: a
/// skip would turn the root green and empty.
pub fn requireOwnedDisplay() error{TestDisplayNotOwned}!void {
    if (ownsDisplay(env("NOM_GUI_TEST_HEADLESS"), env("XDG_RUNTIME_DIR"))) return;
    return error.TestDisplayNotOwned;
}

test "the gate opens only when the marker names the runtime dir" {
    const marker = try std.testing.allocator.dupe(u8, "/rig-root");
    defer std.testing.allocator.free(marker);
    // A second copy of the same text, so the proof is value equality, not
    // the one pointer handed to both parameters.
    const same_root = try std.testing.allocator.dupe(u8, "/rig-root");
    defer std.testing.allocator.free(same_root);
    const other_root = try std.testing.allocator.dupe(u8, "/other-root");
    defer std.testing.allocator.free(other_root);
    try std.testing.expect(ownsDisplay(marker, same_root));
    try std.testing.expect(!ownsDisplay(marker, other_root));
    try std.testing.expect(!ownsDisplay(null, same_root));
    try std.testing.expect(!ownsDisplay(marker, null));
    try std.testing.expect(!ownsDisplay("", ""));
}
