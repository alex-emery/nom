//! What a new terminal is asked for: the folder it starts in, from its source pane or the default folder, the startup command on this computer, and a startup command shown back as a person would type it.
const std = @import("std");
const api = @import("../rex/api.zig");
const os = @import("../os.zig");
const config = @import("config.zig");
const store = @import("store.zig");
const insert_path = @import("insert_path.zig");

pub const folder_missing = "Folder not found.";
pub const command_unreadable = "Check the quotes and backslashes.";

const Exit = struct { quick_exit_threshold_ms: u32 = 5000 };

const Options = struct { cwd: ?[]const u8 = null, command: ?[]const [:0]const u8 = null, exit: ?Exit = null };

pub const Shell = struct { block: struct { flavor: []const u8 = api.shell_flavor, options: ?Options = null } };

pub fn shell(h: *const store.Host, opts: config.TerminalOptions, dir: []const u8) Shell {
    return asked(dir, if (h.isThisComputer()) opts.startup_command else null);
}

pub fn placeholder(dir: []const u8) Shell {
    return asked(dir, null);
}

fn asked(dir: []const u8, command: ?[]const [:0]const u8) Shell {
    if (dir.len == 0 and command == null) return .{ .block = .{} };
    return .{ .block = .{ .options = .{
        .cwd = if (dir.len > 0) dir else null,
        .command = command,
        .exit = if (command != null) .{} else null,
    } } };
}

pub fn defaultFolder(a: std.mem.Allocator, setting: []const u8) ![]const u8 {
    const path = try os.expandHome(a, setting);
    return if (std.fs.path.isAbsolute(path)) path else "";
}

pub fn startDir(f: ?*const store.Facts) []const u8 {
    const held = f orelse return "";
    if (held.cwd.len > 0) return held.cwd;
    if (!std.mem.startsWith(u8, held.pwd, "file://")) return held.pwd;
    const rest = held.pwd["file://".len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return "";
    return if (slash == 0 or std.mem.eql(u8, rest[0..slash], "localhost")) rest[slash..] else "";
}

pub fn commandText(a: std.mem.Allocator, command: []const [:0]const u8) ![:0]u8 {
    const words = try a.alloc([]const u8, command.len);
    for (command, words) |argument, *word| word.* = try insert_path.quote(a, argument);
    return std.mem.joinZ(a, " ", words);
}

const testing = std.testing;
const test_store = @import("test_store.zig");

fn expectAsked(want: []const u8, got: Shell) !void {
    const text = try api.payload(testing.allocator, got);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(want, text);
}

test "a new terminal is asked for its folder and, only on this computer, for the startup command, whose pane rex keeps when it fails within 5 s and closes when it ends with status 0, never for a placeholder; the default folder is under this computer's home for ~/ and dropped when relative; and a command is shown back quoted" {
    var held = store.Store.init(testing.allocator, .{ .func = @import("../rex/test_data.zig").noWake });
    defer held.deinit();
    const own = try held.addHost("studio", "", &test_store.nowhere, .{});
    const listed = try held.addHost("laptop", "two", &test_store.nowhere, .{});
    const dialled = try held.addHost("remote", "", &.{.{ .tcp = .{ .host = "127.0.0.1", .port = 1, .tls = false } }}, .{});
    const set: config.TerminalOptions = .{ .startup_command = &.{ "fish", "-C", "echo hello" } };
    const bare = "{\"block\":{\"flavor\":\"com.superlogical.terminal.shell\"}}";
    const in_dir = "{\"block\":{\"flavor\":\"com.superlogical.terminal.shell\",\"options\":{\"cwd\":\"/srv\"}}}";
    const run = "\"command\":[\"fish\",\"-C\",\"echo hello\"],\"exit\":{\"quick_exit_threshold_ms\":5000}}}}";
    try expectAsked("{\"block\":{\"flavor\":\"com.superlogical.terminal.shell\",\"options\":{\"cwd\":\"/srv\"," ++ run, shell(own, set, "/srv"));
    try expectAsked("{\"block\":{\"flavor\":\"com.superlogical.terminal.shell\",\"options\":{" ++ run, shell(own, set, ""));
    try expectAsked(in_dir, shell(listed, set, "/srv"));
    try expectAsked(in_dir, shell(dialled, set, "/srv"));
    try expectAsked(in_dir, shell(own, .{}, "/srv"));
    try expectAsked(bare, shell(own, .{}, ""));
    try expectAsked(in_dir, placeholder("/srv"));

    const home = os.getenv("HOME") orelse return error.TestNoHome;
    const kept = try testing.allocator.dupeSentinel(u8, std.mem.span(home), 0);
    defer testing.allocator.free(kept);
    defer _ = os.c.setenv("HOME", kept, 1);
    try testing.expectEqual(@as(c_int, 0), os.c.setenv("HOME", "/nom-test/home", 1));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("", try defaultFolder(a, "~"));
    try testing.expectEqualStrings("/nom-test/home/atlas", try defaultFolder(a, "~/atlas"));
    try testing.expectEqualStrings("/srv", try defaultFolder(a, "/srv"));
    try testing.expectEqualStrings("", try defaultFolder(a, "atlas"));
    try testing.expectEqualStrings("", try defaultFolder(a, "~atlas/src"));

    try testing.expectEqualStrings("fish -C 'echo hello'", try commandText(a, set.startup_command.?));
    try testing.expectEqualStrings("'a'\\''b' ''", try commandText(a, &.{ "a'b", "" }));

    var f: store.Facts = .{};
    f.cwd = @constCast("/home/a/src");
    f.pwd = @constCast("file://box/srv/www");
    try testing.expectEqualStrings("/home/a/src", startDir(&f));
    f.cwd = @constCast("");
    try testing.expectEqualStrings("", startDir(&f));
    f.pwd = @constCast("file:///srv/www");
    try testing.expectEqualStrings("/srv/www", startDir(&f));
    f.pwd = @constCast("file://localhost/srv");
    try testing.expectEqualStrings("/srv", startDir(&f));
    try testing.expectEqualStrings("", startDir(null));
}
