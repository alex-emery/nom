//! Raw OpenGL quad, glyph-atlas (coverage and colour) and program-image renderer for a toolkit-owned GL context, holding each image the drawn frame places: none or a texture.
//! The caller makes its context current and owns the framebuffer and swap;
//! textures are made and freed only on it.
const std = @import("std");
const draw = @import("../geometry.zig");
const model = @import("../../term/model.zig");
const Sheet = @import("../atlas.zig").Sheet;
const c = @import("../gobject.zig").c;
const Vertex = draw.Vertex;

const vertex_body =
    "in vec2 a_position; in vec4 a_color; in vec2 a_uv; in float a_sheet;\n" ++
    "uniform vec2 u_viewport; out vec4 v_color; out vec2 v_uv; flat out float v_sheet;\n" ++
    "void main(){ vec2 p=vec2(a_position.x/u_viewport.x*2.0-1.0, 1.0-a_position.y/u_viewport.y*2.0); gl_Position=vec4(p,0.0,1.0); v_color=a_color; v_uv=a_uv; v_sheet=a_sheet; }\n";
const fragment_body =
    "in vec4 v_color; in vec2 v_uv; flat in float v_sheet; uniform sampler2D u_atlas; uniform sampler2D u_colors; uniform bool u_image; out vec4 frag;\n" ++
    "void main(){ if(u_image){ frag=texture(u_atlas,v_uv)*vec4(1.0,1.0,1.0,v_color.a); return; } if(v_sheet>0.5){ vec4 held=texture(u_colors,v_uv); frag=vec4(held.rgb/max(held.a,0.001),held.a*v_color.a); return; } float coverage=v_uv.x<0.0 ? 1.0 : texture(u_atlas,v_uv).r; frag=vec4(v_color.rgb,v_color.a*coverage); }\n";
const vertex_shader: [:0]const u8 = "#version 130\n" ++ vertex_body;
const fragment_shader: [:0]const u8 = "#version 130\n" ++ fragment_body;
const vertex_shader_es: [:0]const u8 = "#version 300 es\nprecision highp float;\n" ++ vertex_body;
const fragment_shader_es: [:0]const u8 = "#version 300 es\nprecision mediump float;\n" ++ fragment_body;

const Shaders = struct { vertex: [:0]const u8, fragment: [:0]const u8 };

fn shadersFor(version: []const u8) Shaders {
    if (std.mem.indexOf(u8, version, "OpenGL ES") != null) {
        return .{ .vertex = vertex_shader_es, .fragment = fragment_shader_es };
    }
    return .{ .vertex = vertex_shader, .fragment = fragment_shader };
}

