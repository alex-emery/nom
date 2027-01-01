//! The hover card's content: a tab's or a pane's title, and each pane and child record with its directory, status and program status message.
const std = @import("std");
const api = @import("../rex/api.zig");
const store = @import("store.zig");
const status = @import("status.zig");
const title = @import("title.zig");
const config = @import("config.zig");
const hosts = @import("hosts.zig");

pub const Card = struct {
    /// The tab's title, its two parts on one line.
    title: []const u8,
    /// "<session> on <host>", only on a card from an Activity row.
    place: []const u8 = "",
    title_whole: bool = false,
    lines: []const Line,
};

pub const Line = struct {
    /// 0 a pane, 1 a child record under the pane above.
    depth: u1 = 0,
    icon: [:0]const u8,
    name: []const u8,
    /// A pane's directory; a child record has none.
    dir: []const u8 = "",
    msg: []const u8 = "",
    state: State = .none,
    /// On a pane: its child records left out past `max_children`, drawn as
    /// "+N more" after its last child.
    more: usize = 0,
};

pub const State = union(enum) { none, working, progress: u7, blocked, failed, done };

pub const max_children = 6;

/// The card for tab `w` of session `s` on `h`: its panes in layer order,
/// tiled first, each with its child records (ids other than the root's)
/// under it. Every program text passes through status.plain.
pub fn build(arena: std.mem.Allocator, h: *const store.Host, s: api.SessionId, w: *const api.Window, cfg: *const config.Config, now_ms: i64, from_activity: bool) !Card {
    var lines: std.ArrayList(Line) = .empty;
    for (w.layerList()) |l| for (l.blockList()) |*b| try addPane(arena, h, &lines, b, cfg, now_ms);
    const focused = if (w.focused_block_id) |b| h.factsOf(b) else null;
    var tab: title.Buf = undefined;
    return .{
        .title = try status.plainIn(arena, title.tab(w, focused, cfg.titles.prefer_generated, &tab)),
        .place = if (from_activity) try placeOf(arena, h, s) else "",
        .lines = lines.items,
    };
}

pub fn buildPane(arena: std.mem.Allocator, h: *const store.Host, b: *const api.Block, cfg: *const config.Config, now_ms: i64) !Card {
    var lines: std.ArrayList(Line) = .empty;
    try addPane(arena, h, &lines, b, cfg, now_ms);
    var name: title.Buf = undefined;
    var dir: title.Buf = undefined;
    var joined: title.Buf = undefined;
    const parts = title.pane(b, if (b.block_id) |id| h.factsOf(id) else null, cfg.titles.prefer_generated, &name, &dir);
    return .{ .title = try status.plainIn(arena, title.line(parts, &joined)), .title_whole = true, .lines = lines.items };
}

fn addPane(arena: std.mem.Allocator, h: *const store.Host, lines: *std.ArrayList(Line), b: *const api.Block, cfg: *const config.Config, now_ms: i64) !void {
    const f = if (b.block_id) |id| h.factsOf(id) else null;
    var name: title.Buf = undefined;
    var dir: title.Buf = undefined;
    const pane = lines.items.len;
    try lines.append(arena, .{
        .icon = title.paneIcon(f),
        .name = try status.plainIn(arena, title.pane(b, f, cfg.titles.prefer_generated, &name, &dir).name),
        .dir = if (f) |held| try status.plainIn(arena, title.directory(held, &dir)) else "",
        .state = stateOf(status.summary(f), if (f) |held| status.progress(held) else null),
    });
    const held = f orelse return;
    const speaks = status.spoken(held, now_ms);
    var children: usize = 0;
    for (held.status.items) |*r| {
        if (r.id.len == 0) {
            lines.items[pane].msg = try status.plainIn(arena, r.msg);
            continue;
        }
        children += 1;
        if (children > max_children and r != speaks) {
            lines.items[pane].more += 1;
            continue;
        }
        try lines.append(arena, .{
            .depth = 1,
            .icon = title.icon(&.{ r.effective_app, r.app }),
            .name = try status.plainIn(arena, if (r.title.len > 0) r.title else r.id),
            .msg = if (r.state == .blocked or r.state == .@"error") try status.plainIn(arena, r.msg) else "",
            .state = stateOf(r.state, r.progress),
        });
    }
}

fn stateOf(summary: store.Facts.State, progress: ?u7) State {
    return switch (summary) {
        .working => if (progress) |p| .{ .progress = p } else .working,
        .blocked => .blocked,
        .@"error" => .failed,
        .done => .done,
        .idle => .none,
    };
}

/// "<session> on <host>"; the own host reads "This Computer".
fn placeOf(arena: std.mem.Allocator, h: *const store.Host, s: api.SessionId) ![]const u8 {
    const session = if (h.session(s)) |held| held.label else "";
    const host = hosts.shownName(h);
    var buf: title.Buf = undefined;
    return status.plainIn(arena, std.fmt.bufPrint(&buf, "{s} on {s}", .{ session, host }) catch session);
}

const testing = std.testing;
const fixture = @import("fixture.zig");

