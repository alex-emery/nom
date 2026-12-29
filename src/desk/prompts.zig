//! A host's calls to the desk: performs of the actions the desk offers, and prompts and replies.
const std = @import("std");
const actions = @import("actions.zig");
const api = @import("../rex/api.zig");
const control = @import("../rex/control.zig");
const endpoint = @import("../rex/endpoint.zig");
const max_answer_bytes = @import("../rex/ssh_tunnel.zig").max_answer_bytes;
const hosts = @import("hosts.zig");
const rows = @import("rows.zig");
const store = @import("store.zig");
const forwards = @import("forwards.zig");
const ranking = @import("palette.zig");
const settings = @import("settings.zig");
const fixture = @import("fixture.zig");

pub const directions = [_][]const u8{ "left", "right", "up", "down" };

/// What Switch Appearance Mode takes: the scheme to set; none flips what shows.
pub const appearance_modes = [_][]const u8{ "auto", "light", "dark" };

/// An action named with a direction: `name.value` is the action it runs.
pub const families = [_]struct { name: []const u8, title: []const u8, keywords: []const u8, values: []const []const u8 = &directions }{
    .{ .name = "pane.focus", .title = "Focus a pane in a direction", .keywords = "pane focus navigate" },
    .{ .name = "pane.split", .title = "Split the pane in a direction", .keywords = "pane split terminal divide new" },
    .{ .name = "pane.move", .title = "Move the pane in a direction", .keywords = "pane move swap rearrange" },
    .{ .name = "client.tab.move", .title = "Move the tab backward or forward", .keywords = "move tab window reorder", .values = &.{ "backward", "forward" } },
};

pub const open_url = "client.url.open";

pub const remote_off = "Remote Control is turned off in config.toml";

pub fn writeOffer(json: *std.json.Stringify) !void {
    try json.objectField("actions");
    try json.beginArray();
    for (actions.table) |spec| try declare(json, spec, switch (spec.action) {
        .tab_goto => .index,
        .send_key => .key,
        .mode_enter => .mode,
        .session_select => .select,
        .resize => .resize,
        .appearance_switch => .appearance,
        .host_switch, .host_disconnect, .host_connect => .host,
        else => .none,
    });
    inline for (families) |f| {
        var spec = actions.byName(f.name ++ "." ++ f.values[0]).?.*;
        spec.name = f.name;
        spec.title = f.title;
        spec.description = "";
        spec.keywords = f.keywords;
        try declare(json, spec, .{ .direction = f.values });
    }
    const Text = struct { type: []const u8 = "string" };
    const Whole = struct { type: []const u8 = "integer" };
    try json.write(.{
        .name = open_url,
        .kind = "client",
        .title = "Open URL",
        .description = "Opens a URL with the app this computer uses for it, such as the browser.",
        .category = "Links",
        .keywords = "open url link browser file",
        .args = .{
            .type = "object",
            .properties = .{
                .url = Text{},
                .forward = .{ .type = "object", .properties = .{ .port = Whole{}, .host = Text{}, .address = Text{}, .pid = Whole{} } },
            },
            .required = [_][]const u8{"url"},
            .additionalProperties = false,
        },
    });
    try json.endArray();
}

fn declare(json: *std.json.Stringify, spec: actions.Spec, args: union(enum) { none, index, direction: []const []const u8, key, mode, select, resize, appearance, host }) !void {
    try json.beginObject();
    try json.objectField("name");
    try json.write(spec.name);
    try json.objectField("kind");
    try json.write("client");
    try json.objectField("title");
    try json.write(spec.title);
    inline for (.{ "description", "category", "keywords" }) |field| if (@field(spec, field).len > 0) {
        try json.objectField(field);
        try json.write(@field(spec, field));
    };
    try json.objectField("args");
    try json.beginObject();
    try json.objectField("type");
    try json.write("object");
    try json.objectField("properties");
    switch (args) {
        .none => try json.write(.{}),
        .index => try json.write(.{ .index = .{ .type = "integer", .minimum = 1 } }),
        .direction => |values| try json.write(.{ .direction = .{ .type = "string", .@"enum" = values } }),
        .key => try json.write(.{ .key = .{ .type = "string" } }),
        .mode => try json.write(.{ .name = .{ .type = "string" }, .once = .{ .type = "boolean" } }),
        .select => try json.write(.{ .session_id = .{ .type = "string" }, .window_id = .{ .type = "string" } }),
        // An amount is a percentage of the split; 5 by default.
        .appearance => try json.write(.{ .mode = .{ .type = "string", .@"enum" = &appearance_modes } }),
        // A saved host's name or identifier; without it the person picks.
        .host => try json.write(.{ .host = .{ .type = "string" } }),
        .resize => try json.write(.{ .direction = .{ .type = "string", .@"enum" = &directions }, .amount = .{ .type = "integer", .minimum = 1, .maximum = 90 } }),
    }
    const required: []const u8 = switch (args) {
        .none, .index, .appearance, .host => "",
        .direction, .resize => "direction",
        .key => "key",
        .mode => "name",
        .select => "session_id",
    };
    if (required.len > 0) {
        try json.objectField("required");
        try json.write(&[_][]const u8{required});
    }
    try json.objectField("additionalProperties");
    try json.write(false);
    try json.endObject();
    if (spec.repeats) {
        try json.objectField("repeats");
        try json.write(true);
    }
    try json.endObject();
}

