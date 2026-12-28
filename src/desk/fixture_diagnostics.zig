//! Test fixture: a rig of a live pane on an up host, whose verdict diagnostics.zig's tests read.
const std = @import("std");
const diagnostics = @import("diagnostics.zig");

pub const Fixture = struct {
    hosts: [1]diagnostics.Host = .{.{ .label = "rig", .conn = .up, .up_ns = 2 * 3600 * diagnostics.s, .event_ns = 400 * diagnostics.ms, .probe_ns = 3 * diagnostics.ms, .answer_ns = 4 * diagnostics.ms, .answer_max_ns = 120 * diagnostics.ms, .lag_ns = 1 * diagnostics.ms }},
    pane: diagnostics.Pane = .{ .serial = 7, .host = 0, .open_ns = 41 * 60 * diagnostics.s, .rx_bytes = 12_345_678, .last_byte_ns = 100 * diagnostics.ms, .resumes = 1, .fresh = 2, .close_code = 1006, .stream_open = true, .worker = .{ .outer = .socket, .label = .socket, .since_ms = 900_000 }, .hold = .{ .outer = .off, .label = .off }, .drain_max_ns = 2 * diagnostics.ms, .build_ns = 400_000, .draw_ns = 1_100_000, .cells = 9600, .bytes_to_drawn_ns = 6 * diagnostics.ms, .publish_to_drawn_ns = 3 * diagnostics.ms },
    snap: diagnostics.Snapshot = .{ .wall_ms = 1_796_392_985_123, .now_ms = 908_100, .app = .{ .stalls = 2, .longest_ms = 340, .longest_in = .draw, .longest_at_ms = 788_100 }, .window = .{ .frames_per_s = 2, .last_frame_ns = 300 * diagnostics.ms, .gdk_fps = 59.9, .refresh_ns = 16_666_666 } },

    pub fn verdictOf(self: *Fixture) ![]const u8 {
        self.snap.hosts = &self.hosts;
        const S = struct {
            var buf: [256]u8 = undefined;
        };
        var w: std.Io.Writer = .fixed(&S.buf);
        try diagnostics.verdict(&w, &self.snap, &self.pane);
        return w.buffered();
    }
};
