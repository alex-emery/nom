//! The terminal painter: cell metrics, theme, scale and glyph batching for a terminal's frame.
const std = @import("std");
const model = @import("../../term/model.zig");
const atlas = @import("../atlas.zig");
const font = @import("../font.zig");
const draw = @import("../geometry.zig");
const cells = @import("cells.zig");
const glyph_quads = @import("glyph_quads.zig");
const fit = @import("../../term/fit.zig");
const Theme = @import("../../desk/theme.zig").Theme;
const ColorsOptions = @import("../../desk/config.zig").ColorsOptions;
const pane_paint = @import("../../desk/pane_paint.zig");
const links = @import("../../term/links.zig");

const GlyphBatch = struct {
    pub const capacity = 64 * 1024 / @sizeOf(draw.Quad);
    quads: [capacity]draw.Quad = undefined,
    len: usize = 0,

    pub fn append(self: *GlyphBatch, src: draw.FRect, dst: draw.FRect, fg: u32, tw: u16, th: u16) void {
        self.quads[self.len] = draw.Quad.init(src, dst, fg, tw, th);
        self.len += 1;
    }
};

pub const CellMetrics = struct { cell_w: u16, cell_h: u16, ascent: u16, font_h: u16 };

/// A painter on S, which takes a frame's quads, its clip, the glyph atlas and
/// the program's images: gl.Renderer, or cells.zig's recording double.
pub fn Painter(comptime S: type) type {
    return struct {
        const Self = @This();

        alloc: std.mem.Allocator,
        surface: S,
        /// The pane's set, held in its widget; a change of size swaps it there.
        fonts: *font.Held,
        glyph_atlas: *atlas.Atlas,
        cache: font.GlyphCache,
        batch: GlyphBatch = .{},
        atlas_generation: u64 = 1,
        texture_ready: bool = false,
        texture_w: u16 = 0,
        texture_h: u16 = 0,
        scale: f32 = 1,
        theme: Theme = .{},
        ligatures: bool = false,

        pub fn init(alloc: std.mem.Allocator, surface: S, fonts: *font.Held) !Self {
            const ga = try alloc.create(atlas.Atlas);
            ga.* = atlas.Atlas.init(alloc, font.atlasWidth(fonts.set.primary().pixels), 256) catch |err| {
                alloc.destroy(ga);
                return err;
            };
            errdefer {
                ga.deinit(alloc);
                alloc.destroy(ga);
            }
            return .{
                .alloc = alloc,
                .surface = surface,
                .fonts = fonts,
                .glyph_atlas = ga,
                .cache = .{ .alloc = alloc, .fonts = fonts, .glyph_atlas = ga },
            };
        }

        pub fn deinit(self: *Self) void {
            self.cache.deinit();
            self.glyph_atlas.deinit(self.alloc);
            self.alloc.destroy(self.glyph_atlas);
            self.* = undefined;
        }

        pub fn metrics(self: *const Self) CellMetrics {
            const f = &self.fonts.set.faces[0];
            return .{ .cell_w = f.cell_w, .cell_h = f.cell_h, .ascent = f.ascent, .font_h = f.font_h };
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
            self.atlas_generation +%= 1;
            self.texture_ready = false;
            self.texture_w = 0;
            self.texture_h = 0;
        }

        pub fn ensureTexture(self: *Self) !void {
            if (self.texture_ready and self.texture_w == self.glyph_atlas.width and self.texture_h == self.glyph_atlas.height and !self.glyph_atlas.dirty) return;
            self.flushGlyphs();
            try self.surface.uploadAtlas(self.glyph_atlas.pixels, self.glyph_atlas.width, self.glyph_atlas.height, self.atlas_generation);
            self.texture_w = self.glyph_atlas.width;
            self.texture_h = self.glyph_atlas.height;
            self.texture_ready = true;
            self.glyph_atlas.dirty = false;
        }

        pub fn flushGlyphs(self: *Self) void {
            self.surface.append(self.batch.quads[0..self.batch.len]);
            self.batch.len = 0;
        }

        pub fn setClip(self: *Self, rect: ?*const draw.Rect) !void {
            self.flushGlyphs();
            try self.surface.setClip(rect);
        }

        pub fn fill(self: *Self, x: f32, y: f32, w: f32, h: f32, color: u32, alpha: u8) !void {
            try self.shaded(x, y, w, h, color, alpha, null, 0);
        }

        fn shaded(self: *Self, x: f32, y: f32, w: f32, h: f32, color: u32, alpha: u8, right_alpha: ?u8, lean: f32) !void {
            self.flushGlyphs();
            self.batch.append(.{ .x = -1, .y = -1, .w = 0, .h = 0 }, .{ .x = x, .y = y, .w = w, .h = h }, color, 1, 1);
            const q = &self.batch.quads[self.batch.len - 1];
            q.color[3] = alpha;
            q.right_alpha = right_alpha;
            q.lean = lean;
            self.flushGlyphs();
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
            self.atlas_generation +%= 1;
            self.texture_ready = false;
        }

        pub fn prepareGlyphs(self: *Self, text: []const u8, glyph_variant: font.Variant) !void {
            self.cache.prepare(text, glyph_variant) catch |err| switch (err) {
                error.CacheFull, error.AtlasFull => {
                    self.resetAtlas();
                    try self.cache.prepare(text, glyph_variant);
                },
                else => return err,
            };
        }

        pub fn preparedGlyphs(self: *Self, text: []const u8, v: font.Variant, x: f32, baseline: f32, fg: u32, clip: draw.FRect, fit_scale: f32) !void {
            const run = try font.GlyphCache.resolve(&self.cache, text, v);
            try glyph_quads.appendRun(self, run, x, baseline, fg, clip, fit_scale);
        }

        pub fn prepareRunGlyphs(self: *Self, texts: []const []const u8, glyph_variant: font.Variant) ![]const font.quads.PositionedGlyph {
            return self.cache.prepareRun(texts, glyph_variant) catch |err| switch (err) {
                error.CacheFull => blk: {
                    self.flushGlyphs();
                    self.cache.clearShapedRuns();
                    break :blk try self.cache.prepareRun(texts, glyph_variant);
                },
                error.AtlasFull => blk: {
                    self.resetAtlas();
                    break :blk try self.cache.prepareRun(texts, glyph_variant);
                },
                else => return err,
            };
        }

        pub fn render(self: *Self, viewport: *const model.Viewport, placement: fit.Fit, framebuffer_w: u32, framebuffer_h: u32, font_px: u16, display_scale: f32, cursor: cells.CursorLook, text_colors: ColorsOptions, preedit: ?pane_paint.Preedit, link: ?links.Span, look: cells.SelectionLook, padding: pane_paint.Extend) !cells.Drawn {
            try self.setScale(font_px, display_scale);
            try self.surface.begin(framebuffer_w, framebuffer_h);
            errdefer {
                self.batch.len = 0;
                self.surface.discard();
            }
            const drawn = try cells.drawViewport(self, viewport, placement, framebuffer_w, framebuffer_h, cursor, text_colors, self.ligatures, preedit, link, look, padding);
            self.flushGlyphs();
            return drawn;
        }
    };
}