pub const Renderer = struct {
    program: c.GLuint = 0,
    vao: c.GLuint = 0,
    vbo: c.GLuint = 0,
    atlases: std.enums.EnumArray(Sheet, c.GLuint) = .initFill(0),
    viewport_uniform: c.GLint = -1,
    image_uniform: c.GLint = -1,
    framebuffer_h: u32 = 0,
    alloc: std.mem.Allocator,
    /// The program's images on this context, one entry per generation the
    /// drawn frame places, from the pixels the frame that first placed it
    /// carried: a texture, or null for none. The sweep after a frame drops
    /// the rest.
    images: std.AutoHashMapUnmanaged(u64, ?Texture) = .empty,
    /// GL_MAX_TEXTURE_SIZE, read once: an image wider or taller is none.
    max_texture: u16 = 0,

    /// An image's RGBA texture and its size in pixels, which a draw scales
    /// the shown part by.
    pub const Texture = struct { id: c.GLuint, w: u16, h: u16 };

    pub fn init(alloc: std.mem.Allocator) !Renderer {
        var self: Renderer = .{ .alloc = alloc };
        self.program = try makeProgram();
        errdefer self.deinit();
        c.glGenVertexArrays(1, &self.vao);
        c.glGenBuffers(1, &self.vbo);
        c.glGenTextures(self.atlases.values.len, &self.atlases.values);
        if (self.vao == 0 or self.vbo == 0 or self.atlases.get(.coverage) == 0 or self.atlases.get(.color) == 0) return error.GlResource;

        c.glBindVertexArray(self.vao);
        c.glBindBuffer(c.GL_ARRAY_BUFFER, self.vbo);
        c.glEnableVertexAttribArray(0);
        c.glEnableVertexAttribArray(1);
        c.glEnableVertexAttribArray(2);
        c.glEnableVertexAttribArray(3);
        c.glVertexAttribPointer(0, 2, c.GL_FLOAT, c.GL_FALSE, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "position")));
        c.glVertexAttribPointer(1, 4, c.GL_FLOAT, c.GL_FALSE, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "color")));
        c.glVertexAttribPointer(2, 2, c.GL_FLOAT, c.GL_FALSE, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "uv")));
        c.glVertexAttribPointer(3, 1, c.GL_FLOAT, c.GL_FALSE, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "sheet")));
        self.viewport_uniform = c.glGetUniformLocation(self.program, "u_viewport");
        self.image_uniform = c.glGetUniformLocation(self.program, "u_image");
        c.glUseProgram(self.program);
        c.glUniform1i(c.glGetUniformLocation(self.program, "u_atlas"), @backingInt(Sheet.coverage));
        c.glUniform1i(c.glGetUniformLocation(self.program, "u_colors"), @backingInt(Sheet.color));
        c.glBindVertexArray(0);
        var max: c.GLint = 0;
        c.glGetIntegerv(c.GL_MAX_TEXTURE_SIZE, &max);
        self.max_texture = @intCast(std.math.clamp(max, 0, std.math.maxInt(u16)));
        return self;
    }

    pub fn deinit(self: *Renderer) void {
        var held = self.images.valueIterator();
        while (held.next()) |image| dropTexture(image.*);
        self.images.deinit(self.alloc);
        if (self.atlases.get(.coverage) != 0) c.glDeleteTextures(self.atlases.values.len, &self.atlases.values);
        if (self.vbo != 0) c.glDeleteBuffers(1, &self.vbo);
        if (self.vao != 0) c.glDeleteVertexArrays(1, &self.vao);
        if (self.program != 0) c.glDeleteProgram(self.program);
        self.* = undefined;
    }

    pub fn begin(self: *Renderer, width: u32, height: u32) !void {
        self.framebuffer_h = height;
        c.glViewport(0, 0, @intCast(width), @intCast(height));
        c.glDisable(c.GL_SCISSOR_TEST);
        c.glClearColor(0, 0, 0, 0);
        c.glClear(c.GL_COLOR_BUFFER_BIT);
        c.glEnable(c.GL_BLEND);
        c.glBlendFuncSeparate(c.GL_SRC_ALPHA, c.GL_ONE_MINUS_SRC_ALPHA, c.GL_ONE, c.GL_ONE_MINUS_SRC_ALPHA);
        c.glDisable(c.GL_DEPTH_TEST);
        c.glDisable(c.GL_CULL_FACE);
        c.glDisable(c.GL_STENCIL_TEST);
        c.glDisable(c.GL_DITHER);
        c.glUseProgram(self.program);
        c.glUniform2f(self.viewport_uniform, @floatFromInt(width), @floatFromInt(height));
        for (std.enums.values(Sheet)) |sheet| self.bindAtlas(sheet);
        c.glBindVertexArray(self.vao);
        c.glBindBuffer(c.GL_ARRAY_BUFFER, self.vbo);
    }

    fn bindAtlas(self: *Renderer, sheet: Sheet) void {
        c.glActiveTexture(@as(c.GLenum, c.GL_TEXTURE0) + @backingInt(sheet));
        c.glBindTexture(c.GL_TEXTURE_2D, self.atlases.get(sheet));
    }

    pub fn discard(self: *Renderer) void {
        _ = self;
        c.glDisable(c.GL_SCISSOR_TEST);
    }

    pub fn setClip(self: *Renderer, rect: ?*const draw.Rect) !void {
        if (rect) |r| {
            if (r.w <= 0 or r.h <= 0) {
                c.glEnable(c.GL_SCISSOR_TEST);
                c.glScissor(0, 0, 0, 0);
                return;
            }
            c.glEnable(c.GL_SCISSOR_TEST);
            c.glScissor(r.x, @intCast(@as(i64, self.framebuffer_h) - r.y - r.h), r.w, r.h);
        } else c.glDisable(c.GL_SCISSOR_TEST);
    }

    pub fn append(_: *Renderer, quads: []const draw.Quad) void {
        var vertices: [6 * 256]Vertex = undefined;
        var offset: usize = 0;
        while (offset < quads.len) {
            const count: usize = @min(@as(usize, 256), quads.len - offset);
            const vertex_count = count * 6;
            for (quads[offset..][0..count], 0..) |quad, i| vertices[i * 6 ..][0..6].* = quad.vertices();
            c.glBufferData(c.GL_ARRAY_BUFFER, @intCast(vertex_count * @sizeOf(Vertex)), @ptrCast(&vertices), c.GL_STREAM_DRAW);
            c.glDrawArrays(c.GL_TRIANGLES, 0, @intCast(vertex_count));
            offset += count;
        }
    }

    pub fn drawImage(self: *Renderer, generation: u64, dst: draw.FRect, src: draw.FRect) void {
        const texture = (self.images.get(generation) orelse return) orelse return;
        c.glActiveTexture(c.GL_TEXTURE0);
        c.glBindTexture(c.GL_TEXTURE_2D, texture.id);
        c.glUniform1i(self.image_uniform, 1);
        self.append(&.{draw.Quad.init(src, dst, 0xffffff, texture.w, texture.h)});
        c.glUniform1i(self.image_uniform, 0);
        self.bindAtlas(.coverage);
    }

    /// Holds a generation's pixels, as the frame that first places it
    /// carries them: a texture of their straight RGBA, LINEAR and
    /// CLAMP_TO_EDGE as the atlas, or none. A generation held already keeps
    /// its entry. One wider or taller than GL_MAX_TEXTURE_SIZE stays none.
    pub fn putImage(self: *Renderer, generation: u64, rgba: ?[]const u8, w: u32, h: u32) !void {
        const image = try self.images.getOrPut(self.alloc, generation);
        if (image.found_existing) return;
        image.value_ptr.* = null;
        const pixels = rgba orelse return;
        if (w == 0 or h == 0 or pixels.len != @as(usize, w) * h * 4) return error.BadImage;
        if (w > self.max_texture or h > self.max_texture) return error.ImageTooLarge;
        var id: c.GLuint = 0;
        c.glGenTextures(1, &id);
        if (id == 0) return error.GlResource;
        c.glActiveTexture(c.GL_TEXTURE0);
        c.glBindTexture(c.GL_TEXTURE_2D, id);
        c.glPixelStorei(c.GL_UNPACK_ALIGNMENT, 4);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
        c.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGBA8, @intCast(w), @intCast(h), 0, c.GL_RGBA, c.GL_UNSIGNED_BYTE, pixels.ptr);
        image.value_ptr.* = .{ .id = id, .w = @intCast(w), .h = @intCast(h) };
    }

    /// Drops every image the drawn frame doesn't place, on the grid or off
    /// it, with its texture.
    pub fn sweepImages(self: *Renderer, placed: []const model.ImagePlacement) void {
        var held = self.images.iterator();
        next: while (held.next()) |entry| {
            for (placed) |p| if (p.generation == entry.key_ptr.*) continue :next;
            dropTexture(entry.value_ptr.*);
            self.images.removeByPtr(entry.key_ptr);
        }
    }

    fn dropTexture(image: ?Texture) void {
        if (image) |t| c.glDeleteTextures(1, &t.id);
    }

    pub fn uploadAtlas(self: *Renderer, sheet: Sheet, pixels: []const u8, width: u16, height: u16) !void {
        const stored: c.GLint, const format: c.GLenum, const depth: usize = switch (sheet) {
            .coverage => .{ c.GL_R8, c.GL_RED, 1 },
            .color => .{ c.GL_RGBA8, c.GL_RGBA, 4 },
        };
        if (pixels.len != depth * width * height) return error.BadAtlas;
        c.glPixelStorei(c.GL_UNPACK_ALIGNMENT, 1);
        self.bindAtlas(sheet);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
        c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
        c.glTexImage2D(c.GL_TEXTURE_2D, 0, stored, width, height, 0, format, c.GL_UNSIGNED_BYTE, pixels.ptr);
    }
};

