//! Desktop notifications through GLib: post, withdraw, and the action a click runs.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;

/// GLib sends notifications over the session bus; without one there is
/// no notification service to reach.
fn reachable(app: *c.AdwApplication) bool {
    return c.g_application_get_dbus_connection(@ptrCast(app)) != null;
}

/// How many notifications nom has posted, whether a service was there to
/// show them or not: the window tests count them, having no session bus.
pub var posted: usize = 0;
pub var withdrawn: usize = 0;

pub fn post(app: *c.AdwApplication, id: [:0]const u8, title: []const u8, body: []const u8, target: [:0]const u8) void {
    posted += 1;
    if (!reachable(app)) return;
    var tb: [256]u8 = undefined;
    var bb: [512]u8 = undefined;
    const t = std.fmt.bufPrintSentinel(&tb, "{s}", .{title[0..@min(title.len, tb.len - 1)]}, 0) catch return;
    const b = std.fmt.bufPrintSentinel(&bb, "{s}", .{body[0..@min(body.len, bb.len - 1)]}, 0) catch return;
    const n = c.g_notification_new(t.ptr) orelse return;
    defer g.unref(n);
    c.g_notification_set_body(n, b.ptr);
    c.g_notification_set_default_action_and_target_value(n, "app.focus-block", c.g_variant_new_string(target.ptr));
    c.g_application_send_notification(@ptrCast(app), id.ptr, n);
}

pub fn withdraw(app: *c.AdwApplication, id: [:0]const u8) void {
    withdrawn += 1;
    if (!reachable(app)) return;
    c.g_application_withdraw_notification(@ptrCast(app), id.ptr);
}

pub fn install(app: *c.AdwApplication, func: *const fn (?*anyopaque, []const u8) void, ctx: ?*anyopaque) void {
    handler = .{ .func = func, .ctx = ctx };
    const action = c.g_simple_action_new("focus-block", @ptrCast("s"));
    g.connect(action, "activate", &activated, null);
    c.g_action_map_add_action(@ptrCast(app), @ptrCast(action));
    g.unref(action);
}

var handler: struct { func: *const fn (?*anyopaque, []const u8) void, ctx: ?*anyopaque } = undefined;

fn activated(_: *c.GSimpleAction, param: ?*c.GVariant, _: ?*anyopaque) callconv(.c) void {
    const v = param orelse return;
    var n: usize = 0;
    const s = c.g_variant_get_string(v, &n);
    handler.func(handler.ctx, s[0..n]);
}
