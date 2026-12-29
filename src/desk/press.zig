//! What a key press does: the binding stack, sequences and the mode stack, decided without GTK.
const std = @import("std");
const keymap = @import("keymap.zig");
const actions = @import("actions.zig");

pub const Press = keymap.Press;
const Key = keymap.Key;
const Binding = keymap.Binding;
const Keymap = keymap.Keymap;

pub const max_modes = 8;

/// The chip for Escape, which cancels a sequence and leaves a mode.
pub const esc = "esc";

/// A key of the sequence typed so far, copied out of its press.
const Typed = struct {
    ctrl: bool,
    alt: bool,
    shift: bool,
    super: bool,
    code: [24]u8 = undefined,
    code_len: u8 = 0,
    name: [16]u8 = undefined,
    name_len: u8 = 0,

    fn of(p: Press) Typed {
        var t: Typed = .{ .ctrl = p.ctrl, .alt = p.alt, .shift = p.shift, .super = p.super };
        t.code_len = @intCast(@min(p.code.len, t.code.len));
        @memcpy(t.code[0..t.code_len], p.code[0..t.code_len]);
        t.name_len = @intCast(@min(p.name.len, t.name.len));
        @memcpy(t.name[0..t.name_len], p.name[0..t.name_len]);
        return t;
    }

    fn press(self: *const Typed) Press {
        return .{ .ctrl = self.ctrl, .alt = self.alt, .shift = self.shift, .super = self.super, .code = self.code[0..self.code_len], .name = self.name[0..self.name_len] };
    }
};

/// A mode entered; its name points into the keymap's arena.
pub const Mode = struct { name: []const u8, once: bool = false };

/// The window's key state: the sequence typed so far and the modes
/// entered, newest last. Both point into the keymap: a new keymap resets
/// them.
pub const State = struct {
    typed: [keymap.max_seq]Typed = undefined,
    prefix_len: u8 = 0,
    /// The binding the prefix leads on to: its first prefix_len keys are
    /// the prefix, as the server spells them.
    lead: ?*const Binding = null,
    modes: [max_modes]Mode = undefined,
    mode_len: u8 = 0,
    /// The depth of the once mode the last run leaves, 0 for none.
    once_at: u8 = 0,

    pub fn waiting(self: *const State) bool {
        return self.prefix_len > 0;
    }

    pub fn cancel(self: *State) void {
        self.prefix_len = 0;
        self.lead = null;
    }

    pub fn reset(self: *State) void {
        self.cancel();
        self.mode_len = 0;
        self.once_at = 0;
    }

    /// Enters the keymap's mode `name`; false when it has none.
    pub fn enter(self: *State, km: *const Keymap, name: []const u8, once: bool) bool {
        const m = km.mode(name) orelse return false;
        if (self.mode_len == max_modes) return false;
        self.modes[self.mode_len] = .{ .name = m.name, .once = once };
        self.mode_len += 1;
        return true;
    }

    pub fn exit(self: *State) void {
        self.mode_len -|= 1;
    }

    pub fn exitAll(self: *State) void {
        self.mode_len = 0;
    }

    /// After a run: leaves the once mode the run was made in, if it is
    /// still entered.
    pub fn ran(self: *State) void {
        const at = self.once_at;
        self.once_at = 0;
        if (at == 0 or at > self.mode_len or !self.modes[at - 1].once) return;
        std.mem.copyForwards(Mode, self.modes[at - 1 .. self.mode_len - 1], self.modes[at..self.mode_len]);
        self.mode_len -= 1;
    }

    pub fn prefix(self: *const State) []const Key {
        const lead = self.lead orelse return &.{};
        return lead.keys[0..self.prefix_len];
    }

    fn leadOn(self: *State, b: *const Binding, p: Press) Outcome {
        self.typed[self.prefix_len] = .of(p);
        self.prefix_len += 1;
        self.lead = b;
        return .wait;
    }

    fn running(self: *State, b: *const Binding) Outcome {
        if (self.mode_len > 0 and self.modes[self.mode_len - 1].once) self.once_at = self.mode_len;
        return .{ .run = b };
    }
};

