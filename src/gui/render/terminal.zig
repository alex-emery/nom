//! The terminal painter: cell metrics, theme, scale and glyph batching for a terminal's frame.
const std = @import("std");
const model = @import("../../term/model.zig");
const atlas = @import("../atlas.zig");
const font = @import("../font.zig");
const draw = @import("../geometry.zig");
const cells = @import("cells.zig");
const glyph_quads = @import("glyph_quads.zig");
const boxes = @import("../box_drawing.zig");
const fit = @import("../../term/fit.zig");
const Theme = @import("../../desk/theme.zig").Theme;
const ColorsOptions = @import("../../desk/config.zig").ColorsOptions;
const pane_paint = @import("../../desk/pane_paint.zig");
const links = @import("../../term/links.zig");

const GlyphBatch = struct {
    pub const capacity = 64 * 1024 / @sizeOf(draw.Quad);
    quads: [capacity]draw.Quad = undefined,
    len: usize = 0,

    pub fn append(self: *GlyphBatch, src: draw.FRect, dst: draw.FRect, fg: u32, held: *const atlas.Atlas) void {
        self.quads[self.len] = draw.Quad.init(src, dst, fg, held.width, held.height);
        self.quads[self.len].sheet = held.sheet;
        self.len += 1;
    }
};

pub const CellMetrics = struct { cell_w: u16, cell_h: u16, ascent: u16, font_h: u16, line: u16, underline: u16 };

