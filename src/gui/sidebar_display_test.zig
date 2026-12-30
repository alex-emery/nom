//! The sidebar's window tests, on the headless display's private compositor.
//! The rows' columns line up across every kind and state, in the tabs list
//! and in Activity, a title runs on into an end that shows nothing, each
//! row's lines sit in its middle, each dot has its state's colour and the
//! working mark pulses.
const std = @import("std");
const os = @import("../os.zig");
const c = @import("gobject.zig").c;
const g = @import("gobject.zig");
const rows = @import("../desk/rows.zig");
const api = @import("../rex/api.zig");
const actions = @import("../desk/actions.zig");
const config = @import("../desk/config.zig");
const prompts = @import("../desk/prompts.zig");
const display_guard = @import("test_display_guard.zig");
const test_pointer = @import("test_pointer.zig");
const test_keyboard = @import("test_keyboard.zig");
const Window = @import("window.zig").Window;
const Save = @import("save.zig").Save;
const fixture = @import("../desk/fixture.zig");
const sidebar = @import("sidebar.zig");
const Sidebar = sidebar.Sidebar;
const Style = @import("style.zig").Style;
const theme = @import("../desk/theme.zig");
const test_rig = @import("test_rig.zig");
const colourOf = @import("toast_display_test.zig").colourOf;
const mixed = @import("pane_display_test.zig").mixed;
const rowAt = @import("transfer_display_test.zig").rowAt;
const modifiers_mod = @import("modifiers.zig");
const hover = @import("../desk/hover.zig");
const popover = @import("popover.zig");
const popover_test = @import("popover_test.zig");
const marquee = @import("../desk/marquee.zig");
const stats_overlay = @import("stats_overlay.zig");

const testing = std.testing;

fn emitted(_: *anyopaque, _: sidebar.Event) bool {
    return false;
}
fn chordNone(_: *anyopaque, _: actions.Action, _: []u8) []const u8 {
    return "";
}

fn hostLead(mark: rows.Mark, icon: [:0]const u8) rows.Lead {
    return .{ .host = .{ .mark = mark, .icon = icon } };
}

fn spinnerOf(side: *Sidebar, row: usize) *c.GtkWidget {
    return side.cells.get(literal[row].key).?.lead.?.spinner.?;
}

fn iconOf(lead: *c.GtkWidget) []const u8 {
    const image: *c.GtkImage = @ptrCast(c.gtk_overlay_get_child(@ptrCast(lead)).?);
    const name = c.gtk_image_get_icon_name(image);
    return if (name == null) "" else std.mem.span(name);
}

const literal = [_]rows.Row{
    .{ .key = fixture.rowKey(.host, 1), .lead = hostLead(.icon, "nom-host-laptop-symbolic"), .title = "box", .menu = .host, .fold = .open },
    .{ .key = fixture.rowKey(.session, 2), .title = "work", .shown = true, .fold = .open, .add = true },
    .{ .key = fixture.rowKey(.tab, 3), .lead = .{ .icons = .{ .names = .{ fixture.shell_icon, "nom-program-editor-symbolic", "" }, .n = 2 } }, .title = "editor", .ordinal = 1 },
    .{ .key = fixture.rowKey(.tab, 4), .lead = .one(fixture.shell_icon), .title = "a tab title long enough that the sidebar has to cut it", .ordinal = 2 },
    .{ .key = fixture.rowKey(.tab, 5), .lead = .{ .icons = .{ .names = .{ fixture.shell_icon, fixture.shell_icon, fixture.shell_icon }, .n = 3, .pie = 40 } }, .title = "cargo", .rest = .working, .ordinal = 3 },
    .{ .key = fixture.rowKey(.tab, 6), .lead = .{ .icons = .{ .names = .{ "nom-program-claude-symbolic", "", "" }, .tile = .{ .agent, .plain, .plain } } }, .title = "claude", .dot = .blocked, .chip = .{ .msg = turning_message }, .ordinal = 4, .hops = true },
    .{ .key = fixture.rowKey(.tab, 7), .lead = .{ .icons = .{ .names = .{ fixture.shell_icon, "nom-program-editor-symbolic", "nom-program-remote-symbolic" }, .tile = .{ .accent, .editor, .grey }, .n = 3 } }, .title = "zsh", .dim = "~/src", .shown = true, .ordinal = 5 },
    .{ .key = fixture.rowKey(.session, 8), .title = "logs", .fold = .open, .add = true },
    .{ .key = fixture.rowKey(.tab, 9), .lead = .one(fixture.shell_icon), .title = "tail", .ordinal = 6 },
    .{ .key = fixture.rowKey(.tab, 10), .lead = .one(fixture.shell_icon), .title = "htop", .ordinal = 7, .muted = true },
    .{ .key = fixture.rowKey(.tab, 11), .lead = .one(fixture.shell_icon), .title = "less", .ordinal = 8 },
    .{ .key = fixture.rowKey(.tab, 14), .lead = .one(fixture.shell_icon), .title = "make", .dot = .failed, .chip = .{ .msg = "Allow edit to a.zig?" }, .ordinal = 9, .hops = true },
    .{ .key = fixture.rowKey(.tab, 15), .lead = .one(fixture.shell_icon), .title = "zig", .dot = .unseen },
    .{ .key = fixture.rowKey(.tab, 17), .lead = .{ .icons = .{ .names = .{ "nom-program-claude-symbolic", "", "" }, .tile = .{ .agent, .plain, .plain } } }, .title = "search", .stale = true },
    .{ .key = fixture.rowKey(.tab, 29), .lead = .one(fixture.shell_icon), .title = "a muted tab at work, with a title the sidebar has to cut", .rest = .working, .muted = true, .ordinal = 7 },
    .{ .key = fixture.rowKey(.detached, 12), .lead = .one(fixture.shell_icon), .title = "build log", .dim = "detached" },
    .{ .key = fixture.rowKey(.forward, 13), .lead = .one("network-transmit-receive-symbolic"), .title = "127.0.0.1:41183 \u{2192} db:5432", .dim = "forward" },
    .{ .key = fixture.rowKey(.host, 19), .lead = hostLead(.dialling, "nom-prompt-globe-symbolic"), .title = "dialling", .menu = .host },
    .{ .key = fixture.rowKey(.host, 20), .lead = hostLead(.failed, "nom-prompt-globe-symbolic"), .title = "failed", .menu = .host, .trouble = true },
    .{ .key = fixture.rowKey(.host, 16), .lead = hostLead(.icon, "nom-prompt-server-symbolic"), .title = "far", .menu = .host, .fold = .closed },
    .{ .key = rows.host_group_key, .title = "1 Disconnected Host", .fold = .open },
    .{ .key = fixture.rowKey(.host, 18), .lead = hostLead(.icon, "nom-prompt-globe-symbolic"), .title = "rest", .menu = .host, .stale = true },
};
const long_row = 3;
const working_row = 4;
const agent_row = 5;
const shown_row = 6;
const muted_row = 9;
const failed_row = 11;
const stale_row = 13;
const muted_working_row = 14;
const detached_row = 15;
const folded_row = literal.len - 3;
const dialling_row = literal.len - 5;

const no_messages = without: {
    var out = literal;
    for ([_]usize{ agent_row, failed_row }) |i| out[i].chip = .{};
    break :without out;
};

const turning_message = "Delete the 14 old files in config/themes and keep the rest?";
const long_message = "Allow edit of /home/example/src/some/rather/deep/directory/that/does/not/fit/in/a/row.zig?";

/// Activity: a Blocked group (its dot red) over a blocked item with its age
/// and chip and no icon (a Tab Icon Count of 0: its dot still draws), a Working group over a working item, and a Done group over an
/// unseen item whose title is long enough to cut; each item with its
/// session on line 1.
const activity = [_]rows.Row{
    .{ .key = fixture.rowKey(.group, 21), .title = "Blocked", .dot = .blocked },
    .{ .key = fixture.rowKey(.item, 22), .lead = .{ .icons = .{ .n = 0 } }, .title = "claude", .dot = .blocked, .second = "work", .age = "17h", .chip = .{ .kind = "Waiting for permission", .msg = long_message, .shape = .box }, .hops = true, .scrolls_message = true },
    .{ .key = fixture.rowKey(.group, 23), .title = "Working" },
    .{ .key = fixture.rowKey(.item, 24), .lead = .one(fixture.shell_icon), .title = "cargo", .rest = .working, .second = "work", .chip = .{ .msg = "Building" }, .scrolls_message = true },
    .{ .key = fixture.rowKey(.group, 25), .title = "Done" },
    .{ .key = fixture.rowKey(.item, 26), .lead = .one(fixture.shell_icon), .title = "an Activity title long enough that the sidebar has to cut it", .dot = .unseen, .second = "logs", .chip = .{ .msg = "2 tests failed", .shape = .box } },
    .{ .key = fixture.rowKey(.item, 27), .lead = .one(fixture.shell_icon), .title = "make", .second = "work", .chip = .{ .msg = long_message }, .shown = true },
    .{ .key = fixture.rowKey(.item, 28), .lead = .one(fixture.shell_icon), .title = "zig", .second = long_message, .age = "2m", .scrolls_message = true },
};
const working_item = 3;
const long_item = 5;
const scrolling_item = 1;
const cut_item = 6;
const second_line_item = 7;

/// The cells of the list box's row `i`, showing `shown[i]`, as GTK holds
/// them: the row, the lead (none on a heading), the title label, line 1
/// (on the kinds with a lead), the end stack and the dot (the lead's
/// overlay, or the last of a heading's cell).
const Cells = struct {
    row: *c.GtkWidget,
    grid: *c.GtkWidget,
    lead: ?*c.GtkWidget,
    title: *c.GtkWidget,
    second: ?*c.GtkWidget,
    chip: ?*c.GtkWidget = null,
    end: *c.GtkWidget,
    dot: *c.GtkWidget,

    fn at(list: *c.GtkWidget, shown: []const rows.Row, i: usize) Cells {
        const row = c.gtk_list_box_get_row_at_index(@ptrCast(list), @intCast(i)).?;
        const grid: *c.GtkGrid = @ptrCast(test_rig.find(@ptrCast(row), .{ .type = c.gtk_grid_get_type() }).?);
        const end = test_rig.find(@ptrCast(grid), .{ .class = "nom-row-end" }).?;
        const first = c.gtk_grid_get_child_at(grid, 0, 0).?;
        const dot = c.gtk_widget_get_last_child(first).?;
        return switch (shown[i].key.kind) {
            .session, .group, .note, .host_group => .{ .row = @ptrCast(row), .grid = @ptrCast(grid), .lead = null, .title = test_rig.find(first, .{ .type = c.gtk_label_get_type() }).?, .second = null, .end = end, .dot = dot },
            .host, .tab, .item, .detached, .forward => .{ .row = @ptrCast(row), .grid = @ptrCast(grid), .lead = first, .title = test_rig.find(c.gtk_grid_get_child_at(grid, 1, 0).?, .{ .type = c.gtk_label_get_type() }).?, .second = c.gtk_grid_get_child_at(grid, 1, 1), .chip = c.gtk_grid_get_child_at(grid, 1, 2), .end = end, .dot = dot },
        };
    }

    /// Whether the pointer is over the row, which shows a tab row's close x.
    fn hovered(cell: Cells) bool {
        return c.gtk_widget_get_state_flags(cell.row) & c.GTK_STATE_FLAG_PRELIGHT != 0;
    }
};

const Box = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    fn of(widget: *c.GtkWidget, root: *c.GtkWidget) Box {
        const r = test_rig.boundsIn(widget, root) catch return .{ .x = -1, .y = -1, .w = -1, .h = -1 };
        return .{ .x = r.origin.x, .y = r.origin.y, .w = r.size.width, .h = r.size.height };
    }

    fn right(self: Box) f32 {
        return self.x + self.w;
    }

    fn bottom(self: Box) f32 {
        return self.y + self.h;
    }
};

/// The assertions' results, each by its number, so one run reports every
/// one that fails.
const Verdict = struct {
    failed: [20]bool = @splat(false),

    fn check(self: *Verdict, n: usize, ok: bool, comptime fmt: []const u8, args: anytype) void {
        if (ok) return;
        self.failed[n] = true;
        std.debug.print("({d}) " ++ fmt ++ "\n", .{n} ++ args);
    }

    fn end(self: *const Verdict) !void {
        var any = false;
        for (self.failed, 0..) |failed, n| if (failed) {
            std.debug.print("assertion ({d}) failed\n", .{n});
            any = true;
        };
        if (any) return error.TestUnexpectedResult;
    }
};

fn emOf(label: *c.GtkWidget) f32 {
    const desc = c.pango_context_get_font_description(c.gtk_widget_get_pango_context(label));
    const size: f32 = @as(f32, @floatFromInt(c.pango_font_description_get_size(desc))) / c.PANGO_SCALE;
    return if (c.pango_font_description_get_size_is_absolute(desc) != 0) size else size * 96.0 / 72.0;
}

fn pageOf(stack: *c.GtkWidget) []const u8 {
    return std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(stack)) orelse return "");
}

fn marksOf(end: *c.GtkWidget) struct { speaker: *c.GtkWidget, dots: *c.GtkWidget } {
    const page = c.gtk_stack_get_child_by_name(@ptrCast(end), "working").?;
    return .{ .speaker = c.gtk_widget_get_first_child(page).?, .dots = c.gtk_widget_get_last_child(page).? };
}

