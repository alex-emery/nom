//! Port forward decisions: whose a forward is and so whether it is listed, "Forward Port…"'s input, the rows of the ports programs listen on, and a localhost link and a sign-in link as targets, the link opened through a forward, when a sign-in's forward is over, a forward's route, its toasts, and the words of one that failed with what its Try Again repeats.
const std = @import("std");
const api = @import("../rex/api.zig");
const toasts = @import("toasts.zig");
const Toast = toasts.Toast;
const store = @import("store.zig");
const status = @import("status.zig");
const forward = @import("../rex/forward.zig");
const Item = @import("palette.zig").Item;

pub const no_owner = "No client relays this forward. Close it, or reopen it from a client.";
pub const needs_rex = "Forwarding needs the rex command on PATH.";
pub const bad_spec = "Type a port, such as 8080, or HOST:PORT";
/// rex refuses such a link: "port \"99999\" is not a number from 1 to 65535".
pub const bad_port = "The link's port is not a number from 1 to 65535.";
pub const forwarded = "Forwarded";

/// "Forward Port…"'s text as `rex forward open`'s target: PORT is that port
/// on the server's localhost, HOST:PORT stays. The forward listens on its
/// own port, else a free one (freePortNext).
pub fn target(buf: []u8, text: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, text, " ");
    const colon = std.mem.indexOfScalar(u8, t, ':');
    const host = if (colon) |i| t[0..i] else "localhost";
    const port_text = if (colon) |i| t[i + 1 ..] else t;
    const port = std.fmt.parseInt(u16, port_text, 10) catch return null;
    if (port == 0 or host.len == 0 or std.mem.indexOfAny(u8, host, " /[]") != null) return null;
    return std.fmt.bufPrint(buf, "{s}:{d}", .{ host, port }) catch null;
}

/// The Forward Port box's placeholder.
pub fn placeholder(buf: []u8, host: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Type a port on {s}, such as 8080", .{host}) catch "Type a port, such as 8080";
}

/// Forward Port with no session shown on the host.
pub fn noSession(buf: []u8, host: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Open a session on {s} to add a forward.", .{host}) catch "Open a session to add a forward.";
}

pub fn refusal(buf: []u8, rex_found: bool, session_shown: bool, host: []const u8) ?[]const u8 {
    if (!rex_found) return needs_rex;
    return if (session_shown) null else noSession(buf, host);
}

pub const PortCheck = struct { refusal: ?[]const u8, malformed: bool, ready: bool };

pub fn portCheck(buf: []u8, text: []const u8, rex_found: bool, session_shown: bool, host: []const u8) PortCheck {
    var target_buf: [300]u8 = undefined;
    const why = refusal(buf, rex_found, session_shown, host);
    const valid = target(&target_buf, text) != null;
    return .{ .refusal = why, .malformed = !valid and text.len > 0, .ready = valid and why == null };
}

/// A localhost link a ctrl+click forwards: where its forward dials, and
/// where its path, query and fragment start.
pub const LinkTarget = struct {
    https: bool,
    host: []const u8,
    port: u16,
    rest_at: usize,
};

pub fn linkTarget(url: []const u8) error{Port}!?LinkTarget {
    const sep = std.mem.indexOf(u8, url, "://") orelse return null;
    const scheme = url[0..sep];
    const https = std.ascii.eqlIgnoreCase(scheme, "https");
    if (!https and !std.ascii.eqlIgnoreCase(scheme, "http")) return null;
    const start = sep + 3;
    const rest_at = std.mem.indexOfAnyPos(u8, url, start, "/?#") orelse url.len;
    var authority = url[start..rest_at];
    if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| authority = authority[at + 1 ..];
    const host_end = if (std.mem.startsWith(u8, authority, "["))
        (std.mem.indexOfScalar(u8, authority, ']') orelse return null) + 1
    else
        std.mem.indexOfScalar(u8, authority, ':') orelse authority.len;
    const host = authority[0..host_end];
    if (!loopback(host)) return null;
    const port_text = authority[host_end..];
    const digits = if (port_text.len == 0) "" else if (port_text[0] == ':') port_text[1..] else return error.Port;
    if (std.mem.indexOfNone(u8, digits, "0123456789") != null) return error.Port;
    const port: u16 = if (digits.len == 0) (if (https) 443 else 80) else std.fmt.parseInt(u16, digits, 10) catch return error.Port;
    if (port == 0) return error.Port;
    return .{ .https = https, .host = host, .port = port, .rest_at = rest_at };
}

