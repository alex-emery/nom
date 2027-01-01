//! The pane's window tests on the launcher's throwaway rex: a pane's path to its first frame in nom.log, the stats overlay and Check Pane, a second host's panes and Go to Session and Next Session from another client, which request a tab's blocks and take nothing, a program's clipboard read asks in its pane and answers no host that has gone, Navigate Back and Forward, block characters meet with no seam, the wheel, a finger scroll and a drag reach a program, a finger scrolls history by its pixels, typing and a paste bring a scrolled view back to the bottom, a drag selects into PRIMARY and with copy-on-select the clipboard, ctrl over a link underlines it and a ctrl+click opens it, asks first or refuses a file here, focus reports reach it as its pane loses and takes the keyboard, a split's shell starts in its source pane's directory and new terminals take the default folder and the startup command, Autobalance evens the window's splits and other clients' and keeps a dragged divider, a pane dropped by its title and sent to a new tab, a tab's move into the shown one refused at each step, a float moves by its header, resizes by its edge and comes to the front on a press, and Minimize All leaves chips at the bottom right, a pane header's Split Down splits its pane and its Close on an unfocused float only focuses it, an edit to config.toml applies and its theme reaches programs, a full-screen program's colours fill the padding until fill is off while its header keeps the theme's background or takes the one the program sets, freeing no style in GTK's paint when its session shows again, its problems, init.lua's and Reload Config's answer show in toasts, Copy Config File Path, Copy Version Info and Copy Debug Info, Switch Appearance Mode and Tint, Import Theme File and its chooser, programs get nom's colours while another owner's never draw, and a pane sized by another client says so until a press takes it, the Exited badge, the pane pill, Find's bar with its count and steps, and a program status report marks its tab until it is looked at, notifies only in the background and its mark outlives the window, copy mode's pill, keys and yank, Insert Path's list, typed path and recent paths and Go to Directory's folders, Preview File's viewer and notices, the pane header's reveal, Pane Style Compact, the highlight and Animation Style, a tab's panes sliding to their new places, the sidebar's fade, Focus Follows Mouse, a chip dragged to a corner, and a pane dragged by its title or with Alt from anywhere in it: the five zones, the label, the swap and what ends the drag with nothing moved.
const std = @import("std");
const os = @import("../os.zig");
const c = @import("gobject.zig").c;
const test_pointer = @import("test_pointer.zig");
const store_mod = @import("../desk/store.zig");
const api = @import("../rex/api.zig");
const config_mod = @import("../desk/config.zig");
const iterm = @import("../desk/iterm.zig");
const diagnostics = @import("../desk/diagnostics.zig");
const Window = @import("window.zig").Window;
const popover_test = @import("popover_test.zig");
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;
const desktop_notification = @import("desktop_notification.zig");
const sound = @import("sound.zig");
const test_keyboard = @import("test_keyboard.zig");
const keys_test = @import("keys_display_test.zig");
const prefs = @import("../desk/prefs.zig");
const links = @import("../term/links.zig");
const links_mod = @import("../desk/links.zig");
const desk_pointer = @import("../desk/pointer.zig");
const layout = @import("../desk/layout.zig");
const tab_area = @import("tab_area.zig");
const title_mod = @import("../desk/title.zig");
const insert_path_mod = @import("../desk/insert_path.zig");
const preview_mod = @import("../desk/preview.zig");

const testing = std.testing;
const a = std.heap.c_allocator;
const transfer_test = @import("transfer_display_test.zig");

const test_rig = @import("test_rig.zig");
const screenText = test_rig.screenText;
const waitScreen = test_rig.waitScreen;
const waitCount = test_rig.waitCount;
const count = test_rig.count;
const nextFrame = test_rig.nextFrame;
const Pixels = test_rig.Pixels;
const logOf = test_rig.logOf;
const toastOf = test_rig.toastOf;

const Rig = test_rig.Rig;
const Block = test_rig.Block;

/// A cell's left edge in the frame, as the painter snaps it.
fn cellLeft(term: *TerminalWidget, col: usize) usize {
    const fit = term.last_fit.?;
    const cw: f32 = @as(f32, @floatFromInt(term.painter.?.metrics().cell_w)) * fit.scale;
    return @intFromFloat(@round(@as(f32, @floatFromInt(fit.x)) + @as(f32, @floatFromInt(col)) * cw));
}

fn rowMiddle(term: *TerminalWidget, row: usize) usize {
    const fit = term.last_fit.?;
    const ch: f32 = @as(f32, @floatFromInt(term.painter.?.metrics().cell_h)) * fit.scale;
    return @intFromFloat(@round(@as(f32, @floatFromInt(fit.y)) + (@as(f32, @floatFromInt(row)) + 0.5) * ch));
}

test "block characters meet with no seam at an odd cell width" {
    // Noto Sans Mono, the usual monospace face, draws its full block
    // narrower than the cell it rounds up to.
    const rig = try Rig.open("[font]\nfamily = [\"Noto Sans Mono\"]\n");
    defer rig.close();
    const term = try rig.newSession();
    try testing.expectEqual(@as(c_int, 1), c.gtk_widget_get_scale_factor(term.area));
    try testing.expectEqualStrings("Noto Sans Mono", std.mem.span(term.fonts.set.primary().handles[0].face.*.family_name));

    // An odd cell width, where half a cell can't be a whole pixel.
    var steps: usize = 0;
    while (term.painter.?.metrics().cell_w % 2 == 0) : (steps += 1) {
        if (steps == 8) return error.TestNoOddCellWidth;
        rig.win.?.run(.{ .action = .font_increase });
        try nextFrame(term);
    }

    try rig.probe(term, "alt-logo");
    try waitGridded(rig, term);
    const frame = try Pixels.read(term.area);
    defer frame.deinit();
    try frame.capture("block-characters-odd-cell-width.png");
    const fg = rig.win.?.theme.foreground;
    var buf: [64 * 1024]u8 = undefined;
    const text = screenText(term, &buf);
    var full: [8][16]bool = @splat(@splat(false));
    var rows = std.mem.splitScalar(u8, text, '\n');
    var row: usize = 0;
    while (rows.next()) |line| : (row += 1) {
        if (row == full.len) break;
        var it = (try std.unicode.Utf8View.init(line)).iterator();
        var col: usize = 0;
        while (it.nextCodepoint()) |cp| : (col += 1) {
            if (col == full[row].len) break;
            full[row][col] = cp == 0x2588;
        }
    }
    // Across each run of full blocks, every pixel column at the row's
    // middle is the foreground; down each pair of full blocks stacked in a
    // column, every pixel row at the column's middle is too.
    var runs: usize = 0;
    var stacks: usize = 0;
    var seams: usize = 0;
    for (full, 0..) |cols, r| {
        var col: usize = 0;
        while (col < cols.len) {
            if (!cols[col]) {
                col += 1;
                continue;
            }
            const start = col;
            while (col < cols.len and cols[col]) col += 1;
            runs += 1;
            const y = rowMiddle(term, r);
            for (cellLeft(term, start)..cellLeft(term, col)) |x| if (frame.at(x, y) != fg) {
                seams += 1;
                std.debug.print("row {d}: pixel column {d} across the full blocks of cells {d}..{d} draws #{x:0>6}, not #{x:0>6}\n", .{ r, x, start, col, frame.at(x, y), fg });
            };
        }
        if (r + 1 == full.len) continue;
        for (cols, full[r + 1], 0..) |here, below, cl| if (here and below) {
            stacks += 1;
            const x = (cellLeft(term, cl) + cellLeft(term, cl + 1)) / 2;
            for (rowMiddle(term, r)..rowMiddle(term, r + 1)) |y| if (frame.at(x, y) != fg) {
                seams += 1;
                std.debug.print("column {d}: pixel row {d} down the full blocks of rows {d} and {d} draws #{x:0>6}, not #{x:0>6}\n", .{ cl, y, r, r + 1, frame.at(x, y), fg });
            };
        };
    }
    try testing.expectEqual(@as(usize, 2), runs);
    try testing.expectEqual(@as(usize, 3), stacks);
    try testing.expectEqual(@as(usize, 0), seams);
}

test "a program's Kitty image draws at its cell, over the text at z 0 and under it below 0, a PNG too, sent again draws its new pixels from its first frame, survives a reattach, a deleted image leaves its cell to the background, and a Unicode placeholder's image draws from its first frame" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    const s = term.pane.session;
    const b = term.pane.block;
    const first = term.pane.stats.serial;
    try rig.probe(term, "image");
    try waitHeld(term, 2);
    // z 0 draws over the block; z -1 under it, so the block's own
    // foreground shows at (0,1), and the PNG's green at (1,1).
    try testing.expectEqual(@as(u24, 0xff0000), try cellColour(term, 0, 0));
    try testing.expectEqual(rig.win.?.theme.foreground, try cellColour(term, 0, 1));
    try testing.expectEqual(@as(u24, 0x00ff00), try cellColour(term, 1, 1));

    // The program sends the first image again, same id, new pixels: the
    // first draw of its new generation draws it, never the cell under it
    // for a frame, as Ghostty uploads an image before the frame that places
    // it draws (drawFrame in Ghostty's renderer/generic.zig).
    try firstDraw(rig, term, "r");
    try testing.expectEqual(@as(u24, 0x0000ff), try cellColour(term, 0, 0));
    try testing.expectEqual(@as(u24, 0x00ff00), try cellColour(term, 1, 1));

    // A font reload keeps the renderer and its textures: the first draw
    // after it draws both images.
    const draws = term.stats.draws;
    term.reloadFonts(term.px);
    try rig.until(.{ .drew = .{ .term = term, .from = draws } });
    try testing.expectEqual(@as(u24, 0x0000ff), try cellColour(term, 0, 0));
    try testing.expectEqual(@as(u24, 0x00ff00), try cellColour(term, 1, 1));

    // Attach again: the snapshot carries both images, and the new pane
    // draws them from its own textures, with the font set the old one
    // drew with: a switch opens no font again.
    const drew_with = term.fonts.set;
    _ = try rig.newSession();
    rig.win.?.showSession(rig.host(), s);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = b } });
    const again = rig.findPane(null, b, true).?;
    try testing.expectEqual(drew_with, again.fonts.set);
    try testing.expect(again.pane.stats.serial != first);
    try waitHeld(again, 2);
    try testing.expectEqual(@as(u24, 0x00ff00), try cellColour(again, 1, 1));

    // Delete every image: the cell goes back to the background, and the
    // renderer holds no texture.
    rig.write(again, "d");
    try waitHeld(again, 0);
    try testing.expectEqual(rig.win.?.theme.background, try cellColour(again, 1, 1));

    try firstDraw(rig, again, "p");
    try testing.expectEqual(@as(usize, 1), again.gl.?.images.count());
    try testing.expectEqual(@as(u24, 0xff00ff), try cellColour(again, 0, 5));
}

fn waitHeld(term: *TerminalWidget, n: usize) !void {
    const Held = struct {
        term: *TerminalWidget,
        n: usize,
        fn reached(h: @This()) bool {
            return if (h.term.gl) |gl| gl.images.count() == h.n else false;
        }
    };
    try test_pointer.spinUntil(Held{ .term = term, .n = n }, Held.reached);
}

/// Sends key to the probe and waits for the first draw of an image
/// generation the pane's renderer didn't hold before.
fn firstDraw(rig: *Rig, term: *TerminalWidget, key: []const u8) !void {
    const Fresh = struct {
        term: *TerminalWidget,
        old: [4]u64 = @splat(0),
        fn reached(f: *const @This()) bool {
            var keys = f.term.gl.?.images.keyIterator();
            while (keys.next()) |k| if (std.mem.indexOfScalar(u64, &f.old, k.*) == null) return true;
            return false;
        }
    };
    var fresh: Fresh = .{ .term = term };
    var held = term.gl.?.images.keyIterator();
    for (&fresh.old) |*old| old.* = (held.next() orelse break).*;
    rig.write(term, key);
    try test_pointer.spinUntil(&fresh, Fresh.reached);
}

fn cellColour(term: *TerminalWidget, col: usize, row: usize) !u24 {
    const frame = try Pixels.over(term.theme.background, term.area);
    defer frame.deinit();
    const at = cellCentre(term, col, row);
    return frame.at(@intFromFloat(at[0]), @intFromFloat(at[1]));
}

pub fn cellCentre(term: *TerminalWidget, col: usize, row: usize) [2]f32 {
    return .{ @floatFromInt((cellLeft(term, col) + cellLeft(term, col + 1)) / 2), @floatFromInt(rowMiddle(term, row)) };
}

pub fn pointAtCell(pointer: test_pointer.Pointer, term: *TerminalWidget, col: usize, row: usize) !void {
    const at = cellCentre(term, col, row);
    try pointer.moveTo(term.area, at[0], at[1]);
    try test_pointer.waitContains(motionOf(term), true);
}

/// The pane's motion controller, whose contains-pointer says the pointer
/// has crossed onto it.
pub fn motionOf(term: *TerminalWidget) *c.GtkEventController {
    for (term.controllers) |controller| if (c.g_type_check_instance_is_a(@ptrCast(@alignCast(controller)), c.gtk_event_controller_motion_get_type()) != 0) return controller;
    unreachable;
}

/// The text this process last put on `clipboard`, or "".
pub fn localText(clipboard: *c.GdkClipboard, buf: []u8) []const u8 {
    const provider = c.gdk_clipboard_get_content(clipboard) orelse return "";
    var value = std.mem.zeroes(c.GValue);
    _ = c.g_value_init(&value, c.G_TYPE_STRING);
    defer c.g_value_unset(&value);
    if (c.gdk_content_provider_get_value(provider, &value, null) == 0) return "";
    const text = std.mem.span(c.g_value_get_string(&value) orelse return "");
    const n = @min(text.len, buf.len);
    @memcpy(buf[0..n], text[0..n]);
    return buf[0..n];
}

pub const ClipboardHolds = struct {
    clipboard: *c.GdkClipboard,
    want: []const u8,
    pub fn reached(s: @This()) bool {
        var buf: [64]u8 = undefined;
        return std.mem.eql(u8, localText(s.clipboard, &buf), s.want);
    }
};

fn dragSelects(pointer: test_pointer.Pointer, term: *TerminalWidget, from: usize, to: usize, clipboard: *c.GdkClipboard, want: []const u8) !void {
    const start = cellCentre(term, from, 0);
    try pointer.moveTo(term.area, start[0], start[1]);
    try pointer.press();
    try pointer.moveTo(term.area, @floatFromInt(cellLeft(term, to + 1) - 1), start[1]);
    try pointer.release();
    try test_pointer.spinUntil(ClipboardHolds{ .clipboard = clipboard, .want = want }, ClipboardHolds.reached);
}

pub fn selectionOf(term: *TerminalWidget) ?@import("../term/model.zig").SelectionRange {
    const shared = term.pane.shared.lock();
    defer term.pane.shared.unlock();
    return shared.viewport.?.selection;
}

fn fingerPerRow(term: *TerminalWidget) f64 {
    const placed = term.last_fit.?;
    return @as(f64, @floatFromInt(placed.cell_h)) * placed.scale / @as(f64, @floatFromInt(c.gtk_widget_get_scale_factor(term.area))) / desk_pointer.finger_gain;
}

pub fn waitBack(term: *TerminalWidget, rows: u32) !void {
    const Back = struct {
        term: *TerminalWidget,
        rows: u32,
        fn by(t: *TerminalWidget) u32 {
            const shared = t.pane.shared.lock();
            defer t.pane.shared.unlock();
            return shared.viewport.?.effective_distance;
        }
        fn reached(s: @This()) bool {
            return if (s.rows == 0) by(s.term) == 0 else by(s.term) >= s.rows;
        }
    };
    test_pointer.spinUntil(Back{ .term = term, .rows = rows }, Back.reached) catch |err| {
        std.debug.print("timed out {d} rows back, waiting for {d}\n", .{ Back.by(term), rows });
        return err;
    };
    try testing.expectEqual(rows, Back.by(term));
}

const Sent = struct {
    h: *store_mod.Host,
    method: []const u8,
    since: u64,
    n: usize = 1,
    fn reached(s: @This()) bool {
        return test_rig.records(s.h, .call, s.method, s.since) >= s.n;
    }
};

fn keysAnswered(h: *store_mod.Host) bool {
    return !h.awaits("block.event");
}

fn scrollBack(pointer: test_pointer.Pointer, term: *TerminalWidget) !void {
    try pointer.finger(-2.6 * fingerPerRow(term));
    try waitBack(term, 2);
}

test "a finger scrolls history by its pixels, the part of a row left over kept until it lifts; what the person sends the program brings a scrolled view back to the bottom with no part of a row kept: a key, text an input method commits, Send Key, a paste, which keeps the selection, and Return; a modifier, Caps Lock, Copy, another client's Send Key, output, a composition and copy mode leave it; then in the alternate screen with a program that takes no mouse: the wheel is arrow keys, 3 to a notch, and a finger's lines are arrow keys too, a drag selects into PRIMARY, and the clipboard too with copy-on-select, which shines; the selection takes its configured colour with rounded corners, Copy's chord keeps it and a typed key ends it, and a middle click pastes PRIMARY; a paste over the host's limit says so and isn't sent" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = rig.win.? });
    const term = try rig.newSession();
    rig.write(term, "seq 1 200; echo d''one\r");
    try waitScreen(term, "done");
    const pointer = try test_pointer.Pointer.start(rig.win.?.window);
    defer pointer.stop();
    try pointAtCell(pointer, term, 10, 5);
    const row = fingerPerRow(term);
    try pointer.finger(-2.5 * row);
    try waitBack(term, 2);
    try pointer.finger(-0.6 * row);
    try waitBack(term, 3);
    try pointer.finger(-0.6 * row);
    try pointer.lift();
    try nextFrame(term);
    try pointer.finger(-0.6 * row);
    try pointer.finger(-2.0 * row);
    try waitBack(term, 5);
    try pointer.finger(20 * row);
    try waitBack(term, 0);
    const win = rig.win.?;
    const long: [1 << 20:0]u8 = @splat('x');
    c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(term.area).?, &long);
    win.run(.{ .action = .paste });
    _ = try rig.expectToast(.{ .call_failed = .paste }, "Paste is too large.", "This host takes up to 1 MB at a time.");
    c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(term.area).?, "pasted");
    try scrollBack(pointer, term);
    try keyboard.press("ctrl");
    try keyboard.press("[CapsLock]");
    try keyboard.press("ctrl+shift+c");
    win.run(.{ .action = .send_key, .key = "space", .remote = true });
    try test_pointer.spinUntil(rig.host(), keysAnswered);
    rig.write(term, "echo two\r");
    try waitBack(term, 4);
    try pointer.finger(-row);
    try waitBack(term, 5);
    for ([_][]const u8{ "x", "ctrl+u" }) |chord| {
        try keyboard.press(chord);
        try waitBack(term, 0);
        try scrollBack(pointer, term);
    }
    term.calls.key(term.calls.ctx, term, .{ .key = "quote", .composing = true });
    try pointer.finger(-row);
    try waitBack(term, 3);
    c.g_signal_emit_by_name(term.im, "commit", "\u{e9}");
    try waitBack(term, 0);
    try waitScreen(term, "\u{e9}");
    try scrollBack(pointer, term);
    win.run(.{ .action = .send_key, .key = "ctrl+u" });
    try waitBack(term, 0);
    try scrollBack(pointer, term);
    win.run(.{ .action = .select_all });
    try keyboard.press("ctrl+shift+v");
    try waitBack(term, 0);
    try waitScreen(term, "pasted");
    try testing.expect(selectionOf(term) != null);
    win.run(.{ .action = .copy_mode_enter });
    try keyboard.press("ctrl+y");
    try waitBack(term, 1);
    const pasted_from = rig.store.now();
    win.run(.{ .action = .paste });
    try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "block.event", .since = pasted_from }, Sent.reached);
    try keyboard.press("ctrl+y");
    try waitBack(term, 2);
    try keyboard.press("escape");
    try waitBack(term, 0);
    try scrollBack(pointer, term);
    try keyboard.press("return");
    try waitBack(term, 0);
    try rig.probe(term, "alt");
    try pointAtCell(pointer, term, 10, 5);
    try pointer.wheel(1);
    try waitCount(term, "\\x1b[B", 3);
    try pointer.wheel(-1);
    try waitCount(term, "\\x1b[A", 3);
    try pointer.finger(2.5 * row);
    try waitCount(term, "\\x1b[B", 5);
    const primary = c.gdk_display_get_primary_clipboard(c.gtk_widget_get_display(term.area)).?;
    const clipboard = c.gdk_display_get_clipboard(c.gtk_widget_get_display(term.area)).?;
    c.gdk_clipboard_set_text(clipboard, "clip-before");
    try dragSelects(pointer, term, 0, 8, primary, "probe alt");
    // The copy that set PRIMARY left the clipboard alone.
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("clip-before", localText(clipboard, &buf));
    try pointer.send("button 274 1\n");
    try pointer.send("button 274 0\n");
    // The paste is the fence: block.event runs in order, so every arrow
    // either notch made is in before it.
    try waitScreen(term, "got b'probe alt'");
    try rig.apply("[selection]\ncopy-on-select = true\nbackground = \"#ff0000\"\n");
    try dragSelects(pointer, term, 10, 14, clipboard, "ready");
    try testing.expectEqualStrings("ready", localText(primary, &buf));
    // The copy to the clipboard shines, and the shine ends.
    const Shine = struct {
        term: *TerminalWidget,
        on: bool,
        fn reached(s: @This()) bool {
            return (s.term.shine_ms != null) == s.on;
        }
    };
    try test_pointer.spinUntil(Shine{ .term = term, .on = true }, Shine.reached);
    // The shine's last tick drew the frame without it.
    try test_pointer.spinUntil(Shine{ .term = term, .on = false }, Shine.reached);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try frame.capture("wheel-arrows-and-primary-alternate-screen.png");
        // "ready" sits on the configured background, its corner pixel left
        // out by the rounding and the pixels beside it in.
        const left = cellLeft(term, 10);
        const top: usize = @intCast(term.last_fit.?.y);
        try testing.expectEqual(@as(u24, 0xff0000), frame.at(left + 1, top));
        try testing.expectEqual(@as(u24, 0xff0000), frame.at(left, top + 1));
        try testing.expect(frame.at(left, top) != 0xff0000);
    }
    // Copy's chord keeps the selection: its Ctrl and Shift type nothing, and
    // nom runs its c. A typed key ends it, as Ghostty's
    // selection-clear-on-typing does.
    c.gdk_clipboard_set_text(clipboard, "clip-before");
    try keyboard.press("ctrl+shift+c");
    try test_pointer.spinUntil(ClipboardHolds{ .clipboard = clipboard, .want = "ready" }, ClipboardHolds.reached);
    try nextFrame(term);
    try testing.expect(selectionOf(term) != null);
    try keyboard.press("x");
    try waitScreen(term, "got b'x'");
    try testing.expect(selectionOf(term) == null);
    rig.write(term, "q");
    try testing.expectEqual(@as(usize, 5), count(term, "\\x1b[B"));
    try testing.expectEqual(@as(usize, 3), count(term, "\\x1b[A"));
}

test "a drag, the wheel and a finger's lines on a program that asks for the mouse reach it at their cells, and select nothing here, a scrolled view staying put under a click; Alt+drag reaches it from a pane alone in its tab, and in a tab of two an Alt+click reaches it whole at the release" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const term = try rig.newSession();
    rig.write(term, "seq 1 200; echo d''one\r");
    try waitScreen(term, "done");
    try rig.probe(term, "track");
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const to = cellCentre(term, 8, 3);
    try pointAtCell(pointer, term, 2, 3);
    const pressed_from = rig.store.now();
    try pointer.press();
    try waitScreen(term, "\\x1b[<0;3;4M");
    try test_pointer.spinUntil(term.area, test_pointer.dragArmed);
    try pointer.moveTo(term.area, to[0], to[1]);
    try waitScreen(term, "\\x1b[<32;9;4M");
    try pointer.release();
    try waitScreen(term, "\\x1b[<0;9;4m");
    // The drag a local selection would take: none was made.
    try nextFrame(term);
    const selection = selectionOf(term);
    // The wheel at the drag's end: a notch each way, three lines each, at
    // that cell; a click after is the fence for the count.
    try pointer.wheel(1);
    try waitCount(term, "\\x1b[<65;9;4M", 3);
    try pointer.wheel(-1);
    try waitCount(term, "\\x1b[<64;9;4M", 3);
    try pointer.finger(-2.5 * fingerPerRow(term));
    try waitCount(term, "\\x1b[<64;9;4M", 5);
    try pointer.press();
    try pointer.release();
    try waitCount(term, "\\x1b[<0;9;4m", 2);
    try nextFrame(term);
    try Pixels.save(term.area, "drag-and-wheel-to-program-no-selection.png");
    term.pane.send(.{ .scroll = -2 });
    try waitBack(term, 2);
    try pointer.press();
    try pointer.release();
    try waitCount(term, "\\x1b[<0;9;4m", 3);
    try waitBack(term, 2);
    rig.write(term, "q");
    try testing.expect(selection == null);
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.drag", pressed_from));
    try testing.expectEqual(@as(usize, 3), count(term, "\\x1b[<65;9;4M"));
    try testing.expectEqual(@as(usize, 5), count(term, "\\x1b[<64;9;4M"));

    const alone = try rig.newSession();
    try rig.probe(alone, "track");
    try rig.keyboard().hold("alt");
    try pointAtCell(pointer, alone, 2, 3);
    try pointer.press();
    try waitScreen(alone, "\\x1b[<8;3;4M");
    const beyond = cellCentre(alone, 8, 3);
    try pointer.moveTo(alone.area, beyond[0], beyond[1]);
    try waitScreen(alone, "\\x1b[<40;9;4M");
    try pointer.release();
    try waitScreen(alone, "\\x1b[<8;9;4m");
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    try waitView(rig, Is.notFocused, alone.pane.block);
    try waitGridded(rig, alone);
    try pointAtCell(pointer, alone, 2, 3);
    const from = rig.store.now();
    try pointer.press();
    const Held = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.latched == .carry;
        }
    };
    try test_pointer.spinUntil(alone, Held.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.focus_block", from));
    try testing.expectEqual(@as(usize, 0), rig.sent("block.event", from));
    try pointer.release();
    try waitCount(alone, "\\x1b[<8;3;4M", 2);
    try waitCount(alone, "\\x1b[<8;3;4", 3);
    try waitView(rig, Is.focused, alone.pane.block);
    try rig.keyboard().lift("alt");
    rig.write(alone, "q");
}

fn waitHover(term: *TerminalWidget, want: ?links.Span) !void {
    const Hover = struct {
        term: *TerminalWidget,
        want: ?links.Span,
        fn reached(s: @This()) bool {
            return std.meta.eql(s.term.hover, s.want);
        }
    };
    try test_pointer.spinUntil(Hover{ .term = term, .want = want }, Hover.reached);
}

fn underlined(term: *TerminalWidget, frame: Pixels, row: usize, end: usize) usize {
    const fit = term.last_fit.?;
    const m = term.painter.?.metrics();
    const top: f32 = @round(@as(f32, @floatFromInt(fit.y)) + @as(f32, @floatFromInt(row)) * @as(f32, @floatFromInt(m.cell_h)) * fit.scale);
    const y: usize = @intFromFloat(top + @round(@as(f32, @floatFromInt(m.underline)) * fit.scale));
    var n: usize = 0;
    for (0..end) |col| {
        const x = (cellLeft(term, col) + cellLeft(term, col + 1)) / 2;
        if (frame.at(x, y) == term.theme.foreground) n += 1;
    }
    return n;
}

fn cursorName(widget: *c.GtkWidget) []const u8 {
    const cursor = c.gtk_widget_get_cursor(widget) orelse return "";
    const name: [*c]const u8 = c.gdk_cursor_get_name(cursor);
    return if (name != null) std.mem.span(name) else "";
}

test "ctrl over a link underlines it under a pointing hand, and a ctrl+click opens it though the program takes the mouse, a wrapped one whole from its second row; a path printed on this computer is refused; a plain click is the program's and opens nothing; rex open from this computer opens a sign-in link with no forward, from a detached block too, refuses a file from a block that is no terminal or with no session, and opens nothing while nom's window is behind or Remote Control is off" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = rig.win.? });
    var opened: test_rig.Opened = .{};
    opened.installFiles(rig.win.?);
    const term = try rig.newSession();
    try rig.probe(term, "link-track-wrap");
    const pointer = try test_pointer.Pointer.start(rig.win.?.window);
    defer pointer.stop();
    const at = cellCentre(term, 2, 0);
    try pointAtCell(pointer, term, 2, 0);
    try testing.expect(term.hover == null);
    // Ctrl alone, the pointer still: the OSC 8 link under it is underlined.
    try keyboard.hold("ctrl");
    try waitHover(term, .{ .row = 0, .x_start = 0, .x_end = 8 });
    try testing.expectEqualStrings("pointer", cursorName(term.area));
    try nextFrame(term);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try frame.capture("link-hover-ctrl-underline.png");
        try testing.expectEqual(@as(usize, 8), underlined(term, frame, 0, 8));
    }
    try pointer.press();
    try pointer.release();
    try opened.wait(1);
    try keyboard.lift("ctrl");
    try waitHover(term, null);
    try testing.expectEqualStrings("", cursorName(term.area));
    try nextFrame(term);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try testing.expectEqual(@as(usize, 0), underlined(term, frame, 0, 8));
    }
    const path = cellCentre(term, 20, 0);
    try pointer.moveTo(term.area, path[0], path[1]);
    try keyboard.hold("ctrl");
    try waitHover(term, .{ .row = 0, .x_start = 18, .x_end = 37 });
    try pointer.press();
    try pointer.release();
    try keyboard.lift("ctrl");
    _ = try rig.expectToast(.link_failed, "Couldn't open link", "nom opens a file link only from a terminal on another computer, by downloading the file.");
    try pointer.moveTo(term.area, at[0], at[1]);
    try pointer.press();
    try pointer.release();
    try waitScreen(term, "\\x1b[<0;3;1m");
    const cols: usize = term.grid[0];
    const lead = "https://example.org/wrapped/";
    try pointAtCell(pointer, term, 3, 2);
    try keyboard.hold("ctrl");
    try waitHover(term, .{ .row = 1, .x_start = 0, .x_end = lead.len, .rows = 2 });
    try nextFrame(term);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try frame.capture("link-hover-wrapped-underline.png");
        try testing.expectEqual(cols, underlined(term, frame, 1, cols));
        try testing.expectEqual(lead.len, underlined(term, frame, 2, cols));
    }
    try pointer.press();
    try pointer.release();
    try opened.wait(2);
    try keyboard.lift("ctrl");
    var wrapped_buf: [1024]u8 = undefined;
    const wrapped = wrapped_buf[0 .. lead.len + cols];
    @memset(wrapped, 'w');
    @memcpy(wrapped[0..lead.len], lead);
    try testing.expectEqualStrings(wrapped, opened.urls.items[1]);
    rig.write(term, "q");
    try testing.expectEqual(@as(usize, 2), opened.urls.items.len);
    try testing.expectEqualStrings("https://example.org/osc", opened.urls.items[0]);
    // The ctrl+click reached no program: its report would carry ctrl, 16.
    try testing.expectEqual(@as(usize, 0), count(term, "\\x1b[<16;"));
    try testing.expectEqual(@as(usize, 1), count(term, "\\x1b[<0;3;1M"));

    const win = rig.win.?;
    const s = term.pane.session;
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    const file_url = "file:///nom-none";

    const lone = term.pane.block;
    _ = rig.host().callWith("session.new_split", .{ .session_id = s, .anchor_id = lone, .direction = "vertical", .side = "after", .layout = .{ .block = .{ .flavor = "com.superlogical.fs.browser" } }, .focus = true }, .none);
    try waitView(rig, Is.notFocused, lone);
    const parked = shownWindow(rig).?.focused_block_id.?;
    try other.call("session.detach_block", .{ .session_id = s, .block_id = parked });
    try test_pointer.spinUntil(Parked{ .h = rig.host(), .s = s, .b = parked }, Parked.reached);
    const auth = "https://example.invalid/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A9%2Fcb";
    try test_rig.rexOpen(other, rig.host(), s, parked, .{ .url = auth, .forward = .{ .port = 9, .host = "localhost", .address = "127.0.0.1" } });
    try opened.wait(3);
    try testing.expectEqualStrings(auth, opened.urls.items[2]);
    try testing.expectEqual(@as(usize, 0), win.fwd.children.items.len);

    const started = win.download_serial;
    try testing.expectError(error.TestCallFailed, test_rig.rexOpen(other, rig.host(), s, parked, .{ .url = file_url }));
    try testing.expectEqual(started, win.download_serial);
    try testing.expectError(error.TestCallFailed, other.call("client.perform", .{ .client_id = rig.host().client_id.?, .action = "client.url.open", .args = .{ .url = file_url } }));
    try testing.expectEqual(started, win.download_serial);

    const front = c.gtk_window_new().?;
    c.gtk_window_present(@ptrCast(front));
    try rig.until(.{ .inactive = win });
    try testing.expectError(error.TestCallFailed, test_rig.rexOpen(other, rig.host(), s, term.pane.block, .{ .url = auth }));
    try testing.expectEqual(@as(usize, 3), opened.urls.items.len);
    try testing.expectError(error.TestCallFailed, test_rig.rexOpen(other, rig.host(), s, term.pane.block, .{ .url = file_url }));
    try testing.expectEqual(started, win.download_serial);
    c.gtk_window_destroy(@ptrCast(front));
    try rig.until(.{ .active = win });

    win.cfg.config.remote_control = false;
    try testing.expectError(error.TestCallFailed, test_rig.rexOpen(other, rig.host(), s, term.pane.block, .{ .url = auth }));
    try testing.expectEqual(@as(usize, 3), opened.urls.items.len);
}

test "a ctrl+click on a link to another app asks first; Open opens it once, Always Open trusts its scheme in the preferences, and then it opens without asking; a scheme with no app, or a link with none, asks with no app named; rex open's asks and is refused the same way" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    try rig.until(.{ .active = rig.win.? });
    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    const term = try rig.newSession();
    try rig.probe(term, "link");
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    for ([_]u32{ links_mod.open_once, links_mod.always_open }, 1..) |answer, n| {
        try @import("transfer_display_test.zig").ctrlClickOn(keyboard, pointer, term, "ssh-link");
        const ask = try rig.expectToast(.{ .link_ask = n }, "Open link in Terminal?", "ssh://example.invalid/");
        try testing.expectEqual(n - 1, opened.urls.items.len);
        try testing.expectEqual(@as(usize, 0), win.choices.trusted.items.len);
        const row = win.toasts.rowOf(ask.key) orelse return error.TestNoToastRow;
        const button = row.buttons[if (answer == links_mod.always_open) 0 else 1];
        try pointer.click(button);
        try opened.wait(n);
    }
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try rig.until(.saved);
    const path = try prefs.path(arena.allocator());
    const saved = prefs.load(arena.allocator(), path).prefs;
    try testing.expectEqual(@as(usize, 1), saved.trusted_links.len);
    try testing.expectEqualStrings("org.gnome.Terminal.desktop", saved.trusted_links[0].app);
    try @import("transfer_display_test.zig").ctrlClickOn(keyboard, pointer, term, "ssh-link");
    try opened.wait(3);
    rig.write(term, "q");
    for (win.toasts.queue.items.items) |t| try testing.expect(t.key != .link_ask);
    for (opened.urls.items) |url| try testing.expectEqualStrings("ssh://example.invalid/", url);

    // GIO's own lookup: a scheme no app takes, and a link with no scheme,
    // which GIO would refuse without ever answering.
    try waitScreen(term, "probe done");
    win.opener.app = (@import("window.zig").Opener{}).app;
    rig.write(term, "clear; printf '\\033]8;;nom-none:x\\033\\\\%s\\033]8;;\\033\\\\ \\033]8;;bare\\033\\\\%s\\033]8;;\\033\\\\\\n' NO\"\"NE BA\"\"RE\r");
    try waitScreen(term, "NONE BARE");
    for ([_][]const u8{ "NONE", "BARE" }, [_][]const u8{ "nom-none:x", "bare" }, 3..) |needle, url, serial| {
        try @import("transfer_display_test.zig").ctrlClickOn(keyboard, pointer, term, needle);
        _ = try rig.expectToast(.{ .link_ask = serial }, "Open link?", url);
    }
    try testing.expectEqual(@as(usize, 3), opened.urls.items.len);

    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    try test_rig.rexOpen(other, rig.host(), term.pane.session, term.pane.block, .{ .url = "nom-none:y" });
    _ = try rig.expectToast(.{ .link_ask = 5 }, "Open link?", "nom-none:y");
    win.cfg.config.links.open_apps = .never;
    try testing.expectError(error.TestCallFailed, test_rig.rexOpen(other, rig.host(), term.pane.session, term.pane.block, .{ .url = "nom-none:z" }));
    _ = try rig.expectToast(.link_failed, "Couldn't open link", "nom is set to never open links that launch other apps.");
    try testing.expectEqual(@as(usize, 3), opened.urls.items.len);
}

