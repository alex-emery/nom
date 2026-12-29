//! The control websocket's messages (rex.control.v1): hello, requests, answers and events.
const std = @import("std");

pub const path = "/api/control";
pub const subprotocol = "rex.control.v1";
pub const api_revision: u32 = 75;
pub const api_min_revision: u32 = 27;
pub const undoable_for_secs_since: u32 = 33;
pub const conflict_since: u32 = 75;
pub const client_version = @import("build_options").version;
/// rex's bounds: a hello under 512 bytes, a client label of at most 64.
pub const max_hello_bytes = 512;
pub const max_label_bytes = 64;

pub const ErrorCode = enum {
    bad_request,
    not_found,
    method_not_found,
    session_not_found,
    conflict,
    not_supported,
    refused,
    client_unavailable,
    too_large,
    revision_too_low,
    timeout,
    internal,
    other,

    pub fn of(code: []const u8) ErrorCode {
        return std.meta.stringToEnum(ErrorCode, code) orelse .other;
    }
};

pub const Welcome = struct {
    api_revision: u32,
    max_message_bytes: usize,
    client_id: []const u8,
    /// For the next hello; never logged. Empty from a server that can't resume clients.
    reconnect_token: []const u8 = "",
    /// This connection continued the client the hello's token named.
    resumed: bool = false,
};

pub const CallError = struct {
    code: ErrorCode,
    /// The code as rex wrote it, for a reply that passes it on.
    code_text: []const u8,
    message: []const u8,
    status: u16,
};

pub fn tooLarge(a: std.mem.Allocator, id: u64, max_message_bytes: usize) error{OutOfMemory}![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"error\":{{\"code\":\"too_large\",\"message\":\"This host takes up to {d} MB at a time.\",\"status\":413}}}}", .{ id, max_message_bytes >> 20 });
}

pub const Body = union(enum) {
    ok: []const u8,
    err: CallError,
};

pub const Inbound = union(enum) {
    welcome: Welcome,
    response: struct { id: []const u8, seq: u64, body: Body },
    event: struct { seq: u64, type: []const u8, payload: []const u8 },
};

const Envelope = struct {
    type: ?[]const u8 = null,
    protocol: ?[]const u8 = null,
    api_revision: ?u32 = null,
    limits: ?struct { max_message_bytes: ?usize = null } = null,
    client: ?struct { id: ?[]const u8 = null, reconnect_token: ?[]const u8 = null, resumed: ?bool = null } = null,
    id: ?[]const u8 = null,
    seq: ?u64 = null,
    @"error": ?struct { code: ?[]const u8 = null, message: ?[]const u8 = null, status: ?u16 = null } = null,
};

/// Decodes one message; every slice points into the text or the arena.
pub fn decode(arena: std.mem.Allocator, text: []const u8) !Inbound {
    const e = try std.json.parseFromSliceLeaky(Envelope, arena, text, .{ .ignore_unknown_fields = true });
    const kind = e.type orelse return error.MalformedMessage;
    if (std.mem.eql(u8, kind, "welcome")) {
        if (!std.mem.eql(u8, e.protocol orelse "", subprotocol)) return error.MalformedMessage;
        const limits = e.limits orelse return error.MalformedMessage;
        return .{ .welcome = .{
            .api_revision = e.api_revision orelse 0,
            .max_message_bytes = limits.max_message_bytes orelse return error.MalformedMessage,
            .client_id = if (e.client) |c| try arena.dupe(u8, c.id orelse "") else "",
            .reconnect_token = if (e.client) |c| try arena.dupe(u8, c.reconnect_token orelse "") else "",
            .resumed = if (e.client) |c| c.resumed orelse false else false,
        } };
    }
    if (std.mem.eql(u8, kind, "response")) {
        const id = e.id orelse return error.MalformedMessage;
        const seq = e.seq orelse return error.MalformedMessage;
        if (e.@"error") |err| return .{ .response = .{ .id = id, .seq = seq, .body = .{ .err = .{
            .code = ErrorCode.of(err.code orelse return error.MalformedMessage),
            .code_text = err.code.?,
            .message = err.message orelse "",
            .status = err.status orelse 500,
        } } } };
        const body = (try rawField(arena, text, "payload")) orelse "null";
        return .{ .response = .{ .id = id, .seq = seq, .body = .{ .ok = body } } };
    }
    if (std.mem.eql(u8, kind, "event")) {
        const seq = e.seq orelse return error.MalformedMessage;
        const outer = (try rawField(arena, text, "payload")) orelse return error.MalformedMessage;
        const inner = try std.json.parseFromSliceLeaky(struct { type: ?[]const u8 = null }, arena, outer, .{ .ignore_unknown_fields = true });
        return .{ .event = .{
            .seq = seq,
            .type = inner.type orelse return error.MalformedMessage,
            .payload = (try rawField(arena, outer, "payload")) orelse "null",
        } };
    }
    return error.UnknownMessageType;
}

