//! Settings › Shortcuts: Change Shortcut…'s list as a page, with a filter that finds an action by its words or a key, a button on each row that opens the recorder, and a menu to copy the config path, copy the shortcuts as Lua or reset them all.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const shortcuts = @import("../desk/shortcuts.zig");
const popover = @import("popover.zig");
const settings_ui = @import("settings.zig");
const Window = @import("window.zig").Window;

/// A target as a key: its name hashed and its arguments compared too, so
/// Go to Tab 1…9 share a bucket and are nine keys.
const ByTarget = struct {
    pub fn hash(_: ByTarget, t: shortcuts.Target) u64 {
        return std.hash.Wyhash.hash(0, t.name);
    }

    pub fn eql(_: ByTarget, x: shortcuts.Target, y: shortcuts.Target) bool {
        return x.eql(y);
    }
};

/// One row on the page, owned by its row widget: drawn in place while desk
/// lists its target under its section's category, so its button stays
/// under the pointer.
const Cell = struct {
    win: *Window,
    /// Holds the cell and its copy of the target; it goes with the row.
    arena: std.heap.ArenaAllocator,
    target: shortcuts.Target,
    /// The row's place in desk's list: the sort key.
    index: usize,
    seen: bool = true,
    row: *c.GtkWidget,
    button: *c.GtkWidget,
};

const cell_data = "nom-shortcut-cell";

fn cellOf(row: *c.GtkListBoxRow) *Cell {
    return @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(row), cell_data).?));
}

/// GLib frees a row's cell with the row.
fn freeCell(data: ?*anyopaque) callconv(.c) void {
    const w: *Cell = @ptrCast(@alignCast(data));
    // A copy: the arena frees the cell it lives in.
    const arena = w.arena;
    arena.deinit();
}

const Section = struct {
    /// The category, owned: the key the page finds the section by.
    category: [:0]const u8,
    box: *c.GtkWidget,
    group: *c.GtkWidget,
    cells: std.HashMapUnmanaged(shortcuts.Target, *Cell, ByTarget, std.hash_map.default_max_load_percentage) = .empty,
};