fn checkMarks(verdict: *Verdict, cell: Cells, speaker_w: f32, dots_w: f32, root: *c.GtkWidget) void {
    const marks = marksOf(cell.end);
    const speaker = Box.of(marks.speaker, root);
    const dots = Box.of(marks.dots, root);
    verdict.check(19, c.gtk_widget_get_mapped(marks.speaker) != 0, "a muted working row shows no speaker", .{});
    verdict.check(19, dots.x - speaker.right() == 5, "the speaker ends {d} px left of the dots, not 5", .{dots.x - speaker.right()});
    verdict.check(19, speaker.w == speaker_w, "the speaker is {d} px wide, the muted row's {d}", .{ speaker.w, speaker_w });
    verdict.check(19, dots.w == dots_w, "the dots are {d} px wide, the working row's {d}", .{ dots.w, dots_w });
    verdict.check(19, dots.right() == Box.of(cell.end, root).right(), "the dots end at {d}, their row's end at {d}", .{ dots.right(), Box.of(cell.end, root).right() });
    checkEllipsis(verdict, 19, "muted working title", cell.title);
}

fn centreColour(widget: *c.GtkWidget) !u24 {
    const frame = try test_rig.Pixels.read(widget);
    defer frame.deinit();
    if (frame.width == 0 or frame.height == 0) return error.TestUnexpectedSize;
    return frame.at(frame.width / 2, frame.height / 2);
}

fn checkEllipsis(verdict: *Verdict, n: usize, comptime what: []const u8, long: *c.GtkWidget) void {
    const layout = c.gtk_label_get_layout(@ptrCast(long));
    verdict.check(n, c.pango_layout_is_ellipsized(layout) != 0, "the long " ++ what ++ " is not ellipsized", .{});
    var ink: c.PangoRectangle = undefined;
    c.pango_layout_get_pixel_extents(layout, &ink, null);
    var offset_x: c_int = 0;
    var offset_y: c_int = 0;
    c.gtk_label_get_layout_offsets(@ptrCast(long), &offset_x, &offset_y);
    const gap = @as(f32, @floatFromInt(c.gtk_widget_get_width(long))) - @as(f32, @floatFromInt(offset_x + ink.x + ink.width));
    verdict.check(n, gap >= 0 and gap <= emOf(long), "the long " ++ what ++ "'s ink ends {d} px before its label's right edge; one em is {d}", .{ gap, emOf(long) });
}

fn checkDots(verdict: *Verdict, cells: []const Cells, shown: []const rows.Row, palette: theme.ChromePalette) void {
    for (cells, shown, 0..) |cell, row, i| {
        const want: u24 = switch (row.dot) {
            .none => continue,
            .unseen => palette.attention,
            .blocked => if (row.key.kind == .group) palette.error_color else palette.attention,
            .failed => palette.error_color,
            .asking => palette.warning,
        };
        const drawn = centreColour(cell.dot) catch |err| {
            verdict.check(7, false, "row {d}'s {s} dot drew nothing to read: {s}", .{ i, @tagName(row.dot), @errorName(err) });
            continue;
        };
        verdict.check(7, c.gtk_widget_has_css_class(cell.dot, "nom-row-dot") != 0 and drawn == want, "row {d}'s {s} dot draws #{x:0>6}, not #{x:0>6}", .{ i, @tagName(row.dot), drawn, want });
    }
}

/// Checks `n`: each row's title cell (a heading's whole cell) starts in one
/// column and runs on to the row's end while the end shows nothing with the
/// digits `lit`, else stops a column spacing short of the end.
fn checkEnds(verdict: *Verdict, n: usize, list: []const u8, cells: []const Cells, shown: []const rows.Row, lit: rows.NumberSet, spacing: f32, root: *c.GtkWidget) void {
    for (cells, shown, 0..) |cell, row, i| {
        const text = Box.of(if (cell.lead == null) c.gtk_widget_get_parent(cell.title).? else cell.title, root);
        const empty = rows.end(&row, lit, cell.hovered()) == .none;
        const shows = c.gtk_widget_get_visible(cell.end) != 0;
        const end = if (empty) Box.of(cell.grid, root) else Box.of(cell.end, root);
        const want = if (empty) end.right() else end.x - spacing;
        verdict.check(n, spacing > 0 and shows != empty and @abs(text.right() - want) < 1, "{s} row {d}'s title ends at {d}, not {d}: its end shows {s} and is {s}", .{ list, i, text.right(), want, if (empty) "nothing" else "something", if (shows) "there" else "gone" });
    }
}

fn cssError(_: *c.GtkCssProvider, section: *c.GtkCssSection, err: *c.GError, data: ?*anyopaque) callconv(.c) void {
    const count: *u32 = @ptrCast(@alignCast(data.?));
    count.* += 1;
    const where = c.gtk_css_section_to_string(section);
    defer c.g_free(where);
    std.debug.print("CSS: {s}: {s}\n", .{ std.mem.span(where), std.mem.span(err.message) });
}

/// Follows the working mark's three dots frame by frame: the dot that stands
/// out from the plain colour, and how often that has stepped one dot right
/// (wrapping) or anywhere else.
const Pulse = struct {
    dots: [3]*c.GtkWidget,
    plain: u24,
    last: ?usize = null,
    rightward: usize = 0,
    other: usize = 0,
    steps: usize = 3,

    fn of(end: *c.GtkWidget, plain: u24) Pulse {
        const first = c.gtk_widget_get_first_child(marksOf(end).dots).?;
        const second = c.gtk_widget_get_next_sibling(first).?;
        return .{ .dots = .{ first, second, c.gtk_widget_get_next_sibling(second).? }, .plain = plain };
    }

    fn distance(a: u24, b: u24) u32 {
        var sum: u32 = 0;
        inline for (.{ 0, 8, 16 }) |shift| {
            const x: i32 = @intCast((a >> shift) & 0xff);
            const y: i32 = @intCast((b >> shift) & 0xff);
            sum += @abs(x - y);
        }
        return sum;
    }

    fn reached(self: *Pulse) bool {
        var off: [3]u32 = undefined;
        for (self.dots, &off) |dot, *d| d.* = distance(centreColour(dot) catch return false, self.plain);
        const lit = std.mem.indexOfMax(u32, &off);
        // Only a dot well clear of the plain colour, with the other two near
        // it, counts as the one lit.
        for (off, 0..) |d, i| if (if (i == lit) d < 90 else d > 30) return false;
        if (self.last) |last| {
            if (lit == (last + 1) % 3) self.rightward += 1 else if (lit != last) self.other += 1;
        }
        self.last = lit;
        return self.rightward >= self.steps;
    }
};

const Beat = struct {
    pulses: [2]Pulse,
    apart: usize = 0,

    fn reached(self: *Beat) bool {
        const early, const late = .{ &self.pulses[0], &self.pulses[1] };
        _ = early.reached();
        const done = late.reached();
        if (early.last != null and late.last != null and early.last != late.last) self.apart += 1;
        return done;
    }
};

fn checkStack(verdict: *Verdict, cells: []const Cells, shown: []const rows.Row, root: *c.GtkWidget) void {
    for (cells, shown, 0..) |cell, row, i| {
        if (row.lead != .icons) continue;
        const lead = cell.lead.?;
        const icon = c.gtk_overlay_get_child(@ptrCast(lead)).?;
        const front = Box.of(icon, root);
        const column = Box.of(lead, root);
        var top = front.y;
        var peeking: usize = 0;
        var child = c.gtk_widget_get_first_child(lead);
        while (child) |w| : (child = c.gtk_widget_get_next_sibling(w)) {
            if (c.gtk_widget_has_css_class(w, "nom-pie") != 0) {
                const want = row.lead.icons.pie != null;
                const pie = Box.of(w, root);
                verdict.check(11, (c.gtk_widget_get_mapped(w) != 0) == want and (c.gtk_widget_get_opacity(icon) == 0) == want and (!want or (pie.x == front.x and pie.w == front.w and pie.h == front.h)), "row {d}'s pie is {s} at x {d} width {d} height {d} over its first icon at x {d} width {d} height {d}", .{ i, if (want) "wanted" else "unwanted", pie.x, pie.w, pie.h, front.x, front.w, front.h });
            }
            if (c.gtk_widget_get_mapped(w) == 0 or (c.gtk_widget_has_css_class(w, "nom-row-behind-1") == 0 and c.gtk_widget_has_css_class(w, "nom-row-behind-2") == 0)) continue;
            const strip = Box.of(w, root);
            verdict.check(11, strip.h > 0 and strip.h < front.h / 2 and strip.bottom() <= top + 0.5 and strip.x >= column.x and strip.right() <= column.right(), "row {d}'s strip {d} is at x {d} y {d} {d} by {d}, not above y {d} in the lead's column from x {d} to {d}", .{ i, peeking, strip.x, strip.y, strip.w, strip.h, top, column.x, column.right() });
            top = strip.y;
            peeking += 1;
        }
        verdict.check(11, peeking == row.lead.icons.n -| 1, "row {d} shows {d} icons behind its first, not {d}", .{ i, peeking, row.lead.icons.n -| 1 });
    }
}

/// Checks (9): each row's lines sit in its middle, with as much room above
/// the title as below the last line shown, and a pixel more below in Activity.
fn checkCentred(verdict: *Verdict, list: []const u8, cells: []const Cells, root: *c.GtkWidget) void {
    for (cells, 0..) |cell, i| {
        const row = Box.of(cell.row, root);
        const title = Box.of(cell.title, root);
        var last = title;
        for ([_]?*c.GtkWidget{ cell.second, cell.chip }) |line| if (line) |held| if (c.gtk_widget_get_visible(held) != 0) {
            last = Box.of(held, root);
        };
        const above = title.y - row.y;
        const below = row.bottom() - last.bottom();
        const more_below: f32 = if (cell.chip != null) 1 else 0;
        verdict.check(9, title.h > 0 and @abs(above + more_below - below) <= 1, "{s} row {d} has {d} px above its lines and {d} px below", .{ list, i, above, below });
    }
}

const Look = struct {
    verdict: *Verdict,
    root: *c.GtkWidget,
    palette: theme.ChromePalette,

    fn ink(self: Look, what: []const u8, label: *c.GtkWidget, want: u24) void {
        const got = colourOf(label);
        self.verdict.check(17, got == want, "{s} is #{x:0>6}, not #{x:0>6}", .{ what, got, want });
    }

    fn greyText(self: Look, what: []const u8, label: *c.GtkWidget, want: u24) void {
        const held = c.gtk_label_get_attributes(@ptrCast(label)) orelse return self.verdict.check(17, false, "{s}'s grey text has no colour", .{what});
        const text = c.pango_attr_list_to_string(held);
        defer c.g_free(text);
        var buf: [32]u8 = undefined;
        const channels = [_]u8{ @truncate(want >> 16), @truncate(want >> 8), @truncate(want) };
        const colour = std.fmt.bufPrint(&buf, "foreground #{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ channels[0], channels[0], channels[1], channels[1], channels[2], channels[2] }) catch unreachable;
        self.verdict.check(17, std.mem.indexOf(u8, std.mem.span(text), colour) != null, "{s}'s grey text is {s}, not {s}", .{ what, std.mem.span(text), colour });
    }

    fn pixels(self: Look) !test_rig.Pixels {
        return .read(self.root);
    }

    fn painted(self: Look, frame: test_rig.Pixels, what: []const u8, x: f32, y: f32, want: u24) void {
        const got = frame.at(@intFromFloat(x), @intFromFloat(y));
        self.verdict.check(17, Pulse.distance(got, want) <= 6, "{s} is #{x:0>6}, not #{x:0>6}", .{ what, got, want });
    }

    fn row(self: Look, frame: test_rig.Pixels, what: []const u8, widget: *c.GtkWidget, edge: u24, fill: u24) void {
        const box = Box.of(widget, self.root);
        self.painted(frame, what, box.x + box.w / 2, box.y, edge);
        self.painted(frame, what, box.x + box.w - 6, box.y + box.h / 2, fill);
    }

    fn tile(self: Look, frame: test_rig.Pixels, what: []const u8, lead: *c.GtkWidget, want: u24) void {
        const box = Box.of(c.gtk_overlay_get_child(@ptrCast(lead)).?, self.root);
        self.painted(frame, what, box.x + 2, box.y + box.h / 2, want);
    }
};

const Loop = struct {
    side: *Sidebar,
    marquee: *sidebar.Marquee,
    gap_em: f64 = 2.44,
    turns: ?*sidebar.Turns = null,

    fn inTurn(side: *Sidebar, turns: *sidebar.Turns) Loop {
        return .{ .side = side, .marquee = &turns.message, .gap_em = 2.1, .turns = turns };
    }

    fn begin(self: Loop, ago_ms: u64) i64 {
        const now = @divTrunc(c.gdk_frame_clock_get_frame_time(c.gtk_widget_get_frame_clock(self.side.list)), std.time.us_per_ms);
        const began = now - @as(i64, @intCast(ago_ms));
        self.marquee.began_ms = began;
        if (self.turns) |turns| turns.turn = .{ .whose = .message, .began_ms = began };
        return now;
    }

    fn at(self: Loop, t_ms: u64) f64 {
        _ = self.side.stepMarquees(self.begin(t_ms));
        return c.gtk_adjustment_get_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.marquee.view)));
    }

    fn natural(self: Loop) f64 {
        var width: c_int = 0;
        c.gtk_widget_measure(self.marquee.text, c.GTK_ORIENTATION_HORIZONTAL, -1, null, &width, null, null);
        return @floatFromInt(width);
    }

    fn travelMs(self: Loop) u64 {
        return @intFromFloat(@ceil(self.length() / marquee.pixels_per_second * 1000));
    }

    fn length(self: Loop) f64 {
        return self.natural() + self.gap_em * emOf(self.marquee.text);
    }

    fn check(self: Loop, verdict: *Verdict, what: []const u8) void {
        const travel = self.travelMs();
        verdict.check(16, self.natural() > 100 + @as(f64, @floatFromInt(c.gtk_widget_get_width(self.marquee.view))), "the {s} is {d} px long, too short to loop", .{ what, self.natural() });
        verdict.check(16, self.at(0) == 0, "the {s} starts {d} px along", .{ what, self.at(0) });
        verdict.check(16, self.at(marquee.rest_ms - 1) == 0, "the {s} moved during its rest", .{what});
        verdict.check(16, @abs(self.at(marquee.rest_ms + 1000) - marquee.pixels_per_second) < 1, "a second into its travel the {s} is {d} px along, not 30", .{ what, self.at(marquee.rest_ms + 1000) });
        verdict.check(16, @abs(self.at(marquee.rest_ms + travel - 100) - (self.length() - 3)) < 2, "at the end of its travel the {s} is {d} px along, not {d}", .{ what, self.at(marquee.rest_ms + travel - 100), self.length() - 3 });
        verdict.check(16, self.at(marquee.rest_ms + travel + 100) == 0, "the {s} is {d} px along after its second copy took its place", .{ what, self.at(marquee.rest_ms + travel + 100) });
    }
};