pub const Forward = struct {
    lua: bool,
    /// The keys before the last, as the server spells them.
    prefix: []const []const u8,
};

pub const Outcome = union(enum) {
    /// To the focused terminal: client.key with no prefix.
    pass,
    /// A client action, a server action or a block action.
    run: *const Binding,
    forward: Forward,
    /// A sequence goes on: the hint pill shows.
    wait,
    /// Nothing runs and nothing reaches the program.
    swallow,
    /// Escape ended a sequence.
    cancel,
    /// Escape left the newest mode.
    exit_mode,
};

/// Decides a press, `repeat` when its key is held from a press the desk
/// took. Waiting for a sequence's next key, ending it, and leaving a mode
/// on Escape change `s`; a run leaves a once mode when the window calls
/// ran.
pub fn decide(s: *State, km: *const Keymap, p: Press, repeat: bool, ctx: actions.Ctx) Outcome {
    if (isModifier(p)) return .pass;
    s.once_at = 0;
    var at = ctx;
    at.modes = s.mode_len;
    // Escape leaves the newest mode unless a mode binds it.
    const leaving = !s.waiting() and s.mode_len > 0 and isEscape(p);
    const found = walk(s, km, p, at, !leaving);
    if (s.waiting()) {
        if (repeat) return .swallow;
        const b = found.binding orelse {
            const spelled = s.lead.?.spelled[0..s.prefix_len];
            s.cancel();
            if (isEscape(p)) return .cancel;
            return .{ .forward = .{ .lua = false, .prefix = spelled } };
        };
        if (b.keys.len > s.prefix_len + 1) return s.leadOn(b, p);
        const spelled = b.spelled[0..s.prefix_len];
        s.cancel();
        if (std.mem.eql(u8, b.action, keymap.forward)) return .{ .forward = .{ .lua = true, .prefix = spelled } };
        return s.running(b);
    }
    if (found.binding) |b| if (b.block_type.len == 0) {
        if (b.keys.len > 1) return if (repeat) .swallow else s.leadOn(b, p);
        if (std.mem.eql(u8, b.action, keymap.forward)) return .{ .forward = .{ .lua = true, .prefix = &.{} } };
        if (repeat and !km.repeats(b)) return .swallow;
        return s.running(b);
    };
    if (repeat) return .swallow;
    if (leaving) {
        s.exit();
        return .exit_mode;
    }
    return if (found.sealed) .swallow else .pass;
}

/// The binding a press would run now, changing nothing: none while a
/// sequence waits, or when the press starts one or goes to the program.
pub fn runs(s: *const State, km: *const Keymap, p: Press, ctx: actions.Ctx) ?*const Binding {
    if (s.waiting()) return null;
    var at = ctx;
    at.modes = s.mode_len;
    const b = walk(s, km, p, at, true).binding orelse return null;
    if (b.keys.len > 1 or std.mem.eql(u8, b.action, keymap.forward)) return null;
    return b;
}

const Found = struct { binding: ?*const Binding = null, sealed: bool = false };

fn walk(s: *const State, km: *const Keymap, p: Press, ctx: actions.Ctx, root: bool) Found {
    var i = s.mode_len;
    while (i > 0) {
        i -= 1;
        const m = km.mode(s.modes[i].name) orelse continue;
        if (inScope(s, km, m.name, p, ctx)) |b| return .{ .binding = b };
        if (m.exclusive or blocks(s, m, p)) return .{ .sealed = true };
    }
    if (!root) return .{};
    return .{ .binding = inScope(s, km, "", p, ctx) };
}

fn inScope(s: *const State, km: *const Keymap, mode: []const u8, p: Press, ctx: actions.Ctx) ?*const Binding {
    for (km.bindings) |*b| if (std.mem.eql(u8, b.mode, mode) and goesOn(s, b, p) and km.available(b, ctx)) return b;
    return null;
}

/// Whether `b`'s keys start with the prefix, and `p` next when given.
fn goesOn(s: *const State, b: *const Binding, p: ?Press) bool {
    if (b.keys.len <= s.prefix_len) return false;
    for (s.typed[0..s.prefix_len], b.keys[0..s.prefix_len]) |*t, k| if (!keymap.matches(k, t.press())) return false;
    const after = p orelse return true;
    return keymap.matches(b.keys[s.prefix_len], after);
}

