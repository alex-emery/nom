//! rex's ids and times, and the shapes of the answers and events nom reads.
//! The reference is rex's API documentation.
//! Building block: rex's ids and shapes.
const std = @import("std");

pub const SessionId = Id("session");
pub const WindowId = Id("window");
pub const LayerId = Id("layer");
pub const BlockId = Id("block");
pub const ClientId = Id("client");

fn Id(comptime kind: []const u8) type {
    return struct {
        const Self = @This();
        uuid: [16]u8,

        pub const prefix = kind ++ ":";
        pub const text_len = prefix.len + 36;
        pub const Text = [text_len]u8;

        pub fn parse(in: []const u8) error{InvalidId}!Self {
            if (in.len != text_len or !std.mem.startsWith(u8, in, prefix)) return error.InvalidId;
            return .{ .uuid = try parseUuid(in[prefix.len..]) };
        }

        pub fn text(self: Self) Text {
            var out: Text = undefined;
            @memcpy(out[0..prefix.len], prefix);
            writeUuid(self.uuid, out[prefix.len..]);
            return out;
        }

        pub fn eql(self: Self, other: Self) bool {
            return std.mem.eql(u8, &self.uuid, &other.uuid);
        }

        pub fn format(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            const t = self.text();
            try w.writeAll(&t);
        }

        pub fn short(self: *const Self) [8]u8 {
            const t = self.text();
            return t[text_len - 8 ..][0..8].*;
        }

        pub fn jsonParse(a: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Self {
            const token = try source.nextAllocMax(a, .alloc_if_needed, options.max_value_len.?);
            const s = switch (token) {
                .string, .allocated_string => |s| s,
                else => return error.UnexpectedToken,
            };
            return Self.parse(s) catch error.UnexpectedToken;
        }

        pub fn jsonParseFromValue(_: std.mem.Allocator, value: std.json.Value, _: std.json.ParseOptions) !Self {
            if (value != .string) return error.UnexpectedToken;
            return Self.parse(value.string) catch error.UnexpectedToken;
        }

        pub fn jsonStringify(self: Self, jw: anytype) !void {
            const t = self.text();
            try jw.write(@as([]const u8, &t));
        }
    };
}

fn parseUuid(body: []const u8) error{InvalidId}![16]u8 {
    if (body.len != 36) return error.InvalidId;
    var uuid: [16]u8 = undefined;
    var byte: usize = 0;
    var at: usize = 0;
    while (at < body.len) {
        if (at == 8 or at == 13 or at == 18 or at == 23) {
            if (body[at] != '-') return error.InvalidId;
            at += 1;
            continue;
        }
        const hi = std.fmt.charToDigit(body[at], 16) catch return error.InvalidId;
        const lo = std.fmt.charToDigit(body[at + 1], 16) catch return error.InvalidId;
        uuid[byte] = hi << 4 | lo;
        byte += 1;
        at += 2;
    }
    return uuid;
}

pub fn writeUuid(uuid: [16]u8, out: []u8) void {
    const hex = "0123456789abcdef";
    var at: usize = 0;
    for (uuid, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[at] = '-';
            at += 1;
        }
        out[at] = hex[byte >> 4];
        out[at + 1] = hex[byte & 0x0f];
        at += 2;
    }
}

pub const terminal_creator = "com.superlogical.terminal";
pub const tunnel_creator = "com.superlogical.tunnel";
pub const audio_creator = "com.superlogical.audio";
pub const shell_flavor = "com.superlogical.terminal.shell";

pub const BlockKind = enum { terminal, tunnel, audio, other };

pub fn kindOf(creator_name: []const u8) BlockKind {
    if (std.mem.eql(u8, creator_name, terminal_creator)) return .terminal;
    if (std.mem.eql(u8, creator_name, tunnel_creator)) return .tunnel;
    if (std.mem.eql(u8, creator_name, audio_creator)) return .audio;
    return .other;
}

fn drawnAs(creator_name: []const u8, ui: ?[]const []const u8) BlockKind {
    const named = kindOf(creator_name);
    for (ui orelse return named) |drawn| if (std.mem.eql(u8, drawn, "terminal")) return .terminal;
    return if (named == .terminal) .other else named;
}

pub const Rect = [4]f64;

