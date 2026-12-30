//! The shortcuts a person records in the desk: kept in shortcuts.json, the overrides layer each host is sent from its own keymap, the rows Change Shortcut… lists and Settings › Shortcuts filters, and what the recorder does with a press, and the shortcuts as Lua and their reset.
//! Building block: The shortcuts.
const std = @import("std");
const actions = @import("actions.zig");
const config = @import("config.zig");
const keymap = @import("keymap.zig");
const os = @import("../os.zig");
const press = @import("press.zig");

pub const file_name = "shortcuts.json";

pub const layer_name = "shortcuts";

const max_bytes = 256 * 1024;

/// The action a row stands for: its name, and the arguments its bindings
/// carry, as the server wrote them.
pub const Target = struct {
    name: []const u8,
    args: ?std.json.Value = null,

    pub fn eql(x: Target, y: Target) bool {
        return std.mem.eql(u8, x.name, y.name) and argsEql(x.args, y.args);
    }
};

/// One shortcut a person recorded, as the intent: the key the action (with
/// its arguments) is on, or none where it was cleared. A host's removals are
/// worked out from this against that host's own keymap (layerFor), so no
/// host is asked to remove a key it doesn't bind.
pub const Entry = struct { action: []const u8, args: ?std.json.Value = null, key: ?[]const u8 = null };

pub const Change = union(enum) { unchanged, changed, refused: []const u8 };

/// What shortcuts.json holds: the entries, in their own arena.
pub const Shortcuts = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry = &.{},
    unreadable: []const u8 = "",
    /// shortcuts.json's link target, which a record writes.
    target: []const u8 = "",
    /// What shortcuts.json last held as nom knows it, read at startup or
    /// written by nom: what a failed write puts back.
    disk: []const Entry = &.{},

    /// Reads dir/shortcuts.json.
    pub fn load(a: std.mem.Allocator, dir: []const u8) Shortcuts {
        var self: Shortcuts = .{ .arena = .init(a) };
        const aa = self.arena.allocator();
        const path = std.fs.path.join(aa, &.{ dir, file_name }) catch return self;
        self.target = std.Io.Dir.cwd().realPathFileAlloc(os.io(), path, aa) catch path;
        const bytes = std.Io.Dir.cwd().readFileAlloc(os.io(), path, aa, .limited(max_bytes)) catch |err| {
            if (err != error.FileNotFound) self.unreadable = std.fmt.allocPrint(aa, "{s} can't be read: {t}", .{ file_name, err }) catch "";
            return self;
        };
        self.entries = parse(aa, bytes) catch |err| {
            self.unreadable = std.fmt.allocPrint(aa, "{s} isn't a list of shortcuts: {t}", .{ file_name, err }) catch "";
            return self;
        };
        self.disk = self.entries;
        return self;
    }

    /// nom's write of bytes landed: the file holds them.
    pub fn landed(self: *Shortcuts, bytes: []const u8) void {
        self.disk = parse(self.arena.allocator(), bytes) catch return;
    }

    fn parse(aa: std.mem.Allocator, bytes: []const u8) ![]const Entry {
        const Raw = struct { shortcuts: []const Entry = &.{} };
        return (try std.json.parseFromSliceLeaky(Raw, aa, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always })).shortcuts;
    }

    pub fn deinit(self: *Shortcuts) void {
        self.arena.deinit();
    }

    /// Every recorded shortcut and removal gone: each action is back on the
    /// keys it had before. Whether any was held.
    pub fn reset(self: *Shortcuts) bool {
        const held = self.entries.len > 0;
        self.entries = &.{};
        return held;
    }

    /// The shortcuts as init.lua lines, for Copy Shortcuts as Lua.
    pub fn lua(self: *const Shortcuts, a: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(a);
        errdefer out.deinit();
        const w = &out.writer;
        for (self.entries) |e| {
            const key = e.key orelse {
                try w.print("-- {s}: cleared, which init.lua has no call for\n", .{e.action});
                continue;
            };
            if (e.args != null) {
                try w.print("-- {s} on {s}: Lua has no documented form for its arguments\n", .{ e.action, key });
                continue;
            }
            try w.writeAll("rex.bind(");
            try luaString(w, key);
            try w.writeAll(", ");
            try luaString(w, e.action);
            try w.writeAll(")\n");
        }
        return out.toOwnedSlice();
    }

    /// The file's text.
    pub fn text(self: *const Shortcuts, a: std.mem.Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(a);
        errdefer aw.deinit();
        var json: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2, .emit_null_optional_fields = false } };
        try json.write(.{ .shortcuts = self.entries });
        try aw.writer.writeByte('\n');
        return aw.toOwnedSlice();
    }

    /// Records the key for the action, which ends up on that key alone:
    /// its entry is replaced, and each host removes
    /// the other keys it binds it to. A null key clears it.
    pub fn record(self: *Shortcuts, target: Target, spelled: ?[]const u8) error{OutOfMemory}!Change {
        if (self.refusal()) |why| return .{ .refused = why };
        const aa = self.arena.allocator();
        var next: std.ArrayList(Entry) = .empty;
        for (self.entries) |e| {
            if (!std.mem.eql(u8, e.action, target.name) or !argsEql(e.args, target.args)) {
                try next.append(aa, e);
            } else if (config.same(?[]const u8, e.key, spelled)) return .unchanged;
        }
        try next.append(aa, .{ .action = try aa.dupe(u8, target.name), .args = try own(aa, target.args), .key = if (spelled) |s| try aa.dupe(u8, s) else null });
        self.entries = next.items;
        return .changed;
    }

    fn refusal(self: *const Shortcuts) ?[]const u8 {
        if (self.unreadable.len > 0) return self.unreadable;
        return if (self.target.len == 0) config.no_dir else null;
    }
};

