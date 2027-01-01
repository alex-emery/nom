//! One terminal's ghostty state, from rex's snapshot and live bytes, with scroll, selection and the server's Kitty limits.
const std = @import("std");
const ghostty = @import("ghostty-vt");
pub const snapshot = ghostty.snapshot;
const presentation = @import("presentation.zig");
pub const continuation_max_bytes: usize = 64 * 1024;
const Find = @import("find.zig").Find;
const copy_mode = @import("copy_mode.zig");
const model = @import("model.zig");
const test_term = @import("test_term.zig");
const fit = @import("fit.zig");

/// rex's server holds 128 MiB of Kitty image data per screen
/// (`term.applyOpts`'s default); the replica holds the same.
pub const kitty_storage_limit = 128 * 1024 * 1024;
/// The server sets the Kitty APC limit to max(4*ceil(limit/3), 65 MiB).
pub const kitty_apc_limit = @max(4 * ((kitty_storage_limit + 2) / 3), 65 * 1024 * 1024);

/// ghostty's own decodePngWuffs body, with the same error mapping.
fn decodePng(alloc: std.mem.Allocator, data: []const u8) ghostty.sys.DecodeError!ghostty.sys.Image {
    const wuffs = @import("wuffs");
    const result = wuffs.png.decode(alloc, data) catch |err| switch (err) {
        error.WuffsError => return error.InvalidData,
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow => return error.InvalidData,
    };
    return .{ .width = result.width, .height = result.height, .data = result.data };
}

/// Installs the PNG decoder once, before any pane worker parses.
pub fn usePngDecoder() void {
    if (ghostty.sys.decode_png == null) ghostty.sys.decode_png = &decodePng;
}

const ClientHandler = struct {
    base: ghostty.TerminalStream.Handler,
    owner: *ClientTerminal,
    pub fn deinit(self: *ClientHandler) void {
        self.base.deinit();
    }
    pub fn vt(self: *ClientHandler, comptime action: ghostty.StreamAction.Tag, value: ghostty.StreamAction.Value(action)) void {
        switch (action) {
            .full_reset => {
                self.owner.copyReset();
                self.owner.cancelSelectionPress();
            },
            .set_mode, .reset_mode, .restore_mode => switch (value.mode) {
                .alt_screen_legacy, .alt_screen, .alt_screen_save_cursor_clear_enter => {
                    self.owner.copyReset();
                    self.owner.cancelSelectionPress();
                },
                else => {},
            },
            else => {},
        }
        self.base.vt(action, value);
        switch (action) {
            .set_mode, .restore_mode => if (value.mode == .synchronized_output and self.owner.engine.modes.get(.synchronized_output)) {
                self.owner.sync_starts +%= 1;
            },
            else => {},
        }
    }
};
const ClientStream = ghostty.Stream(ClientHandler);

/// The end of the lowest row a resize keeps of a screen: the cursor's, or the
/// last with text below it; Ghostty trims the blank rows under it. At the
/// last column, a pin is after it only on a lower row.
fn keptFloor(s: *ghostty.Screen) ghostty.Pin {
    var floor = s.cursor.page_pin.*;
    var it = s.pages.getBottomRight(.screen).?.rowIterator(.left_up, floor);
    while (it.next()) |row| if (!row.rowAndCell().row.blank and ghostty.Cell.hasTextAny(row.cells(.all))) {
        floor = row;
        break;
    };
    floor.x = s.pages.cols - 1;
    return floor;
}

