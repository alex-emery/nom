//! Building block: The Settings window.
//! The Settings window: its pages, Search Settings, and rows drawn from desk/settings.zig that write config.toml through Window.commit, and the Server, Remote Hosts, Shortcuts and Integrations pages their domains draw; and the boxed list, its empty words and the sheet with Cancel and save that its pages and the Edit Host sheet build from.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const os = @import("../os.zig");
const config = @import("../desk/config.zig");
const settings = @import("../desk/settings.zig");
const new_terminal = @import("../desk/new_terminal.zig");
const insert_path = @import("../desk/insert_path.zig");
const settings_hosts = @import("settings_hosts.zig");
const settings_server = @import("settings_server.zig");
const settings_diagnostics = @import("settings_diagnostics.zig");
const settings_shortcuts = @import("settings_shortcuts.zig");
const settings_integrations = @import("settings_integrations.zig");
const settings_themes = @import("settings_themes.zig");
const settings_lists = @import("settings_lists.zig");
const settings_update = @import("settings_update.zig");
const Window = @import("window.zig").Window;

fn listBox(w: *c.GtkWidget) *c.GtkListBox {
    return @ptrCast(@alignCast(w));
}

fn stackOf(w: *c.GtkWidget) *c.GtkStack {
    return @ptrCast(@alignCast(w));
}

fn escaped(comptime s: []const u8) []const u8 {
    comptime var out: []const u8 = "";
    inline for (s) |ch| out = out ++ switch (ch) {
        '&' => "&amp;",
        '<' => "&lt;",
        else => &[_]u8{ch},
    };
    return out;
}

fn z(comptime s: []const u8) [*:0]const u8 {
    return (s ++ "").ptr;
}

pub fn caption(text: [*:0]const u8) *c.GtkWidget {
    const note = c.gtk_label_new(text).?;
    c.gtk_label_set_xalign(@ptrCast(note), 0);
    c.gtk_label_set_wrap(@ptrCast(note), 1);
    c.gtk_widget_add_css_class(note, "dim-label");
    c.gtk_widget_add_css_class(note, "caption");
    return note;
}

pub fn button(label: [*:0]const u8) *c.GtkWidget {
    const b = c.gtk_button_new_with_label(label).?;
    c.gtk_widget_set_valign(b, c.GTK_ALIGN_CENTER);
    return b;
}

fn slider(min: f64, max: f64, step: f64) *c.GtkWidget {
    const scale = c.gtk_scale_new_with_range(c.GTK_ORIENTATION_HORIZONTAL, min, max, step).?;
    var at = min;
    while (at <= max) : (at += step) c.gtk_scale_add_mark(@ptrCast(scale), at, c.GTK_POS_BOTTOM, null);
    c.gtk_widget_set_size_request(scale, 224, -1);
    c.gtk_widget_set_valign(scale, c.GTK_ALIGN_CENTER);
    leaveWheelToPage(scale);
    return scale;
}

fn leaveWheelToPage(scale: *c.GtkWidget) void {
    const controllers = c.gtk_widget_observe_controllers(scale).?;
    defer g.unref(controllers);
    var i: c.guint = 0;
    while (c.g_list_model_get_item(@ptrCast(controllers), i)) |held| : (i += 1) {
        defer g.unref(held);
        if (c.g_type_check_instance_is_a(@ptrCast(@alignCast(held)), c.gtk_event_controller_scroll_get_type()) != 0) c.gtk_event_controller_set_propagation_phase(@ptrCast(held), c.GTK_PHASE_NONE);
    }
}

pub fn boxedList(rows: []const *c.GtkWidget) *c.GtkWidget {
    const list = c.gtk_list_box_new().?;
    c.gtk_list_box_set_selection_mode(@ptrCast(list), c.GTK_SELECTION_NONE);
    c.gtk_widget_add_css_class(list, "boxed-list");
    for (rows) |row| c.gtk_list_box_append(@ptrCast(list), row);
    return list;
}

pub const Sheet = struct { dialog: *c.AdwDialog, toolbar: *c.GtkWidget, cancel: *c.GtkWidget, save: *c.GtkWidget };

/// A sheet titled `title`, `width` wide, with Cancel and `save` in a
/// header without the window's buttons.
pub fn sheet(title: [*:0]const u8, width: c_int, save: [*:0]const u8) Sheet {
    const s: Sheet = .{ .dialog = c.adw_dialog_new().?, .toolbar = c.adw_toolbar_view_new().?, .cancel = c.gtk_button_new_with_label("Cancel").?, .save = c.gtk_button_new_with_label(save).? };
    c.adw_dialog_set_title(s.dialog, title);
    c.adw_dialog_set_content_width(s.dialog, width);
    const header = c.adw_header_bar_new().?;
    c.adw_header_bar_set_show_start_title_buttons(@ptrCast(header), 0);
    c.adw_header_bar_set_show_end_title_buttons(@ptrCast(header), 0);
    c.gtk_widget_add_css_class(s.save, "suggested-action");
    c.adw_header_bar_pack_start(@ptrCast(header), s.cancel);
    c.adw_header_bar_pack_end(@ptrCast(header), s.save);
    c.adw_toolbar_view_add_top_bar(@ptrCast(s.toolbar), header);
    return s;
}