fn makeProgram() !c.GLuint {
    const version_raw = c.glGetString(c.GL_VERSION) orelse return error.GlVersion;
    const version = std.mem.span(@as([*:0]const u8, @ptrCast(version_raw)));
    const shaders = shadersFor(version);
    const vs = try compile(c.GL_VERTEX_SHADER, shaders.vertex);
    defer c.glDeleteShader(vs);
    const fs = try compile(c.GL_FRAGMENT_SHADER, shaders.fragment);
    defer c.glDeleteShader(fs);
    const program = c.glCreateProgram();
    if (program == 0) return error.GlProgram;
    c.glAttachShader(program, vs);
    c.glAttachShader(program, fs);
    c.glBindAttribLocation(program, 0, "a_position");
    c.glBindAttribLocation(program, 1, "a_color");
    c.glBindAttribLocation(program, 2, "a_uv");
    c.glBindAttribLocation(program, 3, "a_sheet");
    c.glLinkProgram(program);
    var status: c.GLint = 0;
    c.glGetProgramiv(program, c.GL_LINK_STATUS, &status);
    if (status == 0) {
        var log: [1024]u8 = undefined;
        var log_len: c.GLsizei = 0;
        c.glGetProgramInfoLog(program, log.len, &log_len, &log);
        std.log.err("GL program link failed: {s}", .{log[0..@intCast(@max(log_len, 0))]});
        c.glDeleteProgram(program);
        return error.GlProgram;
    }
    return program;
}

