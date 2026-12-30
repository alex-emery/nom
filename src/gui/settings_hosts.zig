//! Settings › Remote Hosts: a row for each host rex lists, to drag into the order the sidebar follows, with Retry or Connect where each applies, an (i) that opens Edit Host, Add Remote Host…, and Forward Port… with its sheet; and the note under the SSH agent socket row, asked of ssh-add when the page shows or the setting changes.
const std = @import("std");
const g = @import("gobject.zig");
const settings_ui = @import("settings.zig");
const c = g.c;
const hosts = @import("../desk/hosts.zig");
const desk_rows = @import("../desk/rows.zig");
const actions = @import("../desk/actions.zig");
const Window = @import("window.zig").Window;
const forward = @import("../rex/forward.zig");
const forwarding = @import("../desk/forwards.zig");
const store_mod = @import("../desk/store.zig");
const ssh_tunnel = @import("../rex/ssh_tunnel.zig");
const child = @import("child.zig");

/// One host's row and what its signals need, found from its widget's place
/// in the list: the page keeps the ids in list order.
pub const Row = struct {
    id: [:0]u8,
    index: usize,
    widget: *c.GtkWidget,
};

const PortSheet = struct {
    dialog: *c.AdwDialog,
    host: store_mod.HostHandle,
    port: *c.GtkWidget,
    forward: *c.GtkWidget,
    hint: *c.GtkWidget,
    problem: *c.GtkWidget,
    rex_found: bool,
};