pub const ClientTerminal = struct {
    allocator: std.mem.Allocator,
    engine: ghostty.Terminal,
    stream: ClientStream,
    render_cache: presentation.Cache = .{},
    /// The selection's press, drag and autoscroll, as Ghostty counts them.
    gesture: ghostty.SelectionGesture = .init,
    /// How many times the program has begun synchronized output (DEC 2026),
    /// for the worker's one-second limit on a hold.
    sync_starts: u64 = 0,
    /// Find, while its bar holds a needle.
    find: ?Find = null,
    copy: ?copy_mode.Copy = null,
    copy_lost: bool = false,

    pub fn frame(self: *ClientTerminal) !model.Viewport {
        try self.checkSemanticFailure();
        var v = try presentation.frame(self);
        if (self.find) |*f| v.find = f.report(&self.engine);
        const screen = self.engine.screens.active;
        v.active_cursor_y = @intCast(screen.cursor.y);
        v.kept_row = @intCast(screen.pages.pointFromPin(.active, keptFloor(screen)).?.active.y);
        if (self.copy) |*cm| {
            // Copy mode's cursor takes the place of the program's.
            const at = cm.view(&self.engine);
            v.copy = at;
            v.cursor_x = at.x;
            v.cursor_y = at.y;
            v.selection = cm.range(&self.engine);
        }
        return v;
    }
    /// Find's needle; an empty one ends Find, and the view stays.
    pub fn findSet(self: *ClientTerminal, needle: []const u8) void {
        if (self.find) |*f| f.deinit(&self.engine);
        self.find = if (needle.len == 0) null else Find.init(self.allocator, needle) catch null;
    }
    /// Whether copy mode ended on its own, as the screen went or it could not
    /// begin, since this was last asked; the pane tells the window.
    pub fn takeCopyLost(self: *ClientTerminal) bool {
        defer self.copy_lost = false;
        return self.copy_lost;
    }
    /// Copy mode begins at the terminal's cursor.
    pub fn copyEnter(self: *ClientTerminal) void {
        if (self.copy != null) return;
        var cm = copy_mode.Copy.enter(&self.engine) catch {
            self.copy_lost = true;
            return;
        };
        cm.follow(&self.engine);
        self.copy = cm;
        self.refreshCache() catch {};
    }
    /// Copy mode ends, and the view goes back to where it was.
    pub fn copyExit(self: *ClientTerminal) void {
        var cm = self.copy orelse return;
        self.copy = null;
        if (cm.owns_find) self.findSet("");
        cm.deinit(&self.engine);
        self.followLive();
        if (cm.from_bottom > 0) self.restoreScroll(cm.from_bottom) catch {};
    }
    /// Copy mode ends where it is: the screen it held is going.
    fn copyReset(self: *ClientTerminal) void {
        var cm = self.copy orelse return;
        self.copy = null;
        self.copy_lost = true;
        cm.deinit(&self.engine);
    }
    /// Runs one of copy mode's ops; a yank gives the text to copy, owned.
    pub fn copyDo(self: *ClientTerminal, cmd: copy_mode.Cmd) ?[]u8 {
        const cm = if (self.copy) |*held| held else return null;
        var text: ?[]u8 = null;
        switch (cmd.op) {
            .jump => |forward| {
                cm.forward = forward;
                cm.owns_find = true;
                self.copySearch(forward);
            },
            .search_again => |reverse| self.copySearch(cm.forward != reverse),
            else => switch (cm.do(&self.engine, cmd)) {
                .stay => {},
                .exit => {
                    self.copyExit();
                    return null;
                },
                .yank => |picked| {
                    if (picked) |sel| text = self.selectionText(self.allocator, sel) catch null;
                    self.copyExit();
                    return text;
                },
            },
        }
        self.refreshCache() catch {};
        return null;
    }
    /// The cursor goes to the next match of Find's needle, or the one before
    /// it; while Find still searches, the step waits for it.
    fn copySearch(self: *ClientTerminal, forward: bool) void {
        const cm = &self.copy.?;
        const f = if (self.find) |*held| held else return;
        if (!f.complete()) {
            cm.pending = forward;
            return;
        }
        cm.pending = null;
        if (f.nearest(&self.engine, cm.cursorAt(&self.engine), forward)) |at| cm.moveTo(&self.engine, at);
    }
    /// Find Next (1) or Previous (-1).
    pub fn findMove(self: *ClientTerminal, n: i8) void {
        const f = if (self.find) |*held| held else return;
        f.move(&self.engine, if (n > 0) .next else .prev);
        self.refreshCache() catch {};
    }
    /// Runs Find a while: true while it has more to do.
    pub fn findStep(self: *ClientTerminal) bool {
        const f = if (self.find) |*held| held else return false;
        defer self.refreshCache() catch {};
        const more = f.step(&self.engine);
        if (!more) if (self.copy) |*cm| if (cm.pending) |forward| {
            self.copySearch(forward);
        };
        return more;
    }
    pub fn selectionRange(self: *ClientTerminal) ?model.SelectionRange {
        self.checkSemanticFailure() catch return null;
        return presentation.selectionRange(self);
    }
    pub fn scroll(self: *ClientTerminal, delta: i32) void {
        self.engine.scrollViewport(.{ .delta = delta });
        if (self.copy) |*cm| cm.clamp(&self.engine);
        self.refreshCache() catch {};
    }
    /// Scroll Page Up and Down: n pages of the terminal's rows.
    pub fn scrollPages(self: *ClientTerminal, n: i8) void {
        self.scroll(@as(i32, n) * self.engine.rows);
    }
    /// Jump to Previous and Next Prompt: to the nth OSC 133 prompt before or
    /// after the view's top; none there, and the view stays.
    pub fn jumpPrompt(self: *ClientTerminal, n: i8) void {
        self.engine.scrollViewport(.{ .delta_prompt = n });
        self.refreshCache() catch {};
    }
    /// nom's own view state must not change how its replica resizes. Where a
    /// resize trims the blank rows below the content, as fewer rows or lines
    /// rewrapped to fewer columns do, Ghostty keeps a blank row a tracked pin
    /// sits on: nom's there (the selection's press, each screen's selection,
    /// copy mode's cursor and anchor, Find's search) would keep rows rex's
    /// terminal trims and push the screen's top into the scrollback.
    /// They go to the end of the lowest row the resize keeps, so a selection
    /// still takes that row's text; one wholly below it goes, as its rows do,
    /// and a press below it ends its gesture, as the cell pressed goes, so the
    /// next drag doesn't select from a cell no one pressed. Find's search,
    /// which a resize restarts anyway, starts again; one that can't is
    /// dropped.
    fn liftOwnPins(self: *ClientTerminal) void {
        if (self.find) |*f| f.restart(&self.engine) catch self.findSet("");
        const screens = &self.engine.screens;
        const g = &self.gesture;
        var press = if (screens.generation(g.left_click_screen) == g.left_click_screen_generation) g.left_click_pin else null;
        const copy: [2]?*ghostty.Pin = if (self.copy) |cm| .{ cm.cursor, cm.anchor } else .{ null, null };
        for ([_]ghostty.ScreenSet.Key{ .primary, .alternate }) |key| {
            const s = screens.get(key) orelse continue;
            const floor = keptFloor(s);
            if (press) |p| if (s.pages.tracked_pins.contains(p) and floor.before(p.*)) {
                g.reset(&self.engine);
                press = null;
            };
            var sel: [2]?*ghostty.Pin = .{ null, null };
            if (s.selection) |held| switch (held.bounds) {
                .tracked => |b| if (floor.before(b.start.*) and floor.before(b.end.*)) s.clearSelection() else {
                    sel = .{ b.start, b.end };
                },
                .untracked => {},
            };
            for ([_]?*ghostty.Pin{press} ++ copy ++ sel) |pin| if (pin) |p| if (s.pages.tracked_pins.contains(p) and floor.before(p.*)) {
                p.* = floor;
            };
        }
    }
    pub fn followLive(self: *ClientTerminal) void {
        self.engine.scrollViewport(.bottom);
        self.refreshCache() catch {};
    }
    pub fn restoreScroll(self: *ClientTerminal, distance: usize) !void {
        self.engine.scrollViewport(.{ .delta = -@as(isize, @intCast(@min(distance, std.math.maxInt(isize)))) });
        try self.refreshCache();
    }
    pub fn cancelSelectionPress(self: *ClientTerminal) void {
        self.gesture.reset(&self.engine);
    }
    pub fn clearSelection(self: *ClientTerminal) void {
        self.cancelSelectionPress();
        self.engine.screens.active.clearSelection();
        self.refreshCache() catch {};
    }
    /// A step of a selection gesture at a point of the grid, in the pane's
    /// cell pixels: a press with its click count (a cell, a word, a line), a
    /// drag, an autoscroll tick while the pointer is past an edge, or the
    /// release.
    pub const Select = struct { step: enum { press, drag, tick, release }, clicks: u8 = 1, x: f64, y: f64, cell_w: u32, cell_h: u32 };
    const word_boundaries = [_]u21{ 0, ' ', '\t', '\'', '"', '│', '\u{60}', '|', ':', ';', ',', '(', ')', '[', ']', '{', '}', '<', '>', '$' };
    pub fn select(self: *ClientTerminal, s: Select) !void {
        try self.checkSemanticFailure();
        const t = &self.engine;
        const cell: [2]f64 = .{ @floatFromInt(@max(s.cell_w, 1)), @floatFromInt(@max(s.cell_h, 1)) };
        const at: ghostty.point.Coordinate = .{ .x = @intFromFloat(std.math.clamp(@floor(s.x / cell[0]), 0, @as(f64, @floatFromInt(t.cols - 1)))), .y = @intFromFloat(std.math.clamp(@floor(s.y / cell[1]), 0, @as(f64, @floatFromInt(t.rows - 1)))) };
        const pin = t.screens.active.pages.pin(.{ .viewport = at }) orelse return;
        const geometry: ghostty.SelectionGesture.Drag.Geometry = .{ .columns = t.cols, .cell_width = s.cell_w, .padding_left = 0, .screen_height = t.rows * s.cell_h };
        // GTK counts the clicks: the gesture takes its behaviour for that count.
        const by = ghostty.SelectionGesture.default_behaviors[std.math.clamp(s.clicks, 1, 3) - 1];
        const picked = switch (s.step) {
            .press => try self.gesture.press(t, .{ .time = null, .pin = pin, .xpos = s.x, .ypos = s.y, .max_distance = 0, .repeat_interval = 0, .word_boundary_codepoints = &word_boundaries, .behaviors = &.{ by, by, by } }),
            .drag => self.gesture.drag(t, .{ .pin = pin, .xpos = s.x, .ypos = s.y, .rectangle = false, .word_boundary_codepoints = &word_boundaries, .geometry = geometry }),
            .tick => if (self.gesture.left_drag_autoscroll == .none) return else self.gesture.autoscrollTick(t, .{ .viewport = at, .xpos = s.x, .ypos = s.y, .rectangle = false, .word_boundary_codepoints = &word_boundaries, .geometry = geometry }),
            .release => return self.gesture.release(t, .{ .pin = pin }),
        };
        if (self.gesture.left_click_count == 0) return;
        if (picked) |sel| try t.screens.active.select(sel) else t.screens.active.clearSelection();
        try self.refreshCache();
    }
    pub fn selectAll(self: *ClientTerminal) !void {
        try self.checkSemanticFailure();
        const screen = self.engine.screens.active;
        try screen.select(screen.selectAll() orelse return);
        try self.refreshCache();
    }
    /// The selection's text, owned by the caller.
    pub fn copySelection(self: *ClientTerminal, alloc: std.mem.Allocator) ![]u8 {
        try self.checkSemanticFailure();
        if (self.selectionRange() == null) return error.NoSelection;
        return self.selectionText(alloc, self.engine.screens.active.selection.?);
    }
    /// The text of a selection, trimmed and unwrapped, owned by the caller.
    fn selectionText(self: *ClientTerminal, alloc: std.mem.Allocator, sel: ghostty.Selection) ![]u8 {
        var formatter: ghostty.formatter.ScreenFormatter = .init(self.engine.screens.active, .{ .emit = .plain, .unwrap = true, .trim = true });
        formatter.content = .{ .selection = sel };
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        formatter.format(&out.writer) catch return error.OutOfMemory;
        if (out.written().len == 0) return error.NoSelection;
        return out.toOwnedSlice();
    }

    /// What Check Pane compares with rex: synchronized output, the screen
    /// shown, and a hash of the text's last `rows` lines.
    pub const Check = struct { sync: bool, alternate: bool, rows: u16, hash: u64 };

    pub fn check(self: *ClientTerminal, alloc: std.mem.Allocator) !Check {
        const text = try self.checkText(alloc);
        defer alloc.free(text);
        return .{ .sync = self.engine.modes.get(.synchronized_output), .alternate = self.engine.screens.active_key == .alternate, .rows = self.engine.rows, .hash = tailHash(text, self.engine.rows) };
    }

    /// The screen and its scrollback as plain text, trimmed and not
    /// unwrapped, as rex's com.superlogical.terminal.format gives it.
    fn checkText(self: *ClientTerminal, alloc: std.mem.Allocator) ![]u8 {
        try self.checkSemanticFailure();
        const formatter: ghostty.formatter.ScreenFormatter = .init(self.engine.screens.active, .{ .emit = .plain, .trim = true });
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        formatter.format(&out.writer) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    pub fn createFromSnapshot(allocator: std.mem.Allocator, io: std.Io, bytes: []const u8) !*ClientTerminal {
        return restore(allocator, io, bytes, kitty_storage_limit);
    }

    /// A snapshot restored with `image_limit` as each screen's Kitty image
    /// storage limit, which the decoder applies as it loads the images.
    fn restore(allocator: std.mem.Allocator, io: std.Io, bytes: []const u8, image_limit: usize) !*ClientTerminal {
        var reader: std.Io.Reader = .fixed(bytes);
        var decoded = try snapshot.decodeExact(allocator, io, &reader, .{
            .max_continuation_bytes = continuation_max_bytes,
            .kitty_image_storage_limit = image_limit,
        });
        defer decoded.deinit(allocator);
        return createFromDecoded(allocator, &decoded);
    }

    fn createFromDecoded(allocator: std.mem.Allocator, decoded: *snapshot.Decoded) !*ClientTerminal {
        const pending = switch (decoded.continuation) {
            .ground => "",
            .bytes => |bytes| bytes,
        };
        if (pending.len > continuation_max_bytes) return error.ContinuationLimitExceeded;
        const self = try allocator.create(ClientTerminal);
        self.* = .{ .allocator = allocator, .engine = decoded.toOwned(), .stream = undefined };
        var handler = ghostty.TerminalStream.Handler.init(&self.engine);
        handler.effects = .readonly;
        self.stream = .init(.{ .allocator = allocator, .handler = .{ .base = handler, .owner = self }, .continuation_max_bytes = continuation_max_bytes });
        errdefer self.deinit();
        self.stream.handler.base.apc_handler.max_bytes.put(.kitty, kitty_apc_limit);
        self.stream.nextSlice(pending);
        try self.checkSemanticFailure();
        const exported = try allocator.alloc(u8, pending.len);
        defer allocator.free(exported);
        var writer: std.Io.Writer = .fixed(exported);
        try self.stream.writeContinuation(&writer);
        if (!std.mem.eql(u8, pending, writer.buffered())) return error.ContinuationMismatch;
        try self.refreshCache();
        return self;
    }

    pub fn deinit(self: *ClientTerminal) void {
        const allocator = self.allocator;
        self.copyReset();
        self.findSet("");
        self.cancelSelectionPress();
        self.render_cache.deinit(allocator);
        self.stream.deinit();
        self.engine.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn feedVT(self: *ClientTerminal, bytes: []const u8) !void {
        try self.checkSemanticFailure();
        if (bytes.len == 0) return;
        self.stream.nextSlice(bytes);
        if (self.find) |*f| f.changed(&self.engine);
        try self.refreshCache();
    }

    fn refreshCache(self: *ClientTerminal) !void {
        try self.checkSemanticFailure();
        if (!model.validGeometry(self.engine.cols, self.engine.rows)) {
            self.stream.handler.base.semantic_failure = true;
            return error.InvalidViewport;
        }
        try self.render_cache.update(self);
    }

    pub fn applyServerGeometry(self: *ClientTerminal, cols: u16, rows: u16, cell_width_px: u32, cell_height_px: u32) !void {
        try self.checkSemanticFailure();
        errdefer self.stream.handler.base.semantic_failure = true;
        const bar = self.engine.screens.active.pages.scrollbar();
        const distance = bar.total -| bar.len -| bar.offset;
        if (distance > 0) self.engine.scrollViewport(.bottom);
        const cell_size_px: @FieldType(ghostty.Terminal.Resize, "cell_size_px") = if (cell_width_px > 0 and cell_height_px > 0)
            .{ .width = cell_width_px, .height = cell_height_px }
        else
            null;
        if (rows < self.engine.rows or cols != self.engine.cols) self.liftOwnPins();
        try self.stream.handler.base.resize(.{ .cols = cols, .rows = rows, .cell_size_px = cell_size_px });
        if (distance > 0) self.engine.scrollViewport(.{ .delta = -@as(isize, @intCast(@min(distance, std.math.maxInt(isize)))) });
        try self.checkSemanticFailure();
        try self.refreshCache();
    }

    pub fn endSynchronizedOutput(self: *ClientTerminal) void {
        self.engine.modes.set(.synchronized_output, false);
        self.refreshCache() catch {};
    }

    pub fn checkSemanticFailure(self: *const ClientTerminal) !void {
        if (self.stream.handler.base.semantic_failure) return error.ClientTerminalSemanticFailure;
    }
};

/// A hash of text's last `rows` lines, the part of a screen Check Pane
/// compares; trailing newlines don't count.
pub fn tailHash(text: []const u8, rows: usize) u64 {
    const body = std.mem.trimEnd(u8, text, "\n");
    var start = body.len;
    var lines: usize = 0;
    while (start > 0) : (start -= 1) if (body[start - 1] == '\n') {
        lines += 1;
        if (lines == rows) break;
    };
    return std.hash.Wyhash.hash(0, body[start..]);
}

test "client terminal owns snapshot after encoded bytes freed and resumes UTF8 and CSI exactly once, and an emoji that is text by default takes two columns with a skin tone, live and from a snapshot" {
    const a = std.testing.allocator;
    for ([_]struct { prefix: []const u8, pending: []const u8, suffix: []const u8, text: []const u8, bold: bool }{
        .{ .prefix = "A\xf0\x9f", .pending = "\xf0\x9f", .suffix = "\x98\x84Z", .text = "A😄Z", .bold = false },
        .{ .prefix = "A\x1b[1;3", .pending = "\x1b[1;3", .suffix = "1mB", .text = "AB", .bold = true },
    }) |fixture| {
        const bytes = try test_term.snapshotBytesAt(a, 16, 4, 0, 0, fixture.prefix);
        const client = ClientTerminal.createFromSnapshot(a, std.Io.failing, bytes) catch |err| {
            a.free(bytes);
            return err;
        };
        defer client.deinit();
        a.free(bytes);
        try test_term.expectText(client, "A");
        var buffer: [16]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try client.stream.writeContinuation(&writer);
        try std.testing.expectEqualStrings(fixture.pending, writer.buffered());
        try client.feedVT(fixture.suffix);
        try test_term.expectText(client, fixture.text);
        try std.testing.expectEqual(fixture.bold, client.engine.screens.active.cursor.style.flags.bold);
        var view = try client.frame();
        defer view.deinit();
        try std.testing.expectEqual(fixture.bold, view.visibleCells()[1].flags.bold);
        try std.testing.expect(client.stream.ground());
    }
    const clusters_on = "\x1b[?2027h";
    for ([_][]const u8{ "\u{261d}", "\u{26f9}", "\u{270c}", "\u{270d}", "\u{1f3cb}", "\u{1f3cc}", "\u{1f574}", "\u{1f575}", "\u{1f590}" }) |base| {
        errdefer std.debug.print("{s} with a skin tone\n", .{base});
        const toned = try std.mem.concat(a, u8, &.{ clusters_on, base, "\u{1f3fd}" });
        defer a.free(toned);
        const live = try test_term.clientAt(a, 16, 4, 0, 0, clusters_on);
        defer live.deinit();
        try live.feedVT(toned[clusters_on.len..]);
        const late = try test_term.clientAt(a, 16, 4, 0, 0, toned);
        defer late.deinit();
        for ([_]*ClientTerminal{ live, late }) |client| {
            var view = try client.frame();
            defer view.deinit();
            try std.testing.expectEqualStrings(toned[clusters_on.len..], view.visibleCells()[0].text());
            try std.testing.expectEqual(2, view.visibleCells()[0].width);
            try std.testing.expectEqual(2, client.engine.screens.active.cursor.x);
        }
    }
}

test "client terminal queries and external effects stay readonly through replay and live VT" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "A\x1b[6");
    defer client.deinit();
    try client.feedVT("n\x1b[c\x1b[>0q\x1b]11;?\x07\x07\x1b]52;c;eA==\x07\x1b]9;notice\x1b\\");
    try test_term.expectReadonly(client);
    try test_term.expectText(client, "A");
    client.stream.handler.base.semantic_failure = true;
    try std.testing.expectError(error.ClientTerminalSemanticFailure, client.feedVT(""));
    try std.testing.expectError(error.ClientTerminalSemanticFailure, client.applyServerGeometry(16, 4, 0, 0));
}

