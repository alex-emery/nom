//! Turns ghostty's screen into the viewport model with its image placements, reusing unchanged rows.
const std = @import("std");
const ghostty = @import("ghostty-vt");
const model = @import("model.zig");
const ClientTerminal = @import("terminal.zig").ClientTerminal;
pub const wrapped_context_cells = 8 * 1024;
pub fn selectionRange(self: *ClientTerminal) ?model.SelectionRange {
    const screen = self.engine.screens.active;
    var selected = screen.selection orelse return null;
    const a = selected.startPtr();
    const b = selected.endPtr();
    if (a.garbage or b.garbage) {
        screen.clearSelection();
        return null;
    }
    const tag: ghostty.point.Tag = if (screen.pages.limits.bytes.explicit == 0) .active else .screen;
    const pa = screen.pages.pointFromPin(tag, a.*) orelse {
        screen.clearSelection();
        return null;
    };
    const pb = screen.pages.pointFromPin(tag, b.*) orelse {
        screen.clearSelection();
        return null;
    };
    const range: model.SelectionRange = switch (tag) {
        .active => .{ .start = .{ .x = @intCast(pa.active.x), .y = @intCast(pa.active.y) }, .end = .{ .x = @intCast(pb.active.x), .y = @intCast(pb.active.y) } },
        .screen => .{ .start = .{ .x = @intCast(pa.screen.x), .y = @intCast(pa.screen.y) }, .end = .{ .x = @intCast(pb.screen.x), .y = @intCast(pb.screen.y) } },
        .viewport, .history => unreachable,
    };
    if (range.start.x == range.end.x and range.start.y == range.end.y) return null;
    return range;
}
fn rgb(v: ghostty.color.RGB) u24 {
    return (@as(u24, v.r) << 16) | (@as(u24, v.g) << 8) | v.b;
}
const CellColors = struct {
    palette: ghostty.color.Palette,
    mask: ghostty.color.PaletteMask,
    foreground: ghostty.color.DynamicRGB,
    background: ghostty.color.DynamicRGB,

    fn capture(t: *const ghostty.Terminal) CellColors {
        return .{ .palette = t.colors.palette.current, .mask = t.colors.palette.mask, .foreground = t.colors.foreground, .background = t.colors.background };
    }
    fn color(self: *const CellColors, v: ghostty.Style.Color, dynamic: ghostty.color.DynamicRGB) model.Color {
        return switch (v.value()) {
            .none => if (dynamic.override) |r| .{ .rgb = rgb(r) } else .default,
            .rgb => |r| .{ .rgb = rgb(r) },
            .palette => |i| if (self.mask.isSet(i)) .{ .rgb = rgb(self.palette[i]) } else .{ .palette = i },
        };
    }
};

fn normalize(raw: anytype, style: ghostty.Style, grapheme: []const u21, colors: *const CellColors) model.Cell {
    const flags = style.flags;
    var cell: model.Cell = .{ .len = 0, .width = switch (raw.wide) {
        .wide => 2,
        .spacer_tail => 0,
        else => 1,
    }, .fg = colors.color(style.fg_color, colors.foreground), .bg = colors.color(switch (raw.content_tag) {
        .bg_color_palette => .palette(raw.content.color_palette.data),
        .bg_color_rgb => .rgb(.{ .r = raw.content.color_rgb.r, .g = raw.content.color_rgb.g, .b = raw.content.color_rgb.b }),
        else => style.bg_color,
    }, colors.background), .underline_color = colors.color(style.underline_color, .unset), .flags = .{ .bold = flags.bold, .italic = flags.italic, .underline = switch (flags.underline) {
        inline else => |underline| @field(model.Underline, @tagName(underline)),
    }, .inverse = flags.inverse, .faint = flags.faint, .strike = flags.strikethrough, .invisible = flags.invisible } };
    if (cell.width != 0 and raw.wide != .spacer_head) {
        // A Kitty placeholder's image draws there, not its character: a
        // blank, as Ghostty's shaper makes it.
        if (raw.codepoint() == ghostty.kitty.graphics.unicode.placeholder) {
            appendCp(&cell, ' ') catch unreachable;
        } else {
            appendCp(&cell, if (raw.codepoint() == 0) ' ' else raw.codepoint()) catch unreachable;
            for (grapheme) |cp| appendCp(&cell, cp) catch {
                if (std.mem.endsWith(u8, cell.text(), zero_width_joiner)) cell.len -= zero_width_joiner.len;
                break;
            };
        }
        if (cell.len == 0) appendCp(&cell, ' ') catch unreachable;
    }
    return cell;
}
fn cachedCell(cells: anytype, x: usize, colors: *const CellColors) model.Cell {
    const raw = cells.items(.raw)[x];
    return normalize(raw, if (raw.style_id == 0) .{} else cells.items(.style)[x], if (raw.content_tag == .codepoint_grapheme) cells.items(.grapheme)[x] else &.{}, colors);
}

