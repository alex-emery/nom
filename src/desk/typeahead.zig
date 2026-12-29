//! Typed ahead: the keys and pastes that follow New Tab, Split Pane, New Floating Pane, Undo Close or New Session, held in order until rex's answer names the pane it made, then sent there by id until the view shows it.
const std = @import("std");
const api = @import("../rex/api.zig");
const keys = @import("../term/keys.zig");
const press = @import("press.zig");
const store = @import("store.zig");

pub const limit_ns = 10 * std.time.ns_per_s;

const Made = struct { block_ids: ?[]const ?api.BlockId = null, revision: ?u64 = null };
pub const Answer = struct {
    session_id: ?api.SessionId = null,
    window_id: ?api.WindowId = null,
    block_id: ?api.BlockId = null,
    block_ids: ?[]const ?api.BlockId = null,
    initial_windows: ?[]const Made = null,
    revision: ?u64 = null,
    to_revision: ?u64 = null,
    reversed: bool = true,
    cursor: ?i64 = null,

    pub fn made(self: Answer) struct { block: ?api.BlockId, revision: ?u64 } {
        const windows = self.initial_windows orelse &.{};
        const first: Made = if (windows.len > 0) windows[0] else .{ .block_ids = self.block_ids, .revision = self.revision };
        const blocks = first.block_ids orelse &.{};
        return .{ .block = self.block_id orelse if (blocks.len > 0) blocks[0] else null, .revision = first.revision };
    }
};

const Key = struct { event: keys.KeyEvent, forward: ?press.Forward = null };

pub const Typeahead = struct {
    typed: std.ArrayList(union(enum) { key: Key, paste }) = .empty,
    words: std.heap.ArenaAllocator,
    down: std.BufSet,
    reading: bool = false,

    pub fn init(alloc: std.mem.Allocator) Typeahead {
        return .{ .words = .init(alloc), .down = .init(alloc) };
    }

    pub fn deinit(self: *Typeahead) void {
        self.words.deinit();
        self.down.deinit();
    }

    pub fn waits(self: *const Typeahead) bool {
        return self.reading or self.typed.items.len > 0;
    }

    pub fn takesKey(self: *Typeahead, open: bool, event: keys.KeyEvent, forward: ?press.Forward) !bool {
        const takes = if (event.action == .press) open else self.down.contains(event.key);
        if (event.action != .repeat) self.down.remove(event.key);
        if (!takes) return false;
        if (event.action == .press) try self.down.insert(event.key);
        const a = self.words.allocator();
        const copy = try api.payload(a, Key{ .event = event, .forward = forward });
        try self.typed.append(a, .{ .key = try api.parse(Key, a, copy) });
        return true;
    }

    pub fn takesPaste(self: *Typeahead) !void {
        try self.typed.append(self.words.allocator(), .paste);
    }

    pub fn send(self: *Typeahead, to: store.Target, window: anytype) void {
        while (self.typed.items.len > 0 and !self.reading) switch (self.typed.orderedRemove(0)) {
            .key => |k| window.sendKey(to, k.event, k.forward),
            .paste => {
                self.reading = true;
                window.pasteTo(to);
            },
        };
    }

    pub fn land(self: *Typeahead, to: store.Target, window: anytype) void {
        while (self.down.count() > 0) {
            var held = self.down.iterator();
            const name = held.next().?.*;
            window.sendKey(to, .{ .key = name, .action = .release }, null);
            self.down.remove(name);
        }
    }

    pub fn end(self: *Typeahead, window: anytype) void {
        const lost = for (self.typed.items) |t| {
            if (t == .paste or (t.key.event.action == .press and !keys.isModifier(t.key.event.key))) break true;
        } else self.reading;
        if (lost) window.typedLost();
        self.typed = .empty;
        self.reading = false;
        _ = self.words.reset(.free_all);
    }
};

const testing = std.testing;

test "an answer names the pane its act made and the revision that shows it: New Tab, a split and a float their first block, Undo Close the one that came back, New Session its first tab's, and an answer that names none has none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const block = comptime api.testId(api.BlockId, 3);
    const Case = struct { body: []const u8, block: ?api.BlockId = block, revision: ?u64 = 7 };
    for ([_]Case{
        .{ .body = try std.fmt.allocPrint(arena.allocator(), "{{\"window_id\":null,\"block_ids\":[\"{f}\",null],\"revision\":7}}", .{block}) },
        .{ .body = try std.fmt.allocPrint(arena.allocator(), "{{\"block_id\":\"{f}\"}}", .{block}), .revision = null },
        .{ .body = try std.fmt.allocPrint(arena.allocator(), "{{\"initial_windows\":[{{\"block_ids\":[\"{f}\"],\"revision\":7}}]}}", .{block}) },
        .{ .body = "{\"block_ids\":null,\"initial_windows\":[],\"revision\":7}", .block = null },
    }) |case| {
        const made = (try api.parse(Answer, arena.allocator(), case.body)).made();
        try testing.expectEqual(case.block, made.block);
        try testing.expectEqual(case.revision, made.revision);
    }
}

