//! A terminal data connection's wire: hello, resume, and a stream decoded into snapshots, bytes and the host's cell size.
const std = @import("std");
const api = @import("api.zig");

pub const data_path = "/api/data";

/// The host's size, and the owner the size was set by, if any.
pub const Geometry = struct { cols: u16, rows: u16, cell_width_px: u32 = 0, cell_height_px: u32 = 0, owner: ?api.ClientId = null };

/// What a stream yields, in order: a snapshot that replaces the terminal,
/// program bytes, the host's size, and the end with the program's exit
/// code, -1 when rex has none.
pub const StreamData = union(enum) {
    snapshot: []const u8,
    live: []const u8,
    geometry: Geometry,
    ended: i32,
};
pub const data_subprotocol = "rex.data.terminal.v1";
pub const tunnel_subprotocol = "rex.data.bytes.v1";

const hello_type: u8 = 0x01;
const resume_type: u8 = 0x02;
const welcome_type: u8 = 0x81;
const reject_type: u8 = 0x82;
const welcome_len = 32;

pub fn decodeTicket(text: []const u8) error{BadTicket}![16]u8 {
    if (text.len != 22) return error.BadTicket;
    var ticket: [16]u8 = undefined;
    std.base64.url_safe_no_pad.Decoder.decode(&ticket, text) catch return error.BadTicket;
    return ticket;
}

pub fn encodeHello(ticket: [16]u8) [17]u8 {
    var message: [17]u8 = undefined;
    message[0] = hello_type;
    @memcpy(message[1..], &ticket);
    return message;
}

pub fn encodeResume(token: [16]u8, offset: u64) [25]u8 {
    var message: [25]u8 = undefined;
    message[0] = resume_type;
    @memcpy(message[1..17], &token);
    std.mem.writeInt(u64, message[17..25], offset, .little);
    return message;
}

pub const Welcome = struct {
    token: [16]u8,
    nonce: u64,
};

pub const Reply = union(enum) {
    welcome: Welcome,
    reject: u8,
};

pub fn decodeReply(bytes: []const u8) error{ BadReplyLength, BadReplyType, ZeroNonce }!Reply {
    if (bytes.len == 0 or (bytes[0] != welcome_type and bytes[0] != reject_type)) return error.BadReplyType;
    if (bytes[0] == reject_type) {
        if (bytes.len != 2) return error.BadReplyLength;
        return .{ .reject = bytes[1] };
    }
    if (bytes.len != welcome_len) return error.BadReplyLength;
    var token: [16]u8 = undefined;
    @memcpy(&token, bytes[1..17]);
    const nonce = std.mem.readInt(u64, bytes[24..32], .little);
    if (nonce == 0) return error.ZeroNonce;
    return .{ .welcome = .{
        .token = token,
        .nonce = nonce,
    } };
}

const max_snapshot_bytes: usize = 256 * 1024 * 1024;
const max_metadata_bytes: usize = 64 * 1024;

const snapshot_magic = "GHOSTSNP";
const snapshot_version = 1;
pub const snapshot_envelope_len = snapshot_magic.len + 2;
pub const record_header_len = 10;
pub const finish_tag = 6;

const apc_prefix_head = "\x1b_rex1;";
const prefix_buf_len = apc_prefix_head.len + std.fmt.count("{d}", .{std.math.maxInt(u64)}) + 1;
const apc_terminator = "\x1b\\";

