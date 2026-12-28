//! The terminal cursor's shape and blink, from the config options and the program's request, and where it is drawn on its way to a new cell.
const std = @import("std");
const model = @import("../term/model.zig");
const CursorOptions = @import("../desk/config.zig").CursorOptions;
const eased = @import("../desk/trail.zig").eased;

pub const Look = struct { shape: model.CursorShape, blink_ms: ?u32 };

pub fn look(options: CursorOptions, request: ?model.CursorRequest) Look {
    const shape = if (options.force_style or request == null) options.style else request.?.shape;
    const steady = options.blink == .off or (!options.force_style and request != null and !request.?.blink);
    const blink_ms: ?u32 = if (steady) null else switch (options.blink) {
        .slow => 1000,
        .normal => 500,
        .fast => 250,
        .custom => options.blink_interval_ms,
        .off => null,
    };
    return .{ .shape = shape, .blink_ms = blink_ms };
}

/// Whether a blinking cursor shows at now_ms: solid for blink_ms from
/// reset_ms, the last key sent or focus in, then hidden as long, and so on.
pub fn visible(now_ms: u64, reset_ms: u64, blink_ms: ?u32) bool {
    const ms = blink_ms orelse return true;
    return (now_ms -| reset_ms) / ms % 2 == 0;
}

pub const Place = struct { cols: u16, rows: u16, cell_w: u32, cell_h: u32, screen: model.ScreenMode, copying: bool, focused: bool };

pub const Step = enum { stays, starts, moves };

const glide_us = 80 * std.time.us_per_ms;

pub const Motion = struct {
    place: ?Place = null,
    from: [2]f32 = .{ 0, 0 },
    to: [2]f32 = .{ 0, 0 },
    since_us: i64 = 0,
    glides: bool = false,

    pub fn settle(self: *Motion, place: Place, cell: [2]u16, now_us: i64, glides: bool) Step {
        const to: [2]f32 = .{ @floatFromInt(cell[0]), @floatFromInt(cell[1]) };
        const same_place = std.meta.eql(self.place, place);
        if (same_place and std.meta.eql(self.to, to)) {
            self.glides = self.glides and glides;
            return .stays;
        }
        const from = if (same_place) self.at(now_us) else to;
        self.* = .{ .place = place, .from = from, .to = to, .since_us = now_us, .glides = glides };
        return if (same_place) .moves else .starts;
    }

    pub fn at(self: Motion, now_us: i64) [2]f32 {
        if (!self.moving(now_us)) return self.to;
        const gone = eased(@as(f32, @floatFromInt(now_us - self.since_us)) / glide_us);
        return .{ self.from[0] + (self.to[0] - self.from[0]) * gone, self.from[1] + (self.to[1] - self.from[1]) * gone };
    }

    pub fn moving(self: Motion, now_us: i64) bool {
        return self.glides and !std.meta.eql(self.from, self.to) and now_us - self.since_us < glide_us;
    }
};

