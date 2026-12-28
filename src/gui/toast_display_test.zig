//! The toasts' window tests: a toast sits 12 px from the window's corner at the Notification Position, which config.toml moves, with the newest nearest the edge, drawn in the theme's chrome colours in a light and a dark scheme, and a real press on its button reaches its owner and closes it, as the close x and Dismiss Notice close one.
const std = @import("std");
const c = @import("gobject.zig").c;
const test_pointer = @import("test_pointer.zig");
const test_rig = @import("test_rig.zig");
const Window = @import("window.zig").Window;
const Toasts = @import("toasts.zig").Toasts;
const desk = @import("../desk/toasts.zig");

const testing = std.testing;

fn laidOut(win: *Window) !void {
    const Shown = struct {
        fn reached(w: *Window) bool {
            if (w.toasts.rows.items.len != w.toasts.queue.visible().len) return false;
            for (w.toasts.rows.items) |row| if (c.gtk_widget_get_mapped(row.root) == 0 or c.gtk_widget_get_width(row.root) == 0) return false;
            return true;
        }
    };
    try test_pointer.spinUntil(win, Shown.reached);
}

/// The row's box in the window's content, the toasts' overlay.
fn boundsOf(win: *Window, key: desk.Key) !c.graphene_rect_t {
    const row = win.toasts.rowOf(key) orelse return error.TestNoToast;
    return test_rig.boundsIn(row.root, c.gtk_widget_get_parent(win.toasts.box).?);
}

pub fn colourOf(widget: *c.GtkWidget) u24 {
    var rgba: c.GdkRGBA = undefined;
    c.gtk_widget_get_color(widget, &rgba);
    return @import("settings_themes.zig").hexOf(rgba);
}

fn shows(win: *Window, key: desk.Key) bool {
    for (win.toasts.queue.visible()) |t| if (t.key.eql(key)) return true;
    return false;
}

const problems: desk.Toast = .{ .key = .config_problems, .kind = .warning, .icon = .warning, .title = "1 problem in init.lua", .body = "init.lua:80: unknown action", .buttons = .{ .{ .label = "Open Config File", .id = 7 }, null } };
const failed: desk.Toast = .{ .key = .{ .action_failed = 1 }, .kind = .@"error", .icon = .@"error", .title = "Action failed" };