fn checkFades(look: Look, window: *c.GtkWidget, loop: Loop, into: u24) !void {
    const view = Box.of(loop.marquee.view, look.root);
    for (1..12) |tenths| {
        _ = loop.begin(marquee.rest_ms + 1000 + 100 * tenths);
        try test_rig.framesPainted(window);
        const frame = try look.pixels();
        defer frame.deinit();
        for (0..@as(usize, @intFromFloat(view.h))) |down| {
            const edge = frame.at(@intFromFloat(view.x), @as(usize, @intFromFloat(view.y)) + down);
            look.verdict.check(17, test_rig.near(edge, into), "a moving message is #{x:0>6} at its edge, not faded into #{x:0>6}", .{ edge, into });
        }
    }
}

const Painted = struct {
    marquee: *sidebar.Marquee,
    widest: c_int = 0,
    furthest: f64 = 0,
    doubled: bool = false,

    fn after(_: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
        const self: *Painted = @ptrCast(@alignCast(data.?));
        self.widest = @max(self.widest, c.gtk_widget_get_width(self.marquee.view));
        self.furthest = @max(self.furthest, c.gtk_adjustment_get_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.marquee.view))));
        if (c.gtk_widget_get_visible(self.marquee.second_copy) != 0) self.doubled = true;
    }

    fn watch(self: *Painted, window: *c.GtkWidget) !void {
        const clock = c.gtk_widget_get_frame_clock(window).?;
        const id = c.g_signal_connect_data(clock, "after-paint", @ptrCast(&after), self, null, 0);
        defer c.g_signal_handler_disconnect(clock, id);
        try test_rig.framesPainted(window);
    }
};

const Turning = struct {
    verdict: *Verdict,
    side: *Sidebar,
    turns: *sidebar.Turns,
    row: usize,

    fn at(self: Turning, now_ms: i64, what: []const u8, whose: marquee.Whose, along: f64) void {
        _ = self.side.stepMarquees(now_ms);
        const title_shows = c.gtk_widget_get_opacity(self.turns.title);
        const message_shows = c.gtk_widget_get_opacity(self.turns.message.view);
        const moved = c.gtk_adjustment_get_value(c.gtk_scrolled_window_get_hadjustment(@ptrCast(self.turns.message.view)));
        self.verdict.check(18, title_shows == @as(f64, if (whose == .title) 1 else 0), "row {d} {s} shows its title at {d}, in the {t}'s turn", .{ self.row, what, title_shows, whose });
        self.verdict.check(18, message_shows == @as(f64, if (whose == .message) 1 else 0), "row {d} {s} shows its message at {d}, in the {t}'s turn", .{ self.row, what, message_shows, whose });
        self.verdict.check(18, @abs(moved - along) < 1.5, "row {d}'s message {s} is {d} px along, not {d}", .{ self.row, what, moved, along });
        for ([_]*c.GtkWidget{ self.turns.title, self.turns.message.text }) |text| {
            self.verdict.check(18, c.gtk_widget_get_mapped(text) != 0, "row {d} {s} hides a text from a screen reader", .{ self.row, what });
            self.verdict.check(18, c.gtk_test_accessible_has_role(@ptrCast(text), c.GTK_ACCESSIBLE_ROLE_LABEL) != 0, "row {d} {s} has a text a screen reader isn't told", .{ self.row, what });
        }
    }
};

fn marqueesRun(side: *Sidebar) bool {
    return side.marquee_tick != 0;
}

fn marqueesStopped(side: *Sidebar) bool {
    return side.marquee_tick == 0;
}

fn messageShows(turns: *sidebar.Turns) bool {
    return c.gtk_widget_get_opacity(turns.message.view) == 1;
}

const Heard = struct {
    activated: usize = 0,
    toggles: usize = 0,
    menus: usize = 0,
    rests: usize = 0,
    last: ?rows.Key = null,

    fn event(ctx: *anyopaque, e: sidebar.Event) bool {
        const self: *Heard = @ptrCast(@alignCast(ctx));
        switch (e) {
            .activate => |key| {
                self.activated += 1;
                self.last = key;
                if (key.kind == .session) self.toggles += 1;
            },
            .fold => |key| {
                self.toggles += 1;
                self.last = key;
            },
            .menu => self.menus += 1,
            .rested => self.rests += 1,
            else => {},
        }
        return false;
    }
};

const tab_rows = [_]rows.Row{
    .{ .key = fixture.rowKey(.session, 101), .title = "work", .fold = .open },
    .{ .key = fixture.rowKey(.tab, 102), .lead = .one(fixture.shell_icon), .title = "editor" },
    .{ .key = fixture.rowKey(.tab, 103), .lead = .one(fixture.shell_icon), .title = "tests" },
    .{ .key = fixture.rowKey(.tab, 104), .lead = .one(fixture.shell_icon), .title = "build" },
    .{ .key = fixture.rowKey(.session, 105), .title = "logs", .fold = .open },
    .{ .key = fixture.rowKey(.tab, 106), .lead = .one(fixture.shell_icon), .title = "tail" },
};

fn rowOf(side: *Sidebar, row: rows.Row) *c.GtkWidget {
    return side.cells.get(row.key).?.row;
}

fn expectRows(side: *Sidebar, n: usize) !void {
    try testing.expect(rowAt(side.list, n - 1) != null);
    try testing.expect(rowAt(side.list, n) == null);
}

fn shut(side: *Sidebar, row: rows.Row) bool {
    return c.gtk_revealer_get_child_revealed(@ptrCast(side.cells.get(row.key).?.reveal)) == 0;
}

const Listed = struct {
    side: *Sidebar,
    n: usize,
    fn reached(s: Listed) bool {
        return rowAt(s.side.list, s.n) == null;
    }
};

const Height = struct {
    row: *c.GtkWidget,
    above: c_int,
    below: c_int,
    fn reached(s: Height) bool {
        const height = c.gtk_widget_get_height(s.row);
        return height > s.above and height < s.below;
    }
};