pub fn sheetBody() *c.GtkWidget {
    const body = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 12).?;
    for ([_]*const fn (*c.GtkWidget, c_int) callconv(.c) void{ c.gtk_widget_set_margin_top, c.gtk_widget_set_margin_bottom, c.gtk_widget_set_margin_start, c.gtk_widget_set_margin_end }) |margin| margin(body, 12);
    return body;
}

pub fn entryRow(title: [*:0]const u8, text: []const u8) *c.GtkWidget {
    const row = c.adw_entry_row_new().?;
    c.adw_preferences_row_set_title(@ptrCast(row), title);
    var buf: [512]u8 = undefined;
    c.gtk_editable_set_text(@ptrCast(row), g.z(&buf, text[0..@min(text.len, buf.len - 1)]));
    return row;
}

pub fn problemLabel(wraps: bool) *c.GtkWidget {
    const problem = c.gtk_label_new("").?;
    c.gtk_widget_add_css_class(problem, "error");
    c.gtk_label_set_wrap(@ptrCast(problem), @intFromBool(wraps));
    c.gtk_label_set_xalign(@ptrCast(problem), 0);
    c.gtk_widget_set_visible(problem, 0);
    return problem;
}

pub fn showCheck(problem: *c.GtkWidget, said: []const u8, save: *c.GtkWidget, ready: bool) void {
    g.setText(problem, said);
    c.gtk_widget_set_visible(problem, @intFromBool(said.len > 0));
    c.gtk_widget_set_sensitive(save, @intFromBool(ready));
}

pub fn section(title: ?[*:0]const u8, note: ?[*:0]const u8, lists: []const *c.GtkWidget) *c.GtkWidget {
    const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 6).?;
    if (title) |words| {
        const heading = c.gtk_label_new(words).?;
        c.gtk_label_set_xalign(@ptrCast(heading), 0);
        c.gtk_widget_add_css_class(heading, "heading");
        c.gtk_box_append(@ptrCast(box), heading);
    }
    for (lists) |list| c.gtk_box_append(@ptrCast(box), list);
    if (note) |text| c.gtk_box_append(@ptrCast(box), caption(text));
    return box;
}

pub fn stopSearch(entry: *c.GtkWidget, _: ?*anyopaque) callconv(.c) void {
    const field: *c.GtkEditable = @ptrCast(entry);
    if (c.gtk_editable_get_text(field)[0] != 0) return c.gtk_editable_set_text(field, "");
    c.gtk_window_destroy(@ptrCast(@alignCast(c.gtk_widget_get_root(entry))));
}

const page_count = std.meta.fieldNames(settings.Page).len;
const max_hits = 50;

fn homeDir() []const u8 {
    return std.mem.span(os.getenv("HOME") orelse return "");
}

const Lookup = struct {
    settings: *Settings,
    arena: std.heap.ArenaAllocator,
    typed: []const u8 = "",
    path: []const u8 = "",

    fn end(self: *Lookup) void {
        const alloc = self.arena.child_allocator;
        self.arena.deinit();
        alloc.destroy(self);
    }
};