/// The arguments the desk's actions take: Go to Tab's index, a family's
/// direction, Send Key's key, Enter Mode's name and once, Go to Session's
/// session and tab, Resize Pane's direction and amount, and a host action's
/// host.
pub const Args = struct {
    index: ?u32 = null,
    direction: ?[]const u8 = null,
    key: ?[]const u8 = null,
    name: ?[]const u8 = null,
    once: bool = false,
    session_id: ?[]const u8 = null,
    window_id: ?[]const u8 = null,
    amount: ?u32 = null,
    mode: ?[]const u8 = null,
    host: ?[]const u8 = null,

    pub fn of(value: ?std.json.Value) Args {
        const held = value orelse return .{};
        if (held != .object) return .{};
        const index = held.object.get("index");
        const once = held.object.get("once");
        const amount = held.object.get("amount");
        return .{
            .index = if (index != null and index.? == .integer) std.math.cast(u32, index.?.integer) else null,
            .direction = text(held.object.get("direction")),
            .key = text(held.object.get("key")),
            .name = text(held.object.get("name")),
            .once = once != null and once.? == .bool and once.?.bool,
            .session_id = text(held.object.get("session_id")),
            .window_id = text(held.object.get("window_id")),
            .amount = if (amount != null and amount.? == .integer) std.math.cast(u32, amount.?.integer) else null,
            .mode = text(held.object.get("mode")),
            .host = text(held.object.get("host")),
        };
    }
};

/// An action to run. `remote`: another client performs it, and nobody at
/// the window can answer a question.
/// `block`: the pane it acts on, a perform's or a pane header's; null, the focused one.
/// `on`: the session and tab a menu acts on, and the row it opened from, where
/// they aren't the shown place's; null, the shown ones.
pub const Run = struct { action: actions.Action, index: ?u32 = null, key: ?[]const u8 = null, name: ?[]const u8 = null, once: bool = false, session_id: ?[]const u8 = null, window_id: ?[]const u8 = null, direction: ?[]const u8 = null, amount: ?u32 = null, mode: ?[]const u8 = null, host: ?[]const u8 = null, remote: bool = false, theirs: bool = false, block: ?api.BlockId = null, on: ?On = null };

pub const On = struct { host: *store.Host, session: api.SessionId, window: ?api.WindowId = null, row: ?rows.Key = null };

pub fn resolve(name: []const u8, args: Args) ?Run {
    if (actions.byName(name)) |s| return .{ .action = s.action, .index = args.index, .key = args.key, .name = args.name, .once = args.once, .session_id = args.session_id, .window_id = args.window_id, .direction = args.direction, .amount = args.amount, .mode = args.mode, .host = args.host };
    for (families) |f| if (std.mem.eql(u8, f.name, name)) {
        const d = args.direction orelse return null;
        var buf: [32]u8 = undefined;
        const full = std.fmt.bufPrint(&buf, "{s}.{s}", .{ name, d }) catch return null;
        return .{ .action = (actions.byName(full) orelse return null).action };
    };
    return null;
}

pub const Queued = struct { name: []const u8, args: Args };

pub fn queue(a: std.mem.Allocator, body: []const u8) []const Queued {
    const Answer = struct { client_actions: ?[]const struct { action: []const u8, args: ?std.json.Value = null } = null };
    const answer = api.parse(Answer, a, body) catch return &.{};
    var asked: std.ArrayList(Queued) = .empty;
    for (answer.client_actions orelse &.{}) |act| {
        const args: Args = .of(act.args);
        const r = resolve(act.action, args) orelse continue;
        if (r.action == .agents_setup or actions.flavorOf(r.action) != null) continue;
        asked.append(a, .{ .name = act.action, .args = args }) catch return asked.items;
    }
    return asked.items;
}

/// Why a perform is refused, or null to run it. Actions that open the
/// person's own UI, such as the stats overlay, or read their clipboard,
/// need them at the window.
pub fn refusal(r: Run, remote_control: bool) ?[]const u8 {
    if (!remote_control) return remote_off;
    const s = actions.spec(r.action);
    // Switch, Disconnect and Connect act on the host they name; without one
    // they open a pick. Adding, editing and removing ask the person to fill
    // a form or confirm.
    const needs_host = switch (r.action) {
        .host_switch, .host_disconnect, .host_connect => r.host == null,
        else => false,
    };
    const asks = (s.asks and !(r.action == .tab_goto and r.index != null) and !(r.action == .session_select and r.session_id != null) and !(r.action == .host_switch and r.host != null)) or needs_host;
    const own_ui = switch (r.action) {
        .palette_toggle, .filter_focus, .toolbar_reveal, .paste, .quick_look, .pane_stats_toggle, .pane_stats_check => true,
        // Copy mode's own keys mean something only to the person in it.
        .copy_mode_move, .copy_mode_select, .copy_mode_swap_ends, .copy_mode_yank, .copy_mode_copy_to_line_end, .copy_mode_search, .copy_mode_search_again, .copy_mode_find, .copy_mode_find_again, .copy_mode_count => true,
        else => false,
    };
    if (asks or own_ui) return "needs the person at the window";
    if (r.action == .appearance_switch) if (r.mode) |named| {
        for (appearance_modes) |known| if (std.mem.eql(u8, known, named)) return null;
        return "mode is auto, light or dark";
    };
    return null;
}

