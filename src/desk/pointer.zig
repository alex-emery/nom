//! Where a press, drag, wheel or finger scroll on a terminal pane goes: its program through rex in device pixels, a link, a local selection, the scrollback or, with Alt, the pane's own drag, and how many lines a finger's pixels are.
const std = @import("std");
const api = @import("../rex/api.zig");
const keys = @import("../term/keys.zig");
const fit = @import("../term/fit.zig");
const model = @import("../term/model.zig");

/// The wheel's lines per detent, to a program, as arrows and in the
/// scrollback alike.
pub const lines_per_detent = 3;

/// What the pane's state says about the pointer: the program's mouse
/// reporting, its screen and DECSET 1007 from the replica; copy mode from
/// the desk.
pub const Modes = struct {
    tracking: model.MouseTracking = .none,
    screen: model.ScreenMode = .primary,
    alt_scroll: bool = true,
    copy_mode: bool = false,

    pub fn of(v: *const model.Viewport) Modes {
        return .{ .tracking = v.mouse_tracking, .screen = v.screen_mode, .alt_scroll = v.alt_scroll, .copy_mode = v.copy != null };
    }
};

/// rex's mouse buttons (GDK's numbers 1 to 11).
pub const Button = enum { left, middle, right, four, five, six, seven, eight, nine, ten, eleven, unknown };

pub fn buttonOf(number: u32) Button {
    return if (number >= 1 and number <= 11) @fromBackingInt(@intCast(number - 1)) else .unknown;
}

pub const Kind = enum { press, release, motion, wheel };

pub const Event = struct {
    kind: Kind,
    button: Button = .unknown,
    /// A motion's: some button is down.
    held: bool = false,
    mods: keys.Mods = .{},
    over_link: bool = false,
    movable: bool = false,
};

pub const Route = enum { program, link, select, paste_primary, arrows, scroll, carry, none };

pub fn carryChord(button: Button, mods: keys.Mods) bool {
    return button == .left and mods.alt and !mods.ctrl and !mods.shift and !mods.super;
}

pub fn linkChord(button: Button, mods: keys.Mods) bool {
    return button == .left and mods.ctrl;
}

/// The consumer of `event`. A press's route is latched by the caller
/// until its release: motion and the release go where the press went.
pub fn route(modes: Modes, event: Event, latched: ?Route) Route {
    const local = event.mods.shift or modes.copy_mode;
    return switch (event.kind) {
        .press => if (carryChord(event.button, event.mods) and event.movable)
            .carry
        else if (linkChord(event.button, event.mods) and event.over_link)
            .link
        else if (modes.tracking != .none and !local)
            .program
        else if (event.button == .left)
            .select
        else if (event.button == .middle and !modes.copy_mode)
            .paste_primary
        else
            .none,
        .motion => if (latched) |held| switch (held) {
            .program, .select => held,
            else => .none,
        } else if (!event.held and modes.tracking == .motion and !local) .program else .none,
        .release => if (latched) |held| switch (held) {
            .program, .select => held,
            else => .none,
        } else .none,
        .wheel => if (modes.copy_mode)
            .scroll
        else if (modes.tracking != .none and !event.mods.shift)
            .program
        else if (modes.screen == .alternate and modes.alt_scroll and modes.tracking == .none)
            .arrows
        else
            .scroll,
    };
}

pub const Lines = struct {
    rest: f64 = 0,

    pub fn add(self: *Lines, lines: f64) i32 {
        self.rest += lines;
        const whole = std.math.trunc(self.rest);
        self.rest -= whole;
        return @intFromFloat(whole);
    }
};

pub const finger_gain = 2.5;

pub const Finger = struct {
    carried: Lines = .{},
    to: Route = .none,

    pub fn add(self: *Finger, pixels: f64, placed: fit.Fit, scale_factor: u32, to: Route) i32 {
        const row_height = @as(f64, @floatFromInt(placed.cell_h)) * placed.scale / @as(f64, @floatFromInt(scale_factor));
        const rows = pixels * finger_gain / row_height;
        if (to != self.to or rows * self.carried.rest < 0) self.carried = .{};
        self.to = to;
        return self.carried.add(rows);
    }
};

