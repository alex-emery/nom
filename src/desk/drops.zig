//! What files dropped or pasted on a pane do (a terminal's upload, a block's drop or nothing), the items a drop names, its size limit, and the files rex then asks to be sent; and what is dragged out of a pane, where it may land and whether the desktop may have it.
const std = @import("std");
const api = @import("../rex/api.zig");
const upload = @import("../rex/upload.zig");
const store_mod = @import("store.zig");

pub const Way = enum { upload, drop, none };

pub fn way(creator_name: []const u8, drop: ?[]const []const u8) Way {
    if (std.mem.eql(u8, creator_name, api.terminal_creator)) return .upload;
    return if (listsFiles(drop)) .drop else .none;
}

fn listsFiles(drop: ?[]const []const u8) bool {
    for (drop orelse &.{}) |kind| if (std.meta.stringToEnum(store_mod.Item.Kind, kind) != null) return true;
    return false;
}

pub fn wayOf(h: *const store_mod.Host, session: api.SessionId, block: api.BlockId) Way {
    const held = h.heldBlock(session, block) orelse return .upload;
    if (held.availability != null) return .none;
    return way(held.creator_name, held.drop);
}

pub fn takes(h: *const store_mod.Host, session: api.SessionId, block: api.BlockId) bool {
    return h.isUp() and wayOf(h, session, block) != .none;
}

pub const Args = struct { items: []const store_mod.Item };

pub const max_args_bytes = (1 << 20) - 1024;

pub fn args(arena: std.mem.Allocator, files: []const upload.File, local: bool) !?Args {
    const items = try arena.alloc(store_mod.Item, files.len);
    for (files, items) |f, *item| item.* = switch (f.source) {
        .path => |path| .{ .kind = if (f.folder) .directory else .file, .name = f.name, .size = if (f.folder) null else f.size, .path = if (local) path else null },
        .bytes => .{ .kind = .file, .name = f.name, .mime = "image/png", .size = f.size },
    };
    return fitting(arena, items);
}

pub fn fitting(arena: std.mem.Allocator, items: []const store_mod.Item) !?Args {
    const out: Args = .{ .items = items };
    const text = try api.payload(arena, out);
    return if (text.len > max_args_bytes) null else out;
}

pub const Lifted = struct {
    host: store_mod.HostHandle,
    host_id: []const u8,
    block: api.BlockId,
    items: []const store_mod.Item,

    pub fn caption(self: Lifted, buf: []u8) []const u8 {
        if (self.items.len == 1) return self.items[0].called();
        return std.fmt.bufPrint(buf, "{d} items", .{self.items.len}) catch unreachable;
    }

    pub fn landsOn(self: Lifted, h: *const store_mod.Host, session: api.SessionId, block: api.BlockId) bool {
        const held = h.heldBlock(session, block) orelse return false;
        return h.handle == self.host and h.isUp() and held.availability == null and !block.eql(self.block) and self.host_id.len > 0 and std.mem.eql(u8, held.host_id, self.host_id) and listsFiles(held.drop);
    }

    pub fn leavesNom(self: Lifted, from: *const store_mod.Host) bool {
        if (from.dialTry() != .unix or self.host_id.len == 0 or !std.mem.eql(u8, self.host_id, from.host_id)) return false;
        for (self.items) |item| if (!std.fs.path.isAbsolute(item.path.?) or std.mem.indexOfScalar(u8, item.path.?, 0) != null) return false;
        return true;
    }
};

pub fn lifted(arena: std.mem.Allocator, from: *const store_mod.Host, session: api.SessionId, block: api.BlockId, answer: []const u8) !?Lifted {
    const held = from.heldBlock(session, block) orelse return null;
    const Found = struct { kind: []const u8 = "", name: ?[]const u8 = null, mime: ?[]const u8 = null, size: ?u64 = null, path: ?[]const u8 = null };
    const found = (try api.parse(struct { items: ?[]const Found = null }, arena, answer)).items orelse return null;
    if (found.len == 0) return null;
    const items = try arena.alloc(store_mod.Item, found.len);
    for (found, items) |f, *item| item.* = .{
        .kind = std.meta.stringToEnum(store_mod.Item.Kind, f.kind) orelse return null,
        .name = f.name,
        .mime = f.mime,
        .size = f.size,
        .path = f.path orelse return null,
    };
    return .{ .host = from.handle, .host_id = held.host_id, .block = block, .items = items };
}

pub const Answer = struct {
    send: ?[]const Send = null,

    pub fn asks(self: Answer) bool {
        return if (self.send) |send| send.len > 0 else false;
    }
};
pub const Send = struct { item: usize, ref: []const u8 };