fn rowsTravel(window: *c.GtkWidget, side: *Sidebar, palette: *const theme.ChromePalette, frames: *const u64) !void {
    const revealer: *c.GtkRevealer = @ptrCast(side.title_row);
    const pointer = try test_pointer.Pointer.start(window);
    defer pointer.stop();
    var heard: Heard = .{};
    side.calls = .{ .ctx = &heard, .event = &Heard.event, .chord = &chordNone };

    const tests = tab_rows[2];
    const build = tab_rows[3];
    const logs = tab_rows[4];
    const lint: rows.Row = .{ .key = fixture.rowKey(.tab, 107), .lead = .one(fixture.shell_icon), .title = "lint" };
    const two_closed = tab_rows[0..2].* ++ tab_rows[4..].*;
    var one_replaced = tab_rows;
    one_replaced[2] = lint;

    c.gtk_revealer_set_transition_duration(revealer, 300);
    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);
    try expectRows(side, tab_rows.len);
    try test_rig.restsOn(window, frames);
    const full = c.gtk_widget_get_height(rowOf(side, tests));
    const reveal = side.cells.get(tests.key).?.reveal;
    try testing.expectEqual(@as(c_uint, c.GTK_OVERFLOW_VISIBLE), c.gtk_widget_get_overflow(reveal));

    const closing = rowOf(side, tests);
    side.update(.{ .rows = &two_closed, .scope = 1 }, .empty, palette);
    try testing.expectEqual(closing, rowAt(side.list, 2).?);
    try testing.expectEqual(rowOf(side, build), rowAt(side.list, 3).?);
    try testing.expectEqual(rowOf(side, logs), rowAt(side.list, 4).?);
    try testing.expectEqual(@as(c_uint, c.GTK_OVERFLOW_HIDDEN), c.gtk_widget_get_overflow(reveal));
    try testing.expect(!side.focusRow(tests.key));
    try test_pointer.spinUntil(Height{ .row = closing, .above = 0, .below = full }, Height.reached);
    try test_pointer.spinUntil(Listed{ .side = side, .n = two_closed.len }, Listed.reached);

    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);
    const opening = rowOf(side, tests);
    try testing.expectEqual(opening, rowAt(side.list, 2).?);
    try testing.expect(shut(side, tests));
    try test_pointer.spinUntil(Height{ .row = opening, .above = 0, .below = full }, Height.reached);
    try test_pointer.spinUntil(Height{ .row = opening, .above = full - 1, .below = full + 1 }, Height.reached);

    side.update(.{ .rows = &two_closed, .scope = 1 }, .empty, palette);
    try test_pointer.spinUntil(Height{ .row = opening, .above = 0, .below = full }, Height.reached);
    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);
    try testing.expectEqual(opening, rowOf(side, tests));
    try testing.expectEqual(opening, rowAt(side.list, 2).?);
    try test_pointer.spinUntil(Height{ .row = opening, .above = full - 1, .below = full + 1 }, Height.reached);
    try expectRows(side, tab_rows.len);

    var shown_tests = tab_rows;
    shown_tests[2].shown = true;
    side.update(.{ .rows = &shown_tests, .scope = 1 }, .empty, palette);
    side.update(.{ .rows = &one_replaced, .scope = 1 }, .empty, palette);
    try testing.expectEqual(opening, rowAt(side.list, 2).?);
    try testing.expectEqual(rowOf(side, lint), rowAt(side.list, 3).?);
    try testing.expect(c.gtk_widget_has_css_class(opening, "nom-row-shown") == 0);
    try test_pointer.spinUntil(Listed{ .side = side, .n = tab_rows.len }, Listed.reached);
    try testing.expectEqual(rowOf(side, lint), rowAt(side.list, 2).?);
    try test_pointer.spinUntil(Height{ .row = rowOf(side, lint), .above = full - 1, .below = full + 1 }, Height.reached);

    c.gtk_revealer_set_transition_duration(revealer, 60_000);
    const lint_closed = tab_rows[0..2].* ++ tab_rows[3..].*;
    const held = rowOf(side, lint);
    side.update(.{ .rows = &lint_closed, .scope = 1 }, .empty, palette);
    try testing.expectEqual(held, rowAt(side.list, 2).?);
    try test_rig.framesPainted(window);
    try pointer.moveOnto(held);
    try pointer.press();
    try pointer.release();
    try pointer.rightClick(held);
    try pointer.hover(rowOf(side, build));
    try pointer.press();
    try pointer.release();
    try test_pointer.spinUntil(&heard, heardBuild);
    try testing.expectEqual(@as(usize, 1), heard.activated);
    try testing.expectEqual(@as(usize, 0), heard.menus);

    c.gtk_revealer_set_transition_duration(revealer, 0);
    side.update(.{ .rows = &lint_closed, .scope = 1 }, .empty, palette);
    try expectRows(side, lint_closed.len);
    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);
    try testing.expect(!shut(side, tests));

    const heading = rowOf(side, tab_rows[0]);
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 2);
    try pointer.hover(rowOf(side, build));
    try testing.expectEqual(@as(usize, 2), heard.toggles);
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 5);
    try pointer.hover(rowOf(side, build));
    try testing.expectEqual(@as(usize, 7), heard.toggles);
    try pointer.hover(heading);
    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);
    try pointer.hover(side.cells.get(tab_rows[0].key).?.end.chevron);
    try test_rig.quickClicks(pointer, 3);
    try pointer.hover(rowOf(side, build));
    try testing.expectEqual(@as(usize, 10), heard.toggles);
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 2);
    try pointer.hover(rowOf(side, build));
    try testing.expectEqual(@as(usize, 12), heard.toggles);
    const above = [_]rows.Row{.{ .key = fixture.rowKey(.session, 100), .title = "above", .fold = .open }} ++ tab_rows;
    try pointer.hover(heading);
    try test_rig.quickClicks(pointer, 1);
    try pointer.press();
    try test_rig.framesPainted(window);
    side.update(.{ .rows = &above, .scope = 1 }, .empty, palette);
    try test_rig.framesPainted(window);
    heard.last = null;
    try pointer.release();
    try pointer.hover(rowOf(side, build));
    try testing.expectEqual(@as(?rows.Key, tab_rows[0].key), heard.last);
    side.update(.{ .rows = &tab_rows, .scope = 1 }, .empty, palette);

    c.gtk_revealer_set_transition_duration(revealer, 300);
    side.update(.{ .rows = &two_closed, .scope = 2 }, .empty, palette);
    try expectRows(side, two_closed.len);
    side.update(.{ .rows = &tab_rows }, .empty, palette);
    try testing.expect(!shut(side, tests));
    side.update(.{ .rows = &two_closed }, .empty, palette);
    try expectRows(side, two_closed.len);
    side.update(.{ .rows = &tab_rows, .scope = 2 }, .empty, palette);
    try testing.expect(!shut(side, tests));

    side.update(.{ .rows = &two_closed, .scope = 2 }, .empty, palette);
    try expectRows(side, tab_rows.len);
    c.gtk_widget_set_visible(side.root, 0);
    side.update(.{ .rows = &two_closed, .scope = 2 }, .empty, palette);
    try expectRows(side, two_closed.len);
    side.update(.{ .rows = &tab_rows, .scope = 2 }, .empty, palette);
    try testing.expect(!shut(side, tests));
    side.update(.{ .rows = &two_closed, .scope = 2 }, .empty, palette);
    try expectRows(side, two_closed.len);
    c.gtk_widget_set_visible(side.root, 1);

    var many: [102]rows.Row = undefined;
    many[0] = tab_rows[0];
    for (many[1..], 0..) |*row, n| row.* = .{ .key = fixture.rowKey(.tab, @intCast(130 + n)), .lead = .one(fixture.shell_icon), .title = "zsh" };
    side.update(.{ .rows = many[0..101], .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    many[101].shown = true;
    side.update(.{ .rows = &many, .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    try testing.expectEqual(full, c.gtk_widget_get_height(rowOf(side, many[101])));
    try testing.expect(test_rig.inScrollView(rowOf(side, many[101])));

    side.update(.{ .rows = many[0..101], .scope = 3 }, .empty, palette);
    try test_pointer.spinUntil(Listed{ .side = side, .n = 101 }, Listed.reached);
    side.update(.{ .rows = &many, .scope = 3 }, .empty, palette);
    var first_shown = many;
    first_shown[101].shown = false;
    first_shown[1].shown = true;
    side.update(.{ .rows = &first_shown, .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    try testing.expectEqual(full, c.gtk_widget_get_height(rowOf(side, many[101])));
    try testing.expect(test_rig.inScrollView(rowOf(side, many[1])));

    side.update(.{ .rows = many[0..1], .scope = 3 }, .empty, palette);
    try expectRows(side, many.len);
    for (many[1..], 1..) |row, at| try testing.expectEqual(rowOf(side, row), rowAt(side.list, at).?);
    try test_pointer.spinUntil(Listed{ .side = side, .n = 1 }, Listed.reached);
    try test_rig.restsOn(window, frames);

    var unshown = many;
    unshown[101].shown = false;
    side.update(.{ .rows = unshown[61..], .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    const rests = heard.rests;
    side.update(.{ .rows = &unshown, .scope = 3 }, .empty, palette);
    side.update(.{ .rows = &many, .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    try testing.expect(test_rig.inScrollView(rowOf(side, many[101])));
    try testing.expectEqual(rests + 1, heard.rests);
    const scroller = c.gtk_widget_get_ancestor(side.list, c.gtk_scrolled_window_get_type()).?;
    c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroller)), 0);
    side.update(.{ .rows = &many, .scope = 3 }, .empty, palette);
    try test_rig.restsOn(window, frames);
    try testing.expect(!test_rig.inScrollView(rowOf(side, many[101])));
}

fn heardBuild(heard: *Heard) bool {
    return std.meta.eql(heard.last, tab_rows[3].key);
}

test "sidebar rows share one lead and one end column, a title runs on into an end that shows nothing, each dot has its colour and the working mark pulses, each of a quick run of clicks on a heading or its chevron toggles it once, and a tab's row that comes or goes opens or closes its own room, the list scrolling to a new shown tab once the rows rest and never away from the shown one" {
    try display_guard.requireOwnedDisplay();
    c.adw_init();
    // A stack's crossfade read halfway would show two pages.
    test_rig.animations(false);
    var unused: u8 = 0;
    var side: Sidebar = undefined;
    side.init(testing.allocator, .{ .ctx = &unused, .event = &emitted, .chord = &chordNone });
    defer side.deinit();
    side.finishHeader();
    const window = c.gtk_window_new().?;
    defer c.gtk_window_destroy(@ptrCast(window));
    var style = Style.init(window);
    var css_errors: u32 = 0;
    g.connect(style.provider, "parsing-error", &cssError, &css_errors);
    const plain: theme.Theme = .{};
    var chrome: Style.Look = .{ .palette = plain.chromePalette(), .tint = false, .terminal = plain.background, .sidebar_px = 14, .highlight = .{ .rgb = 0x3584e4, .percent = 100 }, .inactive_content = 70, .inactive_surface = 70, .motion_ms = 150 };
    style.apply(chrome);
    chrome.motion_ms = 0;
    style.apply(chrome);
    c.gtk_window_set_default_size(@ptrCast(window), 260, 640);
    c.gtk_window_set_child(@ptrCast(window), side.root);
    const palette = style.last.?.palette;
    const list: rows.List = .{ .rows = &literal };
    side.update(list, .empty, &palette);
    c.gtk_window_present(@ptrCast(window));
    const last: *c.GtkWidget = @ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(side.list), literal.len - 1) orelse return error.TestNoRow);
    try test_pointer.spinUntil(last, test_rig.laid);
    try test_rig.framesPainted(window);

    const root = side.root;
    var cells: [literal.len]Cells = undefined;
    var titles: [literal.len]Box = undefined;
    for (&cells, &titles, 0..) |*cell, *title, i| {
        cell.* = Cells.at(side.list, &literal, i);
        title.* = Box.of(cell.title, root);
    }
    var verdict: Verdict = .{};
    const end0 = Box.of(cells[working_row].end, root);
    const lead0 = Box.of(cells[0].lead.?, root);
    for (cells, 0..) |cell, i| {
        if (c.gtk_widget_get_visible(cell.end) == 0 or i == muted_working_row) continue;
        const end = Box.of(cell.end, root);
        verdict.check(1, end.x == end0.x and end.w == end0.w, "row {d}'s end stack is at x {d} width {d}, row 0's at x {d} width {d}", .{ i, end.x, end.w, end0.x, end0.w });
        const lead = cell.lead orelse continue;
        const at = Box.of(lead, root);
        verdict.check(2, at.x == lead0.x and at.w == lead0.w, "row {d}'s lead is at x {d} width {d}, row 0's at x {d} width {d}", .{ i, at.x, at.w, lead0.x, lead0.w });
    }
    verdict.check(1, end0.w > 0, "the end column has no width", .{});
    verdict.check(2, lead0.w > 0, "the lead column has no width", .{});
    const spacing = titles[long_row].x - Box.of(cells[long_row].lead.?, root).right();
    checkEnds(&verdict, 3, "tabs", &cells, &literal, .empty, spacing, root);
    checkEllipsis(&verdict, 4, "title", cells[long_row].title);
    checkDots(&verdict, &cells, &literal, palette);
    checkCentred(&verdict, "tabs", &cells, root);
    checkStack(&verdict, &cells, &literal, root);
    const rest = cells[literal.len - 1];
    verdict.check(12, std.mem.eql(u8, iconOf(rest.lead.?), "nom-prompt-globe-symbolic"), "the disconnected host lost its icon", .{});
    verdict.check(12, std.mem.eql(u8, iconOf(cells[0].lead.?), "nom-host-laptop-symbolic"), "the own host isn't the laptop", .{});
    verdict.check(12, c.gtk_widget_get_width(spinnerOf(&side, dialling_row)) == 16, "the spinner is {d} px wide, not 16", .{c.gtk_widget_get_width(spinnerOf(&side, dialling_row))});
    verdict.check(12, c.gtk_widget_get_height(spinnerOf(&side, dialling_row)) == 16, "the spinner is {d} px high, not 16", .{c.gtk_widget_get_height(spinnerOf(&side, dialling_row))});
    verdict.check(12, c.gtk_widget_get_visible(spinnerOf(&side, folded_row)) == 0, "an up host spins", .{});
    verdict.check(12, c.gtk_widget_has_css_class(c.gtk_overlay_get_child(@ptrCast(cells[folded_row].lead.?)), "warning") == 0, "an up host's icon is in the warning colour", .{});
    verdict.check(13, c.gtk_widget_get_mapped(side.add_host) != 0 and std.mem.eql(u8, std.mem.span(c.gtk_widget_get_tooltip_text(side.add_host)), "Add Remote Host\u{2026}"), "the Add Remote Host button isn't shown with its tooltip", .{});
    verdict.check(13, Box.of(side.add_host, root).x >= Box.of(side.filter, root).right(), "the Add Remote Host button is not right of the filter", .{});
    const Deck = struct {
        fn images(lead: *c.GtkWidget) [3]*c.GtkWidget {
            const first = c.gtk_overlay_get_child(@ptrCast(lead)).?;
            const second = c.gtk_widget_get_next_sibling(first).?;
            const third = c.gtk_widget_get_next_sibling(second).?;
            return .{ first, c.gtk_widget_get_first_child(second).?, c.gtk_widget_get_first_child(third).? };
        }
        fn tile(image: *c.GtkWidget, name: [*:0]const u8) bool {
            return c.gtk_widget_has_css_class(image, "nom-tile") != 0 and c.gtk_widget_has_css_class(image, name) != 0;
        }
    };
    const claude = Deck.images(cells[5].lead.?);
    verdict.check(14, Deck.tile(claude[0], "nom-tile-agent"), "the agent's icon isn't on its tile", .{});
    const zsh = Deck.images(cells[6].lead.?);
    verdict.check(14, Deck.tile(zsh[0], "nom-tile-accent") and Deck.tile(zsh[1], "nom-tile-editor") and Deck.tile(zsh[2], "nom-tile-grey"), "the stack's tiles are not accent, editor and grey", .{});
    verdict.check(14, c.gtk_widget_has_css_class(Deck.images(cells[long_row].lead.?)[0], "nom-tile") == 0 and c.gtk_widget_has_css_class(Deck.images(cells[0].lead.?)[0], "nom-tile") == 0, "a plain icon is on a tile", .{});
    const sheet = c.gtk_css_provider_to_string(style.provider);
    defer c.g_free(sheet);
    inline for (comptime std.enums.values(@import("../desk/title.zig").Tile)) |tile| {
        verdict.check(14, (std.mem.indexOf(u8, std.mem.span(sheet), "image.nom-tile-" ++ @tagName(tile) ++ " {") != null) == (tile != .plain), "the {s} tile's rule is wrong in the stylesheet", .{@tagName(tile)});
    }
    for (cells, &literal) |cell, row| verdict.check(15, (c.gtk_widget_has_css_class(cell.row, "nom-row-hops") != 0) == row.hops, "row \"{s}\" {s} the hops class", .{ row.title, if (row.hops) "lacks" else "has" });
    try test_rig.Pixels.save(root, "sidebar-row-numbers-dark.png");

    const look: Look = .{ .verdict = &verdict, .root = root, .palette = palette };
    look.ink("a title at rest", cells[working_row].title, palette.soft);
    look.ink("the shown row's title", cells[shown_row].title, palette.title);
    look.ink("the shown session's heading", cells[1].title, palette.title);
    look.ink("another session's heading", cells[7].title, palette.quiet);
    look.ink("a tab's title on a host that is down", cells[stale_row].title, palette.quiet);
    look.greyText("a detached row", cells[detached_row].title, palette.quiet);
    look.greyText("the shown row", cells[shown_row].title, palette.soft);
    c.gtk_widget_set_state_flags(cells[agent_row].row, c.GTK_STATE_FLAG_PRELIGHT, 0);
    c.gtk_widget_set_state_flags(cells[working_row].row, c.GTK_STATE_FLAG_FOCUSED | c.GTK_STATE_FLAG_FOCUS_VISIBLE, 0);
    c.gtk_widget_set_state_flags(cells[shown_row].row, c.GTK_STATE_FLAG_FOCUSED | c.GTK_STATE_FLAG_FOCUS_VISIBLE, 0);
    look.ink("a title under the pointer", cells[agent_row].title, palette.title);
    {
        try test_rig.framesPainted(window);
        const frame = try look.pixels();
        defer frame.deinit();
        look.row(frame, "a row under the pointer", cells[agent_row].row, palette.sidebar, palette.sidebar);
        look.row(frame, "a row with the keyboard", cells[working_row].row, palette.accent, palette.sidebar);
        look.row(frame, "the shown row with the keyboard", cells[shown_row].row, palette.accent, palette.raised);
        look.tile(frame, "the agent's tile", cells[agent_row].lead.?, 0xc8683f);
        look.tile(frame, "the agent's tile on a host that is down", cells[stale_row].lead.?, mixed(0xc8683f, palette.sidebar, 50));
    }
    for ([_]usize{ agent_row, working_row, shown_row }) |i| c.gtk_widget_unset_state_flags(cells[i].row, c.GTK_STATE_FLAG_PRELIGHT | c.GTK_STATE_FLAG_FOCUSED | c.GTK_STATE_FLAG_FOCUS_VISIBLE);
    {
        try test_rig.framesPainted(window);
        const frame = try look.pixels();
        defer frame.deinit();
        look.row(frame, "a row at rest", cells[working_row].row, palette.sidebar, palette.sidebar);
        look.row(frame, "the shown row", cells[shown_row].row, palette.raised_line, palette.raised);
    }
    const agent_box = Box.of(cells[agent_row].row, root);
    verdict.check(17, Box.of(cells[agent_row + 1].row, root).y - agent_box.y == agent_box.h + 2, "two tab rows are {d} px apart, not 2", .{Box.of(cells[agent_row + 1].row, root).y - agent_box.bottom()});

    const long_turns = &side.cells.get(literal[agent_row].key).?.turns.?;
    const short_turns = &side.cells.get(literal[failed_row].key).?.turns.?;
    verdict.check(18, agent_box.h == Box.of(cells[long_row].row, root).h, "a row with a message is {d} px high, one without {d}", .{ agent_box.h, Box.of(cells[long_row].row, root).h });
    for ([_]usize{ agent_row, failed_row }, [_]*sidebar.Turns{ long_turns, short_turns }) |i, turns| {
        const title = Box.of(cells[i].title, root);
        const room = Box.of(turns.message.view, root);
        const message = Box.of(turns.message.text, root);
        verdict.check(18, std.meta.eql(title, room), "row {d}'s message has x {d} y {d} {d} by {d}, its title x {d} y {d} {d} by {d}", .{ i, room.x, room.y, room.w, room.h, title.x, title.y, title.w, title.h });
        verdict.check(18, message.y == title.y and message.h == title.h, "row {d}'s message stands at y {d} {d} px high, its title at y {d} {d} px high", .{ i, message.y, message.h, title.y, title.h });
        look.ink("a tab's message at rest", turns.message.text, palette.soft);
        verdict.check(18, emOf(turns.message.text) == emOf(cells[i].title), "row {d}'s message is {d} px text, its title {d} px", .{ i, emOf(turns.message.text), emOf(cells[i].title) });
    }
    const long_loop: Loop = .inTurn(&side, long_turns);
    long_loop.check(&verdict, "tab's message");
    verdict.check(16, c.gtk_test_accessible_has_role(@ptrCast(long_turns.message.second_copy), c.GTK_ACCESSIBLE_ROLE_NONE) != 0, "a screen reader is told a tab message's second copy", .{});

    short_turns.turn = null;
    const start = long_loop.begin(0);
    long_turns.turn = null;
    const long_turning: Turning = .{ .verdict = &verdict, .side = &side, .turns = long_turns, .row = agent_row };
    const short_turning: Turning = .{ .verdict = &verdict, .side = &side, .turns = short_turns, .row = failed_row };
    const round_ms: i64 = @intCast(marquee.rest_ms + long_loop.travelMs());
    const switches_ms = 4000 + std.mem.alignForwardAnyAlign(i64, round_ms, 2000);
    long_turning.at(start, "at 0 s", .title, 0);
    short_turning.at(start, "at 0 s", .title, 0);
    long_turning.at(start + 4000, "at 4 s", .message, 0);
    short_turning.at(start + 4000, "at 4 s", .message, 0);
    long_turning.at(start + 6000, "at 6 s", .message, 30);
    short_turning.at(start + 8000, "at 8 s", .title, 0);
    long_turning.at(start + 4000 + round_ms - 100, "at the end of its round", .message, long_loop.length() - 3);
    long_turning.at(start + switches_ms, "once round", .title, 0);

    var reworded_tab = literal;
    reworded_tab[agent_row].chip.msg = "Delete the 15 old files in config/themes and keep the rest?";
    const second_begin = long_loop.begin(3000);
    long_turning.at(second_begin, "2 s into its round", .message, 60);
    side.update(.{ .rows = &reworded_tab }, .empty, &palette);
    long_turning.at(second_begin + 1, "with new words", .message, 0);
    try test_rig.framesPainted(window);
    const starts_again = long_turns.turn.?.began_ms;
    verdict.check(18, starts_again > second_begin, "new words go on from where the old ones were", .{});
    long_turning.at(starts_again + 1000, "with new words, rested", .message, 0);
    long_turning.at(starts_again + 2000, "with new words, moving", .message, 30);
    const title_begins = long_loop.begin(0);
    long_turns.turn = .{ .began_ms = title_begins };
    long_turning.at(title_begins, "in its title's turn", .title, 0);
    side.update(list, .empty, &palette);
    try test_rig.framesPainted(window);
    long_turning.at(title_begins + 3999, "with new words in its title's turn", .title, 0);
    long_turning.at(title_begins + 4000, "with new words, after its title's turn", .message, 0);

    _ = Loop.inTurn(&side, short_turns).begin(3500);
    c.gtk_widget_set_margin_end(cells[failed_row].grid, 90);
    var narrowed: Painted = .{ .marquee = &short_turns.message };
    for (0..2) |_| try narrowed.watch(window);
    verdict.check(18, narrowed.doubled, "a message that lost its room doesn't go round", .{});
    verdict.check(18, narrowed.furthest == 0, "a message that lost its room was painted {d} px along", .{narrowed.furthest});
    c.gtk_widget_set_margin_end(cells[failed_row].grid, 0);

    var shown_blocked = literal;
    shown_blocked[agent_row].shown = true;
    for ([_][]const rows.Row{ &literal, &shown_blocked }) |faded| {
        side.update(.{ .rows = faded }, .empty, &palette);
        try test_rig.framesPainted(window);
        try checkFades(look, window, long_loop, if (faded[agent_row].shown) palette.raised else palette.sidebar);
    }
    look.ink("the shown tab's message", long_turns.message.text, palette.title);

    side.update(.{ .rows = &no_messages }, .empty, &palette);
    try test_pointer.spinUntil(&side, marqueesStopped);
    verdict.check(18, c.gtk_widget_get_opacity(long_turns.title) == 1, "a tab whose message went keeps its title hidden", .{});
    verdict.check(18, c.gtk_widget_get_visible(long_turns.message.view) == 0, "a tab with no message keeps its room for one", .{});
    side.update(list, .empty, &palette);
    try test_pointer.spinUntil(&side, marqueesRun);
    try test_rig.framesPainted(window);
    verdict.check(18, !messageShows(long_turns), "a tab blocked again starts with its message", .{});
    long_turns.turn = .{ .began_ms = long_loop.begin(0) - marquee.turn_ms + 100 };
    try test_pointer.spinUntil(long_turns, messageShows);
    c.gtk_widget_set_visible(side.root, 0);
    try test_pointer.spinUntil(&side, marqueesStopped);
    c.gtk_widget_set_visible(side.root, 1);
    try test_pointer.spinUntil(&side, marqueesRun);

    side.update(list, .full, &palette);
    try test_rig.framesPainted(window);
    var digit: [2]u8 = undefined;
    checkEnds(&verdict, 5, "lit tabs", &cells, &literal, .full, spacing, root);
    for (cells, titles, 0..) |cell, before, i| {
        const after = Box.of(cell.title, root);
        // Only an end that takes the room back may narrow a title.
        const kept = i == muted_working_row or (rows.end(&literal[i], .empty, cell.hovered()) == .none and rows.end(&literal[i], .full, cell.hovered()) == .none);
        verdict.check(5, before.x == after.x and before.y == after.y and before.h == after.h and (!kept or before.w == after.w), "row {d}'s title moved from x {d} y {d} width {d} height {d} to x {d} y {d} width {d} height {d} when the digits lit", .{ i, before.x, before.y, before.w, before.h, after.x, after.y, after.w, after.h });
        if (c.gtk_widget_get_visible(cell.end) != 0 and i != muted_working_row) {
            const end = Box.of(cell.end, root);
            verdict.check(1, end.x == end0.x and end.w == end0.w, "with the digits lit, row {d}'s end stack is at x {d} width {d}, the working row's was at x {d} width {d}", .{ i, end.x, end.w, end0.x, end0.w });
        }
        const want = switch (rows.end(&literal[i], .full, cell.hovered())) {
            inline else => |_, tag| @tagName(tag),
        };
        verdict.check(5, std.mem.eql(u8, pageOf(cell.end), want), "row {d}'s end shows \"{s}\", not \"{s}\"", .{ i, pageOf(cell.end), want });
        if (literal[i].ordinal == 0) continue;
        const number = c.gtk_stack_get_child_by_name(@ptrCast(cell.end), "number").?;
        const text = std.mem.span(c.gtk_label_get_text(@ptrCast(number)));
        const ordinal = std.fmt.bufPrint(&digit, "{d}", .{literal[i].ordinal}) catch unreachable;
        verdict.check(5, std.mem.eql(u8, pageOf(cell.end), "number") and std.mem.eql(u8, text, ordinal), "row {d} shows \"{s}\" on its \"{s}\" page, not its number {s}", .{ i, text, pageOf(cell.end), ordinal });
    }
    look.ink("a tab's number", c.gtk_stack_get_child_by_name(@ptrCast(cells[agent_row].end), "number").?, palette.quiet);
    look.ink("the shown tab's number", c.gtk_stack_get_child_by_name(@ptrCast(cells[shown_row].end), "number").?, palette.soft);
    try test_rig.Pixels.save(root, "sidebar-row-numbers-lit.png");

    side.update(list, .empty, &palette);
    try test_rig.framesPainted(window);
    verdict.check(6, std.mem.eql(u8, pageOf(cells[working_row].end), "working"), "the working row shows \"{s}\" once the digits went", .{pageOf(cells[working_row].end)});
    verdict.check(6, std.mem.eql(u8, pageOf(cells[muted_row].end), "muted"), "the muted row shows \"{s}\" once the digits went", .{pageOf(cells[muted_row].end)});
    verdict.check(19, std.mem.eql(u8, pageOf(cells[muted_working_row].end), "working"), "the muted working row shows \"{s}\"", .{pageOf(cells[muted_working_row].end)});
    verdict.check(19, c.gtk_widget_get_visible(marksOf(cells[working_row].end).speaker) == 0, "a working row that isn't muted keeps room for a speaker", .{});
    const speaker_w = Box.of(c.gtk_stack_get_visible_child(@ptrCast(cells[muted_row].end)).?, root).w;
    const dots_w = Box.of(marksOf(cells[working_row].end).dots, root).w;
    checkMarks(&verdict, cells[muted_working_row], speaker_w, dots_w, root);
    var stopped = literal;
    stopped[muted_working_row].rest = .none;
    side.update(.{ .rows = &stopped }, .empty, &palette);
    try test_rig.framesPainted(window);
    const rejoined = Box.of(cells[muted_working_row].end, root);
    verdict.check(19, rejoined.x == end0.x and rejoined.w == end0.w, "a muted row that stopped working has its end at x {d} width {d}, not in the column at x {d} width {d}", .{ rejoined.x, rejoined.w, end0.x, end0.w });
    side.update(list, .empty, &palette);
    try test_rig.framesPainted(window);
    verdict.check(6, std.mem.eql(u8, pageOf(cells[folded_row].end), "fold"), "the collapsed host shows \"{s}\" once the digits went", .{pageOf(cells[folded_row].end)});
    const fold_page = c.gtk_stack_get_child_by_name(@ptrCast(cells[folded_row].end), "fold").?;
    const plus = c.gtk_widget_get_first_child(fold_page).?;
    const chevron = c.gtk_widget_get_next_sibling(plus).?;
    const icon = c.gtk_button_get_icon_name(@ptrCast(chevron));
    const icon_name: []const u8 = if (icon != null) std.mem.span(icon) else "";
    verdict.check(6, std.mem.eql(u8, icon_name, "pan-end-symbolic"), "the collapsed host's chevron is \"{s}\"", .{icon_name});
    verdict.check(6, c.gtk_widget_get_visible(plus) == 0, "the host's fold page shows a ⊕", .{});
    checkEnds(&verdict, 6, "tabs again", &cells, &literal, .empty, spacing, root);

    const Hop = struct {
        moving: *c.GtkWidget,
        still: *c.GtkWidget,
        root: *c.GtkWidget,
        moving_rest: f32,
        still_rest: f32,
        still_moved: bool = false,

        fn reached(self: *@This()) bool {
            if (@abs(Box.of(self.still, self.root).y - self.still_rest) > 0.01) self.still_moved = true;
            return self.moving_rest - Box.of(self.moving, self.root).y >= 2;
        }
    };
    var hop: Hop = .{ .moving = claude[0], .still = Deck.images(cells[long_row].lead.?)[0], .root = root, .moving_rest = Box.of(claude[0], root).y, .still_rest = Box.of(Deck.images(cells[long_row].lead.?)[0], root).y };
    test_rig.animations(true);
    test_pointer.spinUntil(&hop, Hop.reached) catch |err| verdict.check(15, false, "the blocked row's icon never rose 2 px: {s}", .{@errorName(err)});
    test_rig.animations(false);
    verdict.check(15, !hop.still_moved, "an icon on a row without the class moved", .{});

    side.update(.{ .columns = .{ .second = true }, .rows = &activity }, .empty, &palette);
    try test_rig.framesPainted(window);
    var items: [activity.len]Cells = undefined;
    for (&items, 0..) |*cell, i| cell.* = Cells.at(side.list, &activity, i);
    const item_end0 = Box.of(items[working_item].end, root);
    verdict.check(8, item_end0.w > 0 and item_end0.x == end0.x and item_end0.w == end0.w, "the working item's end stack is at x {d} width {d}, the working tab's was at x {d} width {d}", .{ item_end0.x, item_end0.w, end0.x, end0.w });
    for (items, 0..) |cell, i| {
        if (activity[i].key.kind != .item) continue;
        const title = Box.of(cell.title, root);
        const second = Box.of(cell.second.?, root);
        const age = Box.of(c.gtk_widget_get_last_child(cell.second.?).?, root);
        const right = Box.of(cell.grid, root).right();
        verdict.check(8, second.h > 0 and second.x == title.x and second.right() == right and second.y >= title.bottom(), "Activity row {d}'s line 1 is at x {d} y {d} ending at x {d}, under a title at x {d} ending at y {d} in a row ending at x {d}", .{ i, second.x, second.y, second.right(), title.x, title.bottom(), right });
        const lead = Box.of(cell.lead.?, root);
        verdict.check(8, @abs((lead.y + lead.bottom()) - (title.y + second.bottom())) <= 2, "Activity row {d}'s icon is at y {d} to {d}, not in the middle of its two lines at y {d} to {d}", .{ i, lead.y, lead.bottom(), title.y, second.bottom() });
        const chip = Box.of(cell.chip.?, root);
        if (activity[i].age.len > 0) verdict.check(8, age.w > 0 and age.right() == second.right(), "Activity row {d}'s age ends at x {d}, its line 1 at x {d}", .{ i, age.right(), second.right() });
        if (activity[i].chip.msg.len == 0) continue;
        verdict.check(8, @abs(chip.x - title.x) < 1 and chip.y >= second.bottom(), "Activity row {d}'s chip is at x {d} y {d}, under line 1 ending at y {d} and a title at x {d}", .{ i, chip.x, chip.y, second.bottom(), title.x });
        if (activity[i].chip.shape == .box) verdict.check(8, @abs(chip.right() - right) < 1, "Activity row {d}'s box ends at x {d}, its row at x {d}", .{ i, chip.right(), right });
        if (i == working_item) verdict.check(8, chip.right() < title.x + title.w / 2, "a short message's pill ends at x {d}, past the middle of its title's room", .{chip.right()});
    }
    checkEnds(&verdict, 8, "Activity", &items, &activity, .empty, spacing, root);
    checkEllipsis(&verdict, 8, "Activity title", items[long_item].title);
    checkDots(&verdict, &items, &activity, palette);
    checkCentred(&verdict, "Activity", &items, root);
    look.ink("a second line at rest", side.cells.get(activity[working_item].key).?.line.?.text.text, palette.quiet);
    look.ink("the shown row's second line", side.cells.get(activity[cut_item].key).?.line.?.text.text, palette.soft);
    look.ink("an age", side.cells.get(activity[scrolling_item].key).?.line.?.age, palette.quiet);
    look.ink("a message", side.cells.get(activity[working_item].key).?.chip.?.msg.text, palette.soft);
    look.ink("a group's heading", items[0].title, palette.quiet);
    {
        const frame = try look.pixels();
        defer frame.deinit();
        for ([_]usize{ scrolling_item, working_item, cut_item }) |i| {
            const box = Box.of(items[i].chip.?, root);
            look.painted(frame, "a message's fill", box.x + box.w / 2, box.y + 1, if (activity[i].shown) palette.raised_pill else palette.pill);
        }
    }
    const looping = &side.cells.get(activity[scrolling_item].key).?.chip.?.msg;
    const cut = &side.cells.get(activity[cut_item].key).?.chip.?.msg;
    const short = &side.cells.get(activity[working_item].key).?.chip.?.msg;
    const second_line = &side.cells.get(activity[second_line_item].key).?.line.?.text;
    (Loop{ .side = &side, .marquee = looping }).check(&verdict, "chip's message");
    (Loop{ .side = &side, .marquee = second_line }).check(&verdict, "second line's message");
    verdict.check(16, marqueesRun(&side), "a long message shows and nothing moves it", .{});
    try checkFades(look, window, .{ .side = &side, .marquee = looping }, palette.pill);
    try checkFades(look, window, .{ .side = &side, .marquee = second_line }, palette.sidebar);
    verdict.check(16, c.pango_layout_is_ellipsized(c.gtk_label_get_layout(@ptrCast(cut.text))) != 0, "a message that may not scroll isn't cut", .{});
    verdict.check(16, c.gtk_widget_get_visible(cut.second_copy) == 0, "a message that may not scroll shows its second copy", .{});
    verdict.check(16, c.gtk_widget_get_visible(short.second_copy) == 0, "a message that fits shows its second copy", .{});
    const message = Box.of(looping.view, root);
    const under_pointer = c.gtk_widget_pick(root, message.x + message.w / 2, message.y + message.h / 2, c.GTK_PICK_DEFAULT);
    verdict.check(16, under_pointer == items[scrolling_item].chip.?, "the message takes the pointer, and a trackpad's scroll with it, from the list", .{});

    looping.began_ms = 7;
    side.update(.{ .columns = .{ .second = true }, .rows = &activity }, .empty, &palette);
    verdict.check(16, looping.began_ms == 7, "the same words started again", .{});
    var reworded = activity;
    reworded[scrolling_item].chip.msg = "Another message long enough that the row has to move it along to say the whole of it?";
    _ = (Loop{ .side = &side, .marquee = looping }).at(marquee.rest_ms + 1000);
    side.update(.{ .columns = .{ .second = true }, .rows = &reworded }, .empty, &palette);
    verdict.check(16, looping.began_ms == null, "new words went on from the old ones' place", .{});
    var renewed: Painted = .{ .marquee = looping };
    try renewed.watch(window);
    verdict.check(16, renewed.furthest == 0, "new words were painted {d} px along", .{renewed.furthest});

    var growing = activity;
    growing[working_item].chip.msg = "Reading";
    side.update(.{ .columns = .{ .second = true }, .rows = &growing }, .empty, &palette);
    try test_rig.framesPainted(window);
    growing[working_item].chip.msg = "Reading a.zig";
    side.update(.{ .columns = .{ .second = true }, .rows = &growing }, .empty, &palette);
    var grown: Painted = .{ .marquee = short };
    try grown.watch(window);
    const grown_natural = (Loop{ .side = &side, .marquee = short }).natural();
    verdict.check(16, !grown.doubled, "a message that got longer, and still fits, was painted twice", .{});
    verdict.check(16, @as(f64, @floatFromInt(grown.widest)) == grown_natural, "a message that got longer, and still fits, was painted {d} px wide, not {d}", .{ grown.widest, grown_natural });

    c.gtk_widget_set_visible(side.root, 0);
    try test_pointer.spinUntil(&side, marqueesStopped);
    side.update(.{ .columns = .{ .second = true }, .rows = &activity }, .empty, &palette);
    verdict.check(16, marqueesStopped(&side), "a list that doesn't show runs its messages", .{});
    c.gtk_widget_set_visible(side.root, 1);
    try test_pointer.spinUntil(&side, marqueesRun);
    try test_rig.framesPainted(window);
    var short_only = activity;
    short_only[scrolling_item].chip.msg = "Allow edit?";
    short_only[second_line_item].second = "Linking";
    side.update(.{ .columns = .{ .second = true }, .rows = &short_only }, .empty, &palette);
    try test_pointer.spinUntil(&side, marqueesStopped);
    const below_the_fold = no_messages ++ activity;
    side.update(.{ .columns = .{ .second = true }, .rows = &below_the_fold }, .empty, &palette);
    try test_rig.framesPainted(window);
    try test_pointer.spinUntil(&side, marqueesStopped);
    const view = c.gtk_widget_get_ancestor(side.list, c.gtk_scrolled_window_get_type()).?;
    const partway = no_messages[0 .. shown_row + 1].* ++ activity;
    const moved_up = partway ++ no_messages[shown_row + 1 ..].*;
    for ([_]struct { []const rows.Row, []const u8 }{ .{ &moved_up, "moved up into view" }, .{ &partway, "lost rows above it" } }) |into_view| {
        side.update(.{ .columns = .{ .second = true }, .rows = into_view[0] }, .empty, &palette);
        try test_rig.framesPainted(window);
        verdict.check(16, marqueesRun(&side), "a long message that {s} stands still", .{into_view[1]});
        side.update(.{ .columns = .{ .second = true }, .rows = &below_the_fold }, .empty, &palette);
        try test_pointer.spinUntil(&side, marqueesStopped);
    }
    side.update(.{ .columns = .{ .second = true }, .rows = &partway }, .empty, &palette);
    c.gtk_widget_set_margin_bottom(view, c.gtk_widget_get_height(view) - 60);
    try test_rig.framesPainted(window);
    try test_pointer.spinUntil(&side, marqueesStopped);
    c.gtk_widget_set_margin_bottom(view, 0);
    try test_rig.framesPainted(window);
    verdict.check(16, marqueesRun(&side), "a long message a taller list shows stands still", .{});
    side.update(.{ .columns = .{ .second = true }, .rows = &below_the_fold }, .empty, &palette);
    try test_rig.framesPainted(window);
    try test_pointer.spinUntil(&side, marqueesStopped);
    const down_the_list = c.gtk_scrolled_window_get_vadjustment(@ptrCast(view));
    c.gtk_adjustment_set_value(down_the_list, 10_000);
    try test_pointer.spinUntil(&side, marqueesRun);
    c.gtk_adjustment_set_value(down_the_list, 0);
    side.update(.{ .columns = .{ .second = true }, .rows = &activity }, .empty, &palette);
    try test_rig.framesPainted(window);
    for (&items, 0..) |*cell, i| cell.* = Cells.at(side.list, &activity, i);
    try test_rig.Pixels.save(root, "sidebar-activity.png");

    test_rig.animations(true);
    defer test_rig.animations(false);
    var pulse: Pulse = .of(items[working_item].end, palette.quiet);
    test_pointer.spinUntil(&pulse, Pulse.reached) catch |err| verdict.check(10, false, "the working mark's lit dot stepped right {d} times and elsewhere {d} times before {s}", .{ pulse.rightward, pulse.other, @errorName(err) });
    verdict.check(10, pulse.other == 0, "the working mark's lit dot moved other than one dot right {d} times", .{pulse.other});
    verdict.check(10, css_errors == 0, "the chrome's CSS has {d} parse errors", .{css_errors});
    verdict.check(10, std.mem.eql(u8, pageOf(items[working_item].end), "working"), "the working item shows \"{s}\"", .{pageOf(items[working_item].end)});

    const late_item = working_item + 2;
    var staggered = activity;
    staggered[working_item].muted = true;
    for ([_]?usize{ null, working_item, late_item }) |starting| {
        if (starting) |i| staggered[i].rest = .working else staggered[working_item].rest = .none;
        side.update(.{ .columns = .{ .second = true }, .rows = &staggered }, .empty, &palette);
        try test_rig.framesPainted(window);
        if (starting != working_item) continue;
        var one_step: Pulse = .of(items[working_item].end, palette.quiet);
        one_step.steps = 1;
        try test_pointer.spinUntil(&one_step, Pulse.reached);
    }
    var beat: Beat = .{ .pulses = .{ .of(items[working_item].end, palette.quiet), .of(items[late_item].end, palette.quiet) } };
    try test_pointer.spinUntil(&beat, Beat.reached);
    verdict.check(10, beat.apart == 0, "two rows that started working at different times pulse apart, seen {d} times", .{beat.apart});
    var frames: stats_overlay.Frames = .{};
    frames.follow(window);
    try rowsTravel(window, &side, &palette, &frames.count);
    try verdict.end();
}

/// Counts the seat keyboard's modifier-state notifications. The window
/// connected before this does, so its update has run by the time a count is
/// seen.
const Modifiers = struct {
    keyboard: *c.GdkDevice,
    notified: u32 = 0,

    fn onNotify(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const self: *Modifiers = @ptrCast(@alignCast(data.?));
        self.notified += 1;
    }

    fn altHeld(self: *const Modifiers) bool {
        return c.gdk_device_get_modifier_state(self.keyboard) & c.GDK_ALT_MASK != 0;
    }
};

const AltSeen = struct {
    modifiers: *const Modifiers,
    before: u32,
    want: bool,

    fn reached(self: AltSeen) bool {
        return self.modifiers.notified > self.before and self.modifiers.altHeld() == self.want;
    }
};

/// The rig's Alt key, Go to Tab's modifier. A test that fails with it held
/// lets it go, so no later test starts with it down.
const Alt = struct {
    keyboard: test_keyboard.Keyboard,
    modifiers: *const Modifiers,
    held: bool = false,

    fn press(self: *Alt) !void {
        const before = self.modifiers.notified;
        try self.keyboard.hold("alt");
        self.held = true;
        try test_pointer.spinUntil(AltSeen{ .modifiers = self.modifiers, .before = before, .want = true }, AltSeen.reached);
    }

    fn lift(self: *Alt) !void {
        const before = self.modifiers.notified;
        try self.keyboard.lift("alt");
        self.held = false;
        try test_pointer.spinUntil(AltSeen{ .modifiers = self.modifiers, .before = before, .want = false }, AltSeen.reached);
    }

    fn release(self: *Alt) void {
        if (self.held) self.keyboard.lift("alt") catch {};
    }
};

/// The shown tab rows of the real window's sidebar: a host, a session, then
/// these five tabs, the third working.
const window_tabs = [_]fixture.TabSpec{
    .{ .n = 1, .label = "editor", .process = "nvim" },
    .{ .n = 2, .label = "shell", .process = "zsh" },
    .{ .n = 3, .label = "build", .process = "cargo", .state = .working },
    .{ .n = 4, .label = "monitor", .process = "htop" },
    .{ .n = 5, .label = "notes", .process = "nvim" },
};
const window_head_rows = 2;
const window_working_row = window_head_rows + 2;

fn endPageAt(win: *Window, i: usize) []const u8 {
    return pageOf((test_rig.cellOf(win, win.listed.rows[i].key) orelse return "none").stack);
}

fn wantedEnd(i: usize, lit: bool) []const u8 {
    if (i < window_head_rows) return "none";
    if (lit) return "number";
    return if (i == window_working_row) "working" else "none";
}

const EndsAre = struct {
    win: *Window,
    lit: bool,

    fn reached(self: EndsAre) bool {
        for (0..window_head_rows + window_tabs.len) |i| if (!std.mem.eql(u8, endPageAt(self.win, i), wantedEnd(i, self.lit))) return false;
        return true;
    }

    fn expect(self: EndsAre) !void {
        if (self.reached()) return;
        for (0..window_head_rows + window_tabs.len) |i| std.debug.print("row {d} shows \"{s}\"; wanted \"{s}\" with the digits {s}\n", .{ i, endPageAt(self.win, i), wantedEnd(i, self.lit), if (self.lit) "lit" else "dark" });
        return error.TestUnexpectedResult;
    }
};

const PopoverUp = struct {
    window: *Window,

    fn reached(self: PopoverUp) bool {
        return (c.gtk_widget_get_mapped(self.window.popovers.menu) != 0 or c.gtk_widget_get_mapped(self.window.popovers.ask) != 0) and c.gtk_window_is_active(@ptrCast(self.window.window)) != 0;
    }
};

/// A window over a fixture store holding the host box and its session work,
/// shown and active.
const Shown = struct {
    app: *c.AdwApplication,
    fx: fixture.Fixture,
    save: Save,
    win: *Window,

    fn start(self: *Shown, app_id: [*:0]const u8) !void {
        c.adw_init();
        test_rig.animations(false);
        self.app = c.adw_application_new(app_id, c.G_APPLICATION_NON_UNIQUE).?;
        try testing.expect(c.g_application_register(@ptrCast(self.app), null, null) != 0);
        self.fx.init();
        const host = try self.fx.host("box", .up);
        _ = try self.fx.session(host, 1, "work", &window_tabs);
        self.save.init(std.heap.c_allocator, @ptrCast(self.app));
        self.win = try Window.create(std.heap.c_allocator, self.app, &self.fx.store, &self.save, test_rig.deaf, test_rig.no_devices);
        g.connect(self.app, "window-removed", &test_rig.windowRemoved, self.win);
        self.win.refresh();
        try test_pointer.spinUntil(self.win.window, test_rig.windowActive);
    }

    fn deinit(self: *Shown) void {
        test_pointer.spinUntil(@as(*const Save, &self.save), test_rig.allSaved) catch @panic("prefs.json's last write never landed");
        self.save.deinit();
        self.fx.deinit();
        g.unref(self.app);
    }
};

test "Alt held on a real window lights the digits of the sidebar's tabs or the tab bar's; released, or under the palette or a popover, they go dark; the Activity actions, another client's too, switch the list through its button" {
    // The seat has a keyboard only once the virtual one exists, and a window
    // is active only with one.
    const keyboard = try test_keyboard.Keyboard.start();
    defer keyboard.stop();
    var shown: Shown = undefined;
    try shown.start("dev.nom.Test");
    defer shown.deinit();
    const win = shown.win;
    errdefer c.gtk_window_destroy(@ptrCast(win.window));
    const fx = &shown.fx;
    const list = win.sidebar.list;
    const dark: EndsAre = .{ .win = win, .lit = false };
    const lit: EndsAre = .{ .win = win, .lit = true };
    try dark.expect();

    const display = c.gtk_widget_get_display(win.window).?;
    const seat = c.gdk_display_get_default_seat(display).?;
    var modifiers: Modifiers = .{ .keyboard = c.gdk_seat_get_keyboard(seat).? };
    modifiers_mod.watch(display, &Modifiers.onNotify, &modifiers);
    defer modifiers_mod.unwatch(display, &modifiers);
    var held: Alt = .{ .keyboard = keyboard, .modifiers = &modifiers };
    defer held.release();

    try held.press();
    try lit.expect();
    try test_rig.framesPainted(win.window);
    try test_rig.Pixels.save(win.sidebar.root, "sidebar-row-numbers-alt-held.png");

    // A palette takes every chord but its own: the digits go and come back
    // with it, Alt held throughout.
    win.palette.openText(.rows, "Rename", .{});
    try dark.expect();
    win.palette.close();
    try lit.expect();

    // A popover takes the keys before the window hears them, though the
    // window stays active. The first tab row's menu, drawn from its GMenu:
    // each item's chord beside it.
    const first_tab = c.gtk_list_box_get_row_at_index(@ptrCast(list), window_head_rows).?;
    const first_key = win.listed.rows[window_head_rows].key;
    _ = win.sidebar.calls.event(win.sidebar.calls.ctx, .{ .menu = .{ .key = first_key, .at = .{ .widget = @ptrCast(first_tab) } } });
    try test_pointer.spinUntil(PopoverUp{ .window = win }, PopoverUp.reached);
    try dark.expect();
    try test_rig.framesPainted(win.window);
    const under = try test_rig.boundsIn(@ptrCast(first_tab), win.window);
    try testing.expect((try test_rig.placedAt(win, win.popovers.menu)).origin.y >= under.origin.y + under.size.height - 1);
    const chord_shown = test_rig.find(test_rig.find(win.popovers.menu, .{ .item = "Mark as Unread" }).?, .{ .label = "Ctrl+Shift+Alt+U" }) orelse return error.TestNoChord;
    try testing.expectEqual(win.chrome().chromePalette().muted, colourOf(chord_shown));
    for ([_][2][]const u8{ .{ "Move Tab Up", "Ctrl+Shift+Page Up" }, .{ "Close Tab", "Ctrl+Shift+Alt+W" } }) |chord| {
        const item = test_rig.find(win.popovers.menu, .{ .item = chord[0] }) orelse return error.TestNoItem;
        errdefer std.debug.print("the menu item {s}\n", .{chord[0]});
        try testing.expect(test_rig.says(item, chord[1]));
    }
    win.popovers.close(.menu);
    try test_pointer.spinUntil(lit, EndsAre.reached);
    win.popovers.openAsk(.{ .widget = list }, c.gtk_label_new("ask").?);
    try test_pointer.spinUntil(PopoverUp{ .window = win }, PopoverUp.reached);
    try dark.expect();
    win.popovers.close(.ask);
    try test_pointer.spinUntil(lit, EndsAre.reached);

    _ = try win.place.show(fx.store.hosts.items[0].key.?, api.testId(api.SessionId, 1), true);
    layOut(win, .above, .always);
    try lit.expect();
    try held.lift();
    try dark.expect();
    layOut(win, .left, .always);
    try test_rig.framesPainted(win.window);
    try test_rig.Pixels.save(win.sidebar.root, "sidebar-row-numbers-alt-released.png");

    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try pointer.hover(@ptrCast(first_tab));
    win.run(.{ .action = .activity_toggle });
    win.run(.{ .action = .activity_toggle });
    // Show Activity by Session and by Priority and Toggle Activity go through
    // the Activity button: the host's line heads the list, the tabs come
    // back, the grouping stays for the next time, and by priority a group
    // heads it. Another client's Toggle Activity acts whatever host the
    // window shows, and the ages stop ticking with the list. Shown on a
    // hidden sidebar, Activity reveals it.
    const button: *c.GtkToggleButton = @ptrCast(win.sidebar.activity);
    win.toggleSidebar();
    win.run(.{ .action = .activity_by_session });
    try testing.expect(win.choices.sidebar);
    try testing.expect(c.gtk_toggle_button_get_active(button) != 0);
    try testing.expect(win.listed.rows[0].key.kind == .host and win.listed.rows[2].key.kind == .item);
    win.run(.{ .action = .activity_toggle });
    try testing.expect(c.gtk_toggle_button_get_active(button) == 0 and win.listed.rows[2].key.kind == .tab);
    win.run(.{ .action = .activity_toggle });
    try testing.expect(win.choices.mode == .activity and win.listed.rows[0].key.kind == .host);
    win.run(.{ .action = .activity_by_priority });
    try testing.expect(win.choices.mode == .activity and win.listed.rows[0].key.kind == .group and win.ages_source != 0);
    const far = try fx.host("far", .up);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const toggle = try std.json.parseFromSliceLeaky(prompts.Perform, arena.allocator(), "{\"call_id\":\"p1\",\"action\":\"client.sidebar.activity.toggle\"}", .{});
    try testing.expectEqual(@as(?[2][]const u8, null), win.perform(far, toggle, arena.allocator()));
    try testing.expect(c.gtk_toggle_button_get_active(button) == 0 and win.choices.mode != .activity and win.ages_source == 0);

    const resting_row = c.gtk_list_box_get_row_at_index(@ptrCast(list), window_head_rows).?;
    try pointer.hover(@ptrCast(resting_row));
    try testing.expect(std.meta.eql(win.hover.on(), first_key));
    const session = fx.store.hosts.items[0].views.get(api.testId(api.SessionId, 1)).?.held.?;
    session.view.windows = session.view.windows.?[1..];
    win.refresh();
    try testing.expectEqual(@as(?rows.Key, null), win.hover.on());

    // The keyboard outlives the window: its watch goes with the window.
    c.gtk_window_destroy(@ptrCast(win.window));
    try testing.expectEqual(@as(c.gulong, 0), c.g_signal_handler_find(@ptrCast(modifiers.keyboard), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, win));
}

const WidthIs = struct {
    win: *Window,
    want: u16,

    fn reached(self: WidthIs) bool {
        return self.win.sidebar.width() == self.want and c.gtk_widget_get_width(self.win.sidebar.root) == self.want;
    }
};

const SavedWidth = struct {
    path: []const u8,
    want: []const u8,

    fn reached(self: SavedWidth) bool {
        const saved = std.Io.Dir.cwd().readFileAlloc(os.io(), self.path, testing.allocator, .limited(1 << 20)) catch return false;
        defer testing.allocator.free(saved);
        return std.mem.indexOf(u8, saved, self.want) != null;
    }
};

fn layOut(win: *Window, layout: config.ToolbarLayout, behaviour: config.TitleRow) void {
    win.cfg.config.sidebar.layout = layout;
    win.cfg.config.sidebar.title_row = behaviour;
    win.settleLayout();
    win.refresh();
}

fn rowOpen(win: *Window) bool {
    const row = if (win.cfg.config.sidebar.layout == .above) win.bar.root else win.sidebar.title_row;
    return c.gtk_revealer_get_reveal_child(@ptrCast(row)) != 0;
}

fn expectRowAfter(win: *Window, ms: u64, open: bool) !void {
    test_rig.clock_ms += ms;
    win.titleTick();
    try testing.expectEqual(open, rowOpen(win));
}

test "the sidebar's frame: its edge, in the gap at the panes' left with no tint, leaves a press on a palette row over it to the row, and drags the panes' edge and the width from 170 to 485 and prefs keep it; Down from the filter puts the keyboard on the first match, in the accent colour; the eye's dot shows while a tab needs attention, and the hidden sidebar's toggle a dot with the count in the window's title; with the toolbar above, the bar has the window's width and the panes the rest, on hover it slides over them without moving one and stays while its menu is open or a tab is dragged, Hidden shows it only for Reveal Toolbar, and in a narrow window the shown tab stays in view as tabs come and go; the accent tile draws its text in the colour the palette pairs with its background, in either scheme" {
    const keyboard = try test_keyboard.Keyboard.start();
    defer keyboard.stop();
    var shown: Shown = undefined;
    try shown.start("dev.nom.TestFrame");
    defer shown.deinit();
    const win = shown.win;
    errdefer c.gtk_window_destroy(@ptrCast(win.window));
    const host = shown.fx.store.hosts.items[0];
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();

    for ([_]*c.GtkWidget{ win.sidebar.activity, win.sidebar.new_session, win.sidebar.add_host, win.sidebar.host_menu }) |button| {
        try testing.expect(c.gtk_widget_get_mapped(button) != 0 and c.gtk_widget_get_tooltip_text(button) != null);
    }
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.eye_dot) == 0);
    win.sidebar.setBadge(2);
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.eye_dot) != 0);
    win.sidebar.setBadge(0);
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.eye_dot) == 0);

    const y: f32 = 200;
    const over = c.gtk_event_controller_motion_new().?;
    c.gtk_widget_add_controller(win.sidebar.edge, over);
    try test_pointer.spinUntil(win.sidebar.edge, test_rig.laid);
    const edge = try test_rig.boundsIn(win.sidebar.edge, win.window);
    try testing.expectEqual(c.graphene_rect_t{ .origin = .{ .x = 240, .y = 0 }, .size = .{ .width = 10, .height = @floatFromInt(c.gtk_widget_get_height(win.window)) } }, edge);
    try pointer.moveTo(win.sidebar.edge, 5, y);
    try test_pointer.waitContains(over, true);
    try test_rig.expectUntinted(win, win.sidebar.edge);
    try pointer.press();
    try pointer.moveTo(win.window, 700, y);
    try test_pointer.spinUntil(WidthIs{ .win = win, .want = 485 }, WidthIs.reached);
    try test_rig.expectUntinted(win, win.sidebar.edge);
    const panes = try test_rig.boundsIn(win.stack, win.window);
    try testing.expectEqual(@as(f32, 485), panes.origin.x);
    try pointer.release();
    try pointer.moveOff();
    try test_pointer.waitContains(over, false);
    try pointer.moveTo(win.sidebar.edge, 5, y);
    try test_pointer.waitContains(over, true);
    try pointer.press();
    try pointer.moveTo(win.window, 5, y);
    try test_pointer.spinUntil(WidthIs{ .win = win, .want = 170 }, WidthIs.reached);
    try pointer.release();
    try pointer.moveOff();
    try test_pointer.spinUntil(SavedWidth{ .path = win.prefs_save.path.?, .want = "\"width\":170" }, SavedWidth.reached);
    win.sidebar.setWidth(300);
    try test_pointer.spinUntil(WidthIs{ .win = win, .want = 300 }, WidthIs.reached);
    const ridge: f32 = 305;
    const PaletteShut = struct {
        fn reached(w: *Window) bool {
            return !w.palette.open;
        }
    };
    const Unmapped = struct {
        fn reached(w: *c.GtkWidget) bool {
            return c.gtk_widget_get_mapped(w) == 0;
        }
    };
    win.run(.{ .action = .palette_toggle });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), "reveal toolbar");
    const row: *c.GtkWidget = @ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 0) orelse return error.TestNoRow);
    try test_pointer.spinUntil(row, test_rig.laid);
    const row_at = try test_rig.boundsIn(row, win.window);
    try testing.expect(row_at.origin.x < ridge);
    try testing.expect(row_at.origin.x + row_at.size.width > ridge);
    try pointer.moveTo(win.window, ridge, row_at.origin.y + row_at.size.height / 2);
    try pointer.press();
    try pointer.release();
    try test_pointer.spinUntil(win, PaletteShut.reached);
    try testing.expectEqual(@as(u16, 300), win.sidebar.width());
    try test_pointer.spinUntil(win.palette.root, Unmapped.reached);

    const text: *c.GtkWidget = @ptrCast(@alignCast(c.gtk_editable_get_delegate(@ptrCast(win.sidebar.filter)).?));
    const text_start = (try test_rig.boundsIn(text, win.window)).origin.x - (try test_rig.boundsIn(win.sidebar.filter, win.window)).origin.x;
    try testing.expectEqual(@as(f32, 9), text_start);
    _ = c.gtk_widget_grab_focus(win.sidebar.filter);
    c.gtk_editable_set_text(@ptrCast(win.sidebar.filter), "build");
    win.refresh();
    try keyboard.press("down");
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = win.sidebar.list, .flag = c.GTK_STATE_FLAG_FOCUS_WITHIN }, test_pointer.Flag.reached);
    const first = rows.pick(win.listed).?;
    const cells = win.sidebar.cells.get(first.key).?;
    try testing.expect(first.hit != null);
    try testing.expect(c.gtk_label_get_attributes(@ptrCast(cells.title)) != null);

    _ = win.sidebar.calls.event(win.sidebar.calls.ctx, .{ .hosts = win.sidebar.host_menu });
    try test_pointer.spinUntil(PopoverUp{ .window = win }, PopoverUp.reached);
    _ = test_rig.find(win.popovers.menu, .{ .item = "All Hosts" }) orelse return error.TestNoItem;
    _ = test_rig.find(win.popovers.menu, .{ .item = "Online Hosts" }) orelse return error.TestNoItem;
    _ = test_rig.find(win.popovers.menu, .{ .item = "This Computer" }) orelse return error.TestNoItem;
    try test_rig.expectIconsShown(win);
    win.popovers.close(.menu);

    // Toolbar Behavior (the title row) and Back and Forward: on the rig's
    // stepped clock, a real pointer at the window's top edge reveals the row
    // under On Hover and leaves it 500 ms later; Hidden keeps it away until
    // Reveal Toolbar, which holds it for 3 s. The two buttons show with
    // Show Back and Forward Buttons, lit while history has a way to go.
    win.clock = &test_rig.testClock;
    win.place.host = host.key;
    win.cfg.config.sidebar.title_row = .hover;
    win.cfg.config.sidebar.back_forward_buttons = true;
    win.refresh();
    try testing.expect(!rowOpen(win));
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.navigation.slot) != 0);
    try testing.expect(c.gtk_widget_get_sensitive(win.sidebar.navigation.back) != 0 and c.gtk_widget_get_sensitive(win.sidebar.navigation.forward) == 0);
    try pointer.moveTo(win.sidebar.root, 120, 1);
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .over }, TitleRowIs.reached);
    try testing.expect(rowOpen(win));
    try pointer.moveOff();
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .leaving }, TitleRowIs.reached);
    try expectRowAfter(win, 100, true);
    try expectRowAfter(win, 500, false);
    win.cfg.config.sidebar.title_row = .hidden;
    win.refresh();
    win.run(.{ .action = .toolbar_reveal });
    try testing.expect(rowOpen(win));
    try expectRowAfter(win, 2999, true);
    try expectRowAfter(win, 2, false);
    win.cfg.config.sidebar.title_row = .always;
    win.refresh();
    try testing.expect(rowOpen(win));
    win.cfg.config.sidebar.back_forward_buttons = false;
    win.refresh();
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.navigation.slot) == 0);

    win.toggleSidebar();
    win.setBadge(2);
    try test_pointer.spinUntil(win.corner.dot, test_rig.laid);
    try testing.expectEqualStrings("(2) nom", std.mem.span(c.gtk_window_get_title(@ptrCast(win.window))));
    win.setBadge(0);
    win.toggleSidebar();
    try testing.expect(c.gtk_widget_get_visible(win.corner.button) == 0);
    try barAcross(win, pointer);
    layOut(win, .left, .always);
    try testing.expectEqual(@as(u16, 300), win.sidebar.width());

    {
        win.cfg.config.sidebar.shell_icons = .accent;
        c.gtk_editable_set_text(@ptrCast(win.sidebar.filter), "");
        win.refresh();
        const styles = c.adw_style_manager_get_default();
        const scheme_was = c.adw_style_manager_get_color_scheme(styles);
        defer c.adw_style_manager_set_color_scheme(styles, scheme_was);
        var tiles = win.sidebar.cells.valueIterator();
        const tile = while (tiles.next()) |w| {
            if (w.*.lead) |lead| if (c.gtk_widget_has_css_class(lead.icon, "nom-tile-accent") != 0) break lead;
        } else return error.TestNoAccentTile;
        for ([_]bool{ false, true }) |tint| {
            win.cfg.config.appearance.tint = tint;
            c.adw_style_manager_set_color_scheme(styles, c.ADW_COLOR_SCHEME_FORCE_LIGHT);
            for ([_]bool{ true, false }) |dark| {
                c.adw_style_manager_set_color_scheme(styles, if (dark) c.ADW_COLOR_SCHEME_FORCE_DARK else c.ADW_COLOR_SCHEME_FORCE_LIGHT);
                try testing.expectEqual(dark, c.adw_style_manager_get_dark(styles) != 0);
                const palette = win.chrome().chromePalette();
                try test_rig.framesPainted(win.window);
                try expectPaired(palette, "accent tile", tile.icon, tile.cell, 2, 1, tint, dark);
            }
        }
    }
    c.gtk_window_destroy(@ptrCast(win.window));
}