/// The buttons held after an event.
pub const Buttons = packed struct(u3) {
    left: bool = false,
    middle: bool = false,
    right: bool = false,

    pub fn after(before: Buttons, button: Button, kind: Kind) Buttons {
        var held = before;
        const down = kind == .press;
        switch (button) {
            .left => held.left = down,
            .middle => held.middle = down,
            .right => held.right = down,
            else => {},
        }
        return if (kind == .press or kind == .release) held else before;
    }
};

/// A place on the block: its cell, and its device pixel from the grid's
/// top left, from which rex finds the cell itself.
pub const Place = struct { x: u16, y: u16, px: i32, py: i32 };

pub const Click = struct {
    at_ms: u32,
    row: u16,

    pub fn follows(self: Click, last: ?Click) bool {
        const before = last orelse return false;
        return before.row == self.row and self.at_ms -% before.at_ms < 600;
    }
};

/// block.event mouse's payload: every field, with super never sent, for
/// a super press is rex's own link click.
pub const Mouse = struct {
    action: Kind,
    button: Button,
    buttons: Buttons,
    at: Place,
    mods: keys.Mods,

    pub fn jsonStringify(self: Mouse, jw: anytype) !void {
        var mods: [keys.Mods.max_text]u8 = undefined;
        try jw.beginObject();
        try jw.objectField("action");
        try jw.write(@tagName(self.action));
        try jw.objectField("button");
        try jw.write(@tagName(self.button));
        try jw.objectField("buttons");
        if (@as(u3, @bitCast(self.buttons)) == 0) try jw.write(null) else {
            try jw.beginObject();
            inline for (.{ "left", "middle", "right" }) |name| if (@field(self.buttons, name)) {
                try jw.objectField(name);
                try jw.write(true);
            };
            try jw.endObject();
        }
        try writePlace(jw, self.at);
        try jw.objectField("mods");
        try jw.write(withoutSuper(self.mods).text(&mods));
        try jw.endObject();
    }
};

/// block.event wheel's payload: one line, down when `down`.
pub const Wheel = struct {
    down: bool,
    at: Place,
    mods: keys.Mods,

    pub fn jsonStringify(self: Wheel, jw: anytype) !void {
        var mods: [keys.Mods.max_text]u8 = undefined;
        try jw.beginObject();
        inline for (.{ "delta_x", "delta_y", "delta_z" }, .{ 0, if (self.down) @as(i32, 1) else -1, 0 }) |name, value| {
            try jw.objectField(name);
            try jw.write(value);
        }
        try jw.objectField("delta_mode");
        try jw.write("line");
        try writePlace(jw, self.at);
        try jw.objectField("mods");
        try jw.write(withoutSuper(self.mods).text(&mods));
        try jw.endObject();
    }
};

/// A focus report, block.event focus's action.
pub const Focus = enum { in, out };

/// The report a pane sends when its focus goes from `was` to `now`, if any:
/// focused means the pane has the keyboard and its window is active.
pub fn focusEdge(was: bool, now: bool) ?Focus {
    if (was == now) return null;
    return if (now) .in else .out;
}

/// Focus Follows Mouse: whether the pointer's motion over a pane focuses it.
/// Not while a button is held or a drag runs, which belong to what began
/// them, nor when the pane has the focus already.
pub fn followsFocus(on: bool, pointer_moved: bool, button_held: bool, dragging: bool, focused: bool) bool {
    return on and pointer_moved and !button_held and !dragging and !focused;
}

/// Focus Follows Mouse's focus_block, from the motion that sent it until
/// rex's view of its session reaches the answer's revision. A pointer moves
/// many times in one round trip, so until then motion over that pane asks
/// again for nothing.
pub const Asked = struct {
    session: api.SessionId,
    block: api.BlockId,
    /// The answer's revision; null until it lands.
    revision: ?u64 = null,

    /// Whether motion over block, not focused in rex's view, asks rex to
    /// focus it: not while the last ask was for it.
    pub fn asks(held: ?Asked, block: api.BlockId) bool {
        const a = held orelse return true;
        return !a.block.eql(block);
    }

    /// focus_block's answer for block: its revision, or null when it failed
    /// or was lost, which ends the ask.
    pub fn answered(held: *?Asked, block: api.BlockId, revision: ?u64) void {
        const a = if (held.*) |*a| a else return;
        if (!a.block.eql(block)) return;
        if (revision) |r| a.revision = r else held.* = null;
    }

    /// rex's view of session at view_revision: an answered ask it has
    /// reached ends, and the pane's focus is what the view says.
    pub fn seen(held: *?Asked, session: api.SessionId, view_revision: u64) void {
        const a = held.* orelse return;
        const r = a.revision orelse return;
        if (a.session.eql(session) and r <= view_revision) held.* = null;
    }
};

