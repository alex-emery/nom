//! The newest release's page: one HTTPS GET of the release feed, read only for its redirect's Location.
const std = @import("std");
const os = @import("os.zig");
const host = @import("rex/host.zig");
const wsc = @import("ws/websocket_client.zig");
const fixture = @import("desk/fixture.zig");

const user_agent = "nom/" ++ @import("build_options").version;
const silence_ms = 10_000;

pub fn redirect(a: std.mem.Allocator, url: []const u8) ![]u8 {
    const uri = try std.Uri.parse(url);
    if (!std.mem.eql(u8, uri.scheme, "https")) return error.NotHttps;
    var name_buf: [256]u8 = undefined;
    const name = try (uri.host orelse return error.UnknownHost).toRaw(&name_buf);
    var request_buf: [1024]u8 = undefined;
    const request = try std.fmt.bufPrint(&request_buf, "GET {f} HTTP/1.1\r\nHost: {f}\r\nUser-Agent: {s}\r\nConnection: close\r\n\r\n", .{ uri.fmt(.{ .path = true, .query = true }), uri.fmt(.{ .authority = true }), user_agent });
    const stream = try host.dialTcp(name, uri.port orelse 443, -1, null);
    defer stream.close(os.io());
    const secure = try wsc.secureOver(a, os.io(), stream, host.tlsFor(name), .{ .silence_ms = silence_ms });
    defer a.destroy(secure);
    _ = try secure.sendNow(request);
    return located(a, &secure.client.reader) catch |err| return if (err == error.ReadFailed) secure.input.err orelse err else err;
}

fn located(a: std.mem.Allocator, in: *std.Io.Reader) ![]u8 {
    var reader: std.http.Reader = .{ .in = in, .interface = undefined, .state = .ready, .max_head_len = wsc.head_bytes };
    const bytes = try reader.receiveHead();
    const head = try std.http.Client.Response.Head.parse(bytes);
    std.log.info("the release page answered {d} in a {d}-byte head", .{ @backingInt(head.status), bytes.len });
    if (head.status.class() != .redirect) return error.NotRedirected;
    return a.dupe(u8, head.location orelse return error.NoLocation);
}

const testing = std.testing;

test "the release page's redirect names its Location, and an answer that isn't a redirect, or names none, is refused" {
    const cases = [_]struct { head: []const u8, want: anyerror![]const u8 }{
        .{ .head = "HTTP/1.1 302 Found\r\nContent-Length: 0\r\nLocation: " ++ fixture.release_newest ++ "\r\n\r\n", .want = fixture.release_newest },
        .{ .head = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", .want = error.NotRedirected },
        .{ .head = "HTTP/1.1 404 Not Found\r\nLocation: https://example.com/o/nom/releases\r\n\r\n", .want = error.NotRedirected },
        .{ .head = "HTTP/1.1 302 Found\r\nContent-Length: 0\r\n\r\n", .want = error.NoLocation },
    };
    for (cases) |case| {
        var in: std.Io.Reader = .fixed(case.head);
        const got = located(testing.allocator, &in);
        defer if (got) |text| testing.allocator.free(text) else |_| {};
        if (case.want) |want| try testing.expectEqualStrings(want, try got) else |err| try testing.expectError(err, got);
    }
}