test "a program that asks for focus reports hears its pane lose the keyboard to a split, to another window and to another session, and take it back, once each" {
    // The seat's keyboard: without one the compositor activates no window.
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const term = try rig.newSession();
    try rig.probe(term, "focus");
    // A split beside it takes the keyboard: the program hears focus out.
    win.run(.{ .action = .split_right });
    try waitScreen(term, "got b'\\x1b[O'");
    // That out is rex's own; the press waits for nom to show the split's
    // focus, or nom finds the pane focused and asks nothing.
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block, .is = false }, test_rig.Focus.reached);
    // A click on it takes the keyboard back: focus in.
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try pointAtCell(pointer, term, 2, 2);
    try pointer.press();
    try pointer.release();
    try waitScreen(term, "got b'\\x1b[I'");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block }, test_rig.Focus.reached);
    // rex reports a move of the session's focus itself; another window
    // taking the keyboard only nom sees. The program hears out, then in
    // when the desk's window is active again.
    const lost = try test_rig.logCount("desk-window active=false");
    const gained = try test_rig.logCount("desk-window active=true");
    const other = c.gtk_window_new().?;
    c.gtk_window_present(@ptrCast(other));
    try waitCount(term, "\\x1b[O", 2);
    try testing.expectEqual(lost + 1, try test_rig.logCount("desk-window active=false"));
    c.gtk_window_destroy(@ptrCast(other));
    try waitCount(term, "\\x1b[I", 2);
    try testing.expectEqual(gained + 1, try test_rig.logCount("desk-window active=true"));
    // Another session shown: the pane goes while its block lives on, and
    // rex's focus in its session stays. The program hears out as it goes,
    // and in when its pane is back with the keyboard.
    const block = try Block.of(rig, term);
    _ = try rig.newSession();
    win.showSession(rig.host(), block.session);
    const back = try block.shown(rig);
    try waitCount(back, "\\x1b[O", 3);
    try waitCount(back, "\\x1b[I", 3);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = block.block }, test_rig.Focus.reached);
    // Send Key runs in order with the reports: once its key is in, every
    // report sent before it is too, and each change was heard once, though
    // rex and nom both report a move of the session's focus.
    win.run(.{ .action = .send_key, .key = "z" });
    try waitScreen(back, "got b'z'");
    rig.write(back, "q");
    try testing.expectEqual(@as(usize, 3), count(back, "\\x1b[O"));
    try testing.expectEqual(@as(usize, 3), count(back, "\\x1b[I"));
}

const Lands = struct {
    rig: *Rig,
    tab: api.WindowId,
    block: api.BlockId,
    fn reached(l: Lands) bool {
        const w = shownWindow(l.rig) orelse return false;
        const f = l.rig.win.?.tabs.focused orelse return false;
        return w.window_id.?.eql(l.tab) and f.eql(l.block) and l.rig.win.?.follow == null and l.rig.win.?.history.landing == null;
    }
    fn pressed(rig: *Rig, pointer: test_pointer.Pointer, button: *c.GtkWidget, tab: api.WindowId, block: api.BlockId) !void {
        try test_pointer.spinUntil(Lit{ .button = button }, Lit.reached);
        try pointer.click(button);
        try test_pointer.spinUntil(Lands{ .rig = rig, .tab = tab, .block = block }, reached);
    }
    fn after(rig: *Rig, action: @import("../desk/actions.zig").Action, tab: api.WindowId, block: api.BlockId) !void {
        rig.win.?.run(.{ .action = action });
        try test_pointer.spinUntil(Lands{ .rig = rig, .tab = tab, .block = block }, reached);
    }
};

/// A Back press has been answered and its landing is done.
const Settled = struct {
    rig: *Rig,
    since: u64,
    fn reached(s: Settled) bool {
        const win = s.rig.win.?;
        return s.rig.sent("focus_history.reverse", s.since) >= 1 and win.follow == null and win.history.landing == null;
    }
};

const Lit = struct {
    button: *c.GtkWidget,
    want: bool = true,
    fn reached(l: Lit) bool {
        return (c.gtk_widget_get_mapped(l.button) != 0 and c.gtk_widget_get_sensitive(l.button) != 0) == l.want;
    }
};

test "Navigate Back steps through rex's focus history into another session without asserting a tab, the person's taking the tab it lands on, Forward returns where each Back started, and a press or any action but opening the palette ends the way forward, as Back on another host does" {
    const rig = try Rig.open("[sidebar]\nback-forward-buttons = true\n");
    defer rig.close();
    const win = rig.win.?;
    const h = rig.host();
    const first = (try rig.newSession()).pane;
    const s = first.session;
    const ab = first.block;
    const tab1 = shownWindow(rig).?.window_id.?;
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = ab, .is = false }, test_rig.Focus.reached);
    const b = win.tabs.focused.?;
    const second = (try rig.newSession()).pane;
    const s2 = second.session;
    const cb = second.block;
    const tab2 = shownWindow(rig).?.window_id.?;
    // This client's focus moves B, A, C, in order, before any Back: they
    // and focus_history.reverse run in order.
    for ([_]api.BlockId{ b, ab, cb }, [_]api.SessionId{ s, s, s2 }) |id, in| _ = h.callWith("session.focus_block", .{ .session_id = in, .block_id = id }, .none);
    // Back lands in the other session where rex moved the focus: nom shows
    // its remembered tab without asserting it, and focuses nothing.
    var from = rig.store.now();
    try Lands.after(rig, .navigate_back, tab1, ab);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.focus_window", from) + rig.sent("session.focus_block", from));
    var take_buf: [160]u8 = undefined;
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&take_buf, "claim session={f} window={f} mode=take blocks=2\n", .{ s, tab1 })));
    try Lands.after(rig, .navigate_back, tab1, b);
    try Lands.after(rig, .navigate_forward, tab1, ab);
    // After a Forward, Back goes back from where it landed.
    try Lands.after(rig, .navigate_back, tab1, b);
    try Lands.after(rig, .navigate_forward, tab1, ab);
    // Show Back and Forward Buttons: a real press on Forward lands where the
    // action does, and one on Back goes back; both are lit here.
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    from = rig.store.now();
    try Lands.pressed(rig, pointer, win.sidebar.navigation.forward, tab2, cb);
    try testing.expect(rig.sent("session.focus_window", from) == 0 and rig.sent("session.focus_block", from) == 1);
    try test_pointer.spinUntil(Lit{ .button = win.sidebar.navigation.forward, .want = false }, Lit.reached);
    try Lands.pressed(rig, pointer, win.sidebar.navigation.back, tab1, ab);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = b } });
    const tb = win.tabs.frames.get(b).?.term.?;
    try pointAtCell(pointer, tb, 2, 2);
    try pointer.press();
    try pointer.release();
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = tab1, .block = b }, Lands.reached);
    from = rig.store.now();
    win.run(.{ .action = .navigate_forward });
    try testing.expect(rig.sent("session.focus_block", from) == 0 and Lands.reached(.{ .rig = rig, .tab = tab1, .block = b }));
    // Back walks to the history's start and is dim there; Forward is lit
    // for the way it came.
    var steps: usize = 0;
    while (c.gtk_widget_get_sensitive(win.sidebar.navigation.back) != 0 and steps < 64) : (steps += 1) {
        const asked = rig.store.now();
        try pointer.click(win.sidebar.navigation.back);
        try test_pointer.spinUntil(Settled{ .rig = rig, .since = asked }, Settled.reached);
    }
    try testing.expect(steps >= 1 and steps < 64 and win.history.at_start);
    try testing.expect(c.gtk_widget_get_sensitive(win.sidebar.navigation.forward) != 0);
    win.run(.{ .action = .palette_toggle });
    try testing.expect(win.history.canForward());
    win.run(.{ .action = .palette_toggle });
    win.run(.{ .action = .font_reset });
    try testing.expect(!win.history.canForward());
    win.history.backed(.{ .session = s, .window = tab1, .block = ab }, true, 1);
    const two = try rig.second();
    win.showSession(two, try rig.sessionOn(two, "nom-two"));
    win.run(.{ .action = .navigate_back });
    try testing.expect(!win.history.canForward());
}

/// A pane's process directory once rex has said it: `block`'s, or with
/// `besides` the other pane's in the shown tab; ending in `want`.
const CwdOf = struct {
    rig: *Rig,
    block: api.BlockId,
    besides: bool = false,
    want: []const u8 = "",
    host: ?*store_mod.Host = null,
    buf: [512]u8 = undefined,
    cwd: []const u8 = "",

    fn of(rig: *Rig, block: api.BlockId, besides: bool, want: []const u8) ![]const u8 {
        const s = try a.create(CwdOf);
        s.* = .{ .rig = rig, .block = block, .besides = besides, .want = want };
        try test_pointer.spinUntil(s, reached);
        return s.cwd;
    }

    fn reached(s: *CwdOf) bool {
        for (s.rig.win.?.tabs.terms()) |fr| if (fr.block.eql(s.block) != s.besides) if ((s.host orelse s.rig.host()).factsOf(fr.block)) |f| if (f.cwd.len > 0 and std.mem.endsWith(u8, f.cwd, s.want)) {
            const n = @min(f.cwd.len, s.buf.len);
            @memcpy(s.buf[0..n], f.cwd[0..n]);
            s.cwd = s.buf[0..n];
            return true;
        };
        return false;
    }
};

test "a split's shell starts in its source pane's directory, a new tab's and a floating pane's in the pane's another client names, and a new session's in the server's home or the default folder; the startup command runs in a new session, split, tab and floating pane here, not on a second host or in a moved pane's placeholder, and reaches no nom.log line, toast, Copy Debug Info or Diagnostics label" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    // The source pane's block, read while it shows: the new tab drops the
    // pane, and its widget with it.
    const block = term.pane.block;
    const session = term.pane.session;
    const dir = std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return error.TestNoRuntimeDir);
    var line_buf: [600]u8 = undefined;
    rig.write(term, try std.fmt.bufPrint(&line_buf, "mkdir -p {s}/nom-split-dir && cd {s}/nom-split-dir\r", .{ dir, dir }));
    // rex says the shell's process moved, so the split knows where it is.
    const source = try CwdOf.of(rig, block, false, "/nom-split-dir");
    // The throwaway's prompt, the text before the typed line, names no
    // host, where zsh's default prompt would, so a capture shows none.
    try waitScreen(term, "mkdir -p");
    var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const host = std.mem.sliceTo(try std.posix.gethostname(&host_buf), '.');
    var screen_buf: [64 * 1024]u8 = undefined;
    const screen = screenText(term, &screen_buf);
    const prompt = screen[0 .. std.mem.indexOf(u8, screen, "mkdir -p") orelse return error.TestNoPrompt];
    try testing.expect(std.mem.indexOf(u8, prompt, host) == null);
    rig.win.?.run(.{ .action = .split_right });
    try testing.expectEqualStrings(source, try CwdOf.of(rig, block, true, ""));
    // So does a new tab's, once the tab shows without the source pane.
    rig.win.?.run(.{ .action = .tab_new });
    const Shown = struct {
        fn reached(s: CwdOf) bool {
            return s.rig.win.?.tabs.frames.count() == 1 and s.rig.win.?.tabs.frames.get(s.block) == null;
        }
    };
    try test_pointer.spinUntil(CwdOf{ .rig = rig, .block = block }, Shown.reached);
    try testing.expectEqualStrings(source, try CwdOf.of(rig, block, true, ""));
    // So does New Tab in Session's from the heading's menu.
    const keyed = rig.win.?.tabs.terms()[0].block;
    const pointer = try test_pointer.Pointer.start(rig.win.?.window);
    defer pointer.stop();
    try popover_test.pickFromRow(rig, pointer, .{ .kind = .session, .id = session.uuid }, "New Tab in Session");
    try test_pointer.spinUntil(CwdOf{ .rig = rig, .block = keyed }, Shown.reached);
    try testing.expectEqualStrings(source, try CwdOf.of(rig, keyed, true, ""));
    const fresh = try rig.newSession();
    const home = try CwdOf.of(rig, fresh.pane.block, false, "");
    try testing.expectEqualStrings(rig.host().factsOf(fresh.pane.block).?.home, home);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const mem = arena.allocator();
    const win = rig.win.?;
    const named = fresh.pane.block;
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = named, .is = false }, test_rig.Focus.reached);
    rig.write(fresh, try std.fmt.bufPrint(&line_buf, "cd {s}/nom-split-dir\r", .{dir}));
    _ = try CwdOf.of(rig, named, false, "/nom-split-dir");
    for ([_][]const u8{ "pane.new_floating", "client.tab.new" }) |act| {
        const focused = win.tabs.focused.?;
        try testing.expectEqualStrings(home, try CwdOf.of(rig, focused, false, ""));
        try testing.expectEqual(@as(?[2][]const u8, null), win.perform(rig.host(), .{ .call_id = "n", .action = act, .block_id = named }, mem));
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = focused, .is = false }, test_rig.Focus.reached);
        try testing.expectEqualStrings(source, try CwdOf.of(rig, win.tabs.focused.?, false, ""));
        if (win.tabs.frames.get(named) == null) break;
        win.run(.{ .action = .close });
        try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = focused }, test_rig.Focus.reached);
    }
    const folder = try std.fmt.allocPrint(mem, "{s}/nom-new-dir", .{dir});
    try std.Io.Dir.cwd().createDirPath(os.io(), folder);
    try rig.apply(try std.fmt.allocPrint(mem, "[terminal]\ndefault-folder = \"{s}\"\n", .{folder}));
    _ = try CwdOf.of(rig, (try rig.newSession()).pane.block, false, "/nom-new-dir");

    const marker = "zzsecret5825";
    try rig.apply(try std.fmt.allocPrint(mem, "[terminal]\ndefault-folder = \"{s}\"\nstartup-command = [\"sh\", \"-c\", \"echo ran-$((40+2)); exec sh\", \"{s}\"]\n", .{ folder, marker }));
    const started = try rig.newSession();
    const s = started.pane.session;
    const lone = started.pane.block;
    try waitScreen(started, "ran-42");
    _ = try CwdOf.of(rig, lone, false, "/nom-new-dir");
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = lone, .is = false }, test_rig.Focus.reached);
    const split = win.tabs.focused.?;
    try waitScreen(try paneOf(rig, s, split), "ran-42");

    const cwd = try CwdOf.of(rig, split, false, "/nom-new-dir");
    const moved_at = rig.store.now();
    win.run(.{ .action = .move_to_new_tab });
    const bare = try api.payload(mem, .{ .session_id = s, .layout = .{ .block = .{ .flavor = api.shell_flavor, .options = .{ .cwd = cwd } } }, .focus = false });
    var asked: usize = 0;
    for (rig.host().ring.held()) |run| for (run) |r| if (r.kind == .call and r.at_ns >= moved_at and std.mem.eql(u8, r.name.text(), "session.new_window")) {
        asked = r.bytes;
    };
    try testing.expectEqual(bare.len, asked);
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = 2, .blocks = 2 }, TabCount.reached);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = split }, test_rig.Focus.reached);
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = split, .is = false }, test_rig.Focus.reached);
    const tabbed = win.tabs.focused.?;
    try waitScreen(try paneOf(rig, s, tabbed), "ran-42");
    win.run(.{ .action = .new_floating });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = tabbed, .is = false }, test_rig.Focus.reached);
    try waitScreen(try paneOf(rig, s, win.tabs.focused.?), "ran-42");

    const h2 = try rig.second();
    try rig.showDrawn(h2, try rig.sessionOn(h2, "two-new"));
    const far = try rig.newSession();
    const far_session = far.pane.session;
    const far_block = far.pane.block;
    var there: CwdOf = .{ .rig = rig, .block = far_block, .want = "/nom-new-dir", .host = h2 };
    try test_pointer.spinUntil(&there, CwdOf.reached);
    _ = h2.blockCall("com.superlogical.terminal.write", far_session, far_block, .{ .data = "echo probe-$((1+1))\r" }, .none);
    try waitScreen(far, "probe-2");
    try testing.expect(std.mem.indexOf(u8, screenText(far, &screen_buf), "ran-42") == null);
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = far_block, .is = false }, test_rig.Focus.reached);
    const beside_block = win.tabs.focused.?;
    const beside = try paneOf(rig, far_session, beside_block);
    _ = h2.blockCall("com.superlogical.terminal.write", far_session, beside_block, .{ .data = "echo probe-$((1+1))\r" }, .none);
    try waitScreen(beside, "probe-2");
    try testing.expect(std.mem.indexOf(u8, screenText(beside, &screen_buf), "ran-42") == null);

    win.run(.{ .action = .diagnostics });
    const settings_window = win.settings.?;
    const diagnostics_page = settings_window.diagnostics_page.?;
    const Ticked = struct {
        fn reached(page: *@import("settings_diagnostics.zig").Page) bool {
            return page.ticks > 0;
        }
    };
    try test_pointer.spinUntil(diagnostics_page, Ticked.reached);
    var labels: [512][]const u8 = undefined;
    var n: usize = 0;
    test_rig.labelsOf(diagnostics_page.list, &labels, &n);
    try testing.expect(n > 0);
    for (labels[0..n]) |label| try testing.expect(std.mem.indexOf(u8, label, marker) == null);
    win.run(.{ .action = .debug_copy });
    var report_buf: [32 * 1024]u8 = undefined;
    const report = try clipboardText(win, &report_buf);
    try testing.expect(std.mem.indexOf(u8, report, "\npane  ") != null);
    try testing.expect(std.mem.indexOf(u8, report, marker) == null);
    for (win.toasts.queue.items.items) |t| {
        try testing.expect(std.mem.indexOf(u8, t.title, marker) == null);
        try testing.expect(std.mem.indexOf(u8, t.body, marker) == null);
    }
    try testing.expect(!try test_rig.logHas(marker));
}

/// The shown tab once it holds `panes` and no act of the window's is owed
/// a balance: its tiled splits' ratios, root first, each within 0.02 of
/// `want`.
pub const Splits = struct {
    rig: *Rig,
    panes: usize,
    want: []const f64,
    got: [4]f64 = undefined,
    n: usize = 0,

    pub fn wait(rig: *Rig, panes: usize, want: []const f64) !void {
        var s: Splits = .{ .rig = rig, .panes = panes, .want = want };
        errdefer std.debug.print("splits {any}, want {any}\n", .{ s.got[0..s.n], want });
        try test_pointer.spinUntil(&s, reached);
    }

    fn reached(s: *Splits) bool {
        const win = s.rig.win.?;
        const w = shownWindow(s.rig) orelse return false;
        s.n = 0;
        s.collect((w.tiled() orelse return false).layout orelse return false);
        if (w.blockCount() != s.panes or win.waiting(.owing) + win.waiting(.dropped) != 0 or (win.place.owed.items.len != 0 and win.tabs.dragging == null) or s.n != s.want.len) return false;
        for (s.got[0..s.n], s.want) |got, want| if (@abs(got - want) > 0.02) return false;
        return true;
    }

    fn collect(s: *Splits, node: *const api.Node) void {
        const split = node.split orelse return;
        if (s.n < s.got.len) s.got[s.n] = split.ratio;
        s.n += 1;
        s.collect(split.before);
        s.collect(split.after);
    }
};

fn paneOf(rig: *Rig, session: api.SessionId, block: api.BlockId) !*TerminalWidget {
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = session, .block = block } });
    return rig.findPane(session, block, true).?;
}

fn expectRuns(rig: *Rig, session: api.SessionId, block: api.BlockId, kept: []const u8, command: []const u8, answer: []const u8) !void {
    const term = try paneOf(rig, session, block);
    try waitScreen(term, kept);
    rig.write(term, command);
    try waitScreen(term, answer);
}

pub fn selectTab(rig: *Rig, session: api.SessionId, tab: api.WindowId) !void {
    var session_buf: [64]u8 = undefined;
    var tab_buf: [64]u8 = undefined;
    rig.win.?.run(.{ .action = .session_select, .session_id = try std.fmt.bufPrint(&session_buf, "{f}", .{session}), .window_id = try std.fmt.bufPrint(&tab_buf, "{f}", .{tab}) });
}

const Zone = struct {
    win: *Window,
    want: ?[4]i32 = null,
    fn reached(s: Zone) bool {
        if ((c.gtk_widget_get_visible(s.win.tabs.zone) != 0) != (s.want != null)) return false;
        const want = s.want orelse return true;
        const at = test_rig.boundsIn(s.win.tabs.zone, s.win.tabs.overlay) catch return false;
        for ([4]f32{ at.origin.x, at.origin.y, at.size.width, at.size.height }, want) |got, edge| {
            if (@abs(got - @as(f32, @floatFromInt(edge))) > 2) return false;
        }
        return true;
    }
};

const Carried = struct {
    win: *Window,
    y: f64,
    fn reached(s: Carried) bool {
        return @abs(s.win.tabs.carrying.?.at[1] - s.y) <= 1;
    }
};

fn boxOf(r: c.graphene_rect_t) [4]i32 {
    return .{ @intFromFloat(r.origin.x), @intFromFloat(r.origin.y), @intFromFloat(r.size.width), @intFromFloat(r.size.height) };
}

fn aimAt(rig: *Rig, pointer: test_pointer.Pointer, onto: api.BlockId, side: layout.Drop) ![2]f32 {
    const win = rig.win.?;
    const r = try paneRect(rig, onto);
    const part: [2]f32 = switch (side) {
        .left => .{ 0.1, 0.5 },
        .right => .{ 0.9, 0.5 },
        .up => .{ 0.5, 0.1 },
        .down => .{ 0.5, 0.9 },
        .middle => .{ 0.5, 0.5 },
    };
    const at: [2]f32 = .{ r.origin.x + part[0] * r.size.width, r.origin.y + part[1] * r.size.height };
    try pointer.moveTo(win.tabs.overlay, at[0], at[1]);
    try test_pointer.spinUntil(Zone{ .win = win, .want = layout.dropZone(boxOf(r), side) }, Zone.reached);
    return at;
}

fn carryOnto(rig: *Rig, keyboard: *test_keyboard.Keyboard, pointer: test_pointer.Pointer, block: api.BlockId, onto: api.BlockId) !void {
    try waitPaneDrawn(rig, block);
    const term = rig.win.?.tabs.frames.get(block).?.term.?;
    try pointer.moveTo(term.area, 40, 40);
    try test_pointer.waitContains(motionOf(term), true);
    try keyboard.hold("alt");
    try pointer.press();
    _ = try aimAt(rig, pointer, onto, .middle);
}

fn carryPanes(rig: *Rig, other: *Rig, keyboard: *test_keyboard.Keyboard, pointer: test_pointer.Pointer, other_tab: api.WindowId) !void {
    const win = rig.win.?;
    const session = win.place.session.?;
    const tab = shownWindow(rig).?.window_id.?;
    const focused = shownWindow(rig).?.focused_block_id.?;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const panes = (try layout.plan(arena.allocator(), shownWindow(rig).?)).panes;
    const first = panes[0].block.block_id.?;
    const second = panes[1].block.block_id.?;
    const term = win.tabs.frames.get(first).?.term.?;
    try other.call("session.own_block", .{ .session_id = session, .block_ids = &[_]api.BlockId{first}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = session, .b = first }, Owns.reached);
    const from = rig.store.now();
    try carryOnto(rig, keyboard, pointer, first, second);
    for ([_]layout.Drop{ .left, .right, .up, .down, .middle }) |side| {
        const at = try aimAt(rig, pointer, second, side);
        const label = try test_rig.boundsIn(win.tabs.label.box, win.tabs.overlay);
        try testing.expectApproxEqAbs(at[0], label.origin.x + label.size.width / 2, 2);
        try testing.expectApproxEqAbs(at[1] + 16, label.origin.y, 2);
    }
    const over = try paneRect(rig, second);
    const past_line = over.origin.y + 0.24 * over.size.height;
    try pointer.moveTo(win.tabs.overlay, over.origin.x + over.size.width / 2, past_line);
    try test_pointer.spinUntil(Carried{ .win = win, .y = past_line }, Carried.reached);
    try testing.expectEqual(layout.Drop.middle, win.tabs.carrying.?.over.?.side);
    try testing.expectEqualStrings("grabbing", cursorName(term.area));
    try testing.expect(term.latched == null);
    const title = win.tabs.frames.get(first).?.header.label;
    try testing.expectEqualStrings(std.mem.span(c.gtk_label_get_text(@ptrCast(title))), std.mem.span(c.gtk_label_get_text(@ptrCast(win.tabs.label.text))));
    try testing.expect(c.gtk_label_get_attributes(@ptrCast(title)) != null);
    try testing.expectEqual(c.gtk_label_get_attributes(@ptrCast(title)), c.gtk_label_get_attributes(@ptrCast(win.tabs.label.text)));
    try pointer.release();
    try waitView(rig, Is.leftOf, .{ .block = second, .anchor = first });
    try keyboard.lift("alt");
    try testing.expectEqual(@as(usize, 0), rig.sent("session.focus_block", from));
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = session, .b = first }, Owns.reached);
    try test_pointer.spinUntil(Zone{ .win = win }, Zone.reached);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.label.box) == 0);
    try testing.expectEqualStrings("", cursorName(term.area));

    const Ending = enum { where_it_is, escape, outside, other_client, other_tab, panes_gone, other_window };
    for (std.enums.values(Ending)) |ending| {
        errdefer std.debug.print("ending {t}\n", .{ending});
        try carryOnto(rig, keyboard, pointer, first, focused);
        try testing.expectEqual(@as(usize, 1), rig.sent("session.swap_blocks", from));
        try testing.expectEqual(@as(usize, 0), rig.sent("session.move_block", from));
        var behind: ?*c.GtkWidget = null;
        switch (ending) {
            .where_it_is => _ = try aimAt(rig, pointer, focused, .left),
            .escape => {
                const keys_sent = rig.sent("client.key", from);
                try keyboard.press("escape");
                try test_pointer.spinUntil(win, dropped);
                try testing.expectEqual(keys_sent, rig.sent("client.key", from));
            },
            .outside => {
                try pointer.moveTo(win.sidebar.list, 120, 200);
                try test_pointer.spinUntil(Zone{ .win = win }, Zone.reached);
                try testing.expect(c.gtk_widget_get_visible(win.tabs.label.box) != 0);
                try test_rig.framesPainted(win.window);
                const over_sidebar = try test_rig.boundsIn(win.tabs.label.box, win.sidebar.list);
                try testing.expectApproxEqAbs(@as(f32, 120), over_sidebar.origin.x + over_sidebar.size.width / 2, 2);
            },
            .other_client => try other.call("session.swap_blocks", .{ .session_id = session, .block_id = second, .other_block_id = focused }),
            .other_tab => try selectTab(rig, session, other_tab),
            .panes_gone => win.tabs.clear(),
            .other_window => {
                behind = c.gtk_window_new().?;
                c.gtk_window_present(@ptrCast(behind.?));
            },
        }
        if (ending != .where_it_is and ending != .outside) try test_pointer.spinUntil(win, dropped);
        try pointer.release();
        try test_pointer.spinUntil(Zone{ .win = win }, Zone.reached);
        try keyboard.lift("alt");
        if (ending == .other_tab) try selectTab(rig, session, tab);
        if (ending == .panes_gone) win.refresh();
        if (behind) |window| {
            c.gtk_window_destroy(@ptrCast(window));
            try rig.until(.{ .active = win });
        }
    }
    try carryOnto(rig, keyboard, pointer, first, second);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.swap_blocks", from));
    try pointer.release();
    try waitView(rig, Is.leftOf, .{ .block = second, .anchor = first });
    try keyboard.lift("alt");
}

fn dropBeside(rig: *Rig, pointer: test_pointer.Pointer, block: api.BlockId, anchor: api.BlockId, side: layout.Drop) !void {
    try waitPaneDrawn(rig, block);
    const header = &rig.win.?.tabs.frames.get(block).?.header;
    try pointer.moveTo(header.label, 4, 4);
    try pointer.press();
    _ = try aimAt(rig, pointer, anchor, side);
    rig.win.?.refresh();
    try testing.expectEqualStrings("grabbing", cursorName(header.title_pill));
    try pointer.release();
}

pub fn splitAs(client: *Rig, session: api.SessionId, anchor: api.BlockId, direction: []const u8, ratio: f64) !void {
    try client.call("session.new_split", .{ .session_id = session, .anchor_id = anchor, .direction = direction, .side = "after", .ratio = ratio, .layout = .{ .block = .{ .flavor = api.shell_flavor } } });
}

fn holdDivider(rig: *Rig, pointer: test_pointer.Pointer, nth: usize) !void {
    const handle = rig.win.?.tabs.handles.items[nth];
    const divider = handle.widget;
    try waitPaneDrawn(rig, handle.divider.before);
    try pointer.moveOff();
    try pointer.moveTo(divider, @floatFromInt(@divTrunc(c.gtk_widget_get_width(divider), 2)), 100);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = divider, .flag = c.GTK_STATE_FLAG_PRELIGHT }, test_pointer.Flag.reached);
    try pointer.press();
    try test_pointer.spinUntil(rig.win.?, dividerHeld);
}

fn dragTo(rig: *Rig, pointer: test_pointer.Pointer, share: f32) !void {
    const area = rig.win.?.tabs.overlay;
    try pointer.moveTo(area, share * @as(f32, @floatFromInt(c.gtk_widget_get_width(area))), 200);
    try test_pointer.spinUntil(rig.win.?, dividerMoved);
}

fn dividerHeld(win: *Window) bool {
    return win.tabs.dragging != null;
}

fn dividerMoved(win: *Window) bool {
    return (win.tabs.dragging orelse return false).held != null;
}

fn dividerLetGo(win: *Window) bool {
    return win.tabs.dragging == null;
}

fn evenOthersSplits(rig: *Rig, other: *Rig, pointer: test_pointer.Pointer) !void {
    const win = rig.win.?;
    const elsewhere: Block = .{ .session = win.place.session.?, .block = win.tabs.focused.?, .tab = win.tabs.window.? };
    const pane = (try rig.newSession()).pane;
    const s = pane.session;
    const first = pane.block;
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = s, .b = first }, Owns.reached);
    var from = rig.store.now();
    try splitAs(other, s, first, "horizontal", 0.33);
    try Splits.wait(rig, 2, &.{0.5});
    try testing.expectEqual(@as(usize, 1), rig.sent("session.resize_pane", from));
    _ = try rig.expectToast(.evened, "Autobalance evened out the new split", "Turn off Autobalance splits in Settings to keep\nthe ratio a split asks for.");
    try test_rig.framesPainted(win.window);
    const words = c.gtk_label_get_layout(@ptrCast(win.toasts.rowOf(.evened).?.body));
    try testing.expectEqual(@as(c_int, 2), c.pango_layout_get_line_count(words));
    try testing.expectEqual(@as(c_int, 0), c.pango_layout_is_ellipsized(words));
    win.toasts.dismiss(.evened);
    try testing.expectEqual(@as(?api.ClientId, null), shownWindow(rig).?.block(win.tabs.handles.items[0].divider.after).?.owner);

    const here: Block = .{ .session = s, .block = first, .tab = win.tabs.window.? };
    for ([_]Block{ here, elsewhere }, [_]Block{ elsewhere, here }) |into, stray| {
        const joins = into.tab.eql(here.tab);
        errdefer std.debug.print("the move is into this tab {}\n", .{joins});
        try other.call("block.close", .{ .session_id = s, .block_id = win.tabs.handles.items[0].divider.after });
        try Splits.wait(rig, 1, &.{});
        from = rig.store.now();
        try rig.leaveSplitUnanswered(rig.host());
        const owner = rig.store.open();
        try win.waits.put(win.alloc, owner, .into);
        win.into = .{ .host = rig.host().handle, .owner = owner, .session = into.session, .window = into.tab, .anchor = into.block, .next = 1 };
        win.into_blocks.clearRetainingCapacity();
        try win.into_blocks.appendNTimes(win.alloc, stray.block, 2);
        try splitAs(other, s, first, "horizontal", 0.3);
        try waitView(rig, Is.panes, 2);
        try rig.host().outcomes.append(rig.store.alloc, .{ .owner = owner, .id = 0, .result = .{ .ok = try std.fmt.allocPrint(rig.store.alloc, "{{\"revision\":{d}}}", .{rig.host().view(into.session).?.revision}) } });
        win.pump();
        try rig.until(.{ .toast = .{ .win = win, .key = .{ .call_failed = .pane } } });
        try testing.expect(win.into == null);
        try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
        rig.answerSplit(rig.host());
        try Splits.wait(rig, 2, &.{0.5});
        try testing.expectEqual(@as(usize, 1), rig.sent("session.resize_pane", from));
        try testing.expectEqual(!joins, toastOf(win, .evened) != null);
        win.toasts.dismiss(.evened);
        win.toasts.dismiss(.{ .call_failed = .pane });
    }

    try other.call("block.close", .{ .session_id = s, .block_id = win.tabs.handles.items[0].divider.after });
    try Splits.wait(rig, 1, &.{});
    from = rig.store.now();
    try rig.leaveSplitUnanswered(rig.host());
    try splitAs(other, s, first, "horizontal", 0.3);
    try waitView(rig, Is.panes, 2);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
    const second = win.tabs.handles.items[0].divider.after;
    rig.views_held = true;
    try splitAs(other, s, second, "horizontal", 0.3);
    try test_pointer.spinUntil(AsksView{ .rig = rig, .session = s }, AsksView.reached);
    try test_pointer.spinUntilTimed(test_rig.AnswerIn{ .h = rig.host(), .method = "session.view" }, test_rig.AnswerIn.reached);
    rig.answerSplit(rig.host());
    try testing.expectEqual(@as(usize, 1), rig.sent("session.resize_pane", from));
    try test_pointer.spinUntilTimed(test_rig.AnswerIn{ .h = rig.host(), .method = "session.resize_pane" }, test_rig.AnswerIn.reached);
    rig.landViews();
    try rig.until(.{ .toast = .{ .win = win, .key = .evened } });
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    win.toasts.dismiss(.evened);

    from = rig.store.now();
    const moved = win.tabs.handles.items[1].divider.after;
    try dropBeside(rig, pointer, moved, first, .down);
    try Splits.wait(rig, 3, &.{ 0.5, 0.5 });
    try dropBeside(rig, pointer, moved, second, .right);
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    try testing.expectEqual(@as(usize, 2), rig.sent("session.resize_pane", from));
    try other.call("block.close", .{ .session_id = s, .block_id = moved });
    try Splits.wait(rig, 2, &.{0.5});

    win.run(.{ .action = .zoom });
    try waitView(rig, Is.zoomed, true);
    try splitAs(other, s, second, "horizontal", 0.3);
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    try testing.expect(toastOf(win, .evened) == null);
    win.run(.{ .action = .zoom });
    try waitView(rig, Is.zoomed, false);

    const parked = win.tabs.handles.items[1].divider.after;
    try other.call("session.detach_block", .{ .session_id = s, .block_id = parked });
    try Splits.wait(rig, 2, &.{0.5});
    try test_pointer.spinUntil(Parked{ .h = rig.host(), .s = s, .b = parked }, Parked.reached);
    _ = win.sidebar.calls.event(win.sidebar.calls.ctx, .{ .activate = .{ .kind = .detached, .id = parked.uuid } });
    try Splits.wait(rig, 3, &.{ 2.0 / 3.0, 0.5 });
    try testing.expect(toastOf(win, .evened) == null);
    try other.call("block.close", .{ .session_id = s, .block_id = parked });
    try Splits.wait(rig, 2, &.{0.5});

    from = rig.store.now();
    try other.call("session.resize_pane", .{ .session_id = s, .direction = "horizontal", .before_block_id = first, .after_block_id = second, .ratio = 0.37 });
    try Splits.wait(rig, 2, &.{0.37});
    try rig.apply("[panes]\nautobalance = false\n");
    try splitAs(other, s, second, "horizontal", 0.3);
    try Splits.wait(rig, 3, &.{ 0.37, 0.3 });
    const third = win.tabs.handles.items[1].divider.after;
    try splitAs(other, s, third, "horizontal", 0.5);
    try Splits.wait(rig, 4, &.{ 0.37, 0.3, 0.5 });
    try other.call("block.close", .{ .session_id = s, .block_id = win.tabs.handles.items[2].divider.after });
    try Splits.wait(rig, 3, &.{ 0.37, 0.3 });
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
    try rig.apply("");
    try other.call("session.resize_pane", .{ .session_id = s, .direction = "horizontal", .before_block_id = second, .after_block_id = third, .ratio = 0.5 });
    try Splits.wait(rig, 3, &.{ 0.37, 0.5 });
    try splitAs(other, s, third, "horizontal", 0.5);
    try Splits.wait(rig, 4, &.{ 0.37, 1.0 / 3.0, 0.5 });
    rig.write(try paneOf(rig, s, win.tabs.handles.items[2].divider.after), "exit\r");
    try Splits.wait(rig, 3, &.{ 0.37, 0.5 });
    try dropBeside(rig, pointer, third, first, .down);
    try waitView(rig, Is.below, .{ .block = third, .anchor = first });
    try Splits.wait(rig, 3, &.{ 0.37, 0.5 });
    try dropBeside(rig, pointer, third, second, .right);
    try waitView(rig, Is.leftOf, .{ .block = second, .anchor = third });
    try Splits.wait(rig, 3, &.{ 0.37, 0.5 });
    try testing.expectEqual(@as(usize, 2), rig.sent("session.resize_pane", from));
    try other.call("block.close", .{ .session_id = s, .block_id = third });
    try Splits.wait(rig, 2, &.{0.37});

    from = rig.store.now();
    const stranger = (try rig.newTab(here, &.{.{ .session = s, .block = second, .tab = here.tab }})).block;
    try splitAs(other, s, second, "horizontal", 0.3);
    try test_pointer.spinUntil(Hidden{ .rig = rig, .at = here, .panes = 3 }, Hidden.reached);
    try selectTab(rig, s, here.tab);
    try Splits.wait(rig, 3, &.{ 0.37, 0.3 });
    for ([_]api.BlockId{ stranger, second }) |arrives| {
        try other.call("session.swap_blocks", .{ .session_id = s, .block_id = second, .other_block_id = stranger });
        try waitView(rig, Is.leftOf, .{ .block = first, .anchor = arrives });
    }
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));

    try testing.expect(toastOf(win, .evened) == null);
    try other.call("session.resize_pane", .{ .session_id = s, .direction = "horizontal", .before_block_id = first, .after_block_id = second, .ratio = 1.0 / 3.0 });
    try other.call("session.resize_pane", .{ .session_id = s, .direction = "horizontal", .before_block_id = second, .after_block_id = win.tabs.handles.items[1].divider.after, .ratio = 0.5 });
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });

    try holdDivider(rig, pointer, 0);
    try dragTo(rig, pointer, 0.45);
    from = rig.store.now();
    try splitAs(other, s, second, "horizontal", 0.25);
    try Splits.wait(rig, 4, &.{ 1.0 / 3.0, 0.5, 0.25 });
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
    try pointer.release();
    try test_pointer.spinUntil(win, dividerLetGo);
    win.refresh();
    try Splits.wait(rig, 4, &.{ 0.45, 2.0 / 3.0, 0.5 });
    try testing.expect(toastOf(win, .evened) != null);
    win.toasts.dismiss(.evened);

    const last = win.tabs.handles.items[1].divider.after;
    try other.call("session.focus_block", .{ .session_id = s, .block_id = last });
    try waitView(rig, Is.focused, last);
    try holdDivider(rig, pointer, 1);
    try dragTo(rig, pointer, 0.45 + 0.55 / 4.0);
    from = rig.store.now();
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(rig, fiveOwed);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
    try pointer.release();
    try test_pointer.spinUntil(win, dividerLetGo);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.resize_pane", from));
    try Splits.wait(rig, 5, &.{ 0.45, 0.25, 0.5, 0.5 });

    try holdDivider(rig, pointer, 3);
    try other.call("block.close", .{ .session_id = s, .block_id = win.tabs.handles.items[3].divider.after });
    try test_pointer.spinUntil(win, dividerLetGo);
    try pointer.release();
    try Splits.wait(rig, 4, &.{ 0.45, 0.25, 0.5 });
    try other.call("session.resize_pane", .{ .session_id = s, .direction = "horizontal", .before_block_id = second, .after_block_id = last, .ratio = 2.0 / 3.0 });
    try Splits.wait(rig, 4, &.{ 0.45, 2.0 / 3.0, 0.5 });

    try other.call("session.attach", .{ .session_id = s });
    try other.call("session.own_block", .{ .session_id = s, .block_ids = &[_]api.BlockId{first}, .mode = "take" });
    try waitView(rig, Is.ownedBy, .{ .block = first, .client = other.host().client_id.? });
    from = rig.store.now();
    try splitAs(other, s, first, "vertical", 0.3);
    try Splits.wait(rig, 5, &.{ 0.45, 0.3, 2.0 / 3.0, 0.5 });
    try other.call("session.focus_block", .{ .session_id = s, .block_id = first });
    try waitView(rig, Is.focused, first);
    try other.call("block.close", .{ .session_id = s, .block_id = win.tabs.handles.items[3].divider.after });
    try Splits.wait(rig, 4, &.{ 0.45, 0.3, 2.0 / 3.0 });
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", from));
    try testing.expect(toastOf(win, .evened) == null);
}