pub fn asked(a: std.mem.Allocator, files: []upload.File, answer: Answer) ![]upload.File {
    const send = answer.send orelse &.{};
    const used = try a.alloc(bool, files.len);
    defer a.free(used);
    @memset(used, false);
    const refs = try a.alloc([]u8, send.len);
    defer a.free(refs);
    var named: usize = 0;
    errdefer for (refs[0..named]) |ref| a.free(ref);
    for (send) |s| {
        if (s.item >= files.len or used[s.item]) return error.BadSend;
        used[s.item] = true;
        refs[named] = try a.dupe(u8, s.ref);
        named += 1;
    }
    const out = try a.alloc(upload.File, send.len);
    for (send, refs, out) |s, ref, *file| {
        file.* = files[s.item];
        a.free(file.ref);
        file.ref = ref;
    }
    for (files, used) |*file, kept| if (!kept) file.deinit(a);
    a.free(files);
    return out;
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "a terminal uploads whatever drop it lists, and another block takes files only when it lists files or folders" {
    const kinds = [_][]const u8{ "file", "directory" };
    try testing.expectEqual(Way.upload, way(api.terminal_creator, &kinds));
    try testing.expectEqual(Way.upload, way(api.terminal_creator, null));
    try testing.expectEqual(Way.drop, way("com.superlogical.fs", &kinds));
    try testing.expectEqual(Way.none, way("com.superlogical.fs", null));
    try testing.expectEqual(Way.drop, way("example.unpacker", &.{ "text/plain", "directory" }));
    try testing.expectEqual(Way.none, way("example.clock", &.{}));
    try testing.expectEqual(Way.none, way("example.notes", &.{ "data", "text/plain" }));
}

test "a pane takes files only while its host is up and its plugin runs, not while it is only starting" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const up = try fx.host("studio", .up);
    const browser: fixture.TabSpec = .{ .n = 3, .creator = "com.superlogical.fs.browser", .drop = &.{ "file", "directory" } };
    var crashed = browser;
    crashed.n = 4;
    crashed.availability = .{ .reason = "plugin_crashed" };
    var starting = browser;
    starting.n = 5;
    starting.availability = .{ .reason = "plugin_starting" };
    const one = try fx.session(up, 1, "main", &.{ .{ .n = 1 }, browser, crashed, starting });
    try testing.expect(takes(up, one, api.testId(api.BlockId, 1)));
    try testing.expect(takes(up, one, api.testId(api.BlockId, 3)));
    try testing.expect(!takes(up, one, api.testId(api.BlockId, 4)));
    try testing.expect(!takes(up, one, api.testId(api.BlockId, 5)));
    const down = try fx.host("laptop", .connecting);
    const two = try fx.session(down, 2, "work", &.{.{ .n = 2 }});
    try testing.expect(!takes(down, two, api.testId(api.BlockId, 2)));
}

test "a row dragged out of a pane lands on another pane of its own machine that takes files, never on its own pane, another machine's, another host's that claims to be on that machine, one that takes none or one whose plugin or host is down" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const kinds = [_][]const u8{ "file", "directory" };
    const h = try fx.host("studio", .up);
    const s = try fx.session(h, 1, "main", &.{.{ .n = 1, .host_id = "a", .drop = &kinds, .more_blocks = &.{
        .{ .n = 2, .host_id = "a", .drop = &kinds },
        .{ .n = 3, .host_id = "b", .drop = &kinds },
        .{ .n = 4, .host_id = "a" },
        .{ .n = 5, .drop = &kinds },
        .{ .n = 7, .host_id = "a", .drop = &kinds, .availability = .{ .reason = "plugin_crashed" } },
    } }});
    const row: Lifted = .{ .host = h.handle, .host_id = "a", .block = api.testId(api.BlockId, 1), .items = &.{.{ .kind = .file, .path = "/a" }} };
    try testing.expect(row.landsOn(h, s, api.testId(api.BlockId, 2)));
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 1)));
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 3)));
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 4)));
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 6)));
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 7)));
    const claiming = try fx.host("laptop", .up);
    const shown = try fx.session(claiming, 2, "work", &.{.{ .n = 8, .host_id = "a", .drop = &kinds }});
    try testing.expect(!row.landsOn(claiming, shown, api.testId(api.BlockId, 8)));
    const unnamed: Lifted = .{ .host = h.handle, .host_id = "", .block = api.testId(api.BlockId, 1), .items = row.items };
    try testing.expect(!unnamed.landsOn(h, s, api.testId(api.BlockId, 5)));
    h.conn = .connecting;
    try testing.expect(!row.landsOn(h, s, api.testId(api.BlockId, 2)));
}

