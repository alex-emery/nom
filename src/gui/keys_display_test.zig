//! The keys' window tests on the launcher's throwaway rex and the headless display's private compositor: real chords from rex's keymap, held, rebound and forwarded, Focus Pane and Move Pane across a split, Toggle Full Screen's F11, Send Key, a typed letter sent as its key, sequences and modes with their pills, another client's Enter Mode, a failing Lua key's or action's Action failed, an action's call relayed to a second rex, Rename Tab's rows, the palette's groups and Vim motions, an input prompt, Change Session's host headings with their New Session, tick, highlight and New Session row, and Go to Anything's segments, highlight, Return and a host heading's New Session, and View Activity, Ctrl+Return's shortcut recorder and Change Shortcut's list.
const std = @import("std");
const c = @import("gobject.zig").c;
const g = @import("gobject.zig");
const test_pointer = @import("test_pointer.zig");
const test_keyboard = @import("test_keyboard.zig");
const test_rig = @import("test_rig.zig");
const palette = @import("palette.zig");
const Frame = @import("tab_area.zig").Frame;
const prompts = @import("../desk/prompts.zig");
const actions = @import("../desk/actions.zig");
const ToolbarLayout = @import("../desk/config.zig").ToolbarLayout;
const keymap = @import("../desk/keymap.zig");
const notice = @import("../desk/notice.zig");
const notify = @import("../desk/notify.zig");
const desk_toasts = @import("../desk/toasts.zig");
const shortcuts = @import("../desk/shortcuts.zig");
const os = @import("../os.zig");
const store_mod = @import("../desk/store.zig");
const popover_test = @import("popover_test.zig");
const FocusedFrame = @import("pane_display_test.zig").FocusedFrame;
const wideEnough = @import("connection_display_test.zig").wideEnough;
const holdsKeyboard = @import("connection_display_test.zig").holdsKeyboard;
const fileHas = @import("settings_display_test.zig").fileHas;
const transfers = @import("../desk/transfers.zig");
const Window = @import("window.zig").Window;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;
const title = @import("../desk/title.zig");
const status = @import("../desk/status.zig");
const api = @import("../rex/api.zig");

const testing = std.testing;

/// What the test watches: each toggle of the sidebar, and each press the
/// window's own key controller hears of one key, repeats included.
pub const Watch = struct {
    window: *c.GtkWidget,
    signal: c.guint = 0,
    hook: c.gulong = 0,
    keycode: c.guint = 0,
    heard: u32 = 0,
    toggles: u32 = 0,
    want: u32 = 0,

    pub fn start(self: *Watch, win: *Window) void {
        g.connect(win.revealer, "notify::reveal-child", &toggled, self);
        self.signal = c.g_signal_lookup("key-pressed", c.gtk_event_controller_key_get_type());
        self.hook = c.g_signal_add_emission_hook(self.signal, 0, @ptrCast(&pressed), self, null);
    }

    pub fn stop(self: *Watch) void {
        c.g_signal_remove_emission_hook(self.signal, self.hook);
    }

    fn toggled(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const self: *Watch = @ptrCast(@alignCast(data.?));
        self.toggles += 1;
    }

    /// An emission hook on every key controller's key-pressed: it runs
    /// before the handlers, for each controller the press reaches.
    fn pressed(_: ?*c.GSignalInvocationHint, n: c.guint, values: [*c]const c.GValue, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Watch = @ptrCast(@alignCast(data.?));
        if (n < 3) return 1;
        const controller: *c.GtkEventController = @ptrCast(c.g_value_get_object(&values[0]) orelse return 1);
        if (c.gtk_event_controller_get_widget(controller) != self.window) return 1;
        if (c.gtk_event_controller_get_propagation_phase(controller) != c.GTK_PHASE_CAPTURE) return 1;
        if (c.g_value_get_uint(&values[2]) == self.keycode) self.heard += 1;
        return 1;
    }

    /// Presses `chord` and waits until the window has heard its key once:
    /// GTK's keycode is evdev's plus 8.
    pub fn press(self: *Watch, keyboard: *test_keyboard.Keyboard, chord: []const u8) !void {
        try keyboard.press(chord);
        try self.hear(test_keyboard.code(chord) + 8, 1);
    }

    fn heardEnough(self: *Watch) bool {
        return self.heard >= self.want;
    }

    /// Waits until the window has heard `want` presses of `keycode`, the
    /// first counted after the call; the handlers of each have run by then.
    pub fn hear(self: *Watch, keycode: c.guint, want: u32) !void {
        self.keycode = keycode;
        self.heard = 0;
        self.want = want;
        try test_pointer.spinUntil(self, heardEnough);
    }
};

const Ahead = struct {
    rig: *test_rig.Rig,
    watch: *Watch,
    old: api.BlockId = undefined,
    from: u64 = 0,
    unheld: bool = false,

    const view_asked = 0;

    fn run(s: *Ahead, act: prompts.Run) void {
        s.old = s.rig.win.?.tabs.focused.?;
        s.rig.views_held = true;
        s.from = s.rig.store.now();
        s.rig.win.?.run(act);
    }

    fn types(s: *const Ahead, word: []const u8, sent: usize) !void {
        for (0..word.len) |i| try s.watch.press(s.rig.keyboard(), word[i .. i + 1]);
        try test_pointer.spinUntil(s.rig.win.?, lifted);
        try testing.expectEqual(sent, s.rig.sent("client.key", s.from));
    }

    fn lifted(win: *Window) bool {
        return for (win.tabs.terms()) |f| {
            if (f.term) |t| if (t.pressed.count() > 0) break false;
        } else true;
    }

    fn answer(s: *const Ahead) !void {
        const h = s.rig.host();
        try h.pending.put(s.rig.store.alloc, view_asked, .{ .purpose = .{ .view = s.rig.win.?.place.session.? }, .sent_ns = s.rig.store.now(), .method = .{}, .counted = false });
        s.rig.landViews();
        try test_pointer.spinUntil(s.rig.win.?, answered);
        try testing.expectEqual(s.old, s.rig.win.?.tabs.focused.?);
    }

    fn pasted(s: *Ahead) bool {
        return s.rig.sent("block.event", s.from) == 1;
    }

    fn answered(win: *Window) bool {
        return if (win.follow) |f| f.owner == null else true;
    }

    fn landed(s: *Ahead) bool {
        const win = s.rig.win.?;
        const focus = c.gtk_window_get_focus(@ptrCast(win.window));
        const held = for (win.tabs.terms()) |f| {
            if (f.term) |t| if (t.area == focus) break true;
        } else false;
        if (!held) s.unheld = true;
        return win.follow == null and (test_rig.Focus{ .win = win, .block = s.old, .is = false }).reached();
    }

    fn land(s: *Ahead) !void {
        const h = s.rig.host();
        if (h.pending.remove(view_asked)) s.rig.store.fetchView(h, s.rig.win.?.place.session.?);
        s.unheld = false;
        s.rig.landViews();
        try test_pointer.spinUntil(s, landed);
        try testing.expect(!s.unheld);
        try testing.expectEqual(@as(usize, 0), s.rig.win.?.ahead.down.count());
    }

    fn holdsNothing(s: *Ahead, act: prompts.Run) !void {
        errdefer std.debug.print("typed after {t}\n", .{act.action});
        s.run(act);
        try s.types("u", 2);
        try s.land();
    }

    fn shows(s: *const Ahead, word: []const u8) !void {
        const tabs = &s.rig.win.?.tabs;
        try s.rig.until(.{ .drawn_has = .{ .term = tabs.frames.get(tabs.focused.?).?.term.?, .needle = word } });
    }
};

fn typesAhead(rig: *test_rig.Rig, watch: *Watch) !void {
    const win = rig.win.?;
    const keyboard = rig.keyboard();
    var ahead: Ahead = .{ .rig = rig, .watch = watch };
    for ([_]actions.Action{ .tab_new, .split_right, .undo_close, .new_floating }, [_][]const u8{ "aq", "bq", "cq", "dq" }) |act, word| {
        errdefer std.debug.print("typed ahead of {t}\n", .{act});
        if (act == .undo_close) {
            ahead.old = win.tabs.focused.?;
            win.run(.{ .action = .close });
            try ahead.land();
        }
        ahead.run(.{ .action = act });
        if (act == .tab_new) _ = rig.host().callWith("session.focus_block", .{ .session_id = win.place.session.?, .block_id = ahead.old }, .none);
        try ahead.types(word[0..1], 0);
        try ahead.answer();
        try testing.expectEqual(@as(usize, 2), rig.sent("client.key", ahead.from));
        try ahead.types(word[1..], 4);
        try ahead.land();
        try testing.expectEqual(@as(usize, 4), rig.sent("client.key", ahead.from));
        try ahead.shows(word);
    }

    c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(win.window).?, "stu");
    ahead.run(.{ .action = .session_new });
    try ahead.types("e", 0);
    win.run(.{ .action = .paste });
    win.run(.{ .action = .sidebar_toggle });
    try ahead.types("q", 0);
    try testing.expectEqual(@as(usize, 0), rig.sent("block.event", ahead.from));
    for ([_]prompts.Run{ .{ .action = .sidebar_toggle }, .{ .action = .split_right }, .{ .action = .tab_new }, .{ .action = .navigate_back }, .{ .action = .host_switch, .host = rig.host().name }, .{ .action = .tab_goto, .index = 1 } }) |act| {
        var theirs = act;
        theirs.remote = true;
        win.run(theirs);
    }
    try ahead.land();
    try testing.expectEqual(@as(usize, 4), rig.sent("client.key", ahead.from));
    try ahead.shows("estuq");

    try keyboard.hold("n");
    try watch.hear(test_keyboard.code("n") + 8, 1);
    ahead.run(.{ .action = .tab_new });
    try keyboard.lift("n");
    try test_pointer.spinUntil(win, Ahead.lifted);
    try testing.expect(rig.sent("client.key", ahead.from) > 0);
    try testing.expect(!win.ahead.waits());
    try keyboard.hold("r");
    try watch.hear(test_keyboard.code("r") + 8, 1);
    try ahead.land();
    try keyboard.lift("r");

    const right = win.tabs.focused.?;
    win.run(.{ .action = .split_left });
    ahead.old = right;
    try ahead.land();
    const left = win.tabs.frames.get(win.tabs.focused.?).?.term.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    ahead.run(.{ .action = .tab_new });
    try ahead.types("k", 0);
    win.run(.{ .action = .focus_right });
    try ahead.types("z", 2);
    rig.landViews();
    try test_pointer.spinUntil(win, openedElsewhere);
    try testing.expectEqual(@as(usize, 4), rig.sent("client.key", ahead.from));
    try testing.expectEqual(left.pane.block, win.tabs.focused.?);
    try ahead.shows("z");
    var screen: [4096]u8 = undefined;
    try testing.expectEqual(null, std.mem.indexOf(u8, test_rig.screenText(left, &screen), "k"));
    ahead.run(.{ .action = .tab_new });
    try ahead.types("h", 0);
    try pointer.click(win.tabs.frames.get(right).?.term.?.area);
    try ahead.types("j", 2);
    try ahead.land();
    try testing.expectEqual(@as(usize, 4), rig.sent("client.key", ahead.from));
    try ahead.shows("h");
    try ahead.holdsNothing(.{ .action = .navigate_back });
    for ([_]actions.Action{ .tab_new, .split_right, .new_floating }) |act| try ahead.holdsNothing(.{ .action = act, .remote = true });

    ahead.run(.{ .action = .tab_new });
    try ahead.types("k", 0);
    win.run(.{ .action = .paste, .remote = true });
    try test_pointer.spinUntil(&ahead, Ahead.pasted);
    win.run(.{ .action = .tab_new });
    try ahead.types("l", 0);
    try ahead.land();
    try testing.expectEqual(@as(usize, 2), rig.sent("client.key", ahead.from));
    try ahead.shows("l");

    const view = rig.host().view(win.place.session.?).?;
    var body: [256]u8 = undefined;
    const elsewhere = try std.fmt.bufPrint(&body, "{{\"window_id\":\"{f}\",\"block_ids\":[\"{f}\"],\"revision\":{d}}}", .{ api.testId(api.WindowId, 1), api.testId(api.BlockId, 1), view.revision });
    for ([_]?[]const u8{ null, elsewhere }, [_][]const u8{ "p", "s" }, [_]usize{ 0, 1 }) |made, word, lost| {
        ahead.run(.{ .action = .tab_new });
        try keyboard.hold("o");
        try watch.hear(test_keyboard.code("o") + 8, 1);
        const text = try rig.store.alloc.dupe(u8, made orelse "refused");
        try rig.host().outcomes.append(rig.store.alloc, .{ .owner = win.follow.?.owner.?, .id = 0, .result = if (made == null) .{ .failed = text } else .{ .ok = text } });
        rig.landViews();
        try testing.expect(win.follow == null);
        try testing.expect(!win.ahead.waits());
        try keyboard.lift("o");
        try ahead.types(word, lost + 2);
        try testing.expectEqual(ahead.old, win.tabs.focused.?);
        try ahead.shows(word);
    }

    for ([_]actions.Action{ .tab_new, .session_new, .split_right }) |act| {
        errdefer std.debug.print("typed after ten seconds of {t}\n", .{act});
        ahead.run(.{ .action = act });
        try ahead.types("g", 0);
        win.run(.{ .action = .paste });
        win.follow.?.until_ns = rig.store.now();
        try ahead.types("f", 2);
        try ahead.shows("f");
        try ahead.land();
        try testing.expectEqual(@as(usize, 4), rig.sent("client.key", ahead.from));
        try ahead.shows("gstu");
    }

    ahead.run(.{ .action = .tab_new });
    win.ahead.reading = true;
    try ahead.types("x", 0);
    rig.landViews();
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = ahead.old, .is = false }, test_rig.Focus.reached);
    win.follow.?.until_ns = rig.store.now();
    try ahead.types("y", 2);
    rig.store.changed();
    try test_pointer.spinUntil(win, followed);
    try testing.expectEqual(@as(usize, 2), rig.sent("client.key", ahead.from));

    ahead.run(.{ .action = .tab_new });
    try ahead.types("xq", 0);
    try watch.press(keyboard, "ctrl+shift+p");
    try keyboard.typeText("yq");
    try rig.until(.{ .typed = .{ .win = win, .text = "yq" } });
    rig.landViews();
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = ahead.old, .is = false }, test_rig.Focus.reached);
    try ahead.shows("xq");
    try keyboard.typeText("z");
    try rig.until(.{ .typed = .{ .win = win, .text = "yqz" } });
    try watch.press(keyboard, "escape");
}