pub const Perform = struct {
    call_id: []const u8,
    action: []const u8,
    args: ?std.json.Value = null,
    session_id: ?api.SessionId = null,
    block_id: ?api.BlockId = null,
};

pub const Item = struct { id: []const u8, title: []const u8, subtitle: []const u8 = "", detail: []const u8 = "", icon: [:0]const u8 = "", selected: bool = false };

pub const icons = [_][]const u8{ "document", "folder", "branch", "terminal", "code", "server", "database", "package", "globe", "link", "person", "tag", "clock", "star", "gear", "plus" };

pub fn iconName(name: []const u8) [:0]const u8 {
    inline for (icons) |n| if (std.mem.eql(u8, n, name)) return "nom-prompt-" ++ n ++ "-symbolic";
    return "";
}

pub const Prompt = struct {
    arena: std.heap.ArenaAllocator,
    call_id: []const u8,
    title: []const u8,
    /// The asking action's name, for the chip when the title is empty.
    action: []const u8 = "",
    block_id: ?api.BlockId = null,
    pick: bool,
    confirm: []const u8 = "",
    timeout_ms: u32 = 0,
    placeholder: []const u8 = "",
    value: []const u8 = "",
    items: []Item = &.{},
    multiple: bool = false,
    allow_other: bool = false,

    pub fn parse(a: std.mem.Allocator, payload: []const u8) !*Prompt {
        const p = try a.create(Prompt);
        errdefer a.destroy(p);
        p.* = .{ .arena = .init(a), .call_id = "", .title = "", .pick = false };
        errdefer p.arena.deinit();
        const aa = p.arena.allocator();
        const Wire = struct {
            call_id: []const u8,
            action: ?[]const u8 = null,
            block_id: ?api.BlockId = null,
            timeout_ms: u32 = 0,
            prompt: struct {
                kind: []const u8,
                title: []const u8 = "",
                placeholder: ?[]const u8 = null,
                value: ?[]const u8 = null,
                confirm: []const u8 = "",
                items: ?[]const std.json.Value = null,
                multiple: bool = false,
                allow_other: bool = false,
            },
        };
        const w = try std.json.parseFromSliceLeaky(Wire, aa, payload, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
        p.call_id = w.call_id;
        p.title = w.prompt.title;
        p.action = w.action orelse "";
        p.block_id = w.block_id;
        p.confirm = w.prompt.confirm;
        p.timeout_ms = w.timeout_ms;
        p.pick = std.mem.eql(u8, w.prompt.kind, "pick");
        if (!p.pick and !std.mem.eql(u8, w.prompt.kind, "input")) return error.UnknownPrompt;
        p.placeholder = w.prompt.placeholder orelse "";
        p.value = w.prompt.value orelse "";
        p.multiple = w.prompt.multiple;
        p.allow_other = w.prompt.allow_other;
        const raw = w.prompt.items orelse &.{};
        p.items = try aa.alloc(Item, raw.len);
        for (raw, p.items) |v, *it| it.* = switch (v) {
            .string => |s| .{ .id = s, .title = s },
            .object => |o| .{
                .id = text(o.get("id")) orelse return error.MalformedPrompt,
                .title = text(o.get("title")) orelse text(o.get("id")).?,
                .subtitle = text(o.get("subtitle")) orelse "",
                .detail = text(o.get("detail")) orelse "",
                .icon = iconName(text(o.get("icon")) orelse ""),
                .selected = if (o.get("selected")) |s| s == .bool and s.bool else false,
            },
            else => return error.MalformedPrompt,
        };
        return p;
    }

    pub fn heading(self: *const Prompt, titled: []const u8) []const u8 {
        return if (self.title.len > 0) self.title else titled;
    }

    pub fn destroy(self: *Prompt, a: std.mem.Allocator) void {
        self.arena.deinit();
        a.destroy(self);
    }
};

fn text(v: ?std.json.Value) ?[]const u8 {
    const held = v orelse return null;
    return if (held == .string) held.string else null;
}

/// The row under a text field, at most one:
/// none for the desk's own boxes; a rex input's confirm label, else Leave
/// Empty while empty, else Use “text”; Rename Tab's Rename to “text” once
/// the text differs from the title, else Restore Default Title on a tab
/// with a name.
/// Add Remote Host's address box says Connect to “text”, or why the text
/// can't be dialled, and Enter does nothing while it can't.
pub const Box = union(enum) { plain, input: []const u8, rename: struct { title: []const u8, named: bool }, address: struct { local: bool }, secret, port, setting: usize };

/// `submits` is what Enter answers; null leaves the box open and silent.
pub const BoxRow = struct { text: []const u8, submits: ?[]const u8, chord: []const u8 = "Return" };

pub fn boxRow(box: Box, typed: []const u8, buf: []u8) ?BoxRow {
    switch (box) {
        .plain => return null,
        .secret => return if (typed.len > max_answer_bytes) .{ .text = "That answer is too long.", .submits = null, .chord = "" } else .{ .text = "Sign In", .submits = if (typed.len > 0) typed else null },
        .address => |a| {
            if (typed.len == 0) return .{ .text = hosts.address_hint, .submits = null };
            if (endpoint.dialProblem(typed, a.local)) |why| return .{ .text = why, .submits = null };
            return .{ .text = quoted(buf, "Connect to", typed), .submits = typed };
        },
        .input => |confirm| return .{ .text = if (confirm.len > 0) confirm else if (typed.len == 0) "Leave Empty" else quoted(buf, "Use", typed), .submits = typed },
        .rename => |r| {
            if (!std.mem.eql(u8, typed, r.title)) return .{ .text = quoted(buf, "Rename to", typed), .submits = typed };
            return if (r.named) .{ .text = "Restore Default Title", .submits = "" } else null;
        },
        .port => {
            if (typed.len == 0) return null;
            var target_buf: [300]u8 = undefined;
            if (forwards.target(&target_buf, typed) == null) return .{ .text = forwards.bad_spec, .submits = null, .chord = "" };
            return .{ .text = quoted(buf, "Forward", typed), .submits = typed };
        },
        .setting => |at| {
            if (settings.problem(at, typed)) |why| return .{ .text = why, .submits = null, .chord = "" };
            return .{ .text = if (typed.len == 0) "Leave Empty" else quoted(buf, "Set to", typed), .submits = typed };
        },
    }
}

pub const PortChoice = struct { extra: ?BoxRow, at: usize };

pub fn portChoice(typed: []const u8, shown: []const usize, items: []const ranking.Item, buf: []u8) PortChoice {
    for (shown, 0..) |item, row| if (std.mem.eql(u8, items[item].title, typed)) return .{ .extra = null, .at = row };
    const extra = boxRow(.port, typed, buf) orelse return .{ .extra = null, .at = 0 };
    if (extra.submits != null) return .{ .extra = extra, .at = shown.len };
    return .{ .extra = if (shown.len == 0) extra else null, .at = 0 };
}

pub fn quoted(buf: []u8, lead: []const u8, t: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} “{s}”", .{ lead, t }) catch lead;
}

