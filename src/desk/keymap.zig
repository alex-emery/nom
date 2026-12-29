//! Keys in rex's chord syntax: the desk's default bindings, a host's keymap with its sequences and modes, and matching a press.
const std = @import("std");
const api = @import("../rex/api.zig");
const actions = @import("actions.zig");
const prompts = @import("prompts.zig");
const keys = @import("../term/keys.zig");

pub const layer_name = "nom-defaults";

pub const LayerBinding = struct { keys: []const []const u8, action: []const u8, args: ?std.json.Value = null };

pub const LayerRemoval = struct { keys: []const []const u8, action: []const u8 };

/// A layer of overrides: the shortcuts a person recorded.
pub const Layer = struct { name: []const u8, bindings: []const LayerBinding = &.{}, removals: []const LayerRemoval = &.{} };

pub fn writeLayer(json: *std.json.Stringify, layer: Layer) !void {
    try json.beginObject();
    try json.objectField("name");
    try json.write(layer.name);
    try json.objectField("bindings");
    try json.beginArray();
    for (layer.bindings) |b| {
        try json.beginObject();
        try json.objectField("keys");
        try json.write(b.keys);
        try json.objectField("action");
        try json.write(b.action);
        if (b.args) |args| {
            try json.objectField("args");
            try json.write(args);
        }
        try json.endObject();
    }
    try json.endArray();
    try json.objectField("removals");
    try json.write(layer.removals);
    try json.endObject();
}

pub fn encodeDefaults(a: std.mem.Allocator, overrides: []const Layer) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    var json: std.json.Stringify = .{ .writer = &aw.writer };
    try json.beginObject();
    try prompts.writeOffer(&json);
    try json.objectField("defaults");
    try json.beginArray();
    try json.beginObject();
    try json.objectField("name");
    try json.write(layer_name);
    try json.objectField("bindings");
    try json.beginArray();
    for (actions.table) |spec| for (spec.chords) |chord| {
        try json.beginObject();
        try json.objectField("keys");
        try json.write(&[_][]const u8{chord});
        try json.objectField("action");
        try json.write(spec.name);
        if (actions.gotoIndex(chord)) |index| if (spec.action == .tab_goto) {
            try json.objectField("args");
            try json.write(.{ .index = index });
        };
        try json.endObject();
    };
    try json.endArray();
    try json.endObject();
    try json.endArray();
    if (overrides.len > 0) {
        try json.objectField("overrides");
        try json.beginArray();
        for (overrides) |layer| try writeLayer(&json, layer);
        try json.endArray();
    }
    try json.endObject();
    return aw.toOwnedSlice();
}

/// rex's modifiers, read as written: cmd is Super.
pub const Mods = packed struct(u4) { ctrl: bool = false, alt: bool = false, shift: bool = false, cmd: bool = false };

/// One chord in rex's syntax: modifiers, then a key name or character, or
/// a physical key's W3C code in brackets.
pub const Key = struct {
    mods: Mods = .{},
    key: []const u8,
    code: bool = false,
    typed: bool = false,

    /// The same chord, its key named in either case.
    pub fn same(a: Key, b: Key) bool {
        return a.mods == b.mods and a.code == b.code and eql(a.key, b.key);
    }
};

pub fn parseKey(text: []const u8) ?Key {
    var mods: Mods = .{};
    var rest = text;
    while (std.mem.indexOfScalar(u8, rest, '+')) |i| {
        if (i == 0) break;
        const m = rest[0..i];
        if (eql(m, "ctrl") or eql(m, "control")) {
            mods.ctrl = true;
        } else if (eql(m, "alt") or eql(m, "opt") or eql(m, "option")) {
            mods.alt = true;
        } else if (eql(m, "shift")) {
            mods.shift = true;
        } else if (eql(m, "cmd") or eql(m, "command") or eql(m, "super") or eql(m, "meta") or eql(m, "win")) {
            mods.cmd = true;
        } else return null;
        rest = rest[i + 1 ..];
    }
    if (rest.len == 0) return null;
    if (rest.len > 2 and rest[0] == '[' and rest[rest.len - 1] == ']') return .{ .mods = mods, .key = rest[1 .. rest.len - 1], .code = true };
    return .{ .mods = mods, .key = rest };
}