pub fn rawField(arena: std.mem.Allocator, text: []const u8, key: []const u8) !?[]const u8 {
    var scanner = std.json.Scanner.initCompleteInput(arena, text);
    defer scanner.deinit();
    if (try scanner.next() != .object_begin) return error.MalformedMessage;
    while (true) {
        const name = switch (try scanner.nextAlloc(arena, .alloc_if_needed)) {
            .object_end => return null,
            .string, .allocated_string => |slice| slice,
            else => return error.MalformedMessage,
        };
        _ = try scanner.peekNextTokenType();
        const start = scanner.cursor;
        try scanner.skipValue();
        if (std.mem.eql(u8, name, key)) return text[start..scanner.cursor];
    }
}

/// What a hello carries beyond nom's name: the last welcome's token, and the client label.
pub const Hello = struct { token: ?[]const u8 = null, label: []const u8 = "" };

/// The hello, under 512 bytes: the token always goes, and the label is cut
/// to fit, or left out when empty.
pub fn encodeHello(a: std.mem.Allocator, hello: Hello) ![]u8 {
    var label = fitLabel(hello.label);
    while (true) {
        const text = try std.json.Stringify.valueAlloc(a, .{
            .type = "hello",
            .reconnect_token = hello.token,
            .api_revision = api_revision,
            .api_min_revision = api_min_revision,
            .client = .{ .kind = "app", .platform = "linux", .name = "nom", .version = client_version, .label = if (label.len > 0) label else null },
        }, .{ .emit_null_optional_fields = false });
        if (text.len < max_hello_bytes or label.len == 0) return text;
        a.free(text);
        label = cutUtf8(label, label.len - 1);
    }
}

/// A client label as rex keeps it: trimmed, at most 64 bytes, cut where a
/// character starts.
pub fn fitLabel(label: []const u8) []const u8 {
    return cutUtf8(std.mem.trim(u8, label, " \t\r\n"), max_label_bytes);
}

fn cutUtf8(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

pub fn encodeRequest(a: std.mem.Allocator, id: u64, method: []const u8, payload_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"request\",\"id\":\"{d}\",\"method\":{f},\"payload\":{s}}}", .{
        id, std.json.fmt(method, .{}), payload_json,
    });
}

pub const CloseHold = struct { undoable: ?bool = null, undoable_for_secs: ?u32 = null };

pub fn closeHold(revision: u32, secs: u32) CloseHold {
    return if (revision < undoable_for_secs_since) .{ .undoable = secs > 0 } else .{ .undoable_for_secs = secs };
}

pub fn refusalIsIncompatible(reason: []const u8) bool {
    return std.mem.startsWith(u8, reason, "no common API revision");
}

const testing = std.testing;

test "a welcome, a response, an error and an event decode" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const welcome_text = try a.dupe(u8, "{\"type\":\"welcome\",\"protocol\":\"rex.control.v1\",\"api_revision\":75,\"limits\":{\"max_message_bytes\":1048576},\"client\":{\"id\":\"client:x\",\"reconnect_token\":\"t\",\"resumed\":true}}");
    const w = (try decode(a, welcome_text)).welcome;
    @memset(welcome_text, 0);
    try testing.expectEqual(@as(u32, 75), w.api_revision);
    try testing.expectEqualStrings("client:x", w.client_id);
    try testing.expectEqualStrings("t", w.reconnect_token);
    try testing.expect(w.resumed);
    // rex leaves resumed out for a new client.
    const fresh = (try decode(a, "{\"type\":\"welcome\",\"protocol\":\"rex.control.v1\",\"limits\":{\"max_message_bytes\":65536},\"client\":{\"id\":\"client:y\",\"reconnect_token\":\"u\"}}")).welcome;
    try testing.expect(!fresh.resumed);
    const r = (try decode(a, "{\"type\":\"response\",\"id\":\"3\",\"seq\":2,\"payload\":{\"sessions\":[]}}")).response;
    try testing.expectEqualStrings("{\"sessions\":[]}", r.body.ok);
    const f = (try decode(a, "{\"type\":\"response\",\"id\":\"4\",\"seq\":0,\"error\":{\"code\":\"not_found\",\"message\":\"gone\",\"status\":404}}")).response;
    try testing.expectEqual(ErrorCode.not_found, f.body.err.code);
    const e = (try decode(a, "{\"type\":\"event\",\"seq\":5,\"payload\":{\"type\":\"session_created\",\"payload\":{\"session\":{}}}}")).event;
    try testing.expectEqualStrings("session_created", e.type);
    try testing.expectEqualStrings("{\"session\":{}}", e.payload);
    try testing.expectError(error.UnknownMessageType, decode(a, "{\"type\":\"future\"}"));
}