/// A pick with allow_other offers the typed text while it names no item
/// exactly.
pub fn offersOther(allow_other: bool, typed: []const u8, items: anytype) bool {
    if (!allow_other or typed.len == 0) return false;
    for (items) |it| if (std.mem.eql(u8, it.title, typed)) return false;
    return true;
}

/// A multiple pick's count, in its footer.
pub fn ticked(buf: []u8, n: usize) []const u8 {
    if (n == 0) return "None selected";
    return std.fmt.bufPrint(buf, "{d} selected", .{n}) catch "";
}

pub const Room = struct { shown: bool = true, typing: bool = false, prompted: bool = false, boxed: bool = false };

pub fn turnedAway(room: Room, revision: u32) ?[2][]const u8 {
    if (!room.shown) return .{ "not_supported", "nom doesn't show this block" };
    const why = if (room.typing) "the person may still be typing" else if (room.prompted) "another prompt is showing" else if (room.boxed) "the person has a box open" else return null;
    return .{ if (revision >= control.conflict_since) "conflict" else "not_supported", why };
}

pub fn callId(a: std.mem.Allocator, payload: []const u8) ?[]const u8 {
    const e = std.json.parseFromSliceLeaky(struct { call_id: []const u8 }, a, payload, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return null;
    return e.call_id;
}

pub fn reply(a: std.mem.Allocator, call_id: []const u8, result_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"call_id\":{f},\"result\":{s}}}", .{ std.json.fmt(call_id, .{}), result_json });
}

pub fn refuse(a: std.mem.Allocator, call_id: []const u8, code: []const u8, message: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(a, .{ .call_id = call_id, .@"error" = .{ .code = code, .message = message } }, .{});
}

pub fn textResult(a: std.mem.Allocator, t: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(a, .{ .text = t }, .{});
}

pub fn idsResult(a: std.mem.Allocator, ids: []const []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(a, .{ .ids = ids }, .{});
}

pub const cancelled = "{\"cancelled\":true}";

const testing = std.testing;

