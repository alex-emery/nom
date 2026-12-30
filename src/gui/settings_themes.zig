//! Settings › Themes' cards and the theme editor: each appearance's themes as previews in a strip with + New, and the dialog that makes, edits, duplicates and deletes the person's own.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const config = @import("../desk/config.zig");
const theme_mod = @import("../desk/theme.zig");
const themes = @import("../desk/themes.zig");
const popover = @import("popover.zig");
const settings_ui = @import("settings.zig");
const Theme = theme_mod.Theme;
const Window = @import("window.zig").Window;

pub fn rgbaOf(v: u24) c.GdkRGBA {
    return .{ .red = @as(f32, @floatFromInt(v >> 16)) / 255, .green = @as(f32, @floatFromInt((v >> 8) & 0xff)) / 255, .blue = @as(f32, @floatFromInt(v & 0xff)) / 255, .alpha = 1 };
}

pub fn hexOf(rgba: c.GdkRGBA) u24 {
    const ch = struct {
        fn of(x: f32) u24 {
            return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255));
        }
    }.of;
    return (ch(rgba.red) << 16) | (ch(rgba.green) << 8) | ch(rgba.blue);
}

fn source(cr: ?*c.cairo_t, v: u24, alpha: f64) void {
    const r = rgbaOf(v);
    c.cairo_set_source_rgba(cr, r.red, r.green, r.blue, alpha);
}

fn roundRect(cr: ?*c.cairo_t, x: f64, y: f64, w: f64, h: f64, r: f64) void {
    const pi = std.math.pi;
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x + w - r, y + r, r, -pi / 2.0, 0);
    c.cairo_arc(cr, x + w - r, y + h - r, r, 0, pi / 2.0);
    c.cairo_arc(cr, x + r, y + h - r, r, pi / 2.0, pi);
    c.cairo_arc(cr, x + r, y + r, r, pi, 3.0 * pi / 2.0);
    c.cairo_close_path(cr);
}

pub const Card = struct {
    strip: *Strip,
    name: []u8,
    theme: Theme,
    kind: themes.Kind,
    selected: bool = false,
    button: *c.GtkWidget = undefined,
    area: *c.GtkWidget = undefined,
    menu: ?*c.GtkWidget = null,
};