/// The arrow key the wheel becomes in the alternate screen, one per line.
pub fn arrow(down: bool) keys.KeyEvent {
    return .{ .key = if (down) "arrow_down" else "arrow_up" };
}

fn withoutSuper(mods: keys.Mods) keys.Mods {
    var held = mods;
    held.super = false;
    return held;
}

fn writePlace(jw: anytype, at: Place) !void {
    try jw.objectField("x");
    try jw.write(at.x);
    try jw.objectField("y");
    try jw.write(at.y);
    try jw.objectField("pixel");
    try jw.beginObject();
    try jw.objectField("x");
    try jw.write(at.px);
    try jw.objectField("y");
    try jw.write(at.py);
    try jw.endObject();
}

const testing = std.testing;

test "the pointer's table: each press, drag, release and wheel goes to one consumer, a finger's pixels are lines by the drawn cell's height, a focus change reports once, and Focus Follows Mouse asks for a pane once until rex's view has the answer" {
    const none: Modes = .{};
    const tracked: Modes = .{ .tracking = .drag };
    const any: Modes = .{ .tracking = .motion };
    const alt: Modes = .{ .screen = .alternate };
    const shift: keys.Mods = .{ .shift = true };
    const ctrl: keys.Mods = .{ .ctrl = true };
    const held_alt: keys.Mods = .{ .alt = true };
    const Row = struct { modes: Modes, event: Event, latched: ?Route = null, want: Route };
    const rows = [_]Row{
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = ctrl, .over_link = true }, .want = .link },
        .{ .modes = none, .event = .{ .kind = .press, .button = .left, .mods = ctrl, .over_link = true }, .want = .link },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = ctrl }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .right, .mods = ctrl, .over_link = true }, .want = .program },
        .{ .modes = none, .event = .{ .kind = .press, .button = .right, .mods = ctrl, .over_link = true }, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .right }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .middle }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = shift }, .want = .select },
        .{ .modes = none, .event = .{ .kind = .press, .button = .left }, .want = .select },
        .{ .modes = none, .event = .{ .kind = .press, .button = .middle }, .want = .paste_primary },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .middle, .mods = shift }, .want = .paste_primary },
        .{ .modes = .{ .tracking = .drag, .copy_mode = true }, .event = .{ .kind = .press, .button = .middle }, .want = .none },
        .{ .modes = .{ .tracking = .drag, .copy_mode = true }, .event = .{ .kind = .press, .button = .left }, .want = .select },
        .{ .modes = none, .event = .{ .kind = .press, .button = .right }, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .right, .mods = shift }, .want = .none },
        .{ .modes = none, .event = .{ .kind = .press, .button = .four }, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = held_alt, .movable = true }, .want = .carry },
        .{ .modes = none, .event = .{ .kind = .press, .button = .left, .mods = held_alt, .movable = true }, .want = .carry },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = held_alt }, .want = .program },
        .{ .modes = none, .event = .{ .kind = .press, .button = .left, .mods = held_alt }, .want = .select },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .movable = true }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .right, .mods = held_alt, .movable = true }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = .{ .alt = true, .ctrl = true }, .movable = true }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = .{ .alt = true, .shift = true }, .movable = true }, .want = .select },
        .{ .modes = tracked, .event = .{ .kind = .press, .button = .left, .mods = .{ .alt = true, .super = true }, .movable = true }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .motion, .held = true, .mods = held_alt, .movable = true }, .latched = .carry, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .release, .button = .left, .mods = held_alt }, .latched = .carry, .want = .none },
        // Drags hold to the press's consumer, even when shift comes midway.
        .{ .modes = tracked, .event = .{ .kind = .motion, .held = true }, .latched = .program, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .motion, .held = true, .mods = shift }, .latched = .program, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .release, .button = .left, .mods = shift }, .latched = .program, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .motion, .held = true }, .latched = .select, .want = .select },
        .{ .modes = none, .event = .{ .kind = .motion, .held = true }, .latched = .paste_primary, .want = .none },
        .{ .modes = none, .event = .{ .kind = .motion, .held = true }, .latched = .none, .want = .none },
        .{ .modes = none, .event = .{ .kind = .motion, .held = true }, .latched = .link, .want = .none },
        .{ .modes = none, .event = .{ .kind = .release, .button = .left }, .latched = .select, .want = .select },
        .{ .modes = none, .event = .{ .kind = .release, .button = .middle }, .latched = .paste_primary, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .release, .button = .left }, .want = .none },
        // Motion with no button reaches only a program that asks for all.
        .{ .modes = any, .event = .{ .kind = .motion }, .want = .program },
        .{ .modes = any, .event = .{ .kind = .motion, .mods = shift }, .want = .none },
        .{ .modes = .{ .tracking = .motion, .copy_mode = true }, .event = .{ .kind = .motion }, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .motion }, .want = .none },
        .{ .modes = none, .event = .{ .kind = .motion }, .want = .none },
        .{ .modes = tracked, .event = .{ .kind = .wheel }, .want = .program },
        .{ .modes = .{ .tracking = .press, .screen = .alternate }, .event = .{ .kind = .wheel }, .want = .program },
        .{ .modes = tracked, .event = .{ .kind = .wheel, .mods = shift }, .want = .scroll },
        .{ .modes = alt, .event = .{ .kind = .wheel }, .want = .arrows },
        .{ .modes = alt, .event = .{ .kind = .wheel, .mods = ctrl }, .want = .arrows },
        .{ .modes = .{ .screen = .alternate, .alt_scroll = false }, .event = .{ .kind = .wheel }, .want = .scroll },
        .{ .modes = .{ .screen = .alternate, .copy_mode = true }, .event = .{ .kind = .wheel }, .want = .scroll },
        .{ .modes = none, .event = .{ .kind = .wheel }, .want = .scroll },
    };
    var wrong: usize = 0;
    for (rows, 0..) |row, i| {
        const got = route(row.modes, row.event, row.latched);
        if (got == row.want) continue;
        wrong += 1;
        std.debug.print("row {d}: {s} went to {s}, not {s}\n", .{ i, @tagName(row.event.kind), @tagName(got), @tagName(row.want) });
    }
    try testing.expectEqual(@as(usize, 0), wrong);

    var lines: Lines = .{};
    try testing.expectEqual(@as(i32, 0), lines.add(0.4));
    try testing.expectEqual(@as(i32, 0), lines.add(0.4));
    try testing.expectEqual(@as(i32, 1), lines.add(0.4));
    try testing.expectEqual(@as(i32, 0), lines.add(-0.4));
    var detents: Lines = .{};
    try testing.expectEqual(@as(i32, lines_per_detent), detents.add(lines_per_detent));
    try testing.expectEqual(@as(i32, -lines_per_detent), detents.add(-lines_per_detent));

    const placed = fit.natural(80, 24, 8, 20, 640, 480);
    var half_size = placed;
    half_size.scale = 0.5;
    var finger: Finger = .{};
    try testing.expectEqual(@as(i32, 100), finger.add(800, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 2), finger.add(20, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 1), finger.add(4, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 0), finger.add(6, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 0), finger.add(-4, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, -1), finger.add(-4, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 0), finger.add(-6, placed, 1, .scroll));
    try testing.expectEqual(@as(i32, 0), finger.add(-4, placed, 1, .arrows));
    try testing.expectEqual(@as(i32, -1), finger.add(-4, placed, 1, .arrows));
    try testing.expectEqual(@as(i32, -1), finger.add(-4, half_size, 1, .arrows));
    try testing.expectEqual(@as(i32, -1), finger.add(-4, placed, 2, .arrows));

    try testing.expectEqual(Button.left, buttonOf(1));
    try testing.expectEqual(Button.right, buttonOf(3));
    try testing.expectEqual(Button.eleven, buttonOf(11));
    try testing.expectEqual(Button.unknown, buttonOf(12));
    try testing.expectEqual(Buttons{ .left = true }, Buttons.after(.{}, .left, .press));
    try testing.expectEqual(Buttons{ .middle = true }, Buttons.after(.{ .left = true, .middle = true }, .left, .release));
    try testing.expectEqual(Buttons{ .left = true }, Buttons.after(.{ .left = true }, .unknown, .motion));

    try testing.expectEqual(@as(?Focus, .in), focusEdge(false, true));
    try testing.expectEqual(@as(?Focus, .out), focusEdge(true, false));
    try testing.expectEqual(@as(?Focus, null), focusEdge(true, true));
    try testing.expectEqual(@as(?Focus, null), focusEdge(false, false));
    try testing.expect(followsFocus(true, true, false, false, false));
    try testing.expect(!followsFocus(true, false, false, false, false));
    try testing.expect(!followsFocus(false, true, false, false, false) and !followsFocus(true, true, true, false, false) and !followsFocus(true, true, false, true, false) and !followsFocus(true, true, false, false, true));
    // It asks for a pane once: more motion over it asks again only once
    // rex's view of its session reaches the answer, or the ask fails.
    const s = api.testId(api.SessionId, 1);
    const other = api.testId(api.SessionId, 2);
    const a = api.testId(api.BlockId, 3);
    const b = api.testId(api.BlockId, 4);
    var asked: ?Asked = .{ .session = s, .block = a };
    try testing.expect(!Asked.asks(asked, a) and Asked.asks(asked, b));
    Asked.seen(&asked, s, 9);
    try testing.expect(!Asked.asks(asked, a));
    Asked.answered(&asked, b, 7);
    try testing.expectEqual(@as(?u64, null), asked.?.revision);
    Asked.answered(&asked, a, 7);
    Asked.seen(&asked, other, 7);
    Asked.seen(&asked, s, 6);
    try testing.expect(!Asked.asks(asked, a));
    Asked.seen(&asked, s, 7);
    try testing.expect(Asked.asks(asked, a));
    asked = .{ .session = s, .block = a };
    Asked.answered(&asked, a, null);
    try testing.expect(Asked.asks(asked, a));
}