test "the offer declares every action with a closed schema, whether it repeats, and rex's docs' description, category and keywords; a family folds its direction; a call's Perform and a queued action each leave out an argument of the wrong type and keep the others" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var json: std.json.Stringify = .{ .writer = &aw.writer };
    try json.beginObject();
    try writeOffer(&json);
    try json.endObject();
    const offer = aw.written();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, offer, .{});
    defer parsed.deinit();
    const list = parsed.value.object.get("actions").?.array.items;
    try testing.expectEqual(actions.table.len + families.len + 1, list.len);
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"client.url.open\",\"kind\":\"client\",\"title\":\"Open URL\",\"description\":\"Opens a URL with the app this computer uses for it, such as the browser.\",\"category\":\"Links\",\"keywords\":\"open url link browser file\",\"args\":{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"forward\":{\"type\":\"object\",\"properties\":{\"port\":{\"type\":\"integer\"},\"host\":{\"type\":\"string\"},\"address\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"}}}},\"required\":[\"url\"],\"additionalProperties\":false}}") != null);
    for (list) |e| try testing.expect(e.object.get("category").?.string.len > 0 and e.object.get("keywords").?.string.len > 0);
    for (list) |e| try testing.expect(!e.object.get("args").?.object.get("additionalProperties").?.bool);
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"pane.split\",\"kind\":\"client\",\"title\":\"Split the pane in a direction\",\"category\":\"Pane\",\"keywords\":\"pane split terminal divide new\",\"args\":{\"type\":\"object\",\"properties\":{\"direction\":{\"type\":\"string\",\"enum\":[\"left\",\"right\",\"up\",\"down\"]}},\"required\":[\"direction\"],\"additionalProperties\":false}}") != null);
    for (list) |e| {
        const name = e.object.get("name").?.string;
        const repeats = e.object.get("repeats");
        const want = if (std.mem.eql(u8, name, "pane.focus") or std.mem.eql(u8, name, "pane.move") or std.mem.eql(u8, name, "client.tab.move")) true else if (actions.byName(name)) |s| s.repeats else false;
        try testing.expectEqual(want, repeats != null and repeats.?.bool);
    }
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"pane.send_key\",\"kind\":\"client\",\"title\":\"Send Key\",\"description\":\"Sends one key to the focused terminal, as if it had been pressed there.\",\"category\":\"Pane\",\"keywords\":\"send key terminal press chord binding\",\"args\":{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"}},\"required\":[\"key\"],\"additionalProperties\":false},\"repeats\":true}") != null);
    try testing.expectEqualStrings("ctrl+b", resolve("pane.send_key", .{ .key = "ctrl+b" }).?.key.?);
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"client.mode.enter\",\"kind\":\"client\",\"title\":\"Enter Mode\",\"description\":\"Makes the keys a mode binds perform, until the mode is left.\",\"category\":\"Keys\",\"keywords\":\"mode enter key table prefix resize modal\",\"args\":{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"once\":{\"type\":\"boolean\"}},\"required\":[\"name\"],\"additionalProperties\":false}}") != null);
    const entered = resolve("client.mode.enter", Args.of(try std.json.parseFromSliceLeaky(std.json.Value, parsed.arena.allocator(), "{\"name\":\"resize\",\"once\":true}", .{}))).?;
    try testing.expectEqualStrings("resize", entered.name.?);
    try testing.expect(entered.once and refusal(entered, true) == null);
    try testing.expectEqual(actions.Action.split_down, resolve("pane.split", .{ .direction = "down" }).?.action);
    try testing.expect(resolve("pane.split", .{}) == null);
    try testing.expectEqual(@as(?u32, 2), resolve("client.tab.goto", .{ .index = 2 }).?.index);
    try testing.expect(refusal(.{ .action = .split_down }, true) == null);
    try testing.expectEqualStrings("Remote Control is turned off in config.toml", refusal(.{ .action = .split_down }, false).?);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .tab_goto }, true).?);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .session_new_on_host }, true).?);
    try testing.expect(refusal(.{ .action = .tab_mute }, true) == null and refusal(.{ .action = .session_collapse_others }, true) == null);
    try testing.expect(refusal(.{ .action = .tab_goto, .index = 1 }, true) == null);
    try testing.expect(refusal(.{ .action = .palette_toggle }, true) != null);
    try testing.expect(refusal(.{ .action = .filter_focus }, true) != null);
    try testing.expect(refusal(.{ .action = .font_increase }, true) == null);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .pane_stats_toggle }, true).?);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .pane_stats_check }, true).?);
    try testing.expect(refusal(.{ .action = .notice_dismiss }, true) == null);
    // A host action names its host; without one it opens a pick, and adding,
    // editing and removing always ask the person.
    const named = resolve("client.host.disconnect", Args.of(try std.json.parseFromSliceLeaky(std.json.Value, parsed.arena.allocator(), "{\"host\":\"studio\"}", .{}))).?;
    try testing.expectEqualStrings("studio", named.host.?);
    for ([_]actions.Action{ .host_switch, .host_disconnect, .host_connect }) |a| {
        try testing.expect(refusal(.{ .action = a, .host = "studio" }, true) == null);
        try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = a }, true).?);
    }
    for ([_]actions.Action{ .host_add, .host_remove, .host_edit, .microphone, .speaker }) |a| try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = a, .host = "studio" }, true).?);
    for ([_]actions.Action{ .activity_toggle, .activity_by_priority, .activity_by_session }) |act| try testing.expect(refusal(.{ .action = act }, true) == null);
    try testing.expect(refusal(.{ .action = .config_reload }, true) == null);
    try testing.expect(refusal(.{ .action = .config_copy_path }, true) == null);
    // Settings, Change Theme…, Import Theme File and Change Shortcut… need the person; Switch Appearance Mode takes a mode, from an agent too.
    for ([_]actions.Action{ .settings, .diagnostics, .agents_setup, .theme_change, .theme_import, .shortcuts_edit }) |act| try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = act }, true).?);
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"client.appearance.switch_mode\",\"kind\":\"client\",\"title\":\"Switch Appearance Mode\",\"category\":\"View\",\"keywords\":\"appearance mode light dark toggle color scheme\",\"args\":{\"type\":\"object\",\"properties\":{\"mode\":{\"type\":\"string\",\"enum\":[\"auto\",\"light\",\"dark\"]}},\"additionalProperties\":false}}") != null);
    const flipped = resolve("client.appearance.switch_mode", Args.of(try std.json.parseFromSliceLeaky(std.json.Value, parsed.arena.allocator(), "{\"mode\":\"dark\"}", .{}))).?;
    try testing.expect(std.mem.eql(u8, flipped.mode.?, "dark") and refusal(flipped, true) == null);
    try testing.expectEqualStrings("mode is auto, light or dark", refusal(.{ .action = .appearance_switch, .mode = "sepia" }, true).?);
    try testing.expect(refusal(.{ .action = .appearance_switch }, true) == null);
    try testing.expect(resolve("client.appearance.switch_mode", .{}).?.mode == null);
    for ([_]actions.Action{ .insert_file, .insert_photo, .go_to, .view_activity, .toolbar_reveal, .quick_look }) |act| try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = act }, true).?);
    try testing.expect(refusal(.{ .action = .copy_id }, true) == null);
    for ([_]actions.Action{ .copy_mode_enter, .copy_mode_exit }) |act| try testing.expect(refusal(.{ .action = act }, true) == null);
    for ([_]actions.Action{ .copy_mode_move, .copy_mode_select, .copy_mode_swap_ends, .copy_mode_yank, .copy_mode_copy_to_line_end, .copy_mode_search, .copy_mode_search_again, .copy_mode_find, .copy_mode_find_again, .copy_mode_count, .insert_path }) |act| try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = act }, true).?);
    for ([_]actions.Action{ .select_all, .prompt_previous, .prompt_next, .page_up, .page_down, .find_next, .find_previous }) |act| try testing.expect(refusal(.{ .action = act }, true) == null);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .find_open }, true).?);
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"client.pane_stats.check\",\"kind\":\"client\",\"title\":\"Check Pane\"") != null);
    // Go to Session takes its session, and its tab if named; agents perform it.
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"session.select\",\"kind\":\"client\",\"title\":\"Go to Session\",\"category\":\"Session\",\"keywords\":\"session select show jump go identifier id\",\"args\":{\"type\":\"object\",\"properties\":{\"session_id\":{\"type\":\"string\"},\"window_id\":{\"type\":\"string\"}},\"required\":[\"session_id\"],\"additionalProperties\":false}}") != null);
    const select = resolve("session.select", Args.of(try std.json.parseFromSliceLeaky(std.json.Value, parsed.arena.allocator(), "{\"session_id\":\"s\",\"window_id\":\"w\"}", .{}))).?;
    try testing.expectEqualStrings("s", select.session_id.?);
    try testing.expectEqualStrings("w", select.window_id.?);
    try testing.expect(refusal(select, true) == null);
    try testing.expectEqualStrings("needs the person at the window", refusal(.{ .action = .session_select }, true).?);
    // Move Tab takes a direction, backward or forward, not an index.
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"client.tab.move\",\"kind\":\"client\",\"title\":\"Move the tab backward or forward\",\"category\":\"Tab\",\"keywords\":\"move tab window reorder\",\"args\":{\"type\":\"object\",\"properties\":{\"direction\":{\"type\":\"string\",\"enum\":[\"backward\",\"forward\"]}},\"required\":[\"direction\"],\"additionalProperties\":false},\"repeats\":true}") != null);
    try testing.expectEqual(actions.Action.tab_move_forward, resolve("client.tab.move", .{ .direction = "forward" }).?.action);
    try testing.expect(resolve("client.tab.move", .{ .direction = "left" }) == null);
    // Resize Pane is one action with a direction and an optional amount, as
    // the Mac's.
    try testing.expect(std.mem.indexOf(u8, offer, "\"name\":\"pane.resize\",\"kind\":\"client\",\"title\":\"Resize Pane\",\"category\":\"Pane\",\"keywords\":\"pane resize grow shrink divider wider narrower taller shorter\",\"args\":{\"type\":\"object\",\"properties\":{\"direction\":{\"type\":\"string\",\"enum\":[\"left\",\"right\",\"up\",\"down\"]},\"amount\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":90}},\"required\":[\"direction\"],\"additionalProperties\":false},\"repeats\":true}") != null);
    const resize = resolve("pane.resize", Args.of(try std.json.parseFromSliceLeaky(std.json.Value, parsed.arena.allocator(), "{\"direction\":\"up\",\"amount\":10}", .{}))).?;
    try testing.expect(resize.action == .resize and std.mem.eql(u8, resize.direction.?, "up") and resize.amount.? == 10 and refusal(resize, true) == null);
    const typo = try api.parse(Perform, parsed.arena.allocator(), "{\"call_id\":\"c\",\"action\":\"pane.resize\",\"args\":{\"direction\":\"up\",\"amount\":\"ten\"}}");
    const performed = resolve(typo.action, Args.of(typo.args)) orelse return error.TestNotResolved;
    try testing.expectEqualStrings("up", performed.direction orelse "");
    try testing.expectEqual(@as(?u32, null), performed.amount);
    const asked = queue(parsed.arena.allocator(), "{\"client_actions\":[{\"action\":\"client.agents.setup\"},{\"action\":\"pane.resize\",\"args\":{\"direction\":\"up\",\"amount\":\"ten\"}},{\"action\":\"client.host.microphone\",\"args\":{\"host\":\"studio\"}},{\"action\":\"client.host.speaker\"},{\"action\":\"client.tab.goto\",\"args\":{\"index\":2}}]}");
    try testing.expectEqual(@as(usize, 2), asked.len);
    try testing.expectEqualStrings("up", asked[0].args.direction orelse "");
    try testing.expectEqual(@as(?u32, 2), asked[1].args.index);
}

