//! Terminal fonts: the configured faces and fallbacks, one set per configuration shared by a window's panes, shaping, and the glyph cache.
const std = @import("std");
const atlas = @import("atlas.zig");
pub const quads = struct {
    pub const PositionedGlyph = struct { entry: atlas.Entry, x_advance: i32 = 0, y_advance: i32 = 0, x_offset: i32 = 0, y_offset: i32 = 0, cell: u16 = 0 };
};
const c = @import("font_c");
const nerd_font = @import("nerd_font");
const uucode = @import("uucode");
const gui_config = @import("../desk/config.zig");

pub const Changes = struct {
    line_height: ?gui_config.MetricChange = null,
    char_spacing: ?gui_config.MetricChange = null,
    style: ?[]const u8 = null,
    weight: ?u16 = null,
    styles: gui_config.BoldItalic = .all,
    synthesize: bool = true,
    smoothing: bool = true,
};

const FT_Var_Axis = extern struct { name: ?[*:0]u8, minimum: c.FT_Fixed, def: c.FT_Fixed, maximum: c.FT_Fixed, tag: c.FT_ULong, strid: c.FT_UInt };
const FT_MM_Var = extern struct { num_axis: c.FT_UInt, num_designs: c.FT_UInt, num_namedstyles: c.FT_UInt, axis: ?[*]FT_Var_Axis, namedstyle: ?*anyopaque };
const wght_axis_tag: c.FT_ULong = 0x77676874;
extern fn FT_Get_MM_Var(face: c.FT_Face, amaster: *?*FT_MM_Var) c_int;
extern fn FT_Done_MM_Var(library: c.FT_Library, amaster: *FT_MM_Var) c_int;
extern fn FT_Get_Var_Design_Coordinates(face: c.FT_Face, num_coords: c.FT_UInt, coords: [*]c.FT_Fixed) c_int;
extern fn FT_Set_Var_Design_Coordinates(face: c.FT_Face, num_coords: c.FT_UInt, coords: [*]const c.FT_Fixed) c_int;

pub fn scaledPixels(base: u16, display_scale: f32) u16 {
    const scale = if (std.math.isFinite(display_scale) and display_scale > 0) display_scale else 1;
    const px = @round(@as(f32, @floatFromInt(base)) * scale);
    return @intFromFloat(std.math.clamp(px, 1, 1024));
}

fn atlasWidth(px: u16) u16 {
    return @intCast(@max(@as(u32, px) * 2, 1024));
}

