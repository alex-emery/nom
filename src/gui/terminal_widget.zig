//! A terminal pane's GTK widget: draws its terminal with GL, tells rex its device-pixel cell size, and turns keys and pointer into input.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const keys = @import("../term/keys.zig");
const model = @import("../term/model.zig");
const fit = @import("../term/fit.zig");
const Pane = @import("../term/pane.zig").Pane;
const Pixels = @import("../term/pane.zig").Pixels;
const Select = @import("../term/terminal.zig").ClientTerminal.Select;
const shine = @import("../desk/shine.zig");
const font = @import("font.zig");
const gl = @import("render/gl.zig");
const render = @import("render/terminal.zig");
const cells_mod = @import("render/cells.zig");
const theme_mod = @import("../desk/theme.zig");
const Sent = @import("../desk/sent.zig").Sent;
const claim = @import("../desk/claim.zig");
const Owner = @import("../desk/store.zig").Owner;
const Lift = @import("lift.zig").Lift;
const Theme = theme_mod.Theme;
const config = @import("../desk/config.zig");
const cursor_look = @import("cursor_look.zig");
const CursorTrail = @import("cursor_trail.zig").CursorTrail;
const pointer = @import("../desk/pointer.zig");
const typing = @import("../desk/typing.zig");
const copy_keys = @import("../desk/copy_keys.zig");
const pane_paint = @import("../desk/pane_paint.zig");
const preview = @import("../desk/preview.zig");
const links = @import("../term/links.zig");
const boxes = @import("box_drawing.zig");
const os = @import("../os.zig");
const stats = @import("../stats.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");

/// A pane's draws, on the main thread. Its renders are its own (auto render
/// is off), so draws per second are the pane's frame rate.
pub const DrawStats = struct {
    draw: stats.Timing = .{},
    draws: u64 = 0,
    cells: usize = 0,
    /// A new generation's oldest byte to its draw's end, and its publish to
    /// its draw's start.
    bytes_to_drawn: stats.Timing = .{},
    publish_to_drawn: stats.Timing = .{},
    drawn_gen: u64 = 0,
    /// The draws at the stats overlay's last read, for draws per second.
    read_draws: u64 = 0,
    read_ns: u64 = 0,
};

/// The GL vendor and renderer, read at the first realize; main thread only.
pub const GlNames = struct {
    buf: [256]u8 = undefined,
    vendor: []const u8 = "",
    renderer: []const u8 = "",
    read: bool = false,

    fn take(self: *GlNames) void {
        self.read = true;
        const vendor: [*c]const u8 = c.glGetString(c.GL_VENDOR);
        const renderer: [*c]const u8 = c.glGetString(c.GL_RENDERER);
        const v = if (vendor != null) std.mem.span(vendor) else "";
        const r = if (renderer != null) std.mem.span(renderer) else "";
        const vn = @min(v.len, self.buf.len / 2);
        const rn = @min(r.len, self.buf.len / 2);
        @memcpy(self.buf[0..vn], v[0..vn]);
        @memcpy(self.buf[vn..][0..rn], r[0..rn]);
        self.vendor = self.buf[0..vn];
        self.renderer = self.buf[vn..][0..rn];
        log.line(.main, "gl", "vendor={f} renderer={f}", .{ log.q(self.vendor), log.q(self.renderer) });
    }
};

pub var gl_names: GlNames = .{};

/// A pointer event bound for the pane's program (rex's block.event), or a
/// middle click's paste of PRIMARY.
pub const Pointed = union(enum) {
    mouse: pointer.Mouse,
    wheel: pointer.Wheel,
    key: keys.KeyEvent,
    paste_primary,
};

pub const Why = enum { new, allocation, layout, header, font, client };

pub const Calls = struct {
    ctx: *anyopaque,
    key: *const fn (*anyopaque, *TerminalWidget, keys.KeyEvent) void,
    grid: *const fn (*anyopaque, *TerminalWidget) void,
    pressed: *const fn (*anyopaque, *TerminalWidget) void,
    pointer: *const fn (*anyopaque, *TerminalWidget, Pointed) void,
    /// A ctrl+click on a link: its URL, which the window decides what to do with.
    link: *const fn (*anyopaque, *TerminalWidget, []const u8) void,
    /// A / or ? in copy mode: its search bar opens, forward or backward.
    search: *const fn (*anyopaque, *TerminalWidget, bool) void,
    /// The pane's focus report for its program (rex's block.event focus).
    focus: *const fn (*anyopaque, *TerminalWidget, pointer.Focus) void,
    lift: *const fn (*anyopaque, *TerminalWidget, pointer.Place) void,
    takes: *const fn (*anyopaque, *TerminalWidget, ?[]const u8) bool,
    dropped: *const fn (*anyopaque, *TerminalWidget, *const c.GValue) void,
    /// A draw changed what the pane's frame shows from it: the grid went
    /// from the pane's own size to fitted or back, or the header's tint
    /// changed. The window settles them at its next pump: a draw runs
    /// inside GTK's paint, where a widget or style change frees the styles
    /// of the widgets being drawn while they still draw from them.
    settle: *const fn (*anyopaque, *TerminalWidget) void,
};

const Lifting = struct { at: pointer.Place, asked: bool = false, lift: ?Lift = null };