/// One appearance's themes as cards: Default, the person's own, then the built-in ones, with + New.
pub const Strip = struct {
    win: *Window,
    light: bool,
    box: *c.GtkWidget,
    row: *c.GtkWidget,
    new: *c.GtkWidget,
    cards: std.ArrayList(Card) = .empty,
    /// What the cards were built from; a change rebuilds them.
    shape: u64 = 0,
    /// The theme a Delete Theme question is about.
    asked: ?[]u8 = null,

    pub fn create(win: *Window, light: bool) ?*Strip {
        const self = win.alloc.create(Strip) catch return null;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 6).?;
        const new = c.gtk_button_new_with_label("+ New").?;
        c.gtk_widget_add_css_class(new, "flat");
        c.gtk_widget_set_halign(new, c.GTK_ALIGN_END);
        c.gtk_box_append(@ptrCast(box), new);
        const row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 12).?;
        const scroller = c.gtk_scrolled_window_new().?;
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_AUTOMATIC, c.GTK_POLICY_NEVER);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(scroller), 1);
        c.gtk_scrolled_window_set_child(@ptrCast(scroller), row);
        c.gtk_box_append(@ptrCast(box), scroller);
        self.* = .{ .win = win, .light = light, .box = box, .row = row, .new = new };
        g.connect(new, "clicked", &newPressed, self);
        g.connect(box, "destroy", &destroyed, self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Strip = @ptrCast(@alignCast(data));
        self.freeCards();
        self.cards.deinit(self.win.alloc);
        if (self.asked) |name| self.win.alloc.free(name);
        self.win.alloc.destroy(self);
    }

    fn freeCards(self: *Strip) void {
        for (self.cards.items) |card| self.win.alloc.free(card.name);
        self.cards.clearRetainingCapacity();
    }

    /// The cards as the held config and themes have them: rebuilt when
    /// a theme was added, changed or removed, else only the ring moves.
    pub fn show(self: *Strip) void {
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const users = themes.userThemes(a, self.win.cfg.themes) catch &.{};
        const list = themes.cards(a, users, self.light) catch return;
        const current = (if (self.light) self.win.cfg.config.theme.light else self.win.cfg.config.theme.dark) orelse themes.defaultName(self.light);
        var shape = g.fingerprint(.{list.len});
        for (list) |card| shape = g.fingerprint(.{ shape, card.name, theme_mod.fingerprint(card.theme), card.kind });
        if (shape != self.shape or list.len != self.cards.items.len) {
            self.shape = shape;
            self.rebuild(list);
        }
        for (self.cards.items) |*card| {
            const now = std.mem.eql(u8, card.name, current);
            if (card.selected != now) c.gtk_widget_queue_draw(card.area);
            card.selected = now;
        }
    }

    fn rebuild(self: *Strip, list: []const themes.Card) void {
        while (c.gtk_widget_get_first_child(self.row)) |child| c.gtk_box_remove(@ptrCast(self.row), child);
        self.freeCards();
        self.cards.ensureTotalCapacity(self.win.alloc, list.len) catch return;
        var kind: ?themes.Kind = null;
        var group: ?*c.GtkWidget = null;
        for (list) |entry| {
            if (kind == null or kind.? != entry.kind) {
                kind = entry.kind;
                if (group != null) c.gtk_box_append(@ptrCast(self.row), c.gtk_separator_new(c.GTK_ORIENTATION_VERTICAL));
                const section = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 4).?;
                const caption = c.gtk_label_new(switch (entry.kind) {
                    .default => "Default",
                    .custom => "Custom",
                    .builtin => "Built-in",
                }).?;
                c.gtk_label_set_xalign(@ptrCast(caption), 0);
                c.gtk_widget_add_css_class(caption, "dim-label");
                c.gtk_widget_add_css_class(caption, "caption");
                c.gtk_box_append(@ptrCast(section), caption);
                group = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8).?;
                c.gtk_box_append(@ptrCast(section), group);
                c.gtk_box_append(@ptrCast(self.row), section);
            }
            const name = self.win.alloc.dupe(u8, entry.name) catch return;
            self.cards.appendAssumeCapacity(.{ .strip = self, .name = name, .theme = entry.theme, .kind = entry.kind });
            c.gtk_box_append(@ptrCast(group.?), cardWidget(&self.cards.items[self.cards.items.len - 1]));
        }
    }

    fn newPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Strip = @ptrCast(@alignCast(data));
        const current = (if (self.light) self.win.cfg.config.theme.light else self.win.cfg.config.theme.dark) orelse themes.defaultName(self.light);
        const start = for (self.cards.items) |card| {
            if (std.mem.eql(u8, card.name, current)) break card.theme;
        } else if (self.light) self.win.cfg.light else self.win.cfg.dark;
        Editor.open(self.win, self.box, null, start);
    }

    fn askDelete(self: *Strip, name: []const u8) void {
        if (self.asked) |old| self.win.alloc.free(old);
        self.asked = self.win.alloc.dupe(u8, name) catch return;
        popover.confirmDialog(self.box, .{
            .title = "Delete Theme?",
            .body = "This removes the custom theme and any unsaved edits to it. If selected, the default theme is used.",
            .confirm = "Delete",
            .confirm_id = "delete",
        }, &deleteAnswered, self);
    }

    pub fn deleteAnswered(_: ?*c.AdwAlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
        const self: *Strip = @ptrCast(@alignCast(data));
        const name = self.asked orelse return;
        if (!std.mem.eql(u8, std.mem.span(response), "delete")) return;
        _ = self.win.saveTheme(.{ .delete = name });
    }
};

fn cardWidget(self: *Card) *c.GtkWidget {
    const cell = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 4).?;
    self.area = c.gtk_drawing_area_new().?;
    c.gtk_drawing_area_set_content_width(@ptrCast(self.area), 112);
    c.gtk_drawing_area_set_content_height(@ptrCast(self.area), 68);
    c.gtk_drawing_area_set_draw_func(@ptrCast(self.area), &drawCard, self, null);
    c.gtk_widget_add_css_class(self.area, "nom-theme-card");
    self.button = c.gtk_button_new().?;
    c.gtk_widget_add_css_class(self.button, "flat");
    c.gtk_button_set_child(@ptrCast(self.button), self.area);
    g.connect(self.button, "clicked", &picked, self);
    c.gtk_box_append(@ptrCast(cell), self.button);
    const names = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    var buf: [256]u8 = undefined;
    const label = c.gtk_label_new(g.z(&buf, self.name)).?;
    c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
    c.gtk_label_set_max_width_chars(@ptrCast(label), 12);
    c.gtk_widget_set_hexpand(label, 1);
    c.gtk_widget_add_css_class(label, "caption");
    c.gtk_box_append(@ptrCast(names), label);
    if (self.kind == .custom) {
        const menu = popover.flatMenuButton("view-more-symbolic", &.{
            .{ .label = "Edit Theme", .ctx = self, .handler = &edited },
            .{ .label = "Duplicate Theme", .ctx = self, .handler = &duplicated },
            .{ .label = "Delete Theme", .ctx = self, .handler = &deleted },
        });
        c.gtk_box_append(@ptrCast(names), menu);
        self.menu = menu;
    }
    c.gtk_box_append(@ptrCast(cell), names);
    return cell;
}

