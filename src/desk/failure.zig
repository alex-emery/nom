//! What a failed call made for a person's act tells them: Rex.app's sentence for it and rex's reason.
const std = @import("std");
const toasts = @import("toasts.zig");
const notice = @import("notice.zig");
const actions = @import("actions.zig");

/// The person's acts whose failed call is shown. Every other call's failure
/// is only logged: a focus that races a close, pointer and terminal
/// traffic, and calls with paths of their own.
pub const Act = enum { session_new, session_move, session_close, tab_new, tab_close, tab_move, rename, pane, paste, host_add, host_update, server_stop, undo_close, preview };

/// Rex.app's sentence for the act, a trailing space where rex's reason
/// followed. Removing a host says Edit Host's, and
/// stopping the server is nom's.
pub fn sentence(act: Act) []const u8 {
    return switch (act) {
        .session_new => "The session could not be created. ",
        .session_move => "The session could not be moved. ",
        .session_close => "The session could not be closed. ",
        .tab_new => "The tab could not be created. ",
        .tab_close => "The tab could not be closed. ",
        .tab_move => "The tab could not be moved.",
        .rename => "The name could not be changed. ",
        .pane => "The pane action failed.",
        .paste => "Paste is too large.",
        .host_add => "The remote host couldn\u{2019}t be added.",
        .host_update => "The remote host couldn\u{2019}t be updated.",
        .server_stop => "The Rex Server could not be stopped.",
        .undo_close => "",
        .preview => "Preview unavailable",
    };
}

/// The sentence over rex's message, red with no button, staying until it is
/// closed; the act's next failure replaces it. Undo Close's is
/// keys' Action failed, naming the shown session.
pub fn toast(a: std.mem.Allocator, act: Act, session: []const u8, message: []const u8) error{OutOfMemory}!toasts.Toast {
    if (act == .undo_close) return notice.failed(a, session, actions.spec(.undo_close).title, message);
    return .{ .key = .{ .call_failed = act }, .kind = .@"error", .icon = .@"error", .title = std.mem.trimEnd(u8, sentence(act), " "), .body = message };
}

pub const undo_end: toasts.Toast = .{ .key = .undo_end, .title = "End of undo history" };

const testing = std.testing;

test "each act's failure: Rex.app's sentence as the title, rex's message beneath, red, staying, one toast per act; Undo Close's is Action failed, and with nothing left a plain notice that goes by itself" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { act: Act, title: []const u8 }{
        .{ .act = .session_new, .title = "The session could not be created." },
        .{ .act = .session_move, .title = "The session could not be moved." },
        .{ .act = .session_close, .title = "The session could not be closed." },
        .{ .act = .tab_new, .title = "The tab could not be created." },
        .{ .act = .tab_close, .title = "The tab could not be closed." },
        .{ .act = .tab_move, .title = "The tab could not be moved." },
        .{ .act = .rename, .title = "The name could not be changed." },
        .{ .act = .pane, .title = "The pane action failed." },
        .{ .act = .paste, .title = "Paste is too large." },
        .{ .act = .host_add, .title = "The remote host couldn\u{2019}t be added." },
        .{ .act = .host_update, .title = "The remote host couldn\u{2019}t be updated." },
        .{ .act = .server_stop, .title = "The Rex Server could not be stopped." },
        .{ .act = .preview, .title = "Preview unavailable" },
    };
    for (cases) |case| {
        const t = try toast(a, case.act, "nomsession", "label too long");
        try testing.expectEqualStrings(case.title, t.title);
        try testing.expectEqualStrings("label too long", t.body);
        try testing.expect(t.key.eql(.{ .call_failed = case.act }));
        try testing.expect(t.kind == .@"error" and t.buttons[0] == null and toasts.lifetime(t) == null);
    }
    const undo = try toast(a, .undo_close, "nomsession", "nothing to undo");
    try testing.expectEqualDeep(try notice.failed(a, "nomsession", "Undo Close", "nothing to undo"), undo);
    try testing.expectEqualStrings("End of undo history", undo_end.title);
    try testing.expectEqualStrings("", undo_end.body);
    try testing.expectEqual(toasts.Icon.none, undo_end.icon);
    try testing.expectEqual(@as(?u64, toasts.info_ms), toasts.lifetime(undo_end));
}