pub const Decoder = struct {
    allocator: std.mem.Allocator,

    results: std.ArrayList(StreamData) = .empty,
    nonce: ?u64 = null,
    resume_offset: u64 = 0,
    phase: Phase = .snapshot,
    envelope_checked: bool = false,
    snapshot_buf: std.ArrayList(u8) = .empty,
    snapshot_parsed: usize = 0,
    record_remaining: usize = 0,
    finishing: bool = false,
    prefix_buf: [prefix_buf_len]u8 = undefined,
    prefix_len: usize = 0,
    held_prefix_len: usize = 0,
    body_buf: std.ArrayList(u8) = .empty,
    body_active: bool = false,
    body_esc: bool = false,
    ended: bool = false,
    arena: std.heap.ArenaAllocator = undefined,

    const Phase = enum { snapshot, live };

    pub fn init(allocator: std.mem.Allocator) Decoder {
        return .{
            .allocator = allocator,
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
    }

    pub fn deinit(self: *Decoder) void {
        self.snapshot_buf.deinit(self.allocator);
        self.body_buf.deinit(self.allocator);
        self.results.deinit(self.allocator);
        self.arena.deinit();
    }

    pub fn start(self: *Decoder, nonce: u64) void {
        self.nonce = nonce;
        self.resume_offset = 0;
        self.phase = .snapshot;
        self.envelope_checked = false;
        self.snapshot_buf.clearAndFree(self.allocator);
        self.snapshot_parsed = 0;
        self.record_remaining = 0;
        self.finishing = false;
        self.held_prefix_len = 0;
        self.body_buf.clearRetainingCapacity();
        self.body_active = false;
        self.body_esc = false;
        self.ended = false;
        self.results.clearRetainingCapacity();
        self.prefix_len = buildPrefix(&self.prefix_buf, nonce);
    }

    pub fn resumed(self: *Decoder, welcome: Welcome) error{ NotStarted, NonceMismatch, ResumeMidSnapshot }!void {
        const nonce = self.nonce orelse return error.NotStarted;
        if (welcome.nonce != nonce) return error.NonceMismatch;
        if (self.phase == .snapshot) return error.ResumeMidSnapshot;
    }

    pub fn feed(self: *Decoder, message: []const u8) ![]const StreamData {
        if (self.nonce == null) return error.NotStarted;
        if (self.phase == .live) self.snapshot_buf.clearAndFree(self.allocator);
        if (self.ended and message.len != 0) return error.DataAfterEnd;
        self.resume_offset +%= message.len;
        self.results.clearRetainingCapacity();
        const live = if (self.phase == .snapshot) try self.feedSnapshot(message) else message;
        if (live == null) return self.results.items;
        try self.feedLive(live.?);
        return self.results.items;
    }

    pub fn offset(self: *const Decoder) u64 {
        return self.resume_offset;
    }

    pub fn snapshotFinished(self: *const Decoder) bool {
        return self.phase == .live;
    }

    fn feedSnapshot(self: *Decoder, message: []const u8) !?[]const u8 {
        try self.snapshot_buf.appendSlice(self.allocator, message);
        const buf = self.snapshot_buf.items;
        if (!self.envelope_checked) {
            if (buf.len < snapshot_envelope_len) return null;
            if (!std.mem.eql(u8, buf[0..snapshot_magic.len], snapshot_magic) or
                std.mem.readInt(u16, buf[snapshot_magic.len..snapshot_envelope_len], .little) != snapshot_version)
            {
                return error.BadSnapshotEnvelope;
            }
            self.envelope_checked = true;
            self.snapshot_parsed = snapshot_envelope_len;
        }
        while (true) {
            if (self.record_remaining > 0) {
                const take = @min(self.record_remaining, buf.len - self.snapshot_parsed);
                if (take == 0) break;
                self.snapshot_parsed += take;
                self.record_remaining -= take;
                if (self.snapshot_parsed > max_snapshot_bytes) return error.SnapshotTooLarge;
            } else if (buf.len - self.snapshot_parsed >= record_header_len) {
                const header = buf[self.snapshot_parsed..][0..record_header_len];
                self.record_remaining = std.mem.readInt(u32, header[2..6], .little);
                self.snapshot_parsed += record_header_len;
                if (self.snapshot_parsed > max_snapshot_bytes) return error.SnapshotTooLarge;
                self.finishing = std.mem.readInt(u16, header[0..2], .little) == finish_tag;
            } else break;
            if (self.finishing and self.record_remaining == 0) {
                try self.results.append(self.allocator, .{ .snapshot = buf[0..self.snapshot_parsed] });
                self.phase = .live;
                return buf[self.snapshot_parsed..];
            }
        }
        return null;
    }

    fn feedLive(self: *Decoder, bytes: []const u8) !void {
        var run_start: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) {
            if (self.ended) return error.DataAfterEnd;
            const b = bytes[i];
            if (self.body_active) {
                if (self.body_esc) {
                    if (b != apc_terminator[1]) return error.BadMetadataEscape;
                    self.body_esc = false;
                    self.body_active = false;
                    try self.metadata();
                    run_start = i + 1;
                } else if (b == apc_terminator[0]) {
                    self.body_esc = true;
                } else {
                    if (self.body_buf.items.len >= max_metadata_bytes) return error.MetadataTooLarge;
                    try self.body_buf.append(self.allocator, b);
                }
                i += 1;
                continue;
            }
            if (self.held_prefix_len < self.prefix_len and b == self.prefix_buf[self.held_prefix_len]) {
                if (self.held_prefix_len == 0 and run_start < i) {
                    try self.results.append(self.allocator, .{ .live = bytes[run_start..i] });
                }
                self.held_prefix_len += 1;
                if (self.held_prefix_len == self.prefix_len) {
                    self.held_prefix_len = 0;
                    self.body_active = true;
                    self.body_buf.clearRetainingCapacity();
                    self.body_esc = false;
                }
                i += 1;
                continue;
            }
            if (self.held_prefix_len > 0) {
                try self.results.append(self.allocator, .{ .live = self.prefix_buf[0..self.held_prefix_len] });
                self.held_prefix_len = 0;
                run_start = i;
                continue;
            }
            i += 1;
        }
        if (!self.body_active and self.held_prefix_len == 0 and run_start < bytes.len) {
            try self.results.append(self.allocator, .{ .live = bytes[run_start..] });
        }
    }

    fn metadata(self: *Decoder) !void {
        _ = self.arena.reset(.retain_capacity);
        const Metadata = struct {
            type: ?[]const u8 = null,
            cols: ?i64 = null,
            rows: ?i64 = null,
            cell_width_px: ?i64 = null,
            cell_height_px: ?i64 = null,
            exit_code: ?i64 = null,
            owner: ?api.ClientId = null,
        };
        const parsed = try std.json.parseFromSliceLeaky(Metadata, self.arena.allocator(), self.body_buf.items, .{
            .ignore_unknown_fields = true,
        });
        const kind = parsed.type orelse return;
        if (std.mem.eql(u8, kind, "resize")) {
            const cols = parsed.cols orelse return error.BadGeometry;
            const rows = parsed.rows orelse return error.BadGeometry;
            if (cols < 1 or cols > std.math.maxInt(u16) or rows < 1 or rows > std.math.maxInt(u16)) return error.BadGeometry;
            try self.results.append(self.allocator, .{ .geometry = .{
                .cols = @intCast(cols),
                .rows = @intCast(rows),
                .cell_width_px = cellPx(parsed.cell_width_px),
                .cell_height_px = cellPx(parsed.cell_height_px),
                .owner = parsed.owner,
            } });
        } else if (std.mem.eql(u8, kind, "child_exited")) {
            self.ended = true;
            const code = parsed.exit_code orelse -1;
            try self.results.append(self.allocator, .{ .ended = std.math.cast(i32, code) orelse -1 });
        }
    }
};