/// Checks that `widget`, read in `within`'s frame, is drawn on a colour of
/// the chrome palette that has a text colour paired with it, with its glyph,
/// the pixel furthest from that colour inside `inset` px either side, in
/// that text colour; `edge` px in from its left at half its height is its
/// background.
fn expectPaired(palette: theme.ChromePalette, name: []const u8, widget: *c.GtkWidget, within: *c.GtkWidget, inset: usize, edge: usize, tint: bool, dark: bool) !void {
    const bounds = try test_rig.boundsIn(widget, within);
    const frame = try test_rig.Pixels.read(within);
    defer frame.deinit();
    const left: usize = @intFromFloat(bounds.origin.x);
    const top: usize = @intFromFloat(bounds.origin.y);
    const width: usize = @intFromFloat(bounds.size.width);
    const height: usize = @intFromFloat(bounds.size.height);
    const back = frame.at(left + edge, top + height / 2);
    var glyph = back;
    for (top + 2..top + height - 2) |row| for (left + inset..left + width - inset) |col| {
        const px = frame.at(col, row);
        if (@abs(@as(i32, theme.luma(px)) - @as(i32, theme.luma(back))) > @abs(@as(i32, theme.luma(glyph)) - @as(i32, theme.luma(back)))) glyph = px;
    };
    const pairs = [_][2]u24{ .{ palette.selected, palette.selected_text }, .{ palette.accent, palette.accent_text } };
    var paired = false;
    for (pairs) |pair| paired = paired or (back == pair[0] and test_rig.near(glyph, pair[1]));
    if (!paired) std.debug.print("tint {} dark {}: the {s}'s glyph #{x:0>6} on #{x:0>6} is no pair of the chrome palette\n", .{ tint, dark, name, glyph, back });
    try testing.expect(paired);
}