pub const View = struct {
    revision: u64,
    session_id: ?SessionId = null,
    label: []const u8 = "",
    active_window_id: ?WindowId = null,
    windows: ?[]const Window = null,

    pub fn windowList(self: *const View) []const Window {
        return self.windows orelse &.{};
    }

    pub fn window(self: *const View, id: WindowId) ?*const Window {
        for (self.windowList()) |*w| if (w.window_id) |held| if (held.eql(id)) return w;
        return null;
    }

    pub fn windowIndex(self: *const View, id: WindowId) ?usize {
        for (self.windowList(), 0..) |w, i| if (w.window_id) |held| if (held.eql(id)) return i;
        return null;
    }

    pub fn windowOf(self: *const View, id: BlockId) ?*const Window {
        for (self.windowList()) |*w| if (w.holds(id)) return w;
        return null;
    }
};

pub const Window = struct {
    window_id: ?WindowId = null,
    label: []const u8 = "",
    focused_block_id: ?BlockId = null,
    zoomed_block_id: ?BlockId = null,
    tiled_zoomed_block_id: ?BlockId = null,
    layers: ?[]const Layer = null,

    pub fn layerList(self: *const Window) []const Layer {
        return self.layers orelse &.{};
    }

    pub fn holds(self: *const Window, id: BlockId) bool {
        return self.layerOf(id) != null;
    }

    pub fn layerOf(self: *const Window, id: BlockId) ?*const Layer {
        for (self.layerList()) |*layer| for (layer.blockList()) |b| if (b.block_id) |held| if (held.eql(id)) return layer;
        return null;
    }

    pub fn block(self: *const Window, id: BlockId) ?*const Block {
        for (self.layerList()) |layer| for (layer.blockList()) |*b| if (b.block_id) |held| if (held.eql(id)) return b;
        return null;
    }

    pub fn blockCount(self: *const Window) usize {
        var n: usize = 0;
        for (self.layerList()) |layer| n += layer.blockList().len;
        return n;
    }

    pub fn tiled(self: *const Window) ?*const Layer {
        const layers = self.layerList();
        if (layers.len == 0 or !layers[0].isTiled()) return null;
        return &layers[0];
    }
};

pub const Layer = struct {
    layer_id: ?LayerId = null,
    kind: []const u8 = "floating",
    bounds: Rect = .{ 0, 0, 1, 1 },
    state: ?[]const u8 = null,
    layout: ?*const Node = null,
    blocks: ?[]const Block = null,

    pub fn blockList(self: *const Layer) []const Block {
        return self.blocks orelse &.{};
    }

    pub fn isTiled(self: *const Layer) bool {
        return std.mem.eql(u8, self.kind, "tiled");
    }

    pub fn minimized(self: *const Layer) bool {
        return if (self.state) |s| std.mem.eql(u8, s, "minimized") else false;
    }
};

pub const Node = struct {
    rect: Rect,
    block_id: ?BlockId = null,
    split: ?*const Split = null,

    pub fn holds(self: *const Node, block: BlockId) bool {
        if (self.block_id) |id| return id.eql(block);
        const split = self.split orelse return false;
        return split.before.holds(block) or split.after.holds(block);
    }
};

pub const Split = struct {
    split_id: ?[]const u8 = null,
    direction: []const u8 = "horizontal",
    ratio: f64 = 0.5,
    before: *const Node,
    after: *const Node,

    pub fn vertical(self: *const Split) bool {
        return std.mem.eql(u8, self.direction, "vertical");
    }
};

pub const Block = struct {
    block_id: ?BlockId = null,
    label: []const u8 = "",
    creator_name: []const u8 = "",
    flavor: []const u8 = "",
    host_id: []const u8 = "",
    ui: ?[]const []const u8 = null,
    drag: bool = false,
    drop: ?[]const []const u8 = null,
    owner: ?ClientId = null,
    availability: ?Availability = null,

    pub fn kind(self: *const Block) BlockKind {
        return drawnAs(self.creator_name, self.ui);
    }
};

pub const ListedBlock = struct {
    block_id: ?BlockId = null,
    label: []const u8 = "",
    creator_name: []const u8 = "",
    flavor: []const u8 = "",
    host_id: []const u8 = "",
    ui: ?[]const []const u8 = null,
    drag: bool = false,
    drop: ?[]const []const u8 = null,
    placement: []const u8 = "detached",
    window_id: ?WindowId = null,
    owner: ?ClientId = null,

    pub fn detached(self: *const ListedBlock) bool {
        return !std.mem.eql(u8, self.placement, "placed");
    }

    pub fn kind(self: *const ListedBlock) BlockKind {
        return drawnAs(self.creator_name, self.ui);
    }
};

