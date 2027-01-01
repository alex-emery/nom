//! The terminal view model: cells, colours, cursor, selection, image placements and the viewport the renderer draws.
const std = @import("std");
pub const cols = 80;
pub const rows = 24;
pub const max_view_cells = 256 * 1024;

pub fn validGeometry(c: u16, r: u16) bool {
    return c > 0 and r > 0 and @as(usize, c) * r <= max_view_cells;
}
/// A cell of the whole screen, scrollback included: y counts from the oldest row.
pub const Position = struct { x: u16, y: u32 };
pub const SelectionRange = struct {
    start: Position,
    end: Position,
    /// A block: the columns and rows between the two corners, not the text
    /// from one to the other.
    rectangle: bool = false,
    pub fn contains(self: SelectionRange, x: u16, y: u32) bool {
        if (self.rectangle) return x >= @min(self.start.x, self.end.x) and x <= @max(self.start.x, self.end.x) and y >= @min(self.start.y, self.end.y) and y <= @max(self.start.y, self.end.y);
        const a = @as(u64, self.start.y) * 65536 + self.start.x;
        const b = @as(u64, self.end.y) * 65536 + self.end.x;
        const p = @as(u64, y) * 65536 + x;
        return p >= @min(a, b) and p <= @max(a, b);
    }
};
pub const ScreenMode = enum { primary, alternate };
pub const CursorShape = enum { block, bar, underline };
pub const CursorRequest = struct { shape: CursorShape, blink: bool };
pub const MouseTracking = enum { none, press, click, drag, motion };