fn barAcross(win: *Window, pointer: test_pointer.Pointer) !void {
    const session = win.store.hosts.items[0].views.get(api.testId(api.SessionId, 1)).?.held.?;
    const every = session.view.windows.?;
    _ = try win.place.show(win.store.hosts.items[0].key.?, api.testId(api.SessionId, 1), true);
    try testing.expect(c.gtk_widget_get_mapped(win.bar.list) == 0);
    layOut(win, .above, .always);
    try test_pointer.spinUntil(win.bar.list, test_rig.laid);
    try testing.expect(c.gtk_widget_get_mapped(win.sidebar.root) == 0);
    try testing.expect(c.gtk_widget_get_visible(win.sidebar.edge) == 0);
    try testing.expectEqual(@as(c_int, 44), c.gtk_widget_get_height(win.bar.root));
    const panes = try test_rig.boundsIn(win.stack, win.window);
    try testing.expectEqual(@as(f32, 0), panes.origin.x);
    try testing.expectEqual(@as(f32, 39), panes.origin.y);
    try testing.expectEqualStrings("work", std.mem.span(c.gtk_label_get_text(@ptrCast(win.bar.name))));
    try testing.expectEqualStrings("This Computer", std.mem.span(c.gtk_label_get_text(@ptrCast(win.bar.host_name))));
    win.setBadge(2);
    try testing.expect(c.gtk_widget_get_visible(win.bar.eye_dot) != 0);
    win.setBadge(0);

    const last = test_rig.cellOf(win, fixture.tabKey(5)).?;
    const width = c.gtk_widget_get_width(last.row);
    for ([_]u8{ 1, 2, 3, 4 }) |n| try testing.expect(@abs(width - c.gtk_widget_get_width(test_rig.cellOf(win, fixture.tabKey(n)).?.row)) <= 1);
    _ = try win.place.showTab(api.testId(api.SessionId, 1), fixture.window(5), true);
    win.refresh();
    try testing.expectEqual(@as(?*c.GtkWidget, last.row), test_rig.shownTabRow(win));

    layOut(win, .above, .hover);
    try testing.expect(!rowOpen(win));
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(@as(f32, 0), (try test_rig.boundsIn(win.stack, win.window)).origin.y);
    try pointer.moveTo(win.window, 500, 1);
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .over }, TitleRowIs.reached);
    try testing.expect(rowOpen(win));
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(@as(f32, 0), (try test_rig.boundsIn(win.stack, win.window)).origin.y);
    try testing.expectEqual(@as(c_int, 47), c.gtk_widget_get_height(win.bar.root));
    try pointer.moveTo(win.window, 500, 45);
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .leaving }, TitleRowIs.reached);
    try pointer.moveTo(win.window, 500, 43);
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .over }, TitleRowIs.reached);
    try pointer.rightClick(last.row);
    try test_pointer.spinUntil(PopoverUp{ .window = win }, PopoverUp.reached);
    try heldOverPanes(win, pointer);
    win.popovers.close(.menu);
    try leaves(win);
    try testing.expectEqual(@as(?popover.Anchor, null), win.bar.anchor(fixture.tabKey(5)));

    try pointer.moveTo(win.window, 500, 1);
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .over }, TitleRowIs.reached);
    try popover_test.liftTab(pointer, last.row);
    try heldOverPanes(win, pointer);
    try pointer.release();
    try test_pointer.spinUntil(win, dropOver);
    try leaves(win);

    layOut(win, .above, .hidden);
    try pointer.moveTo(win.window, 500, 1);
    try test_rig.framesPainted(win.window);
    try testing.expect(!rowOpen(win));
    try pointer.moveOff();
    win.run(.{ .action = .toolbar_reveal });
    try testing.expect(rowOpen(win));
    try expectRowAfter(win, 2999, true);
    try expectRowAfter(win, 2, false);

    layOut(win, .above, .always);
    const wide = c.gtk_widget_get_width(win.window);
    const high = c.gtk_widget_get_height(win.window);
    c.gtk_window_set_default_size(@ptrCast(win.window), 360, high);
    try test_pointer.spinUntil(Wide{ .win = win, .px = 360 }, Wide.reached);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    try testing.expectEqual(@as(c_int, 120), c.gtk_widget_get_width(last.row));
    win.cfg.config.sidebar.back_forward_buttons = true;
    win.refresh();
    c.gtk_window_set_default_size(@ptrCast(win.window), 384, high);
    try test_pointer.spinUntil(Wide{ .win = win, .px = 384 }, Wide.reached);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(@as(f32, 0), (try test_rig.boundsIn(last.row, win.bar.scroll)).origin.x);
    try testing.expect(c.gtk_widget_get_width(win.bar.scroll) >= 100);
    try testing.expect(c.gtk_widget_get_width(win.bar.name) >= 35);
    win.cfg.config.sidebar.back_forward_buttons = false;
    _ = try win.place.showTab(api.testId(api.SessionId, 1), fixture.window(3), true);
    win.refresh();
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    session.view.windows = every[1..];
    win.refresh();
    try test_rig.framesPainted(win.window);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    layOut(win, .above, .hidden);
    session.view.windows = every;
    win.refresh();
    try test_rig.framesPainted(win.window);
    win.run(.{ .action = .toolbar_reveal });
    try test_rig.framesPainted(win.window);
    try test_pointer.spinUntil(win, test_rig.shownTabInView);
    layOut(win, .above, .always);
    c.gtk_window_set_default_size(@ptrCast(win.window), wide, high);
    session.view.windows = every[0..1];
    win.refresh();
    try test_pointer.spinUntil(Wide{ .win = win, .px = wide }, Wide.reached);
    try testing.expectEqual(@as(c_int, 240), c.gtk_widget_get_width(test_rig.cellOf(win, fixture.tabKey(1)).?.row));
    session.view.windows = every;
}

const Wide = struct {
    win: *Window,
    px: c_int,

    fn reached(self: Wide) bool {
        return c.gtk_widget_get_width(self.win.window) == self.px and c.gtk_widget_get_width(self.win.bar.root) == self.px;
    }
};

fn heldOverPanes(win: *Window, pointer: test_pointer.Pointer) !void {
    try pointer.moveOff();
    try test_pointer.spinUntil(TitleRowIs{ .win = win, .state = .leaving }, TitleRowIs.reached);
    try expectRowAfter(win, 10_000, true);
}

fn leaves(win: *Window) !void {
    try testing.expect(!win.title_row.held);
    try expectRowAfter(win, 499, true);
    try expectRowAfter(win, 1, false);
}

fn dropOver(win: *Window) bool {
    return !win.bar.dragging;
}

/// The title row's state, once the pointer's move has reached the window.
const TitleRowIs = struct {
    win: *Window,
    state: std.meta.Tag(hover.TitleRow.State),

    fn reached(self: TitleRowIs) bool {
        return self.win.title_row.state == self.state;
    }
};