fn luaString(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |ch| {
        if (ch == '"' or ch == '\\') try w.writeByte('\\');
        try w.writeByte(ch);
    }
    try w.writeByte('"');
}

pub fn layerFor(a: std.mem.Allocator, entries: []const Entry, km: *const keymap.Keymap) error{OutOfMemory}!keymap.Layer {
    var bindings: std.ArrayList(keymap.LayerBinding) = .empty;
    var removals: std.ArrayList(keymap.LayerRemoval) = .empty;
    for (entries) |e| {
        if (e.key) |s| {
            const keys = try a.alloc([]const u8, 1);
            keys[0] = s;
            try bindings.append(a, .{ .keys = keys, .action = e.action, .args = e.args });
        }
        for (km.bindings) |b| {
            if (b.mode.len > 0 or !std.mem.eql(u8, b.action, e.action) or !argsEql(b.args, e.args) or std.mem.eql(u8, b.source, layer_name)) continue;
            if (removed(removals.items, b.spelled, e.action)) continue;
            try removals.append(a, .{ .keys = b.spelled, .action = e.action });
        }
    }
    return .{ .name = layer_name, .bindings = bindings.items, .removals = removals.items };
}

fn removed(list: []const keymap.LayerRemoval, spelled: []const []const u8, action: []const u8) bool {
    for (list) |r| if (std.mem.eql(u8, r.action, action) and config.same([]const []const u8, r.keys, spelled)) return true;
    return false;
}

/// A copy of arguments in a, to outlive the keymap they were read from.
pub fn own(a: std.mem.Allocator, args: ?std.json.Value) error{OutOfMemory}!?std.json.Value {
    const held = args orelse return null;
    const text = try std.json.Stringify.valueAlloc(a, held, .{});
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch error.OutOfMemory;
}

pub fn markTheirs(km: *keymap.Keymap, recorded: []const Entry) void {
    for (km.bindings) |*b| b.theirs = !nomsOwn(b, recorded);
}

fn nomsOwn(b: *const keymap.Binding, recorded: []const Entry) bool {
    if (b.keys.len > 1) return false;
    if (actions.byName(b.action)) |spec| for (spec.chords) |chord| if (b.keys[0].same(keymap.parseKey(chord).?)) return true;
    for (recorded) |e| if (std.mem.eql(u8, e.action, b.action)) if (keymap.parseKey(e.key orelse continue)) |key| if (b.keys[0].same(key)) return true;
    return false;
}

pub fn argsEql(x: ?std.json.Value, y: ?std.json.Value) bool {
    const p = x orelse return y == null;
    const q = y orelse return false;
    return valueEql(p, q);
}

