//! Settings rows that are lists the person edits: Fallback fonts, which follow config.toml's font family, and Trusted links, which follow nom's preferences file.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const config = @import("../desk/config.zig");
const settings_ui = @import("settings.zig");
const Window = @import("window.zig").Window;

fn removeButton(tip: [*:0]const u8) *c.GtkWidget {
    const button = c.gtk_button_new_from_icon_name("list-remove-symbolic").?;
    c.gtk_widget_add_css_class(button, "flat");
    c.gtk_widget_set_valign(button, c.GTK_ALIGN_CENTER);
    c.gtk_widget_set_tooltip_text(button, tip);
    return button;
}

/// The fonts after the terminal font, in the order they are tried, each removable, and Add… for another.
pub const Fallbacks = struct {
    win: *Window,
    row: *c.GtkWidget,
    /// The rows shown, which are the expander's to free.
    shown: std.ArrayList(*c.GtkWidget) = .empty,
    print: u64 = 0,
    add: *c.GtkWidget,
    cancel: *c.GCancellable,

    pub fn create(win: *Window) ?*Fallbacks {
        const self = win.alloc.create(Fallbacks) catch return null;
        const row = c.adw_expander_row_new().?;
        c.adw_preferences_row_set_title(@ptrCast(row), "Fallback fonts");
        c.adw_expander_row_set_subtitle(@ptrCast(row), "Used in order for characters the terminal font doesn't have.");
        const add = settings_ui.button("Add\u{2026}");
        c.adw_expander_row_add_suffix(@ptrCast(row), add);
        self.* = .{ .win = win, .row = row, .add = add, .cancel = c.g_cancellable_new().? };
        g.connect(add, "clicked", &addPressed, self);
        g.connect(row, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Fallbacks = @ptrCast(@alignCast(data));
        c.g_cancellable_cancel(self.cancel);
        g.unref(self.cancel);
        self.shown.deinit(self.win.alloc);
        self.win.alloc.destroy(self);
    }

    pub fn follow(self: *Fallbacks) void {
        const family = self.win.cfg.config.font.family;
        const fallbacks = family[@min(1, family.len)..];
        const print = g.fingerprint(.{fallbacks});
        if (print == self.print and self.shown.items.len == fallbacks.len) return;
        self.print = print;
        for (self.shown.items) |row| c.adw_expander_row_remove(@ptrCast(self.row), row);
        self.shown.clearRetainingCapacity();
        for (fallbacks) |name| {
            const row = c.adw_action_row_new().?;
            c.adw_preferences_row_set_title(@ptrCast(row), name.ptr);
            const remove = removeButton("Remove");
            c.adw_action_row_add_suffix(@ptrCast(row), remove);
            g.connect(remove, "clicked", &removePressed, self);
            c.adw_expander_row_add_row(@ptrCast(self.row), row);
            self.shown.append(self.win.alloc, row) catch return;
        }
        if (fallbacks.len > 0) c.adw_expander_row_set_expanded(@ptrCast(self.row), 1);
    }

    /// Another family at the end of the list, once.
    pub fn append(self: *Fallbacks, name: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const old = self.win.cfg.config.font.family;
        for (old) |held| if (std.mem.eql(u8, held, name)) return;
        const list = a.alloc([:0]const u8, old.len + 1) catch return;
        @memcpy(list[0..old.len], old);
        list[old.len] = a.dupeSentinel(u8, name, 0) catch return;
        self.win.commit("font.family", list);
    }

    /// The family at `at` out of the list; the terminal font, the first, stays.
    pub fn dropAt(self: *Fallbacks, at: usize) void {
        const old = self.win.cfg.config.font.family;
        if (at == 0 or at >= old.len) return;
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const list = arena.allocator().alloc([:0]const u8, old.len - 1) catch return;
        @memcpy(list[0..at], old[0..at]);
        @memcpy(list[at..], old[at + 1 ..]);
        self.win.commit("font.family", list);
    }

    fn removePressed(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Fallbacks = @ptrCast(@alignCast(data));
        const at = g.rowIndex(@ptrCast(button)) orelse return;
        self.dropAt(at + 1);
    }

    fn addPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Fallbacks = @ptrCast(@alignCast(data));
        const dialog = c.gtk_font_dialog_new().?;
        defer g.unref(dialog);
        c.gtk_font_dialog_set_title(dialog, "Add Fallback Font");
        c.gtk_font_dialog_choose_family(dialog, @ptrCast(@alignCast(c.gtk_widget_get_root(self.row))), null, self.cancel, &chosen, self);
    }

    fn chosen(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        // GIO answers a cancelled chooser too: _finish says so before the freed row is touched.
        const family = c.gtk_font_dialog_choose_family_finish(@ptrCast(source), res, null) orelse return;
        defer g.unref(family);
        const self: *Fallbacks = @ptrCast(@alignCast(data));
        self.append(std.mem.span(c.pango_font_family_get_name(family)));
    }
};

