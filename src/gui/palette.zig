//! The command palette's widgets: a chip, a text entry, Go to Anything's segment bar, a list in groups, under host and session headings or a box's row, a footer, the shortcut recorder, Go to Directory's folder list, a waiting login's text and links, ssh's question and its masked field, locked while its answer signs in, and the person's answer with what it means, given when the box opens and gone when it closes or another replaces it.
//! Building block: The palette.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const ranking = @import("../desk/palette.zig");
const prompts = @import("../desk/prompts.zig");
const hosts = @import("../desk/hosts.zig");
const shortcuts = @import("../desk/shortcuts.zig");
const actions = @import("../desk/actions.zig");
const rows = @import("../desk/rows.zig");
const store_mod = @import("../desk/store.zig");
const api = @import("../rex/api.zig");
const modifiers = @import("modifiers.zig");
const config = @import("../desk/config.zig");
const style = @import("style.zig");

pub const Item = ranking.Item;

pub const Answer = union(enum) {
    dismissed,
    /// The index of the picked row in the list the palette opened with.
    chosen: usize,
    typed: []const u8,
    secret: []const u8,
    cancelled,
    replaced,
    /// A multiple pick confirmed with Ctrl+Return: each row's tick.
    ticked: []const bool,
    /// Backspace in the empty field of a list the commands opened.
    back,
    /// New Session on a heading's host: an item under that heading.
    add: usize,
    /// Ctrl+Return on a command of the root list: change its keybinding.
    keybinding: usize,
    /// The recorder's key as rex spells it; empty clears the shortcut.
    recorded: []const u8,
    /// Go to Directory's Right or Tab on a folder: the item to go into.
    enter: usize,
    /// Go to Directory's Return with no folder to pick: the folder shown.
    here,
};

pub const Calls = struct {
    ctx: *anyopaque,
    closed: *const fn (ctx: *anyopaque, asked: Asking, picks: []const Pick, answer: Answer) void,
};

pub const Asking = union(enum) {
    rows,
    actions,
    session: ?store_mod.HostHandle,
    move_to_tab: store_mod.Target,
    rename_session: struct { host: store_mod.HostHandle, session: api.SessionId },
    rename_tab: struct { host: store_mod.HostHandle, session: api.SessionId, window: api.WindowId },
    rename_pane: store_mod.Target,
    forward_port: struct { host: store_mod.HostHandle, session: api.SessionId },
    host_pick: actions.Action,
    add_host,
    prompt,
    shortcuts,
    record: shortcuts.Row,
    theme: bool,
    directory,
    host_login: store_mod.HostHandle,
    host_question: HostQuestion,
    setting: usize,
};

pub const HostQuestion = struct { host: store_mod.HostHandle, serial: ?u32 };

pub const Pick = union(enum) {
    desk: rows.Pick,
    close_forward: store_mod.Target,
    shortcut: shortcuts.Row,
};

pub const Opts = struct {
    /// The field's text at the start, selected or with the caret at its end.
    value: []const u8 = "",
    select: bool = false,
    placeholder: []const u8 = "",
    /// The commands, tabs and sessions: group headings and the footer.
    root: bool = false,
    back: bool = false,
    /// A host's prompt: it stays when the keyboard goes elsewhere.
    sticky: bool = false,
    box: prompts.Box = .plain,
    multiple: bool = false,
    ticked: []const bool = &.{},
    /// A multiple pick's footer label.
    confirm: []const u8 = "",
    allow_other: bool = false,
    /// While the query matches none of the first `counted` items, a last
    /// row reads `‹create› “‹query›”` and answers the query as typed.
    create: []const u8 = "",
    counted: usize = 0,
    segments: []const [:0]const u8 = &.{},
    segment: u2 = 0,
    /// Rows under their item's `head`, ranked as a segment's: Change
    /// Shortcut's categories, Change Session's hosts.
    headed: bool = false,
    /// The shortcut recorder: the field takes no text, each press is judged
    /// by shortcuts.judge, and `note` says what the action has now.
    record: bool = false,
    note: []const u8 = "",
    /// Go to Directory's folders: Right and Tab answer `enter`, Return on
    /// no folder answers `here`, and while none is listed a row says `hint`,
    /// or that none matches the query.
    folders: bool = false,
    hint: []const u8 = "",
    pick_only: bool = false,
    cancels: bool = false,
    signing_in: bool = false,
    settles: bool = false,
    theirs: bool = false,
};