pub const Variant = atlas.Variant;
const PositionedGlyph = struct { glyph_id: u32, x_advance: i32, y_advance: i32, x_offset: i32, y_offset: i32, cluster: u32 = 0 };
const Run = struct {
    glyphs: []PositionedGlyph,
    pub fn deinit(self: *Run, alloc: std.mem.Allocator) void {
        alloc.free(self.glyphs);
    }
};
const Glyph = struct {
    w: u16,
    h: u16,
    left: i16,
    top: i16,
    pixels: []u8,
    pub fn deinit(self: *Glyph, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};
const Handle = struct { face: c.FT_Face, hb: *c.hb_font_t, synth_bold: bool, synth_italic: bool };

const Face = struct {
    lib: c.FT_Library,
    handles: [4]Handle,
    grid: nerd_font.Metrics = undefined,
    pixels: u16,
    smoothing: bool,
    in_color: bool,
    chosen: bool,
    const load_in_color: c.FT_Int32 = c.FT_LOAD_COLOR | c.FT_LOAD_NO_SVG;
    const Source = union(enum) { terminal, fallback, bundled: []const u8, system: *c.FcPattern };
    pub const Error = error{ NoFontconfig, NoMonospaceFace, NotInstalled, FreetypeInit, FaceLoad, SizeSet, Shape, GlyphLoad, OutOfMemory };
    fn handle(self: *Face, v: Variant) *Handle {
        return &self.handles[@backingInt(v)];
    }
    fn match(buf: *[std.Io.Dir.max_path_bytes]u8, index: *c_int, family: [:0]const u8, want_bold: bool, want_italic: bool, style: ?[]const u8, monospaced: bool, asked: *Synth) Error![]const u8 {
        const pat = c.FcPatternCreate() orelse return error.NoMonospaceFace;
        defer c.FcPatternDestroy(pat);
        _ = c.FcPatternAddString(pat, c.FC_FAMILY, @ptrCast(family.ptr));
        if (style) |name| {
            var style_z: [256:0]u8 = undefined;
            if (name.len > 0 and name.len < style_z.len and std.mem.indexOfScalar(u8, name, 0) == null) {
                @memcpy(style_z[0..name.len], name);
                style_z[name.len] = 0;
                _ = c.FcPatternAddString(pat, c.FC_STYLE, @ptrCast(&style_z));
            }
        }
        _ = c.FcPatternAddInteger(pat, c.FC_SPACING, c.FC_MONO);
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, if (want_bold) c.FC_WEIGHT_BOLD else c.FC_WEIGHT_REGULAR);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, if (want_italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN);
        _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
        c.FcDefaultSubstitute(pat);
        var result: c.FcResult = undefined;
        const found = c.FcFontMatch(null, pat, &result) orelse return error.NoMonospaceFace;
        defer c.FcPatternDestroy(found);
        if (monospaced) {
            var spacing: c_int = 0;
            if (c.FcPatternGetInteger(found, c.FC_SPACING, 0, &spacing) != c.FcResultMatch or
                (spacing != c.FC_MONO and spacing != c.FC_CHARCELL)) return error.NoMonospaceFace;
        }
        if (!std.ascii.eqlIgnoreCase(family, "monospace")) {
            var matched_family: [*c]c.FcChar8 = null;
            var family_index: c_int = 0;
            var exact = false;
            while (c.FcPatternGetString(found, c.FC_FAMILY, family_index, &matched_family) == c.FcResultMatch) : (family_index += 1) {
                if (std.ascii.eqlIgnoreCase(family, std.mem.span(@as([*:0]const u8, @ptrCast(matched_family))))) {
                    exact = true;
                    break;
                }
            }
            if (!exact) return error.NotInstalled;
        }
        asked.* = renderSynth(found, want_bold, want_italic);
        var file: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(found, c.FC_FILE, 0, &file) != c.FcResultMatch) return error.NoMonospaceFace;
        if (c.FcPatternGetInteger(found, c.FC_INDEX, 0, index) != c.FcResultMatch) index.* = 0;
        const path = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
        if (path.len >= buf.len) return error.NoMonospaceFace;
        @memcpy(buf[0..path.len], path);
        buf[path.len] = 0;
        return buf[0..path.len];
    }
    fn isMonospaced(ft: c.FT_Face) bool {
        if (ft.*.face_flags & c.FT_FACE_FLAG_FIXED_WIDTH != 0) return true;
        if (c.FT_Load_Char(ft, 'M', c.FT_LOAD_NO_SCALE) != 0) return false;
        const advance = ft.*.glyph.*.metrics.horiAdvance;
        if (advance <= 0) return false;
        for (32..127) |cp| {
            if (c.FT_Load_Char(ft, @intCast(cp), c.FT_LOAD_NO_SCALE) != 0 or
                ft.*.glyph.*.metrics.horiAdvance != advance) return false;
        }
        return true;
    }
    fn openMatched(px: u16, family: []const u8, source: Source, changes: Changes) Error!Face {
        const pattern: ?*c.FcPattern = if (source == .system) source.system else null;
        var family_z: [256:0]u8 = undefined;
        if (family.len == 0 or family.len >= family_z.len or std.mem.indexOfScalar(u8, family, 0) != null) return error.NoMonospaceFace;
        @memcpy(family_z[0..family.len], family);
        family_z[family.len] = 0;
        if (c.FcInit() == c.FcFalse) return error.NoFontconfig;
        var lib: c.FT_Library = null;
        if (c.FT_Init_FreeType(&lib) != 0) return error.FreetypeInit;
        errdefer _ = c.FT_Done_FreeType(lib);
        var hs: [4]Handle = undefined;
        var made: usize = 0;
        errdefer for (hs[0..made]) |h| {
            c.hb_font_destroy(h.hb);
            _ = c.FT_Done_Face(h.face);
        };
        for (0..4) |i| {
            const v: Variant = @fromBackingInt(@intCast(i));
            const bold = v == .bold or v == .bold_italic;
            const italic = v == .italic or v == .bold_italic;
            const wants = variantWants(changes, v);
            var pathbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            var idx: c_int = 0;
            const dropped = pattern == null and (bold or italic) and !(wants.bold or wants.italic);
            var asked: Synth = .{};
            const path = if (source == .bundled) "" else if (pattern) |pat| blk: {
                var file: [*c]c.FcChar8 = null;
                if (c.FcPatternGetString(pat, c.FC_FILE, 0, &file) != c.FcResultMatch) return error.FaceLoad;
                _ = c.FcPatternGetInteger(pat, c.FC_INDEX, 0, &idx);
                asked = try sortedSynth(pat, wants.bold, wants.italic);
                break :blk std.mem.span(@as([*:0]const u8, @ptrCast(file)));
            } else if (dropped) blk: {
                break :blk "";
            } else blk: {
                break :blk try match(&pathbuf, &idx, family_z[0..family.len :0], wants.bold, wants.italic, if (i == 0) changes.style else null, source == .terminal, &asked);
            };
            var ft: c.FT_Face = null;
            if (((pattern != null or source == .bundled) and i > 0) or dropped) {
                ft = hs[0].face;
                if (c.FT_Reference_Face(ft) != 0) return error.FaceLoad;
            } else if (source == .bundled) {
                if (c.FT_New_Memory_Face(lib, source.bundled.ptr, @intCast(source.bundled.len), 0, &ft) != 0) return error.FaceLoad;
            } else if (c.FT_New_Face(lib, @ptrCast(path.ptr), idx, &ft) != 0) return error.FaceLoad;
            const drawn = drawnSynth(changes, asked.bold, asked.italic);
            if (source == .terminal and !isMonospaced(ft)) {
                _ = c.FT_Done_Face(ft);
                return error.NoMonospaceFace;
            }
            if (i == 0) {
                if (changes.weight) |weight| setRegularWeight(ft, weight, lib);
            }
            if (c.FT_Set_Pixel_Sizes(ft, 0, px) != 0 and (source == .terminal or ft.*.num_fixed_sizes <= 0 or c.FT_Select_Size(ft, @intCast(strikeFor(ft.*.available_sizes[0..@intCast(ft.*.num_fixed_sizes)], px))) != 0)) {
                _ = c.FT_Done_Face(ft);
                return error.SizeSet;
            }
            const hb = c.hb_ft_font_create_referenced(ft) orelse {
                _ = c.FT_Done_Face(ft);
                return error.FaceLoad;
            };
            hs[i] = .{ .face = ft, .hb = hb, .synth_bold = drawn.bold, .synth_italic = drawn.italic };
            made += 1;
        }
        const face: Face = .{ .lib = lib, .handles = hs, .pixels = px, .smoothing = changes.smoothing, .in_color = hs[0].face.*.face_flags & c.FT_FACE_FLAG_COLOR != 0, .chosen = (source == .terminal or source == .fallback) and !std.ascii.eqlIgnoreCase(family, "monospace") };
        return if (source == .terminal) face.measured(changes) else face;
    }
    fn strikeFor(strikes: []const c.FT_Bitmap_Size, px: u16) usize {
        var best: usize = 0;
        for (strikes, 0..) |strike, i| {
            const big_enough = strike.height >= px;
            const best_is = strikes[best].height >= px;
            if (if (big_enough and best_is) strike.height < strikes[best].height else big_enough or (!best_is and strike.height > strikes[best].height)) best = i;
        }
        return best;
    }
    fn measured(self: Face, changes: Changes) Error!Face {
        const hs = self.handles;
        const m = hs[0].face.*.size.*.metrics;
        if (c.FT_Load_Char(hs[0].face, 'M', c.FT_LOAD_DEFAULT) != 0) return error.GlyphLoad;
        const face_width = @as(f64, @floatFromInt(hs[0].face.*.glyph.*.linearHoriAdvance)) / 65536;
        const w = @max(@as(i64, @intCast((hs[0].face.*.glyph.*.advance.x + 63) >> 6)), 1);
        const h = @max(@as(i64, @intCast((m.height + 63) >> 6)), 1);
        const asc: i64 = @intCast((m.ascender + 63) >> 6);
        const adjusted = appliedCellMetrics(@intCast(w), @intCast(h), @intCast(std.math.clamp(asc, 1, h)), changes);
        const underline: f32 = @as(f32, @floatFromInt(c.FT_MulFix(hs[0].face.*.underline_thickness, m.y_scale))) / 64;
        const stem: f32 = @as(f32, @floatFromInt(c.FT_MulFix(hs[0].face.*.underline_position, m.y_scale))) / 64;
        const x_height: f32 = if (c.FT_Load_Char(hs[0].face, 'x', c.FT_LOAD_DEFAULT) == 0) @as(f32, @floatFromInt(hs[0].face.*.glyph.*.metrics.horiBearingY)) / 64 else 0;
        const cap_height: f64 = if (c.FT_Load_Char(hs[0].face, 'H', c.FT_LOAD_DEFAULT) == 0) @as(f64, @floatFromInt(hs[0].face.*.glyph.*.metrics.horiBearingY)) / 64 else 0.75 * @as(f64, @floatFromInt(asc));
        var grid = std.mem.zeroes(nerd_font.Metrics);
        grid.cell_width = adjusted.cell_w;
        grid.cell_height = adjusted.cell_h;
        grid.cell_baseline = adjusted.cell_h - adjusted.ascent;
        grid.face_width = @max(1, face_width);
        grid.face_height = @floatFromInt(h);
        grid.face_y = @floatFromInt(@as(i64, grid.cell_baseline) - (h - std.math.clamp(asc, 1, h)));
        grid.icon_height = grid.face_height;
        grid.icon_height_single = (2 * cap_height + grid.face_height) / 3;
        grid.underline_thickness = lineWeight(underline, x_height);
        grid.underline_position = underlineTop(adjusted.ascent, stem, underline, x_height);
        var face = self;
        face.grid = grid;
        return face;
    }
    pub fn deinit(self: *Face) void {
        for (&self.handles) |*h| {
            c.hb_font_destroy(h.hb);
            _ = c.FT_Done_Face(h.face);
        }
        _ = c.FT_Done_FreeType(self.lib);
    }
    pub fn shape(self: *Face, alloc: std.mem.Allocator, text: []const u8, v: Variant) Error!Run {
        const b = c.hb_buffer_create() orelse return error.Shape;
        defer c.hb_buffer_destroy(b);
        c.hb_buffer_add_utf8(b, text.ptr, @intCast(text.len), 0, @intCast(text.len));
        return self.glyphsOf(alloc, b, v);
    }
    fn shapeCells(self: *Face, alloc: std.mem.Allocator, texts: []const []const u8, first_cell: usize, v: Variant) Error!Run {
        const b = c.hb_buffer_create() orelse return error.Shape;
        defer c.hb_buffer_destroy(b);
        c.hb_buffer_set_content_type(b, c.HB_BUFFER_CONTENT_TYPE_UNICODE);
        c.hb_buffer_set_cluster_level(b, c.HB_BUFFER_CLUSTER_LEVEL_CHARACTERS);
        c.hb_buffer_set_direction(b, c.HB_DIRECTION_LTR);
        for (texts, 0..) |text, k| addCellText(b, text, @intCast(first_cell + k));
        return self.glyphsOf(alloc, b, v);
    }
    fn glyphsOf(self: *Face, alloc: std.mem.Allocator, b: *c.hb_buffer_t, v: Variant) Error!Run {
        c.hb_buffer_guess_segment_properties(b);
        c.hb_shape(self.handle(v).hb, b, null, 0);
        var n: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(b, &n);
        const pos = c.hb_buffer_get_glyph_positions(b, &n);
        const out = try alloc.alloc(PositionedGlyph, n);
        for (out, 0..) |*g, i| g.* = .{ .glyph_id = infos[i].codepoint, .x_advance = pos[i].x_advance, .y_advance = pos[i].y_advance, .x_offset = pos[i].x_offset, .y_offset = pos[i].y_offset, .cluster = infos[i].cluster };
        return .{ .glyphs = out };
    }
    fn hasCodepoint(self: *const Face, v: Variant, cp: u21) bool {
        return c.FT_Get_Char_Index(self.handles[@backingInt(v)].face, cp) != 0;
    }
    fn sheetOf(self: *Face, v: Variant, id: u32) ?atlas.Sheet {
        if (!self.in_color) return .coverage;
        const ft = self.handle(v).face;
        const undecoded: c.FT_Int32 = if (ft.*.face_flags & c.FT_FACE_FLAG_SCALABLE == 0) c.FT_LOAD_BITMAP_METRICS_ONLY else 0;
        if (c.FT_Load_Glyph(ft, id, load_in_color | undecoded) != 0 or c.FT_Render_Glyph(ft.*.glyph, c.FT_RENDER_MODE_NORMAL) != 0 or ft.*.glyph.*.bitmap.width == 0) return null;
        return if (ft.*.glyph.*.bitmap.pixel_mode == c.FT_PIXEL_MODE_BGRA) .color else .coverage;
    }
    fn drawsCluster(self: *Face, alloc: std.mem.Allocator, text: []const u8, v: Variant) Error!?atlas.Sheet {
        if (!coversCluster(self, text, v)) return null;
        if (!self.in_color) return .coverage;
        var shaped = try self.shape(alloc, text, v);
        defer shaped.deinit(alloc);
        return if (shaped.glyphs.len == 0) null else self.sheetOf(v, shaped.glyphs[0].glyph_id);
    }
    fn renderColored(alloc: std.mem.Allocator, h: *Handle, id: u32, fitting: Fitting) Error!Glyph {
        const slot = h.face.*.glyph;
        const blank: Glyph = .{ .w = 0, .h = 0, .left = 0, .top = 0, .pixels = &.{} };
        if (c.FT_Load_Glyph(h.face, id, load_in_color) != 0 or c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return blank;
        const bitmap = slot.*.bitmap;
        const at = fitting.place(.{ .x = @floatFromInt(slot.*.bitmap_left), .y = @floatFromInt(slot.*.bitmap_top - @as(c_int, @intCast(bitmap.rows))), .width = @floatFromInt(bitmap.width), .height = @floatFromInt(bitmap.rows) });
        const left = @round(at.x);
        const top = @round(at.y + at.height);
        const w: u16 = @intFromFloat(@max(1, @round(at.x + at.width) - left));
        const rows: u16 = @intFromFloat(@max(1, top - @round(at.y)));
        return .{ .w = w, .h = rows, .left = @intFromFloat(left), .top = @intFromFloat(top), .pixels = try resample(alloc, bitmap, w, rows) };
    }
    fn renderGlyph(self: *Face, alloc: std.mem.Allocator, v: Variant, id: u32, sheet: atlas.Sheet, fitting: ?Fitting) Error!Glyph {
        const h = self.handle(v);
        if (sheet == .color) return renderColored(alloc, h, id, fitting.?);
        const target: c.FT_Int32 = if (self.smoothing) c.FT_LOAD_DEFAULT else c.FT_LOAD_TARGET_MONO;
        if (c.FT_Load_Glyph(h.face, id, if (fitting == null) target else target | @as(c.FT_Int32, c.FT_LOAD_NO_HINTING)) != 0) return error.GlyphLoad;
        if (h.synth_bold) c.FT_GlyphSlot_Embolden(h.face.*.glyph);
        if (fitting) |fit| if (h.face.*.glyph.*.format == c.FT_GLYPH_FORMAT_OUTLINE) fit.outline(&h.face.*.glyph.*.outline);
        if (h.synth_italic) c.FT_GlyphSlot_Oblique(h.face.*.glyph);
        const mode: c.FT_Render_Mode = if (self.smoothing) c.FT_RENDER_MODE_NORMAL else c.FT_RENDER_MODE_MONO;
        if (c.FT_Render_Glyph(h.face.*.glyph, mode) != 0) return error.GlyphLoad;
        const s = h.face.*.glyph;
        const bm = s.*.bitmap;
        const w: u16 = @intCast(bm.width);
        const rows: u16 = @intCast(bm.rows);
        if (bm.pixel_mode != c.FT_PIXEL_MODE_GRAY and bm.pixel_mode != c.FT_PIXEL_MODE_MONO) return error.GlyphLoad;
        const pixels = try alloc.alloc(u8, @as(usize, w) * rows);
        for (0..rows) |r| {
            const pitch: usize = @intCast(@abs(bm.pitch));
            const source_row = if (bm.pitch >= 0) r else @as(usize, rows) - 1 - r;
            const src: [*]const u8 = @ptrCast(bm.buffer + pitch * source_row);
            const dst = pixels[r * w .. r * w + w];
            if (bm.pixel_mode == c.FT_PIXEL_MODE_MONO) {
                for (dst, 0..) |*value, col| value.* = if (src[col / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(col % 8))) != 0) 255 else 0;
            } else @memcpy(dst, src[0..w]);
        }
        return .{ .w = w, .h = rows, .left = @intCast(s.*.bitmap_left), .top = @intCast(s.*.bitmap_top), .pixels = pixels };
    }
};