fn followed(win: *Window) bool {
    return win.follow == null;
}

fn openedElsewhere(win: *Window) bool {
    const view = win.store.host(win.tabs.host.?).?.view(win.place.session.?).?;
    return followed(win) and !view.active_window_id.?.eql(win.tabs.window.?);
}

fn heldKeyStopsAt(rig: *test_rig.Rig, watch: *Watch, chord: []const u8, next: api.BlockId) !void {
    const keyboard = rig.keyboard();
    try keyboard.hold(chord);
    errdefer keyboard.lift(chord) catch {};
    try test_pointer.spinUntil(test_rig.Focus{ .win = rig.win.?, .block = next }, test_rig.Focus.reached);
    const from = rig.store.now();
    try watch.hear(test_keyboard.code(chord) + 8, 3);
    try keyboard.lift(chord);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", from));
}

/// The words on the pane's pill, in order: its labels and buttons, rows
/// included; empty with no pill.
fn pillWords(frame: *Frame, out: [][]const u8) []const []const u8 {
    var n: usize = 0;
    if (frame.pill.box) |box| test_rig.labelsOf(box, out, &n);
    return out[0..n];
}

/// The line of the host heading over the palette's row `i`: the host's
/// icon, its name and New Session; null over a row with no heading.
fn headingLine(win: *Window, i: c_int) ?*c.GtkWidget {
    const row = c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), i) orelse return null;
    return c.gtk_widget_get_first_child(c.gtk_list_box_row_get_header(row) orelse return null);
}

fn tickedRow(win: *Window) ?usize {
    var ends: [8][]const u8 = undefined;
    for (0..win.palette.rows) |i| {
        var n: usize = 0;
        test_rig.labelsOf(c.gtk_list_box_row_get_child(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), @intCast(i)).?).?, &ends, &n);
        if (n > 0 and std.mem.eql(u8, ends[@min(n, ends.len) - 1], "\u{2713}")) return i;
    }
    return null;
}

fn expectWholeRows(win: *Window) !void {
    try test_rig.framesPainted(win.palette.root);
    const end = c.gtk_widget_get_height(win.palette.scroller);
    try testing.expectEqual(c.gtk_widget_get_height(c.gtk_widget_get_parent(win.palette.scroller)), end);
    var bottom: f64 = 0;
    var i: c_int = 0;
    while (bottom < @as(f64, @floatFromInt(end))) : (i += 1) {
        const row: *c.GtkWidget = @ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), i) orelse break);
        const at = try test_rig.boundsIn(row, win.palette.scroller);
        bottom = at.origin.y + at.size.height;
    }
    try testing.expectEqual(@as(f64, @floatFromInt(end)), bottom);
}

fn searchIcon(win: *Window) ?[]const u8 {
    return std.mem.span(c.gtk_entry_get_icon_name(@ptrCast(win.palette.entry), c.GTK_ENTRY_ICON_PRIMARY) orelse return null);
}

fn rowText(win: *Window, i: c_int) ?[]const u8 {
    const row = c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), i) orelse return null;
    var child = c.gtk_widget_get_first_child(c.gtk_list_box_row_get_child(row));
    while (child) |w| : (child = c.gtk_widget_get_next_sibling(w)) if (c.g_type_check_instance_is_a(@ptrCast(w), c.gtk_box_get_type()) != 0) {
        return std.mem.span(c.gtk_label_get_text(@ptrCast(c.gtk_widget_get_first_child(w))));
    };
    return null;
}

const LeftOf = struct {
    win: *Window,
    block: api.BlockId,
    other: api.BlockId,
    fn reached(l: LeftOf) bool {
        const near = l.win.tabs.frames.get(l.block) orelse return false;
        const far = l.win.tabs.frames.get(l.other) orelse return false;
        return near.rect[0] < far.rect[0];
    }
};

const Fullscreen = struct {
    win: *Window,
    on: bool,
    fn reached(f: Fullscreen) bool {
        return (c.gtk_window_is_fullscreen(@ptrCast(f.win.window)) != 0) == f.on;
    }
};

fn expectPill(frame: *Frame, want: []const []const u8) !void {
    var buf: [32][]const u8 = undefined;
    const got = pillWords(frame, &buf);
    errdefer for (got) |w| std.debug.print("pill: {s}\n", .{w});
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, h| try testing.expectEqualStrings(w, h);
}

fn openKeys(config: []const u8) !*test_rig.Rig {
    const rig = try test_rig.Rig.openWith(config, .{ .keyboard = true });
    errdefer rig.close();
    try test_pointer.spinUntil(test_rig.KeymapAnswered{ .rig = rig }, test_rig.KeymapAnswered.reached);
    try rig.until(.{ .active = rig.win.? });
    return rig;
}

