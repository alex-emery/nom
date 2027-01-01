//! The popovers' window tests on the launcher's throwaway rex: the close x on a hovered tab row closes a tab with no program status at once and asks first, beside the row, for a blocked one; a close from the row of a session never shown can be undone, Undo Close goes to the newest close's host, and on to the next when rex has none left there, and a close whose attach fails says so; closing a session's last tab or pane ends it, and one another client emptied stays; exit typed in the last tab ends the session, and the session shown before it shows; Close Session asks beside its heading, and Close Other Tabs beside the shown tab's; Close Tab asks over the pane while the tab's row is scrolled out of view; Close Other Tabs and Close Other Panes keep the shown tab and the focused pane; Close Pane's chord asks over a pane whose program just finished; Escape keeps and gives the keys back, → shows and Enter closes; a close another client performs never asks, and one naming an unfocused pane closes that pane; a session heading's ⊕ and chevron open a tab in it and fold it, never activating the row; a tab row's menu, its items pressed by the real pointer and each with its icon, mutes, marks unread and moves the tab, a heading's moves the session, a click or Return on a heading folds and unfolds its tabs and shows no session, and the palette's collapse, mute and New Session on Host… act; the hover card opens after its delay with the tab's panes and records, moves at once to the next row, takes no keys, and a question, a wheel, a press or a key dismisses it; on a pane's title it opens under the title, or above it at the screen's bottom, with that pane alone, and closes with its pane.
const std = @import("std");
const c = @import("gobject.zig").c;
const os = @import("../os.zig");
const api = @import("../rex/api.zig");
const store_mod = @import("../desk/store.zig");
const rows = @import("../desk/rows.zig");
const close = @import("../desk/close.zig");
const actions = @import("../desk/actions.zig");
const desk_audio = @import("../desk/audio.zig");
const status = @import("../desk/status.zig");
const test_pointer = @import("test_pointer.zig");
const test_rig = @import("test_rig.zig");
const colourOf = @import("toast_display_test.zig").colourOf;
const Watch = @import("keys_display_test.zig").Watch;
const test_keyboard = @import("test_keyboard.zig");
const holdsKeyboard = @import("connection_display_test.zig").holdsKeyboard;
const Rig = test_rig.Rig;
const Block = test_rig.Block;
const Window = @import("window.zig").Window;

const testing = std.testing;

fn type_(rig: *Rig, b: Block, line: []const u8) void {
    _ = rig.host().blockCall("com.superlogical.terminal.write", b.session, b.block, .{ .data = line }, .none);
}

const StatusIs = struct {
    host: *store_mod.Host,
    block: api.BlockId,
    want: store_mod.Facts.State,
    fn reached(s: StatusIs) bool {
        return status.summary(s.host.factsOf(s.block)) == s.want;
    }
};

const TabGone = struct {
    rig: *Rig,
    b: Block,
    fn reached(s: TabGone) bool {
        const v = s.rig.host().view(s.b.session) orelse return true;
        return v.window(s.b.tab) == null;
    }
};

pub const PaneGone = struct {
    rig: *Rig,
    b: Block,
    pub fn reached(s: PaneGone) bool {
        const v = s.rig.host().view(s.b.session) orelse return true;
        return v.windowOf(s.b.block) == null;
    }
};

/// The question has closed, and the compositor has GTK's word of it: the
/// next key or motion goes to the window, not to the gone popup.
fn closedAsk(rig: *Rig) !void {
    const win = rig.win.?;
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    c.gdk_display_sync(c.gtk_widget_get_display(win.window));
}

fn asksBeside(rig: *Rig, action: actions.Action, subject: close.Subject, key: rows.Key) !void {
    const win = rig.win.?;
    win.run(.{ .action = action });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    const parts = Parts.of(win);
    try testing.expectEqualStrings(close.title(subject), parts.title);
    try testing.expectEqualStrings(close.button(subject), parts.close);
    const row = try test_rig.boundsIn(win.sidebar.cells.get(key).?.row, win.popovers.parent);
    try testing.expectEqual(@as(c_int, @intFromFloat(row.origin.y)), pointsAt(win).y);
    try rig.keyboard().press("escape");
    try closedAsk(rig);
}

const Parts = struct {
    title: []const u8,
    line: []const u8,
    why: *c.GtkWidget,
    show: ?*c.GtkWidget,
    close: []const u8,

    fn of(win: *Window) Parts {
        const box = c.gtk_popover_get_child(@ptrCast(win.popovers.ask)).?;
        const head = c.gtk_widget_get_first_child(box).?;
        const why = c.gtk_widget_get_next_sibling(head).?;
        const buttons = c.gtk_widget_get_next_sibling(why).?;
        const icon = c.gtk_widget_get_first_child(why).?;
        const text = c.gtk_widget_get_next_sibling(icon).?;
        return .{
            .title = std.mem.span(c.gtk_label_get_text(@ptrCast(head))),
            .line = std.mem.span(c.gtk_label_get_text(@ptrCast(text))),
            .why = why,
            .show = c.gtk_widget_get_next_sibling(text),
            .close = std.mem.span(c.gtk_button_get_label(@ptrCast(c.gtk_widget_get_last_child(buttons).?))),
        };
    }
};

pub fn tabKey(tab: api.WindowId) rows.Key {
    return .{ .kind = .tab, .id = tab.uuid };
}

fn itemKey(pane: api.BlockId) rows.Key {
    return .{ .kind = .item, .id = pane.uuid };
}

/// Scrolls `row`'s list until the row shows whole: in a list longer than
/// its view, as a long submenu or a test's many sessions, it can sit below
/// the fold.
pub fn intoView(row: *c.GtkWidget) !void {
    // A row the list just made is laid out on the next frame.
    try test_pointer.spinUntil(row, test_rig.laid);
    const scroller = c.gtk_widget_get_ancestor(row, c.gtk_scrolled_window_get_type()) orelse return error.TestNoScroller;
    const adj = c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroller)).?;
    if (test_rig.inScrollView(row)) return;
    const b = try test_rig.boundsIn(row, scroller);
    c.gtk_adjustment_set_value(adj, c.gtk_adjustment_get_value(adj) + b.origin.y);
    try test_pointer.spinUntil(row, test_rig.inScrollView);
}

/// Scrolls the row's list to its top and waits until the row lies wholly
/// below the view: scrolled out of it, yet still mapped.
fn outOfView(row: *c.GtkWidget) !void {
    const scroller = c.gtk_widget_get_ancestor(row, c.gtk_scrolled_window_get_type()) orelse return error.TestNoScroller;
    c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroller)).?, 0);
    const Below = struct {
        row: *c.GtkWidget,
        scroller: *c.GtkWidget,
        fn reached(s: @This()) bool {
            const b = test_rig.boundsIn(s.row, s.scroller) catch return false;
            return b.origin.y >= @as(f32, @floatFromInt(c.gtk_widget_get_height(s.scroller)));
        }
    };
    try test_pointer.spinUntil(Below{ .row = row, .scroller = scroller }, Below.reached);
}

/// Hovers the tab's row, which shows its x at once, and presses the x
/// with the real pointer.
pub fn pressX(rig: *Rig, pointer: test_pointer.Pointer, tab: api.WindowId) !void {
    const win = rig.win.?;
    const cell = test_rig.cellOf(win, tabKey(tab)) orelse return error.TestNoRow;
    try intoView(cell.row);
    try pointer.hover(cell.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(tab), .want = "close" }, EndIs.reached);
    try pointer.click(c.gtk_stack_get_child_by_name(@ptrCast(cell.stack), "close").?);
}

/// Saves the private compositor's output, the open question on the
/// window, as a PNG under GUI_CAPTURE_DIR, when set: for the eye only, never
/// asserted. grim captures what the compositor shows, the question's own
/// surface included.
fn capture(win: *Window, name: []const u8) !void {
    const dir = os.getenv("GUI_CAPTURE_DIR") orelse return;
    var path_buf: [1024]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ std.mem.span(dir), name }, 0);
    // Every frame drawn and committed before the compositor reads them.
    c.gdk_display_sync(c.gtk_widget_get_display(win.window));
    const argv = [_:null]?[*:0]const u8{ "grim", path.ptr, null };
    var status_code: c_int = 0;
    var err: ?*c.GError = null;
    if (c.g_spawn_sync(null, @ptrCast(@constCast(&argv)), null, c.G_SPAWN_SEARCH_PATH, null, null, null, null, &status_code, &err) == 0) {
        if (err) |held| c.g_error_free(held);
        return error.TestCaptureSpawn;
    }
    if (status_code != 0) return error.TestCaptureFailed;
}

fn pointsAt(win: *Window) c.GdkRectangle {
    var rect: c.GdkRectangle = undefined;
    _ = c.gtk_popover_get_pointing_to(@ptrCast(win.popovers.ask), &rect);
    return rect;
}

fn expectAskedOver(win: *Window, block: api.BlockId) !void {
    const frame = try test_rig.boundsIn(win.tabs.frames.get(block).?.root, win.popovers.parent);
    const points = pointsAt(win);
    try testing.expectApproxEqAbs(frame.origin.x + frame.size.width * 0.5, @as(f32, @floatFromInt(points.x)), 1);
    try testing.expectApproxEqAbs(frame.origin.y + frame.size.height * 0.3, @as(f32, @floatFromInt(points.y)), 1);
}

