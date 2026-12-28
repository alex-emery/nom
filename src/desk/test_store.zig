//! Test support for store.zig's tests and the window's: a fake clock, a host's up, and the calls a host has outstanding and queued.
const std = @import("std");
const store_mod = @import("store.zig");
const audio = @import("audio.zig");
const endpoint = @import("../rex/endpoint.zig");
const control = @import("../rex/control.zig");

pub fn upWith(store: *store_mod.Store, h: *store_mod.Host, up: struct { gen: u64, body: []const u8, resumed: bool = false, client_id: []const u8 = "", host_id: []const u8 = "h", api_revision: u32 = control.api_revision }) void {
    store.apply(h, .{ .up = .{ .gen = up.gen, .try_index = 0, .client_id = @constCast(up.client_id), .host_id = @constCast(up.host_id), .api_revision = up.api_revision, .resumed = up.resumed, .bootstrap = @constCast(up.body), .seq = 1 } });
}

pub fn countWake(ctx: ?*anyopaque) void {
    const wakes: *usize = @ptrCast(@alignCast(ctx.?));
    wakes.* += 1;
}

pub const nowhere = [_]endpoint.Try{.{ .unix = "/nonexistent/nom-test.sock" }};

pub fn serve(store: *store_mod.Store, lines: *audio.Lines) void {
    for (store.hosts.items) |h| {
        var taken = h.outcomes;
        h.outcomes = .empty;
        defer {
            for (taken.items) |o| o.deinit(store.alloc);
            taken.deinit(store.alloc);
        }
        for (taken.items) |o| lines.outcome(h, o);
    }
    lines.serve();
}

pub const FakeNs = struct {
    ns: u64,

    pub fn read(ctx: ?*anyopaque) u64 {
        const self: *FakeNs = @ptrCast(@alignCast(ctx.?));
        return self.ns;
    }
};

/// The id of the call outstanding for `method`, the newest; the store's
/// and the window's tests read it.
pub fn pendingId(h: *store_mod.Host, method: []const u8) ?u64 {
    var newest: ?u64 = null;
    var it = h.pending.iterator();
    while (it.next()) |e| if (std.mem.eql(u8, e.value_ptr.method.text(), method) and (newest == null or e.key_ptr.* > newest.?)) {
        newest = e.key_ptr.*;
    };
    return newest;
}

pub fn queued(h: *store_mod.Host, method: []const u8) usize {
    var quoted: [128]u8 = undefined;
    return sentWith(h, std.fmt.bufPrint(&quoted, "\"{s}\"", .{method}) catch unreachable);
}

pub fn sentWith(h: *store_mod.Host, needle: []const u8) usize {
    const queues = h.link.line.shared.lock();
    defer h.link.line.shared.unlock();
    var n: usize = 0;
    for (queues.outbox.items) |o| {
        if (std.mem.indexOf(u8, o.text, needle) != null) n += 1;
    }
    return n;
}