test "a pick prompt parses items given as strings or objects, with their icons, its confirm label and timeout; an input's row and an allow_other pick's Use row say what Enter does; the Forward Port box's Forward row is highlighted over the listed ports it only starts like, a listed port typed whole is even below one it matches as well, a setting's says what its text must be, and text that is no port and matches none gets the sentence; replies encode as rex reads them" {
    const p = try Prompt.parse(testing.allocator,
        \\{"call_id":"7","action":"choose","timeout_ms":60000,"prompt":{"kind":"pick","title":"Pick one","confirm":"Stage",
        \\"items":["alpha",{"id":"b","title":"Beta","detail":"2","icon":"folder"},{"id":"c","icon":"bogus"}],"multiple":true}}
    );
    defer p.destroy(testing.allocator);
    try testing.expect(p.pick and p.multiple);
    try testing.expectEqualStrings("alpha", p.items[0].title);
    try testing.expectEqualStrings("Beta", p.items[1].title);
    try testing.expectEqualStrings("2", p.items[1].detail);
    try testing.expectEqualStrings("Stage", p.confirm);
    try testing.expectEqual(@as(u32, 60000), p.timeout_ms);
    try testing.expectEqualStrings("nom-prompt-folder-symbolic", p.items[1].icon);
    try testing.expectEqualStrings("", p.items[0].icon);
    try testing.expectEqualStrings("", p.items[2].icon);
    try testing.expectEqualStrings("Pick one", p.heading("Choose Files"));
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("None selected", ticked(&buf, 0));
    try testing.expectEqualStrings("2 selected", ticked(&buf, 2));
    const other = try Prompt.parse(testing.allocator,
        \\{"call_id":"8","action":"fruit","timeout_ms":1000,"prompt":{"kind":"pick","title":"","items":["Mango"],"allow_other":true}}
    );
    defer other.destroy(testing.allocator);
    try testing.expectEqualStrings("Choose Fruit", other.heading("Choose Fruit"));
    try testing.expect(other.block_id == null);
    const asked = try Prompt.parse(testing.allocator,
        \\{"call_id":"9","session_id":"session:01a2bbad-80fa-7759-873a-a9f1bb9fdcd1","block_id":"block:01a2bbad-810b-7244-8c7a-43e15d40e681","action":"com.superlogical.fs.rename","prompt":{"kind":"input","title":"Rename","value":"notes.md","confirm":"Rename"},"timeout_ms":300000}
    );
    defer asked.destroy(testing.allocator);
    try testing.expect(asked.block_id.?.eql(try api.BlockId.parse("block:01a2bbad-810b-7244-8c7a-43e15d40e681")));
    const Turned = struct { room: Room, revision: u32 = control.conflict_since, code: ?[]const u8 };
    for ([_]Turned{
        .{ .room = .{}, .code = null },
        .{ .room = .{ .shown = false, .boxed = true }, .code = "not_supported" },
        .{ .room = .{ .typing = true }, .code = "conflict" },
        .{ .room = .{ .prompted = true, .boxed = true }, .code = "conflict" },
        .{ .room = .{ .boxed = true }, .code = "conflict" },
        .{ .room = .{ .boxed = true }, .revision = 64, .code = "not_supported" },
    }, 0..) |row, i| {
        errdefer std.debug.print("turned {d}\n", .{i});
        try testing.expectEqualDeep(row.code, if (turnedAway(row.room, row.revision)) |why| why[0] else null);
    }
    try testing.expect(offersOther(true, "Man", other.items) and !offersOther(true, "Mango", other.items) and !offersOther(true, "", other.items) and !offersOther(false, "x", other.items));
    const Row = struct { box: Box, typed: []const u8, text: ?[]const u8, submits: []const u8 = "" };
    for ([_]Row{
        .{ .box = .{ .input = "Create branch" }, .typed = "feature/x", .text = "Create branch", .submits = "feature/x" },
        .{ .box = .{ .input = "" }, .typed = "", .text = "Leave Empty" },
        .{ .box = .{ .input = "" }, .typed = "Ada Lovelace", .text = "Use \u{201c}Ada Lovelace\u{201d}", .submits = "Ada Lovelace" },
        .{ .box = .{ .rename = .{ .title = "build", .named = true } }, .typed = "build", .text = "Restore Default Title" },
        .{ .box = .{ .rename = .{ .title = "bash ~/src", .named = false } }, .typed = "bash ~/src", .text = null },
        .{ .box = .{ .rename = .{ .title = "build", .named = true } }, .typed = "tests", .text = "Rename to \u{201c}tests\u{201d}", .submits = "tests" },
        .{ .box = .plain, .typed = "8080", .text = null },
        .{ .box = .port, .typed = "", .text = null },
        .{ .box = .{ .setting = fixture.rowOf("window.padding_x") }, .typed = "10", .text = "Set to \u{201c}10\u{201d}", .submits = "10" },
        .{ .box = .{ .setting = fixture.rowOf("label") }, .typed = "", .text = "Leave Empty" },
        .{ .box = .{ .setting = fixture.rowOf("selection.foreground") }, .typed = "", .text = "Leave Empty" },
        .{ .box = .{ .address = .{ .local = false } }, .typed = "studio.lan:7297", .text = "Connect to \u{201c}studio.lan:7297\u{201d}", .submits = "studio.lan:7297" },
    }, 0..) |row, i| {
        errdefer std.debug.print("row {d}\n", .{i});
        const got = boxRow(row.box, row.typed, &buf);
        try testing.expectEqual(row.text == null, got == null);
        if (got) |held| {
            try testing.expectEqualStrings(row.text.?, held.text);
            try testing.expectEqualStrings(row.submits, held.submits.?);
        }
    }
    // An address the desk can't dial says why and answers nothing.
    for ([_][]const u8{ "", "ssh://me:x@host", "http://[fe80::1]:7297", "/run/rex.sock" }) |bad| {
        const got = boxRow(.{ .address = .{ .local = false } }, bad, &buf).?;
        try testing.expect(got.submits == null and got.text.len > 0);
    }
    try testing.expectEqualStrings("An ssh:// address can\u{2019}t carry a password.", boxRow(.{ .address = .{ .local = false } }, "ssh://me:x@host", &buf).?.text);
    try testing.expectEqualStrings("Type the address, ssh:// login, or socket path", boxRow(.{ .address = .{ .local = false } }, "", &buf).?.text);
    try testing.expect(boxRow(.{ .address = .{ .local = true } }, "/run/rex.sock", &buf).?.submits != null);
    try testing.expectEqualStrings("", boxRow(.port, "web", &buf).?.chord);
    for ([_][]const u8{ "99999", "10 abc" }) |wrong| {
        errdefer std.debug.print("{s}\n", .{wrong});
        const refused = boxRow(.{ .setting = fixture.rowOf("window.padding_x") }, wrong, &buf).?;
        try testing.expectEqualStrings("Must be a whole number from 0 to 32767", refused.text);
        try testing.expectEqualStrings("", refused.chord);
        try testing.expectEqual(@as(?[]const u8, null), refused.submits);
    }
    const listed = [_]ranking.Item{ .{ .title = "3000" }, .{ .title = "10.8.0.1:8000" }, .{ .title = "5173", .words = "vite" }, .{ .title = "8000" }, .{ .title = "8080" } };
    const above = try ranking.rank(testing.allocator, "8000", &listed, null);
    defer testing.allocator.free(above);
    try testing.expectEqualStrings("10.8.0.1:8000", listed[above[0]].title);
    const Port = struct { typed: []const u8, highlights: ?[]const u8 = null, extra: ?[]const u8 = null, submits: ?[]const u8 = null };
    for ([_]Port{
        .{ .typed = "", .highlights = "3000" },
        .{ .typed = "80", .extra = "Forward \u{201c}80\u{201d}", .submits = "80" },
        .{ .typed = "8000", .highlights = "8000" },
        .{ .typed = "vi", .highlights = "5173" },
        .{ .typed = "web", .extra = forwards.bad_spec },
        .{ .typed = "db:5432", .extra = "Forward \u{201c}db:5432\u{201d}", .submits = "db:5432" },
    }) |port| {
        errdefer std.debug.print("{s}\n", .{port.typed});
        const shown = try ranking.rank(testing.allocator, port.typed, &listed, null);
        defer testing.allocator.free(shown);
        const got = portChoice(port.typed, shown, &listed, &buf);
        try testing.expectEqual(port.highlights == null, got.at == shown.len);
        if (port.highlights) |title| try testing.expectEqualStrings(title, listed[shown[got.at]].title);
        try testing.expectEqual(port.extra == null, got.extra == null);
        const extra = got.extra orelse continue;
        try testing.expectEqualStrings(port.extra.?, extra.text);
        try testing.expectEqual(port.submits == null, extra.submits == null);
        if (port.submits) |want| try testing.expectEqualStrings(want, extra.submits.?);
    }
    const longest: [max_answer_bytes + 1]u8 = @splat('x');
    try testing.expectEqualStrings("Sign In", boxRow(.secret, "", &buf).?.text);
    try testing.expectEqual(@as(?[]const u8, null), boxRow(.secret, "", &buf).?.submits);
    try testing.expectEqualStrings(longest[1..], boxRow(.secret, longest[1..], &buf).?.submits.?);
    try testing.expectEqualStrings("Return", boxRow(.secret, "", &buf).?.chord);
    try testing.expectEqualStrings("That answer is too long.", boxRow(.secret, &longest, &buf).?.text);
    try testing.expectEqualStrings("", boxRow(.secret, &longest, &buf).?.chord);
    try testing.expectEqual(@as(?[]const u8, null), boxRow(.secret, &longest, &buf).?.submits);
    const r = try reply(testing.allocator, "7", cancelled);
    defer testing.allocator.free(r);
    try testing.expectEqualStrings("{\"call_id\":\"7\",\"result\":{\"cancelled\":true}}", r);
    const e = try refuse(testing.allocator, "8", "not_supported", "busy");
    defer testing.allocator.free(e);
    try testing.expectEqualStrings("{\"call_id\":\"8\",\"error\":{\"code\":\"not_supported\",\"message\":\"busy\"}}", e);
    try testing.expectError(error.UnknownPrompt, Prompt.parse(testing.allocator, "{\"call_id\":\"1\",\"prompt\":{\"kind\":\"color\"}}"));
}