test "the close x on a hovered tab row closes a tab with no program status at once, which Undo Close brings back, and asks beside the row for a blocked one: Escape keeps it, → shows it, Enter closes it, and the row is never activated, nor by the session heading's ⊕ and chevron, which open a tab in the session and fold its tabs; Close Session asks beside its heading, Close Other Tabs beside the shown tab's row, and a close another client performs never asks; Close Other Tabs and Close Other Panes keep the shown tab and the focused pane, and Close from another client naming an unfocused pane closes that pane; Close Tab on a tab whose row is scrolled out of view asks over its pane" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const first = try Block.of(rig, try rig.newSession());
    const second = try rig.newTab(first, &.{});
    const third = try rig.newTab(first, &.{second});
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    var activations: test_rig.Activations = .{};
    activations.watch(win.sidebar.list);

    try rig.apply("[closing]\ntime-limit = \"off\"\n");
    const spare = try rig.newTab(first, &.{ second, third });
    try pressX(rig, pointer, spare.tab);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = spare }, TabGone.reached);
    win.run(.{ .action = .undo_close });
    _ = try rig.expectToast(.undo_end, "End of undo history", "");
    try testing.expect((TabGone{ .rig = rig, .b = spare }).reached());
    win.toasts.dismiss(.undo_end);
    try rig.apply("[closing]\nconfirm = \"always\"\n");
    try pressX(rig, pointer, second.tab);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    const bare = Parts.of(win);
    try testing.expectEqualStrings(close.title(.tab), bare.title);
    try testing.expectEqualStrings(close.button(.tab), bare.close);
    try testing.expect(c.gtk_widget_get_visible(bare.why) == 0);
    try capture(win, "close-question-always.png");
    try keyboard.press("escape");
    try closedAsk(rig);
    try rig.apply("");

    try pressFold(rig, pointer, sessionKey(first.session), false);
    const fourth = try rig.tabAppears(first, &.{ second, third });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = fourth.session, .tab = fourth.tab }, ShownOn.reached);
    try pressX(rig, pointer, fourth.tab);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = fourth }, TabGone.reached);
    win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = fourth.session, .tab = fourth.tab }, ShownOn.reached);
    try pressX(rig, pointer, fourth.tab);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = fourth }, TabGone.reached);
    try pressFold(rig, pointer, sessionKey(first.session), true);
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(first.tab), .want = false }, Listed.reached);
    try pressFold(rig, pointer, sessionKey(first.session), true);
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(first.tab), .want = true }, Listed.reached);

    // A blocked program in the first tab, kept in the foreground by cat:
    // its record lasts until the program ends.
    // The third is blocked too, for the close another client performs.
    for ([_]Block{ first, third }) |b| {
        type_(rig, b, "printf '\\033]7501;state=blocked\\007'; cat\r");
        try test_pointer.spinUntil(StatusIs{ .host = rig.host(), .block = b.block, .want = .blocked }, StatusIs.reached);
    }

    try pressX(rig, pointer, first.tab);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    const parts = Parts.of(win);
    try testing.expectEqualStrings(close.title(.tab), parts.title);
    try testing.expect(std.mem.endsWith(u8, parts.line, " is waiting on a response"));
    try testing.expectEqualStrings(close.button(.tab), parts.close);
    const row = try test_rig.boundsIn(win.sidebar.cells.get(tabKey(first.tab)).?.row, win.popovers.parent);
    const points = pointsAt(win);
    try testing.expectEqual(@as(c_int, @intFromFloat(row.origin.y)), points.y);
    // It points at the row's right end, where the x is.
    try testing.expectEqual(@as(c_int, @intFromFloat(row.origin.x + row.size.width - row.size.height)), points.x);
    try testing.expectEqual(@as(c.GtkPositionType, c.GTK_POS_BOTTOM), c.gtk_popover_get_position(@ptrCast(win.popovers.ask)));
    try capture(win, "close-question-tab-row.png");

    try keyboard.press("escape");
    try closedAsk(rig);

    try pressX(rig, pointer, first.tab);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try pointer.click(Parts.of(win).show.?);
    try closedAsk(rig);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = first.session, .tab = first.tab }, ShownOn.reached);

    try asksBeside(rig, .session_close, .session, sessionKey(first.session));

    // Close Other Tabs asks too, beside the shown tab's row: the third
    // tab's program is waiting. Escape closes neither of the others.
    try asksBeside(rig, .tab_close_others, .other_tabs, tabKey(first.tab));
    c.gtk_toggle_button_set_active(@ptrCast(win.sidebar.activity), 1);
    try test_pointer.spinUntil(win.sidebar.cells.get(itemKey(first.block)).?.row, test_rig.laid);
    try asksBeside(rig, .tab_close, .tab, itemKey(first.block));
    c.gtk_toggle_button_set_active(@ptrCast(win.sidebar.activity), 0);

    try rig.apply(above);
    const waiting_tab = win.bar.cells.get(tabKey(first.tab)).?;
    try pointer.hover(waiting_tab.row);
    try test_pointer.spinUntil(waiting_tab.end.close, test_rig.laid);
    const cross = try test_rig.boundsIn(waiting_tab.end.close, win.popovers.parent);
    const pill = try test_rig.boundsIn(waiting_tab.row, win.popovers.parent);
    try pressX(rig, pointer, first.tab);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try testing.expectApproxEqAbs(cross.origin.x + cross.size.width / 2, @as(f32, @floatFromInt(pointsAt(win).x)), 1);
    try testing.expectApproxEqAbs(pill.origin.y + pill.size.height, @as(f32, @floatFromInt(pointsAt(win).y)), 1);
    try testing.expect(c.gtk_popover_get_has_arrow(@ptrCast(win.popovers.ask)) != 0);
    try capture(win, "close-question-tab-above.png");
    try keyboard.press("escape");
    try closedAsk(rig);
    win.run(.{ .action = .session_close });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try testing.expectEqual(@as(c_int, @intFromFloat((try test_rig.boundsIn(win.bar.session, win.popovers.parent)).origin.x)), pointsAt(win).x);
    try keyboard.press("escape");
    try closedAsk(rig);
    try pressX(rig, pointer, second.tab);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = second }, TabGone.reached);
    try rig.apply("");

    try pressX(rig, pointer, first.tab);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try keyboard.press("return");
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = first }, TabGone.reached);
    try testing.expectEqual(@as(u32, 0), activations.count);

    // A close another client performs never asks: nobody at the window can
    // answer it. The question would open inside the call. Close Other Tabs
    // from a fifth tab closes the blocked third and keeps the fifth.
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = third.session, .tab = third.tab }, ShownOn.reached);
    const fifth = try rig.newTab(third, &.{});
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = fifth.session, .tab = fifth.tab }, ShownOn.reached);
    win.run(.{ .action = .tab_close_others, .remote = true });
    try testing.expect(c.gtk_widget_get_visible(win.popovers.ask) == 0);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = third }, TabGone.reached);
    try testing.expect(!(TabGone{ .rig = rig, .b = fifth }).reached());

    // Close Other Panes beside a split: no program status, so it closes the
    // fifth's first pane at once and keeps the split.
    win.run(.{ .action = .split_right });
    const split = try rig.tabAppears(fifth, &.{});
    win.run(.{ .action = .close_others });
    try testing.expect(c.gtk_widget_get_visible(win.popovers.ask) == 0);
    try test_pointer.spinUntil(PaneGone{ .rig = rig, .b = fifth }, PaneGone.reached);
    try testing.expect(!(PaneGone{ .rig = rig, .b = split }).reached());

    win.run(.{ .action = .split_right });
    const focused = try rig.tabAppears(fifth, &.{split});
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    try other.call("client.perform", .{ .client_id = rig.host().client_id.?, .action = "client.close", .session_id = split.session, .block_id = split.block });
    try test_pointer.spinUntil(PaneGone{ .rig = rig, .b = split }, PaneGone.reached);
    try testing.expect(!(PaneGone{ .rig = rig, .b = focused }).reached());

    // Close Tab on a blocked tab whose row is scrolled out of the sidebar's
    // view asks over its pane, as while the sidebar is hidden: tabs
    // follow until the newest one's row lies below the view at the list's
    // top.
    var added: [32]Block = undefined;
    var n: usize = 0;
    while (true) : (n += 1) {
        if (n == added.len) return error.TestListNeverScrolls;
        added[n] = try rig.newTab(focused, added[0..n]);
        try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(added[n].tab), .want = true }, Listed.reached);
        const newest = win.sidebar.cells.get(tabKey(added[n].tab)).?.row;
        try test_pointer.spinUntil(newest, test_rig.laid);
        const scroller = c.gtk_widget_get_ancestor(newest, c.gtk_scrolled_window_get_type()) orelse return error.TestNoScroller;
        const in_list = try test_rig.boundsIn(newest, win.sidebar.list);
        if (in_list.origin.y >= @as(f32, @floatFromInt(c.gtk_widget_get_height(scroller)))) break;
    }
    const hidden = added[n];
    type_(rig, hidden, "printf '\\033]7501;state=blocked\\007'; cat\r");
    try test_pointer.spinUntil(StatusIs{ .host = rig.host(), .block = hidden.block, .want = .blocked }, StatusIs.reached);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    try outOfView(win.sidebar.cells.get(tabKey(hidden.tab)).?.row);
    win.run(.{ .action = .tab_close });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try expectAskedOver(win, hidden.block);
    try keyboard.press("escape");
    try closedAsk(rig);

    try rig.apply(above);
    try test_pointer.spinUntil(win, tabsScroll);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    try testing.expectEqual(@as(c_int, 120), c.gtk_widget_get_width(test_rig.shownTabRow(win).?));
    try pointer.moveOnto(test_rig.shownTabRow(win).?);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(hidden.tab), .want = "close" }, EndIs.reached);
    const ends_at = tabsAt(win);
    try pointer.wheel(-1);
    try test_pointer.spinUntil(ScrolledTo{ .win = win, .want = ends_at - 120 }, ScrolledTo.reached);
    c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(win.bar.scroll)), 0);
    try test_rig.framesPainted(win.bar.scroll);
    win.run(.{ .action = .tab_close });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try expectAskedOver(win, hidden.block);
    try keyboard.press("escape");
    try closedAsk(rig);
    try rig.apply("");

    // Host two's Close Session question is open, rex drops host two and puts
    // it back before the answer: Close closes no session on the host put
    // back, even at the freed host's address.
    const h2 = try rig.second();
    const s2 = try rig.sessionOn(h2, "nom-two");
    try rig.showDrawn(h2, s2);
    const b2 = rig.findPane(s2, null, false).?.pane.block;
    _ = h2.blockCall("com.superlogical.terminal.write", s2, b2, .{ .data = "printf '\\033]7501;state=blocked\\007'; cat\r" }, .none);
    try test_pointer.spinUntil(StatusIs{ .host = h2, .block = b2, .want = .blocked }, StatusIs.reached);
    win.run(.{ .action = .session_close });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    const back = try rig.dropAndPutBack(h2);
    win.showSession(back, s2);
    try test_pointer.spinUntil(SessionHeld{ .h = back, .s = s2 }, SessionHeld.reached);
    // The answer arrives: Close is pressed, shown or not.
    const from = rig.store.now();
    try answerClose(rig);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", from));

    const beside = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX2"));
    defer beside.close();
    const s3 = try rig.sessionOn(back, "nom-three");
    try test_pointer.spinUntil(SessionHeld{ .h = back, .s = s3 }, SessionHeld.reached);
    const far = back.view(s3).?.windowList()[0].window_id.?;
    win.showSession(rig.host(), focused.session);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = added[n].session, .tab = added[n].tab }, ShownOn.reached);
    try pressX(rig, pointer, added[0].tab);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = added[0] }, TabGone.reached);
    const unshown_from = rig.store.now();
    try pressX(rig, pointer, far);
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(s3), .want = false }, Listed.reached);
    try testing.expectEqual(@as(?api.SessionId, focused.session), win.place.session);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.own_block", unshown_from));
    try win.closed_on.append(win.alloc, .{ .host = back.handle, .at_ns = rig.store.now() });
    const undo_from = rig.store.now();
    win.run(.{ .action = .undo_close });
    win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = focused.session, .tab = added[0].tab }, ShownOn.reached);
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(s3), .want = true }, Listed.reached);
    try testing.expectEqual(@as(usize, 2), test_rig.records(back, .call, "client.undo_close", undo_from));
    try testing.expectEqual(@as(usize, 1), rig.sent("client.undo_close", undo_from));
    try testing.expectEqual(@as(usize, 0), win.toasts.queue.items.items.len);

    const s5 = try rig.sessionOn(back, "nom-five");
    try rig.showDrawn(back, s5);
    win.showSession(back, s3);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = back, .s = s3, .tab = far }, ShownOn.reached);
    try makeAudioBlocks(beside, back, s3);
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(PanesIn{ .h = back, .s = s3, .want = 2 }, PanesIn.reached);
    win.run(.{ .action = .close });
    try test_pointer.spinUntil(PanesIn{ .h = back, .s = s3, .want = 1 }, PanesIn.reached);
    win.run(.{ .action = .close });
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(s3), .want = false }, Listed.reached);
    try testing.expectEqual(@as(?api.SessionId, s5), win.place.session);
    win.run(.{ .action = .undo_close });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = back, .s = s3, .tab = far }, ShownOn.reached);
    try rig.showDrawn(back, s5);
    try makeAudioBlocks(beside, back, s5);
    try keyboard.typeText("exit");
    try keyboard.press("return");
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(s5), .want = false }, Listed.reached);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = back, .s = s3, .tab = far }, ShownOn.reached);
    const written = try rig.sessionOn(back, "nom-written");
    try rig.showDrawn(back, written);
    const written_from = rig.store.now();
    try beside.call("com.superlogical.terminal.write", .{ .session_id = written, .block_id = rig.findPane(written, null, false).?.pane.block, .args = .{ .data = "exit\r" } });
    try test_pointer.spinUntil(Emptied{ .h = back, .s = written }, Emptied.reached);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", written_from));
    try beside.call("session.destroy", .{ .session_id = written });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = back, .s = s3, .tab = far }, ShownOn.reached);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    try test_rig.framesPainted(win.window);
    win.showSession(rig.host(), focused.session);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);

    const emptied = try rig.sessionOn(back, "nom-emptied");
    try test_pointer.spinUntil(SessionHeld{ .h = back, .s = emptied }, SessionHeld.reached);
    const theirs = back.view(emptied).?.windowList()[0].window_id.?;
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(theirs), .want = true }, Listed.reached);
    const emptied_from = rig.store.now();
    try win.attention.unread.put(win.alloc, .{ .host = back.key.?, .window = theirs }, {});
    try pressX(rig, pointer, theirs);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    rig.views_held = true;
    try beside.call("session.close_window", .{ .session_id = emptied, .window_id = theirs });
    try answerClose(rig);
    try testing.expect(closeWaits(win));
    rig.landViews();
    try test_pointer.spinUntil(win, closeAnswered);
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(theirs), .want = false }, Listed.reached);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", emptied_from));

    const grown = try rig.sessionOn(back, "nom-grown");
    try test_pointer.spinUntil(SessionHeld{ .h = back, .s = grown }, SessionHeld.reached);
    var closed_tab = back.view(grown).?.windowList()[0].window_id.?;
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(closed_tab), .want = true }, Listed.reached);
    const grown_from = rig.store.now();
    rig.views_held = true;
    try beside.call("session.new_window", .{ .session_id = grown, .layout = .{ .block = .{ .flavor = api.shell_flavor } } });
    try pressX(rig, pointer, closed_tab);
    try test_pointer.spinUntil(win, closeWaits);
    try test_pointer.spinUntilTimed(test_rig.AnswerIn{ .h = back, .method = "session.attach" }, test_rig.AnswerIn.reached);
    rig.landViews();
    try test_pointer.spinUntil(OneTabBut{ .h = back, .s = grown, .closed = closed_tab }, OneTabBut.reached);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", grown_from));
    try rig.showDrawn(back, grown);
    closed_tab = win.place.tab(back.view(grown).?).?;
    rig.views_held = true;
    try beside.call("session.new_window", .{ .session_id = grown, .layout = .{ .block = .{ .flavor = api.shell_flavor } } });
    rig.landViews();
    try test_pointer.spinUntil(ViewBehind{ .h = back, .s = grown }, ViewBehind.reached);
    win.run(.{ .action = .tab_close });
    try test_pointer.spinUntil(OneTabBut{ .h = back, .s = grown, .closed = closed_tab }, OneTabBut.reached);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", grown_from));

    const s4 = try rig.sessionOn(back, "nom-four");
    try test_pointer.spinUntil(SessionHeld{ .h = back, .s = s4 }, SessionHeld.reached);
    const ended = back.view(s4).?.windowList()[0].window_id.?;
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(ended), .want = true }, Listed.reached);
    rig.views_held = true;
    try beside.call("session.destroy", .{ .session_id = s4 });
    try pressX(rig, pointer, ended);
    try test_pointer.spinUntil(win, closeWaits);
    rig.landViews();
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .call_failed = .tab_close } } });
    win.run(.{ .action = .notice_dismiss });
    try test_rig.framesPainted(win.window);

    const s6 = try rig.sessionOn(back, "nom-six");
    try rig.showDrawn(back, s6);
    rig.views_held = true;
    try beside.call("session.destroy", .{ .session_id = s6 });
    win.run(.{ .action = .tab_close });
    rig.landViews();
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .call_failed = .tab_close } } });
    win.run(.{ .action = .notice_dismiss });
    win.showSession(rig.host(), focused.session);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    try test_rig.framesPainted(win.window);

    rig.views_held = true;
    const refused_from = rig.store.now();
    try pressX(rig, pointer, far);
    try test_pointer.spinUntil(win, closeWaits);
    for (win.waits.keys(), win.waits.values()) |owner, w| if (w == .closing) {
        try back.outcomes.append(rig.store.alloc, .{ .owner = owner, .id = 0, .result = .{ .failed = try rig.store.alloc.dupe(u8, "refused") } });
    };
    rig.landViews();
    try test_pointer.spinUntil(win, closeAnswered);
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.destroy", refused_from));

    rig.views_held = true;
    try pressX(rig, pointer, far);
    try test_pointer.spinUntil(win, closeWaits);
    try rig.store.disconnect(back);
    rig.landViews();
    _ = try rig.expectToast(.{ .call_failed = .tab_close }, "The tab could not be closed.", "The connection to the host dropped.");
}