test "client terminal clears its screen on DECCOLM as rex does and keeps its size, and ordered resize ends synchronized output" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "kept\x1b[2;4r\x1b[3;7H\x1b[?40;3");
    defer client.deinit();
    for ([_]struct { fed: []const u8, left: []const u8 }{
        .{ .fed = "h", .left = "" },
        .{ .fed = "gone\x1b[2;4r\x1b[?3l", .left = "" },
        .{ .fed = "kept\x1b[?40l\x1b[?3h", .left = "kept" },
    }) |step| {
        try client.feedVT(step.fed);
        try test_term.expectText(client, step.left);
        try std.testing.expectEqual(16, client.engine.cols);
        try std.testing.expectEqual(4, client.engine.rows);
        try std.testing.expectEqual(0, client.engine.scrolling_region.top);
        try std.testing.expectEqual(3, client.engine.scrolling_region.bottom);
        try std.testing.expectEqual(step.left.len, client.engine.screens.active.cursor.x);
        try std.testing.expectEqual(0, client.engine.screens.active.cursor.y);
    }
    try client.feedVT("\x1b[?2026h");
    try std.testing.expect(client.engine.modes.get(.synchronized_output));
    try std.testing.expectEqual(@as(u64, 1), client.sync_starts);
    // Each begin counts, even while a hold is on, as each restarts Ghostty's
    // second; an end counts nothing.
    try client.feedVT("\x1b[?2026h\x1b[?2026l");
    try std.testing.expectEqual(@as(u64, 2), client.sync_starts);
    try client.feedVT("\x1b[?2026h");
    client.endSynchronizedOutput();
    try std.testing.expect(!client.engine.modes.get(.synchronized_output));
    try client.feedVT("\x1b[?2026h");
    try client.applyServerGeometry(8, 6, 0, 0);
    try std.testing.expectEqual(8, client.engine.cols);
    try std.testing.expectEqual(6, client.engine.rows);
    try std.testing.expect(!client.engine.modes.get(.synchronized_output));
    try test_term.expectReadonly(client);
}