const emoji_constraint: nerd_font.Constraint = .{ .size = .cover, .align_horizontal = .center, .align_vertical = .center, .pad_left = 0.025, .pad_right = 0.025 };

const Fitting = struct {
    constraint: nerd_font.Constraint,
    cells: u2,
    grid: *const nerd_font.Metrics,

    fn place(self: Fitting, natural: nerd_font.Size) nerd_font.Size {
        const baseline: f64 = @floatFromInt(self.grid.cell_baseline);
        var at = natural;
        at.y += baseline;
        at = self.constraint.constrain(at, self.grid.*, self.cells);
        const beside = @as(f64, @floatFromInt(self.grid.cell_width)) - self.grid.face_width;
        if (self.constraint.size != .stretch and beside > 0) at.x += @round(beside / 2);
        at.y -= baseline;
        return at;
    }

    fn outline(self: Fitting, points: *c.FT_Outline) void {
        var box: c.FT_BBox = undefined;
        if (c.FT_Outline_Get_BBox(points, &box) != 0) return;
        if (box.xMax - box.xMin < 16 or box.yMax - box.yMin < 16) return;
        const natural: nerd_font.Size = .{ .x = pixels(box.xMin), .y = pixels(box.yMin), .width = pixels(box.xMax - box.xMin), .height = pixels(box.yMax - box.yMin) };
        const to = self.place(natural);
        c.FT_Outline_Translate(points, -box.xMin, -box.yMin);
        c.FT_Outline_Transform(points, &.{ .xx = fixed(to.width / natural.width), .xy = 0, .yx = 0, .yy = fixed(to.height / natural.height) });
        c.FT_Outline_Translate(points, @intFromFloat(@round(to.x * 64)), @intFromFloat(@round(to.y * 64)));
    }

    fn pixels(value: c.FT_Pos) f64 {
        return @as(f64, @floatFromInt(value)) / 64;
    }

    fn fixed(value: f64) c.FT_Fixed {
        return @intFromFloat(@round(value * 65536));
    }
};