fn tabsAt(win: *Window) f64 {
    return c.gtk_adjustment_get_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(win.bar.scroll)));
}

fn tabsScroll(win: *Window) bool {
    const at = c.gtk_scrolled_window_get_hadjustment(@ptrCast(win.bar.scroll));
    return c.gtk_adjustment_get_page_size(at) > 0 and c.gtk_adjustment_get_upper(at) > c.gtk_adjustment_get_page_size(at);
}

const ScrolledTo = struct {
    win: *Window,
    want: f64,
    fn reached(s: ScrolledTo) bool {
        return tabsAt(s.win) == s.want;
    }
};

fn closeWaits(win: *Window) bool {
    return win.waiting(.closing) == 1;
}

fn answerClose(rig: *Rig) !void {
    _ = c.gtk_widget_activate(test_rig.find(rig.win.?.popovers.ask, .{ .button = Parts.of(rig.win.?).close }).?);
    try closedAsk(rig);
}

fn closeAnswered(win: *Window) bool {
    return win.waiting(.closing) == 0;
}

const OneTabBut = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    closed: api.WindowId,
    fn reached(s: OneTabBut) bool {
        const v = s.h.view(s.s) orelse return true;
        return v.windowList().len == 1 and !v.windowList()[0].window_id.?.eql(s.closed);
    }
};

const ViewBehind = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    fn reached(s: ViewBehind) bool {
        return s.h.viewBehind(s.s);
    }
};

const Emptied = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    fn reached(e: Emptied) bool {
        const v = e.h.view(e.s) orelse return true;
        return v.windowList().len == 0 and !e.h.viewBehind(e.s) and e.h.asking(.list_blocks, e.s) == null;
    }
};

const PanesIn = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    want: usize,
    fn reached(s: PanesIn) bool {
        const v = s.h.view(s.s) orelse return false;
        return v.windowList().len == 1 and v.windowList()[0].layerList()[0].blockList().len == s.want;
    }
};

pub const ShownOn = struct {
    win: *Window,
    h: *store_mod.Host,
    s: api.SessionId,
    tab: api.WindowId,
    pub fn reached(s: ShownOn) bool {
        if (!s.win.place.isShown(s.h.key, s.s)) return false;
        const shown = s.win.place.tab(s.h.view(s.s) orelse return false) orelse return false;
        return shown.eql(s.tab);
    }
};

const SessionHeld = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    fn reached(s: @This()) bool {
        return s.h.view(s.s) != null;
    }
};

const EndIs = struct {
    win: *Window,
    key: rows.Key,
    want: []const u8,
    fn reached(s: EndIs) bool {
        const cell = test_rig.cellOf(s.win, s.key) orelse return false;
        const page = c.gtk_stack_get_visible_child_name(@ptrCast(cell.stack)) orelse return false;
        return std.mem.eql(u8, std.mem.span(page), s.want) and c.gtk_widget_get_mapped(cell.stack) != 0;
    }
};

const HoldsAudio = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    fn reached(a: HoldsAudio) bool {
        for (std.enums.values(desk_audio.Flavor)) |flavor| if (desk_audio.blockOf(a.h.listedBlocks(a.s), flavor) == null) return false;
        return true;
    }
};

fn makeAudioBlocks(other: *Rig, h: *store_mod.Host, s: api.SessionId) !void {
    for (std.enums.values(desk_audio.Flavor)) |flavor| try other.call("session.new_block", .{ .session_id = s, .flavor = flavor.name() });
    try test_pointer.spinUntil(HoldsAudio{ .h = h, .s = s }, HoldsAudio.reached);
}

pub const Listed = struct {
    win: *Window,
    key: rows.Key,
    want: bool,
    pub fn reached(s: Listed) bool {
        return (rows.find(s.win.listed, s.key) != null) == s.want;
    }
};

