//! The files uploaded to each pane, for the Uploads popover: the ended batches kept until Clear, how far Clear reached into a running one, and the rows drawn from these and the running batches.
const std = @import("std");
const api = @import("../rex/api.zig");
const upload = @import("../rex/upload.zig");
const store = @import("store.zig");

pub const Pane = struct {
    host: store.HostHandle,
    block: api.BlockId,
};

pub const Running = struct {
    serial: u64,
    pane: Pane,
    files: []const upload.File,
    progress: upload.Progress,
};

pub const Ending = union(enum) { landed, cancelled, failed: []const u8 };

pub const State = union(enum) {
    uploading: u7,
    uploaded,
    failed: []const u8,

    pub fn words(self: State) []const u8 {
        return switch (self) {
            .uploading => "Uploading",
            .uploaded => "Uploaded",
            .failed => |why| why,
        };
    }
};

pub const Row = struct {
    serial: u64,
    index: usize,
    name: []const u8,
    state: State,

    pub fn icon(self: Row) [:0]const u8 {
        const extension = std.fs.path.extension(self.name);
        for (image_extensions) |held| if (std.ascii.eqlIgnoreCase(extension, held)) return "image-x-generic-symbolic";
        return "text-x-generic-symbolic";
    }
};

const image_extensions = [_][]const u8{ ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".svg", ".tif", ".tiff", ".heic", ".heif", ".avif", ".ico" };

const unsent = "Couldn't upload";

const Ended = struct {
    arena: std.heap.ArenaAllocator,
    pane: Pane,
    serial: u64,
    first: usize,
    names: []const []const u8,
    landed: usize,
    why: []const u8,
};

pub const List = struct {
    ended: std.ArrayList(Ended) = .empty,
    cleared: std.AutoHashMapUnmanaged(u64, usize) = .empty,

    pub fn deinit(self: *List, a: std.mem.Allocator) void {
        for (self.ended.items) |*batch| batch.arena.deinit();
        self.ended.deinit(a);
        self.cleared.deinit(a);
    }

    pub fn end(self: *List, a: std.mem.Allocator, run: Running, how: Ending) !void {
        const first = if (self.cleared.fetchRemove(run.serial)) |held| held.value else 0;
        if (how == .cancelled or first >= run.files.len) return;
        var arena: std.heap.ArenaAllocator = .init(a);
        errdefer arena.deinit();
        const names = try arena.allocator().alloc([]const u8, run.files.len - first);
        for (names, run.files[first..]) |*name, file| name.* = try arena.allocator().dupe(u8, file.name);
        const why = try arena.allocator().dupe(u8, if (how == .failed) how.failed else "");
        try self.ended.append(a, .{ .arena = arena, .pane = run.pane, .serial = run.serial, .first = first, .names = names, .landed = if (how == .landed) run.files.len else run.progress.done, .why = why });
    }

    pub fn clear(self: *List, a: std.mem.Allocator, pane: Pane, running: []const Running) !void {
        for (running) |run| if (std.meta.eql(run.pane, pane)) try self.cleared.put(a, run.serial, run.progress.done);
        self.forget(pane);
    }

    fn forget(self: *List, pane: Pane) void {
        var i = self.ended.items.len;
        while (i > 0) {
            i -= 1;
            if (!std.meta.eql(self.ended.items[i].pane, pane)) continue;
            var gone = self.ended.orderedRemove(i);
            gone.arena.deinit();
        }
    }

    pub fn prune(self: *List, st: *const store.Store) void {
        var i = self.ended.items.len;
        while (i > 0) {
            i -= 1;
            const pane = self.ended.items[i].pane;
            const closed = if (st.host(pane.host)) |h| h.isUp() and h.synced and !h.awaits("session.view") and !h.awaits("session.list_blocks") and h.sessionOf(pane.block) == null else true;
            if (closed) self.forget(pane);
            i = @min(i, self.ended.items.len);
        }
    }

    pub fn rows(self: *const List, arena: std.mem.Allocator, pane: Pane, running: []const Running) ![]const Row {
        var out: std.ArrayList(Row) = .empty;
        for (self.ended.items) |batch| if (std.meta.eql(batch.pane, pane)) for (batch.names, batch.first..) |name, i| {
            try out.append(arena, .{ .serial = batch.serial, .index = i, .name = name, .state = if (i < batch.landed) .uploaded else .{ .failed = if (i == batch.landed) batch.why else unsent } });
        };
        for (running) |run| if (std.meta.eql(run.pane, pane)) for (run.files, 0..) |file, i| {
            if (i < (self.cleared.get(run.serial) orelse 0)) continue;
            try out.append(arena, .{ .serial = run.serial, .index = i, .name = file.name, .state = if (i < run.progress.done) .uploaded else .{ .uploading = if (i == run.progress.done) percent(run) else 0 } });
        };
        std.mem.sort(Row, out.items, {}, newerFirst);
        return out.items;
    }
};

