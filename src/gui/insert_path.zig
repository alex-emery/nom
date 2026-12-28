//! Insert Path's popover: an entry holding the path typed so far over the rows of the folder it names, each with an icon, listed by rex; and the list_dir request it and Go to Directory make.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const api = @import("../rex/api.zig");
const store = @import("../desk/store.zig");
const insert_path = @import("../desk/insert_path.zig");

pub const Calls = struct {
    ctx: *anyopaque,
    /// A row was chosen, by its absolute path, with the start directory and
    /// home to say it by.
    chosen: *const fn (*anyopaque, *InsertPath, []const u8) void,
};

pub const InsertPath = struct {
    alloc: std.mem.Allocator,
    calls: Calls,
    store: *store.Store,
    host: store.HostHandle,
    owner: store.Owner,
    session: api.SessionId,
    block: api.BlockId,
    box: *c.GtkWidget,
    entry: *c.GtkWidget,
    list: *c.GtkWidget,
    listing: ?insert_path.Listing = null,
    listing_arena: std.heap.ArenaAllocator,
    asked_dir: []u8 = &.{},
    asked_prefix: []u8 = &.{},
    asked: ?u64 = null,
    rows: []insert_path.Row = &.{},
    rows_arena: std.heap.ArenaAllocator,
    /// The folder the foreground program is in, and its home, from the
    /// first listing.
    start: []u8 = &.{},
    home: []u8 = &.{},
    /// The paths chosen on this host, newest first, listed while the entry
    /// is empty; none when Show Recently Used Paths is off.
    recent: []const []const u8,

    pub fn create(alloc: std.mem.Allocator, calls: Calls, host: *store.Host, owner: store.Owner, session: api.SessionId, block: api.BlockId, recent: []const []const u8) !*InsertPath {
        const self = try alloc.create(InsertPath);
        errdefer alloc.destroy(self);
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 6).?;
        const entry = c.gtk_entry_new().?;
        c.gtk_entry_set_placeholder_text(@ptrCast(entry), "Path");
        c.gtk_widget_set_size_request(entry, 360, -1);
        const scroller = c.gtk_scrolled_window_new().?;
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(scroller), 280);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(scroller), 1);
        const list = c.gtk_list_box_new().?;
        c.gtk_list_box_set_selection_mode(@ptrCast(list), c.GTK_SELECTION_SINGLE);
        c.gtk_widget_set_can_focus(list, 0);
        c.gtk_widget_add_css_class(list, "navigation-sidebar");
        c.gtk_scrolled_window_set_child(@ptrCast(scroller), list);
        c.gtk_box_append(@ptrCast(box), entry);
        c.gtk_box_append(@ptrCast(box), scroller);
        self.* = .{
            .alloc = alloc,
            .calls = calls,
            .store = host.store,
            .host = host.handle,
            .owner = owner,
            .session = session,
            .block = block,
            .box = g.ref(box),
            .entry = entry,
            .list = list,
            .listing_arena = .init(alloc),
            .rows_arena = .init(alloc),
            .recent = recent,
        };
        g.connect(entry, "changed", &changed, self);
        g.connect(list, "row-activated", &activated, self);
        const keys = c.gtk_event_controller_key_new().?;
        c.gtk_event_controller_set_propagation_phase(keys, c.GTK_PHASE_CAPTURE);
        g.connect(keys, "key-pressed", &keyed, self);
        c.gtk_widget_add_controller(entry, keys);
        return self;
    }

    pub fn destroy(self: *InsertPath) void {
        g.unref(self.box);
        self.listing_arena.deinit();
        self.rows_arena.deinit();
        self.alloc.free(self.asked_dir);
        self.alloc.free(self.asked_prefix);
        self.alloc.free(self.start);
        self.alloc.free(self.home);
        self.alloc.destroy(self);
    }

    /// Lists the folder the entry names; the first listing is the program's own directory.
    pub fn begin(self: *InsertPath) void {
        self.ask("", "");
    }

    /// Asks the pane's program for the entries of `dir` that start with
    /// `prefix`, its folders alone unless `files`, for `owner`; null when not sent.
    pub fn listDir(host: *store.Host, session: api.SessionId, block: api.BlockId, dir: []const u8, prefix: []const u8, files: bool, owner: store.Owner) ?u64 {
        return host.blockCall("com.superlogical.terminal.list_dir", session, block, .{ .path = dir, .prefix = prefix, .files = files, .limit = insert_path.list_limit }, .{ .reply = .{ .owner = owner } });
    }

    fn ask(self: *InsertPath, dir: []const u8, prefix: []const u8) void {
        const held_dir = self.alloc.dupe(u8, dir) catch return;
        const held_prefix = self.alloc.dupe(u8, prefix) catch return self.alloc.free(held_dir);
        self.alloc.free(self.asked_dir);
        self.alloc.free(self.asked_prefix);
        self.asked_dir = held_dir;
        self.asked_prefix = held_prefix;
        self.asked = if (self.store.host(self.host)) |h| listDir(h, self.session, self.block, dir, prefix, true, self.owner) else null;
        if (self.asked == null) self.failed();
    }

    pub fn answered(self: *InsertPath, o: store.Outcome) void {
        if (self.asked != o.id) return;
        self.asked = null;
        if (o.result == .lost) return;
        if (!o.ok()) return self.failed();
        self.listing_arena.deinit();
        self.listing_arena = .init(self.alloc);
        const listing = api.parse(insert_path.Listing, self.listing_arena.allocator(), o.text()) catch return self.failed();
        self.listing = listing;
        if (self.start.len == 0 and self.asked_dir.len == 0) {
            self.start = self.alloc.dupe(u8, listing.path) catch &.{};
            self.home = self.alloc.dupe(u8, listing.home) catch &.{};
        }
        self.fill();
        // What was typed while the answer came may name another folder.
        _ = self.relist();
    }

    /// A call that failed shows as a folder that can't be read.
    fn failed(self: *InsertPath) void {
        self.listing_arena.deinit();
        self.listing_arena = .init(self.alloc);
        self.listing = .{ .status = .denied };
        self.fill();
    }

    /// Whether the listing held serves the entry; when it doesn't, lists
    /// again, unless that is already asked.
    fn relist(self: *InsertPath) bool {
        const t = insert_path.split(g.editableText(self.entry));
        const listing = self.listing orelse {
            if (self.asked == null) self.ask(t.dir, t.prefix);
            return false;
        };
        const same_dir = std.mem.eql(u8, t.dir, self.asked_dir);
        if (self.asked == null) {
            const narrower = std.ascii.startsWithIgnoreCase(t.prefix, self.asked_prefix);
            if (same_dir and narrower and (std.ascii.eqlIgnoreCase(t.prefix, self.asked_prefix) or !listing.truncated)) return true;
        } else if (same_dir and std.mem.eql(u8, t.prefix, self.asked_prefix)) return false;
        self.ask(t.dir, t.prefix);
        return false;
    }

    fn fill(self: *InsertPath) void {
        const listing = self.listing orelse return;
        const text = g.editableText(self.entry);
        const t = insert_path.split(text);
        self.rows_arena.deinit();
        self.rows_arena = .init(self.alloc);
        self.rows = insert_path.rows(self.rows_arena.allocator(), listing, t.prefix, if (text.len == 0) self.recent else &.{}) catch &.{};
        while (c.gtk_widget_get_first_child(self.list)) |row| c.gtk_list_box_remove(@ptrCast(self.list), row);
        for (self.rows) |row| {
            const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8).?;
            if (row.kind != .notice) c.gtk_box_append(@ptrCast(line), c.gtk_image_new_from_icon_name(switch (row.kind) {
                .folder => "folder-symbolic",
                .file => "text-x-generic-symbolic",
                else => "document-open-recent-symbolic",
            }).?);
            const label_text = c.g_strndup(row.label.ptr, row.label.len);
            defer c.g_free(label_text);
            const label = c.gtk_label_new(label_text).?;
            c.gtk_label_set_xalign(@ptrCast(label), 0);
            c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_MIDDLE);
            if (row.kind == .notice) c.gtk_widget_add_css_class(label, "dim-label");
            c.gtk_box_append(@ptrCast(line), label);
            c.gtk_list_box_append(@ptrCast(self.list), line);
        }
        if (self.rows.len > 0 and self.rows[0].kind != .notice) c.gtk_list_box_select_row(@ptrCast(self.list), c.gtk_list_box_get_row_at_index(@ptrCast(self.list), 0));
    }

    fn selected(self: *InsertPath) ?insert_path.Row {
        const row = c.gtk_list_box_get_selected_row(@ptrCast(self.list)) orelse return null;
        const i = c.gtk_list_box_row_get_index(row);
        if (i < 0 or i >= self.rows.len) return null;
        return self.rows[@intCast(i)];
    }

    fn complete(self: *InsertPath, row: insert_path.Row) void {
        var buf: [4096]u8 = undefined;
        const text = g.editableText(self.entry);
        const kept = if (row.kind == .recent) "" else text[0..if (std.mem.lastIndexOfScalar(u8, text, '/')) |slash| slash + 1 else 0];
        const name = if (row.kind == .recent) row.abs else row.label;
        const more = if (row.kind == .folder) "/" else "";
        const full = std.fmt.bufPrintSentinel(&buf, "{s}{s}{s}", .{ kept, name, more }, 0) catch return;
        c.gtk_editable_set_text(@ptrCast(self.entry), full.ptr);
        c.gtk_editable_set_position(@ptrCast(self.entry), -1);
    }

    /// Enter on a row: a file or a recent path is typed, and a folder is entered, or typed with shift.
    fn choose(self: *InsertPath, row: insert_path.Row, shift: bool) void {
        switch (row.kind) {
            .notice => {},
            .folder => if (shift) self.calls.chosen(self.calls.ctx, self, row.abs) else self.complete(row),
            .file, .recent => self.calls.chosen(self.calls.ctx, self, row.abs),
        }
    }

    fn from(data: ?*anyopaque) *InsertPath {
        return @ptrCast(@alignCast(data));
    }

    fn changed(_: *c.GtkEditable, data: ?*anyopaque) callconv(.c) void {
        const self = from(data);
        if (self.relist()) self.fill();
    }

    fn activated(_: *c.GtkListBox, row: *c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self = from(data);
        const i = c.gtk_list_box_row_get_index(row);
        if (i >= 0 and i < self.rows.len) self.choose(self.rows[@intCast(i)], false);
    }

    fn keyed(_: *c.GtkEventControllerKey, keyval: c.guint, _: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = from(data);
        switch (keyval) {
            c.GDK_KEY_Down, c.GDK_KEY_Up => {
                const row = c.gtk_list_box_get_selected_row(@ptrCast(self.list));
                const i: c_int = if (row) |r| c.gtk_list_box_row_get_index(r) else -1;
                const next = if (keyval == c.GDK_KEY_Down) i + 1 else i - 1;
                if (c.gtk_list_box_get_row_at_index(@ptrCast(self.list), next)) |to| c.gtk_list_box_select_row(@ptrCast(self.list), to);
                return 1;
            },
            c.GDK_KEY_Tab => {
                if (self.selected()) |row| if (row.kind != .notice) self.complete(row);
                return 1;
            },
            c.GDK_KEY_ISO_Left_Tab => return 1,
            c.GDK_KEY_Return, c.GDK_KEY_KP_Enter => {
                if (self.selected()) |row| self.choose(row, state & c.GDK_SHIFT_MASK != 0);
                return 1;
            },
            else => return 0,
        }
    }
};