pub const RowMarked = struct {
    row: *c.GtkWidget,
    class: [:0]const u8,
    pub fn reached(s: RowMarked) bool {
        return c.gtk_widget_has_css_class(s.row, s.class.ptr) != 0;
    }
};

const Unmarked = struct {
    row: *c.GtkWidget,
    fn reached(s: Unmarked) bool {
        for ([_][:0]const u8{ "nom-drop-above", "nom-drop-below" }) |class| if (RowMarked.reached(.{ .row = s.row, .class = class })) return false;
        return true;
    }
};

const TabOrder = struct {
    rig: *Rig,
    session: api.SessionId,
    want: []const api.WindowId,
    fn reached(s: TabOrder) bool {
        const list = (s.rig.host().view(s.session) orelse return false).windowList();
        if (list.len != s.want.len) return false;
        for (list, s.want) |w, id| if (!(w.window_id orelse return false).eql(id)) return false;
        return true;
    }
};

const SessionOrder = struct {
    rig: *Rig,
    want: []const api.SessionId,
    fn reached(s: SessionOrder) bool {
        const list = s.rig.host().sessions.items;
        const at = for (list, 0..) |held, i| {
            if (held.id.eql(s.want[0])) break i;
        } else return false;
        if (at + s.want.len > list.len) return false;
        for (list[at .. at + s.want.len], s.want) |held, id| if (!held.id.eql(id)) return false;
        return true;
    }
};

pub const BlockIn = struct {
    h: *store_mod.Host,
    session: api.SessionId,
    block: api.BlockId,
    tab: api.WindowId,
    pub fn reached(s: BlockIn) bool {
        const v = s.h.view(s.session) orelse return false;
        const w = v.windowOf(s.block) orelse return false;
        return (w.window_id orelse return false).eql(s.tab);
    }
};

fn sessionKey(s: api.SessionId) rows.Key {
    return .{ .kind = .session, .id = s.uuid };
}

fn shownTabLaid(win: *Window) bool {
    return test_rig.laid(test_rig.shownTabRow(win) orelse return false);
}

pub fn openRowMenu(rig: *Rig, pointer: test_pointer.Pointer, key: rows.Key) !void {
    const win = rig.win.?;
    const cell = test_rig.cellOf(win, key) orelse return error.TestNoRow;
    try test_pointer.spinUntil(win, shownTabLaid);
    try test_rig.framesPainted(cell.row);
    try intoView(cell.row);
    try pointer.rightClick(cell.row);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
    try test_rig.expectIconsShown(win);
}

fn expectMenuAtPress(win: *Window, on: *c.GtkWidget) !void {
    try test_rig.framesPainted(win.window);
    const pressed = try test_pointer.pointInWindow(win.window, on, @floatFromInt(@divFloor(c.gtk_widget_get_width(on), 2)), @floatFromInt(@divFloor(c.gtk_widget_get_height(on), 2)));
    const corner = (try test_rig.placedAt(win, win.popovers.menu)).origin;
    try testing.expectApproxEqAbs(@as(f32, @floatCast(pressed[0])), corner.x, 1);
    try testing.expectApproxEqAbs(@as(f32, @floatCast(pressed[1])), corner.y, 1.5);
}

pub const above = "[sidebar]\nlayout = \"above\"\n";

pub fn sessionHeld(win: *Window) bool {
    return c.gtk_widget_get_state_flags(win.bar.session) & c.GTK_STATE_FLAG_CHECKED != 0;
}

pub fn liftTab(pointer: test_pointer.Pointer, row: *c.GtkWidget) !void {
    try pointer.hover(row);
    try pointer.press();
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = row, .flag = c.GTK_STATE_FLAG_ACTIVE }, test_pointer.Flag.reached);
    try test_pointer.spinUntil(row, test_pointer.dragArmed);
    try pointer.moveTo(row, 20, 8);
    try test_pointer.spinUntil(row, test_pointer.dragging);
}

pub fn openSessionMenu(rig: *Rig, pointer: test_pointer.Pointer) !void {
    const win = rig.win.?;
    try test_pointer.spinUntil(win.bar.session, test_rig.laid);
    try pointer.rightClick(win.bar.session);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
    try expectMenuAtPress(win, win.bar.session);
    try test_rig.expectIconsShown(win);
}

pub fn pickFromSession(rig: *Rig, pointer: test_pointer.Pointer, text: []const u8) !void {
    const win = rig.win.?;
    try openSessionMenu(rig, pointer);
    try testing.expect(sessionHeld(win));
    try pressItem(rig, pointer, text);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try testing.expect(!sessionHeld(win));
}

/// A real press and release on the open menu's item with the words
/// `text`, once it exists: `Pointer.click` waits for its layout.
fn pressItem(rig: *Rig, pointer: test_pointer.Pointer, text: []const u8) !void {
    const win = rig.win.?;
    const Found = struct {
        win: *Window,
        text: []const u8,
        fn reached(s: @This()) bool {
            return test_rig.find(s.win.popovers.menu, .{ .item = s.text }) != null;
        }
    };
    try test_pointer.spinUntil(Found{ .win = win, .text = text }, Found.reached);
    const item = test_rig.find(win.popovers.menu, .{ .item = text }).?;
    // A long submenu scrolls: bring the item into view before the pointer
    // goes to it.
    if (c.gtk_widget_get_ancestor(item, c.gtk_scrolled_window_get_type()) != null) try intoView(item);
    try pointer.click(item);
}

pub fn pickFromRow(rig: *Rig, pointer: test_pointer.Pointer, key: rows.Key, text: []const u8) !void {
    const win = rig.win.?;
    try openRowMenu(rig, pointer, key);
    try pressItem(rig, pointer, text);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    c.gdk_display_sync(c.gtk_widget_get_display(win.window));
    // Off the sidebar: a hovered row's end shows its x.
    try pointer.moveOff();
}

pub fn moveToSession(rig: *Rig, pointer: test_pointer.Pointer, tab: api.WindowId, label: []const u8) !void {
    const win = rig.win.?;
    try openRowMenu(rig, pointer, tabKey(tab));
    try pressItem(rig, pointer, "Move to Session");
    try pressItem(rig, pointer, label);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    c.gdk_display_sync(c.gtk_widget_get_display(win.window));
    try pointer.moveOff();
}

pub fn keepsTyping(rig: *Rig, h: *store_mod.Host, b: Block, word: []const u8) !void {
    const win = rig.win.?;
    const pane = try b.shown(rig);
    try testing.expect(win.place.isShown(h.key, b.session));
    try testing.expectEqual(b.tab, win.tabs.window.?);
    try testing.expectEqual(b.block, win.tabs.focused.?);
    try testing.expect(holdsKeyboard(win, win.tabs.frames.get(b.block).?.root));
    try rig.keyboard().typeText(word);
    try rig.until(.{ .drawn_has = .{ .term = pane, .needle = word } });
}

const Meanwhile = enum { nothing, pane_gone, tab_gone, session_gone };

fn moveShown(rig: *Rig, beside: *Rig, pointer: test_pointer.Pointer, b: Block, to: api.SessionId, meanwhile: Meanwhile) !void {
    const win = rig.win.?;
    const h = rig.host();
    const view_asked = 0;
    try h.pending.put(rig.store.alloc, view_asked, .{ .purpose = .{ .view = to }, .sent_ns = rig.store.now(), .method = .{}, .counted = false });
    try moveToSession(rig, pointer, b.tab, h.session(to).?.label);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = b }, TabGone.reached);
    try testing.expectEqual(b.block, win.tabs.focused.?);
    try testing.expect(holdsKeyboard(win, win.tabs.frames.get(b.block).?.root));
    var watch: Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    try rig.keyboard().typeText("xj");
    try rig.keyboard().press("ctrl+shift+w");
    try watch.hear(test_keyboard.code("w") + 8, 1);
    try testing.expectEqual(@as(c.guint, 0), win.close_source);
    switch (meanwhile) {
        .nothing => {},
        .pane_gone => try beside.call("block.close", .{ .session_id = to, .block_id = b.block }),
        .tab_gone => try beside.call("session.close_window", .{ .session_id = to, .window_id = b.tab }),
        .session_gone => try beside.call("session.destroy", .{ .session_id = to }),
    }
    try testing.expect(h.pending.remove(view_asked));
    rig.store.fetchView(h, to);
}

fn expectStaysOut(rig: *Rig, pointer: test_pointer.Pointer, tab: api.WindowId) !void {
    const win = rig.win.?;
    try openRowMenu(rig, pointer, tabKey(tab));
    try testing.expectEqual(@as(?*c.GtkWidget, null), test_rig.find(win.popovers.menu, .{ .item = "Move into Current Tab" }));
    win.popovers.close(.menu);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
}

/// Hovers a host row or a session's heading, which shows its chevron (and
/// a heading's ⊕), and presses one with the real pointer.
pub fn pressFold(rig: *Rig, pointer: test_pointer.Pointer, key: rows.Key, chevron: bool) !void {
    const win = rig.win.?;
    const cells = win.sidebar.cells.get(key) orelse return error.TestNoRow;
    try intoView(cells.row);
    try pointer.moveOnto(cells.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = key, .want = "fold" }, EndIs.reached);
    const plus = c.gtk_widget_get_first_child(c.gtk_stack_get_child_by_name(@ptrCast(cells.end.stack), "fold").?).?;
    const target = if (chevron) c.gtk_widget_get_next_sibling(plus).? else plus;
    try pointer.click(target);
}