/// The link schemes Always Open trusted, each with the app that opens it, and a Remove for each.
pub const Trusted = struct {
    win: *Window,
    box: *c.GtkWidget,
    list: *c.GtkWidget,
    removes: std.ArrayList(*c.GtkWidget) = .empty,
    names: std.ArrayList([:0]u8) = .empty,
    print: u64 = 0,

    pub fn create(win: *Window) ?*Trusted {
        const self = win.alloc.create(Trusted) catch return null;
        const list = settings_ui.boxedList(&.{});
        // Rex.app's sentences.
        const box = settings_ui.section("Trusted links", "Choosing Always Open on a link\u{2019}s notice adds the link\u{2019}s scheme and the app that opens it here. Links with that scheme open without asking until you remove them.", &.{list});
        c.gtk_box_append(@ptrCast(box), settings_ui.caption("These apply only while Links that open apps is set to Ask First."));
        self.* = .{ .win = win, .box = box, .list = list };
        g.connect(box, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Trusted = @ptrCast(@alignCast(data));
        self.forget();
        self.removes.deinit(self.win.alloc);
        self.names.deinit(self.win.alloc);
        self.win.alloc.destroy(self);
    }

    fn forget(self: *Trusted) void {
        for (self.names.items) |name| self.win.alloc.free(name);
        self.names.clearRetainingCapacity();
        self.removes.clearRetainingCapacity();
    }

    pub fn follow(self: *Trusted) void {
        const held = self.win.choices.trusted.items;
        const print = g.fingerprint(.{held});
        if (print == self.print and self.removes.items.len == held.len) return;
        self.print = print;
        c.gtk_list_box_remove_all(@ptrCast(self.list));
        self.forget();
        c.gtk_widget_set_visible(self.list, @intFromBool(held.len > 0));
        for (held) |t| {
            const row = c.adw_action_row_new().?;
            var buf: [200]u8 = undefined;
            c.adw_preferences_row_set_title(@ptrCast(row), g.z(&buf, t.scheme));
            var app: [300]u8 = undefined;
            c.adw_action_row_set_subtitle(@ptrCast(row), g.z(&app, t.app));
            const remove = removeButton("Remove");
            c.adw_action_row_add_suffix(@ptrCast(row), remove);
            const name = self.win.alloc.dupeSentinel(u8, t.scheme, 0) catch return;
            self.names.append(self.win.alloc, name) catch return self.win.alloc.free(name);
            self.removes.append(self.win.alloc, remove) catch return;
            g.connect(remove, "clicked", &removePressed, self);
            c.gtk_list_box_append(@ptrCast(self.list), row);
        }
    }

    fn removePressed(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Trusted = @ptrCast(@alignCast(data));
        const at = g.rowIndex(@ptrCast(button)) orelse return;
        if (at >= self.names.items.len) return;
        self.win.untrust(self.names.items[at]);
    }
};