const AsksView = struct {
    rig: *Rig,
    session: api.SessionId,
    fn reached(s: AsksView) bool {
        s.rig.store.pump();
        return s.rig.host().asking(.view, s.session) != null;
    }
};

const Hidden = struct {
    rig: *Rig,
    at: Block,
    panes: usize,
    fn reached(s: Hidden) bool {
        return s.rig.host().view(s.at.session).?.window(s.at.tab).?.blockCount() == s.panes;
    }
};

const Parked = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    b: api.BlockId,
    fn reached(want: @This()) bool {
        if (want.h.view(want.s).?.windowOf(want.b) != null) return false;
        for (want.h.listedBlocks(want.s)) |lb| if (lb.block_id) |id| if (id.eql(want.b)) return lb.detached();
        return false;
    }
};

fn fiveOwed(rig: *Rig) bool {
    return rig.win.?.place.owed.items.len != 0 and (shownWindow(rig) orelse return false).blockCount() == 5;
}

fn movePaneTo(rig: *Rig, tab: api.WindowId, head: []const u8) !void {
    const win = rig.win.?;
    win.run(.{ .action = .move_to_tab });
    const row = for (win.palette.shown, 0..) |item, row| {
        if (win.palette.picks[item].desk.go.tab.window.eql(tab)) break row;
    } else return error.TestNotListed;
    const headed = for (win.palette.shown, 0..) |item, first| {
        if (std.mem.eql(u8, win.palette.items[item].head, head)) break first;
    } else return error.TestNoHeading;
    try testing.expect(c.gtk_list_box_row_get_header(c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(win.palette.list)), @intCast(headed))) != null);
    win.palette.pick(row);
    try rig.keyboard().press("enter");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
}

test "Autobalance evens a tab's panes as the window splits them, by a chord or the pane header's Split Down, and as another client splits a pane this window or nobody owns, or closes one or its program exits while this window or nobody owns the focused pane, with a toast when the ratio that split asked for is lost, keeps a divider the person or another client dragged where the drag left it until rex's view has it, sends nothing once even, evens a tab whose Move into Current Tab rex stops midway, and Move Pane to New Tab from another client requests the new tab's block; Move Pane to Tab… takes a pane of a split and a pane alone in its tab to another session's tab and one within its session, shows it there with both tabs evened, and says why when rex refuses a step; a pane carried by its header's handle, or with Alt from its body, lands beside a pane, dividers that were even evened after it, or trades places with it, the others still and the focus where it was, and Escape, the sidebar, another client, another tab and another window end it with nothing moved; Move into Current Tab, refused by rex at the tab's transfer, its first pane or a later one, leaves every pane in one of the tabs, and a second one while the first runs sends nothing" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try waitPaneDrawn(rig, first.pane.block);
    const header = &win.tabs.frames.get(first.pane.block).?.header;
    for (header.buttons[0..5], [_]bool{ true, true, false, false, false }) |button, want| try testing.expectEqual(want, c.gtk_widget_get_sensitive(button) != 0);
    try pointer.moveTo(header.buttons[3], 12, 12);
    try test_pointer.spinUntil(Tipped{ .window = win.window, .words = "Zoom Pane" }, Tipped.reached);
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(Sensitive{ .button = header.buttons[3], .want = true }, Sensitive.reached);
    try pointer.click(header.buttons[3]);
    try test_pointer.spinUntil(Sensitive{ .button = header.buttons[3], .want = false }, Sensitive.reached);
    // A split halves the pane: two in a row are even, then three get a
    // third each, by one resize.
    const split_from = rig.store.now();
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    for (header.buttons[0..5]) |button| try testing.expect(c.gtk_widget_get_sensitive(button) != 0);
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    // The first divider dragged to a quarter of the tab.
    try waitPaneDrawn(rig, first.pane.block);
    const handle = win.tabs.handles.items[0];
    const over = c.gtk_event_controller_motion_new().?;
    c.gtk_widget_add_controller(handle.widget, over);
    try pointer.moveTo(handle.widget, @floatFromInt(@divTrunc(c.gtk_widget_get_width(handle.widget), 2)), 20);
    try test_pointer.waitContains(over, true);
    try test_rig.expectUntinted(win, handle.widget);
    try pointer.press();
    try test_pointer.spinUntil(win, dividerHeld);
    try pointer.moveTo(win.tabs.overlay, @floatFromInt(@divTrunc(c.gtk_widget_get_width(win.tabs.overlay), 4)), 20);
    const Follows = struct {
        f: *tab_area.Frame,
        fn reached(s: @This()) bool {
            return c.gtk_widget_get_width(s.f.root) * 4 <= c.gtk_widget_get_width(s.f.area.overlay);
        }
    };
    try test_pointer.spinUntil(Follows{ .f = win.tabs.frames.get(first.pane.block).? }, Follows.reached);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.resize_pane", split_from));
    try test_rig.expectUntinted(win, handle.widget);
    const dragged = win.tabs.frames.get(first.pane.block).?;
    rig.views_held = true;
    try pointer.release();
    try test_rig.framesPainted(win.window);
    const dragged_width = c.gtk_widget_get_width(dragged.root);
    const dragged_grid = dragged.term.?.grid;
    const inner = win.tabs.handles.items[1];
    const overlay_width: f32 = @floatFromInt(c.gtk_widget_get_width(win.tabs.overlay));
    const InnerAt = struct {
        grip: *c.GtkWidget,
        x: f32,
        fn reached(s: @This()) bool {
            const at = test_rig.boundsIn(s.grip, c.gtk_widget_get_parent(s.grip).?) catch return false;
            return @abs(at.origin.x + at.size.width / 2 - s.x) <= 2;
        }
    };
    try pointer.moveTo(inner.widget, @floatFromInt(@divTrunc(c.gtk_widget_get_width(inner.widget), 2)), 200);
    try pointer.press();
    try pointer.moveTo(win.tabs.overlay, overlay_width * 0.5, 200);
    try test_pointer.spinUntil(InnerAt{ .grip = inner.widget, .x = overlay_width * 0.5 }, InnerAt.reached);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(dragged_width, c.gtk_widget_get_width(dragged.root));
    try testing.expectEqual(dragged_grid, dragged.term.?.grid);
    rig.landViews();
    try Splits.wait(rig, 3, &.{ 0.25, 0.5 });
    try pointer.moveTo(win.tabs.overlay, overlay_width * 0.4375, 200);
    try test_pointer.spinUntil(InnerAt{ .grip = inner.widget, .x = overlay_width * 0.4375 }, InnerAt.reached);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(dragged_width, c.gtk_widget_get_width(dragged.root));
    try testing.expectEqual(dragged_grid, dragged.term.?.grid);
    try pointer.release();
    try Splits.wait(rig, 3, &.{ 0.25, 0.25 });
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(dragged_width, c.gtk_widget_get_width(dragged.root));
    try testing.expectEqual(dragged_grid, dragged.term.?.grid);
    // A split of the last, focused pane by its header's Split Down, one
    // pane above the other: the new split is even, the dragged divider
    // stays, and no resize goes out for either.
    try waitPaneDrawn(rig, shownWindow(rig).?.focused_block_id.?);
    try pointer.click(win.tabs.frames.get(shownWindow(rig).?.focused_block_id.?).?.header.buttons[1]);
    try Splits.wait(rig, 4, &.{ 0.25, 0.25, 0.5 });
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dividers = (try layout.plan(arena.allocator(), shownWindow(rig).?)).dividers;
    try testing.expect(!dividers[0].vertical and !dividers[1].vertical and dividers[2].vertical);
    try testing.expectEqual(@as(usize, 3), rig.sent("session.resize_pane", split_from));
    // Balance Splits evens the dragged divider too, and keeps it no more.
    win.run(.{ .action = .balance });
    try Splits.wait(rig, 4, &.{ 1.0 / 3.0, 0.5, 0.5 });
    try testing.expectEqual(@as(usize, 5), rig.sent("session.resize_pane", split_from));
    const last = shownWindow(rig).?.focused_block_id.?;
    const mover = win.tabs.frames.get(first.pane.block).?.header.title_pill;
    try waitPaneDrawn(rig, last);
    const aside = win.tabs.frames.get(first.pane.block).?.header.button;
    const onto = try paneRect(rig, last);
    try pointer.moveTo(aside, @floatFromInt(c.gtk_widget_get_width(aside) - 4), 8);
    try pointer.press();
    try pointer.moveTo(win.tabs.overlay, onto.origin.x + onto.size.width / 2, onto.origin.y + onto.size.height * 0.9);
    try pointer.release();
    try pointer.moveTo(mover, 4, 4);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = mover, .flag = c.GTK_STATE_FLAG_PRELIGHT }, test_pointer.Flag.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.move_block", split_from));
    try dropBeside(rig, pointer, first.pane.block, last, .down);
    try waitView(rig, Is.below, .{ .block = first.pane.block, .anchor = last });
    try testing.expectEqualStrings("grab", cursorName(mover));
    try Splits.wait(rig, 4, &.{ 0.5, 1.0 / 3.0, 0.5 });
    try testing.expectEqual(@as(usize, 1), rig.sent("session.move_block", split_from));
    try testing.expectEqual(@as(usize, 0), rig.sent("block.close", split_from));
    try testing.expectEqual(@as(usize, 6), rig.sent("session.resize_pane", split_from));
    try testing.expect(Is.focused(last, shownWindow(rig).?));

    const uneven = (try layout.plan(arena.allocator(), shownWindow(rig).?)).panes;
    for (uneven) |placed| {
        try waitPaneDrawn(rig, placed.block.block_id.?);
        try nextFrame(win.tabs.frames.get(placed.block.block_id.?).?.term.?);
    }
    const tall = win.tabs.frames.get(uneven[0].block.block_id.?).?;
    const short = win.tabs.frames.get(last).?;
    const still = [2]*TerminalWidget{ win.tabs.frames.get(uneven[1].block.block_id.?).?.term.?, win.tabs.frames.get(first.pane.block).?.term.? };
    const tall_at = try paneRect(rig, tall.block);
    const short_at = try paneRect(rig, last);
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    const dragged_in = win.place.session.?;
    try other.call("session.attach", .{ .session_id = dragged_in });
    try other.call("session.own_block", .{ .session_id = dragged_in, .block_ids = &[_]api.BlockId{tall.block}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = dragged_in, .b = tall.block }, Owns.reached);
    try other.call("com.superlogical.terminal.resize", .{ .session_id = dragged_in, .block_id = tall.block, .args = .{ .columns = 30, .rows = 8, .cell_width_px = 8, .cell_height_px = 16 } });
    try test_pointer.spinUntil(tall, Sized.shown);
    var resized_buf: [96]u8 = undefined;
    const resized = try std.fmt.bufPrint(&resized_buf, " resized block={f} ", .{tall.block});
    const told = try test_rig.logCount(resized);
    test_rig.animations(true);
    defer test_rig.animations(false);
    Slide.lengthen(win);
    const swap_from = rig.store.now();
    const drawn = [2]u64{ still[0].drawn, still[1].drawn };
    try dropBeside(rig, pointer, tall.block, last, .middle);
    try Slide.hold(win, 0);
    c.adw_animation_resume(win.tabs.slide);
    try waitView(rig, Is.leftOf, .{ .block = last, .anchor = tall.block });
    try Slide.hold(win, 0.5);
    try testing.expectEqual(tall, try frameWhereMeet(tall, short));
    c.adw_animation_skip(win.tabs.slide);
    try testing.expectEqual(short_at, try paneRect(rig, tall.block));
    try testing.expectEqual(tall_at, try paneRect(rig, last));
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = dragged_in, .b = tall.block }, Owns.reached);
    try test_pointer.spinUntil(tall, Sized.gone);
    try testing.expectEqual(told + 1, try test_rig.logCount(resized));
    try nextFrame(tall.term.?);
    try nextFrame(short.term.?);
    try testing.expectEqual(@as(usize, 2), rig.sent("com.superlogical.terminal.resize", swap_from));
    try testing.expectEqual(drawn, [2]u64{ still[0].drawn, still[1].drawn });
    test_rig.animations(false);
    const newtab_block = last;
    try other.call("session.own_block", .{ .session_id = dragged_in, .block_ids = &[_]api.BlockId{newtab_block}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = dragged_in, .b = newtab_block }, Owns.reached);
    const windows = rig.host().view(win.place.session.?).?.windowList().len;
    const old_tab = shownWindow(rig).?.window_id.?;
    try testing.expect(paletteLists(win, "Move Pane to New Tab"));
    win.run(.{ .action = .move_to_new_tab });
    try waitView(rig, Is.alone, newtab_block);
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = dragged_in, .b = newtab_block }, Owns.reached);
    try testing.expect(rig.sent("session.new_window", swap_from) == 1 and rig.sent("session.move_block", swap_from) == 1 and rig.sent("block.close", swap_from) == 1);
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = windows + 1, .blocks = 4 }, TabCount.reached);
    // A pane alone in its tab has nowhere new to go: the palette leaves the
    // action out, as Rex.app's does, and running it sends nothing.
    try testing.expect(!paletteLists(win, "Move Pane to New Tab") and paletteLists(win, "Move Pane to Tab…"));
    win.run(.{ .action = .move_to_new_tab });
    try testing.expect(rig.sent("session.new_window", swap_from) == 1);
    const alone_tab = shownWindow(rig).?.window_id.?;
    const back_at = rig.store.now();
    win.run(.{ .action = .tab_previous });
    try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "session.own_block", .since = back_at }, Sent.reached);
    try testing.expect(shownWindow(rig).?.window_id.?.eql(old_tab));
    const sent_at = rig.store.now();
    try other.call("client.perform", .{ .client_id = rig.host().client_id.?, .action = "pane.move_to_new_tab" });
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = windows + 2, .blocks = 4 }, TabCount.reached);
    try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "session.own_block", .since = sent_at }, Sent.reached);
    const sent_to = shownWindow(rig).?.window_id.?;
    try testing.expect(!sent_to.eql(old_tab));
    try testing.expect(!sent_to.eql(alone_tab));
    var sent_buf: [160]u8 = undefined;
    try testing.expect(!try test_rig.logHas(try std.fmt.bufPrint(&sent_buf, "claim session={f} window={f} mode=take", .{ win.place.session.?, sent_to })));

    const keyboard = try rig.startKeyboard();
    try rig.until(.{ .active = win });
    const main = win.place.session.?;
    const sent_tab = shownWindow(rig).?.focused_block_id.?;
    try rig.leaveSplitUnanswered(rig.host());
    win.run(.{ .action = .tab_new });
    try waitView(rig, Is.notFocused, sent_tab);
    const alone = shownWindow(rig).?.focused_block_id.?;
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, alone);
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.panes, 3);
    rig.answerSplit(rig.host());
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    const three = shownWindow(rig).?.window_id.?;
    const carried = shownWindow(rig).?.focused_block_id.?;
    try carryPanes(rig, other, keyboard, pointer, old_tab);
    try evenOthersSplits(rig, other, pointer);
    const work = (try rig.newSession()).pane.session;
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    const two = shownWindow(rig).?.window_id.?;
    for ([_]api.SessionId{ main, work }, [_][]const u8{ "main", "work" }) |s, label| {
        _ = rig.host().callWith("session.set_label", .{ .session_id = s, .label = label }, .none);
        try rig.until(.{ .session_named = .{ .host = rig.host(), .name = label } });
    }
    try selectTab(rig, main, three);
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = three, .block = carried }, Lands.reached);
    try movePaneTo(rig, two, "work");
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = two, .block = carried }, Lands.reached);
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = 1, .blocks = 3 }, TabCount.reached);
    try selectTab(rig, main, three);
    try Splits.wait(rig, 2, &.{0.5});

    const paired = shownWindow(rig).?.focused_block_id.?;
    win.run(.{ .action = .tab_new });
    try waitView(rig, Is.notFocused, paired);
    const lone = shownWindow(rig).?.focused_block_id.?;
    const lone_tab = shownWindow(rig).?.window_id.?;
    rig.write(try paneOf(rig, main, lone), "echo kept-lone\r");
    try waitScreen(try paneOf(rig, main, lone), "kept-lone");
    const carried_alone = rig.store.now();
    rig.views_held = true;
    try movePaneTo(rig, two, "work");
    const Joins = struct {
        rig: *Rig,
        since: u64,
        fn reached(s: @This()) bool {
            s.rig.landViews();
            s.rig.views_held = true;
            return s.rig.sent("session.move_block", s.since) > 0;
        }
    };
    try test_pointer.spinUntil(Joins{ .rig = rig, .since = carried_alone }, Joins.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.new_window", carried_alone));
    const Watched = struct {
        h: *store_mod.Host,
        from: api.SessionId,
        to: api.SessionId,
        tab: api.WindowId,
        gone: api.WindowId,
        block: api.BlockId,
        fn reached(s: @This()) bool {
            const w = (s.h.view(s.to) orelse return false).window(s.tab) orelse return false;
            const left = s.h.view(s.from) orelse return false;
            return w.layerOf(s.block) != null and left.window(s.gone) == null;
        }
    };
    try test_pointer.spinUntil(Watched{ .h = other.host(), .from = main, .to = work, .tab = two, .gone = lone_tab, .block = lone }, Watched.reached);
    const ReadsUndrawn = struct {
        rig: *Rig,
        session: api.SessionId,
        tab: api.WindowId,
        block: api.BlockId,
        fn reached(s: @This()) bool {
            s.rig.store.pump();
            const w = (s.rig.host().view(s.session) orelse return false).window(s.tab) orelse return false;
            return w.layerOf(s.block) != null;
        }
    };
    try test_pointer.spinUntil(ReadsUndrawn{ .rig = rig, .session = work, .tab = two, .block = lone }, ReadsUndrawn.reached);
    rig.landViews();
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = two, .block = lone }, Lands.reached);
    try Splits.wait(rig, 4, &.{ 0.25, 1.0 / 3.0, 0.5 });
    try expectRuns(rig, work, lone, "kept-lone", "echo again-$((1+2))\r", "again-3");

    win.run(.{ .action = .tab_new });
    try waitView(rig, Is.notFocused, lone);
    const near = shownWindow(rig).?.focused_block_id.?;
    const near_tab = shownWindow(rig).?.window_id.?;
    try selectTab(rig, work, two);
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = two, .block = lone }, Lands.reached);
    try other.call("session.attach", .{ .session_id = work });
    try other.call("session.own_block", .{ .session_id = work, .block_ids = &[_]api.BlockId{lone}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = work, .b = lone }, Owns.reached);
    try movePaneTo(rig, near_tab, "work");
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = near_tab, .block = lone }, Lands.reached);
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = work, .b = lone }, Owns.reached);
    try selectTab(rig, work, two);
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });

    try rig.apply("[panes]\nautobalance = false\n");
    try selectTab(rig, work, near_tab);
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = near_tab, .block = lone }, Lands.reached);
    const unbalanced = rig.store.now();
    try movePaneTo(rig, two, "work");
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = two, .block = lone }, Lands.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.resize_pane", unbalanced));

    const unit = .{ .block = .{ .flavor = "com.superlogical.tunnel.dial", .options = .{ .host = "127.0.0.1", .port = 9 } } };
    try other.call("session.create", .{ .label = "full", .initial_windows = .{.{ .layout = unit }} });
    try other.until(.{ .session_named = .{ .host = other.host(), .name = "full" } });
    const full = for (other.host().sessions.items) |s| {
        if (std.mem.eql(u8, s.label, "full")) break s.id;
    } else return error.TestNoSession;
    for (0..63) |_| try other.call("session.new_window", .{ .session_id = full, .layout = unit, .focus = false });
    try test_pointer.spinUntil(transfer_test.Windows{ .h = rig.host(), .s = full, .want = 64 }, transfer_test.Windows.reached);
    const full_tab = rig.host().view(full).?.windowList()[0].window_id.?;
    const refusal = "limit reached: the session already has its maximum of 64 windows; close one before moving another in";
    try other.call("session.own_block", .{ .session_id = work, .block_ids = &[_]api.BlockId{lone}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = work, .b = lone }, Owns.reached);
    try movePaneTo(rig, full_tab, "full");
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", refusal);
    try waitView(rig, Is.alone, lone);
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = work, .b = lone }, Owns.reached);
    const kept_tab = shownWindow(rig).?.window_id.?;

    win.toasts.dismiss(.{ .call_failed = .pane });
    try movePaneTo(rig, full_tab, "full");
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", refusal);
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = kept_tab, .block = lone }, Lands.reached);

    win.toasts.dismiss(.{ .call_failed = .pane });
    try selectTab(rig, main, three);
    try Splits.wait(rig, 2, &.{0.5});
    const stranded = shownWindow(rig).?.focused_block_id.?;
    const held_at = rig.store.now();
    rig.views_held = true;
    try movePaneTo(rig, near_tab, "work");
    try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "session.new_window", .since = held_at }, Sent.reached);
    try movePaneTo(rig, near_tab, "work");
    try testing.expectEqual(@as(usize, 1), rig.sent("session.new_window", held_at));
    try other.call("session.close_window", .{ .session_id = work, .window_id = near_tab });
    rig.landViews();
    var gone_buf: [96]u8 = undefined;
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", try std.fmt.bufPrint(&gone_buf, "block {f} not found in any window", .{near}));
    try waitView(rig, Is.alone, stranded);
    try testing.expect(win.place.session.?.eql(work));
    win.toasts.dismiss(.{ .call_failed = .pane });
    try rig.apply("");
    try refuseJoins(rig, other, pointer, full, refusal);
}

fn refuseJoins(rig: *Rig, other: *Rig, pointer: test_pointer.Pointer, full: api.SessionId, full_refusal: []const u8) !void {
    const win = rig.win.?;
    const h = rig.host();
    const from = (try rig.newSession()).pane.session;
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
    const joining = shownWindow(rig).?.window_id.?;
    var blocks: [3]api.BlockId = undefined;
    for (&blocks, shownWindow(rig).?.tiled().?.blockList()) |*id, b| id.* = b.block_id.?;

    const full_tab = h.view(full).?.windowList()[0].window_id.?;
    try selectTab(rig, full, full_tab);
    try test_pointer.spinUntil(popover_test.ShownOn{ .win = win, .h = h, .s = full, .tab = full_tab }, popover_test.ShownOn.reached);
    const transfer_at = rig.store.now();
    try joinShown(rig, pointer, joining);
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", full_refusal);
    try expectIn(h, from, joining, &blocks);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.move_block", transfer_at));
    win.toasts.dismiss(.{ .call_failed = .pane });

    const kept = (try rig.newSession()).pane;
    const to = kept.session;
    const shown = shownWindow(rig).?.window_id.?;
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    const anchor = shownWindow(rig).?.focused_block_id.?;
    const first_at = rig.store.now();
    rig.views_held = true;
    try joinShown(rig, pointer, joining);
    try joinShown(rig, pointer, joining);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.transfer_window", first_at));
    try expectIn(other.host(), to, joining, &blocks);
    try other.call("block.close", .{ .session_id = to, .block_id = anchor });
    rig.landViews();
    var refusal_buf: [96]u8 = undefined;
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", try std.fmt.bufPrint(&refusal_buf, "block {f} not found in any window", .{anchor}));
    try expectIn(h, to, joining, &blocks);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.move_block", first_at));
    win.toasts.dismiss(.{ .call_failed = .pane });

    try waitView(rig, Is.alone, kept.block);
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    const later_at = rig.store.now();
    rig.views_held = true;
    try joinShown(rig, pointer, joining);
    try expectIn(other.host(), to, shown, blocks[0..1]);
    try other.call("session.transfer_window", .{ .session_id = to, .window_id = joining, .to_session_id = from });
    rig.landViews();
    _ = try rig.expectToast(.{ .call_failed = .pane }, "The pane action failed.", try std.fmt.bufPrint(&refusal_buf, "block {f} not found in any window", .{blocks[1]}));
    try expectIn(h, to, shown, blocks[0..1]);
    try expectIn(h, from, joining, blocks[1..]);
    try testing.expectEqual(@as(usize, 2), rig.sent("session.move_block", later_at));
    try Splits.wait(rig, 3, &.{ 1.0 / 3.0, 0.5 });
}

fn joinShown(rig: *Rig, pointer: test_pointer.Pointer, tab: api.WindowId) !void {
    try popover_test.pickFromRow(rig, pointer, popover_test.tabKey(tab), "Move into Current Tab");
}

fn expectIn(h: *store_mod.Host, session: api.SessionId, tab: api.WindowId, blocks: []const api.BlockId) !void {
    for (blocks) |b| try test_pointer.spinUntil(popover_test.BlockIn{ .h = h, .session = session, .block = b, .tab = tab }, popover_test.BlockIn.reached);
}

fn paletteLists(win: *Window, title: []const u8) bool {
    win.run(.{ .action = .palette_toggle });
    defer win.palette.close();
    for (win.palette.items) |item| if (std.mem.eql(u8, item.title, title)) return true;
    return false;
}

fn shownWindow(rig: *Rig) ?*const api.Window {
    const win = rig.win.?;
    const s = win.place.session orelse return null;
    const v = for (rig.store.hosts.items) |h| {
        if (win.place.isShown(h.key, s)) break h.view(s) orelse return null;
    } else return null;
    return v.window(win.place.tab(v) orelse return null);
}

fn waitView(rig: *Rig, comptime ok: anytype, want: @typeInfo(@TypeOf(ok)).@"fn".param_types[0].?) !void {
    const S = struct {
        rig: *Rig,
        want: @TypeOf(want),
        fn reached(s: @This()) bool {
            return ok(s.want, shownWindow(s.rig) orelse return false);
        }
    };
    try test_pointer.spinUntil(S{ .rig = rig, .want = want }, S.reached);
}

fn waitPaneDrawn(rig: *Rig, block: api.BlockId) !void {
    _ = try paneRect(rig, block);
}

fn expectTitleHover(rig: *Rig, pointer: test_pointer.Pointer, block: api.BlockId, movable: bool) !void {
    const win = rig.win.?;
    try waitPaneDrawn(rig, block);
    const header = &win.tabs.frames.get(block).?.header;
    try pointer.moveOff();
    try test_rig.framesPainted(win.window);
    const rest = try Pixels.read(header.root);
    defer rest.deinit();
    const pill = try test_rig.boundsIn(header.title_pill, header.root);
    const icon = try test_rig.boundsIn(header.lead, header.root);
    const name = try test_rig.boundsIn(header.label, header.root);
    const edge_x: usize = @intFromFloat(pill.origin.x + 3);
    const middle: usize = @intFromFloat(pill.origin.y + pill.size.height / 2);

    try pointer.moveTo(header.button, @floatFromInt(c.gtk_widget_get_width(header.button) - 4), 16);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = header.button, .flag = c.GTK_STATE_FLAG_PRELIGHT }, test_pointer.Flag.reached);
    try test_rig.framesPainted(win.window);
    const beside = try Pixels.read(header.root);
    defer beside.deinit();
    try testing.expectEqual(rest.at(edge_x, middle), beside.at(edge_x, middle));
    try testing.expectEqual(0, inkDiffering(beside, rest, icon));

    try pointer.hover(header.title_pill);
    try test_rig.framesPainted(win.window);
    const over = try Pixels.read(header.root);
    defer over.deinit();
    try testing.expect(rest.at(edge_x, middle) != over.at(edge_x, middle));
    try testing.expectEqual(movable, inkDiffering(over, rest, icon) > 8);
    try testing.expect(inkDiffering(over, null, icon) > 8);
    try testing.expectEqual(name, try test_rig.boundsIn(header.label, header.root));
}

fn inkDiffering(frame: Pixels, from: ?Pixels, area: c.graphene_rect_t) usize {
    const left: usize = @intFromFloat(area.origin.x);
    const top: usize = @intFromFloat(area.origin.y);
    var pixels: usize = 0;
    for (top..top + @as(usize, @intFromFloat(area.size.height))) |y| {
        for (left..left + @as(usize, @intFromFloat(area.size.width))) |x| {
            const was = if (from) |held| inked(held, x, y, left) else false;
            pixels += @intFromBool(inked(frame, x, y, left) != was);
        }
    }
    return pixels;
}

fn inked(frame: Pixels, x: usize, y: usize, left: usize) bool {
    return !test_rig.near(frame.at(x, y), frame.at(left - 2, y));
}

fn paneRect(rig: *Rig, block: api.BlockId) !c.graphene_rect_t {
    const S = struct {
        rig: *Rig,
        block: api.BlockId,
        r: c.graphene_rect_t = undefined,
        fn reached(s: *@This()) bool {
            const tabs = &s.rig.win.?.tabs;
            const l = (shownWindow(s.rig) orelse return false).layerOf(s.block) orelse return false;
            const f = tabs.frames.get(s.block) orelse return false;
            const wh = tabs.size();
            const want = layout.pixels(f.rect, wh[0], wh[1], tabs.gap());
            if (!std.meta.eql(f.bounds, l.bounds) or c.gtk_widget_compute_bounds(f.root, tabs.overlay, &s.r) == 0) return false;
            return std.meta.eql(want, [4]i32{ @intFromFloat(s.r.origin.x), @intFromFloat(s.r.origin.y), @intFromFloat(s.r.size.width), @intFromFloat(s.r.size.height) });
        }
    };
    var s: S = .{ .rig = rig, .block = block };
    try test_pointer.spinUntil(&s, S.reached);
    return s.r;
}

const Is = struct {
    fn panes(want: usize, w: *const api.Window) bool {
        return w.blockCount() == want;
    }
    fn floats(want: struct { n: usize, minimized: bool = false }, w: *const api.Window) bool {
        var got: usize = 0;
        for (w.layerList()) |l| got += @intFromBool(!l.isTiled() and l.minimized() == want.minimized);
        return got == want.n;
    }
    fn placed(want: struct { block: api.BlockId, x: f64, w: f64, w_px: f64 }, w: *const api.Window) bool {
        const b = (w.layerOf(want.block) orelse return false).bounds;
        return @abs(b[0] * want.w_px - want.x) <= 1 and @abs(b[2] * want.w_px - want.w) <= 1;
    }
    fn front(block: api.BlockId, w: *const api.Window) bool {
        const layers = w.layerList();
        return w.layerOf(block) == &layers[layers.len - 1] and focused(block, w);
    }
    fn focused(block: api.BlockId, w: *const api.Window) bool {
        return w.focused_block_id != null and w.focused_block_id.?.eql(block);
    }
    fn below(want: struct { block: api.BlockId, anchor: api.BlockId }, w: *const api.Window) bool {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const p = layout.plan(arena.allocator(), w) catch return false;
        const b = p.find(want.block) orelse return false;
        const d = p.find(want.anchor) orelse return false;
        return b.rect[1] >= d.rect[1] + d.rect[3] - 0.01 and @abs(b.rect[0] - d.rect[0]) < 0.01;
    }
    fn leftOf(want: struct { block: api.BlockId, anchor: api.BlockId }, w: *const api.Window) bool {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const p = layout.plan(arena.allocator(), w) catch return false;
        const b = p.find(want.block) orelse return false;
        const d = p.find(want.anchor) orelse return false;
        return b.rect[0] + b.rect[2] <= d.rect[0] + 0.01;
    }
    fn alone(block: api.BlockId, w: *const api.Window) bool {
        return w.blockCount() == 1 and focused(block, w) and w.layerOf(block) != null;
    }
    fn zoomed(want: bool, w: *const api.Window) bool {
        return want == (w.tiled_zoomed_block_id != null);
    }
    fn notFocused(block: api.BlockId, w: *const api.Window) bool {
        return w.focused_block_id != null and !w.focused_block_id.?.eql(block);
    }
    fn ownedBy(want: struct { block: api.BlockId, client: api.ClientId }, w: *const api.Window) bool {
        const owner = (w.block(want.block) orelse return false).owner orelse return false;
        return owner.eql(want.client);
    }
};