fn parseBlockKey(text: []const u8) ?Key {
    var k = parseKey(text) orelse return null;
    if (k.code or (std.unicode.utf8CountCodepoints(k.key) catch return null) != 1) return k;
    k.typed = k.mods == Mods{};
    if (!k.typed and std.ascii.isUpper(k.key[0])) k.mods.shift = true;
    return k;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// A key press on Linux: the modifiers held, the key's W3C code, and its
/// name: rex's name for a named key, else the character it types with no
/// modifier. `typed` is the character it types as pressed.
pub const Press = struct { ctrl: bool = false, alt: bool = false, shift: bool = false, super: bool = false, code: []const u8 = "", name: []const u8 = "", typed: []const u8 = "" };

const aliases = [_][2][]const u8{ .{ "esc", "escape" }, .{ "return", "enter" }, .{ "pgup", "pageup" }, .{ "pgdn", "pagedown" }, .{ "pgdown", "pagedown" }, .{ "del", "delete" } };

/// A key's name as rex spells it.
fn unalias(name: []const u8) []const u8 {
    for (aliases) |pair| if (eql(name, pair[0])) return pair[1];
    return name;
}

pub fn matches(k: Key, p: Press) bool {
    if (k.typed) return !p.ctrl and !p.alt and !p.super and std.mem.eql(u8, k.key, p.typed);
    if (p.ctrl != k.mods.ctrl or p.alt != k.mods.alt or p.shift != k.mods.shift or p.super != k.mods.cmd) return false;
    if (k.code) return eql(k.key, p.code);
    return eql(unalias(k.key), p.name);
}

pub fn label(k: Key, buf: []u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    if (k.mods.ctrl) w.writeAll("Ctrl+") catch {};
    if (k.mods.shift or (k.typed and std.ascii.isUpper(k.key[0]))) w.writeAll("Shift+") catch {};
    if (k.mods.alt) w.writeAll("Alt+") catch {};
    if (k.mods.cmd) w.writeAll("Super+") catch {};
    const name = if (k.code and std.mem.startsWith(u8, k.key, "Digit")) k.key[5..] else k.key;
    if (name.len > 0) {
        w.writeByte(std.ascii.toUpper(name[0])) catch {};
        w.writeAll(name[1..]) catch {};
    }
    return w.buffered();
}

/// A key sent to rex as client.key, after the earlier keys of the
/// sequence it ends: "Ctrl+B Left".
pub fn eventLabel(prefix: ?[]const []const u8, event: keys.KeyEvent, buf: []u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    var one: [48]u8 = undefined;
    for (prefix orelse &.{}) |spelled| if (parseKey(spelled)) |k| {
        w.writeAll(label(k, &one)) catch {};
        w.writeByte(' ') catch {};
    };
    const cp = event.unshifted_codepoint;
    const typed = [1]u8{if (cp > ' ' and cp < 0x7f) @intCast(cp) else 0};
    const name = if (typed[0] != 0) typed[0..] else if (std.mem.startsWith(u8, event.key, "arrow_")) event.key["arrow_".len..] else event.key;
    w.writeAll(label(.{ .mods = .{ .ctrl = event.mods.ctrl, .alt = event.mods.alt, .shift = event.mods.shift, .cmd = event.mods.super }, .key = name }, &one)) catch {};
    return w.buffered();
}

/// `k` in GTK's accelerator syntax, for a menu to show the chord; null for
/// a key GDK has no name for here.
pub fn accel(k: Key, buf: []u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    inline for (.{ .{ "ctrl", "<Control>" }, .{ "shift", "<Shift>" }, .{ "alt", "<Alt>" }, .{ "cmd", "<Super>" } }) |m| {
        if (@field(k.mods, m[0])) w.writeAll(m[1]) catch return null;
    }
    var name = k.key;
    if (k.code) {
        if (name.len == 6 and std.mem.startsWith(u8, name, "Digit")) {
            name = name[5..];
        } else if (name.len == 4 and std.mem.startsWith(u8, name, "Key")) {
            name = ascii[std.ascii.toLower(name[3])..][0..1];
        } else if (nameOfCode(name)) |named_key| {
            name = named_key;
        } else for (us_keys) |u| {
            if (std.mem.eql(u8, u[2], name)) name = ascii[u[0]..][0..1];
        }
    }
    name = unalias(name);
    const gdk: []const u8 = if (name.len == 1 and std.ascii.isAlphanumeric(name[0])) ascii[std.ascii.toLower(name[0])..][0..1] else if (name.len == 1) for (gdk_punct) |p| {
        if (p[0] == name[0]) break p[1];
    } else return null else for (gdk_named) |n| {
        if (eql(n[0], name)) break n[1];
    } else if (isFunctionKey(name)) {
        w.print("F{s}", .{name[1..]}) catch return null;
        return w.buffered();
    } else return null;
    w.writeAll(gdk) catch return null;
    return w.buffered();
}

/// GDK's keysym names for rex's named keys and for the characters US keys
/// type besides letters and digits.
const gdk_named = [_][2][]const u8{
    .{ "left", "Left" }, .{ "right", "Right" },   .{ "up", "Up" },          .{ "down", "Down" },           .{ "enter", "Return" },
    .{ "tab", "Tab" },   .{ "escape", "Escape" }, .{ "space", "space" },    .{ "backspace", "BackSpace" }, .{ "delete", "Delete" },
    .{ "home", "Home" }, .{ "end", "End" },       .{ "pageup", "Page_Up" }, .{ "pagedown", "Page_Down" },  .{ "insert", "Insert" },
};
const gdk_punct = [_]struct { u8, []const u8 }{
    .{ '-', "minus" },       .{ '=', "equal" }, .{ '[', "bracketleft" }, .{ ']', "bracketright" }, .{ '\\', "backslash" }, .{ ';', "semicolon" },
    .{ '\'', "apostrophe" }, .{ '`', "grave" }, .{ ',', "comma" },       .{ '.', "period" },       .{ '/', "slash" },      .{ ' ', "space" },
};

pub fn isFunctionKey(name: []const u8) bool {
    return name.len >= 2 and (name[0] == 'f' or name[0] == 'F') and std.ascii.isDigit(name[1]);
}

/// rex's name for a named key from its W3C code; null for a key that
/// types a character.
pub fn nameOfCode(code: []const u8) ?[]const u8 {
    for (named) |n| if (std.mem.eql(u8, n[0], code)) return n[1];
    if (isFunctionKey(code)) return code;
    return null;
}

pub const named = [_][2][]const u8{
    .{ "ArrowLeft", "left" }, .{ "ArrowRight", "right" },    .{ "ArrowUp", "up" },        .{ "ArrowDown", "down" },
    .{ "Enter", "enter" },    .{ "NumpadEnter", "enter" },   .{ "Tab", "tab" },           .{ "Escape", "escape" },
    .{ "Space", "space" },    .{ "Backspace", "backspace" }, .{ "Delete", "delete" },     .{ "Home", "home" },
    .{ "End", "end" },        .{ "PageUp", "pageup" },       .{ "PageDown", "pagedown" }, .{ "Insert", "insert" },
};

/// The US keys that type a character other than a letter or a digit, and
/// what each types with Shift.
const us_keys = [_]struct { u8, u8, []const u8 }{
    .{ ' ', ' ', "Space" },        .{ '-', '_', "Minus" },      .{ '=', '+', "Equal" },     .{ '[', '{', "BracketLeft" },
    .{ ']', '}', "BracketRight" }, .{ '\\', '|', "Backslash" }, .{ ';', ':', "Semicolon" }, .{ '\'', '"', "Quote" },
    .{ '`', '~', "Backquote" },    .{ ',', '<', "Comma" },      .{ '.', '>', "Period" },    .{ '/', '?', "Slash" },
};
const us_digits_shifted = ")!@#$%^&*(";

/// What a named key's press reports as its unshifted codepoint, as GTK
/// reads it from the key's keysym.
const named_codepoints = [_]struct { []const u8, u21 }{ .{ "enter", '\r' }, .{ "tab", '\t' }, .{ "escape", 0x1b }, .{ "backspace", 0x08 }, .{ "delete", 0x7f } };

const ascii = blk: {
    var all: [128]u8 = undefined;
    for (&all, 0..) |*ch, i| ch.* = i;
    break :blk all;
};

/// The key event Send Key sends for `k`, as a US keyboard types it: the
/// physical key that types its character, or its named key, with its
/// modifiers, and the text it types when no modifier but Shift is held.
/// Null for a key no US key types.
pub fn keyEvent(k: Key, buf: *[24]u8) ?keys.KeyEvent {
    const name = unalias(k.key);
    var unshifted: u8 = 0;
    var shifted: u8 = 0;
    var rex_name: []const u8 = undefined;
    if (k.code) {
        rex_name = keys.snake(name, buf);
        if (std.mem.startsWith(u8, name, "Key") and name.len == 4) unshifted = std.ascii.toLower(name[3]);
        if (std.mem.startsWith(u8, name, "Digit") and name.len == 6) unshifted = name[5];
        for (us_keys) |u| if (std.mem.eql(u8, u[2], name)) {
            unshifted = u[0];
        };
    } else if (name.len == 1 and std.ascii.isAlphanumeric(name[0])) {
        unshifted = std.ascii.toLower(name[0]);
        rex_name = std.fmt.bufPrint(buf, "{s}_{c}", .{ if (std.ascii.isDigit(unshifted)) "digit" else "key", unshifted }) catch return null;
    } else if (name.len == 1) {
        for (us_keys) |u| if (u[0] == name[0]) {
            unshifted = u[0];
        };
        if (unshifted == 0) return null;
    } else {
        const code = for (named) |n| {
            if (eql(n[1], name)) break n[0];
        } else null;
        if (code) |held| {
            rex_name = keys.snake(held, buf);
        } else if (isFunctionKey(name)) {
            rex_name = std.fmt.bufPrint(buf, "f{s}", .{name[1..]}) catch return null;
        } else return null;
        if (eql(name, "space")) unshifted = ' ';
    }
    for (us_keys) |u| if (u[0] == unshifted and unshifted != 0) {
        shifted = u[1];
        if (!k.code and name.len == 1) rex_name = keys.snake(u[2], buf);
    };
    if (std.ascii.isLower(unshifted)) shifted = std.ascii.toUpper(unshifted);
    if (std.ascii.isDigit(unshifted)) shifted = us_digits_shifted[unshifted - '0'];
    var codepoint: u21 = unshifted;
    for (named_codepoints) |n| if (eql(n[0], name)) {
        codepoint = n[1];
    };
    const typed = if (k.mods.shift) shifted else unshifted;
    const types = typed != 0 and !k.mods.ctrl and !k.mods.alt and !k.mods.cmd;
    return .{
        .key = rex_name,
        .mods = .{ .shift = k.mods.shift, .ctrl = k.mods.ctrl, .alt = k.mods.alt, .super = k.mods.cmd },
        .text = if (types) ascii[typed .. typed + 1] else "",
        .unshifted_codepoint = codepoint,
    };
}

pub const max_seq = 8;

pub const Binding = struct {
    /// One per key pressed, in order: more than one is a sequence.
    keys: []const Key,
    spelled: []const []const u8,
    action: []const u8,
    /// As the server wrote them, in the keymap's arena.
    args: ?std.json.Value = null,
    source: []const u8 = layer_name,
    mode: []const u8 = "",
    block_type: []const u8 = "",
    theirs: bool = false,

    pub fn parsedArgs(self: *const Binding) prompts.Args {
        return prompts.Args.of(self.args);
    }

    pub fn run(self: *const Binding) ?prompts.Run {
        var r = prompts.resolve(self.action, self.parsedArgs()) orelse return null;
        r.theirs = self.theirs;
        return r;
    }
};

pub const ServerAction = struct { name: []const u8, title: []const u8 = "", description: []const u8 = "", category: []const u8 = "", keywords: []const u8 = "", args: ?std.json.Value = null, repeats: bool = false, no_palette: bool = false, keys: ?[]const struct { key: []const u8, args: ?std.json.Value = null } = null };

pub fn requiresArgs(sa: ServerAction) bool {
    const schema = sa.args orelse return false;
    const required = if (schema == .object) schema.object.get("required") orelse return false else return false;
    return required == .array and required.array.items.len > 0;
}

pub const Mode = struct { name: []const u8, exclusive: bool = false, blocked: []const []const Key = &.{} };

pub const forward = "client.key.forward";

pub const ConfigFile = struct { path: []const u8, exists: bool, generation: u64 = 0 };

pub const Diagnostic = api.Diagnostic;

/// What a client.keymap answer says of its configuration file: the file,
/// and the problems in it and in the bindings, the load's own included.
pub const Problems = struct { config: ?ConfigFile = null, diagnostics: []const Diagnostic = &.{} };

pub fn problemsOf(a: std.mem.Allocator, text: []const u8) Problems {
    const answer = std.json.parseFromSliceLeaky(struct { config: ?ConfigFile = null, diagnostics: ?[]const Diagnostic = null }, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return .{};
    return .{ .config = answer.config, .diagnostics = answer.diagnostics orelse &.{} };
}

pub fn hostDiagnostics(a: std.mem.Allocator, hosts_body: []const u8) []const Diagnostic {
    const answer = std.json.parseFromSliceLeaky(struct { diagnostics: ?[]const Diagnostic = null }, a, hosts_body, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return &.{};
    return answer.diagnostics orelse &.{};
}

pub const Keymap = struct {
    arena: std.heap.ArenaAllocator,
    bindings: []Binding,
    server_actions: []const ServerAction = &.{},
    modes: []const Mode = &.{},

    pub fn defaults(a: std.mem.Allocator) !Keymap {
        var arena = std.heap.ArenaAllocator.init(a);
        errdefer arena.deinit();
        const aa = arena.allocator();
        var list: std.ArrayList(Binding) = .empty;
        for (actions.table) |spec| for (spec.chords) |chord| {
            const index = if (spec.action == .tab_goto) actions.gotoIndex(chord) else null;
            const args: ?std.json.Value = if (index) |n| try std.json.parseFromSliceLeaky(std.json.Value, aa, try std.fmt.allocPrint(aa, "{{\"index\":{d}}}", .{n}), .{}) else null;
            try list.append(aa, .{ .keys = try aa.dupe(Key, &.{parseKey(chord).?}), .spelled = try aa.dupe([]const u8, &.{chord}), .action = spec.name, .args = args });
        };
        return .{ .arena = arena, .bindings = list.items };
    }

    pub fn parse(a: std.mem.Allocator, body: []const u8) !Keymap {
        var arena = std.heap.ArenaAllocator.init(a);
        errdefer arena.deinit();
        const aa = arena.allocator();
        const Raw = struct { keys: []const []const u8 = &.{}, action: []const u8 = "", args: ?std.json.Value = null, source: []const u8 = "", mode: []const u8 = "", block_type: []const u8 = "" };
        const RawMode = struct { name: []const u8, exclusive: bool = false, blocked: ?[]const ?[]const []const u8 = null };
        const answer = try std.json.parseFromSliceLeaky(struct { bindings: []const Raw = &.{}, actions: ?[]const ServerAction = null, modes: ?[]const RawMode = null }, aa, body, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
        var list: std.ArrayList(Binding) = .empty;
        for (answer.bindings) |raw| {
            const parsed = try parseKeys(aa, raw.keys, if (raw.block_type.len > 0) parseBlockKey else parseKey) orelse continue;
            try list.append(aa, .{ .keys = parsed, .spelled = raw.keys, .action = raw.action, .args = raw.args, .source = raw.source, .mode = raw.mode, .block_type = raw.block_type });
        }
        var server_actions: std.ArrayList(ServerAction) = .empty;
        for (answer.actions orelse &.{}) |sa| if (actions.byName(sa.name) == null) try server_actions.append(aa, sa);
        for (server_actions.items) |sa| for (sa.keys orelse &.{}) |held| {
            const dot = std.mem.lastIndexOfScalar(u8, sa.name, '.') orelse continue;
            const parsed = try parseKeys(aa, &.{held.key}, parseBlockKey) orelse continue;
            for (list.items) |b| {
                if (b.mode.len == 0 and b.keys.len == 1 and std.mem.eql(u8, b.action, sa.name) and std.mem.eql(u8, b.spelled[0], held.key)) break;
            } else try list.append(aa, .{ .keys = parsed, .spelled = try aa.dupe([]const u8, &.{held.key}), .action = sa.name, .args = held.args, .source = "", .block_type = sa.name[0..dot] });
        };
        const raw_modes = answer.modes orelse &.{};
        const modes = try aa.alloc(Mode, raw_modes.len);
        for (raw_modes, modes) |raw, *m| {
            var blocked: std.ArrayList([]const Key) = .empty;
            for (raw.blocked orelse &.{}) |spelled| if (try parseKeys(aa, spelled orelse continue, parseKey)) |held| try blocked.append(aa, held);
            m.* = .{ .name = raw.name, .exclusive = raw.exclusive, .blocked = blocked.items };
        }
        return .{ .arena = arena, .bindings = list.items, .server_actions = server_actions.items, .modes = modes };
    }

    fn parseKeys(aa: std.mem.Allocator, spelled: []const []const u8, read: *const fn ([]const u8) ?Key) !?[]const Key {
        if (spelled.len == 0 or spelled.len > max_seq) return null;
        const out = try aa.alloc(Key, spelled.len);
        for (spelled, out) |s, *k| k.* = read(s) orelse return null;
        return out;
    }

    pub fn mode(self: *const Keymap, name: []const u8) ?*const Mode {
        for (self.modes) |*m| if (std.mem.eql(u8, m.name, name)) return m;
        return null;
    }

    pub fn titleOf(self: *const Keymap, b: *const Binding) []const u8 {
        if (b.run()) |r| return actions.spec(r.action).title;
        return self.serverTitle(b.action);
    }

    pub fn serverTitle(self: *const Keymap, name: []const u8) []const u8 {
        for (self.server_actions) |sa| if (std.mem.eql(u8, sa.name, name) and sa.title.len > 0) return sa.title;
        return name;
    }

    pub fn deinit(self: *Keymap) void {
        self.arena.deinit();
    }

    pub fn available(self: *const Keymap, b: *const Binding, ctx: actions.Ctx) bool {
        if (std.mem.eql(u8, b.action, forward)) return true;
        if (b.run()) |r| {
            if (self.unknownMode(r) or (r.theirs and actions.personal(r.action))) return false;
            return actions.spec(r.action).needs.holds(ctx);
        }
        if (std.mem.indexOfScalar(u8, b.action, '.') == null) return ctx.host_up;
        if (!ctx.host_up or !ofFocused(b.action, ctx)) return false;
        for (self.server_actions) |sa| if (std.mem.eql(u8, sa.name, b.action)) return true;
        return false;
    }

    pub fn ofFocused(action: []const u8, ctx: actions.Ctx) bool {
        const creator = ctx.focused_creator orelse return false;
        return action.len > creator.len and action[creator.len] == '.' and std.mem.startsWith(u8, action, creator);
    }

    pub fn unknownMode(self: *const Keymap, r: prompts.Run) bool {
        return r.action == .mode_enter and self.mode(r.name orelse return true) == null;
    }

    /// The first binding outside every mode whose first key is the press
    /// and whose action is available: a sequence's first key waits for the
    /// next.
    pub fn first(self: *const Keymap, p: Press, ctx: actions.Ctx) ?*const Binding {
        for (self.bindings) |*b| if (b.mode.len == 0 and matches(b.keys[0], p) and self.available(b, ctx)) return b;
        return null;
    }

    pub fn repeats(self: *const Keymap, b: *const Binding) bool {
        if (b.run()) |r| return actions.spec(r.action).repeats;
        for (self.server_actions) |sa| if (std.mem.eql(u8, sa.name, b.action)) return sa.repeats;
        return false;
    }

    pub fn chordOf(self: *const Keymap, action: []const u8, buf: []u8) []const u8 {
        for (self.bindings) |b| if (b.mode.len == 0 and b.keys.len == 1 and std.mem.eql(u8, b.action, action)) return label(b.keys[0], buf);
        return "";
    }

    pub fn accelOf(self: *const Keymap, action: []const u8, buf: []u8) ?[]const u8 {
        for (self.bindings) |b| if (b.mode.len == 0 and b.keys.len == 1 and std.mem.eql(u8, b.action, action)) return accel(b.keys[0], buf);
        return null;
    }
};

const testing = std.testing;
const fixture = @import("fixture.zig");

test "rex's modifiers are read as written; a code matches the physical key; Send Key's key as a US keyboard types it; a sent key's label" {
    const palette = parseKey("ctrl+shift+p").?;
    try testing.expect(matches(palette, .{ .ctrl = true, .shift = true, .name = "p" }));
    try testing.expect(!matches(palette, .{ .alt = true, .shift = true, .name = "p" }));
    for ([_][]const u8{ "cmd+d", "meta+d", "win+d" }) |spelled| {
        try testing.expect(matches(parseKey(spelled).?, .{ .super = true, .name = "d" }));
        try testing.expect(!matches(parseKey(spelled).?, .{ .alt = true, .name = "d" }));
    }
    const goto = parseKey("alt+[Digit1]").?;
    try testing.expect(goto.code and matches(goto, .{ .alt = true, .code = "Digit1", .name = "&" }));
    try testing.expect(!matches(parseKey("ctrl+t").?, .{ .ctrl = true, .shift = true, .name = "t" }));
    try testing.expectEqual(Mods{ .ctrl = true, .alt = true }, parseKey("control+opt+x").?.mods);
    try testing.expect(matches(parseKey("ctrl+shift+esc").?, .{ .ctrl = true, .shift = true, .name = "escape" }));
    try testing.expect(parseKey("hyper+x") == null);
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("Ctrl+Shift+Alt+T", label(parseKey("alt+ctrl+shift+t").?, &buf));
    try testing.expectEqualStrings("Super+D", label(parseKey("cmd+d").?, &buf));
    try testing.expectEqualStrings("Alt+1", label(goto, &buf));
    try testing.expectEqualStrings("enter", nameOfCode("NumpadEnter").?);
    try testing.expectEqualStrings("F5", nameOfCode("F5").?);
    try testing.expect(nameOfCode("KeyA") == null);
    const Sent = struct { spelled: []const u8, key: []const u8, mods: []const u8 = "", text: []const u8 = "", codepoint: u21 = 0 };
    const sent = [_]Sent{
        .{ .spelled = "ctrl+b", .key = "key_b", .mods = "ctrl", .codepoint = 'b' },
        .{ .spelled = "shift+a", .key = "key_a", .mods = "shift", .text = "A", .codepoint = 'a' },
        .{ .spelled = "/", .key = "slash", .text = "/", .codepoint = '/' },
        .{ .spelled = "shift+=", .key = "equal", .mods = "shift", .text = "+", .codepoint = '=' },
        .{ .spelled = "alt+[Digit3]", .key = "digit_3", .mods = "alt", .codepoint = '3' },
        .{ .spelled = "esc", .key = "escape", .codepoint = 0x1b },
        .{ .spelled = "cmd+left", .key = "arrow_left", .mods = "super" },
        .{ .spelled = "space", .key = "space", .text = " ", .codepoint = ' ' },
        .{ .spelled = "f11", .key = "f11" },
    };
    for (sent) |want| {
        var name: [24]u8 = undefined;
        var mods: [keys.Mods.max_text]u8 = undefined;
        const event = keyEvent(parseKey(want.spelled).?, &name).?;
        try testing.expectEqualStrings(want.key, event.key);
        try testing.expectEqualStrings(want.mods, event.mods.text(&mods));
        try testing.expectEqualStrings(want.text, event.text);
        try testing.expectEqual(want.codepoint, event.unshifted_codepoint);
    }
    var name: [24]u8 = undefined;
    try testing.expect(keyEvent(parseKey("ctrl+é").?, &name) == null);
    var sent_label: [64]u8 = undefined;
    try testing.expectEqualStrings("Ctrl+Shift+Y", eventLabel(null, .{ .key = "key_y", .mods = .{ .ctrl = true, .shift = true }, .unshifted_codepoint = 'y' }, &sent_label));
    try testing.expectEqualStrings("Ctrl+B Left", eventLabel(&.{"ctrl+b"}, .{ .key = "arrow_left" }, &sent_label));
    try testing.expectEqualStrings("Alt+Enter", eventLabel(null, .{ .key = "enter", .mods = .{ .alt = true }, .unshifted_codepoint = '\r' }, &sent_label));
}

test "every default chord parses; no two share a press but Close and Close Pane, as on the Mac, and Find Previous and Go to Directory, which the Mac shares by whether the find bar is open; none is plain Ctrl+letter or uses Super" {
    var km = try Keymap.defaults(testing.allocator);
    defer km.deinit();
    for (km.bindings, 0..) |b, i| {
        const key = b.keys[0];
        try testing.expect(b.keys.len == 1 and !key.mods.cmd);
        const plain_ctrl = key.mods == Mods{ .ctrl = true };
        try testing.expect(!(plain_ctrl and key.key.len == 1 and std.ascii.isAlphabetic(key.key[0])));
        for (km.bindings[0..i]) |other| {
            const pair = (eql(other.action, "client.close") and eql(b.action, "pane.close")) or (eql(other.action, "client.find.previous") and eql(b.action, "pane.go_to_directory"));
            try testing.expect(pair or !key.same(other.keys[0]));
        }
    }
    // With no pane, Ctrl+Shift+W is Close.
    try testing.expectEqualStrings("client.close", km.first(.{ .ctrl = true, .shift = true, .name = "w" }, .{}).?.action);
    // Go to Tab is Alt+1 to 9, nom's Linux reading, not Rex.app's
    // cmd+1 to 9; Ctrl+Shift+4 goes to the program.
    try testing.expectEqual(@as(?u32, 4), km.first(.{ .alt = true, .code = "Digit4", .name = "4" }, fixture.anywhere).?.parsedArgs().index);
    try testing.expectEqualStrings("pane.split.right", km.first(.{ .ctrl = true, .shift = true, .name = "d" }, fixture.anywhere).?.action);
    const Reads = struct { p: Press, want: ?[]const u8 };
    for ([_]Reads{
        .{ .p = .{ .ctrl = true, .shift = true, .name = "p" }, .want = "client.palette.toggle" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "p" }, .want = "pane.go_to" },
        .{ .p = .{ .ctrl = true, .alt = true, .name = "left" }, .want = "pane.focus.left" },
        .{ .p = .{ .ctrl = true, .alt = true, .name = "right" }, .want = "pane.focus.right" },
        .{ .p = .{ .ctrl = true, .alt = true, .name = "up" }, .want = "pane.focus.up" },
        .{ .p = .{ .ctrl = true, .alt = true, .name = "down" }, .want = "pane.focus.down" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "left" }, .want = "pane.move.left" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "right" }, .want = "pane.move.right" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "up" }, .want = "pane.move.up" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "down" }, .want = "pane.move.down" },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "enter" }, .want = "pane.split.auto" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "enter" }, .want = "pane.zoom" },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "y" }, .want = "client.quick_look" },
        .{ .p = .{ .ctrl = true, .alt = true, .name = "enter" }, .want = "pane.float" },
        .{ .p = .{ .name = "F11" }, .want = "client.window.fullscreen.toggle" },
        .{ .p = .{ .ctrl = true, .shift = true, .alt = true, .name = "=" }, .want = "client.font.increase" },
        .{ .p = .{ .ctrl = true, .shift = true, .code = "Digit4", .name = "4" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "right" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "left" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "o" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "e" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "F11" }, .want = null },
    }) |row| {
        const got = if (km.first(row.p, fixture.anywhere)) |b| b.action else null;
        try testing.expectEqualDeep(row.want, got);
    }
    try testing.expectEqualStrings("client.sidebar.toggle", km.first(.{ .ctrl = true, .shift = true, .name = "/" }, .{}).?.action);
    // Ctrl+Shift+Alt+G steps the open find bar's matches back, else opens Go to Directory.
    const g_key: Press = .{ .ctrl = true, .shift = true, .alt = true, .name = "g" };
    try testing.expectEqualStrings("pane.go_to_directory", km.first(g_key, fixture.anywhere).?.action);
    var finding = fixture.anywhere;
    finding.finding = true;
    try testing.expectEqualStrings("client.find.previous", km.first(g_key, finding).?.action);
}

