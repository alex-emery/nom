//! Toasts: a queue of in-app notices with kinds, buttons and lifetimes, the newest three shown at the Notification Position.
//! Building block: Toasts.
const std = @import("std");

/// The owner's identity for a notice. Showing a toast with a key already
/// shown replaces it in place. Each domain adds its own keys.
pub const Key = union(enum) {
    /// "Open link in Terminal?" for the link the owner numbered.
    link_ask: u64,
    /// A link that wasn't opened, and why.
    link_failed,
    /// init.lua's problems.
    config_problems,
    /// config.toml's problems, beside init.lua's.
    config_problems_nom,
    /// shortcuts.json's problem, beside init.lua's.
    shortcuts_problems,
    /// What Reload Config did.
    config_reload,
    /// What Copy Config File Path did.
    config_path,
    /// A setting that couldn't be written to config.toml.
    config_save,
    /// What Copy Shortcuts as Lua and Reset All Shortcuts did.
    shortcuts_done,
    /// What Copy Version Info and Copy Debug Info did.
    about_copied,
    /// A rex skill call that Settings › Integrations made and that failed.
    integration,
    /// What Import Theme File did.
    theme_import,
    audio: struct { host: @import("store.zig").HostHandle, flavor: @import("../rex/audio.zig").Flavor },
    /// A failed server action, numbered by its owner.
    action_failed: u64,
    /// A failed call made for the person's act, one toast per act.
    call_failed: @import("failure.zig").Act,
    undo_end,
    preview_nothing,
    host_unreachable: @import("store.zig").HostHandle,
    host_waiting: @import("store.zig").HostHandle,
    /// A forward this run's child runs, by its pid: Forwarding, with Copy
    /// Link and Close Forward.
    forward: i32,
    /// A forward that didn't start, by its child's pid, or 0 for one that
    /// never had a child.
    forward_failed: i32,
    /// A download, numbered by its owner: Downloading with Cancel, then
    /// Downloaded with Show in Folder.
    download: u64,
    download_failed: u64,
    /// An upload batch, numbered by its owner: Uploading with Cancel while
    /// it runs, and Couldn't upload when it fails or a drop is refused.
    upload: u64,
    upload_failed: u64,
    /// Copy Block ID's "Copied block ID".
    block_id_copied,
    /// The warning that the server stops on its own, once per process.
    exits_empty,
    update,
    evened,

    /// An ask waits for its answer, so it stays until closed or answered.
    pub fn asks(self: Key) bool {
        return self == .link_ask;
    }

    pub fn eql(self: Key, other: Key) bool {
        return std.meta.eql(self, other);
    }
};

pub const Kind = enum { info, warning, @"error" };
pub const Icon = enum { none, info, warning, @"error", link, spinner, key, split };
pub const Button = struct { label: []const u8, id: u32 };

pub const Toast = struct {
    key: Key,
    kind: Kind = .info,
    icon: Icon = .none,
    title: []const u8,
    body: []const u8 = "",
    keeps_end: bool = false,
    two_lines: bool = false,
    buttons: [2]?Button = .{ null, null },
    /// When it goes by itself; null stays until closed or answered.
    expires_ms: ?u64 = null,
    stays: bool = false,
};

/// Where the toasts sit in the window, the Notification Position.
pub const Position = enum {
    top_left,
    top_center,
    top_right,
    bottom_left,
    bottom_center,
    bottom_right,

    pub fn atTop(self: Position) bool {
        return switch (self) {
            .top_left, .top_center, .top_right => true,
            else => false,
        };
    }
};

pub const info_ms = 4000;
pub const info_button_ms = 8000;
pub const shown_max = 3;

/// How long a toast lasts once shown: info 4 s, or 8 s
/// with a button; warnings, errors and asks stay.
pub fn lifetime(t: Toast) ?u64 {
    if (t.stays or t.kind != .info or t.key.asks()) return null;
    return if (t.buttons[0] != null or t.buttons[1] != null) info_button_ms else info_ms;
}