fn valueEql(p: std.json.Value, q: std.json.Value) bool {
    if (std.meta.activeTag(p) != std.meta.activeTag(q)) return false;
    return switch (p) {
        .null => true,
        .bool => |v| v == q.bool,
        .integer => |v| v == q.integer,
        .float => |v| v == q.float,
        .number_string => |v| std.mem.eql(u8, v, q.number_string),
        .string => |v| std.mem.eql(u8, v, q.string),
        .array => |v| blk: {
            if (v.items.len != q.array.items.len) break :blk false;
            for (v.items, q.array.items) |m, n| if (!valueEql(m, n)) break :blk false;
            break :blk true;
        },
        .object => |v| blk: {
            if (v.count() != q.object.count()) break :blk false;
            var it = v.iterator();
            while (it.next()) |e| {
                const other = q.object.get(e.key_ptr.*) orelse break :blk false;
                if (!valueEql(e.value_ptr.*, other)) break :blk false;
            }
            break :blk true;
        },
    };
}

/// One line of Change Shortcut…'s list: an action, or one of its
/// arguments, with the chords it has now.
pub const Row = struct {
    target: Target,
    title: []const u8,
    category: []const u8,
    /// Each chord's label, or "None".
    chords: []const u8,
    /// The same with rex's own key names, which the filter finds too.
    rex_chords: []const u8 = "",
};

pub const none = "None";

/// Whether a row answers Settings › Shortcuts' filter: its title, its
/// action's name or one of its chords holds the text, in any case, a key
/// named as shown or as rex names it (Return, enter). A key
/// typed as a chord finds everything bound to it.
pub fn matches(row: Row, query: []const u8) bool {
    if (query.len == 0) return true;
    inline for (.{ row.title, row.target.name, row.chords, row.rex_chords }) |text| if (std.ascii.findIgnoreCase(text, query) != null) return true;
    return false;
}

const server_category = "Actions";

/// Change Shortcut…'s rows, in a: every action the desk or the server
/// offers, by category in the order each first appears, each with one row
/// for every arguments value its bindings carry (Go to Tab 1…9).
pub fn rows(a: std.mem.Allocator, km: *const keymap.Keymap) error{OutOfMemory}![]Row {
    var all: std.ArrayList(Row) = .empty;
    for (actions.table) |spec| if (!spec.hidden) try addRows(a, km, &all, spec.name, spec.title, spec.category);
    for (km.server_actions) |sa| if (sa.title.len > 0) try addRows(a, km, &all, sa.name, sa.title, if (sa.category.len > 0) sa.category else server_category);
    var out: std.ArrayList(Row) = .empty;
    for (all.items) |row| {
        if (listed(out.items, row.category)) continue;
        for (all.items) |other| if (std.mem.eql(u8, other.category, row.category)) try out.append(a, other);
    }
    return out.items;
}

fn listed(list: []const Row, category: []const u8) bool {
    for (list) |row| if (std.mem.eql(u8, row.category, category)) return true;
    return false;
}

fn hasArgs(list: []const Row, args: ?std.json.Value) bool {
    for (list) |row| if (argsEql(row.target.args, args)) return true;
    return false;
}

fn addRows(a: std.mem.Allocator, km: *const keymap.Keymap, out: *std.ArrayList(Row), name_in: []const u8, title_in: []const u8, category_in: []const u8) !void {
    const first = out.items.len;
    // The strings are the keymap's, which a refetch frees while the recorder is open.
    const name = try a.dupe(u8, name_in);
    const title = try a.dupe(u8, title_in);
    const category = try a.dupe(u8, category_in);
    try out.append(a, .{ .target = .{ .name = name }, .title = title, .category = category, .chords = try chordsOf(a, km, .{ .name = name }, keymap.label), .rex_chords = try chordsOf(a, km, .{ .name = name }, keymap.rexLabel) });
    for (km.bindings) |b| {
        if (b.mode.len > 0 or b.args == null or !std.mem.eql(u8, b.action, name)) continue;
        if (hasArgs(out.items[first..], b.args)) continue;
        const target: Target = .{ .name = name, .args = try own(a, b.args) };
        try out.append(a, .{ .target = target, .title = try std.fmt.allocPrint(a, "{s} {s}", .{ title, try argWords(a, b.args.?) }), .category = category, .chords = try chordsOf(a, km, target, keymap.label), .rex_chords = try chordsOf(a, km, target, keymap.rexLabel) });
    }
}