test "what is typed ahead goes in order, a press's repeats and release after it and those of a press made before not at all; a paste keeps its turn until it is read; a key still held is let go once its pane shows; what is dropped rings once, unless only a modifier was typed, and its keys' releases go nowhere" {
    const Sent = struct {
        arena: std.heap.ArenaAllocator,
        log: std.ArrayList(u8) = .empty,
        pastes: usize = 0,
        bells: usize = 0,

        pub fn sendKey(self: *@This(), _: store.Target, event: keys.KeyEvent, forward: ?press.Forward) void {
            const a = self.arena.allocator();
            if (forward) |f| for (f.prefix) |name| self.log.print(a, "{s} ", .{name}) catch unreachable;
            self.log.print(a, "{t} {s} {s}\n", .{ event.action, event.key, event.text }) catch unreachable;
        }

        pub fn pasteTo(self: *@This(), _: store.Target) void {
            self.pastes += 1;
        }

        pub fn typedLost(self: *@This()) void {
            self.bells += 1;
        }

        fn since(self: *@This(), expected: []const u8) !void {
            try testing.expectEqualStrings(expected, self.log.items);
            self.log.clearRetainingCapacity();
        }
    };
    var ahead: Typeahead = .init(testing.allocator);
    defer ahead.deinit();
    var sent: Sent = .{ .arena = .init(testing.allocator) };
    defer sent.arena.deinit();
    const to: store.Target = .{ .host = @fromBackingInt(@intCast(1)), .session = api.testId(api.SessionId, 1), .block = api.testId(api.BlockId, 2) };
    var name = "key_a".*;
    var chord = "ctrl+b".*;
    try testing.expect(!try ahead.takesKey(false, .{ .key = "key_a", .text = "a" }, null));
    try testing.expect(!try ahead.takesKey(true, .{ .key = "key_a", .action = .repeat }, null));
    try testing.expect(!try ahead.takesKey(true, .{ .key = "key_a", .action = .release }, null));
    try testing.expect(!ahead.waits());
    try testing.expect(try ahead.takesKey(true, .{ .key = &name, .text = "a" }, .{ .lua = false, .prefix = &.{&chord} }));
    @memset(&name, 'x');
    @memset(&chord, 'x');
    try testing.expect(try ahead.takesKey(false, .{ .key = "key_a", .action = .repeat, .text = "a" }, null));
    try ahead.takesPaste();
    try testing.expect(try ahead.takesKey(false, .{ .key = "key_a", .action = .release }, null));
    try testing.expect(try ahead.takesKey(true, .{ .key = "key_b", .text = "b" }, null));
    ahead.send(to, &sent);
    try sent.since("ctrl+b press key_a a\nrepeat key_a a\n");
    try testing.expectEqual(@as(usize, 1), sent.pastes);
    ahead.send(to, &sent);
    try sent.since("");
    ahead.reading = false;
    ahead.send(to, &sent);
    try sent.since("release key_a \npress key_b b\n");
    try testing.expect(!ahead.waits());
    ahead.land(to, &sent);
    try sent.since("release key_b \n");
    ahead.end(&sent);
    try testing.expectEqual(@as(usize, 0), sent.bells);

    try testing.expect(try ahead.takesKey(true, .{ .key = "shift_left" }, null));
    ahead.end(&sent);
    try testing.expectEqual(@as(usize, 0), sent.bells);
    try testing.expect(try ahead.takesKey(true, .{ .key = "key_c", .text = "c" }, null));
    ahead.end(&sent);
    try testing.expectEqual(@as(usize, 1), sent.bells);
    try testing.expect(try ahead.takesKey(false, .{ .key = "key_c", .action = .release }, null));
    ahead.end(&sent);
    try testing.expectEqual(@as(usize, 1), sent.bells);
    try ahead.takesPaste();
    ahead.send(to, &sent);
    ahead.end(&sent);
    try testing.expectEqual(@as(usize, 2), sent.bells);
    try testing.expect(!ahead.waits());
    try sent.since("");
}