const zero_width_joiner = "\u{200d}";

fn appendCp(cell: *model.Cell, cp: u21) error{CellFull}!void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch return;
    if (!model.safeText(buf[0..n])) return;
    if (cell.len + n > cell.bytes.len) return error.CellFull;
    @memcpy(cell.bytes[cell.len..][0..n], buf[0..n]);
    cell.len += n;
}
fn metadata(self: *ClientTerminal) model.Viewport {
    const screen = self.engine.screens.active;
    const bar = screen.pages.scrollbar();
    const alternate = self.engine.screens.active_key == .alternate;
    const available: usize = if (alternate) 0 else bar.total -| bar.len;
    const effective: usize = if (alternate) 0 else available -| bar.offset;
    const top = bar.total -| bar.len -| effective;
    const cols = self.engine.cols;
    const rows = self.engine.rows;
    var v: model.Viewport = .{ .cols = @intCast(cols), .rows = @intCast(rows), .cursor_x = @intCast(screen.cursor.x), .cursor_y = @intCast(screen.cursor.y), .cursor_visible = self.engine.modes.get(.cursor_visible), .cursor_request = if (self.engine.cursor.is_default) null else .{ .shape = switch (screen.cursor.cursor_style) {
        .bar => .bar,
        .underline => .underline,
        .block, .block_hollow => .block,
    }, .blink = self.engine.modes.get(.cursor_blinking) }, .screen_mode = if (alternate) .alternate else .primary, .visible_offset = @intCast(top), .effective_distance = @intCast(effective), .selection = selectionRange(self) };
    copyInputModes(self, &v);
    v.image_cell = .{ self.engine.width_px / cols, self.engine.height_px / rows };
    v.background_override = if (self.engine.colors.background.override) |r| rgb(r) else null;
    v.cursor_override = if (self.engine.colors.cursor.override) |r| rgb(r) else null;
    return v;
}

pub const Cache = struct {
    state: ghostty.RenderState = .empty,
    colors: CellColors = undefined,
    links: std.ArrayList(model.HyperlinkSpan) = .empty,

    pub fn deinit(self: *Cache, a: std.mem.Allocator) void {
        self.state.deinit(a);
        freeLinks(a, &self.links);
    }

    pub fn update(self: *Cache, owner: *ClientTerminal) !void {
        errdefer owner.stream.handler.base.semantic_failure = true;
        const next = metadata(owner);
        const colors = CellColors.capture(&owner.engine);
        const screen = owner.engine.screens.active;
        var targets: BorrowedLinks = .{};
        var it = screen.pages.getTopLeft(.viewport).pageIterator(.right_down, null);
        var y: usize = 0;
        while (y < next.rows) {
            const chunk = it.next() orelse break;
            const page = chunk.node.page();
            const take = @min(@as(usize, chunk.end - chunk.start), next.rows - y);
            const rows = page.rows.ptr(page.memory)[chunk.start..][0..take];
            for (rows) |*row| {
                if (row.hyperlink) targets.appendRow(page, page.getCells(row), next.visible_offset + y);
                y += 1;
            }
        }
        const links_changed = !linksEqual(self.links.items, targets.slice());
        var staged: std.ArrayList(model.HyperlinkSpan) = .empty;
        defer freeLinks(owner.allocator, &staged);
        if (links_changed) {
            try staged.ensureTotalCapacity(owner.allocator, targets.len);
            for (targets.slice()) |target| {
                const uri = try owner.allocator.dupe(u8, target.uri);
                staged.appendAssumeCapacity(.{ .x_start = target.x_start, .x_end = target.x_end, .y = target.y, .uri = uri });
            }
        }
        self.state.selection_cache = null;
        try self.state.update(owner.allocator, &owner.engine);
        self.state.clean();
        if (links_changed) std.mem.swap(std.ArrayList(model.HyperlinkSpan), &self.links, &staged);
        self.colors = colors;
    }
};
fn linksEqual(a: []const model.HyperlinkSpan, b: []const model.HyperlinkSpan) bool {
    if (a.len != b.len) return false;
    for (a, b) |lhs, rhs| {
        if (lhs.x_start != rhs.x_start or lhs.x_end != rhs.x_end or lhs.y != rhs.y or !std.mem.eql(u8, lhs.uri, rhs.uri)) return false;
    }
    return true;
}
fn freeLinks(a: std.mem.Allocator, links: *std.ArrayList(model.HyperlinkSpan)) void {
    for (links.items) |link| a.free(link.uri);
    links.deinit(a);
}
const BorrowedLinks = struct {
    items: [model.max_hyperlink_spans]model.HyperlinkSpan = undefined,
    len: usize = 0,
    fn slice(self: *const BorrowedLinks) []const model.HyperlinkSpan {
        return self.items[0..self.len];
    }
    fn append(self: *BorrowedLinks, start: usize, end: usize, y: usize, uri: []const u8) void {
        if (self.len == self.items.len or start >= end or uri.len == 0 or uri.len > model.max_hyperlink_uri_bytes or !model.safeText(uri)) return;
        self.items[self.len] = .{ .x_start = @intCast(start), .x_end = @intCast(end), .y = @intCast(y), .uri = uri };
        self.len += 1;
    }
    fn appendRow(self: *BorrowedLinks, page: anytype, cells: anytype, y: usize) void {
        var active: ?[]const u8 = null;
        var start: usize = 0;
        for (cells, 0..) |*raw, x| {
            const uri: ?[]const u8 = if (raw.hyperlink) uri: {
                const id = page.lookupHyperlink(raw) orelse break :uri null;
                break :uri page.hyperlink_set.get(page.memory, id).uri.slice(page.memory);
            } else null;
            if (active) |current| {
                if (uri != null and std.mem.eql(u8, current, uri.?)) continue;
                self.append(start, x, y, current);
                active = null;
            }
            if (uri) |value| {
                active = value;
                start = x;
            }
        }
        if (active) |current| self.append(start, cells.len, y, current);
    }
};