/// Whether `m` blocks the keys typed so far, with `p` when given.
fn blocks(s: *const State, m: *const keymap.Mode, p: ?Press) bool {
    const typed = s.prefix_len + @as(usize, if (p != null) 1 else 0);
    for (m.blocked) |keys| {
        if (keys.len > typed) continue;
        for (keys, 0..) |k, j| {
            const held = if (j < s.prefix_len) s.typed[j].press() else p.?;
            if (!keymap.matches(k, held)) break;
        } else return true;
    }
    return false;
}

/// A modifier key alone, which neither ends a wait nor counts as a key.
pub fn isModifier(p: Press) bool {
    const codes = [_][]const u8{ "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight", "AltLeft", "AltRight", "MetaLeft", "MetaRight", "CapsLock" };
    for (codes) |code| if (std.mem.eql(u8, p.code, code)) return true;
    return false;
}

fn isEscape(p: Press) bool {
    return !p.ctrl and !p.alt and !p.shift and !p.super and std.mem.eql(u8, p.name, "escape");
}

/// A row of the hint panel: a next key and what it does; `more` when it
/// goes on into a longer sequence.
pub const Hint = struct { key: Key, title: []const u8, more: bool };

/// The hint panel's rows while a sequence waits: one per next key, in try
/// order, titled by the first available binding on it.
pub fn next(s: *const State, km: *const Keymap, ctx: actions.Ctx, out: []Hint) []Hint {
    if (!s.waiting()) return out[0..0];
    var at = ctx;
    at.modes = s.mode_len;
    var n: usize = 0;
    var i = s.mode_len;
    while (i > 0) {
        i -= 1;
        const m = km.mode(s.modes[i].name) orelse continue;
        n = collect(s, km, m.name, at, out, n);
        if (m.exclusive or blocks(s, m, null)) return out[0..n];
    }
    return out[0..collect(s, km, "", at, out, n)];
}

fn collect(s: *const State, km: *const Keymap, mode: []const u8, ctx: actions.Ctx, out: []Hint, start: usize) usize {
    var n = start;
    for (km.bindings) |*b| if (n < out.len and std.mem.eql(u8, b.mode, mode) and goesOn(s, b, null) and km.available(b, ctx)) {
        const key = b.keys[s.prefix_len];
        for (out[0..n]) |row| {
            if (row.key.same(key)) break;
        } else {
            out[n] = .{ .key = key, .title = km.titleOf(b), .more = b.keys.len > s.prefix_len + 1 };
            n += 1;
        }
    };
    return n;
}

pub const max_group_keys = 4;

/// One action of a mode's own keys; `esc` puts the esc chip after them,
/// for the group Escape leaves the mode by.
pub const Group = struct { keys: [max_group_keys]Key = undefined, len: u8 = 0, esc: bool = false, title: []const u8 };

pub const ModeView = struct { name: []const u8, groups: []const Group };

