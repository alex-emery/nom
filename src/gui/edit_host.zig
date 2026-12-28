//! The host sheet: an AdwDialog with a host's address, name and icon, as Edit Host, which has Remove Host…, or Add Remote Host, both saved on the desk's own server.
//! Building block: The host sheet.
const std = @import("std");
const g = @import("gobject.zig");
const settings_ui = @import("settings.zig");
const c = g.c;
const hosts = @import("../desk/hosts.zig");

pub const Calls = struct {
    ctx: *anyopaque,
    /// Save was pressed with checked fields; the text is the sheet's, so a
    /// caller copies what it keeps.
    save: *const fn (ctx: *anyopaque, change: hosts.Change) void,
    remove: *const fn (ctx: *anyopaque) void,
    closed: *const fn (ctx: *anyopaque) void,
};

pub const Dialog = struct {
    alloc: std.mem.Allocator,
    dialog: *c.AdwDialog,
    url: *c.GtkWidget,
    name: *c.GtkWidget,
    icon: *c.GtkWidget,
    save: *c.GtkWidget,
    problem: *c.GtkWidget,
    hint: ?*c.GtkWidget,
    kind: hosts.HostSheet,
    /// Whether the desk's own server is dialled over a socket here, so a
    /// listed socket is dialled too.
    local: bool,
    calls: Calls,
    said: bool = false,

    pub fn open(alloc: std.mem.Allocator, parent: *c.GtkWidget, kind: hosts.HostSheet, start: hosts.Change, local: bool, calls: Calls) !*Dialog {
        const self = try alloc.create(Dialog);
        errdefer alloc.destroy(self);
        const adding = kind == .add;
        const sheet = settings_ui.sheet(if (adding) "Add Remote Host" else "Edit Host", 420, if (adding) "Add" else "Save");

        const body = settings_ui.sheetBody();
        const note = c.gtk_label_new(if (adding) "Rex connects to the address and saves it on this computer." else "Changes are saved on this computer\u{2019}s Rex Server.").?;
        c.gtk_widget_add_css_class(note, "dim-label");
        c.gtk_label_set_wrap(@ptrCast(note), 1);
        c.gtk_label_set_xalign(@ptrCast(note), 0);
        c.gtk_box_append(@ptrCast(body), note);

        const list = settings_ui.boxedList(&.{});
        const url = settings_ui.entryRow("URL", start.url);
        const name = settings_ui.entryRow("Name", start.label);
        const icon = c.adw_combo_row_new().?;
        c.adw_preferences_row_set_title(@ptrCast(icon), "Icon");
        const titles = c.gtk_string_list_new(null).?;
        for (hosts.icon_titles) |title| c.gtk_string_list_append(titles, title.ptr);
        c.adw_combo_row_set_model(@ptrCast(icon), @ptrCast(titles));
        c.adw_combo_row_set_selected(@ptrCast(icon), @intCast(hosts.iconSelection(start.icon)));
        for ([_]*c.GtkWidget{ url, name, icon }) |row| c.gtk_list_box_append(@ptrCast(list), row);
        c.gtk_box_append(@ptrCast(body), list);
        const hint: ?*c.GtkWidget = if (adding) settings_ui.caption(hosts.address_hint) else null;
        if (hint) |held| c.gtk_box_append(@ptrCast(body), held);

        const problem = settings_ui.problemLabel(true);
        c.gtk_box_append(@ptrCast(body), problem);

        if (!adding) {
            const remove = c.gtk_button_new_with_label("Remove Host\u{2026}").?;
            c.gtk_widget_add_css_class(remove, "destructive-action");
            c.gtk_widget_set_halign(remove, c.GTK_ALIGN_START);
            c.gtk_box_append(@ptrCast(body), remove);
            g.connect(remove, "clicked", &removePressed, self);
        } else {
            for ([_]*c.GtkWidget{ url, name }) |row| c.adw_entry_row_set_activates_default(@ptrCast(row), 1);
            c.adw_dialog_set_default_widget(sheet.dialog, sheet.save);
            c.adw_dialog_set_focus(sheet.dialog, url);
        }
        c.adw_toolbar_view_set_content(@ptrCast(sheet.toolbar), body);
        c.adw_dialog_set_child(sheet.dialog, sheet.toolbar);

        self.* = .{ .alloc = alloc, .dialog = sheet.dialog, .url = url, .name = name, .icon = icon, .save = sheet.save, .problem = problem, .hint = hint, .kind = kind, .local = local, .calls = calls };
        g.connect(url, "changed", g.bind(Dialog, Dialog.check), self);
        g.connect(name, "changed", g.bind(Dialog, Dialog.check), self);
        g.connect(sheet.save, "clicked", &savePressed, self);
        g.connect(sheet.cancel, "clicked", g.bind(Dialog, Dialog.close), self);
        g.connect(sheet.dialog, "closed", g.bind(Dialog, Dialog.say), self);
        c.g_object_weak_ref(@ptrCast(sheet.dialog), &finalized, self);
        self.check();
        c.adw_dialog_present(sheet.dialog, parent);
        return self;
    }

    pub fn change(self: *const Dialog) hosts.Change {
        const at = c.adw_combo_row_get_selected(@ptrCast(self.icon));
        return .{ .label = g.editableText(self.name), .url = g.editableText(self.url), .icon = hosts.icon_names[@min(at, hosts.icon_names.len - 1)] };
    }

    pub fn checked(self: *const Dialog) hosts.Checked {
        return hosts.checkHost(self.kind, self.change(), self.local);
    }

    fn check(self: *Dialog) void {
        const now = self.checked();
        g.setClass(self.url, "error", now.url != null);
        g.setClass(self.name, "error", now.name != null);
        const said = now.problem() orelse "";
        settings_ui.showCheck(self.problem, said, self.save, now.ready);
        if (self.hint) |hint| c.gtk_widget_set_visible(hint, @intFromBool(said.len == 0));
    }

    pub fn close(self: *Dialog) void {
        _ = c.adw_dialog_close(self.dialog);
    }

    fn savePressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Dialog = @ptrCast(@alignCast(data));
        if (!self.checked().ready) return;
        self.calls.save(self.calls.ctx, self.change());
        self.close();
    }

    fn removePressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Dialog = @ptrCast(@alignCast(data));
        self.calls.remove(self.calls.ctx);
    }

    /// The sheet is gone, closed or not (a window destroyed under it never
    /// closes it): the struct goes with it, and the owner hears once.
    fn finalized(data: ?*anyopaque, _: ?*c.GObject) callconv(.c) void {
        const self: *Dialog = @ptrCast(@alignCast(data));
        self.say();
        self.alloc.destroy(self);
    }

    fn say(self: *Dialog) void {
        if (self.said) return;
        self.said = true;
        self.calls.closed(self.calls.ctx);
    }
};