test "client terminal decodes a live PNG, so the cursor moves as the server's does" {
    const a = std.testing.allocator;
    usePngDecoder();
    const client = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer client.deinit();
    try client.feedVT("\x1b_Ga=T,i=12,t=d,f=100,c=1,r=2;iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFklEQVR4nGNgYGj4/x+IGRj+AxlADABJ2Qn5CmvZlgAAAABJRU5ErkJggg==\x1b\\");
    const image = client.engine.screens.active.kitty_images.imageById(12) orelse return error.NoImage;
    try std.testing.expectEqual(@as(u32, 2), image.width);
    try std.testing.expectEqual(@as(u32, 2), image.height);
    try std.testing.expectEqual(@as(usize, 16), image.data.bytes().?.len);
    try std.testing.expectEqual(@as(u16, 1), client.engine.screens.active.cursor.y);
}

test "client terminal takes the server's cell size on resize, so an image keeps its cells" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 80, 24, 8, 16, "x\r\n");
    defer client.deinit();
    try client.applyServerGeometry(100, 30, 10, 20);
    try test_term.feedImage(client, a, "a=T,i=11,t=d,f=32,s=32,v=32", 32, 32);
    var placements = client.render_cache.state.imagePlacementIterator();
    const placed = placements.next() orelse return error.NoPlacement;
    try std.testing.expectEqual(@as(u32, 4), placed.cols);
    try std.testing.expectEqual(@as(u32, 2), placed.rows);
    try std.testing.expectEqual(@as(u16, 2), client.engine.screens.active.cursor.y);
}