fn loopback(host: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    for ([_][]const u8{ "[::1]", "0.0.0.0", "[::]" }) |lo| if (std.mem.eql(u8, host, lo)) return true;
    var parts = std.mem.splitScalar(u8, host, '.');
    if (!std.mem.eql(u8, parts.first(), "127")) return false;
    var n: usize = 1;
    while (parts.next()) |part| : (n += 1) _ = std.fmt.parseInt(u8, part, 10) catch return false;
    return n == 4;
}

/// A link forward's child target, "scheme://host:port", also its reuse
/// key: never the path or query, as a child's argv is readable by every
/// user here. 0.0.0.0 and [::] name where to listen, so it dials loopback.
pub fn childTarget(buf: []u8, lt: LinkTarget) ?[]const u8 {
    const host = if (std.mem.eql(u8, lt.host, "0.0.0.0")) "127.0.0.1" else if (std.mem.eql(u8, lt.host, "[::]")) "[::1]" else lt.host;
    return std.fmt.bufPrint(buf, "{s}://{s}:{d}", .{ if (lt.https) "https" else "http", host, lt.port }) catch null;
}

/// The link to open through the forward: the URL its child printed, with
/// the link's own path, query and fragment.
pub fn rewrite(a: std.mem.Allocator, printed: []const u8, url: []const u8, lt: LinkTarget) error{OutOfMemory}![:0]u8 {
    return std.fmt.allocPrintSentinel(a, "{s}{s}", .{ std.mem.trimEnd(u8, printed, "/"), url[lt.rest_at..] }, 0);
}

/// A URL's scheme and authority, without its path: the forward's link.
pub fn origin(url: []const u8) []const u8 {
    const sep = std.mem.indexOf(u8, url, "://") orelse return url;
    return url[0 .. std.mem.indexOfAnyPos(u8, url, sep + 3, "/?#") orelse url.len];
}

pub const SignIn = struct { port: u16, host: []const u8 = "localhost", address: []const u8 = "" };

pub fn signInTarget(buf: []u8, to: SignIn) ?[]const u8 {
    if (to.port == 0) return null;
    for ([_][]const u8{ to.address, to.host }) |dial| {
        const bare = std.mem.trim(u8, dial, "[]");
        const host = if (std.mem.eql(u8, bare, "::1")) "[::1]" else if (std.mem.eql(u8, bare, "::")) "[::]" else bare;
        if (loopback(host)) return childTarget(buf, .{ .https = false, .host = host, .port = to.port, .rest_at = 0 });
    }
    return null;
}

pub fn signInBind(host: []const u8) []const u8 {
    const bare = std.mem.trim(u8, host, "[]");
    if (std.mem.eql(u8, bare, "::1") or (std.mem.startsWith(u8, bare, "127.") and loopback(bare))) return bare;
    return "127.0.0.1";
}

const Listened = struct {
    status: []const u8 = "",
    ports: ?[]const struct { port: u16 = 0, address: []const u8 = "", protocol: []const u8 = "", pid: ?i64 = null } = null,
    processes: ?[]const store.Proc = null,
};

pub fn portRows(a: std.mem.Allocator, replies: []const []const u8, made: *const forward.Forwards, host: []const u8, session: api.SessionId) ![]Item {
    const Row = struct {
        port: u16,
        item: Item,
        fn before(_: void, x: @This(), y: @This()) bool {
            return if (x.port != y.port) x.port < y.port else x.item.title.len < y.item.title.len;
        }
    };
    var rows: std.ArrayList(Row) = .empty;
    for (replies) |reply| {
        const said = api.parse(Listened, a, reply) catch continue;
        next: for (said.ports orelse &.{}) |listening| {
            if (!std.mem.eql(u8, listening.protocol, "tcp")) continue;
            var typed_buf: [300]u8 = undefined;
            const typed = typedFor(&typed_buf, listening.address, listening.port) orelse continue;
            for (rows.items) |row| if (std.mem.eql(u8, row.item.title, typed)) continue :next;
            var target_buf: [300]u8 = undefined;
            const to = target(&target_buf, typed) orelse continue;
            const name = for (said.processes orelse &.{}) |process| {
                if (process.pid == listening.pid) break try status.plainIn(a, process.label());
            } else "";
            const chord = if (made.findTarget(host, session, to) != null) forwarded else "";
            try rows.append(a, .{ .port = listening.port, .item = .{ .title = try a.dupe(u8, typed), .words = name, .dim = name, .chord = chord } });
        }
    }
    std.sort.insertion(Row, rows.items, {}, Row.before);
    const items = try a.alloc(Item, rows.items.len);
    for (rows.items, items) |row, *item| item.* = row.item;
    return items;
}