fn compile(kind: c.GLenum, source: [:0]const u8) !c.GLuint {
    const shader = c.glCreateShader(kind);
    if (shader == 0) return error.GlShader;
    const source_ptr: [*c]const u8 = source.ptr;
    c.glShaderSource(shader, 1, @ptrCast(&source_ptr), null);
    c.glCompileShader(shader);
    var status: c.GLint = 0;
    c.glGetShaderiv(shader, c.GL_COMPILE_STATUS, &status);
    if (status == 0) {
        var log: [1024]u8 = undefined;
        var log_len: c.GLsizei = 0;
        c.glGetShaderInfoLog(shader, log.len, &log_len, &log);
        std.log.err("GL shader compile failed: {s}", .{log[0..@intCast(@max(log_len, 0))]});
        c.glDeleteShader(shader);
        return error.GlShader;
    }
    return shader;
}

test "the renderer holds each image a frame carries, none when it has no pixels or is too large for GL, keeps it while the drawn frames place it, on the grid or off it, and drops it with the first that doesn't" {
    var r: Renderer = .{ .alloc = std.testing.allocator, .max_texture = 4 };
    defer r.deinit();
    const rect: draw.FRect = .{ .x = 0, .y = 0, .w = 8, .h = 8 };
    const placed: model.ImagePlacement = .{ .image_id = 1, .generation = 10, .layer = .above_text, .z = 0, .col = 0, .row = 0, .offset_x = 0, .offset_y = 0, .width = 8, .height = 8, .source = .{ 0, 0, 8, 8 } };
    r.drawImage(10, rect, rect);
    // Carried with no pixels, or wider than GL takes: held as none, drawing
    // nothing.
    try r.putImage(10, null, 0, 0);
    const pixels: [8 * 8 * 4]u8 = @splat(255);
    try std.testing.expectError(error.ImageTooLarge, r.putImage(20, &pixels, 8, 8));
    for ([_]u64{ 10, 20 }) |held| {
        try std.testing.expect(r.images.contains(held));
        r.drawImage(held, rect, rect);
    }
    try r.putImage(20, &pixels, 4, 4);
    try std.testing.expectEqual(@as(?Renderer.Texture, null), r.images.get(20).?);
    r.sweepImages(&.{placed});
    try std.testing.expect(r.images.contains(10) and !r.images.contains(20));
    r.sweepImages(&.{});
    try std.testing.expectEqual(@as(usize, 0), r.images.count());
}

test "the shader pair follows the context's OpenGL ES version string" {
    const desktop = shadersFor("4.6 (Compatibility Profile) Mesa 24.0.9");
    try std.testing.expectEqualStrings(vertex_shader, desktop.vertex);
    try std.testing.expectEqualStrings(fragment_shader, desktop.fragment);
    const es = shadersFor("OpenGL ES 3.2 Mesa 24.0.9");
    try std.testing.expectEqualStrings(vertex_shader_es, es.vertex);
    try std.testing.expectEqualStrings(fragment_shader_es, es.fragment);
}

test "both shader pairs bind the same attributes and uniforms" {
    for ([_]Shaders{ shadersFor("4.6"), shadersFor("OpenGL ES 3.2") }) |pair| {
        for ([_][]const u8{ "a_position", "a_color", "a_uv", "a_sheet", "u_viewport" }) |name| {
            try std.testing.expect(std.mem.indexOf(u8, pair.vertex, name) != null);
        }
        for ([_][]const u8{ "u_atlas", "u_colors", "u_image", "v_uv", "v_sheet" }) |name| {
            try std.testing.expect(std.mem.indexOf(u8, pair.fragment, name) != null);
        }
    }
}