test "rex's answer to a drag names what is dragged without its ref; nothing there, data and a row with no path drag nothing, and only absolute paths on a host dialled here over a socket leave nom, whatever machine another host's block claims" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const arena = fx.arena.allocator();
    const own = try fx.host("laptop", .up);
    own.host_id = try arena.dupe(u8, "here");
    const s = try fx.session(own, 1, "main", &.{ .{ .n = 1, .host_id = "here" }, .{ .n = 2, .host_id = "far" }, .{ .n = 3 } });
    const block = api.testId(api.BlockId, 1);
    const one = (try lifted(arena, own, s, block,
        \\{"items":[{"kind":"file","name":"report.pdf","mime":"application/pdf","size":7,"path":"/home/me/report.pdf","ref":"drag:private"}]}
    )).?;
    const text = try api.payload(arena, one);
    try testing.expect(std.mem.indexOf(u8, text, "private") == null);
    try testing.expectEqualDeep(one, try api.parse(Lifted, arena, text));
    try testing.expectEqualDeep(store_mod.Item{ .kind = .file, .name = "report.pdf", .mime = "application/pdf", .size = 7, .path = "/home/me/report.pdf" }, one.items[0]);
    const trip_and_notes =
        \\{"items":[{"kind":"directory","path":"/home/me/trip"},{"kind":"file","path":"/home/me/notes.md"}]}
    ;
    const two = (try lifted(arena, own, s, block, trip_and_notes)).?;
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("report.pdf", one.caption(&buf));
    try testing.expectEqualStrings("2 items", two.caption(&buf));
    try testing.expectEqualStrings("trip", (Lifted{ .host = own.handle, .host_id = "here", .block = block, .items = two.items[0..1] }).caption(&buf));
    for ([_][]const u8{
        "{}",
        \\{"items":[]}
        ,
        \\{"items":[{"kind":"data","data":"aGk=","path":"/a"}]}
        ,
        \\{"items":[{"kind":"file","name":"far.txt","ref":"drag:x"}]}
        ,
        \\{"items":[{"kind":"file","path":"/a"},{"kind":"file","name":"b"}]}
        ,
    }) |nothing| try testing.expect(try lifted(arena, own, s, block, nothing) == null);
    try testing.expect(two.leavesNom(own));
    for ([_]u48{ 2, 3 }) |elsewhere| try testing.expect(!(try lifted(arena, own, s, api.testId(api.BlockId, elsewhere), trip_and_notes)).?.leavesNom(own));
    const unnamed = (try lifted(arena, own, s, api.testId(api.BlockId, 3), trip_and_notes)).?;
    own.host_id = &.{};
    try testing.expect(!unnamed.leavesNom(own));
    own.host_id = try arena.dupe(u8, "here");
    const far = try fx.host("studio", .up);
    far.link.line.tries[0] = .{ .ssh = "ssh://studio" };
    const theirs = try fx.session(far, 2, "work", &.{.{ .n = 4, .host_id = "here" }});
    const claimed = (try lifted(arena, far, theirs, api.testId(api.BlockId, 4), trip_and_notes)).?;
    for ([_][]const u8{ "far", "here" }) |reported| {
        far.host_id = try arena.dupe(u8, reported);
        try testing.expect(!claimed.leavesNom(far));
    }
    for ([_][]const u8{ "notes.md", "", "/etc/passwd\x00.txt" }) |path| {
        try testing.expect(!(Lifted{ .host = own.handle, .host_id = "here", .block = block, .items = &.{ two.items[0], .{ .kind = .file, .path = path } } }).leavesNom(own));
    }
}

test "a drop names each file and folder, with its path only on this computer and a pasted image as a file; too many to send is null" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var name = "movie.mkv".*;
    var path = "/home/me/movie.mkv".*;
    var trip = "trip".*;
    var trip_path = "/home/me/trip".*;
    var png = "png".*;
    const files = [_]upload.File{
        .{ .name = &name, .source = .{ .path = &path }, .size = 7, .ref = &.{} },
        .{ .name = &trip, .source = .{ .path = &trip_path }, .size = 0, .folder = true, .ref = &.{} },
        .{ .name = &name, .source = .{ .bytes = &png }, .size = 3, .ref = &.{} },
    };
    const here = try api.payload(arena, (try args(arena, &files, true)).?);
    try testing.expectEqualStrings(
        \\{"items":[{"kind":"file","name":"movie.mkv","size":7,"path":"/home/me/movie.mkv"},{"kind":"directory","name":"trip","path":"/home/me/trip"},{"kind":"file","name":"movie.mkv","mime":"image/png","size":3}]}
    , here);
    const there = try api.payload(arena, (try args(arena, &files, false)).?);
    try testing.expect(std.mem.indexOf(u8, there, "path") == null);
    const many = try arena.alloc(upload.File, 20_000);
    @memset(many, files[0]);
    try testing.expect(try args(arena, many, true) == null);
}

test "the files rex asks for go in its order under its refs; the others are dropped, and a send of no such item is refused" {
    const a = testing.allocator;
    const files = try a.alloc(upload.File, 3);
    for (files, [_][]const u8{ "one", "two", "three" }) |*file, name| file.* = try upload.File.fromBytes(a, name, try a.dupe(u8, name));
    for ([_][]const Send{ &.{.{ .item = 3, .ref = "drop:x" }}, &.{ .{ .item = 1, .ref = "drop:x" }, .{ .item = 1, .ref = "drop:y" } } }) |send| {
        try testing.expectError(error.BadSend, asked(a, files, .{ .send = send }));
    }
    const out = try asked(a, files, .{ .send = &.{ .{ .item = 2, .ref = "drop:C" }, .{ .item = 0, .ref = "drop:A" } } });
    defer upload.freeFiles(a, out);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqualStrings("three", out[0].name);
    try testing.expectEqualStrings("drop:C", out[0].ref);
    try testing.expectEqualStrings("one", out[1].name);
    try testing.expectEqualStrings("drop:A", out[1].ref);
}