test "a float moves by its header even where a divider runs behind it, or with Alt from its body, and resizes by its edge, a press raises the float behind but not on a tiled pane, which an unfocused one hides at any Surface opacity, a press on an unfocused float's Close only raises and focuses it, and Minimize All leaves chips at the tab's bottom right whose press shows a float" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const tiled = (try rig.newSession()).pane.block;
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    win.run(.{ .action = .new_floating });
    try waitView(rig, Is.floats, .{ .n = 1 });
    win.run(.{ .action = .new_floating });
    try waitView(rig, Is.floats, .{ .n = 2 });
    const layers = shownWindow(rig).?.layerList();
    const lower = layers[1].blockList()[0].block_id.?;
    const upper = layers[2].blockList()[0].block_id.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    for ([_]api.BlockId{ tiled, upper }, [_]bool{ true, false }) |block, movable| {
        try expectTitleHover(rig, pointer, block, movable);
    }
    const overlay = win.tabs.overlay;
    const w_px: f64 = @floatFromInt(c.gtk_widget_get_width(overlay));
    const over = c.gtk_event_controller_motion_new().?;
    c.gtk_widget_add_controller(overlay, over);
    var r = try paneRect(rig, upper);
    const dragged_from = rig.store.now();
    const from = shownWindow(rig).?.layerOf(upper).?.bounds;
    const header_y = r.origin.y + @as(f32, @floatFromInt(c.gtk_widget_get_height(win.tabs.frames.get(upper).?.header.root))) / 2;
    const divider = try test_rig.boundsIn(win.tabs.handles.items[0].widget, overlay);
    const over_divider = divider.origin.x + divider.size.width / 2;
    try pointer.moveTo(overlay, over_divider, header_y);
    try test_pointer.waitContains(over, true);
    try pointer.press();
    try pointer.moveTo(overlay, over_divider + 100, header_y);
    const Moved = struct {
        fn reached(w: *Window) bool {
            const m = w.tabs.moving orelse return false;
            return m.claimed and !std.meta.eql(m.now, m.from);
        }
    };
    try test_pointer.spinUntil(win, Moved.reached);
    try pointer.release();
    try waitView(rig, Is.placed, .{ .block = upper, .x = from[0] * w_px + 100, .w = from[2] * w_px, .w_px = w_px });
    r = try paneRect(rig, upper);
    const moved = shownWindow(rig).?.layerOf(upper).?.bounds;
    try pointer.moveTo(overlay, r.origin.x + r.size.width - 2, r.origin.y + r.size.height / 2);
    const Edge = struct {
        fn right(w: *Window) bool {
            return w.tabs.edge.right and !w.tabs.edge.top and !w.tabs.edge.bottom;
        }
    };
    try test_pointer.spinUntil(win, Edge.right);
    try pointer.press();
    try pointer.moveTo(overlay, r.origin.x + r.size.width - 62, r.origin.y + r.size.height / 2);
    try test_pointer.spinUntil(win, Moved.reached);
    try pointer.release();
    try waitView(rig, Is.placed, .{ .block = upper, .x = moved[0] * w_px, .w = moved[2] * w_px - 60, .w_px = w_px });
    r = try paneRect(rig, lower);
    try pointer.moveTo(overlay, r.origin.x + 40, r.origin.y + r.size.height / 2);
    try pointer.press();
    try waitView(rig, Is.front, lower);
    try pointer.release();
    r = try paneRect(rig, tiled);
    try pointer.moveTo(overlay, r.origin.x + 40, r.origin.y + r.size.height - 40);
    try pointer.press();
    try waitView(rig, Is.focused, tiled);
    try pointer.release();
    try testing.expectEqual(@as(usize, 1), rig.sent("session.raise_layer", dragged_from));
    try testing.expect(shownWindow(rig).?.layerOf(lower) == &shownWindow(rig).?.layerList()[2]);
    const under = win.tabs.frames.get(tiled).?.term.?;
    try rig.probe(under, "alt-flood");
    try rig.apply("[panes]\ninactive-surface-opacity = 0\n[appearance]\ntint = false\n[cursor]\nblink = \"off\"\n");
    try test_rig.framesRest(win);
    try testing.expect(test_rig.near(try edgeOf(win.tabs.frames.get(lower).?, true), win.chrome().chromePalette().sidebar));
    rig.write(under, "q");
    try rig.apply("");
    // A press on the upper float's uncovered Close, with no drag, while the
    // float isn't focused, is the header's press: it raises and focuses the
    // float, and moves and closes nothing.
    try pointer.click(win.tabs.frames.get(upper).?.header.buttons[5]);
    try waitView(rig, Is.front, upper);
    try testing.expect(rig.sent("session.raise_layer", dragged_from) == 2 and rig.sent("session.resize_layer", dragged_from) == 2 and rig.sent("block.close", dragged_from) == 0);

    // Minimize All: both floats wait as chips 12 px from the tab's bottom
    // right corner.
    win.run(.{ .action = .minimize_all_floating });
    try waitView(rig, Is.floats, .{ .n = 2, .minimized = true });
    const Chips = struct {
        fn two(w: *Window) bool {
            const first = c.gtk_widget_get_first_child(w.tabs.chips) orelse return false;
            return c.gtk_widget_get_next_sibling(first) == c.gtk_widget_get_last_child(w.tabs.chips) and c.gtk_widget_get_width(w.tabs.chips) > 1;
        }
    };
    try test_pointer.spinUntil(win, Chips.two);
    const box = try test_rig.boundsIn(win.tabs.chips, overlay);
    try testing.expectApproxEqAbs(w_px - 12, box.origin.x + box.size.width, 1);
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(c.gtk_widget_get_height(overlay))) - 12, box.origin.y + box.size.height, 1);
    const chip = c.gtk_widget_get_first_child(win.tabs.chips).?;
    try testing.expect(std.mem.startsWith(u8, std.mem.span(c.gtk_widget_get_tooltip_text(chip).?), "Show "));
    // A drag of the chips, past the threshold, to the tab's top left moves
    // them there and writes the corner to config.toml, and shows no float.
    const chips_from = rig.store.now();
    const Corner = struct {
        win: *Window,
        want: config_mod.Corner,
        fn reached(s: @This()) bool {
            return s.win.cfg.config.panes.minimized_corner == s.want;
        }
    };
    try pointer.moveTo(chip, 4, 4);
    try pointer.press();
    try pointer.moveTo(overlay, 60, 60);
    try pointer.moveTo(overlay, 40, 40);
    try pointer.release();
    try test_pointer.spinUntil(Corner{ .win = win, .want = .top_left }, Corner.reached);
    const Cornered = struct {
        win: *Window,
        fn reached(s: @This()) bool {
            const at = test_rig.boundsIn(s.win.tabs.chips, s.win.tabs.overlay) catch return false;
            return @abs(at.origin.x - 12) <= 1 and @abs(at.origin.y - 12) <= 1;
        }
    };
    try test_pointer.spinUntil(Cornered{ .win = win }, Cornered.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.set_layer_state", chips_from));
    // A press on the first chip shows its float in front with focus;
    // Minimize All with one shown hides it, and with none shown shows both,
    // focus in the front one.
    try pointer.click(chip);
    try waitView(rig, Is.front, lower);
    try waitView(rig, Is.floats, .{ .n = 1, .minimized = true });
    win.run(.{ .action = .minimize_all_floating });
    try waitView(rig, Is.floats, .{ .n = 2, .minimized = true });
    win.run(.{ .action = .minimize_all_floating });
    try waitView(rig, Is.floats, .{ .n = 2 });
    try waitView(rig, Is.front, lower);

    const keyboard = try rig.startKeyboard();
    try rig.until(.{ .active = win });
    r = try paneRect(rig, upper);
    const body = shownWindow(rig).?.layerOf(upper).?.bounds;
    try pointer.moveTo(overlay, r.origin.x + r.size.width - 40, r.origin.y + r.size.height / 2);
    try keyboard.hold("alt");
    try pointer.press();
    try pointer.moveTo(overlay, r.origin.x + r.size.width - 100, r.origin.y + r.size.height / 2);
    try test_pointer.spinUntil(win, Moved.reached);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.label.box) == 0);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.zone) == 0);
    try pointer.release();
    try waitView(rig, Is.placed, .{ .block = upper, .x = body[0] * w_px - 60, .w = body[2] * w_px, .w_px = w_px });
    try waitView(rig, Is.front, upper);
    try keyboard.lift("alt");
    try testing.expectEqual(@as(usize, 3), rig.sent("session.resize_layer", dragged_from));
    try testing.expectEqual(@as(usize, 0), rig.sent("session.move_block", dragged_from));
}

/// A theme file for the rig's config, whose colours are neither Ghostty's
/// nor the other client's.
const test_theme = "background = #102030\nforeground = #e0d0c0\npalette = 1=#c01020\n";

fn themedConfig(buf: []u8, rest: []const u8) ![]const u8 {
    var path_buf: [512]u8 = undefined;
    const dir = std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return error.TestNoRuntimeDir);
    const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/nom-test-theme", .{dir}, 0);
    if (c.g_file_set_contents(path.ptr, test_theme.ptr, test_theme.len, null) == 0) return error.TestThemeNotWritten;
    return std.fmt.bufPrint(buf, "[theme]\nlight = \"{s}\"\ndark = \"{s}\"\n{s}", .{ path, path, rest });
}

test "programs that ask get nom's colours, another owner's colours never draw in nom's pane, and another client's Go to Session showing its session requests its block, taking nothing from it; sized another way, the pane says so and draws its cursor's trail at the grid's scale until a press takes the block back; nom.log names each owner, take and size; leaving its session keeps nom's claim, and a real press on its tab row takes the block back from the client that took it; an owned pane then draws its text at its own size in every frame of a split drag, a window resize, a zoom and a sidebar toggle, holds one wait a pane as sizes replace each other, ends the pending size at a refusal or a loss but not at an answer meant for the pane it replaced, and scales as before with smooth resizing off" {
    var config_buf: [1200]u8 = undefined;
    const rig = try Rig.open(try themedConfig(&config_buf, ""));
    defer rig.close();
    const win = rig.win.?;
    const term = try rig.newSession();
    const s = term.pane.session;
    const b = term.pane.block;

    // set_theme: the terminal answers a program's colour queries with nom's.
    try rig.probe(term, "ask");
    try waitScreen(term, "11;rgb:1010/2020/3030");
    try waitScreen(term, "4;1;rgb:c0c0/1010/2020");
    rig.write(term, "q");

    // Another client owns the block with its own colours, which rex now
    // gives programs.
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    other.host().attach(s);
    try test_pointer.spinUntil(other, Attached.reached);
    try other.call("session.own_block", .{ .session_id = s, .block_ids = &[_]api.BlockId{b}, .mode = "take" });
    try other.call("com.superlogical.terminal.set_theme", .{ .session_id = s, .block_id = b, .args = .{ .background = "#00ff00", .palette = &[_][]const u8{"1=#00ff00"} } });

    // nom shows the session again and its pane opens a new stream, so the
    // block's whole state comes in a snapshot.
    _ = try rig.newSession();
    const me = rig.host().client_id.?;
    const shown_at = rig.store.now();
    try other.call("client.perform", .{ .client_id = me, .action = "session.select", .args = .{ .session_id = s } });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = b } });
    const shown_by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (test_rig.records(rig.host(), .answer, "session.own_block", shown_at) == 0) : (win.pump()) if (os.monotonicNs() > shown_by) return error.TestHung;
    const w = rig.host().view(s).?.windowOf(b).?.window_id.?;
    var request_buf: [160]u8 = undefined;
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&request_buf, "claim session={f} window={f} mode=request blocks=1\n", .{ s, w })));
    try testing.expectEqual(@as(usize, 1), rig.sent("session.own_block", shown_at));
    const again = rig.findPane(null, b, true).?;
    try rig.probe(again, "paint-ask");
    // The other client's colours are the terminal's: a program asking gets them.
    try waitScreen(again, "4;1;rgb:0000/ffff/0000");
    try waitScreen(again, "11;rgb:0000/ffff/0000");
    try nextFrame(again);
    const frame = try Pixels.over(again.theme.background, again.area);
    defer frame.deinit();
    try frame.capture("theme-own-under-another-owner.png");
    rig.write(again, "q");
    const centre = cellCentre(again, 3, 0);
    const painted = frame.at(@intFromFloat(centre[0]), @intFromFloat(centre[1]));
    try testing.expectEqual(@as(u24, 0xc01020), painted);
    try testing.expectEqual(@as(u24, 0x102030), frame.at(frame.width - 2, frame.height - 2));

    // The other client sizes the terminal its own way: nom draws it fitted
    // under "Sized by another client", and a real press on that takes the
    // block for this window, whose size it then takes.
    try other.call("com.superlogical.terminal.resize", .{ .session_id = s, .block_id = b, .args = .{ .columns = 30, .rows = 8, .cell_width_px = 8, .cell_height_px = 16 } });
    const f = win.tabs.frames.get(b).?;
    try test_pointer.spinUntil(f, Sized.shown);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    // The wheel over the fitted grid reaches a program at the cell it is
    // drawn over: rex finds the cell from the pixel nom sends, which is in
    // the owner's cells. The wheel takes nothing.
    try rig.probe(again, "track");
    try pointAtCell(pointer, again, 20, 5);
    try pointer.wheel(1);
    try waitScreen(again, "\\x1b[<65;21;6M");
    rig.write(again, "q");
    const Shrunk = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.last_fit.?.scale < 1;
        }
        fn crossed(t: *TerminalWidget) bool {
            return t.trail.trail.count > 0 and t.motion.to[0] == 39;
        }
    };
    const own = again.last_fit.?;
    try other.call("com.superlogical.terminal.resize", .{ .session_id = s, .block_id = b, .args = .{ .columns = again.fb_w / own.cell_w * 5 / 4, .rows = 20, .cell_width_px = 8, .cell_height_px = 16 } });
    try test_pointer.spinUntil(again, Shrunk.reached);
    test_rig.animations(true);
    defer test_rig.animations(false);
    try rig.apply(try themedConfig(&config_buf, "[cursor]\nshader = \"stretch\"\n"));
    rig.write(again, "printf '\\033[5;10H'; sleep 0.3; printf '\\033[5;40H'; read go\r");
    try test_pointer.spinUntil(again, Shrunk.crossed);
    const shrunk = again.last_fit.?;
    const newest = again.trail.trail.moves[0];
    try testing.expectApproxEqAbs(30 * @as(f32, @floatFromInt(shrunk.cell_w)) * shrunk.scale, newest.to.x - newest.from.x, 0.5);
    try rig.apply(try themedConfig(&config_buf, ""));
    test_rig.animations(false);
    rig.write(again, "\r");
    try pointer.moveTo(f.sized.?, @floatFromInt(@divTrunc(c.gtk_widget_get_width(f.sized.?), 2)), @floatFromInt(@divTrunc(c.gtk_widget_get_height(f.sized.?), 2)));
    try pointer.press();
    try pointer.release();
    try test_pointer.spinUntil(f, Sized.gone);
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = s, .b = b }, Owns.reached);

    // nom.log says who sized the block: the other client's take and its
    // size, the size nom asks, nom's take back and the size rex then sets
    // by nom.
    const them = other.host().client_id.?;
    const grid = again.grid;
    var bufs: [6][512]u8 = undefined;
    for ([_][]const u8{
        try std.fmt.bufPrint(&bufs[0], "host:rig owner session={f} block={f} owner={f} previous={f} reason=take me={f}\n", .{ s, b, them, me, me }),
        try std.fmt.bufPrint(&bufs[1], " resized block={f} cols=30 rows=8 cell_w=8 cell_h=16 owner={f}\n", .{ b, them }),
        try std.fmt.bufPrint(&bufs[2], " resize block={f} cols={d} rows={d} cell_w={d} cell_h={d} frame_w={d} frame_h={d} owner=other sent=true why=new\n", .{ b, grid[0], grid[1], grid[2], grid[3], again.fb_w, again.fb_h }),
        try std.fmt.bufPrint(&bufs[3], "host:rig take session={f} block={f} owner={f} active=", .{ s, b, them }),
        try std.fmt.bufPrint(&bufs[4], "host:rig owner session={f} block={f} owner={f} previous={f} reason=take me={f}\n", .{ s, b, me, them, me }),
        try std.fmt.bufPrint(&bufs[5], " resized block={f} cols={d} rows={d} cell_w={d} cell_h={d} owner={f}\n", .{ b, grid[0], grid[1], grid[2], grid[3], me }),
    }) |line| {
        if (!try test_rig.logHas(line)) std.debug.print("nom.log has no line holding \"{s}\"\n", .{line});
        try testing.expect(try test_rig.logHas(line));
    }

    // Leaving the session asks rex nothing, as Rex.app keeps its claim when
    // it shows another session, so the block stays nom's, at nom's size. The
    // new tab's own_block request runs in order behind any disown the leave
    // sent, and a detach would go at that disown's answer.
    const left = rig.store.now();
    _ = try rig.newSession();
    const by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (test_rig.records(rig.host(), .answer, "session.own_block", left) == 0) : (win.pump()) if (os.monotonicNs() > by) return error.TestHung;
    try testing.expectEqual(@as(usize, 0), rig.sent("session.disown_block", left));
    try testing.expectEqual(@as(usize, 0), rig.sent("session.detach", left));
    var held: [96]u8 = undefined;
    try testing.expect(try other.answerHas("com.superlogical.terminal.size", .{ .session_id = s, .block_id = b }, try std.fmt.bufPrint(&held, "\"owner\":\"{f}\"", .{me})));

    try other.call("session.own_block", .{ .session_id = s, .block_ids = &[_]api.BlockId{b}, .mode = "take" });
    try test_pointer.spinUntil(Owns{ .h = other.host(), .s = s, .b = b }, Owns.reached);
    var take_buf: [160]u8 = undefined;
    const take_line = try std.fmt.bufPrint(&take_buf, "claim session={f} window={f} mode=take blocks=1\n", .{ s, w });
    const takes = try test_rig.logCount(take_line);
    const pressed_at = rig.store.now();
    try pointer.click(win.sidebar.cells.get(.{ .kind = .tab, .id = w.uuid }).?.row);
    try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "session.own_block", .since = pressed_at }, Sent.reached);
    try testing.expectEqual(takes + 1, try test_rig.logCount(take_line));
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = s, .b = b }, Owns.reached);

    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, b);
    const right = shownWindow(rig).?.focused_block_id.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s, .block = right, .fit = true } });
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = s, .b = right }, Owns.reached);
    const width = c.gtk_widget_get_width(win.window);
    const height = c.gtk_widget_get_height(win.window);
    const replaced = rig.findPane(s, right, true).?;
    _ = try rig.newTab(try Block.of(rig, replaced), &.{try Block.of(rig, rig.findPane(s, b, true).?)});
    win.run(.{ .action = .tab_previous });
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s, .block = right, .fit = true } });
    const left_behind = rig.findPane(s, right, true).?;
    const Unanswered = struct {
        term: *TerminalWidget,
        was: [4]u16,
        fn reached(u: @This()) bool {
            return !std.mem.eql(u16, &u.was, &u.term.grid) and u.term.size_wait != null;
        }
    };
    const before_leaving = left_behind.grid;
    rig.views_held = true;
    c.gtk_window_set_default_size(@ptrCast(win.window), width, height - 160);
    try test_pointer.spinUntil(Unanswered{ .term = left_behind, .was = before_leaving }, Unanswered.reached);
    const stale = left_behind.size_wait.?;
    win.run(.{ .action = .tab_next });
    win.refresh();
    win.run(.{ .action = .tab_previous });
    win.refresh();
    const fresh = win.tabs.frames.get(right).?.term.?;
    try test_pointer.spinUntil(Unanswered{ .term = fresh, .was = .{ 0, 0, 0, 0 } }, Unanswered.reached);
    try test_pointer.spinUntil(SizeAnswerRead{ .rig = rig, .owner = fresh.size_wait.? }, SizeAnswerRead.reached);
    const answers = &rig.host().outcomes;
    var held_back = answers.items.len;
    while (held_back > 0) {
        held_back -= 1;
        const waiter = answers.items[held_back].owner;
        if (waiter == stale or waiter == fresh.size_wait.?) answers.orderedRemove(held_back).deinit(rig.store.alloc);
    }
    try answers.append(rig.store.alloc, .{ .owner = stale, .id = 0, .result = .{ .failed = try rig.store.alloc.dupe(u8, "refused") } });
    rig.landViews();
    try testing.expectEqual(.owed, fresh.size_answer);
    var restored: Frames = .{ .term = fresh, .grid = fresh.grid };
    c.gtk_window_set_default_size(@ptrCast(win.window), width, height);
    try test_pointer.spinUntil(&restored, Frames.resized);

    const owned = rig.findPane(s, right, true).?;
    var still_buf: [1300]u8 = undefined;
    try rig.apply(try themedConfig(&still_buf, "[cursor]\nblink = \"off\"\n"));
    var frames: Frames = .{ .term = owned, .grid = owned.grid };
    const clock = c.gtk_widget_get_frame_clock(win.window).?;
    const watching = c.g_signal_connect_data(clock, "after-paint", @ptrCast(&Frames.painted), &frames, null, 0);
    defer c.g_signal_handler_disconnect(clock, watching);
    try test_pointer.spinUntil(&frames, Frames.caughtUp);

    const handle = win.tabs.handles.items[0];
    try pointer.moveTo(handle.widget, @floatFromInt(@divTrunc(c.gtk_widget_get_width(handle.widget), 2)), 20);
    frames.from(owned.grid);
    try pointer.press();
    try pointer.moveTo(win.tabs.overlay, @floatFromInt(@divTrunc(c.gtk_widget_get_width(win.tabs.overlay), 4)), 20);
    try frames.expectOwnSize();
    frames.from(owned.grid);
    try pointer.release();

    for ([_][2]c_int{ .{ width - 200, height - 160 }, .{ width, height } }) |size| {
        frames.from(owned.grid);
        c.gtk_window_set_default_size(@ptrCast(win.window), size[0], size[1]);
        try frames.expectOwnSize();
    }
    for ([_]@import("../desk/actions.zig").Action{ .zoom, .zoom, .sidebar_toggle, .sidebar_toggle }) |action| {
        errdefer std.debug.print("resize by {t}\n", .{action});
        frames.from(owned.grid);
        win.run(.{ .action = action });
        try frames.expectOwnSize();
    }

    owned.pane.stats.stream_open.store(false, .monotonic);
    win.pump();
    try testing.expect(!owned.size_pending);
    owned.pane.stats.stream_open.store(true, .monotonic);
    win.pump();
    try testing.expect(owned.size_pending);

    for ([_]bool{ false, true }, [_]c_int{ height - 160, height }) |lost, tall| {
        rig.views_held = true;
        frames.from(owned.grid);
        c.gtk_window_set_default_size(@ptrCast(win.window), width, tall);
        try test_pointer.spinUntil(&frames, Frames.pendingAsked);
        try test_rig.framesRest(win);
        try testing.expect(!frames.caughtUp());
        const waits = win.waiting(.sized);
        frames.from(owned.grid);
        c.gtk_window_set_default_size(@ptrCast(win.window), width - 80, tall);
        try test_pointer.spinUntil(&frames, Frames.pendingAsked);
        try test_rig.framesRest(win);
        try testing.expectEqual(waits, win.waiting(.sized));
        const draws = owned.stats.draws;
        owned.setSizePending(false);
        try rig.until(.{ .drew = .{ .term = owned, .from = draws } });
        owned.setSizePending(true);
        try rig.host().outcomes.append(rig.store.alloc, .{ .owner = owned.size_wait.?, .id = 0, .result = if (lost) .lost else .{ .failed = try rig.store.alloc.dupe(u8, "refused") } });
        rig.landViews();
        try testing.expect(!owned.size_pending);
        try test_pointer.spinUntil(&frames, Frames.caughtUp);
    }

    var off_buf: [1300]u8 = undefined;
    try rig.apply(try themedConfig(&off_buf, "[cursor]\nblink = \"off\"\n[resizing]\nsmooth = false\n"));
    frames.from(owned.grid);
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(&frames, Frames.resized);
    try testing.expect(frames.fitted > 0);
}

const Frames = struct {
    term: *TerminalWidget,
    grid: [4]u16,
    draws: u64 = 0,
    behind: usize = 0,
    fitted: usize = 0,

    fn painted(_: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
        const self: *Frames = @ptrCast(@alignCast(data.?));
        if (self.term.stats.draws == self.draws) return;
        self.draws = self.term.stats.draws;
        const drawn = self.term.last_fit orelse return;
        self.fitted += @intFromBool(drawn.mode == .fitted);
        self.behind += @intFromBool(!self.caughtUp());
    }

    fn caughtUp(self: *Frames) bool {
        const drawn = self.term.last_fit orelse return false;
        return drawn.grid_cols == self.term.grid[0] and drawn.grid_rows == self.term.grid[1];
    }

    fn resized(self: *Frames) bool {
        return !std.mem.eql(u16, &self.grid, &self.term.grid) and self.caughtUp();
    }

    fn pendingAsked(self: *Frames) bool {
        return !std.mem.eql(u16, &self.grid, &self.term.grid) and self.term.size_pending;
    }

    fn from(self: *Frames, grid: [4]u16) void {
        self.grid = grid;
        self.behind = 0;
        self.fitted = 0;
    }

    fn expectOwnSize(self: *Frames) !void {
        try test_pointer.spinUntil(self, resized);
        try testing.expect(self.behind > 0);
        try testing.expectEqual(@as(usize, 0), self.fitted);
    }
};

const SizeAnswerRead = struct {
    rig: *Rig,
    owner: store_mod.Owner,

    fn reached(read: @This()) bool {
        read.rig.store.pump();
        for (read.rig.host().outcomes.items) |o| if (o.owner == read.owner) return true;
        return false;
    }
};

const Attached = struct {
    fn reached(o: *Rig) bool {
        return o.host().joined != null;
    }
};

const Active = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    w: api.WindowId,
    fn reached(at: @This()) bool {
        const id = (at.h.view(at.s) orelse return false).active_window_id orelse return false;
        return id.eql(at.w);
    }
};

pub const Sized = struct {
    pub fn shown(fr: *tab_area.Frame) bool {
        return fr.sized_side != null and c.gtk_widget_get_visible(fr.sized.?) != 0 and c.gtk_widget_get_width(fr.sized.?) > 0;
    }
    pub fn gone(fr: *tab_area.Frame) bool {
        return fr.sized_side == null and !(fr.term.?.last_fit.?.mode == .fitted);
    }
};

pub const Owns = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    b: api.BlockId,
    pub fn reached(o: Owns) bool {
        const win = (o.h.view(o.s) orelse return false).windowOf(o.b) orelse return false;
        const owner = (win.block(o.b) orelse return false).owner orelse return false;
        return owner.eql(o.h.client_id orelse return false);
    }
};

test "a program that exits shows the Exited badge, its status in the tooltip, while its block stays" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    try testing.expect(rig.win.?.tabs.frames.get(term.pane.block).?.exited == null);
    rig.write(term, "exit 3\r");
    // rex closes the block soon after its program exits; until then the
    // pane shows the badge.
    const Badged = struct {
        rig: *Rig,
        block: api.BlockId,
        tip: ?[]u8 = null,
        gone: bool = false,
        fn reached(s: *@This()) bool {
            const f = s.rig.win.?.tabs.frames.get(s.block) orelse {
                s.gone = true;
                return true;
            };
            const badge = f.exited orelse return false;
            s.tip = a.dupe(u8, std.mem.span(c.gtk_widget_get_tooltip_text(badge))) catch return false;
            return true;
        }
    };
    var badged: Badged = .{ .rig = rig, .block = term.pane.block };
    try test_pointer.spinUntil(&badged, Badged.reached);
    try testing.expect(!badged.gone);
    defer a.free(badged.tip.?);
    try testing.expectEqualStrings("Exited with status 3", badged.tip.?);
}

test "the pane pill sits on the pane's bottom edge, at its right or its centre, takes a click only on a button and never the keyboard, and goes when hidden" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    const frame = rig.win.?.tabs.frames.get(term.pane.block).?;
    const Laid = struct {
        frame: *tab_area.Frame,
        width: i32 = 0,
        fn reached(s: *@This()) bool {
            const box = s.frame.pill.box orelse return false;
            const w = c.gtk_widget_get_width(box);
            if (c.gtk_widget_get_mapped(box) == 0 or w == 0 or w == s.width) return false;
            s.width = w;
            return true;
        }
    };
    const wrap = frame.wrap.?;
    const width: f32 = @floatFromInt(c.gtk_widget_get_width(wrap));
    const height: f32 = @floatFromInt(c.gtk_widget_get_height(wrap));
    var laid: Laid = .{ .frame = frame };
    frame.pill.set(&.{ .{ .text = "VISUAL", .style = .name }, .{ .text = "7:9" } }, .bottom_right);
    try test_pointer.spinUntil(&laid, Laid.reached);
    var rect = try test_rig.boundsIn(frame.pill.box.?, wrap);
    try testing.expectApproxEqAbs(width - 8, rect.origin.x + rect.size.width, 0.5);
    try testing.expectApproxEqAbs(height - 8, rect.origin.y + rect.size.height, 0.5);
    // Words alone let a click through to the pane, on the pill and beside
    // it on its row; a button takes it.
    const mid_y = rect.origin.y + rect.size.height / 2;
    try testing.expect(c.gtk_widget_pick(wrap, rect.origin.x + rect.size.width / 2, mid_y, c.GTK_PICK_DEFAULT) == term.area);
    try testing.expect(c.gtk_widget_pick(wrap, 20, mid_y, c.GTK_PICK_DEFAULT) == term.area);

    frame.pill.set(&.{ .{ .text = "^B", .style = .key }, .{ .text = "Show Keys", .style = .button }, .{ .text = "for the keys", .style = .plain } }, .bottom_centre);
    try testing.expect(c.gtk_widget_get_can_target(frame.pill.box.?) != 0);
    const button = c.gtk_widget_get_next_sibling(c.gtk_widget_get_first_child(frame.pill.box.?).?).?;
    try testing.expect(c.gtk_widget_get_focusable(button) == 0);
    try test_pointer.spinUntil(&laid, Laid.reached);
    rect = try test_rig.boundsIn(frame.pill.box.?, wrap);
    try testing.expectApproxEqAbs(width / 2, rect.origin.x + rect.size.width / 2, 1);
    try testing.expectApproxEqAbs(height - 8, rect.origin.y + rect.size.height, 0.5);

    const restart: @import("pill.zig").Segment = .{ .text = "Restart", .style = .button };
    frame.pill.set(&.{ .{ .text = "Off", .style = .name }, restart }, .bottom_centre);
    try test_pointer.spinUntil(&laid, Laid.reached);
    const whole = try test_rig.boundsIn(c.gtk_widget_get_last_child(frame.pill.box.?).?, frame.pill.box.?);
    const words: [300]u8 = @splat('w');
    frame.pill.set(&.{ .{ .text = &words, .style = .name }, restart }, .bottom_centre);
    try test_pointer.spinUntil(&laid, Laid.reached);
    rect = try test_rig.boundsIn(frame.pill.box.?, wrap);
    try testing.expect(rect.origin.x >= 0);
    try testing.expect(rect.origin.x + rect.size.width <= width);
    try testing.expect(c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(c.gtk_widget_get_first_child(frame.pill.box.?).?))) != 0);
    const cut = try test_rig.boundsIn(c.gtk_widget_get_last_child(frame.pill.box.?).?, frame.pill.box.?);
    try testing.expectEqual(whole.size.width, cut.size.width);

    const box = frame.pill.box.?;
    _ = c.g_object_ref(box);
    defer c.g_object_unref(box);
    frame.pill.hide();
    try testing.expect(frame.pill.box == null);
    try testing.expect(c.gtk_widget_get_parent(box) == null);
}

fn keymapRead(h: *store_mod.Host) bool {
    return !h.awaits("client.keymap");
}

test "a plugin block that can't run says why over its pane, a pane made while it was down too, and only a press of Restart, from another pane or its own, runs the plugin again and draws the block at its size; a key sequence's pill and a mode's take the notice's place until they end, a key typed into the down pane goes nowhere, and a second press sends nothing" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = win });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const term = try rig.newSession();
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const host = rig.host();
    const init_lua = try test_rig.initLuaOf(rig, arena.allocator());
    const module = try std.fs.path.join(arena.allocator(), &.{ std.fs.path.dirname(init_lua).?, "clock.lua" });
    try test_rig.writeFile(module, test_rig.clockModule("12:04"));
    try test_rig.writeFile(init_lua, test_rig.clock_plugin);
    defer test_rig.cleanLoad(rig, init_lua) catch {};
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .reloaded = win });
    try test_pointer.spinUntil(test_rig.PluginRuns{ .host = host }, test_rig.PluginRuns.reached);
    rig.store.waits_ms = &.{std.time.ms_per_min};
    try test_pointer.spinUntil(host, keymapRead);
    try test_rig.bindKeys(win, host,
        \\{"bindings":[{"keys":["ctrl+b","/"],"action":"client.sidebar.toggle","source":"init.lua:1"},
        \\{"keys":["ctrl+shift+m"],"action":"client.mode.enter","args":{"name":"nomtest"},"source":"init.lua:2"},
        \\{"keys":["q"],"action":"client.mode.exit","mode":"nomtest","source":"init.lua:3"}],
        \\"modes":[{"name":"nomtest","exclusive":true}]}
    );
    const sequence = "Ctrl+B Show Keys";
    const mode = "nomtest Q esc Exit Mode";

    _ = host.callWith("session.new_split", .{ .session_id = term.pane.session, .anchor_id = term.pane.block, .direction = "horizontal", .side = "after", .layout = .{ .block = .{ .flavor = "example.clock.clock" } } }, .none);
    const beside = (try rig.tabAppears(try Block.of(rig, term), &.{})).block;
    try waitScreen(rig.findPane(null, beside, true).?, "12:04");
    _ = host.callWith("session.new_window", .{ .session_id = term.pane.session, .focus = false, .layout = .{ .block = .{ .flavor = "example.clock.clock" } } }, .none);
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = 2 }, TabCount.reached);

    try test_rig.writeFile(module, test_rig.broken_clock);
    const broke_from = rig.store.now();
    _ = host.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = beside, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    var frame = win.tabs.frames.get(beside).?;
    try testing.expect(frame.pill.marked("nom-pill-restart"));
    try testing.expectEqualStrings("The plugin refused to start: " ++ test_rig.clock_refused, frame.pill.tipText().?);
    try testing.expectEqual(@as(usize, 1), rig.sent("server.plugin_restart", broke_from));
    const down_pane = rig.findPane(null, beside, true).?;
    const Cleared = struct {
        fn reached(t: *TerminalWidget) bool {
            return test_rig.count(t, "12:04") == 0;
        }
    };
    try test_pointer.spinUntil(down_pane, Cleared.reached);

    try pointer.click(down_pane.area);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = beside }, test_rig.Focus.reached);
    const typed_from = rig.store.now();
    try keyboard.press("a");
    try keyboard.press("ctrl+b");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = sequence }, PillReads.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", typed_from));
    win.pump();
    try testing.expect(PillReads.reached(.{ .pill = &frame.pill, .words = sequence }));
    try keyboard.press("escape");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = sequence, .present = false }, PillReads.reached);
    try testing.expectEqualStrings(test_rig.clock_refused, frame.pill.nameText() orelse "");
    try testing.expect(frame.pill.marked("nom-pill-restart"));
    try keyboard.press("ctrl+shift+m");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = mode }, PillReads.reached);
    win.pump();
    try testing.expect(PillReads.reached(.{ .pill = &frame.pill, .words = mode }));
    try keyboard.press("q");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = mode, .present = false }, PillReads.reached);
    try testing.expectEqualStrings(test_rig.clock_refused, frame.pill.nameText() orelse "");

    try pointer.click(term.area);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block }, test_rig.Focus.reached);
    try test_rig.writeFile(module, test_rig.clockModule("12:05"));
    const asked_from = rig.store.now();
    try pointer.click(test_rig.find(frame.pill.box.?, .{ .class = "nom-pill-button" }).?);
    try test_pointer.spinUntil(test_rig.NoticeGone{ .win = win, .block = beside }, test_rig.NoticeGone.reached);
    try waitScreen(down_pane, "12:05");
    try test_pointer.spinUntil(test_rig.RexSized{ .term = down_pane }, test_rig.RexSized.reached);
    try testing.expect(rig.sent("example.clock.resize", asked_from) > 0);
    try testing.expect(rig.sent("example.clock.set_theme", asked_from) > 0);
    try testing.expectEqual(@as(usize, 1), rig.sent("server.plugin_restart", asked_from));

    try test_rig.writeFile(module, test_rig.broken_clock);
    _ = host.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = beside, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    const first_tab = [_]api.BlockId{ term.pane.block, beside };
    win.run(.{ .action = .tab_next });
    const OtherTab = struct {
        win: *Window,
        first: [2]api.BlockId,
        fn reached(s: @This()) bool {
            const now = s.win.tabs.focused orelse return false;
            return !now.eql(s.first[0]) and !now.eql(s.first[1]);
        }
    };
    try test_pointer.spinUntil(OtherTab{ .win = win, .first = first_tab }, OtherTab.reached);
    const made_down = win.tabs.focused.?;
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = made_down, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try testing.expect(rig.findPane(null, made_down, false) == null);
    frame = win.tabs.frames.get(made_down).?;
    try testing.expectEqual(.failed, frame.term.?.size_answer);
    try keyboard.press("ctrl+shift+m");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = mode }, PillReads.reached);
    try test_rig.writeFile(module, test_rig.clockModule("12:06"));
    _ = host.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = made_down, .fit = false } });
    try waitScreen(rig.findPane(null, made_down, false).?, "12:06");
    try testing.expect(PillReads.reached(.{ .pill = &frame.pill, .words = mode }));
    try keyboard.press("q");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.pill, .words = "" }, PillReads.reached);

    try test_rig.writeFile(module, test_rig.broken_clock);
    _ = host.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = made_down, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try test_rig.writeFile(module, test_rig.clockModule("12:07"));
    try pointer.click(test_rig.find(frame.pill.box.?, .{ .class = "nom-pill-button" }).?);
    try waitScreen(rig.findPane(null, made_down, false).?, "12:07");

    try test_rig.writeFile(module, test_rig.broken_clock);
    _ = host.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = made_down, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try test_rig.writeFile(module, test_rig.clockModule("12:08"));
    const button = test_rig.find(frame.pill.box.?, .{ .class = "nom-pill-button" }).?;
    const twice_from = rig.store.now();
    for (0..2) |_| _ = c.g_signal_emit_by_name(button, "clicked");
    try testing.expectEqual(@as(usize, 1), rig.sent("server.plugin_restart", twice_from));
    try waitScreen(rig.findPane(null, made_down, false).?, "12:08");
}

const Counted = struct {
    frame: *tab_area.Frame,
    want: []const u8,
    fn reached(s: @This()) bool {
        if (s.frame.find.box == null) return false;
        return std.mem.eql(u8, s.want, std.mem.span(c.gtk_label_get_text(@ptrCast(s.frame.find.count))));
    }
};

test "Find's chord opens its bar with the keys in its entry; a typed needle counts its matches from the bottom-most, Enter moves up a match and shift+Enter back, and Escape closes it and gives the pane back the keys; the bar fades in as it opens" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = rig.win.? });
    const term = try rig.newSession();
    try rig.probe(term, "find");
    const frame = rig.win.?.tabs.frames.get(term.pane.block).?;
    try keyboard.press("ctrl+shift+f");
    try test_pointer.spinUntil(Counted{ .frame = frame, .want = "" }, Counted.reached);
    try keyboard.typeText("match");
    try test_pointer.spinUntil(Counted{ .frame = frame, .want = "1/3" }, Counted.reached);
    // With the bar open Ctrl+Shift+Alt+G is Find Previous, which opens no Go to Directory.
    for ([_][2][]const u8{ .{ "return", "2/3" }, .{ "shift+return", "1/3" }, .{ "return", "2/3" }, .{ "ctrl+shift+alt+g", "1/3" } }, 0..) |leg, i| {
        errdefer std.debug.print("Find leg {d}: {s} to {s}\n", .{ i, leg[0], leg[1] });
        try keyboard.press(leg[0]);
        try test_pointer.spinUntil(Counted{ .frame = frame, .want = leg[1] }, Counted.reached);
    }
    try testing.expect(rig.win.?.folder == null);
    try keyboard.press("escape");
    const Closed = struct {
        frame: *tab_area.Frame,
        fn reached(s: @This()) bool {
            return s.frame.find.box == null and c.gtk_widget_has_focus(s.frame.term.?.area) != 0;
        }
    };
    try test_pointer.spinUntil(Closed{ .frame = frame }, Closed.reached);

    test_rig.animations(true);
    defer test_rig.animations(false);
    try rig.apply("[appearance]\nanimation = \"natural\"\n");
    rig.win.?.run(.{ .action = .find_open });
    try testing.expect(try test_rig.fadesIn(frame.find.box.?));
}

