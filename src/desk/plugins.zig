//! What a pane says while its block can't run, and the plugin its Restart names.
const std = @import("std");
const api = @import("../rex/api.zig");
const endpoint = @import("../rex/endpoint.zig");
const status = @import("status.zig");
const store = @import("store.zig");
const Notice = @import("hosts.zig").Notice;

const coming_back = std.StaticStringMap(void).initComptime(.{ .{"plugin_starting"}, .{"plugin_restarting"}, .{"plugin_updating"}, .{"restoring"} });
const restarting: Notice = .{ .name = "Restarting\u{2026}" };
const text_max = 500;
pub const Words = [4096]u8;

pub fn notice(a: std.mem.Allocator, h: *const store.Host, session: api.SessionId, block: api.BlockId) !?Notice {
    const held = h.heldBlock(session, block) orelse return null;
    return try down(a, held.availability orelse return null, held.creator_name, h.pluginList(), h.dialTry());
}

fn down(a: std.mem.Allocator, why: api.Availability, creator: []const u8, plugins: []const api.Plugin, via: endpoint.Try) !Notice {
    if (coming_back.has(why.reason)) return restarting;
    const message = try clean(a, why.message);
    const said = if (message.len > 0) try sentence(a, message, "") else try a.dupeSentinel(u8, try clean(a, why.reason), 0);
    if (std.mem.eql(u8, why.reason, "creator_missing")) return .{ .name = "Not running", .tooltip = said };
    var out: Notice = .{ .name = said, .tooltip = said };
    if (std.mem.eql(u8, why.reason, "plugin_disabled")) return out;
    const plugin = pluginOf(plugins, creator) orelse return out;
    const current = if (plugin.availability) |now| std.mem.eql(u8, now.reason, why.reason) else false;
    if (current and plugin.pid != null) return restarting;
    if (via != .tcp) out.restart = plugin.name;
    const last = plugin.last_error orelse return out;
    if (!current) return out;
    const own = try clean(a, last.plugin_message);
    const whole = try sentence(a, try clean(a, last.message), own);
    out.name = if (own.len > 0) own else whole;
    out.tooltip = whole;
    return out;
}

fn clean(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    return status.plain(try a.alloc(u8, @min(text.len, text_max)), text);
}

fn pluginOf(plugins: []const api.Plugin, creator: []const u8) ?api.Plugin {
    for (plugins) |plugin| for (plugin.creators orelse &.{}) |name| if (std.mem.eql(u8, name, creator)) return plugin;
    return null;
}

fn sentence(a: std.mem.Allocator, rex: []const u8, own: []const u8) ![:0]const u8 {
    const text = try std.fmt.allocPrintSentinel(a, "{s}{s}{s}", .{ rex, if (own.len > 0) ": " else "", own }, 0);
    if (text.len > 0) text[0] = std.ascii.toUpper(text[0]);
    return text;
}

const testing = std.testing;

const clock_creators = [_][]const u8{"example.clock"};

fn clock(reason: []const u8, message: []const u8, plugin_message: []const u8) api.Plugin {
    return .{ .name = "clock", .availability = .{ .reason = reason }, .last_error = .{ .message = message, .plugin_message = plugin_message }, .creators = &clock_creators };
}