test "client terminal re-places an image sized in cells on a cell-size-only resize" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 80, 24, 8, 16, "");
    defer client.deinit();
    try test_term.feedImage(client, a, "a=T,i=13,t=d,f=32,s=32,v=32,c=4,r=2", 32, 32);
    var before = client.render_cache.state.imagePlacementIterator();
    const was = before.next() orelse return error.NoPlacement;
    try std.testing.expectEqual(@as(u32, 32), was.width);
    try std.testing.expectEqual(@as(u32, 32), was.height);
    try client.applyServerGeometry(80, 24, 10, 20);
    var after = client.render_cache.state.imagePlacementIterator();
    const now = after.next() orelse return error.NoPlacement;
    try std.testing.expectEqual(@as(u32, 4), now.cols);
    try std.testing.expectEqual(@as(u32, 2), now.rows);
    try std.testing.expectEqual(@as(u32, 40), now.width);
    try std.testing.expectEqual(@as(u32, 40), now.height);
    // The frame carries the engine's new cell, the unit its placements are in.
    var frame = try client.frame();
    defer frame.deinit();
    try std.testing.expectEqual([2]u32{ 10, 20 }, frame.image_cell);
}

test "client terminal frames images by layer and then z" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer client.deinit();
    // Sent out of order: the frame sorts them.
    for ([_][]const u8{ "a=T,i=31,t=d,f=32,s=1,v=1,z=5,C=1", "a=T,i=32,t=d,f=32,s=1,v=1,z=-1,C=1", "a=T,i=33,t=d,f=32,s=1,v=1,z=2,C=1" }) |control|
        try test_term.feedImage(client, a, control, 1, 1);
    var frame = try client.frame();
    defer frame.deinit();
    try std.testing.expectEqual(@as(usize, 3), frame.images.len);
    for ([_]struct { id: u32, layer: model.ImagePlacement.Layer, z: i32 }{
        .{ .id = 32, .layer = .below_text, .z = -1 },
        .{ .id = 33, .layer = .above_text, .z = 2 },
        .{ .id = 31, .layer = .above_text, .z = 5 },
    }, frame.images) |want, got| {
        try std.testing.expectEqual(want.id, got.image_id);
        try std.testing.expectEqual(want.layer, got.layer);
        try std.testing.expectEqual(want.z, got.z);
    }
    const image = client.engine.screens.active.kitty_images.imageById(31).?;
    const placed = frame.images[2];
    try std.testing.expectEqual(image.generation, placed.generation);
    try std.testing.expectEqual([4]i32{ 0, 0, 1, 1 }, [4]i32{ placed.col, placed.row, @intCast(placed.width), @intCast(placed.height) });
}

test "client terminal frames a virtual placement and draws its placeholder cells blank" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer client.deinit();
    try test_term.feedImage(client, a, "a=t,i=41,t=d,f=32,s=2,v=2", 2, 2);
    // The image's id is the placeholders' colour; each carries its row and
    // column as diacritics.
    try client.feedVT("\x1b_Ga=p,U=1,i=41,c=2,r=1\x1b\\\x1b[38;5;41m\u{10EEEE}\u{0305}\u{0305}\u{10EEEE}\u{0305}\u{030D}\x1b[39m");
    var frame = try client.frame();
    defer frame.deinit();
    try std.testing.expectEqual(@as(usize, 1), frame.images.len);
    try std.testing.expectEqual(@as(u32, 41), frame.images[0].image_id);
    try std.testing.expectEqual(model.ImagePlacement.Layer.below_text, frame.images[0].layer);
    try std.testing.expectEqual([2]i32{ 0, 0 }, [2]i32{ frame.images[0].col, frame.images[0].row });
    for (frame.visibleCells()[0..2]) |*cell| try std.testing.expectEqualStrings(" ", cell.text());
}

test "client terminal frames no image once the program deletes them all" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer client.deinit();
    try test_term.feedImage(client, a, "a=T,i=51,t=d,f=32,s=1,v=1,C=1", 1, 1);
    var before = try client.frame();
    defer before.deinit();
    try std.testing.expectEqual(@as(usize, 1), before.images.len);
    try client.feedVT("\x1b_Ga=d,d=A\x1b\\");
    var after = try client.frame();
    defer after.deinit();
    try std.testing.expectEqual(@as(usize, 0), after.images.len);
}

test "client terminal frames an image scrolled into the history, live and after a reattach" {
    const a = std.testing.allocator;
    const apc = try test_term.kittyImage(a, "a=T,i=61,t=d,f=32,s=8,v=16", 8, 16);
    defer a.free(apc);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    try bytes.appendSlice(a, apc);
    for (0..8) |_| try bytes.appendSlice(a, "\r\nline");
    const live = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer live.deinit();
    try live.feedVT(bytes.items);
    const restored = try test_term.clientAt(a, 16, 4, 8, 16, bytes.items);
    defer restored.deinit();
    for ([_]*ClientTerminal{ live, restored }) |client| {
        var bottom = try client.frame();
        defer bottom.deinit();
        try std.testing.expectEqual(@as(usize, 0), bottom.images.len);
        client.scroll(-100);
        var top = try client.frame();
        defer top.deinit();
        try std.testing.expectEqual(@as(usize, 1), top.images.len);
        try std.testing.expectEqual(@as(i32, 0), top.images[0].row);
    }
}