pub fn clearable(rows: []const Row) bool {
    for (rows) |row| if (row.state != .uploading) return true;
    return false;
}

fn newerFirst(_: void, a: Row, b: Row) bool {
    return a.serial > b.serial;
}

fn percent(run: Running) u7 {
    const size = run.files[run.progress.done].size;
    if (size == 0) return 0;
    var before: u64 = 0;
    for (run.files[0..run.progress.done]) |file| before += file.size;
    return @intCast(@min(100, (run.progress.sent -| before) * 100 / size));
}

const testing = std.testing;
const fixture = @import("fixture.zig");

const here: Pane = .{ .host = @fromBackingInt(1), .block = api.testId(api.BlockId, 1) };
const there: Pane = .{ .host = @fromBackingInt(1), .block = api.testId(api.BlockId, 2) };
const three = [_]upload.File{ testFile("a.png", 100), testFile("b.txt", 200), testFile("c.svg", 50) };
const one = [_]upload.File{testFile("old.csv", 4)};

fn testFile(name: []const u8, size: u64) upload.File {
    return .{ .name = @constCast(name), .source = .{ .bytes = &.{} }, .size = size, .ref = &.{} };
}

fn landedOne(serial: u64, pane: Pane) Running {
    return .{ .serial = serial, .pane = pane, .files = &one, .progress = .{ .done = 1, .sent = 4 } };
}

const Rig = struct {
    list: List = .{},
    arena: std.heap.ArenaAllocator = .init(testing.allocator),

    fn deinit(self: *Rig) void {
        self.list.deinit(testing.allocator);
        self.arena.deinit();
    }

    fn rows(self: *Rig, pane: Pane, running: []const Running) ![]const Row {
        return self.list.rows(self.arena.allocator(), pane, running);
    }

    fn expectNames(rows_of: []const Row, names: []const []const u8) !void {
        try testing.expectEqual(names.len, rows_of.len);
        for (rows_of, names) |row, name| try testing.expectEqualStrings(name, row.name);
    }
};

test "the newest batch comes first and a batch keeps its files' order, each file Uploaded, at its own percent, or at 0% behind that one" {
    var rig: Rig = .{};
    defer rig.deinit();
    try rig.list.end(testing.allocator, landedOne(1, here), .landed);
    try rig.list.end(testing.allocator, landedOne(3, there), .landed);
    const running = [_]Running{.{ .serial = 2, .pane = here, .files = &three, .progress = .{ .done = 1, .sent = 150 } }};
    const rows = try rig.rows(here, &running);
    try Rig.expectNames(rows, &.{ "a.png", "b.txt", "c.svg", "old.csv" });
    try testing.expectEqual(State.uploaded, rows[0].state);
    try testing.expectEqual(State{ .uploading = 25 }, rows[1].state);
    try testing.expectEqual(State{ .uploading = 0 }, rows[2].state);
    try testing.expectEqual(State.uploaded, rows[3].state);
    try testing.expectEqualStrings("Uploading", rows[2].state.words());
}