/// A painter on S, which takes a frame's quads, its clip, the glyph atlas and
/// the program's images: gl.Renderer, or cells.zig's recording double.
pub fn Painter(comptime S: type) type {
    return struct {
        const Self = @This();

        alloc: std.mem.Allocator,
        surface: S,
        /// The pane's set, held in its widget; a change of size swaps it there.
        fonts: *font.Held,
        cache: font.GlyphCache,
        batch: GlyphBatch = .{},
        scale: f32 = 1,
        theme: Theme = .{},
        ligatures: bool = false,

        pub fn init(alloc: std.mem.Allocator, surface: S, fonts: *font.Held) !Self {
            return .{ .alloc = alloc, .surface = surface, .fonts = fonts, .cache = try .init(alloc, fonts) };
        }

        pub fn deinit(self: *Self) void {
            self.cache.deinit();
            self.* = undefined;
        }

        pub fn metrics(self: *const Self) CellMetrics {
            const grid = &self.fonts.set.faces[0].grid;
            return .{ .cell_w = @intCast(grid.cell_width), .cell_h = @intCast(grid.cell_height), .ascent = @intCast(grid.cell_height - grid.cell_baseline), .font_h = @intFromFloat(grid.face_height), .line = @intCast(grid.underline_thickness), .underline = @intCast(grid.underline_position) };
        }

        pub fn setTheme(self: *Self, theme: Theme) void {
            self.theme = theme;
        }

        pub const ScaleError = font.FontSet.Error || error{AtlasFull};

        /// The pane's font size, unscaled, at the display's scale: a change
        /// takes the set at the scaled size.
        pub fn setScale(self: *Self, font_px: u16, scale: f32) ScaleError!void {
            const s = if (std.math.isFinite(scale) and scale > 0) scale else 1;
            const next = font.scaledPixels(font_px, s);
            self.scale = s;
            if (next == self.fonts.set.primary().pixels) return;
            self.flushGlyphs();
            try self.cache.setPixelSize(next);
        }

        pub fn ensureTexture(self: *Self) !void {
            for (&self.cache.atlases.values) |*held| {
                if (!held.dirty) continue;
                self.flushGlyphs();
                try self.surface.uploadAtlas(held.sheet, held.pixels, held.width, held.height);
                held.dirty = false;
            }
        }

        pub fn flushGlyphs(self: *Self) void {
            self.surface.append(self.batch.quads[0..self.batch.len]);
            self.batch.len = 0;
        }

        pub fn appendQuad(self: *Self, sheet: atlas.Sheet, src: draw.FRect, dst: draw.FRect, fg: u32) void {
            if (self.batch.len == GlyphBatch.capacity) self.flushGlyphs();
            self.batch.append(src, dst, fg, self.cache.atlases.getPtrConst(sheet));
        }

        pub fn setClip(self: *Self, rect: ?*const draw.Rect) !void {
            self.flushGlyphs();
            try self.surface.setClip(rect);
        }

        pub fn fill(self: *Self, x: f32, y: f32, w: f32, h: f32, color: u32, alpha: u8) !void {
            try self.shaded(x, y, w, h, color, alpha, null, 0);
        }

        fn shaded(self: *Self, x: f32, y: f32, w: f32, h: f32, color: u32, alpha: u8, right_alpha: ?u8, lean: f32) !void {
            self.appendQuad(.coverage, .{ .x = -1, .y = -1, .w = 0, .h = 0 }, .{ .x = x, .y = y, .w = w, .h = h }, color);
            const q = &self.batch.quads[self.batch.len - 1];
            q.color[3] = alpha;
            q.right_alpha = right_alpha;
            q.lean = lean;
        }

        pub fn smoothGlyph(self: *Self, cp: u21, dst: draw.FRect, fg: u32, line: u16) !void {
            const w: u16 = @intFromFloat(dst.w);
            const h: u16 = @intFromFloat(dst.h);
            const key: atlas.Key = .{ .face_id = std.math.maxInt(u32) - (@as(u32, line) << 21 | cp), .variant = .regular, .glyph_id = @as(u32, w) << 16 | h };
            const sheet = self.cache.atlases.getPtr(.coverage);
            const entry = sheet.get(key) orelse drawn: {
                const pixels = try self.alloc.alloc(u8, @as(usize, w) * h);
                defer self.alloc.free(pixels);
                boxes.coverage(cp, w, h, line, pixels);
                break :drawn try sheet.put(self.alloc, key, w, h, 0, 0, pixels);
            };
            try self.ensureTexture();
            try glyph_quads.appendRun(self, &[_]font.quads.PositionedGlyph{.{ .entry = entry }}, dst.x, dst.y, fg, dst, 1);
        }

        /// A generation's image at dst, showing src in the image's own pixels,
        /// over what is drawn; one the surface has no texture of draws nothing.
        pub fn drawImage(self: *Self, generation: u64, dst: draw.FRect, src: draw.FRect) void {
            self.flushGlyphs();
            self.surface.drawImage(generation, dst, src);
        }

        /// A white band whose alpha runs from `a0` at its left to `a1` at its
        /// right, its top `lean` to the right of its bottom.
        pub fn band(self: *Self, x0: f32, x1: f32, y: f32, h: f32, lean: f32, a0: u8, a1: u8) !void {
            try self.shaded(x0, y, x1 - x0, h, 0xffffff, a0, a1, lean);
        }

        fn resetAtlas(self: *Self) void {
            self.flushGlyphs();
            self.cache.reset();
        }

        pub fn prepareGlyphs(self: *Self, text: []const u8, glyph_variant: font.Variant, over: u2) !void {
            self.cache.prepare(text, glyph_variant, over) catch |err| switch (err) {
                error.CacheFull, error.AtlasFull => {
                    self.resetAtlas();
                    try self.cache.prepare(text, glyph_variant, over);
                },
                else => return err,
            };
        }

        pub fn preparedGlyphs(self: *Self, text: []const u8, v: font.Variant, over: u2, x: f32, baseline: f32, fg: u32, clip: draw.FRect, fit_scale: f32) !void {
            const run = try font.GlyphCache.resolve(&self.cache, text, v, over);
            try glyph_quads.appendRun(self, run, x, baseline, fg, clip, fit_scale);
        }

        pub fn prepareRunGlyphs(self: *Self, texts: []const []const u8, over: []const u2, glyph_variant: font.Variant) ![]const font.quads.PositionedGlyph {
            return self.cache.prepareRun(texts, over, glyph_variant) catch |err| switch (err) {
                error.CacheFull => blk: {
                    self.flushGlyphs();
                    self.cache.clearShapedRuns();
                    break :blk try self.cache.prepareRun(texts, over, glyph_variant);
                },
                error.AtlasFull => blk: {
                    self.resetAtlas();
                    break :blk try self.cache.prepareRun(texts, over, glyph_variant);
                },
                else => return err,
            };
        }

        pub fn render(self: *Self, viewport: *const model.Viewport, placement: fit.Fit, framebuffer_w: u32, framebuffer_h: u32, font_px: u16, display_scale: f32, cursor: cells.CursorLook, text_colors: ColorsOptions, preedit: ?pane_paint.Preedit, link: ?links.Span, look: cells.SelectionLook, padding: pane_paint.Extend) !cells.Drawn {
            try self.setScale(font_px, display_scale);
            errdefer {
                self.batch.len = 0;
                self.surface.discard();
            }
            var emptied = false;
            const drawn = while (true) {
                try self.surface.begin(framebuffer_w, framebuffer_h);
                break cells.drawViewport(self, viewport, placement, framebuffer_w, framebuffer_h, cursor, text_colors, self.ligatures, preedit, link, look, padding) catch |err| {
                    if (err != error.AtlasFull or emptied) return err;
                    emptied = true;
                    self.resetAtlas();
                    continue;
                };
            };
            self.flushGlyphs();
            return drawn;
        }
    };
}
