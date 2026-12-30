//! Settings › Integrations: the agents rex sets up, Integrate with available agents and Let agents name sessions as rex skill status reports them, and the rex skill setup and remove each switch, Update and Install Rex for Agents run.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const api = @import("../rex/api.zig");
const integrations = @import("../desk/integrations.zig");
const notice = @import("../desk/notice.zig");
const child = @import("child.zig");
const settings_ui = @import("settings.zig");
const Window = @import("window.zig").Window;

pub const Page = struct {
    win: *Window,
    box: *c.GtkWidget,
    integrate: *c.GtkWidget,
    update: *c.GtkWidget,
    naming_section: *c.GtkWidget,
    naming: *c.GtkWidget,
    agents: *c.GtkWidget,
    cancel: *c.GCancellable,
    /// The answer of the last rex skill status, in its own memory.
    arena: std.heap.ArenaAllocator,
    status: ?integrations.Status = null,
    /// A call is out: the switches wait for it.
    busy: bool = false,
    /// While the rows are set from rex's answer, no switch runs a call.
    refreshing: bool = false,
    held: struct { integrated: bool = false, naming: bool = false } = .{},
    /// The status answers read, for a test to count.
    reads: u32 = 0,

    pub fn create(win: *Window) ?*Page {
        const self = win.alloc.create(Page) catch return null;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 18).?;
        const integrate = c.adw_switch_row_new().?;
        c.adw_preferences_row_set_title(@ptrCast(integrate), "Integrate with available agents");
        c.adw_action_row_set_subtitle(@ptrCast(integrate), "Installs a Rex skill and session hooks for supported agents.");
        const update = settings_ui.button("Update");
        c.adw_action_row_add_suffix(@ptrCast(integrate), update);
        c.gtk_box_reorder_child_after(@ptrCast(c.gtk_widget_get_parent(update)), update, null);
        c.gtk_widget_set_visible(update, 0);
        const naming = c.adw_switch_row_new().?;
        c.adw_preferences_row_set_title(@ptrCast(naming), "Let agents name sessions");
        c.adw_action_row_set_subtitle(@ptrCast(naming), "Agents label the session after the task they're working on.");
        const agents = settings_ui.boxedList(&.{});
        const coding = settings_ui.section(null, "Teach Claude Code, Codex, OpenCode and Pi how to use Rex.", &.{ settings_ui.boxedList(&.{integrate}), agents });
        const naming_section = settings_ui.section("Agent Behavior", "Changes apply to new agent sessions.", &.{settings_ui.boxedList(&.{naming})});
        c.gtk_box_append(@ptrCast(box), coding);
        c.gtk_box_append(@ptrCast(box), naming_section);
        c.gtk_widget_set_visible(naming_section, 0);
        c.gtk_widget_set_visible(agents, 0);
        self.* = .{ .win = win, .box = box, .integrate = integrate, .update = update, .naming_section = naming_section, .naming = naming, .agents = agents, .cancel = c.g_cancellable_new().?, .arena = .init(win.alloc) };
        g.connect(integrate, "notify::active", &integrateToggled, self);
        g.connect(update, "clicked", &updateClicked, self);
        g.connect(naming, "notify::active", &namingToggled, self);
        g.connect(box, "destroy", &destroyed, self);
        self.setBusy(win.skill_call != null);
        self.readStatus(&statusRead);
        return self;
    }

    fn destroyed(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        c.g_cancellable_cancel(self.cancel);
        g.unref(self.cancel);
        self.arena.deinit();
        self.win.alloc.destroy(self);
    }

    fn call(self: *Page, which: integrations.Call) void {
        self.setBusy(true);
        if (self.win.runSkill(which)) return;
        self.setBusy(false);
        self.failed(integrations.failed_title, "rex can't be started.");
    }

    fn readStatus(self: *Page, done: child.Done) void {
        if (child.run(integrations.argv(.status), self.cancel, done, self)) return;
        self.setBusy(self.win.skill_call != null);
        self.failed(integrations.unread_title, "rex can't be started.");
    }

    fn setBusy(self: *Page, busy: bool) void {
        self.busy = busy;
        c.gtk_widget_set_sensitive(self.integrate, @intFromBool(!busy));
        c.gtk_widget_set_sensitive(self.naming, @intFromBool(!busy));
    }

    pub fn setUp(self: *Page) void {
        if (!self.busy) self.call(.setup);
    }

    pub fn ran(self: *Page, which: integrations.Call, ok: bool) void {
        if (ok) {
            self.held.integrated = which != .remove;
            if (which != .setup) self.held.naming = which == .setup_naming;
            self.showHeld();
        }
        self.readStatus(&settled);
    }

    fn settled(ctx: ?*anyopaque, result: child.Result) void {
        const self: *Page = @ptrCast(@alignCast(ctx));
        self.setBusy(false);
        statusRead(ctx, result);
    }

    fn statusRead(ctx: ?*anyopaque, result: child.Result) void {
        const self: *Page = @ptrCast(@alignCast(ctx));
        defer self.reads += 1;
        if (!result.exited_ok) return self.failed(integrations.unread_title, if (result.err.len > 0) result.err else "rex skill status didn't finish.");
        _ = self.arena.reset(.retain_capacity);
        self.status = api.parse(integrations.Status, self.arena.allocator(), result.out) catch return self.failed(integrations.unread_title, "rex skill status answered something nom can't read.");
        self.show();
    }

    fn failed(self: *Page, title: []const u8, why: []const u8) void {
        self.win.toasts.show(notice.integrationFailed(title, why));
        self.showHeld();
    }

    fn showHeld(self: *Page) void {
        self.refreshing = true;
        defer self.refreshing = false;
        c.adw_switch_row_set_active(@ptrCast(self.integrate), @intFromBool(self.held.integrated));
        c.gtk_widget_set_visible(self.naming_section, @intFromBool(self.held.integrated));
        c.adw_switch_row_set_active(@ptrCast(self.naming), @intFromBool(self.held.naming));
    }

    fn show(self: *Page) void {
        const status = self.status orelse return;
        self.held = .{ .integrated = integrations.integrated(status), .naming = integrations.naming(status) };
        self.showHeld();
        c.gtk_widget_set_visible(self.update, @intFromBool(integrations.outdated(status)));
        c.gtk_list_box_remove_all(@ptrCast(self.agents));
        c.gtk_widget_set_visible(self.agents, @intFromBool(status.harnesses.len > 0));
        var scratch = std.heap.ArenaAllocator.init(self.win.alloc);
        defer scratch.deinit();
        const a = scratch.allocator();
        for (status.harnesses) |h| {
            const row = c.adw_action_row_new().?;
            c.adw_preferences_row_set_title(@ptrCast(row), (a.dupeSentinel(u8, integrations.agentTitle(h.id), 0) catch return).ptr);
            const summary = integrations.summary(a, h) catch return;
            c.adw_action_row_set_subtitle(@ptrCast(row), (std.fmt.allocPrintSentinel(a, "{s}", .{summary}, 0) catch return).ptr);
            c.gtk_list_box_append(@ptrCast(self.agents), row);
        }
    }

    fn integrateToggled(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        if (self.refreshing or self.busy) return;
        self.call(if (c.adw_switch_row_get_active(@ptrCast(self.integrate)) != 0) .setup else .remove);
    }

    fn updateClicked(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        self.setUp();
    }

    fn namingToggled(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const self: *Page = @ptrCast(@alignCast(data));
        if (self.refreshing or self.busy) return;
        self.call(if (c.adw_switch_row_get_active(@ptrCast(self.naming)) != 0) .setup_naming else .setup_no_naming);
    }
};