fn drawCard(area: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, width: c_int, height: c_int, data: ?*anyopaque) callconv(.c) void {
    const self: *Card = @ptrCast(@alignCast(data));
    const t = self.theme;
    const w: f64 = @floatFromInt(width);
    const h: f64 = @floatFromInt(height);
    roundRect(cr, 1, 1, w - 2, h - 2, 8);
    source(cr, t.background, 1);
    c.cairo_fill(cr);
    c.cairo_select_font_face(cr, "sans", c.CAIRO_FONT_SLANT_NORMAL, c.CAIRO_FONT_WEIGHT_BOLD);
    c.cairo_set_font_size(cr, 18);
    source(cr, t.foreground, 1);
    c.cairo_move_to(cr, 12, 32);
    c.cairo_show_text(cr, "Aa");
    roundRect(cr, 46, 16, 32, 20, 5);
    source(cr, t.palette[4], 0.25);
    c.cairo_fill(cr);
    c.cairo_set_font_size(cr, 12);
    source(cr, t.palette[4], 1);
    c.cairo_move_to(cr, 54, 30);
    c.cairo_show_text(cr, "~/");
    roundRect(cr, 86, 16, 12, 20, 4);
    source(cr, t.cursor.resolve(t.foreground, t.background), 1);
    c.cairo_fill(cr);
    for (t.palette[0..8], 0..) |color, i| {
        c.cairo_arc(cr, 14 + @as(f64, @floatFromInt(i)) * 12, h - 14, 4.5, 0, 2 * std.math.pi);
        source(cr, color, 1);
        c.cairo_fill(cr);
    }
    roundRect(cr, 1, 1, w - 2, h - 2, 8);
    if (self.selected) {
        var accent: c.GdkRGBA = undefined;
        c.gtk_widget_get_color(@ptrCast(area), &accent);
        c.cairo_set_source_rgba(cr, accent.red, accent.green, accent.blue, 1);
        c.cairo_set_line_width(cr, 3);
    } else {
        source(cr, t.foreground, 0.25);
        c.cairo_set_line_width(cr, 1);
    }
    c.cairo_stroke(cr);
}

fn picked(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
    const self: *Card = @ptrCast(@alignCast(data));
    self.strip.win.selectTheme(self.strip.light, self.name);
}

fn edited(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
    const self: *Card = @ptrCast(@alignCast(data));
    Editor.open(self.strip.win, self.strip.box, self.name, self.theme);
}

fn duplicated(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
    const self: *Card = @ptrCast(@alignCast(data));
    self.strip.win.duplicateTheme(self.name, self.theme);
}

fn deleted(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
    const self: *Card = @ptrCast(@alignCast(data));
    self.strip.askDelete(self.name);
}

/// The colours the editor sets, in the order its rows list them.
const base_rows = [_][:0]const u8{ "Foreground", "Background", "Cursor Color", "Cursor Text", "Selection Color", "Selected Text" };
const ansi_names = [_][:0]const u8{ "Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White" };
const color_count = base_rows.len + 16;

/// The editor's colours as a theme shows them: each base colour as it draws, a selection the theme leaves to the terminal as the text and background swapped.
fn showing(t: Theme) [color_count]u24 {
    var out: [color_count]u24 = undefined;
    out[0] = t.foreground;
    out[1] = t.background;
    out[2] = t.cursor.resolve(t.foreground, t.background);
    out[3] = t.cursor_text.resolve(t.foreground, t.background);
    out[4] = if (t.selection_background) |s| s.resolve(t.foreground, t.background) else t.foreground;
    out[5] = if (t.selection_foreground) |s| s.resolve(t.foreground, t.background) else t.background;
    @memcpy(out[base_rows.len..], t.palette[0..16]);
    return out;
}