test "client terminal holds the server's Kitty storage and APC limits on both screens" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 8, 16, "");
    defer client.deinit();
    try std.testing.expectEqual(@as(usize, 134_217_728), client.engine.screens.active.kitty_images.total_limit);
    try std.testing.expectEqual(@as(usize, 178_956_972), kitty_apc_limit);
    try std.testing.expectEqual(kitty_apc_limit, client.stream.handler.base.apc_handler.max_bytes.get(.kitty).?);
    try client.feedVT("\x1b[?1049h");
    try std.testing.expectEqual(@as(usize, 134_217_728), client.engine.screens.active.kitty_images.total_limit);
}

test "client terminal drops an image over a small Kitty storage limit on restore and live" {
    const a = std.testing.allocator;
    const apc = try test_term.kittyImage(a, "a=T,i=21,t=d,f=32,s=64,v=64", 64, 64);
    defer a.free(apc);
    const bytes = try test_term.snapshotBytesAt(a, 16, 4, 8, 16, apc);
    defer a.free(bytes);
    const client = try ClientTerminal.restore(a, std.testing.io, bytes, 4096);
    defer client.deinit();
    try std.testing.expectEqual(@as(usize, 0), client.engine.screens.active.kitty_images.images.count());
    try client.feedVT(apc);
    try std.testing.expectEqual(@as(usize, 0), client.engine.screens.active.kitty_images.images.count());
}

test "client terminal narrowing and heightening together keeps a bottom prompt on the bottom row, a resize trims the blank rows under the prompt as rex's does, whatever nom holds on them, and a frame says where its rows will be once a height change lands" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "");
    defer client.deinit();
    try client.applyServerGeometry(96, 21, 0, 0);
    for (0..200) |i| {
        var line: [16]u8 = undefined;
        try client.feedVT(try std.fmt.bufPrint(&line, "{d}\r\n", .{i}));
    }
    try client.feedVT("$ ");
    try std.testing.expectEqual(@as(u16, 20), client.engine.screens.active.cursor.y);
    // Check Pane hashes the last 21 lines, the screen, of the trimmed text:
    // a line above them doesn't count, a changed one in them does.
    var tail: std.ArrayList(u8) = .empty;
    defer tail.deinit(a);
    for (180..200) |i| try tail.print(a, "{d}\n", .{i});
    try tail.appendSlice(a, "$");
    const checked = try client.check(a);
    try std.testing.expectEqual(@as(u16, 21), checked.rows);
    try std.testing.expectEqual(tailHash(tail.items, 21), checked.hash);
    const above = try std.fmt.allocPrint(a, "179\n{s}\n", .{tail.items});
    defer a.free(above);
    try std.testing.expectEqual(checked.hash, tailHash(above, 21));
    try std.testing.expect(checked.hash != tailHash(above, 22));
    try client.applyServerGeometry(74, 34, 0, 0);
    try std.testing.expectEqual(@as(u16, 33), client.engine.screens.active.cursor.y);

    // A resize trims the blank rows under a prompt, and the prompt keeps its
    // row, whatever nom's own view holds: a press held on one of them, a drag into
    // them, a drag wholly in them, Find over a scrollback, copy mode's cursor
    // there, and a selection under a full-screen program's screen keep none
    // of them, so the screen's top stays out of the scrollback. Each
    // leg resizes a replica beside one with none of nom's pins: columns
    // alone, which rewraps the lines, rows alone, with more columns, and
    // with fewer.
    var lines: std.ArrayList(u8) = .empty;
    defer lines.deinit(a);
    // A scrollback first, which Find's search of the history reads.
    for (0..50) |i| try lines.print(a, "old{d}\r\n", .{i});
    try lines.appendSlice(a, "\x1b[H\x1b[2J");
    for (0..10) |i| try lines.print(a, "line{d}, long enough to wrap at 34 columns\r\n", .{i});
    try lines.appendSlice(a, "$ make test");
    const Leg = enum { press, drag, blank, find, copy, alternate };
    for (std.enums.values(Leg)) |leg| {
        const rex = try test_term.clientAt(a, 60, 38, 10, 20, lines.items);
        defer rex.deinit();
        const nom = try test_term.clientAt(a, 60, 38, 10, 20, lines.items);
        defer nom.deinit();
        // Cells of 10 by 20 pixels: rows 25 and 30 are blank, under the
        // prompt on row 10.
        const blank = 30 * 20 + 5;
        try std.testing.expect(nom.engine.screens.active.pages.scrollbar().total > 38);
        if (leg == .drag or leg == .alternate) try nom.select(.{ .step = .press, .x = 15, .y = 2 * 20 + 5, .cell_w = 10, .cell_h = 20 });
        if (leg == .press) try nom.select(.{ .step = .press, .x = 55, .y = blank, .cell_w = 10, .cell_h = 20 });
        if (leg == .blank) try nom.select(.{ .step = .press, .x = 15, .y = 25 * 20 + 5, .cell_w = 10, .cell_h = 20 });
        // The drag ends at column 3, left of the prompt's end: the selection
        // still takes the whole prompt.
        if (leg == .drag) try nom.select(.{ .step = .drag, .x = 35, .y = blank, .cell_w = 10, .cell_h = 20 });
        if (leg == .alternate or leg == .blank) try nom.select(.{ .step = .drag, .x = 55, .y = blank, .cell_w = 10, .cell_h = 20 });
        if (leg != .find and leg != .copy and leg != .press) try nom.select(.{ .step = .release, .x = if (leg == .drag) 35 else 55, .y = blank, .cell_w = 10, .cell_h = 20 });
        const selected: ?[]u8 = if (leg == .drag) try nom.copySelection(a) else null;
        defer if (selected) |s| a.free(s);
        if (selected) |s| try std.testing.expect(std.mem.endsWith(u8, s, "\n$ make test"));
        if (leg == .blank) try std.testing.expect(nom.selectionRange() != null);
        if (leg == .find) {
            nom.findSet("line");
            while (nom.findStep()) {}
        }
        if (leg == .copy) {
            nom.copyEnter();
            _ = nom.copyDo(.{ .op = .{ .move = .view_bottom } });
        }
        if (leg == .alternate) for ([_]*ClientTerminal{ rex, nom }) |t| try t.feedVT("\x1b[?1049h");
        for ([_][2]u16{ .{ 34, 38 }, .{ 60, 24 }, .{ 80, 20 }, .{ 34, 16 } }) |size| {
            try rex.applyServerGeometry(size[0], size[1], 10, 20);
            try nom.applyServerGeometry(size[0], size[1], 10, 20);
            if (leg == .alternate) for ([_]*ClientTerminal{ rex, nom }) |t| try t.feedVT("\x1b[?1049l\x1b[?1049h");
            try std.testing.expectEqual(rex.engine.screens.active.cursor.y, nom.engine.screens.active.cursor.y);
            const want = try rex.checkText(a);
            defer a.free(want);
            const got = try nom.checkText(a);
            defer a.free(got);
            try std.testing.expectEqualStrings(want, got);
            // The press held went with its row: a drag at its pixel selects
            // nothing, where one from the prompt's end took blank cells.
            if (leg == .press) try nom.select(.{ .step = .drag, .x = 55, .y = blank, .cell_w = 10, .cell_h = 20 });
            if (leg == .press) try std.testing.expect(nom.engine.screens.active.selection == null);
        }
        if (leg == .alternate) for ([_]*ClientTerminal{ rex, nom }) |t| try t.feedVT("\x1b[?1049l");
        try std.testing.expectEqual(rex.engine.screens.active.cursor.y, nom.engine.screens.active.cursor.y);
        const want = try rex.checkText(a);
        defer a.free(want);
        const got = try nom.checkText(a);
        defer a.free(got);
        try std.testing.expectEqualStrings(want, got);
        // What nom held still works: the drag's selection copies the same
        // text, the whole prompt, one wholly in the trimmed rows is gone with
        // them, and Find counts every match.
        if (leg == .blank) try std.testing.expect(nom.engine.screens.active.selection == null);
        if (selected) |s| {
            const now = try nom.copySelection(a);
            defer a.free(now);
            try std.testing.expectEqualStrings(s, now);
        }
        if (leg == .find) {
            while (nom.findStep()) {}
            try std.testing.expectEqual(@as(u32, 10), nom.find.?.report(&nom.engine).total);
        }
    }

    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(a);
    for (0..40) |i| try history.print(a, "row{d}\r\n", .{i});
    const screens = [_]struct { past: bool = false, then: []const u8 }{
        .{ .then = "one\r\ntwo\r\n$ " },
        .{ .past = true, .then = "$ " },
        .{ .past = true, .then = "$ \x1b[3;1H" },
        .{ .past = true, .then = "\x1b[H\x1b[2J$ " },
        .{ .past = true, .then = "\x1b[5;1H\x1b[J$ " },
        .{ .then = "one\r\n\r\n\r\n\r\n   \x1b[H" },
        .{ .then = "\x1b[?1049htop\x1b[10;1Hstatus\x1b[4;1H" },
        .{ .then = "\x1b[?1049htop\x1b[10;1Hstatus" },
        .{ .then = "a\r\nb\r\nc\r\nd\r\ne\r\nf\r\ng\r\nh\r\ni\r\nj\r\nk\r\nl\r\n$ " },
    };
    for (screens, 0..) |screen, case| for ([_]u16{ 3, 6, 9, 11, 14, 24 }) |height| for ([_]i32{ 0, 5 }) |back| {
        errdefer std.debug.print("screen {d}, {d} rows, scrolled back {d}\n", .{ case, height, back });
        const bytes = try std.mem.concat(a, u8, &.{ if (screen.past) history.items else "", screen.then });
        defer a.free(bytes);
        const replica = try test_term.clientAt(a, 20, 10, 10, 20, bytes);
        defer replica.deinit();
        if (back > 0) replica.scroll(-back);
        var before = try replica.frame();
        defer before.deinit();
        const shift = fit.rowShift(&before, height);
        try replica.applyServerGeometry(20, height, 10, 20);
        var after = try replica.frame();
        defer after.deinit();
        for (0..before.rows) |row| {
            var line: [20]u8 = undefined;
            const text = test_term.rowText(&before, row, &line);
            if (std.mem.trim(u8, text, " ").len == 0) continue;
            const moved = @as(i32, @intCast(row)) + shift;
            var landed: ?i32 = null;
            for (0..after.rows) |new| {
                var held: [20]u8 = undefined;
                if (std.mem.eql(u8, test_term.rowText(&after, new, &held), text)) landed = @intCast(new);
            }
            try std.testing.expectEqual(if (moved >= 0 and moved < height) moved else null, landed);
        }
    };
}