fn buildPrefix(buf: *[prefix_buf_len]u8, nonce: u64) usize {
    @memcpy(buf[0..apc_prefix_head.len], apc_prefix_head);
    const tail = std.fmt.bufPrint(buf[apc_prefix_head.len..], "{d};", .{nonce}) catch unreachable;
    return apc_prefix_head.len + tail.len;
}

const testing = std.testing;
const test_data = @import("test_data.zig");
const test_term = @import("../term/test_term.zig");

fn cellPx(value: ?i64) u32 {
    return std.math.cast(u32, value orelse return 0) orelse 0;
}

test "data one whole snapshot message emits exactly one snapshot" {
    const a = testing.allocator;
    const snapshot = try test_term.snapshotBytesAt(a, 16, 4, 0, 0, "solo");
    defer a.free(snapshot);
    var decoder = Decoder.init(a);
    defer decoder.deinit();
    decoder.start(test_data.test_nonce);
    const events = try decoder.feed(snapshot);
    try testing.expectEqual(@as(usize, 1), events.len);
    try testing.expectEqualStrings(snapshot, events[0].snapshot);
}

test "data a real snapshot decodes and replays through every message split" {
    const a = testing.allocator;
    const snapshot = try test_term.snapshotBytesAt(a, 16, 4, 0, 0, "split me");
    defer a.free(snapshot);
    const resize = try test_data.apc(a, test_data.test_nonce, test_data.resize_json);
    defer a.free(resize);
    const tail = "trailing live bytes";
    const stream = try std.mem.concat(a, u8, &.{ snapshot, resize, tail });
    defer a.free(stream);

    const base = try test_data.runFresh(a, &.{stream});
    defer test_data.freeRun(a, base);
    try testing.expectEqualStrings(snapshot, base.snapshot.?);
    try testing.expectEqualStrings(tail, base.live);
    try testing.expectEqual(@as(usize, 1), base.marks.len);

    for (0..stream.len + 1) |split| {
        const got = try test_data.runFresh(a, &.{ stream[0..split], stream[split..] });
        defer test_data.freeRun(a, got);
        try testing.expectEqualDeep(base, got);
    }
    {
        var singles: std.ArrayList([]const u8) = .empty;
        defer singles.deinit(a);
        for (0..stream.len) |i| try singles.append(a, stream[i .. i + 1]);
        const got = try test_data.runFresh(a, singles.items);
        defer test_data.freeRun(a, got);
        try testing.expectEqualDeep(base, got);
    }
}