pub const TerminalWidget = struct {
    alloc: std.mem.Allocator,
    pane: *Pane,
    calls: Calls,
    /// Its set from the window's cache, shared with the panes at the same
    /// configuration; the painter and its glyph cache read it here.
    fonts: font.Held,
    theme: *const Theme,
    cfg: *const config.Config,
    px: u16,
    area: *c.GtkWidget,
    im: *c.GtkIMContext,
    controllers: [7]*c.GtkEventController = undefined,
    gl: ?gl.Renderer = null,
    painter: ?render.Painter(*gl.Renderer) = null,
    fb_w: u32 = 0,
    fb_h: u32 = 0,
    grid: [4]u16 = .{ 0, 0, 0, 0 },
    grid_why: Why = .new,
    size_sent: ?Sent([4]u16) = null,
    size_wait: ?Owner = null,
    size_answer: claim.Answer = .owed,
    size_pending: bool = false,
    /// What changed the frame since the last draw, set at the act; the
    /// draw names it with the grid it sends and drops it.
    why: ?Why = null,
    drawn: u64 = 0,
    focused: bool = false,
    /// The keys pressed here and not yet released, by evdev code.
    pressed: keys.Held = .empty,
    /// While the input method filters a key: the text it commits meanwhile.
    filtering: bool = false,
    committed: std.ArrayList(u8) = .empty,
    /// Whether the last focus report sent said in.
    focus_sent: bool = false,
    /// The cursor's cell in the widget, as last drawn.
    cursor_rect: ?c.GdkRectangle = null,
    /// Copy mode's count and the character find its keys wait on.
    copy_keys: copy_keys.State = .{},
    /// The consumer of the button press in progress, until its release.
    latched: ?pointer.Route = null,
    movable: bool = false,
    last_press: Press = undefined,
    last_click: ?pointer.Click = null,
    lifting: ?Lifting = null,
    last_fit: ?fit.Fit = null,
    /// The link under the pointer while ctrl is held, underlined.
    hover: ?links.Span = null,
    lines: pointer.Lines = .{},
    finger: pointer.Finger = .{},
    stats: DrawStats = .{},
    /// What set_theme last sent this pane's terminal.
    theme_sent: ?Sent(u64) = null,
    was_unavailable: bool = false,
    /// A selecting drag's last point, and its timer while past an edge.
    drag_at: [2]f64 = .{ 0, 0 },
    edge_source: c.guint = 0,
    tick: c.guint = 0,
    motion: cursor_look.Motion = .{},
    gliding: bool = false,
    trail: CursorTrail,
    /// The copy shine's first frame time and its moment.
    shine_from: i64 = -1,
    shine_ms: ?u32 = null,
    /// The blink's start, the last key sent or focus in, and its timer.
    blink_from: u64 = 0,
    blink_source: c.guint = 0,
    blink_every: ?u32 = null,
    /// Whether a pane header takes the top of the pane; without one the
    /// padding above the text applies too.
    header: bool = true,
    /// The pane header's tint, as the last draw found it.
    tint: ?u24 = null,
    /// An image answer this pane couldn't make a texture of has been
    /// logged; the next isn't.
    image_failed: bool = false,

    /// px is the pane's font size, unscaled; scale is its window's scale
    /// factor, which its fonts are opened at.
    pub fn create(a: std.mem.Allocator, pane: *Pane, calls: Calls, theme: *const Theme, cfg: *const config.Config, sets: *font.Cache, px: u16, scale: u32) !*TerminalWidget {
        const self = try a.create(TerminalWidget);
        errdefer a.destroy(self);
        var fonts = try sets.acquirePane(cfg.font, px, @floatFromInt(scale));
        errdefer fonts.release();
        const area = c.gtk_gl_area_new().?;
        c.gtk_widget_add_css_class(area, "nom-pane-screen");
        _ = g.ref(area);
        c.gtk_widget_set_focusable(area, 1);
        c.gtk_widget_set_hexpand(area, 1);
        c.gtk_widget_set_vexpand(area, 1);
        c.gtk_gl_area_set_auto_render(@ptrCast(area), 0);
        const im: *c.GtkIMContext = @ptrCast(c.gtk_im_multicontext_new().?);
        self.* = .{ .alloc = a, .pane = pane, .calls = calls, .fonts = fonts, .theme = theme, .cfg = cfg, .px = px, .area = area, .im = im, .trail = .{ .pane = area } };
        c.gtk_im_context_set_client_widget(im, area);
        g.connect(im, "commit", &onCommit, self);
        g.connect(im, "preedit-changed", &onPreeditChanged, self);
        g.connect(area, "realize", &onRealize, self);
        g.connect(area, "unrealize", &onUnrealize, self);
        g.connect(area, "render", &onRender, self);
        const key = c.gtk_event_controller_key_new().?;
        g.connect(key, "key-pressed", &onKeyPressed, self);
        g.connect(key, "key-released", &onKeyReleased, self);
        g.connect(key, "modifiers", &onModifiers, self);
        const focus = c.gtk_event_controller_focus_new().?;
        g.connect(focus, "enter", &onFocusIn, self);
        g.connect(focus, "leave", &onFocusOut, self);
        const click = c.gtk_gesture_click_new().?;
        c.gtk_gesture_single_set_button(@ptrCast(click), 0);
        g.connect(click, "pressed", &onPress, self);
        g.connect(click, "released", &onRelease, self);
        g.connect(click, "cancel", &onCancel, self);
        const motion = c.gtk_event_controller_motion_new().?;
        g.connect(motion, "motion", &onMotion, self);
        g.connect(motion, "leave", &onLeave, self);
        const scroll = c.gtk_event_controller_scroll_new(c.GTK_EVENT_CONTROLLER_SCROLL_VERTICAL).?;
        g.connect(scroll, "scroll", &onScroll, self);
        g.connect(scroll, "scroll-end", &onScrollEnd, self);
        const drop = c.gtk_drop_target_new(c.G_TYPE_INVALID, c.GDK_ACTION_COPY).?;
        var taken = [_]c.GType{ c.g_bytes_get_type(), c.gdk_file_list_get_type() };
        c.gtk_drop_target_set_gtypes(drop, &taken, taken.len);
        g.connect(drop, "accept", &onAccept, self);
        g.connect(drop, "drop", &onDrop, self);
        const drag = c.gtk_drag_source_new().?;
        c.gtk_drag_source_set_actions(drag, c.GDK_ACTION_COPY);
        g.connect(drag, "prepare", &onLiftPrepare, self);
        g.connect(drag, "drag-begin", &onLiftBegin, self);
        self.controllers = .{ key, focus, @ptrCast(click), motion, scroll, @ptrCast(drop), @ptrCast(drag) };
        for (self.controllers) |ctl| c.gtk_widget_add_controller(area, ctl);
        return self;
    }

    /// The caller has removed the area from its parent; this stops the pane.
    pub fn destroy(self: *TerminalWidget) void {
        self.reportFocus(false);
        self.endLifting();
        if (self.edge_source != 0) _ = c.g_source_remove(self.edge_source);
        self.blinkEvery(null);
        if (self.tick != 0) c.gtk_widget_remove_tick_callback(self.area, self.tick);
        self.trail.end();
        _ = c.g_signal_handlers_disconnect_matched(@ptrCast(self.area), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        _ = c.g_signal_handlers_disconnect_matched(@ptrCast(self.im), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        for (self.controllers) |ctl| _ = c.g_signal_handlers_disconnect_matched(@ptrCast(ctl), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        c.gtk_im_context_set_client_widget(self.im, null);
        g.unref(self.im);
        g.unref(self.area);
        self.pane.destroy();
        self.fonts.release();
        self.committed.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    pub fn refresh(self: *TerminalWidget) void {
        const shared = self.pane.shared.lock();
        const generation = shared.generation;
        self.pane.shared.unlock();
        if (generation != self.drawn) c.gtk_gl_area_queue_render(@ptrCast(self.area));
    }

    /// Takes the pixels of the images the frame is the first to place, as
    /// the worker carried them with it, so they upload before it draws. One
    /// it can't make a texture of stays none, logged once for the pane.
    fn takeImages(self: *TerminalWidget, renderer: *gl.Renderer, pixels: *std.ArrayList(Pixels)) void {
        defer {
            for (pixels.items) |p| if (p.rgba) |rgba| self.pane.alloc.free(rgba);
            pixels.clearRetainingCapacity();
        }
        for (pixels.items) |p| {
            renderer.putImage(p.generation, p.rgba, p.width, p.height) catch |err| if (!self.image_failed) {
                self.image_failed = true;
                log.line(.{ .pane = self.pane.stats.serial }, "image-upload-failed", "generation={d} width={d} height={d} err={t}", .{ p.generation, p.width, p.height, err });
            };
        }
    }

    /// The program's exit code from the frame last published, once it has
    /// exited.
    pub fn exited(self: *TerminalWidget) ?i32 {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        return if (shared.viewport) |v| v.exited else null;
    }

    /// Find's count from the frame last published: empty with no needle.
    pub fn findWords(self: *TerminalWidget, buf: []u8) []const u8 {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        const v = if (shared.viewport) |*held| held else return "";
        const f = if (v.find) |*held| held else return "";
        return f.words(buf);
    }

    /// The pane's font size, unscaled; its next draw takes the set at it.
    pub fn setFontPixels(self: *TerminalWidget, px: u16) void {
        if (px == self.px) return;
        self.px = px;
        self.resizeFor(.font);
    }

    /// Takes the set for the config at px, for a change of family, style,
    /// size or metric; the next draw builds a painter on it.
    pub fn reloadFonts(self: *TerminalWidget, px: u16) void {
        const fonts = self.fonts.sets.acquirePane(self.cfg.font, px, @floatFromInt(self.scaleFactor())) catch |err| return std.log.warn("pane fonts not reloaded: {s}", .{@errorName(err)});
        if (self.painter) |*p| {
            c.gtk_gl_area_make_current(@ptrCast(self.area));
            p.deinit();
            self.painter = null;
        }
        self.fonts.release();
        self.fonts = fonts;
        self.px = px;
        self.resizeFor(.font);
    }

    /// An act of the window's changes the pane's frame: the next draw's
    /// resize, if its grid changed, names it.
    pub fn resizeFor(self: *TerminalWidget, why: Why) void {
        self.why = why;
        c.gtk_gl_area_queue_render(@ptrCast(self.area));
    }

    pub fn shine(self: *TerminalWidget) void {
        self.shine_from = -1;
        self.shine_ms = 0;
        self.animate();
    }

    fn animate(self: *TerminalWidget) void {
        if (self.tick == 0) self.tick = c.gtk_widget_add_tick_callback(self.area, &onTick, self, null);
    }

    /// A selection step at (x, y), sent in the grid's cell pixels; a drag
    /// past the top or bottom scrolls a row every 50 ms while it stays out.
    fn selectAt(self: *TerminalWidget, step: @FieldType(Select, "step"), clicks: u8, x: f64, y: f64) void {
        const g_at = self.gridAt(x, y) orelse return;
        self.pane.send(.{ .select = .{ .step = step, .clicks = clicks, .x = g_at.at[0], .y = g_at.at[1], .cell_w = self.last_fit.?.cell_w, .cell_h = self.last_fit.?.cell_h } });
        self.drag_at = .{ x, y };
        if (step == .drag and g_at.out and self.edge_source == 0) self.edge_source = c.g_timeout_add(50, &onEdgeTick, self);
    }

    /// (x, y) in the grid's cell pixels, and whether it is past the grid's
    /// top or bottom.
    fn gridAt(self: *const TerminalWidget, x: f64, y: f64) ?struct { at: [2]f64, out: bool } {
        const placed = self.last_fit orelse return null;
        const scale: f64 = @floatFromInt(@max(c.gtk_widget_get_scale_factor(self.area), 1));
        const p = placed.gridPoint(x * scale, y * scale);
        return .{ .at = p, .out = p[1] < 0 or p[1] >= @as(f64, @floatFromInt(@as(u32, placed.grid_rows) * placed.cell_h)) };
    }

    /// The pane header sits above the terminal or over it; the grid is asked
    /// of rex again at the next draw.
    pub fn setHeader(self: *TerminalWidget, above: bool) void {
        if (above == self.header) return;
        self.header = above;
        self.resizeFor(.header);
    }

    pub fn setSizePending(self: *TerminalWidget, pending: bool) void {
        const ended = self.size_pending and !pending;
        self.size_pending = pending;
        const drawn = self.last_fit orelse return;
        if (ended and (drawn.grid_cols != self.grid[0] or drawn.grid_rows != self.grid[1])) c.gtk_gl_area_queue_render(@ptrCast(self.area));
    }

    pub fn grabFocus(self: *TerminalWidget) void {
        _ = c.gtk_widget_grab_focus(self.area);
    }

    fn scaleFactor(self: *const TerminalWidget) u32 {
        return @intCast(@max(c.gtk_widget_get_scale_factor(self.area), 1));
    }

    fn ensurePainter(self: *TerminalWidget) !void {
        if (self.painter != null) return;
        c.gtk_gl_area_make_current(@ptrCast(self.area));
        if (c.gtk_gl_area_get_error(@ptrCast(self.area)) != null) return error.GtkGlContext;
        // The renderer and its textures outlive a font reload; only a new
        // context makes a new one.
        if (self.gl == null) self.gl = try gl.Renderer.init(self.alloc);
        self.painter = try render.Painter(*gl.Renderer).init(self.alloc, &self.gl.?, &self.fonts);
        self.painter.?.ligatures = self.cfg.font.ligatures;
    }

    fn draw(self: *TerminalWidget) !void {
        const start_ns = os.monotonicNs();
        defer {
            self.stats.draws += 1;
            self.stats.draw.since(start_ns, os.monotonicNs());
        }
        try self.ensurePainter();
        const p = &self.painter.?;
        const renderer = &self.gl.?;
        const scale = self.scaleFactor();
        self.fb_w = @as(u32, @intCast(@max(c.gtk_widget_get_width(self.area), 0))) * scale;
        self.fb_h = @as(u32, @intCast(@max(c.gtk_widget_get_height(self.area), 0))) * scale;
        try p.setScale(self.px, @floatFromInt(scale));
        var theme = self.theme.*;
        const sel = self.cfg.selection;
        if (sel.foreground.rgb) |rgb| theme.selection_foreground = .{ .rgb = rgb };
        if (sel.background.rgb) |rgb| theme.selection_background = .{ .rgb = rgb };
        theme.bold_bright = self.cfg.colors.bold_bright.on(theme.isLight());
        p.setTheme(theme);
        const m = p.metrics();
        const win = self.cfg.window;
        const pad: fit.Pad = .{ .x = @as(u32, win.padding_x) * scale, .y = @as(u32, win.padding_y) * scale, .header = self.header, .bottom = win.anchor == .bottom };
        if (self.fb_w > 0 and self.fb_h > 0 and m.cell_w > 0 and m.cell_h > 0) {
            const cells = fit.cellsIn(self.fb_w, self.fb_h, m.cell_w, m.cell_h, pad);
            // rex is told device pixels, as Ghostty reports them.
            const grid: [4]u16 = .{ cells[0], cells[1], @intCast(m.cell_w), @intCast(m.cell_h) };
            if (!std.mem.eql(u16, &grid, &self.grid)) {
                self.grid_why = if (self.grid[0] == 0) .new else self.why orelse .allocation;
                self.grid = grid;
                self.calls.grid(self.calls.ctx, self);
            }
            if (self.why != null) self.calls.settle(self.calls.ctx, self);
            self.why = null;
        }
        const bg = self.theme.background;
        c.glViewport(0, 0, @intCast(self.fb_w), @intCast(self.fb_h));
        c.glClearColor(channel(bg, 16), channel(bg, 8), channel(bg, 0), 1);
        c.glClear(c.GL_COLOR_BUFFER_BIT);
        if (self.fb_w == 0 or self.fb_h == 0) return;
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        self.drawn = shared.generation;
        const v: *const model.Viewport = if (shared.viewport) |*held| held else return;
        self.takeImages(renderer, &shared.pixels);
        const placement = if (self.size_pending)
            fit.pendingPlacement(self.fb_w, self.fb_h, v, m.cell_w, m.cell_h, pad)
        else
            fit.placement(self.fb_w, self.fb_h, v.cols, v.rows, m.cell_w, m.cell_h, scale, .{ .col = v.cursor_x, .row = v.cursor_y }, v.effective_distance == 0, v.cursor_visible, pad);
        const look = cursor_look.look(self.cfg.cursor, v.cursor_request);
        // Copy mode's cursor is the accent's solid block, whatever the program asks.
        const copying = v.copy != null;
        if (copying) {
            const chrome = theme.chromePalette();
            var accented = theme;
            accented.cursor = .{ .rgb = chrome.accent };
            accented.cursor_text = .{ .rgb = chrome.accent_text };
            p.setTheme(accented);
        }
        self.blinkEvery(if (self.focused and !copying) look.blink_ms else null);
        self.placeIm(placement, m, v, scale);
        var preedit_text: [*c]u8 = null;
        var preedit_cursor: c_int = 0;
        c.gtk_im_context_get_preedit_string(self.im, &preedit_text, null, &preedit_cursor);
        defer c.g_free(preedit_text);
        var preedit_buf: [256]pane_paint.Cell = undefined;
        const preedit: ?pane_paint.Preedit = if (preedit_text != null and preedit_text[0] != 0 and v.effective_distance == 0 and !copying)
            pane_paint.preeditCells(std.mem.span(preedit_text), @intCast(@max(preedit_cursor, 0)), v.cursor_x, v.cols, &preedit_buf)
        else
            null;
        const frame_us = c.gdk_frame_clock_get_frame_time(c.gtk_widget_get_frame_clock(self.area).?);
        var step: cursor_look.Step = .stays;
        if (cells_mod.cursorShown(v)) {
            const place: cursor_look.Place = .{ .cols = v.cols, .rows = v.rows, .cell_w = m.cell_w, .cell_h = m.cell_h, .screen = v.screen_mode, .copying = copying, .focused = self.focused };
            step = self.motion.settle(place, .{ v.cursor_x, v.cursor_y }, frame_us, self.cfg.cursor.smooth and self.focused and g.animationsOn());
        }
        self.gliding = self.motion.moving(frame_us);
        if (self.gliding) self.animate();
        const cursor: cells_mod.CursorLook = .{
            .shape = if (copying) .block else look.shape,
            .focused = self.focused,
            .lit = copying or cursor_look.visible(os.monotonicMs(), self.blink_from, look.blink_ms),
            .thickness = self.cfg.cursor.thickness,
            .rounded = self.cfg.cursor.rounded,
            .at = if (self.gliding) self.motion.at(frame_us) else null,
        };
        const drawn = try p.render(v, placement, self.fb_w, self.fb_h, self.px, @floatFromInt(scale), cursor, self.cfg.colors, preedit, self.hover, .{ .rounded = sel.rounded, .shine_ms = self.shine_ms }, pane_paint.paddingExtend(&p.theme, v, win.fill, placement.paddingEdges()));
        self.trail.effect = self.cfg.cursor.shader;
        self.trail.scale = @floatFromInt(scale);
        self.trail.shown = drawn.cursor != null;
        if (drawn.cursor) |at| self.trail.cursor = at;
        const trails = step != .stays and self.trail.shown and self.focused and v.effective_distance == 0 and self.trail.effect != .off and g.animationsOn();
        if (step == .starts and trails) {
            self.trail.start(shared.burst_ns, frame_us);
        } else if (step == .starts or !self.focused or v.effective_distance != 0) {
            self.trail.drop(shared.burst_ns);
        } else if (trails) {
            const cell: [2]f32 = .{ @floatFromInt(m.cell_w), @floatFromInt(m.cell_h) };
            self.trail.follow(self.motion, .{ cell[0] * placement.scale, cell[1] * placement.scale }, shared.burst_ns, frame_us);
        }
        if (self.trail.trail.count > 0) {
            self.trail.redraw();
            self.animate();
        }
        renderer.sweepImages(v.images);
        const tint = pane_paint.headerTint(v, win);
        const refit = if (self.last_fit) |was| was.mode != placement.mode else true;
        const settle = refit or tint != self.tint;
        self.tint = tint;
        self.last_fit = placement;
        if (settle) self.calls.settle(self.calls.ctx, self);
        self.stats.cells = drawn.cells;
        if (shared.generation == self.stats.drawn_gen) return;
        const end_ns = os.monotonicNs();
        if (shared.first_rx_ns != 0) self.stats.bytes_to_drawn.since(shared.first_rx_ns, end_ns);
        if (shared.publish_ns != 0) self.stats.publish_to_drawn.since(shared.publish_ns, start_ns);
        self.stats.drawn_gen = shared.generation;
        self.pane.stats.drew(shared.generation, end_ns);
    }

    fn blinkEvery(self: *TerminalWidget, want: ?u32) void {
        if (std.meta.eql(want, self.blink_every)) return;
        if (self.blink_source != 0) _ = c.g_source_remove(self.blink_source);
        self.blink_source = if (want) |ms| c.g_timeout_add(ms, &onBlink, self) else 0;
        self.blink_every = want;
    }

    fn blinkRestart(self: *TerminalWidget) void {
        self.blink_from = os.monotonicMs();
        self.blinkEvery(null);
        c.gtk_gl_area_queue_render(@ptrCast(self.area));
    }

    fn placeIm(self: *TerminalWidget, placement: fit.Fit, m: render.CellMetrics, v: *const model.Viewport, scale: u32) void {
        const cw = @as(f32, @floatFromInt(m.cell_w)) * placement.scale;
        const ch = @as(f32, @floatFromInt(m.cell_h)) * placement.scale;
        const x = boxes.edge(@floatFromInt(placement.x), cw, v.cursor_x);
        const y = boxes.edge(@floatFromInt(placement.y), ch, v.cursor_y);
        const s: f32 = @floatFromInt(scale);
        var rect: c.GdkRectangle = .{ .x = @intFromFloat(x / s), .y = @intFromFloat(y / s), .width = @intFromFloat(@max(cw / s, 1)), .height = @intFromFloat(@max(ch / s, 1)) };
        c.gtk_im_context_set_cursor_location(self.im, &rect);
        self.cursor_rect = rect;
    }

    /// Whether the input method shows a composition, asked of it.
    fn composing(self: *TerminalWidget) bool {
        var text: [*c]u8 = null;
        c.gtk_im_context_get_preedit_string(self.im, &text, null, null);
        defer c.g_free(text);
        return text != null and text[0] != 0;
    }

    /// Sends the program a focus report when the pane's focus has changed
    /// since the last: `now` is whether it has the keyboard in an active
    /// window.
    fn reportFocus(self: *TerminalWidget, now: bool) void {
        const edge = pointer.focusEdge(self.focus_sent, now) orelse return;
        self.focus_sent = now;
        self.calls.focus(self.calls.ctx, self, edge);
    }

    fn windowActive(self: *TerminalWidget) bool {
        const root = c.gtk_widget_get_root(self.area) orelse return false;
        return c.gtk_window_is_active(@ptrCast(@alignCast(root))) != 0;
    }

    fn cellAt(self: *const TerminalWidget, x: f64, y: f64) ?fit.Cell {
        const placed = self.last_fit orelse return null;
        const scale: f64 = @floatFromInt(@max(c.gtk_widget_get_scale_factor(self.area), 1));
        return placed.cellAt(x * scale, y * scale);
    }

    /// The block's cell under (x, y), and its pixel from the grid's top
    /// left in the engine's cells, from which rex finds the cell: the
    /// owner's while another client sizes the block.
    fn placeAt(self: *TerminalWidget, x: f64, y: f64) ?pointer.Place {
        const placed = self.last_fit orelse return null;
        const scale: f64 = @floatFromInt(@max(c.gtk_widget_get_scale_factor(self.area), 1));
        const cell = placed.cellAt(x * scale, y * scale) orelse return null;
        const engine_cell = engine: {
            const shared = self.pane.shared.lock();
            defer self.pane.shared.unlock();
            break :engine if (shared.viewport) |*v| v.image_cell else [2]u32{ 0, 0 };
        };
        const point = placed.enginePoint(x * scale, y * scale, engine_cell);
        return .{ .x = cell.col, .y = cell.row, .px = @intFromFloat(@floor(point[0])), .py = @intFromFloat(@floor(point[1])) };
    }

    /// Where the pointer is, in the area's own coordinates: a scroll event
    /// carries no position, so the surface is asked where the seat's
    /// pointer is.
    fn pointerPoint(self: *TerminalWidget) ?[2]f64 {
        const native = c.gtk_widget_get_native(self.area) orelse return null;
        const surface = c.gtk_native_get_surface(native) orelse return null;
        const seat = c.gdk_display_get_default_seat(c.gtk_widget_get_display(self.area)) orelse return null;
        const device = c.gdk_seat_get_pointer(seat) orelse return null;
        var sx: f64 = 0;
        var sy: f64 = 0;
        var mask: c.GdkModifierType = 0;
        if (c.gdk_surface_get_device_position(surface, device, &sx, &sy, &mask) == 0) return null;
        var tx: f64 = 0;
        var ty: f64 = 0;
        c.gtk_native_get_surface_transform(native, &tx, &ty);
        return g.pointIn(@ptrCast(@alignCast(native)), .{ sx - tx, sy - ty }, self.area);
    }

    /// The link under (x, y), its URL the caller's to free.
    fn linkAt(self: *TerminalWidget, x: f64, y: f64) ?links.Link {
        const cell = self.cellAt(x, y) orelse return null;
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        const v = if (shared.viewport) |*held| held else return null;
        return links.at(self.alloc, v, cell.col, cell.row) catch null;
    }

    pub fn nameUnderPointer(self: *TerminalWidget, within: *c.GtkWidget) ?[]u8 {
        const point = self.pointerPoint() orelse return null;
        const seen = g.pointIn(self.area, point, within) orelse return null;
        if (c.gtk_widget_pick(within, seen[0], seen[1], c.GTK_PICK_DEFAULT) != self.area) return null;
        const cell = self.cellAt(point[0], point[1]) orelse return null;
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        const v = if (shared.viewport) |*held| held else return null;
        return preview.name(self.alloc, v, cell.col, cell.row) catch null;
    }

    /// While ctrl is held the link under the pointer is underlined and the
    /// pointer is a pointing hand; otherwise neither.
    fn hoverAt(self: *TerminalWidget, at: ?[2]f64, mods: keys.Mods) void {
        var span: ?links.Span = null;
        if (pointer.linkChord(.left, mods)) if (at) |point| if (self.linkAt(point[0], point[1])) |link| {
            span = link.span;
            self.alloc.free(link.url);
        };
        if (std.meta.eql(span, self.hover)) return;
        self.hover = span;
        c.gtk_widget_set_cursor_from_name(self.area, if (span != null) "pointer" else null);
        c.gtk_gl_area_queue_render(@ptrCast(self.area));
    }

    /// The cursor cell's bottom left, as fractions of the widget, for a popover to point at.
    pub fn cursorPart(self: *TerminalWidget) ?[2]f32 {
        const rect = self.cursor_rect orelse return null;
        const w: f32 = @floatFromInt(c.gtk_widget_get_width(self.area));
        const h: f32 = @floatFromInt(c.gtk_widget_get_height(self.area));
        if (w <= 0 or h <= 0) return null;
        return .{ @as(f32, @floatFromInt(rect.x)) / w, @as(f32, @floatFromInt(rect.y + rect.height)) / h };
    }

    pub fn followLive(self: *TerminalWidget) void {
        self.finger = .{};
        self.pane.send(.follow_live);
    }

    /// Types text into the program, as a commit outside any key does.
    pub fn typeText(self: *TerminalWidget, text: []const u8) void {
        _ = self.sendKeys(typing.outside(text));
    }

    /// Copy mode, from the frame last published, while it is on.
    pub fn copyView(self: *TerminalWidget) ?model.CopyView {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        return if (shared.viewport) |*v| v.copy else null;
    }

    /// Whether keys are copy mode's: what the person has asked of the pane,
    /// not the frame last published, which lags the chord.
    fn copyOn(self: *TerminalWidget) bool {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        return shared.copy_on;
    }

    /// A press in copy mode: the keys are copy mode's, whatever the program
    /// or the keymap; none reaches the input method or rex.
    fn copyKey(self: *TerminalWidget, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, event: ?*c.GdkEvent) void {
        var name: [24]u8 = undefined;
        var text: [4]u8 = undefined;
        switch (copy_keys.press(&self.copy_keys, self.keyOf(.press, keyval, keycode, state, event, &name, &text))) {
            .cmd => |cmd| self.pane.send(.{ .copy_op = cmd }),
            .search => |forward| self.calls.search(self.calls.ctx, self, forward),
            .none => {},
        }
    }

    fn modes(self: *TerminalWidget) pointer.Modes {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        return if (shared.viewport) |*v| pointer.Modes.of(v) else .{};
    }

    fn toProgram(self: *TerminalWidget, action: pointer.Kind, button: pointer.Button, buttons: pointer.Buttons, x: f64, y: f64, mods: keys.Mods) void {
        const at = self.placeAt(x, y) orelse return;
        self.calls.pointer(self.calls.ctx, self, .{ .mouse = .{ .action = action, .button = button, .buttons = buttons, .at = at, .mods = mods } });
    }

    pub fn giveLift(self: *TerminalWidget, lift: Lift) void {
        if (self.lifting) |*held| if (held.asked) {
            held.lift = lift;
            return;
        };
        lift.deinit();
    }

    fn endLifting(self: *TerminalWidget) void {
        const held = self.lifting orelse return;
        self.lifting = null;
        if (held.lift) |lift| lift.deinit();
    }

    /// The key event as the keyboard reported it: its own text for a press,
    /// none for a release, which types nothing. The locks are a key's only:
    /// the pointer's mods name none.
    fn keyOf(self: *TerminalWidget, action: keys.Action, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, event: ?*c.GdkEvent, name: *[24]u8, text: *[4]u8) keys.KeyEvent {
        var mods = modsOf(state);
        mods.caps_lock = state & c.GDK_LOCK_MASK != 0;
        if (event) |e| if (c.gdk_event_get_device(e)) |device| {
            mods.num_lock = c.gdk_device_get_num_lock_state(device) != 0;
        };
        mods = mods.sided(&self.pressed);
        var consumed: keys.Mods = .{};
        if (event) |e| {
            const used = c.gdk_key_event_get_consumed_modifiers(e);
            consumed = modsOf(used);
            consumed.caps_lock = used & c.GDK_LOCK_MASK != 0;
        }
        var text_len: usize = 0;
        const cp = c.gdk_keyval_to_unicode(keyval);
        if (action != .release and !mods.ctrl and !mods.alt and !mods.super and cp >= 0x20 and cp != 0x7f and cp <= 0x10ffff)
            text_len = std.unicode.utf8Encode(@intCast(cp), text) catch 0;
        return .{
            .key = keys.nameOfEvdev(keycode -| 8, name),
            .mods = mods,
            .consumed = consumed.within(mods),
            .text = text[0..text_len],
            .unshifted_codepoint = self.unshifted(keycode),
            .action = action,
        };
    }

    fn sendKeys(self: *TerminalWidget, chunks: typing.Chunks) bool {
        var it = chunks;
        var sent = false;
        while (it.next()) |event| {
            self.calls.key(self.calls.ctx, self, event);
            sent = true;
        }
        if (sent) self.blinkRestart();
        return sent;
    }

    fn unshifted(self: *TerminalWidget, keycode: c.guint) u21 {
        var map_keys: [*c]c.GdkKeymapKey = null;
        var keyvals: [*c]c.guint = null;
        var count: c_int = 0;
        if (c.gdk_display_map_keycode(c.gtk_widget_get_display(self.area), keycode, &map_keys, &keyvals, &count) == 0) return 0;
        defer c.g_free(@ptrCast(map_keys));
        defer c.g_free(@ptrCast(keyvals));
        if (count <= 0) return 0;
        for (map_keys[0..@intCast(count)], keyvals[0..@intCast(count)]) |mk, value| if (mk.level == 0) {
            const cp = c.gdk_keyval_to_unicode(value);
            return if (cp > 0 and cp <= 0x10ffff) @intCast(cp) else 0;
        };
        return 0;
    }
};

pub fn modsOf(state: c.GdkModifierType) keys.Mods {
    return .{
        .shift = state & c.GDK_SHIFT_MASK != 0,
        .ctrl = state & c.GDK_CONTROL_MASK != 0,
        .alt = state & c.GDK_ALT_MASK != 0,
        .super = state & c.GDK_SUPER_MASK != 0,
    };
}

fn buttonsOf(state: c.GdkModifierType) pointer.Buttons {
    return .{
        .left = state & c.GDK_BUTTON1_MASK != 0,
        .middle = state & c.GDK_BUTTON2_MASK != 0,
        .right = state & c.GDK_BUTTON3_MASK != 0,
    };
}

fn onBlink(data: ?*anyopaque) callconv(.c) c.gboolean {
    c.gtk_gl_area_queue_render(@ptrCast(from(data).area));
    return 1;
}

fn channel(rgb: u24, shift: u5) f32 {
    return @as(f32, @floatFromInt((rgb >> shift) & 0xff)) / 255;
}

fn from(data: ?*anyopaque) *TerminalWidget {
    return @ptrCast(@alignCast(data));
}

fn onAccept(_: *c.GtkDropTarget, drop: *c.GdkDrop, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    if (c.gdk_drop_get_actions(drop) & c.GDK_ACTION_COPY == 0) return 0;
    var value = std.mem.zeroes(c.GValue);
    _ = c.g_value_init(&value, c.g_bytes_get_type());
    defer c.g_value_unset(&value);
    if (c.gdk_drop_get_drag(drop)) |drag| if (c.gdk_content_provider_get_value(c.gdk_drag_get_content(drag), &value, null) != 0) {
        return @intFromBool(self.calls.takes(self.calls.ctx, self, g.bytesOf(&value)));
    };
    const offered = c.gdk_content_formats_union_deserialize_gtypes(c.gdk_content_formats_ref(c.gdk_drop_get_formats(drop))).?;
    defer c.gdk_content_formats_unref(offered);
    const files = c.gdk_content_formats_contain_gtype(offered, c.gdk_file_list_get_type()) != 0;
    return @intFromBool(files and self.calls.takes(self.calls.ctx, self, null));
}

fn onDrop(_: *c.GtkDropTarget, value: *const c.GValue, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    self.calls.dropped(self.calls.ctx, self, value);
    return 1;
}

fn onLiftPrepare(_: *c.GtkDragSource, _: f64, _: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
    const self = from(data);
    const held = if (self.lifting) |*held| held else return null;
    if (held.lift) |lift| return g.ref(lift.content);
    if (held.asked) return null;
    held.asked = true;
    self.calls.lift(self.calls.ctx, self, held.at);
    return null;
}

fn onLiftBegin(_: *c.GtkDragSource, drag: *c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const held = self.lifting orelse return;
    self.calls.pointer(self.calls.ctx, self, .{ .mouse = .{ .action = .release, .button = .left, .buttons = .{}, .at = held.at, .mods = .{} } });
    self.latched = null;
    c.gdk_drag_set_hotspot(drag, -4, -6);
    c.gtk_drag_icon_set_child(@ptrCast(c.gtk_drag_icon_get_for_drag(drag)), held.lift.?.picture);
    self.endLifting();
}

fn onRealize(_: *c.GtkGLArea, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    self.ensurePainter() catch |err| {
        log.line(.{ .pane = self.pane.stats.serial }, "gl-failed", "err={t}", .{err});
        const failure = c.g_error_new_literal(c.g_quark_from_static_string("nom"), 1, @errorName(err));
        c.gtk_gl_area_set_error(@ptrCast(self.area), failure);
        c.g_error_free(failure);
        return;
    };
    if (!gl_names.read) gl_names.take();
}

fn onUnrealize(area: *c.GtkGLArea, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    c.gtk_gl_area_make_current(area);
    if (self.painter) |*p| p.deinit();
    self.painter = null;
    if (self.gl) |*r| r.deinit();
    self.gl = null;
}

fn onRender(_: *c.GtkGLArea, _: *c.GdkGLContext, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const old = watch.main.mark.label(.draw, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    self.draw() catch |err| {
        std.log.warn("pane draw failed: {s}", .{@errorName(err)});
        return 0;
    };
    return 1;
}

/// Text the input method commits: with the key it is filtering, or on its
/// own, as unidentified keys.
fn onCommit(_: *c.GtkIMContext, text: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    if (self.filtering) {
        self.committed.appendSlice(self.alloc, std.mem.span(text)) catch {};
        return;
    }
    _ = self.sendKeys(typing.outside(std.mem.span(text)));
}

fn onPreeditChanged(_: *c.GtkIMContext, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    c.gtk_gl_area_queue_render(@ptrCast(self.area));
}

/// A press goes to rex as client.key, with the text the input method
/// committed for it, composing while it composes, or not at all.
fn onKeyPressed(controller: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const event = c.gtk_event_controller_get_current_event(@ptrCast(controller));
    if (self.copyOn()) {
        self.copyKey(keyval, keycode, state, event);
        return 1;
    }
    self.copy_keys = .{};
    const evdev = keycode -| 8;
    const known = evdev < keys.Held.bit_length;
    const held = known and self.pressed.isSet(evdev);
    self.committed.clearRetainingCapacity();
    self.filtering = true;
    const filtered = event != null and c.gtk_im_context_filter_keypress(self.im, event) != 0;
    self.filtering = false;
    var name: [24]u8 = undefined;
    var text: [4]u8 = undefined;
    const key = self.keyOf(if (held) .repeat else .press, keyval, keycode, state, event, &name, &text);
    const send = typing.resolve(filtered, self.committed.items, filtered and self.composing());
    if (self.sendKeys(typing.events(send, key)) and known) self.pressed.set(evdev);
    return 1;
}

fn onKeyReleased(controller: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const event = c.gtk_event_controller_get_current_event(@ptrCast(controller));
    if (event != null) _ = c.gtk_im_context_filter_keypress(self.im, event);
    const evdev = keycode -| 8;
    if (evdev >= keys.Held.bit_length or !self.pressed.isSet(evdev)) return;
    self.pressed.unset(evdev);
    var name: [24]u8 = undefined;
    var text: [4]u8 = undefined;
    self.calls.key(self.calls.ctx, self, self.keyOf(.release, keyval, keycode, state, event, &name, &text));
}

/// The pane takes the keyboard, or its window turns active while it has
/// it; GTK says so here even in an inactive window.
fn onFocusIn(_: *c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    self.focused = true;
    self.trail.crossing.enter(&self.trail);
    self.blinkRestart();
    c.gtk_im_context_focus_in(self.im);
    self.reportFocus(self.windowActive());
    c.gtk_gl_area_queue_render(@ptrCast(self.area));
}

fn onFocusOut(_: *c.GtkEventControllerFocus, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    self.focused = false;
    self.pressed = .empty;
    self.blinkEvery(null);
    c.gtk_im_context_focus_out(self.im);
    self.reportFocus(false);
    c.gtk_gl_area_queue_render(@ptrCast(self.area));
}

const Press = struct { button: pointer.Button, state: c.GdkModifierType, clicks: c.gint, at_ms: u32, x: f64, y: f64, pointer_at: [2]f64 };

fn pointerAt(ctl: *c.GtkEventController) [2]f64 {
    var at: [2]f64 = .{ 0, 0 };
    _ = c.gdk_event_get_position(c.gtk_event_controller_get_current_event(ctl), &at[0], &at[1]);
    return at;
}

fn sincePress(self: *const TerminalWidget, ctl: *c.GtkEventController, x: f64, y: f64) [2]f64 {
    const pressed = self.last_press;
    const still = self.latched != null and std.meta.eql(pressed.pointer_at, pointerAt(ctl));
    return if (still) .{ pressed.x, pressed.y } else .{ x, y };
}

fn onPress(gesture: *c.GtkGestureClick, n_press: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const button = pointer.buttonOf(c.gtk_gesture_single_get_current_button(@ptrCast(gesture)));
    const state = c.gtk_event_controller_get_current_event_state(@ptrCast(gesture));
    press(self, .{ .button = button, .state = state, .clicks = n_press, .at_ms = c.gtk_event_controller_get_current_event_time(@ptrCast(gesture)), .x = x, .y = y, .pointer_at = pointerAt(@ptrCast(gesture)) }, self.movable);
}

fn press(self: *TerminalWidget, p: Press, movable: bool) void {
    const mods = modsOf(p.state);
    // The link is found at the press, not taken from the hover.
    const link: ?links.Link = if (pointer.linkChord(p.button, mods)) self.linkAt(p.x, p.y) else null;
    defer if (link) |held| self.alloc.free(held.url);
    const route = pointer.route(self.modes(), .{ .kind = .press, .button = p.button, .mods = mods, .over_link = link != null, .movable = movable }, self.latched);
    self.latched = route;
    self.last_press = p;
    self.endLifting();
    if (route == .carry) return;
    _ = c.gtk_widget_grab_focus(self.area);
    self.calls.pressed(self.calls.ctx, self);
    if (route == .program and p.button == .left) if (self.placeAt(p.x, p.y)) |at| {
        const click: pointer.Click = .{ .at_ms = p.at_ms, .row = at.y };
        if (!click.follows(self.last_click)) self.lifting = .{ .at = at };
        self.last_click = click;
    };
    switch (route) {
        .program => self.toProgram(.press, p.button, buttonsOf(p.state).after(p.button, .press), p.x, p.y, mods),
        .select => self.selectAt(.press, @intCast(std.math.clamp(p.clicks, 1, 3)), p.x, p.y),
        .paste_primary => self.calls.pointer(self.calls.ctx, self, .paste_primary),
        .link => self.calls.link(self.calls.ctx, self, link.?.url),
        .arrows, .scroll, .carry, .none => {},
    }
}

fn onCancel(_: *c.GtkGesture, _: ?*c.GdkEventSequence, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    if (self.latched == .carry) self.latched = null;
}

fn onRelease(gesture: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const button = pointer.buttonOf(c.gtk_gesture_single_get_current_button(@ptrCast(gesture)));
    const state = c.gtk_event_controller_get_current_event_state(@ptrCast(gesture));
    if (self.latched == .carry) press(self, self.last_press, false);
    const at = sincePress(self, @ptrCast(gesture), x, y);
    const latched = self.latched;
    self.latched = null;
    self.endLifting();
    switch (pointer.route(self.modes(), .{ .kind = .release, .button = button, .mods = modsOf(state) }, latched)) {
        .program => self.toProgram(.release, button, buttonsOf(state).after(button, .release), at[0], at[1], modsOf(state)),
        // The selection goes to PRIMARY, and to the clipboard too with
        // copy-on-select.
        .select => {
            self.selectAt(.release, 1, at[0], at[1]);
            self.pane.send(.{ .copy = .{ .primary = true, .clipboard = self.cfg.selection.copy_on_select } });
        },
        else => {},
    }
}

fn onMotion(controller: *c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const state = c.gtk_event_controller_get_current_event_state(@ptrCast(controller));
    const buttons = buttonsOf(state);
    const event: pointer.Event = .{ .kind = .motion, .held = @as(u3, @bitCast(buttons)) != 0, .mods = modsOf(state) };
    self.hoverAt(.{ x, y }, event.mods);
    const at = sincePress(self, @ptrCast(controller), x, y);
    switch (pointer.route(self.modes(), event, self.latched)) {
        .program => self.toProgram(.motion, .unknown, buttons, at[0], at[1], event.mods),
        .select => self.selectAt(.drag, 1, at[0], at[1]),
        else => {},
    }
}

/// While a selecting drag stays past the top or bottom edge, the gesture
/// scrolls a row and extends to the row under the pointer.
fn onEdgeTick(data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const out = if (self.gridAt(self.drag_at[0], self.drag_at[1])) |g_at| g_at.out else false;
    if (self.latched != .select or !out) {
        self.edge_source = 0;
        return 0;
    }
    self.selectAt(.tick, 1, self.drag_at[0], self.drag_at[1]);
    return 1;
}

fn onTick(_: [*c]c.GtkWidget, clock: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const now = c.gdk_frame_clock_get_frame_time(clock.?);
    if (self.shine_ms != null or self.gliding) c.gtk_gl_area_queue_render(@ptrCast(self.area));
    if (self.shine_ms != null) {
        if (self.shine_from < 0) self.shine_from = now;
        const ms: u64 = @intCast(@divTrunc(now - self.shine_from, std.time.us_per_ms));
        self.shine_ms = if (ms < shine.ms) @intCast(ms) else null;
    }
    const trailing = self.trail.tick(now);
    if (self.shine_ms != null or self.motion.moving(now) or trailing) return 1;
    self.tick = 0;
    return 0;
}

/// Ctrl going down or up with the pointer still: the hover follows it.
fn onModifiers(_: *c.GtkEventControllerKey, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const inside = c.gtk_event_controller_motion_contains_pointer(@ptrCast(self.controllers[3])) != 0;
    self.hoverAt(if (inside) self.pointerPoint() else null, modsOf(state));
    return 0;
}

fn onLeave(_: *c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
    from(data).hoverAt(null, .{});
}

fn onScrollEnd(_: *c.GtkEventControllerScroll, data: ?*anyopaque) callconv(.c) void {
    from(data).finger = .{};
}

fn onScroll(controller: *c.GtkEventControllerScroll, _: f64, dy: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
    const self = from(data);
    const old = watch.main.mark.label(.input, self.pane.stats.serial);
    defer watch.main.mark.back(old);
    const mods = modsOf(c.gtk_event_controller_get_current_event_state(@ptrCast(controller)));
    const to = pointer.route(self.modes(), .{ .kind = .wheel, .mods = mods }, self.latched);
    const lines = if (c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_SURFACE)
        self.finger.add(dy, self.last_fit orelse return 1, self.scaleFactor(), to)
    else
        self.lines.add(dy * pointer.lines_per_detent);
    if (lines == 0) return 1;
    const down = lines > 0;
    switch (to) {
        .program => {
            const point = self.pointerPoint() orelse return 1;
            const at = self.placeAt(point[0], point[1]) orelse return 1;
            for (0..@abs(lines)) |_| self.calls.pointer(self.calls.ctx, self, .{ .wheel = .{ .down = down, .at = at, .mods = mods } });
        },
        .arrows => for (0..@abs(lines)) |_| self.calls.pointer(self.calls.ctx, self, .{ .key = pointer.arrow(down) }),
        else => self.pane.send(.{ .scroll = lines }),
    }
    return 1;
}