test "a file of 0 bytes on its way is at 0%, and the file after it counts from its own first byte" {
    var rig: Rig = .{};
    defer rig.deinit();
    const files = [_]upload.File{ testFile("a", 10), testFile("empty", 0), testFile("b", 5) };
    var running = [_]Running{.{ .serial = 1, .pane = here, .files = &files, .progress = .{ .done = 1, .sent = 10 } }};
    try testing.expectEqual(State{ .uploading = 0 }, (try rig.rows(here, &running))[1].state);
    running[0].progress = .{ .done = 2, .sent = 12 };
    try testing.expectEqual(State{ .uploading = 40 }, (try rig.rows(here, &running))[2].state);
}

test "a failed batch says why on the file it failed on, Uploaded before it and Couldn't upload behind it; a cancelled batch leaves no row" {
    var rig: Rig = .{};
    defer rig.deinit();
    const running: Running = .{ .serial = 1, .pane = here, .files = &three, .progress = .{ .done = 1, .sent = 150 } };
    try rig.list.end(testing.allocator, running, .{ .failed = "It broke." });
    try rig.list.end(testing.allocator, .{ .serial = 2, .pane = here, .files = &one, .progress = .{} }, .cancelled);
    const rows = try rig.rows(here, &.{});
    try Rig.expectNames(rows, &.{ "a.png", "b.txt", "c.svg" });
    try testing.expectEqualStrings("Uploaded", rows[0].state.words());
    try testing.expectEqualStrings("It broke.", rows[1].state.words());
    try testing.expectEqualStrings("Couldn't upload", rows[2].state.words());
}

test "Clear takes a pane's ended batches and a running one's landed files, leaves the files uploading, and applies only while a row is finished or failed; a batch cleared whole leaves no row as it ends" {
    var rig: Rig = .{};
    defer rig.deinit();
    try rig.list.end(testing.allocator, landedOne(1, here), .landed);
    try rig.list.end(testing.allocator, landedOne(2, there), .landed);
    const running = [_]Running{.{ .serial = 3, .pane = here, .files = &three, .progress = .{ .done = 1, .sent = 150 } }};
    try testing.expect(clearable(try rig.rows(here, &running)));
    try rig.list.clear(testing.allocator, here, &running);
    const left = try rig.rows(here, &running);
    try Rig.expectNames(left, &.{ "b.txt", "c.svg" });
    try testing.expectEqual(@as(usize, 1), left[0].index);
    try testing.expect(!clearable(left));
    try Rig.expectNames(try rig.rows(there, &running), &.{"old.csv"});
    try rig.list.end(testing.allocator, running[0], .{ .failed = "It broke." });
    const ended = try rig.rows(here, &.{});
    try Rig.expectNames(ended, &.{ "b.txt", "c.svg" });
    try testing.expectEqualStrings("It broke.", ended[0].state.words());
    try rig.list.clear(testing.allocator, here, &.{landedOne(4, here)});
    try rig.list.end(testing.allocator, landedOne(4, here), .landed);
    try Rig.expectNames(try rig.rows(here, &.{}), &.{});
}

test "prune forgets the batches of a host that has left the store, and keeps those of a host not yet synced" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const held = try fx.host("box", .up);
    var rig: Rig = .{};
    defer rig.deinit();
    const kept: Pane = .{ .host = held.handle, .block = here.block };
    const left: Pane = .{ .host = fx.store.newHandle(), .block = here.block };
    try rig.list.end(testing.allocator, landedOne(1, kept), .landed);
    try rig.list.end(testing.allocator, landedOne(2, left), .landed);
    rig.list.prune(&fx.store);
    try Rig.expectNames(try rig.rows(left, &.{}), &.{});
    try Rig.expectNames(try rig.rows(kept, &.{}), &.{"old.csv"});
}

test "an image's row has the image icon and any other file's the document icon" {
    for ([_][]const u8{ "map.svg", "A.PNG", "shot.jpeg" }) |name| try testing.expectEqualStrings("image-x-generic-symbolic", (Row{ .serial = 1, .index = 0, .name = name, .state = .uploaded }).icon());
    for ([_][]const u8{ "notes.txt", "png", "tables.csv" }) |name| try testing.expectEqualStrings("text-x-generic-symbolic", (Row{ .serial = 1, .index = 0, .name = name, .state = .uploaded }).icon());
}
