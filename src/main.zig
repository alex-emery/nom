//! nom-gui's entry: runs the desk, or with --version alone prints nom's version and nothing else, or with --dump prints one host's store for a few seconds.
const std = @import("std");
const os = @import("os.zig");
const application = @import("gui/application.zig");
const store_mod = @import("desk/store.zig");
const endpoint = @import("rex/endpoint.zig");
const log = @import("log.zig");

pub const std_options: std.Options = .{ .logFn = log.logFn };
pub const panic = std.debug.FullPanic(log.panic);

pub fn main(init: std.process.Init) u8 {
    os.initIo(init.io);
    const args = init.minimal.args.vector;
    if (args.len == 2 and std.mem.eql(u8, std.mem.span(args[1]), "--version")) {
        os.writeAll(1, @import("build_options").version ++ "\n") catch return 1;
        return 0;
    }
    for (args, 0..) |arg, i| if (std.mem.eql(u8, std.mem.span(arg), "--dump")) {
        const seconds = if (i + 1 < args.len) std.fmt.parseInt(u32, std.mem.span(args[i + 1]), 10) catch 3 else 3;
        return dump(application.rexArg(args) orelse return 2, seconds);
    };
    return application.main(init);
}

var dump_event: std.Io.Event = .unset;

fn dumpWake(_: ?*anyopaque) void {
    dump_event.set(os.io());
}

fn dump(rex_text: []const u8, seconds: u32) u8 {
    log.open();
    defer log.global.close();
    const parsed = endpoint.parse(rex_text) catch |err| {
        std.debug.print("{s}\n", .{endpoint.refusal(err)});
        return 2;
    };
    var store = store_mod.Store.init(std.heap.c_allocator, .{ .func = dumpWake });
    defer store.deinit();
    _ = store.addHost(rex_text, "", parsed.tries(), .{}) catch return 1;
    const end = os.now() + @as(i64, seconds) * 1000;
    while (os.now() < end) {
        dump_event.waitTimeout(os.io(), .{ .duration = .{ .raw = .fromMilliseconds(200), .clock = .awake } }) catch {};
        dump_event.reset();
        store.pump();
        if (!store.dirty) continue;
        store.dirty = false;
        printStore(&store);
    }
    return 0;
}

fn printStore(store: *const store_mod.Store) void {
    for (store.hosts.items) |h| {
        switch (h.conn) {
            .connecting => std.debug.print("host {s}: connecting\n", .{h.name}),
            .paused => std.debug.print("host {s}: disconnected\n", .{h.name}),
            .up => std.debug.print("host {s}: up client={?f} host_id={s}\n", .{ h.name, h.client_id, h.host_id }),
            .down => |d| std.debug.print("host {s}: down ({s}) since {d}, {s}\n", .{ h.name, d.reason.phrase(), d.since_wall_ms, if (d.failed) "failed" else "trying" }),
        }
        for (h.sessions.items) |s| {
            const attached = if (h.attached) |at| at.eql(s.id) else false;
            std.debug.print("  session {f} \"{s}\"{s}\n", .{ s.id, s.label, if (attached) " (attached)" else "" });
            const view = h.view(s.id) orelse continue;
            std.debug.print("    revision {d} active {?f}\n", .{ view.revision, view.active_window_id });
            for (view.windowList()) |w| {
                std.debug.print("    window {?f} \"{s}\" focused {?f}\n", .{ w.window_id, w.label, w.focused_block_id });
                for (w.layerList()) |l| for (l.blockList()) |b| {
                    const f = if (b.block_id) |id| h.factsOf(id) else null;
                    std.debug.print("      {s} block {?f} \"{s}\" title=\"{s}\" process={s}\n", .{ l.kind, b.block_id, b.label, if (f) |x| x.title else "", if (f) |x| x.process else "" });
                };
            }
        }
    }
}