/// One Settings window, as Rex.app's: its pages in a sidebar under Search
/// Settings, and every row drawn from desk/settings.zig. A row writes its
/// one line of config.toml through Window.commit and shows what the file
/// holds after every load, so a hand edit moves it.
pub const Settings = struct {
    win: *Window,
    window: *c.GtkWidget,
    content: *c.AdwNavigationPage,
    search: *c.GtkWidget,
    sidebar: *c.GtkWidget,
    stack: *c.GtkWidget,
    results: *c.GtkWidget,
    /// The page showing, or to show once a search ends.
    shown: settings.Page = .general,
    /// The pages that have rows, as the sidebar lists them.
    listed: [page_count]settings.Page = undefined,
    listed_count: usize = 0,
    widgets: [settings.rows.len]?*c.GtkWidget = @splat(null),
    /// The rows the search found, in the order its results list shows them.
    found: [max_hits]u16 = undefined,
    found_count: usize = 0,
    /// The theme slots' cards: light, then dark.
    strips: [2]?*settings_themes.Strip = .{ null, null },
    /// While rows are set from the file, none of their handlers commits.
    refreshing: bool = false,
    /// What a row sets besides itself: a set's members, a family row's button.
    parts: [settings.rows.len][std.meta.fieldNames(config.Where).len]?*c.GtkWidget = @splat(@splat(null)),
    /// The pages connection draws; each follows the store, not the file.
    hosts_page: ?*settings_hosts.Page = null,
    server_page: ?*settings_server.Page = null,
    shortcuts_page: ?*settings_shortcuts.Page = null,
    integrations_page: ?*settings_integrations.Page = null,
    fallbacks: ?*settings_lists.Fallbacks = null,
    trusted: ?*settings_lists.Trusted = null,
    update_row: ?*settings_update.Row = null,
    diagnostics_page: ?*settings_diagnostics.Page = null,
    /// The Server page's clock: its uptime moves between store changes.
    tick: c.guint = 0,
    folder_lookup: *c.GCancellable,

    pub fn open(win: *Window) ?*Settings {
        const self = win.alloc.create(Settings) catch return null;
        const window = c.adw_window_new().?;
        self.* = .{
            .win = win,
            .window = window,
            .content = undefined,
            .search = c.gtk_search_entry_new().?,
            .sidebar = c.gtk_list_box_new().?,
            .stack = c.gtk_stack_new().?,
            .results = c.gtk_list_box_new().?,
            .folder_lookup = c.g_cancellable_new().?,
        };
        c.gtk_window_set_title(@ptrCast(window), "Settings");
        c.gtk_widget_add_css_class(window, "nom-settings");
        c.gtk_window_set_default_size(@ptrCast(window), 860, 640);
        c.gtk_window_set_transient_for(@ptrCast(window), @ptrCast(win.window));
        c.gtk_window_set_destroy_with_parent(@ptrCast(window), 1);
        const escape = c.gtk_shortcut_controller_new().?;
        c.gtk_shortcut_controller_add_shortcut(@ptrCast(escape), c.gtk_shortcut_new(c.gtk_keyval_trigger_new(c.GDK_KEY_Escape, 0), c.gtk_callback_action_new(&escapePressed, self, null)));
        c.gtk_widget_add_controller(window, escape);
        self.build();
        self.refresh();
        self.follow();
        self.tick = c.g_timeout_add_seconds(5, &ticked, self);
        g.connect(window, "destroy", &destroyed, self);
        c.gtk_window_present(@ptrCast(window));
        return self;
    }

    pub fn present(self: *Settings) void {
        c.gtk_window_present(@ptrCast(self.window));
    }

    pub fn close(self: *Settings) void {
        c.gtk_window_destroy(@ptrCast(self.window));
    }

    fn escapePressed(_: [*c]c.GtkWidget, _: ?*c.GVariant, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Settings = @ptrCast(@alignCast(data));
        self.close();
        return 1;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Settings = @ptrCast(@alignCast(data));
        self.win.settings = null;
        if (self.tick != 0) _ = c.g_source_remove(self.tick);
        c.g_cancellable_cancel(self.folder_lookup);
        g.unref(self.folder_lookup);
        self.win.alloc.destroy(self);
    }

    fn build(self: *Settings) void {
        const search: *c.GtkSearchEntry = @ptrCast(self.search);
        c.gtk_search_entry_set_placeholder_text(search, "Search Settings");
        c.gtk_widget_set_margin_start(self.search, 8);
        c.gtk_widget_set_margin_end(self.search, 8);
        c.gtk_widget_set_margin_bottom(self.search, 6);
        g.connect(self.search, "search-changed", &searched, self);
        g.connect(self.search, "stop-search", &stopSearch, null);
        g.connect(self.search, "activate", &searchActivated, self);
        c.gtk_widget_add_css_class(self.sidebar, "navigation-sidebar");
        g.connect(self.sidebar, "row-selected", &pageSelected, self);

        const side_box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_box_append(@ptrCast(side_box), self.search);
        const side_scroll = c.gtk_scrolled_window_new().?;
        c.gtk_scrolled_window_set_child(@ptrCast(side_scroll), self.sidebar);
        c.gtk_widget_set_vexpand(side_scroll, 1);
        c.gtk_box_append(@ptrCast(side_box), side_scroll);
        const side_tools = c.adw_toolbar_view_new().?;
        c.adw_toolbar_view_add_top_bar(@ptrCast(side_tools), c.adw_header_bar_new());
        c.adw_toolbar_view_set_content(@ptrCast(side_tools), side_box);
        const side_page = c.adw_navigation_page_new(side_tools, "Settings").?;

        inline for (comptime std.meta.fieldNames(settings.Page)) |name| self.addPage(@field(settings.Page, name));
        self.addResults();
        const content_tools = c.adw_toolbar_view_new().?;
        c.adw_toolbar_view_add_top_bar(@ptrCast(content_tools), c.adw_header_bar_new());
        c.adw_toolbar_view_set_content(@ptrCast(content_tools), self.stack);
        self.content = c.adw_navigation_page_new(content_tools, "General").?;
        const split = c.adw_navigation_split_view_new().?;
        c.adw_navigation_split_view_set_sidebar(@ptrCast(split), side_page);
        c.adw_navigation_split_view_set_content(@ptrCast(split), self.content);
        c.adw_window_set_content(@ptrCast(self.window), split);
        self.shown = self.listed[0];
        c.gtk_list_box_select_row(listBox(self.sidebar), c.gtk_list_box_get_row_at_index(listBox(self.sidebar), 0));
    }

    /// A page of its rows, grouped as the catalogue orders them.
    fn addPage(self: *Settings, comptime page: settings.Page) void {
        @setEvalBranchQuota(100_000);
        const prefs = c.adw_preferences_page_new().?;
        var group: ?*c.GtkWidget = null;
        var last: []const u8 = "";
        inline for (settings.rows, 0..) |row, i| if (row.page == page) {
            if (group == null or !std.mem.eql(u8, last, row.group)) {
                group = c.adw_preferences_group_new().?;
                c.adw_preferences_group_set_title(@ptrCast(group.?), z(comptime escaped(row.group)));
                c.adw_preferences_page_add(@ptrCast(prefs), @ptrCast(group.?));
                last = row.group;
            }
            const widget = self.makeRow(row, i);
            self.widgets[i] = widget;
            c.adw_preferences_group_add(@ptrCast(group.?), widget);
            if (comptime settings.kindOf(row) == .text or settings.kindOf(row) == .color) {
                const problem = problemLabel(false);
                c.gtk_widget_set_margin_top(problem, 6);
                c.adw_preferences_group_add(@ptrCast(group.?), problem);
                self.parts[i][0] = problem;
                g.connect(widget, "changed", &Bind(i).retyped, self);
            }
            if (comptime std.mem.eql(u8, row.key, "ssh.agent_socket")) if (self.hosts_page) |p| c.adw_preferences_group_add(@ptrCast(group.?), p.note);
        };
        _ = c.gtk_stack_add_named(stackOf(self.stack), prefs, z(@tagName(page)));
        const entry = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 10).?;
        c.gtk_widget_set_margin_top(entry, 8);
        c.gtk_widget_set_margin_bottom(entry, 8);
        c.gtk_box_append(@ptrCast(entry), c.gtk_image_new_from_icon_name(settings.pageIcon(page).ptr));
        c.gtk_box_append(@ptrCast(entry), c.gtk_label_new(z(settings.pageTitle(page))));
        c.gtk_list_box_append(listBox(self.sidebar), entry);
        self.listed[self.listed_count] = page;
        self.listed_count += 1;
    }

    fn addResults(self: *Settings) void {
        c.gtk_list_box_set_selection_mode(listBox(self.results), c.GTK_SELECTION_NONE);
        c.gtk_widget_add_css_class(self.results, "boxed-list");
        g.connect(self.results, "row-activated", &resultChosen, self);
        const clamp = c.adw_clamp_new().?;
        c.adw_clamp_set_child(@ptrCast(clamp), self.results);
        c.gtk_widget_set_margin_top(clamp, 18);
        c.gtk_widget_set_margin_bottom(clamp, 18);
        c.gtk_widget_set_valign(clamp, c.GTK_ALIGN_START);
        const scroll = c.gtk_scrolled_window_new().?;
        c.gtk_scrolled_window_set_child(@ptrCast(scroll), clamp);
        _ = c.gtk_stack_add_named(stackOf(self.stack), scroll, "results");
        const none = c.adw_status_page_new().?;
        c.adw_status_page_set_title(@ptrCast(none), "No Results");
        c.adw_status_page_set_icon_name(@ptrCast(none), "edit-find-symbolic");
        _ = c.gtk_stack_add_named(stackOf(self.stack), none, "none");
    }

    fn showPage(self: *Settings, page: settings.Page) void {
        self.shown = page;
        c.adw_navigation_page_set_title(self.content, settings.pageTitle(page).ptr);
        if (c.gtk_editable_get_text(@ptrCast(self.search))[0] == 0) c.gtk_stack_set_visible_child_name(stackOf(self.stack), @tagName(page));
    }

    fn pageSelected(_: *c.GtkListBox, row: ?*c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Settings = @ptrCast(@alignCast(data));
        const held = row orelse return;
        const index: usize = @intCast(c.gtk_list_box_row_get_index(held));
        if (index >= self.listed_count) return;
        // Choosing a page ends a search, as choosing a result does.
        c.gtk_editable_set_text(@ptrCast(self.search), "");
        self.showPage(self.listed[index]);
    }

    /// Typing in Search Settings lists the rows it finds, each as its title
    /// over "Page › Group"; none says No Results; an empty field shows the
    /// page that was showing.
    fn searched(_: *c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *Settings = @ptrCast(@alignCast(data));
        const text = g.editableText(self.search);
        if (text.len == 0) return self.showPage(self.shown);
        c.gtk_list_box_remove_all(listBox(self.results));
        var hits: [max_hits]settings.Hit = undefined;
        const list = settings.search(text, &hits);
        self.found_count = list.len;
        for (list, 0..) |hit, i| {
            self.found[i] = hit.row;
            const row = settings.rows[hit.row];
            var buf: [160]u8 = undefined;
            const where = std.fmt.bufPrintSentinel(&buf, "{s} \u{203a} {s}", .{ settings.pageTitle(row.page), row.group }, 0) catch continue;
            var title: [160]u8 = undefined;
            const name = std.fmt.bufPrintSentinel(&title, "{s}", .{row.title}, 0) catch continue;
            const found = c.adw_action_row_new().?;
            c.adw_preferences_row_set_title(@ptrCast(found), name.ptr);
            const markup = g.escapedRaw(where);
            defer g.freeEscaped(markup);
            c.adw_action_row_set_subtitle(@ptrCast(found), markup);
            c.gtk_list_box_row_set_activatable(@ptrCast(found), 1);
            c.gtk_list_box_append(listBox(self.results), found);
        }
        c.gtk_stack_set_visible_child_name(stackOf(self.stack), if (list.len == 0) "none" else "results");
    }

    fn searchActivated(_: *c.GtkSearchEntry, data: ?*anyopaque) callconv(.c) void {
        const self: *Settings = @ptrCast(@alignCast(data));
        if (c.gtk_widget_get_mapped(self.results) == 0) return;
        const first = c.gtk_list_box_get_row_at_index(listBox(self.results), 0) orelse return;
        _ = c.gtk_widget_grab_focus(@ptrCast(first));
    }

    /// Choosing a result shows its page, selects it in the sidebar, ends the
    /// search and focuses the row.
    fn resultChosen(_: *c.GtkListBox, row: *c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Settings = @ptrCast(@alignCast(data));
        const index: usize = @intCast(c.gtk_list_box_row_get_index(row));
        if (index >= self.found_count) return;
        self.showRow(self.found[index]);
    }

    pub fn showRow(self: *Settings, at: usize) void {
        self.selectPage(settings.rows[at].page);
        const widget = self.widgets[at] orelse return;
        _ = c.gtk_widget_grab_focus(widget);
        g.reveal(widget);
    }

    pub fn selectPage(self: *Settings, page: settings.Page) void {
        c.gtk_editable_set_text(@ptrCast(self.search), "");
        self.showPage(page);
        for (self.listed[0..self.listed_count], 0..) |held, i| if (held == page) {
            c.gtk_list_box_select_row(listBox(self.sidebar), c.gtk_list_box_get_row_at_index(listBox(self.sidebar), @intCast(i)));
        };
    }

    pub fn follow(self: *Settings) void {
        if (self.hosts_page) |p| p.follow();
        if (self.server_page) |p| p.follow();
        if (self.shortcuts_page) |p| p.follow();
        if (self.fallbacks) |p| p.follow();
        if (self.trusted) |p| p.follow();
        if (self.update_row) |p| p.follow();
    }

    fn ticked(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Settings = @ptrCast(@alignCast(data));
        self.follow();
        return 1;
    }

    pub fn refresh(self: *Settings) void {
        self.refreshing = true;
        defer self.refreshing = false;
        inline for (settings.rows, 0..) |row, i| self.setRow(row, i);
        if (self.hosts_page) |p| p.followAgent();
        if (self.fallbacks) |p| p.follow();
    }

    fn makeRow(self: *Settings, comptime row: settings.Row, comptime i: usize) *c.GtkWidget {
        const B = Bind(i);
        switch (comptime settings.kindOf(row)) {
            .toggle => {
                const w = c.adw_switch_row_new().?;
                titled(w, row);
                g.connect(w, "notify::active", &B.toggled, self);
                return w;
            },
            .choice => {
                const w = c.adw_combo_row_new().?;
                titled(w, row);
                const model = c.gtk_string_list_new(null).?;
                inline for (row.labels) |label| c.gtk_string_list_append(model, z(label));
                c.adw_combo_row_set_model(@ptrCast(w), @ptrCast(model));
                g.connect(w, "notify::selected", &B.chosen, self);
                g.connect(c.gtk_widget_get_template_child(w, c.adw_combo_row_get_type(), "popover"), "map", &openOnTicked, w);
                return w;
            },
            .count => {
                const range = comptime config.rangeOfSetting(row.key);
                const w = c.adw_spin_row_new_with_range(@floatFromInt(range[0]), @floatFromInt(range[1]), 1).?;
                titled(w, row);
                g.connect(w, "notify::value", &B.counted, self);
                return w;
            },
            .points => {
                const w = c.adw_spin_row_new_with_range(@floatFromInt(config.Points.min / 2), @floatFromInt(config.Points.max / 2), 0.5).?;
                c.adw_spin_row_set_digits(@ptrCast(w), 1);
                titled(w, row);
                g.connect(w, "notify::value", &B.points, self);
                return w;
            },
            .slider => {
                const w = c.adw_action_row_new().?;
                titled(w, row);
                const scale = slider((config.Thickness{ .quarters = config.Thickness.min }).px(), (config.Thickness{ .quarters = config.Thickness.max }).px(), 0.25);
                const says = c.gtk_label_new(null).?;
                c.gtk_label_set_width_chars(@ptrCast(says), 7);
                c.gtk_label_set_xalign(@ptrCast(says), 1);
                for ([_]*c.GtkWidget{ scale, says }, 0..) |part, at| {
                    c.adw_action_row_add_suffix(@ptrCast(w), part);
                    self.parts[i][at] = part;
                }
                c.adw_action_row_set_activatable_widget(@ptrCast(w), scale);
                g.connect(scale, "change-value", &B.slid, self);
                return w;
            },
            .text, .color => {
                const w = c.adw_entry_row_new().?;
                titled(w, row);
                showValueAtEnd(w, z(row.title));
                c.adw_entry_row_set_show_apply_button(@ptrCast(w), 1);
                c.gtk_widget_set_tooltip_text(w, z(row.subtitle));
                g.connect(w, "apply", &B.applied, self);
                return w;
            },
            .family => {
                const w = c.adw_action_row_new().?;
                titled(w, row);
                const dialog = c.gtk_font_dialog_new().?;
                c.gtk_font_dialog_set_filter(dialog, @as(*c.GtkFilter, @ptrCast(@alignCast(c.gtk_custom_filter_new(&monospace, null, null)))));
                const picker = c.gtk_font_dialog_button_new(dialog).?;
                c.gtk_font_dialog_button_set_level(@ptrCast(picker), c.GTK_FONT_LEVEL_FAMILY);
                c.gtk_widget_set_valign(picker, c.GTK_ALIGN_CENTER);
                c.adw_action_row_add_suffix(@ptrCast(w), picker);
                g.connect(picker, "notify::font-desc", &B.fonted, self);
                self.parts[i][0] = picker;
                return w;
            },
            .theme_slot => {
                const light = comptime std.mem.eql(u8, row.key, "theme.light");
                const strip = settings_themes.Strip.create(self.win, light) orelse return c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                self.strips[if (light) 0 else 1] = strip;
                return strip.box;
            },
            .set => {
                const w = c.adw_expander_row_new().?;
                titled(w, row);
                inline for (row.labels, 0..) |label, j| {
                    const member = c.adw_switch_row_new().?;
                    c.adw_preferences_row_set_title(@ptrCast(member), z(label));
                    c.adw_expander_row_add_row(@ptrCast(w), member);
                    g.connect(member, "notify::active", &B.Member(j).toggled, self);
                    self.parts[i][j] = member;
                }
                return w;
            },
            .custom => switch (comptime row.custom) {
                .none => unreachable,
                .app_version => {
                    self.update_row = settings_update.Row.create(self.win);
                    return if (self.update_row) |p| p.row else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .import_theme => {
                    const w = c.adw_action_row_new().?;
                    titled(w, row);
                    const import = button("Import");
                    c.adw_action_row_add_suffix(@ptrCast(w), import);
                    g.connect(import, "clicked", &B.import, self);
                    return w;
                },
                .remote_hosts => {
                    self.hosts_page = settings_hosts.Page.create(self.win);
                    return if (self.hosts_page) |p| p.box else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .server => {
                    self.server_page = settings_server.Page.create(self.win);
                    return if (self.server_page) |p| p.box else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .diagnostics => {
                    self.diagnostics_page = settings_diagnostics.Page.create(self.win);
                    return if (self.diagnostics_page) |p| p.list else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .shortcuts => {
                    self.shortcuts_page = settings_shortcuts.Page.create(self.win);
                    return if (self.shortcuts_page) |p| p.box else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .fallback_fonts => {
                    self.fallbacks = settings_lists.Fallbacks.create(self.win);
                    return if (self.fallbacks) |p| p.row else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .trusted_links => {
                    self.trusted = settings_lists.Trusted.create(self.win);
                    return if (self.trusted) |p| p.box else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
                .integrations => {
                    self.integrations_page = settings_integrations.Page.create(self.win);
                    return if (self.integrations_page) |p| p.box else c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
                },
            },
        }
    }

    fn titled(w: *c.GtkWidget, comptime row: settings.Row) void {
        c.adw_preferences_row_set_title(@ptrCast(w), z(row.title));
        if (row.subtitle.len > 0 and comptime settings.kindOf(row) != .text and settings.kindOf(row) != .color) {
            if (c.g_type_check_instance_is_a(@ptrCast(w), c.adw_action_row_get_type()) != 0) c.adw_action_row_set_subtitle(@ptrCast(w), z(row.subtitle));
            if (c.g_type_check_instance_is_a(@ptrCast(w), c.adw_expander_row_get_type()) != 0) c.adw_expander_row_set_subtitle(@ptrCast(w), z(row.subtitle));
        }
    }

    /// An entry row hides its value under a title that turns small. Here the
    /// title stays in front, and the row's own empty title says Default.
    fn showValueAtEnd(w: *c.GtkWidget, title: [*:0]const u8) void {
        c.adw_entry_row_add_prefix(@ptrCast(w), c.gtk_label_new(title));
        const kind = c.adw_entry_row_get_type();
        const empty = c.gtk_widget_get_template_child(w, kind, "empty_title");
        c.gtk_label_set_label(@ptrCast(@alignCast(empty)), "Default");
        c.gtk_widget_set_halign(@ptrCast(@alignCast(empty)), c.GTK_ALIGN_END);
        c.gtk_widget_set_visible(@ptrCast(@alignCast(c.gtk_widget_get_template_child(w, kind, "title"))), 0);
        c.gtk_editable_set_alignment(@ptrCast(w), 1);
        c.gtk_accessible_update_property(@ptrCast(@alignCast(c.gtk_widget_get_template_child(w, kind, "text"))), c.GTK_ACCESSIBLE_PROPERTY_LABEL, title, @as(c_int, -1));
    }

    fn openOnTicked(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const row: *c.GtkWidget = @ptrCast(@alignCast(data));
        const list = c.gtk_widget_get_template_child(row, c.adw_combo_row_get_type(), "list");
        c.gtk_list_view_scroll_to(@ptrCast(@alignCast(list)), c.adw_combo_row_get_selected(@ptrCast(row)), c.GTK_LIST_SCROLL_FOCUS, null);
    }

    fn monospace(item: ?*anyopaque, _: ?*anyopaque) callconv(.c) c.gboolean {
        return c.pango_font_family_is_monospace(@ptrCast(@alignCast(item)));
    }

    fn setRow(self: *Settings, comptime row: settings.Row, comptime i: usize) void {
        const w = self.widgets[i] orelse return;
        const cfg = &self.win.cfg.config;
        switch (comptime settings.kindOf(row)) {
            .toggle => c.adw_switch_row_set_active(@ptrCast(w), @intFromBool(config.get(row.key, cfg))),
            .choice => c.adw_combo_row_set_selected(@ptrCast(w), @backingInt(config.get(row.key, cfg))),
            .count => c.adw_spin_row_set_value(@ptrCast(w), @floatFromInt(config.get(row.key, cfg))),
            .points => c.adw_spin_row_set_value(@ptrCast(w), @as(f64, @floatFromInt(config.get(row.key, cfg).halves)) / 2),
            .slider => {
                const thickness = config.get(row.key, cfg);
                c.gtk_range_set_value(@ptrCast(self.parts[i][0].?), thickness.px());
                var buf: [16]u8 = undefined;
                g.setText(self.parts[i][1].?, std.fmt.bufPrint(&buf, "{f} px", .{thickness}) catch return);
            },
            .text, .color => {
                if (config.Value(row.key) == ?[]const [:0]const u8) return self.setCommand(w, config.get(row.key, cfg));
                var buf: [1100]u8 = undefined;
                const text = settings.textOf(config.Value(row.key), config.get(row.key, cfg), &buf);
                var z_buf: [1101]u8 = undefined;
                const shown = std.fmt.bufPrintSentinel(&z_buf, "{s}", .{text}, 0) catch return;
                showText(w, shown);
            },
            .family => {
                const desc = c.pango_font_description_from_string(config.get(row.key, cfg)[0].ptr);
                defer c.pango_font_description_free(desc);
                c.gtk_font_dialog_button_set_font_desc(@ptrCast(self.parts[i][0].?), desc);
            },
            .theme_slot => self.setSlot(row),
            .set => {
                const held = config.get(row.key, cfg);
                inline for (0..row.labels.len) |j| c.adw_switch_row_set_active(@ptrCast(self.parts[i][j].?), @intFromBool(held.has(@fromBackingInt(@intCast(j)))));
            },
            .custom => {},
        }
    }

    fn setCommand(self: *Settings, w: *c.GtkWidget, command: ?[]const [:0]const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        showText(w, new_terminal.commandText(arena.allocator(), command orelse &.{}) catch return);
    }

    fn showText(w: *c.GtkWidget, text: [:0]const u8) void {
        if (unapplied(w) or c.gtk_widget_has_css_class(w, "error") != 0 or std.mem.eql(u8, g.editableText(w), text)) return;
        c.gtk_editable_set_text(@ptrCast(w), text.ptr);
        const entry: *c.AdwEntryRow = @ptrCast(w);
        c.adw_entry_row_set_show_apply_button(entry, 0);
        c.adw_entry_row_set_show_apply_button(entry, 1);
    }

    fn unapplied(w: *c.GtkWidget) bool {
        const apply = c.gtk_widget_get_template_child(w, c.adw_entry_row_get_type(), "apply_button");
        return c.gtk_widget_get_child_visible(@ptrCast(@alignCast(apply))) != 0;
    }

    fn setSlot(self: *Settings, comptime row: settings.Row) void {
        if (self.strips[if (comptime std.mem.eql(u8, row.key, "theme.light")) 0 else 1]) |strip| strip.show();
    }

    /// One row's signal handlers, instantiated for its place in the catalogue.
    fn Bind(comptime i: usize) type {
        const row = settings.rows[i];
        return struct {
            fn self(data: ?*anyopaque) ?*Settings {
                const s: *Settings = @ptrCast(@alignCast(data));
                return if (s.refreshing) null else s;
            }

            fn toggled(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                s.win.commit(row.key, c.adw_switch_row_get_active(@ptrCast(obj)) != 0);
            }

            fn chosen(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                const at = c.adw_combo_row_get_selected(@ptrCast(obj));
                if (at >= row.labels.len) return;
                s.win.commit(row.key, @as(config.Value(row.key), @fromBackingInt(@intCast(at))));
            }

            fn counted(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                const T = config.Value(row.key);
                s.win.commit(row.key, @as(T, @intFromFloat(@round(c.adw_spin_row_get_value(@ptrCast(obj))))));
            }

            fn points(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                s.win.commit(row.key, .{ .halves = @intFromFloat(@round(2 * c.adw_spin_row_get_value(@ptrCast(obj)))) });
            }

            fn slid(_: *c.GtkRange, _: c.GtkScrollType, value: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
                const s = self(data) orelse return 1;
                const step = config.Thickness.nearest(value);
                if (!std.meta.eql(step, config.get(row.key, &s.win.cfg.config))) s.win.commit(row.key, step);
                return 1;
            }

            fn applied(obj: *c.GObject, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                const T = config.Value(row.key);
                const typed = std.mem.trim(u8, g.editableText(obj), " \t");
                if (T == ?[]const [:0]const u8 and typed.len > 0) return split(s, typed);
                if (comptime std.mem.eql(u8, row.key, "terminal.default_folder")) if (typed.len > 0) return lookUp(s, typed);
                if (comptime !settings.checked(row)) if (settings.problem(i, typed)) |why| return refuse(s, why);
                var arena = std.heap.ArenaAllocator.init(s.win.alloc);
                defer arena.deinit();
                s.win.commitText(row.key, settings.written(arena.allocator(), row.key, typed) catch return);
                if (typed.len == 0) s.refresh();
            }

            fn split(s: *Settings, typed: []const u8) void {
                var arena = std.heap.ArenaAllocator.init(s.win.alloc);
                defer arena.deinit();
                const a = arena.allocator();
                const line = a.dupeSentinel(u8, typed, 0) catch return;
                var argc: c_int = 0;
                var argv: [*c][*c]u8 = null;
                if (c.g_shell_parse_argv(line.ptr, &argc, &argv, null) == 0) return refuse(s, new_terminal.command_unreadable);
                defer c.g_strfreev(argv);
                if (argv[0][0] == 0) return refuse(s, new_terminal.command_unreadable);
                const command = a.alloc([:0]const u8, @intCast(argc)) catch return;
                for (command, 0..) |*argument, n| argument.* = std.mem.span(argv[n]);
                s.win.commit(row.key, command);
            }

            fn lookUp(s: *Settings, typed: []const u8) void {
                const job = s.win.alloc.create(Lookup) catch return;
                job.* = .{ .settings = s, .arena = .init(s.win.alloc) };
                const a = job.arena.allocator();
                job.typed = a.dupe(u8, typed) catch return job.end();
                job.path = if (std.mem.eql(u8, typed, "~")) homeDir() else new_terminal.defaultFolder(a, job.typed) catch return job.end();
                if (job.path.len == 0) {
                    job.end();
                    return refuse(s, new_terminal.folder_missing);
                }
                const file = c.g_file_new_for_path((a.dupeSentinel(u8, job.path, 0) catch return job.end()).ptr);
                defer c.g_object_unref(file);
                c.g_file_query_info_async(file, c.G_FILE_ATTRIBUTE_STANDARD_TYPE, c.G_FILE_QUERY_INFO_NONE, c.G_PRIORITY_DEFAULT, s.folder_lookup, &lookedUp, job);
            }

            fn lookedUp(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
                const job: *Lookup = @ptrCast(@alignCast(data));
                defer job.end();
                var err: ?*c.GError = null;
                const info = c.g_file_query_info_finish(@ptrCast(source), result, &err);
                defer if (info) |found| c.g_object_unref(found);
                defer if (err) |e| c.g_error_free(e);
                if (err) |e| if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
                const s = job.settings;
                if (!std.mem.eql(u8, std.mem.trim(u8, g.editableText(s.widgets[i].?), " \t"), job.typed)) return;
                if (info == null or c.g_file_info_get_file_type(info) != c.G_FILE_TYPE_DIRECTORY) return refuse(s, new_terminal.folder_missing);
                s.win.commit(row.key, insert_path.tilde(job.arena.allocator(), homeDir(), job.path) catch return);
            }

            fn refuse(s: *Settings, said: []const u8) void {
                c.gtk_widget_add_css_class(s.widgets[i].?, "error");
                g.setText(s.parts[i][0].?, said);
                c.gtk_widget_set_visible(s.parts[i][0].?, 1);
            }

            fn retyped(_: *c.GObject, data: ?*anyopaque) callconv(.c) void {
                const s: *Settings = @ptrCast(@alignCast(data));
                c.gtk_widget_remove_css_class(s.widgets[i].?, "error");
                c.gtk_widget_set_visible(s.parts[i][0].?, 0);
            }

            /// A chosen family leads the list and the fallbacks the file has stay after it.
            fn fonted(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                const s = self(data) orelse return;
                const desc = c.gtk_font_dialog_button_get_font_desc(@ptrCast(obj)) orelse return;
                const family = c.pango_font_description_get_family(desc) orelse return;
                const old = config.get(row.key, &s.win.cfg.config);
                var arena = std.heap.ArenaAllocator.init(s.win.alloc);
                defer arena.deinit();
                const a = arena.allocator();
                const list = a.alloc([:0]const u8, @max(old.len, 1)) catch return;
                list[0] = std.fmt.allocPrintSentinel(a, "{s}", .{std.mem.span(family)}, 0) catch return;
                for (old[@min(1, old.len)..], 1..) |held, at| list[at] = held;
                s.win.commit(row.key, list);
            }

            fn import(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
                const s: *Settings = @ptrCast(@alignCast(data));
                s.win.run(.{ .action = .theme_import });
            }

            fn Member(comptime j: usize) type {
                return struct {
                    fn toggled(obj: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
                        const s = self(data) orelse return;
                        var held = config.get(row.key, &s.win.cfg.config);
                        const where: config.Where = @fromBackingInt(@intCast(j));
                        if (c.adw_switch_row_get_active(@ptrCast(obj)) != 0) held.set.insert(where) else held.set.remove(where);
                        s.win.commit(row.key, held);
                    }
                };
            }
        };
    }
};