/// What the mode pill shows: the newest mode's name and its own single
/// keys grouped by what they do, in try order, with Escape beside Exit
/// Mode unless the mode binds it.
pub fn modeView(s: *const State, km: *const Keymap, out: []Group) ?ModeView {
    if (s.mode_len == 0) return null;
    const m = km.mode(s.modes[s.mode_len - 1].name) orelse return null;
    const exit_title = actions.spec(.mode_exit).title;
    var n: usize = 0;
    var binds_esc = false;
    for (km.bindings) |*b| if (std.mem.eql(u8, b.mode, m.name) and b.keys.len == 1) {
        const key = b.keys[0];
        if (keymap.matches(key, .{ .name = "escape" })) binds_esc = true;
        const title = km.titleOf(b);
        const g = for (out[0..n]) |*held| {
            if (std.mem.eql(u8, held.title, title)) break held;
        } else made: {
            if (n == out.len) continue;
            out[n] = .{ .title = title };
            n += 1;
            break :made &out[n - 1];
        };
        if (g.len < max_group_keys) {
            g.keys[g.len] = key;
            g.len += 1;
        }
    };
    if (!binds_esc) {
        for (out[0..n]) |*g| {
            if (std.mem.eql(u8, g.title, exit_title)) {
                g.esc = true;
                break;
            }
        } else if (n < out.len) {
            out[n] = .{ .title = exit_title, .esc = true };
            n += 1;
        }
    }
    return .{ .name = m.name, .groups = out[0..n] };
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "a press runs, waits, forwards with its prefix, swallows, cancels or leaves a mode, as the sequences and modes in the keymap say" {
    var km = try Keymap.parse(testing.allocator, fixture.fixture);
    defer km.deinit();
    const escape: Press = .{ .name = "escape", .code = "Escape" };
    const sidebar: Press = .{ .ctrl = true, .shift = true, .name = "/" };
    const Step = struct {
        p: Press,
        repeat: bool = false,
        ctx: actions.Ctx = fixture.anywhere,
        want: std.meta.Tag(Outcome),
        action: []const u8 = "",
        prefix: []const u8 = "",
        modes: []const u8 = "",
    };
    const Case = struct { name: []const u8, steps: []const Step };
    const cases = [_]Case{
        .{ .name = "Escape cancels, and the next key is the program's", .steps = &.{ .{ .p = fixture.ctrl("b"), .want = .wait }, .{ .p = escape, .want = .cancel }, .{ .p = fixture.plain("c"), .want = .pass } } },
        .{ .name = "an end nothing takes goes alone, with the prefix", .steps = &.{ .{ .p = fixture.ctrl("b"), .want = .wait }, .{ .p = fixture.plain("z"), .want = .forward, .prefix = "ctrl+b" }, .{ .p = fixture.plain("c"), .want = .pass } } },
        .{ .name = "a function sequence forwards", .steps = &.{ .{ .p = fixture.ctrl("b"), .want = .wait }, .{ .p = fixture.plain("f"), .want = .forward, .action = "client.key.forward", .prefix = "ctrl+b" } } },
        .{ .name = "a longer sequence waits again", .steps = &.{ .{ .p = fixture.ctrl("b"), .want = .wait }, .{ .p = fixture.plain("x"), .want = .wait }, .{ .p = fixture.plain("y"), .want = .run, .action = "pane.zoom" } } },
        .{ .name = "and Escape cancels it midway", .steps = &.{ .{ .p = fixture.ctrl("b"), .want = .wait }, .{ .p = fixture.plain("x"), .want = .wait }, .{ .p = escape, .want = .cancel } } },
        .{ .name = "an end whose action is unavailable goes alone", .steps = &.{ .{ .p = fixture.ctrl("b"), .ctx = .{}, .want = .wait }, .{ .p = fixture.plain("c"), .ctx = .{}, .want = .forward, .prefix = "ctrl+b" } } },
        .{ .name = "a key above a sequence on it runs", .steps = &.{.{ .p = fixture.ctrl("a"), .want = .run, .action = "client.sidebar.toggle" }} },
        .{ .name = "a sequence above a key on it waits", .steps = &.{.{ .p = fixture.ctrl("q"), .want = .wait }} },
        .{ .name = "an exclusive mode swallows what it doesn't bind; Escape leaves it", .steps = &.{
            .{ .p = fixture.ctrl("m"), .want = .run, .action = "client.mode.enter", .modes = "resize" },
            .{ .p = sidebar, .want = .swallow, .modes = "resize" },
            .{ .p = fixture.plain("h"), .want = .run, .action = "pane.focus", .modes = "resize" },
            .{ .p = fixture.plain("z"), .want = .swallow, .modes = "resize" },
            .{ .p = escape, .want = .exit_mode },
            .{ .p = sidebar, .want = .run, .action = "client.sidebar.toggle" },
        } },
        .{ .name = "the newest mode is asked first", .steps = &.{ .{ .p = fixture.ctrl("g"), .want = .run, .action = "client.mode.enter", .modes = "view" }, .{ .p = fixture.ctrl("m"), .want = .run, .action = "client.mode.enter", .modes = "view resize" }, .{ .p = fixture.plain("j"), .want = .swallow, .modes = "view resize" } } },
        .{ .name = "a mode passes what it doesn't bind and swallows what it blocks", .steps = &.{
            .{ .p = fixture.ctrl("g"), .want = .run, .action = "client.mode.enter", .modes = "view" },
            .{ .p = fixture.plain("z"), .want = .pass, .modes = "view" },
            .{ .p = fixture.plain("j"), .want = .run, .action = "client.tab.next", .modes = "view" },
            .{ .p = sidebar, .want = .swallow, .modes = "view" },
            .{ .p = escape, .want = .exit_mode },
        } },
        .{ .name = "once: a key that passes keeps the mode, a run leaves it", .steps = &.{
            .{ .p = fixture.ctrl("o"), .want = .run, .action = "client.mode.enter", .modes = "pick" },
            .{ .p = fixture.plain("z"), .want = .pass, .modes = "pick" },
            .{ .p = fixture.plain("n"), .want = .run, .action = "client.tab.new" },
        } },
        .{ .name = "once: Exit Mode leaves only it", .steps = &.{ .{ .p = fixture.ctrl("o"), .want = .run, .action = "client.mode.enter", .modes = "pick" }, .{ .p = fixture.plain("q"), .want = .run, .action = "client.mode.exit" } } },
        .{ .name = "once: a mode entered from it stays", .steps = &.{ .{ .p = fixture.ctrl("o"), .want = .run, .action = "client.mode.enter", .modes = "pick" }, .{ .p = fixture.plain("m"), .want = .run, .action = "client.mode.enter", .modes = "resize" } } },
        .{ .name = "a mode that binds Escape runs it", .steps = &.{ .{ .p = fixture.ctrl("o"), .want = .run, .action = "client.mode.enter", .modes = "pick" }, .{ .p = escape, .want = .run, .action = "client.tab.previous" } } },
        .{ .name = "a modifier alone neither ends a wait nor counts", .steps = &.{
            .{ .p = fixture.ctrl("b"), .want = .wait },
            .{ .p = .{ .ctrl = true, .code = "ControlLeft" }, .want = .pass },
            .{ .p = fixture.plain("c"), .want = .run, .action = "client.tab.new" },
        } },
        .{ .name = "held, an action that repeats runs again", .steps = &.{
            .{ .p = .{ .ctrl = true, .shift = true, .name = "=" }, .want = .run, .action = "client.font.increase" },
            .{ .p = .{ .ctrl = true, .shift = true, .name = "=" }, .repeat = true, .want = .run, .action = "client.font.increase" },
        } },
        .{ .name = "held, one that doesn't is swallowed", .steps = &.{
            .{ .p = .{ .ctrl = true, .shift = true, .name = "t" }, .want = .run, .action = "client.tab.new" },
            .{ .p = .{ .ctrl = true, .shift = true, .name = "t" }, .repeat = true, .want = .swallow },
        } },
        .{ .name = "held, a sequence's first key is swallowed and the wait goes on", .steps = &.{
            .{ .p = fixture.ctrl("b"), .want = .wait },
            .{ .p = fixture.ctrl("b"), .repeat = true, .want = .swallow },
            .{ .p = fixture.plain("c"), .want = .run, .action = "client.tab.new" },
        } },
        .{ .name = "held, a key that ran nothing is swallowed", .steps = &.{.{ .p = fixture.plain("z"), .repeat = true, .want = .swallow }} },
        .{ .name = "a block type's key goes to its focused block, past the bindings that follow", .steps = &.{
            .{ .p = .{ .ctrl = true, .shift = true, .name = "u", .typed = "U" }, .want = .pass },
            .{ .p = .{ .ctrl = true, .shift = true, .name = "u", .typed = "U" }, .ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.fs" }, .want = .wait },
        } },
        .{ .name = "Enter Mode for a mode the keymap lacks falls through", .steps = &.{.{ .p = fixture.ctrl("e"), .want = .pass }} },
    };
    for (cases) |case| {
        var s: State = .{};
        for (case.steps, 0..) |step, i| {
            errdefer std.debug.print("{s}: step {d}\n", .{ case.name, i });
            const got = decide(&s, &km, step.p, step.repeat, step.ctx);
            try testing.expectEqual(step.want, std.meta.activeTag(got));
            switch (got) {
                .run => |b| {
                    try testing.expectEqualStrings(step.action, b.action);
                    // As the window runs the mode actions.
                    const args = b.parsedArgs();
                    if (std.mem.eql(u8, b.action, "client.mode.enter")) try testing.expect(s.enter(&km, args.name.?, args.once));
                    if (std.mem.eql(u8, b.action, "client.mode.exit")) s.exit();
                    s.ran();
                },
                .forward => |f| {
                    try testing.expectEqualStrings(step.action, if (f.lua) keymap.forward else "");
                    var buf: [64]u8 = undefined;
                    var fixed = std.heap.FixedBufferAllocator.init(&buf);
                    try testing.expectEqualStrings(step.prefix, try std.mem.join(fixed.allocator(), " ", f.prefix));
                },
                else => {},
            }
            var names: [64]u8 = undefined;
            var w = std.Io.Writer.fixed(&names);
            for (s.modes[0..s.mode_len], 0..) |m, j| try w.print("{s}{s}", .{ if (j > 0) " " else "", m.name });
            try testing.expectEqualStrings(step.modes, w.buffered());
        }
    }
}

test "the hint panel lists each next key once with the first available title; the mode pill groups a mode's keys with Escape by Exit Mode" {
    var km = try Keymap.parse(testing.allocator, fixture.fixture);
    defer km.deinit();
    var s: State = .{};
    var rows: [8]Hint = undefined;
    try testing.expectEqual(@as(usize, 0), next(&s, &km, fixture.anywhere, &rows).len);
    _ = decide(&s, &km, fixture.ctrl("b"), false, fixture.anywhere);
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("Ctrl+B", keymap.label(s.prefix()[0], &buf));
    const hints = next(&s, &km, fixture.anywhere, &rows);
    try testing.expectEqual(@as(usize, 3), hints.len);
    const want = [_]struct { []const u8, []const u8, bool }{ .{ "C", "New Tab", false }, .{ "X", "Zoom Pane", true }, .{ "F", "client.key.forward", false } };
    for (want, hints) |w, h| {
        try testing.expectEqualStrings(w[0], keymap.label(h.key, &buf));
        try testing.expectEqualStrings(w[1], h.title);
        try testing.expectEqual(w[2], h.more);
    }
    try testing.expectEqual(@as(usize, 1), next(&s, &km, .{}, &rows).len);

    var groups: [8]Group = undefined;
    try testing.expect(modeView(&s, &km, &groups) == null);
    try testing.expect(s.enter(&km, "resize", false));
    const resize = modeView(&s, &km, &groups).?;
    try testing.expectEqualStrings("resize", resize.name);
    try testing.expectEqual(@as(usize, 2), resize.groups.len);
    try testing.expectEqualStrings("Focus Pane Left", resize.groups[0].title);
    try testing.expectEqual(@as(u8, 2), resize.groups[0].len);
    try testing.expectEqualStrings("H", keymap.label(resize.groups[0].keys[1], &buf));
    try testing.expect(!resize.groups[0].esc);
    try testing.expectEqualStrings("Exit Mode", resize.groups[1].title);
    try testing.expectEqualStrings("Q", keymap.label(resize.groups[1].keys[0], &buf));
    try testing.expect(resize.groups[1].esc);
    // The newest mode shows; one that binds Escape gets no esc chip.
    try testing.expect(s.enter(&km, "pick", true));
    const pick = modeView(&s, &km, &groups).?;
    try testing.expectEqualStrings("pick", pick.name);
    try testing.expectEqual(@as(usize, 4), pick.groups.len);
    for (pick.groups) |g| try testing.expect(!g.esc);
    try testing.expect(!s.enter(&km, "nosuch", false));
    try testing.expect(s.enter(&km, "view", false));
    // With no key of its own to leave by, Escape gets its own group.
    const view = modeView(&s, &km, &groups).?;
    try testing.expectEqual(@as(usize, 2), view.groups.len);
    try testing.expectEqualStrings("Exit Mode", view.groups[1].title);
    try testing.expect(view.groups[1].esc and view.groups[1].len == 0);
}