/// The row for one action by itself, with no arguments: Ctrl+Return on a
/// command of the palette records its shortcut.
pub fn single(a: std.mem.Allocator, km: *const keymap.Keymap, name: []const u8, title: []const u8) error{OutOfMemory}!Row {
    const own_name = try a.dupe(u8, name);
    return .{ .target = .{ .name = own_name }, .title = try a.dupe(u8, title), .category = "", .chords = try chordsOf(a, km, .{ .name = own_name }, keymap.label) };
}

fn argWords(a: std.mem.Allocator, args: std.json.Value) ![]const u8 {
    if (args != .object) return std.json.Stringify.valueAlloc(a, args, .{});
    var out: std.ArrayList(u8) = .empty;
    var it = args.object.iterator();
    while (it.next()) |e| {
        if (out.items.len > 0) try out.append(a, ' ');
        switch (e.value_ptr.*) {
            .string => |s| try out.appendSlice(a, s),
            else => try out.appendSlice(a, try std.json.Stringify.valueAlloc(a, e.value_ptr.*, .{})),
        }
    }
    return out.items;
}

/// The labels of the action's bindings outside every mode, a sequence's
/// keys spaced, or "None".
fn chordsOf(a: std.mem.Allocator, km: *const keymap.Keymap, target: Target, spell: *const fn (keymap.Key, []u8) []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (km.bindings) |b| {
        if (b.mode.len > 0 or !std.mem.eql(u8, b.action, target.name) or !argsEql(b.args, target.args)) continue;
        if (out.items.len > 0) try out.appendSlice(a, ", ");
        for (b.keys, 0..) |k, i| {
            var buf: [48]u8 = undefined;
            if (i > 0) try out.append(a, ' ');
            try out.appendSlice(a, spell(k, &buf));
        }
    }
    return if (out.items.len > 0) out.items else none;
}

/// What the recorder does with a press.
pub const Verdict = union(enum) {
    /// A modifier alone: it waits for the key.
    ignore,
    /// Escape.
    cancel,
    /// Backspace with no modifier, as GNOME Settings does.
    clear,
    /// A key rex has no name for, or no Ctrl, Alt or Super on a key that
    /// isn't F1 to F12.
    refuse,
    /// The key as rex spells it, in the buffer's bytes.
    save: []const u8,
};

pub const refused = "That key can't be written as a shortcut.";
pub const unset = "No shortcut yet";

/// The key as rex writes it: a named key, the character the key types
/// with no modifier, a digit by its position (as the defaults spell Go to
/// Tab), or any key a layout types no ASCII character with, by its position.
fn keyName(p: keymap.Press, buf: *[16]u8) ?[]const u8 {
    if (std.mem.startsWith(u8, p.code, "Digit") and p.code.len == 6) return std.fmt.bufPrint(buf, "[{s}]", .{p.code}) catch null;
    for (keymap.named) |n| if (std.mem.eql(u8, n[1], p.name)) return n[1];
    if (p.name.len > 1 and (p.name[0] == 'F' or p.name[0] == 'f')) {
        const n = std.fmt.parseInt(u8, p.name[1..], 10) catch return null;
        return if (n >= 1 and n <= 12) std.ascii.lowerString(buf, p.name) else null;
    }
    if (p.name.len == 1 and std.ascii.isPrint(p.name[0]) and p.name[0] != ' ') return p.name;
    if (p.name.len > 0 and p.name[0] >= 0x80 and p.code.len > 0) return std.fmt.bufPrint(buf, "[{s}]", .{p.code}) catch null;
    return null;
}