const PillReads = struct {
    pill: *const @import("pill.zig").Pill,
    words: []const u8,
    present: bool = true,
    fn reached(s: @This()) bool {
        var buf: [256]u8 = undefined;
        return std.mem.eql(u8, s.words, pillWords(s.pill, &buf)) == s.present;
    }
};

fn pillWords(pill: *const @import("pill.zig").Pill, out: []u8) []const u8 {
    var texts: [16][]const u8 = undefined;
    var n: usize = 0;
    if (pill.box) |box| test_rig.labelsOf(box, &texts, &n);
    var w: std.Io.Writer = .fixed(out);
    for (texts[0..n], 0..) |text, i| w.print("{s}{s}", .{ if (i > 0) " " else "", text }) catch {};
    return w.buffered();
}

fn enterCopyMode(keyboard: *test_keyboard.Keyboard) !void {
    try keyboard.press("ctrl+shift+alt+c");
}

const Findless = struct {
    term: *TerminalWidget,
    fn reached(s: @This()) bool {
        const shared = s.term.pane.shared.lock();
        defer s.term.pane.shared.unlock();
        const v = if (shared.viewport) |*held| held else return false;
        return v.find == null and v.copy == null;
    }
};

test "copy mode: its chord begins it with a pill at the bottom right, its keys are its own and none reaches the program, v e y copies a word and leaves, Escape leaves with nothing copied, a search from the bar and n and N move the cursor and leaving ends the search, and another pane taking the focus ends it" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = rig.win.? });
    const term = try rig.newSession();
    try rig.probe(term, "find");
    const frame = rig.win.?.tabs.frames.get(term.pane.block).?;
    const On = struct {
        term: *TerminalWidget,
        on: bool,
        fn reached(s: @This()) bool {
            return (s.term.copyView() != null) == s.on;
        }
    };
    // A key right after the chord, before any frame shows copy mode, is copy
    // mode's: the program gets nothing. A key right after leaving is the
    // program's. Each waits on nothing in between.
    // The program reads in order, so its sentinel x after the z shows that z
    // never reached it.
    try enterCopyMode(keyboard);
    try keyboard.press("z");
    // The cursor is on the sixth row, under "probe find ready".
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "COPY 5:1" }, PillReads.reached);
    try keyboard.press("escape");
    try keyboard.press("x");
    try waitCount(term, "got b'x'", 1);
    try testing.expectEqual(@as(usize, 1), count(term, "got "));
    try test_pointer.spinUntil(On{ .term = term, .on = false }, On.reached);
    try enterCopyMode(keyboard);
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "COPY 6:1" }, PillReads.reached);
    try testing.expectEqual(@as(c_uint, c.GTK_ALIGN_END), c.gtk_widget_get_halign(frame.copy_pill.box.?));
    // k k k w: "three" of "match three"; v e: selected; its keys are copy mode's.
    try keyboard.typeText("kkkwve");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "VISUAL 3:11" }, PillReads.reached);
    try keyboard.press("y");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "" }, PillReads.reached);
    try test_pointer.spinUntil(ClipboardHolds{ .clipboard = c.gtk_widget_get_clipboard(rig.win.?.window).?, .want = "three" }, ClipboardHolds.reached);
    // Nothing typed in copy mode reached the program: it has read only the
    // key typed now, after copy mode.
    try keyboard.press("x");
    try waitCount(term, "got b'x'", 2);
    try testing.expectEqual(@as(usize, 2), count(term, "got "));
    try enterCopyMode(keyboard);
    try test_pointer.spinUntil(On{ .term = term, .on = true }, On.reached);
    try keyboard.typeText("kve");
    try keyboard.press("escape");
    try test_pointer.spinUntil(On{ .term = term, .on = false }, On.reached);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("three", try clipboardText(rig.win.?, &buf));
    try testing.expectEqual(@as(usize, 2), count(term, "got "));
    // / opens the bar for copy mode's search; Enter goes to the match after
    // the cursor, wrapping to the first, n goes on, N goes back.
    try enterCopyMode(keyboard);
    try test_pointer.spinUntil(On{ .term = term, .on = true }, On.reached);
    try keyboard.press("/");
    try test_pointer.spinUntil(Counted{ .frame = frame, .want = "" }, Counted.reached);
    try keyboard.typeText("match");
    try test_pointer.spinUntil(Counted{ .frame = frame, .want = "1/3" }, Counted.reached);
    try keyboard.press("return");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "COPY 1:1" }, PillReads.reached);
    try testing.expect(frame.find.box == null);
    try keyboard.press("n");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "COPY 2:1" }, PillReads.reached);
    try keyboard.press("shift+n");
    try test_pointer.spinUntil(PillReads{ .pill = &frame.copy_pill, .words = "COPY 1:1" }, PillReads.reached);
    try keyboard.press("q");
    try test_pointer.spinUntil(Findless{ .term = term }, Findless.reached);
    try testing.expectEqual(@as(usize, 2), count(term, "got "));
    try enterCopyMode(keyboard);
    try test_pointer.spinUntil(On{ .term = term, .on = true }, On.reached);
    rig.win.?.run(.{ .action = .split_right });
    try test_pointer.spinUntil(On{ .term = term, .on = false }, On.reached);
}

const PathTyped = struct {
    win: *Window,
    text: []const u8,
    fn reached(s: @This()) bool {
        const view = s.win.insert_path orelse return false;
        return std.mem.eql(u8, std.mem.span(c.gtk_editable_get_text(@ptrCast(view.entry))), s.text);
    }
};

const ListsRow = struct {
    win: *Window,
    label: []const u8,
    fn reached(s: @This()) bool {
        const view = s.win.insert_path orelse return false;
        for (view.rows) |row| if (std.mem.eql(u8, row.label, s.label)) return true;
        return false;
    }
};

test "Insert Path opens at the cursor and lists the program's directory; typing narrows it, Enter on a file types its path, shift+Enter on a folder types it quoted, Escape types nothing, and the paths chosen are listed first the next time; it keeps the keyboard and its pane while another client splits or opens a tab, and goes with its pane, a key held in it typing nothing and what is typed next reaching the focused one; Go to Directory keeps what is typed before its folders are listed, and its tab runs the startup command" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = rig.win.? });
    const term = try rig.newSession();
    rig.write(term, "mkdir -p 'zz dir' && touch zz-probe-file.txt\r");
    try waitCount(term, "zz-probe-file.txt", 1);
    const win = rig.win.?;
    try keyboard.press("ctrl+shift+i");
    try test_pointer.spinUntil(ListsRow{ .win = win, .label = "zz-probe-file.txt" }, ListsRow.reached);
    try testing.expectEqual(insert_path_mod.Kind.folder, win.insert_path.?.rows[0].kind);
    try keyboard.typeText("zz-");
    const Narrow = struct {
        win: *Window,
        fn reached(s: @This()) bool {
            const rows = (s.win.insert_path orelse return false).rows;
            return rows.len == 2 and std.mem.eql(u8, rows[0].label, "zz dir") and std.mem.eql(u8, rows[1].label, "zz-probe-file.txt");
        }
    };
    try test_pointer.spinUntil(Narrow{ .win = win }, Narrow.reached);
    try keyboard.press("down");
    try keyboard.press("return");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });
    try waitCount(term, "zz-probe-file.txt", 2);
    try keyboard.press("ctrl+shift+i");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = true } });
    try keyboard.press("escape");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });
    try testing.expectEqual(@as(usize, 2), count(term, "zz-probe-file.txt"));
    // shift+Enter on the folder types it, single-quoted for its space.
    try keyboard.press("ctrl+shift+i");
    try test_pointer.spinUntil(ListsRow{ .win = win, .label = "zz dir" }, ListsRow.reached);
    try keyboard.typeText("zz ");
    try keyboard.press("shift+return");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });
    try waitCount(term, "'zz dir'", 2);
    // The next time, with the entry empty, the two chosen paths come first, newest first.
    try keyboard.press("ctrl+shift+i");
    const Recent = struct {
        win: *Window,
        fn reached(s: @This()) bool {
            const rows = (s.win.insert_path orelse return false).rows;
            return rows.len >= 2 and rows[0].kind == .recent and rows[1].kind == .recent and std.mem.endsWith(u8, rows[0].abs, "/zz dir") and std.mem.endsWith(u8, rows[1].abs, "/zz-probe-file.txt");
        }
    };
    try test_pointer.spinUntil(Recent{ .win = win }, Recent.reached);
    try keyboard.press("escape");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });

    const beside = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer beside.close();
    const pane = try Block.of(rig, term);
    rig.write(term, "\x15clear; echo nom-\"\"cleared\r");
    try waitScreen(term, "nom-cleared");
    try keyboard.press("ctrl+shift+i");
    try keyboard.typeText("zz-");
    try test_pointer.spinUntil(PathTyped{ .win = win, .text = "zz-" }, PathTyped.reached);
    const split = try beside.splitBeside(rig, pane);
    try keyboard.typeText("probe");
    try test_pointer.spinUntil(PathTyped{ .win = win, .text = "zz-probe" }, PathTyped.reached);
    try test_pointer.spinUntil(ListsRow{ .win = win, .label = "zz-probe-file.txt" }, ListsRow.reached);
    try keyboard.press("return");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });

    try keyboard.press("ctrl+shift+i");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = true } });
    try testing.expect(win.insert_path.?.block.eql(split.block));
    try keyboard.typeText("zz-");
    try test_pointer.spinUntil(PathTyped{ .win = win, .text = "zz-" }, PathTyped.reached);
    var watch: keys_test.Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    const held_from = rig.store.now();
    try keyboard.hold("m");
    errdefer keyboard.lift("m") catch {};
    try test_pointer.spinUntil(PathTyped{ .win = win, .text = "zz-m" }, PathTyped.reached);
    try beside.closeBeside(rig, split, pane.block);
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });
    try watch.hear(test_keyboard.code("m") + 8, 3);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", held_from));
    try keyboard.lift("m");
    try keyboard.typeText("qxqx");
    try waitScreen(term, "qxqx");
    try waitCount(term, "zz-probe-file.txt", 1);

    try keyboard.press("ctrl+shift+i");
    try keyboard.typeText("zz-probe");
    try test_pointer.spinUntil(PathTyped{ .win = win, .text = "zz-probe" }, PathTyped.reached);
    try test_pointer.spinUntil(ListsRow{ .win = win, .label = "zz-probe-file.txt" }, ListsRow.reached);
    try beside.call("client.perform", .{ .client_id = rig.host().client_id.?, .action = "client.tab.new" });
    const other_tab = try rig.tabAppears(pane, &.{});
    try keyboard.press("return");
    try rig.until(.{ .popover = .{ .win = win, .kind = .keys, .open = false } });
    try beside.call("session.close_window", .{ .session_id = other_tab.session, .window_id = other_tab.tab });
    const back = try pane.shown(rig);
    try waitCount(back, "zz-probe-file.txt", 2);
    try testing.expectEqual(@as(usize, 2), count(back, "zz-probe-file.txt"));
    // Go to Directory (Ctrl+Shift+Alt+G, the find bar being closed) lists the
    // folders of the program's directory: typing narrows them, Right goes into
    // "zz dir", which is empty, and Return with none to pick opens a new tab there.
    // The first tab's terminal goes once other tabs show: its session is kept.
    const session = pane.session;
    const tabs = rig.host().view(session).?.windowList().len;
    const went_from = rig.store.now();
    try rig.apply("[terminal]\nstartup-command = [\"sh\", \"-c\", \"echo ran-$((40+2)); exec sh\"]\n");
    rig.views_held = true;
    try keyboard.press("ctrl+shift+alt+g");
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try keyboard.typeText("zz");
    try rig.until(.{ .typed = .{ .win = win, .text = "zz" } });
    try testing.expect(win.folder.?.owner != null);
    rig.landViews();
    try test_pointer.spinUntil(Folders{ .win = win, .shows = "zz dir" }, Folders.reached);
    try testing.expectEqualStrings("zz", std.mem.span(c.gtk_editable_get_text(@ptrCast(win.palette.entry))));
    try keyboard.press("right");
    try test_pointer.spinUntil(Folders{ .win = win, .ends = "/zz dir", .hint = "Empty folder" }, Folders.reached);
    try keyboard.press("return");
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = tabs + 1 }, TabCount.reached);
    const there = shownWindow(rig).?.focused_block_id.?;
    _ = try CwdOf.of(rig, there, false, "/zz dir");
    try waitScreen(try paneOf(rig, session, there), "ran-42");
    // From there Backspace on nothing typed goes up a folder, which lists
    // "zz dir" again, and Return on it opens a third tab in it.
    try keyboard.press("ctrl+shift+alt+g");
    try test_pointer.spinUntil(Folders{ .win = win, .ends = "/zz dir" }, Folders.reached);
    try keyboard.press("backspace");
    try test_pointer.spinUntil(Folders{ .win = win, .shows = "zz dir" }, Folders.reached);
    try keyboard.press("return");
    try test_pointer.spinUntil(TabCount{ .rig = rig, .n = tabs + 2 }, TabCount.reached);
    _ = try CwdOf.of(rig, shownWindow(rig).?.focused_block_id.?, false, "/zz dir");
    try keyboard.press("ctrl+shift+alt+g");
    try test_pointer.spinUntil(Folders{ .win = win, .ends = "/zz dir" }, Folders.reached);
    try keyboard.press("escape");
    try test_pointer.spinUntil(Folders{ .win = win, .gone = true }, Folders.reached);
    try testing.expectEqual(@as(usize, 2), rig.sent("session.new_window", went_from));
}

/// Go to Directory's list as the person sees it: the folder listed ends in
/// `ends`, its palette shows the folder `shows`, or only the row `hint`, or
/// the list is gone.
const Folders = struct {
    win: *Window,
    ends: []const u8 = "",
    shows: []const u8 = "",
    hint: []const u8 = "",
    gone: bool = false,

    fn reached(s: @This()) bool {
        const d = s.win.folder orelse return s.gone;
        if (s.gone or s.win.palette.asking != .directory or d.owner != null or !s.win.palette.open) return false;
        if (!std.mem.endsWith(u8, d.listing.path, s.ends)) return false;
        const p = &s.win.palette;
        if (s.shows.len > 0) {
            for (p.shown) |i| if (std.mem.eql(u8, p.items[i].title, s.shows)) return true;
            return false;
        }
        if (s.hint.len > 0) return p.shown.len == 0 and p.rows == 1 and std.mem.eql(u8, insert_path_mod.notice(d.listing), s.hint);
        return true;
    }
};

const TabCount = struct {
    rig: *Rig,
    n: usize,
    blocks: ?usize = null,
    fn reached(s: @This()) bool {
        const v = s.rig.host().view(s.rig.win.?.place.session orelse return false) orelse return false;
        var n: usize = 0;
        for (v.windowList()) |w| n += w.blockCount();
        return v.windowList().len == s.n and (s.blocks == null or n == s.blocks.?);
    }
};

const Previewed = struct {
    rig: *Rig,
    since: u64,
    fn reached(s: @This()) bool {
        return s.rig.sent("com.superlogical.viewer.open", s.since) == 1 and s.rig.win.?.waiting(.preview) == 0;
    }
};

fn waitGridded(rig: *Rig, term: *TerminalWidget) !void {
    try waitPaneDrawn(rig, term.pane.block);
    try nextFrame(term);
    try test_pointer.spinUntil(test_rig.Gridded{ .term = term }, test_rig.Gridded.reached);
}

fn waitViewer(rig: *Rig) !*TerminalWidget {
    const S = struct {
        rig: *Rig,
        term: ?*TerminalWidget = null,
        fn reached(s: *@This()) bool {
            const block = preview_mod.viewer(shownWindow(s.rig) orelse return false) orelse return false;
            s.term = s.rig.findPane(s.rig.win.?.place.session, block, true);
            return s.term != null;
        }
    };
    var s: S = .{ .rig = rig };
    try test_pointer.spinUntil(&s, S.reached);
    return s.term.?;
}

test "Preview File opens rex's viewer beside the pane under the pointer, not the focused one, evens the splits, and shows the next name in that viewer, from the palette too and from a zoomed pane, which ends the zoom, a link's odd name whole, downloading and typing nothing; blank space, the viewer and a pane under a float have nothing to preview, and a server too old, a missing file and an unreadable one say why and leave the viewer and the focus as they were" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    const keyboard = rig.keyboard();
    try rig.until(.{ .active = win });
    const term = try rig.newSession();
    win.run(.{ .action = .split_down });
    try Splits.wait(rig, 2, &.{0.5});
    win.run(.{ .action = .focus_up });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block }, test_rig.Focus.reached);
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 3, &.{ 0.5, 0.5 });
    const other = win.tabs.focused.?;
    rig.write(term, "echo one > zz-notes.txt; mkdir -p zz-photos/zz-trip; echo x > zz-secret.key; chmod 0 zz-secret.key; echo zz-odd-body > \"$(printf 'zz-\\n\\001\\047\\042.md')\"\rclear; printf 'zz-%s\\n' notes.txt photos gone.txt secret.key; printf '\\033]8;;file://%s\\033\\\\zz-odd\\033]8;;\\033\\\\\\n' \"$PWD/zz-%0A%01%27%22.md\"\r");
    try waitScreen(term, "zz-gone.txt");
    try waitScreen(term, "zz-odd");
    const previewing = rig.store.now();
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const failed: @import("../desk/toasts.zig").Key = .{ .call_failed = .preview };

    try waitGridded(rig, term);
    try pointAtCell(pointer, term, 0, 8);
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(.preview_nothing, "Nothing to preview", "");

    try pointAtCell(pointer, term, 3, 0);
    const revision = rig.host().link.api_revision;
    rig.host().link.api_revision = 59;
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(failed, "Preview unavailable", "Update the server to preview files.");
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.list_dir", previewing));
    rig.host().link.api_revision = revision;
    win.toasts.dismiss(failed);

    try keyboard.press("ctrl+shift+y");
    const viewer = try waitViewer(rig);
    try waitScreen(viewer, "one");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = viewer.pane.block }, test_rig.Focus.reached);
    try Splits.wait(rig, 4, &.{ 0.5, 2.0 / 3.0, 0.5 });
    const opener_at = try paneRect(rig, term.pane.block);
    const viewer_at = try paneRect(rig, viewer.pane.block);
    const other_at = try paneRect(rig, other);
    try testing.expectEqual(opener_at.origin.y, viewer_at.origin.y);
    try testing.expect(viewer_at.origin.x > opener_at.origin.x);
    try testing.expect(viewer_at.origin.x < other_at.origin.x);
    try waitGridded(rig, term);
    try waitGridded(rig, viewer);

    win.toasts.dismiss(.preview_nothing);
    const on_viewer = rig.store.now();
    try pointAtCell(pointer, viewer, 5, 1);
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(.preview_nothing, "Nothing to preview", "");
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.list_dir", on_viewer));

    try pointAtCell(pointer, term, 3, 1);
    try keyboard.press("ctrl+shift+p");
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try keyboard.typeText("preview file");
    const picked = rig.store.now();
    try keyboard.press("return");
    try test_pointer.spinUntil(Previewed{ .rig = rig, .since = picked }, Previewed.reached);
    try waitScreen(viewer, "Folder");

    try pointAtCell(pointer, term, 3, 4);
    const on_link = rig.store.now();
    try keyboard.press("ctrl+shift+y");
    try test_pointer.spinUntil(Previewed{ .rig = rig, .since = on_link }, Previewed.reached);
    try waitScreen(viewer, "zz-odd-body");

    try pointAtCell(pointer, term, 3, 2);
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(failed, "Preview unavailable", "~/zz-gone.txt doesn\u{2019}t exist.");
    try testing.expect(c.gtk_label_get_ellipsize(@ptrCast(win.toasts.rowOf(failed).?.body)) == c.PANGO_ELLIPSIZE_MIDDLE);
    try testing.expectEqual(@as(usize, 2), rig.sent("com.superlogical.viewer.open", previewing));
    win.toasts.dismiss(failed);

    win.run(.{ .action = .focus_left });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block }, test_rig.Focus.reached);
    const denied = "cannot open zz-secret.key: permission denied";
    try pointAtCell(pointer, term, 3, 3);
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(failed, "Preview unavailable", denied);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.focus_block", previewing));
    try testing.expectEqual(@as(usize, 1), rig.sent("session.open_items", previewing));
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.write", previewing));
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.download_begin", previewing));
    win.toasts.dismiss(failed);
    const zooming = rig.store.now();

    const shown = viewer.pane.block;
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(Panes{ .win = win, .n = 1 }, Panes.shown);
    try waitGridded(rig, term);
    try pointAtCell(pointer, term, 3, 0);
    try keyboard.press("ctrl+shift+y");
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = shown }, test_rig.Focus.reached);
    try waitScreen(try waitViewer(rig), "one");

    try keyboard.press("q");
    try Splits.wait(rig, 3, &.{ 0.5, 0.5 });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block }, test_rig.Focus.reached);
    try waitGridded(rig, term);
    try pointAtCell(pointer, term, 3, 3);
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(failed, "Preview unavailable", denied);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.open_items", zooming));
    try testing.expectEqual(@as(usize, 3), shownWindow(rig).?.blockCount());
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.write", zooming));
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.download_begin", zooming));
    try testing.expectEqual(@as(usize, 0), win.downloads.items.len);

    rig.write(term, "clear; for i in $(seq 40); do printf 'zz-notes.txt %.0s' 1 2 3 4 5 6 7 8 9 10; echo; done\r");
    try waitCount(term, "zz-notes.txt", 8);
    win.run(.{ .action = .new_floating });
    try waitView(rig, Is.floats, .{ .n = 1 });
    const floating = shownWindow(rig).?.focused_block_id.?;
    const float_at = try paneRect(rig, floating);
    const term_at = try paneRect(rig, term.pane.block);
    const x = float_at.origin.x + float_at.size.width * 0.25;
    const y = float_at.origin.y + float_at.size.height * 0.4;
    try testing.expect(x < term_at.origin.x + term_at.size.width);
    try testing.expect(y < term_at.origin.y + term_at.size.height);
    const float_term = try paneOf(rig, win.place.session.?, floating);
    try pointer.moveTo(win.tabs.overlay, x, y);
    try test_pointer.waitContains(motionOf(float_term), true);
    win.toasts.dismiss(.preview_nothing);
    const under_float = rig.store.now();
    try keyboard.press("ctrl+shift+y");
    _ = try rig.expectToast(.preview_nothing, "Nothing to preview", "");
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.list_dir", under_float));
}

fn expectChain(text: []const u8, steps: []const []const u8) !void {
    var at: usize = 0;
    for (steps) |step| {
        var buf: [64]u8 = undefined;
        const word = try std.fmt.bufPrint(&buf, " step={s}", .{step});
        while (true) {
            const found = std.mem.indexOfPos(u8, text, at, word) orelse {
                std.debug.print("no \"{s}\" after byte {d} of the block's log:\n{s}\n", .{ step, at, text });
                return error.TestStepMissing;
            };
            at = found + word.len;
            if (at < text.len and (text[at] == ' ' or text[at] == '\n')) break;
        }
    }
}

test "a new session's pane is drawn, its path is in nom.log, its cursor glides to a new cell only with Smooth movement and the desktop's animations on and no reduced motion asked for, and then leaves the pane undrawn, a Cursor shader's trail is drawn on a layer of its own over the pane that takes no input, follows a gliding cursor in the same frame at either screen scale and ends, in steady output, scrolled back and unfocused too, and crosses the tab area from where the old cursor was as the focus goes to another pane, tab or session, a pane that slides too, but not to a cursor drawn late, with none made while the shader is Off or the desktop shows no motion, the stats overlay ticks without redrawing it, and Check Pane finds rex and nom in sync" {
    // A blinking cursor redraws its pane; the overlay alone mustn't.
    const rig = try Rig.open("[cursor]\nblink = \"off\"\n");
    defer rig.close();
    const win = rig.win.?;
    const term = try rig.newSession();
    const Drawn = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.pane.stats.stampOf(.drawn) != null;
        }
    };
    try test_pointer.spinUntil(term, Drawn.reached);
    // Its frame is the window's monitor's: the rig's output runs at 50 Hz.
    try testing.expectEqual(@as(i64, 20), term.pane.frame_ms.load(.monotonic));
    const Monitor = struct {
        win: *Window,
        mhz: c_int,

        fn reached(self: @This()) bool {
            const surface = c.gtk_native_get_surface(@ptrCast(self.win.window)).?;
            const monitor = c.gdk_display_get_monitor_at_surface(c.gtk_widget_get_display(self.win.window), surface) orelse return false;
            return c.gdk_monitor_get_refresh_rate(monitor) == self.mhz;
        }
    };
    errdefer test_pointer.setOutputRate(50) catch {};
    try test_pointer.setOutputRate(25);
    try test_pointer.spinUntil(Monitor{ .win = win, .mhz = 25_000 }, Monitor.reached);
    try testing.expectEqual(@as(i64, 40), term.pane.frame_ms.load(.monotonic));
    try test_pointer.setOutputRate(50);
    try test_pointer.spinUntil(Monitor{ .win = win, .mhz = 50_000 }, Monitor.reached);
    try testing.expectEqual(@as(i64, 20), term.pane.frame_ms.load(.monotonic));
    rig.write(term, "printf 'nom-%s\\n' ready\r");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "nom-ready" } });

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try logOf(term.pane.block, &text);
    // The worker's steps, and the main thread's: each thread logs its own
    // in order, while the two interleave as they run.
    try expectChain(text.items, &.{ "ticket_wanted", "dialled", "welcome", "snapshot", "installed", "published" });
    try expectChain(text.items, &.{ "made", "connect_asked", "connect_answered", "ticket_delivered", "drawn" });

    defer test_rig.animations(false);
    defer reducedMotion(c.GTK_REDUCED_MOTION_NO_PREFERENCE);
    for ([_]struct { smooth: bool, shader: []const u8 = "off", animations: bool, reduced: c.GtkReducedMotion = c.GTK_REDUCED_MOTION_NO_PREFERENCE, glides: bool, trails: bool = false, says: []const u8 }{
        .{ .smooth = false, .animations = true, .glides = false, .says = "jumps" },
        .{ .smooth = true, .shader = "sparks", .animations = false, .glides = false, .says = "still-jumps" },
        .{ .smooth = true, .shader = "sparks", .animations = true, .reduced = c.GTK_REDUCED_MOTION_REDUCE, .glides = false, .says = "calmly-jumps" },
        .{ .smooth = true, .animations = true, .glides = true, .says = "glides" },
        .{ .smooth = false, .shader = "sparks", .animations = true, .glides = false, .trails = true, .says = "trails" },
    }) |case| {
        test_rig.animations(case.animations);
        reducedMotion(case.reduced);
        var config_buf: [96]u8 = undefined;
        try rig.apply(try std.fmt.bufPrint(&config_buf, "[cursor]\nblink = \"off\"\nsmooth = {}\nshader = \"{s}\"\n", .{ case.smooth, case.shader }));
        try test_rig.framesRest(win);
        const draws_before = term.stats.draws;
        const published_before = term.pane.stats.published_gen.load(.monotonic);
        var line_buf: [64]u8 = undefined;
        rig.write(term, try std.fmt.bufPrint(&line_buf, "printf 'cursor-%s\\n' {s}\r", .{case.says}));
        var needle_buf: [32]u8 = undefined;
        try rig.until(.{ .drawn_has = .{ .term = term, .needle = try std.fmt.bufPrint(&needle_buf, "cursor-{s}", .{case.says}) } });
        try test_rig.framesRest(win);
        const redraws = (term.stats.draws - draws_before) -| (term.pane.stats.published_gen.load(.monotonic) - published_before);
        errdefer std.debug.print("cursor-{s}: {d} redraws\n", .{ case.says, redraws });
        try testing.expectEqual(case.glides, redraws > 0);
        try testing.expectEqual(case.trails, term.trail.layer != null);
        try testing.expectEqual(@as(c.guint, 0), term.tick);
    }

    const overlay = c.gtk_widget_get_parent(term.area).?;
    try testing.expect(c.gtk_widget_get_next_sibling(term.area) == term.trail.layer.?);
    const middle = [2]f64{ @floatFromInt(@divTrunc(c.gtk_widget_get_width(overlay), 2)), @floatFromInt(@divTrunc(c.gtk_widget_get_height(overlay), 2)) };
    try testing.expect(c.gtk_widget_pick(overlay, middle[0], middle[1], c.GTK_PICK_DEFAULT) == term.area);

    const Trailing = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.trail.trail.count > 0 and t.trail.layer != null;
        }
    };
    const Steady = struct {
        term: *TerminalWidget,
        published: u64,
        fn endedTrail(s: @This()) bool {
            return s.term.trail.trail.count == 0 and s.term.pane.stats.published_gen.load(.monotonic) > s.published;
        }
    };
    rig.write(term, "seq 99; while :; do printf '\\033[5;5H'; printf '\\033[10;40H'; done\r");
    try test_pointer.spinUntil(term, Trailing.reached);
    for (0..3) |_| try test_pointer.spinUntil(Steady{ .term = term, .published = term.pane.stats.published_gen.load(.monotonic) }, Steady.endedTrail);
    rig.write(term, "\x03");
    try test_rig.framesRest(win);

    const ScrolledBack = struct {
        fn drawn(t: *TerminalWidget) bool {
            const shared = t.pane.shared.lock();
            defer t.pane.shared.unlock();
            return shared.viewport.?.effective_distance > 0 and shared.generation == t.stats.drawn_gen;
        }
    };
    rig.write(term, "printf '\\033[3;40H'; read go\r");
    try test_pointer.spinUntil(term, Trailing.reached);
    win.run(.{ .action = .page_up });
    try test_pointer.spinUntil(term, ScrolledBack.drawn);
    try testing.expectEqual(@as(usize, 0), term.trail.trail.count);
    win.run(.{ .action = .page_down });
    try waitBack(term, 0);
    rig.write(term, "\r");
    try test_rig.framesRest(win);

    const Alternate = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.motion.place.?.screen == .alternate;
        }
    };
    rig.write(term, "printf 'dropped-%s\\n' soon; sleep 0.1; printf '\\033[?1049h'; read go; printf '\\033[?1049l'\r");
    try test_pointer.spinUntil(term, Trailing.reached);
    try test_pointer.spinUntil(term, Alternate.reached);
    try testing.expectEqual(@as(usize, 0), term.trail.trail.count);
    try test_rig.framesRest(win);
    try testing.expectEqual(@as(c.guint, 0), term.tick);
    rig.write(term, "\r");

    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, term.pane.block);
    const beside = shownWindow(rig).?.focused_block_id.?;
    try waitPaneDrawn(rig, beside);
    const closing = win.tabs.frames.get(beside).?.term.?;
    try test_rig.framesRest(win);
    try testing.expect(!term.focused);
    rig.write(term, "printf 'unfocused-%s\\n' moves\r");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "unfocused-moves" } });
    try testing.expectEqual(@as(usize, 0), term.trail.trail.count);
    rig.write(closing, "printf 'closing-%s\\n' soon\r");
    try test_pointer.spinUntil(closing, Trailing.reached);
    var closed_layer: c.gpointer = closing.trail.layer;
    c.g_object_add_weak_pointer(@ptrCast(@alignCast(closed_layer)), &closed_layer);
    win.run(.{ .action = .close });
    try waitView(rig, Is.alone, term.pane.block);
    try test_rig.framesRest(win);
    try testing.expect(closed_layer == null);

    try rig.apply("[cursor]\nblink = \"off\"\nsmooth = true\nshader = \"stretch\"\n");
    rig.write(term, "while :; do printf '\\033[2J\\033[12;5H'; sleep 0.4; printf '\\033[3;40H'; sleep 0.4; done\r");
    const Climbing = struct {
        fn reached(t: *TerminalWidget) bool {
            const newest = t.trail.trail.moves[0];
            return t.gliding and t.trail.layer != null and t.trail.trail.count > 0 and newest.to.x > newest.from.x + 10 * newest.to.w and newest.gone > 0.5;
        }
    };
    const Scaled = struct {
        term: *TerminalWidget,
        scale: c_int,
        fn reached(s: @This()) bool {
            return c.gtk_widget_get_scale_factor(s.term.area) == s.scale;
        }
    };
    errdefer test_pointer.setOutputScale(1) catch {};
    for ([_]u8{ 2, 1 }) |scale| {
        try test_pointer.setOutputScale(scale);
        try test_pointer.spinUntil(Scaled{ .term = term, .scale = scale }, Scaled.reached);
        try test_rig.framesPainted(term.area);
        try test_pointer.spinUntil(term, Climbing.reached);
        const pixels = try Pixels.over(term.theme.background, overlay);
        defer pixels.deinit();
        var capture_buf: [48]u8 = undefined;
        try pixels.capture(try std.fmt.bufPrint(&capture_buf, "cursor-stretch-gliding-{d}x.png", .{scale}));
        const head = term.trail.cursor.shape;
        const newest = term.trail.trail.moves[0];
        const behind = 3 * head.w;
        const lower = behind * (newest.from.y - newest.to.y) / (newest.to.x - newest.from.x);
        const backdrop = term.painter.?.theme.background;
        const px: f32 = @floatFromInt(scale);
        const Spot = struct { left: f32, down: f32, color: u32, says: []const u8 };
        for ([_]Spot{
            .{ .left = -head.w / 2, .down = head.h / 2, .color = 100, .says = "the cursor" },
            .{ .left = 2 * px, .down = head.h / 2, .color = 55, .says = "beside the cursor" },
            .{ .left = behind, .down = head.h / 2 + lower, .color = 55, .says = "along its path" },
            .{ .left = behind, .down = lower / 4, .color = 0, .says = "above its path" },
        }) |spot| {
            const got = pixels.at(@intFromFloat((head.x - spot.left) / px), @intFromFloat((head.y + spot.down) / px));
            errdefer std.debug.print("{s} at scale {d}: 0x{x:0>6}\n", .{ spot.says, scale, got });
            try testing.expect(test_rig.near(got, mixed(backdrop, @truncate(term.trail.cursor.color), spot.color)));
        }
    }
    rig.write(term, "\x03");
    try rig.apply("[cursor]\nblink = \"off\"\n");
    try testing.expect(term.trail.layer == null);
    try test_rig.framesRest(win);

    // The stats overlay: a label on the pane, ticking, which redraws the
    // pane only for a new frame.
    const frame = win.tabs.frames.get(term.pane.block).?;
    const draws = term.stats.draws;
    const published = term.pane.stats.published_gen.load(.monotonic);
    const ticks = win.stats.ticks;
    win.run(.{ .action = .pane_stats_toggle });
    try testing.expect(frame.stats != null);
    const Ticked = struct {
        win: *Window,
        from: u64,
        fn reached(s: @This()) bool {
            return s.win.stats.ticks >= s.from + 3;
        }
    };
    try test_pointer.spinUntil(Ticked{ .win = win, .from = ticks }, Ticked.reached);
    const label = std.mem.span(c.gtk_label_get_text(@ptrCast(frame.stats.?)));
    try testing.expect(std.mem.indexOf(u8, label, "host  rig up") != null);
    const new_frames = term.pane.stats.published_gen.load(.monotonic) - published;
    try testing.expect(term.stats.draws - draws <= new_frames);
    try testing.expect(rig.host().probe.rtt_ns != null);

    // Check Pane on the quiet pane: rex's screen and nom's hash the same.
    // A byte within the last second would read as moving.
    const Quiet = struct {
        fn reached(t: *TerminalWidget) bool {
            const at = t.pane.stats.last_byte.get() orelse return false;
            return os.monotonicNs() -| at >= std.time.ns_per_s;
        }
    };
    try test_pointer.spinUntil(term, Quiet.reached);
    win.run(.{ .action = .pane_stats_check });
    const Read = struct {
        fn reached(w: *Window) bool {
            const ch = w.stats.check orelse return false;
            return ch.reading != null;
        }
    };
    try test_pointer.spinUntil(win, Read.reached);
    const reading = win.stats.check.?.reading.?;
    try testing.expectEqual(diagnostics.Reading.Screen.in_sync, reading.screen);
    try testing.expectEqual(diagnostics.Reading.Sync.off, reading.sync);
    text.clearRetainingCapacity();
    try logOf(term.pane.block, &text);
    try testing.expect(std.mem.indexOf(u8, text.items, " check block=") != null and std.mem.indexOf(u8, text.items, " screen=in_sync ") != null);

    // Two more splits make the tab's panes a third of it wide each, narrower
    // than the stats' lines: they wrap inside the pane, none cut off at its
    // left edge.
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, term.pane.block);
    const half = shownWindow(rig).?.focused_block_id.?;
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, half);
    const narrow = shownWindow(rig).?.focused_block_id.?;
    const narrow_rect = try paneRect(rig, narrow);
    const narrow_frame = win.tabs.frames.get(narrow).?;
    const StatsLaid = struct {
        fn reached(f: *tab_area.Frame) bool {
            return test_rig.laid(f.stats orelse return false);
        }
    };
    try test_pointer.spinUntil(narrow_frame, StatsLaid.reached);
    const stats_at = try test_rig.boundsIn(narrow_frame.stats.?, narrow_frame.root);
    var stats_natural: c_int = 0;
    c.gtk_widget_measure(narrow_frame.stats.?, c.GTK_ORIENTATION_HORIZONTAL, -1, null, &stats_natural, null, null);
    try testing.expect(@as(f32, @floatFromInt(stats_natural)) > narrow_rect.size.width);
    try testing.expect(stats_at.origin.x >= 0);

    win.run(.{ .action = .pane_stats_toggle });
    try testing.expect(frame.stats == null and win.stats.timer == 0);

    const browsed_from = rig.store.now();
    _ = rig.host().callWith("session.new_split", .{ .session_id = term.pane.session, .anchor_id = narrow, .direction = "vertical", .side = "after", .layout = .{ .block = .{ .flavor = "com.superlogical.fs.browser" } }, .focus = true }, .none);
    try waitView(rig, Is.notFocused, narrow);
    const files = shownWindow(rig).?.focused_block_id.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = term.pane.session, .block = files, .fit = true } });
    const browser = rig.findPane(term.pane.session, files, true).?;
    try test_rig.waitScreen(browser, "enter open");
    try test_pointer.spinUntil(browser, Quiet.reached);
    try testing.expect(rig.sent("com.superlogical.fs.resize", browsed_from) > 0);
    win.run(.{ .action = .pane_stats_check });
    try test_pointer.spinUntil(win, Read.reached);
    try testing.expectEqual(diagnostics.Reading.Screen.in_sync, win.stats.check.?.reading.?.screen);
    win.run(.{ .action = .insert_path });
    try testing.expect(win.insert_path == null);
    win.run(.{ .action = .go_to_directory });
    try testing.expect(win.folder == null);

    try test_pointer.setOutputScale(2);
    try test_pointer.spinUntil(Scaled{ .term = term, .scale = 2 }, Scaled.reached);
    try rig.apply("[cursor]\nblink = \"off\"\nsmooth = true\nshader = \"stretch\"\n");
    win.run(.{ .action = .close });
    try waitView(rig, Is.notFocused, files);
    try test_rig.framesRest(win);
    const crossing = &win.tabs.crossing;
    const Crossed = struct {
        fn shown(w: *Window) bool {
            return w.tabs.crossing.layer() != null;
        }
        fn hidden(t: *TerminalWidget) bool {
            return !t.trail.shown;
        }
        fn arrived(t: *TerminalWidget) bool {
            return t.trail.shown and t.motion.place.?.focused;
        }
    };
    for ([_]@import("../desk/actions.zig").Action{ .focus_left, .focus_right, .focus_left, .close, .tab_new, .tab_previous, .session_new, .session_previous }) |action| {
        errdefer std.debug.print("{t}\n", .{action});
        const before = crossing.holder.?;
        const was = before.cursor.shape;
        const was_in = before.placeIn(win.tabs.overlay).?;
        win.run(.{ .action = action });
        try test_pointer.spinUntil(win, Crossed.shown);
        const now = crossing.holder.?;
        const move = now.trail.oldest().?.*;
        try testing.expectApproxEqAbs(was_in[0] + was.x, now.placeIn(win.tabs.overlay).?[0] + move.from.x, 0.5);
        try testing.expectApproxEqAbs(was_in[1] + was.y, now.placeIn(win.tabs.overlay).?[1] + move.from.y, 0.5);
        if (action == .focus_right) {
            const gap = [2]usize{ @intFromFloat(now.crossed_at[0] / 2 - 5), @intFromFloat((now.crossed_at[1] + move.to.y + move.to.h / 2) / 2) };
            const during = try Pixels.read(win.tabs.overlay);
            defer during.deinit();
            try during.capture("cursor-stretch-crossing.png");
            try test_rig.framesRest(win);
            const rested = try Pixels.read(win.tabs.overlay);
            defer rested.deinit();
            try testing.expect(!test_rig.near(during.at(gap[0], gap[1]), rested.at(gap[0], gap[1])));
        }
        try test_rig.framesRest(win);
        try testing.expect(crossing.layer() == null);
    }

    const left = win.tabs.frames.values()[0].term.?;
    const right = win.tabs.frames.values()[1].term.?;
    rig.write(left, "printf '\\033[?25l'; read go; printf '\\033[?25h'; read go\r");
    try test_pointer.spinUntil(left, Crossed.hidden);
    win.run(.{ .action = .focus_left });
    try test_pointer.spinUntil(rig, struct {
        fn moved(r: *Rig) bool {
            return r.win.?.tabs.crossing.departure != null;
        }
    }.moved);
    crossing.departure.?.at_us -= 250 * std.time.us_per_ms;
    rig.write(left, "\r");
    try test_pointer.spinUntil(left, Crossed.arrived);
    try testing.expectEqual(@as(usize, 0), left.trail.trail.count);

    try rig.apply("[cursor]\nblink = \"off\"\n");
    win.run(.{ .action = .focus_right });
    try test_pointer.spinUntil(right, Crossed.arrived);
    try testing.expectEqual(@as(usize, 0), right.trail.trail.count);
    try test_pointer.setOutputScale(1);
}