fn typedFor(buf: []u8, address: []const u8, port: u16) ?[]const u8 {
    for ([_][]const u8{ "127.0.0.1", "::1", "0.0.0.0", "::" }) |here| {
        if (std.mem.eql(u8, address, here)) return std.fmt.bufPrint(buf, "{d}", .{port}) catch null;
    }
    _ = std.Io.net.Ip4Address.parse(address, 0) catch return null;
    return std.fmt.bufPrint(buf, "{s}:{d}", .{ address, port }) catch null;
}

pub fn signInOver(a: std.mem.Allocator, ports_changed: std.json.Value, port: u16, seen: *bool) bool {
    const said = api.parseValue(Listened, a, ports_changed) catch return false;
    for (said.ports orelse &.{}) |held| if (held.port == port) {
        seen.* = true;
        return false;
    };
    return seen.* and std.mem.eql(u8, said.status, "ok");
}

/// The Forwarding toast's buttons.
pub const copy_link: u32 = 1;
pub const close_forward: u32 = 2;

/// "Forwarding localhost:5173" for a link, or "Forwarding <HOST:PORT>"
/// for Forward Port, with the link it opens on and its two buttons.
pub fn forwarding(pid: i32, to: []const u8, printed: []const u8, buf: []u8) Toast {
    const half = buf.len / 2;
    const title = if (isLink(to))
        std.fmt.bufPrint(buf[0..half], "Forwarding localhost:{d}", .{ownPort(to)}) catch "Forwarding"
    else
        std.fmt.bufPrint(buf[0..half], "Forwarding {s}", .{to}) catch "Forwarding";
    const body = std.fmt.bufPrint(buf[half..], "{s} opens on this computer. Close the forward from its row in the sidebar.", .{origin(printed)}) catch "";
    return .{ .key = .{ .forward = pid }, .icon = .link, .title = title, .body = body, .buttons = .{ .{ .label = "Copy Link", .id = copy_link }, .{ .label = "Close Forward", .id = close_forward } } };
}

/// A forward that didn't start: a link's or Forward Port's.
pub fn failed(to: []const u8, body: []const u8) Toast {
    return .{ .key = .{ .forward_failed = 0 }, .kind = .@"error", .icon = .@"error", .title = if (isLink(to)) "Couldn't forward link" else "Couldn't forward port", .body = body };
}

pub const Why = union(enum) { late, ended: []const u8, no_rex, not_run, no_tunnel };

pub const Ask = struct {
    host: store.HostKey,
    session: api.SessionId,
    target: []const u8,
    url: ?[]const u8 = null,
    bind: []const u8 = "127.0.0.1",
    sign_in: ?forward.SignIn = null,

    pub fn dupe(self: Ask, a: std.mem.Allocator) error{OutOfMemory}!Ask {
        const to = try a.dupe(u8, self.target);
        errdefer a.free(to);
        const url = if (self.url) |link| try a.dupe(u8, link) else null;
        errdefer if (url) |link| a.free(link);
        return .{ .host = self.host, .session = self.session, .target = to, .url = url, .bind = try a.dupe(u8, self.bind), .sign_in = self.sign_in };
    }

    pub fn free(self: Ask, a: std.mem.Allocator) void {
        a.free(self.target);
        if (self.url) |link| a.free(link);
        a.free(self.bind);
    }
};

pub const try_again: u32 = 1;

const taken_here = ": bind: address already in use";