pub fn frame(self: *ClientTerminal) !model.Viewport {
    var v = try model.Viewport.init(self.allocator, metadata(self));
    errdefer v.deinit();
    try v.ensureHyperlinks(self.allocator, self.render_cache.links.items.len);
    for (self.render_cache.links.items) |target| {
        const uri = try self.allocator.dupe(u8, target.uri);
        v.hyperlinks[v.hyperlink_count] = .{ .x_start = target.x_start, .x_end = target.x_end, .y = target.y, .uri = uri };
        v.hyperlink_count += 1;
    }
    for (self.render_cache.state.row_data.items(.cells), 0..) |row, y| {
        const cells = row.slice();
        for (0..v.cols) |x| v.buffer_cells[y * v.cols + x] = cachedCell(cells, x, &self.render_cache.colors);
    }
    try copyWraps(self, &v);
    v.images = try placements(self);
    return v;
}

fn copyWraps(self: *ClientTerminal, v: *model.Viewport) !void {
    const screen = self.engine.screens.active;
    const top = screen.pages.getTopLeft(.viewport);
    var bottom = top;
    for (v.wraps, 0..) |*wraps, y| {
        bottom = top.down(y) orelse break;
        wraps.* = bottom.rowAndCell().row.wrap;
    }
    const limit = @max(1, wrapped_context_cells / v.cols);
    var first = top;
    for (0..limit) |_| {
        const above = first.up(1) orelse break;
        if (!above.rowAndCell().row.wrap) break;
        first = above;
    }
    if (!first.eql(top)) {
        const end = rowEnd(top.up(1).?);
        const cell = end.rowAndCell().cell;
        if (cell.hasText() or cell.wide == .spacer_tail) v.wrapped_above = try screen.selectionString(self.allocator, .{ .sel = .init(first, end, false), .trim = false });
    }
    var last = bottom;
    for (0..limit) |_| {
        if (!last.rowAndCell().row.wrap) break;
        last = last.down(1) orelse break;
    }
    if (!last.eql(bottom)) v.wrapped_below = try screen.selectionString(self.allocator, .{ .sel = .init(bottom.down(1).?, rowEnd(last), false), .trim = false });
}

fn rowEnd(row: ghostty.Pin) ghostty.Pin {
    var end = row.right(row.node.cols() - 1);
    if (end.rowAndCell().cell.wide == .spacer_head) end.x -= 1;
    return end;
}
/// The images to draw, as RenderState placed them, by layer and then z.
fn placements(self: *ClientTerminal) ![]model.ImagePlacement {
    var list: std.ArrayList(model.ImagePlacement) = .empty;
    errdefer list.deinit(self.allocator);
    var it = self.render_cache.state.imagePlacementIterator();
    while (it.next()) |p| {
        try list.append(self.allocator, .{
            .image_id = p.image_id,
            .generation = p.image_generation,
            .layer = switch (p.layer) {
                inline else => |layer| @field(model.ImagePlacement.Layer, @tagName(layer)),
            },
            .z = p.z,
            .col = p.x,
            .row = p.y,
            .offset_x = p.offset_x,
            .offset_y = p.offset_y,
            .width = p.width,
            .height = p.height,
            .source = .{ p.source_x, p.source_y, p.source_width, p.source_height },
        });
    }
    std.mem.sort(model.ImagePlacement, list.items, {}, drawnBefore);
    return list.toOwnedSlice(self.allocator);
}