pub fn firstCodepoint(text: []const u8) u21 {
    if (text.len == 0) return 0;
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return text[0];
    if (length > text.len) return text[0];
    return std.unicode.utf8Decode(text[0..length]) catch text[0];
}

const text_selector = 0xfe0e;
const emoji_selector = 0xfe0f;
const Presentation = struct { sheet: atlas.Sheet, asked: bool };

fn presentation(text: []const u8) Presentation {
    var it = (std.unicode.Utf8View.init(text) catch return .{ .sheet = .coverage, .asked = false }).iterator();
    const first = it.nextCodepoint() orelse 0;
    const second = it.nextCodepoint() orelse 0;
    const asked = second == text_selector or second == emoji_selector;
    const toned_or_joined = (second >= 0x1f3fb and second <= 0x1f3ff) or (second == 0x200d and (uucode.get(.grapheme_break_no_control, first) == .extended_pictographic or uucode.get(.grapheme_break_no_control, first) == .emoji_modifier_base));
    const in_color = if (asked) second == emoji_selector else toned_or_joined or uucode.get(.is_emoji_presentation, first);
    return .{ .sheet = if (in_color) .color else .coverage, .asked = asked };
}

fn resample(alloc: std.mem.Allocator, bitmap: c.FT_Bitmap, w: u16, h: u16) ![]u8 {
    const out = try alloc.alloc(u8, @as(usize, w) * h * 4);
    const across = @as(f32, @floatFromInt(bitmap.width)) / @as(f32, @floatFromInt(w));
    const down = @as(f32, @floatFromInt(bitmap.rows)) / @as(f32, @floatFromInt(h));
    for (0..h) |y| for (0..w) |x| {
        const top = @as(f32, @floatFromInt(y)) * down;
        const left = @as(f32, @floatFromInt(x)) * across;
        var sum: @Vector(4, f32) = @splat(0);
        for (@intFromFloat(top)..@min(bitmap.rows, @as(usize, @intFromFloat(@ceil(top + down))))) |sy| for (@intFromFloat(left)..@min(bitmap.width, @as(usize, @intFromFloat(@ceil(left + across))))) |sx| {
            const row: f32 = @floatFromInt(sy);
            const col: f32 = @floatFromInt(sx);
            const share = (@min(row + 1, top + down) - @max(row, top)) * (@min(col + 1, left + across) - @max(col, left));
            const bgra: [4]u8 = bitmap.buffer[sy * @abs(bitmap.pitch) + sx * 4 ..][0..4].*;
            sum += @as(@Vector(4, f32), @floatFromInt(@as(@Vector(4, u8), bgra))) * @as(@Vector(4, f32), @splat(share));
        };
        for ([_]f32{ sum[2], sum[1], sum[0], sum[3] }, out[(y * w + x) * 4 ..][0..4]) |total, *channel| channel.* = @intFromFloat(@round(total / (across * down)));
    };
    return out;
}

fn addCellText(b: ?*c.hb_buffer_t, text: []const u8, cluster: c_uint) void {
    var i: usize = 0;
    while (i < text.len) {
        var step: usize = 1;
        const cp = blk: {
            const length = std.unicode.utf8ByteSequenceLength(text[i]) catch break :blk 0xfffd;
            if (i + length > text.len) break :blk 0xfffd;
            const decoded = std.unicode.utf8Decode(text[i .. i + length]) catch break :blk 0xfffd;
            step = length;
            break :blk decoded;
        };
        c.hb_buffer_add(b, cp, cluster);
        i += step;
    }
}

fn coversCluster(face: anytype, text: []const u8, variant: Variant) bool {
    var it = (std.unicode.Utf8View.init(text) catch return false).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp == 0x200d or cp == text_selector or cp == emoji_selector) continue;
        if (!face.hasCodepoint(variant, cp)) return false;
    }
    return true;
}

const Coverage = struct {
    charset: *c.FcCharSet,
    fn hasCodepoint(self: *const Coverage, _: Variant, cp: u21) bool {
        return c.FcCharSetHasChar(self.charset, cp) != c.FcFalse;
    }
};

fn variantWants(changes: Changes, v: Variant) struct { bold: bool, italic: bool } {
    const bold = v == .bold or v == .bold_italic;
    const italic = v == .italic or v == .bold_italic;
    return .{
        .bold = bold and (changes.styles == .all or changes.styles == .bold),
        .italic = italic and (changes.styles == .all or changes.styles == .italic),
    };
}

fn drawnSynth(changes: Changes, synth_bold: bool, synth_italic: bool) struct { bold: bool, italic: bool } {
    return .{ .bold = synth_bold and changes.synthesize, .italic = synth_italic and changes.synthesize };
}

const Synth = struct { bold: bool = false, italic: bool = false };

fn is(pattern: *c.FcPattern, object: [*:0]const u8) bool {
    var yes: c.FcBool = c.FcFalse;
    _ = c.FcPatternGetBool(pattern, object, 0, &yes);
    return yes != c.FcFalse;
}

fn renderSynth(found: *c.FcPattern, want_bold: bool, want_italic: bool) Synth {
    var matrix: [*c]c.FcMatrix = null;
    const sheared = c.FcPatternGetMatrix(found, c.FC_MATRIX, 0, &matrix) == c.FcResultMatch and matrix.*.xy != 0;
    return .{ .bold = want_bold and is(found, c.FC_EMBOLDEN), .italic = want_italic and sheared };
}