test "a double click's drag extends by words, a triple click takes a whole line, a click clears, a drag past the top scrolls a row a tick, and Select All takes the scrollback, however long" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "");
    defer client.deinit();
    try client.feedVT("one\r\ntwo\r\n  ab cd ef\r\nthree\r\nfour");
    // Cells of 10 by 20 pixels; "  ab cd ef" is the view's row 1.
    const Step = struct { step: @FieldType(ClientTerminal.Select, "step"), clicks: u8 = 1, col: u16, want: ?[2]u16 };
    for ([_]Step{
        .{ .step = .press, .clicks = 2, .col = 2, .want = .{ 2, 3 } },
        .{ .step = .drag, .col = 8, .want = .{ 2, 9 } },
        .{ .step = .release, .col = 8, .want = .{ 2, 9 } },
        .{ .step = .press, .col = 6, .want = null },
        .{ .step = .press, .clicks = 3, .col = 6, .want = .{ 0, 15 } },
    }) |s| {
        try client.select(.{ .step = s.step, .clicks = s.clicks, .x = @as(f64, @floatFromInt(s.col)) * 10 + 5, .y = 30, .cell_w = 10, .cell_h = 20 });
        const got = client.selectionRange();
        try std.testing.expectEqual(s.want, if (got) |r| [2]u16{ r.start.x, r.end.x } else null);
    }
    // Each tick takes the row then under the pointer: "one", from the scrollback.
    const pages = &client.engine.screens.active.pages;
    try std.testing.expectEqual(@as(usize, 1), pages.scrollbar().offset);
    for ([_]@FieldType(ClientTerminal.Select, "step"){ .press, .drag, .tick, .release }) |step|
        try client.select(.{ .step = step, .x = 15, .y = if (step == .press) 30 else -5, .cell_w = 10, .cell_h = 20 });
    try std.testing.expectEqual(@as(usize, 0), pages.scrollbar().offset);
    const dragged = try client.copySelection(a);
    defer a.free(dragged);
    try std.testing.expectEqualStrings("ne\ntwo\n", dragged);
    try client.feedVT(&@as([20_000]u8, @splat('r')));
    try client.selectAll();
    const text = try client.copySelection(a);
    defer a.free(text);
    try std.testing.expectEqualStrings("one\ntwo\n  ab cd ef\nthree\nfour" ++ @as([20_000]u8, @splat('r')), text);
}