/// com.superlogical.tunnel.info's answer.
pub const TunnelInfo = struct {
    flavor: []const u8 = "",
    target: []const u8 = "",
    address: []const u8 = "",
    client_address: []const u8 = "",
    client_target: []const u8 = "",
    last_owner: ?ClientId = null,
};

pub const BlockCreators = struct { creators: ?[]const struct { name: []const u8 = "", flavors: ?[]const struct { flavor: []const u8 = "" } = null } = null };

pub const SessionEntry = struct { session_id: SessionId, label: []const u8 = "" };
pub const AttachAll = struct { sessions: ?[]const SessionEntry = null };
pub const Attach = struct { client_id: ?ClientId = null, view: View };
/// session.bootstrap's answer, as far as nom reads it; the attached views
/// are read on their own (Attached).
pub const Bootstrap = struct {
    server_status: ServerStatus = .{},
    attach_all: AttachAll = .{},
    attached_sessions: ?[]const struct { session: SessionEntry } = null,
    data_tickets: ?[]const DataTicket = null,
};
pub const ServerStatus = struct { instance_id: []const u8 = "", started_at: []const u8 = "", exit_empty: bool = false, plugins: ?[]const Plugin = null, plugins_generation: u64 = 0 };
pub const Availability = struct { reason: []const u8 = "", message: []const u8 = "" };
pub const Plugin = struct {
    name: []const u8 = "",
    availability: ?Availability = null,
    last_error: ?struct { message: []const u8 = "", plugin_message: []const u8 = "" } = null,
    creators: ?[]const []const u8 = null,
    pid: ?i64 = null,
};
/// server.version's answer.
pub const ServerVersion = struct { rex_version: []const u8 = "", platform: []const u8 = "", commit: []const u8 = "", built_at: ?[]const u8 = null, dirty: bool = false, api_revision: u32 = 0, api_min_revision: u32 = 0 };
pub const Attached = struct { attached_sessions: ?[]const struct { view: View } = null };
pub const DataTicket = struct { block_id: BlockId, ticket: []const u8, expires_in_ms: u64 = 0 };
/// event_dropped: an event too large to send, named by its type.
pub const EventDropped = struct { event_type: []const u8 = "", session_id: ?SessionId = null, block_id: ?BlockId = null, creator_name: []const u8 = "", size: u64 = 0 };
pub const ListBlocks = struct { blocks: ?[]const ListedBlock = null };

pub const SessionEvent = struct { session_id: SessionId, event: struct {
    type: []const u8,
    payload: std.json.Value = .null,
} };
pub const SessionCreated = struct { session: SessionEntry };
pub const SessionOnly = struct { session_id: SessionId };
pub const SessionMoved = struct { session_id: SessionId, before_session_id: ?SessionId = null };
pub const Revision = struct { revision: u64 };
pub const Label = struct { label: []const u8 = "" };
pub const BlockClosed = struct { block_id: BlockId, reason: []const u8 = "" };
pub const OwnerChanged = struct { block_id: BlockId, owner: ?ClientId = null, previous: ?ClientId = null, reason: []const u8 = "" };
pub const BlockEvent = struct {
    block_id: BlockId,
    creator_name: []const u8 = "",
    name: []const u8,
    payload: std.json.Value = .null,
};
pub const HostsChanged = struct { hash: []const u8 = "" };
pub const ListedHost = struct { id: []const u8 = "", label: []const u8 = "", endpoints: ?[]const []const u8 = null, host_id: []const u8 = "", icon: []const u8 = "" };

/// A program status record (OSC 7501) as rex writes it, in
/// com.superlogical.terminal.program_status and program_status_changed.
pub const Record = struct {
    id: []const u8 = "",
    state: []const u8 = "idle",
    kind: []const u8 = "",
    progress: ?i64 = null,
    app: []const u8 = "",
    effective_app: []const u8 = "",
    title: []const u8 = "",
    msg: []const u8 = "",
    updated_at: []const u8 = "",
    owner: ?Process = null,
};

pub const Process = struct { pid: i64 = 0, name: []const u8 = "" };
/// A problem rex reports for a person to see: in the keymap, in a reload's
/// answer, and in hosts.list for the hosts init.lua declares.
pub const Diagnostic = struct { source: []const u8 = "", message: []const u8 = "" };
pub const HostsList = struct { hosts: ?[]const ListedHost = null, diagnostics: ?[]const Diagnostic = null };

/// An empty object; an empty anonymous literal would write [].
pub const NoArgs = struct {};

pub const parse_options: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always };

/// Parses a payload into T with every string owned by the arena.
pub fn parse(comptime T: type, arena: std.mem.Allocator, json: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, arena, json, parse_options);
}