test "toasts sit 12 px from the window's corner at the Notification Position, the newest nearest the edge, in the theme's panel, text, muted, warning and error colours in a light and a dark scheme; a button, the close x and Dismiss Notice each close one; a toast slides in and, leaving, stays in its place and takes no press until it has gone, the same notice shown again keeping its row; with Animation Style off both are at once" {
    const rig = try test_rig.Rig.openWith("", .{ .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    win.toasts.show(problems);
    win.toasts.show(failed);
    try laidOut(win);
    const content = c.gtk_widget_get_parent(win.toasts.box);
    const width: f32 = @floatFromInt(c.gtk_widget_get_width(content));
    const height: f32 = @floatFromInt(c.gtk_widget_get_height(content));
    const newest = try boundsOf(win, failed.key);
    const older = try boundsOf(win, problems.key);
    try testing.expectApproxEqAbs(width - 12, newest.origin.x + newest.size.width, 0.5);
    try testing.expectApproxEqAbs(height - 12, newest.origin.y + newest.size.height, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 8), newest.origin.y - older.origin.y - older.size.height, 0.5);

    const Scheme = struct {
        win: *Window,
        dark: bool,
        fn reached(self: @This()) bool {
            const want = if (self.dark) self.win.cfg.dark else self.win.cfg.light;
            return self.win.theme.background == want.background;
        }
    };
    for ([_]bool{ false, true }) |dark| {
        try rig.apply(if (dark) "[appearance]\nscheme = \"dark\"\n" else "[appearance]\nscheme = \"light\"\n");
        try test_pointer.spinUntil(Scheme{ .win = win, .dark = dark }, Scheme.reached);
        try test_rig.framesPainted(win.window);
        try test_rig.Pixels.save(win.window, if (dark) "toast-dark.png" else "toast-light.png");
        const palette = win.style.last.?.palette;
        const warned = win.toasts.rowOf(problems.key).?;
        const errored = win.toasts.rowOf(failed.key).?;
        const frame = try test_rig.Pixels.read(warned.root);
        defer frame.deinit();
        try testing.expect(test_rig.near(frame.at(7, frame.height / 2), palette.panel));
        try testing.expectEqual(palette.text, colourOf(warned.root));
        try testing.expectEqual(palette.muted, colourOf(warned.body));
        try testing.expectEqual(palette.warning, colourOf(warned.title));
        try testing.expectEqual(palette.warning, colourOf(warned.icon));
        try testing.expectEqual(palette.error_color, colourOf(errored.title));
        try testing.expectEqual(palette.error_color, colourOf(errored.icon));
        try testing.expectEqual(palette.text, colourOf(warned.buttons[0]));
        try testing.expectEqual(palette.text, colourOf(c.gtk_widget_get_first_child(test_rig.find(warned.root, .{ .class = "nom-toast-close" }).?).?));
    }

    var chord_buf: [64]u8 = undefined;
    var want_buf: [96]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "Dismiss notice  {s}", .{win.keymap.chordOf("client.notice.dismiss", &chord_buf)});
    try testing.expectEqualStrings(want, std.mem.span(c.gtk_widget_get_tooltip_text(test_rig.find(win.toasts.rows.items[0].root, .{ .class = "nom-toast-close" }))));

    win.run(.{ .action = .notice_dismiss });
    try testing.expect(!shows(win, failed.key));
    try testing.expect(shows(win, problems.key));
    try testing.expect(win.toasts.rowOf(failed.key) == null);

    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try testing.expect(!try test_rig.logHas("toast-button key=config_problems id=7"));
    try pointer.click(win.toasts.rows.items[0].buttons[0]);
    const Gone = struct {
        fn reached(w: *Window) bool {
            return w.toasts.queue.items.items.len == 0;
        }
    };
    try test_pointer.spinUntil(win, Gone.reached);
    try testing.expect(try test_rig.logHas("toast-button key=config_problems id=7"));

    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    test_rig.Releases.serve(win, "0.0.9");
    win.scheduleUpdate();
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 1 }, test_rig.Releases.Answered.reached);
    try laidOut(win);
    try testing.expect(shows(win, .update));
    try pointer.click(win.toasts.rowOf(.update).?.buttons[0]);
    try opened.wait(1);
    try testing.expectEqualStrings(@import("../desk/fixture.zig").release_newest, opened.urls.items[0]);

    win.toasts.show(problems);
    win.toasts.show(failed);
    try laidOut(win);
    for (win.toasts.rows.items) |row| if (row.key.eql(problems.key)) try pointer.click(test_rig.find(row.root, .{ .class = "nom-toast-close" }).?);
    const Closed = struct {
        fn reached(w: *Window) bool {
            return !shows(w, problems.key);
        }
    };
    try test_pointer.spinUntil(win, Closed.reached);
    try testing.expect(shows(win, failed.key));

    win.toasts.show(problems);
    try laidOut(win);
    try rig.apply("[notifications]\nposition = \"top-left\"\n");
    const Moved = struct {
        fn reached(w: *Window) bool {
            const at = boundsOf(w, failed.key) catch return false;
            return @abs(at.origin.x - 12) < 0.5;
        }
    };
    try test_pointer.spinUntil(win, Moved.reached);
    try laidOut(win);
    const top = try boundsOf(win, problems.key);
    const below = try boundsOf(win, failed.key);
    try testing.expectApproxEqAbs(@as(f32, 12), top.origin.x, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 12), top.origin.y, 0.5);
    try testing.expect(top.origin.y + top.size.height <= below.origin.y);
    try rig.apply("[sidebar]\nlayout = \"above\"\n[notifications]\nposition = \"top-left\"\n");
    try test_rig.framesRest(win);
    try testing.expectApproxEqAbs(@as(f32, 44 + 12), (try boundsOf(win, problems.key)).origin.y, 0.5);

    test_rig.animations(true);
    defer test_rig.animations(false);
    try rig.apply("[appearance]\nanimation = \"natural\"\n");
    win.toasts.dismiss(problems.key);
    win.toasts.dismiss(failed.key);
    try test_pointer.spinUntil(win, emptied);
    const keys = [_]desk.Key{ .{ .action_failed = 2 }, .{ .action_failed = 3 }, .{ .action_failed = 4 }, .{ .action_failed = 5 } };
    var rows: [keys.len]*c.GtkWidget = undefined;
    for (keys, &rows) |key, *row| {
        win.toasts.show(.{ .key = key, .title = "Action failed" });
        row.* = win.toasts.rowOf(key).?.reveal;
        try testing.expect(!revealed(row.*));
        try testing.expectEqual(@as(c.GtkOverflow, c.GTK_OVERFLOW_VISIBLE), c.gtk_widget_get_overflow(row.*));
    }
    try test_pointer.spinUntil(rows[3], revealed);
    win.toasts.dismiss(keys[3]);
    try testing.expect(win.toasts.rowOf(keys[3]) == null);
    try testing.expect(c.gtk_widget_get_can_target(rows[3]) == 0);
    try testing.expectEqual(@as(c.GtkOverflow, c.GTK_OVERFLOW_HIDDEN), c.gtk_widget_get_overflow(rows[3]));
    rows[0] = win.toasts.rowOf(keys[0]).?.reveal;
    var child = c.gtk_widget_get_first_child(win.toasts.box);
    for (rows) |row| {
        try testing.expectEqual(@as(?*c.GtkWidget, row), child);
        child = c.gtk_widget_get_next_sibling(child);
    }
    try test_pointer.spinUntil(win, threeRows);
    try test_rig.framesRest(win);

    win.toasts.dismiss(keys[2]);
    win.toasts.show(.{ .key = keys[2], .title = "Action failed" });
    try testing.expectEqual(rows[2], win.toasts.rowOf(keys[2]).?.reveal);
    try testing.expectEqual(@as(usize, 3), win.toasts.rows.items.len);
    rows[1] = win.toasts.rowOf(keys[1]).?.reveal;
    win.toasts.dismiss(keys[1]);
    try testing.expectEqual(@as(?*c.GtkWidget, rows[1]), c.gtk_widget_get_next_sibling(rows[0]));
    try testing.expectEqual(@as(?*c.GtkWidget, rows[2]), c.gtk_widget_get_next_sibling(rows[1]));
    win.toasts.show(.{ .key = keys[1], .title = "Action failed" });

    try rig.apply("[appearance]\nanimation = \"off\"\n");
    win.toasts.dismiss(keys[2]);
    try testing.expectEqual(@as(usize, 2), win.toasts.rows.items.len);
    win.toasts.show(problems);
    try testing.expect(revealed(win.toasts.rowOf(problems.key).?.reveal));
    c.gtk_widget_set_child_visible(win.toasts.box, 0);
    win.toasts.dismiss(problems.key);
    try testing.expectEqual(@as(usize, 2), win.toasts.rows.items.len);

    var closing: Toasts = undefined;
    closing.init(testing.allocator, .bottom_right, win.toasts.calls);
    closing.motion_ms = 300;
    const host_window = c.gtk_window_new().?;
    c.gtk_window_set_child(@ptrCast(host_window), closing.box);
    c.gtk_window_present(@ptrCast(host_window));
    closing.show(problems);
    try testing.expect(c.gtk_widget_get_mapped(closing.rows.items[0].reveal) != 0);
    closing.deinit();
    c.gtk_window_destroy(@ptrCast(host_window));
}

fn revealed(reveal: *c.GtkWidget) bool {
    return c.gtk_revealer_get_child_revealed(@ptrCast(reveal)) != 0;
}

fn emptied(win: *Window) bool {
    return win.toasts.rows.items.len == 0;
}

fn threeRows(win: *Window) bool {
    return win.toasts.rows.items.len == 3;
}