fn sortedSynth(font_pattern: *c.FcPattern, want_bold: bool, want_italic: bool) Face.Error!Synth {
    if (!want_bold and !want_italic) return .{};
    const request = c.FcPatternCreate() orelse return error.OutOfMemory;
    defer c.FcPatternDestroy(request);
    _ = c.FcPatternAddInteger(request, c.FC_WEIGHT, if (want_bold) c.FC_WEIGHT_BOLD else c.FC_WEIGHT_REGULAR);
    _ = c.FcPatternAddInteger(request, c.FC_SLANT, if (want_italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN);
    _ = c.FcConfigSubstitute(null, request, c.FcMatchPattern);
    c.FcDefaultSubstitute(request);
    const prepared = c.FcFontRenderPrepare(null, request, font_pattern) orelse return error.OutOfMemory;
    defer c.FcPatternDestroy(prepared);
    return renderSynth(prepared, want_bold, want_italic);
}

fn setRegularWeight(face: c.FT_Face, weight: u16, lib: c.FT_Library) void {
    if (face.*.face_flags & c.FT_FACE_FLAG_MULTIPLE_MASTERS == 0) return;
    var master: ?*FT_MM_Var = null;
    if (FT_Get_MM_Var(face, &master) != 0) return;
    defer _ = FT_Done_MM_Var(lib, master.?);
    const m = master.?;
    var coords: [16]c.FT_Fixed = undefined;
    const count = @min(@as(usize, @intCast(m.num_axis)), coords.len);
    if (FT_Get_Var_Design_Coordinates(face, @intCast(count), &coords) != 0) return;
    for (m.axis.?[0..count], 0..) |*axis, i| {
        if (axis.tag != wght_axis_tag) continue;
        const wanted: c.FT_Fixed = @as(c.FT_Fixed, weight) << 16;
        if (wanted < axis.minimum or wanted > axis.maximum) return;
        coords[i] = wanted;
    }
    _ = FT_Set_Var_Design_Coordinates(face, @intCast(count), &coords);
}

fn changed(value: u16, change: gui_config.MetricChange) u16 {
    switch (change) {
        .percent => |percent| {
            const factor = @max(0.0, 1.0 + @as(f64, @floatFromInt(percent)) / 100.0);
            const scaled = @round(@as(f64, @floatFromInt(value)) * factor);
            return @intFromFloat(std.math.clamp(scaled, 0, 65535));
        },
        .pixels => |pixels| {
            const sum = @as(i32, value) + pixels;
            return @intCast(std.math.clamp(sum, 0, 65535));
        },
    }
}

fn appliedCellMetrics(cell_w: u16, cell_h: u16, ascent: u16, changes: Changes) struct { cell_w: u16, cell_h: u16, ascent: u16, font_h: u16 } {
    const font_h = cell_h;
    var width = cell_w;
    var height = cell_h;
    var baseline = ascent;
    if (changes.line_height) |change| {
        const new_height = @max(changed(cell_h, change), 1);
        if (new_height != cell_h) {
            const diff = @as(i32, new_height) - @as(i32, cell_h);
            const half_diff = @as(f64, @floatFromInt(diff)) / 2.0;
            const diff_top: i32 = @intFromFloat(@floor(half_diff));
            baseline = @intCast(std.math.clamp(@as(i32, ascent) + diff_top, 1, new_height));
            height = new_height;
        }
    }
    if (changes.char_spacing) |change| width = @max(changed(cell_w, change), 1);
    return .{ .cell_w = width, .cell_h = height, .ascent = baseline, .font_h = font_h };
}

fn lineWeight(underline: f32, x_height: f32) u16 {
    return @intFromFloat(@max(1, @ceil(if (underline > 0) underline else 0.15 * x_height)));
}

fn underlineTop(ascent: u16, stem: f32, underline: f32, x_height: f32) u16 {
    const below = if (underline <= 0 and stem == 0) 0.15 * x_height else -stem - @max(underline, 0) / 2;
    return @intFromFloat(@max(0, @round(@as(f32, @floatFromInt(ascent)) + below)));
}

const bundled_fonts = [_][]const u8{ @embedFile("symbols_nerd_font"), @embedFile("noto_color_emoji"), @embedFile("noto_emoji") };

pub const FontSet = struct {
    const primary_face_id: u32 = 0;
    faces: []Face,
    families: []const [:0]const u8,
    alloc: std.mem.Allocator,
    system_patterns: ?*c.FcFontSet = null,
    system_faces: []?Face = &.{},
    changes: Changes = .{},

    pub const Error = Face.Error;

    pub fn open(alloc: std.mem.Allocator, px: u16, families: []const [:0]const u8, changes: Changes) Error!FontSet {
        if (families.len == 0) return error.NoMonospaceFace;
        var owned = changes;
        if (changes.style) |style| owned.style = try alloc.dupe(u8, style);
        errdefer if (owned.style) |style| alloc.free(style);
        const names = try alloc.alloc([:0]const u8, families.len);
        var copied: usize = 0;
        errdefer {
            for (names[0..copied]) |name| alloc.free(name);
            alloc.free(names);
        }
        for (families) |family| {
            names[copied] = try alloc.dupeSentinel(u8, family, 0);
            copied += 1;
        }
        var faces: std.ArrayList(Face) = try .initCapacity(alloc, families.len + bundled_fonts.len);
        errdefer {
            for (faces.items) |*loaded_face| loaded_face.deinit();
            faces.deinit(alloc);
        }
        faces.appendAssumeCapacity(try Face.openMatched(px, names[0], .terminal, owned));
        for (names[1..]) |family| {
            faces.appendAssumeCapacity(Face.openMatched(px, family, .fallback, owned) catch |err| {
                std.log.warn("fallback font {s} not used: {s}", .{ family, @errorName(err) });
                continue;
            });
        }
        for (bundled_fonts) |bytes| faces.appendAssumeCapacity(try Face.openMatched(px, "monospace", .{ .bundled = bytes }, owned));
        return .{ .faces = try faces.toOwnedSlice(alloc), .families = names, .alloc = alloc, .changes = owned };
    }

    pub fn deinit(self: *FontSet, alloc: std.mem.Allocator) void {
        for (self.faces) |*loaded_face| loaded_face.deinit();
        alloc.free(self.faces);
        for (self.system_faces) |*slot| if (slot.*) |*loaded| loaded.deinit();
        alloc.free(self.system_faces);
        if (self.system_patterns) |patterns| c.FcFontSetDestroy(patterns);
        if (self.changes.style) |style| self.alloc.free(style);
        for (self.families) |name| self.alloc.free(name);
        self.alloc.free(self.families);
        self.* = undefined;
    }

    pub fn primary(self: *FontSet) *Face {
        return &self.faces[0];
    }

    fn face(self: *FontSet, face_id: u32) *Face {
        if (face_id < self.faces.len) return &self.faces[face_id];
        return &self.system_faces[face_id - self.faces.len].?;
    }

    fn discover(self: *FontSet) Face.Error!void {
        if (self.system_patterns != null) return;
        const pat = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pat);
        _ = c.FcPatternAddString(pat, c.FC_FAMILY, "monospace");
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, c.FC_WEIGHT_REGULAR);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ROMAN);
        _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
        c.FcDefaultSubstitute(pat);
        var result: c.FcResult = undefined;
        const patterns = c.FcFontSort(null, pat, c.FcFalse, null, &result) orelse return error.NoFontconfig;
        errdefer c.FcFontSetDestroy(patterns);
        const slots = try self.alloc.alloc(?Face, @intCast(patterns.*.nfont));
        @memset(slots, null);
        self.system_patterns = patterns;
        self.system_faces = slots;
    }

    /// Whether this set is the one opened at px with these families and
    /// changes: compared by content, as the caller's copies may be freed.
    fn opened(self: *FontSet, px: u16, families: []const [:0]const u8, changes: Changes) bool {
        if (self.primary().pixels != px or self.families.len != families.len) return false;
        for (self.families, families) |mine, theirs| if (!std.mem.eql(u8, mine, theirs)) return false;
        if ((self.changes.style == null) != (changes.style == null)) return false;
        if (self.changes.style) |mine| if (!std.mem.eql(u8, mine, changes.style.?)) return false;
        var rest = changes;
        rest.style = self.changes.style;
        return std.meta.eql(self.changes, rest);
    }

    fn faceForCluster(self: *FontSet, text: []const u8, variant: Variant) Face.Error!u32 {
        const wanted = presentation(text);
        if (wanted.sheet == .coverage and !wanted.asked and coversCluster(self.primary(), text, variant)) return primary_face_id;
        const last_resort = self.faces.len - 1;
        var drawable: ?u32 = null;
        for (self.faces, 0..) |*loaded, id| {
            if (id == last_resort) if (try self.systemFace(text, variant, wanted.sheet)) |found| return found;
            const drawn = try loaded.drawsCluster(self.alloc, text, variant) orelse continue;
            if (drawn == wanted.sheet or (!wanted.asked and loaded.chosen and !loaded.in_color)) return @intCast(id);
            drawable = drawable orelse @intCast(id);
        }
        return drawable orelse try self.systemFace(text, variant, null) orelse primary_face_id;
    }

    fn systemFace(self: *FontSet, text: []const u8, variant: Variant, only: ?atlas.Sheet) Face.Error!?u32 {
        try self.discover();
        const patterns = self.system_patterns.?;
        for (self.system_faces, 0..) |*slot, i| {
            const pat = patterns.*.fonts[i].?;
            if (!is(pat, c.FC_COLOR) and (only == .color or !is(pat, c.FC_SCALABLE))) continue;
            var charset: ?*c.FcCharSet = null;
            if (c.FcPatternGetCharSet(pat, c.FC_CHARSET, 0, &charset) != c.FcResultMatch) continue;
            if (!coversCluster(&Coverage{ .charset = charset.? }, text, variant)) continue;
            if (slot.* == null) slot.* = Face.openMatched(self.primary().pixels, "monospace", .{ .system = pat }, self.changes) catch continue;
            const drawn = try slot.*.?.drawsCluster(self.alloc, text, variant) orelse continue;
            if (drawn == only orelse drawn) return @intCast(self.faces.len + i);
        }
        return null;
    }
};

