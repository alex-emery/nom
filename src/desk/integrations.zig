//! The Integrations page's model: what rex skill status says of each agent, the two switches it sets, whether one of them is outdated, the words of its table, and the rex calls that set up and remove the skill and hooks.
const std = @import("std");
const api = @import("../rex/api.zig");

/// One thing rex installs for an agent: its skill, or its session-start hook.
pub const Item = struct {
    kind: []const u8 = "",
    path: []const u8 = "",
    /// current, outdated, missing, foreign, unreadable or unsupported.
    state: []const u8 = "",
};

pub const Harness = struct {
    id: []const u8 = "",
    detected: bool = false,
    /// Whether this agent was set up to name sessions; absent until it is set up.
    session_naming: ?bool = null,
    items: []const Item = &.{},
};

/// `rex skill status --json`, as read from the throwaway rex's own answer.
pub const Status = struct {
    harnesses: []const Harness = &.{},
};

fn installedItem(item: Item) bool {
    return std.mem.eql(u8, item.state, "current") or std.mem.eql(u8, item.state, "outdated");
}

/// Integrate with available agents is on while rex's skill or hook is
/// installed for any agent: the switch shows what rex reports and keeps no copy.
pub fn integrated(s: Status) bool {
    for (s.harnesses) |h| for (h.items) |item| if (installedItem(item)) return true;
    return false;
}

/// Let agents name sessions is on when every agent that has a choice has
/// chosen it, and at least one has.
pub fn naming(s: Status) bool {
    var any = false;
    for (s.harnesses) |h| if (h.session_naming) |on| {
        if (!on) return false;
        any = true;
    };
    return any;
}

pub fn outdated(s: Status) bool {
    for (s.harnesses) |h| if (h.detected) for (h.items) |item| if (std.mem.eql(u8, item.state, "outdated")) return true;
    return false;
}

pub fn agentTitle(id: []const u8) []const u8 {
    const names = [_][2][]const u8{ .{ "claude", "Claude Code" }, .{ "codex", "Codex" }, .{ "opencode", "OpenCode" }, .{ "pi", "Pi" } };
    for (names) |n| if (std.mem.eql(u8, n[0], id)) return n[1];
    return id;
}

/// An agent's row: not found, or each item as "Skill current", the hook of an
/// agent with none as "No hooks".
pub fn summary(a: std.mem.Allocator, h: Harness) error{OutOfMemory}![]const u8 {
    if (!h.detected) return "Not found";
    var out: std.ArrayList(u8) = .empty;
    for (h.items) |item| {
        if (out.items.len > 0) try out.appendSlice(a, " \u{b7} ");
        if (std.mem.eql(u8, item.state, "unsupported")) {
            try out.appendSlice(a, "No hooks");
            continue;
        }
        try out.append(a, std.ascii.toUpper(if (item.kind.len > 0) item.kind[0] else '?'));
        if (item.kind.len > 1) try out.appendSlice(a, item.kind[1..]);
        try out.append(a, ' ');
        try out.appendSlice(a, item.state);
    }
    return out.items;
}

/// A rex call the page makes, as a command line with no server: skill setup
/// installs for the agents found and keeps each one's naming choice unless told.
pub const Call = enum { status, setup, setup_naming, setup_no_naming, remove };

const base = [_]?[*:0]const u8{ "rex", "--autostart=false", "--color=never", "skill" };

fn line(comptime rest: []const [:0]const u8) [*]const ?[*:0]const u8 {
    const out = comptime blk: {
        var list: [base.len + rest.len + 1]?[*:0]const u8 = undefined;
        for (base, 0..) |word, i| list[i] = word;
        for (rest, base.len..) |word, i| list[i] = word.ptr;
        list[list.len - 1] = null;
        const done = list;
        break :blk &done;
    };
    return out;
}