pub fn judge(p: keymap.Press, buf: *[48]u8) Verdict {
    if (p.name.len == 0 and press.isModifier(p)) return .ignore;
    const bare = !p.ctrl and !p.alt and !p.shift and !p.super;
    if (bare and std.mem.eql(u8, p.name, "escape")) return .cancel;
    if (bare and std.mem.eql(u8, p.name, "backspace")) return .clear;
    var key_buf: [16]u8 = undefined;
    const key = keyName(p, &key_buf) orelse return .refuse;
    if (!(p.ctrl or p.alt or p.super) and !keymap.isFunctionKey(key)) return .refuse;
    var w = std.Io.Writer.fixed(buf);
    inline for (.{ .{ "ctrl", "ctrl+" }, .{ "alt", "alt+" }, .{ "shift", "shift+" }, .{ "super", "cmd+" } }) |m| {
        if (@field(p, m[0])) w.writeAll(m[1]) catch return .refuse;
    }
    w.writeAll(key) catch return .refuse;
    return .{ .save = w.buffered() };
}

const testing = std.testing;
const test_shortcuts = @import("test_shortcuts.zig");

test "a remote host's keymap opens Microphone…, Speaker… or Change Shortcut… and runs Install Rex for Agents by no key, sequence, mode or action of its own, and what its palette key opens is marked as its own; nom's own chords and the person's recorded shortcut are the person's, as all of this computer's keymap is" {
    const answer =
        \\{"bindings":[
        \\{"keys":["l"],"action":"client.host.microphone","source":"nom-defaults"},
        \\{"keys":["ctrl+a","l"],"action":"client.host.speaker","source":"init.lua:2"},
        \\{"keys":["g"],"action":"client.shortcuts.edit","source":"init.lua:3"},
        \\{"keys":["m"],"action":"client.host.microphone","mode":"nomtest","source":"init.lua:4"},
        \\{"keys":["ctrl+alt+m"],"action":"client.host.microphone","source":"shortcuts"},
        \\{"keys":["p"],"action":"client.palette.toggle","source":"init.lua:5"},
        \\{"keys":["ctrl+shift+p"],"action":"client.palette.toggle","source":"nom-defaults"},
        \\{"keys":["a"],"action":"client.agents.setup","source":"init.lua:6"}],
        \\"actions":[{"name":"client.host.microphone","title":"Listen"},{"name":"mylayout","title":"Dev Layout"}]}
    ;
    const ctx: actions.Ctx = .{ .host_up = true };
    var ours = try keymap.Keymap.parse(testing.allocator, answer);
    defer ours.deinit();
    for (ours.bindings) |*b| try testing.expect(ours.available(b, ctx));
    var remote = try keymap.Keymap.parse(testing.allocator, answer);
    defer remote.deinit();
    markTheirs(&remote, &.{.{ .action = "client.host.microphone", .key = "ctrl+alt+m" }});
    for (remote.bindings, [_]bool{ false, false, false, false, true, true, true, false }) |*b, runs| try testing.expectEqual(runs, remote.available(b, ctx));
    try testing.expect(remote.bindings[5].run().?.theirs);
    try testing.expect(!remote.bindings[6].run().?.theirs);
    try testing.expectEqual(@as(usize, 1), remote.server_actions.len);
}