test "rex's keymap holds the chords: a held Ctrl+Shift+/ toggles the sidebar once; a held Ctrl+D closes its tab, or ends its session with the last one, and never types in the next pane shown, nor does a held Return or Escape from the sidebar's filter or a held Escape from Find, each of which gives the pane the keyboard; the sidebar hidden, or the toolbar put above, from its filter or a row gives the pane the keyboard too, but leaves it in an open menu until that closes; what is typed after New Tab, a split, New Floating Pane, Undo Close or New Session waits for rex's answer and goes once, in order and with a paste in its turn, to the pane it names, whatever another client, the sidebar or an open box does meanwhile, a key's release goes where its press went, a pane clicked or focused meanwhile has the keys typed after that, what was typed is lost to a second such act or a refusal, while the pane on screen has the keyboard, and after ten seconds without an answer a key goes to the pane on screen, what was typed before it still going to the new pane, and a clipboard that doesn't answer holds nothing longer; Ctrl+Alt+arrows focus the neighbour of a split pane, Ctrl+Shift+Alt+arrows swap the pane with it, Ctrl+Alt+Enter floats it and Alt+Z zooms it, and the keymap rex answers shows Focus Pane Left on Alt+H; F11 toggles full screen, in the sidebar's filter too; an init.lua Ctrl+Shift+D runs; a forwarded key runs nothing beneath it; Send Key's Ctrl+C and a pressed Alt+B reach the program; a typed letter reaches it as a key; a sequence waits with its hint pill, unless hints are off, its unmatched end reaches the program with the prefix and so do that key's repeats, Show Keys lists the next keys and Escape cancels; an exclusive mode shows its pill, swallows a chord, lets the filter take its typing and Escape leaves it; another client's Enter Mode naming no mode is refused; Ctrl+Shift+Alt+S puts the toolbar above, where Ctrl+Shift+/ does nothing and another client's Toggle Sidebar is refused; a key whose Lua function fails and an action that fails, run from the palette, show Action failed" {
    const rig = try openKeys("");
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    const host = rig.host();
    var watch: Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();

    try keyboard.hold("ctrl+shift+/");
    watch.hear(test_keyboard.code("/") + 8, 3) catch |err| {
        keyboard.lift("ctrl+shift+/") catch {};
        return err;
    };
    try keyboard.lift("ctrl+shift+/");
    try testing.expectEqual(@as(u32, 1), watch.toggles);
    win.toggleSidebar();
    try watch.press(keyboard, "ctrl+shift+alt+s");
    try testing.expectEqual(ToolbarLayout.above, win.cfg.config.sidebar.layout);
    try watch.press(keyboard, "ctrl+shift+/");
    try testing.expect(win.choices.sidebar);
    const kept = win.perform(host, .{ .call_id = "p3", .action = "client.sidebar.toggle" }, testing.allocator) orelse return error.TestNotRefused;
    try testing.expectEqualStrings("refused", kept[0]);
    try testing.expectEqualStrings("this window's toolbar is above", kept[1]);
    try testing.expectEqual(@as(?[2][]const u8, null), win.perform(host, .{ .call_id = "p4", .action = "client.tab_style.toggle" }, testing.allocator));
    try testing.expectEqual(ToolbarLayout.left, win.cfg.config.sidebar.layout);

    const staying = try test_rig.Block.of(rig, try rig.newSession());
    const leaving = try rig.newTab(staying, &.{});
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = leaving.block }, test_rig.Focus.reached);
    try heldKeyStopsAt(rig, &watch, "ctrl+d", staying.block);
    try testing.expectEqual(staying.session, win.place.session.?);
    const ending = try rig.newSession();
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = ending.pane.block }, test_rig.Focus.reached);
    const ending_from = rig.store.now();
    try heldKeyStopsAt(rig, &watch, "ctrl+d", staying.block);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.destroy", ending_from));

    for ([_]@import("../desk/actions.zig").Action{ .filter_focus, .filter_focus, .find_open }, [_][]const u8{ "return", "escape", "escape" }) |field, leaves| {
        errdefer std.debug.print("held {s} in {t}\n", .{ leaves, field });
        win.run(.{ .action = field });
        try keyboard.hold("m");
        watch.hear(test_keyboard.code("m") + 8, 3) catch |err| {
            keyboard.lift("m") catch {};
            return err;
        };
        try keyboard.lift("m");
        const text: *c.GtkWidget = c.gtk_window_get_focus(@ptrCast(win.window)).?;
        try testing.expect(std.mem.startsWith(u8, g.editableText(text), "mm"));
        c.gtk_editable_set_text(@ptrCast(text), "");
        try heldKeyStopsAt(rig, &watch, leaves, staying.block);
        try testing.expect(c.gtk_widget_has_focus(win.tabs.frames.get(staying.block).?.term.?.area) != 0);
    }
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const pane = win.tabs.frames.get(staying.block).?.term.?.area;
    for ([_][]const u8{ "ctrl+shift+/", "ctrl+shift+alt+s" }) |hides| for ([_]bool{ false, true }) |on_row| {
        errdefer std.debug.print("{s}, the keyboard on a row: {}\n", .{ hides, on_row });
        win.run(.{ .action = .filter_focus });
        if (on_row) try watch.press(keyboard, "down");
        try testing.expectEqual(on_row, c.gtk_widget_is_ancestor(c.gtk_window_get_focus(@ptrCast(win.window)).?, win.sidebar.list) != 0);
        try watch.press(keyboard, hides);
        try testing.expect(c.gtk_widget_has_focus(pane) != 0);
        try watch.press(keyboard, hides);
    };
    win.run(.{ .action = .filter_focus });
    try pointer.rightClick(win.sidebar.cells.get(popover_test.tabKey(staying.tab)).?.row);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu } });
    const in_menu = c.gtk_window_get_focus(@ptrCast(win.window));
    try testing.expectEqual(@as(?[2][]const u8, null), win.perform(host, .{ .call_id = "p5", .action = "client.tab_style.toggle" }, testing.allocator));
    try testing.expectEqual(in_menu, c.gtk_window_get_focus(@ptrCast(win.window)));
    try keyboard.press("escape");
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try testing.expect(c.gtk_widget_has_focus(pane) != 0);
    try watch.press(keyboard, "ctrl+shift+alt+s");
    try test_pointer.spinUntil(win, Ahead.lifted);
    try typesAhead(rig, &watch);

    var shown: [32]u8 = undefined;
    try testing.expectEqualStrings("F11", win.keymap.chordOf("client.window.fullscreen.toggle", &shown));
    try testing.expectEqualStrings("Ctrl+Alt+Return", win.keymap.chordOf("pane.float", &shown));
    try testing.expectEqualStrings("Alt+H", win.keymap.chordOf("pane.focus.left", &shown));
    const pair = try rig.newSession();
    const west = pair.pane.block;
    try watch.press(keyboard, "ctrl+shift+d");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = west, .is = false }, test_rig.Focus.reached);
    const east = win.tabs.focused.?;
    var since = rig.store.now();
    try watch.press(keyboard, "ctrl+alt+left");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.focus_direction", since));
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = west }, test_rig.Focus.reached);
    try watch.press(keyboard, "ctrl+alt+right");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = east }, test_rig.Focus.reached);
    since = rig.store.now();
    try watch.press(keyboard, "ctrl+shift+alt+left");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.swap_blocks", since));
    try test_pointer.spinUntil(LeftOf{ .win = win, .block = east, .other = west }, LeftOf.reached);
    since = rig.store.now();
    try watch.press(keyboard, "ctrl+alt+enter");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.float_block", since));
    since = rig.store.now();
    try watch.press(keyboard, "alt+z");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.zoom_block", since));

    const term = try rig.newSession();
    host.typed = null;
    win.run(.{ .action = .send_key, .key = "left", .remote = true });
    win.run(.{ .action = .send_key, .key = "no-such-key" });
    try testing.expect(host.typed == null);
    try rig.probe(term, "keys");
    win.run(.{ .action = .send_key, .key = "ctrl+c" });
    try testing.expect(host.typed.?.block.eql(term.pane.block));
    try test_rig.waitScreen(term, "got b'\\x03'");
    try keyboard.press("alt+b");
    try test_rig.waitScreen(term, "got b'\\x1bb'");
    rig.write(term, "q");
    try test_rig.waitScreen(term, "probe done");

    // init.lua forwards Ctrl+Shift+/ above the default layer's toggle, and
    // binds Ctrl+Shift+D, GTK's inspector chord, to the toggle.
    try test_rig.bindKeys(win, host,
        \\{"bindings":[{"keys":["ctrl+shift+/"],"action":"client.key.forward","source":"init.lua:1"},
        \\{"keys":["ctrl+shift+/"],"action":"client.sidebar.toggle","source":"nom-defaults"},
        \\{"keys":["ctrl+shift+d"],"action":"client.sidebar.toggle","source":"init.lua:2"}]}
    );
    watch.toggles = 0;
    try watch.press(keyboard, "ctrl+shift+d");
    try testing.expectEqual(@as(u32, 1), watch.toggles);
    // A second Ctrl+Shift+D, pressed after the forwarded Ctrl+Shift+/, is
    // heard after it: by then the forwarded press has toggled nothing.
    try keyboard.press("ctrl+shift+/");
    try watch.press(keyboard, "ctrl+shift+d");
    try testing.expectEqual(@as(u32, 2), watch.toggles);

    // A typed letter, which GTK's input method commits, goes as the key
    // that typed it: under the kitty keyboard protocol's report-all flag
    // the program reads it as a key's code, where text sent alone is a
    // bare a.
    try rig.probe(term, "kitty");
    try keyboard.press("a");
    try test_rig.waitScreen(term, "got b'\\x1b[97u'");
    rig.write(term, "q");
    try test_rig.waitScreen(term, "probe done");

    try test_rig.bindKeys(win, host,
        \\{"bindings":[{"keys":["ctrl+b","/"],"action":"client.sidebar.toggle","source":"init.lua:1"},
        \\{"keys":["ctrl+shift+m"],"action":"client.mode.enter","args":{"name":"nomtest"},"source":"init.lua:2"},
        \\{"keys":["q"],"action":"client.mode.exit","mode":"nomtest","source":"init.lua:3"},
        \\{"keys":["ctrl+shift+/"],"action":"client.sidebar.toggle","source":"nom-defaults"}],
        \\"modes":[{"name":"nomtest","exclusive":true}]}
    );
    const frame = win.tabs.frames.get(term.pane.block).?;
    watch.toggles = 0;

    // A key that ends no sequence goes to the program alone: client.key
    // carries the prefix as rex spells it, and rex reads it.
    try rig.probe(term, "keys");
    try watch.press(keyboard, "ctrl+b");
    try keyboard.press("z");
    try test_rig.waitScreen(term, "got b'z'");
    rig.write(term, "q");
    try test_rig.waitScreen(term, "probe done");

    try watch.press(keyboard, "ctrl+b");
    try expectPill(frame, &.{ "Ctrl+B", "Show Keys" });
    try testing.expectEqual(@as(u32, 0), watch.toggles);
    try watch.press(keyboard, "/");
    try testing.expectEqual(@as(u32, 1), watch.toggles);
    try expectPill(frame, &.{});

    win.cfg.config.keyboard.sequence_hints = false;
    try watch.press(keyboard, "ctrl+b");
    try expectPill(frame, &.{});
    try watch.press(keyboard, "/");
    try testing.expectEqual(@as(u32, 2), watch.toggles);
    win.cfg.config.keyboard.sequence_hints = true;

    try watch.press(keyboard, "ctrl+b");
    try watch.press(keyboard, "escape");
    try expectPill(frame, &.{});
    try watch.press(keyboard, "/");
    try testing.expectEqual(@as(u32, 2), watch.toggles);

    try watch.press(keyboard, "ctrl+b");
    try keyboard.hold("ctrl+shift+/");
    watch.hear(test_keyboard.code("/") + 8, 3) catch |err| {
        keyboard.lift("ctrl+shift+/") catch {};
        return err;
    };
    try keyboard.lift("ctrl+shift+/");
    try testing.expectEqual(@as(u32, 2), watch.toggles);

    try watch.press(keyboard, "ctrl+b");
    const button = c.gtk_widget_get_last_child(frame.pill.box.?).?;
    try pointer.click(button);
    const Opened = struct {
        frame: *Frame,
        fn reached(s: @This()) bool {
            const box = s.frame.pill.box orelse return false;
            return c.gtk_widget_has_css_class(box, "nom-pill-panel") != 0;
        }
    };
    try test_pointer.spinUntil(Opened{ .frame = frame }, Opened.reached);
    try expectPill(frame, &.{ "Ctrl+B", "esc", "Cancel", "Toggle Sidebar", "/" });
    try watch.press(keyboard, "escape");
    try expectPill(frame, &.{});

    try watch.press(keyboard, "ctrl+shift+m");
    try expectPill(frame, &.{ "nomtest", "Q", "esc", "Exit Mode" });
    try watch.press(keyboard, "ctrl+shift+/");
    try testing.expectEqual(@as(u32, 2), watch.toggles);

    win.run(.{ .action = .filter_focus });
    try watch.press(keyboard, "q");
    try testing.expectEqualStrings("q", g.editableText(win.sidebar.filter));
    try expectPill(frame, &.{ "nomtest", "Q", "esc", "Exit Mode" });
    c.gtk_editable_set_text(@ptrCast(win.sidebar.filter), "");
    win.tabs.grab();

    try watch.press(keyboard, "escape");
    try expectPill(frame, &.{});
    const before = watch.toggles;
    try watch.press(keyboard, "ctrl+shift+/");
    try testing.expectEqual(before + 1, watch.toggles);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nosuch = try std.json.parseFromSliceLeaky(prompts.Perform, a, "{\"call_id\":\"p1\",\"action\":\"client.mode.enter\",\"args\":{\"name\":\"nosuch\"}}", .{});
    const refused = win.perform(host, nosuch, a) orelse return error.TestNotRefused;
    try testing.expectEqualStrings("refused", refused[0]);
    try testing.expectEqualStrings("the keymap has no mode named nosuch", refused[1]);
    try expectPill(frame, &.{});
    const known = try std.json.parseFromSliceLeaky(prompts.Perform, a, "{\"call_id\":\"p2\",\"action\":\"client.mode.enter\",\"args\":{\"name\":\"nomtest\"}}", .{});
    try testing.expectEqual(@as(?[2][]const u8, null), win.perform(host, known, a));
    try expectPill(frame, &.{ "nomtest", "Q", "esc", "Exit Mode" });
    win.run(.{ .action = .mode_exit });
    try expectPill(frame, &.{});

    const init_lua = try test_rig.initLuaOf(rig, a);
    defer test_rig.writeFile(init_lua, "") catch {};
    try test_rig.writeFile(init_lua, "rex.bind(\"ctrl+shift+y\", function(ctx) error(\"nomtest boom\") end)\nrex.action{ name = \"nomboom\", title = \"Raise an error\", run = function(ctx) error(\"nomtest boom\") end }\nrex.bind(\"ctrl+b>z\", function(ctx) rex.session.set_label{ label = \"nomseq\" } return true end)\n");
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomboom", .title = "Raise an error" }, test_rig.Declared.reached);
    // rex names a key's chunk by the file's path and an action's by its name.
    const Raises = struct { what: []const u8, chord: ?[]const u8, chunk: []const u8, line: u8 };
    for ([_]Raises{
        .{ .what = "Ctrl+Shift+Y", .chord = "ctrl+shift+y", .chunk = try std.fmt.allocPrint(a, "dispatching client key to the configuration file: {s}", .{init_lua}), .line = 1 },
        .{ .what = "Raise an error", .chord = null, .chunk = "init.lua", .line = 2 },
    }) |row| {
        if (row.chord) |chord| try keyboard.press(chord) else win.runNamed("nomboom", .{}, null, "palette");
        const label = host.session(term.pane.session).?.label;
        const failed = try notice.failed(a, label, row.what, "");
        const t = try rig.expectToast(failed.key, "Action failed", try std.fmt.allocPrint(a, "{s}: {s} could not be completed. {s}:{d}: nomtest boom", .{ label, row.what, row.chunk, row.line }));
        try testing.expectEqual(@as(?desk_toasts.Button, null), t.buttons[0]);
    }

    // A sequence init.lua binds runs only when rex is sent its last key with
    // the keys before it as prefix: Ctrl+B then Z renames the session, which
    // Z alone, sent with no prefix, would not.
    try keyboard.press("ctrl+b");
    try keyboard.press("z");
    const Sequenced = struct {
        host: *store_mod.Host,
        session: api.SessionId,
        fn reached(s: @This()) bool {
            const held = s.host.session(s.session) orelse return false;
            return std.mem.eql(u8, held.label, "nomseq");
        }
    };
    try test_pointer.spinUntil(Sequenced{ .host = host, .session = term.pane.session }, Sequenced.reached);
    try test_rig.cleanLoad(rig, init_lua);
    try watch.press(keyboard, "f11");
    try test_pointer.spinUntil(Fullscreen{ .win = win, .on = true }, Fullscreen.reached);
    try watch.press(keyboard, "f11");
    try test_pointer.spinUntil(Fullscreen{ .win = win, .on = false }, Fullscreen.reached);
    win.run(.{ .action = .filter_focus });
    try watch.press(keyboard, "f11");
    try test_pointer.spinUntil(Fullscreen{ .win = win, .on = true }, Fullscreen.reached);
}