test "a program that begins synchronized output and never ends it is drawn a second later, as Ghostty draws it" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    rig.write(term, "printf '\\033[?2026h'; printf 'nom-%s\\n' held; sleep 30\r");
    rig.until(.{ .drawn_has = .{ .term = term, .needle = "nom-held" } }) catch |err| {
        var buf: [64 * 1024]u8 = undefined;
        std.debug.print("the pane never drew \"nom-held\"; {d} publishes withheld; it shows:\n{s}\n", .{ term.pane.stats.withheld.load(.monotonic), screenText(term, &buf) });
        return err;
    };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try logOf(term.pane.block, &text);
    try testing.expect(std.mem.indexOf(u8, text.items, " hold-ended ") != null);
    rig.write(term, "\x03");
}

test "a pane goes with its session as the window leaves it, its path in nom.log reaching destroyed once, and one that goes while it waits for its ticket, having dialled nothing for it, stops at once, the window not waiting on it" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    const sa = first.pane.session;
    const gone = first.pane.block;
    // New Session moves the place before rex has sent the new session's
    // view: the tab area draws only the shown place, so sa's pane goes in
    // that turn.
    win.run(.{ .action = .session_new });
    const by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (win.place.session.?.eql(sa)) : (win.pump()) if (os.monotonicNs() > by) return error.TestHung;
    for (win.tabs.terms()) |f| if (f.term) |t| try testing.expect(!t.pane.session.eql(sa));
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try logOf(gone, &text);
    try expectChain(text.items, &.{ "made", "destroyed" });
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text.items, " step=destroyed"));
    const sb = win.place.session.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = sb } });
    // Leaving such a pane froze the window for a second, on one host as
    // between two.
    // Back to the first session, turning no loop: its new pane asks for its
    // ticket, which the window can't ask rex for yet.
    win.showSession(rig.host(), sa);
    win.refresh();
    const pane = for (win.tabs.terms()) |f| {
        if (f.term) |t| if (t.pane.session.eql(sa)) break t.pane;
    } else return error.TestNoPane;
    const deadline = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (pane.stats.stampOf(.ticket_wanted) == null) {
        if (os.monotonicNs() > deadline) return error.TestHung;
        std.atomic.spinLoopHint();
    }
    try testing.expectEqual(@as(u32, 0), pane.stats.tries.load(.monotonic));
    // Away again before the ticket comes: the pane goes, and the window
    // takes no longer than its own work.
    win.showSession(rig.host(), sb);
    const t0 = os.monotonicNs();
    win.refresh();
    const took_ms = (os.monotonicNs() - t0) / std.time.ns_per_ms;
    for (win.tabs.terms()) |f| if (f.term) |t| try testing.expect(!t.pane.session.eql(sa));
    if (took_ms >= 250) std.debug.print("the window waited {d} ms for the pane to stop\n", .{took_ms});
    try testing.expect(took_ms < 250);
}

fn snapshotBytes(block: api.BlockId) !u64 {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try logOf(block, &text);
    const at = std.mem.lastIndexOf(u8, text.items, " step=snapshot ") orelse return error.TestNoSnapshotStep;
    const from = (std.mem.indexOfPos(u8, text.items, at, " bytes=") orelse return error.TestNoSnapshotBytes) + " bytes=".len;
    const to = std.mem.indexOfAnyPos(u8, text.items, from, " \n") orelse text.items.len;
    return std.fmt.parseInt(u64, text.items[from..to], 10);
}

/// A frame of the session's pane, found again at each poll, shows `needle`.
const ShownHas = struct {
    rig: *Rig,
    session: api.SessionId,
    needle: []const u8,
    fn reached(s: ShownHas) bool {
        const t = s.rig.findPane(s.session, null, false) orelse return false;
        return test_rig.drawnHas(t, s.needle);
    }
};

test "a block that filled a large scrollback before its pane attached is drawn at its end" {
    const rig = try Rig.open("");
    defer rig.close();
    const first = try rig.newSession();
    const sa = first.pane.session;
    const ba = first.pane.block;
    _ = try rig.newSession();
    // seq fills the scrollback while the block has no pane here: rex keeps
    // about 140,000 of its 300,000 lines. The program status after it,
    // which stays until replaced, says it is done.
    _ = rig.host().blockCall("com.superlogical.terminal.write", sa, ba, .{ .data = "seq 1 300000; printf 'nom-%s\\n\\033]7501;state=idle:id=seqdone\\a' seqdone\r" }, .none);
    const Done = struct {
        rig: *Rig,
        block: api.BlockId,
        fn reached(s: @This()) bool {
            const f = s.rig.host().factsOf(s.block) orelse return false;
            for (f.status.items) |st| if (std.mem.eql(u8, st.id, "seqdone")) return true;
            return false;
        }
    };
    try test_pointer.spinUntil(Done{ .rig = rig, .block = ba }, Done.reached);
    rig.win.?.showSession(rig.host(), sa);
    try test_pointer.spinUntil(ShownHas{ .rig = rig, .session = sa, .needle = "nom-seqdone" }, ShownHas.reached);
    try testing.expect(try snapshotBytes(ba) > 512 * 1024);
}

test "a file of several megabytes written to the terminal at once is drawn to its end" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    rig.write(term, "python3 -c \"import sys; sys.stdout.write(('x' * 99 + '\\n') * 80000)\" > ~/nom-big.txt; printf 'nom-%s\\n' written\r");
    try waitScreen(term, "nom-written");
    const before = term.pane.stats.stream_bytes.load(.monotonic);
    rig.write(term, "cat ~/nom-big.txt; printf 'nom-%s\\n' catdone\r");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "nom-catdone" } });
    try testing.expect(term.pane.stats.stream_bytes.load(.monotonic) - before >= 8_000_000);
}

test "a second host's panes draw beside the first's, and Go to Session and Next Session from another client show a session on either host and request its blocks, taking and saving nothing, as its New Tab and its Switch Host request the tab they show, and its focus moves, in the shown tab or to another tab, claim nothing, and a tab the person then picks in the session its Switch Host showed is saved as the place; an answer held for a hidden host goes to no new pane; Disconnect Host… from a client on the host it names ends that link alone, and Close Window from another client answers it, closes the window and keeps the last change" {
    const rig = try Rig.openWith("", .{ .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    const s1 = (try rig.newSession()).pane.session;
    // The second throwaway rex joins through the first's host list, as a
    // person adds a host.
    const h2 = try rig.second();
    const s2 = try rig.sessionOn(h2, "two-first");
    try rig.showDrawn(h2, s2);
    try rig.showDrawn(rig.host(), s1);

    // Go to Session from another client shows a third session on host
    // two, as the person last picked host one's: nom takes none of its
    // blocks but requests them, so it owns those no client owns, and prefs
    // keep the pick.
    const s3 = try rig.sessionOn(h2, "two-second");
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    const me = rig.host().client_id.?;
    try other.call("client.perform", .{ .client_id = me, .action = "session.select", .args = .{ .session_id = s3 } });
    try testing.expect(win.place.isShown(h2.key, s3) and !win.claim.owed);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s3, .fit = false } });
    const b3 = win.tabs.focused.?;
    try test_pointer.spinUntil(Owns{ .h = h2, .s = s3, .b = b3 }, Owns.reached);
    var claim_buf: [160]u8 = undefined;
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&claim_buf, "claim session={f} window={f} mode=request blocks=1\n", .{ s3, h2.view(s3).?.windowOf(b3).?.window_id.? })));
    try testing.expect(win.claim.taking == null);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var id_buf: [64]u8 = undefined;
    try testing.expectError(error.TestCallFailed, other.call("client.perform", .{ .client_id = me, .action = "session.select", .args = .{ .session_id = "nonsense" } }));
    try testing.expect(win.place.isShown(h2.key, s3));
    // Next Session from another client, though host two is shown, goes on
    // to a fourth session there and likewise takes and saves nothing.
    const s4 = try rig.sessionOn(h2, "two-third");
    try other.call("client.perform", .{ .client_id = me, .action = "session.next" });
    try testing.expect(win.place.isShown(h2.key, s4) and !win.claim.owed);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = s4, .fit = false } });
    const b4 = win.tabs.focused.?;
    try test_pointer.spinUntil(Owns{ .h = h2, .s = s4, .b = b4 }, Owns.reached);
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&claim_buf, "claim session={f} window={f} mode=request blocks=1\n", .{ s4, h2.view(s4).?.windowOf(b4).?.window_id.? })));
    try testing.expect(win.claim.taking == null);
    try rig.until(.saved);
    const after = prefs.load(arena.allocator(), try prefs.path(arena.allocator())).prefs;
    try testing.expectEqualStrings(rig.host().host_id, after.host_key.?);
    try testing.expectEqualStrings(try std.fmt.bufPrint(&id_buf, "{f}", .{s1}), after.session.?);

    try rig.showDrawn(rig.host(), s1);
    const before_tab = win.tabs.focused.?;
    try other.call("client.perform", .{ .client_id = me, .action = "client.tab.new" });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = before_tab, .is = false }, test_rig.Focus.reached);
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&claim_buf, "claim session={f} window={f} mode=request blocks=1\n", .{ s1, shownWindow(rig).?.window_id.? })));
    other.host().attach(s1);
    try test_pointer.spinUntil(other, Attached.reached);
    const new_tab = shownWindow(rig).?.window_id.?;
    const lone = win.tabs.focused.?;
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = lone, .is = false }, test_rig.Focus.reached);
    const focused_at = rig.store.now();
    try other.call("session.focus_block", .{ .session_id = s1, .block_id = lone });
    try test_pointer.spinUntil(Lands{ .rig = rig, .tab = new_tab, .block = lone }, Lands.reached);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.own_block", focused_at));
    const back_to = rig.host().view(s1).?.windowOf(before_tab).?.window_id.?;
    const moved_at = rig.store.now();
    try other.call("session.focus_window", .{ .session_id = s1, .window_id = back_to });
    try test_pointer.spinUntil(Active{ .h = rig.host(), .s = s1, .w = back_to }, Active.reached);
    try testing.expect(shownWindow(rig).?.window_id.?.eql(new_tab));
    try testing.expectEqual(@as(usize, 0), rig.sent("session.own_block", moved_at));
    const switched_at = rig.store.now();
    try other.call("client.perform", .{ .client_id = me, .action = "client.host.switch", .args = .{ .host = "two" } });
    try test_pointer.spinUntil(Sent{ .h = h2, .method = "session.own_block", .since = switched_at }, Sent.reached);
    try testing.expect(win.place.isShown(h2.key, s4));
    try testing.expect(!try test_rig.logHas(try std.fmt.bufPrint(&claim_buf, "claim session={f} window={f} mode=take blocks=1\n", .{ s4, h2.view(s4).?.windowOf(b4).?.window_id.? })));
    win.run(.{ .action = .tab_next });
    try rig.until(.saved);
    const picked_place = prefs.load(arena.allocator(), try prefs.path(arena.allocator())).prefs;
    try testing.expectEqualStrings(rig.store.keptText(h2.key.?).?, picked_place.host_key.?);
    try testing.expectEqualStrings(try std.fmt.bufPrint(&id_buf, "{f}", .{s4}), picked_place.session.?);

    // Host one is shown again, and a data.connect answer for b4 lands with
    // host two hidden: shown again, b4's new pane opens on a ticket of its
    // own, not that one, which may be past its 60 s by then.
    try rig.showDrawn(rig.host(), s1);
    try h2.tickets.append(rig.store.alloc, .{ .block = b4, .ticket = @splat(0) });
    win.pump();
    try rig.showDrawn(h2, s4);
    try testing.expectEqual(@as(u16, 0), rig.findPane(s4, b4, false).?.pane.stats.reject_reason.load(.monotonic));

    const on_two = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX2"));
    defer on_two.close();
    try testing.expectError(error.TestCallFailed, on_two.call("client.perform", .{ .client_id = h2.client_id.?, .action = "client.host.disconnect", .args = .{ .host = "two" } }));
    try testing.expect(h2.conn == .paused);
    try testing.expect(rig.host().isUp());

    win.run(.{ .action = .sidebar_toggle });
    try other.call("client.perform", .{ .client_id = me, .action = "client.window.close" });
    try test_pointer.spinUntil(rig, Rig.windowGone);
    try rig.until(.saved);
    try testing.expect(!prefs.load(arena.allocator(), try prefs.path(arena.allocator())).prefs.sidebar);
}

test "a program's short copy stays when an older large one is still being read; a program's clipboard read asks in its pane, and Deny answers it empty; a program on host two asks in its own pane after one on host one was denied, and one allowed, or a paste on its pane, answers no host once host two leaves rex's list while the read is out, nor once the window goes while the read is out" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const s1 = (try rig.newSession()).pane.session;
    const h2 = try rig.second();
    const s4 = try rig.sessionOn(h2, "two-first");
    const Asked = struct {
        f: *tab_area.Frame,
        shown: bool,
        fn reached(s: @This()) bool {
            return (s.f.ask != null) == s.shown;
        }
    };
    const query = "printf '\\033]52;c;?\\a'; echo nom-$((1+1))asked\r";
    try rig.showDrawn(rig.host(), s1);
    const ask1 = win.tabs.focused.?;
    const t1 = win.tabs.frames.get(ask1).?.term.?;
    var id_buf: [256]u8 = undefined;
    const alloc = rig.store.alloc;
    const Reading = struct {
        fn started(w: *Window) bool {
            return w.clip_read != null;
        }
        fn answered(h: *store_mod.Host) bool {
            return !h.awaits("com.superlogical.terminal.clipboard_read");
        }
    };
    rig.write(t1, "printf '\\033]52;c;%s\\a' \"$(head -c 100000 /dev/zero | tr '\\0' a | base64 -w0)\"\r");
    try test_pointer.spinUntil(win, Reading.started);
    try rig.host().raised.append(alloc, .{ .type = try alloc.dupe(u8, "block_event"), .payload = try alloc.dupe(u8, try std.fmt.bufPrint(&id_buf, "{{\"session_id\":\"{f}\",\"block_id\":\"{f}\",\"name\":\"clipboard_written\",\"payload\":{{\"text\":\"nom-short\"}}}}", .{ s1, ask1 })) });
    win.pump();
    try test_pointer.spinUntil(rig.host(), Reading.answered);
    var copied: [64]u8 = undefined;
    try testing.expectEqualStrings("nom-short", try clipboardText(win, &copied));
    const asked_from = rig.store.now();
    _ = rig.host().blockCall("com.superlogical.terminal.write", s1, ask1, .{ .data = query }, .none);
    try test_pointer.spinUntil(Asked{ .f = win.tabs.frames.get(ask1).?, .shown = true }, Asked.reached);
    // The bar sits over the terminal: a frame drawn with it asks rex no
    // new size, nor one drawn once it goes.
    try nextFrame(t1);
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.resize", asked_from));
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const denied_from = rig.store.now();
    const bar = win.tabs.frames.get(ask1).?.ask.?;
    try pointer.click(c.gtk_widget_get_next_sibling(c.gtk_widget_get_first_child(bar)).?);
    try test_pointer.spinUntil(Asked{ .f = win.tabs.frames.get(ask1).?, .shown = false }, Asked.reached);
    try nextFrame(t1);
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.resize", denied_from));
    try testing.expectEqual(@as(usize, 1), rig.sent("com.superlogical.terminal.write", denied_from));
    try rig.showDrawn(h2, s4);
    const ask2 = win.tabs.focused.?;
    _ = h2.blockCall("com.superlogical.terminal.write", s4, ask2, .{ .data = query }, .none);
    try test_pointer.spinUntil(ShownHas{ .rig = rig, .session = s4, .needle = "nom-2asked" }, ShownHas.reached);
    win.refresh();
    try testing.expectEqual(@as(usize, 1), win.asks.list.items.len);
    try testing.expect(win.tabs.frames.get(ask2).?.ask != null);

    // Allow on host two's ask, and host two leaves rex's list while the
    // clipboard read is out: the window forgets it and the store frees it
    // before the read returns, and the read answers no host, not even a
    // host two put back on the list before it returns; so does a paste read
    // out on its pane, even with that pane shown again.
    c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(win.window), "nom-allowed");
    try pointer.click(c.gtk_widget_get_last_child(win.tabs.frames.get(ask2).?.ask.?).?);
    try test_pointer.spinUntil(Asked{ .f = win.tabs.frames.get(ask2).?, .shown = false }, Asked.reached);
    win.run(.{ .action = .paste });
    // The store is pumped here with GLib's loop held, so the read stays out.
    const back = try rig.dropAndPutBack(h2);
    const by = os.monotonicNs() + 5 * std.time.ns_per_s;
    win.showSession(back, s4);
    while (win.tabs.frames.get(ask2) == null) : (win.refresh()) if (os.monotonicNs() > by) return error.TestHung else win.pump();
    const put_from = rig.store.now();
    var allowed: [64]u8 = undefined;
    try testing.expectEqualStrings("nom-allowed", try clipboardText(win, &allowed));
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "com.superlogical.terminal.write", put_from));
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "block.event", put_from));

    // Allow on host one's ask, and the window goes while the clipboard
    // read is out: the ask ends with the window unanswered, and once the
    // read returns nothing is written to rex.
    try rig.showDrawn(rig.host(), s1);
    _ = rig.host().blockCall("com.superlogical.terminal.write", s1, ask1, .{ .data = query }, .none);
    try test_pointer.spinUntil(Asked{ .f = win.tabs.frames.get(ask1).?, .shown = true }, Asked.reached);
    try pointer.click(c.gtk_widget_get_last_child(win.tabs.frames.get(ask1).?.ask.?).?);
    try test_pointer.spinUntil(Asked{ .f = win.tabs.frames.get(ask1).?, .shown = false }, Asked.reached);
    const clipboard = c.gtk_widget_get_clipboard(win.window).?;
    const closed_from = rig.store.now();
    rig.closeWindow();
    try testing.expectEqualStrings("nom-allowed", try readText(clipboard, &allowed));
    try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.write", closed_from));
}

/// The window's clipboard text, read as another app would.
pub fn clipboardText(win: *Window, buf: []u8) ![]const u8 {
    return readText(c.gtk_widget_get_clipboard(win.window).?, buf);
}

/// A clipboard's text, read as another app would.
fn readText(clipboard: *c.GdkClipboard, buf: []u8) ![]const u8 {
    const Read = struct {
        buf: []u8,
        len: ?usize = null,
        fn done(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
            const s: *@This() = @ptrCast(@alignCast(data));
            const text = c.gdk_clipboard_read_text_finish(@ptrCast(source), result, null);
            defer c.g_free(text);
            const got = if (text) |t| std.mem.span(t) else "";
            const n = @min(got.len, s.buf.len);
            @memcpy(s.buf[0..n], got[0..n]);
            s.len = n;
        }
        fn reached(s: *@This()) bool {
            return s.len != null;
        }
    };
    var read: Read = .{ .buf = buf };
    c.gdk_clipboard_read_text_async(clipboard, null, &Read.done, &read);
    try test_pointer.spinUntil(&read, Read.reached);
    return buf[0..read.len.?];
}

/// An atomic replace turns the scheme dark, once the window has the theme.
/// The theme change sends set_theme as it happens, not at the next pump.
fn applyDark(rig: *Rig) !void {
    try rig.apply("[appearance]\nscheme = \"dark\"\n");
}

test "an edit to config.toml applies to a drawn pane, its theme, bold text's colours and its cursor's thickness and corners, a bad line is skipped and its problem shows in a toast that stays closed once dismissed, a rewrite with the same bytes does nothing, a theme put in themes/ by hand is listed, and Reload Config shows the problems again" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    const win = rig.win.?;
    try testing.expect(win.cfg.dark.background != win.cfg.light.background);
    try testing.expectEqual(win.cfg.light.background, win.theme.background);

    try applyDark(rig);
    try testing.expectEqual(@import("../desk/theme.zig").fingerprint(win.theme), term.theme_sent.?.value);
    try nextFrame(term);
    try testing.expectEqual(win.cfg.dark.background, try edgeOf(win.tabs.frames.get(term.pane.block).?, true));
    try awaitShell(rig, win.tabs.frames.get(term.pane.block).?, "~");
    try expectFolderGrey(win, win.tabs.frames.get(term.pane.block).?);

    rig.write(term, "printf '\\033[?1049h\\033[H\\033[1;30m\\342\\226\\210\\033[0m look-%s\\033[3;3H' ready; read held\r");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "look-ready" } });
    try rig.apply("[appearance]\nscheme = \"dark\"\n[colors]\nbold-bright = \"dark\"\n");
    try nextFrame(term);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try testing.expectEqual(win.theme.palette[8], frame.at(cellLeft(term, 0) + 2, rowMiddle(term, 0)));
    }
    const cursor = win.theme.cursor.resolve(win.theme.foreground, win.theme.background);
    try rig.apply("[appearance]\nscheme = \"dark\"\n[cursor]\nstyle = \"bar\"\nblink = \"off\"\nthickness = 3\n");
    try test_rig.framesRest(win);
    {
        const frame = try Pixels.over(term.theme.background, term.area);
        defer frame.deinit();
        for ([_]u24{ cursor, cursor, cursor, win.theme.background }, cellLeft(term, 2)..) |want, x| try testing.expectEqual(want, frame.at(x, rowMiddle(term, 2)));
    }
    try rig.apply("[appearance]\nscheme = \"dark\"\n[cursor]\nblink = \"off\"\nrounded = true\n");
    try test_rig.framesRest(win);
    {
        const frame = try Pixels.over(term.theme.background, term.area);
        defer frame.deinit();
        const m = term.painter.?.metrics();
        const top = @as(usize, @intCast(term.last_fit.?.y)) + 2 * m.cell_h + (m.cell_h - m.font_h) / 2;
        for ([_]u24{ win.theme.background, cursor }, cellLeft(term, 2)..) |want, x| try testing.expectEqual(want, frame.at(x, top));
    }
    // A write in place of a larger font: the pane tells rex fewer columns.
    const cols = term.grid[0];
    const reads = win.config_reads;
    try rig.writeInPlace("[appearance]\nscheme = \"dark\"\n[font]\nsize = 20\n");
    try rig.waitRead(reads);
    const Narrower = struct {
        term: *TerminalWidget,
        cols: u16,
        fn reached(s: @This()) bool {
            const shared = s.term.pane.shared.lock();
            defer s.term.pane.shared.unlock();
            return s.term.grid[0] < s.cols and shared.viewport != null and shared.viewport.?.cols == s.term.grid[0];
        }
    };
    try test_pointer.spinUntil(Narrower{ .term = term, .cols = cols }, Narrower.reached);

    try rig.apply("[font]\nszie = 3\nsize = 11\n");
    try testing.expectEqual(config_mod.Points{ .halves = 22 }, win.cfg.config.font.size);
    // The problem shows in a toast, beside any of init.lua's.
    try testing.expectEqualStrings("1 problem in config.toml", (toastOf(win, .config_problems_nom) orelse return error.TestNoProblemsToast).title);

    // The same bytes again: read, and dropped where it would apply.
    const applies = win.config_applies;
    try rig.apply("[font]\nszie = 3\nsize = 11\n");
    try testing.expectEqual(applies, win.config_applies);

    // Dismissed, the toast stays closed while an edit applies and the same
    // problem stands.
    win.toasts.dismiss(.config_problems_nom);
    try rig.apply("[font]\nszie = 3\nsize = 12\n");
    try testing.expectEqual(config_mod.Points{}, win.cfg.config.font.size);
    try testing.expect(toastOf(win, .config_problems_nom) == null);

    // A theme put in themes/ by hand is listed: the directory is watched,
    // made after the window opened.
    {
        const themes_dir = try std.fmt.allocPrintSentinel(a, "{s}/themes", .{std.fs.path.dirname(rig.config_path).?}, 0);
        defer a.free(themes_dir);
        const hand_path = try std.fmt.allocPrintSentinel(a, "{s}/Hand", .{themes_dir}, 0);
        defer a.free(hand_path);
        defer _ = c.g_remove(hand_path.ptr);
        try testing.expect(c.g_file_test(themes_dir.ptr, c.G_FILE_TEST_EXISTS) == 0);
        _ = c.g_mkdir_with_parents(themes_dir.ptr, 0o700);
        const hand = "background = #202020\n";
        try testing.expect(c.g_file_set_contents(hand_path.ptr, hand.ptr, hand.len, null) != 0);
        const Listed = struct {
            fn reached(w: *Window) bool {
                for (w.cfg.themes) |file| if (std.mem.eql(u8, file.name, "Hand")) return true;
                return false;
            }
        };
        try test_pointer.spinUntil(win, Listed.reached);
    }

    // Reload Config answers the person: the same problems show again.
    win.run(.{ .action = .config_reload });
    try testing.expect(win.reload.loading);
    try testing.expectEqualStrings("1 problem in config.toml", (toastOf(win, .config_problems_nom) orelse return error.TestNoProblemsToast).title);
    try rig.until(.{ .reloaded = win });
    try testing.expect(toastOf(win, .config_reload) == null);
}

test "init.lua's problems, the load's and the keymap's, show in one toast that the same keymap doesn't reopen, and Reload Config shows dismissed problems again and says it reloaded once both files are clean" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const h = rig.host();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const init_lua = try test_rig.initLuaOf(rig, arena.allocator());
    defer test_rig.writeFile(init_lua, "") catch {};
    // A key bound to an action the desk doesn't have: rex's load is clean,
    // and the keymap's problem shows.
    const misspelled = "rex.bind(\"ctrl+shift+y\", \"client.palette.opn\")\n";
    try test_rig.writeFile(init_lua, misspelled);
    try rig.rewrite("[font]\nsize = 12\n");
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .toast = .{ .win = win, .key = .config_problems } });
    try testing.expectEqualStrings("1 problem in init.lua", toastOf(win, .config_problems).?.title);
    try testing.expect(toastOf(win, .config_reload) == null);

    win.toasts.dismiss(.config_problems);
    // The reload asked for its keymap and so did its keymap_changed (rex
    // sends one after a load): the second answer may come after the toast.
    try test_pointer.spinUntil(h, keymapRead);
    // A clean keymap between, as from another host shown meanwhile,
    // doesn't make the same problems new again.
    const problem_text = try arena.allocator().dupe(u8, h.keymap_text);
    for ([_][]const u8{ "{\"bindings\":[],\"diagnostics\":[]}", problem_text }) |text| {
        try test_rig.bindKeys(win, h, text);
    }
    try testing.expect(toastOf(win, .config_problems) == null);

    // A syntax error: rex keeps the last good load's bindings, and the
    // toast counts the load's problem and the keymap's.
    try test_rig.writeFile(init_lua, misspelled ++ "local x = {\n");
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .toast = .{ .win = win, .key = .config_problems } });
    try testing.expectEqualStrings("2 problems in init.lua", toastOf(win, .config_problems).?.title);
    try testing.expect(toastOf(win, .config_reload) == null);
    win.toasts.dismiss(.config_problems);
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .toast = .{ .win = win, .key = .config_problems } });

    // Both files clean: "Config reloaded", and the problems toast stays
    // until it is closed.
    try test_rig.writeFile(init_lua, "");
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .toast = .{ .win = win, .key = .config_reload } });
    try testing.expectEqualStrings("Config reloaded", toastOf(win, .config_reload).?.title);
    try testing.expectEqualStrings("2 problems in init.lua", (toastOf(win, .config_problems) orelse return error.TestProblemsClosed).title);
    win.toasts.dismiss(.config_problems);
    try test_rig.writeFile(init_lua, "rex.host{ label = \"twin\", endpoints = { \"a.lan\" } }\nrex.host{ label = \"twin\", endpoints = { \"b.lan\" } }\n");
    win.run(.{ .action = .config_reload });
    try rig.until(.{ .toast = .{ .win = win, .key = .config_problems } });
    try testing.expectEqualStrings("1 problem in init.lua", toastOf(win, .config_problems).?.title);
}

test "Copy Config File Path puts init.lua's path on the clipboard, and Copy Version Info and Copy Debug Info their reports" {
    const rig = try Rig.open("");
    defer rig.close();
    _ = try rig.newSession();
    const win = rig.win.?;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const init_lua = try test_rig.initLuaOf(rig, arena.allocator());

    win.run(.{ .action = .config_copy_path });
    {
        const t = toastOf(win, .config_path) orelse return error.TestNoCopiedToast;
        try testing.expectEqualStrings("Copied config file path", t.title);
        try testing.expectEqualStrings(init_lua, t.body);
    }
    var clip: [std.fs.max_path_bytes]u8 = undefined;
    try testing.expectEqualStrings(init_lua, try clipboardText(win, &clip));

    win.run(.{ .action = .version_copy });
    {
        const t = toastOf(win, .about_copied) orelse return error.TestNoCopiedToast;
        try testing.expectEqualStrings("Copied version info", t.title);
        var big: [4096]u8 = undefined;
        const text = try clipboardText(win, &big);
        try testing.expect(std.mem.startsWith(u8, text, "nom " ++ @import("build_options").version ++ " (linux)\n"));
    }
    win.run(.{ .action = .debug_copy });
    {
        const t = toastOf(win, .about_copied) orelse return error.TestNoCopiedToast;
        try testing.expectEqualStrings("Copied debug info", t.title);
        var big: [8192]u8 = undefined;
        const text = try clipboardText(win, &big);
        for ([_][]const u8{ "GTK ", "libadwaita ", "host  ", " pane", "\nRex Server: Answers in " }) |want| try testing.expect(std.mem.indexOf(u8, text, want) != null);
    }
}

test "Switch Appearance Mode writes the scheme into config.toml in place and applies it, and Tint off draws the chrome from libadwaita's own colours" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    try rig.apply("# mine\n[font]\nsize = 12\n");
    win.run(.{ .action = .appearance_switch, .mode = "dark" });
    try testing.expectEqual(config_mod.Scheme.dark, win.cfg.config.appearance.scheme);
    try rig.until(.saved);
    {
        const text = try std.Io.Dir.cwd().readFileAlloc(os.io(), rig.config_path, a, .limited(64 * 1024));
        defer a.free(text);
        try testing.expectEqualStrings("# mine\n[font]\nsize = 12\n\n[appearance]\nscheme = \"dark\"\n", text);
    }
    win.run(.{ .action = .appearance_switch });
    try testing.expectEqual(config_mod.Scheme.light, win.cfg.config.appearance.scheme);
    // nom's own write lands before the hand edit below, which it would
    // otherwise write over.
    try rig.until(.saved);

    try testing.expect(win.chrome().background == win.theme.background);
    const reads = win.config_reads;
    try rig.rewrite("[appearance]\ntint = false\n");
    win.run(.{ .action = .config_reload });
    try rig.waitRead(reads);
    try testing.expect(win.chrome().background != win.theme.background);
}

test "Import Theme File keeps the file in the themes directory and sets its slot, a file that doesn't parse says why, an iTerm colour file imports as the Ghostty theme it converts to, and its chooser goes with the window, as a Close Window still to come does" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const dir = try config_mod.configDir(a);
    defer a.free(dir);
    const themes_dir = try std.fmt.allocPrint(a, "{s}/themes", .{dir});
    defer a.free(themes_dir);
    const source = try std.fmt.allocPrintSentinel(a, "{s}/rig-import.conf", .{dir}, 0);
    defer a.free(source);
    const kept = try std.fmt.allocPrintSentinel(a, "{s}/rig-import", .{themes_dir}, 0);
    defer a.free(kept);
    defer _ = c.g_remove(kept.ptr);
    defer _ = c.g_remove(source.ptr);
    _ = c.g_mkdir_with_parents(themes_dir.ptr, 0o700);
    const bad = "background = #12\n";
    try testing.expect(c.g_file_set_contents(source.ptr, bad.ptr, bad.len, null) != 0);
    const failed = try importTheme(rig, source);
    try testing.expectEqualStrings("Couldn't import theme", failed.title);
    const dusk = "background = #101820\nforeground = #e0e0e0\n";
    try testing.expect(c.g_file_set_contents(source.ptr, dusk.ptr, dusk.len, null) != 0);
    const imported = try importTheme(rig, source);
    try testing.expectEqualStrings("rig-import", win.cfg.config.theme.dark.?);
    try testing.expect(win.cfg.config.theme.light == null);
    try testing.expectEqualStrings("Imported Theme", imported.title);
    try testing.expectEqual(@as(u24, 0x101820), win.cfg.dark.background);

    // An iTerm colour file imports as the Ghostty theme it converts to, named
    // for the file less .itermcolors; a light one fills the Light slot; a
    // plist with no colours of ours says so and leaves the slots alone.
    const iterm_source = try std.fmt.allocPrintSentinel(a, "{s}/rig-iterm.itermcolors", .{dir}, 0);
    defer a.free(iterm_source);
    const iterm_kept = try std.fmt.allocPrintSentinel(a, "{s}/rig-iterm", .{themes_dir}, 0);
    defer a.free(iterm_kept);
    defer _ = c.g_remove(iterm_kept.ptr);
    defer _ = c.g_remove(iterm_source.ptr);
    const plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>" ++
        "<key>Background Color</key><dict><key>Blue Component</key><real>0.9</real><key>Color Space</key><string>sRGB</string><key>Green Component</key><real>0.95</real><key>Red Component</key><real>1</real></dict>" ++
        "<key>Foreground Color</key><dict><key>Blue Component</key><real>0.1</real><key>Color Space</key><string>sRGB</string><key>Green Component</key><real>0.1</real><key>Red Component</key><real>0.1</real></dict>" ++
        "</dict></plist>";
    try testing.expect(c.g_file_set_contents(iterm_source.ptr, plist.ptr, plist.len, null) != 0);
    _ = try importTheme(rig, iterm_source);
    try testing.expectEqualStrings("rig-iterm", win.cfg.config.theme.light.?);
    try testing.expectEqualStrings("rig-import", win.cfg.config.theme.dark.?);
    try rig.until(.saved);
    {
        var contents: [*c]u8 = null;
        try testing.expect(c.g_file_get_contents(iterm_kept.ptr, &contents, null, null) != 0);
        defer c.g_free(contents);
        const converted = try iterm.toGhostty(a, plist);
        defer a.free(converted);
        try testing.expectEqualStrings(converted, std.mem.span(contents));
    }
    const empty_plist = "<plist version=\"1.0\"><dict><key>Badge Color</key><true/></dict></plist>";
    try testing.expect(c.g_file_set_contents(iterm_source.ptr, empty_plist.ptr, empty_plist.len, null) != 0);
    const nothing = try importTheme(rig, iterm_source);
    try testing.expectEqualStrings("Couldn't import theme", nothing.title);
    try testing.expectEqualStrings("rig-iterm", win.cfg.config.theme.light.?);

    win.run(.{ .action = .theme_import });
    try test_pointer.spinUntil(c.gtk_file_chooser_dialog_get_type(), test_rig.toplevelShown);
    win.run(.{ .action = .window_close });
    rig.closeWindow();
    while (c.g_main_context_iteration(null, 0) != 0) {}
    try testing.expect(!test_rig.toplevelShown(c.gtk_file_chooser_dialog_get_type()));
}