test "the first available binding runs: an init.lua ctrl+g runs; client.key.forward ends its stack; an unknown client action and a block action of another creator fall through; a block type's key matches the character typed, in its case; sequences, mode bindings and modes are kept, a key the desk can't read leaves its binding out; Enter Mode without a mode's name has nothing to enter; the answer names its config file, its load and its problems; a chord reads as a label and in GTK's accelerator syntax, the request carries the overrides layer and a server action its category" {
    const encoded = try encodeDefaults(testing.allocator, &.{});
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "{\"keys\":[\"alt+[Digit2]\"],\"action\":\"client.tab.goto\",\"args\":{\"index\":2}}") != null);
    try testing.expect(std.mem.indexOf(u8, encoded, "\"name\":\"nom-defaults\"") != null);
    // Recorded shortcuts go above everything else as one layer; with none recorded the request has no overrides.
    try testing.expect(std.mem.indexOf(u8, encoded, "overrides") == null);
    const recorded: Layer = .{
        .name = "shortcuts",
        .bindings = &.{.{ .keys = &.{"ctrl+shift+alt+j"}, .action = "client.tab.goto", .args = .{ .integer = 3 } }},
        .removals = &.{.{ .keys = &.{"ctrl+shift+t"}, .action = "client.tab.new" }},
    };
    const overridden = try encodeDefaults(testing.allocator, &.{recorded});
    defer testing.allocator.free(overridden);
    try testing.expect(std.mem.endsWith(u8, overridden, ",\"overrides\":[{\"name\":\"shortcuts\",\"bindings\":[{\"keys\":[\"ctrl+shift+alt+j\"],\"action\":\"client.tab.goto\",\"args\":3}],\"removals\":[{\"keys\":[\"ctrl+shift+t\"],\"action\":\"client.tab.new\"}]}]}"));
    const answer =
        \\{"bindings":[{"keys":["ctrl+shift+t"],"action":"client.tab.new","source":"nom-defaults"},
        \\{"keys":["ctrl+g"],"action":"mylayout","source":"init.lua:3"},
        \\{"keys":["alt+[Digit1]"],"action":"client.tab.goto","args":{"index":1},"source":"nom-defaults"},
        \\{"keys":["ctrl+a","c"],"action":"pane.zoom","source":"init.lua:9"},
        \\{"keys":["ctrl+x"],"action":"client.key.forward","source":"init.lua:10"},
        \\{"keys":["ctrl+x"],"action":"pane.zoom","source":"nom-defaults"},
        \\{"keys":["alt+j"],"action":"pane.split","args":{"direction":"down"},"source":"init.lua:11"},
        \\{"keys":["alt+h"],"action":"pane.focus","args":{"direction":"left"},"source":"init.lua:12"},
        \\{"keys":["left"],"action":"pane.focus.left","mode":"resize","source":"init.lua:13"},
        \\{"keys":["ctrl+k"],"action":"client.window.new","source":"init.lua:14"},
        \\{"keys":["ctrl+k"],"action":"com.example.notes.clear","source":"init.lua:15"},
        \\{"keys":["ctrl+k"],"action":"com.superlogical.terminal.clear","source":"init.lua:16"},
        \\{"keys":["ctrl+k"],"action":"mylayout","source":"init.lua:17"},
        \\{"keys":["ctrl+a","hyper+z"],"action":"pane.zoom","source":"init.lua:18"},
        \\{"keys":["ctrl+m"],"action":"client.mode.enter","args":{"name":"resize"},"source":"init.lua:19"},
        \\{"keys":["ctrl+n"],"action":"client.mode.enter","args":{"name":"nosuch"},"source":"init.lua:20"},
        \\{"keys":["ctrl+j"],"action":"pane.insert_path","source":"nom-defaults"},
        \\{"keys":["ctrl+j"],"action":"com.example.notes.clear","source":"init.lua:21"},
        \\{"keys":["G"],"action":"com.example.notes.clear","block_type":"com.example.notes","source":"init.lua:22"},
        \\{"keys":["g"],"action":"pane.zoom","source":"init.lua:23"},
        \\{"keys":["ctrl+R"],"action":"com.example.notes.clear","block_type":"com.example.notes","source":"init.lua:24"},
        \\{"keys":["ctrl+shift+r"],"action":"client.sidebar.toggle","source":"nom-defaults"}],
        \\"modes":[{"name":"resize","exclusive":true,"blocked":[["ctrl+x"],["hyper+q"]]}],
        \\"actions":[{"name":"mylayout","kind":"lua","title":"Dev Layout","category":"Dev","repeats":true},{"name":"com.example.notes.clear","kind":"block","title":"Clear Notes","args":{"type":"object","required":["all"]},"keys":[{"key":"G"},{"key":"ctrl+R"},{"key":"?","args":{"all":true}},{"key":"hyper+x"},{"key":"alt+h"}]},
        \\{"name":"com.superlogical.terminal.clear","kind":"block","title":"Clear Terminal"},{"name":"com.superlogical.terminal.write","kind":"block"}],
        \\"diagnostics":[{"severity":"error","message":"/home/u/.config/rex/init.lua at EOF:   syntax error"},
        \\{"severity":"warning","source":"init.lua:20","message":"unknown mode \"nosuch\"","mode":"nosuch"}],
        \\"config":{"path":"/home/u/.config/rex/init.lua","exists":false,"generation":3,"instance_id":"i","hash":""}}
    ;
    var km = try Keymap.parse(testing.allocator, answer);
    defer km.deinit();
    try testing.expectEqual(@as(usize, 23), km.bindings.len);
    const notes: actions.Ctx = .{ .host_up = true, .session = true, .focused_creator = "com.example.notes", .screen = true };
    try testing.expectEqualStrings("com.example.notes.clear", km.first(.{ .ctrl = true, .name = "j" }, notes).?.action);
    try testing.expectEqualStrings("pane.insert_path", km.first(.{ .ctrl = true, .name = "j" }, fixture.anywhere).?.action);
    const host_only: actions.Ctx = .{ .host_up = true, .session = true };
    try testing.expectEqualStrings("mylayout", km.first(.{ .ctrl = true, .name = "g" }, host_only).?.action);
    try testing.expect(km.first(.{ .ctrl = true, .name = "g" }, .{}) == null);
    try testing.expectEqualStrings(forward, km.first(.{ .ctrl = true, .name = "x" }, fixture.anywhere).?.action);
    try testing.expectEqualStrings("com.superlogical.terminal.clear", km.first(.{ .ctrl = true, .name = "k" }, fixture.anywhere).?.action);
    try testing.expectEqualStrings("mylayout", km.first(.{ .ctrl = true, .name = "k" }, host_only).?.action);
    const Typed = struct { p: Press, ctx: actions.Ctx = notes, want: ?[]const u8, block_type: []const u8 = "" };
    for ([_]Typed{
        .{ .p = .{ .shift = true, .name = "g", .typed = "G" }, .want = "com.example.notes.clear", .block_type = "com.example.notes" },
        .{ .p = .{ .name = "g", .typed = "G" }, .want = "com.example.notes.clear", .block_type = "com.example.notes" },
        .{ .p = .{ .name = "g", .typed = "g" }, .want = "pane.zoom" },
        .{ .p = .{ .alt = true, .name = "h" }, .want = "pane.focus" },
        .{ .p = .{ .alt = true, .shift = true, .name = "g", .typed = "G" }, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "g", .typed = "G" }, .want = null },
        .{ .p = .{ .super = true, .shift = true, .name = "g", .typed = "G" }, .want = null },
        .{ .p = .{ .shift = true, .name = "g", .typed = "G" }, .ctx = fixture.anywhere, .want = null },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "r", .typed = "R" }, .want = "com.example.notes.clear", .block_type = "com.example.notes" },
        .{ .p = .{ .ctrl = true, .shift = true, .name = "r", .typed = "R" }, .ctx = fixture.anywhere, .want = "client.sidebar.toggle" },
        .{ .p = .{ .ctrl = true, .name = "r", .typed = "r" }, .want = null },
        .{ .p = .{ .shift = true, .name = "/", .typed = "?" }, .want = "com.example.notes.clear", .block_type = "com.example.notes" },
    }, 0..) |row, i| {
        errdefer std.debug.print("typed {d}\n", .{i});
        const got = km.first(row.p, row.ctx);
        try testing.expectEqualDeep(row.want, if (got) |b| b.action else null);
        if (got) |b| try testing.expectEqualStrings(row.block_type, b.block_type);
    }
    try testing.expect(matches(parseBlockKey("pgdown").?, .{ .name = "pagedown" }));
    const sequence = km.first(.{ .ctrl = true, .name = "a" }, fixture.anywhere).?;
    try testing.expectEqual(@as(usize, 2), sequence.keys.len);
    try testing.expectEqualStrings("c", sequence.spelled[1]);
    try testing.expect(km.first(.{ .name = "left" }, fixture.anywhere) == null);
    const resize = km.mode("resize").?;
    try testing.expect(resize.exclusive and resize.blocked.len == 1 and resize.blocked[0].len == 1);
    try testing.expect(matches(resize.blocked[0][0], .{ .ctrl = true, .name = "x" }));
    try testing.expectEqualStrings("resize", km.bindings[8].mode);
    try testing.expectEqualStrings("Focus Pane Left", km.titleOf(&km.bindings[8]));
    try testing.expectEqualStrings("Clear Notes", km.titleOf(&km.bindings[10]));
    try testing.expectEqualStrings("com.superlogical.terminal.write", km.titleOf(&.{ .keys = &.{}, .spelled = &.{}, .action = "com.superlogical.terminal.write" }));
    try testing.expectEqualStrings("client.mode.enter", km.first(.{ .ctrl = true, .name = "m" }, .{}).?.action);
    try testing.expect(km.first(.{ .ctrl = true, .name = "n" }, fixture.anywhere) == null);
    try testing.expect(!km.unknownMode(.{ .action = .mode_enter, .name = "resize" }));
    try testing.expect(km.unknownMode(.{ .action = .mode_enter, .name = "nosuch" }));
    try testing.expect(km.unknownMode(.{ .action = .mode_enter }));
    try testing.expect(!km.unknownMode(.{ .action = .mode_exit }));
    const split = km.first(.{ .alt = true, .name = "j" }, fixture.anywhere).?;
    try testing.expectEqualStrings("down", split.parsedArgs().direction.?);
    try testing.expect(km.first(.{ .alt = true, .name = "j" }, host_only) == null);
    try testing.expect(!km.repeats(split));
    try testing.expect(!km.repeats(km.first(.{ .ctrl = true, .name = "k" }, fixture.anywhere).?));
    try testing.expect(km.repeats(km.first(.{ .alt = true, .name = "h" }, fixture.anywhere).?));
    try testing.expect(km.repeats(km.first(.{ .ctrl = true, .name = "g" }, host_only).?));
    try testing.expect(!km.repeats(km.first(.{ .ctrl = true, .shift = true, .name = "t" }, fixture.anywhere).?));
    try testing.expectEqual(@as(usize, 4), km.server_actions.len);
    try testing.expectEqualStrings("Dev", km.server_actions[0].category);
    var shapes = try Keymap.parse(testing.allocator,
        \\{"actions":[{"name":"a.required","args":{"required":["name"]}},{"name":"a.optional","args":{"properties":{"path":{}}}},{"name":"a.none"},{"name":"a.null","args":null},
        \\{"name":"a.empty","args":{"required":[]}},{"name":"a.required_null","args":{"required":null}},{"name":"a.required_text","args":{"required":"name"}},{"name":"a.bool","args":true},{"name":"a.list","args":["name"]}]}
    );
    defer shapes.deinit();
    try testing.expectEqual(@as(usize, 9), shapes.server_actions.len);
    for (shapes.server_actions, 0..) |sa, i| {
        errdefer std.debug.print("{s}\n", .{sa.name});
        try testing.expectEqual(i == 0, requiresArgs(sa));
    }
    try testing.expectEqual(@as(?u32, 1), km.first(.{ .alt = true, .code = "Digit1", .name = "1" }, host_only).?.parsedArgs().index);
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("Ctrl+Shift+T", km.chordOf("client.tab.new", &buf));
    try testing.expectEqualStrings("Ctrl+X", km.chordOf("pane.zoom", &buf));
    try testing.expectEqualStrings("", km.chordOf("pane.focus.left", &buf));
    try testing.expectEqualStrings("Ctrl+K", km.chordOf("com.example.notes.clear", &buf));
    try testing.expectEqualStrings("Shift+G", label(km.bindings[17].keys[0], &buf));
    try testing.expectEqualStrings("Ctrl+Shift+R", label(km.bindings[19].keys[0], &buf));
    try testing.expectEqualStrings("?", label(km.bindings[21].keys[0], &buf));
    try testing.expectEqualStrings("<Control><Shift>t", km.accelOf("client.tab.new", &buf).?);
    try testing.expect(km.accelOf("pane.focus.left", &buf) == null);
    const Accel = struct { chord: []const u8, want: ?[]const u8 };
    for ([_]Accel{
        .{ .chord = "ctrl+shift+alt+u", .want = "<Control><Shift><Alt>u" },
        .{ .chord = "ctrl+shift+pageup", .want = "<Control><Shift>Page_Up" },
        .{ .chord = "alt+[Digit1]", .want = "<Alt>1" },
        .{ .chord = "ctrl+[KeyQ]", .want = "<Control>q" },
        .{ .chord = "ctrl+[Period]", .want = "<Control>period" },
        .{ .chord = "ctrl+shift+.", .want = "<Control><Shift>period" },
        .{ .chord = "ctrl+shift+f11", .want = "<Control><Shift>F11" },
        .{ .chord = "cmd+return", .want = "<Super>Return" },
        .{ .chord = "ctrl+[ArrowUp]", .want = "<Control>Up" },
        .{ .chord = "ctrl+é", .want = null },
    }) |case| {
        const got = accel(parseKey(case.chord).?, &buf);
        if (case.want) |w| try testing.expectEqualStrings(w, got orelse "(none)") else try testing.expect(got == null);
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const file = problemsOf(arena.allocator(), answer).config.?;
    try testing.expectEqualStrings("/home/u/.config/rex/init.lua", file.path);
    try testing.expect(!file.exists);
    try testing.expectEqual(@as(u64, 3), file.generation);
    const problems = problemsOf(arena.allocator(), answer);
    try testing.expectEqual(@as(usize, 2), problems.diagnostics.len);
    try testing.expectEqualStrings("", problems.diagnostics[0].source);
    try testing.expectEqualStrings("/home/u/.config/rex/init.lua at EOF:   syntax error", problems.diagnostics[0].message);
    try testing.expectEqualStrings("init.lua:20", problems.diagnostics[1].source);
    try testing.expectEqual(@as(usize, 0), problemsOf(arena.allocator(), "{\"bindings\":[],\"diagnostics\":null}").diagnostics.len);
    const listed = hostDiagnostics(arena.allocator(), "{\"hosts\":[],\"hash\":\"h\",\"diagnostics\":[{\"source\":\"init.lua:7\",\"message\":\"rex.host needs an endpoint\"}]}");
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings("init.lua:7", listed[0].source);
    try testing.expectEqual(@as(usize, 0), hostDiagnostics(arena.allocator(), "{\"hosts\":[]}").len + hostDiagnostics(arena.allocator(), "").len);
    try testing.expect(problemsOf(arena.allocator(), "{\"bindings\":[]}").config == null);
    try testing.expect(problemsOf(arena.allocator(), "").config == null);
}