test "with a second rex up, an init.lua action still runs and its rex.server call is made there; an action a script asks for acts on the pane the script focused just before, by a queue or another client's perform, and at once where it names its pane; session.new then session.close leaves the person's session; one asked for by an init.lua action or key behind its own focus change is refused, the key held too, while two keys it sends are typed in order and a key after its Next Tab goes to that tab, and a host's down drops what its scripts asked for" {
    const rig = try openKeys("");
    defer rig.close();
    const win = rig.win.?;
    const host = rig.host();
    const left = try rig.newSession();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const init_lua = try test_rig.initLuaOf(rig, a);
    defer test_rig.writeFile(init_lua, "") catch {};

    const h2 = try rig.second();
    try test_rig.writeFile(init_lua, try std.mem.concat(a, u8, &.{
        try std.fmt.allocPrint(a, "local nom = \"{f}\"\n", .{host.client_id.?}),
        \\rex.action{ name = "nomhere", title = "Answer here", run = function(ctx) return true end }
        \\rex.action{ name = "nomrelay", title = "Ask two", run = function(ctx)
        \\  local r, err = rex.server("two").call("server.version")
        \\  if not r then error(err) end
        \\  return true
        \\end }
        \\rex.action{ name = "nomnested", title = "Ask nom", run = function(ctx)
        \\  rex.call("client.perform", { client_id = nom, action = "pane.focus", args = { direction = "right" } })
        \\  local r, err = rex.call("client.perform", { client_id = nom, action = "pane.close" })
        \\  error(err and err.message or err)
        \\end }
        \\rex.bind("ctrl+shift+y", function(ctx)
        \\  rex.call("client.perform", { client_id = nom, action = "pane.focus", args = { direction = "left" } })
        \\  rex.call("client.perform", { client_id = nom, action = "pane.send_key", args = { key = "z" } })
        \\  local r, err = rex.call("client.perform", { client_id = nom, action = "pane.send_key", args = { key = "z" } })
        \\  error(err and err.message or err)
        \\end)
        \\rex.bind("ctrl+shift+j", function(ctx)
        \\  for _, key in ipairs({ "p", "q" }) do
        \\    local r, err = rex.call("client.perform", { client_id = nom, action = "pane.send_key", args = { key = key } })
        \\    if err then error(err.message or err) end
        \\  end
        \\  return true
        \\end)
        \\rex.bind("ctrl+shift+u", function(ctx)
        \\  rex.call("client.perform", { client_id = nom, action = "client.tab.next" })
        \\  local r, err = rex.call("client.perform", { client_id = nom, action = "pane.send_key", args = { key = "r" } })
        \\  if err then error(err.message or err) end
        \\  return true
        \\end)
        \\
    }));
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomnested", .title = "Ask nom" }, test_rig.Declared.reached);
    const Done = struct {
        fn reached(w: *Window) bool {
            return w.waiting(.action) == 0;
        }
    };
    const shown = if (win.place.session) |s| host.session(s).?.label else "";
    const asked_from = rig.store.now();
    win.runNamed("nomhere", .{}, null, "palette");
    try test_pointer.spinUntil(win, Done.reached);
    try testing.expect(test_rig.toastOf(win, (try notice.failed(a, shown, "Answer here", "")).key) == null);
    win.runNamed("nomrelay", .{}, null, "palette");
    try test_pointer.spinUntil(win, Done.reached);
    try testing.expect(test_rig.toastOf(win, (try notice.failed(a, shown, "Ask two", "")).key) == null);
    try testing.expectEqual(@as(usize, 1), test_rig.records(h2, .call, "server.version", asked_from));

    const s = left.pane.session;
    const editor = left.pane.block;
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = editor, .is = false }, test_rig.Focus.reached);
    const server = win.tabs.focused.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = server } });
    const right = rig.findPane(s, server, true) orelse return error.TestNoPane;
    for ([_]*TerminalWidget{ left, right }) |term| try test_rig.waitScreen(term, "%");
    const script = try test_rig.Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer script.close();
    try script.call("session.attach", .{ .session_id = s });
    c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(win.window), "PASTED");
    for ([_]struct { queue: []const u8, in: *TerminalWidget, typed: []const u8 }{
        .{ .queue = "{\"action\":\"pane.send_key\",\"args\":{\"key\":\"x\"}}", .in = right, .typed = "% x" },
        .{ .queue = "{\"action\":\"pane.paste\"}", .in = right, .typed = "% xPASTED" },
        .{ .queue = "{\"action\":\"pane.focus\",\"args\":{\"direction\":\"left\"}},{\"action\":\"pane.send_key\",\"args\":{\"key\":\"y\"}},{\"action\":\"pane.send_key\",\"args\":{\"key\":\"w\"}}", .in = left, .typed = "% yw" },
    }) |row| {
        errdefer std.debug.print("queue {s}\n", .{row.queue});
        try focusShown(rig, s, editor);
        try focusUnseen(script, s, server);
        win.queued(host, try std.fmt.allocPrint(a, "{{\"client_actions\":[{s}]}}", .{row.queue}));
        try test_rig.waitScreen(row.in, row.typed);
    }
    try focusShown(rig, s, editor);
    try focusUnseen(script, s, server);
    win.queued(host, "{\"client_actions\":[{\"action\":\"pane.copy_mode.enter\"}]}");
    try test_pointer.spinUntil(right, inCopyMode);
    win.run(.{ .action = .copy_mode_exit });

    try focusShown(rig, s, editor);
    const named_from = rig.store.now();
    try askToPerform(host, try std.fmt.allocPrint(a, "{{\"call_id\":\"n\",\"action\":\"pane.send_key\",\"args\":{{\"key\":\"z\"}},\"block_id\":\"{f}\"}}", .{editor}));
    win.pump();
    try testing.expectEqual(@as(usize, 0), rig.sent("session.view", named_from));
    try test_rig.waitScreen(left, "% ywz");
    const keys_from = rig.store.now();
    win.queued(host, "{\"client_actions\":[{\"action\":\"pane.send_key\",\"args\":{\"key\":\"a\"}},{\"action\":\"pane.send_key\",\"args\":{\"key\":\"b\"}},{\"action\":\"pane.send_key\",\"args\":{\"key\":\"c\"}}]}");
    try test_rig.waitScreen(left, "% ywzabc");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.view", keys_from));

    win.runNamed("nomnested", .{}, null, "palette");
    const refused = try notice.failed(a, shown, "Ask nom", "");
    _ = try rig.expectToast(refused.key, "Action failed", try std.fmt.allocPrint(a, "{s}: Ask nom could not be completed. init.lua:11: the action before it waits for a running init.lua function to end; a rex.action can queue both with rex.client.queue", .{shown}));

    const chord = "ctrl+shift+y";
    try focusShown(rig, s, editor);
    try rig.keyboard().press(chord);
    const key_refused = try notice.failed(a, shown, "Ctrl+Shift+Y", "");
    _ = try rig.expectToast(key_refused.key, "Action failed", try std.fmt.allocPrint(a, "{s}: Ctrl+Shift+Y could not be completed. dispatching client key to the configuration file: {s}:17: the action before it waits for a running init.lua function to end; a rex.action can queue both with rex.client.queue", .{ shown, init_lua }));
    const held: Held = .{ .host = host, .from = rig.store.now() };
    try rig.keyboard().hold(chord);
    try test_pointer.spinUntil(held, Held.repeated);
    try rig.keyboard().lift(chord);
    try test_pointer.spinUntil(held, Held.answered);
    for (host.ring.held()) |run| for (run) |r| if (r.at_ns >= held.from and std.mem.eql(u8, r.name.text(), "client.key")) try testing.expect(r.ms < 4 * std.time.ms_per_s);
    try rig.keyboard().press("ctrl+shift+j");
    try test_rig.waitScreen(left, "% ywzabcpq");
    win.run(.{ .action = .tab_new, .remote = true });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = editor, .is = false }, test_rig.Focus.reached);
    try rig.keyboard().press("ctrl+shift+u");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = editor }, test_rig.Focus.reached);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = editor } });
    try test_rig.waitScreen(rig.findPane(s, editor, true) orelse return error.TestNoPane, "% ywzabcpqr");

    const had = host.sessions.items.len;
    const queued_from = rig.store.now();
    win.queued(host, "{\"client_actions\":[{\"action\":\"session.new\"},{\"action\":\"session.close\"}]}");
    try test_pointer.spinUntil(Closed{ .rig = rig, .from = queued_from, .left = had }, Closed.reached);
    try testing.expect(host.session(s) != null);
    const made = try rig.sessionOn(host, "made");
    win.pump();
    win.follow = .{ .host = host.handle, .session = made, .picked = true };
    const closing_from = rig.store.now();
    win.queued(host, "{\"client_actions\":[{\"action\":\"session.close\"}]}");
    try testing.expectEqual(@as(usize, 0), rig.sent("session.view", closing_from));
    rig.store.changed();
    win.pump();
    try test_pointer.spinUntil(Closed{ .rig = rig, .from = closing_from, .left = had }, Closed.reached);
    try testing.expect(host.session(s) != null);
    win.run(.{ .action = .session_select, .session_id = try std.fmt.allocPrint(a, "{f}", .{s}) });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = editor } });

    try focusShown(rig, s, editor);
    try askToPerform(host, "{\"call_id\":\"f\",\"action\":\"pane.focus\",\"args\":{\"direction\":\"right\"}}");
    try askToPerform(host, "{\"call_id\":\"c\",\"action\":\"pane.close\"}");
    win.pump();
    try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = server }, FocusedFrame.gone);
    try testing.expect(win.tabs.frames.get(editor) != null);

    try rig.showDrawn(h2, try rig.sessionOn(h2, "two-scripts"));
    const sidebar = win.choices.sidebar;
    try askToPerform(h2, "{\"call_id\":\"s\",\"action\":\"pane.send_key\",\"args\":{\"key\":\"x\"}}");
    try askToPerform(h2, "{\"call_id\":\"t\",\"action\":\"client.sidebar.toggle\"}");
    win.pump();
    try testing.expect(!test_rig.scriptsRan(win));
    win.run(.{ .action = .host_disconnect, .host = "two" });
    try test_pointer.spinUntil(win, test_rig.scriptsRan);
    try testing.expectEqual(sidebar, win.choices.sidebar);
    win.run(.{ .action = .host_connect, .host = "two" });
    try test_rig.cleanLoad(rig, init_lua);
}

const Closed = struct {
    rig: *test_rig.Rig,
    from: u64,
    left: usize,
    fn reached(s: @This()) bool {
        return s.rig.sent("session.destroy", s.from) > 0 and s.rig.host().sessions.items.len == s.left;
    }
};

const Held = struct {
    host: *store_mod.Host,
    from: u64,
    fn repeated(s: @This()) bool {
        return test_rig.records(s.host, .call, "client.key", s.from) >= 6;
    }
    fn answered(s: @This()) bool {
        return !s.host.awaits("client.key");
    }
};

fn askToPerform(h: *store_mod.Host, payload: []const u8) !void {
    const alloc = h.store.alloc;
    try h.raised.append(alloc, .{ .type = try alloc.dupe(u8, "client_perform_requested"), .payload = try alloc.dupe(u8, payload) });
}

fn focusShown(rig: *test_rig.Rig, s: api.SessionId, block: api.BlockId) !void {
    _ = rig.host().callWith("session.focus_block", .{ .session_id = s, .block_id = block }, .none);
    const Shown = struct {
        rig: *test_rig.Rig,
        block: api.BlockId,
        fn reached(shown: @This()) bool {
            return !shown.rig.host().awaits("session.focus_block") and test_rig.Focus.reached(.{ .win = shown.rig.win.?, .block = shown.block });
        }
    };
    try test_pointer.spinUntil(Shown{ .rig = rig, .block = block }, Shown.reached);
}

fn focusUnseen(script: *test_rig.Rig, s: api.SessionId, block: api.BlockId) !void {
    const h = script.host();
    _ = h.callWith("session.focus_block", .{ .session_id = s, .block_id = block }, .none);
    const by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (h.awaits("session.focus_block")) if (os.monotonicNs() > by) return error.TestHung else script.store.pump();
}

fn inCopyMode(term: *TerminalWidget) bool {
    return term.copyView() != null;
}

const ask_a_branch =
    \\rex.action{ name = "nomask", title = "Ask a branch", run = function(ctx)
    \\  local r, err = rex.ui.input{ title = "Branch name", value = "feature/" }
    \\  error("answered " .. tostring(type(r) == "table" and r.text or r or err))
    \\end }
    \\
;