fn importTheme(rig: *Rig, path: [:0]const u8) !@import("../desk/toasts.zig").Toast {
    rig.win.?.toasts.dismiss(.theme_import);
    const file = c.g_file_new_for_path(path.ptr).?;
    defer c.g_object_unref(file);
    rig.win.?.importFile(file);
    try rig.until(.{ .toast = .{ .win = rig.win.?, .key = .theme_import } });
    return toastOf(rig.win.?, .theme_import) orelse return error.TestNoImportToast;
}

fn dotOf(win: *Window, tab: api.WindowId) []const u8 {
    const cells = win.sidebar.cells.get(.{ .kind = .tab, .id = tab.uuid }) orelse return "no row";
    if (c.gtk_widget_get_visible(cells.dot) == 0) return "none";
    inline for (.{ "unseen", "blocked", "failed" }) |name| if (c.gtk_widget_has_css_class(cells.dot, "nom-row-dot-" ++ name) != 0) return name;
    return "no class";
}

const DotIs = struct {
    rig: *Rig,
    tab: api.WindowId,
    want: []const u8,

    fn reached(s: DotIs) bool {
        return std.mem.eql(u8, dotOf(s.rig.win.?, s.tab), s.want);
    }

    fn wait(s: DotIs) !void {
        errdefer std.debug.print("tab {f}'s dot is \"{s}\", not \"{s}\"\n", .{ s.tab, dotOf(s.rig.win.?, s.tab), s.want });
        try test_pointer.spinUntil(s, reached);
    }

    fn expect(s: DotIs) !void {
        if (s.reached()) return;
        std.debug.print("tab {f}'s dot is \"{s}\", not \"{s}\"\n", .{ s.tab, dotOf(s.rig.win.?, s.tab), s.want });
        return error.TestUnexpectedResult;
    }
};

const StatusKnown = struct {
    rig: *Rig,
    block: api.BlockId,
    fn reached(s: StatusKnown) bool {
        const f = s.rig.host().factsOf(s.block) orelse return false;
        return f.status_known;
    }
};

test "a done tab's dot stays while nom is in the background, shown or not, and goes once its tab is shown with the window active, withdrawing its notification; a rise in the tab in front marks nothing, a blocked dot stays; Mark as Unread on the shown tab sticks until the person comes back to it or types; the marks outlive the window, and a new window clears its shown tab's once active, requesting its block" {
    // prefs.json outlives the first window for the second.
    Rig.removePrefs();
    defer Rig.removePrefs();
    const rig = try Rig.open("");
    defer rig.close();
    const first = try Block.of(rig, try rig.newSession());
    const second = try rig.newTab(first, &.{});
    const win = rig.win.?;
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "none" }).wait();

    // In the background (no keyboard, so no window is active), a done
    // report in the tab not shown marks it, and posts one notification.
    try testing.expect(c.gtk_window_is_active(@ptrCast(win.window)) == 0);
    const posted = desktop_notification.posted;
    const withdrawn = desktop_notification.withdrawn;
    const heard = sound.played;
    first.report(rig, "done");
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "unseen" }).wait();
    try testing.expectEqual(posted + 1, desktop_notification.posted);
    // The same rise plays the theme's "complete" at the default volume, once.
    try testing.expectEqual(heard + 1, sound.played);
    try testing.expectEqualStrings("complete", sound.last.name);
    try testing.expectEqual(@as(u7, 75), sound.last.volume);

    win.run(.{ .action = .tab_next });
    _ = try first.shown(rig);
    // rex's word that the tab is active comes back as a view, which the
    // window refreshes on: the fence for anything showing it would clear.
    try test_pointer.spinUntil(Active{ .h = rig.host(), .s = first.session, .w = first.tab }, Active.reached);
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "unseen" }).expect();

    const keyboard = try rig.startKeyboard();
    try rig.until(.{ .active = win });
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "none" }).wait();
    try testing.expectEqual(withdrawn + 1, desktop_notification.withdrawn);

    first.report(rig, "blocked");
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "blocked" }).wait();
    try testing.expect(!win.attention.marked(rig.host(), rig.host().view(first.session).?.window(first.tab).?));
    second.report(rig, "done");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).wait();
    try testing.expectEqual(posted + 1, desktop_notification.posted);
    try keyboard.press("ctrl+tab");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "none" }).wait();
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "blocked" }).expect();

    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try popover_test.pickFromRow(rig, pointer, popover_test.tabKey(second.tab), "Mark as Unread");
    try popover_test.openRowMenu(rig, pointer, popover_test.tabKey(first.tab));
    try keyboard.press("escape");
    try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = false } });
    first.report(rig, "working");
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "none" }).wait();
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).expect();
    try keyboard.press("ctrl+tab");
    _ = try first.shown(rig);
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).expect();
    try keyboard.press("ctrl+tab");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "none" }).wait();

    try popover_test.pickFromRow(rig, pointer, popover_test.tabKey(second.tab), "Mark as Unread");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).wait();
    _ = try second.shown(rig);
    try keyboard.press("x");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "none" }).wait();

    try keyboard.press("ctrl+shift+alt+u");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).wait();
    const behind = c.gtk_window_new().?;
    c.gtk_window_present(@ptrCast(behind));
    try rig.until(.{ .unfocused = win });
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).expect();
    c.gtk_window_destroy(@ptrCast(behind));
    try rig.until(.{ .active = win });
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "none" }).wait();

    // A new window on the same rex: the marks came back from prefs.json,
    // and the shown tab's goes only once the window is active.
    first.report(rig, "done");
    try (DotIs{ .rig = rig, .tab = first.tab, .want = "unseen" }).wait();
    try keyboard.press("ctrl+shift+alt+u");
    try (DotIs{ .rig = rig, .tab = second.tab, .want = "unseen" }).wait();
    var start_buf: [160]u8 = undefined;
    const start_line = try std.fmt.bufPrint(&start_buf, "claim session={f} window={f} mode=request blocks=1\n", .{ first.session, second.tab });
    const requests = try test_rig.logCount(start_line);
    rig.close();
    const again = try Rig.openWith("", .{ .keep_sessions = true });
    defer again.close();
    try test_pointer.spinUntil(StatusKnown{ .rig = again, .block = first.block }, StatusKnown.reached);
    const start_by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (try test_rig.logCount(start_line) == requests) : (again.win.?.pump()) if (os.monotonicNs() > start_by) return error.TestHung;
    try testing.expectEqual(requests + 1, try test_rig.logCount(start_line));
    try (DotIs{ .rig = again, .tab = second.tab, .want = "unseen" }).wait();
    _ = try again.startKeyboard();
    try (DotIs{ .rig = again, .tab = second.tab, .want = "none" }).wait();
    try (DotIs{ .rig = again, .tab = first.tab, .want = "unseen" }).expect();
}

/// A pointer move that GTK delivers as motion: the first onto a widget the
/// pointer enters from outside is only the crossing, so it waits for the
/// `over` controller, which sits on the widget, before the second.
fn glide(pointer: test_pointer.Pointer, widget: *c.GtkWidget, over: *c.GtkEventController, x: f32, y: f32) !void {
    try pointer.moveTo(widget, x, y);
    try test_pointer.waitContains(over, true);
    try pointer.moveTo(widget, x + 2, y);
}

const Reads = struct {
    label: *c.GtkWidget,
    want: []const u8,
    fn reached(s: @This()) bool {
        return std.mem.eql(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(s.label))), s.want);
    }
};

const Shell = struct {
    rig: *Rig,
    frame: *tab_area.Frame,
    dir: []const u8,
    fn reached(s: @This()) bool {
        const facts = s.rig.host().factsOf(s.frame.block) orelse return false;
        var buf: [256]u8 = undefined;
        const want = std.fmt.bufPrint(&buf, "{s} {s}", .{ facts.process, s.dir }) catch return false;
        return Reads.reached(.{ .label = s.frame.header.label, .want = want });
    }
};

fn awaitShell(rig: *Rig, f: *tab_area.Frame, dir: []const u8) !void {
    errdefer std.debug.print("the header reads '{s}', wanted the shell and '{s}'\n", .{ std.mem.span(c.gtk_label_get_text(@ptrCast(f.header.label))), dir });
    try test_pointer.spinUntil(Shell{ .rig = rig, .frame = f, .dir = dir }, Shell.reached);
}

fn expectFolderGrey(win: *Window, f: *tab_area.Frame) !void {
    const quiet: u32 = win.chrome().chromePalette().quiet;
    const text = std.mem.span(c.gtk_label_get_text(@ptrCast(f.header.label)));
    const folder = 1 + (std.mem.indexOfScalar(u8, text, ' ') orelse return error.TestNoFolder);
    var buf: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&buf, "{d} {d} foreground #{x:0>4}{x:0>4}{x:0>4}", .{ folder, text.len, (quiet >> 16) * 257, (quiet >> 8 & 0xff) * 257, (quiet & 0xff) * 257 });
    const got = c.pango_attr_list_to_string(c.gtk_label_get_attributes(@ptrCast(f.header.label)) orelse return error.TestNoGrey);
    defer c.g_free(got);
    try testing.expectEqualStrings(want, std.mem.span(got));
}

fn awaitReads(label: *c.GtkWidget, want: []const u8) !void {
    errdefer std.debug.print("the header reads '{s}', wanted '{s}'\n", .{ std.mem.span(c.gtk_label_get_text(@ptrCast(label))), want });
    try test_pointer.spinUntil(Reads{ .label = label, .want = want }, Reads.reached);
}

fn buttonsShown(f: *tab_area.Frame) !u8 {
    const box = test_rig.find(f.header.root, .{ .class = "nom-pane-buttons" }).?;
    const shot = Pixels.read(box) catch |err| return if (err == error.TestNoFrame) 0 else err;
    defer shot.deinit();
    var strongest: u8 = 0;
    var i: usize = 3;
    while (i < shot.bytes.len) : (i += 4) strongest = @max(strongest, shot.bytes[i]);
    return strongest;
}

fn tipped(widget: *c.GtkWidget, words: []const u8) bool {
    if (c.gtk_widget_get_mapped(widget) == 0) return false;
    if (c.g_type_check_instance_is_a(@ptrCast(@alignCast(widget)), c.gtk_label_get_type()) != 0 and std.mem.startsWith(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(widget))), words)) return true;
    var child = c.gtk_widget_get_first_child(widget);
    while (child) |held| : (child = c.gtk_widget_get_next_sibling(held)) if (tipped(held, words)) return true;
    return false;
}

const Tipped = struct {
    window: *c.GtkWidget,
    words: []const u8,
    fn reached(s: @This()) bool {
        return tipped(s.window, s.words);
    }
};

const Sensitive = struct {
    button: *c.GtkWidget,
    want: bool,
    fn reached(s: @This()) bool {
        return (c.gtk_widget_get_sensitive(s.button) != 0) == s.want;
    }
};

const TabNamed = struct {
    rig: *Rig,
    want: []const u8,
    fn reached(s: @This()) bool {
        return std.mem.eql(u8, (shownWindow(s.rig) orelse return false).label, s.want);
    }
};

const Peek = struct {
    fn at(f: *tab_area.Frame) bool {
        return f.peek;
    }
    fn out(f: *tab_area.Frame) bool {
        return c.gtk_revealer_get_reveal_child(@ptrCast(f.reveal)) != 0;
    }
    fn in(f: *tab_area.Frame) bool {
        return !out(f);
    }
    fn tinted(f: *tab_area.Frame) bool {
        return f.header.tint != null;
    }
    fn untinted(f: *tab_area.Frame) bool {
        return f.header.tint == null;
    }
    /// The terminal is shorter than the pane: the header takes its top.
    fn shortened(f: *tab_area.Frame) bool {
        return c.gtk_widget_get_height(f.term.?.area) < c.gtk_widget_get_height(f.root);
    }
    fn titled(f: *tab_area.Frame) bool {
        return std.mem.startsWith(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(f.header.label))), "a\u{20AC}");
    }
};

test "Pane Header Behavior: on hover the header lies over the pane's top and shows while the pointer is there, hidden shows it only for Reveal Pane Header until the focus moves, a program's background covers it down to its bottom edge, a float keeps its header, and a narrow pane's title gives way down to its icon while its buttons stay" {
    const rig = try Rig.open("[panes]\nheader = \"hover\"\n");
    defer rig.close();
    const win = rig.win.?;
    const term = try rig.newSession();
    const frame = win.tabs.frames.get(term.pane.block).?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const over = c.gtk_event_controller_motion_new().?;
    c.gtk_widget_add_controller(frame.root, over);
    try test_pointer.spinUntil(frame, Peek.in);
    try testing.expect(!term.header and frame.seat() == .over);
    try testing.expectEqual(c.gtk_widget_get_height(frame.root), c.gtk_widget_get_height(term.area));
    win.toggleSidebar();
    try testing.expect(c.gtk_widget_get_mapped(frame.header.toggle.button) == 0);
    try testing.expect(c.gtk_widget_get_visible(win.corner.button) == 0);
    try glide(pointer, frame.root, over, 100, 10);
    try test_pointer.spinUntil(frame, Peek.out);
    try test_pointer.spinUntil(frame.header.toggle.button, test_rig.laid);
    const slid = try Pixels.read(frame.header.root);
    defer slid.deinit();
    try testing.expectEqual(win.chrome().chromePalette().window, slid.at(slid.width / 2, 2));
    try testing.expect(slid.at(slid.width / 2, slid.height - 2) != win.chrome().chromePalette().window);
    const middle: f32 = @floatFromInt(@divTrunc(c.gtk_widget_get_height(frame.root), 2));
    try glide(pointer, frame.root, over, 100, middle);
    try test_pointer.spinUntil(frame, Peek.in);
    // Hidden: the pointer at the top is seen and brings out nothing; Reveal
    // Pane Header does, until the focus moves to the pane a split makes.
    try rig.apply("[panes]\nheader = \"hidden\"\n");
    try glide(pointer, frame.root, over, 100, 10);
    try test_pointer.spinUntil(frame, Peek.at);
    try testing.expect(!Peek.out(frame));
    win.run(.{ .action = .pane_header_reveal });
    try testing.expect(Peek.out(frame));
    try test_pointer.spinUntil(frame.header.toggle.button, test_rig.laid);
    try test_rig.framesPainted(win.window);
    const revealed = try Pixels.read(frame.header.root);
    defer revealed.deinit();
    try testing.expectEqual(win.chrome().chromePalette().window, revealed.at(revealed.width / 2, 2));
    try testing.expect(revealed.at(revealed.width / 2, revealed.height - 2) != win.chrome().chromePalette().window);
    try rig.probe(term, "alt-bg");
    try test_pointer.spinUntil(frame, Peek.tinted);
    try test_rig.framesPainted(win.window);
    const tinted = try Pixels.read(frame.header.root);
    defer tinted.deinit();
    try testing.expect(test_rig.near(tinted.at(tinted.width / 2, tinted.height - 2), 0x208040));
    try awaitShell(rig, frame, "~");
    try testing.expect(c.pango_attr_list_get_attributes(c.gtk_label_get_attributes(@ptrCast(frame.header.label))) == null);
    rig.write(term, "q");
    try waitScreen(term, "probe done");
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, term.pane.block);
    try test_pointer.spinUntil(frame, Peek.in);
    try test_pointer.spinUntil(frame, Peek.untinted);
    try awaitShell(rig, frame, "~");
    try expectFolderGrey(win, frame);
    // A second split leaves the tab's panes a third of it wide each, for
    // the title below.
    const half = shownWindow(rig).?.focused_block_id.?;
    win.run(.{ .action = .split_right });
    try waitView(rig, Is.notFocused, half);
    const narrow = shownWindow(rig).?.focused_block_id.?;
    win.run(.{ .action = .pane_header_reveal });
    try test_pointer.spinUntil(win.tabs.frames.get(narrow).?, Peek.out);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.frames.get(narrow).?.header.toggle.button) == 0);
    win.run(.{ .action = .new_floating });
    try waitView(rig, Is.floats, .{ .n = 1 });
    const float_block = shownWindow(rig).?.layerList()[1].blockList()[0].block_id.?;
    const float_frame = win.tabs.frames.get(float_block).?;
    try test_pointer.spinUntil(float_frame, Peek.out);
    try testing.expect(float_frame.seat() == .above and float_frame.term.?.header);
    // Always show puts the header back above every terminal.
    try rig.apply("[panes]\ninactive-surface-opacity = 100\n");
    try test_pointer.spinUntil(frame, Peek.out);
    try testing.expect(frame.seat() == .above and term.header);
    try test_pointer.spinUntil(frame.header.toggle.button, test_rig.laid);
    try test_rig.framesPainted(win.window);
    const above = try Pixels.read(frame.header.root);
    defer above.deinit();
    try testing.expectEqual(win.chrome().chromePalette().window, above.at(above.width / 2, above.height - 2));
    const top = try test_rig.boundsIn(frame.root, win.window);
    try testing.expectEqual(@as(f32, 5), top.origin.y);
    try testing.expect(test_rig.find(win.window, .{ .type = c.gtk_window_controls_get_type() }) == null);
    try testing.expect(c.gtk_widget_get_next_sibling(frame.header.toggle.button) == frame.header.button);
    try testing.expect(c.gtk_test_accessible_check_property(@ptrCast(frame.header.toggle.button), c.GTK_ACCESSIBLE_PROPERTY_LABEL, "Toggle Sidebar") == null);
    const lead = try test_rig.boundsIn(frame.header.lead, frame.root);
    const toggle = try test_rig.boundsIn(frame.header.toggle.button, frame.root);
    try testing.expect(lead.origin.x >= toggle.origin.x + toggle.size.width);
    win.setBadge(2);
    win.titleTick();
    try testing.expect(c.gtk_widget_get_visible(frame.header.toggle.dot) != 0);
    try rig.apply("[sidebar]\ntitle-row = \"hover\"\n");
    try testing.expect(c.gtk_widget_get_visible(frame.header.toggle.button) == 0);
    win.run(.{ .action = .toolbar_reveal });
    try testing.expect(c.gtk_widget_get_visible(frame.header.toggle.button) != 0);
    try rig.apply("");
    win.toggleSidebar();
    try testing.expect(c.gtk_widget_get_visible(frame.header.toggle.button) == 0);
    try expectOneLine(win, frame);
    try test_pointer.spinUntil(frame, Peek.shortened);
    // The narrow pane's title reads whole: its hidden buttons take none of
    // the header's width.
    try waitPaneDrawn(rig, narrow);
    const narrow_label = win.tabs.frames.get(narrow).?.header.label;
    try test_pointer.spinUntil(narrow_label, test_rig.laid);
    try testing.expect(c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(narrow_label))) == 0);
    const narrow_frame = win.tabs.frames.get(narrow).?;
    const long_folder = "a-project-folder-too-long-for-a-third-of-the-window";
    rig.write(narrow_frame.term.?, "mkdir " ++ long_folder ++ " && cd " ++ long_folder ++ "\r");
    try awaitShell(rig, narrow_frame, "~/" ++ long_folder);
    try expectFolderGrey(win, narrow_frame);
    const narrow_buttons = test_rig.find(narrow_frame.header.root, .{ .class = "nom-pane-buttons" }).?;
    try test_rig.framesRest(win);
    try testing.expect(try buttonsShown(float_frame) >= 200);
    try testing.expectEqual(@as(u8, 0), try buttonsShown(narrow_frame));
    try testing.expect((try test_rig.boundsIn(narrow_label, narrow_frame.header.root)).origin.x + @as(f32, @floatFromInt(c.gtk_widget_get_width(narrow_label))) > (try test_rig.boundsIn(narrow_buttons, narrow_frame.header.root)).origin.x);
    c.gtk_widget_set_state_flags(narrow_frame.header.root, c.GTK_STATE_FLAG_PRELIGHT, 0);
    try test_rig.framesRest(win);
    try testing.expect(try buttonsShown(narrow_frame) >= 200);
    c.gtk_widget_unset_state_flags(narrow_frame.header.root, c.GTK_STATE_FLAG_PRELIGHT);
    _ = rig.host().callWith("session.focus_block", .{ .session_id = term.pane.session, .block_id = narrow }, .{ .act = .pane });
    try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = narrow }, FocusedFrame.reached);
    try test_rig.framesRest(win);
    try testing.expect(try buttonsShown(narrow_frame) >= 200);
    try testing.expectEqual(@as(u8, 0), try buttonsShown(float_frame));
    try testing.expect((try test_rig.boundsIn(narrow_label, narrow_frame.header.root)).origin.x + @as(f32, @floatFromInt(c.gtk_widget_get_width(narrow_label))) <= (try test_rig.boundsIn(narrow_buttons, narrow_frame.header.root)).origin.x);
    try testing.expect(c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(narrow_label))) != 0);
    _ = rig.host().callWith("session.set_window_label", .{ .session_id = term.pane.session, .window_id = shownWindow(rig).?.window_id, .label = "story time" }, .none);
    try test_pointer.spinUntil(TabNamed{ .rig = rig, .want = "story time" }, TabNamed.reached);
    try testing.expect(Shell.reached(.{ .rig = rig, .frame = narrow_frame, .dir = "~/" ++ long_folder }));
    _ = rig.host().callWith("session.set_block_label", .{ .session_id = term.pane.session, .block_id = narrow, .label = "renamed" }, .none);
    try awaitReads(narrow_label, "renamed");
    // A name past title's bound reads in the header as title.pane cuts it,
    // 256 bytes, whole: a cut at 255 split its last character.
    const euros: [86][3]u8 = @splat("\u{20AC}".*);
    _ = rig.host().callWith("session.set_block_label", .{ .session_id = term.pane.session, .block_id = term.pane.block, .label = "a" ++ std.mem.asBytes(&euros) }, .none);
    try test_pointer.spinUntil(frame, Peek.titled);
    const shown = std.mem.span(c.gtk_label_get_text(@ptrCast(frame.header.label)));
    try testing.expect(std.unicode.utf8ValidateSlice(shown));
    var want: title_mod.Buf = undefined;
    var want_dir: title_mod.Buf = undefined;
    try testing.expectEqualStrings(title_mod.pane(shownWindow(rig).?.block(term.pane.block).?, rig.host().factsOf(term.pane.block), true, &want, &want_dir).name, shown);
    const was = c.gtk_widget_get_width(narrow_frame.root);
    c.gtk_window_set_default_size(@ptrCast(win.window), c.gtk_widget_get_width(win.window) - 3 * (was - 190), c.gtk_widget_get_height(win.window));
    try test_pointer.spinUntil(Width{ .of = narrow_frame.root, .not = was }, Width.changed);
    try test_rig.framesRest(win);
    const buttons_at = try test_rig.boundsIn(narrow_buttons, narrow_frame.root);
    try testing.expect(buttons_at.origin.x + buttons_at.size.width <= @as(f32, @floatFromInt(c.gtk_widget_get_width(narrow_frame.root))));
    try testing.expectEqual(@as(c_int, 0), c.gtk_widget_get_child_visible(narrow_label));
    const icon_at = try test_rig.boundsIn(narrow_frame.header.lead, narrow_frame.root);
    try testing.expect(icon_at.origin.x + icon_at.size.width <= buttons_at.origin.x);
    try testing.expect(try buttonsShown(narrow_frame) >= 200);
}

fn expectHeaderAtOnce(f: *tab_area.Frame, ground: u24, title: u24) !void {
    const head = try test_rig.firstFrame(f.header.root);
    defer head.deinit();
    try testing.expect(test_rig.within(head.at(head.width - 4, head.height / 2), ground, 2));
    try testing.expectEqual(title, @import("toast_display_test.zig").colourOf(f.header.label));
}

test "a full-screen program's colours fill a pane's padding, also while the pane shrinks ahead of rex's resize, until fill is off while its header keeps the theme's background, or takes the background the program sets after the pane's draw, at once with animations on, and drops it at once when the program ends, or with its pane, its session shown again freeing no style in GTK's paint" {
    const rig = try Rig.open("");
    defer rig.close();
    var term = try rig.newSession();
    const win = rig.win.?;
    try applyDark(rig);
    try nextFrame(term);
    // The text sits inside Rex's padding, 10 px from the left with the
    // header above it. Fill with program colors, automatic by default: a
    // full-screen program's first cell colours the padding beside it; the
    // header takes only the program's own background (OSC 11), which this
    // probe doesn't set, so it stays the theme's. Off leaves both the
    // theme's.
    try testing.expectEqual(@as(i32, 10), term.last_fit.?.x);
    try testing.expectEqual(@as(i32, 0), term.last_fit.?.y);
    const f = win.tabs.frames.get(term.pane.block).?;
    try rig.probe(term, "alt-paint");
    const red = win.theme.palette[1];
    for ([_]?[]const u8{ null, "[appearance]\nscheme = \"dark\"\n[window]\nfill = \"off\"\n" }) |edit_text| {
        if (edit_text) |text| {
            try rig.apply(text);
        }
        try nextFrame(term);
        const frame = try Pixels.over(term.theme.background, term.area);
        defer frame.deinit();
        const head = try Pixels.read(f.header.root);
        defer head.deinit();
        try frame.capture(if (edit_text == null) "padding-filled.png" else "padding-not-filled.png");
        const want = if (edit_text == null) red else win.theme.background;
        try testing.expectEqual(want, frame.at(2, rowMiddle(term, 0)));
        try testing.expect(head.at(head.width - 4, head.height / 2) != red);
        try testing.expect(f.header.tint == null);
    }
    rig.write(term, "q");
    try waitScreen(term, "probe done");
    try rig.apply("[appearance]\nscheme = \"dark\"\n[cursor]\nblink = \"off\"\n");
    const last = term.last_fit.?.rows - 1;
    const Low = struct { mode: []const u8, capture: []const u8, below: u24 };
    for ([_]Low{
        .{ .mode = "alt-low", .capture = "padding-last-row-part.png", .below = win.theme.background },
        .{ .mode = "alt-low-bg", .capture = "padding-last-row-part-osc11.png", .below = 0x208040 },
        .{ .mode = "alt-low-full", .capture = "padding-last-row-full.png", .below = red },
    }, 2..) |low, done| {
        try rig.probe(term, low.mode);
        try nextFrame(term);
        const frame = try Pixels.over(term.theme.background, term.area);
        defer frame.deinit();
        try frame.capture(low.capture);
        const under: usize = @intFromFloat(cellCentre(term, 3, last)[0]);
        try testing.expectEqual(low.below, frame.at(under, frame.height - 2));
        try testing.expectEqual(low.below, frame.at(2, frame.height - 2));
        try testing.expectEqual(red, frame.at(2, rowMiddle(term, last)));
        rig.write(term, "q");
        try waitCount(term, "probe done", done);
    }
    try rig.probe(term, "alt-flood");
    try nextFrame(term);
    const width = c.gtk_widget_get_width(win.window);
    const height = c.gtk_widget_get_height(win.window);
    var shrunk: Frames = .{ .term = term, .grid = term.grid };
    rig.views_held = true;
    c.gtk_window_set_default_size(@ptrCast(win.window), width - 200, height - 160);
    try test_pointer.spinUntil(&shrunk, Frames.pendingAsked);
    try test_rig.framesRest(win);
    {
        const frame = try Pixels.read(term.area);
        defer frame.deinit();
        try testing.expect(!shrunk.caughtUp());
        try frame.capture("padding-held-smaller.png");
        const under: usize = @intFromFloat(cellCentre(term, 3, 0)[0]);
        try testing.expectEqual(red, frame.at(frame.width - 2, rowMiddle(term, 1)));
        try testing.expectEqual(red, frame.at(under, frame.height - 2));
    }
    rig.landViews();
    try test_pointer.spinUntil(&shrunk, Frames.resized);
    shrunk.from(term.grid);
    c.gtk_window_set_default_size(@ptrCast(win.window), width, height);
    try test_pointer.spinUntil(&shrunk, Frames.resized);
    rig.write(term, "q");
    try waitCount(term, "probe done", 5);
    // A full-screen program that sets its own background
    // (OSC 11) colours the header, which takes it after the pane's draw: a
    // draw runs inside GTK's paint, where a style change frees the styles
    // of the widgets being drawn while they still draw from them (the
    // crashes it caused). A second pane beside it draws after it, and
    // the session shown again makes both anew, as the crashes had it.
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = term.pane.block, .is = false }, test_rig.Focus.reached);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = win.tabs.focused.? } });
    {
        try test_rig.PaintFrees.start();
        defer test_rig.PaintFrees.stop();
        test_rig.animations(true);
        defer test_rig.animations(false);
        try rig.probe(term, "alt-paint-bg");
        const set: u24 = 0x208040;
        const Tinted = struct {
            win: *Window,
            block: api.BlockId,
            want: ?u24,
            fn reached(s: @This()) bool {
                const held = s.win.tabs.frames.get(s.block) orelse return false;
                return held.header.tint == s.want;
            }
        };
        const block = term.pane.block;
        try test_pointer.spinUntil(Tinted{ .win = win, .block = block, .want = set }, Tinted.reached);
        try expectHeaderAtOnce(win.tabs.frames.get(block).?, set, 0xffffff);
        test_rig.animations(false);
        // The header's colour is CSS on the display, which goes with its pane.
        const Gone = struct {
            fn notify(data: ?*anyopaque, _: [*c]c.GObject) callconv(.c) void {
                @as(*bool, @ptrCast(data.?)).* = true;
            }
        };
        var gone = false;
        const css = win.tabs.frames.get(block).?.header.tint_css.?;
        c.g_object_weak_ref(@ptrCast(css), &Gone.notify, &gone);
        defer if (!gone) c.g_object_weak_unref(@ptrCast(css), &Gone.notify, &gone);
        const shown = term.pane.session;
        _ = try rig.newSession();
        try testing.expect(gone);
        win.showSession(rig.host(), shown);
        try rig.until(.{ .pane_drawn = .{ .rig = rig, .block = block } });
        term = rig.findPane(null, block, true).?;
        try test_pointer.spinUntil(Tinted{ .win = win, .block = block, .want = set }, Tinted.reached);
        try nextFrame(term);
        {
            const head = try Pixels.read(win.tabs.frames.get(block).?.header.root);
            defer head.deinit();
            try testing.expectEqual(set, head.at(head.width - 4, head.height / 2));
        }
        test_rig.animations(true);
        rig.write(term, "q");
        try waitScreen(term, "probe done");
        try test_pointer.spinUntil(Tinted{ .win = win, .block = block, .want = null }, Tinted.reached);
        const chrome = win.chrome().chromePalette();
        try expectHeaderAtOnce(win.tabs.frames.get(block).?, mixed(chrome.sidebar, chrome.window, 70), chrome.text);
        try testing.expectEqual(@as(u32, 0), test_rig.PaintFrees.freed);
    }
    try rig.probe(term, "ask");
    {
        const bg = win.cfg.dark.background;
        const r: u8 = @truncate(bg >> 16);
        const gr: u8 = @truncate(bg >> 8);
        const b: u8 = @truncate(bg);
        var want: [32]u8 = undefined;
        try waitScreen(term, try std.fmt.bufPrint(&want, "11;rgb:{x:0>2}{x:0>2}/{x:0>2}{x:0>2}/{x:0>2}{x:0>2}", .{ r, r, gr, gr, b, b }));
    }
    rig.write(term, "q");
}

/// The colour of the pane's right edge, the side no divider covers, its
/// border over its surface; or, `inside`, of its surface 4 px in from the left.
fn edgeOf(f: *tab_area.Frame, inside: bool) !u24 {
    const top = c.gtk_widget_get_root(f.root);
    const window: *c.GtkWidget = @ptrCast(@alignCast(top));
    const at = try test_rig.boundsIn(f.root, window);
    const tab = try Pixels.read(window);
    defer tab.deinit();
    const mid: usize = @intFromFloat(at.origin.y + at.size.height / 2);
    const x: usize = @intFromFloat(at.origin.x + if (inside) 4 else at.size.width - 1);
    return tab.at(x, mid);
}

pub fn mixed(base: u24, over: u24, percent: u32) u24 {
    var out: u24 = 0;
    inline for (.{ 16, 8, 0 }) |shift| {
        const b: u32 = (base >> shift) & 0xff;
        const o: u32 = (over >> shift) & 0xff;
        out |= @as(u24, @intCast((b * (100 - percent) + o * percent) / 100)) << shift;
    }
    return out;
}

fn waitEdge(f: *tab_area.Frame, surface: u24, color: u24, percent: u32) !void {
    const S = struct {
        f: *tab_area.Frame,
        surface: u24,
        color: u24,
        percent: u32,
        fn reached(s: @This()) bool {
            const got = edgeOf(s.f, false) catch return false;
            return test_rig.near(got, mixed(s.surface, s.color, s.percent));
        }
    };
    try test_pointer.spinUntil(S{ .f = f, .surface = surface, .color = color, .percent = percent }, S.reached);
}

fn rowsTop(win: *Window) !f32 {
    const at = try test_rig.boundsIn(win.sidebar.list, win.window);
    return at.origin.y;
}

fn expectOneLine(win: *Window, f: *tab_area.Frame) !void {
    const toggle: *c.GtkWidget = c.gtk_widget_get_first_child(win.sidebar.header) orelse return error.TestNoToggle;
    try test_pointer.spinUntil(toggle, test_rig.laid);
    const a_at = try test_rig.boundsIn(toggle, win.window);
    const b_at = try test_rig.boundsIn(f.header.button, win.window);
    try testing.expectApproxEqAbs(b_at.origin.y + b_at.size.height / 2, a_at.origin.y + a_at.size.height / 2, 1);
}

fn durations(win: *Window, f: *tab_area.Frame) [6]c_uint {
    win.refresh();
    const end = test_rig.find(test_rig.shownTabRow(win).?, .{ .class = "nom-row-end" }).?;
    return .{ c.gtk_revealer_get_transition_duration(@ptrCast(win.revealer)), c.gtk_revealer_get_transition_duration(@ptrCast(f.reveal)), c.gtk_revealer_get_transition_duration(@ptrCast(win.sidebar.title_row)), c.adw_timed_animation_get_duration(@ptrCast(win.tabs.zone_slide)), c.gtk_stack_get_transition_duration(@ptrCast(win.stack)), c.gtk_stack_get_transition_duration(@ptrCast(end)) };
}

pub const FocusedFrame = struct {
    win: *Window,
    block: api.BlockId,
    fn reached(s: @This()) bool {
        const f = s.win.tabs.frames.get(s.block) orelse return false;
        return c.gtk_widget_has_css_class(f.root, "nom-pane-focused") != 0;
    }
    pub fn gone(s: @This()) bool {
        return s.win.tabs.frames.get(s.block) == null;
    }
};

fn titleFades(f: *tab_area.Frame) !bool {
    return test_rig.fadesIn(c.gtk_button_get_child(@ptrCast(f.header.button)).?);
}

fn buttonsFade(f: *tab_area.Frame) !bool {
    c.gtk_widget_set_state_flags(f.header.root, c.GTK_STATE_FLAG_PRELIGHT, 0);
    defer c.gtk_widget_unset_state_flags(f.header.root, c.GTK_STATE_FLAG_PRELIGHT);
    return test_rig.fadesIn(test_rig.find(f.header.root, .{ .class = "nom-pane-buttons" }).?);
}

const FadedPart = struct { got: u24, want: u24 };

const faded_parts = [_][]const u8{ "edge", "header", "header line", "background", "picture", "text", "branch node", "emoji" };