test "a tab row's menu stays while another client splits the shown pane and gives the keys to the pane focused by then, and a pane's menu resets its terminal and goes with its pane, what is typed next reaching the pane focused by then; a tab row's menu mutes it, marks it unread, moves it down, into the shown tab, from another session too, and to another session, which keeps the person in the tab they're in, moved or not, refused too, and in a tab with the keyboard when the pane, the tab or that session closes on the way, the typing and Close meanwhile reaching no other pane nor the window, with Move Tab Up greyed on the first, Move into Current Tab left out on the shown tab and on another host's, and an icon before each item's words; a session heading's moves a session not shown; a click or Return on a session heading folds and unfolds its tabs and shows no session, each of a quick run of clicks toggling it once, none after a press that became a drag, and none in Activity; the palette's collapse and mute act on the shown session and tab, and New Session on Host… picks a host" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const b1 = try Block.of(rig, try rig.newSession());
    const a1 = try Block.of(rig, try rig.newSession());
    const a2 = try rig.newTab(a1, &.{});
    // The second tab gets a second pane, for Move into Current Tab.
    rig.win.?.run(.{ .action = .split_right });
    const a2b = try rig.tabAppears(a1, &.{a2});
    try testing.expect(a2b.tab.eql(a2.tab));
    const a3 = try rig.newTab(a1, &.{ a2, a2b });
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = a3.session, .tab = a3.tab }, ShownOn.reached);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try test_pointer.spinUntil(SessionOrder{ .rig = rig, .want = &.{ b1.session, a1.session } }, SessionOrder.reached);

    try openRowMenu(rig, pointer, tabKey(a1.tab));
    try expectMenuAtPress(win, test_rig.cellOf(win, tabKey(a1.tab)).?.row);
    try testing.expect(c.gtk_widget_get_sensitive(test_rig.find(win.popovers.menu, .{ .item = "Move Tab Up" }) orelse return error.TestNoItem) == 0);
    try testing.expect(c.gtk_widget_get_sensitive(test_rig.find(win.popovers.menu, .{ .item = "Move Tab Down" }) orelse return error.TestNoItem) != 0);
    const beside = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer beside.close();
    const split = try beside.splitBeside(rig, a3);
    try testing.expect(win.popovers.takesKeys());
    try testing.expect(holdsKeyboard(win, win.popovers.menu));
    try keyboard.press("escape");
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try keyboard.typeText("zq");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(split.session, split.block, false).?, .needle = "zq" } });
    try pointer.rightClick(win.tabs.frames.get(split.block).?.header.root);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
    try expectMenuAtPress(win, win.tabs.frames.get(split.block).?.header.root);
    const reset_from = rig.store.now();
    try pressItem(rig, pointer, "Reset Terminal");
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try testing.expectEqual(@as(usize, 1), rig.sent("com.superlogical.terminal.reset", reset_from));
    try pointer.rightClick(win.tabs.frames.get(split.block).?.header.root);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
    try test_rig.expectIconsShown(win);
    try beside.closeBeside(rig, split, a3.block);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try keyboard.typeText("vw");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(a3.session, a3.block, false).?, .needle = "vw" } });
    try pickFromRow(rig, pointer, tabKey(a1.tab), "Mute Tab");
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(a1.tab), .want = "muted" }, EndIs.reached);
    try pickFromRow(rig, pointer, tabKey(a1.tab), "Mark as Unread");
    const h = rig.host();
    try testing.expect(win.attention.marked(h, h.view(a1.session).?.window(a1.tab).?));
    try openRowMenu(rig, pointer, tabKey(a1.tab));
    try testing.expect(test_rig.find(win.popovers.menu, .{ .item = "Unmute Tab" }) != null and test_rig.find(win.popovers.menu, .{ .item = "Mark as Read" }) != null);
    win.popovers.close(.menu);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try expectStaysOut(rig, pointer, a3.tab);

    try pickFromRow(rig, pointer, tabKey(a1.tab), "Move Tab Down");
    try test_pointer.spinUntil(TabOrder{ .rig = rig, .session = a1.session, .want = &.{ a2.tab, a1.tab, a3.tab } }, TabOrder.reached);
    // A real drag of the first tab's row onto the upper half of the second's
    // shows the drop line above that row and, dropped, moves the tab there
    // (session.move_window) and shows it; a click on the third shows that again.
    const grabbed = win.sidebar.cells.get(tabKey(a1.tab)).?.row;
    const target_row = win.sidebar.cells.get(tabKey(a2.tab)).?.row;
    const row_height: f32 = @floatFromInt(c.gtk_widget_get_height(target_row));
    // Move Tab Down's rows are laid out again at the next frame, which moves
    // the grabbed row a row down: the press waits for it to keep its place.
    try pointer.hover(grabbed);
    try pointer.press();
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = grabbed, .flag = c.GTK_STATE_FLAG_ACTIVE }, test_pointer.Flag.reached);
    const rows_list = win.sidebar.list;
    try test_pointer.spinUntil(rows_list, test_pointer.dragArmed);
    try pointer.moveTo(grabbed, 20, 6);
    try test_pointer.spinUntil(rows_list, test_pointer.dragging);
    try pointer.moveTo(target_row, 20, row_height * 0.25);
    try test_pointer.spinUntil(RowMarked{ .row = target_row, .class = "nom-drop-above" }, RowMarked.reached);
    try testing.expect(!RowMarked.reached(.{ .row = target_row, .class = "nom-drop-below" }));
    try test_pointer.spinUntil(rows_list, test_pointer.movable);
    try pointer.release();
    try test_pointer.spinUntil(TabOrder{ .rig = rig, .session = a1.session, .want = &.{ a1.tab, a2.tab, a3.tab } }, TabOrder.reached);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = a1.session, .tab = a1.tab }, ShownOn.reached);
    try testing.expect(!RowMarked.reached(.{ .row = target_row, .class = "nom-drop-above" }));
    try pointer.click(win.sidebar.cells.get(tabKey(a3.tab)).?.row);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = a3.session, .tab = a3.tab }, ShownOn.reached);
    try pointer.moveOff();
    try rig.apply(above);
    try openRowMenu(rig, pointer, tabKey(a1.tab));
    try expectMenuAtPress(win, test_rig.cellOf(win, tabKey(a1.tab)).?.row);
    try testing.expect(c.gtk_widget_get_sensitive(test_rig.find(win.popovers.menu, .{ .item = "Move Tab Left" }) orelse return error.TestNoItem) == 0);
    try capture(win, "tab-above-menu.png");
    try pressItem(rig, pointer, "Move Tab Right");
    try test_pointer.spinUntil(TabOrder{ .rig = rig, .session = a1.session, .want = &.{ a2.tab, a1.tab, a3.tab } }, TabOrder.reached);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try test_rig.framesPainted(win.bar.list);
    const carried = win.bar.cells.get(tabKey(a1.tab)).?;
    const landing = win.bar.cells.get(tabKey(a2.tab)).?;
    try liftTab(pointer, carried.row);
    try pointer.moveTo(landing.row, 20, 15);
    try test_pointer.spinUntil(RowMarked{ .row = landing.reveal, .class = "nom-drop-above" }, RowMarked.reached);
    try test_pointer.spinUntil(carried.row, test_pointer.movable);
    try pointer.moveTo(landing.row, @floatFromInt(c.gtk_widget_get_width(landing.row) - 20), 15);
    try test_pointer.spinUntil(Unmarked{ .row = landing.reveal }, Unmarked.reached);
    try test_pointer.spinUntil(carried.row, test_pointer.untaken);
    try pointer.moveTo(landing.row, 20, 15);
    try test_pointer.spinUntil(RowMarked{ .row = landing.reveal, .class = "nom-drop-above" }, RowMarked.reached);
    try test_rig.framesPainted(win.bar.list);
    const at_line = try test_rig.boundsIn(landing.reveal, win.bar.root);
    const bar_drawn = try test_rig.Pixels.read(win.bar.root);
    defer bar_drawn.deinit();
    const line_x: usize = @intFromFloat(at_line.origin.x - 1);
    for ([_]usize{ 6, 22, 38 }) |y| try testing.expectEqual(win.chrome().chromePalette().accent, bar_drawn.at(line_x, y));
    const lifted = c.gtk_drag_icon_get_child(@ptrCast(c.gtk_drag_icon_get_for_drag(c.gtk_drag_source_get_drag(test_pointer.dragSource(carried.row).?)))).?;
    try testing.expect(c.gtk_widget_has_css_class(lifted, "nom-carry") != 0);
    const lifted_px = (try test_rig.boundsIn(lifted, lifted)).size;
    try testing.expectEqual(@as(f32, @floatFromInt(c.gtk_widget_get_width(carried.row) + 2)), lifted_px.width);
    try testing.expectEqual(@as(f32, 32), lifted_px.height);
    try testing.expect(c.gtk_widget_get_mapped(carried.end.close) == 0);
    try capture(win, "tab-above-dragged.png");
    try test_pointer.spinUntil(carried.row, test_pointer.movable);
    try pointer.release();
    try test_pointer.spinUntil(TabOrder{ .rig = rig, .session = a1.session, .want = &.{ a1.tab, a2.tab, a3.tab } }, TabOrder.reached);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = a1.session, .tab = a1.tab }, ShownOn.reached);
    try testing.expect(!RowMarked.reached(.{ .row = landing.reveal, .class = "nom-drop-above" }));
    try pointer.click(win.bar.cells.get(tabKey(a3.tab)).?.row);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = a3.session, .tab = a3.tab }, ShownOn.reached);
    try pickFromSession(rig, pointer, "Move Session Up");
    try test_pointer.spinUntil(SessionOrder{ .rig = rig, .want = &.{ a1.session, b1.session } }, SessionOrder.reached);
    try pickFromSession(rig, pointer, "Move Session Down");
    try test_pointer.spinUntil(SessionOrder{ .rig = rig, .want = &.{ b1.session, a1.session } }, SessionOrder.reached);
    try pointer.click(win.bar.name);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expect(win.palette.asking == .session);
    try testing.expect(sessionHeld(win));
    try keyboard.press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(!sessionHeld(win));
    try rig.apply("");
    try pickFromRow(rig, pointer, tabKey(a2.tab), "Move into Current Tab");
    for ([_]Block{ a2, a2b }) |b| try test_pointer.spinUntil(BlockIn{ .h = h, .session = a1.session, .block = b.block, .tab = a3.tab }, BlockIn.reached);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = a2 }, TabGone.reached);
    const kept: Block = .{ .session = a3.session, .tab = a3.tab, .block = win.tabs.focused.? };
    for ([_]api.SessionId{ b1.session, a1.session }, [_][]const u8{ "ka", "kb" }) |to, word| {
        try moveToSession(rig, pointer, a1.tab, h.session(to).?.label);
        try test_pointer.spinUntil(BlockIn{ .h = h, .session = to, .block = a1.block, .tab = a1.tab }, BlockIn.reached);
        try keepsTyping(rig, h, kept, word);
    }

    // Move to Session › holds every other session, not only 32: make the
    // 33rd other, past the old cap, and the tab moves to it.
    const before_many = h.sessions.items.len;
    const others_now = before_many - 1;
    const needed = if (others_now >= 33) 0 else 33 - others_now;
    var label_buf: [24]u8 = undefined;
    for (0..needed) |i| {
        const label = try std.fmt.bufPrint(&label_buf, "nom-cap-{d}", .{i});
        try testing.expect(h.callWith("session.create", .{ .label = label }, .none) != null);
    }
    if (needed > 0) try rig.until(.{ .sessions = .{ .host = h, .at_least = before_many + needed } });
    var seen: usize = 0;
    const far = for (h.sessions.items) |held| {
        if (held.id.eql(b1.session)) continue;
        if (seen == 32) break held;
        seen += 1;
    } else return error.TestNoSession;
    const far_id = far.id;
    const far_label = try testing.allocator.dupe(u8, far.label);
    defer testing.allocator.free(far_label);
    try moveToSession(rig, pointer, a1.tab, far_label);
    try test_pointer.spinUntil(BlockIn{ .h = h, .session = far_id, .block = a1.block, .tab = a1.tab }, BlockIn.reached);
    try pickFromRow(rig, pointer, tabKey(a1.tab), "Move into Current Tab");
    try test_pointer.spinUntil(BlockIn{ .h = h, .session = a1.session, .block = a1.block, .tab = a3.tab }, BlockIn.reached);
    try test_pointer.spinUntil(TabGone{ .rig = rig, .b = .{ .session = a1.session, .block = a1.block, .tab = a1.tab } }, TabGone.reached);

    var last: Block = .{ .session = b1.session, .tab = a3.tab, .block = win.tabs.focused.? };
    try moveShown(rig, beside, pointer, .{ .session = a1.session, .tab = last.tab, .block = last.block }, b1.session, .nothing);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = h, .s = b1.session, .tab = last.tab }, ShownOn.reached);
    try keepsTyping(rig, h, last, "kc");
    try moveShown(rig, beside, pointer, last, a1.session, .pane_gone);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = h, .s = a1.session, .tab = last.tab }, ShownOn.reached);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = last.block, .is = false }, test_rig.Focus.reached);
    last = .{ .session = a1.session, .tab = last.tab, .block = win.tabs.focused.? };
    try keepsTyping(rig, h, last, "kd");
    for ([_]Meanwhile{ .tab_gone, .session_gone }, [_][]const u8{ "kg", "kh" }) |meanwhile, word| {
        const to = if (meanwhile == .tab_gone) b1.session else try rig.sessionOn(h, "nom-gone");
        try moveShown(rig, beside, pointer, try rig.newTab(last, &.{ a1, a2, a2b, a3 }), to, meanwhile);
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = last.block }, test_rig.Focus.reached);
        try keepsTyping(rig, h, last, word);
    }
    try pointer.click(test_rig.cellOf(win, tabKey(b1.tab)).?.row);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = h, .s = b1.session, .tab = b1.tab }, ShownOn.reached);
    try keepsTyping(rig, h, b1, "ke");
    try testing.expect(!test_rig.drawnHas(try b1.shown(rig), "xj"));
    try keyboard.press("return");
    try pointer.click(test_rig.cellOf(win, tabKey(a3.tab)).?.row);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = h, .s = a1.session, .tab = a3.tab }, ShownOn.reached);
    try pointer.moveOff();

    // The other session's heading: Move Session Down puts it after the
    // shown one, with no need to show it first.
    try pickFromRow(rig, pointer, sessionKey(b1.session), "Move Session Down");
    try test_pointer.spinUntil(SessionOrder{ .rig = rig, .want = &.{ a1.session, b1.session } }, SessionOrder.reached);
    try testing.expect(h.session(far_id) != null);
    try testing.expect(win.place.isShown(h.key, a1.session));

    const host_row = win.sidebar.cells.get(rows.hostKey(h)).?.row;
    try intoView(host_row);
    try pointer.click(host_row);
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(a1.session), .want = false }, Listed.reached);
    try pressFold(rig, pointer, rows.hostKey(h), true);
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(a1.session), .want = true }, Listed.reached);
    try pointer.moveOff();

    const heading = win.sidebar.cells.get(sessionKey(b1.session)).?.row;
    try intoView(heading);
    try pointer.click(heading);
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(b1.tab), .want = false }, Listed.reached);
    try testing.expect(win.place.isShown(h.key, a1.session));
    try pointer.moveTo(heading, 20, 6);
    try pointer.press();
    try pointer.release();
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(b1.tab), .want = true }, Listed.reached);
    try testing.expect(win.place.isShown(h.key, a1.session));
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 2);
    try pointer.hover(host_row);
    try testing.expect(Listed.reached(.{ .win = win, .key = tabKey(b1.tab), .want = true }));
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 2);
    try pointer.press();
    try test_pointer.spinUntil(win.sidebar.list, test_pointer.dragArmed);
    try pointer.moveTo(heading, 80, 6);
    try test_pointer.spinUntil(win.sidebar.list, test_pointer.dragging);
    try pointer.release();
    try pointer.hover(host_row);
    try testing.expect(Listed.reached(.{ .win = win, .key = tabKey(b1.tab), .want = true }));
    try pointer.moveOff();
    try testing.expect(win.sidebar.focusRow(sessionKey(b1.session)));
    try keyboard.press("return");
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(b1.tab), .want = false }, Listed.reached);
    try testing.expect(win.place.isShown(h.key, a1.session));
    try keyboard.press("return");
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(b1.tab), .want = true }, Listed.reached);
    try test_pointer.spinUntil(win, keysLetGo);

    win.run(.{ .action = .session_collapse_others });
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(b1.tab), .want = false }, Listed.reached);
    try testing.expect(rows.find(win.listed, tabKey(a3.tab)) != null);
    win.run(.{ .action = .session_collapse });
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(a3.tab), .want = false }, Listed.reached);
    win.run(.{ .action = .session_expand });
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(a3.tab), .want = true }, Listed.reached);
    win.run(.{ .action = .tab_mute });
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(a3.tab), .want = "muted" }, EndIs.reached);
    b1.report(rig, "blocked");
    win.run(.{ .action = .activity_by_session });
    try test_pointer.spinUntil(Listed{ .win = win, .key = itemKey(b1.block), .want = true }, Listed.reached);
    try pointer.hover(win.sidebar.cells.get(sessionKey(b1.session)).?.row);
    try test_rig.quickClicks(pointer, 2);
    try pointer.hover(win.sidebar.cells.get(rows.hostKey(h)).?.row);
    win.run(.{ .action = .activity_toggle });
    try testing.expect(Listed.reached(.{ .win = win, .key = tabKey(b1.tab), .want = false }));
    // New Session on Host… lists the hosts up, the own host as "This
    // Computer"; Enter picks the one.
    const sessions = h.sessions.items.len;
    win.run(.{ .action = .session_new_on_host });
    try testing.expect(c.gtk_widget_get_visible(win.palette.root) != 0);
    try testing.expectEqualStrings("This Computer", win.palette.items[0].title);
    try keyboard.press("return");
    const NewSession = struct {
        rig: *Rig,
        before: usize,
        fn reached(s: @This()) bool {
            const list = s.rig.host().sessions.items;
            const shown = s.rig.win.?.place.session orelse return false;
            return list.len == s.before + 1 and shown.eql(list[list.len - 1].id);
        }
    };
    try test_pointer.spinUntil(NewSession{ .rig = rig, .before = sessions }, NewSession.reached);

    // A move rex refuses (its target destroyed after the menu listed it)
    // says so, as a refused Move Tab Down does.
    const target = try testing.allocator.dupe(u8, h.session(b1.session).?.label);
    defer testing.allocator.free(target);
    win.showSession(h, a1.session);
    win.refresh();
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = h, .s = a1.session, .tab = a3.tab }, ShownOn.reached);
    try openRowMenu(rig, pointer, tabKey(a3.tab));
    try pressItem(rig, pointer, "Move to Session");
    _ = h.callWith("session.destroy", .{ .session_id = b1.session }, .none);
    try pressItem(rig, pointer, target);
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .call_failed = .tab_move } } });
    try keepsTyping(rig, h, last, "kf");

    // Host two's session heading menu is open, rex drops host two and puts it
    // back before the pick: Move Session Down moves no session on the host
    // put back, even at the freed host's address.
    const h2 = try rig.second();
    const s2 = try rig.sessionOn(h2, "nom-two");
    _ = try rig.sessionOn(h2, "nom-three");
    try test_pointer.spinUntil(Listed{ .win = win, .key = sessionKey(s2), .want = true }, Listed.reached);
    try expectStaysOut(rig, pointer, h2.view(s2).?.windowList()[0].window_id.?);
    try openRowMenu(rig, pointer, sessionKey(s2));
    const back = try rig.dropAndPutBack(h2);
    const from = rig.store.now();
    _ = c.gtk_widget_activate(test_rig.find(win.popovers.menu, .{ .item = "Move Session Down" }) orelse return error.TestNoItem);
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.move", from));
}