test "data snapshot and live bytes share one message" {
    const a = testing.allocator;
    const snapshot = try test_term.snapshotBytesAt(a, 16, 4, 0, 0, "shared");
    defer a.free(snapshot);
    const message = try std.mem.concat(a, u8, &.{ snapshot, "after the snapshot" });
    defer a.free(message);
    var decoder = Decoder.init(a);
    defer decoder.deinit();
    decoder.start(test_data.test_nonce);
    const events = try decoder.feed(message);
    try testing.expectEqual(@as(usize, 2), events.len);
    try testing.expectEqualStrings(snapshot, events[0].snapshot);
    try testing.expectEqualStrings("after the snapshot", events[1].live);
    try testing.expectEqual(@as(u64, message.len), decoder.offset());
}

test "data the snapshot buffer is released once its events are spent" {
    const a = testing.allocator;
    const snapshot = try test_term.snapshotBytesAt(a, 16, 4, 0, 0, "release");
    defer a.free(snapshot);
    var decoder = Decoder.init(a);
    defer decoder.deinit();
    decoder.start(test_data.test_nonce);
    _ = try decoder.feed(snapshot);
    try testing.expect(decoder.snapshot_buf.items.len > 0);

    _ = try decoder.feed("live bytes");
    try testing.expectEqual(@as(usize, 0), decoder.snapshot_buf.capacity);

    decoder.start(test_data.test_nonce);
    _ = try decoder.feed(snapshot[0 .. snapshot.len - 1]);
    try testing.expect(decoder.snapshot_buf.capacity > 0);
    decoder.start(test_data.test_nonce);
    try testing.expectEqual(@as(usize, 0), decoder.snapshot_buf.capacity);
}