pub const Palette = struct {
    alloc: std.mem.Allocator,
    calls: Calls,
    root: *c.GtkWidget,
    head: *c.GtkWidget,
    chip: *c.GtkWidget,
    heading: *c.GtkWidget,
    entry: *c.GtkWidget,
    spinner: *c.GtkWidget,
    scroller: *c.GtkWidget,
    scroll: *c.GtkAdjustment,
    list: *c.GtkWidget,
    footer: *c.GtkWidget,
    /// Go to Anything's segment bar.
    bar: *c.GtkWidget,
    /// The recorder's line under the field.
    note: *c.GtkWidget,
    note_scroller: *c.GtkWidget,
    arena: std.heap.ArenaAllocator,
    asking: Asking = .rows,
    picks: []const Pick = &.{},
    items: []Item = &.{},
    shown: []usize = &.{},
    /// Rows in the list: the shown items, then a box's, allow_other's or
    /// create's row.
    rows: usize = 0,
    /// The row after the items answers the typed text.
    other: bool = false,
    asks_text: bool = false,
    open: bool = false,
    answering: bool = false,
    opts: Opts = .{},
    ticks: []bool = &.{},
    settling: c.guint = 0,
    /// The window's config: Ctrl+J and Ctrl+K move the highlight as its keyboard.vim_motions says.
    cfg: *const config.Config,
    look: *const style.Style,

    pub fn init(self: *Palette, alloc: std.mem.Allocator, cfg: *const config.Config, look: *const style.Style, calls: Calls) void {
        self.* = .{
            .alloc = alloc,
            .calls = calls,
            .cfg = cfg,
            .look = look,
            .root = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 6).?,
            .head = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?,
            .chip = c.gtk_label_new("").?,
            .heading = c.gtk_label_new("").?,
            .entry = c.gtk_entry_new().?,
            .spinner = c.adw_spinner_new().?,
            .scroller = c.gtk_scrolled_window_new().?,
            .scroll = undefined,
            .list = c.gtk_list_box_new().?,
            .footer = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8).?,
            .bar = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 4).?,
            .note = c.gtk_label_new("").?,
            .note_scroller = c.gtk_scrolled_window_new().?,
            .arena = .init(alloc),
        };
        c.gtk_widget_add_css_class(self.root, "nom-palette");
        c.gtk_widget_set_halign(self.root, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_margin_top(self.root, 52);
        c.gtk_widget_set_size_request(self.root, 520, -1);
        c.gtk_widget_set_visible(self.root, 0);
        c.gtk_widget_add_css_class(self.chip, "nom-palette-chip");
        c.gtk_widget_set_valign(self.chip, c.GTK_ALIGN_CENTER);
        c.gtk_box_append(@ptrCast(self.head), self.chip);
        c.gtk_widget_add_css_class(self.heading, "heading");
        c.gtk_widget_set_margin_start(self.heading, 9);
        c.gtk_box_append(@ptrCast(self.head), self.heading);
        c.gtk_widget_set_hexpand(self.entry, 1);
        c.gtk_entry_set_icon_activatable(@ptrCast(self.entry), c.GTK_ENTRY_ICON_PRIMARY, 0);
        c.gtk_box_append(@ptrCast(self.head), self.entry);
        const field = c.gtk_overlay_new().?;
        c.gtk_overlay_set_child(@ptrCast(field), self.head);
        c.gtk_widget_add_css_class(self.spinner, "nom-palette-spinner");
        c.gtk_widget_set_halign(self.spinner, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(self.spinner, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_margin_end(self.spinner, 9);
        c.gtk_overlay_add_overlay(@ptrCast(field), self.spinner);
        c.gtk_box_append(@ptrCast(self.root), field);
        c.gtk_box_append(@ptrCast(self.root), self.bar);
        c.gtk_widget_add_css_class(self.note, "nom-palette-detail");
        c.gtk_widget_set_margin_top(self.note, 6);
        c.gtk_widget_set_margin_bottom(self.note, 6);
        c.gtk_widget_set_margin_start(self.note, 8);
        c.gtk_widget_set_margin_end(self.note, 8);
        wrapAnywhere(self.note);
        c.gtk_scrolled_window_set_child(@ptrCast(self.note_scroller), self.note);
        c.gtk_widget_add_css_class(self.note_scroller, "nom-palette-note");
        fitHeight(self.note_scroller, 200);
        c.gtk_box_append(@ptrCast(self.root), self.note_scroller);
        g.connect(self.entry, "changed", g.bind(Palette, Palette.onChanged), self);
        g.connect(self.entry, "activate", g.bind(Palette, Palette.onActivate), self);
        const keys = c.gtk_event_controller_key_new().?;
        c.gtk_event_controller_set_propagation_phase(keys, c.GTK_PHASE_CAPTURE);
        g.connect(keys, "key-pressed", &onKey, self);
        c.gtk_widget_add_controller(self.head, keys);
        const focus = c.gtk_event_controller_focus_new().?;
        g.connect(focus, "leave", g.bind(Palette, Palette.onLeave), self);
        c.gtk_widget_add_controller(self.head, focus);
        self.scroll = c.gtk_scrolled_window_get_vadjustment(@ptrCast(self.scroller)).?;
        fitHeight(self.scroller, 360);
        const whole_rows = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_layout_manager(whole_rows, c.gtk_custom_layout_new(&heightForWidth, &measureRows, &allocateRows));
        c.gtk_box_append(@ptrCast(whole_rows), self.scroller);
        c.gtk_widget_set_can_focus(self.list, 0);
        g.connect(self.list, "row-activated", &onRowActivated, self);
        c.gtk_scrolled_window_set_child(@ptrCast(self.scroller), self.list);
        c.gtk_box_append(@ptrCast(self.root), whole_rows);
        c.gtk_widget_add_css_class(self.footer, "nom-palette-footer");
        inline for (.{ "nom-palette-confirm", "nom-palette-count", "nom-palette-key", "nom-palette-count", "nom-palette-key" }) |class| {
            const l = c.gtk_label_new("").?;
            c.gtk_widget_add_css_class(l, class);
            c.gtk_box_append(@ptrCast(self.footer), l);
        }
        c.gtk_widget_set_hexpand(c.gtk_widget_get_first_child(self.footer), 1);
        c.gtk_label_set_xalign(@ptrCast(c.gtk_widget_get_first_child(self.footer)), 0);
        c.gtk_box_append(@ptrCast(self.root), self.footer);
    }

    fn fitHeight(scroller: *c.GtkWidget, max: c_int) void {
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(scroller), max);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(scroller), 1);
    }

    fn heightForWidth(_: [*c]c.GtkWidget) callconv(.c) c.GtkSizeRequestMode {
        return c.GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH;
    }

    fn measureRows(whole_rows: [*c]c.GtkWidget, orientation: c.GtkOrientation, for_size: c_int, least: [*c]c_int, natural: [*c]c_int, _: [*c]c_int, _: [*c]c_int) callconv(.c) void {
        const scroller = c.gtk_widget_get_first_child(whole_rows).?;
        c.gtk_widget_measure(scroller, orientation, for_size, least, natural, null, null);
        if (orientation == c.GTK_ORIENTATION_VERTICAL) natural.* = rowsWithin(scroller, for_size, c.gtk_scrolled_window_get_max_content_height(@ptrCast(scroller)));
        least.* = @min(least.*, natural.*);
    }

    fn allocateRows(whole_rows: [*c]c.GtkWidget, width: c_int, tall: c_int, baseline: c_int) callconv(.c) void {
        const scroller = c.gtk_widget_get_first_child(whole_rows).?;
        c.gtk_widget_allocate(scroller, width, rowsWithin(scroller, width, tall), baseline, null);
    }

    fn rowsWithin(scroller: *c.GtkWidget, width: c_int, room: c_int) c_int {
        const list = c.gtk_viewport_get_child(@ptrCast(c.gtk_scrolled_window_get_child(@ptrCast(scroller)))).?;
        var bottom: c_int = 0;
        var whole: c_int = 0;
        var at: c_int = 0;
        while (c.gtk_list_box_get_row_at_index(@ptrCast(list), at)) |row| : (at += 1) {
            for ([_]?*c.GtkWidget{ c.gtk_list_box_row_get_header(row), @ptrCast(row) }) |part| {
                var tall: c_int = 0;
                c.gtk_widget_measure(part orelse continue, c.GTK_ORIENTATION_VERTICAL, width, &tall, null, null, null);
                bottom += tall;
            }
            if (bottom > room) break;
            whole = bottom;
        }
        return if (whole == 0) @min(bottom, room) else whole;
    }

    fn wrapAnywhere(text: *c.GtkWidget) void {
        c.gtk_label_set_ellipsize(@ptrCast(text), c.PANGO_ELLIPSIZE_NONE);
        c.gtk_label_set_wrap(@ptrCast(text), 1);
        c.gtk_label_set_wrap_mode(@ptrCast(text), c.PANGO_WRAP_WORD_CHAR);
        const attributes = c.pango_attr_list_new().?;
        defer c.pango_attr_list_unref(attributes);
        c.pango_attr_list_insert(attributes, c.pango_attr_insert_hyphens_new(0));
        c.gtk_label_set_attributes(@ptrCast(text), attributes);
    }

    pub fn openList(self: *Palette, asking: Asking, chip: []const u8, items: []const Item, picks: []const Pick, opts: Opts) void {
        if (self.open) self.calls.closed(self.calls.ctx, self.asking, self.picks, .replaced);
        self.empty();
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        self.asking = asking;
        const held: []Pick = a.dupe(Pick, picks) catch &.{};
        for (held) |*p| if (p.* == .desk and p.desk == .server) {
            p.desk.server = a.dupe(u8, p.desk.server) catch "";
        };
        self.picks = held;
        const owned = a.alloc(Item, items.len) catch return;
        for (items, owned) |it, *o| o.* = .{
            .title = a.dupe(u8, it.title) catch "",
            .words = a.dupe(u8, it.words) catch "",
            .detail = a.dupe(u8, it.detail) catch "",
            .chord = a.dupe(u8, it.chord) catch "",
            .icon = a.dupeSentinel(u8, it.icon, 0) catch "",
            .dim = a.dupe(u8, it.dim) catch "",
            .head = a.dupe(u8, it.head) catch "",
            .head_icon = a.dupeSentinel(u8, it.head_icon, 0) catch "",
            .sub = a.dupe(u8, it.sub) catch "",
            .group = it.group,
            .opens = it.opens,
            .dot = it.dot,
            .segment = it.segment,
            .adds = it.adds,
            .setting = it.setting,
        };
        self.items = owned;
        self.asks_text = false;
        self.ticks = a.alloc(bool, items.len) catch &.{};
        for (self.ticks, 0..) |*t, i| t.* = i < opts.ticked.len and opts.ticked[i];
        self.show(chip, opts);
    }

    pub fn openText(self: *Palette, asking: Asking, chip: []const u8, opts: Opts) void {
        if (self.open) self.calls.closed(self.calls.ctx, self.asking, self.picks, .replaced);
        self.empty();
        _ = self.arena.reset(.retain_capacity);
        self.asking = asking;
        self.picks = &.{};
        self.items = &.{};
        self.ticks = &.{};
        self.asks_text = true;
        self.show(chip, opts);
    }

    fn show(self: *Palette, chip: []const u8, opts: Opts) void {
        const a = self.arena.allocator();
        self.opts = opts;
        self.opts.value = a.dupe(u8, opts.value) catch "";
        self.settle();
        if (opts.settles) self.awaitSettling();
        self.opts.confirm = a.dupe(u8, opts.confirm) catch "";
        self.opts.create = a.dupe(u8, opts.create) catch "";
        self.opts.hint = a.dupe(u8, opts.hint) catch "";
        if (opts.ticked.len > 0) self.opts.ticked = self.ticks;
        switch (opts.box) {
            .plain => {},
            .input => |confirm| self.opts.box = .{ .input = a.dupe(u8, confirm) catch "" },
            .rename => |r| self.opts.box = .{ .rename = .{ .title = a.dupe(u8, r.title) catch "", .named = r.named } },
            .address, .secret, .port, .setting => {},
        }
        const named = if (std.mem.endsWith(u8, chip, "\u{2026}")) chip[0 .. chip.len - "\u{2026}".len] else chip;
        c.gtk_label_set_text(@ptrCast(self.chip), (a.dupeSentinel(u8, named, 0) catch return).ptr);
        c.gtk_widget_set_visible(self.chip, @intFromBool(named.len > 0));
        const ph = a.dupeSentinel(u8, opts.placeholder, 0) catch "";
        c.gtk_entry_set_placeholder_text(@ptrCast(self.entry), if (ph.len > 0) ph.ptr else null);
        while (c.gtk_widget_get_first_child(self.bar)) |b| c.gtk_box_remove(@ptrCast(self.bar), b);
        for (opts.segments) |name| {
            const b = c.gtk_button_new_with_label(name.ptr).?;
            c.gtk_widget_add_css_class(b, "flat");
            c.gtk_widget_set_focus_on_click(b, 0);
            g.connect(b, "clicked", &onSegment, self);
            c.gtk_box_append(@ptrCast(self.bar), b);
        }
        c.gtk_widget_set_visible(self.bar, @intFromBool(opts.segments.len > 0));
        c.gtk_label_set_text(@ptrCast(self.note), z(a, opts.note));
        c.gtk_label_set_xalign(@ptrCast(self.note), if (opts.record) 0.5 else 0);
        c.gtk_widget_set_visible(self.note_scroller, @intFromBool(opts.record or opts.note.len > 0));
        c.gtk_entry_set_icon_from_icon_name(@ptrCast(self.entry), c.GTK_ENTRY_ICON_PRIMARY, if (self.asks_text) null else "system-search-symbolic");
        c.gtk_widget_set_visible(c.gtk_widget_get_parent(self.scroller), @intFromBool(!opts.record and !(opts.pick_only and self.items.len == 0)));
        g.setClass(self.root, "nom-signing-in", opts.signing_in);
        c.gtk_widget_set_visible(self.spinner, @intFromBool(opts.signing_in));
        c.gtk_editable_set_editable(@ptrCast(self.entry), @intFromBool(!opts.signing_in));
        self.open = true;
        self.replaceBuffer();
        c.gtk_editable_set_text(@ptrCast(self.entry), (a.dupeSentinel(u8, opts.value, 0) catch return).ptr);
        if (!self.answering and c.gtk_widget_get_visible(self.root) == 0) style.fadeIn(self.root, true);
        c.gtk_widget_set_visible(self.root, 1);
        self.takeKeys(z(a, opts.placeholder));
        if (opts.select) c.gtk_editable_select_region(@ptrCast(self.entry), 0, -1) else c.gtk_editable_set_position(@ptrCast(self.entry), -1);
        self.filter();
    }

    fn awaitSettling(self: *Palette) void {
        var double_click_ms: c_int = 0;
        c.g_object_get(@ptrCast(c.gtk_settings_get_default()), "gtk-double-click-time", &double_click_ms, @as(?*anyopaque, null));
        c.gtk_widget_set_can_target(self.scroller, 0);
        self.settling = c.g_timeout_add(@intCast(double_click_ms), &settled, self);
    }

    fn settled(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Palette = @ptrCast(@alignCast(data));
        self.settling = 0;
        self.settle();
        return 0;
    }

    pub fn settle(self: *Palette) void {
        g.stopSource(&self.settling);
        c.gtk_widget_set_can_target(self.scroller, 1);
    }

    fn takeKeys(self: *Palette, title: [*:0]const u8) void {
        const from = if (self.opts.pick_only) self.head else self.entry;
        c.gtk_label_set_text(@ptrCast(self.heading), title);
        c.gtk_widget_set_visible(self.heading, @intFromBool(self.opts.pick_only));
        c.gtk_widget_set_focusable(self.head, @intFromBool(self.opts.pick_only));
        c.gtk_widget_set_margin_top(c.gtk_widget_get_parent(self.head), if (self.opts.pick_only) 6 else 0);
        c.gtk_widget_set_visible(from, 1);
        _ = c.gtk_widget_grab_focus(from);
        c.gtk_widget_set_visible(self.entry, @intFromBool(!self.opts.pick_only));
    }

    fn replaceBuffer(self: *Palette) void {
        const secret = self.open and self.opts.box == .secret;
        const buffer = (if (secret) c.gtk_password_entry_buffer_new() else c.gtk_entry_buffer_new(null, -1)).?;
        defer g.unref(buffer);
        c.gtk_editable_set_text(@ptrCast(self.entry), "");
        c.gtk_entry_set_buffer(@ptrCast(self.entry), buffer);
        c.gtk_entry_set_visibility(@ptrCast(self.entry), @intFromBool(!secret));
        c.gtk_entry_set_input_purpose(@ptrCast(self.entry), if (secret) c.GTK_INPUT_PURPOSE_PASSWORD else c.GTK_INPUT_PURPOSE_FREE_FORM);
    }

    pub fn close(self: *Palette) void {
        self.closeWith(.dismissed);
    }

    fn closeWith(self: *Palette, answer: Answer) void {
        if (!self.open) return;
        self.open = false;
        c.gtk_widget_set_visible(self.root, 0);
        const asked = self.asking;
        const picks = self.picks;
        self.asking = .rows;
        self.picks = &.{};
        self.answering = true;
        self.calls.closed(self.calls.ctx, asked, picks, answer);
        self.answering = false;
        if (!self.open) self.replaceBuffer();
    }

    /// Removes the rows with the ranking they show: the header func, run on
    /// each removal, reads the ranking against the items and options it was
    /// made from, so a list opening empties the last one before it replaces
    /// them.
    fn empty(self: *Palette) void {
        c.gtk_list_box_remove_all(@ptrCast(self.list));
        self.alloc.free(self.shown);
        self.shown = &.{};
        self.rows = 0;
        self.other = false;
    }

    fn filter(self: *Palette) void {
        c.gtk_adjustment_set_value(self.scroll, 0);
        self.fill(null);
    }

    fn fill(self: *Palette, kept: ?usize) void {
        self.empty();
        const query = g.editableText(self.entry);
        c.gtk_list_box_set_header_func(@ptrCast(self.list), if (self.opts.root and query.len == 0) null else &header, self, null);
        var buf: [600]u8 = undefined;
        if (self.opts.record) return c.gtk_widget_set_visible(self.footer, 0);
        if (self.asks_text) {
            if (prompts.boxRow(self.opts.box, query, &buf)) |r| self.addRow(.{ .title = r.text, .chord = if (self.opts.signing_in) "" else r.chord }, .empty, null);
            if (self.opts.cancels) self.addRow(.{ .title = "Cancel", .chord = hosts.cancel_chord }, .empty, null);
        } else {
            self.shown = ranking.rank(self.alloc, query, self.items, if (self.opts.segments.len > 0 or self.opts.headed) self.opts.segment else null) catch return;
            var b = c.gtk_widget_get_first_child(self.bar);
            var at: usize = 0;
            while (b) |held| : ({
                b = c.gtk_widget_get_next_sibling(held);
                at += 1;
            }) g.setClass(held, "nom-palette-segment-on", at == self.opts.segment);
            const ticks = self.opts.multiple or self.opts.ticked.len > 0;
            for (self.shown) |i| self.addRow(self.items[i], ranking.hits(query, self.items[i]), if (ticks) self.ticks[i] else null);
            if (self.opts.folders and self.shown.len == 0) self.addRow(.{ .title = if (query.len > 0) prompts.quoted(&buf, "No folders named", query) else self.opts.hint }, .empty, null);
            if (prompts.offersOther(self.opts.allow_other, query, self.items)) {
                const lead = "Use \u{201c}".len;
                var bold: ranking.Hits = .empty;
                bold.setRangeValue(.{ .start = @min(lead, 128), .end = @min(lead + query.len, 128) }, true);
                self.addRow(.{ .title = prompts.quoted(&buf, "Use", query), .icon = "nom-insert-text-symbolic" }, bold, null);
                self.other = true;
            } else if (self.opts.create.len > 0 and query.len > 0 and for (self.shown) |i| {
                if (i < self.opts.counted) break false;
            } else true) {
                self.addRow(.{ .title = prompts.quoted(&buf, self.opts.create, query) }, .empty, null);
                self.other = true;
            }
        }
        var highlighted = kept orelse ranking.highlight(query, self.shown, self.ticks);
        if (self.opts.box == .port) {
            const port = prompts.portChoice(query, self.shown, self.items, &buf);
            if (port.extra) |r| {
                self.addRow(.{ .title = r.text, .chord = r.chord }, .empty, null);
                self.other = r.submits != null;
            }
            highlighted = port.at;
        }
        self.select(highlighted);
        if (self.opts.signing_in) {
            self.pick(null);
            c.gtk_widget_set_sensitive(@ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(self.list), 0)), 0);
        }
        const multiple = self.opts.multiple and !self.asks_text;
        c.gtk_widget_set_visible(self.footer, @intFromBool(self.opts.root or multiple));
        var n: usize = 0;
        for (self.ticks) |t| n += @intFromBool(t);
        // A multiple pick's confirm, count and key; the commands' Change
        // Keybinding and key, then Action and its key.
        const words = [5][]const u8{
            if (!multiple) "" else if (self.opts.confirm.len > 0) self.opts.confirm else "Done",
            if (self.opts.root) "Change Keybinding" else "",
            if (self.opts.root) "Ctrl+Return" else "",
            if (multiple) prompts.ticked(&buf, n) else "Action",
            if (multiple) "Ctrl+Return" else "Return",
        };
        var child = c.gtk_widget_get_first_child(self.footer);
        for (words, 0..) |w, at| {
            c.gtk_label_set_text(@ptrCast(child), z(self.arena.allocator(), w));
            c.gtk_widget_set_visible(child, @intFromBool(at == 0 or w.len > 0));
            child = c.gtk_widget_get_next_sibling(child);
        }
    }

    fn addRow(self: *Palette, item: Item, hits: ranking.Hits, tick: ?bool) void {
        const a = self.arena.allocator();
        const row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 10).?;
        if (item.icon.len > 0) c.gtk_box_append(@ptrCast(row), c.gtk_image_new_from_icon_name(item.icon.ptr));
        const lines = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        const title = label(a, "");
        c.gtk_label_set_markup(@ptrCast(title), self.markup(item.title, hits, item.dim).ptr);
        c.gtk_box_append(@ptrCast(lines), title);
        if (item.detail.len > 0) {
            const detail = label(a, item.detail);
            c.gtk_widget_add_css_class(detail, "nom-palette-detail");
            if (self.opts.pick_only) wrapAnywhere(detail);
            c.gtk_box_append(@ptrCast(lines), detail);
        }
        c.gtk_box_append(@ptrCast(row), lines);
        const dot = label(a, if (item.dot) "\u{25cf}" else "");
        c.gtk_widget_add_css_class(dot, "nom-palette-dot");
        c.gtk_widget_set_hexpand(dot, 1);
        c.gtk_box_append(@ptrCast(row), dot);
        for ([_][]const u8{ item.chord, if (item.opens) "\u{203a}" else "", if (tick) |t| if (t) "\u{2713}" else " " else "" }) |end| if (end.len > 0) {
            const l = label(a, end);
            c.gtk_widget_add_css_class(l, "nom-palette-chord");
            c.gtk_box_append(@ptrCast(row), l);
        };
        c.gtk_list_box_append(@ptrCast(self.list), row);
        self.rows += 1;
    }

    fn label(a: std.mem.Allocator, text: []const u8) *c.GtkWidget {
        const l = c.gtk_label_new(z(a, text)).?;
        c.gtk_label_set_xalign(@ptrCast(l), 0);
        c.gtk_label_set_ellipsize(@ptrCast(l), c.PANGO_ELLIPSIZE_END);
        return l;
    }

    fn z(a: std.mem.Allocator, text: []const u8) [*:0]const u8 {
        return (a.dupeSentinel(u8, text, 0) catch return "").ptr;
    }

    fn markup(self: *Palette, text: []const u8, hits: ranking.Hits, dim: []const u8) [:0]const u8 {
        const a = self.arena.allocator();
        const mark = std.fmt.allocPrint(a, "<span weight=\"bold\" foreground=\"#{x:0>6}\" fgalpha=\"100%\">", .{self.look.last.?.palette.accent}) catch return "";
        var out: std.ArrayList(u8) = .empty;
        escape(a, &out, text, hits, mark) catch return "";
        if (dim.len > 0) {
            out.appendSlice(a, "  <span alpha=\"55%\">") catch return "";
            escape(a, &out, dim, .empty, mark) catch return "";
            out.appendSlice(a, "</span>") catch return "";
        }
        return out.toOwnedSliceSentinel(a, 0) catch "";
    }

    fn escape(a: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8, hits: ranking.Hits, mark: []const u8) !void {
        var marked = false;
        var i: usize = 0;
        while (i < text.len) {
            const n = @min(std.unicode.utf8ByteSequenceLength(text[i]) catch 1, text.len - i);
            const want = i < ranking.Hits.bit_length and hits.isSet(i);
            if (want != marked) try out.appendSlice(a, if (want) mark else "</span>");
            marked = want;
            try out.appendSlice(a, switch (text[i]) {
                '&' => "&amp;",
                '<' => "&lt;",
                '>' => "&gt;",
                else => text[i .. i + n],
            });
            i += n;
        }
        if (marked) try out.appendSlice(a, "</span>");
    }

    /// The root list's group headings, over the first row of each group;
    /// Go to Anything's host or group, then session, over the first row of each.
    fn header(row: ?*c.GtkListBoxRow, before: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Palette = @ptrCast(@alignCast(data));
        const i: usize = @intCast(c.gtk_list_box_row_get_index(row));
        if ((self.opts.segments.len > 0 or self.opts.headed or self.opts.root) and i < self.shown.len) {
            const a = self.arena.allocator();
            const it = self.items[self.shown[i]];
            const was: ?Item = if (before != null) self.items[self.shown[i - 1]] else null;
            const new_head = was == null or !std.mem.eql(u8, was.?.head, it.head);
            const new_sub = it.sub.len > 0 and (new_head or !std.mem.eql(u8, was.?.sub, it.sub));
            if (!new_head and !new_sub) return c.gtk_list_box_row_set_header(row, null);
            // Rows under no heading, after headed ones: a rule above them.
            if (it.head.len == 0) return c.gtk_list_box_row_set_header(row, if (was != null) c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL) else null);
            const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
            if (new_head) {
                const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
                if (it.head_icon.len > 0) {
                    const icon = c.gtk_image_new_from_icon_name(it.head_icon.ptr).?;
                    c.gtk_widget_add_css_class(icon, "nom-palette-heading-icon");
                    c.gtk_box_append(@ptrCast(line), icon);
                }
                const l = label(a, it.head);
                c.gtk_widget_add_css_class(l, "nom-palette-heading");
                c.gtk_widget_set_hexpand(l, 1);
                c.gtk_box_append(@ptrCast(line), l);
                if (it.adds) {
                    const add = g.flatButton("nom-new-session-symbolic", "New Session");
                    c.g_object_set_data(@ptrCast(add), "nom-item", @ptrFromInt(self.shown[i] + 1));
                    g.connect(add, "clicked", &onAdd, self);
                    c.gtk_box_append(@ptrCast(line), add);
                }
                c.gtk_box_append(@ptrCast(box), line);
            }
            if (new_sub) c.gtk_box_append(@ptrCast(box), label(a, it.sub));
            return c.gtk_list_box_row_set_header(row, box);
        }
        c.gtk_list_box_row_set_header(row, null);
    }

    fn select(self: *Palette, index: usize) void {
        const row = c.gtk_list_box_get_row_at_index(@ptrCast(self.list), @intCast(index)) orelse return;
        c.gtk_list_box_select_row(@ptrCast(self.list), row);
        g.reveal(@ptrCast(row));
        if (c.gtk_widget_get_height(@ptrCast(row)) == 0) return;
        const page = c.gtk_adjustment_get_page_size(self.scroll);
        const end = rowsWithin(self.scroller, c.gtk_widget_get_width(self.list), @intFromFloat(c.gtk_adjustment_get_value(self.scroll) + page));
        c.gtk_adjustment_set_value(self.scroll, @as(f64, @floatFromInt(end)) - page);
    }

    pub fn pick(self: *Palette, at: ?usize) void {
        if (at) |i| self.select(i) else c.gtk_list_box_unselect_all(@ptrCast(self.list));
    }

    pub fn selected(self: *const Palette) ?usize {
        const row = c.gtk_list_box_get_selected_row(@ptrCast(self.list)) orelse return null;
        const i: usize = @intCast(c.gtk_list_box_row_get_index(row));
        return if (i < self.rows) i else null;
    }

    /// A row chosen: an item, a tick, or the row after the items, which
    /// answers the typed text; Enter with no row answers a plain box's text.
    fn choose(self: *Palette, at: ?usize) void {
        if (self.settling != 0) return;
        if (self.opts.cancels) return self.answerSsh(at);
        if (at) |i| if (i < self.shown.len) {
            const index = self.shown[i];
            if (!self.opts.multiple) return self.closeWith(.{ .chosen = index });
            self.ticks[index] = !self.ticks[index];
            return self.fill(i);
        };
        if (self.opts.folders) return self.closeWith(.here);
        const text = g.editableText(self.entry);
        var buf: [600]u8 = undefined;
        const answer = if (!self.asks_text)
            (if (self.opts.allow_other or self.other) text else return)
        else if (prompts.boxRow(self.opts.box, text, &buf)) |r| (r.submits orelse return) else if (self.opts.box == .plain) text else return self.close();
        // The answer outlives a reopening, which resets the arena and the entry.
        const held = self.alloc.dupe(u8, answer) catch return;
        defer self.alloc.free(held);
        self.closeWith(.{ .typed = held });
    }

    fn answerSsh(self: *Palette, at: ?usize) void {
        if (at == 1) return self.closeWith(.cancelled);
        var buf: [600]u8 = undefined;
        const answer: Answer = if (self.opts.pick_only) .{ .chosen = at orelse return } else .{ .secret = prompts.boxRow(self.opts.box, g.editableText(self.entry), &buf).?.submits orelse return };
        self.calls.closed(self.calls.ctx, self.asking, self.picks, answer);
    }

    fn onAdd(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Palette = @ptrCast(@alignCast(data));
        self.closeWith(.{ .add = @intFromPtr(c.g_object_get_data(@ptrCast(button), "nom-item")) - 1 });
    }

    fn onSegment(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Palette = @ptrCast(@alignCast(data));
        var b = c.gtk_widget_get_first_child(self.bar);
        var at: u2 = 0;
        while (b != @as(?*c.GtkWidget, @ptrCast(button))) : (at += 1) b = c.gtk_widget_get_next_sibling(b);
        self.toSegment(at);
    }

    fn toSegment(self: *Palette, at: u2) void {
        self.opts.segment = at;
        self.filter();
    }

    fn onChanged(self: *Palette) void {
        if (self.open and self.opts.record and g.editableText(self.entry).len > 0) return c.gtk_editable_set_text(@ptrCast(self.entry), "");
        if (self.open) self.filter();
    }

    fn onActivate(self: *Palette) void {
        self.choose(self.selected());
    }

    fn onRowActivated(_: *c.GtkListBox, row: *c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Palette = @ptrCast(@alignCast(data));
        self.choose(@intCast(c.gtk_list_box_row_get_index(row)));
    }

    pub fn onKey(keys: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Palette = @ptrCast(@alignCast(data));
        const ctrl = state & c.GDK_CONTROL_MASK != 0;
        if (self.opts.record) return self.recordKey(keys, keyval, keycode, state);
        if (self.opts.cancels) {
            var name: [8]u8 = undefined;
            const p = modifiers.pressOf(keys, keyval, keycode, state, &name);
            if (p.ctrl and p.shift and !p.alt and std.mem.eql(u8, p.name, ".")) {
                self.closeWith(.cancelled);
                return 1;
            }
            if (self.opts.signing_in and keyval != c.GDK_KEY_Escape) return 1;
        } else if (self.opts.pick_only and self.copiesLink(keys, keyval, keycode, state)) return 1;
        if (self.opts.folders and (keyval == c.GDK_KEY_Right or keyval == c.GDK_KEY_Tab)) return self.enterFolder(keyval == c.GDK_KEY_Right);
        switch (keyval) {
            c.GDK_KEY_Escape => self.close(),
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => {
                if (self.opts.pick_only) {
                    if (!ctrl) self.choose(self.selected());
                } else if (!ctrl) {
                    return 0;
                } else if (self.opts.multiple) {
                    self.closeWith(.{ .ticked = self.ticks });
                } else if (self.opts.root) {
                    const at = self.selected() orelse return 1;
                    if (at >= self.shown.len or self.items[self.shown[at]].group != .commands or self.items[self.shown[at]].setting != null) return 1;
                    self.closeWith(.{ .keybinding = self.shown[at] });
                } else return 0;
            },
            // Down and Up, and the Vim motions Ctrl+J and Ctrl+K.
            c.GDK_KEY_Down, c.GDK_KEY_Up, c.GDK_KEY_j, c.GDK_KEY_k => {
                if ((keyval == c.GDK_KEY_j or keyval == c.GDK_KEY_k) and (!ctrl or !self.cfg.keyboard.vim_motions)) return 0;
                if (self.rows == 0) return 1;
                const down = keyval == c.GDK_KEY_Down or keyval == c.GDK_KEY_j;
                self.select(if (self.selected()) |at| (if (down) @min(at + 1, self.rows - 1) else at -| 1) else 0);
            },
            c.GDK_KEY_Tab, c.GDK_KEY_ISO_Left_Tab => {
                const n = self.opts.segments.len;
                if (n == 0) return 0;
                self.toSegment(@intCast((self.opts.segment + @as(usize, if (keyval == c.GDK_KEY_Tab) 1 else n - 1)) % n));
            },
            c.GDK_KEY_BackSpace => {
                if (!self.opts.back or c.gtk_entry_get_text_length(@ptrCast(self.entry)) > 0) return 0;
                self.closeWith(.back);
            },
            else => return 0,
        }
        return 1;
    }

    fn copiesLink(self: *Palette, keys: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType) bool {
        var name: [8]u8 = undefined;
        const p = modifiers.pressOf(keys, keyval, keycode, state, &name);
        if (!p.ctrl or !p.shift or !p.alt or !std.mem.eql(u8, p.name, "c")) return false;
        if (self.items.len > 1) self.closeWith(.{ .chosen = 1 });
        return true;
    }

    fn enterFolder(self: *Palette, right: bool) c.gboolean {
        if (right and c.gtk_editable_get_position(@ptrCast(self.entry)) < c.gtk_entry_get_text_length(@ptrCast(self.entry))) return 0;
        const at = self.selected() orelse return 1;
        if (at < self.shown.len) self.closeWith(.{ .enter = self.shown[at] });
        return 1;
    }

    fn recordKey(self: *Palette, keys: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType) c.gboolean {
        var name: [8]u8 = undefined;
        var spelled: [48]u8 = undefined;
        switch (shortcuts.judge(modifiers.pressOf(keys, keyval, keycode, state, &name), &spelled)) {
            .ignore => {},
            .cancel => self.close(),
            .clear => self.closeWith(.{ .recorded = "" }),
            .refuse => c.gtk_label_set_text(@ptrCast(self.note), shortcuts.refused),
            .save => |key| self.closeWith(.{ .recorded = key }),
        }
        return 1;
    }

    fn onLeave(self: *Palette) void {
        if (!self.opts.sticky and !self.holdsFocus()) self.close();
    }

    fn holdsFocus(self: *const Palette) bool {
        const focus = c.gtk_root_get_focus(c.gtk_widget_get_root(self.root)) orelse return false;
        return c.gtk_widget_is_ancestor(focus, self.root) != 0;
    }
};