test "Rename Tab offers Restore Default Title on a named tab and Rename to once the text differs, takes the rest of the name after another window took the focus and gave it back and another client splits the pane, closes at a click on a pane's notification, which gets what's typed next, closes at a press on a pane's header or another tab's row, which acts, and not at one inside it, and closes when another client closes its tab, what is typed next reaching the shown pane; the palette lists tabs, sessions and commands under their headings, and Ctrl+J and Ctrl+K move only while Vim motions are on, off from launch; a switch typed there flips and is saved and its row's word with it, a choice's list opens on the one held and a number out of range is refused in the box; an input prompt's chip is its title, a typed x joins its value, as does a y typed after presses that fold and unfold the session and another client's close of the focused pane, a press on another pane's header or the tab's row gives the pane the keyboard and leaves the prompt open, and it stops showing at its timeout, typed in or not, after which what is typed next reaches the pane and the next prompt shows, a key held in it types nothing, and a menu or a dialog opened over it keeps the keyboard; the palette runs the action it lists after init.lua puts another before it; over the person's box it is told the app is busy, under one it is cancelled, the file browser's Rename asks in the palette from a sequence and in its own line from a key bound to its block type, and asks nobody from a tab not shown, and an action picked from the palette shows its own; Change Session lists each host's sessions under its heading, whose New Session makes one there, ticks and highlights the shown session and offers New Session for a query naming none" {
    const rig = try openKeys("[keyboard]\nvim-motions = false\n");
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    const host = rig.host();
    var watch: Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const term = try rig.newSession();
    const init_lua = try test_rig.initLuaOf(rig, a);
    defer test_rig.writeFile(init_lua, "") catch {};
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    c.gtk_window_set_default_size(@ptrCast(win.window), 1240, 900);
    try test_pointer.spinUntil(win, wideEnough);

    // Rename Tab on a named tab offers Restore Default Title, which Return
    // runs; once the text differs, the row renames instead.
    const s = term.pane.session;
    const first_block = term.pane.block;
    const tab_id = win.place.tab(host.view(s).?).?;
    _ = host.callWith("session.set_window_label", .{ .session_id = s, .window_id = tab_id, .label = "nomnamed" }, .none);
    const Labelled = struct {
        host: *store_mod.Host,
        s: @TypeOf(s),
        w: @TypeOf(tab_id),
        want: []const u8,
        fn reached(l: @This()) bool {
            const w = (l.host.view(l.s) orelse return false).window(l.w) orelse return false;
            return if (l.want.len == 0) !title.windowNamed(w) else std.mem.eql(u8, w.label, l.want);
        }
    };
    try test_pointer.spinUntil(Labelled{ .host = host, .s = s, .w = tab_id, .want = "nomnamed" }, Labelled.reached);
    win.run(.{ .action = .tab_rename });
    try testing.expectEqualStrings("Restore Default Title", rowText(win, 0) orelse "(no row)");
    try test_rig.framesPainted(win.window);
    {
        const words = c.gtk_widget_get_width(@ptrCast(@alignCast(c.gtk_editable_get_delegate(@ptrCast(win.palette.entry)))));
        const field = try test_rig.Pixels.read(win.palette.entry);
        defer field.deinit();
        const selected = field.at((field.width - @as(usize, @intCast(words))) / 2, field.height / 2);
        try testing.expect(!test_rig.near(selected, win.chrome().chromePalette().raised));
    }
    try keyboard.press("return");
    try test_pointer.spinUntil(Labelled{ .host = host, .s = s, .w = tab_id, .want = "" }, Labelled.reached);
    win.run(.{ .action = .tab_rename });
    try testing.expect(rowText(win, 0) == null);
    const beside = try test_rig.Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer beside.close();
    const first_pane = try test_rig.Block.of(rig, term);
    try keyboard.typeText("nom");
    try rig.until(.{ .typed = .{ .win = win, .text = "nom" } });
    const behind = c.gtk_window_new().?;
    c.gtk_window_present(@ptrCast(behind));
    try rig.until(.{ .inactive = win });
    try testing.expect(win.palette.open);
    c.gtk_window_destroy(@ptrCast(behind));
    try rig.until(.{ .active = win });
    const split = try beside.splitBeside(rig, first_pane);
    try keyboard.typeText("tab");
    try rig.until(.{ .typed = .{ .win = win, .text = "nomtab" } });
    try testing.expectEqualStrings("Rename to \u{201c}nomtab\u{201d}", rowText(win, 0) orelse "(no row)");
    try testing.expectEqual(@as(?[]const u8, null), searchIcon(win));
    try keyboard.press("return");
    try test_pointer.spinUntil(Labelled{ .host = host, .s = s, .w = tab_id, .want = "nomtab" }, Labelled.reached);
    try keyboard.typeText("zq");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(s, split.block, false).?, .needle = "zq" } });
    for ([_]test_rig.Block{ first_pane, split }, [_][]const u8{ "jq", "jz" }) |asked, typed| {
        win.run(.{ .action = .tab_rename });
        const elsewhere = c.gtk_window_new().?;
        c.gtk_window_present(@ptrCast(elsewhere));
        try rig.until(.{ .inactive = win });
        var target: [320]u8 = undefined;
        c.g_action_group_activate_action(@ptrCast(rig.app.?), "focus-block", c.g_variant_new_string(notify.target(&target, host, asked.block).?));
        c.gtk_window_destroy(@ptrCast(elsewhere));
        try rig.until(.{ .active = win });
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = asked.block }, test_rig.Focus.reached);
        try keyboard.typeText(typed);
        try rig.until(.{ .drawn_has = .{ .term = rig.findPane(s, asked.block, false).?, .needle = typed } });
        try testing.expect(!win.palette.open);
    }

    _ = host.callWith("session.set_label", .{ .session_id = s, .label = "nomsession" }, .none);
    try rig.until(.{ .session_named = .{ .host = host, .name = "nomsession" } });
    try watch.press(keyboard, "ctrl+shift+p");
    try testing.expectEqual(@as(usize, 0), win.palette.opts.segments.len);
    var footer: [8][]const u8 = undefined;
    var n_footer: usize = 0;
    test_rig.labelsOf(win.palette.footer, &footer, &n_footer);
    const footer_words = [_][]const u8{ "", "Change Keybinding", "Ctrl+Return", "Action", "Return" };
    try testing.expectEqual(footer_words.len, n_footer);
    for (footer_words, footer[0..footer_words.len]) |want, got| try testing.expectEqualStrings(want, got);
    try testing.expect(c.gtk_list_box_row_get_header(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 0)) == null);
    try testing.expectEqualStrings("Search commands, sessions, and tabs\u{2026}", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    try testing.expectEqualStrings("system-search-symbolic", searchIcon(win) orelse "(no icon)");
    try expectWholeRows(win);
    {
        const field = try test_rig.Pixels.read(win.palette.entry);
        defer field.deinit();
        try testing.expectEqual(win.chrome().chromePalette().raised, field.at(field.width / 2, 1));
    }
    try watch.press(keyboard, "n");
    try expectWholeRows(win);
    for ([_][]const u8{ "down", "up" }) |key| for (0..24) |_| {
        try watch.press(keyboard, key);
        try expectWholeRows(win);
    };
    var headings: [5][]const u8 = undefined;
    var n_headings: usize = 0;
    var row_at: c_int = 0;
    while (c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), row_at)) |row| : (row_at += 1) test_rig.labelsOf(c.gtk_list_box_row_get_header(row) orelse continue, &headings, &n_headings);
    try testing.expectEqual(@as(usize, 4), n_headings);
    for ([_][]const u8{ "Tabs", "Commands", "Sessions", "Pane" }, headings[0..n_headings]) |want, got| try testing.expectEqualStrings(want, got);
    try watch.press(keyboard, "ctrl+j");
    try testing.expectEqual(@as(?usize, 0), win.palette.selected());
    win.commit("keyboard.vim_motions", true);
    try watch.press(keyboard, "ctrl+j");
    try testing.expectEqual(@as(?usize, 1), win.palette.selected());
    try watch.press(keyboard, "ctrl+k");
    try testing.expectEqual(@as(?usize, 0), win.palette.selected());
    win.commit("keyboard.vim_motions", false);
    try watch.press(keyboard, "ctrl+j");
    try testing.expectEqual(@as(?usize, 0), win.palette.selected());
    try watch.press(keyboard, "escape");

    var marked: [160]u8 = undefined;
    const mark = try std.fmt.bufPrint(&marked, "<span weight=\"bold\" foreground=\"#{x:0>6}\" fgalpha=\"100%\">", .{win.style.last.?.palette.accent});
    const Flip = struct { listed: []const u8, on: bool, saved: []const u8 };
    for ([_]Flip{
        .{ .listed = "Enable Rounded Cursor", .on = true, .saved = "[cursor]\nrounded = true\n" },
        .{ .listed = "Disable Rounded Cursor", .on = false, .saved = "[cursor]\nrounded = false\n" },
    }) |flip| {
        errdefer std.debug.print("{s}\n", .{flip.listed});
        try watch.press(keyboard, "ctrl+shift+p");
        try keyboard.typeText("rounded cursor");
        try rig.until(.{ .typed = .{ .win = win, .text = "rounded cursor" } });
        try testing.expectEqualStrings(flip.listed, rowText(win, 0) orelse "(no row)");
        const shown = std.mem.span(c.gtk_label_get_label(@ptrCast(test_rig.find(win.palette.list, .{ .label = flip.listed }).?)));
        try testing.expectEqual(@as(usize, 2), std.mem.count(u8, shown, mark));
        try watch.press(keyboard, "ctrl+return");
        try testing.expect(win.palette.open);
        try watch.press(keyboard, "return");
        try testing.expect(!win.palette.open);
        try testing.expectEqual(flip.on, win.cfg.config.cursor.rounded);
        try rig.until(.saved);
        try testing.expect(try fileHas(rig.config_path, flip.saved));
    }
    try watch.press(keyboard, "ctrl+shift+p");
    try keyboard.typeText("cursor shader");
    try rig.until(.{ .typed = .{ .win = win, .text = "cursor shader" } });
    try watch.press(keyboard, "return");
    try testing.expectEqualStrings("Cursor Shader", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Select Cursor Shader\u{2026}", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    try testing.expectEqualStrings("Draw a trail when the cursor moves. Off while the desktop reduces motion.", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try testing.expectEqualStrings("Off", rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "backspace");
    try testing.expect(win.palette.opts.root);
    try keyboard.typeText("cursor shader");
    try rig.until(.{ .typed = .{ .win = win, .text = "cursor shader" } });
    for ([_][]const u8{ "return", "down", "down", "return" }) |key| try watch.press(keyboard, key);
    try testing.expectEqual(.glow, win.cfg.config.cursor.shader);
    try watch.press(keyboard, "ctrl+shift+p");
    try keyboard.typeText("cursor shader");
    try rig.until(.{ .typed = .{ .win = win, .text = "cursor shader" } });
    try watch.press(keyboard, "return");
    try testing.expectEqual(@as(?usize, 2), win.palette.selected());
    try watch.press(keyboard, "escape");
    win.commit("cursor.shader", .off);
    const many: [40]palette.Item = @splat(.{ .title = "nompick" });
    win.palette.openList(.rows, "", &many, &.{}, .{ .multiple = true, .ticked = &.{true} });
    try test_rig.framesPainted(win.window);
    c.gtk_adjustment_set_value(win.palette.scroll, c.gtk_adjustment_get_upper(win.palette.scroll));
    try test_rig.framesPainted(win.window);
    const scrolled = c.gtk_adjustment_get_value(win.palette.scroll);
    try pointer.click(@ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), many.len - 4).?));
    const Ticked = struct {
        fn reached(p: *const palette.Palette) bool {
            return p.ticks[p.ticks.len - 4];
        }
    };
    try test_pointer.spinUntil(&win.palette, Ticked.reached);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(scrolled, c.gtk_adjustment_get_value(win.palette.scroll));
    try watch.press(keyboard, "escape");
    try watch.press(keyboard, "ctrl+shift+p");
    try keyboard.typeText("notification rate limit");
    try rig.until(.{ .typed = .{ .win = win, .text = "notification rate limit" } });
    try watch.press(keyboard, "return");
    try testing.expectEqualStrings("5000", g.editableText(win.palette.entry));
    try keyboard.typeText("99999");
    try rig.until(.{ .typed = .{ .win = win, .text = "99999" } });
    try testing.expectEqualStrings("Must be a whole number from 100 to 60000", rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "return");
    try testing.expect(win.palette.open);
    try watch.press(keyboard, "ctrl+a");
    try keyboard.typeText("900");
    try rig.until(.{ .typed = .{ .win = win, .text = "900" } });
    try testing.expectEqualStrings("Set to \u{201c}900\u{201d}", rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "return");
    try testing.expectEqual(@as(u32, 900), win.cfg.config.notifications.throttle_ms);
    try rig.until(.saved);
    try testing.expect(try fileHas(rig.config_path, "throttle-ms = 900\n"));

    try watch.press(keyboard, "ctrl+shift+p");
    // Go to Tab opens its list under its chip, a tab with no name by the
    // title the sidebar shows, not rex's label; Backspace in the empty
    // field goes back to the commands.
    _ = host.callWith("session.set_window_label", .{ .session_id = s, .window_id = tab_id, .label = "" }, .none);
    try test_pointer.spinUntil(Labelled{ .host = host, .s = s, .w = tab_id, .want = "" }, Labelled.reached);
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "go to tab");
    try watch.press(keyboard, "return");
    try testing.expectEqualStrings("Go to Tab", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Filter tabs\u{2026}", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    const unnamed = host.view(s).?.window(tab_id).?;
    var tab_title: title.Buf = undefined;
    try testing.expectEqualStrings(title.tab(unnamed, if (unnamed.focused_block_id) |b| host.factsOf(b) else null, win.cfg.config.titles.prefer_generated, &tab_title), rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "backspace");
    try testing.expect(win.palette.open and win.palette.opts.root and c.gtk_widget_get_visible(win.palette.chip) == 0);
    try watch.press(keyboard, "escape");
    try testing.expect(!win.palette.open);
    const ShownTab = struct {
        win: *Window,
        host: *store_mod.Host,
        s: api.SessionId,
        w: api.WindowId,
        fn isFirst(t: @This()) bool {
            return (t.win.place.tab(t.host.view(t.s) orelse return false) orelse return false).eql(t.w);
        }
        fn isAnother(t: @This()) bool {
            return !(t.win.place.tab(t.host.view(t.s) orelse return false) orelse return false).eql(t.w);
        }
        fn isClosed(t: @This()) bool {
            return (t.host.view(t.s) orelse return false).window(t.w) == null;
        }
    };
    const shown_tab: ShownTab = .{ .win = win, .host = host, .s = s, .w = tab_id };
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(shown_tab, ShownTab.isAnother);
    win.run(.{ .action = .tab_goto });
    try watch.press(keyboard, "return");
    try test_pointer.spinUntil(shown_tab, ShownTab.isFirst);
    win.run(.{ .action = .tab_next });
    try test_pointer.spinUntil(shown_tab, ShownTab.isAnother);
    const closing_tab = win.place.tab(host.view(s).?).?;
    for ([_]enum { header, row }{ .header, .row }) |outside| {
        errdefer std.debug.print("the press is on the {t}\n", .{outside});
        win.run(.{ .action = .tab_rename });
        try keyboard.typeText("zz");
        try rig.until(.{ .typed = .{ .win = win, .text = "zz" } });
        try pointer.click(win.palette.entry);
        try keyboard.typeText("y");
        try rig.until(.{ .typed = .{ .win = win, .text = "zzy" } });
        try pointer.click(switch (outside) {
            .header => win.tabs.frames.get(win.tabs.focused.?).?.header.button,
            .row => win.sidebar.cells.get(popover_test.tabKey(tab_id)).?.row,
        });
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        if (outside == .row) try test_pointer.spinUntil(shown_tab, ShownTab.isFirst);
        const pane = win.tabs.focused.?;
        try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s, .block = pane, .fit = false } });
        try keyboard.typeText("qv");
        try rig.until(.{ .drawn_has = .{ .term = rig.findPane(s, pane, false).?, .needle = "qv" } });
    }
    try pointer.moveOff();
    win.run(.{ .action = .tab_next });
    try test_pointer.spinUntil(shown_tab, ShownTab.isAnother);
    win.run(.{ .action = .tab_rename });
    try keyboard.typeText("nom");
    try rig.until(.{ .typed = .{ .win = win, .text = "nom" } });
    rig.views_held = true;
    try beside.call("session.close_window", .{ .session_id = s, .window_id = closing_tab });
    try rig.landInOneRefresh(ShownTab{ .win = win, .host = host, .s = s, .w = closing_tab }, ShownTab.isClosed);
    try testing.expect(!win.palette.open);
    try test_pointer.spinUntil(shown_tab, ShownTab.isFirst);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s, .block = split.block, .fit = false } });
    try keyboard.typeText("vw");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(s, split.block, false).?, .needle = "vw" } });

    // An init.lua action's input prompt: the title as the chip, the value
    // with the caret at its end, so a typed x adds to it, and Return answers
    // the text as typed.
    try test_rig.writeFile(init_lua, ask_a_branch);
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomask", .title = "Ask a branch" }, test_rig.Declared.reached);
    win.runNamed("nomask", .{}, null, "palette");
    const Prompted = struct {
        fn reached(w: *Window) bool {
            return w.prompt != null and w.palette.open;
        }
    };
    try test_pointer.spinUntil(win, Prompted.reached);
    try testing.expectEqualStrings("Branch name", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Use \u{201c}feature/\u{201d}", rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "x");
    for ([_]bool{ false, true }) |listed| {
        try popover_test.pressFold(rig, pointer, .{ .kind = .session, .id = s.uuid }, true);
        try test_pointer.spinUntil(popover_test.Listed{ .win = win, .key = popover_test.tabKey(tab_id), .want = listed }, popover_test.Listed.reached);
    }
    try beside.closeBeside(rig, split, first_block);
    try keyboard.typeText("y");
    try rig.until(.{ .typed = .{ .win = win, .text = "feature/xy" } });
    const again = try beside.splitBeside(rig, first_pane);
    const outside = [_]*c.GtkWidget{ win.tabs.frames.get(first_block).?.header.button, win.sidebar.cells.get(popover_test.tabKey(tab_id)).?.row };
    for (outside, [_][]const u8{ "qk", "qj" }) |pressed, typed| {
        errdefer std.debug.print("the press before {s}\n", .{typed});
        try pointer.click(pressed);
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first_block }, test_rig.Focus.reached);
        try keyboard.typeText(typed);
        try rig.until(.{ .drawn_has = .{ .term = rig.findPane(s, first_block, false).?, .needle = typed } });
        try testing.expect(win.prompt != null);
        try testing.expect(win.palette.open);
        try pointer.click(win.palette.entry);
    }
    try pointer.moveOff();
    try beside.closeBeside(rig, again, first_block);
    try keyboard.press("return");
    const answered = try notice.failed(a, "nomsession", "Ask a branch", "");
    try rig.until(.{ .toast = .{ .win = win, .key = answered.key } });
    try testing.expect(std.mem.endsWith(u8, test_rig.toastOf(win, answered.key).?.body, "answered feature/xy"));
    beside.close();
    for ([_]enum { over, under }{ .over, .under }, [_][]const u8{ "answered busy", "answered cancelled" }) |prompt, says| {
        errdefer std.debug.print("a prompt {t} the person's box\n", .{prompt});
        win.toasts.dismiss(answered.key);
        if (prompt == .over) win.run(.{ .action = .session_rename });
        win.runNamed("nomask", .{}, null, "palette");
        if (prompt == .under) {
            try test_pointer.spinUntil(win, Prompted.reached);
            win.run(.{ .action = .session_rename });
        }
        try rig.until(.{ .toast = .{ .win = win, .key = answered.key } });
        try testing.expect(std.mem.endsWith(u8, test_rig.toastOf(win, answered.key).?.body, says));
        try testing.expect(win.palette.open);
        try testing.expect(win.palette.asking == .rename_session);
        try watch.press(keyboard, "escape");
    }
    win.run(.{ .action = .palette_toggle });
    try keyboard.typeText("ask a branch");
    try rig.until(.{ .typed = .{ .win = win, .text = "ask a branch" } });
    try test_rig.writeFile(init_lua, "rex.action{ name = \"nomfirst\", title = \"Listed first\", run = function(ctx) return true end }\n" ++ ask_a_branch);
    win.run(.{ .action = .config_reload });
    try test_pointer.spinUntil(test_rig.Declared{ .win = win, .name = "nomfirst", .title = "Listed first" }, test_rig.Declared.reached);
    try testing.expectEqualStrings("nomfirst", win.keymap.server_actions[0].name);
    try keyboard.press("return");
    try test_pointer.spinUntil(win, Prompted.reached);
    const call_id = try a.dupe(u8, win.prompt.?.p.call_id);
    test_rig.clock_ms += win.prompt.?.p.timeout_ms - 1;
    win.promptTick();
    try testing.expect(win.prompt != null and win.palette.open);
    test_rig.clock_ms += 1;
    win.promptTick();
    try testing.expect(win.prompt == null and !win.palette.open);
    _ = host.callWith("client.reply", .{ .call_id = call_id, .result = .{ .cancelled = true } }, .none);
    const asked_over = rig.findPane(s, win.tabs.focused, false).?;
    try keyboard.typeText("ur");
    try rig.until(.{ .drawn_has = .{ .term = asked_over, .needle = "ur" } });
    try rig.raisePrompt();
    try testing.expect(win.prompt != null);
    try keyboard.typeText("x");
    try rig.until(.{ .typed = .{ .win = win, .text = "x" } });
    const held_from = rig.store.now();
    try keyboard.hold("m");
    errdefer keyboard.lift("m") catch {};
    try watch.hear(test_keyboard.code("m") + 8, 3);
    test_rig.clock_ms += win.prompt.?.p.timeout_ms;
    win.promptTick();
    try testing.expect(win.prompt == null);
    try testing.expect(!win.palette.open);
    try watch.hear(test_keyboard.code("m") + 8, 3);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", held_from));
    try keyboard.lift("m");
    try keyboard.typeText("jk");
    try rig.until(.{ .drawn_has = .{ .term = asked_over, .needle = "urjk" } });
    for ([_]enum { menu, dialog }{ .menu, .dialog }, [_][]const u8{ "urjkfg", "urjkfghb" }) |over, line| {
        errdefer std.debug.print("a {t} over the prompt\n", .{over});
        try rig.raisePrompt();
        try testing.expect(win.prompt != null);
        const box: *c.GtkWidget = switch (over) {
            .menu => menu: {
                try pointer.rightClick(win.sidebar.cells.get(popover_test.tabKey(tab_id)).?.row);
                try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
                break :menu win.popovers.menu;
            },
            .dialog => dialog: {
                win.askServer(win.window, false);
                try test_rig.framesPainted(win.window);
                break :dialog @ptrCast(@alignCast(c.adw_application_window_get_visible_dialog(@ptrCast(win.window)).?));
            },
        };
        try testing.expect(holdsKeyboard(win, box));
        test_rig.clock_ms += win.prompt.?.p.timeout_ms;
        win.promptTick();
        try testing.expect(win.prompt == null);
        try testing.expect(holdsKeyboard(win, box));
        switch (over) {
            .menu => win.popovers.close(.menu),
            .dialog => _ = c.adw_dialog_close(@ptrCast(@alignCast(box))),
        }
        try test_rig.framesPainted(win.window);
        try keyboard.typeText(line[line.len - 2 ..]);
        try rig.until(.{ .drawn_has = .{ .term = asked_over, .needle = line } });
    }

    // Change Session ticks the shown session at its row's end,
    // and a query naming no session offers New Session “‹query›”, whose
    // Return creates it. The launcher's second rex is up with a session.
    // Its chord opens it with its headings after the palette was left with
    // a letter typed, whose ranking named rows past Change Session's.
    const two = try rig.second();
    const two_session = try rig.sessionOn(two, "nomtwo");
    try watch.press(keyboard, "ctrl+shift+p");
    try watch.press(keyboard, "x");
    try watch.press(keyboard, "escape");
    try watch.press(keyboard, "ctrl+shift+k");
    try testing.expectEqualStrings("Session", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    var shown_at: c_int = 0;
    while (!std.mem.startsWith(u8, rowText(win, shown_at) orelse "nomsession", "nomsession")) shown_at += 1;
    try testing.expectEqual(@as(?usize, @intCast(shown_at)), tickedRow(win));
    // Each up host's sessions sit under its heading, the host's icon at its
    // left and New Session at its right, and a rule sits over New Session and
    // New Session on Host….
    const first = headingLine(win, 0) orelse return error.NoHeading;
    try testing.expectEqualStrings("nom-host-laptop-symbolic", std.mem.span(c.gtk_image_get_icon_name(@ptrCast(c.gtk_widget_get_first_child(first)))));
    try testing.expectEqualStrings("This Computer", std.mem.span(c.gtk_label_get_text(@ptrCast(c.gtk_widget_get_next_sibling(c.gtk_widget_get_first_child(first))))));
    try testing.expectEqualStrings("nom-new-session-symbolic", std.mem.span(c.gtk_button_get_icon_name(@ptrCast(c.gtk_widget_get_last_child(first)))));
    const rule = c.gtk_list_box_row_get_header(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), @intCast(win.palette.rows - 2)) orelse return error.NoRow) orelse return error.NoRule;
    try testing.expect(c.g_type_check_instance_is_a(@ptrCast(rule), c.gtk_separator_get_type()) != 0);
    try rig.apply("[appearance]\nscheme = \"dark\"\ntint = false\n");
    try test_rig.framesPainted(win.window);
    try test_rig.Pixels.save(win.palette.root, "change-session-rule-dark.png");
    {
        const dark_rule = try test_rig.Pixels.read(rule);
        defer dark_rule.deinit();
        try testing.expectEqual(win.chrome().chromePalette().border, dark_rule.at(dark_rule.width / 2, 0));
    }
    try rig.apply("[appearance]\nscheme = \"light\"\ntint = false\n");
    try test_rig.framesPainted(win.window);
    try test_rig.Pixels.save(win.palette.root, "change-session-rule-light.png");
    {
        const light_rule = try test_rig.Pixels.read(rule);
        defer light_rule.deinit();
        try testing.expectEqual(win.chrome().chromePalette().border, light_rule.at(light_rule.width / 2, 0));
    }
    try rig.apply("");
    // Return on a session ends a run of Backs, as Go to Anything's does:
    // rex's cursor and the way forward go.
    win.history.backed(.{ .session = s, .window = tab_id, .block = first_block }, true, 1);
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "nomsession");
    try watch.press(keyboard, "return");
    try testing.expectEqual(@as(?i64, null), win.history.cursor);
    win.run(.{ .action = .session_switch });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "nomzq");
    try testing.expectEqual(@as(usize, 1), win.palette.rows);
    try testing.expectEqualStrings("New Session \u{201c}nomzq\u{201d}", rowText(win, 0) orelse "(no row)");
    try keyboard.press("return");
    try rig.until(.{ .session_named = .{ .host = host, .name = "nomzq" } });
    for (host.sessions.items) |held| if (std.mem.eql(u8, held.label, "nomzq")) {
        _ = host.callWith("session.destroy", .{ .session_id = held.id }, .none);
        break;
    };
    try rig.until(.{ .session_named = .{ .host = host, .name = "nomzq", .present = false } });
    // The second rex's heading's New Session, pressed by the real pointer
    // while another host's session is shown, makes a session there and
    // shows it; the host's name, typed, keeps its heading in view.
    win.run(.{ .action = .session_switch });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "two");
    var at: c_int = 0;
    const theirs = while (at < win.palette.rows) : (at += 1) {
        const line = headingLine(win, at) orelse continue;
        const named = c.gtk_widget_get_next_sibling(c.gtk_widget_get_first_child(line)) orelse continue;
        if (std.mem.eql(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(named))), "two")) break line;
    } else return error.NoHeading;
    const add: *c.GtkWidget = c.gtk_widget_get_last_child(theirs).?;
    const On = struct {
        win: *Window,
        two: *store_mod.Host,
        fn shown(on: *const @This()) bool {
            return on.win.place.shownHost(on.two.key);
        }
    };
    try test_pointer.spinUntil(add, test_rig.laid);
    try test_rig.Pixels.save(win.palette.root, "change-session-two.png");
    try pointer.click(add);
    try test_pointer.spinUntil(&On{ .win = win, .two = two }, On.shown);
    try testing.expect(!win.place.session.?.eql(two_session));
    win.run(.{ .action = .session_switch });
    try testing.expectEqual(tickedRow(win), win.palette.selected());
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "two");
    try testing.expectEqual(@as(?usize, 0), win.palette.selected());
    win.palette.close();
    const other = try test_rig.Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX2"));
    defer other.close();
    const last = win.place.session.?;
    try other.call("session.destroy", .{ .session_id = two_session });
    try rig.until(.{ .session_named = .{ .host = two, .name = "nomtwo", .present = false } });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = last } });
    win.run(.{ .action = .tab_close });
    try test_pointer.spinUntil(two, test_rig.Rig.noSessions);
    win.refresh();
    try testing.expectEqualStrings("status", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try testing.expectEqualStrings("No sessions", std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?));
    const since = rig.store.now();
    try watch.press(keyboard, "x");
    for ([_]*store_mod.Host{ host, two }) |h| try testing.expectEqual(@as(usize, 0), test_rig.records(h, .call, "client.key", since));
    win.run(.{ .action = .undo_close });
    try rig.until(.{ .sessions = .{ .host = two, .at_least = 1 } });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = last } });
    const toasts_before = win.toasts.queue.items.items.len;
    const Tabs = struct {
        h: *store_mod.Host,
        s: api.SessionId,
        want: usize,
        fn reached(tabs: @This()) bool {
            return if (tabs.h.view(tabs.s)) |v| v.windowList().len == tabs.want and !tabs.h.viewBehind(tabs.s) else false;
        }

        fn undone(h: *store_mod.Host) bool {
            return !h.awaits("client.undo_close");
        }
    };
    for ([_]struct { action: actions.Action, presses: usize = 1, tabs: usize }{
        .{ .action = .tab_new, .tabs = 2 },
        .{ .action = .tab_new, .tabs = 3 },
        .{ .action = .tab_close, .tabs = 2 },
        .{ .action = .tab_close, .tabs = 1 },
        .{ .action = .undo_close, .presses = 2, .tabs = 3 },
    }) |leg| {
        for (0..leg.presses) |_| win.run(.{ .action = leg.action });
        try test_pointer.spinUntil(Tabs{ .h = two, .s = last, .want = leg.tabs }, Tabs.reached);
    }
    const in_flight = std.math.maxInt(u64);
    try host.pending.put(rig.store.alloc, in_flight, .{ .purpose = .{ .act = .undo_close }, .sent_ns = rig.store.now(), .method = .of("client.undo_close"), .counted = false });
    for (0..2) |_| try win.closed_on.append(win.alloc, .{ .host = two.handle, .at_ns = rig.store.now() });
    const spent_from = rig.store.now();
    win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(two, Tabs.undone);
    try testing.expectEqual(@as(usize, 1), test_rig.records(two, .call, "client.undo_close", spent_from));
    try testing.expectEqual(toasts_before, win.toasts.queue.items.items.len);
    try rig.store.message(host, std.fmt.comptimePrint("{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"error\":{{\"code\":\"conflict\",\"message\":\"busy\",\"status\":409}}}}", .{in_flight}), 1);
    win.pump();
    try testing.expectEqual(toasts_before + 1, win.toasts.queue.items.items.len);
    try testing.expectEqualStrings("Action failed", win.toasts.queue.items.getLast().title);
    win.run(.{ .action = .undo_close });
    win.run(.{ .action = .tab_close });
    try test_pointer.spinUntil(Tabs{ .h = two, .s = last, .want = 2 }, Tabs.reached);
    try test_pointer.spinUntil(two, Tabs.undone);
    try testing.expectEqual(toasts_before + 1, win.toasts.queue.items.items.len);
    win.showSession(host, host.sessions.items[0].id);
    win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(Tabs{ .h = two, .s = last, .want = 3 }, Tabs.reached);
    try test_pointer.spinUntil(&On{ .win = win, .two = two }, On.shown);
    win.run(.{ .action = .tab_close });
    try test_pointer.spinUntil(Tabs{ .h = two, .s = last, .want = 2 }, Tabs.reached);
    for (0..2) |_| win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(Tabs{ .h = two, .s = last, .want = 3 }, Tabs.reached);
    _ = try rig.expectToast(.undo_end, "End of undo history", "");
    try testing.expectEqual(@as(usize, 0), rig.sent("client.undo_close", spent_from));
    try testing.expectEqual(toasts_before + 2, win.toasts.queue.items.items.len);
    for ([_]*store_mod.Host{ host, two }) |h| try win.closed_on.append(win.alloc, .{ .host = h.handle, .at_ns = rig.store.now() });
    win.run(.{ .action = .undo_close });
    const fresh = try rig.newSession();
    try testing.expect(two.session(fresh.pane.session) != null);
    try other.call("session.destroy", .{ .session_id = fresh.pane.session });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = last } });
    try other.call("session.destroy", .{ .session_id = last });
    try test_pointer.spinUntil(two, test_rig.Rig.noSessions);
    win.refresh();
    try testing.expectEqualStrings("No sessions", std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?));
    try testing.expectEqualStrings("status", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try other.call("session.create", .{ .label = "nomreturn", .initial_windows = .{.{ .layout = .{ .block = .{ .flavor = api.shell_flavor } } }} });
    try rig.until(.{ .session_named = .{ .host = two, .name = "nomreturn" } });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = two.sessions.items[0].id } });
    const folder = try std.fmt.allocPrintSentinel(a, "{s}/nomfiles", .{try test_rig.env("XDG_RUNTIME_DIR")}, 0);
    _ = c.g_mkdir_with_parents(folder.ptr, 0o700);
    defer _ = c.g_rmdir(folder.ptr);
    const old_file = try std.fmt.allocPrintSentinel(a, "{s}/old.txt", .{folder}, 0);
    const new_file = try std.fmt.allocPrintSentinel(a, "{s}/old.txts", .{folder}, 0);
    try test_rig.writeFile(old_file, "");
    defer _ = c.g_remove(old_file.ptr);
    defer _ = c.g_remove(new_file.ptr);
    const rename = "com.superlogical.fs.rename";
    try test_rig.writeFile(init_lua, "rex.bind(\"shift+z\", \"client.sidebar.toggle\")\nrex.bind(\"Z\", \"" ++ rename ++ "\")\nrex.bind(\"ctrl+shift+/\", \"" ++ rename ++ "\")\nrex.bind(\"ctrl+b>q\", \"" ++ rename ++ "\")\n");
    try rig.showDrawn(host, s);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first_block }, test_rig.Focus.reached);
    win.run(.{ .action = .config_reload });
    const Bound = struct {
        fn reached(w: *Window) bool {
            w.refresh();
            for (w.keymap.bindings) |b| if (std.mem.eql(u8, b.action, rename) and b.keys.len == 2) return true;
            return false;
        }

        fn browsing(w: *Window) bool {
            const block = w.tabs.focused orelse return false;
            const h = w.shownHost() orelse return false;
            return h.isUp() and !h.hasTerminalCreator(w.place.session.?, block);
        }
    };
    try test_pointer.spinUntil(win, Bound.reached);
    _ = host.callWith("session.new_split", .{ .session_id = s, .anchor_id = first_block, .direction = "horizontal", .side = "after", .layout = .{ .block = .{ .flavor = "com.superlogical.fs.browser" } }, .focus = true }, .none);
    try test_pointer.spinUntil(win, Bound.browsing);
    const files = win.tabs.focused.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s, .block = files, .fit = true } });
    const browser = rig.findPane(s, files, true).?;
    _ = host.blockCall("com.superlogical.fs.go_to", s, files, .{ .path = folder }, .none);
    try test_rig.waitScreen(browser, "old.txt");
    const toggles = watch.toggles;
    for ([_][]const u8{ "ctrl+shift+/", "shift+z" }) |chord| {
        errdefer std.debug.print("{s} in the file browser\n", .{chord});
        try watch.press(keyboard, chord);
        try test_rig.waitScreen(browser, "Rename: old.txt");
        try testing.expectEqual(toggles, watch.toggles);
        try testing.expect(win.prompt == null);
        try watch.press(keyboard, "escape");
        try test_rig.waitScreen(browser, "enter open");
    }
    try watch.press(keyboard, "ctrl+b");
    try watch.press(keyboard, "q");
    try test_pointer.spinUntil(win, Prompted.reached);
    try testing.expectEqualStrings("Rename", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Rename", rowText(win, 0) orelse "(no row)");
    try rig.until(.{ .typed = .{ .win = win, .text = "old.txt" } });
    try keyboard.typeText("s");
    try rig.until(.{ .typed = .{ .win = win, .text = "old.txts" } });
    try keyboard.press("return");
    try test_rig.waitScreen(browser, "old.txts");
    try testing.expect(c.g_file_test(new_file.ptr, c.G_FILE_TEST_EXISTS) != 0);
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(win, struct {
        fn reached(w: *Window) bool {
            return !Bound.browsing(w) and !w.palette.open;
        }
    }.reached);
    const Answered = struct {
        rig: *test_rig.Rig,
        from: u64,
        fn reached(n: @This()) bool {
            return n.rig.sent("client.reply", n.from) > 0;
        }
    };
    const asked = rig.store.now();
    _ = host.callWith("client.action", .{ .action = rename, .origin = "palette", .session_id = s, .block_id = files }, .none);
    try test_pointer.spinUntil(Answered{ .rig = rig, .from = asked }, Answered.reached);
    try testing.expect(win.prompt == null);
    try testing.expect(!win.palette.open);
    try test_rig.cleanLoad(rig, init_lua);
}