test "a press on the row of the last one is its double click until rex's own time for one has surely passed, wherever on the row and as the clock wraps" {
    const first: Click = .{ .at_ms = 1000, .row = 3 };
    try testing.expect(!first.follows(null));
    try testing.expect((Click{ .at_ms = 1450, .row = 3 }).follows(first));
    try testing.expect((Click{ .at_ms = 1599, .row = 3 }).follows(first));
    try testing.expect(!(Click{ .at_ms = 1600, .row = 3 }).follows(first));
    try testing.expect(!(Click{ .at_ms = 1100, .row = 4 }).follows(first));
    try testing.expect((Click{ .at_ms = 200, .row = 3 }).follows(.{ .at_ms = std.math.maxInt(u32) - 200, .row = 3 }));
}

test "the pointer's payloads carry every field rex reads, and never super" {
    const press = try std.json.Stringify.valueAlloc(testing.allocator, Mouse{ .action = .press, .button = .left, .buttons = .{ .left = true }, .at = .{ .x = 3, .y = 1, .px = 30, .py = 21 }, .mods = .{ .ctrl = true, .super = true } }, .{});
    defer testing.allocator.free(press);
    try testing.expectEqualStrings(
        \\{"action":"press","button":"left","buttons":{"left":true},"x":3,"y":1,"pixel":{"x":30,"y":21},"mods":"ctrl"}
    , press);
    const release = try std.json.Stringify.valueAlloc(testing.allocator, Mouse{ .action = .release, .button = .left, .buttons = .{}, .at = .{ .x = 3, .y = 1, .px = 30, .py = 21 }, .mods = .{} }, .{});
    defer testing.allocator.free(release);
    try testing.expectEqualStrings(
        \\{"action":"release","button":"left","buttons":null,"x":3,"y":1,"pixel":{"x":30,"y":21},"mods":""}
    , release);
    const wheel = try std.json.Stringify.valueAlloc(testing.allocator, Wheel{ .down = false, .at = .{ .x = 0, .y = 2, .px = 4, .py = 40 }, .mods = .{ .shift = true } }, .{});
    defer testing.allocator.free(wheel);
    try testing.expectEqualStrings(
        \\{"delta_x":0,"delta_y":-1,"delta_z":0,"delta_mode":"line","x":0,"y":2,"pixel":{"x":4,"y":40},"mods":"shift"}
    , wheel);
    try testing.expectEqualStrings("arrow_down", arrow(true).key);
    try testing.expectEqual(keys.Action.press, arrow(false).action);
}
