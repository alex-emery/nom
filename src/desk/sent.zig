//! What a pane's terminal was last sent, and as which client: rex keeps each client's size and theme for a terminal, so a new value and a new client are each due again.
//! Building block: What a pane's terminal was sent.
const std = @import("std");
const api = @import("../rex/api.zig");

pub const Due = enum { value, client };

pub fn Sent(comptime Value: type) type {
    return struct {
        client: api.ClientId,
        value: Value,

        pub fn due(held: ?@This(), now: @This()) ?Due {
            const last = held orelse return .value;
            if (!std.meta.eql(last.value, now.value)) return .value;
            return if (last.client.eql(now.client)) null else .client;
        }
    };
}

test "a value is due once per client: never sent, changed, or sent as another client" {
    const Size = Sent([4]u16);
    const now: Size = .{ .client = api.testId(api.ClientId, 1), .value = .{ 80, 24, 8, 16 } };
    const other = api.testId(api.ClientId, 2);
    const taller: [4]u16 = .{ 80, 25, 8, 16 };
    try std.testing.expectEqual(@as(?Due, .value), Size.due(null, now));
    try std.testing.expectEqual(@as(?Due, null), Size.due(now, now));
    try std.testing.expectEqual(@as(?Due, .client), Size.due(.{ .client = other, .value = now.value }, now));
    try std.testing.expectEqual(@as(?Due, .value), Size.due(.{ .client = now.client, .value = taller }, now));
    try std.testing.expectEqual(@as(?Due, .value), Size.due(.{ .client = other, .value = taller }, now));
}