test "Go to Anything opens on Blocks with the shown tab highlighted, Tab goes to Activity and Return shows its tab, and View Activity opens on Activity; the palette fades in at every open and goes at once, a box a pick opens comes at once, and with Animation Style off nothing fades" {
    const rig = try openKeys("");
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    const host = rig.host();
    var watch: Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();

    // Go to Anything: opens on Blocks, listing
    // with an empty query; Tab goes to Activity, keeping the palette, and
    // Return shows the working tab in place of the newer one shown. View
    // Activity opens on Activity, and Shift+Tab goes back.
    const busy = try rig.newSession();
    rig.write(busy, "printf '\\033]7501;state=working\\007'; cat\r");
    const Busy = struct {
        win: *Window,
        host: *store_mod.Host,
        session: api.SessionId,
        block: api.BlockId,
        fn tab(b: @This()) ?*const api.Window {
            return (b.host.view(b.session) orelse return null).windowOf(b.block);
        }
        fn working(b: @This()) bool {
            return status.tabStatus(b.host, b.tab() orelse return false).summary == .working;
        }
        fn shows(b: @This()) bool {
            const at = b.win.place.tab(b.host.view(b.session) orelse return false) orelse return false;
            return at.eql(b.tab().?.window_id.?);
        }
        fn left(b: @This()) bool {
            const now = b.win.place.session orelse return false;
            return !now.eql(b.session);
        }
        fn away(b: @This()) bool {
            return b.win.place.tab(b.host.view(b.session) orelse return false) != null and !b.shows();
        }
    };
    const busy_at: Busy = .{ .win = win, .host = host, .session = busy.pane.session, .block = busy.pane.block };
    try test_pointer.spinUntil(busy_at, Busy.working);
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(busy_at, Busy.away);
    try watch.press(keyboard, "ctrl+shift+alt+p");
    try testing.expect(win.palette.open and win.palette.opts.segment == 1 and win.palette.rows > 1);
    // It highlights the shown tab's row, the newer tab's, as Rex.app opens on
    // the shown row.
    try testing.expectEqual(tickedRow(win), win.palette.selected());
    try watch.press(keyboard, "tab");
    try testing.expect(win.palette.open and win.palette.opts.segment == 2);
    try testing.expect(busy_at.away());
    try watch.press(keyboard, "return");
    try test_pointer.spinUntil(busy_at, Busy.shows);
    try testing.expect(!win.palette.open);
    win.run(.{ .action = .view_activity });
    try testing.expect(win.palette.open and win.palette.opts.segment == 2);
    try watch.press(keyboard, "shift+tab");
    try testing.expect(win.palette.open and win.palette.opts.segment == 1);
    const add: *c.GtkWidget = c.gtk_widget_get_last_child(headingLine(win, 0).?).?;
    try pointer.click(add);
    try test_pointer.spinUntil(busy_at, Busy.left);
    try testing.expect(!win.palette.open);

    test_rig.animations(true);
    defer test_rig.animations(false);
    try rig.apply("[appearance]\nanimation = \"natural\"\n");
    win.run(.{ .action = .palette_toggle });
    try testing.expect(try test_rig.fadesIn(win.palette.root));
    try watch.press(keyboard, "escape");
    try testing.expect(c.gtk_widget_get_visible(win.palette.root) == 0);
    win.run(.{ .action = .palette_toggle });
    try testing.expect(try test_rig.fadesIn(win.palette.root));
    while (try test_rig.fadesIn(win.palette.root)) {}
    try keyboard.typeText("change session");
    try watch.press(keyboard, "return");
    const Listed = struct {
        fn reached(w: *Window) bool {
            return w.palette.open and !w.palette.opts.root;
        }
    };
    try test_pointer.spinUntil(win, Listed.reached);
    try testing.expect(!try test_rig.fadesIn(win.palette.root));
    win.palette.close();
    try rig.apply("[appearance]\nanimation = \"off\"\n");
    win.run(.{ .action = .palette_toggle });
    try testing.expect(!try test_rig.fadesIn(win.palette.root));
}