test "a block that can't run says rex's words for why, with its plugin's last error while that is still the reason, and Restart where this desk may press it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const crashed_why: api.Availability = .{ .reason = "plugin_crashed", .message = "the plugin crashed" };
    const failed_why: api.Availability = .{ .reason = "plugin_failed", .message = "the plugin failed to start" };
    const crashed = clock("plugin_crashed", "the plugin crashed (signal: killed)", "");
    const gave_up = clock("plugin_failed", "the plugin crashed (signal: killed), and the server stopped trying after too many failures in a row", "");
    const refused = clock("plugin_failed", "the plugin refused to start", "clock.lua: clock.lua:12: no such time zone");
    var starting = refused;
    starting.pid = 42;
    var disabled = clock("plugin_disabled", "the plugin crashed (signal: killed)", "");
    disabled.pid = 42;
    const removed: api.Plugin = .{ .name = "clock", .availability = .{ .reason = "plugin_removed" } };
    const running: api.Plugin = .{ .name = "clock", .pid = 42, .creators = &clock_creators };
    const waits = "The block waits for creator example.clock of owner \"clock\" to be registered";
    const full = "The plugin crashed (signal: killed)";
    const stopped = "The plugin crashed (signal: killed), and the server stopped trying after too many failures in a row";
    const Case = struct { why: api.Availability, plugin: api.Plugin, via: endpoint.Try = .{ .unix = "/run/rex.sock" }, want: Notice };
    const cases = [_]Case{
        .{ .why = crashed_why, .plugin = crashed, .want = .{ .name = full, .tooltip = full, .restart = "clock" } },
        .{ .why = crashed_why, .plugin = crashed, .via = .{ .ssh = "ssh://me@studio" }, .want = .{ .name = full, .tooltip = full, .restart = "clock" } },
        .{ .why = crashed_why, .plugin = crashed, .via = .{ .tcp = .{ .host = "studio", .port = 7, .tls = false } }, .want = .{ .name = full, .tooltip = full } },
        .{ .why = failed_why, .plugin = gave_up, .want = .{ .name = stopped, .tooltip = stopped, .restart = "clock" } },
        .{ .why = failed_why, .plugin = refused, .want = .{ .name = "clock.lua: clock.lua:12: no such time zone", .tooltip = "The plugin refused to start: clock.lua: clock.lua:12: no such time zone", .restart = "clock" } },
        .{ .why = failed_why, .plugin = clock("plugin_failed", "the plugin refused to start", "clock.lua\n\x1b[1mbad \u{202e}zone"), .want = .{ .name = "clock.lua [1mbad zone", .tooltip = "The plugin refused to start: clock.lua [1mbad zone", .restart = "clock" } },
        .{ .why = crashed_why, .plugin = refused, .want = .{ .name = "The plugin crashed", .tooltip = "The plugin crashed", .restart = "clock" } },
        .{ .why = failed_why, .plugin = running, .want = .{ .name = "The plugin failed to start", .tooltip = "The plugin failed to start", .restart = "clock" } },
        .{ .why = failed_why, .plugin = starting, .want = restarting },
        .{ .why = .{ .reason = "plugin_starting" }, .plugin = running, .want = restarting },
        .{ .why = .{ .reason = "plugin_restarting" }, .plugin = running, .want = restarting },
        .{ .why = .{ .reason = "plugin_updating" }, .plugin = running, .want = restarting },
        .{ .why = .{ .reason = "restoring" }, .plugin = running, .want = restarting },
        .{ .why = .{ .reason = "creator_missing", .message = "the block waits for creator example.clock of owner \"clock\" to be registered" }, .plugin = .{ .name = "clock" }, .want = .{ .name = "Not running", .tooltip = waits } },
        .{ .why = .{ .reason = "plugin_disabled", .message = "the plugin is disabled" }, .plugin = disabled, .want = .{ .name = "The plugin is disabled", .tooltip = "The plugin is disabled" } },
        .{ .why = .{ .reason = "plugin_removed", .message = "the plugin was removed" }, .plugin = removed, .want = .{ .name = "The plugin was removed", .tooltip = "The plugin was removed" } },
        .{ .why = .{ .reason = "plugin_on_holiday", .message = "the plugin is away" }, .plugin = running, .want = .{ .name = "The plugin is away", .tooltip = "The plugin is away", .restart = "clock" } },
        .{ .why = .{ .reason = "plugin_on_holiday" }, .plugin = running, .want = .{ .name = "plugin_on_holiday", .tooltip = "plugin_on_holiday", .restart = "clock" } },
        .{ .why = .{ .reason = "plugin_on\x07holiday" }, .plugin = running, .want = .{ .name = "plugin_on holiday", .tooltip = "plugin_on holiday", .restart = "clock" } },
        .{ .why = .{ .reason = "plugin_disabled", .message = "the plugin\n\x1b[1mis \u{202e}disabled" }, .plugin = disabled, .want = .{ .name = "The plugin [1mis disabled", .tooltip = "The plugin [1mis disabled" } },
    };
    for (cases) |case| try testing.expectEqualDeep(case.want, try down(a, case.why, "example.clock", &.{case.plugin}, case.via));
}

test "a plugin's long message, and rex's own words, are cut and cleaned, and their notice still fits the pane's words" {
    var words: Words = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&words);
    const xs: [4000]u8 = @splat('x');
    const long = clock("plugin_failed", "\x1b" ++ &xs, &xs);
    const said = try down(fixed.allocator(), .{ .reason = "plugin_failed", .message = &xs }, "example.clock", &.{long}, .{ .unix = "/run/rex.sock" });
    try testing.expectEqualStrings(xs[0..text_max], said.name);
    try testing.expectEqual(2 * text_max + 2, said.tooltip.?.len);
    fixed.reset();
    const off = try down(fixed.allocator(), .{ .reason = "plugin_disabled", .message = &xs }, "example.clock", &.{long}, .{ .unix = "/run/rex.sock" });
    try testing.expectEqual(@as(usize, text_max), off.name.len);
}