test "a cursor glides to a new cell in 80 ms from where it is drawn, starts at rest in a new place, and with no glide is there at once, its move still timed; each frame says whether the cursor stayed, moved, or started in a new place" {
    const place: Place = .{ .cols = 80, .rows = 24, .cell_w = 8, .cell_h = 16, .screen = .primary, .copying = false, .focused = true };
    var focus_lost = place;
    focus_lost.focused = false;
    var zoomed = place;
    zoomed.cell_w = 10;
    const ms = std.time.us_per_ms;
    const Case = struct { ms: i64, place: Place = place, cell: [2]u16, glides: bool = true, step: Step = .moves, at: [2]f32, moving: bool, since_ms: i64 };
    const steps = [_]Case{
        .{ .ms = 1000, .cell = .{ 4, 2 }, .step = .starts, .at = .{ 4, 2 }, .moving = false, .since_ms = 1000 },
        .{ .ms = 2000, .cell = .{ 12, 2 }, .at = .{ 4, 2 }, .moving = true, .since_ms = 2000 },
        .{ .ms = 2040, .cell = .{ 12, 2 }, .step = .stays, .at = .{ 11, 2 }, .moving = true, .since_ms = 2000 },
        .{ .ms = 2080, .cell = .{ 12, 2 }, .step = .stays, .at = .{ 12, 2 }, .moving = false, .since_ms = 2000 },
        .{ .ms = 3000, .cell = .{ 20, 10 }, .at = .{ 12, 2 }, .moving = true, .since_ms = 3000 },
        .{ .ms = 3040, .cell = .{ 3, 9 }, .at = .{ 19, 9 }, .moving = true, .since_ms = 3040 },
        .{ .ms = 3080, .cell = .{ 3, 9 }, .step = .stays, .at = .{ 5, 9 }, .moving = true, .since_ms = 3040 },
        .{ .ms = 3090, .place = focus_lost, .cell = .{ 3, 9 }, .glides = false, .step = .starts, .at = .{ 3, 9 }, .moving = false, .since_ms = 3090 },
        .{ .ms = 4000, .place = focus_lost, .cell = .{ 7, 9 }, .glides = false, .at = .{ 7, 9 }, .moving = false, .since_ms = 4000 },
        .{ .ms = 4010, .place = focus_lost, .cell = .{ 7, 9 }, .step = .stays, .at = .{ 7, 9 }, .moving = false, .since_ms = 4000 },
        .{ .ms = 5000, .cell = .{ 9, 9 }, .step = .starts, .at = .{ 9, 9 }, .moving = false, .since_ms = 5000 },
        .{ .ms = 5010, .cell = .{ 1, 9 }, .at = .{ 9, 9 }, .moving = true, .since_ms = 5010 },
        .{ .ms = 5020, .place = zoomed, .cell = .{ 1, 9 }, .step = .starts, .at = .{ 1, 9 }, .moving = false, .since_ms = 5020 },
        .{ .ms = 5030, .place = zoomed, .cell = .{ 2, 9 }, .at = .{ 1, 9 }, .moving = true, .since_ms = 5030 },
        .{ .ms = 5040, .place = zoomed, .cell = .{ 2, 9 }, .glides = false, .step = .stays, .at = .{ 2, 9 }, .moving = false, .since_ms = 5030 },
    };
    var motion: Motion = .{};
    for (steps) |step| {
        errdefer std.debug.print("at {d} ms\n", .{step.ms});
        try std.testing.expectEqual(step.step, motion.settle(step.place, step.cell, step.ms * ms, step.glides));
        try std.testing.expectEqual(step.at, motion.at(step.ms * ms));
        try std.testing.expectEqual(step.moving, motion.moving(step.ms * ms));
        try std.testing.expectEqual(step.since_ms * ms, motion.since_us);
    }
}

test "cursor look follows the options, the request and force style" {
    const cases = [_]struct { options: CursorOptions, request: ?model.CursorRequest, look: Look }{
        .{ .options = .{}, .request = null, .look = .{ .shape = .block, .blink_ms = 500 } },
        .{ .options = .{ .style = .bar }, .request = null, .look = .{ .shape = .bar, .blink_ms = 500 } },
        .{ .options = .{ .style = .underline, .blink = .off }, .request = null, .look = .{ .shape = .underline, .blink_ms = null } },
        .{ .options = .{ .blink = .slow }, .request = null, .look = .{ .shape = .block, .blink_ms = 1000 } },
        .{ .options = .{ .blink = .fast }, .request = null, .look = .{ .shape = .block, .blink_ms = 250 } },
        .{ .options = .{ .blink = .custom, .blink_interval_ms = 700 }, .request = null, .look = .{ .shape = .block, .blink_ms = 700 } },
        .{ .options = .{}, .request = .{ .shape = .bar, .blink = false }, .look = .{ .shape = .bar, .blink_ms = null } },
        .{ .options = .{ .blink = .off }, .request = .{ .shape = .underline, .blink = true }, .look = .{ .shape = .underline, .blink_ms = null } },
        .{ .options = .{ .blink = .slow }, .request = .{ .shape = .bar, .blink = true }, .look = .{ .shape = .bar, .blink_ms = 1000 } },
        .{ .options = .{ .blink = .fast }, .request = .{ .shape = .underline, .blink = true }, .look = .{ .shape = .underline, .blink_ms = 250 } },
        .{ .options = .{ .blink = .custom, .blink_interval_ms = 700 }, .request = .{ .shape = .bar, .blink = true }, .look = .{ .shape = .bar, .blink_ms = 700 } },
        .{ .options = .{ .force_style = true }, .request = .{ .shape = .bar, .blink = false }, .look = .{ .shape = .block, .blink_ms = 500 } },
        .{ .options = .{ .style = .underline, .force_style = true, .blink = .off }, .request = .{ .shape = .bar, .blink = true }, .look = .{ .shape = .underline, .blink_ms = null } },
        .{ .options = .{ .style = .bar, .force_style = true, .blink = .custom, .blink_interval_ms = 700 }, .request = .{ .shape = .underline, .blink = false }, .look = .{ .shape = .bar, .blink_ms = 700 } },
    };
    for (cases) |case| try std.testing.expectEqual(case.look, look(case.options, case.request));
    for ([_]u64{ 0, 499, 500, 999, 1000, 1499 }, [_]bool{ true, true, false, false, true, true }) |ms, shown| try std.testing.expectEqual(shown, visible(1000 + ms, 1000, 500));
    try std.testing.expect(visible(1700, 1000, null));
}