fn keysLetGo(win: *Window) bool {
    return win.passed.count() == 0;
}

const CloseSent = struct {
    rig: *Rig,
    from: u64,
    fn reached(s: CloseSent) bool {
        return s.rig.sent("block.close", s.from) == 1;
    }
};

test "Close Pane right after a click on another pane, before rex answers the click, closes the pane clicked and gives the pane left the keyboard, an open box keeping it, and a New Tab after it gets what is typed; Close Pane's chord on a pane whose program just finished asks over the pane, at 0.3 of its height; the question stays while another client splits the pane, Escape keeps the pane and gives the keys to the one focused by then, the chord at once after a click asks over the pane clicked, keys an agent sends to no named pane go to the view's while another has the keyboard, the chord asks again, and a question whose pane another client closes goes, what is typed next reaching the pane left; Enter closes it" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const clicks = try Block.of(rig, try rig.newSession());
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();

    for ([_]enum { types, box, new_tab }{ .types, .box, .new_tab }, [_][]const u8{ "am", "bm", "cm" }) |then, word| {
        errdefer std.debug.print("a click, Close Pane before its answer, then {t}\n", .{then});
        win.run(.{ .action = .split_right });
        const clicked = try rig.tabAppears(clicks, &.{});
        try pointer.click((try clicks.shown(rig)).area);
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = clicks.block }, test_rig.Focus.reached);
        rig.views_held = true;
        const from = rig.store.now();
        try pointer.click((try clicked.shown(rig)).area);
        try keyboard.press("ctrl+shift+w");
        try test_pointer.spinUntil(CloseSent{ .rig = rig, .from = from }, CloseSent.reached);
        if (then == .box) win.run(.{ .action = .palette_toggle });
        try rig.landInOneRefresh(PaneGone{ .rig = rig, .b = clicked }, PaneGone.reached);
        if (then == .new_tab) win.run(.{ .action = .tab_new });
        try keyboard.typeText(word);
        switch (then) {
            .types => try rig.until(.{ .drawn_has = .{ .term = try clicks.shown(rig), .needle = word } }),
            .box => {
                try rig.until(.{ .typed = .{ .win = win, .text = word } });
                try keyboard.press("escape");
                try rig.until(.{ .palette = .{ .win = win, .open = false } });
                try keyboard.typeText("n");
                try rig.until(.{ .drawn_has = .{ .term = try clicks.shown(rig), .needle = "amn" } });
            },
            .new_tab => {
                const made = try rig.tabAppears(clicks, &.{});
                try rig.until(.{ .drawn_has = .{ .term = try made.shown(rig), .needle = word } });
                win.run(.{ .action = .close });
                try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = clicks.block }, test_rig.Focus.reached);
            },
        }
    }

    const pane = try Block.of(rig, try rig.newSession());
    pane.report(rig, "done");
    try test_pointer.spinUntil(StatusIs{ .host = rig.host(), .block = pane.block, .want = .done }, StatusIs.reached);

    try keyboard.press("ctrl+shift+w");
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    const parts = Parts.of(win);
    try testing.expectEqualStrings(close.title(.pane), parts.title);
    try testing.expect(std.mem.endsWith(u8, parts.line, " just finished"));
    try testing.expectEqualStrings(close.button(.pane), parts.close);
    try expectAskedOver(win, pane.block);
    try testing.expect(c.gtk_popover_get_has_arrow(@ptrCast(win.popovers.ask)) == 0);
    try capture(win, "close-question-pane.png");
    // Nothing paints the popover's own surface outside its contents: its
    // left and top edges are clear. GDK's download is blue, green,
    // red, alpha.
    const surface = try test_rig.Pixels.read(win.popovers.ask);
    defer surface.deinit();
    try testing.expectEqual(@as(u8, 0), surface.bytes[(surface.height / 2 * surface.width) * 4 + 3]);
    try testing.expectEqual(@as(u8, 0), surface.bytes[(surface.width / 2) * 4 + 3]);

    const beside = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer beside.close();
    const split = try beside.splitBeside(rig, pane);
    for ([_]Block{ pane, split }) |b| {
        b.report(rig, "blocked");
        try test_pointer.spinUntil(StatusIs{ .host = rig.host(), .block = b.block, .want = .blocked }, StatusIs.reached);
    }
    try testing.expect(win.popovers.takesKeys());
    try testing.expect(holdsKeyboard(win, win.popovers.ask));
    try keyboard.press("escape");
    try closedAsk(rig);
    try keyboard.typeText("zq");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(split.session, split.block, false).?, .needle = "zq" } });

    rig.views_held = true;
    try pointer.click(rig.findPane(pane.session, pane.block, false).?.area);
    try keyboard.press("ctrl+shift+w");
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try expectAskedOver(win, pane.block);
    try keyboard.press("escape");
    try closedAsk(rig);
    rig.landViews();
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = pane.block }, test_rig.Focus.reached);
    rig.views_held = true;
    try pointer.click(rig.findPane(split.session, split.block, false).?.area);
    try keyboard.typeText("x");
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(split.session, split.block, false).?, .needle = "zqx" } });
    for ([_][]const u8{ "z", "k" }) |key| win.run(.{ .action = .send_key, .key = key, .remote = true });
    rig.landViews();
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = split.block }, test_rig.Focus.reached);
    try rig.until(.{ .drawn_has = .{ .term = rig.findPane(pane.session, pane.block, false).?, .needle = "zk" } });

    try keyboard.press("ctrl+shift+w");
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    for ([_]Block{ pane, split }) |b| try testing.expect(!(PaneGone{ .rig = rig, .b = b }).reached());
    try beside.closeBeside(rig, split, pane.block);
    try closedAsk(rig);
    const kept = rig.findPane(pane.session, pane.block, false).?;
    try keyboard.typeText("vw");
    try rig.until(.{ .drawn_has = .{ .term = kept, .needle = "vw" } });

    try keyboard.press("ctrl+shift+w");
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try testing.expect(!(PaneGone{ .rig = rig, .b = pane }).reached());
    try keyboard.press("return");
    try test_pointer.spinUntil(PaneGone{ .rig = rig, .b = pane }, PaneGone.reached);
}