pub const Color = union(enum) {
    default,
    rgb: u24,
    palette: u8,
};
pub const Underline = enum(u3) { none, single, double, curly, dotted, dashed };
pub const CellFlags = packed struct(u16) {
    bold: bool = false,
    italic: bool = false,
    underline: Underline = .none,
    inverse: bool = false,
    faint: bool = false,
    strike: bool = false,
    invisible: bool = false,
    _: u7 = 0,
};
pub const longest_emoji_bytes = 35;
pub const Cell = struct {
    bytes: [longest_emoji_bytes]u8 = @splat(0),
    len: u8 = 1,
    width: u8 = 1,
    fg: Color = .default,
    bg: Color = .default,
    underline_color: Color = .default,
    flags: CellFlags = .{},
    pub fn text(self: *const Cell) []const u8 {
        return self.bytes[0..self.len];
    }
};
pub const HyperlinkSpan = struct {
    x_start: u16,
    x_end: u16,
    y: u32,
    uri: []const u8,
};
pub const max_hyperlink_spans = 256;
pub const max_hyperlink_uri_bytes = 2048;
/// A match of Find in view: row y of the viewport, columns x_start to x_end
/// (exclusive).
pub const FindSpan = struct { y: u16, x_start: u16, x_end: u16, selected: bool };
pub const max_find_spans = 256;
/// What Find shows: the count, the selected match's number counted from 1
/// at the bottom-most while it is in view, and the matches in view.
pub const Find = struct {
    total: u32 = 0,
    selected: ?u32 = null,
    searching: bool = false,
    spans: [max_find_spans]FindSpan = undefined,
    len: u16 = 0,

    pub fn visible(self: *const Find) []const FindSpan {
        return self.spans[0..self.len];
    }

    /// The find bar's count, in Rex.app's words.
    pub fn words(self: *const Find, buf: []u8) []const u8 {
        if (self.total == 0) return if (self.searching) "Searching, no matches yet" else "No match";
        const at = self.selected orelse return "No match selected";
        return std.fmt.bufPrint(buf, "{d}/{d}", .{ at, self.total }) catch "";
    }
};
/// Copy mode, as the pane draws it: the cursor's cell in view, the kind of
/// selection held, and the cursor's place counted from the oldest line.
pub const CopyView = struct {
    x: u16,
    y: u16,
    kind: ?CopyKind,
    line: u32,
    col: u32,
};
pub const CopyKind = enum { char, line, block };
/// An image a program placed, as the frame draws it: its top-left cell
/// from the viewport's top left (negative above or left of it), and its
/// offset and size in the engine's pixels, which needn't fall on cells.
pub const ImagePlacement = struct {
    image_id: u32,
    /// The texture key: it changes with the image's pixels and is unique
    /// across terminals.
    generation: u64,
    layer: Layer,
    z: i32,
    col: i32,
    row: i32,
    offset_x: u32,
    offset_y: u32,
    width: u32,
    height: u32,
    /// The part of the image shown: x, y, w and h in its own pixels.
    source: [4]u32,

    /// Ghostty's draw order: under the cell backgrounds, under the text,
    /// over the text; by z within each.
    pub const Layer = enum(u2) { below_background, below_text, above_text };
};
pub const Viewport = struct {
    cols: u16 = cols,
    rows: u16 = rows,
    cursor_x: u16 = 0,
    cursor_y: u16 = 0,
    active_cursor_y: u16 = 0,
    kept_row: u16 = 0,
    cursor_visible: bool = true,
    cursor_request: ?CursorRequest = null,
    background_override: ?u24 = null,
    cursor_override: ?u24 = null,
    screen_mode: ScreenMode = .primary,
    visible_offset: u32 = 0,
    effective_distance: u32 = 0,
    mouse_tracking: MouseTracking = .none,
    /// DECSET 1007: the wheel is arrow keys in the alternate screen.
    alt_scroll: bool = true,
    selection: ?SelectionRange = null,
    buffer_cells: []Cell = &.{},
    wraps: []bool = &.{},
    wrapped_above: ?[:0]const u8 = null,
    wrapped_below: ?[:0]const u8 = null,
    hyperlinks: []HyperlinkSpan = &.{},
    hyperlink_count: usize = 0,
    /// The program's exit code once it has exited, -1 when rex gave none.
    exited: ?i32 = null,
    /// Find, while its bar holds a needle.
    find: ?Find = null,
    copy: ?CopyView = null,
    /// The images to draw, by layer and then z, owned as the hyperlinks are.
    images: []ImagePlacement = &.{},
    /// The engine's cell in pixels, the placements' unit; 0 when unknown.
    image_cell: [2]u32 = .{ 0, 0 },
    allocator: ?std.mem.Allocator = null,
    pub fn init(a: std.mem.Allocator, metadata: Viewport) !Viewport {
        var result = metadata;
        errdefer result.deinit();
        const cell_count = @as(usize, metadata.rows) * metadata.cols;
        if (cell_count > max_view_cells) return error.InvalidViewport;
        result.allocator = a;
        result.buffer_cells = try a.alloc(Cell, cell_count);
        @memset(result.buffer_cells, .{ .bytes = .{' '} ++ @as([longest_emoji_bytes - 1]u8, @splat(0)) });
        result.wraps = try a.alloc(bool, metadata.rows);
        @memset(result.wraps, false);
        return result;
    }
    pub fn deinit(self: *Viewport) void {
        if (self.allocator) |a| {
            a.free(self.buffer_cells);
        }
        self.buffer_cells = &.{};
        if (self.allocator) |a| {
            a.free(self.wraps);
            if (self.wrapped_above) |text| a.free(text);
            if (self.wrapped_below) |text| a.free(text);
            for (self.hyperlinks[0..self.hyperlink_count]) |link| a.free(link.uri);
            a.free(self.hyperlinks);
            a.free(self.images);
        }
        self.wraps = &.{};
        self.wrapped_above = null;
        self.wrapped_below = null;
        self.hyperlinks = &.{};
        self.images = &.{};
        self.hyperlink_count = 0;
        self.allocator = null;
    }
    pub fn ensureHyperlinks(self: *Viewport, a: std.mem.Allocator, count: usize) !void {
        if (count > max_hyperlink_spans) return error.InvalidViewport;
        self.allocator = self.allocator orelse a;
        if (self.hyperlinks.len < count) self.hyperlinks = try self.allocator.?.realloc(self.hyperlinks, count);
    }
    pub fn visibleCells(self: *const Viewport) []const Cell {
        return self.buffer_cells[0 .. @as(usize, self.rows) * self.cols];
    }
};
pub fn safeText(text: []const u8) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| if (cp < 32 or (cp >= 127 and cp <= 159)) return false;
    return true;
}