pub const Queue = struct {
    alloc: std.mem.Allocator,
    /// Oldest first, in the order each key was first shown. The queue owns
    /// each toast's text.
    items: std.ArrayList(Toast) = .empty,

    pub fn deinit(self: *Queue) void {
        for (self.items.items) |t| self.release(t);
        self.items.deinit(self.alloc);
    }

    /// Shows t, replacing the toast with its key in place, which keeps its
    /// place; a timed toast's time starts again.
    pub fn show(self: *Queue, t: Toast, now_ms: u64) error{OutOfMemory}!void {
        var held = try self.own(t);
        errdefer self.release(held);
        held.expires_ms = if (lifetime(t)) |ms| now_ms + ms else null;
        for (self.items.items) |*old| if (old.key.eql(t.key)) {
            self.release(old.*);
            old.* = held;
            return;
        };
        try self.items.append(self.alloc, held);
    }

    pub fn dismiss(self: *Queue, key: Key) bool {
        for (self.items.items, 0..) |t, i| if (t.key.eql(key)) {
            self.release(self.items.orderedRemove(i));
            return true;
        };
        return false;
    }

    /// Closes the newest toast, the one nearest the window's edge.
    pub fn dismissNewest(self: *Queue) bool {
        const t = self.items.pop() orelse return false;
        self.release(t);
        return true;
    }

    /// Removes the toasts whose time is up.
    pub fn expire(self: *Queue, now_ms: u64) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            const t = self.items.items[i];
            if (t.expires_ms) |at| if (at <= now_ms) {
                self.release(self.items.orderedRemove(i));
                continue;
            };
            i += 1;
        }
    }

    pub fn nextExpiry(self: *const Queue) ?u64 {
        var next: ?u64 = null;
        for (self.items.items) |t| if (t.expires_ms) |at| {
            next = if (next) |n| @min(n, at) else at;
        };
        return next;
    }

    /// The newest three, oldest first: the last is nearest the edge.
    pub fn visible(self: *const Queue) []const Toast {
        const all = self.items.items;
        return all[all.len - @min(all.len, shown_max) ..];
    }

    fn own(self: *Queue, t: Toast) error{OutOfMemory}!Toast {
        var held = t;
        held.title = try self.alloc.dupe(u8, t.title);
        errdefer self.alloc.free(held.title);
        held.body = try self.alloc.dupe(u8, t.body);
        errdefer self.alloc.free(held.body);
        held.buttons = .{ null, null };
        errdefer for (held.buttons) |b| if (b) |x| self.alloc.free(x.label);
        for (t.buttons, 0..) |b, i| if (b) |x| {
            held.buttons[i] = .{ .label = try self.alloc.dupe(u8, x.label), .id = x.id };
        };
        return held;
    }

    fn release(self: *Queue, t: Toast) void {
        self.alloc.free(t.title);
        self.alloc.free(t.body);
        for (t.buttons) |b| if (b) |x| self.alloc.free(x.label);
    }
};

const testing = std.testing;
const fixture = @import("fixture.zig");

test "toasts: replace in place, lifetimes by kind, buttons and asks, the newest three, and dismissal" {
    var q: Queue = .{ .alloc = testing.allocator };
    defer q.deinit();
    var buf: [shown_max][]const u8 = undefined;
    const open: [2]?Button = .{ .{ .label = "Open", .id = 1 }, null };
    const cases = [_]struct { t: Toast, expires: ?u64 }{
        .{ .t = .{ .key = .{ .action_failed = 1 }, .title = "Copied" }, .expires = 1000 + info_ms },
        .{ .t = .{ .key = .{ .action_failed = 2 }, .title = "Forwarding", .buttons = open }, .expires = 1000 + info_button_ms },
        .{ .t = .{ .key = .config_problems, .kind = .warning, .title = "1 problem" }, .expires = null },
        .{ .t = .{ .key = .{ .action_failed = 3 }, .kind = .@"error", .title = "Action failed" }, .expires = null },
        .{ .t = .{ .key = .{ .link_ask = 9 }, .title = "Open link in Terminal?", .buttons = open }, .expires = null },
    };
    try testing.expectEqual(@as(?u64, null), lifetime(.{ .key = .{ .download = 1 }, .title = "Downloading", .buttons = open, .stays = true }));
    for (cases) |case| {
        try q.show(case.t, 1000);
        try testing.expectEqual(case.expires, q.items.items[q.items.items.len - 1].expires_ms);
    }
    // At most three show, the newest last, nearest the edge.
    try testing.expectEqualDeep(&[_][]const u8{ "1 problem", "Action failed", "Open link in Terminal?" }, fixture.titles(&q, &buf));
    try testing.expectEqual(@as(?u64, 1000 + info_ms), q.nextExpiry());

    // An update keeps its place; a sticky toast stays
    // sticky, and a timed one's time starts again.
    var text: [16]u8 = undefined;
    try q.show(.{ .key = .config_problems, .kind = .warning, .title = try std.fmt.bufPrint(&text, "{d} problems", .{2}) }, 3000);
    text[0] = 'X';
    try testing.expectEqualDeep(&[_][]const u8{ "2 problems", "Action failed", "Open link in Terminal?" }, fixture.titles(&q, &buf));
    try testing.expectEqual(@as(?u64, null), q.items.items[2].expires_ms);
    try q.show(.{ .key = .{ .action_failed = 2 }, .title = "Forwarding again", .buttons = open }, 3000);
    try testing.expectEqual(@as(?u64, 3000 + info_button_ms), q.items.items[1].expires_ms);
    try testing.expectEqualStrings("Open", q.items.items[1].buttons[0].?.label);

    // Expiry at the edge: not a millisecond early.
    q.expire(1000 + info_ms - 1);
    try testing.expectEqual(@as(usize, 5), q.items.items.len);
    q.expire(1000 + info_ms);
    try testing.expectEqual(@as(usize, 4), q.items.items.len);
    q.expire(3000 + info_button_ms - 1);
    try testing.expectEqual(@as(usize, 4), q.items.items.len);
    q.expire(3000 + info_button_ms);
    try testing.expectEqual(@as(?u64, null), q.nextExpiry());
    q.expire(std.math.maxInt(u64));

    // Dismiss Notice closes the newest; a key closes its own.
    try testing.expect(q.dismissNewest());
    try testing.expectEqualDeep(&[_][]const u8{ "2 problems", "Action failed" }, fixture.titles(&q, &buf));
    try testing.expect(q.dismiss(.config_problems));
    try testing.expect(!q.dismiss(.config_problems));
    try testing.expectEqualDeep(&[_][]const u8{"Action failed"}, fixture.titles(&q, &buf));
    try testing.expect(q.dismissNewest());
    try testing.expect(!q.dismissNewest());
}
