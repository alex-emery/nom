//! The test root for GTK window code, run on the headless display's private compositor.
//! Its files map real toplevels, so they run through the headless display
//! launcher (zig build test-gui), never on the caller's display.
test {
    _ = @import("gui/test_display_guard.zig");
    _ = @import("gui/application.zig");
    _ = @import("gui/gobject.zig");
    _ = @import("gui/nom_icons.zig");
    _ = @import("gui/font.zig");
    _ = @import("gui/render/gl.zig");
    _ = @import("gui/render/cells.zig");
    _ = @import("gui/sidebar_display_test.zig");
    _ = @import("gui/pane_display_test.zig");
    _ = @import("gui/settings_display_test.zig");
    _ = @import("gui/transfer_display_test.zig");
    _ = @import("gui/keys_display_test.zig");
    _ = @import("gui/toast_display_test.zig");
    _ = @import("gui/popover_test.zig");
    _ = @import("gui/connection_display_test.zig");
    _ = @import("gui/wakes.zig");
    _ = @import("gui/audio_test.zig");
}