fn cardText(win: *Window, buf: []u8) []const u8 {
    var texts: [128][]const u8 = undefined;
    var n: usize = 0;
    test_rig.labelsOf(c.gtk_popover_get_child(@ptrCast(win.popovers.card)).?, &texts, &n);
    var w: std.Io.Writer = .fixed(buf);
    for (texts[0..n]) |text| w.print("{s}\n", .{text}) catch {};
    return w.buffered();
}

fn expectCardLook(win: *Window) !void {
    try test_rig.framesPainted(win.popovers.card);
    const palette = win.chrome().chromePalette();
    const content = c.gtk_popover_get_child(@ptrCast(win.popovers.card)).?;
    try testing.expectEqual(palette.title, colourOf(test_rig.find(content, .{ .class = "nom-card-title" }).?));
    try testing.expectEqual(palette.soft, colourOf(test_rig.find(content, .{ .class = "nom-card-msg" }).?));
    const frame = try test_rig.Pixels.read(win.popovers.card);
    defer frame.deinit();
    const card = try test_rig.boundsIn(c.gtk_widget_get_parent(content).?, win.popovers.card);
    const middle: usize = @intFromFloat(card.origin.x + card.size.width / 2);
    const top: usize = @intFromFloat(card.origin.y);
    try testing.expectEqual(palette.raised_line, frame.at(middle, top));
    try testing.expectEqual(palette.raised, frame.at(middle, top + 2));
}

const CardSays = struct {
    win: *Window,
    want: []const u8,
    fn reached(s: CardSays) bool {
        var buf: [2048]u8 = undefined;
        return std.mem.indexOf(u8, cardText(s.win, &buf), s.want) != null;
    }
};

fn coldCardFades(win: *Window, pointer: test_pointer.Pointer, row: *c.GtkWidget, motion: *c.GtkEventController) !bool {
    try pointer.moveOff();
    try test_pointer.waitContains(motion, false);
    test_rig.clock_ms += win.hover.warm_ms;
    try pointer.moveOnto(row);
    try test_pointer.waitContains(motion, true);
    test_rig.clock_ms += win.hover.delay_ms;
    win.hoverTick();
    try testing.expect(win.hover.fades);
    return test_rig.fadesIn(win.popovers.card);
}

fn showTitleCard(rig: *Rig, pointer: test_pointer.Pointer, pill: *c.GtkWidget) !void {
    const win = rig.win.?;
    try pointer.moveOff();
    try pointer.hover(pill);
    test_rig.clock_ms += 500;
    win.hoverTick();
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
}

fn reshow(rig: *Rig, pointer: test_pointer.Pointer, row: *c.GtkWidget, motion: *c.GtkEventController, tab: api.WindowId) !void {
    const win = rig.win.?;
    try pointer.moveOff();
    try test_pointer.waitContains(motion, false);
    try pointer.moveOnto(row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(tab), .want = "close" }, EndIs.reached);
    test_rig.clock_ms += 500;
    win.hoverTick();
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
}

