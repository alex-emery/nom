//! The wakes: GIO's network monitor saying the network changed, and logind saying the machine goes to sleep or woke from it, each handed to the window.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;

pub const Woke = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque, resumed: bool) void, sleeping: *const fn (ctx: *anyopaque) void };

pub const Wakes = struct {
    woke: Woke,
    monitor: ?*c.GNetworkMonitor = null,
    changed: c.gulong = 0,
    cancel: ?*c.GCancellable = null,
    bus: ?*c.GDBusConnection = null,
    sleep: c.guint = 0,

    pub fn start(self: *Wakes) void {
        self.monitor = c.g_network_monitor_get_default();
        if (self.monitor) |monitor| self.changed = c.g_signal_connect_data(@ptrCast(monitor), "network-changed", @ptrCast(&networkChanged), self, null, 0);
        self.cancel = c.g_cancellable_new();
        c.g_bus_get(c.G_BUS_TYPE_SYSTEM, self.cancel, &busReady, self);
    }

    pub fn stop(self: *Wakes) void {
        if (self.changed != 0) c.g_signal_handler_disconnect(@ptrCast(self.monitor), self.changed);
        if (self.cancel) |held| {
            c.g_cancellable_cancel(held);
            g.unref(held);
        }
        if (self.bus) |bus| {
            c.g_dbus_connection_signal_unsubscribe(bus, self.sleep);
            g.unref(bus);
        }
    }

    fn networkChanged(_: *c.GNetworkMonitor, available: c.gboolean, data: ?*anyopaque) callconv(.c) void {
        if (available == 0) return;
        const self: *Wakes = @ptrCast(@alignCast(data));
        self.woke.func(self.woke.ctx, false);
    }

    fn busReady(_: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: ?*c.GError = null;
        const bus = c.g_bus_get_finish(result, &err) orelse {
            defer c.g_error_free(err);
            if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) == 0) std.log.warn("no system bus, so no wake from sleep: {s}", .{std.mem.span(err.?.*.message)});
            return;
        };
        const self: *Wakes = @ptrCast(@alignCast(data));
        self.bus = bus;
        self.sleep = c.g_dbus_connection_signal_subscribe(bus, "org.freedesktop.login1", "org.freedesktop.login1.Manager", "PrepareForSleep", "/org/freedesktop/login1", null, c.G_DBUS_SIGNAL_FLAGS_NONE, &prepareForSleep, self, null);
    }

    fn prepareForSleep(_: ?*c.GDBusConnection, _: [*c]const u8, _: [*c]const u8, _: [*c]const u8, _: [*c]const u8, params: ?*c.GVariant, data: ?*anyopaque) callconv(.c) void {
        const going = c.g_variant_get_child_value(params, 0);
        defer c.g_variant_unref(going);
        const self: *Wakes = @ptrCast(@alignCast(data));
        if (c.g_variant_get_boolean(going) != 0) return self.woke.sleeping(self.woke.ctx);
        self.woke.func(self.woke.ctx, true);
    }
};

test "a network change that leaves the network available wakes the window, not as a resume; one that takes it away wakes nothing; logind's going to sleep is handed on as that, and its end wakes the window as a resume" {
    const Seen = struct {
        sleeps: u32 = 0,
        wakes: u32 = 0,
        resumed: bool = true,
        fn woke(ctx: *anyopaque, resumed: bool) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.wakes += 1;
            self.resumed = resumed;
        }
        fn sleeping(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.sleeps += 1;
        }
    };
    var seen: Seen = .{};
    var wakes: Wakes = .{ .woke = .{ .ctx = &seen, .func = Seen.woke, .sleeping = Seen.sleeping } };
    wakes.start();
    defer wakes.stop();
    const monitor = c.g_network_monitor_get_default();
    c.g_signal_emit_by_name(monitor, "network-changed", @as(c.gboolean, 0));
    try std.testing.expectEqual(@as(u32, 0), seen.wakes);
    c.g_signal_emit_by_name(monitor, "network-changed", @as(c.gboolean, 1));
    try std.testing.expectEqual(@as(u32, 1), seen.wakes);
    try std.testing.expect(!seen.resumed);
    for ([_]c.gboolean{ 1, 0 }) |going| {
        const said = c.g_variant_ref_sink(c.g_variant_new("(b)", going));
        defer c.g_variant_unref(said);
        Wakes.prepareForSleep(null, null, null, null, null, said, &wakes);
        try std.testing.expectEqual(@as(u32, 1), seen.sleeps);
    }
    try std.testing.expectEqual(@as(u32, 2), seen.wakes);
    try std.testing.expect(seen.resumed);
}
