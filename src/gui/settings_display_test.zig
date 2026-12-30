//! The Settings window's tests: its pages and Search Settings, a row's change reaching config.toml in place and a hand edit reaching its row, an entry row's text going to the parser as typed, and Settings › Shortcuts: its filter, a real press opening the recorder, a recorded key on the row, a row's button kept through the filter and a new keymap, a row and a category a keymap drops going while the rows left keep their widgets, Copy Shortcuts as Lua and Reset, and Settings › Integrations: its table and switches from rex skill status, and the setup and remove it asks of a stand-in rex, never of rex skill; and Settings › Diagnostics: its rows, the warning while rex doesn't answer, and its timer only while it shows; changes in one turn applying at once and written in order, and one waiting when the window goes still written; and the New Sessions and Shell rows: what Apply takes, refuses and shows back.
const std = @import("std");
const os = @import("../os.zig");
const g = @import("gobject.zig");
const c = g.c;
const settings = @import("../desk/settings.zig");
const fixture = @import("../desk/fixture.zig");
const config_mod = @import("../desk/config.zig");
const test_pointer = @import("test_pointer.zig");
const Window = @import("window.zig").Window;
const keymap = @import("../desk/keymap.zig");
const Settings = @import("settings.zig").Settings;
const shortcuts_page = @import("settings_shortcuts.zig");
const integrations_page = @import("settings_integrations.zig");
const settings_themes = @import("settings_themes.zig");
const prefs_mod = @import("../desk/prefs.zig");
const pane_display = @import("pane_display_test.zig");
const test_rig = @import("test_rig.zig");
const theme = @import("../desk/theme.zig");
const colourOf = @import("toast_display_test.zig").colourOf;
const popover_test = @import("popover_test.zig");
const update = @import("../desk/update.zig");
const notice = @import("../desk/notice.zig");
const store_mod = @import("../desk/store.zig");
const watch = @import("../watch.zig");
const endpoint = @import("../rex/endpoint.zig");
const diagnostics_page = @import("settings_diagnostics.zig");

const testing = std.testing;
const a = std.heap.c_allocator;

pub const rowOf = fixture.rowOf;

fn fileText(rig: *test_rig.Rig) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(os.io(), rig.config_path, a, .limited(64 * 1024));
}

pub fn fileHas(path: []const u8, needle: []const u8) !bool {
    const text = try std.Io.Dir.cwd().readFileAlloc(os.io(), path, a, .limited(64 * 1024));
    defer a.free(text);
    return std.mem.indexOf(u8, text, needle) != null;
}

const Searched = struct {
    want: []const u8,
    heard: bool = false,
    fn reached(s: *const Searched) bool {
        return s.heard;
    }
    fn hear(entry: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const s: *Searched = @ptrCast(@alignCast(data.?));
        if (std.mem.eql(u8, std.mem.span(c.gtk_editable_get_text(@ptrCast(entry))), s.want)) s.heard = true;
    }
};

fn typeSearch(entry: *c.GtkWidget, text: [:0]const u8) !void {
    var searched: Searched = .{ .want = text };
    const id = c.g_signal_connect_data(@ptrCast(entry), "search-changed", @ptrCast(&Searched.hear), &searched, null, 0);
    defer c.g_signal_handler_disconnect(@ptrCast(entry), id);
    c.gtk_editable_set_text(@ptrCast(entry), text.ptr);
    try test_pointer.spinUntil(&searched, Searched.reached);
}

fn labelText(label: *c.GtkWidget) []const u8 {
    return std.mem.span(c.gtk_label_get_text(@ptrCast(label)));
}

fn height(w: *c.GtkWidget) c_int {
    var natural: c_int = 0;
    c.gtk_widget_measure(w, c.GTK_ORIENTATION_VERTICAL, -1, null, &natural, null, null);
    return natural;
}

fn recordLabel(page: *shortcuts_page.Page, title: []const u8) []const u8 {
    const row = test_rig.find(page.list, .{ .row = title }) orelse return "(no row)";
    return std.mem.span(c.gtk_button_get_label(@ptrCast(test_rig.find(row, .{ .type = c.gtk_button_get_type() }) orelse return "(no button)")));
}

fn listed(page: *shortcuts_page.Page, title: []const u8) bool {
    const row = test_rig.find(page.list, .{ .row = title }) orelse return false;
    return c.gtk_widget_get_mapped(row) != 0;
}

const Labelled = struct {
    win: *Window,
    title: []const u8,
    label: []const u8,
    fn reached(l: @This()) bool {
        l.win.refresh();
        return std.mem.eql(u8, recordLabel(l.win.settings.?.shortcuts_page.?, l.title), l.label);
    }
};

const Read = struct {
    page: *integrations_page.Page,
    reads: u32,
    busy: bool = false,
    fn reached(r: @This()) bool {
        return r.page.reads >= r.reads and r.page.busy == r.busy;
    }
};

fn pressMenuItem(pointer: test_pointer.Pointer, card: *settings_themes.Card, n: usize) !void {
    try pointer.click(card.menu.?);
    const items = c.gtk_popover_get_child(c.gtk_menu_button_get_popover(@ptrCast(card.menu.?)));
    var at = c.gtk_widget_get_first_child(items).?;
    for (0..n) |_| at = c.gtk_widget_get_next_sibling(at).?;
    try pointer.click(at);
}

const ThemeIs = struct {
    win: *Window,
    light: bool,
    name: []const u8,
    fn reached(t: @This()) bool {
        const held = if (t.light) t.win.cfg.config.theme.light else t.win.cfg.config.theme.dark;
        return if (held) |h| std.mem.eql(u8, h, t.name) else false;
    }
};

const FamilyLen = struct {
    win: *Window,
    want: usize,
    fn reached(t: @This()) bool {
        return t.win.cfg.config.font.family.len == t.want;
    }
};

/// A widget shown inside the window, as a sheet is once it has opened.
const OnScreen = struct {
    widget: *c.GtkWidget,
    window: *c.GtkWidget,
    fn reached(o: @This()) bool {
        var bounds: c.graphene_rect_t = undefined;
        if (c.gtk_widget_get_mapped(o.widget) == 0 or c.gtk_widget_compute_bounds(o.widget, o.window, &bounds) == 0) return false;
        const inside = bounds.origin.x >= 0 and bounds.origin.y >= 0 and bounds.origin.x + bounds.size.width <= @as(f32, @floatFromInt(c.gtk_widget_get_width(o.window))) and bounds.origin.y + bounds.size.height <= @as(f32, @floatFromInt(c.gtk_widget_get_height(o.window)));
        return inside and bounds.size.width > 20;
    }
};

const EditorOpen = struct {
    fn reached(_: void) bool {
        return settings_themes.Editor.shown != null;
    }
};

const EditorClean = struct {
    editor: *const settings_themes.Editor,
    fn reached(s: @This()) bool {
        return !s.editor.dirty();
    }
};

const EditorGone = struct {
    fn reached(_: void) bool {
        return settings_themes.Editor.shown == null;
    }
};

const Asked = struct {
    fn reached(strip: *settings_themes.Strip) bool {
        return strip.asked != null;
    }
};

/// The card of a strip by its theme's name, as the strip holds it now: a rebuild replaces them all.
fn cardNamed(strip: *settings_themes.Strip, name: []const u8) *settings_themes.Card {
    for (strip.cards.items) |*card| if (std.mem.eql(u8, card.name, name)) return card;
    unreachable;
}

fn exists(path: []const u8) bool {
    std.Io.Dir.cwd().access(os.io(), path, .{}) catch return false;
    return true;
}

fn serverKnown(w: *Window) bool {
    const own = w.store.ownHost() orelse return false;
    return own.isUp() and own.instance.version.len > 0 and w.installed != null;
}

fn visible(s: *Settings) []const u8 {
    return std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(@alignCast(s.stack))));
}

fn showSettings(rig: *test_rig.Rig) !*Settings {
    try rig.until(.{ .host_up = rig.host() });
    rig.win.?.run(.{ .action = .settings });
    return rig.win.?.settings orelse error.TestNoSettings;
}