fn fadedParts(win: *Window, f: *tab_area.Frame, frame: Pixels, content: u32, surface: u32) ![faded_parts.len]FadedPart {
    const chrome = win.chrome().chromePalette();
    const background = mixed(chrome.sidebar, win.theme.background, surface);
    const header = mixed(chrome.sidebar, chrome.window, surface);
    const line = try test_rig.boundsIn(test_rig.find(f.header.root, .{ .class = "nom-pane-header-rule" }).?, win.window);
    const pane = try test_rig.boundsIn(f.root, win.window);
    const left: usize = @intFromFloat(pane.origin.x);
    const top: usize = @intFromFloat(pane.origin.y);
    const right: usize = @as(usize, @intFromFloat(pane.origin.x + pane.size.width)) - 1;
    const middle: usize = @intFromFloat(pane.origin.y + pane.size.height / 2);
    const term = f.term.?;
    const screen = try test_rig.boundsIn(term.area, win.window);
    const picture = cellCentre(term, 0, 0);
    const text = cellCentre(term, 0, 1);
    const node = cellCentre(term, 3, 1);
    const emoji: [2]f32 = .{ @floatFromInt(cellLeft(term, 6)), node[1] - @as(f32, @floatFromInt(term.painter.?.metrics().cell_h / 4)) };
    return .{
        .{ .got = frame.at(right, middle), .want = mixed(chrome.sidebar, mixed(chrome.border, chrome.text, 6), surface) },
        .{ .got = frame.at(right - 20, top + 4), .want = header },
        .{ .got = frame.at(right - 20, @intFromFloat(line.origin.y)), .want = mixed(header, chrome.divider, 55 * surface / 100) },
        .{ .got = frame.at(left + 4, middle), .want = background },
        .{ .got = frame.at(@intFromFloat(screen.origin.x + picture[0]), @intFromFloat(screen.origin.y + picture[1])), .want = mixed(background, 0xff0000, content) },
        .{ .got = frame.at(@intFromFloat(screen.origin.x + text[0]), @intFromFloat(screen.origin.y + text[1])), .want = mixed(background, win.theme.foreground, content) },
        .{ .got = frame.at(@intFromFloat(screen.origin.x + node[0]), @intFromFloat(screen.origin.y + node[1])), .want = mixed(background, win.theme.foreground, content) },
        .{ .got = frame.at(@intFromFloat(screen.origin.x + emoji[0]), @intFromFloat(screen.origin.y + emoji[1])), .want = mixed(background, 0x7cb342, content) },
    };
}

fn expectFaded(win: *Window, f: *tab_area.Frame, content: u32, surface: u32) !void {
    const frame = try Pixels.read(win.window);
    defer frame.deinit();
    for (try fadedParts(win, f, frame, content, surface), faded_parts) |part, name| {
        errdefer std.debug.print("{s}: 0x{x:0>6}, wanted 0x{x:0>6}\n", .{ name, part.got, part.want });
        try testing.expect(test_rig.within(part.got, part.want, 2));
    }
}

fn fadeMoves(win: *Window, f: *tab_area.Frame, content: u32, surface: u32) ![faded_parts.len]bool {
    const frame = try test_rig.firstFrame(win.window);
    defer frame.deinit();
    var out: [faded_parts.len]bool = undefined;
    for (try fadedParts(win, f, frame, content, surface), &out) |part, *moving| moving.* = !test_rig.within(part.got, part.want, 1);
    return out;
}

fn reducedMotion(setting: c.GtkReducedMotion) void {
    c.g_object_set(c.gtk_settings_get_default(), "gtk-interface-reduced-motion", setting, @as(?*anyopaque, null));
}

test "Pane Style Compact sets panes edge to edge over a 1 px line on the right pane's first column with a 6 px grip, the sidebar's rows where Comfortable has them, the highlight takes its colour and strength from config.toml, and Animation Style sets how long the revealers, the drop zone, a row's end marks, the status page, a pane's dimming and its buttons take, none under Off, the dimming mixing an inactive pane's edge, header and background toward the window's colour by Surface opacity, and its text, emoji and pictures over them by Content opacity, moving too when either is changed on screen, with the toolkit's animations off or, from the moment it is asked for, under reduced motion, the drop zone then jumping and a tab switch staying instant" {
    var buf: [1024]u8 = undefined;
    const rig = try Rig.open(try themedConfig(&buf, "[panes]\nstyle = \"compact\"\nhighlight = true\nhighlight-color = \"text\"\nhighlight-opacity = 40\n[appearance]\nanimation = \"natural\"\n"));
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    const left = win.tabs.frames.get(first.pane.block).?;
    const right = win.tabs.frames.get(shownWindow(rig).?.focused_block_id.?).?;
    try testing.expect(left != right and win.tabs.gap() == 0);
    // The panes meet, the grip is 6 px over their edge and its line 1 px.
    const Meets = struct {
        left: *tab_area.Frame,
        right: *tab_area.Frame,
        fn reached(s: @This()) bool {
            const area = s.left.area;
            const handle = area.handles.items[0].widget;
            var l: c.graphene_rect_t = undefined;
            var r: c.graphene_rect_t = undefined;
            var grip: c.graphene_rect_t = undefined;
            if (c.gtk_widget_compute_bounds(s.left.root, area.overlay, &l) == 0 or c.gtk_widget_compute_bounds(s.right.root, area.overlay, &r) == 0 or c.gtk_widget_compute_bounds(handle, area.overlay, &grip) == 0) return false;
            return @abs(l.origin.x + l.size.width - r.origin.x) <= 1 and @abs(grip.size.width - 6) <= 0.5 and @abs(grip.origin.x + 3 - r.origin.x) <= 1;
        }
    };
    try test_pointer.spinUntil(Meets{ .left = left, .right = right }, Meets.reached);
    const edge = try test_rig.boundsIn(win.sidebar.edge, win.window);
    try testing.expectEqual(@as(f32, @floatFromInt(win.sidebar.width() - 3)), edge.origin.x);
    try testing.expectEqual(@as(f32, 6), edge.size.width);
    const edge_line = try test_rig.boundsIn(c.gtk_widget_get_first_child(win.sidebar.edge).?, win.window);
    try testing.expectEqual(@as(f32, @floatFromInt(win.sidebar.width())), edge_line.origin.x);
    try expectOneLine(win, left);
    const line = c.gtk_widget_get_first_child(win.tabs.handles.items[0].widget).?;
    try testing.expectEqual(@as(c_int, 1), c.gtk_widget_get_width(line));
    const line_at = try test_rig.boundsIn(line, win.window);
    const right_at = try test_rig.boundsIn(right.root, win.window);
    try testing.expectEqual(right_at.origin.x, line_at.origin.x);
    const compact_rows = try rowsTop(win);
    const surface = try edgeOf(left, true);
    try waitEdge(right, surface, win.theme.foreground, 40);
    c.gtk_widget_set_state_flags(win.window, c.GTK_STATE_FLAG_BACKDROP, 0);
    try waitEdge(right, surface, win.theme.foreground, 20);
    c.gtk_widget_unset_state_flags(win.window, c.GTK_STATE_FLAG_BACKDROP);
    try rig.apply(try themedConfig(&buf, "[panes]\nstyle = \"compact\"\n[appearance]\ntint = false\n"));
    try waitEdge(left, win.chrome().chromePalette().sidebar, 0, 0);
    try rig.apply(try themedConfig(&buf, "[panes]\nhighlight = true\nhighlight-color = \"12\"\n"));
    try testing.expect(win.tabs.gap() == tab_area.comfortable_gap);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(compact_rows, try rowsTop(win));
    try waitEdge(right, surface, win.theme.palette[12], 100);
    for ([_]*tab_area.Frame{ left, right }) |f| try rig.probe(f.term.?, "alt-image");
    for ([_]struct { content: u8, surface: u8, tint: bool = true, behind: bool = false, fades_behind: bool = true }{
        .{ .content = 100, .surface = 100 },
        .{ .content = 50, .surface = 100 },
        .{ .content = 100, .surface = 0 },
        .{ .content = 70, .surface = 50, .tint = false },
        .{ .content = 50, .surface = 0, .tint = false, .behind = true },
        .{ .content = 50, .surface = 0, .tint = false, .behind = true, .fades_behind = false },
    }) |row| {
        errdefer std.debug.print("{any}\n", .{row});
        var rest_buf: [256]u8 = undefined;
        const rest = try std.fmt.bufPrint(&rest_buf, "[panes]\ninactive-content-opacity = {d}\ninactive-surface-opacity = {d}\nfade-inactive-window = {}\n[appearance]\ntint = {}\n[cursor]\nblink = \"off\"\n", .{ row.content, row.surface, row.fades_behind, row.tint });
        try rig.apply(try themedConfig(&buf, rest));
        if (row.behind) c.gtk_widget_set_state_flags(win.window, c.GTK_STATE_FLAG_BACKDROP, 0);
        defer c.gtk_widget_unset_state_flags(win.window, c.GTK_STATE_FLAG_BACKDROP);
        try test_rig.framesRest(win);
        try expectFaded(win, left, row.content, row.surface);
        if (row.behind and row.fades_behind) try expectFaded(win, right, row.content, row.surface) else try expectFaded(win, right, 100, 100);
        try testing.expectEqual(row.behind and row.fades_behind, try buttonsShown(right) < 200);
        try testing.expect(try buttonsShown(right) > 0);
        try testing.expectEqual(@as(u8, 0), try buttonsShown(left));
    }
    try rig.apply(try themedConfig(&buf, "[panes]\nhighlight = true\nhighlight-color = \"12\"\n"));
    // Animations off in the toolkit: every duration is none, whatever the setting.
    try testing.expectEqual(@as([6]c_uint, @splat(0)), durations(win, right));
    test_rig.animations(true);
    defer test_rig.animations(false);
    const natural = "[appearance]\nanimation = \"natural\"\n";
    const off = "[appearance]\nanimation = \"off\"\n";
    try rig.apply(try themedConfig(&buf, natural));
    try testing.expectEqual(@as([6]c_uint, @splat(300)), durations(win, right));
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try testing.expect(try zoneEases(rig, pointer, left, right));
    try rig.apply(try themedConfig(&buf, ""));
    try testing.expectEqual(@as([6]c_uint, @splat(150)), durations(win, right));
    try rig.apply(try themedConfig(&buf, off));
    try testing.expectEqual(@as([6]c_uint, @splat(0)), durations(win, right));
    try testing.expect(!try zoneEases(rig, pointer, left, right));
    try rig.apply(try themedConfig(&buf, natural));
    reducedMotion(c.GTK_REDUCED_MOTION_REDUCE);
    defer reducedMotion(c.GTK_REDUCED_MOTION_NO_PREFERENCE);
    try testing.expectEqual(@as([6]c_uint, @splat(0)), durations(win, right));
    reducedMotion(c.GTK_REDUCED_MOTION_NO_PREFERENCE);
    try testing.expectEqual(@as([6]c_uint, @splat(300)), durations(win, right));

    const lit = "[panes]\nhighlight = true\nhighlight-color = \"text\"\n";
    const faint = "inactive-content-opacity = 50\ninactive-surface-opacity = 0\n";
    const plain = "tint = false\n[cursor]\nblink = \"off\"\n";
    for ([_]bool{ true, false }) |moving| {
        errdefer std.debug.print("focus with motion {}\n", .{moving});
        const speed: []const u8 = if (moving) natural else off;
        var rest_buf: [512]u8 = undefined;
        try rig.apply(try themedConfig(&buf, try std.fmt.bufPrint(&rest_buf, lit ++ faint ++ "{s}" ++ plain, .{speed})));
        try test_rig.framesRest(win);
        win.run(.{ .action = .focus_left });
        try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = left.block }, FocusedFrame.reached);
        try testing.expectEqual(moving, try titleFades(left));
        try testing.expectEqual(moving, try buttonsFade(left));
        try test_rig.framesRest(win);
        win.run(.{ .action = .focus_right });
        try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = right.block }, FocusedFrame.reached);
        try testing.expectEqual(@as([faded_parts.len]bool, @splat(moving)), try fadeMoves(win, left, 50, 0));
        try test_rig.framesRest(win);
        try rig.apply(try themedConfig(&buf, try std.fmt.bufPrint(&rest_buf, lit ++ "inactive-content-opacity = 100\ninactive-surface-opacity = 100\n{s}" ++ plain, .{speed})));
        try testing.expectEqual(@as([faded_parts.len]bool, @splat(moving)), try fadeMoves(win, left, 100, 100));
    }
    try test_rig.framesRest(win);

    try rig.apply(try themedConfig(&buf, natural));
    const session = win.place.session.?;
    const split_tab = shownWindow(rig).?.window_id.?;
    const kept = right.block;
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = kept }, FocusedFrame.gone);
    try selectTab(rig, session, split_tab);
    try test_pointer.spinUntil(FocusedFrame{ .win = win, .block = kept }, FocusedFrame.reached);
    try testing.expect(!try titleFades(win.tabs.frames.get(kept).?));
}

fn zoneEases(rig: *Rig, pointer: test_pointer.Pointer, held: *tab_area.Frame, onto: *tab_area.Frame) !bool {
    const win = rig.win.?;
    try waitPaneDrawn(rig, held.block);
    try pointer.hover(held.header.handle);
    try pointer.press();
    _ = try aimAt(rig, pointer, onto.block, .right);
    const r = try paneRect(rig, onto.block);
    try pointer.moveTo(win.tabs.overlay, r.origin.x + r.size.width / 2, r.origin.y + r.size.height * 0.9);
    const Down = struct {
        fn reached(w: *Window) bool {
            const over = (w.tabs.carrying orelse return false).over orelse return false;
            return over.side == .down;
        }
    };
    try test_pointer.spinUntil(win, Down.reached);
    const eases = !std.meta.eql(win.tabs.zoneDrawn().?, win.tabs.carrying.?.over.?.zone);
    _ = try aimAt(rig, pointer, onto.block, .down);
    try pointer.moveTo(win.sidebar.list, 60, 200);
    try test_pointer.spinUntil(Zone{ .win = win }, Zone.reached);
    try pointer.release();
    try test_pointer.spinUntil(win, dropped);
    return eases;
}

fn dropped(win: *Window) bool {
    return win.tabs.carrying == null;
}

const Slide = struct {
    win: *Window,
    past: f64 = 0,

    fn begun(s: Slide) bool {
        return s.win.tabs.sliding() and c.adw_animation_get_value(s.win.tabs.slide) >= s.past;
    }

    fn over(s: Slide) bool {
        return !s.win.tabs.sliding();
    }

    fn lengthen(win: *Window) void {
        c.adw_timed_animation_set_duration(@ptrCast(win.tabs.slide), 3000);
    }

    fn hold(win: *Window, past: f64) !void {
        try test_pointer.spinUntil(Slide{ .win = win, .past = past }, begun);
        c.adw_animation_pause(win.tabs.slide);
        try test_rig.framesRest(win);
    }

    fn finish(win: *Window) !void {
        try test_pointer.spinUntil(Slide{ .win = win }, begun);
        c.adw_animation_skip(win.tabs.slide);
    }
};

pub const Panes = struct {
    win: *Window,
    n: usize,
    pub fn shown(s: Panes) bool {
        return s.win.tabs.frames.count() == s.n;
    }
};

const Width = struct {
    of: *c.GtkWidget,
    not: c_int,
    fn changed(s: Width) bool {
        return c.gtk_widget_get_width(s.of) != s.not;
    }
};

fn rootAt(f: *tab_area.Frame) ![4]i32 {
    return boxOf(try test_rig.boundsIn(f.root, f.area.overlay));
}

fn frameWhereMeet(f: *tab_area.Frame, other: *tab_area.Frame) !*tab_area.Frame {
    const both = layout.inside(try rootAt(f), try rootAt(other));
    var at = c.gtk_widget_pick(f.area.overlay, @floatFromInt(both[0] + @divTrunc(both[2], 2)), @floatFromInt(both[1] + @divTrunc(both[3], 2)), c.GTK_PICK_DEFAULT);
    while (at) |widget| : (at = c.gtk_widget_get_parent(widget)) {
        for (f.area.frames.values()) |held| if (held.root == widget) return held;
    }
    return error.TestNoFrame;
}

fn pictured(win: *Window) ![4]i32 {
    const picture = c.gtk_picture_get_paintable(@ptrCast(win.tabs.gone)) orelse return error.TestNoPicture;
    const snapshot = c.gtk_snapshot_new().?;
    c.gdk_paintable_snapshot(picture, @ptrCast(snapshot), @floatFromInt(c.gdk_paintable_get_intrinsic_width(picture)), @floatFromInt(c.gdk_paintable_get_intrinsic_height(picture)));
    const node = c.gtk_snapshot_free_to_node(snapshot) orelse return error.TestNoPicture;
    defer c.gsk_render_node_unref(node);
    var bounds: c.graphene_rect_t = undefined;
    c.gsk_render_node_get_bounds(node, &bounds);
    return boxOf(bounds);
}

fn pressLatched(term: *TerminalWidget) bool {
    return term.latched != null;
}

fn pressEnded(term: *TerminalWidget) bool {
    return term.latched == null;
}

fn carryBegun(win: *Window) bool {
    return win.tabs.carrying != null;
}

fn differing(was: Pixels, now: Pixels, part: [4]i32) usize {
    var n: usize = 0;
    for (@intCast(part[1])..@intCast(part[1] + part[3])) |y| {
        for (@intCast(part[0])..@intCast(part[0] + part[2])) |x| n += @intFromBool(was.at(x, y) != now.at(x, y));
    }
    return n;
}

fn withinCorners(r: [4]i32) [4]i32 {
    const corner = 16;
    return .{ r[0] + corner, r[1] + corner, r[2] - 2 * corner, r[3] - 2 * corner };
}

test "a tab's panes slide to their new places when it splits, zooms, closes a pane or another client moves one: each program is told its new size once, at the start; a pane that is gone keeps its picture until the slide ends, two while the window is seen and only the last while it isn't; the keys go to the new pane from the first frame and a press to the pane drawn there; a click with the pointer still selects, drags and carries nothing; a pane whose drop rex refuses is taken at once; a second change starts from what is drawn; Natural passes its place and is there in 300 ms; at rest nothing draws; and a divider's drag, a window's resize, the sidebar, a move to a new tab, Animation Style off and reduced motion slide nothing" {
    var buf: [1200]u8 = undefined;
    const still = "[cursor]\nblink = \"off\"\n";
    const rig = try Rig.open(try themedConfig(&buf, still));
    defer rig.close();
    test_rig.animations(true);
    defer test_rig.animations(false);
    const win = rig.win.?;
    const session = (try rig.newSession()).pane.session;
    const first = shownWindow(rig).?.focused_block_id.?;
    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX"));
    defer other.close();
    try other.call("session.attach", .{ .session_id = session });
    Slide.lengthen(win);

    const Change = enum { split, zoom, unzoom, swap, close };
    const Row = struct { change: Change, asks: usize, leaves: bool = false };
    var second = first;
    for ([_]Row{
        .{ .change = .split, .asks = 2 },
        .{ .change = .zoom, .asks = 1, .leaves = true },
        .{ .change = .unzoom, .asks = 2 },
        .{ .change = .swap, .asks = 0 },
        .{ .change = .close, .asks = 1, .leaves = true },
    }) |row| {
        errdefer std.debug.print("change {t}\n", .{row.change});
        try test_rig.framesRest(win);
        const before = try Pixels.read(win.tabs.overlay);
        defer before.deinit();
        const leaves_from = if (row.leaves) try rootAt(win.tabs.frames.get(if (row.change == .close) second else first).?) else null;
        const from = rig.store.now();
        switch (row.change) {
            .split => win.run(.{ .action = .split_right }),
            .zoom, .unzoom => win.run(.{ .action = .zoom }),
            .swap => try other.call("session.swap_blocks", .{ .session_id = session, .block_id = first, .other_block_id = second }),
            .close => win.run(.{ .action = .close }),
        }
        try Slide.hold(win, 0.3);
        if (row.change == .split) second = shownWindow(rig).?.focused_block_id.?;
        const f = win.tabs.frames.get(if (row.change == .split or row.change == .close) first else second).?;
        const goal = win.tabs.goal(f);
        const on_its_way = try rootAt(f);
        try testing.expect(layout.displaced(on_its_way, goal));
        const content = [2]c_int{ c.gtk_widget_get_width(f.body), c.gtk_widget_get_height(f.body) };
        try test_pointer.spinUntil(Sent{ .h = rig.host(), .method = "com.superlogical.terminal.resize", .since = from, .n = row.asks }, Sent.reached);
        try testing.expectEqual(row.leaves, c.gtk_widget_get_visible(win.tabs.gone) != 0);
        if (leaves_from) |was_at| {
            const picture = try Pixels.read(win.tabs.gone);
            defer picture.deinit();
            try testing.expectEqual(@as(usize, 0), differing(before, picture, withinCorners(was_at)));
        }
        const halfway = try Pixels.read(win.tabs.overlay);
        defer halfway.deinit();
        var name_buf: [64]u8 = undefined;
        try halfway.capture(try std.fmt.bufPrint(&name_buf, "slide-{t}.png", .{row.change}));
        c.adw_animation_skip(win.tabs.slide);
        try test_rig.framesRest(win);
        try testing.expectEqual(goal, try rootAt(f));
        try testing.expectEqual(content, [2]c_int{ c.gtk_widget_get_width(f.body), c.gtk_widget_get_height(f.body) });
        try testing.expectEqual(row.asks, rig.sent("com.superlogical.terminal.resize", from));
        try testing.expect(c.gtk_widget_get_visible(win.tabs.gone) == 0);
        try testing.expect(c.gtk_picture_get_paintable(@ptrCast(win.tabs.gone)) == null);
    }

    for ([_]bool{ true, false }) |seen| {
        errdefer std.debug.print("two panes closed, the window seen {}\n", .{seen});
        win.run(.{ .action = .split_right });
        try Slide.finish(win);
        const upper = shownWindow(rig).?.focused_block_id.?;
        win.run(.{ .action = .split_down });
        try Slide.finish(win);
        const lower = shownWindow(rig).?.focused_block_id.?;
        try test_rig.framesRest(win);
        const upper_at = try rootAt(win.tabs.frames.get(upper).?);
        if (!seen) {
            try test_pointer.leaveWorkspace(true);
            try test_rig.framesRest(win);
        }
        _ = rig.host().callWith("block.close", .{ .session_id = session, .block_id = lower }, .none);
        if (seen) try Slide.hold(win, 0.3) else try test_pointer.spinUntil(Panes{ .win = win, .n = 2 }, Panes.shown);
        const column = win.tabs.goal(win.tabs.frames.get(upper).?);
        _ = rig.host().callWith("block.close", .{ .session_id = session, .block_id = upper }, .none);
        try test_pointer.spinUntil(Panes{ .win = win, .n = 1 }, Panes.shown);
        try testing.expect(!layout.displaced(if (seen) column else upper_at, try pictured(win)));
        try testing.expect(win.tabs.sliding());
        if (!seen) try test_pointer.leaveWorkspace(false);
        try Slide.finish(win);
        try test_rig.framesRest(win);
    }

    win.run(.{ .action = .split_right });
    try Slide.finish(win);
    const closing = shownWindow(rig).?.focused_block_id.?;
    try other.call("session.own_block", .{ .session_id = session, .block_ids = &[_]api.BlockId{first}, .mode = "take" });
    try waitView(rig, Is.ownedBy, .{ .block = first, .client = other.host().client_id.? });
    _ = rig.host().callWith("block.close", .{ .session_id = session, .block_id = closing }, .none);
    win.tabs.calls.drop(win.tabs.calls.ctx, first, closing, .middle);
    try test_pointer.spinUntil(Owns{ .h = rig.host(), .s = session, .b = first }, Owns.reached);
    try testing.expect(win.dropped == null);
    try Slide.finish(win);
    try test_rig.framesRest(win);

    win.run(.{ .action = .split_right });
    try Slide.hold(win, 0.3);
    const newest = shownWindow(rig).?.focused_block_id.?;
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = session, .block = newest, .fit = true } });
    const left = win.tabs.frames.get(first).?;
    const right = win.tabs.frames.get(newest).?;
    try testing.expectEqual(right.term.?.area, c.gtk_window_get_focus(@ptrCast(win.window)).?);
    const held = try rootAt(left);
    const over_both = held[0] + held[2] - 40;
    try testing.expect(over_both > win.tabs.goal(right)[0]);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try pointer.moveTo(win.tabs.overlay, @floatFromInt(over_both), 200);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = left.root, .flag = c.GTK_STATE_FLAG_PRELIGHT }, test_pointer.Flag.reached);
    try pointer.press();
    try pointer.release();
    try waitView(rig, Is.focused, first);
    try test_rig.framesRest(win);
    try testing.expectEqual(held, try rootAt(left));
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(Slide{ .win = win }, Slide.begun);
    try testing.expectEqual(held, left.travel.from.?);
    try Slide.finish(win);
    win.run(.{ .action = .zoom });
    try Slide.finish(win);

    const term = left.term.?;
    const swapped = .{ .session_id = session, .block_id = first, .other_block_id = newest };
    const primary = c.gdk_display_get_primary_clipboard(c.gtk_widget_get_display(term.area)).?;
    c.gdk_clipboard_set_text(primary, "before");
    rig.write(term, "seq 1 200; echo d''one\r");
    try waitScreen(term, "done");
    for ([_]bool{ false, true }) |takes_mouse| {
        errdefer std.debug.print("a click on a sliding pane, its program taking the mouse {}\n", .{takes_mouse});
        if (takes_mouse) try rig.probe(term, "track");
        try test_rig.framesRest(win);
        try other.call("session.swap_blocks", swapped);
        try Slide.hold(win, 0.3);
        try pointAtCell(pointer, term, 2, 3);
        try pointer.press();
        try test_pointer.spinUntil(term, pressLatched);
        c.adw_animation_skip(win.tabs.slide);
        try test_rig.framesRest(win);
        try pointer.release();
        try test_pointer.spinUntil(term, pressEnded);
        if (takes_mouse) {
            try waitScreen(term, "\\x1b[<0;3;4m");
            try testing.expectEqual(@as(usize, 0), count(term, "\\x1b[<32;"));
            continue;
        }
        try test_rig.framesRest(win);
        try testing.expect(selectionOf(term) == null);
        var text: [16]u8 = undefined;
        try testing.expectEqualStrings("before", localText(primary, &text));
    }
    rig.write(term, "q");

    try other.call("session.swap_blocks", swapped);
    try Slide.hold(win, 0.3);
    const mover = left.header.handle;
    try pointer.moveTo(mover, 4, 4);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = mover, .flag = c.GTK_STATE_FLAG_PRELIGHT }, test_pointer.Flag.reached);
    const clicked = rig.store.now();
    try pointer.press();
    try test_pointer.spinUntil(win, carryBegun);
    c.adw_animation_skip(win.tabs.slide);
    try test_rig.framesRest(win);
    try testing.expect(!win.tabs.carrying.?.claimed);
    try pointer.release();
    try test_pointer.spinUntil(win, dropped);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.swap_blocks", clicked) + rig.sent("session.move_block", clicked));
    try other.call("session.swap_blocks", swapped);
    try Slide.finish(win);

    const overlay_width = c.gtk_widget_get_width(win.tabs.overlay);
    try holdDivider(rig, pointer, 0);
    try dragTo(rig, pointer, 0.25);
    try pointer.release();
    try Splits.wait(rig, 2, &.{0.25});
    try testing.expect(!win.tabs.sliding());
    c.gtk_window_set_default_size(@ptrCast(win.window), c.gtk_widget_get_width(win.window) - 100, c.gtk_widget_get_height(win.window));
    try test_pointer.spinUntil(Width{ .of = win.tabs.overlay, .not = overlay_width }, Width.changed);
    win.refresh();
    try testing.expect(!win.tabs.sliding());
    const narrower = c.gtk_widget_get_width(win.tabs.overlay);
    win.toggleSidebar();
    try test_pointer.spinUntil(Width{ .of = win.tabs.overlay, .not = narrower }, Width.changed);
    win.refresh();
    try testing.expect(!win.tabs.sliding());
    win.run(.{ .action = .balance });
    try Slide.hold(win, 0.3);
    const beside = try rootAt(win.tabs.frames.get(first).?);
    const line = try test_rig.boundsIn(win.tabs.handles.items[0].widget, win.tabs.overlay);
    try testing.expect(layout.displaced(beside, win.tabs.goal(win.tabs.frames.get(first).?)));
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(beside[0] + beside[2] + tab_area.comfortable_gap / 2)), line.origin.x + line.size.width / 2, 1);
    c.adw_animation_skip(win.tabs.slide);
    win.run(.{ .action = .move_to_new_tab });
    try waitView(rig, Is.alone, first);
    try testing.expect(!win.tabs.sliding());

    try rig.apply(try themedConfig(&buf, still ++ "[appearance]\nanimation = \"natural\"\n"));
    const spring: *c.AdwSpringAnimation = @ptrCast(win.tabs.slide);
    try testing.expectApproxEqAbs(@as(f64, 300), @as(f64, @floatFromInt(c.adw_spring_animation_get_estimated_duration(spring))), 5);
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(Slide{ .win = win }, Slide.begun);
    try test_pointer.spinUntil(Slide{ .win = win }, Slide.over);
    try test_rig.framesRest(win);
    const settled = win.tabs.frames.get(first).?;
    try testing.expectEqual(win.tabs.goal(settled), try rootAt(settled));
    const natural = c.adw_spring_animation_get_spring_params(spring);
    const slower = c.adw_spring_params_new(c.adw_spring_params_get_damping_ratio(natural), 1, c.adw_spring_params_get_stiffness(natural) / 100).?;
    defer c.adw_spring_params_unref(slower);
    c.adw_spring_animation_set_spring_params(spring, slower);
    win.run(.{ .action = .zoom });
    try Slide.hold(win, 1.005);
    const zoomed = win.tabs.frames.values()[0];
    try testing.expectEqual(win.tabs.goal(zoomed), try rootAt(zoomed));
    c.adw_animation_skip(win.tabs.slide);
    win.run(.{ .action = .zoom });
    try Slide.finish(win);

    reducedMotion(c.GTK_REDUCED_MOTION_REDUCE);
    defer reducedMotion(c.GTK_REDUCED_MOTION_NO_PREFERENCE);
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(Panes{ .win = win, .n = 1 }, Panes.shown);
    try testing.expect(!win.tabs.sliding());
    reducedMotion(c.GTK_REDUCED_MOTION_NO_PREFERENCE);
    try rig.apply(try themedConfig(&buf, still ++ "[appearance]\nanimation = \"off\"\n"));
    win.run(.{ .action = .zoom });
    try test_pointer.spinUntil(Panes{ .win = win, .n = 2 }, Panes.shown);
    try testing.expect(!win.tabs.sliding());
}

test "the sidebar fades, so a toggle reflows each pane once with Preserve Width on or a tiled window, none with it off where the window resizes, the toolkit's animations on or off; a show reversing a fading hide moves nothing, a window opened with the sidebar hidden stays as wide, and hidden it leaves no bar" {
    var buf: [1024]u8 = undefined;
    Rig.removePrefs();
    defer Rig.removePrefs();
    const rig = try Rig.open(try themedConfig(&buf, "[appearance]\nanimation = \"natural\"\n"));
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    try nextFrame(first);
    defer test_rig.animations(false);
    // The sidebar fades, as in Rex.app. Each row acts under Natural, with the toolkit's
    // animations on unless it says off, and, once the fade has
    // ended and the panes have drawn, counts their reflows (two panes) and
    // the window's change of width: with Preserve Width on, one each, at the
    // end of a hide and the start of a show; off, none, as the window gives
    // and takes the sidebar's width, unless sway tiles it; a show reversing
    // a fading hide moves nothing; a window opened on prefs.json with the
    // sidebar hidden stays as wide. Hidden, the sidebar never leaves a bar.
    const Sidebar = struct {
        win: *Window,
        want: bool,
        fn faded(s: @This()) bool {
            const revealer: *c.GtkRevealer = @ptrCast(s.win.revealer);
            return (c.gtk_revealer_get_reveal_child(revealer) != 0) == s.want and (c.gtk_revealer_get_child_revealed(revealer) != 0) == s.want;
        }
        fn tiled(s: @This()) bool {
            const toplevel = c.gtk_native_get_surface(@ptrCast(s.win.window)) orelse return false;
            const tiles = c.GDK_TOPLEVEL_STATE_TILED | c.GDK_TOPLEVEL_STATE_LEFT_TILED | c.GDK_TOPLEVEL_STATE_RIGHT_TILED;
            return (c.gdk_toplevel_get_state(@ptrCast(toplevel)) & tiles != 0) == s.want;
        }
    };
    const Act = enum { hide, show, reverse, reopen };
    const Row = struct { keep: bool = true, tiled: bool = false, animated: bool = true, act: Act, reflows: ?usize = 2, width: c_int = 0 };
    const by: c_int = win.sidebar.width();
    const rows = [_]Row{
        .{ .act = .hide },
        .{ .act = .show },
        .{ .keep = false, .act = .hide, .reflows = 0, .width = -by },
        .{ .keep = false, .act = .show, .reflows = 0, .width = by },
        .{ .keep = false, .act = .reverse, .reflows = 0 },
        .{ .keep = false, .animated = false, .act = .hide, .reflows = 0, .width = -by },
        .{ .keep = false, .animated = false, .act = .show, .reflows = 0, .width = by },
        .{ .keep = false, .tiled = true, .act = .hide },
        .{ .keep = false, .tiled = true, .act = .show },
        .{ .act = .hide },
        .{ .keep = false, .act = .reopen, .reflows = null },
    };
    const natural = "[appearance]\nanimation = \"natural\"\n";
    var on = rig;
    defer if (on != rig) on.close();
    var tiled = false;
    for (rows, 0..) |row, i| {
        errdefer std.debug.print("sidebar row {d}: {any}\n", .{ i, row });
        if (row.tiled != tiled) {
            try test_pointer.tile(row.tiled);
            try test_pointer.spinUntil(Sidebar{ .win = on.win.?, .want = row.tiled }, Sidebar.tiled);
            tiled = row.tiled;
        }
        test_rig.animations(row.animated);
        const config = try themedConfig(&buf, if (row.keep) natural else natural ++ "[sidebar]\npreserve-width = false\n");
        const before = c.gtk_widget_get_width(on.win.?.window);
        const from = on.store.now();
        if (row.act == .reopen) {
            on.close();
            on = try Rig.openWith(config, .{ .keep_sessions = true });
            try test_pointer.spinUntil(on.win.?.stack, test_rig.laid);
        } else {
            try on.apply(config);
            try testing.expectEqual(row.act != .show, on.win.?.choices.sidebar);
            on.win.?.toggleSidebar();
            if (row.act == .reverse) {
                try testing.expect(c.gtk_revealer_get_child_revealed(@ptrCast(on.win.?.revealer)) != 0);
                on.win.?.toggleSidebar();
            }
            try test_pointer.spinUntil(Sidebar{ .win = on.win.?, .want = on.win.?.choices.sidebar }, Sidebar.faded);
            try nextFrame(first);
        }
        const w = on.win.?;
        if (!w.choices.sidebar) try testing.expectEqual(c.gtk_widget_get_width(w.window), c.gtk_widget_get_width(w.stack));
        if (row.reflows) |n| try testing.expectEqual(n, on.sent("com.superlogical.terminal.resize", from));
        try testing.expectEqual(before + row.width, c.gtk_widget_get_width(w.window));
    }
}

fn countMotion(_: *c.GtkEventControllerMotion, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
    const motions: *usize = @ptrCast(@alignCast(data));
    motions.* += 1;
}

fn anyMotion(motions: *usize) bool {
    return motions.* > 0;
}

test "Focus Follows Mouse focuses the pane the pointer moves over with one focus_block until rex's view has it, takes none of its blocks, leaves the focus where it is until it is on, and where a pane slides under a pointer that is still" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    win.run(.{ .action = .split_right });
    try Splits.wait(rig, 2, &.{0.5});
    const second = shownWindow(rig).?.focused_block_id.?;
    const left = win.tabs.frames.get(first.pane.block).?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const over = c.gtk_event_controller_motion_new().?;
    c.gtk_widget_add_controller(left.root, over);
    const off = rig.store.now();
    try glide(pointer, left.root, over, 100, 100);
    try glide(pointer, left.root, over, 120, 120);
    try testing.expect(Is.focused(second, shownWindow(rig).?) and rig.sent("session.focus_block", off) == 0);
    // On: the next motion over it focuses it, with one focus_block however
    // many motions come before rex's view has it (GTK adds one after a
    // frame), and no take.
    try rig.apply("[panes]\nfocus-follows-mouse = true\n");
    const on = rig.store.now();
    try pointer.moveTo(left.root, 140, 140);
    try waitView(rig, Is.focused, first.pane.block);
    try testing.expect(rig.sent("session.focus_block", off) == 1 and rig.sent("session.own_block", on) == 0);
    // Once rex's view has it, motion asks again: the focus moved away
    // comes back with the pointer's next motion over the pane.
    const away = rig.store.now();
    _ = rig.host().callWith("session.focus_block", .{ .session_id = first.pane.session, .block_id = second }, .none);
    try waitView(rig, Is.focused, second);
    try pointer.moveTo(left.root, 160, 160);
    try waitView(rig, Is.focused, first.pane.block);
    try testing.expect(rig.sent("session.focus_block", away) == 2 and rig.sent("session.own_block", away) == 0);

    test_rig.animations(true);
    defer test_rig.animations(false);
    const under = win.tabs.frames.get(second).?;
    var motions: usize = 0;
    const heard = c.gtk_event_controller_motion_new().?;
    _ = c.g_signal_connect_data(heard, "motion", @ptrCast(&countMotion), &motions, null, 0);
    c.gtk_widget_add_controller(under.root, heard);
    const crossed = rig.store.now();
    _ = rig.host().callWith("session.swap_blocks", .{ .session_id = first.pane.session, .block_id = first.pane.block, .other_block_id = second }, .none);
    try test_pointer.spinUntil(Slide{ .win = win }, Slide.begun);
    try test_pointer.spinUntil(Slide{ .win = win }, Slide.over);
    motions = 0;
    try test_pointer.spinUntil(&motions, anyMotion);
    try testing.expectEqual(@as(usize, 0), rig.sent("session.focus_block", crossed));
    try pointer.moveTo(under.root, 170, 170);
    try waitView(rig, Is.focused, second);
    try testing.expectEqual(@as(usize, 1), rig.sent("session.focus_block", crossed));
}