pub fn notStarted(a: std.mem.Allocator, n: i32, host: []const u8, ask: Ask, why: Why) error{OutOfMemory}!Toast {
    const port = ownPort(ask.target);
    const signing_in = ask.sign_in != null;
    const reason: []const u8 = switch (why) {
        .late => std.fmt.comptimePrint("rex didn’t answer within {d} seconds", .{forward.listen_within_ms / 1000}),
        .ended => |line| if (line.len == 0) "rex stopped before it was ready" else try std.fmt.allocPrint(a, "it failed. rex says: “{s}”", .{line}),
        .no_rex => "the rex command isn’t on PATH",
        .not_run => "the rex command couldn’t be started",
        .no_tunnel => try std.fmt.allocPrint(a, "{s} isn’t connected", .{host}),
    };
    const said: struct { title: []const u8, body: []const u8 } = if (signing_in) .{
        .title = try std.fmt.allocPrint(a, "Couldn’t open a sign-in page from {s}", .{host}),
        .body = if (why == .ended and std.mem.endsWith(u8, why.ended, taken_here))
            try std.fmt.allocPrint(a, "A program on {s} asked you to sign in. The sign-in needs port {d} on this computer, but something else is using it. Close that, then try again.", .{ host, port })
        else
            try std.fmt.allocPrint(a, "A program on {s} asked you to sign in. nom was connecting this computer to it, but {s}. Try again, or start the sign-in again in its pane.", .{ host, reason }),
    } else if (isLink(ask.target)) .{
        .title = try std.fmt.allocPrint(a, "Couldn’t open localhost:{d} from {s}", .{ port, host }),
        .body = try std.fmt.allocPrint(a, "nom was connecting this computer to that page on {s}, but {s}. Ctrl+click it to try again.", .{ host, reason }),
    } else .{
        .title = try std.fmt.allocPrint(a, "Couldn’t forward port {d} from {s}", .{ port, host }),
        .body = try std.fmt.allocPrint(a, "nom was making that port reachable from this computer through {s}, but {s}. Choose Forward Port… to try again.", .{ host, reason }),
    };
    return .{ .key = .{ .forward_failed = n }, .kind = .@"error", .icon = .@"error", .title = said.title, .body = said.body, .fold = .shut, .buttons = .{ if (signing_in) .{ .label = "Try Again", .id = try_again } else null, null }, .again = if (signing_in) ask else null };
}

/// A link forward's target names its scheme; Forward Port's is HOST:PORT.
pub fn isLink(to: []const u8) bool {
    return std.mem.indexOf(u8, to, "://") != null;
}

/// A target's own port, the one its forward listens on first: both kinds
/// of target end in ":PORT".
pub fn ownPort(to: []const u8) u16 {
    const colon = std.mem.lastIndexOfScalar(u8, to, ':') orelse return 0;
    return std.fmt.parseInt(u16, to[colon + 1 ..], 10) catch 0;
}

/// Whether a child that ended before it listened is followed by one on a
/// free port: it asked for its own port, and rex refused that port here, its
/// last stderr line ending in one of these. Permission denied falls back too.
/// A free-port child is never followed.
pub fn freePortNext(asked: u16, why: []const u8) bool {
    if (asked == 0) return false;
    for ([_][]const u8{ taken_here, ": bind: permission denied" }) |refused| if (std.mem.endsWith(u8, why, refused)) return true;
    return false;
}

pub fn route(buf: []u8, info: api.TunnelInfo) []const u8 {
    const dial = std.mem.eql(u8, info.flavor, "dial");
    const from = if (dial) info.client_address else info.address;
    const to = if (dial) info.target else info.client_target;
    if (from.len == 0) return "";
    return std.fmt.bufPrint(buf, "{s} \u{2192} {s}", .{ from, to }) catch "";
}

/// A forward this run's `rex forward open` child runs: the port it printed,
/// on the host whose key's text is `host`.
pub const Own = struct { host: []const u8, session: api.SessionId, port: u16 };

pub const Standing = enum { mine, orphaned, hidden };

/// A tunnel block as `standing` reads it. `last_owner_here`: its last
/// owner is still on the server, or the server's clients aren't known yet.
/// `from_here`: its carrier, its owner or else its last owner, is a client
/// labelled with this computer's hostname.
pub const Tunnel = struct {
    /// The text of the host's key, as Own's.
    host: []const u8,
    session: api.SessionId,
    owner: ?api.ClientId,
    info: ?*const api.TunnelInfo,
    last_owner_here: bool,
    from_here: bool,
};

/// A forward is the desk's when it is carried from this computer, as rex's
/// CLI tells "from this machine" by its carrier's label, the hostname
/// (rex doesn't document it), at a port this run's child printed.
pub fn standing(t: Tunnel, own: []const Own) Standing {
    const info = t.info orelse return .hidden;
    if (t.from_here) if (loopbackPort(info.client_address)) |port| for (own) |o| {
        if (o.port == port and o.session.eql(t.session) and std.mem.eql(u8, o.host, t.host)) return .mine;
    };
    if (t.owner != null) return .hidden;
    if (info.last_owner != null and t.last_owner_here) return .hidden;
    return .orphaned;
}