test "a card lists the tab's panes in layer order with their directory and status, each pane's child records under it up to six and the one that speaks for the pane, with a blocked or failed one's message, and its place only from Activity; a pane's own card is headed by its name and directory and lists it alone with its records" {
    var fx: fixture.Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const h = try fx.host("box", .up);
    var tasks: [8]fixture.Child = undefined;
    var names: [8][8]u8 = undefined;
    for (&tasks, &names, 0..) |*t, *n, i| t.* = .{ .id = try std.fmt.bufPrint(n, "task/{d}", .{i + 1}), .state = .working, .title = if (i == 0) "lint\u{202e} all" else "" };
    tasks[0].msg = "Linting";
    tasks[1] = .{ .id = "task/2", .state = .blocked, .msg = " Overwrite\n\u{202e}notes? " };
    tasks[2] = .{ .id = "task/3", .state = .working, .progress = 70, .app = "cargo" };
    tasks[3] = .{ .id = "task/4", .state = .@"error", .msg = "3 tests failed" };
    tasks[4] = .{ .id = "task/5", .state = .done, .msg = "Linted" };
    const s = try fx.session(h, 1, "work", &.{
        .{ .n = 1, .title = "agents", .process = "node", .cwd = "/home/a/src", .state = .working, .app = "claude", .msg = "Fixing\n the \u{202e}lint", .children = &tasks, .more_blocks = &.{
            .{ .n = 2, .process = "zsh", .cwd = "/home/a", .state = .@"error" },
            .{ .n = 3, .process = "cargo", .cwd = "/srv", .state = .working, .progress = 40 },
            .{ .n = 4, .process = "vim", .cwd = "/home/a/notes" },
            .{ .n = 5, .block_label = "deploy", .cwd = "/home/a/ops", .state = .blocked, .progress = 70 },
            .{ .n = 6, .process = "make", .state = .done, .msg = "Built 3 targets" },
        } },
        .{ .n = 7, .process = "zsh", .cwd = "/home/a", .children = tasks[0..6] },
    });
    const v = h.view(s).?;
    const a = fx.arena.allocator();

    const now_ms = 2 * std.time.ms_per_min;
    const k = try build(a, h, s, v.window(api.testId(api.WindowId, 1)).?, &fx.cfg, now_ms, false);
    try testing.expectEqualStrings("agents", k.title);
    try testing.expectEqualStrings("", k.place);
    const claude = fixture.claude_icon;
    const terminal = fixture.shell_icon;
    const rust_icon = fixture.rust_icon;
    const want = [_]Line{
        // The record's effective_app names the icon over the process; the
        // pane's state is its most severe record's, a child's included.
        .{ .icon = claude, .name = "agents", .dir = "~/src", .msg = "Fixing the lint", .state = .blocked, .more = 2 },
        // A child record's title, plain, else its id; six of the eight.
        .{ .depth = 1, .icon = claude, .name = "lint all", .state = .working },
        .{ .depth = 1, .icon = claude, .name = "task/2", .msg = "Overwrite notes?", .state = .blocked },
        .{ .depth = 1, .icon = rust_icon, .name = "task/3", .state = .{ .progress = 70 } },
        .{ .depth = 1, .icon = claude, .name = "task/4", .msg = "3 tests failed", .state = .failed },
        .{ .depth = 1, .icon = claude, .name = "task/5", .state = .done },
        .{ .depth = 1, .icon = claude, .name = "task/6", .state = .working },
        .{ .icon = terminal, .name = "zsh", .dir = "~", .state = .failed },
        .{ .icon = rust_icon, .name = "cargo", .dir = "/srv", .state = .{ .progress = 40 } },
        .{ .icon = "nom-program-vim-symbolic", .name = "vim", .dir = "~/notes" },
        // A blocked pane's progress shows no pie: the pill says it.
        .{ .icon = terminal, .name = "deploy", .dir = "~/ops", .state = .blocked },
        .{ .icon = fixture.build_icon, .name = "make", .msg = "Built 3 targets", .state = .done },
    };
    try testing.expectEqual(want.len, k.lines.len);
    for (want, k.lines) |w, got| try fixture.expectLine(w, got);

    // Exactly six child records: all shown, none more.
    const six = try build(a, h, s, v.window(api.testId(api.WindowId, 7)).?, &fx.cfg, now_ms, false);
    try testing.expectEqual(@as(usize, 7), six.lines.len);
    try testing.expectEqual(@as(usize, 0), six.lines[0].more);

    // From an Activity row the card says where the tab is.
    const from = try build(a, h, s, v.window(api.testId(api.WindowId, 7)).?, &fx.cfg, now_ms, true);
    try testing.expectEqualStrings("work on This Computer", from.place);
    try testing.expectEqualStrings("zsh ~", from.title);
    try testing.expect(!from.title_whole);

    const w = v.window(api.testId(api.WindowId, 1)).?;
    const third = try buildPane(a, h, w.block(api.testId(api.BlockId, 3)).?, &fx.cfg, now_ms);
    try testing.expectEqualStrings("cargo /srv", third.title);
    try testing.expect(third.title_whole);
    try testing.expectEqual(@as(usize, 1), third.lines.len);
    const first = try buildPane(a, h, w.block(api.testId(api.BlockId, 1)).?, &fx.cfg, now_ms);
    try testing.expectEqual(@as(usize, 7), first.lines.len);

    const eighth = &h.facts.getPtr(api.testId(api.BlockId, 1)).?.status.items[8];
    eighth.state = .blocked;
    eighth.msg = @constCast("Which files?");
    eighth.updated_ms = 1;
    const spoken = try build(a, h, s, v.window(api.testId(api.WindowId, 1)).?, &fx.cfg, now_ms, false);
    try testing.expectEqual(@as(usize, 1), spoken.lines[0].more);
    try fixture.expectLine(.{ .depth = 1, .icon = claude, .name = "task/8", .msg = "Which files?", .state = .blocked }, spoken.lines[7]);
}