test "a recorded shortcut is the person's intent, one per action and arguments, and each host's layer removes the keys that host binds it to beneath, as it spelled them and not a mode's, the recorded key too where the host binds it beneath, never the layer's own binding, so a host that doesn't bind a key has no removal of it; recording again replaces it, the same key changes nothing, clearing keeps a cleared entry, and Go to Tab 2 leaves Go to Tab 1; the rows list each category's actions with their chords, one per arguments value; the filter finds a row by its title, its action or a chord; the recorder saves Ctrl+Insert as rex names it and refuses Insert bare; Copy Shortcuts as Lua writes rex.bind for a key and an action and a comment for what has no documented form; reset empties the list" {
    const fixture =
        \\{"bindings":[
        \\{"keys":["ctrl+shift+t"],"action":"client.tab.new","source":"nom-defaults"},
        \\{"keys":["alt+[Digit1]"],"action":"client.tab.goto","args":{"index":1},"source":"nom-defaults"},
        \\{"keys":["alt+[Digit2]"],"action":"client.tab.goto","args":{"index":2},"source":"nom-defaults"},
        \\{"keys":["ctrl+x"],"action":"client.tab.new","source":"init.lua:3"},
        \\{"keys":["ctrl+a","c"],"action":"client.tab.new","source":"init.lua:4"},
        \\{"keys":["ctrl+shift+pageup"],"action":"pane.zoom","source":"init.lua:6"},
        \\{"keys":["ctrl+alt+enter"],"action":"pane.zoom","source":"init.lua:7"},
        \\{"keys":["f5"],"action":"client.tab.new","mode":"nomtest","source":"init.lua:5"}],
        \\"actions":[{"name":"mylayout","kind":"lua","title":"Dev Layout","category":"Dev"},{"name":"notes.clear","kind":"block","title":"Clear Notes","keys":[{"key":"G"},{"key":"ctrl+R"}]}]}
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var km = try keymap.Keymap.parse(testing.allocator, fixture);
    defer km.deinit();
    var held = Shortcuts.load(testing.allocator, "/nonexistent");
    defer held.deinit();

    const list = try rows(a, &km);
    const new_tab: Target = .{ .name = "client.tab.new" };
    try testing.expectEqual(Change.changed, try held.record(new_tab, "ctrl+alt+shift+j"));
    try testing.expectEqualStrings(
        \\{"name":"shortcuts","bindings":[{"keys":["ctrl+alt+shift+j"],"action":"client.tab.new"}],"removals":[{"keys":["ctrl+shift+t"],"action":"client.tab.new"},{"keys":["ctrl+x"],"action":"client.tab.new"},{"keys":["ctrl+a","c"],"action":"client.tab.new"}]}
    , try test_shortcuts.layerText(a, try layerFor(a, held.entries, &km)));
    // Another host binds only the default: it is sent the one removal it has.
    var other = try keymap.Keymap.parse(testing.allocator,
        \\{"bindings":[{"keys":["ctrl+shift+t"],"action":"client.tab.new","source":"nom-defaults"},{"keys":["ctrl+y"],"action":"client.tab.goto","args":{"index":1},"source":"init.lua:2"}]}
    );
    defer other.deinit();
    try testing.expectEqualStrings(
        \\{"name":"shortcuts","bindings":[{"keys":["ctrl+alt+shift+j"],"action":"client.tab.new"}],"removals":[{"keys":["ctrl+shift+t"],"action":"client.tab.new"}]}
    , try test_shortcuts.layerText(a, try layerFor(a, held.entries, &other)));
    // As rex answers with the layer: the recorded key is the layer's own, and takes no removal.
    var answered = try keymap.Keymap.parse(testing.allocator,
        \\{"bindings":[{"keys":["ctrl+alt+shift+j"],"action":"client.tab.new","source":"shortcuts"}]}
    );
    defer answered.deinit();
    try testing.expectEqual(@as(usize, 0), (try layerFor(a, held.entries, &answered)).removals.len);
    try testing.expectEqual(Change.changed, try held.record(new_tab, "ctrl+alt+k"));
    try testing.expectEqual(Change.unchanged, try held.record(new_tab, "ctrl+alt+k"));
    try testing.expectEqual(Change.changed, try held.record(new_tab, "ctrl+x"));
    try testing.expectEqualStrings(
        \\{"name":"shortcuts","bindings":[{"keys":["ctrl+x"],"action":"client.tab.new"}],"removals":[{"keys":["ctrl+shift+t"],"action":"client.tab.new"},{"keys":["ctrl+x"],"action":"client.tab.new"},{"keys":["ctrl+a","c"],"action":"client.tab.new"}]}
    , try test_shortcuts.layerText(a, try layerFor(a, held.entries, &km)));
    // Cleared: no binding, and each host still removes what it binds.
    try testing.expectEqual(Change.changed, try held.record(new_tab, null));
    const cleared = try layerFor(a, held.entries, &km);
    try testing.expectEqual(@as(usize, 0), cleared.bindings.len);
    try testing.expectEqual(@as(usize, 3), cleared.removals.len);
    try testing.expectEqual(Change.unchanged, try held.record(new_tab, null));

    // Go to Tab 2 on Alt+7 removes Alt+2 only, and leaves Go to Tab 1 where it is.
    try testing.expectEqual(Change.changed, try held.record(test_shortcuts.rowTitled(list, "Go to Tab 2").target, "alt+[Digit7]"));
    const two = try layerFor(a, held.entries, &km);
    try testing.expectEqual(@as(usize, 4), two.removals.len);
    try testing.expectEqualStrings("alt+[Digit2]", two.removals[3].keys[0]);
    try testing.expectEqual(@as(?i64, 2), two.bindings[0].args.?.object.get("index").?.integer);
    try testing.expectEqual(Change.changed, try held.record(test_shortcuts.rowTitled(list, "Go to Tab 1").target, "alt+[Digit8]"));
    const both = try layerFor(a, held.entries, &km);
    try testing.expectEqual(@as(usize, 2), both.bindings.len);
    try testing.expectEqual(@as(usize, 5), both.removals.len);
    // A server action nothing binds has nothing to remove.
    try testing.expectEqual(Change.changed, try held.record(.{ .name = "mylayout" }, "ctrl+shift+alt+l"));
    const lua = try layerFor(a, held.entries, &km);
    try testing.expectEqual(@as(usize, 3), lua.bindings.len);
    try testing.expectEqual(@as(usize, 5), lua.removals.len);
    // A refetch frees the keymap the rows were listed from while the recorder is open: the row holds its own strings.
    {
        var gone = try keymap.Keymap.parse(testing.allocator, fixture);
        const held_rows = try rows(a, &gone);
        const lone = try single(a, &gone, gone.server_actions[0].name, gone.server_actions[0].title);
        gone.deinit();
        var scratch = Shortcuts.load(testing.allocator, "/nonexistent");
        defer scratch.deinit();
        try testing.expectEqual(Change.changed, try scratch.record(test_shortcuts.rowTitled(held_rows, "Dev Layout").target, "ctrl+alt+d"));
        try testing.expectEqualStrings("mylayout", scratch.entries[0].action);
        try testing.expectEqualStrings("Dev Layout", lone.title);
        try testing.expectEqualStrings("Dev", held_rows[held_rows.len - 2].category);
        try testing.expectEqual(Change.changed, try scratch.record(.{ .name = "notes.clear" }, "ctrl+alt+n"));
        const notes = try layerFor(a, scratch.entries, &km);
        try testing.expectEqual(@as(usize, 2), notes.removals.len);
        try testing.expectEqualStrings("G", notes.removals[0].keys[0]);
        try testing.expectEqualStrings("ctrl+R", notes.removals[1].keys[0]);
    }

    // The rows: each category together, in the order each first appears; the chords of every binding outside a mode.
    var seen: std.ArrayList([]const u8) = .empty;
    for (list, 0..) |row, i| {
        if (i > 0 and std.mem.eql(u8, row.category, list[i - 1].category)) continue;
        for (seen.items) |category| try testing.expect(!std.mem.eql(u8, category, row.category));
        try seen.append(a, row.category);
    }
    try testing.expectEqualStrings("App", list[0].category);
    try testing.expectEqualStrings("Actions", list[list.len - 1].category);
    const chords = [_][2][]const u8{
        .{ "New Tab", "Ctrl+Shift+T, Ctrl+X, Ctrl+A C" },
        .{ "Go to Tab", none },
        .{ "Go to Tab 1", "Alt+1" },
        .{ "Go to Tab 2", "Alt+2" },
        .{ "Clear Notes", "Shift+G, Ctrl+Shift+R" },
        .{ "Change Shortcut…", none },
    };
    for (chords) |want| try testing.expectEqualStrings(want[1], test_shortcuts.rowTitled(list, want[0]).chords);
    for (list) |row| try testing.expect(!std.mem.eql(u8, row.title, "Enter Mode"));

    // Settings › Shortcuts' filter finds a row by its title, its action or any chord, as typed in any case.
    const new_row = test_shortcuts.rowTitled(list, "New Tab");
    for ([_][]const u8{ "", "new", "TAB.NEW", "ctrl+x", "ctrl+SHIFT+t" }) |query| try testing.expect(matches(new_row, query));
    const zoom = test_shortcuts.rowTitled(list, "Zoom Pane");
    for ([_][]const u8{ "ctrl+alt+enter", "return", "pageup", "page up" }) |query| try testing.expect(matches(zoom, query));
    for ([_][]const u8{ "ctrl+k", "tab 2", "None" }) |query| try testing.expect(!matches(new_row, query));
    try testing.expect(matches(test_shortcuts.rowTitled(list, "Dev Layout"), "none"));
    // A row's target is its action with its arguments: Go to Tab 2's, read again, and not Go to Tab 1's.
    const tab_2 = test_shortcuts.rowTitled(list, "Go to Tab 2").target;
    try testing.expect(tab_2.eql(.{ .name = "client.tab.goto", .args = try own(arena.allocator(), tab_2.args) }));
    try testing.expect(!tab_2.eql(test_shortcuts.rowTitled(list, "Go to Tab 1").target));

    var spelled: [48]u8 = undefined;
    try testing.expectEqualDeep(Verdict{ .save = "ctrl+insert" }, judge(.{ .ctrl = true, .code = "Insert", .name = "insert" }, &spelled));
    try testing.expectEqualDeep(Verdict.refuse, judge(.{ .code = "Insert", .name = "insert" }, &spelled));

    // Copy Shortcuts as Lua: rex.bind's documented form for a key and an action, and a comment, never a guess, for a cleared one and one with arguments.
    try testing.expectEqual(Change.changed, try held.record(.{ .name = "client.tab.next" }, "ctrl+alt+q\"\\"));
    const written = try held.lua(a);
    try testing.expectEqualStrings(
        \\-- client.tab.new: cleared, which init.lua has no call for
        \\-- client.tab.goto on alt+[Digit7]: Lua has no documented form for its arguments
        \\-- client.tab.goto on alt+[Digit8]: Lua has no documented form for its arguments
        \\rex.bind("ctrl+shift+alt+l", "mylayout")
        \\rex.bind("ctrl+alt+q\"\\", "client.tab.next")
        \\
    , written);
    try testing.expect(held.reset());
    try testing.expectEqualStrings("", try held.lua(a));
    try testing.expect(!held.reset());
}

