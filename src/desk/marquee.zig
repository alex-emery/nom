//! A line too long for its room, which loops, and a tab's title and message, which take turns on one line: how far left the line has moved at each moment, and whose turn it is.
//! Building block: The marquee.
const std = @import("std");

pub const pixels_per_second: f64 = 30;
pub const rest_ms: u64 = 1000;
pub const beat_ms: u64 = 2000;
pub const turn_ms: u64 = 2 * beat_ms;
pub const longest_turn_ms: u64 = 10 * beat_ms;

pub fn offset(length: f64, t_ms: u64) f64 {
    if (length <= 0) return 0;
    const at = t_ms % lap(length);
    if (at <= rest_ms) return 0;
    return @min(length, @as(f64, @floatFromInt(at - rest_ms)) * pixels_per_second / 1000);
}

fn lap(length: f64) u64 {
    return rest_ms + @as(u64, @intFromFloat(@ceil(length / pixels_per_second * 1000)));
}

pub const Whose = enum { title, message };

pub const Turn = struct {
    whose: Whose = .title,
    began_ms: i64,
    first_began_ms: ?i64 = null,

    pub fn at(turn: Turn, length: f64, now_ms: i64) Turn {
        if (now_ms < turn.ends(length)) return turn;
        return .{ .whose = if (turn.whose == .title) .message else .title, .began_ms = turn.lastBeat(now_ms) };
    }

    pub fn reworded(turn: Turn, now_ms: i64) Turn {
        if (turn.whose == .title) return turn;
        return .{ .whose = .message, .began_ms = turn.lastBeat(now_ms) + beat_ms, .first_began_ms = turn.first_began_ms orelse turn.began_ms };
    }

    pub fn moved(turn: Turn, length: f64, now_ms: i64) f64 {
        const t_ms: u64 = @intCast(@max(0, now_ms - turn.began_ms));
        return if (turn.whose == .message and t_ms < lap(length)) offset(length, t_ms) else 0;
    }

    fn ends(turn: Turn, length: f64) i64 {
        if (turn.whose == .title) return turn.began_ms + turn_ms;
        const once_round_ms: i64 = @intCast(std.mem.alignForwardAnyAlign(u64, @max(lap(length), turn_ms), beat_ms));
        return @min(turn.began_ms + once_round_ms, (turn.first_began_ms orelse turn.began_ms) + longest_turn_ms);
    }

    fn lastBeat(turn: Turn, now_ms: i64) i64 {
        return now_ms - @mod(now_ms - turn.began_ms, beat_ms);
    }
};

test "a long line rests a second, moves left at 30 px/s until its second copy has its place, and starts again" {
    const t = std.testing;
    const Moment = struct { u64, f64 };
    for ([_]Moment{
        .{ 0, 0 },    .{ 999, 0 },  .{ 1000, 0 }, .{ 1500, 15 }, .{ 2999, 59.97 },
        .{ 3000, 0 }, .{ 3999, 0 }, .{ 4000, 0 }, .{ 4500, 15 }, .{ 5999, 59.97 },
    }) |moment| t.expectApproxEqAbs(moment[1], offset(60, moment[0]), 0.001) catch |err| {
        std.debug.print("at {d} ms\n", .{moment[0]});
        return err;
    };
    try t.expectEqual(@as(f64, 0), offset(0, 5000));
    try t.expectEqual(@as(f64, 0), offset(-3, 5000));
    var at: u64 = 0;
    while (at < 20_000) : (at += 7) {
        try t.expect(offset(13.7, at) >= 0);
        try t.expect(offset(13.7, at) <= 13.7);
    }
}

test "a title and its message take turns of whole beats: a message that fits has 4 s, a long one goes once round, 20 s at most however often its words change, and new words start from their beginning" {
    const t = std.testing;
    const title: Turn = .{ .began_ms = 100 };
    const message: Turn = .{ .whose = .message, .began_ms = 4100 };
    const fits = 0;
    const eleven_seconds_round = 330;
    const minutes_round = 9000;
    const Step = struct { from: Turn, length: f64, now_ms: i64, want: Turn };
    for ([_]Step{
        .{ .from = title, .length = eleven_seconds_round, .now_ms = 4099, .want = title },
        .{ .from = title, .length = eleven_seconds_round, .now_ms = 4110, .want = message },
        .{ .from = message, .length = fits, .now_ms = 8099, .want = message },
        .{ .from = message, .length = fits, .now_ms = 8100, .want = .{ .began_ms = 8100 } },
        .{ .from = message, .length = eleven_seconds_round, .now_ms = 16_099, .want = message },
        .{ .from = message, .length = eleven_seconds_round, .now_ms = 16_100, .want = .{ .began_ms = 16_100 } },
        .{ .from = message, .length = eleven_seconds_round + 1, .now_ms = 18_099, .want = message },
        .{ .from = message, .length = minutes_round, .now_ms = 24_099, .want = message },
        .{ .from = message, .length = minutes_round, .now_ms = 24_100, .want = .{ .began_ms = 24_100 } },
        .{ .from = message, .length = fits, .now_ms = 61_000, .want = .{ .began_ms = 60_100 } },
    }, 0..) |step, i| {
        errdefer std.debug.print("step {d}\n", .{i});
        try t.expectEqual(step.want, step.from.at(step.length, step.now_ms));
    }

    const Moment = struct { i64, f64 };
    for ([_]Moment{ .{ 4100, 0 }, .{ 5100, 0 }, .{ 6100, 30 }, .{ 16_000, 327 }, .{ 16_100, 0 }, .{ 17_600, 0 } }) |moment| {
        errdefer std.debug.print("at {d} ms\n", .{moment[0]});
        try t.expectApproxEqAbs(moment[1], message.moved(eleven_seconds_round, moment[0]), 0.001);
    }
    try t.expectEqual(@as(f64, 0), title.moved(eleven_seconds_round, 3000));

    try t.expectEqual(title, title.reworded(2000));
    const reworded = message.reworded(6200);
    try t.expectEqual(Turn{ .whose = .message, .began_ms = 8100, .first_began_ms = 4100 }, reworded);
    try t.expectEqual(reworded, reworded.reworded(7000));
    try t.expectEqual(reworded, reworded.at(eleven_seconds_round, 6200));
    try t.expectEqual(@as(f64, 0), reworded.moved(eleven_seconds_round, 6200));

    var counting_down = message;
    var second_ms = message.began_ms;
    while (counting_down.whose == .message and second_ms < 60_000) : (second_ms += 1000) {
        counting_down = counting_down.reworded(second_ms).at(fits, second_ms);
    }
    try t.expectEqual(Turn{ .began_ms = 24_100 }, counting_down);
}