test "data a resize sits between the live bytes around it with the owner it was set by, a theme message yields nothing, and the end carries the exit code" {
    const a = testing.allocator;
    var decoder = Decoder.init(a);
    defer decoder.deinit();
    decoder.start(test_data.test_nonce);
    const snapshot = test_data.minimalSnapshot();
    _ = try decoder.feed(&snapshot);
    const resize = try test_data.apc(a, test_data.test_nonce, test_data.resize_json);
    defer a.free(resize);
    const message = try std.mem.concat(a, u8, &.{ "before ", resize, " after" });
    defer a.free(message);
    const events = try decoder.feed(message);
    try testing.expectEqual(@as(usize, 3), events.len);
    try testing.expectEqualStrings("before ", events[0].live);
    try testing.expectEqual(@as(u16, 80), events[1].geometry.cols);
    try testing.expectEqual(@as(u16, 24), events[1].geometry.rows);
    try testing.expectEqual(@as(u32, 8), events[1].geometry.cell_width_px);
    try testing.expectEqual(@as(u32, 16), events[1].geometry.cell_height_px);
    try testing.expectEqual(@as(?api.ClientId, null), events[1].geometry.owner);
    try testing.expectEqualStrings(" after", events[2].live);

    // A resize with no cell size says nothing about it, so it stays 0.
    const cells_only = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"resize\",\"cols\":9,\"rows\":9}");
    defer a.free(cells_only);
    const no_cells = try decoder.feed(cells_only);
    try testing.expectEqual(@as(usize, 1), no_cells.len);
    try testing.expectEqual(@as(u16, 9), no_cells[0].geometry.cols);
    try testing.expectEqual(@as(u32, 0), no_cells[0].geometry.cell_width_px);
    try testing.expectEqual(@as(u32, 0), no_cells[0].geometry.cell_height_px);
    const owned = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"resize\",\"cols\":9,\"rows\":9,\"owner\":\"client:00000000-0000-0000-0000-000000000009\"}");
    defer a.free(owned);
    const by = try decoder.feed(owned);
    try testing.expect(by[0].geometry.owner.?.eql(api.testId(api.ClientId, 9)));
    const bad = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"resize\",\"cols\":9,\"rows\":9,\"cell_width_px\":-1,\"cell_height_px\":4294967296}");
    defer a.free(bad);
    const bad_cells = try decoder.feed(bad);
    try testing.expectEqual(@as(u32, 0), bad_cells[0].geometry.cell_width_px);
    try testing.expectEqual(@as(u32, 0), bad_cells[0].geometry.cell_height_px);

    // The owner's default colours: nom draws in its own theme, so the
    // bytes on both sides arrive and nothing else does.
    const theme = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"theme\",\"foreground\":\"#d6deeb\",\"palette\":[\"1=#00ff00\"],\"scheme\":\"dark\"}");
    defer a.free(theme);
    const exited = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"child_exited\",\"exit_code\":3}");
    defer a.free(exited);
    const themed = try std.mem.concat(a, u8, &.{ "left ", theme, " right", exited });
    defer a.free(themed);
    const later = try decoder.feed(themed);
    try testing.expectEqual(@as(usize, 3), later.len);
    try testing.expectEqualStrings("left ", later[0].live);
    try testing.expectEqualStrings(" right", later[1].live);
    try testing.expectEqual(@as(i32, 3), later[2].ended);

    var bare = Decoder.init(a);
    defer bare.deinit();
    bare.start(test_data.test_nonce);
    _ = try bare.feed(&snapshot);
    const no_code = try test_data.apc(a, test_data.test_nonce, "{\"type\":\"child_exited\"}");
    defer a.free(no_code);
    try testing.expectEqual(@as(i32, -1), (try bare.feed(no_code))[0].ended);
}

test "data a rex APC splits across messages at every offset" {
    const a = testing.allocator;
    const snapshot = test_data.minimalSnapshot();
    const resize = try test_data.apc(a, test_data.test_nonce, test_data.resize_json);
    defer a.free(resize);
    const stream = try std.mem.concat(a, u8, &.{ &snapshot, "lead", resize, "tail" });
    defer a.free(stream);

    const base = try test_data.runFresh(a, &.{stream});
    defer test_data.freeRun(a, base);
    try testing.expectEqualStrings("leadtail", base.live);
    try testing.expectEqual(@as(usize, 1), base.marks.len);

    for (0..stream.len + 1) |split| {
        const got = try test_data.runFresh(a, &.{ stream[0..split], stream[split..] });
        defer test_data.freeRun(a, got);
        try testing.expectEqualDeep(base, got);
    }
}

test "data other APCs and lookalikes stay verbatim in the live bytes" {
    const a = testing.allocator;
    const other_nonce = try test_data.apc(a, test_data.test_nonce + 1, test_data.resize_json);
    defer a.free(other_nonce);
    const inputs = [_][]const u8{
        other_nonce,
        "\x1b_Gq=1,f=24,s=1,v=1,a=T;m=1;AAAA\x1b\\",
        "\x1b_rex1;9540970037419969068;{\"type\":\"resize\",\"cols\":9,\"rows\":9}\x1b\\",
    };
    for (inputs) |input| {
        for (0..input.len + 1) |split| {
            const snap = test_data.minimalSnapshot();
            const split_run = try test_data.runFresh(a, &.{ &snap, input[0..split], input[split..] });
            defer test_data.freeRun(a, split_run);
            try testing.expectEqualStrings(input, split_run.live);
            try testing.expectEqual(@as(usize, 0), split_run.marks.len);
        }
    }
}