test "a page moves the view by the terminal's rows, and a prompt jump puts the next OSC 133 prompt at the top, or stays past the last; a frame says which rows the engine wrapped, also one wrapped since the last frame, and holds the wrapped line's text out of view up to its bound, from above only where text runs up to the view" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "");
    defer client.deinit();
    // Prompts on rows 0, 4 and 8, each with three lines of output, then a
    // screenful, so the last prompt is above the live screen.
    for (0..3) |_| try client.feedVT("\x1b]133;A\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07o\r\no\r\no\r\n");
    try client.feedVT("1\r\n2\r\n3\r\n4");
    client.engine.scrollViewport(.top);
    const pages = &client.engine.screens.active.pages;
    for ([_]struct { by: enum { page, prompt }, n: i8, top: usize }{
        .{ .by = .page, .n = 1, .top = 4 },
        .{ .by = .page, .n = -1, .top = 0 },
        .{ .by = .prompt, .n = 1, .top = 4 },
        .{ .by = .prompt, .n = 1, .top = 8 },
        .{ .by = .prompt, .n = 1, .top = 8 },
        .{ .by = .prompt, .n = -1, .top = 4 },
    }) |step| {
        if (step.by == .page) client.scrollPages(step.n) else client.jumpPrompt(step.n);
        try std.testing.expectEqual(step.top, pages.scrollbar().offset);
    }

    const narrow = try test_term.clientAt(a, 4, 3, 0, 0, "");
    defer narrow.deinit();
    const Wrapped = struct { cols: u16 = 0, feed: []const u8 = "", scroll: i32 = 0, wraps: [3]bool, above: ?[]const u8 = null, below: ?[]const u8 = null };
    for ([_]Wrapped{
        .{ .feed = "abcd", .wraps = .{ false, false, false } },
        .{ .feed = "ef", .wraps = .{ true, false, false } },
        .{ .feed = "\r\ng  日h\r\n1234\r\n5", .wraps = .{ false, false, false }, .above = "g  " },
        .{ .scroll = -1, .wraps = .{ true, false, false } },
        .{ .scroll = -1, .wraps = .{ false, true, false }, .above = "abcd" },
        .{ .scroll = -99, .wraps = .{ true, false, true }, .below = "日h" },
        .{ .feed = "\x1b[H\x1b[2J\x1b[3Jabc  fghijklmnopqrst", .scroll = 99, .wraps = .{ true, true, false }, .above = "abc  fgh" },
        .{ .scroll = -99, .wraps = .{ true, true, true }, .below = "mnopqrst" },
        .{ .feed = "\x1b[H\x1b[2J\x1b[3Jab日cd\r\n1\r\n2", .scroll = 99, .wraps = .{ false, false, false }, .above = "ab日" },
        .{ .cols = 8, .feed = "\x1b[H\x1b[2J\x1b[3Jab\x1b[5Gcd\r\n1\r\n2", .wraps = .{ false, false, false } },
        .{ .cols = 4, .wraps = .{ false, false, false } },
    }) |step| {
        if (step.cols > 0) try narrow.applyServerGeometry(step.cols, 3, 0, 0);
        if (step.feed.len > 0) try narrow.feedVT(step.feed);
        if (step.scroll != 0) narrow.scroll(step.scroll);
        var frame = try narrow.frame();
        defer frame.deinit();
        try std.testing.expectEqualSlices(bool, &step.wraps, frame.wraps);
        try std.testing.expectEqualDeep(step.above, @as(?[]const u8, frame.wrapped_above));
        try std.testing.expectEqualDeep(step.below, @as(?[]const u8, frame.wrapped_below));
    }

    const cells = presentation.wrapped_context_cells;
    const giant = try test_term.clientAt(a, 64, 4, 0, 0, "");
    defer giant.deinit();
    try giant.feedVT(&@as([3 * cells]u8, @splat('g')));
    giant.scroll(-@as(i32, cells / 64 + 20));
    var frame = try giant.frame();
    defer frame.deinit();
    try std.testing.expectEqual(cells, frame.wrapped_above.?.len);
    try std.testing.expectEqual(cells, frame.wrapped_below.?.len);
    giant.scroll(-99999);
    var first = try giant.frame();
    defer first.deinit();
    try std.testing.expectEqual(null, first.wrapped_above);
}

test "copy mode begins at the cursor and scrolls to it, yanks a selection and leaves with the view back, steps by Find's matches from the cursor, and ends with the screen it held" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "");
    defer client.deinit();
    try client.feedVT("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix three");
    client.engine.scrollViewport(.top);
    const pages = &client.engine.screens.active.pages;
    // The view is two rows above the live screen when copy mode begins at
    // the cursor, on the sixth row: the view follows it down.
    client.copyEnter();
    var v = try client.frame();
    defer v.deinit();
    try std.testing.expectEqual(model.CopyView{ .x = 9, .y = 3, .kind = null, .line = 6, .col = 10 }, v.copy.?);
    try std.testing.expectEqual(@as(usize, 2), pages.scrollbar().offset);
    // v, Home, gg: the selection reaches the first row, drawn by whole rows.
    for ([_]copy_mode.Op{ .{ .select = .char }, .{ .move = .line_start }, .{ .move = .top } }) |op| try std.testing.expect(client.copyDo(.{ .op = op }) == null);
    var top = try client.frame();
    defer top.deinit();
    try std.testing.expectEqual(@as(u32, 1), top.copy.?.line);
    try std.testing.expectEqual(@as(usize, 0), pages.scrollbar().offset);
    try std.testing.expectEqual(model.SelectionRange{ .start = .{ .x = 0, .y = 0 }, .end = .{ .x = 15, .y = 5 } }, top.selection.?);
    // y copies exactly the text from the cursor to the anchor, and leaves
    // with the view where it was before.
    client.engine.scrollViewport(.bottom);
    const yanked = client.copyDo(.{ .op = .yank }).?;
    defer a.free(yanked);
    try std.testing.expectEqualStrings("one\ntwo\nthree\nfour\nfive\nsix three", yanked);
    try std.testing.expect(client.copy == null);
    try std.testing.expectEqual(@as(usize, 0), pages.scrollbar().offset);
    // A search from the cursor: past the last match it wraps to the first,
    // n goes on to the next, N back, and leaving ends the search it began.
    client.copyEnter();
    client.findSet("three");
    while (client.findStep()) {}
    for ([_]struct { op: copy_mode.Op, line: u32, col: u32 }{
        .{ .op = .{ .jump = true }, .line = 3, .col = 1 },
        .{ .op = .{ .search_again = false }, .line = 6, .col = 5 },
        .{ .op = .{ .search_again = true }, .line = 3, .col = 1 },
        .{ .op = .{ .search_again = true }, .line = 6, .col = 5 },
    }) |step| {
        _ = client.copyDo(.{ .op = step.op });
        const at = client.copy.?.view(&client.engine);
        try std.testing.expectEqual([2]u32{ step.line, step.col }, [2]u32{ at.line, at.col });
    }
    client.copyExit();
    try std.testing.expect(client.find == null and client.copy == null);
    // The alternate screen takes the screen copy mode held.
    client.copyEnter();
    try client.feedVT("\x1b[?1049h");
    try std.testing.expect(client.copy == null);
}

test "a reattach snapshot carries the program's cursor request" {
    const a = std.testing.allocator;
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "\x1b[?1049h\x1b[6 q\x1b[?1049l");
    defer client.deinit();
    var frame = try client.frame();
    defer frame.deinit();
    try std.testing.expectEqual(@as(?model.CursorRequest, .{ .shape = .block, .blink = false }), frame.cursor_request);
}