pub fn parseValue(comptime T: type, arena: std.mem.Allocator, value: std.json.Value) !T {
    return std.json.parseFromValueLeaky(T, arena, value, parse_options);
}

pub fn payload(a: std.mem.Allocator, value: anytype) error{OutOfMemory}![]u8 {
    return std.json.Stringify.valueAlloc(a, value, .{ .emit_null_optional_fields = false });
}

pub fn testId(comptime T: type, n: u48) T {
    var uuid: [16]u8 = @splat(0);
    std.mem.writeInt(u48, uuid[10..16], n, .big);
    return .{ .uuid = uuid };
}

/// RFC 3339 as rex writes it ("2026-10-03T12:00:00Z", with optional
/// fractional seconds and an offset), in ms since the epoch; null when
/// unreadable.
pub fn parseTime(text: []const u8) ?i64 {
    if (text.len < 20 or text[4] != '-' or text[7] != '-' or (text[10] != 'T' and text[10] != 't') or text[13] != ':' or text[16] != ':') return null;
    const year = digits(text[0..4]) orelse return null;
    const month = digits(text[5..7]) orelse return null;
    const day = digits(text[8..10]) orelse return null;
    const hour = digits(text[11..13]) orelse return null;
    const minute = digits(text[14..16]) orelse return null;
    const second = digits(text[17..19]) orelse return null;
    if (month < 1 or month > 12 or day < 1 or day > 31 or hour > 23 or minute > 59 or second > 60) return null;
    var at: usize = 19;
    var ms: i64 = 0;
    if (text[at] == '.') {
        at += 1;
        var scale: i64 = 100;
        const start = at;
        while (at < text.len and std.ascii.isDigit(text[at])) : (at += 1) {
            ms += (text[at] - '0') * scale;
            scale = @divTrunc(scale, 10);
        }
        if (at == start) return null;
    }
    if (at >= text.len) return null;
    const offset_min: i64 = switch (text[at]) {
        'Z', 'z' => if (at + 1 == text.len) 0 else return null,
        '+', '-' => off: {
            if (text.len != at + 6 or text[at + 3] != ':') return null;
            const oh = digits(text[at + 1 .. at + 3]) orelse return null;
            const om = digits(text[at + 4 .. at + 6]) orelse return null;
            const sign: i64 = if (text[at] == '-') -1 else 1;
            break :off sign * (oh * 60 + om);
        },
        else => return null,
    };
    // Days from the civil date (Howard Hinnant's days_from_civil).
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(month + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    const secs = days * 86400 + hour * 3600 + minute * 60 + second - offset_min * 60;
    return secs * 1000 + ms;
}

fn digits(text: []const u8) ?i64 {
    var v: i64 = 0;
    for (text) |ch| {
        if (!std.ascii.isDigit(ch)) return null;
        v = v * 10 + (ch - '0');
    }
    return v;
}

const testing = std.testing;

test "an id parses, prints and refuses the wrong kind" {
    const text = "block:01234567-89ab-cdef-0123-456789abcde1";
    const id = try BlockId.parse(text);
    try testing.expectEqualStrings(text, &id.text());
    try testing.expectEqualStrings("89abcde1", &id.short());
    try testing.expectError(error.InvalidId, WindowId.parse(text));
    try testing.expectError(error.InvalidId, BlockId.parse("block:0123"));
}

test "a view parses with typed ids, its zooms and nested splits; a session with no windows leaves both out" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const json =
        \\{"revision":7,"session_id":"session:00000000-0000-0000-0000-000000000001","label":"work",
        \\"active_window_id":"window:00000000-0000-0000-0000-000000000002","windows":[{
        \\"window_id":"window:00000000-0000-0000-0000-000000000002","label":"editor",
        \\"focused_block_id":"block:00000000-0000-0000-0000-000000000004",
        \\"tiled_zoomed_block_id":"block:00000000-0000-0000-0000-000000000004","layers":[{
        \\"layer_id":"layer:00000000-0000-0000-0000-000000000003","kind":"tiled","bounds":[0,0,1,1],
        \\"layout":{"rect":[0,0,1,1],"split":{"split_id":"split:x","direction":"vertical","ratio":0.25,
        \\"before":{"rect":[0,0,1,0.25],"block_id":"block:00000000-0000-0000-0000-000000000004"},
        \\"after":{"rect":[0,0.25,1,0.75],"block_id":"block:00000000-0000-0000-0000-000000000005"}}},
        \\"blocks":[{"block_id":"block:00000000-0000-0000-0000-000000000004","label":"a",
        \\"creator_name":"com.superlogical.terminal","owner":"client:00000000-0000-0000-0000-000000000009"},
        \\{"block_id":"block:00000000-0000-0000-0000-000000000005","label":"b","creator_name":"com.superlogical.viewer","ui":["terminal"],"drag":true,"drop":["file"],"future":1,
        \\"availability":{"state":"unavailable","reason":"plugin_failed","message":"the plugin failed to start"}}]}]}]}
    ;
    const view = try parse(View, arena.allocator(), json);
    try testing.expectEqual(@as(u64, 7), view.revision);
    const window = view.window(testId(WindowId, 2)).?;
    try testing.expect(window.tiled_zoomed_block_id.?.eql(testId(BlockId, 4)));
    try testing.expect(window.zoomed_block_id == null);
    const tiled = window.tiled().?;
    try testing.expect(tiled.layout.?.split.?.vertical());
    try testing.expect(tiled.layout.?.holds(testId(BlockId, 5)));
    try testing.expectEqual(BlockKind.terminal, window.block(testId(BlockId, 4)).?.kind());
    try testing.expectEqual(BlockKind.terminal, window.block(testId(BlockId, 5)).?.kind());
    try testing.expect(window.block(testId(BlockId, 4)).?.availability == null);
    try testing.expectEqualStrings("plugin_failed", window.block(testId(BlockId, 5)).?.availability.?.reason);
    try testing.expectEqualStrings("the plugin failed to start", window.block(testId(BlockId, 5)).?.availability.?.message);
    try testing.expectEqualStrings("file", window.block(testId(BlockId, 5)).?.drop.?[0]);
    try testing.expect(window.block(testId(BlockId, 4)).?.drop == null);
    try testing.expect(window.block(testId(BlockId, 5)).?.drag);
    try testing.expect(!window.block(testId(BlockId, 4)).?.drag);
    const listed = (try parse(ListBlocks, arena.allocator(),
        \\{"blocks":[{"creator_name":"example.demo"},{"creator_name":"example.demo","ui":["new"]},
        \\{"creator_name":"example.demo","ui":["new","terminal"]},{"creator_name":"com.superlogical.terminal","ui":["new"]}]}
    )).blocks.?;
    try testing.expectEqual(BlockKind.other, listed[0].kind());
    try testing.expectEqual(BlockKind.other, listed[1].kind());
    try testing.expectEqual(BlockKind.terminal, listed[2].kind());
    try testing.expectEqual(BlockKind.other, listed[3].kind());
    try testing.expectEqual(BlockKind.tunnel, kindOf("com.superlogical.tunnel"));
    try testing.expectEqual(BlockKind.audio, kindOf("com.superlogical.audio"));
    try testing.expect(view.windowOf(testId(BlockId, 5)) == window);
    try testing.expectEqual(@as(usize, 2), window.blockCount());
    const bare = try parse(View, arena.allocator(), "{\"revision\":3,\"session_id\":\"session:00000000-0000-0000-0000-000000000001\",\"label\":\"bare\"}");
    try testing.expectEqual(@as(usize, 0), bare.windowList().len);
    try testing.expect(bare.active_window_id == null and bare.window(testId(WindowId, 2)) == null);
}