test "Settings lists its pages and shows the one window when asked again, its Server page shows the uptime, the versions and Stop or Restart, App Version says on one line that the last check failed and on the next what the last check that worked found and when, at one height and width in every state, its lines where the design puts them, and greys Check Now while a check runs, and a wake checks again at once after a failed check or once the last answer is a day old by the wall clock, else leaves the daily check due what is left of that day, Server and Remote Hosts are found by search, and a query lists its rows over their page, none says so and a result shows its page, brings its row into view and ends the search, Return in the field moves to the first result and Return there chooses it, Return in an empty field leaves it there, and Escape in the field ends a search, then closes Settings, Escape elsewhere in Settings closes it too, but only a dropdown that is open, and a prefs.json nom can't read is left as it was through the update owner's automatic change" {
    const unreadable = "{\"sidebar\": 3}";
    const prefs_path = try prefs_mod.path(testing.allocator);
    defer testing.allocator.free(prefs_path);
    try os.createTrustedDirPath(std.fs.path.dirname(prefs_path).?);
    try std.Io.Dir.cwd().writeFile(os.io(), .{ .sub_path = prefs_path, .data = unreadable });
    defer test_rig.Rig.removePrefs();
    {
        const far = try test_rig.Rig.openWith("", .{ .rex = try test_rig.env("NOM_GUI_TEST_REX2") });
        defer far.close();
        const server = (try showSettings(far)).server_page.?;
        try test_pointer.spinUntil(far.win.?, serverKnown);
        far.win.?.start.state = .idle;
        far.win.?.refresh();
        try testing.expect(c.gtk_widget_get_visible(server.stop) == 0);
        try testing.expect(c.gtk_widget_get_visible(server.restart) == 0);
        far.win.?.run(.{ .action = .config_reload });
        try testing.expectEqualStrings(notice.not_local, test_rig.toastOf(far.win.?, .config_reload).?.body);
    }
    const rig = try test_rig.Rig.openWith("", .{});
    defer rig.close();
    const win = rig.win.?;
    try testing.expect(win.settings == null);
    // The rex a restart would run, as the Server page reads it: not the one running.
    const printed = [_]?[*:0]const u8{ "printf", "rex 9.9.9\n", null };
    win.version_argv = &printed;
    const s = try showSettings(rig);
    win.run(.{ .action = .settings });
    try testing.expect(win.settings.? == s);
    try testing.expect(s.listed_count == 10);
    try testing.expectEqualDeep([_]settings.Page{ .general, .server, .remote_hosts, .interface, .themes, .terminal, .shortcuts, .integrations, .notifications, .diagnostics }, s.listed[0..10].*);
    try testing.expectEqualStrings("general", visible(s));

    try test_pointer.spinUntil(win, serverKnown);
    const server = s.server_page.?;
    const own = rig.host();
    try testing.expect(std.mem.startsWith(u8, std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(server.row))), "Running for "));
    const popover = c.gtk_menu_button_get_popover(@ptrCast(server.info));
    try testing.expect(test_rig.says(c.gtk_popover_get_child(popover).?, "Running Server") and test_rig.says(c.gtk_popover_get_child(popover).?, "After Restart") and test_rig.says(c.gtk_popover_get_child(popover).?, "9.9.9"));
    try testing.expect(c.gtk_widget_get_visible(server.notice) != 0);
    try testing.expect(std.mem.endsWith(u8, std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(server.notice))), "the installed rex is 9.9.9."));
    // The rig dials the server's socket: Stop is there; Restart waits for a window
    // that wasn't given --rex, as the status page's Start does.
    try testing.expect(own.dialTry() == .unix and c.gtk_widget_get_visible(server.stop) != 0 and c.gtk_widget_get_visible(server.restart) == 0);
    win.start.state = .idle;
    win.refresh();
    try testing.expect(c.gtk_widget_get_visible(server.restart) != 0 and c.gtk_widget_get_visible(server.notice_restart) != 0);
    win.start.state = .given;
    win.refresh();
    try testing.expect(c.gtk_widget_get_visible(server.restart) == 0);

    const pointer = try test_pointer.Pointer.start(s.window);
    defer pointer.stop();
    const app_version = s.update_row.?;
    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    test_rig.Releases.serve(win, "0.1.0-dev");
    s.follow();
    try testing.expectEqualStrings("nom 0.1.0-dev", labelText(app_version.title));
    try testing.expectEqualStrings("", labelText(app_version.status));
    try testing.expect(c.gtk_widget_get_visible(app_version.button) == 0);
    win.checkUpdate();
    try testing.expect(!win.update.checking);
    test_rig.Releases.serve(win, "0.0.9");
    s.follow();
    const tall = height(app_version.row);
    try test_rig.framesPainted(app_version.row);
    const wide = c.gtk_widget_get_width(app_version.row);
    const title_at = try test_rig.boundsIn(app_version.title, app_version.row);
    const failure_at = try test_rig.boundsIn(app_version.failure, app_version.row);
    const last_at = try test_rig.boundsIn(app_version.status, app_version.row);
    try testing.expectEqual(@as(f32, 7), title_at.origin.y);
    try testing.expectEqual(title_at.origin.y + title_at.size.height + 3, failure_at.origin.y);
    try testing.expectEqual(failure_at.origin.y + failure_at.size.height - 2, last_at.origin.y);
    try testing.expectEqualStrings("nom 0.0.9", labelText(app_version.title));
    try testing.expectEqualStrings("", labelText(app_version.status));
    test_rig.Releases.failure = error.UnknownHost;
    try pointer.click(app_version.button);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 1 }, test_rig.Releases.Answered.reached);
    try testing.expectEqualStrings("Couldn't check for updates.", labelText(app_version.failure));
    try testing.expect(c.gtk_widget_has_css_class(app_version.failure, "error") != 0);
    try testing.expectEqualStrings("", labelText(app_version.status));
    try testing.expectEqual(tall, height(app_version.row));
    test_rig.Releases.failure = null;
    try pointer.click(app_version.button);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 2 }, test_rig.Releases.Answered.reached);
    try testing.expectEqualStrings("nom 0.0.9 → 0.0.10", labelText(app_version.title));
    try testing.expectEqualStrings("", labelText(app_version.failure));
    try testing.expectEqualStrings("Last checked 07:12", labelText(app_version.status));
    try testing.expectEqual(tall, height(app_version.row));
    try testing.expectEqualStrings("Check Now", std.mem.span(c.gtk_button_get_label(@ptrCast(app_version.button))));
    try test_rig.framesPainted(app_version.row);
    try test_rig.Pixels.save(app_version.row, "row-g.png");
    try testing.expectEqualStrings("nom 0.0.10 is available", test_rig.toastOf(win, .update).?.title);
    try testing.expectEqualStrings("v0.0.10", win.update.announced.?);
    try rig.until(.saved);
    const held = try std.Io.Dir.cwd().readFileAlloc(os.io(), prefs_path, testing.allocator, .limited(4096));
    defer testing.allocator.free(held);
    try testing.expectEqualStrings(unreadable, held);
    try test_rig.Releases.dayLater(win);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 3 }, test_rig.Releases.Answered.reached);
    try pointer.click(app_version.view);
    try opened.wait(1);
    try testing.expectEqualStrings(fixture.release_newest, opened.urls.items[0]);
    win.toasts.dismiss(.update);
    try pointer.click(app_version.button);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 4 }, test_rig.Releases.Answered.reached);
    try testing.expect(test_rig.toastOf(win, .update) == null);
    test_rig.Releases.failure = error.UnknownHost;
    try pointer.click(app_version.button);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 5 }, test_rig.Releases.Answered.reached);
    try testing.expectEqualStrings("Couldn't check for updates.", labelText(app_version.failure));
    try testing.expectEqualStrings("Last checked 07:12", labelText(app_version.status));
    try testing.expectEqual(tall, height(app_version.row));
    test_rig.Releases.wall_ms += update.day_ms;
    s.follow();
    try testing.expectEqualStrings("Last checked 17 Dec, 07:12", labelText(app_version.status));
    try test_rig.framesPainted(app_version.row);
    try testing.expectEqual(wide, c.gtk_widget_get_width(app_version.row));
    test_rig.Releases.failure = null;
    win.checkUpdate();
    try testing.expect(c.gtk_widget_get_sensitive(app_version.button) == 0);
    try testing.expectEqualStrings("Couldn't check for updates.", labelText(app_version.failure));
    try testing.expectEqualStrings("Last checked 17 Dec, 07:12", labelText(app_version.status));
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 6 }, test_rig.Releases.Answered.reached);
    try testing.expect(c.gtk_widget_get_sensitive(app_version.button) != 0);
    try testing.expectEqualStrings("Last checked 07:12", labelText(app_version.status));
    test_rig.Releases.wall_ms += update.day_ms;
    Window.woke(win, false);
    try testing.expect(win.update.checking);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 7 }, test_rig.Releases.Answered.reached);
    test_rig.Releases.wall_ms += 23 * std.time.ms_per_hour;
    Window.woke(win, true);
    try testing.expect(!win.update.checking);
    const due = c.g_main_context_find_source_by_id(null, win.update_timer) orelse return error.TestNoRecheck;
    const left_us = c.g_source_get_ready_time(due) - c.g_get_monotonic_time();
    try testing.expect(left_us <= std.time.us_per_hour);
    try testing.expect(left_us > std.time.us_per_hour - std.time.us_per_min);
    test_rig.Releases.failure = error.UnknownHost;
    try pointer.click(app_version.button);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 8 }, test_rig.Releases.Answered.reached);
    test_rig.Releases.failure = null;
    Window.woke(win, false);
    try testing.expect(win.update.checking);
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 9 }, test_rig.Releases.Answered.reached);
    test_rig.Releases.newest = "https://example.com/o/nom/releases/tag/v0.0.9";
    test_rig.Releases.wall_ms += std.time.ms_per_hour;
    win.checkUpdate();
    try test_pointer.spinUntil(test_rig.Releases.Answered{ .win = win, .n = 10 }, test_rig.Releases.Answered.reached);
    try testing.expectEqualStrings("nom 0.0.9", labelText(app_version.title));
    try testing.expectEqualStrings("Up to date. Last checked 07:12", labelText(app_version.status));
    try testing.expectEqualStrings("Check Now", std.mem.span(c.gtk_button_get_label(@ptrCast(app_version.button))));
    try test_rig.framesPainted(app_version.row);
    try test_rig.Pixels.save(app_version.row, "row-a.png");
    try typeSearch(s.search, "exits when empty");
    try testing.expectEqualStrings("results", visible(s));
    try testing.expectEqual(settings.Custom.server, settings.rows[s.found[0]].custom);
    try typeSearch(s.search, "qqqq");
    try testing.expectEqualStrings("none", visible(s));
    try typeSearch(s.search, "contrast");
    const keyboard = try rig.startKeyboard();
    try pointer.click(s.search);
    try test_pointer.spinUntil(s.search, focused);
    try keyboard.press("return");
    try test_pointer.spinUntil(@as(*c.GtkWidget, @ptrCast(@alignCast(c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.results)), 0)))), focused);
    try testing.expectEqualStrings("results", visible(s));
    try keyboard.press("return");
    try test_pointer.spinUntil(win, Escaped.reached);
    try testing.expectEqualStrings("terminal", visible(s));
    try pointer.click(s.search);
    try test_pointer.spinUntil(s.search, focused);
    try keyboard.press("return");
    var typed: Searched = .{ .want = "terminal anchoring" };
    const heard = c.g_signal_connect_data(@ptrCast(s.search), "search-changed", @ptrCast(&Searched.hear), &typed, null, 0);
    try keyboard.typeText("terminal anchoring");
    try test_pointer.spinUntil(&typed, Searched.reached);
    c.g_signal_handler_disconnect(@ptrCast(s.search), heard);
    const anchoring = s.widgets[s.found[0]].?;
    _ = c.g_signal_emit_by_name(s.results, "row-activated", c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.results)), 0));
    try testing.expectEqualStrings("interface", visible(s));
    try test_pointer.spinUntil(anchoring, test_rig.inScrollView);

    try typeSearch(s.search, "contrast");
    try pointer.click(s.search);
    try test_pointer.spinUntil(s.search, focused);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, Escaped.reached);
    try testing.expect(win.settings != null);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, Escaped.closed);

    const again = try showSettings(rig);
    const mouse = try test_pointer.Pointer.start(again.window);
    defer mouse.stop();
    const interface_row: *c.GtkWidget = @ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(again.sidebar)), 3));
    const scheme: *c.GtkWidget = @ptrCast(@alignCast(c.g_object_ref(again.widgets[rowOf("appearance.scheme")].?)));
    defer c.g_object_unref(scheme);
    try mouse.click(interface_row);
    try test_pointer.spinUntil(scheme, test_rig.laid);
    try mouse.click(scheme);
    try test_pointer.spinUntil(PopoverIs{ .row = scheme, .want = true }, PopoverIs.reached);
    try keyboard.press("escape");
    try test_pointer.spinUntil(PopoverIs{ .row = scheme, .want = false }, PopoverIs.reached);
    try testing.expect(win.settings != null);
    try mouse.click(interface_row);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, Escaped.closed);
}

const PopoverIs = struct {
    row: *c.GtkWidget,
    want: bool,

    fn reached(s: @This()) bool {
        const popover = test_rig.find(s.row, .{ .type = c.gtk_popover_get_type() }) orelse return !s.want;
        return (c.gtk_widget_get_mapped(popover) != 0) == s.want;
    }
};