test "a request, the hello and a close's hold for Undo Close encode as rex reads them, the hold in the host's revision" {
    const req = try encodeRequest(testing.allocator, 7, "session.view", "{}");
    defer testing.allocator.free(req);
    try testing.expectEqualStrings("{\"type\":\"request\",\"id\":\"7\",\"method\":\"session.view\",\"payload\":{}}", req);
    const hello = try encodeHello(testing.allocator, .{});
    defer testing.allocator.free(hello);
    try testing.expect(std.mem.indexOf(u8, hello, "\"api_revision\":75") != null);
    try testing.expect(std.mem.indexOf(u8, hello, "\"api_min_revision\":27") != null);
    try testing.expect(std.mem.indexOf(u8, hello, "\"kind\":\"app\"") != null);
    try testing.expect(std.mem.indexOf(u8, hello, "\"version\":\"" ++ client_version ++ "\"") != null);
    try testing.expect(std.mem.indexOf(u8, hello, "reconnect_token") == null and std.mem.indexOf(u8, hello, "label") == null);

    const again = try encodeHello(testing.allocator, .{ .token = "tok", .label = " studio " });
    defer testing.allocator.free(again);
    try testing.expect(std.mem.indexOf(u8, again, "\"reconnect_token\":\"tok\"") != null);
    try testing.expect(std.mem.indexOf(u8, again, "\"label\":\"studio\"") != null);

    // Under 512 bytes: a long token cuts the label, at a character's start, never the token.
    const token: [330]u8 = @splat('t');
    var label: [80]u8 = undefined;
    for (0..40) |i| label[2 * i ..][0..2].* = "\xc3\xa9".*;
    try testing.expectEqual(@as(usize, 64), fitLabel(&label).len);
    try testing.expectEqual(@as(usize, 63), fitLabel("x" ++ &label).len);
    const tight = try encodeHello(testing.allocator, .{ .token = &token, .label = &label });
    defer testing.allocator.free(tight);
    try testing.expect(tight.len < max_hello_bytes);
    try testing.expect(std.mem.indexOf(u8, tight, &token) != null);
    const parsed = try std.json.parseFromSlice(struct { client: struct { label: []const u8 } }, testing.allocator, tight, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try testing.expect(parsed.value.client.label.len > 0 and parsed.value.client.label.len < 64);
    try testing.expect(std.unicode.utf8ValidateSlice(parsed.value.client.label));

    for ([_]struct { revision: u32, secs: u32, hold: []const u8 }{
        .{ .revision = 27, .secs = 60, .hold = "{\"undoable\":true}" },
        .{ .revision = 32, .secs = 600, .hold = "{\"undoable\":true}" },
        .{ .revision = 32, .secs = 0, .hold = "{\"undoable\":false}" },
        .{ .revision = 33, .secs = 0, .hold = "{\"undoable_for_secs\":0}" },
        .{ .revision = 33, .secs = 60, .hold = "{\"undoable_for_secs\":60}" },
        .{ .revision = 41, .secs = 600, .hold = "{\"undoable_for_secs\":600}" },
    }) |case| {
        const hold = try std.json.Stringify.valueAlloc(testing.allocator, closeHold(case.revision, case.secs), .{ .emit_null_optional_fields = false });
        defer testing.allocator.free(hold);
        try testing.expectEqualStrings(case.hold, hold);
    }
}