/// A pane's font set, acquired from its window's cache: it goes back there
/// when the pane goes or changes size.
pub const Held = struct {
    sets: *Cache,
    set: *FontSet,

    /// The set at px with the same families and changes. The next is
    /// acquired before this one goes back, so a failed open leaves the pane
    /// on the one it had.
    pub fn resize(self: *Held, px: u16) FontSet.Error!void {
        const next = try self.sets.acquire(px, self.set.families, self.set.changes);
        self.release();
        self.* = next;
    }

    pub fn release(self: *Held) void {
        self.sets.release(self.set);
        self.* = undefined;
    }
};

/// The font sets a window's panes draw with: one per configuration (the
/// families, the scaled pixel size and the changes), shared by every pane
/// that holds it, so fontconfig and FreeType run once per configuration
/// and its fallbacks are found once. It keeps every set held and the last
/// one let go, so a step and back, or a switch that makes its new panes
/// before it drops the old ones, opens nothing again. Main thread only, as
/// a set's faces are.
pub const Cache = struct {
    alloc: std.mem.Allocator,
    sets: std.ArrayList(Entry) = .empty,

    const Entry = struct { set: *FontSet, holders: u32 };

    pub fn acquire(self: *Cache, px: u16, families: []const [:0]const u8, changes: Changes) FontSet.Error!Held {
        for (self.sets.items) |*entry| if (entry.set.opened(px, families, changes)) {
            entry.holders += 1;
            return .{ .sets = self, .set = entry.set };
        };
        try self.sets.ensureUnusedCapacity(self.alloc, 1);
        const set = try self.alloc.create(FontSet);
        errdefer self.alloc.destroy(set);
        set.* = try FontSet.open(self.alloc, px, families, changes);
        self.sets.appendAssumeCapacity(.{ .set = set, .holders = 1 });
        return .{ .sets = self, .set = set };
    }

    /// The set a pane at px draws with on a display at scale: its configured
    /// fonts at the scaled size, the one its painter's draw asks for.
    pub fn acquirePane(self: *Cache, f: gui_config.Font, px: u16, scale: f32) FontSet.Error!Held {
        return self.acquire(scaledPixels(px, scale), f.family, .{ .line_height = f.line_height, .char_spacing = f.char_spacing, .style = f.style, .weight = f.weight, .styles = f.bold_italic, .synthesize = f.synthesize, .smoothing = f.smoothing });
    }

    pub fn release(self: *Cache, set: *FontSet) void {
        for (self.sets.items) |*entry| if (entry.set == set) {
            entry.holders -= 1;
            if (entry.holders > 0) return;
            break;
        };
        for (self.sets.items, 0..) |entry, i| if (entry.set != set and entry.holders == 0) return self.drop(i);
    }

    fn drop(self: *Cache, i: usize) void {
        const entry = self.sets.swapRemove(i);
        entry.set.deinit(self.alloc);
        self.alloc.destroy(entry.set);
    }

    /// Every set: the window has gone, and its panes let theirs go at
    /// window-removed, before it.
    pub fn deinit(self: *Cache) void {
        var held: usize = 0;
        for (self.sets.items) |entry| held += @intFromBool(entry.holders > 0);
        if (held > 0) std.debug.panic("{d} font sets still held as the window goes", .{held});
        while (self.sets.items.len > 0) self.drop(self.sets.items.len - 1);
        self.sets.deinit(self.alloc);
    }
};

