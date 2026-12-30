//! nom's releases over HTTPS: the newest release's page, one GET of the release feed read only for its redirect's Location, and a release's file, followed through its redirects into a writer, never past a size or a time.
const std = @import("std");
const os = @import("os.zig");
const host = @import("rex/host.zig");
const wsc = @import("ws/websocket_client.zig");
const update = @import("desk/update.zig");
const Thread = @import("rex/thread.zig").Thread;
const fixture = @import("desk/fixture.zig");

const user_agent = "nom/" ++ @import("build_options").version;
const silence_ms = 10_000;
pub const page_ms = 60_000;
pub const file_ms = 30 * 60_000;
const most_redirects = 5;

const Head = std.http.Client.Response.Head;

const Page = struct {
    stream: std.Io.net.Stream,
    secure: *wsc.Secure,
    reader: std.http.Reader,

    fn open(self: *Page, a: std.mem.Allocator, url: []const u8, quiet: wsc.Quiet, until_ms: i64) !void {
        const uri = try std.Uri.parse(url);
        if (!std.mem.eql(u8, uri.scheme, "https")) return error.NotHttps;
        var name_buf: [256]u8 = undefined;
        const name = try (uri.host orelse return error.UnknownHost).toRaw(&name_buf);
        const request = try std.fmt.allocPrint(a, "GET {f} HTTP/1.1\r\nHost: {f}\r\nUser-Agent: {s}\r\nConnection: close\r\n\r\n", .{ uri.fmt(.{ .path = true, .query = true }), uri.fmt(.{ .authority = true }), user_agent });
        defer a.free(request);
        self.stream = try host.dialTcp(name, uri.port orelse 443, quiet.stop_fd, until_ms);
        errdefer self.stream.close(os.io());
        self.secure = try wsc.secureOver(a, os.io(), self.stream, host.tlsFor(name), quiet, host.system_clock, until_ms);
        errdefer a.destroy(self.secure);
        _ = try self.secure.sendNow(request);
        self.reader = readerOf(&self.secure.client.reader);
    }

    fn close(self: *Page, a: std.mem.Allocator) void {
        self.stream.close(os.io());
        a.destroy(self.secure);
    }

    fn why(self: *const Page, err: anyerror) anyerror {
        if (err != error.ReadFailed) return err;
        if (self.secure.input.err) |held| return held;
        return self.secure.client.read_err orelse err;
    }
};

pub fn redirect(a: std.mem.Allocator, url: []const u8, within_ms: i64) ![]u8 {
    var page: Page = undefined;
    try page.open(a, url, .{ .silence_ms = silence_ms }, os.now() + within_ms);
    defer page.close(a);
    return located(a, &page.reader) catch |err| return page.why(err);
}

pub fn fetch(a: std.mem.Allocator, url: []const u8, out: *std.Io.Writer, most: u64, within_ms: i64, thread: *const Thread) !void {
    const until_ms = os.now() + within_ms;
    var at = try a.dupe(u8, url);
    defer a.free(at);
    for (0..most_redirects + 1) |_| {
        var page: Page = undefined;
        try page.open(a, at, .{ .silence_ms = silence_ms, .stop_fd = thread.ends[0], .halt_fd = thread.halt[0] }, until_ms);
        defer page.close(a);
        const head = received(&page.reader) catch |err| return page.why(err);
        if (head.status.class() == .redirect) {
            const next = try update.resolved(a, at, head.location orelse return error.NoLocation);
            a.free(at);
            at = next;
            continue;
        }
        if (head.status != .ok) return error.NotServed;
        return body(&page.reader, head, out, most, thread) catch |err| return page.why(err);
    }
    return error.TooManyRedirects;
}

fn readerOf(in: *std.Io.Reader) std.http.Reader {
    return .{ .in = in, .interface = undefined, .state = .ready, .max_head_len = wsc.head_bytes };
}

fn received(reader: *std.http.Reader) !Head {
    const bytes = try reader.receiveHead();
    const head = try Head.parse(bytes);
    std.log.info("a release request was answered {d} in a {d}-byte head", .{ @backingInt(head.status), bytes.len });
    return head;
}

fn located(a: std.mem.Allocator, reader: *std.http.Reader) ![]u8 {
    const head = try received(reader);
    if (head.status.class() != .redirect) return error.NotRedirected;
    return a.dupe(u8, head.location orelse return error.NoLocation);
}

fn body(reader: *std.http.Reader, head: Head, out: *std.Io.Writer, most: u64, thread: *const Thread) !void {
    if (head.content_length orelse 0 > most) return error.TooLarge;
    var buf: [256]u8 = undefined;
    const in = reader.bodyReader(&buf, head.transfer_encoding, head.content_length);
    var got: u64 = 0;
    while (!thread.stopped()) {
        got += in.stream(out, .limited64(most + 1 - got)) catch |err| switch (err) {
            error.EndOfStream => return if (got == head.content_length orelse got) {} else error.Truncated,
            else => return err,
        };
        if (got > most) return error.TooLarge;
    }
    return error.Stopping;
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
        var reader = readerOf(&in);
        const got = located(testing.allocator, &reader);
        defer if (got) |text| testing.allocator.free(text) else |_| {};
        if (case.want) |want| try testing.expectEqualStrings(want, try got) else |err| try testing.expectError(err, got);
    }
}

test "a release's file is read to its end and no further than its size allows, and one cut short of its length, or stopped, is refused" {
    var thread: Thread = try .init();
    defer thread.close();
    const cases = [_]struct { answer: []const u8, want: anyerror![]const u8, stopped: bool = false }{
        .{ .answer = "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n12345678", .want = "12345678" },
        .{ .answer = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\n12345\r\n3\r\n678\r\n0\r\n\r\n", .want = "12345678" },
        .{ .answer = "HTTP/1.1 200 OK\r\n\r\n1234", .want = "1234" },
        .{ .answer = "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n123456789", .want = error.TooLarge },
        .{ .answer = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n9\r\n123456789\r\n0\r\n\r\n", .want = error.TooLarge },
        .{ .answer = "HTTP/1.1 200 OK\r\n\r\n123456789", .want = error.TooLarge },
        .{ .answer = "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n1234", .want = error.Truncated },
        .{ .answer = "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n12345678", .want = error.Stopping, .stopped = true },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        thread.stopping.store(case.stopped, .release);
        var in: std.Io.Reader = .fixed(case.answer);
        var reader = readerOf(&in);
        var buf: [16]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buf);
        const got = body(&reader, try received(&reader), &out, 8, &thread);
        if (case.want) |want| {
            try got;
            try testing.expectEqualStrings(want, out.buffered());
        } else |err| try testing.expectError(err, got);
    }
}