fn drawnBefore(_: void, a: model.ImagePlacement, b: model.ImagePlacement) bool {
    return if (a.layer != b.layer) @backingInt(a.layer) < @backingInt(b.layer) else a.z < b.z;
}

pub fn copyInputModes(self: *ClientTerminal, v: *model.Viewport) void {
    const mouse_tracking: model.MouseTracking = switch (self.engine.flags.mouse_event) {
        .none => .none,
        .x10 => .press,
        .normal => .click,
        .button => .drag,
        .any => .motion,
    };
    v.mouse_tracking = mouse_tracking;
    v.alt_scroll = self.engine.modes.get(.mouse_alternate_scroll);
}

test "normalization retains safe whole UTF8 codepoints, the longest emoji whole and a longer one cut between its people, background intent, an underline's style and colour, and hyperlink bounds, and gives no text to the filler before a wrapped wide character" {
    const colors: CellColors = .{ .palette = ghostty.color.default, .mask = .empty, .foreground = .{ .override = null, .default = null }, .background = .{ .override = null, .default = null } };
    var raw: ghostty.Cell = .{ .content_tag = .codepoint_grapheme, .content = .{ .codepoint = .{ .data = 'e' } } };
    const cell = normalize(raw, .{}, &(@as([32]u21, @splat(0x301))), &colors);
    try std.testing.expectEqual(@as(u8, 35), cell.len);
    raw.content.codepoint.data = 0x1f9d1;
    const kiss = [_]u21{ 0x1f3fb, 0x200d, 0x2764, 0xfe0f, 0x200d, 0x1f48b, 0x200d, 0x1f9d1, 0x1f3ff };
    try std.testing.expectEqualStrings("\u{1f9d1}\u{1f3fb}\u{200d}\u{2764}\u{fe0f}\u{200d}\u{1f48b}\u{200d}\u{1f9d1}\u{1f3ff}", normalize(raw, .{}, &kiss, &colors).text());
    const joined = [_]u21{ 0x200d, 0x1f9d1, 0x200d, 0x1f9d1, 0x200d, 0x1f9d1, 0x200d, 0x1f9d1, 0x200d, 0x1f9d1, 0x301 };
    try std.testing.expectEqualStrings("\u{1f9d1}\u{200d}\u{1f9d1}\u{200d}\u{1f9d1}\u{200d}\u{1f9d1}\u{200d}\u{1f9d1}", normalize(raw, .{}, &joined, &colors).text());
    raw.content.codepoint.data = 'e';
    try std.testing.expect(model.safeText(cell.text()));
    const filtered = normalize(raw, .{}, &.{ 0x1b, 0x85, 0x301 }, &colors);
    try std.testing.expectEqualStrings("é", filtered.text());
    try std.testing.expectEqual(model.Underline.none, filtered.flags.underline);
    try std.testing.expectEqual(model.Color.default, filtered.underline_color);
    for ([_]model.Underline{ .single, .double, .curly, .dotted, .dashed }, 1..) |want, style| {
        const underlined = normalize(raw, .{ .underline_color = .rgb(.{ .r = 1, .g = 2, .b = 3 }), .flags = .{ .underline = @fromBackingInt(@intCast(style)) } }, &.{}, &colors);
        try std.testing.expectEqual(want, underlined.flags.underline);
        try std.testing.expectEqual(model.Color{ .rgb = 0x010203 }, underlined.underline_color);
    }
    raw = .{ .content_tag = .bg_color_palette, .content = .{ .color_palette = .{ .data = 3 } } };
    const background = normalize(raw, .{}, &.{}, &colors);
    try std.testing.expectEqualStrings(" ", background.text());
    try std.testing.expectEqual(@as(u8, 3), background.bg.palette);
    try std.testing.expectEqualStrings("", normalize(ghostty.Cell{ .wide = .spacer_head }, .{}, &.{}, &colors).text());
    var links: BorrowedLinks = .{};
    links.append(0, 1, 0, "");
    links.append(0, 1, 0, "bad\x1btarget");
    links.append(0, 1, 0, &(@as([model.max_hyperlink_uri_bytes + 1]u8, @splat('x'))));
    try std.testing.expectEqual(@as(usize, 0), links.len);
    for (0..model.max_hyperlink_spans + 1) |y| links.append(0, 1, y, "safe");
    try std.testing.expectEqual(model.max_hyperlink_spans, links.len);
}