const OnList = struct {
    window: *c.GtkWidget,
    row: *c.GtkWidget,
    item: []const u8,

    fn reached(s: @This()) bool {
        const focus: *c.GtkWidget = c.gtk_window_get_focus(@ptrCast(s.window)) orelse return false;
        return focus != s.row and c.gtk_widget_is_ancestor(focus, s.row) != 0 and test_rig.says(focus, s.item);
    }
};

fn focused(field: *c.GtkWidget) bool {
    return c.gtk_window_is_active(@ptrCast(@alignCast(c.gtk_widget_get_root(field)))) != 0 and c.gtk_widget_get_state_flags(field) & c.GTK_STATE_FLAG_FOCUS_WITHIN != 0;
}

const Escaped = struct {
    fn reached(w: *Window) bool {
        const open = w.settings orelse return true;
        return c.gtk_editable_get_text(@ptrCast(open.search))[0] == 0 and c.gtk_editable_get_text(@ptrCast(open.shortcuts_page.?.filter))[0] == 0;
    }

    fn closed(w: *Window) bool {
        return w.settings == null;
    }
};

test "the Shortcuts page filters by a title, an action or a chord, a real press on a row's button opens the palette's recorder over its chip, what is recorded shows on the row, and the menu copies the shortcuts as Lua and resets them, and Escape in its filter clears it, then closes Settings" {
    const rig = try test_rig.Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const s = try showSettings(rig);
    try test_pointer.spinUntil(test_rig.KeymapAnswered{ .rig = rig }, test_rig.KeymapAnswered.reached);
    const keys = s.shortcuts_page.?;
    const dir = win.config_dir orelse return error.TestNoConfigDir;
    const shortcuts_path = try std.fmt.allocPrintSentinel(a, "{s}/shortcuts.json", .{dir}, 0);
    defer a.free(shortcuts_path);
    defer _ = c.g_remove(shortcuts_path.ptr);
    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 6));
    try testing.expectEqualStrings("shortcuts", visible(s));
    try testing.expect(listed(keys, "New Tab"));
    try testing.expect(listed(keys, "Toggle Sidebar"));
    try typeSearch(keys.filter, "client.tab.new");
    try testing.expect(listed(keys, "New Tab"));
    try testing.expect(!listed(keys, "Toggle Sidebar"));
    // View, Toggle Sidebar's section, has no row the filter finds: it hides, heading and all.
    try testing.expect(c.gtk_widget_get_visible(c.gtk_widget_get_parent(c.gtk_widget_get_parent(test_rig.find(keys.list, .{ .row = "Toggle Sidebar" }).?).?)) == 0);
    try typeSearch(keys.filter, "ctrl+shift+t");
    try testing.expect(listed(keys, "New Tab"));
    try testing.expect(!listed(keys, "Toggle Sidebar"));
    try typeSearch(keys.filter, "qqqq");
    try testing.expect(c.gtk_widget_get_mapped(keys.empty) != 0);
    try testing.expect(!listed(keys, "New Tab"));
    try typeSearch(keys.filter, "client.tab.ne");
    try test_pointer.spinUntil(Labelled{ .win = win, .title = "New Tab", .label = "Ctrl+Shift+T" }, Labelled.reached);
    {
        const pointer = try test_pointer.Pointer.start(s.window);
        defer pointer.stop();
        const keyboard = try rig.startKeyboard();
        const main = try test_pointer.Pointer.start(win.window);
        defer main.stop();
        // Held, so a button made again can't take its address.
        const button = g.ref(test_rig.find(test_rig.find(keys.list, .{ .row = "New Tab" }).?, .{ .type = c.gtk_button_get_type() }).?);
        defer g.unref(button);
        // A letter typed that still finds the row leaves its button where it was, under the pointer.
        try typeSearch(keys.filter, "client.tab.new");
        try testing.expect(test_rig.find(test_rig.find(keys.list, .{ .row = "New Tab" }).?, .{ .type = c.gtk_button_get_type() }).? == button);
        try testing.expect(c.gtk_widget_get_mapped(button) != 0);
        // The recorder is the palette's, in the main window, over the action's chip; the keys go where the pointer rests; Escape records nothing.
        try pointer.click(button);
        try rig.until(.{ .palette = .{ .win = win, .open = true, .record = true } });
        try main.moveTo(win.window, 5, 5);
        try rig.until(.{ .active = win });
        try testing.expectEqualStrings("New Tab", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
        try testing.expectEqualStrings("Ctrl+Shift+T", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
        try keyboard.press("escape");
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        try testing.expect(win.shortcuts.entries.len == 0 and !rig.writing(shortcuts_path) and c.g_file_test(shortcuts_path.ptr, c.G_FILE_TEST_EXISTS) == 0);
        // Ctrl+Shift+Alt+J, recorded from the page, is on the row once rex answers with its layer.
        try pointer.click(button);
        try rig.until(.{ .palette = .{ .win = win, .open = true, .record = true } });
        try main.moveTo(win.window, 5, 5);
        try rig.until(.{ .active = win });
        try keyboard.press("ctrl+shift+alt+j");
        try test_pointer.spinUntil(Labelled{ .win = win, .title = "New Tab", .label = "Ctrl+Shift+Alt+J" }, Labelled.reached);
        try testing.expect(test_rig.find(test_rig.find(keys.list, .{ .row = "New Tab" }).?, .{ .type = c.gtk_button_get_type() }).? == button);
        try testing.expect(c.gtk_widget_get_mapped(button) != 0);
        try rig.until(.saved);
        try testing.expect(c.g_file_test(shortcuts_path.ptr, c.G_FILE_TEST_EXISTS) != 0);
    }
    win.copyShortcutsLua();
    var lua: [256]u8 = undefined;
    try testing.expectEqualStrings("rex.bind(\"ctrl+alt+shift+j\", \"client.tab.new\")\n", pane_display.localText(c.gtk_widget_get_clipboard(win.window).?, &lua));
    try testing.expectEqualStrings("Copied shortcuts as Lua", test_rig.toastOf(win, .shortcuts_done).?.title);
    win.resetShortcuts();
    try test_pointer.spinUntil(Labelled{ .win = win, .title = "New Tab", .label = "Ctrl+Shift+T" }, Labelled.reached);
    try testing.expectEqualStrings("Reset shortcuts", test_rig.toastOf(win, .shortcuts_done).?.title);
    try typeSearch(keys.filter, "");
    // A keymap that drops a row, and a whole category: the row goes, and the
    // section left with none; the rows that stay keep their widgets.
    var lua_arena = std.heap.ArenaAllocator.init(a);
    defer lua_arena.deinit();
    const init_lua = (keymap.problemsOf(lua_arena.allocator(), rig.host().keymap_text).config orelse return error.TestNoConfigFile).path;
    defer test_rig.writeFile(init_lua, "") catch {};
    try test_rig.writeFile(init_lua,
        \\rex.action{ name = "nomkeep", title = "Nom Keep", category = "Nomtest", run = function(ctx) return true end }
        \\rex.action{ name = "nomdrop", title = "Nom Drop", category = "Nomtest", run = function(ctx) return true end }
        \\rex.action{ name = "nomlone", title = "Nom Lone", category = "Nomlone", run = function(ctx) return true end }
        \\
    );
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomlone", .title = "Nom Lone" }, test_rig.Declared.reached);
    // Held, so a row made again can't take its address.
    const keep = g.ref(test_rig.find(keys.list, .{ .row = "Nom Keep" }).?);
    defer g.unref(keep);
    const new_tab = g.ref(test_rig.find(keys.list, .{ .row = "New Tab" }).?);
    defer g.unref(new_tab);
    try testing.expect(test_rig.find(keys.list, .{ .row = "Nom Drop" }) != null);
    try testing.expect(test_rig.says(keys.list, "Nomlone"));
    try test_rig.writeFile(init_lua, "rex.action{ name = \"nomkeep\", title = \"Nom Keep\", category = \"Nomtest\", run = function(ctx) return true end }\n");
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomlone", .title = "nomlone" }, test_rig.Declared.reached);
    try testing.expect(test_rig.find(keys.list, .{ .row = "Nom Drop" }) == null);
    try testing.expect(!test_rig.says(keys.list, "Nomlone"));
    try testing.expect(test_rig.find(keys.list, .{ .row = "Nom Keep" }) == keep);
    try testing.expect(test_rig.find(keys.list, .{ .row = "New Tab" }) == new_tab);
    try test_rig.cleanLoad(rig, init_lua);

    const pointer = try test_pointer.Pointer.start(s.window);
    defer pointer.stop();
    const keyboard = try rig.startKeyboard();
    try typeSearch(keys.filter, "tab");
    try pointer.click(keys.filter);
    try test_pointer.spinUntil(keys.filter, focused);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, Escaped.reached);
    try testing.expect(win.settings != null);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, Escaped.closed);
}