test "Ctrl+Return on a palette command, in a palette left open while init.lua is loaded again, records a shortcut, held in the recorder and written to shortcuts.json, rex answering the overrides with it and the old chord going; a refused key, a click outside on a pane or a tab's row, a press on a toast, which leaves the recorder open, and Backspace; Change Shortcut's list; and with two servers, only the one that binds Ctrl+Shift+U is sent its removal and the other reports no problem" {
    const rig = try openKeys("");
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    const host = rig.host();
    var watch: Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();

    // Change Shortcut…: Ctrl+Return on a command opens the
    // recorder with its chord; a key it can't spell is refused and a bare
    // modifier waits; Ctrl+Shift+Alt+J is written to shortcuts.json and sent
    // to rex as overrides, which puts Toggle Sidebar there alone; a click
    // outside writes nothing; Backspace clears; the list shows the actions
    // by category with their chords, a row per Go to Tab number.
    const dir = win.config_dir orelse return error.TestNoConfigDir;
    const shortcuts_path = try std.fmt.allocPrintSentinel(a, "{s}/shortcuts.json", .{dir}, 0);
    defer _ = c.g_remove(shortcuts_path.ptr);
    const Keyed = struct {
        win: *Window,
        action: []const u8,
        source: []const u8 = "",
        chords: []const u8,
        fn reached(k: @This()) bool {
            k.win.refresh();
            var buf: [48]u8 = undefined;
            if (!std.mem.eql(u8, k.win.keymap.chordOf(k.action, &buf), k.chords)) return false;
            if (k.source.len == 0) return true;
            for (k.win.keymap.bindings) |b| if (std.mem.eql(u8, b.action, k.action) and std.mem.eql(u8, b.source, k.source)) return true;
            return false;
        }
    };
    const other = try rig.second();
    // Two servers, only one binding Toggle Sidebar from init.lua (the launcher's second rex
    // takes no reload, which rex accepts over its local socket alone): a recorded shortcut is
    // judged against each host's own keymap, so the other is not asked to remove a key it
    // never bound, and has no problem to report.
    const init_lua = try test_rig.initLuaOf(rig, a);
    defer test_rig.writeFile(init_lua, "") catch {};
    const clicked = try rig.newSession();
    try test_rig.writeFile(init_lua, "rex.bind(\"ctrl+shift+u\", \"client.sidebar.toggle\")\n");
    rig.views_held = true;
    _ = host.callWith("server.config_reload", api.NoArgs{}, .none);
    win.run(.{ .action = .palette_toggle });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "toggle sidebar");
    const Listed = struct {
        host: *store_mod.Host,
        action: []const u8,
        source: []const u8,
        fn reached(b: @This()) bool {
            var km = keymap.Keymap.parse(testing.allocator, b.host.keymap_text) catch return false;
            defer km.deinit();
            for (km.bindings) |held| if (std.mem.eql(u8, held.action, b.action) and std.mem.startsWith(u8, held.source, b.source)) return true;
            return false;
        }
    };
    try rig.landInOneRefresh(Listed{ .host = host, .action = "client.sidebar.toggle", .source = "init.lua" }, Listed.reached);
    try testing.expect(win.palette.open);
    try testing.expect(!Listed.reached(.{ .host = other, .action = "client.sidebar.toggle", .source = "init.lua" }));

    try test_pointer.spinUntil(Keyed{ .win = win, .action = "client.sidebar.toggle", .chords = "Ctrl+Shift+U" }, Keyed.reached);
    try watch.press(keyboard, "ctrl+return");
    try testing.expectEqualStrings("Toggle Sidebar", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Press a shortcut for Toggle Sidebar", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    try testing.expectEqualStrings("Ctrl+Shift+U, Ctrl+Shift+/", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try watch.press(keyboard, "ctrl");
    try testing.expectEqualStrings("Ctrl+Shift+U, Ctrl+Shift+/", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try watch.press(keyboard, "a");
    try testing.expect(win.palette.open);
    try testing.expectEqualStrings(shortcuts.refused, std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try testing.expectEqualStrings("", std.mem.span(c.gtk_editable_get_text(@ptrCast(win.palette.entry))));
    try testing.expect(c.gtk_editable_get_editable(@ptrCast(win.palette.entry)) != 0);
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "pasted");
    try testing.expectEqualStrings("", std.mem.span(c.gtk_editable_get_text(@ptrCast(win.palette.entry))));
    try testing.expect(!rig.writing(shortcuts_path) and c.g_file_test(shortcuts_path.ptr, c.G_FILE_TEST_EXISTS) == 0);
    // Ctrl+Shift+Alt+J is recorded, though the palette's own chord is
    // bound: the recorder takes it, and the held key's repeats go nowhere.
    const toggles = watch.toggles;
    try keyboard.hold("ctrl+shift+alt+j");
    errdefer keyboard.lift("ctrl+shift+alt+j") catch {};
    try watch.hear(test_keyboard.code("j") + 8, 1);
    try testing.expect(!win.palette.open);
    try rig.until(.saved);
    const saved = try std.Io.Dir.cwd().readFileAlloc(os.io(), shortcuts_path, a, .limited(1 << 16));
    try testing.expect(std.mem.indexOf(u8, saved, "\"key\": \"ctrl+alt+shift+j\"") != null and std.mem.indexOf(u8, saved, "\"action\": \"client.sidebar.toggle\"") != null);
    // rex answers with the layer: the toggle is on the new key alone, so the
    // old chord toggles nothing and the new one toggles once.
    try test_pointer.spinUntil(Keyed{ .win = win, .action = "client.sidebar.toggle", .source = "shortcuts", .chords = "Ctrl+Shift+Alt+J" }, Keyed.reached);
    // The other server is sent the layer its own keymap makes: Toggle Sidebar is on the new key
    // there too, its other bindings stay, and it reports no problem for the removal of the
    // Ctrl+Shift+U it never bound.
    try test_pointer.spinUntil(Listed{ .host = other, .action = "client.sidebar.toggle", .source = "shortcuts" }, Listed.reached);
    {
        var km2 = try keymap.Keymap.parse(testing.allocator, other.keymap_text);
        defer km2.deinit();
        var buf2: [48]u8 = undefined;
        try testing.expectEqualStrings("Ctrl+Shift+Alt+J", km2.chordOf("client.sidebar.toggle", &buf2));
        try testing.expectEqualStrings("Ctrl+Shift+T", km2.chordOf("client.tab.new", &buf2));
        try testing.expectEqual(@as(usize, 0), keymap.problemsOf(a, other.keymap_text).diagnostics.len);
        try testing.expectEqual(@as(usize, 0), keymap.problemsOf(a, host.keymap_text).diagnostics.len);
        try testing.expect(test_rig.toastOf(win, .config_problems) == null);
    }
    // The key is still held: its repeats, which arrive after rex's answer
    // has bound it, don't run the toggle.
    try watch.hear(test_keyboard.code("j") + 8, 2);
    try keyboard.lift("ctrl+shift+alt+j");
    try testing.expectEqual(toggles, watch.toggles);
    try watch.press(keyboard, "ctrl+shift+/");
    try testing.expectEqual(toggles, watch.toggles);
    try watch.press(keyboard, "ctrl+shift+alt+j");
    try testing.expectEqual(toggles + 1, watch.toggles);

    try watch.press(keyboard, "ctrl+shift+alt+j");
    try testing.expectEqual(toggles + 2, watch.toggles);
    const shown_tab = win.place.tab(host.view(clicked.pane.session).?).?;
    for ([_]*c.GtkWidget{ clicked.area, win.sidebar.cells.get(popover_test.tabKey(shown_tab)).?.row }) |outside| {
        win.run(.{ .action = .palette_toggle });
        c.gtk_editable_set_text(@ptrCast(win.palette.entry), "toggle sidebar");
        try watch.press(keyboard, "ctrl+return");
        try testing.expectEqualStrings("Ctrl+Shift+Alt+J", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
        win.toasts.show(transfers.block_id_copied);
        try test_rig.clickButton(pointer, test_rig.find(win.toasts.rowOf(.block_id_copied).?.root, .{ .class = "nom-toast-close" }).?);
        try rig.until(.{ .toast = .{ .win = win, .key = .block_id_copied, .present = false } });
        try testing.expect(win.palette.asking == .record);
        try pointer.click(outside);
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        try testing.expect(win.palette.asking != .record and !rig.writing(shortcuts_path));
        try testing.expectEqualStrings(saved, try std.Io.Dir.cwd().readFileAlloc(os.io(), shortcuts_path, a, .limited(1 << 16)));
    }

    // Backspace clears it: the binding goes, and the removals stay.
    win.run(.{ .action = .palette_toggle });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "toggle sidebar");
    try watch.press(keyboard, "ctrl+return");
    try testing.expectEqualStrings("Ctrl+Shift+Alt+J", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try watch.press(keyboard, "backspace");
    try testing.expect(!win.palette.open);
    try test_pointer.spinUntil(Keyed{ .win = win, .action = "client.sidebar.toggle", .chords = "" }, Keyed.reached);
    try testing.expect(win.shortcuts.entries.len == 1 and win.shortcuts.entries[0].key == null);

    // A write that fails puts back what the file holds, and sends it to
    // the hosts: Reset All goes out at once, and comes back.
    try rig.until(.saved);
    try testing.expectEqual(@as(c_int, 0), c.chmod(shortcuts_path.ptr, 0o400));
    win.resetShortcuts();
    try testing.expect(win.shortcuts.entries.len == 0 and rig.store.recorded.len == 0);
    try rig.until(.saved);
    try testing.expectEqualStrings("Couldn't save the shortcut", (test_rig.toastOf(win, .config_save) orelse return error.TestNoSaveToast).title);
    try testing.expect(win.shortcuts.entries.len == 1 and win.shortcuts.entries[0].key == null);
    try testing.expect(rig.store.recorded.ptr == win.shortcuts.entries.ptr and rig.store.recorded.len == 1);
    try testing.expectEqual(@as(c_int, 0), c.chmod(shortcuts_path.ptr, 0o644));

    // Change Shortcut…: the actions by category, each with its chords or
    // None, and a row for each Go to Tab number; a pick opens its recorder.
    win.run(.{ .action = .shortcuts_edit });
    try testing.expectEqualStrings("Change Shortcut", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqualStrings("Search actions\u{2026}", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    try testing.expect(c.gtk_list_box_row_get_header(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 0)) != null);
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "go to tab 3");
    try testing.expectEqualStrings("Go to Tab 3", rowText(win, 0) orelse "(no row)");
    try watch.press(keyboard, "return");
    try testing.expectEqualStrings("Alt+3", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.note))));
    try watch.press(keyboard, "escape");
    try testing.expect(!win.palette.open);
    try testing.expect(win.shortcuts.entries.len == 1 and win.shortcuts.entries[0].key == null);

    try test_rig.cleanLoad(rig, init_lua);
}