test "a payload writes ids as text and leaves out null fields" {
    const text = try payload(testing.allocator, .{ .session_id = testId(SessionId, 1), .before_window_id = @as(?WindowId, null) });
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("{\"session_id\":\"session:00000000-0000-0000-0000-000000000001\"}", text);
}

test "rex's times read as ms since the epoch, with fractions and offsets; anything else isn't one" {
    try testing.expectEqual(@as(?i64, 1791028800000), parseTime("2026-10-03T12:00:00Z"));
    try testing.expectEqual(@as(?i64, 1791028830250), parseTime("2026-10-03T12:00:30.25Z"));
    try testing.expectEqual(@as(?i64, 1791028800000), parseTime("2026-10-03T14:00:00+02:00"));
    try testing.expectEqual(@as(?i64, 1791028800123), parseTime("2026-10-03T07:00:00.123456-05:00"));
    try testing.expectEqual(@as(?i64, 0), parseTime("1970-01-01T00:00:00Z"));
    for ([_][]const u8{ "", "yesterday", "2026-10-03 12:00:00", "2026-13-03T12:00:00Z", "2026-10-03T12:00:00", "2026-10-03T12:00:00.Z", "2026-10-03T12:00:00+0200" }) |bad| try testing.expectEqual(@as(?i64, null), parseTime(bad));
}