/// The port of a client_address on this computer's loopback.
pub fn loopbackPort(address: []const u8) ?u16 {
    const colon = std.mem.lastIndexOfScalar(u8, address, ':') orelse return null;
    const host = address[0..colon];
    for ([_][]const u8{ "127.0.0.1", "[::1]", "::1", "localhost" }) |lo| {
        if (std.mem.eql(u8, host, lo)) return std.fmt.parseInt(u16, address[colon + 1 ..], 10) catch null;
    }
    return null;
}

test "a forward is the desk's by the port its child printed, hidden while another client has it, else orphaned; Forward Port's text is a target, its sheet says why it can't forward and when Forward is lit, and its box lists what programs listen on as what you would type, lowest port first, the ones already forwarded marked" {
    const s = api.testId(api.SessionId, 1);
    const other = api.testId(api.SessionId, 2);
    const nine = api.testId(api.ClientId, 9);
    const own = [_]Own{.{ .host = "box", .session = s, .port = 41183 }};
    const at_own: api.TunnelInfo = .{ .flavor = "dial", .client_address = "127.0.0.1:41183", .target = "db:5432" };
    const at_own_v6: api.TunnelInfo = .{ .flavor = "dial", .client_address = "[::1]:41183" };
    const elsewhere: api.TunnelInfo = .{ .flavor = "dial", .client_address = "127.0.0.1:50000", .last_owner = nine };
    const far_at_own_port: api.TunnelInfo = .{ .flavor = "dial", .client_address = "10.0.0.2:41183" };
    const no_last: api.TunnelInfo = .{ .flavor = "dial" };
    const away_at_own: api.TunnelInfo = .{ .flavor = "dial", .client_address = "127.0.0.1:41183", .last_owner = nine };
    const Case = struct { owner: ?api.ClientId = null, info: ?*const api.TunnelInfo, here: bool = false, from_here: bool = true, host: []const u8 = "box", session: ?api.SessionId = null, want: Standing };
    const cases = [_]Case{
        // 1: the desk's, whoever owns it now, reconnecting (no owner) too.
        .{ .owner = nine, .info = &at_own, .want = .mine },
        .{ .info = &at_own_v6, .want = .mine },
        // An own port in another session or host, or not on loopback, isn't.
        .{ .owner = nine, .info = &at_own, .session = other, .want = .hidden },
        .{ .owner = nine, .info = &at_own, .host = "far", .want = .hidden },
        .{ .info = &far_at_own_port, .want = .orphaned },
        // Another computer's at nom's port, such as Rex.app's, live or away.
        .{ .owner = nine, .info = &at_own, .from_here = false, .want = .hidden },
        .{ .info = &away_at_own, .here = true, .from_here = false, .want = .hidden },
        .{ .info = &away_at_own, .from_here = false, .want = .orphaned },
        // 3: away: its last owner is still on the server.
        .{ .info = &elsewhere, .here = true, .want = .hidden },
        // 4: orphaned: no last owner, or it has left.
        .{ .info = &no_last, .here = true, .want = .orphaned },
        // 5, 6: tunnel.info hasn't answered.
        .{ .info = null, .want = .hidden },
    };
    for (cases, 0..) |case, i| {
        const got = standing(.{ .host = case.host, .session = case.session orelse s, .owner = case.owner, .info = case.info, .last_owner_here = case.here, .from_here = case.from_here }, &own);
        errdefer std.debug.print("case {d}\n", .{i});
        try std.testing.expectEqual(case.want, got);
    }

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("localhost:3000", target(&buf, " 3000 ").?);
    try std.testing.expectEqualStrings("db:5432", target(&buf, "db:5432").?);
    for ([_][]const u8{ "", "0", "70000", ":80", "a:b:c", "8080:localhost:80", "[::1]:80", "a b:80" }) |bad| {
        errdefer std.debug.print("{s}\n", .{bad});
        try std.testing.expect(target(&buf, bad) == null);
    }

    try std.testing.expectEqualStrings(needs_rex, refusal(&buf, false, true, "studio").?);
    try std.testing.expect(portCheck(&buf, "8080", true, true, "studio").ready);
    try std.testing.expect(!portCheck(&buf, "8080", true, false, "studio").ready);
    try std.testing.expect(!portCheck(&buf, "x", true, true, "studio").ready);
    try std.testing.expect(portCheck(&buf, "x", true, true, "studio").malformed);
    try std.testing.expect(!portCheck(&buf, "", true, true, "studio").malformed);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var studio = "box".*;
    var dialled = "localhost:5173".*;
    var made: forward.Forwards = .{ .alloc = a };
    try made.children.append(a, .{ .pid = 1, .host = &studio, .session = s, .target = &dialled, .listen = 5173, .out = 10, .err = 11, .started_ms = 0 });
    const replies = [_][]const u8{
        \\{"status":"ok","ports":[
        \\{"port":8000,"address":"0.0.0.0","protocol":"tcp","pid":3},
        \\{"port":3000,"address":"127.0.0.2","protocol":"tcp","pid":1},
        \\{"port":5173,"address":"::1","protocol":"tcp","pid":2},
        \\{"port":5173,"address":"127.0.0.1","protocol":"tcp","pid":9},
        \\{"port":53,"address":"127.0.0.1","protocol":"udp","pid":1},
        \\{"port":9000,"address":"127.0.0.2","protocol":"tcp","pid":4},
        \\{"port":7000,"address":"2001:db8::7","protocol":"tcp"},
        \\{"port":7001,"address":"fe80::1%1","protocol":"tcp"},
        \\{"port":7002,"address":"studio","protocol":"tcp"},
        \\{"port":7003,"address":"::","protocol":"tcp"},
        \\{"port":0,"address":"127.0.0.1","protocol":"tcp"}],
        ++ "\"processes\":[{\"pid\":1,\"name\":\"node\"},{\"pid\":2,\"name\":\"vite\"},{\"pid\":3,\"name\":\"python3\",\"argv0\":\"/usr/bin/python3\"},{\"pid\":4,\"name\":\"cad\u{202e}dy\\t\"}]}",
        "",
        \\{"status":"partial","truncated":true,"id":4,"ports":[{"port":3000,"address":"::","protocol":"tcp","pid":5}],"processes":[{"pid":5,"name":"deno"}]}
        ,
    };
    const listed = try portRows(a, &replies, &made, "box", s);
    const Listed = struct { title: []const u8, name: []const u8 = "", chord: []const u8 = "" };
    const want = [_]Listed{
        .{ .title = "3000", .name = "deno" },
        .{ .title = "127.0.0.2:3000", .name = "node" },
        .{ .title = "5173", .name = "vite", .chord = "Forwarded" },
        .{ .title = "7003" },
        .{ .title = "8000", .name = "python3" },
        .{ .title = "127.0.0.2:9000", .name = "caddy" },
    };
    try std.testing.expectEqual(want.len, listed.len);
    for (want, listed) |row, item| {
        errdefer std.debug.print("{s}\n", .{row.title});
        try std.testing.expectEqualStrings(row.title, item.title);
        try std.testing.expectEqualStrings(row.name, item.dim);
        try std.testing.expectEqualStrings(row.name, item.words);
        try std.testing.expectEqualStrings(row.chord, item.chord);
    }
}

test "a localhost link's forward: its child's target, the link opened through it, and the toasts; a sign-in forward's target, where it listens, and when it is over" {
    const Row = struct { url: []const u8, target: ?[]const u8 = null, bad_port: bool = false, printed: []const u8 = "", opens: []const u8 = "" };
    const rows = [_]Row{
        .{ .url = "http://localhost:3000/a/b?q=1#f", .target = "http://localhost:3000", .printed = "http://localhost:42239", .opens = "http://localhost:42239/a/b?q=1#f" },
        .{ .url = "http://127.0.0.2:8000", .target = "http://127.0.0.2:8000", .printed = "http://127.0.0.2:40001/", .opens = "http://127.0.0.2:40001" },
        .{ .url = "http://0.0.0.0:8000?x", .target = "http://127.0.0.1:8000", .printed = "http://127.0.0.1:40002", .opens = "http://127.0.0.1:40002?x" },
        .{ .url = "http://[::1]:5173/", .target = "http://[::1]:5173", .printed = "http://[::1]:40003", .opens = "http://[::1]:40003/" },
        .{ .url = "http://[::]:5173/", .target = "http://[::1]:5173" },
        .{ .url = "https://localhost/x", .target = "https://localhost:443", .printed = "https://localhost:40004", .opens = "https://localhost:40004/x" },
        .{ .url = "http://localhost/", .target = "http://localhost:80" },
        .{ .url = "http://user:pw@localhost:9/", .target = "http://localhost:9" },
        .{ .url = "HTTP://LOCALHOST:7/", .target = "http://LOCALHOST:7" },
        .{ .url = "http://127.0.0.256/", .target = null },
        .{ .url = "http://localhost:0/", .bad_port = true },
        .{ .url = "http://localhost:99999/", .bad_port = true },
        .{ .url = "http://localhost:+80/", .bad_port = true },
        .{ .url = "http://example.com:99999/", .target = null },
        .{ .url = "ftp://localhost:21/", .target = null },
    };
    const a = std.testing.allocator;
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row.url});
        var tb: [64]u8 = undefined;
        const got = linkTarget(row.url);
        try std.testing.expectEqual(row.bad_port, std.meta.isError(got));
        const lt = (got catch continue) orelse {
            try std.testing.expect(row.target == null);
            continue;
        };
        try std.testing.expectEqualStrings(row.target.?, childTarget(&tb, lt).?);
        try std.testing.expectEqual(lt.port, ownPort(childTarget(&tb, lt).?));
        if (row.printed.len == 0) continue;
        const opens = try rewrite(a, row.printed, row.url, lt);
        defer a.free(opens);
        try std.testing.expectEqualStrings(row.opens, opens);
    }

    var buf: [512]u8 = undefined;
    const link = forwarding(7, "http://localhost:5173", "http://localhost:42239/a?q", &buf);
    try std.testing.expectEqualStrings("Forwarding localhost:5173", link.title);
    try std.testing.expectEqualStrings("http://localhost:42239 opens on this computer. Close the forward from its row in the sidebar.", link.body);
    try std.testing.expect(link.key.eql(.{ .forward = 7 }));
    try std.testing.expectEqualStrings("Copy Link", link.buttons[0].?.label);
    try std.testing.expectEqualStrings("Close Forward", link.buttons[1].?.label);
    try std.testing.expectEqual(@as(?u64, toasts.info_button_ms), toasts.lifetime(link));
    try std.testing.expectEqualStrings("Forwarding db:5432", forwarding(8, "db:5432", "http://localhost:42705", &buf).title);
    try std.testing.expectEqualStrings("Couldn't forward link", failed("http://localhost:99999", bad_port).title);
    const port = failed("", needs_rex);
    try std.testing.expectEqualStrings("Couldn't forward port", port.title);
    try std.testing.expectEqual(@as(?u64, null), toasts.lifetime(port));

    var told_arena = std.heap.ArenaAllocator.init(a);
    defer told_arena.deinit();
    const signing_in: forward.SignIn = .{ .block = null, .seen = true };
    const Told = struct { to: []const u8, why: Why, sign_in: ?forward.SignIn = null, title: []const u8, body: []const u8 };
    for ([_]Told{
        .{ .to = "http://localhost:54545", .why = .{ .ended = "Error: listen tcp 127.0.0.1:54545: bind: address already in use" }, .sign_in = signing_in, .title = "Couldn’t open a sign-in page from studio", .body = "A program on studio asked you to sign in. The sign-in needs port 54545 on this computer, but something else is using it. Close that, then try again." },
        .{ .to = "http://localhost:54545", .why = .late, .sign_in = signing_in, .title = "Couldn’t open a sign-in page from studio", .body = "A program on studio asked you to sign in. nom was connecting this computer to it, but rex didn’t answer within 30 seconds. Try again, or start the sign-in again in its pane." },
        .{ .to = "http://localhost:80", .why = .{ .ended = "Error: listen tcp 127.0.0.1:80: bind: permission denied" }, .sign_in = signing_in, .title = "Couldn’t open a sign-in page from studio", .body = "A program on studio asked you to sign in. nom was connecting this computer to it, but it failed. rex says: “Error: listen tcp 127.0.0.1:80: bind: permission denied”. Try again, or start the sign-in again in its pane." },
        .{ .to = "http://localhost:3000", .why = .{ .ended = "" }, .title = "Couldn’t open localhost:3000 from studio", .body = "nom was connecting this computer to that page on studio, but rex stopped before it was ready. Ctrl+click it to try again." },
        .{ .to = "https://localhost:443", .why = .no_rex, .title = "Couldn’t open localhost:443 from studio", .body = "nom was connecting this computer to that page on studio, but the rex command isn’t on PATH. Ctrl+click it to try again." },
        .{ .to = "db:5432", .why = .not_run, .title = "Couldn’t forward port 5432 from studio", .body = "nom was making that port reachable from this computer through studio, but the rex command couldn’t be started. Choose Forward Port… to try again." },
        .{ .to = "localhost:8080", .why = .no_tunnel, .title = "Couldn’t forward port 8080 from studio", .body = "nom was making that port reachable from this computer through studio, but studio isn’t connected. Choose Forward Port… to try again." },
    }) |row| {
        errdefer std.debug.print("{s} {t}\n", .{ row.to, row.why });
        const t = try notStarted(told_arena.allocator(), 7, "studio", .{ .host = @fromBackingInt(1), .session = api.testId(api.SessionId, 1), .target = row.to, .sign_in = row.sign_in }, row.why);
        try std.testing.expectEqualStrings(row.title, t.title);
        try std.testing.expectEqualStrings(row.body, t.body);
        try std.testing.expectEqualStrings(if (row.sign_in != null) "Try Again" else "", if (t.buttons[0]) |b| b.label else "");
        try std.testing.expectEqual(@as(?u64, null), toasts.lifetime(t));
    }
    // rex refused the own port here: one child on a free port follows, once.
    const busy = "Error: listening for -L 127.0.0.1:3000:localhost:3000: streamrelay: listen tcp 127.0.0.1:3000: bind: address already in use";
    try std.testing.expect(freePortNext(3000, busy));
    try std.testing.expect(freePortNext(80, "Error: listening for -L 127.0.0.1:80:localhost:80: streamrelay: listen tcp 127.0.0.1:80: bind: permission denied"));
    try std.testing.expect(!freePortNext(0, busy));
    try std.testing.expect(!freePortNext(3000, "connection refused"));
    try std.testing.expect(!freePortNext(3000, ""));
    var pb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Type a port on box, such as 8080", placeholder(&pb, "box"));
    try std.testing.expectEqualStrings("Open a session on box to add a forward.", noSession(&pb, "box"));

    const Sign = struct { to: SignIn, target: ?[]const u8, bind: []const u8 = "127.0.0.1" };
    for ([_]Sign{
        .{ .to = .{ .port = 8767, .host = "127.0.0.1", .address = "::1" }, .target = "http://[::1]:8767" },
        .{ .to = .{ .port = 8767, .host = "::1", .address = "::1" }, .target = "http://[::1]:8767", .bind = "::1" },
        .{ .to = .{ .port = 80, .host = "127.0.0.2", .address = "0.0.0.0" }, .target = "http://127.0.0.1:80", .bind = "127.0.0.2" },
        .{ .to = .{ .port = 9999 }, .target = "http://localhost:9999" },
        .{ .to = .{ .port = 5, .host = "localhost", .address = "10.0.0.4" }, .target = "http://localhost:5" },
        .{ .to = .{ .port = 5, .host = "example.com" }, .target = null },
        .{ .to = .{ .port = 0 }, .target = null },
    }) |row| {
        errdefer std.debug.print("{s}:{d}\n", .{ row.to.host, row.to.port });
        var tb: [64]u8 = undefined;
        const got = signInTarget(&tb, row.to);
        if (row.target) |want| try std.testing.expectEqualStrings(want, got.?) else try std.testing.expect(got == null);
        try std.testing.expectEqualStrings(row.bind, signInBind(row.to.host));
    }

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const parse = std.json.parseFromSliceLeaky;
    const listening = try parse(std.json.Value, aa, "{\"status\":\"ok\",\"ports\":[{\"port\":8765,\"address\":\"127.0.0.1\",\"pid\":7}]}", .{});
    const gone = try parse(std.json.Value, aa, "{\"status\":\"ok\",\"ports\":[],\"processes\":[]}", .{});
    const unsure = try parse(std.json.Value, aa, "{\"status\":\"partial\",\"ports\":[]}", .{});
    var seen = false;
    try std.testing.expect(!signInOver(aa, gone, 8765, &seen));
    try std.testing.expect(!signInOver(aa, listening, 8765, &seen));
    try std.testing.expect(!signInOver(aa, unsure, 8765, &seen));
    try std.testing.expect(signInOver(aa, gone, 8765, &seen));
}