pub const Page = struct {
    win: *Window,
    box: *c.GtkWidget,
    filter: *c.GtkWidget,
    list: *c.GtkWidget,
    empty: *c.GtkWidget,
    sections: std.StringHashMapUnmanaged(*Section) = .empty,
    /// What the rows drawn were made from, with the filter's text, so a
    /// follow that changes nothing draws nothing.
    print: u64 = 0,

    pub fn create(win: *Window) ?*Page {
        const self = win.alloc.create(Page) catch return null;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 12).?;
        const top = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        const filter = c.gtk_search_entry_new().?;
        c.gtk_search_entry_set_placeholder_text(@ptrCast(filter), "Filter Shortcuts\u{2026}");
        c.gtk_widget_set_hexpand(filter, 1);
        const menu = popover.flatMenuButton("view-more-symbolic", &.{
            .{ .label = "Copy Config File Path", .ctx = self, .handler = &copyPath },
            .{ .label = "Copy Shortcuts as Lua", .ctx = self, .handler = &copyLua },
            .{ .label = "Reset All Shortcuts\u{2026}", .ctx = self, .handler = &reset },
        });
        c.gtk_widget_set_tooltip_text(menu, "Copy the configuration file's path, copy the shortcuts recorded here as Lua, or reset them all.");
        c.gtk_box_append(@ptrCast(top), filter);
        c.gtk_box_append(@ptrCast(top), menu);
        const note = c.gtk_label_new("A shortcut recorded here takes priority over file-based configuration. Search for a key, such as Ctrl+K, to see everything bound to it. The first result is the one the key performs.").?;
        c.gtk_label_set_wrap(@ptrCast(note), 1);
        c.gtk_label_set_xalign(@ptrCast(note), 0);
        c.gtk_widget_add_css_class(note, "dim-label");
        c.gtk_widget_add_css_class(note, "caption");
        const list = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 12).?;
        const empty = c.gtk_label_new("No Results").?;
        c.gtk_widget_add_css_class(empty, "dim-label");
        c.gtk_box_append(@ptrCast(box), top);
        c.gtk_box_append(@ptrCast(box), note);
        c.gtk_box_append(@ptrCast(box), list);
        c.gtk_box_append(@ptrCast(box), empty);
        self.* = .{ .win = win, .box = box, .filter = filter, .list = list, .empty = empty };
        g.connect(filter, "search-changed", g.bind(Page, Page.follow), self);
        g.connect(filter, "stop-search", &settings_ui.stopSearch, null);
        g.connect(box, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        var it = self.sections.valueIterator();
        while (it.next()) |s| self.free(s.*);
        self.sections.deinit(self.win.alloc);
        self.win.alloc.destroy(self);
    }

    /// desk's rows as the keymap has them now, walked as the sidebar's apply
    /// walks its list: each row found by its category and target, or made,
    /// drawn in place and shown when the filter's text finds it; a row desk
    /// no longer lists goes, and a section left with none.
    pub fn follow(self: *Page) void {
        const query = g.editableText(self.filter);
        var scratch = std.heap.ArenaAllocator.init(self.win.alloc);
        defer scratch.deinit();
        const a = scratch.allocator();
        const all = shortcuts.rows(a, &self.win.keymap) catch return;
        var print = g.fingerprint(.{query});
        for (all) |r| print = g.fingerprint(.{ print, r.title, r.category, r.chords });
        if (print == self.print) return;
        self.print = print;
        var sections = self.sections.valueIterator();
        while (sections.next()) |s| {
            var cells = s.*.cells.valueIterator();
            while (cells.next()) |w| w.*.seen = false;
        }
        var any = false;
        var prev: ?*c.GtkWidget = null;
        var start: usize = 0;
        while (start < all.len) {
            // desk lists a category's rows together: one section's run.
            var end = start + 1;
            while (end < all.len and std.mem.eql(u8, all[end].category, all[start].category)) end += 1;
            const s = self.sectionFor(all[start].category) catch return;
            c.gtk_box_reorder_child_after(@ptrCast(self.list), s.box, prev);
            prev = s.box;
            var shows = false;
            var moved = false;
            for (all[start..end], start..) |r, i| {
                const w = s.cells.get(r.target) orelse added: {
                    moved = true;
                    break :added self.add(s, r.target, i) catch continue;
                };
                w.seen = true;
                if (w.index != i) {
                    w.index = i;
                    moved = true;
                }
                draw(a, w, r);
                const found = shortcuts.matches(r, query);
                c.gtk_widget_set_visible(w.row, @intFromBool(found));
                if (found) shows = true;
            }
            c.gtk_widget_set_visible(s.box, @intFromBool(shows));
            if (shows) any = true;
            if (moved) c.gtk_list_box_invalidate_sort(@ptrCast(s.group));
            start = end;
        }
        c.gtk_widget_set_visible(self.empty, @intFromBool(!any));
        self.sweep(a);
    }

    /// What desk no longer lists goes: each row out of its section's map
    /// before the list frees it, then a section left with no row.
    fn sweep(self: *Page, a: std.mem.Allocator) void {
        var gone: std.ArrayList(*Cell) = .empty;
        var bare: std.ArrayList(*Section) = .empty;
        var it = self.sections.valueIterator();
        while (it.next()) |p| {
            const s = p.*;
            gone.clearRetainingCapacity();
            var cells = s.cells.valueIterator();
            while (cells.next()) |w| if (!w.*.seen) gone.append(a, w.*) catch return;
            for (gone.items) |w| {
                _ = s.cells.remove(w.target);
                c.gtk_list_box_remove(@ptrCast(s.group), w.row);
            }
            if (s.cells.count() == 0) bare.append(a, s) catch return;
        }
        for (bare.items) |s| {
            _ = self.sections.remove(s.category);
            c.gtk_box_remove(@ptrCast(self.list), s.box);
            self.free(s);
        }
    }

    fn sectionFor(self: *Page, category: []const u8) !*Section {
        if (self.sections.get(category)) |s| return s;
        const alloc = self.win.alloc;
        const s = try alloc.create(Section);
        errdefer alloc.destroy(s);
        const title = try alloc.dupeSentinel(u8, category, 0);
        errdefer alloc.free(title);
        try self.sections.put(alloc, title, s);
        const group = settings_ui.boxedList(&.{});
        c.gtk_list_box_set_sort_func(@ptrCast(group), @ptrCast(&order), null, null);
        s.* = .{ .category = title, .box = settings_ui.section(title.ptr, null, &.{group}), .group = group };
        c.gtk_box_append(@ptrCast(self.list), s.box);
        return s;
    }

    fn free(self: *Page, s: *Section) void {
        s.cells.deinit(self.win.alloc);
        self.win.alloc.free(s.category);
        self.win.alloc.destroy(s);
    }

    /// A row for `target` in s, whose cell, in an arena of its own that
    /// the row frees, holds the copy of the target the map finds it by.
    fn add(self: *Page, s: *Section, target: shortcuts.Target, index: usize) !*Cell {
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        errdefer arena.deinit();
        const mine = arena.allocator();
        const w = try mine.create(Cell);
        const key: shortcuts.Target = .{ .name = try mine.dupe(u8, target.name), .args = try shortcuts.own(mine, target.args) };
        try s.cells.put(self.win.alloc, key, w);
        const row = c.adw_action_row_new().?;
        const button = c.gtk_button_new().?;
        c.gtk_widget_set_valign(button, c.GTK_ALIGN_CENTER);
        c.adw_action_row_add_suffix(@ptrCast(row), button);
        w.* = .{ .win = self.win, .arena = arena, .target = key, .index = index, .row = row, .button = button };
        c.g_object_set_data_full(@ptrCast(row), cell_data, w, &freeCell);
        g.connect(button, "clicked", &recordPressed, w);
        c.gtk_list_box_append(@ptrCast(s.group), row);
        return w;
    }

    fn draw(a: std.mem.Allocator, w: *Cell, r: shortcuts.Row) void {
        c.adw_preferences_row_set_title(@ptrCast(w.row), (g.escapedAlloc(a, r.title) orelse return).ptr);
        const none = std.mem.eql(u8, r.chords, shortcuts.none);
        c.gtk_button_set_label(@ptrCast(w.button), if (none) "Record Shortcut" else (a.dupeSentinel(u8, r.chords, 0) catch return).ptr);
        c.gtk_widget_set_tooltip_text(w.button, if (none) "Click to record a shortcut." else "Click to record a different shortcut.");
    }

    fn order(x: *c.GtkListBoxRow, y: *c.GtkListBoxRow, _: ?*anyopaque) callconv(.c) c_int {
        const p = cellOf(x).index;
        const q = cellOf(y).index;
        return if (p < q) -1 else @intFromBool(p > q);
    }

    /// The recorder is the palette's, in the main window, for the row's target.
    fn recordPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const w: *Cell = @ptrCast(@alignCast(data));
        w.win.recordShortcut(w.target);
    }

    fn copyPath(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.run(.{ .action = .config_copy_path });
    }

    fn copyLua(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.copyShortcutsLua();
    }

    fn reset(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.askResetShortcuts(self.box);
    }
};