pub fn argv(call: Call) [*]const ?[*:0]const u8 {
    return switch (call) {
        .status => line(&.{ "status", "--json" }),
        .setup => line(&.{ "setup", "--json" }),
        .setup_naming => line(&.{ "setup", "--json", "--session-naming" }),
        .setup_no_naming => line(&.{ "setup", "--json", "--session-naming=false" }),
        .remove => line(&.{ "remove", "--json" }),
    };
}

pub const failed_title = "Couldn't update coding agents";
pub const unread_title = "Couldn't change the integration";

const testing = std.testing;

test "the status is read as rex wrote it: installed for any agent turns Integrate on, naming is on when every agent that chose it chose yes, a row says each item's state, and the calls are rex's own with no server" {
    const fixture =
        \\{"scope":"user","harnesses":[
        \\{"id":"claude","detected":true,"session_naming":true,"items":[{"kind":"skill","path":"/c/skills/rex","state":"current"},{"kind":"hook","path":"/c/settings.json","state":"outdated"}]},
        \\{"id":"codex","detected":true,"items":[{"kind":"skill","path":"/a/skills/rex","state":"missing"},{"kind":"hook","state":"missing"}]},
        \\{"id":"opencode","detected":true,"items":[{"kind":"skill","state":"foreign"},{"kind":"hook","state":"unsupported"}]},
        \\{"id":"pi","detected":false,"items":[]}]}
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try api.parse(Status, a, fixture);
    try testing.expectEqual(@as(usize, 4), s.harnesses.len);
    try testing.expect(integrated(s) and naming(s));
    try testing.expect(outdated(s));
    const unfound = try api.parse(Status, a, "{\"harnesses\":[{\"id\":\"claude\",\"detected\":false,\"items\":[{\"kind\":\"skill\",\"state\":\"outdated\"}]},{\"id\":\"codex\",\"detected\":true,\"items\":[{\"kind\":\"skill\",\"state\":\"current\"},{\"kind\":\"hook\",\"state\":\"missing\"}]}]}");
    try testing.expect(!outdated(unfound));
    try testing.expectEqualStrings("Claude Code", agentTitle("claude"));
    try testing.expectEqualStrings("Skill current \u{b7} Hook outdated", try summary(a, s.harnesses[0]));
    try testing.expectEqualStrings("Skill foreign \u{b7} No hooks", try summary(a, s.harnesses[2]));
    try testing.expectEqualStrings("Not found", try summary(a, s.harnesses[3]));
    // Nothing installed, or only another's skill or a missing one: off, and no agent chose naming.
    const none = try api.parse(Status, a, "{\"harnesses\":[{\"id\":\"codex\",\"detected\":true,\"items\":[{\"kind\":\"skill\",\"state\":\"foreign\"},{\"kind\":\"hook\",\"state\":\"missing\"}]}]}");
    try testing.expect(!integrated(none) and !naming(none));
    // One agent that said no to naming turns the switch off, however many said yes.
    const mixed = try api.parse(Status, a, "{\"harnesses\":[{\"id\":\"claude\",\"session_naming\":true},{\"id\":\"codex\",\"session_naming\":false}]}");
    try testing.expect(!naming(mixed));
    // The command lines never start a server and print JSON.
    for ([_]Call{ .status, .setup, .setup_naming, .setup_no_naming, .remove }) |call| {
        const v = argv(call);
        try testing.expectEqualStrings("--autostart=false", std.mem.span(v[1].?));
        var n: usize = 0;
        while (v[n] != null) n += 1;
        try testing.expect(std.mem.eql(u8, std.mem.span(v[n - 1].?), if (call == .setup_naming) "--session-naming" else if (call == .setup_no_naming) "--session-naming=false" else "--json"));
    }
    try testing.expectEqualStrings("status", std.mem.span(argv(.status)[4].?));
    try testing.expectEqualStrings("remove", std.mem.span(argv(.remove)[4].?));
    try testing.expectError(error.SyntaxError, api.parse(Status, a, "not json"));
}