test "a hover card opens beside a tab row 500 ms after the pointer rests on it, with the tab's panes, child records and their status; the card follows them and is built again only when it says something else, and at rest no frames are drawn; moving to another tab row shows its card at once; a question, a wheel, a press or a key dismisses it, and it never takes the keys; on a pane's title it opens under it, centred, above it at the screen's bottom, headed by its whole title, with that pane alone and its records, and closes with its pane; it fades in when it opens after the delay, not when it follows the pointer, nor with Animation Style off; rows that travel under it leave it beside the row the pointer is then on" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const first = try Block.of(rig, try rig.newSession());
    const second = try rig.newTab(first, &.{});
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();

    test_rig.animations(true);
    const shown_row = win.sidebar.cells.get(tabKey(second.tab)).?;
    const other_row = win.sidebar.cells.get(tabKey(first.tab)).?;
    try reshow(rig, pointer, other_row.row, other_row.motion, first.tab);
    try test_rig.framesRest(win);
    try testing.expectEqual(@as(c.guint, 0), win.hover_source);
    try rig.apply("[appearance]\nanimation = \"natural\"\n");
    try testing.expect(try coldCardFades(win, pointer, other_row.row, other_row.motion));
    try testing.expect(try coldCardFades(win, pointer, other_row.row, other_row.motion));
    try test_rig.framesRest(win);
    try pointer.moveOnto(shown_row.row);
    try test_pointer.waitContains(shown_row.motion, true);
    try testing.expect(!try test_rig.fadesIn(win.popovers.card));
    try pointer.moveOff();
    try test_pointer.waitContains(shown_row.motion, false);
    try rig.apply("[appearance]\nanimation = \"off\"\n");
    try testing.expect(!try coldCardFades(win, pointer, other_row.row, other_row.motion));
    try rig.apply("");
    try pointer.moveOnto(shown_row.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(second.tab), .want = "close" }, EndIs.reached);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
    try test_rig.framesRest(win);
    try pointer.moveOff();
    try test_pointer.waitContains(shown_row.motion, false);
    type_(rig, second, "printf '\\033]7501;state=working\\007'\r");
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(second.tab), .want = "working" }, EndIs.reached);
    win.run(.{ .action = .tab_mute });
    try test_pointer.spinUntil(shown_row.end.speaker, test_rig.laid);
    try testing.expect(c.gtk_widget_has_css_class(win.sidebar.list, "nom-rows-working") != 0);
    try test_rig.framesPainted(win.window);
    const title_w = c.gtk_widget_get_width(shown_row.title);
    try pointer.moveOnto(shown_row.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(second.tab), .want = "close" }, EndIs.reached);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(title_w, c.gtk_widget_get_width(shown_row.title));
    try pointer.moveOff();
    try test_pointer.waitContains(shown_row.motion, false);
    type_(rig, second, "printf '\\033]7501;state=idle\\007'\r");
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(second.tab), .want = "muted" }, EndIs.reached);
    try test_rig.framesRest(win);
    test_rig.animations(false);
    test_rig.clock_ms += win.hover.warm_ms;

    type_(rig, first, "printf '\\033]7501;state=blocked:msg=QXBwcm92ZSB0aGUgZGVwbG95\\007\\033]7501;id=build:state=working:progress=40:title=YnVpbGQ\\007\\033]7501;id=lint:state=error\\007\\033]7501;id=t1:state=done\\007'; for i in 2 3 4 5 6 7 8; do printf '\\033]7501;id=t'$i':state=working\\007'; done; cat\r");
    const Records = struct {
        rig: *Rig,
        block: api.BlockId,
        fn reached(s: @This()) bool {
            const f = s.rig.host().factsOf(s.block) orelse return false;
            return f.status.items.len == 11 and std.mem.eql(u8, f.process, "cat");
        }
    };
    try test_pointer.spinUntil(Records{ .rig = rig, .block = first.block }, Records.reached);

    const row = win.sidebar.cells.get(tabKey(first.tab)).?;
    try pointer.moveOnto(row.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(first.tab), .want = "close" }, EndIs.reached);
    const focus = c.gtk_root_get_focus(@ptrCast(win.window));
    test_rig.clock_ms += 499;
    win.hoverTick();
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);
    test_rig.clock_ms += 1;
    win.hoverTick();
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
    var buf: [2048]u8 = undefined;
    const text = cardText(win, &buf);
    try testing.expect(std.mem.indexOf(u8, text, "Blocked\nbuild\n40%\nlint\nFailed\nt1\nDone\nt2\nt3\nt4\n+4 more\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\nApprove the deploy\n") != null);
    try expectCardLook(win);
    try testing.expectEqual(@as(c.GtkPositionType, c.GTK_POS_RIGHT), c.gtk_popover_get_position(@ptrCast(win.popovers.card)));
    try testing.expect(c.gtk_popover_get_has_arrow(@ptrCast(win.popovers.card)) == 0);
    try testing.expect(!win.popovers.takesKeys());
    try testing.expectEqual(focus, c.gtk_root_get_focus(@ptrCast(win.window)));
    try capture(win, "hover-card.png");

    type_(rig, first, "\x1b]7501;id=build:state=working:progress=70\x07\r");
    try test_pointer.spinUntil(CardSays{ .win = win, .want = "build\n70%\n" }, CardSays.reached);
    const kept = c.g_object_ref(c.gtk_popover_get_child(@ptrCast(win.popovers.card)));
    defer c.g_object_unref(kept);
    type_(rig, second, "printf '\\033]7501;state=done\\007'\r");
    try test_pointer.spinUntil(StatusIs{ .host = rig.host(), .block = second.block, .want = .done }, StatusIs.reached);
    try testing.expectEqual(kept, @as(?*anyopaque, @ptrCast(c.gtk_popover_get_child(@ptrCast(win.popovers.card)))));

    const next = win.sidebar.cells.get(tabKey(second.tab)).?;
    try pointer.moveOnto(next.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(second.tab), .want = "close" }, EndIs.reached);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
    try testing.expect(std.mem.indexOf(u8, cardText(win, &buf), "Blocked") == null);

    try pointer.moveOnto(row.row);
    try test_pointer.spinUntil(EndIs{ .win = win, .key = tabKey(first.tab), .want = "close" }, EndIs.reached);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
    type_(rig, first, "\x1b]7501;id=build:state=working:progress=90\x07\r");
    try test_pointer.spinUntil(CardSays{ .win = win, .want = "build\n90%\n" }, CardSays.reached);
    win.run(.{ .action = .session_close });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = true } });
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);
    // Closed with no key, which would dismiss the card on its own, the
    // pointer back on the row and the clock where it was: the card stays
    // shut, with no warmth to bring it back.
    win.popovers.close(.ask);
    try closedAsk(rig);
    try test_pointer.waitContains(row.motion, true);
    win.hoverTick();
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);

    // Off the row and back: the card again. A wheel dismisses it, and so
    // does a press, which shows the tab; the clock where it was, the card
    // stays shut.
    try reshow(rig, pointer, row.row, row.motion, first.tab);
    try pointer.wheel(1);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = false } });
    win.hoverTick();
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);
    try reshow(rig, pointer, row.row, row.motion, first.tab);
    try pointer.press();
    try pointer.release();
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = false } });
    win.hoverTick();
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);
    try test_pointer.spinUntil(ShownOn{ .win = win, .h = rig.host(), .s = first.session, .tab = first.tab }, ShownOn.reached);

    try reshow(rig, pointer, row.row, row.motion, first.tab);
    try keyboard.typeText("echo nom-card");
    try keyboard.press("return");
    const shown = try first.shown(rig);
    try test_rig.waitScreen(shown, "nom-card");
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = false } });

    const header = &win.tabs.frames.get(first.block).?.header;
    try showTitleCard(rig, pointer, header.title_pill);
    try testing.expectEqual(@as(c.GtkPositionType, c.GTK_POS_BOTTOM), c.gtk_popover_get_position(@ptrCast(win.popovers.card)));
    try test_rig.framesPainted(win.popovers.card);
    const under_pill = try test_rig.placedAt(win, win.popovers.card);
    const pill = try test_rig.boundsIn(header.title_pill, win.window);
    try testing.expectApproxEqAbs(pill.origin.x + pill.size.width / 2, under_pill.origin.x + under_pill.size.width / 2, 1);
    try testing.expect(under_pill.origin.y >= pill.origin.y + pill.size.height + 4);
    try pointer.wheel(1);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = false } });
    test_rig.clock_ms += 500;
    win.hoverTick();
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) == 0);

    type_(rig, first, "\x1b]2;north pier soundings and tide tables, then the second survey of the lighthouse and the long breakwater, the slipway, the old harbour wall and every mooring between them\x07\r");
    try showTitleCard(rig, pointer, header.title_pill);
    try test_pointer.spinUntil(CardSays{ .win = win, .want = "breakwater" }, CardSays.reached);
    try test_rig.framesPainted(win.popovers.card);
    const heading = test_rig.find(c.gtk_popover_get_child(@ptrCast(win.popovers.card)).?, .{ .class = "nom-card-title" }).?;
    try testing.expectEqual(@as(c_int, 0), c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(heading))));
    type_(rig, first, "\x1b]2;\x07\r");
    try test_pointer.spinUntil(CardSays{ .win = win, .want = "cat ~" }, CardSays.reached);
    try pointer.moveOff();

    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first.block, .is = false }, test_rig.Focus.reached);
    const split = win.tabs.focused.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = split } });
    try showTitleCard(rig, pointer, win.tabs.frames.get(first.block).?.header.title_pill);
    try testing.expect(std.mem.endsWith(u8, cardText(win, &buf), "+4 more\n"));

    try showTitleCard(rig, pointer, win.tabs.frames.get(split).?.header.title_pill);
    _ = rig.host().callWith("block.close", .{ .session_id = first.session, .block_id = split }, .none);
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = false } });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first.block }, test_rig.Focus.reached);

    win.run(.{ .action = .split_up });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first.block, .is = false }, test_rig.Focus.reached);
    const above_it = win.tabs.focused.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = above_it } });
    const low = &win.tabs.frames.get(first.block).?.header;
    c.gtk_window_set_default_size(@ptrCast(win.window), c.gtk_widget_get_width(win.window), 780);
    _ = rig.host().callWith("session.resize_pane", .{ .session_id = first.session, .direction = "vertical", .before_block_id = above_it, .after_block_id = first.block, .ratio = 0.85 }, .none);
    const Low = struct {
        win: *Window,
        block: api.BlockId,
        fn reached(s: @This()) bool {
            const f = s.win.tabs.frames.get(s.block) orelse return false;
            const at = test_rig.boundsIn(f.root, s.win.window) catch return false;
            return at.origin.y > 580;
        }
    };
    try test_pointer.spinUntil(Low{ .win = win, .block = first.block }, Low.reached);
    try test_rig.framesRest(win);
    try showTitleCard(rig, pointer, low.title_pill);
    try test_rig.framesPainted(win.popovers.card);
    const over_pill = try test_rig.placedAt(win, win.popovers.card);
    const low_pill = try test_rig.boundsIn(low.title_pill, win.window);
    try testing.expect(over_pill.origin.y + over_pill.size.height <= low_pill.origin.y);
    _ = rig.host().callWith("block.close", .{ .session_id = first.session, .block_id = above_it }, .none);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first.block }, test_rig.Focus.reached);
    try pointer.moveOff();

    c.gtk_toggle_button_set_active(@ptrCast(win.sidebar.activity), 1);
    const item = win.sidebar.cells.get(itemKey(first.block)) orelse return error.TestNoRow;
    try intoView(item.row);
    try pointer.moveOnto(item.row);
    try test_pointer.waitContains(item.motion, true);
    test_rig.clock_ms += 500;
    win.hoverTick();
    try rig.until(.{ .popover = .{ .win = win, .kind = .card, .open = true } });
    try testing.expect(std.mem.indexOf(u8, cardText(win, &buf), " on This Computer\n") != null);
    try capture(win, "hover-card-activity.png");

    c.gtk_toggle_button_set_active(@ptrCast(win.sidebar.activity), 0);
    test_rig.animations(true);
    defer test_rig.animations(false);
    try rig.apply("[appearance]\nanimation = \"natural\"\n");
    const third = try rig.newTab(first, &.{second});
    const beside = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer beside.close();
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(third.tab), .want = true }, Listed.reached);
    const tabs = win.listed.rows[2..];
    try testing.expectEqual(@as(usize, 3), tabs.len);
    const closing = tabs[0].target.tab.window;
    const hovered = tabs[1].target.tab.window;
    const beneath = tabs[2].key;
    const middle = win.sidebar.cells.get(tabKey(hovered)).?;
    try reshow(rig, pointer, middle.row, middle.motion, hovered);
    try beside.call("session.close_window", .{ .session_id = first.session, .window_id = closing });
    try test_pointer.spinUntil(Listed{ .win = win, .key = tabKey(closing), .want = false }, Listed.reached);
    try test_rig.framesRest(win);
    try testing.expect(c.gtk_widget_get_visible(win.popovers.card) != 0);
    var pointed: c.GdkRectangle = undefined;
    try testing.expect(c.gtk_popover_get_pointing_to(@ptrCast(win.popovers.card), &pointed) != 0);
    const under = try test_rig.boundsIn(win.sidebar.cells.get(beneath).?.row, win.popovers.parent);
    try testing.expectEqual(@as(c_int, @intFromFloat(under.origin.y)), pointed.y);

    try rig.apply(above);
    const tab = win.bar.cells.get(beneath).?;
    try test_pointer.spinUntil(tab.row, test_rig.laid);
    try test_rig.framesRest(win);
    try reshow(rig, pointer, tab.row, tab.motion, .{ .uuid = beneath.id });
    try test_rig.framesPainted(win.popovers.card);
    const card_at = try test_rig.placedAt(win, win.popovers.card);
    const tab_at = try test_rig.boundsIn(tab.row, win.window);
    try testing.expectApproxEqAbs(tab_at.origin.x + tab_at.size.width / 2, card_at.origin.x + card_at.size.width / 2, 1);
    try testing.expect(card_at.origin.y >= tab_at.origin.y + tab_at.size.height - 1);
}