pub const Editor = struct {
    win: *Window,
    dialog: *c.AdwDialog,
    name: *c.GtkWidget,
    buttons: [color_count]*c.GtkWidget,
    save: *c.GtkWidget,
    revert: *c.GtkWidget,
    problem: *c.GtkWidget,
    /// The theme and name the sheet opened with, for Revert Changes and for what a colour not touched keeps.
    start: Theme,
    start_colors: [color_count]u24,
    editing: ?[]u8,
    /// The person's themes at the open, whose names are taken.
    arena: std.heap.ArenaAllocator,
    users: []const themes.User,
    sentence: [96]u8 = undefined,

    /// The sheet that is open, if any: there is one at a time.
    pub var shown: ?*Editor = null;

    pub fn open(win: *Window, over: *c.GtkWidget, editing: ?[]const u8, start: Theme) void {
        if (shown) |open_one| return c.adw_dialog_present(open_one.dialog, over);
        const self = win.alloc.create(Editor) catch return;
        const sheet = settings_ui.sheet(if (editing != null) "Edit Theme" else "New Theme", 460, "Save & Apply");
        c.adw_dialog_set_content_height(sheet.dialog, 600);
        const page = c.adw_preferences_page_new().?;

        const naming = c.adw_preferences_group_new().?;
        const name = settings_ui.entryRow("Theme Name", "");
        c.adw_preferences_group_add(@ptrCast(naming), name);
        const problem = settings_ui.problemLabel(false);
        c.adw_preferences_group_add(@ptrCast(naming), problem);
        c.adw_preferences_page_add(@ptrCast(page), @ptrCast(naming));

        const colors = c.adw_preferences_group_new().?;
        c.adw_preferences_group_set_title(@ptrCast(colors), "Colors");
        const standard = c.adw_preferences_group_new().?;
        c.adw_preferences_group_set_title(@ptrCast(standard), "ANSI Standard");
        const bright = c.adw_preferences_group_new().?;
        c.adw_preferences_group_set_title(@ptrCast(bright), "ANSI Bright");
        const have = showing(start);
        var buttons: [color_count]*c.GtkWidget = undefined;
        for (&buttons, 0..) |*button, i| {
            const row = c.adw_action_row_new().?;
            var buf: [32]u8 = undefined;
            const title: [:0]const u8 = if (i < base_rows.len) base_rows[i] else std.mem.span(g.z(&buf, ansi_names[(i - base_rows.len) % 8]));
            c.adw_preferences_row_set_title(@ptrCast(row), title.ptr);
            const dialog_colors = c.gtk_color_dialog_new().?;
            c.gtk_color_dialog_set_with_alpha(dialog_colors, 0);
            button.* = c.gtk_color_dialog_button_new(dialog_colors).?;
            c.gtk_widget_set_valign(button.*, c.GTK_ALIGN_CENTER);
            var rgba = rgbaOf(have[i]);
            c.gtk_color_dialog_button_set_rgba(@ptrCast(button.*), &rgba);
            c.adw_action_row_add_suffix(@ptrCast(row), button.*);
            const group = if (i < base_rows.len) colors else if (i < base_rows.len + 8) standard else bright;
            c.adw_preferences_group_add(@ptrCast(group), @ptrCast(row));
        }
        for ([_]*c.GtkWidget{ colors, standard, bright }) |group| c.adw_preferences_page_add(@ptrCast(page), @ptrCast(group));
        const tail = c.adw_preferences_group_new().?;
        const revert = c.gtk_button_new_with_label("Revert Changes").?;
        c.gtk_widget_set_halign(revert, c.GTK_ALIGN_CENTER);
        c.adw_preferences_group_add(@ptrCast(tail), revert);
        c.adw_preferences_page_add(@ptrCast(page), @ptrCast(tail));
        c.adw_toolbar_view_set_content(@ptrCast(sheet.toolbar), page);
        c.adw_dialog_set_child(sheet.dialog, sheet.toolbar);

        self.* = .{
            .win = win,
            .dialog = sheet.dialog,
            .name = name,
            .buttons = buttons,
            .save = sheet.save,
            .revert = revert,
            .problem = problem,
            .start = start,
            .start_colors = have,
            .editing = if (editing) |n| win.alloc.dupe(u8, n) catch null else null,
            .arena = .init(win.alloc),
            .users = &.{},
        };
        self.users = themes.userThemes(self.arena.allocator(), win.cfg.themes) catch &.{};
        self.setName(editing orelse "");
        g.connect(name, "changed", g.bind(Editor, Editor.check), self);
        for (buttons) |button| g.connect(button, "notify::rgba", g.bind3(Editor, Editor.check), self);
        g.connect(sheet.save, "clicked", &savePressed, self);
        g.connect(sheet.cancel, "clicked", &cancelPressed, self);
        g.connect(revert, "clicked", &revertPressed, self);
        c.g_object_weak_ref(@ptrCast(sheet.dialog), &finalized, self);
        shown = self;
        self.check();
        c.adw_dialog_present(sheet.dialog, over);
    }

    fn finalized(data: ?*anyopaque, _: ?*c.GObject) callconv(.c) void {
        const self: *Editor = @ptrCast(@alignCast(data));
        if (shown == self) shown = null;
        if (self.editing) |n| self.win.alloc.free(n);
        self.arena.deinit();
        self.win.alloc.destroy(self);
    }

    fn setName(self: *Editor, text: []const u8) void {
        var buf: [256]u8 = undefined;
        c.gtk_editable_set_text(@ptrCast(self.name), g.z(&buf, text));
    }

    fn nameText(self: *const Editor) []const u8 {
        return std.mem.trim(u8, g.editableText(self.name), " \t");
    }

    fn colorsNow(self: *const Editor) [color_count]u24 {
        var out: [color_count]u24 = undefined;
        for (self.buttons, &out) |button, *v| v.* = hexOf(c.gtk_color_dialog_button_get_rgba(@ptrCast(button)).*);
        return out;
    }

    pub fn dirty(self: *const Editor) bool {
        const was: []const u8 = self.editing orelse "";
        return !std.mem.eql(u8, was, self.nameText()) or !std.mem.eql(u24, &self.colorsNow(), &self.start_colors);
    }

    fn theme(self: *const Editor) Theme {
        var t = self.start;
        const now = self.colorsNow();
        for (now, self.start_colors, 0..) |v, was, i| {
            if (v == was) continue;
            switch (i) {
                0 => t.foreground = v,
                1 => t.background = v,
                2 => t.cursor = .{ .rgb = v },
                3 => t.cursor_text = .{ .rgb = v },
                4 => t.selection_background = .{ .rgb = v },
                5 => t.selection_foreground = .{ .rgb = v },
                else => {
                    t.palette[i - base_rows.len] = v;
                    t.explicit.set(i - base_rows.len);
                },
            }
        }
        return t;
    }

    fn check(self: *Editor) void {
        const bad = themes.nameProblem(self.users, self.nameText(), self.editing);
        const text: [:0]const u8 = if (bad) |p| (if (p == .empty) "" else std.mem.span(g.z(&self.sentence, p.sentence()))) else "";
        settings_ui.showCheck(self.problem, text, self.save, bad == null);
        g.setClass(self.name, "error", bad != null);
        c.gtk_widget_set_sensitive(self.revert, @intFromBool(self.dirty()));
    }

    fn revertPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Editor = @ptrCast(@alignCast(data));
        self.setName(self.editing orelse "");
        for (self.buttons, self.start_colors) |button, v| {
            var rgba = rgbaOf(v);
            c.gtk_color_dialog_button_set_rgba(@ptrCast(button), &rgba);
        }
        self.check();
    }

    fn savePressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Editor = @ptrCast(@alignCast(data));
        const name = self.nameText();
        if (themes.nameProblem(self.users, name, self.editing) != null) return;
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const t = self.theme();
        const bytes = themes.render(a, t) catch return;
        // Saved, renamed and selected as one act.
        if (!self.win.saveTheme(.{ .name = name, .text = bytes, .delete = self.editing, .light = t.isLight() })) return;
        _ = c.adw_dialog_close(self.dialog);
    }

    fn cancelPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Editor = @ptrCast(@alignCast(data));
        if (!self.dirty()) {
            _ = c.adw_dialog_close(self.dialog);
            return;
        }
        popover.confirmDialog(@ptrCast(self.dialog), .{
            .title = "Discard unsaved theme changes?",
            .cancel = "Keep Editing",
            .confirm = "Discard",
            .cancel_id = "keep",
            .confirm_id = "discard",
        }, &discardAnswered, self);
    }

    fn discardAnswered(_: *c.AdwAlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
        const self: *Editor = @ptrCast(@alignCast(data));
        if (std.mem.eql(u8, std.mem.span(response), "discard")) _ = c.adw_dialog_close(self.dialog);
    }
};