const stand_in_rex =
    \\#!/bin/sh
    \\here=${0%/*}
    \\case " $* " in *" skill "*) ;; *) exec "$here/real" "$@" ;; esac
    \\shift 3
    \\case "$CLAUDE_CONFIG_DIR" in "${here%/*}"/*) ;; *) echo "the stand-in rex writes only inside its run" >&2; exit 1 ;; esac
    \\skill=$CLAUDE_CONFIG_DIR/skills/rex/SKILL.md
    \\case $1 in
    \\status)
    \\    [ -e "$here/mute" ] && exit 1
    \\    all=missing said=
    \\    [ -e "$skill" ] && all=current
    \\    claude=$all
    \\    [ -e "$skill" ] && [ "$(cat "$skill")" != rex ] && claude=outdated
    \\    [ -e "$here/naming" ] && said="\"session_naming\":$(cat "$here/naming"),"
    \\    agent() {
    \\        printf '{"id":"%s","detected":true,%s"items":[{"kind":"skill","state":"%s"},{"kind":"hook","state":"%s"},{"kind":"hook","state":"%s"}]}' "$1" "$said" "$2" "$2" "$all"
    \\    }
    \\    printf '{"harnesses":[%s,%s,{"id":"opencode"},{"id":"pi"}]}' "$(agent claude $claude)" "$(agent codex $all)"
    \\    ;;
    \\setup)
    \\    echo "$*" >>"$here/calls"
    \\    [ -p "$here/gate" ] && read -r word <"$here/gate"
    \\    [ "$word" = refused ] && exit 1
    \\    case $3 in
    \\    --session-naming) echo true >"$here/naming" ;;
    \\    --session-naming=false) echo false >"$here/naming" ;;
    \\    *) [ -e "$here/naming" ] || echo false >"$here/naming" ;;
    \\    esac
    \\    mkdir -p "${skill%/*}" && echo rex >"$skill"
    \\    ;;
    \\remove)
    \\    echo "$*" >>"$here/calls"
    \\    rm -f "$skill" "$here/naming"
    \\    ;;
    \\esac
    \\
;

const StandInRex = struct {
    dir: []u8,
    path: [:0]u8,
    gate: c_int = -1,

    fn install(here: []const u8) !StandInRex {
        const real = c.g_find_program_in_path("rex") orelse return error.TestNoRex;
        defer c.g_free(real);
        const dir = try std.fmt.allocPrint(a, "{s}/stand-in", .{here});
        try os.createTrustedDirPath(dir);
        const link = try std.fmt.allocPrintSentinel(a, "{s}/real", .{dir}, 0);
        defer a.free(link);
        if (c.symlink(real, link.ptr) != 0) return error.TestNoLink;
        const rex = try std.fmt.allocPrintSentinel(a, "{s}/rex", .{dir}, 0);
        defer a.free(rex);
        try std.Io.Dir.cwd().writeFile(os.io(), .{ .sub_path = rex, .data = stand_in_rex });
        if (c.chmod(rex.ptr, 0o755) != 0) return error.TestNoScript;
        const path = try a.dupeSentinel(u8, std.mem.span(os.getenv("PATH") orelse return error.TestNoPath), 0);
        const first = try std.fmt.allocPrintSentinel(a, "{s}:{s}", .{ dir, path }, 0);
        defer a.free(first);
        _ = c.g_setenv("PATH", first.ptr, 1);
        return .{ .dir = dir, .path = path };
    }

    fn hold(self: *StandInRex) !void {
        const fifo = try std.fmt.allocPrintSentinel(a, "{s}/gate", .{self.dir}, 0);
        defer a.free(fifo);
        if (c.mkfifo(fifo.ptr, 0o600) != 0) return error.TestNoFifo;
        self.gate = c.open(fifo.ptr, c.O_RDWR);
        if (self.gate < 0) return error.TestNoFifo;
    }

    fn release(self: StandInRex) !void {
        if (c.write(self.gate, "\n", 1) != 1) return error.TestNoRelease;
    }

    fn refuse(self: StandInRex) !void {
        if (c.write(self.gate, "refused\n", 8) != 8) return error.TestNoRelease;
    }

    fn mute(self: StandInRex) !void {
        const path = try std.fmt.allocPrint(a, "{s}/mute", .{self.dir});
        defer a.free(path);
        try std.Io.Dir.cwd().writeFile(os.io(), .{ .sub_path = path, .data = "" });
    }

    fn expectAsked(self: StandInRex, want: []const u8) !void {
        const path = try std.fmt.allocPrint(a, "{s}/calls", .{self.dir});
        defer a.free(path);
        const asked = try std.Io.Dir.cwd().readFileAlloc(os.io(), path, a, .limited(1 << 12));
        defer a.free(asked);
        try testing.expectEqualStrings(want, asked);
    }

    fn remove(self: StandInRex) void {
        _ = c.g_setenv("PATH", self.path.ptr, 1);
        if (self.gate >= 0) _ = c.close(self.gate);
        a.free(self.dir);
        a.free(self.path);
    }
};

fn editSkill(path: []const u8) !void {
    const held = try std.Io.Dir.cwd().readFileAlloc(os.io(), path, a, .limited(1 << 20));
    defer a.free(held);
    const edited = try std.mem.concat(a, u8, &.{ held, "\nedited\n" });
    defer a.free(edited);
    try std.Io.Dir.cwd().writeFile(os.io(), .{ .sub_path = path, .data = edited });
}

fn showIntegrations(s: *Settings) *integrations_page.Page {
    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 7));
    return s.integrations_page.?;
}

test "Integrations runs rex skill setup and remove on a stand-in rex, and its switches show what it says; Update, left of its switch while a found agent's skill is outdated, sets up again keeping the naming choice, as Install Rex for Agents does from the palette, with the switches and Update greyed until it ends, on a page opened again too, which starts no second setup, and a status that fails or a rex that can't start leaves the switches at what is true" {
    const home = std.mem.span(os.getenv("HOME") orelse return error.TestNoHome);
    // The launcher's HOME is relative to its private working directory.
    const here = try std.Io.Dir.cwd().realPathFileAlloc(os.io(), home, a);
    defer a.free(here);
    try testing.expect(std.mem.indexOf(u8, here, "/tmp/") != null);
    const claude_dir = try std.fmt.allocPrintSentinel(a, "{s}/agents-claude", .{here}, 0);
    defer a.free(claude_dir);
    _ = c.g_setenv("CLAUDE_CONFIG_DIR", claude_dir.ptr, 1);
    defer c.g_unsetenv("CLAUDE_CONFIG_DIR");
    const rig = try test_rig.Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    var stand_in = try StandInRex.install(here);
    defer stand_in.remove();
    const s = try showSettings(rig);

    const agents = showIntegrations(s);
    try testing.expect(c.gtk_widget_get_visible(agents.agents) == 0);
    try testing.expectEqualStrings("integrations", visible(s));
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 1 }, Read.reached);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(agents.integrate)) == 0 and c.gtk_widget_get_visible(agents.naming_section) == 0);
    try testing.expect(c.gtk_widget_get_visible(agents.agents) != 0);
    try testing.expect(test_rig.says(agents.agents, "Claude Code"));
    try testing.expect(test_rig.says(agents.agents, "OpenCode"));
    try testing.expect(test_rig.says(agents.agents, "Skill missing \u{b7} Hook missing \u{b7} Hook missing"));
    c.adw_switch_row_set_active(@ptrCast(agents.integrate), 1);
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 2 }, Read.reached);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(agents.integrate)) != 0 and c.gtk_widget_get_visible(agents.naming_section) != 0);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(agents.naming)) == 0);
    try testing.expect(test_rig.says(agents.agents, "Skill current \u{b7} Hook current \u{b7} Hook current"));
    c.adw_switch_row_set_active(@ptrCast(agents.naming), 1);
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 3 }, Read.reached);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(agents.naming)) != 0);
    c.adw_switch_row_set_active(@ptrCast(agents.integrate), 0);
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 4 }, Read.reached);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(agents.integrate)) == 0 and c.gtk_widget_get_visible(agents.naming_section) == 0);
    try testing.expect(test_rig.toastOf(win, .integration) == null);

    c.adw_switch_row_set_active(@ptrCast(agents.integrate), 1);
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 5 }, Read.reached);
    c.adw_switch_row_set_active(@ptrCast(agents.naming), 1);
    try test_pointer.spinUntil(Read{ .page = agents, .reads = 6 }, Read.reached);
    try testing.expect(c.gtk_widget_get_visible(agents.update) == 0);
    const skill_file = try std.fmt.allocPrint(a, "{s}/skills/rex/SKILL.md", .{claude_dir});
    defer a.free(skill_file);
    try editSkill(skill_file);
    s.close();

    const again = try showSettings(rig);
    const fresh = showIntegrations(again);
    try test_pointer.spinUntil(Read{ .page = fresh, .reads = 1 }, Read.reached);
    var texts: [256][]const u8 = undefined;
    var drawn: usize = 0;
    test_rig.labelsOf(c.gtk_stack_get_visible_child(@ptrCast(@alignCast(again.stack))), &texts, &drawn);
    try testing.expect(drawn < texts.len);
    var headings: usize = 0;
    for (texts[0..drawn]) |text| headings += @intFromBool(std.mem.eql(u8, text, "Coding Agents"));
    try testing.expectEqual(@as(usize, 1), headings);
    try testing.expect(test_rig.says(fresh.agents, "Skill outdated \u{b7} Hook outdated \u{b7} Hook current"));
    try testing.expect(c.gtk_widget_get_visible(fresh.update) != 0);
    try test_pointer.spinUntil(fresh.update, test_rig.laid);
    const toggle = test_rig.find(fresh.integrate, .{ .type = c.gtk_switch_get_type() }).?;
    const update_box = try test_rig.boundsIn(fresh.update, fresh.integrate);
    const toggle_box = try test_rig.boundsIn(toggle, fresh.integrate);
    try testing.expect(update_box.origin.x + update_box.size.width <= toggle_box.origin.x);
    try stand_in.hold();
    const pointer = try test_pointer.Pointer.start(again.window);
    defer pointer.stop();
    try pointer.click(fresh.update);
    try test_pointer.spinUntil(Read{ .page = fresh, .reads = 1, .busy = true }, Read.reached);
    try testing.expect(c.gtk_widget_is_sensitive(fresh.integrate) == 0);
    try testing.expect(c.gtk_widget_is_sensitive(fresh.naming) == 0);
    try testing.expect(c.gtk_widget_is_sensitive(fresh.update) == 0);
    try stand_in.release();
    try test_pointer.spinUntil(Read{ .page = fresh, .reads = 2 }, Read.reached);
    try testing.expect(test_rig.says(fresh.agents, "Skill current \u{b7} Hook current \u{b7} Hook current"));
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(fresh.naming)) != 0);
    try testing.expect(c.gtk_widget_get_visible(fresh.update) == 0);
    try testing.expect(c.gtk_widget_is_sensitive(fresh.integrate) != 0);

    try editSkill(skill_file);
    again.close();
    win.run(.{ .action = .agents_setup });
    const asked = win.settings orelse return error.TestNoSettings;
    try testing.expectEqualStrings("integrations", visible(asked));
    const opened = asked.integrations_page.?;
    try test_pointer.spinUntil(Read{ .page = opened, .reads = 1, .busy = true }, Read.reached);
    try testing.expect(c.gtk_widget_get_visible(opened.update) != 0);
    try testing.expect(c.gtk_widget_is_sensitive(opened.integrate) == 0);
    asked.close();

    const reopened = try showSettings(rig);
    const waiting = showIntegrations(reopened);
    try test_pointer.spinUntil(Read{ .page = waiting, .reads = 1, .busy = true }, Read.reached);
    try testing.expect(c.gtk_widget_is_sensitive(waiting.integrate) == 0);
    win.run(.{ .action = .agents_setup });
    try stand_in.release();
    try test_pointer.spinUntil(Read{ .page = waiting, .reads = 2 }, Read.reached);
    try testing.expect(test_rig.says(waiting.agents, "Skill current \u{b7} Hook current \u{b7} Hook current"));
    try testing.expect(c.gtk_widget_get_visible(waiting.update) == 0);

    win.run(.{ .action = .agents_setup });
    reopened.close();
    try stand_in.refuse();
    try rig.until(.{ .toast = .{ .win = win, .key = .integration } });
    try testing.expectEqualStrings("Couldn't update coding agents", test_rig.toastOf(win, .integration).?.title);

    const last = try showSettings(rig);
    const back = showIntegrations(last);
    try test_pointer.spinUntil(Read{ .page = back, .reads = 1 }, Read.reached);
    try stand_in.mute();
    c.adw_switch_row_set_active(@ptrCast(back.integrate), 0);
    try test_pointer.spinUntil(Read{ .page = back, .reads = 2 }, Read.reached);
    try testing.expectEqualStrings("Couldn't change the integration", (test_rig.toastOf(win, .integration) orelse return error.TestNoToast).title);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(back.integrate)) == 0);
    try testing.expect(c.gtk_widget_get_visible(back.naming_section) == 0);
    win.run(.{ .action = .agents_setup });
    try stand_in.release();
    try test_pointer.spinUntil(Read{ .page = back, .reads = 3 }, Read.reached);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(back.integrate)) != 0);
    try stand_in.expectAsked("setup --json\nsetup --json --session-naming\nremove --json\nsetup --json\nsetup --json --session-naming\nsetup --json\nsetup --json\nsetup --json\nremove --json\nsetup --json\n");

    _ = c.g_setenv("PATH", "/nonexistent", 1);
    c.adw_switch_row_set_active(@ptrCast(back.integrate), 0);
    const toast = test_rig.toastOf(win, .integration) orelse return error.TestNoToast;
    try testing.expectEqualStrings("Couldn't update coding agents", toast.title);
    try testing.expectEqualStrings("rex can't be started.", toast.body);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(back.integrate)) != 0);
    try testing.expect(c.gtk_widget_is_sensitive(back.integrate) != 0);
    try testing.expect(c.gtk_widget_is_sensitive(back.naming) != 0);
    last.close();

    const none = showIntegrations(try showSettings(rig));
    try testing.expectEqualStrings("Couldn't change the integration", (test_rig.toastOf(win, .integration) orelse return error.TestNoToast).title);
    c.adw_switch_row_set_active(@ptrCast(none.integrate), 1);
    try testing.expectEqualStrings("Couldn't update coding agents", (test_rig.toastOf(win, .integration) orelse return error.TestNoToast).title);
    try testing.expect(c.adw_switch_row_get_active(@ptrCast(none.integrate)) == 0);
}

const Moved = struct {
    page: *c.GtkAdjustment,
    from: f64,
    fn reached(s: @This()) bool {
        return c.gtk_adjustment_get_value(s.page) != s.from;
    }
};

const Thick = struct {
    win: *Window,
    quarters: u16,
    fn reached(s: @This()) bool {
        return s.win.cfg.config.cursor.thickness.quarters == s.quarters;
    }
};

test "a changed row is written into config.toml in place and a hand edit moves its row, a slider stops only on its steps and leaves the wheel to the page, an entry's text stays there while another row changes until Enter, what a setting can't be is refused under its row, kept there as typed and never written, a cleared colour is the theme's again, a config.toml emptied by a row is written and so is the next change, changes in one turn apply at once and are written in order, and a write that fails, a palette's too, is refused and puts back what the file holds, the palette's Terminal Font goes to its row here, and the default folder and startup command rows refuse an open quote, an empty program, a missing folder, a file and a relative path until the next change, save a command split and a folder under ~, show them back quoted, drop a late folder answer, survive Settings closing during a lookup, leave no apply button after Enter rewrites the text and keep the command out of toasts and nom.log" {
    const rig = try test_rig.Rig.openWith("# mine\n[font]\nsize = 12\n", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    const s = try showSettings(rig);

    const size = s.widgets[rowOf("font.size")].?;
    try testing.expectEqual(@as(f64, 12), c.adw_spin_row_get_value(@ptrCast(size)));

    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 3));
    try testing.expectEqualStrings("interface", visible(s));
    const confirm = s.widgets[rowOf("closing.confirm")].?;
    const chosen = test_rig.find(confirm, .{ .label = "Automatic" }) orelse return error.TestNoChoice;
    try test_pointer.spinUntil(chosen, test_rig.laid);
    try testing.expect(c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(chosen))) == 0);
    {
        const keyboard = rig.keyboard();
        const pointer = try test_pointer.Pointer.start(s.window);
        defer pointer.stop();
        const motion = s.widgets[rowOf("appearance.animation")].?;
        c.adw_combo_row_set_selected(@ptrCast(motion), 1);
        const Opening = struct { row: *c.GtkWidget, ticked: []const u8, below: []const u8 };
        for ([_]Opening{ .{ .row = s.widgets[rowOf("closing.time_limit")].?, .ticked = "1 minute", .below = "2 minutes" }, .{ .row = motion, .ticked = "Natural", .below = "Off" } }) |list| {
            errdefer std.debug.print("list ticked {s}\n", .{list.ticked});
            const closed: PopoverIs = .{ .row = list.row, .want = false };
            _ = c.gtk_widget_grab_focus(list.row);
            try test_pointer.spinUntil(list.row, test_rig.laid);
            const at = c.adw_combo_row_get_selected(@ptrCast(list.row));
            try pointer.click(list.row);
            try test_pointer.spinUntil(OnList{ .window = s.window, .row = list.row, .item = list.ticked }, OnList.reached);
            try keyboard.press("down");
            try test_pointer.spinUntil(OnList{ .window = s.window, .row = list.row, .item = list.below }, OnList.reached);
            try keyboard.press("return");
            try test_pointer.spinUntil(closed, PopoverIs.reached);
            try testing.expectEqual(at + 1, c.adw_combo_row_get_selected(@ptrCast(list.row)));
            try keyboard.press("return");
            try test_pointer.spinUntil(OnList{ .window = s.window, .row = list.row, .item = list.below }, OnList.reached);
            try keyboard.press("escape");
            try test_pointer.spinUntil(closed, PopoverIs.reached);
        }
    }
    const layout = s.widgets[rowOf("sidebar.layout")].?;
    try testing.expectEqualStrings("Left", std.mem.span(c.gtk_string_object_get_string(@ptrCast(c.adw_combo_row_get_selected_item(@ptrCast(layout))))));
    c.adw_combo_row_set_selected(@ptrCast(layout), 0);
    try testing.expectEqual(config_mod.ToolbarLayout.above, win.cfg.config.sidebar.layout);
    try testing.expect(c.gtk_revealer_get_reveal_child(@ptrCast(win.bar.root)) != 0);
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "layout = \"above\"\n"));
    c.adw_combo_row_set_selected(@ptrCast(layout), 1);
    try testing.expect(c.gtk_revealer_get_reveal_child(@ptrCast(win.bar.root)) == 0);

    // A switch writes its line after its table's others and keeps the comment.
    const remote = s.widgets[rowOf("remote_control")].?;
    const was = win.cfg.config.remote_control;
    c.adw_switch_row_set_active(@ptrCast(remote), @intFromBool(!was));
    try testing.expectEqual(!was, win.cfg.config.remote_control);
    try rig.until(.saved);
    {
        const text = try fileText(rig);
        defer a.free(text);
        try testing.expect(std.mem.startsWith(u8, text, "# mine\n"));
        try testing.expect(std.mem.indexOf(u8, text, "size = 12\n") != null);
        try testing.expect(std.mem.indexOf(u8, text, if (was) "remote_control = false" else "remote_control = true") != null);
    }

    // A hand edit moves the row without writing the file back.
    try rig.apply("[font]\nsize = 15\n");
    try testing.expectEqual(@as(f64, 15), c.adw_spin_row_get_value(@ptrCast(size)));
    const after = try fileText(rig);
    defer a.free(after);
    try testing.expectEqualStrings("[font]\nsize = 15\n", after);

    s.selectPage(.terminal);
    for ([_][]const u8{ "font.style", "font.weight", "font.line_height", "font.char_spacing" }) |key| {
        errdefer std.debug.print("the row {s}\n", .{key});
        const row = s.widgets[rowOf(key)].?;
        const unset = test_rig.find(row, .{ .label = "Default" }) orelse return error.TestNoDefault;
        try test_pointer.spinUntil(unset, test_rig.laid);
        try expectBesidePencil(row, unset);
        const title = test_rig.find(row, .{ .label = settings.rows[rowOf(key)].title }) orelse return error.TestNoTitle;
        try testing.expectEqual(win.theme.foreground, colourOf(title));
        try testing.expectEqual(win.theme.chromePalette().muted, colourOf(unset));
    }
    try rig.apply("[font]\nsize = 15\nweight = 500\n");
    const weight = s.widgets[rowOf("font.weight")].?;
    try testing.expectEqualStrings("500", g.editableText(weight));
    try testing.expectEqual(@as(f32, 1), c.gtk_editable_get_alignment(@ptrCast(weight)));
    try expectThemed(s, win.theme.chromePalette());
    try rig.apply("[font]\nsize = 15\n[theme]\nlight = \"Catppuccin Mocha\"\n");
    try testing.expectEqual(@as(u24, 0x1e1e2e), win.theme.background);
    try expectThemed(s, win.theme.chromePalette());
    try rig.apply("[font]\nsize = 15\n[appearance]\ntint = false\n");
    try testing.expectEqual(libadwaita_light, try groundsOf(s));
    try rig.apply("[font]\nsize = 15\n");

    const line_height = s.widgets[rowOf("font.line_height")].?;
    c.gtk_editable_set_text(@ptrCast(line_height), "20%");
    _ = c.g_signal_emit_by_name(line_height, "apply");
    try testing.expect(win.cfg.config.font.line_height != null);
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "line-height = "));
    try testing.expect(try fileHas(rig.config_path, "20%"));
    try enterRow(line_height, "2px");
    try expectRefused(line_height, s.parts[rowOf("font.line_height")][0].?, "Must be from -10 to +50 pixels, or from -50% to +200%");
    c.adw_spin_row_set_value(@ptrCast(size), 14);
    try testing.expectEqualStrings("2px", g.editableText(line_height));
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "line-height = 20%\n"));
    const foreground = s.widgets[rowOf("selection.foreground")].?;
    try enterRow(foreground, "");
    try testing.expectEqualStrings("theme", g.editableText(foreground));
    // Empty puts it back: its line goes.
    c.gtk_editable_set_text(@ptrCast(line_height), "");
    _ = c.g_signal_emit_by_name(line_height, "apply");
    try testing.expect(win.cfg.config.font.line_height == null);
    try rig.until(.saved);
    try testing.expect(!try fileHas(rig.config_path, "line-height"));

    win.run(.{ .action = .palette_toggle });
    test_rig.enterText(win, "terminal font");
    try testing.expectEqualStrings("terminal", visible(s));
    try test_pointer.spinUntil(s.widgets[rowOf("font.family")].?, test_rig.inScrollView);
    try test_rig.framesPainted(s.window);

    {
        const row = s.widgets[rowOf("cursor.thickness")].?;
        const scale = test_rig.find(row, .{ .type = c.gtk_scale_get_type() }) orelse return error.TestNoSlider;
        const pointer = try test_pointer.Pointer.start(s.window);
        defer pointer.stop();
        try popover_test.intoView(row);
        try pointer.hover(scale);
        var trough: c.GdkRectangle = undefined;
        c.gtk_range_get_range_rect(@ptrCast(scale), &trough);
        const middle: f32 = @floatFromInt(trough.x + @divTrunc(trough.width, 2));
        const across: f32 = @floatFromInt(trough.y + @divTrunc(trough.height, 2));
        try pointer.moveTo(scale, @floatFromInt(trough.x + trough.width - 1), across);
        try pointer.press();
        try test_pointer.spinUntil(Thick{ .win = win, .quarters = 12 }, Thick.reached);
        try pointer.moveTo(scale, middle + 5, across);
        try test_pointer.spinUntil(Thick{ .win = win, .quarters = 7 }, Thick.reached);
        try testing.expectEqual(@as(f64, 1.75), c.gtk_range_get_value(@ptrCast(scale)));
        try testing.expect(test_rig.says(row, "1.75 px"));
        try pointer.release();
        try rig.until(.saved);
        try testing.expect(try fileHas(rig.config_path, "[cursor]\nthickness = 1.75\n"));

        const scroller = c.gtk_widget_get_ancestor(row, c.gtk_scrolled_window_get_type()).?;
        const page = c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroller)).?;
        const from = c.gtk_adjustment_get_value(page);
        try pointer.wheel(1);
        try test_pointer.spinUntil(Moved{ .page = page, .from = from }, Moved.reached);
        try testing.expectEqual(@as(f64, 1.75), c.gtk_range_get_value(@ptrCast(scale)));
        try testing.expectEqual(@as(u16, 7), win.cfg.config.cursor.thickness.quarters);
        try rig.apply("[cursor]\nthickness = 2.25\n");
        try testing.expectEqual(@as(f64, 2.25), c.gtk_range_get_value(@ptrCast(scale)));
    }

    const label = s.widgets[rowOf("label")].?;
    try rig.apply("");
    try typeRow(label, "studio");
    c.adw_switch_row_set_active(@ptrCast(remote), @intFromBool(!was));
    try testing.expectEqualStrings("studio", g.editableText(label));
    try enterRow(label, "studio");
    try testing.expectEqualStrings("studio", win.cfg.config.label);
    try rig.until(.saved);
    try rig.apply("label = \"attic\"\n");
    try testing.expectEqualStrings("attic", g.editableText(label));
    try enterRow(label, "");
    try rig.until(.saved);
    const emptied = try fileText(rig);
    defer a.free(emptied);
    try testing.expectEqualStrings("", emptied);
    c.adw_spin_row_set_value(@ptrCast(size), 13);
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "size = 13\n"));

    // Changes in one turn apply at once, each on the one before, and go to
    // config.toml in order, one write in flight: the newest bytes wait in
    // one place, and no load starts while they do.
    {
        try rig.until(.{ .config_read = 0 });
        var reads = win.config_reads;
        c.adw_spin_row_set_value(@ptrCast(size), 16);
        c.adw_switch_row_set_active(@ptrCast(remote), @intFromBool(!was));
        c.adw_spin_row_set_value(@ptrCast(size), 17);
        c.adw_spin_row_set_value(@ptrCast(size), 18);
        try testing.expect(win.cfg.config.font.size.halves == 36 and win.cfg.config.remote_control == !was);
        try testing.expect(rig.save.saver.flight != null);
        try testing.expectEqual(@as(usize, 1), rig.save.saver.waiting.items.len);
        win.reloadNow();
        try testing.expect(!win.reload.loading and win.reload.owed);
        try rig.until(.saved);
        try testing.expect(try fileHas(rig.config_path, "size = 18\n"));
        try testing.expect(try fileHas(rig.config_path, if (was) "remote_control = false" else "remote_control = true"));
        // The load owed starts once they drain, and finds what is held.
        try rig.until(.{ .config_read = reads });
        try testing.expect(win.cfg.config.font.size.halves == 36 and win.cfg.config.remote_control == !was);

        // A change while config.toml can't be read, before any load says
        // so: its write fails, and the load it owes keeps what the file
        // last held, never the change. Then a change is refused at once,
        // and the row's value isn't kept.
        try testing.expectEqual(@as(c_int, 0), c.chmod(rig.config_path.ptr, 0));
        defer _ = c.chmod(rig.config_path.ptr, 0o644);
        reads = win.config_reads;
        c.adw_spin_row_set_value(@ptrCast(size), 19);
        try testing.expectEqual(@as(i64, 38), win.cfg.config.font.size.halves);
        try rig.until(.saved);
        try testing.expectEqualStrings("Couldn't save the setting", (test_rig.toastOf(win, .config_save) orelse return error.TestNoSaveToast).title);
        try rig.until(.{ .config_read = reads });
        try testing.expect(win.cfg.unreadable != null and win.cfg.config.font.size.halves == 36);
        win.toasts.dismiss(.config_save);
        c.adw_spin_row_set_value(@ptrCast(size), 20);
        try testing.expect(test_rig.toastOf(win, .config_save) != null and !rig.writing(win.cfg.target) and win.cfg.config.font.size.halves == 36);
        win.toasts.dismiss(.config_save);
        win.run(.{ .action = .palette_toggle });
        test_rig.enterText(win, "rounded cursor");
        try testing.expectEqualStrings("Couldn't save the setting", (test_rig.toastOf(win, .config_save) orelse return error.TestNoSaveToast).title);
        try testing.expect(!win.cfg.config.cursor.rounded);
        // A read-only file: its write fails, and the load it owes puts back
        // what the file holds.
        try testing.expectEqual(@as(c_int, 0), c.chmod(rig.config_path.ptr, 0o400));
        reads = win.config_reads;
        win.reloadNow();
        try rig.until(.{ .config_read = reads });
        try testing.expect(win.cfg.unreadable == null);
        win.toasts.dismiss(.config_save);
        reads = win.config_reads;
        c.adw_spin_row_set_value(@ptrCast(size), 21);
        try testing.expectEqual(@as(i64, 42), win.cfg.config.font.size.halves);
        try rig.until(.saved);
        try testing.expect(test_rig.toastOf(win, .config_save) != null);
        try rig.until(.{ .config_read = reads });
        try testing.expectEqual(@as(i64, 36), win.cfg.config.font.size.halves);
    }

    win.toasts.dismiss(.config_save);
    try rig.until(.saved);
    try rig.apply("");
    const marker = "zzsecret5825";
    const command = s.widgets[rowOf("terminal.startup_command")].?;
    const command_problem = s.parts[rowOf("terminal.startup_command")][0].?;
    try testing.expectEqualStrings("", g.editableText(command));
    try enterRow(command, "fish -C 'echo " ++ marker);
    try expectRefused(command, command_problem, "Check the quotes and backslashes.");
    try testing.expectEqualStrings("fish -C 'echo " ++ marker, g.editableText(command));
    try rig.until(.saved);
    try testing.expect(!try fileHas(rig.config_path, marker));
    c.gtk_editable_set_text(@ptrCast(command), "fish -C 'echo " ++ marker ++ "'");
    try testing.expect(c.gtk_widget_get_visible(command_problem) == 0);
    try testing.expect(c.gtk_widget_has_css_class(command, "error") == 0);
    try enterRow(command, "fish -C 'echo " ++ marker ++ "'");
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "startup-command = [\"fish\", \"-C\", \"echo " ++ marker ++ "\"]\n"));
    try enterRow(command, "sh  -c \"echo hi\" a\\ b");
    try testing.expectEqualStrings("sh -c 'echo hi' 'a b'", g.editableText(command));
    try testing.expect(!applyShows(command));
    try enterRow(command, "'' " ++ marker);
    try expectRefused(command, command_problem, "Check the quotes and backslashes.");
    try testing.expectEqual(@as(usize, 4), win.cfg.config.terminal.startup_command.?.len);
    try enterRow(command, "");
    try testing.expect(win.cfg.config.terminal.startup_command == null);
    try rig.until(.saved);
    try testing.expect(!try fileHas(rig.config_path, "startup-command"));
    const long: [2000]u8 = @splat('x');
    try rig.apply("[terminal]\nstartup-command = [\"" ++ long[0..] ++ "\"]\n");
    try testing.expectEqualStrings(&long, g.editableText(command));

    const home_was = try a.dupeSentinel(u8, std.mem.span(os.getenv("HOME") orelse return error.TestNoHome), 0);
    defer a.free(home_was);
    const real = try std.Io.Dir.cwd().realPathFileAlloc(os.io(), home_was, a);
    defer a.free(real);
    const home = try a.dupeSentinel(u8, real, 0);
    defer a.free(home);
    _ = c.g_setenv("HOME", home.ptr, 1);
    defer _ = c.g_setenv("HOME", home_was.ptr, 1);
    var path_buf: [1024]u8 = undefined;
    for ([_][]const u8{ "nom-atlas", "nom-other" }) |name| try std.Io.Dir.cwd().createDirPath(os.io(), try std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ home, name }));
    try std.Io.Dir.cwd().writeFile(os.io(), .{ .sub_path = try std.fmt.bufPrint(&path_buf, "{s}/nom-file", .{home}), .data = "" });
    try rig.apply("");
    const folder = s.widgets[rowOf("terminal.default_folder")].?;
    const folder_problem = s.parts[rowOf("terminal.default_folder")][0].?;
    try testing.expectEqualStrings("~", g.editableText(folder));
    try enterRow(folder, "~/nom-atlsa");
    try test_pointer.spinUntil(Unhidden{ .widget = folder_problem }, Unhidden.reached);
    try expectRefused(folder, folder_problem, "Folder not found.");
    try testing.expectEqualStrings("~/nom-atlsa", g.editableText(folder));
    try rig.until(.saved);
    try testing.expect(!try fileHas(rig.config_path, "default-folder"));
    c.gtk_editable_set_text(@ptrCast(folder), "~/nom-atlas");
    try testing.expect(c.gtk_widget_get_visible(folder_problem) == 0);
    try testing.expect(c.gtk_widget_has_css_class(folder, "error") == 0);
    try enterRow(folder, "~/nom-atlas");
    try test_pointer.spinUntil(FolderIs{ .win = win, .want = "~/nom-atlas" }, FolderIs.reached);
    var abs_buf: [1024]u8 = undefined;
    try enterRow(folder, try std.fmt.bufPrintSentinel(&abs_buf, "{s}/nom-other", .{home}, 0));
    try test_pointer.spinUntil(FolderIs{ .win = win, .want = "~/nom-other" }, FolderIs.reached);
    try testing.expectEqualStrings("~/nom-other", g.editableText(folder));
    try testing.expect(!applyShows(folder));
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "default-folder = \"~/nom-other\"\n"));
    try enterRow(folder, "~/nom-file");
    try test_pointer.spinUntil(Unhidden{ .widget = folder_problem }, Unhidden.reached);
    try expectRefused(folder, folder_problem, "Folder not found.");
    try enterRow(folder, home_was);
    try expectRefused(folder, folder_problem, "Folder not found.");
    try testing.expectEqualStrings("~/nom-other", win.cfg.config.terminal.default_folder);
    try enterRow(folder, "~");
    try test_pointer.spinUntil(FolderIs{ .win = win, .want = "~" }, FolderIs.reached);
    for (0..2) |_| {
        try enterRow(folder, "");
        try testing.expectEqualStrings("~", g.editableText(folder));
        try testing.expect(!applyShows(folder));
    }
    try enterRow(folder, "~/nom-atlas");
    try enterRow(folder, "~/nom-atlas-more");
    try test_pointer.spinUntil(Unhidden{ .widget = folder_problem }, Unhidden.reached);
    try testing.expectEqualStrings("~", win.cfg.config.terminal.default_folder);

    try rig.until(.saved);
    try rig.apply("[terminal]\nstartup-command = \"" ++ marker ++ "\"\n");
    const problems = test_rig.toastOf(win, .config_problems_nom) orelse return error.TestNoProblemToast;
    try testing.expect(std.mem.indexOf(u8, problems.body, "startup-command") != null);
    for (win.toasts.queue.items.items) |t| {
        try testing.expect(std.mem.indexOf(u8, t.title, marker) == null);
        try testing.expect(std.mem.indexOf(u8, t.body, marker) == null);
    }
    try testing.expect(!try test_rig.logHas(marker));

    try enterRow(folder, "~/nom-atlas");
    c.gtk_window_close(@ptrCast(s.window));
    try testing.expect(win.settings == null);
    try spinFor(200);
}

const libadwaita_light: [2]u24 = .{ 0xfafafb, 0xebebed };

/// The colours of the page's ground and the sidebar's.
fn groundsOf(s: *Settings) ![2]u24 {
    try test_rig.framesPainted(s.window);
    const frame = try test_rig.Pixels.read(s.window);
    defer frame.deinit();
    return .{ frame.at(frame.width - 20, 80), frame.at(100, frame.height - 20) };
}

fn expectThemed(s: *Settings, palette: theme.ChromePalette) !void {
    try testing.expectEqual([2]u24{ palette.window, palette.sidebar }, try groundsOf(s));
}

fn expectBesidePencil(row: *c.GtkWidget, value: *c.GtkWidget) !void {
    const pencil: *c.GtkWidget = @ptrCast(@alignCast(c.gtk_widget_get_template_child(row, c.adw_entry_row_get_type(), "edit_icon")));
    const at = try test_rig.boundsIn(value, pencil);
    try testing.expectApproxEqAbs(@as(f32, 0), at.origin.x + at.size.width, 24);
}

fn typeRow(row: *c.GtkWidget, text: [:0]const u8) !void {
    _ = c.gtk_widget_grab_focus(row);
    c.gtk_editable_set_text(@ptrCast(row), text.ptr);
    try testing.expect(applyShows(row));
}

fn enterRow(row: *c.GtkWidget, text: [:0]const u8) !void {
    try typeRow(row, text);
    _ = c.g_signal_emit_by_name(c.gtk_editable_get_delegate(@ptrCast(row)), "activate");
}

fn applyShows(row: *c.GtkWidget) bool {
    return c.gtk_widget_get_child_visible(test_rig.find(row, .{ .class = "suggested-action" }).?) != 0;
}

fn expectRefused(row: *c.GtkWidget, problem: *c.GtkWidget, said: []const u8) !void {
    try testing.expect(c.gtk_widget_get_visible(problem) != 0);
    try testing.expectEqualStrings(said, std.mem.span(c.gtk_label_get_text(@ptrCast(problem))));
    try testing.expect(c.gtk_widget_has_css_class(row, "error") != 0);
}

const Unhidden = struct {
    widget: *c.GtkWidget,
    fn reached(s: Unhidden) bool {
        return c.gtk_widget_get_visible(s.widget) != 0;
    }
};

const FolderIs = struct {
    win: *Window,
    want: []const u8,
    fn reached(s: FolderIs) bool {
        return std.mem.eql(u8, s.win.cfg.config.terminal.default_folder, s.want);
    }
};

fn ringOf(strip: *settings_themes.Strip) !u24 {
    const card = strip.cards.items[0].area;
    try test_rig.framesPainted(card);
    const frame = try test_rig.Pixels.read(card);
    defer frame.deinit();
    return frame.at(frame.width / 2, 1);
}

test "Settings › Themes shows each appearance's themes as cards, a real press on a card writes the slot, + New makes a theme and applies it, and a custom card's menu edits, duplicates and deletes it" {
    const rig = try test_rig.Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const s = try showSettings(rig);

    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 4));
    try testing.expectEqualStrings("themes", visible(s));
    const light_strip = s.strips[0].?;
    const dark_strip = s.strips[1].?;
    try testing.expectEqualStrings("Catppuccin Latte", light_strip.cards.items[0].name);
    try testing.expectEqualStrings("Catppuccin Mocha", dark_strip.cards.items[0].name);
    try testing.expect(light_strip.cards.items[0].kind == .default and light_strip.cards.items[0].selected);
    try testing.expect(light_strip.cards.items.len > 3 and !light_strip.cards.items[1].selected);
    for (light_strip.cards.items) |card| try testing.expect(card.theme.isLight());
    try testing.expectEqual(win.theme.chromePalette().accent, try ringOf(light_strip));
    try rig.apply("[appearance]\ntint = false\n");
    try testing.expectEqual(@as(u24, 0x3584e4), try ringOf(light_strip));
    try rig.apply("");
    const themes_dir = try std.fmt.allocPrint(a, "{s}/themes", .{std.fs.path.dirname(rig.config_path).?});
    defer a.free(themes_dir);
    const dusk_path = try std.fmt.allocPrintSentinel(a, "{s}/Dusk", .{themes_dir}, 0);
    defer a.free(dusk_path);
    const dawn_path = try std.fmt.allocPrintSentinel(a, "{s}/Dawn", .{themes_dir}, 0);
    defer a.free(dawn_path);
    const copy_path = try std.fmt.allocPrintSentinel(a, "{s}/Dusk Copy", .{themes_dir}, 0);
    defer a.free(copy_path);
    defer for ([_][:0]const u8{ dusk_path, dawn_path, copy_path }) |p| {
        _ = c.g_remove(p.ptr);
    };
    {
        const pointer = try test_pointer.Pointer.start(s.window);
        defer pointer.stop();
        const picked = &light_strip.cards.items[1];
        try pointer.click(picked.button);
        try test_pointer.spinUntil(ThemeIs{ .win = win, .light = true, .name = picked.name }, ThemeIs.reached);
        try testing.expect(picked.selected and !light_strip.cards.items[0].selected);
        // + New opens the sheet over this theme's colours; a name that is taken greys Save & Apply.
        try pointer.click(dark_strip.new);
        try test_pointer.spinUntil({}, EditorOpen.reached);
        const editor = settings_themes.Editor.shown.?;
        try testing.expectEqual(win.theme.chromePalette().error_color, colourOf(test_rig.find(editor.name, .{ .label = "Theme Name" }) orelse return error.TestNoTitle));
        c.gtk_editable_set_text(@ptrCast(editor.name), "Nord");
        try testing.expect(c.gtk_widget_get_sensitive(editor.save) == 0 and c.gtk_widget_get_visible(editor.problem) != 0);
        try testing.expectEqualStrings("A theme with this name already exists.", std.mem.span(c.gtk_label_get_text(@ptrCast(editor.problem))));
        c.gtk_editable_set_text(@ptrCast(editor.name), "Dusk");
        try testing.expect(c.gtk_widget_get_sensitive(editor.save) != 0);
        var navy: c.GdkRGBA = .{ .red = 16.0 / 255.0, .green = 24.0 / 255.0, .blue = 32.0 / 255.0, .alpha = 1 };
        c.gtk_color_dialog_button_set_rgba(@ptrCast(editor.buttons[1]), &navy);
        try testing.expect(c.gtk_widget_get_sensitive(editor.revert) != 0);
        try popover_test.intoView(editor.revert);
        try pointer.click(editor.revert);
        try test_pointer.spinUntil(EditorClean{ .editor = editor }, EditorClean.reached);
        try testing.expect(!editor.dirty() and c.gtk_widget_get_sensitive(editor.revert) == 0);
        c.gtk_editable_set_text(@ptrCast(editor.name), "Dusk");
        c.gtk_color_dialog_button_set_rgba(@ptrCast(editor.buttons[1]), &navy);
        try test_pointer.spinUntil(OnScreen{ .widget = editor.save, .window = s.window }, OnScreen.reached);
        try pointer.click(editor.save);
        try test_pointer.spinUntil(ThemeIs{ .win = win, .light = false, .name = "Dusk" }, ThemeIs.reached);
        try test_pointer.spinUntil({}, EditorGone.reached);
        try testing.expectEqual(@as(u24, 0x101820), win.cfg.dark.background);
        try rig.until(.saved);
        try testing.expect(try fileHas(dusk_path, "background = #101820\n"));
        var dusk_card = cardNamed(dark_strip, "Dusk");
        try testing.expect(dusk_card.kind == .custom and dusk_card.selected and dusk_card.theme.background == 0x101820);
        try pressMenuItem(pointer, dusk_card, 1);
        try test_pointer.spinUntil(@as([]const u8, copy_path), exists);
        // A rename whose new file can't be written, its name over 255
        // bytes, stops there: the old file stays, and the slot names it.
        const long_name: [300]u8 = @splat('x');
        const reads = win.config_reads;
        try testing.expect(win.saveTheme(.{ .name = &long_name, .text = "background = #101820\n", .delete = "Dusk", .light = false }));
        try rig.until(.saved);
        try testing.expectEqualStrings("Couldn't save the setting", (test_rig.toastOf(win, .config_save) orelse return error.TestNoSaveToast).title);
        win.toasts.dismiss(.config_save);
        try rig.until(.{ .config_read = reads });
        try testing.expect(exists(dusk_path));
        try testing.expectEqualStrings("Dusk", win.cfg.config.theme.dark.?);
        try testing.expect(try fileHas(rig.config_path, "dark = \"Dusk\""));
        // Edit Theme renames it: the old file goes, the slot follows.
        dusk_card = cardNamed(dark_strip, "Dusk");
        try pressMenuItem(pointer, dusk_card, 0);
        try test_pointer.spinUntil({}, EditorOpen.reached);
        const edit = settings_themes.Editor.shown.?;
        try testing.expectEqualStrings("Dusk", std.mem.span(c.gtk_editable_get_text(@ptrCast(edit.name))));
        c.gtk_editable_set_text(@ptrCast(edit.name), "Dawn");
        try test_pointer.spinUntil(OnScreen{ .widget = edit.save, .window = s.window }, OnScreen.reached);
        try pointer.click(edit.save);
        try test_pointer.spinUntil(ThemeIs{ .win = win, .light = false, .name = "Dawn" }, ThemeIs.reached);
        try test_pointer.spinUntil({}, EditorGone.reached);
        try rig.until(.saved);
        try testing.expect(exists(dawn_path) and !exists(dusk_path));
        // Delete Theme asks, and on yes removes the file and the slot falls back to its default.
        const dawn_card = cardNamed(dark_strip, "Dawn");
        try pressMenuItem(pointer, dawn_card, 2);
        try test_pointer.spinUntil(dark_strip, Asked.reached);
        try testing.expectEqualStrings("Dawn", dark_strip.asked.?);
        settings_themes.Strip.deleteAnswered(null, "delete", dark_strip);
        try testing.expect(win.cfg.config.theme.dark == null);
        try rig.until(.saved);
        try testing.expect(!exists(dawn_path));
        try testing.expect(dark_strip.cards.items[0].selected and dark_strip.cards.items[0].kind == .default);
    }
}

test "Fallback fonts follow the family list at once and a terminal opens with ones that aren't installed, trusted links list what Always Open kept, Add's font chooser goes with its row, and a change still waiting when the window goes is written" {
    const rig = try test_rig.Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const s = try showSettings(rig);

    // Fallback fonts follow the family list after the first font: Add keeps the
    // list in the file, Remove takes one out and the terminal font stays.
    {
        const fb = s.fallbacks orelse return error.TestNoFallbacks;
        try testing.expectEqual(@as(usize, 0), fb.shown.items.len);
        fb.append("Symbols Font");
        fb.append("Noto Emoji");
        fb.append("Noto Emoji");
        _ = try rig.newSession();
        try testing.expectEqual(@as(usize, 3), win.cfg.config.font.family.len);
        try testing.expectEqualStrings("monospace", win.cfg.config.font.family[0]);
        try testing.expectEqual(@as(usize, 2), fb.shown.items.len);
        c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 5));
        const pointer = try test_pointer.Pointer.start(s.window);
        defer pointer.stop();
        try popover_test.intoView(fb.shown.items[0]);
        try pointer.click(test_rig.find(fb.shown.items[0], .{ .type = c.gtk_button_get_type() }).?);
        try test_pointer.spinUntil(FamilyLen{ .win = win, .want = 2 }, FamilyLen.reached);
        try testing.expectEqualStrings("Noto Emoji", win.cfg.config.font.family[1]);
        try testing.expectEqual(@as(usize, 1), fb.shown.items.len);
        fb.dropAt(0);
        try testing.expectEqual(@as(usize, 2), win.cfg.config.font.family.len);
    }

    // Trusted links list what Always Open kept, and Remove forgets one in the preferences file too.
    {
        const tl = s.trusted orelse return error.TestNoTrusted;
        try testing.expect(c.gtk_widget_get_visible(tl.list) == 0);
        win.choices.trust("ssh", "org.gnome.Terminal.desktop");
        win.choices.trust("vscode", "code.desktop");
        tl.follow();
        try testing.expectEqual(@as(usize, 2), tl.removes.items.len);
        try testing.expect(c.gtk_widget_get_visible(tl.list) != 0);
        _ = c.g_signal_emit_by_name(tl.removes.items[0], "clicked");
        try testing.expectEqual(@as(usize, 1), win.choices.trusted.items.len);
        try testing.expectEqualStrings("vscode", win.choices.trusted.items[0].scheme);
        try testing.expectEqual(@as(usize, 1), tl.removes.items.len);
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        try rig.until(.saved);
        const saved = prefs_mod.load(arena.allocator(), try prefs_mod.path(arena.allocator())).prefs;
        try testing.expectEqual(@as(usize, 1), saved.trusted_links.len);
    }

    // Add…'s font chooser goes with the Fallback fonts row a family chosen
    // in it would be added through; closing the window leaves nothing for
    // the next one to find.
    _ = c.g_signal_emit_by_name(s.fallbacks.?.add, "clicked");
    try test_pointer.spinUntil(c.gtk_font_chooser_dialog_get_type(), test_rig.toplevelShown);
    s.close();
    while (c.g_main_context_iteration(null, 0) != 0) {}
    try testing.expect(!test_rig.toplevelShown(c.gtk_font_chooser_dialog_get_type()));
    try testing.expect(win.settings == null);

    // A change still waiting when the desk's window goes is written: the
    // saver is the application's, not the window's.
    win.commit("font.size", .{ .halves = 40 });
    win.commit("font.size", .{ .halves = 42 });
    try testing.expect(rig.save.saver.flight != null);
    rig.closeWindow();
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "size = 21\n"));
}

const Quiet = struct {
    var reads: u64 = 0;
    fn usage() watch.Usage {
        reads += 1;
        return .{ .at_ns = reads * std.time.ns_per_s, .cpu_ns = reads * 10 * std.time.ns_per_ms };
    }
    fn disk() ?u8 {
        return 0;
    }
};

const Shows = struct {
    page: *diagnostics_page.Page,
    row: usize,
    value: []const u8,
    fn reached(s: @This()) bool {
        return s.row < s.page.values.items.len and std.mem.startsWith(u8, labelText(s.page.values.items[s.row]), s.value);
    }
};

fn rowTitle(page: *diagnostics_page.Page, row: usize) []const u8 {
    return std.mem.span(c.adw_preferences_row_get_title(@ptrCast(c.gtk_widget_get_ancestor(page.values.items[row], c.adw_action_row_get_type()))));
}

fn warns(page: *diagnostics_page.Page, row: usize) bool {
    return c.gtk_widget_has_css_class(page.values.items[row], "warning") != 0;
}

fn settingsOpen(win: *Window) bool {
    return win.settings != null;
}

fn passed(until_ms: u64) bool {
    return os.monotonicMs() >= until_ms;
}

fn spinFor(ms: u64) !void {
    try test_pointer.spinUntilTimed(os.monotonicMs() + ms, passed);
}

fn probeIdle(host: *store_mod.Host) bool {
    return host.probe.sent_ns == 0;
}

fn ticksPast(reads: u64) bool {
    return Quiet.reads > reads + 2;
}

fn expectTicking() !void {
    try test_pointer.spinUntilTimed(Quiet.reads, ticksPast);
}

const Undrawn = struct {
    var paints: u64 = 0;
    seen: u64 = 0,
    reads: u64 = 0,
    fn painted() callconv(.c) void {
        paints += 1;
    }
    fn reached(self: *Undrawn) bool {
        if (paints != self.seen) self.* = .{ .seen = paints, .reads = Quiet.reads };
        return ticksPast(self.reads);
    }
};

fn expectUndrawn(window: *c.GtkWidget) !void {
    const clock = c.gtk_widget_get_frame_clock(window).?;
    const watching = c.g_signal_connect_data(@ptrCast(clock), "after-paint", &Undrawn.painted, null, null, 0);
    defer c.g_signal_handler_disconnect(@ptrCast(clock), watching);
    var undrawn: Undrawn = .{ .seen = Undrawn.paints, .reads = Quiet.reads };
    try test_pointer.spinUntilTimed(&undrawn, Undrawn.reached);
}

fn expectStill() !void {
    try spinFor(400);
    const reads = Quiet.reads;
    try spinFor(400);
    try testing.expectEqual(reads, Quiet.reads);
}

test "Settings › Diagnostics opens from Rex Diagnostics and Ctrl+Shift+Alt+comma, rows the Rex Server, each connected host, nom and this computer, warns while rex doesn't answer, probes and reads only while it shows, and draws nothing when nothing changed" {
    const disk = watch.registry.disk;
    watch.registry.disk = &Quiet.disk;
    defer watch.registry.disk = disk;
    const rig = try test_rig.Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const own = rig.host();
    const gtk_settings = c.gtk_settings_get_default().?;
    c.g_object_set(gtk_settings, "gtk-cursor-blink", @as(c.gboolean, 0), @as(?*anyopaque, null));
    defer c.g_object_set(gtk_settings, "gtk-cursor-blink", @as(c.gboolean, 1), @as(?*anyopaque, null));
    try rig.until(.{ .hosts_read = own });
    const studio = try rig.store.addHost("studio", "host:studio", (try endpoint.parse("http://127.0.0.1:1")).tries(), .{});
    try rig.until(.{ .host_failed = studio });
    const keyboard = try rig.startKeyboard();
    try rig.until(.{ .active = win });
    try keyboard.press("ctrl+shift+alt+,");
    try test_pointer.spinUntil(win, settingsOpen);
    try testing.expectEqualStrings("diagnostics", visible(win.settings.?));
    c.gtk_window_close(@ptrCast(win.settings.?.window));
    try test_pointer.spinUntil(win, Escaped.closed);
    win.run(.{ .action = .settings });
    const s = win.settings.?;
    const page = s.diagnostics_page.?;
    page.usage = &Quiet.usage;
    page.every_ms = 50;
    try testing.expectEqual(@as(c.guint, 0), page.timer);
    win.run(.{ .action = .diagnostics });
    try testing.expectEqualStrings("diagnostics", visible(s));
    try test_pointer.spinUntil(Shows{ .page = page, .row = 0, .value = "Answers in " }, Shows.reached);
    try test_pointer.spinUntil(Shows{ .page = page, .row = 2, .value = "1.0% CPU" }, Shows.reached);
    try test_pointer.spinUntil(Shows{ .page = page, .row = 3, .value = "Not busy" }, Shows.reached);
    try testing.expectEqual(@as(usize, 4), page.values.items.len);
    try testing.expectEqualStrings("Rex Server", rowTitle(page, 0));
    try testing.expectEqualStrings("studio", rowTitle(page, 1));
    try testing.expectEqualStrings("nom", rowTitle(page, 2));
    try testing.expectEqualStrings("This Computer", rowTitle(page, 3));
    try testing.expectEqualStrings("Couldn\u{2019}t connect", labelText(page.values.items[1]));
    try testing.expect(warns(page, 1));
    try testing.expect(!warns(page, 0));
    try test_pointer.spinUntil(own, probeIdle);
    own.probe = .{ .sent_ns = os.monotonicNs() - 4200 * std.time.ns_per_ms };
    try test_pointer.spinUntil(Shows{ .page = page, .row = 0, .value = "Not answering for " }, Shows.reached);
    try testing.expect(warns(page, 0));
    own.probe = .{};
    try test_pointer.spinUntil(Shows{ .page = page, .row = 0, .value = "Answers in " }, Shows.reached);
    try testing.expect(!warns(page, 0));
    try test_pointer.spinUntil(own, probeIdle);
    own.probe = .{ .sent_ns = std.math.maxInt(u64), .rtt_ns = 400 * std.time.ns_per_us };
    try expectUndrawn(s.window);
    own.probe = .{};

    try typeSearch(s.search, "contrast");
    try testing.expectEqual(@as(c.guint, 0), page.timer);
    win.run(.{ .action = .diagnostics });
    try testing.expectEqualStrings("diagnostics", visible(s));
    try expectTicking();
    c.gtk_window_close(@ptrCast(s.window));
    try test_pointer.spinUntil(win, Escaped.closed);
    try expectStill();
}