pub const GlyphCache = struct {
    alloc: std.mem.Allocator,
    fonts: *Held,
    atlases: Atlases,
    runs: std.StringHashMapUnmanaged([]quads.PositionedGlyph) = .empty,
    shaped_runs: std.StringHashMapUnmanaged([]quads.PositionedGlyph) = .empty,
    shaped_bytes: usize = 0,
    ascii: [4][128]?[]const quads.PositionedGlyph = @splat(@splat(null)),

    const max_runs: u32 = 8192;
    pub const max_shaped_bytes: usize = 2 * 1024 * 1024;
    pub const max_run_key: usize = 256;
    const Atlases = std.enums.EnumArray(atlas.Sheet, atlas.Atlas);

    pub fn init(alloc: std.mem.Allocator, fonts: *Held) !GlyphCache {
        return .{ .alloc = alloc, .fonts = fonts, .atlases = try emptyAtlases(alloc, fonts.set.primary().pixels) };
    }

    fn emptyAtlases(alloc: std.mem.Allocator, px: u16) !Atlases {
        var coverage: atlas.Atlas = try .init(alloc, .coverage, atlasWidth(px), 256);
        errdefer coverage.deinit(alloc);
        return .init(.{ .coverage = coverage, .color = try .init(alloc, .color, atlasWidth(px), 1) });
    }

    pub fn clearShapedRuns(self: *GlyphCache) void {
        var it = self.shaped_runs.iterator();
        while (it.next()) |entry| {
            self.alloc.free(entry.key_ptr.*);
            self.alloc.free(entry.value_ptr.*);
        }
        self.shaped_runs.clearRetainingCapacity();
        self.shaped_bytes = 0;
    }

    pub fn clearRuns(self: *GlyphCache) void {
        var it = self.runs.iterator();
        while (it.next()) |entry| {
            self.alloc.free(entry.key_ptr.*);
            self.alloc.free(entry.value_ptr.*);
        }
        self.runs.clearRetainingCapacity();
        self.clearShapedRuns();
        self.ascii = @splat(@splat(null));
    }
    pub fn deinit(self: *GlyphCache) void {
        self.clearRuns();
        self.runs.deinit(self.alloc);
        self.shaped_runs.deinit(self.alloc);
        for (&self.atlases.values) |*sheet| sheet.deinit(self.alloc);
    }
    pub fn reset(self: *GlyphCache) void {
        self.clearRuns();
        for (&self.atlases.values) |*sheet| sheet.clear();
    }
    pub fn setPixelSize(self: *GlyphCache, px: u16) !void {
        if (self.fonts.set.primary().pixels == px) return;
        try self.replaceFonts(px);
    }

    fn replaceFonts(self: *GlyphCache, px: u16) !void {
        var next = try emptyAtlases(self.alloc, px);
        errdefer for (&next.values) |*sheet| sheet.deinit(self.alloc);
        try self.fonts.resize(px);
        self.deinit();
        self.* = .{ .alloc = self.alloc, .fonts = self.fonts, .atlases = next };
    }

    fn clusterKey(text: []const u8, variant: Variant, cells: u2, buf: *[max_run_key]u8) ![]u8 {
        if (text.len + 1 > buf.len) return error.ClusterTooLong;
        buf[0] = @as(u8, cells) << 2 | @backingInt(variant);
        @memcpy(buf[1 .. text.len + 1], text);
        return buf[0 .. text.len + 1];
    }
    fn atlasEntry(self: *GlyphCache, selected: *Face, face_id: u32, variant: Variant, glyph_id: u32, text: []const u8, cells: u2) !atlas.Entry {
        const first = firstCodepoint(text);
        const in_color = selected.sheetOf(variant, glyph_id) == .color;
        const constraint = if (in_color) emoji_constraint else nerd_font.getConstraint(first) orelse if (nerd_font.isSymbol(first)) nerd_font.Constraint{ .size = .fit } else null;
        const glyph_key: atlas.Key = .{ .face_id = face_id, .variant = variant, .glyph_id = glyph_id, .cells = if (constraint == null) 0 else cells };
        const sheet = self.atlases.getPtr(if (in_color) .color else .coverage);
        if (sheet.get(glyph_key)) |entry| return entry;
        var bitmap = try selected.renderGlyph(self.alloc, variant, glyph_id, sheet.sheet, if (constraint) |found| .{ .constraint = found, .cells = cells, .grid = &self.fonts.set.primary().grid } else null);
        defer bitmap.deinit(self.alloc);
        return sheet.put(self.alloc, glyph_key, bitmap.w, bitmap.h, bitmap.left, bitmap.top, bitmap.pixels);
    }
    pub fn prepare(self: *GlyphCache, text: []const u8, variant: Variant, cells: u2) !void {
        if (text.len == 1 and text[0] < 128 and self.ascii[@backingInt(variant)][text[0]] != null) return;
        var lookup_buf: [max_run_key]u8 = undefined;
        const lookup = try clusterKey(text, variant, cells, &lookup_buf);
        if (self.runs.contains(lookup)) return;
        if (self.runs.count() >= max_runs) return error.CacheFull;
        const face_id = try self.fonts.set.faceForCluster(text, variant);
        const selected = self.fonts.set.face(face_id);
        var shaped = try selected.shape(self.alloc, text, variant);
        defer shaped.deinit(self.alloc);
        const placed = try self.alloc.alloc(quads.PositionedGlyph, shaped.glyphs.len);
        errdefer self.alloc.free(placed);
        for (shaped.glyphs, placed) |g, *p| {
            const entry = try self.atlasEntry(selected, face_id, variant, g.glyph_id, text, cells);
            p.* = .{ .entry = entry, .x_advance = g.x_advance, .y_advance = g.y_advance, .x_offset = g.x_offset, .y_offset = g.y_offset };
        }
        const owned = try self.alloc.dupe(u8, lookup);
        errdefer self.alloc.free(owned);
        try self.runs.put(self.alloc, owned, placed);
        if (text.len == 1 and text[0] < 128) self.ascii[@backingInt(variant)][text[0]] = placed;
    }
    pub fn resolve(self: *GlyphCache, text: []const u8, variant: Variant, cells: u2) anyerror![]const quads.PositionedGlyph {
        if (text.len == 1 and text[0] < 128) if (self.ascii[@backingInt(variant)][text[0]]) |run| return run;
        var lookup_buf: [max_run_key]u8 = undefined;
        return self.runs.get(try clusterKey(text, variant, cells, &lookup_buf)) orelse error.RunNotPrepared;
    }

    pub fn prepareRun(self: *GlyphCache, texts: []const []const u8, cells: []const u2, variant: Variant) ![]const quads.PositionedGlyph {
        var lookup_buf: [max_run_key]u8 = undefined;
        const wanted = runKey(texts, cells, variant, &lookup_buf) orelse return error.ClusterTooLong;
        if (self.shaped_runs.get(wanted)) |glyphs| return glyphs;
        var placed: std.ArrayList(quads.PositionedGlyph) = .empty;
        errdefer placed.deinit(self.alloc);
        var stretch: usize = 0;
        while (stretch < texts.len) {
            const face_id = try self.fonts.set.faceForCluster(texts[stretch], variant);
            var end = stretch + 1;
            while (end < texts.len and (try self.fonts.set.faceForCluster(texts[end], variant)) == face_id) end += 1;
            const selected = self.fonts.set.face(face_id);
            var shaped = try selected.shapeCells(self.alloc, texts[stretch..end], stretch, variant);
            defer shaped.deinit(self.alloc);
            for (shaped.glyphs) |g| {
                const entry = try self.atlasEntry(selected, face_id, variant, g.glyph_id, texts[g.cluster], cells[g.cluster]);
                try placed.append(self.alloc, .{ .entry = entry, .x_advance = g.x_advance, .y_advance = g.y_advance, .x_offset = g.x_offset, .y_offset = g.y_offset, .cell = @intCast(g.cluster) });
            }
            stretch = end;
        }
        const owned = try self.alloc.dupe(u8, wanted);
        errdefer self.alloc.free(owned);
        const glyphs = try placed.toOwnedSlice(self.alloc);
        errdefer self.alloc.free(glyphs);
        sortRunGlyphs(glyphs);
        const run_bytes = wanted.len + glyphs.len * @sizeOf(quads.PositionedGlyph);
        if (self.shaped_bytes + run_bytes > max_shaped_bytes) return error.CacheFull;
        try self.shaped_runs.put(self.alloc, owned, glyphs);
        self.shaped_bytes += run_bytes;
        return glyphs;
    }
};

fn sortRunGlyphs(placed: []quads.PositionedGlyph) void {
    const Ctx = struct {
        fn before(_: void, a: quads.PositionedGlyph, b: quads.PositionedGlyph) bool {
            return a.cell < b.cell;
        }
    };
    std.sort.insertion(quads.PositionedGlyph, placed, {}, Ctx.before);
}

fn runKey(texts: []const []const u8, cells: []const u2, variant: Variant, buf: []u8) ?[]u8 {
    buf[0] = @backingInt(variant);
    var n: usize = 1;
    for (texts, cells) |text, wide| {
        if (n + 1 + text.len > buf.len) return null;
        buf[n] = @as(u8, wide) << 6 | @as(u6, @intCast(text.len));
        @memcpy(buf[n + 1 .. n + 1 + text.len], text);
        n += 1 + text.len;
    }
    return buf[0..n];
}