test "shortcuts.json: a missing file holds no shortcuts, the entries are read back as written with a cleared one's key left out, and one that can't be read is ignored, says why and takes no record over it, as with no config directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(os.io(), ".", testing.allocator);
    defer testing.allocator.free(dir);
    var none_yet = Shortcuts.load(testing.allocator, dir);
    defer none_yet.deinit();
    try testing.expectEqualStrings("", none_yet.unreadable);
    try tmp.dir.writeFile(os.io(), .{ .sub_path = file_name, .data = "{\"shortcuts\":[{\"action\":\"client.tab.new\",\"key\":\"ctrl+shift+alt+j\"},{\"action\":\"client.tab.goto\",\"args\":{\"index\":3}}]}" });
    var read = Shortcuts.load(testing.allocator, dir);
    defer read.deinit();
    try testing.expectEqualStrings("", read.unreadable);
    try testing.expectEqual(@as(usize, 2), read.entries.len);
    try testing.expect(read.entries[1].key == null and read.entries[1].args != null);
    const text = try read.text(testing.allocator);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "\"key\": \"ctrl+shift+alt+j\"") != null and std.mem.indexOf(u8, text, "null") == null and std.mem.endsWith(u8, text, "}\n"));
    // What the file holds follows nom's landed writes, apart from the entries held.
    try testing.expectEqual(@as(usize, 2), read.disk.len);
    read.landed("{\"shortcuts\":[]}");
    try testing.expect(read.disk.len == 0 and read.entries.len == 2);
    try tmp.dir.writeFile(os.io(), .{ .sub_path = file_name, .data = "{\"shortcuts\": 3" });
    var bad = Shortcuts.load(testing.allocator, dir);
    defer bad.deinit();
    try testing.expect(std.mem.startsWith(u8, bad.unreadable, "shortcuts.json isn't a list of shortcuts"));
    try testing.expectEqualDeep(Change{ .refused = bad.unreadable }, try bad.record(.{ .name = "client.tab.new" }, "ctrl+alt+k"));
    try testing.expectEqual(@as(usize, 0), bad.entries.len);
    var nowhere: Shortcuts = .{ .arena = .init(testing.allocator) };
    defer nowhere.deinit();
    try testing.expectEqualDeep(Change{ .refused = config.no_dir }, try nowhere.record(.{ .name = "client.tab.new" }, "ctrl+alt+k"));
    try testing.expectEqual(@as(usize, 0), nowhere.entries.len);
}