pub const Page = struct {
    win: *Window,
    box: *c.GtkWidget,
    list: *c.GtkWidget,
    add: *c.GtkWidget,
    forwards: *c.GtkWidget,
    forward_port: *c.GtkWidget,
    note: *c.GtkWidget,
    asked: u64 = 0,
    asking: ?*c.GCancellable = null,
    sheet: ?PortSheet = null,
    targets: std.ArrayList(desk_rows.Target) = .empty,
    fwd_print: u64 = 0,
    rows: std.ArrayList(Row) = .empty,
    /// What the rows shown were made from, so a refresh that changes
    /// nothing rebuilds nothing (and never moves a drag's row).
    print: u64 = 0,

    /// The page's widget, whose destruction ends it.
    pub fn create(win: *Window) ?*Page {
        const self = win.alloc.create(Page) catch return null;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 12).?;
        const list = settings_ui.boxedList(&.{});
        const add = c.gtk_button_new_with_label("Add Remote Host\u{2026}").?;
        c.gtk_widget_set_halign(add, c.GTK_ALIGN_END);
        c.gtk_box_append(@ptrCast(box), list);
        c.gtk_box_append(@ptrCast(box), add);
        const heading = c.gtk_label_new("Forwards").?;
        c.gtk_label_set_xalign(@ptrCast(heading), 0);
        c.gtk_widget_add_css_class(heading, "heading");
        c.gtk_box_append(@ptrCast(box), heading);
        const forwards = settings_ui.boxedList(&.{});
        c.gtk_box_append(@ptrCast(box), forwards);
        const forward_port = c.gtk_button_new_with_label("Forward Port\u{2026}").?;
        c.gtk_widget_set_halign(forward_port, c.GTK_ALIGN_END);
        c.gtk_box_append(@ptrCast(box), forward_port);
        const note = settings_ui.caption("");
        c.gtk_widget_set_margin_top(note, 6);
        c.gtk_widget_set_visible(note, 0);
        self.* = .{ .win = win, .box = box, .list = list, .add = add, .forwards = forwards, .forward_port = forward_port, .note = note };
        g.connect(add, "clicked", &addPressed, self);
        g.connect(forward_port, "clicked", &forwardPortPressed, self);
        g.connect(box, "destroy", &destroyed, self);
        g.connect(box, "map", g.bind(Page, askAgent), self);
        g.connect(box, "unmap", g.bind(Page, dropAsk), self);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.dropAsk();
        self.forget();
        self.rows.deinit(self.win.alloc);
        self.targets.deinit(self.win.alloc);
        self.win.alloc.destroy(self);
    }

    /// The ids the rows carried go; their widgets are the list's.
    fn forget(self: *Page) void {
        for (self.rows.items) |row| self.win.alloc.free(row.id);
        self.rows.clearRetainingCapacity();
    }

    fn clear(self: *Page) void {
        c.gtk_list_box_remove_all(@ptrCast(self.list));
        self.forget();
    }

    pub fn followAgent(self: *Page) void {
        if (c.gtk_widget_get_mapped(self.box) != 0 and self.agentPrint() != self.asked) self.askAgent();
    }

    fn agentPrint(self: *Page) u64 {
        return g.fingerprint(.{self.win.cfg.config.ssh.agent_socket});
    }

    fn askAgent(self: *Page) void {
        self.dropAsk();
        c.gtk_widget_set_visible(self.note, 0);
        self.asked = self.agentPrint();
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        const argv = hosts.agentCheck(ssh_tunnel.agentSocket(arena.allocator()) catch return);
        const asking = c.g_cancellable_new().?;
        self.asking = asking;
        const peek: child.Peek = .{ .on_exit = hosts.empty_agent_exit, .bytes = hosts.empty_agent_says.len + 1 };
        if (!child.runStoppable(&argv, asking, peek, &agentAnswered, self)) self.dropAsk();
    }

    fn dropAsk(self: *Page) void {
        const asking = self.asking orelse return;
        self.asking = null;
        c.g_cancellable_cancel(asking);
        g.unref(asking);
    }

    fn agentAnswered(ctx: ?*anyopaque, status: ?u8, said: []const u8) void {
        const self: *Page = @ptrCast(@alignCast(ctx));
        self.dropAsk();
        const note = hosts.agentNote(status, said, self.win.cfg.config.ssh.agent_socket.len > 0);
        g.setText(self.note, note);
        c.gtk_widget_set_visible(self.note, @intFromBool(note.len > 0));
    }

    pub fn follow(self: *Page) void {
        c.gtk_widget_set_sensitive(self.add, @intFromBool(if (self.win.store.ownHost()) |own| own.isUp() else false));
        c.gtk_widget_set_sensitive(self.forward_port, @intFromBool(actions.spec(.forward_port).needs.holds(self.win.keyCtx())));
        var arena = std.heap.ArenaAllocator.init(self.win.alloc);
        defer arena.deinit();
        self.followForwards(arena.allocator());
        const list = hosts.pageRows(arena.allocator(), self.win.store) catch return;
        const print = g.fingerprint(.{list});
        if (print == self.print and self.rows.items.len == list.len) return;
        self.print = print;
        self.clear();
        c.gtk_widget_set_visible(self.list, @intFromBool(list.len > 0));
        for (list, 0..) |r, i| self.append(r, i) catch return;
    }

    fn followForwards(self: *Page, a: std.mem.Allocator) void {
        const list = desk_rows.forwardList(a, self.win.store, self.win.ownForwards(), self.win.machine) catch return;
        var print = g.fingerprint(.{list.len});
        for (list) |fw| print = g.fingerprint(.{ print, fw.title, fw.session, fw.mine, fw.target.block.block, fw.host });
        if (print == self.fwd_print and self.targets.items.len == list.len) return;
        self.fwd_print = print;
        c.gtk_list_box_remove_all(@ptrCast(self.forwards));
        self.targets.clearRetainingCapacity();
        c.gtk_widget_set_visible(self.forwards, @intFromBool(list.len > 0));
        for (list) |fw| self.appendForward(a, fw) catch return;
    }

    fn appendForward(self: *Page, a: std.mem.Allocator, fw: desk_rows.Forward) !void {
        try self.targets.ensureUnusedCapacity(self.win.alloc, 1);
        const widget = c.adw_action_row_new().?;
        var title: [300]u8 = undefined;
        c.adw_preferences_row_set_title(@ptrCast(widget), g.escaped(&title, fw.title).ptr);
        const sub = try std.fmt.allocPrint(a, "{s} \u{b7} {s} \u{b7} {s}", .{ fw.host, fw.session, if (fw.mine) "forward" else "no client relays it" });
        var subtitle: [400]u8 = undefined;
        c.adw_action_row_set_subtitle(@ptrCast(widget), g.escaped(&subtitle, sub).ptr);
        const close = settings_ui.button("Close Forward");
        c.adw_action_row_add_suffix(@ptrCast(widget), close);
        self.targets.appendAssumeCapacity(fw.target);
        g.connect(close, "clicked", &closePressed, self);
        c.gtk_list_box_append(@ptrCast(self.forwards), widget);
    }

    fn closePressed(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const at = g.rowIndex(@ptrCast(button)) orelse return;
        if (at >= self.targets.items.len) return;
        const b = self.targets.items[at].block;
        self.win.closeForward(.{ .host = b.host, .session = b.session, .block = b.block });
    }

    fn forwardPortPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const h = self.win.shownHost() orelse self.win.store.ownHost() orelse return;
        if (!h.isUp()) return;
        const made = settings_ui.sheet("Forward Port", 420, "Forward");
        const body = settings_ui.sheetBody();
        const port = settings_ui.entryRow("Port", "");
        c.adw_entry_row_set_activates_default(@ptrCast(port), 1);
        c.gtk_box_append(@ptrCast(body), settings_ui.boxedList(&.{port}));
        const hint = settings_ui.caption(forwarding.bad_spec);
        c.gtk_box_append(@ptrCast(body), hint);
        const problem = settings_ui.problemLabel(true);
        c.gtk_box_append(@ptrCast(body), problem);
        c.adw_toolbar_view_set_content(@ptrCast(made.toolbar), body);
        c.adw_dialog_set_child(made.dialog, made.toolbar);
        c.adw_dialog_set_default_widget(made.dialog, made.save);
        c.adw_dialog_set_focus(made.dialog, port);
        self.sheet = .{ .dialog = made.dialog, .host = h.handle, .port = port, .forward = made.save, .hint = hint, .problem = problem, .rex_found = forward.Forwards.rexFound() };
        g.connect(port, "changed", g.bind(Page, checkPort), self);
        g.connect(made.save, "clicked", &sendPressed, self);
        g.connect(made.cancel, "clicked", g.bind(Page, closeSheet), self);
        g.connect(made.dialog, "closed", g.bind(Page, sheetClosed), self);
        self.checkPort();
        c.adw_dialog_present(made.dialog, self.box);
    }

    fn checkPort(self: *Page) void {
        const sheet = self.sheet orelse return;
        const h = self.win.store.host(sheet.host) orelse return self.closeSheet();
        var buf: [200]u8 = undefined;
        const now = forwarding.portCheck(&buf, g.editableText(sheet.port), sheet.rex_found, self.win.forwardSession(h) != null, hosts.shownName(h));
        g.setClass(sheet.port, "error", now.malformed);
        settings_ui.showCheck(sheet.problem, now.refusal orelse "", sheet.forward, now.ready);
        c.gtk_widget_set_visible(sheet.hint, @intFromBool(now.refusal == null));
    }

    fn sendPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const sheet = self.sheet orelse return;
        const h = self.win.store.host(sheet.host) orelse return self.closeSheet();
        const s = self.win.forwardSession(h) orelse return self.checkPort();
        if (self.win.forwardTyped(h, s, g.editableText(sheet.port))) self.closeSheet();
    }

    fn closeSheet(self: *Page) void {
        const sheet = self.sheet orelse return;
        _ = c.adw_dialog_close(sheet.dialog);
    }

    fn sheetClosed(self: *Page) void {
        self.sheet = null;
    }

    fn append(self: *Page, r: hosts.PageRow, index: usize) !void {
        const a = self.win.alloc;
        const id = try a.dupeSentinel(u8, r.id, 0);
        errdefer a.free(id);
        try self.rows.ensureUnusedCapacity(a, 1);
        const widget = c.adw_action_row_new().?;
        var title: [200]u8 = undefined;
        var subtitle: [600]u8 = undefined;
        c.adw_preferences_row_set_title(@ptrCast(widget), g.escaped(&title, r.name).ptr);
        c.adw_action_row_set_subtitle(@ptrCast(widget), subtitleOf(&subtitle, r));
        const handle = c.gtk_image_new_from_icon_name("list-drag-handle-symbolic").?;
        c.gtk_widget_add_css_class(handle, "dim-label");
        c.gtk_widget_set_tooltip_text(handle, "Drag to reorder");
        c.adw_action_row_add_prefix(@ptrCast(widget), handle);
        const overlay = c.gtk_overlay_new().?;
        c.gtk_overlay_set_child(@ptrCast(overlay), c.gtk_image_new_from_icon_name(r.icon.ptr));
        if (r.state == .couldnt_connect or r.state == .refused) {
            const dot = c.gtk_image_new_from_icon_name("media-record-symbolic").?;
            c.gtk_image_set_pixel_size(@ptrCast(dot), 8);
            c.gtk_widget_add_css_class(dot, "warning");
            c.gtk_widget_set_halign(dot, c.GTK_ALIGN_END);
            c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
            c.gtk_overlay_add_overlay(@ptrCast(overlay), dot);
        }
        c.adw_action_row_add_prefix(@ptrCast(widget), overlay);

        if (r.trying()) {
            const spinner = c.adw_spinner_new().?;
            c.gtk_widget_add_css_class(spinner, "nom-host-trying");
            c.adw_action_row_add_suffix(@ptrCast(widget), spinner);
        }
        if (r.button != .none) {
            const b = settings_ui.button(if (r.button == .retry) "Retry" else "Connect");
            g.connect(b, "clicked", &buttonPressed, self);
            c.adw_action_row_add_suffix(@ptrCast(widget), b);
        }
        const info = c.gtk_button_new_from_icon_name("dialog-information-symbolic").?;
        c.gtk_widget_add_css_class(info, "flat");
        c.gtk_widget_add_css_class(info, "circular");
        c.gtk_widget_set_valign(info, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(info, "Edit Host");
        g.connect(info, "clicked", &infoPressed, self);
        c.adw_action_row_add_suffix(@ptrCast(widget), info);

        const source = c.gtk_drag_source_new().?;
        c.gtk_drag_source_set_actions(source, c.GDK_ACTION_MOVE);
        g.connect(source, "prepare", &dragPrepare, self);
        g.connect(source, "drag-begin", &dragBegin, self);
        c.gtk_widget_add_controller(handle, @ptrCast(source));
        const target = c.gtk_drop_target_new(c.G_TYPE_STRING, c.GDK_ACTION_MOVE).?;
        g.connect(target, "drop", &dropped, self);
        g.connect(target, "enter", &entered, self);
        g.connect(target, "leave", &left, self);
        c.gtk_widget_add_controller(widget, @ptrCast(target));
        self.rows.appendAssumeCapacity(.{ .id = id, .index = index, .widget = widget });
        c.gtk_list_box_append(@ptrCast(self.list), widget);
    }

    pub fn rowAt(self: *Page, index: usize) ?Row {
        if (index >= self.rows.items.len) return null;
        return self.rows.items[index];
    }

    fn rowOf(self: *Page, widget: *c.GtkWidget) ?Row {
        return self.rowAt(g.rowIndex(widget) orelse return null);
    }

    /// The address, then " · Couldn't connect" in orange where it can't.
    fn subtitleOf(buf: []u8, r: hosts.PageRow) [*:0]const u8 {
        const escaped = g.escapedRaw(r.address);
        defer g.freeEscaped(escaped);
        const flag = r.flag();
        const text: [:0]const u8 = (if (r.trying())
            std.fmt.bufPrintSentinel(buf, "{s} \u{b7} {s}", .{ std.mem.span(escaped), flag }, 0)
        else if (flag.len > 0)
            std.fmt.bufPrintSentinel(buf, "{s} \u{b7} <span foreground=\"#e5a50a\">{s}</span>", .{ std.mem.span(escaped), flag }, 0)
        else
            std.fmt.bufPrintSentinel(buf, "{s}", .{std.mem.span(escaped)}, 0)) catch "";
        return text.ptr;
    }

    fn addPressed(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.win.openAddHost(self.box);
    }

    fn buttonPressed(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const row = self.rowOf(@ptrCast(button)) orelse return;
        self.win.pressHost(row.id, .button);
    }

    fn infoPressed(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const row = self.rowOf(@ptrCast(button)) orelse return;
        self.win.pressHost(row.id, .info);
    }

    fn dragBegin(source: *c.GtkDragSource, _: *c.GdkDrag, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const handle = c.gtk_event_controller_get_widget(@ptrCast(source)) orelse return;
        const row = self.rowOf(handle) orelse return;
        const paintable = c.gtk_widget_paintable_new(row.widget);
        defer c.g_object_unref(paintable);
        c.gtk_drag_source_set_icon(source, paintable, 0, 0);
    }

    fn dragPrepare(source: *c.GtkDragSource, _: f64, _: f64, data: ?*anyopaque) callconv(.c) ?*c.GdkContentProvider {
        const self: *Page = @ptrCast(@alignCast(data));
        const handle = c.gtk_event_controller_get_widget(@ptrCast(source)) orelse return null;
        const row = self.rowOf(handle) orelse return null;
        return c.gdk_content_provider_new_typed(c.G_TYPE_STRING, row.id.ptr);
    }

    /// Dropped on the upper half of a row, a host goes before it; on the
    /// lower half, before the next, or last.
    fn dropped(target: *c.GtkDropTarget, value: *const c.GValue, _: f64, y: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Page = @ptrCast(@alignCast(data));
        const widget = c.gtk_event_controller_get_widget(@ptrCast(target)) orelse return 0;
        const row = self.rowOf(widget) orelse return 0;
        c.gtk_widget_remove_css_class(row.widget, "nom-drop-target");
        const text = c.g_value_get_string(value) orelse return 0;
        const dragged = std.mem.span(text);
        const lower = y >= @as(f64, @floatFromInt(c.gtk_widget_get_height(row.widget))) / 2;
        const before: ?[]const u8 = if (!lower) row.id else if (row.index + 1 < self.rows.items.len) self.rows.items[row.index + 1].id else null;
        self.win.moveHost(dragged, before);
        return 1;
    }

    fn entered(target: *c.GtkDropTarget, _: f64, _: f64, data: ?*anyopaque) callconv(.c) c.GdkDragAction {
        const self: *Page = @ptrCast(@alignCast(data));
        const widget = c.gtk_event_controller_get_widget(@ptrCast(target)) orelse return c.GDK_ACTION_MOVE;
        const row = self.rowOf(widget) orelse return c.GDK_ACTION_MOVE;
        c.gtk_widget_add_css_class(row.widget, "nom-drop-target");
        return c.GDK_ACTION_MOVE;
    }

    fn left(target: *c.GtkDropTarget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        const widget = c.gtk_event_controller_get_widget(@ptrCast(target)) orelse return;
        const row = self.rowOf(widget) orelse return;
        c.gtk_widget_remove_css_class(row.widget, "nom-drop-target");
    }
};