test "a FontSet keeps its own copy of the families it was opened with, and its window's panes share one per configuration; a fallback needn't be monospaced, one that isn't installed is left out, one in colour draws an emoji it has a glyph FreeType can draw in colour for; the fonts nom carries come after them all, the icons and colour emoji before the system's and the text emoji after them, and draw icons, emoji and what asks to be one, and an emoji asked for as text that no other font has, but not a digit, a check mark or an emoji the person's own font has; the terminal font must be both installed and monospaced; box lines are as thick as the face's underline, or 0.15 of its x-height without one, rounded up to whole pixels" {
    const a = std.testing.allocator;
    var sets: Cache = .{ .alloc = a };
    defer sets.deinit();
    const name = try a.dupeSentinel(u8, "monospace", 0);
    defer a.free(name);
    const families = [_][:0]const u8{name};
    var first = try sets.acquire(13, &families, .{});
    @memset(name, 'x');
    try std.testing.expectEqualStrings("monospace", first.set.families[0]);

    // A second pane at the same configuration, from a copy of its own:
    // two panes, one open.
    const same = [_][:0]const u8{"monospace"};
    var second = try sets.acquire(13, &same, .{});
    try std.testing.expectEqual(first.set, second.set);

    const thirteen = first.set;
    try first.resize(14);
    try second.resize(14);
    try std.testing.expectEqual(@as(usize, 2), sets.sets.items.len);
    try first.resize(13);
    try std.testing.expectEqual(thirteen, first.set);
    try second.resize(13);
    try std.testing.expectEqual(first.set, second.set);

    // Another configuration let go drops the older spare, 14: what stays
    // is the set in use and the newest spare, and 14 opens again.
    var smooth = try sets.acquire(13, &same, .{ .smoothing = false });
    try std.testing.expectEqual(@as(usize, 3), sets.sets.items.len);
    smooth.release();
    try std.testing.expectEqual(@as(usize, 2), sets.sets.items.len);
    try first.resize(14);
    try std.testing.expectEqual(@as(usize, 3), sets.sets.items.len);

    // A style compares by its words: a pane after a config reload, whose
    // style is the same words in other memory, takes the set it had.
    const style = try a.dupe(u8, "Regular");
    defer a.free(style);
    var styled = try sets.acquire(13, &same, .{ .style = style });
    var reloaded = try sets.acquire(13, &same, .{ .style = "Regular" });
    try std.testing.expectEqual(styled.set, reloaded.set);
    styled.release();
    reloaded.release();

    // A pane made at scale 2 asks for the configured fonts at its scaled
    // size, so its glyph cache's first draw there opens nothing more.
    var hidpi = try sets.acquirePane(.{}, 13, 2);
    const scaled = hidpi.set;
    var glyphs: GlyphCache = try .init(a, &hidpi);
    defer glyphs.deinit();
    try glyphs.setPixelSize(scaledPixels(13, 2));
    try std.testing.expectEqual(scaled, hidpi.set);
    hidpi.release();

    const listed = [_][:0]const u8{ "monospace", "Nom Fixture Sans", "No Such Family", "DejaVu Serif" };
    var mixed = try sets.acquire(13, &listed, .{});
    try std.testing.expectEqual(@as(usize, 6), mixed.set.faces.len);
    for ([_]struct { []const u8, u32 }{
        .{ "\u{f07b}", 3 },                            .{ "1", 0 },
        .{ "1\u{fe0f}", 4 },                           .{ "\u{2714}", 0 },
        .{ "\u{2714}\u{fe0e}", 0 },                    .{ "\u{2714}\u{fe0f}", 4 },
        .{ "\u{26a1}", 4 },                            .{ "\u{26a1}\u{fe0e}", 0 },
        .{ "\u{1f1ef}\u{1f1f5}", 4 },                  .{ "\u{1f44d}\u{1f3fe}", 4 },
        .{ "\u{1f468}\u{1f3fe}\u{200d}\u{1f4bb}", 4 }, .{ "\u{1f9d1}\u{fe0e}", 5 },
        .{ "\u{261d}\u{1f3fd}", 4 },                   .{ "\u{2705}", 4 },
        .{ "\u{1f3f3}\u{200d}\u{1f308}", 4 },          .{ "1\u{200d}", 0 },
        .{ "\u{26f9}\u{200d}\u{2642}\u{fe0f}", 4 },    .{ "\u{1f575}\u{200d}\u{2642}\u{fe0f}", 4 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try std.testing.expectEqual(case[1], try mixed.set.faceForCluster(case[0], .regular));
    }
    try std.testing.expect(try mixed.set.faceForCluster("\u{23fa}", .regular) >= mixed.set.faces.len);
    const system = mixed.set.face(try mixed.set.faceForCluster("\u{10fffd}", .regular));
    try std.testing.expectEqualStrings("Nom Fixture Color", std.mem.span(system.handles[0].face.*.family_name));
    try std.testing.expectEqualStrings("Nom Fixture Sans", std.mem.span(mixed.set.face(1).handles[0].face.*.family_name));
    try std.testing.expectEqual(@as(u32, 2), try mixed.set.faceForCluster("\u{1e9e}", .bold));
    try std.testing.expectEqual(FontSet.primary_face_id, try mixed.set.faceForCluster("a", .regular));
    var again = try sets.acquire(13, &listed, .{});
    try std.testing.expectEqual(mixed.set, again.set);
    again.release();
    mixed.release();
    var chosen = try sets.acquire(13, &.{"DejaVu Sans Mono"}, .{});
    try std.testing.expectEqual(FontSet.primary_face_id, try chosen.set.faceForCluster("\u{26a1}", .regular));
    try std.testing.expectEqual(@as(u32, 2), try chosen.set.faceForCluster("\u{26a1}\u{fe0f}", .regular));
    chosen.release();
    var undrawn = try sets.acquire(13, &.{ "monospace", "Nom Fixture Color" }, .{});
    try std.testing.expectEqual(@as(u32, 1), try undrawn.set.faceForCluster("\u{2705}", .regular));
    try std.testing.expectEqual(@as(u32, 3), try undrawn.set.faceForCluster("\u{26a1}", .regular));
    try std.testing.expectEqual(FontSet.primary_face_id, try undrawn.set.faceForCluster("A\u{fe0f}", .regular));
    try std.testing.expectEqual(@as(u32, 2), try undrawn.set.faceForCluster("\u{f07b}", .regular));
    undrawn.release();
    var strikes: [2]c.FT_Bitmap_Size = @splat(std.mem.zeroes(c.FT_Bitmap_Size));
    strikes[0].height = 20;
    strikes[1].height = 109;
    for ([_]u16{ 13, 40, 200 }, [_]usize{ 0, 1, 1 }) |px, strike| try std.testing.expectEqual(strike, Face.strikeFor(&strikes, px));
    var bgra = [_]u8{ 255, 0, 0, 255, 30, 60, 90, 120, 0, 90, 150, 150 };
    var three = std.mem.zeroes(c.FT_Bitmap);
    three.rows = 1;
    three.width = 3;
    three.pitch = bgra.len;
    three.buffer = &bgra;
    const shrunk = try resample(a, three, 2, 1);
    defer a.free(shrunk);
    try std.testing.expectEqualSlices(u8, &.{ 30, 20, 180, 210, 130, 80, 10, 140 }, shrunk);
    try std.testing.expectError(error.NotInstalled, sets.acquire(13, &.{"No Such Family"}, .{}));
    try std.testing.expectError(error.NoMonospaceFace, sets.acquire(13, &.{"DejaVu Serif"}, .{}));
    var large = try sets.acquire(40, &same, .{});
    try std.testing.expectEqual(@as(u32, 2), large.set.faces[0].grid.underline_thickness);
    large.release();
    for ([_][2]f32{ .{ 0.93, 10 }, .{ 1.008, 10 }, .{ 0, 10 }, .{ 0, 0 } }, [_]u16{ 1, 2, 2, 1 }) |face, line| try std.testing.expectEqual(line, lineWeight(face[0], face[1]));
    for ([_][3]f32{ .{ -1.5, 1, 10 }, .{ 0, 1, 10 }, .{ 0, 0, 10 }, .{ 20, 1, 10 } }, [_]u16{ 11, 10, 12, 0 }) |face, top| try std.testing.expectEqual(top, underlineTop(10, face[0], face[1], face[2]));
    first.release();
    second.release();
}
