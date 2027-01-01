//! A host's stage, up, connecting, reconnecting, failed or paused, from its link's state; its trouble in words, Rex.app's where it has them, the notice on a pane whose host isn't up, what a question from ssh asks, when it is too old to answer into, whether the box a press waits for opens, what a question's box does next and the words that say so, its row's pill, when the window offers to start the local server, the own server's socket and the command that starts it, what Settings asks ssh-add about the ssh agent and says of it, Settings › Remote Hosts' rows and the order a drop gives them, and a host row's menu.
const std = @import("std");
const store = @import("store.zig");
const actions = @import("actions.zig");
const endpoint = @import("../rex/endpoint.zig");
const toasts = @import("toasts.zig");
const Item = @import("palette.zig").Item;

/// What a host that can't be reached says, in its popover and on the
/// window's status page.
pub const Trouble = struct {
    title: []const u8,
    body: []const u8,
    detail: []const u8 = "",
    /// When it went down, for nom's "Since HH:MM" line.
    since_wall_ms: ?i64 = null,
    retry: bool = false,
    page_title: []const u8 = "",
    page_icon: [:0]const u8 = "",
    trying: bool = false,
    start: bool = false,
    details: [:0]const u8 = "",
};

pub const Stage = enum { up, paused, connecting, reconnecting, failed };

pub fn flagOf(at: Stage) []const u8 {
    return switch (at) {
        .connecting => "Connecting\u{2026}",
        .reconnecting => "Reconnecting\u{2026}",
        .failed => "Couldn\u{2019}t connect",
        .up, .paused => "",
    };
}

pub fn stage(h: *const store.Host) Stage {
    return switch (h.conn) {
        .up => .up,
        .paused => .paused,
        .connecting => .connecting,
        .down => |d| if (d.failed and h.question == null and !loginTold(h)) .failed else if (h.ever_up) .reconnecting else .connecting,
    };
}

pub const login_notice_after_ns = 2 * std.time.ns_per_s;
pub const question_stale_after_ns = 90 * std.time.ns_per_s;
pub const login_title = "This Host Is Waiting";
pub const login_details = "Details\u{2026}";

fn loginTold(h: *const store.Host) bool {
    return if (h.login) |login| login.told else false;
}

pub fn noticeDue(h: *store.Host, now_ns: u64) bool {
    const told = if (h.question) |*question| &question.told else if (h.login) |*login| due: {
        if (now_ns -| login.since_ns < login_notice_after_ns) return false;
        break :due &login.told;
    } else return false;
    defer told.* = true;
    return !told.*;
}

pub fn nextLoginDue(s: *const store.Store) ?u64 {
    var next: ?u64 = null;
    for (s.hosts.items) |h| if (h.question == null) if (h.login) |login| if (!login.told) {
        const at = login.since_ns + login_notice_after_ns;
        next = @min(next orelse at, at);
    };
    return next;
}

fn loginLine(text: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const said = std.mem.trim(u8, std.mem.trimStart(u8, line, "# "), " ");
        if (said.len > 0) return said;
    }
    return "";
}

pub fn stale(q: *const store.Question, asleep_now_ns: u64) bool {
    return asleep_now_ns -| q.asked_ns >= question_stale_after_ns;
}

pub const Awaited = enum { keep, open, drop };

pub fn awaited(h: *const store.Host, boxed: bool) Awaited {
    if (h.question != null) return if (boxed) .drop else .open;
    if (h.login != null) return .drop;
    return switch (h.conn) {
        .up, .paused => .drop,
        .connecting => .keep,
        .down => |d| if (d.retried == h.link.line.retries.load(.acquire)) .drop else .keep,
    };
}

pub const Asks = enum { password, passphrase, host_key, server, ssh };

pub fn asksOf(confirms: bool, text: []const u8, whole: bool) Asks {
    if (std.mem.startsWith(u8, text, "(")) return .server;
    const fingerprint = std.mem.indexOf(u8, text, "SHA256:") orelse std.mem.indexOf(u8, text, "MD5:");
    if (confirms and whole and fingerprint != null and std.mem.startsWith(u8, text, "The authenticity of host '")) return .host_key;
    if (whole and std.mem.startsWith(u8, text, "Enter passphrase for key '")) return .passphrase;
    return if (whole and passwordLogin(text) != null) .password else .ssh;
}

fn passwordLogin(text: []const u8) ?[]const u8 {
    const login = std.mem.cutSuffix(u8, text, "'s password:") orelse return null;
    const at = std.mem.lastIndexOfScalar(u8, login, '@') orelse return null;
    return if (at == 0 or at + 1 == login.len or std.mem.indexOfAny(u8, login, " \n") != null) null else login;
}

fn askedAgain(q: *const store.Question) ?[]const u8 {
    return switch (q.why) {
        .first => null,
        .wrong_answer => switch (q.asks) {
            .password => "That password didn\u{2019}t work.",
            .passphrase => "That passphrase didn\u{2019}t work.",
            .host_key, .server, .ssh => "That answer didn\u{2019}t work.",
        },
        .timed_out => switch (q.asks) {
            .password => "The login timed out. Enter the password again.",
            .passphrase => "The login timed out. Enter the passphrase again.",
            .host_key => "The login timed out. Trust its host key again.",
            .server, .ssh => "The login timed out. Answer the question again.",
        },
        .dropped => switch (q.asks) {
            .password => "The connection dropped. Enter the password again.",
            .passphrase => "The connection dropped. Enter the passphrase again.",
            .host_key => "The connection dropped. Trust its host key again.",
            .server, .ssh => "The connection dropped. Answer the question again.",
        },
    };
}

const trust_line = "Trust its host key to keep connecting.";

fn wants(a: std.mem.Allocator, h: *const store.Host, q: *const store.Question) ![]const u8 {
    switch (q.asks) {
        .password => return std.fmt.allocPrint(a, "Enter the password for {s}.", .{passwordLogin(q.text).?}),
        .passphrase => {
            const key = q.text[std.mem.indexOfScalar(u8, q.text, '\'').? + 1 ..];
            return std.fmt.allocPrint(a, "Enter the passphrase for {s}.", .{key[0 .. std.mem.lastIndexOfScalar(u8, key, '\'') orelse key.len]});
        },
        .host_key => return trust_line,
        .server, .ssh => return std.fmt.allocPrint(a, "Answer the question from ssh for {s}.", .{h.name}),
    }
}

pub const AnswerBox = struct { placeholder: []const u8, note: []const u8 };
pub const BoxPart = enum { asking, signing_in };

pub fn answerBox(a: std.mem.Allocator, h: *const store.Host, q: *const store.Question, part: BoxPart) !AnswerBox {
    const login = if (q.asks == .password) passwordLogin(q.text).? else "";
    const user = if (std.mem.lastIndexOfScalar(u8, login, '@')) |at| login[0..at] else endpoint.sshUser(q.address);
    const again = askedAgain(q);
    const note = try std.mem.concat(a, u8, &.{
        "Sign in to ",
        h.name,
        if (user != null) " as " else "",
        user orelse "",
        ".",
        if (again != null) "\n" else "",
        if (part == .asking) again orelse "" else "",
        if (q.asks == .password) "" else "\n\n",
        if (q.asks == .server) h.name else if (q.asks == .ssh) "ssh" else "",
        if (q.asks == .server or q.asks == .ssh) " asks:\n" else "",
        if (q.asks == .password) "" else q.text,
    });
    return .{ .note = note, .placeholder = if (part == .signing_in) "Signing in\u{2026}" else switch (q.asks) {
        .password => "Password",
        .passphrase => "Passphrase",
        .host_key => login_title,
        .server, .ssh => "Answer",
    } };
}

pub const BoxNext = enum { keep, ask, login, close, lapse };

pub fn boxNext(h: *const store.Host, asking: ?u32) BoxNext {
    if (asking) |serial| return if (h.question != null and h.question.?.serial == serial) .keep else .lapse;
    if (h.question != null) return .ask;
    if (loginTold(h)) return .login;
    return switch (stage(h)) {
        .up => .close,
        .failed, .paused => .lapse,
        .connecting, .reconnecting => .keep,
    };
}

pub const cancel_chord = "Ctrl+Shift+.";
pub const host_key_rows = [_]Item{ .{ .title = "Trust and Connect" }, .{ .title = "Cancel", .chord = cancel_chord } };

pub const Pill = enum {
    none,
    sign_in,
    answer,
    retry,

    pub fn label(self: Pill) [:0]const u8 {
        return switch (self) {
            .none => "",
            .sign_in => "Sign In\u{2026}",
            .answer => "Answer\u{2026}",
            .retry => "Retry",
        };
    }
};

pub fn pillOf(h: *const store.Host) Pill {
    if (h.question) |q| return if (q.asks == .host_key) .answer else .sign_in;
    return if (stage(h) == .failed and offersRetry(&h.conn.down) and h.troubleTry() == .ssh) .retry else .none;
}

pub fn waitNotice(h: *const store.Host) ?toasts.Toast {
    if (h.question) |*q| return .{ .key = .{ .host_waiting = h.handle }, .icon = .key, .title = h.name, .body = askedAgain(q) orelse switch (q.asks) {
        .password => "Waiting for a password",
        .host_key => trust_line,
        .passphrase, .server, .ssh => "Waiting for an answer",
    }, .buttons = .{ .{ .label = "Answer", .id = 1 }, null }, .stays = true };
    if (!loginTold(h)) return null;
    return .{ .key = .{ .host_waiting = h.handle }, .icon = .spinner, .title = h.name, .body = loginLine(h.login.?.text), .buttons = .{ .{ .label = login_details, .id = 1 }, null }, .stays = true };
}

pub const dropped_body = "The connection dropped. Sessions stay open while nom reconnects.";
pub const keeps_trying = "nom keeps trying in the background.";
pub const update_server = "Update the server to reconnect.";

pub const cant_connect_icon = "nom-host-cant-connect-symbolic";
pub const key_icon = "nom-key-symbolic";

pub fn trouble(a: std.mem.Allocator, h: *const store.Host, address: []const u8, start: Start) !?Trouble {
    const own = h.listed_id.len == 0;
    if (own and h.conn != .up) switch (start) {
        .given, .idle => {},
        .running, .waiting => return .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_waiting },
        .failed => |said| return .{ .title = no_server_title, .page_title = no_server_title, .body = try std.fmt.allocPrint(a, "{s}\n\n{s}", .{ no_server_body, said }), .start = true },
    };
    if (h.question) |*q| {
        const title = try std.fmt.allocPrint(a, "{s} Needs Your Answer", .{h.name});
        const line = try wants(a, h, q);
        const again = askedAgain(q);
        return .{ .title = title, .page_title = title, .page_icon = key_icon, .body = again orelse line, .detail = if (again != null) line else "", .details = if (h.beenUp()) pillOf(h).label() else "Finish Setup\u{2026}" };
    }
    if (loginTold(h)) {
        const title = try std.fmt.allocPrint(a, "{s} to {s}", .{ if (h.ever_up) "Reconnecting" else "Connecting", if (own) "Rex Server" else h.name });
        return .{ .title = title, .page_title = title, .body = loginLine(h.login.?.text), .trying = true, .details = login_details };
    }
    const d = switch (h.conn) {
        .down => |*held| held,
        .connecting, .up, .paused => return null,
    };
    if (own and start == .idle and d.reason == .refused) return .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body, .start = true };
    const name = h.name;
    const at = stage(h);
    switch (at) {
        .up, .paused, .connecting, .failed => {},
        .reconnecting => {
            const title = try std.fmt.allocPrint(a, "Reconnecting to {s}", .{if (own) "Rex Server" else name});
            return .{ .title = title, .page_title = title, .body = dropped_body, .since_wall_ms = d.since_wall_ms, .retry = true, .trying = true };
        },
    }
    const trying = at == .connecting;
    var t: Trouble = .{ .title = "", .body = "", .since_wall_ms = if (trying) null else d.since_wall_ms, .retry = offersRetry(d), .trying = trying };
    t.title = if (trying) (try connecting(a, h)).title else if (own) no_server_title else try std.fmt.allocPrint(a, "Couldn\u{2019}t connect to {s}", .{name});
    t.page_title = if (trying or own) t.title else try std.fmt.allocPrint(a, "{s} Connect to {s}", .{ if (std.mem.startsWith(u8, address, "ssh://")) "Couldn\u{2019}t" else "Can\u{2019}t", name });
    t.page_icon = if (trying or own) "" else cant_connect_icon;
    t.body = if (own and d.reason != .incompatible) switch (d.reason) {
        .refused, .host_closed => no_server_body,
        else => try std.fmt.allocPrint(a, "nom couldn\u{2019}t talk to the Rex Server: {s}.", .{d.reason.phrase()}),
    } else switch (d.reason) {
        .unknown_host => try std.fmt.allocPrint(a, "Couldn\u{2019}t find {s}. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry.", .{name}),
        .no_route => try std.fmt.allocPrint(a, "This device is offline. Restore your network connection, then retry connecting to {s}.", .{name}),
        .refused, .host_closed, .host_unreachable => if (tailnet(address))
            try std.fmt.allocPrint(a, "Couldn\u{2019}t reach {s}. This host uses Tailscale. Check that Tailscale is connected on this device and the host, and that Rex is running on the host, then retry.", .{name})
        else
            try std.fmt.allocPrint(a, "Couldn\u{2019}t reach {s}. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry.", .{name}),
        .timed_out => try std.fmt.allocPrint(a, "{s} didn\u{2019}t answer in time. Check the address, and that Rex is running on the host.", .{name}),
        .tls => try std.fmt.allocPrint(a, "Couldn\u{2019}t establish a secure connection to {s}. Check the host\u{2019}s HTTPS configuration and this device\u{2019}s date and time, then retry.", .{name}),
        .rejected => try std.fmt.allocPrint(a, "{s} rejected the connection. Check the host\u{2019}s access settings, then try again.", .{name}),
        .incompatible => "The Rex server refused the connection because it doesn\u{2019}t support the API revision nom speaks.",
        .other_host => "The address now leads to another Rex server.",
        .ssh_unreachable => "Couldn\u{2019}t reach the host. Check that it\u{2019}s turned on and connected to the same network.",
        .ssh_login => try std.fmt.allocPrint(a, "ssh couldn\u{2019}t log in to {s}. Add your key with ssh-add, then retry.", .{name}),
        .ssh_login_unfinished => try std.fmt.allocPrint(a, "The login to {s} didn\u{2019}t finish. Retry to start it again.", .{name}),
        .ssh_answer_refused => try std.fmt.allocPrint(a, "ssh couldn\u{2019}t log in to {s}. Retry to try again.", .{name}),
        .ssh_cancelled => "You canceled a question from ssh, so nom stopped connecting. Retry to answer ssh\u{2019}s questions again.",
        .ssh_host_key => try std.fmt.allocPrint(a, "ssh doesn\u{2019}t trust {s}\u{2019}s host key. Run \u{201c}ssh {s}\u{201d} in a terminal to check it, then retry.", .{ name, address }),
        .ssh_no_rex => try std.fmt.allocPrint(a, "Rex wasn\u{2019}t found on {s}. Run \u{201c}rex server install {s}\u{201d} in a terminal, then retry.", .{ name, address }),
        .ssh_no_server => try std.fmt.allocPrint(a, "Rex isn\u{2019}t running on {s}, and nom couldn\u{2019}t start it. Run \u{201c}rex server start\u{201d} there to see why, then retry.", .{name}),
        .ssh_needs_rex => "An ssh:// host needs the rex command on PATH.",
        .protocol_error, .system_error, .out_of_memory, .own_host, .ssh_failed => try std.fmt.allocPrint(a, "nom couldn\u{2019}t talk to {s}: {s}.", .{ name, d.reason.phrase() }),
    };
    // rex's reason names the side to update (rex's API reference, "API Revisions"):
    // "no common API revision: server speaks A to B, client needs C to D;
    // update the server" or "...; update the client".
    t.detail = if (d.reason == .incompatible)
        (if (std.mem.endsWith(u8, d.saidText(), "update the server")) update_server else "")
    else if (!trying and d.reason.retried()) keeps_trying else "";
    return t;
}

pub fn offersRetry(d: *const store.Conn.Down) bool {
    return d.reason != .own_host;
}

/// The status page while a host's first try is out; the own server's is
/// Rex.app's.
pub fn connecting(a: std.mem.Allocator, h: *const store.Host) !Connecting {
    return .{ .title = if (h.listed_id.len == 0) "Connecting to Rex Server\u{2026}" else try std.fmt.allocPrintSentinel(a, "Connecting to {s}", .{h.name}, 0), .spins = h.conn != .paused };
}

pub const Connecting = struct { title: [:0]const u8, spins: bool };

/// A listed host nom doesn't dial at all: why, and no Retry.
pub fn refusal(a: std.mem.Allocator, r: store.Refused) !Trouble {
    return .{ .title = try std.fmt.allocPrint(a, "Can\u{2019}t connect to {s}", .{r.label}), .body = endpoint.listedRefusal(r.why) };
}

/// The name a host is shown by: the desk's own server reads "This Computer"
/// (Rex.app says "This Mac"); its name stays what the place and
/// prefs.json key it by.
pub fn shownName(h: *const store.Host) []const u8 {
    return if (h.listed_id.len == 0) "This Computer" else h.name;
}

/// A Tailscale address: a MagicDNS name, or an address in Tailscale's
/// ranges, 100.64.0.0/10 and fd7a:115c:a1e0::/48.
pub fn tailnet(host: []const u8) bool {
    const name = std.mem.trimEnd(u8, host, ".");
    if (std.ascii.endsWithIgnoreCase(name, ".ts.net")) return true;
    const address = std.Io.net.IpAddress.parse(host, 0) catch return false;
    return switch (address) {
        .ip4 => |ip| ip.bytes[0] == 100 and ip.bytes[1] & 0xc0 == 64,
        .ip6 => |ip| std.mem.eql(u8, ip.bytes[0..6], &.{ 0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0 }),
    };
}

pub fn paneNotice(a: std.mem.Allocator, h: *const store.Host, address: []const u8, start: Start, stream_open: bool, ever_open: bool, ended: bool) !?Notice {
    if (ended) return null;
    const reconnecting: Notice = .{ .name = notice_name };
    switch (stage(h)) {
        .up => return if (ever_open and !stream_open) reconnecting else null,
        .connecting, .reconnecting => return reconnecting,
        .paused => return null,
        .failed => {},
    }
    const t = (try trouble(a, h, address, start)).?;
    return .{ .name = t.title, .tooltip = if (h.conn.down.reason == .incompatible) incompatible_tooltip else try a.dupeSentinel(u8, t.body, 0) };
}

pub const Notice = struct { name: []const u8, tooltip: ?[:0]const u8 = null, restart: ?[]const u8 = null };

pub const notice_name = "Reconnecting\u{2026}";
pub const incompatible_tooltip = "The server\u{2019}s rex version isn\u{2019}t compatible with nom.";

pub const Start = union(enum) { given, idle, running, waiting, failed: []const u8 };

pub const no_server_title = "Couldn\u{2019}t Connect to the Rex Server";
pub const no_server_body = "Rex Server isn\u{2019}t running on this computer.";
pub const no_server_waiting = "Waiting for Rex Server on this computer to start\u{2026}";
pub const start_label = "Start Rex Server";
/// What the press runs: the rex on PATH starting a server that stays up
/// when its last client leaves, on the socket the own host dials. rex exits
/// 0 once that socket serves, else non-zero with why on stderr.
pub fn startArgv(socket: [*:0]const u8) [7]?[*:0]const u8 {
    return .{ "rex", "--autostart=false", "-S", socket, "server", "start", null };
}

/// The own server's socket by rex's rule: `REX_RUNTIME_DIR` names its
/// directory, else `$XDG_RUNTIME_DIR/rex`, else
/// `~/.local/state/rex/run`, and the socket there is server.sock
/// ("Personal server: `$XDG_RUNTIME_DIR/rex/server.sock` … Without
/// `/run/user` (containers, FreeBSD): `~/.local/state/rex/run/server.sock`.
/// `REX_RUNTIME_DIR` overrides the directory"). rex's documentation doesn't say what rex
/// tests for "without /run/user": nom takes XDG_RUNTIME_DIR unset or empty.
/// An empty variable counts as unset. Null with none of the three.
pub fn ownSocket(buf: []u8, rex_runtime_dir: ?[]const u8, xdg_runtime_dir: ?[]const u8, home: ?[]const u8) ?[:0]const u8 {
    if (rex_runtime_dir) |dir| if (dir.len > 0) return std.fmt.bufPrintSentinel(buf, "unix://{s}/server.sock", .{dir}, 0) catch null;
    if (xdg_runtime_dir) |dir| if (dir.len > 0) return std.fmt.bufPrintSentinel(buf, "unix://{s}/rex/server.sock", .{dir}, 0) catch null;
    const dir = home orelse return null;
    if (dir.len == 0) return null;
    return std.fmt.bufPrintSentinel(buf, "unix://{s}/.local/state/rex/run/server.sock", .{dir}, 0) catch null;
}

pub const id_len = "host:".len + 36;

pub fn newId(buf: *[id_len]u8, now_ms: i64, random: *const [10]u8) []const u8 {
    var u: [16]u8 = undefined;
    std.mem.writeInt(u48, u[0..6], @intCast(@max(now_ms, 0) & 0xffff_ffff_ffff), .big);
    @memcpy(u[6..], random);
    u[6] = 0x70 | (u[6] & 0x0f);
    u[8] = 0x80 | (u[8] & 0x3f);
    return std.fmt.bufPrint(buf, "host:{x:0>8}-{x:0>4}-{x:0>4}-{x:0>4}-{x:0>12}", .{
        std.mem.readInt(u32, u[0..4], .big),
        std.mem.readInt(u16, u[4..6], .big),
        std.mem.readInt(u16, u[6..8], .big),
        std.mem.readInt(u16, u[8..10], .big),
        std.mem.readInt(u48, u[10..16], .big),
    }) catch unreachable;
}

pub const max_label = 64;

pub fn labelProblem(label: []const u8) ?[]const u8 {
    if (label.len == 0) return "Give the host a name.";
    if (label.len > max_label) return "A host's name is at most 64 characters.";
    if (std.ascii.isWhitespace(label[0]) or std.ascii.isWhitespace(label[label.len - 1])) return "A host's name can’t start or end with a space.";
    return null;
}

pub const address_hint = "Type the address, ssh:// login, or socket path";

pub const HostSheet = enum { edit, add };

pub const Checked = struct {
    url: ?[]const u8,
    name: ?[]const u8,
    ready: bool,

    pub fn problem(self: Checked) ?[]const u8 {
        return self.url orelse self.name;
    }
};

pub fn checkHost(sheet: HostSheet, change: Change, local: bool) Checked {
    const url = if (sheet == .add and change.url.len == 0) null else endpoint.dialProblem(change.url, local);
    const name = if (sheet == .add and change.label.len == 0) null else labelProblem(change.label);
    return .{ .url = url, .name = name, .ready = change.url.len > 0 and url == null and name == null };
}

/// The name Add Host gives an address typed as it is: its host part, or a
/// socket's file name without its extension. Cut to rex's 64 bytes.
pub fn labelOf(text: []const u8) []const u8 {
    const parsed = endpoint.parse(text) catch return text[0..@min(text.len, max_label)];
    const name = switch (parsed.tries()[0]) {
        .unix => |path| blk: {
            const base = std.fs.path.basename(path);
            break :blk if (std.fs.path.extension(base).len < base.len) base[0 .. base.len - std.fs.path.extension(base).len] else base;
        },
        .tcp => |tcp| tcp.host,
        .ssh => |address| endpoint.sshHost(address),
    };
    return name[0..@min(name.len, max_label)];
}

pub const Added = struct { id: []const u8, label: []const u8, endpoints: []const []const u8, added_from: []const u8, icon: ?[]const u8 = null };

pub fn addFields(a: std.mem.Allocator, change: Change, id: []const u8, added_from: []const u8) !Added {
    const endpoints = try a.alloc([]const u8, 1);
    endpoints[0] = try a.dupe(u8, change.url);
    const at = iconSelection(change.icon);
    return .{ .id = try a.dupe(u8, id), .label = try a.dupe(u8, if (change.label.len > 0) change.label else labelOf(change.url)), .endpoints = endpoints, .added_from = try a.dupe(u8, added_from), .icon = if (at == 0) null else icon_names[at] };
}

/// What Edit Host's sheet changes of a host: its name, its first address and
/// its icon.
pub const Change = struct { label: []const u8, url: []const u8, icon: []const u8 };

fn entryOf(parsed: std.json.Value, id: []const u8) ?std.json.ObjectMap {
    if (parsed != .object) return null;
    const list = parsed.object.get("hosts") orelse return null;
    if (list != .array) return null;
    for (list.array.items) |e| {
        if (e == .object) if (e.object.get("id")) |v| if (v == .string and std.mem.eql(u8, v.string, id)) return e.object;
    }
    return null;
}

/// What Edit Host's sheet starts with: the listed host's name, first address
/// as rex holds it, and icon. The strings are in `a`.
pub fn startOf(a: std.mem.Allocator, body: []const u8, id: []const u8) !Change {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, body, .{});
    const entry = entryOf(parsed, id) orelse return error.NoSuchHost;
    const text = struct {
        fn of(v: ?std.json.Value) []const u8 {
            return if (v) |held| (if (held == .string) held.string else "") else "";
        }
    }.of;
    const first = if (entry.get("endpoints")) |e| (if (e == .array and e.array.items.len > 0) e.array.items[0] else null) else null;
    return .{ .label = text(entry.get("label")), .url = text(first), .icon = text(entry.get("icon")) };
}

pub fn edited(a: std.mem.Allocator, body: []const u8, id: []const u8, change: Change) ![]u8 {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, body, .{});
    const entry = entryOf(parsed, id) orelse return error.NoSuchHost;
    var aw: std.Io.Writer.Allocating = .init(a);
    var json: std.json.Stringify = .{ .writer = &aw.writer };
    try json.beginObject();
    try json.objectField("host");
    try json.beginObject();
    var wrote_label = false;
    var wrote_endpoints = false;
    var wrote_icon = false;
    var it = entry.iterator();
    while (it.next()) |field| {
        const key = field.key_ptr.*;
        if (std.mem.eql(u8, key, "source") or std.mem.eql(u8, key, "updated_at")) continue;
        try json.objectField(key);
        if (std.mem.eql(u8, key, "label")) {
            wrote_label = true;
            try json.write(change.label);
        } else if (std.mem.eql(u8, key, "icon")) {
            wrote_icon = true;
            const held: []const u8 = if (field.value_ptr.* == .string) field.value_ptr.string else "";
            if (iconSelection(held) == iconSelection(change.icon)) try json.write(field.value_ptr.*) else try json.write(change.icon);
        } else if (std.mem.eql(u8, key, "endpoints")) {
            wrote_endpoints = true;
            try json.beginArray();
            try json.write(change.url);
            if (field.value_ptr.* == .array) for (field.value_ptr.array.items[@min(1, field.value_ptr.array.items.len)..]) |rest| try json.write(rest);
            try json.endArray();
        } else try json.write(field.value_ptr.*);
    }
    if (!wrote_label) {
        try json.objectField("label");
        try json.write(change.label);
    }
    if (!wrote_endpoints) {
        try json.objectField("endpoints");
        try json.write(&[_][]const u8{change.url});
    }
    if (!wrote_icon and iconSelection(change.icon) != 0) {
        try json.objectField("icon");
        try json.write(change.icon);
    }
    try json.endObject();
    try json.endObject();
    return aw.written();
}

/// The icon names rex keeps for a host, Rex.app's four, as the Edit Host sheet
/// offers them.
pub const icon_names = [_][]const u8{ "globe", "laptopcomputer", "desktopcomputer", "server.rack" };
pub const icon_titles = [_][:0]const u8{ "Globe", "Laptop", "Desktop", "Server" };

pub fn iconSelection(name: []const u8) usize {
    return for (icon_names, 0..) |held, i| {
        if (std.mem.eql(u8, held, name)) break i;
    } else 0;
}

pub fn icon(name: []const u8) [:0]const u8 {
    if (std.mem.eql(u8, name, "laptopcomputer")) return "nom-host-laptop-symbolic";
    if (std.mem.eql(u8, name, "desktopcomputer")) return "computer-symbolic";
    if (std.mem.eql(u8, name, "server.rack")) return "nom-prompt-server-symbolic";
    return "nom-prompt-globe-symbolic";
}

/// The host row's icon: the desk's own server is the laptop.
pub fn iconOf(h: *const store.Host) [:0]const u8 {
    return if (h.listed_id.len == 0) icon("laptopcomputer") else icon(h.icon);
}

/// A host as Settings › Remote Hosts lists it.
pub const PageRow = struct {
    /// rex's id for the host, which the order and the buttons name it by.
    id: []const u8,
    icon: [:0]const u8,
    name: []const u8,
    address: []const u8,
    state: enum { ok, connecting, reconnecting, couldnt_connect, paused, refused },
    button: enum { none, retry, connect },

    /// What the page says after the address, in orange.
    pub fn flag(self: PageRow) []const u8 {
        return flagOf(switch (self.state) {
            .connecting => .connecting,
            .reconnecting => .reconnecting,
            .couldnt_connect, .refused => .failed,
            .ok => .up,
            .paused => .paused,
        });
    }

    pub fn trying(self: PageRow) bool {
        return self.state == .connecting or self.state == .reconnecting;
    }
};

/// One row per host rex lists, in the sidebar's order: the ones nom dials,
/// the disconnected ones and the ones it can't dial. The own server's entry
/// in its own list, which nom doesn't dial a second time, isn't there.
pub fn pageRows(a: std.mem.Allocator, s: *const store.Store) ![]PageRow {
    var out: std.ArrayList(PageRow) = .empty;
    const own = s.ownHost();
    for (s.hosts.items) |h| if (h.listed_id.len > 0) {
        try out.append(a, .{
            .id = h.listed_id,
            .icon = icon(h.icon),
            .name = h.name,
            .address = addressText(a, own, h.listed_id),
            .state = switch (stage(h)) {
                .up => .ok,
                .connecting => .connecting,
                .reconnecting => .reconnecting,
                .failed => .couldnt_connect,
                .paused => .paused,
            },
            .button = switch (stage(h)) {
                .up => .none,
                .connecting => .none,
                .reconnecting => .retry,
                .failed => if (offersRetry(&h.conn.down)) .retry else .none,
                .paused => .connect,
            },
        });
    };
    for (s.refused.items) |r| try out.append(a, .{ .id = r.listed_id, .icon = icon(""), .name = r.label, .address = addressText(a, own, r.listed_id), .state = .refused, .button = .none });
    std.mem.sort(PageRow, out.items, s, struct {
        fn less(st: *const store.Store, x: PageRow, y: PageRow) bool {
            const rx = st.host_order.rank(x.id);
            const ry = st.host_order.rank(y.id);
            return if (rx != ry) rx < ry else store.labelBefore(x.name, y.name);
        }
    }.less);
    return out.items;
}

/// The first address rex holds of a listed host, as it wrote it.
fn addressText(a: std.mem.Allocator, own: ?*const store.Host, id: []const u8) []const u8 {
    const held = own orelse return "";
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, held.hosts_body, .{}) catch return "";
    const entry = entryOf(parsed, id) orelse return "";
    const list = entry.get("endpoints") orelse return "";
    if (list != .array or list.array.items.len == 0 or list.array.items[0] != .string) return "";
    return list.array.items[0].string;
}

/// The order of ids with `id` moved to just before `before`, or to the end
/// when none is named or it isn't listed (a drop below the last row). Dropped
/// on itself, nothing moves.
pub fn moved(a: std.mem.Allocator, ids: []const []const u8, id: []const u8, before: ?[]const u8) ![]const []const u8 {
    if (before) |b| if (std.mem.eql(u8, b, id)) return ids;
    var out: std.ArrayList([]const u8) = .empty;
    var placed = false;
    for (ids) |held| {
        if (std.mem.eql(u8, held, id)) continue;
        if (before) |b| if (std.mem.eql(u8, held, b)) {
            try out.append(a, id);
            placed = true;
        };
        try out.append(a, held);
    }
    if (!placed) try out.append(a, id);
    return out.items;
}

/// The hosts a host action offers to pick from, in the sidebar's order.
pub fn candidates(a: std.mem.Allocator, s: *const store.Store, action: actions.Action) ![]*store.Host {
    var out: std.ArrayList(*store.Host) = .empty;
    for (s.hosts.items) |h| {
        const paused = h.conn == .paused;
        const listed = h.listed_id.len > 0;
        const fits = switch (action) {
            .host_connect => paused,
            .host_switch => !paused,
            .host_disconnect => h.disconnectable(),
            else => listed,
        };
        if (fits) try out.append(a, h);
    }
    return out.items;
}

pub fn hostMenu(buf: *[actions.max_menu]actions.MenuItem, h: *const store.Host, audio: actions.MenuAudio) []const actions.MenuItem {
    const own = h.listed_id.len == 0;
    const paused = h.conn == .paused;
    return actions.present(actions.MenuItem, buf, &.{
        if (paused) null else .{ .do = .{ .action = .session_new }, .label = "New Session on Host", .icon = "nom-new-session-symbolic" },
        if (audio.microphone) |on| .{ .do = .{ .audio = .microphone }, .label = "Microphone", .icon = "audio-input-microphone-symbolic", .ticked = on, .section = 1 } else null,
        if (audio.speaker) |on| .{ .do = .{ .audio = .speaker }, .label = "Speaker", .icon = "audio-speakers-symbolic", .ticked = on, .section = 1 } else null,
        if (paused) .{ .do = .{ .action = .host_connect }, .icon = "network-transmit-receive-symbolic", .section = 2 } else if (h.disconnectable()) .{ .do = .{ .action = .host_disconnect }, .icon = "media-eject-symbolic", .section = 2 } else null,
        if (own) null else .{ .do = .{ .action = .host_edit }, .icon = "document-edit-symbolic", .section = 2 },
        if (own) null else .{ .do = .{ .action = .host_remove }, .icon = "list-remove-symbolic", .section = 3 },
    });
}

const agent_script = "test -z \"$1\" || export SSH_AUTH_SOCK=\"$1\"; export LC_ALL=C; exec timeout 60 ssh-add -l";

pub const empty_agent_exit = 1;
pub const empty_agent_says = "The agent has no identities.\n";

pub fn agentCheck(socket: ?[:0]const u8) [6]?[*:0]const u8 {
    return .{ "sh", "-c", agent_script, "sh", if (socket) |path| path.ptr else "", null };
}

pub fn agentNote(status: ?u8, said: []const u8, chosen: bool) []const u8 {
    return switch (status orelse return "") {
        empty_agent_exit => if (std.mem.eql(u8, said, empty_agent_says)) "The agent has no keys." else "",
        2 => if (chosen) "No agent at that path." else "No agent is running.",
        else => "",
    };
}

pub fn named(s: *const store.Store, text: []const u8) ?*store.Host {
    for (s.hosts.items) |h| if (std.mem.eql(u8, h.name, text) or (h.listed_id.len > 0 and std.mem.eql(u8, h.listed_id, text))) return h;
    return null;
}

const testing = std.testing;
const test_store = @import("test_store.zig");

test "the ssh agent's note says it has no keys only when ssh-add says so, or that there is no agent, worded by whether a path is set, and anything else says nothing; the path is sh's own argument, never part of its script" {
    for ([_]struct { ?u8, []const u8, bool, []const u8 }{
        .{ 0, "", false, "" },
        .{ 1, empty_agent_says, false, "The agent has no keys." },
        .{ 1, empty_agent_says, true, "The agent has no keys." },
        .{ 1, "", false, "" },
        .{ 1, empty_agent_says ++ "x", false, "" },
        .{ 2, "", false, "No agent is running." },
        .{ 2, "", true, "No agent at that path." },
        .{ 124, "", true, "" },
        .{ null, "", false, "" },
    }) |case| try testing.expectEqualStrings(case[3], agentNote(case[0], case[1], case[2]));
    const path = "/nom-test/a b's $x \"y\".sock";
    const argv = agentCheck(path);
    try testing.expectEqual(@as(?[*:0]const u8, null), argv[5]);
    try testing.expectEqualStrings(path, std.mem.span(argv[4].?));
    try testing.expect(std.mem.indexOf(u8, std.mem.span(argv[2].?), "nom-test") == null);
    try testing.expectEqualStrings("", std.mem.span(agentCheck(null)[4].?));
}

test "hosts: a host's trouble in Rex.app's words: none while up or before a try has failed, that try's reason under the connecting title while a first connection goes on trying, the reconnecting words while a dropped host tries, and once failed one row per reason, with that nom keeps trying where it does, and Retry on every host but one at the window's own host; the own server whose socket refuses, where the window offers to start it, says it isn't running with Start Rex Server, trying or failed; a first connection's page spins unless the host is paused" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const couldnt = "Couldn\u{2019}t connect to studio";
    const cant = "Can\u{2019}t Connect to studio";
    const refusal_body = "The Rex server refused the connection because it doesn\u{2019}t support the API revision nom speaks.";
    const reach = "Couldn\u{2019}t reach studio. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry.";
    var said: store.Conn.Down = .{ .reason = .incompatible, .since_wall_ms = 5, .failed = true };
    const reason = "no common API revision: server speaks 28 to 32, client needs 27 to 27; update the client";
    @memcpy(said.said[0..reason.len], reason);
    said.said_len = reason.len;
    var older = said;
    const older_reason = "no common API revision: server speaks 20 to 26, client needs 27 to 27; update the server";
    @memcpy(older.said[0..older_reason.len], older_reason);
    older.said_len = older_reason.len;
    const failedBy = struct {
        fn of(r: @import("../rex/host.zig").DownReason) store.Conn {
            return .{ .down = .{ .reason = r, .since_wall_ms = 5, .failed = true } };
        }
    }.of;
    const check_line = "Tailscale SSH requires an additional check.";
    const waiting: store.Login = .{ .text = @constCast("\n# " ++ check_line ++ "\n# To authenticate, visit: https://login.tailscale.com/a/example"), .since_ns = 5 };
    var told = waiting;
    told.told = true;
    const trying: store.Conn = .{ .down = .{ .reason = .host_closed, .since_wall_ms = 5 } };
    const cases = [_]struct { conn: store.Conn, address: []const u8 = "studio.lan", ever_up: bool = false, own: bool = false, start: Start = .given, login: ?store.Login = null, want: ?Trouble }{
        .{ .conn = .connecting, .want = null },
        .{ .conn = .up, .want = null },
        .{ .conn = trying, .want = .{ .title = "Connecting to studio", .page_title = "Connecting to studio", .body = reach, .retry = true, .trying = true } },
        .{ .conn = .{ .down = .{ .reason = .ssh_unreachable, .since_wall_ms = 5 } }, .address = "ssh://me@studio", .want = .{ .title = "Connecting to studio", .page_title = "Connecting to studio", .body = "Couldn\u{2019}t reach the host. Check that it\u{2019}s turned on and connected to the same network.", .retry = true, .trying = true } },
        .{ .conn = trying, .own = true, .want = .{ .title = "Connecting to Rex Server\u{2026}", .page_title = "Connecting to Rex Server\u{2026}", .body = no_server_body, .retry = true, .trying = true } },
        .{ .conn = trying, .ever_up = true, .want = .{ .title = "Reconnecting to studio", .page_title = "Reconnecting to studio", .body = dropped_body, .since_wall_ms = 5, .retry = true, .trying = true } },
        .{ .conn = failedBy(.host_closed), .ever_up = true, .want = .{ .title = couldnt, .page_title = cant, .body = reach, .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.unknown_host), .want = .{ .title = couldnt, .page_title = cant, .body = "Couldn\u{2019}t find studio. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.no_route), .want = .{ .title = couldnt, .page_title = cant, .body = "This device is offline. Restore your network connection, then retry connecting to studio.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.host_unreachable), .want = .{ .title = couldnt, .page_title = cant, .body = reach, .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.refused), .address = "studio.tail1234.ts.net", .want = .{ .title = couldnt, .page_title = cant, .body = "Couldn\u{2019}t reach studio. This host uses Tailscale. Check that Tailscale is connected on this device and the host, and that Rex is running on the host, then retry.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.timed_out), .want = .{ .title = couldnt, .page_title = cant, .body = "studio didn\u{2019}t answer in time. Check the address, and that Rex is running on the host.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.tls), .want = .{ .title = couldnt, .page_title = cant, .body = "Couldn\u{2019}t establish a secure connection to studio. Check the host\u{2019}s HTTPS configuration and this device\u{2019}s date and time, then retry.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.rejected), .want = .{ .title = couldnt, .page_title = cant, .body = "studio rejected the connection. Check the host\u{2019}s access settings, then try again.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = .{ .down = said }, .want = .{ .title = couldnt, .page_title = cant, .body = refusal_body, .since_wall_ms = 5, .retry = true } },
        .{ .conn = .{ .down = older }, .want = .{ .title = couldnt, .page_title = cant, .body = refusal_body, .detail = update_server, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.incompatible), .ever_up = true, .want = .{ .title = couldnt, .page_title = cant, .body = refusal_body, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.own_host), .ever_up = true, .want = .{ .title = couldnt, .page_title = cant, .body = "nom couldn\u{2019}t talk to studio: the window's own host.", .since_wall_ms = 5 } },
        .{ .conn = failedBy(.other_host), .want = .{ .title = couldnt, .page_title = cant, .body = "The address now leads to another Rex server.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.protocol_error), .want = .{ .title = couldnt, .page_title = cant, .body = "nom couldn\u{2019}t talk to studio: protocol error.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_unreachable), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "Couldn\u{2019}t reach the host. Check that it\u{2019}s turned on and connected to the same network.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_login), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "ssh couldn\u{2019}t log in to studio. Add your key with ssh-add, then retry.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_host_key), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "ssh doesn\u{2019}t trust studio\u{2019}s host key. Run \u{201c}ssh ssh://me@studio\u{201d} in a terminal to check it, then retry.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_no_rex), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "Rex wasn\u{2019}t found on studio. Run \u{201c}rex server install ssh://me@studio\u{201d} in a terminal, then retry.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_no_server), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "Rex isn\u{2019}t running on studio, and nom couldn\u{2019}t start it. Run \u{201c}rex server start\u{201d} there to see why, then retry.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_needs_rex), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "An ssh:// host needs the rex command on PATH.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_failed), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "nom couldn\u{2019}t talk to studio: the ssh tunnel failed.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_login_unfinished), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "The login to studio didn\u{2019}t finish. Retry to start it again.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_answer_refused), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "ssh couldn\u{2019}t log in to studio. Retry to try again.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.ssh_cancelled), .address = "ssh://me@studio", .want = .{ .title = couldnt, .page_title = cant, .body = "You canceled a question from ssh, so nom stopped connecting. Retry to answer ssh\u{2019}s questions again.", .since_wall_ms = 5, .retry = true } },
        .{ .conn = .connecting, .login = waiting, .want = null },
        .{ .conn = .connecting, .login = told, .want = .{ .title = "Connecting to studio", .page_title = "Connecting to studio", .body = check_line, .trying = true, .details = login_details } },
        .{ .conn = failedBy(.host_closed), .ever_up = true, .login = told, .want = .{ .title = "Reconnecting to studio", .page_title = "Reconnecting to studio", .body = check_line, .trying = true, .details = login_details } },
        .{ .conn = trying, .ever_up = true, .own = true, .want = .{ .title = "Reconnecting to Rex Server", .page_title = "Reconnecting to Rex Server", .body = dropped_body, .since_wall_ms = 5, .retry = true, .trying = true } },
        .{ .conn = failedBy(.host_closed), .ever_up = true, .own = true, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body, .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.refused), .address = "studio.tail1234.ts.net", .own = true, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body, .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = failedBy(.timed_out), .own = true, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = "nom couldn\u{2019}t talk to the Rex Server: timed out.", .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
        .{ .conn = .{ .down = said }, .own = true, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = refusal_body, .since_wall_ms = 5, .retry = true } },
        .{ .conn = .{ .down = .{ .reason = .refused, .since_wall_ms = 5 } }, .ever_up = true, .own = true, .start = .idle, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body, .start = true } },
        .{ .conn = failedBy(.refused), .own = true, .start = .idle, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body, .start = true } },
        .{ .conn = trying, .ever_up = true, .own = true, .start = .idle, .want = .{ .title = "Reconnecting to Rex Server", .page_title = "Reconnecting to Rex Server", .body = dropped_body, .since_wall_ms = 5, .retry = true, .trying = true } },
        .{ .conn = failedBy(.refused), .own = true, .start = .running, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_waiting } },
        .{ .conn = trying, .ever_up = true, .own = true, .start = .waiting, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_waiting } },
        .{ .conn = .connecting, .own = true, .start = .waiting, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_waiting } },
        .{ .conn = .up, .own = true, .start = .waiting, .want = null },
        .{ .conn = failedBy(.refused), .own = true, .start = .{ .failed = "exit 3: no rex here" }, .want = .{ .title = no_server_title, .page_title = no_server_title, .body = no_server_body ++ "\n\nexit 3: no rex here", .start = true } },
        .{ .conn = failedBy(.refused), .start = .idle, .want = .{ .title = couldnt, .page_title = cant, .body = reach, .detail = keeps_trying, .since_wall_ms = 5, .retry = true } },
    };
    var h: store.Host = .{ .store = undefined, .name = @constCast("studio"), .listed_id = @constCast("host:studio"), .link = undefined, .handle = @fromBackingInt(1) };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("trouble case {d}\n", .{i});
        h.conn = case.conn;
        h.login = case.login;
        h.ever_up = case.ever_up;
        h.listed_id = if (case.own) &.{} else @constCast("host:studio");
        const got = try trouble(a, &h, case.address, case.start);
        const want = case.want orelse {
            try testing.expectEqual(@as(?Trouble, null), got);
            continue;
        };
        try testing.expectEqualStrings(want.title, got.?.title);
        const over_ssh = std.mem.startsWith(u8, case.address, "ssh://") and !want.trying;
        try testing.expectEqualStrings(if (over_ssh) "Couldn\u{2019}t Connect to studio" else want.page_title, got.?.page_title);
        try testing.expectEqualStrings(if (case.own or want.trying) "" else cant_connect_icon, got.?.page_icon);
        try testing.expectEqualStrings(want.body, got.?.body);
        try testing.expectEqualStrings(want.detail, got.?.detail);
        try testing.expectEqual(want.since_wall_ms, got.?.since_wall_ms);
        try testing.expectEqual(want.retry, got.?.retry);
        try testing.expectEqual(want.trying, got.?.trying);
        try testing.expectEqual(want.start, got.?.start);
        try testing.expectEqualStrings(want.details, got.?.details);
    }
    h.conn = failedBy(.host_closed);
    h.login = waiting;
    try testing.expectEqual(.failed, stage(&h));
    try testing.expect(!noticeDue(&h, 5 + 2 * std.time.ns_per_s - 1));
    try testing.expectEqual(@as(?toasts.Toast, null), waitNotice(&h));
    try testing.expect(noticeDue(&h, 5 + 2 * std.time.ns_per_s));
    try testing.expect(!noticeDue(&h, 5 + 2 * std.time.ns_per_s));
    h.login = waiting;
    var later: store.Host = .{ .store = undefined, .name = @constCast("pi"), .listed_id = @constCast("host:pi"), .link = undefined, .handle = @fromBackingInt(2) };
    later.login = .{ .text = waiting.text, .since_ns = 9 };
    var both = [_]*store.Host{ &later, &h };
    var s: store.Store = undefined;
    s.hosts = .fromOwnedSlice(&both);
    try testing.expectEqual(@as(?u64, 5 + 2 * std.time.ns_per_s), nextLoginDue(&s));
    h.login = told;
    try testing.expectEqual(@as(?u64, 9 + 2 * std.time.ns_per_s), nextLoginDue(&s));
    later.login = null;
    try testing.expectEqual(@as(?u64, null), nextLoginDue(&s));
    try testing.expectEqual(.connecting, stage(&h));
    const notice = waitNotice(&h).?;
    try testing.expectEqualStrings("studio", notice.title);
    try testing.expectEqualStrings(check_line, notice.body);
    try testing.expectEqualStrings("Details\u{2026}", notice.buttons[0].?.label);
    try testing.expectEqual(@as(?u64, null), toasts.lifetime(notice));
    h.login = null;
    h.conn = .connecting;
    try testing.expect((try connecting(a, &h)).spins);
    h.conn = .paused;
    try testing.expect(!(try connecting(a, &h)).spins);
    const refused = try refusal(a, .{ .listed_id = @constCast("host:x"), .label = @constCast("box"), .why = .socket_only });
    try testing.expectEqualStrings("Can\u{2019}t connect to box", refused.title);
    try testing.expectEqualStrings(endpoint.listedRefusal(.socket_only), refused.body);
    try testing.expect(!refused.retry and refused.since_wall_ms == null);
}

test "hosts: Add Host's fields, an edit that keeps what nom doesn't know, an icon it has no name for too, the icons, the hosts an action offers, and a host row's menu" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var id_buf: [id_len]u8 = undefined;
    const first = newId(&id_buf, 0x0199_abcd_1234, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff });
    try testing.expectEqualStrings("host:0199abcd-1234-7fff-bfff-ffffffffffff", first);
    var later_buf: [id_len]u8 = undefined;
    try testing.expect(std.mem.order(u8, first, newId(&later_buf, 0x0199_abcd_1235, &@as([10]u8, @splat(0)))) == .lt);

    for ([_][2][]const u8{
        .{ "studio", "studio" },
        .{ "https://studio.tail1234.ts.net", "studio.tail1234.ts.net" },
        .{ "studio.lan:7297", "studio.lan" },
        .{ "[fd7a::1]:7297", "fd7a::1" },
        .{ "/run/user/1000/work.sock", "work" },
        .{ "unix:///tmp/rex", "rex" },
        .{ "ssh://me@studio.lan:22/run/rex.sock", "studio.lan" },
        .{ "ssh://[fd7a::1]", "fd7a::1" },
    }) |case| try testing.expectEqualStrings(case[1], labelOf(case[0]));
    const long: []const u8 = &@as([70]u8, @splat('a'));
    try testing.expectEqual(@as(usize, max_label), labelOf(long).len);
    const added = try addFields(a, .{ .label = "", .url = "https://studio.lan", .icon = "globe" }, "host:x", "laptop");
    try testing.expectEqualStrings("studio.lan", added.label);
    try testing.expectEqualStrings("https://studio.lan", added.endpoints[0]);
    try testing.expectEqualStrings("laptop", added.added_from);
    try testing.expect(added.icon == null);
    const typed = try addFields(a, .{ .label = "work", .url = "work.lan", .icon = "server.rack" }, "host:y", "laptop");
    try testing.expectEqualStrings("work", typed.label);
    try testing.expectEqualStrings("server.rack", typed.icon.?);

    const unnamed: Change = .{ .label = "", .url = "", .icon = "globe" };
    try testing.expect(checkHost(.add, unnamed, false).problem() == null);
    try testing.expect(!checkHost(.add, unnamed, false).ready);
    try testing.expect(checkHost(.add, .{ .label = "", .url = "studio.lan", .icon = "globe" }, false).ready);
    try testing.expect(checkHost(.add, .{ .label = "a ", .url = "studio.lan", .icon = "globe" }, false).name != null);
    try testing.expect(checkHost(.add, .{ .label = "", .url = "ssh://me:x@studio", .icon = "globe" }, false).url != null);
    try testing.expect(checkHost(.edit, .{ .label = "", .url = "studio.lan", .icon = "globe" }, false).name != null);

    try testing.expect(labelProblem("studio") == null and labelProblem("a b") == null);
    for ([_][]const u8{ "", " studio", "studio ", long }) |bad| try testing.expect(labelProblem(bad) != null);

    const body =
        \\{"hosts":[{"id":"host:other","label":"other","endpoints":["other.lan"]},{"id":"host:term","label":"term","endpoints":["term.lan"],"icon":"terminal"},{"id":"host:desk","label":"desk","endpoints":["desk.lan"],"icon":"desktopcomputer"},{"id":"host:a","label":"studio","endpoints":["studio.lan","10.0.0.2:7297"],"x_nom_test":{"n":1},"updated_at":"2026-10-03T12:00:00Z","source":"init.lua:4","added_from":"laptop"}],"hash":"h"}
    ;
    const put = try edited(a, body, "host:a", .{ .label = "attic", .url = "https://attic.lan", .icon = "server.rack" });
    const got = try std.json.parseFromSliceLeaky(std.json.Value, a, put, .{});
    const host = got.object.get("host").?.object;
    try testing.expectEqual(@as(usize, 1), got.object.count());
    try testing.expectEqualStrings("host:a", host.get("id").?.string);
    try testing.expectEqualStrings("attic", host.get("label").?.string);
    try testing.expectEqualStrings("server.rack", host.get("icon").?.string);
    try testing.expectEqualStrings("https://attic.lan", host.get("endpoints").?.array.items[0].string);
    try testing.expectEqualStrings("10.0.0.2:7297", host.get("endpoints").?.array.items[1].string);
    try testing.expectEqual(@as(i64, 1), host.get("x_nom_test").?.object.get("n").?.integer);
    try testing.expectEqualStrings("laptop", host.get("added_from").?.string);
    try testing.expect(host.get("source") == null and host.get("updated_at") == null);
    const start = try startOf(a, body, "host:a");
    try testing.expectEqualStrings("studio", start.label);
    try testing.expectEqualStrings("studio.lan", start.url);
    try testing.expectEqualStrings("", start.icon);
    const plain = try edited(a, body, "host:other", .{ .label = "other", .url = "other.lan", .icon = "globe" });
    try testing.expect((try std.json.parseFromSliceLeaky(std.json.Value, a, plain, .{})).object.get("host").?.object.get("icon") == null);
    try testing.expectEqualStrings("{\"host\":{\"id\":\"host:term\",\"label\":\"term\",\"endpoints\":[\"term.lan\"],\"icon\":\"terminal\"}}", try edited(a, body, "host:term", .{ .label = "term", .url = "term.lan", .icon = "globe" }));
    try testing.expect(std.mem.indexOf(u8, try edited(a, body, "host:term", .{ .label = "term", .url = "term.lan", .icon = "server.rack" }), "\"icon\":\"server.rack\"") != null);
    try testing.expect(std.mem.indexOf(u8, try edited(a, body, "host:desk", .{ .label = "desk", .url = "desk.lan", .icon = "globe" }), "\"icon\":\"globe\"") != null);
    try testing.expectError(error.NoSuchHost, edited(a, body, "host:none", .{ .label = "x", .url = "x", .icon = "" }));

    try testing.expectEqualStrings("nom-prompt-globe-symbolic", icon("globe"));
    try testing.expectEqualStrings("nom-host-laptop-symbolic", icon("laptopcomputer"));
    try testing.expectEqualStrings("computer-symbolic", icon("desktopcomputer"));
    try testing.expectEqualStrings("nom-prompt-server-symbolic", icon("server.rack"));
    try testing.expectEqualStrings(icon("globe"), icon("mystery"));
    try testing.expectEqualStrings(icon("globe"), icon(""));
    try testing.expectEqual(icon_names.len, icon_titles.len);

    var fx: @import("fixture.zig").Fixture = undefined;
    fx.init();
    defer fx.deinit();
    const own = try fx.host("own", .up);
    const studio = try fx.host("studio", .up);
    studio.listed_id = @constCast("host:studio");
    const resting = try fx.host("resting", .paused);
    resting.listed_id = @constCast("host:resting");
    const Act = actions.Action;
    try testing.expectEqualSlices(*store.Host, &.{ own, studio }, try candidates(a, &fx.store, Act.host_switch));
    try testing.expectEqualSlices(*store.Host, &.{ studio, resting }, try candidates(a, &fx.store, Act.host_remove));
    try testing.expectEqualSlices(*store.Host, &.{resting}, try candidates(a, &fx.store, Act.host_connect));
    try testing.expectEqualSlices(*store.Host, &.{studio}, try candidates(a, &fx.store, Act.host_disconnect));
    try testing.expect(named(&fx.store, "studio").? == studio and named(&fx.store, "host:resting").? == resting and named(&fx.store, "nope") == null);
    var host_items: [actions.max_menu]actions.MenuItem = undefined;
    var words: [64]u8 = undefined;
    const Case = struct { host: *store.Host, audio: actions.MenuAudio = .{}, items: []const actions.Do, icons: []const []const u8, sections: []const u2, first: []const u8 };
    for ([_]Case{
        .{ .host = own, .items = &.{.{ .action = .session_new }}, .icons = &.{"nom-new-session-symbolic"}, .sections = &.{0}, .first = "New Session on Host" },
        .{ .host = studio, .items = &.{ .{ .action = .session_new }, .{ .action = .host_disconnect }, .{ .action = .host_edit }, .{ .action = .host_remove } }, .icons = &.{ "nom-new-session-symbolic", "media-eject-symbolic", "document-edit-symbolic", "list-remove-symbolic" }, .sections = &.{ 0, 2, 2, 3 }, .first = "New Session on Host" },
        .{ .host = studio, .audio = .{ .speaker = true }, .items = &.{ .{ .action = .session_new }, .{ .audio = .speaker }, .{ .action = .host_disconnect }, .{ .action = .host_edit }, .{ .action = .host_remove } }, .icons = &.{ "nom-new-session-symbolic", "audio-speakers-symbolic", "media-eject-symbolic", "document-edit-symbolic", "list-remove-symbolic" }, .sections = &.{ 0, 1, 2, 2, 3 }, .first = "New Session on Host" },
        .{ .host = studio, .audio = .{ .microphone = true, .speaker = false }, .items = &.{ .{ .action = .session_new }, .{ .audio = .microphone }, .{ .audio = .speaker }, .{ .action = .host_disconnect }, .{ .action = .host_edit }, .{ .action = .host_remove } }, .icons = &.{ "nom-new-session-symbolic", "audio-input-microphone-symbolic", "audio-speakers-symbolic", "media-eject-symbolic", "document-edit-symbolic", "list-remove-symbolic" }, .sections = &.{ 0, 1, 1, 2, 2, 3 }, .first = "New Session on Host" },
        .{ .host = resting, .items = &.{ .{ .action = .host_connect }, .{ .action = .host_edit }, .{ .action = .host_remove } }, .icons = &.{ "network-transmit-receive-symbolic", "document-edit-symbolic", "list-remove-symbolic" }, .sections = &.{ 2, 2, 3 }, .first = "Connect Host…" },
    }) |case| {
        const menu = hostMenu(&host_items, case.host, case.audio);
        try testing.expectEqual(case.items.len, menu.len);
        for (case.items, case.icons, case.sections, menu) |want, icon_name, section, item| {
            try testing.expectEqual(want, item.do);
            try testing.expectEqualStrings(icon_name, item.icon);
            try testing.expectEqual(section, item.section);
            if (want == .audio) {
                const label, const on = switch (want.audio) {
                    .microphone => .{ "Microphone", case.audio.microphone },
                    .speaker => .{ "Speaker", case.audio.speaker },
                };
                try testing.expectEqualStrings(label, item.text(&words));
                try testing.expectEqual(on, item.ticked);
            }
        }
        try testing.expectEqualStrings(case.first, menu[0].text(&words));
    }
}

test "hosts: Tailscale addresses, the pane notice, when the local server is offered, and where its socket is" {
    for ([_][]const u8{ "studio.tail1234.ts.net", "studio.tail1234.ts.net.", "100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0::1" }) |h| try testing.expect(tailnet(h));
    for ([_][]const u8{ "studio.lan", "100.128.0.1", "100.63.255.255", "10.0.0.1", "fd7a:115c:a1e1::1", "ts.net.example" }) |h| try testing.expect(!tailnet(h));

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const said: store.Conn.Down = .{ .reason = .incompatible, .since_wall_ms = 5, .failed = true };
    const reconnecting: Notice = .{ .name = "Reconnecting\u{2026}" };
    const couldnt = "Couldn\u{2019}t connect to studio";
    const trying: store.Conn = .{ .down = .{ .reason = .host_closed, .since_wall_ms = 5 } };
    const failed: store.Conn = .{ .down = .{ .reason = .host_closed, .since_wall_ms = 5, .failed = true } };
    const cases = [_]struct { conn: store.Conn, open: bool = false, ever_open: bool = true, ended: bool = false, want: ?Notice }{
        .{ .conn = .connecting, .ever_open = false, .want = reconnecting },
        .{ .conn = trying, .open = true, .want = reconnecting },
        .{ .conn = trying, .want = reconnecting },
        .{ .conn = failed, .want = .{ .name = couldnt, .tooltip = "Couldn\u{2019}t reach studio. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry." } },
        .{ .conn = .up, .want = reconnecting },
        .{ .conn = .up, .open = true, .want = null },
        .{ .conn = .up, .ever_open = false, .want = null },
        .{ .conn = .up, .ended = true, .want = null },
        .{ .conn = trying, .ended = true, .want = null },
        .{ .conn = .paused, .want = null },
        .{ .conn = .{ .down = said }, .want = .{ .name = couldnt, .tooltip = "The server\u{2019}s rex version isn\u{2019}t compatible with nom." } },
        .{ .conn = .{ .down = .{ .reason = .own_host, .since_wall_ms = 5, .failed = true } }, .want = .{ .name = couldnt, .tooltip = "nom couldn\u{2019}t talk to studio: the window's own host." } },
    };
    var h: store.Host = .{ .store = undefined, .name = @constCast("studio"), .listed_id = @constCast("host:studio"), .link = undefined, .handle = @fromBackingInt(1), .ever_up = true };
    for (cases) |case| {
        h.conn = case.conn;
        const got = try paneNotice(a, &h, "studio.lan", .given, case.open, case.ever_open, case.ended);
        const want = case.want orelse {
            try testing.expectEqual(@as(?Notice, null), got);
            continue;
        };
        try testing.expectEqualStrings(want.name, got.?.name);
        const want_tooltip = want.tooltip orelse {
            try testing.expectEqual(@as(?[:0]const u8, null), got.?.tooltip);
            continue;
        };
        try testing.expectEqualStrings(want_tooltip, got.?.tooltip.?);
    }

    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("unix:///run/user/1000/rex/server.sock", ownSocket(&buf, null, "/run/user/1000", "/home/me").?);
    try testing.expectEqualStrings("unix:///tmp/r/server.sock", ownSocket(&buf, "/tmp/r", "/run/user/1000", "/home/me").?);
    try testing.expectEqualStrings("unix:///run/user/1000/rex/server.sock", ownSocket(&buf, "", "/run/user/1000", "/home/me").?);
    try testing.expectEqualStrings("unix:///home/me/.local/state/rex/run/server.sock", ownSocket(&buf, null, null, "/home/me").?);
    try testing.expectEqualStrings("unix:///home/me/.local/state/rex/run/server.sock", ownSocket(&buf, null, "", "/home/me").?);
    try testing.expect(ownSocket(&buf, null, null, null) == null);
    const argv = startArgv("unix:///tmp/r/server.sock");
    try testing.expectEqualStrings("-S", std.mem.span(argv[2].?));
    try testing.expectEqualStrings("unix:///tmp/r/server.sock", std.mem.span(argv[3].?));
}

test "hosts: Settings › Remote Hosts lists every listed host in the person's order with its address and state, Connecting… while it first tries, Reconnecting… with Retry while it tries again, Couldn’t connect with Retry once failed, Connect where disconnected, Retry on a host refused for its revision too; a drop moves a host before another" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = store.Store.init(testing.allocator, .{ .func = @import("../rex/test_data.zig").noWake });
    defer s.deinit();
    const own = try s.addHost("own", "", &test_store.nowhere, .{});
    const alpha = try s.addHost("alpha", "host:a", &test_store.nowhere, .{});
    const beta = try s.addHost("beta", "host:b", &test_store.nowhere, .{});
    const gamma = try s.addHost("gamma", "host:g", &test_store.nowhere, .{});
    own.hosts_body = try testing.allocator.dupe(u8, "{\"hosts\":[{\"id\":\"host:a\",\"label\":\"alpha\",\"endpoints\":[\"alpha.lan:1\"]},{\"id\":\"host:b\",\"label\":\"beta\",\"endpoints\":[\"https://beta.lan\",\"x\"]},{\"id\":\"host:g\",\"label\":\"gamma\",\"endpoints\":[\"gamma.lan\"]},{\"id\":\"host:s\",\"label\":\"ssh\",\"endpoints\":[\"npipe://far\"]}]}");
    try s.refused.append(testing.allocator, .{ .listed_id = try testing.allocator.dupe(u8, "host:s"), .label = try testing.allocator.dupe(u8, "ssh"), .why = .unsupported_scheme });
    alpha.conn = .up;
    beta.conn = .{ .down = .{ .reason = .refused, .since_wall_ms = 5, .failed = true } };
    gamma.conn = .paused;
    var rows = try pageRows(a, &s);
    const Want = struct { id: []const u8, name: []const u8, address: []const u8, state: @TypeOf(rows[0].state), button: @TypeOf(rows[0].button), flag: []const u8 };
    const first = [_]Want{
        .{ .id = "host:a", .name = "alpha", .address = "alpha.lan:1", .state = .ok, .button = .none, .flag = "" },
        .{ .id = "host:b", .name = "beta", .address = "https://beta.lan", .state = .couldnt_connect, .button = .retry, .flag = "Couldn\u{2019}t connect" },
        .{ .id = "host:g", .name = "gamma", .address = "gamma.lan", .state = .paused, .button = .connect, .flag = "" },
        .{ .id = "host:s", .name = "ssh", .address = "npipe://far", .state = .refused, .button = .none, .flag = "Couldn\u{2019}t connect" },
    };
    try testing.expectEqual(first.len, rows.len);
    for (first, rows, 0..) |want, got, i| {
        errdefer std.debug.print("hosts row {d}: {s}\n", .{ i, want.id });
        try testing.expectEqualStrings(want.id, got.id);
        try testing.expectEqualStrings(want.name, got.name);
        try testing.expectEqualStrings(want.address, got.address);
        try testing.expectEqual(want.state, got.state);
        try testing.expectEqual(want.button, got.button);
        try testing.expectEqualStrings(want.flag, got.flag());
        try testing.expect(!got.trying());
    }
    beta.conn = .{ .down = .{ .reason = .incompatible, .since_wall_ms = 5, .failed = true } };
    try testing.expect((try pageRows(a, &s))[1].button == .retry);
    beta.conn = .{ .down = .{ .reason = .own_host, .since_wall_ms = 5, .failed = true } };
    try testing.expect((try pageRows(a, &s))[1].button == .none);
    beta.conn = .{ .down = .{ .reason = .refused, .since_wall_ms = 5 } };
    beta.ever_up = true;
    const reconnecting = (try pageRows(a, &s))[1];
    try testing.expect(reconnecting.state == .reconnecting);
    try testing.expectEqualStrings("Reconnecting\u{2026}", reconnecting.flag());
    try testing.expect(reconnecting.button == .retry);
    try testing.expect(reconnecting.trying());
    beta.ever_up = false;
    const connecting_row = (try pageRows(a, &s))[1];
    try testing.expect(connecting_row.state == .connecting);
    try testing.expectEqualStrings("Connecting\u{2026}", connecting_row.flag());
    try testing.expect(connecting_row.button == .none);
    try testing.expect(connecting_row.trying());
    beta.conn = .connecting;
    try testing.expect((try pageRows(a, &s))[1].state == .connecting);

    var ids: [4][]const u8 = undefined;
    for (rows, &ids) |r, *id| id.* = r.id;
    const order = try moved(a, &ids, "host:g", "host:a");
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "host:g", "host:a", "host:b", "host:s" }), order);
    try s.setHostOrder(order);
    rows = try pageRows(a, &s);
    for ([_][]const u8{ "host:g", "host:a", "host:b", "host:s" }, rows) |want, got| try testing.expectEqualStrings(want, got.id);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "host:a", "host:b", "host:s", "host:g" }), try moved(a, order, "host:g", null));
    try testing.expectEqualDeep(order, try moved(a, order, "host:b", "host:b"));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "host:g", "host:b", "host:s", "host:a" }), try moved(a, order, "host:a", "host:nowhere"));
}

test "a question from ssh is told apart by its text; the notice, the page, the pill and the box say what is wanted, whose words they are and that an answer didn't work, the login timed out or the connection dropped, a first setup's button its own, a login's words giving way; the box signing in keeps the question's words and the empty line of a reason; an open box stays with its own question alone, and one signing in turns to ssh's next question or to a login once that is told, closes once the host is up, and lapses once it failed or rests; a question is stale 90 s after it was asked, and the box a press on a stale one waits for opens at the next question alone, unless something bars it, ssh shows a login, or that attempt connects or fails" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const me = "ssh://me@studio.lan";
    const host_key = "The authenticity of host 'studio.lan (192.0.2.7)' can't be established.\nED25519 key fingerprint is: SHA256:abc\nAre you sure you want to continue connecting (yes/no/[fingerprint])?";
    const passphrase = "Enter passphrase for key '/home/me/.ssh/id_ed25519':";
    const code = "(me@studio.lan) Verification code:";
    for ([_]struct { confirms: bool = false, text: []const u8, whole: bool = true, want: Asks }{
        .{ .text = "me@studio.lan's password:", .want = .password },
        .{ .text = "you@192.0.2.7's password:", .want = .password },
        .{ .text = "me@corp@studio.lan's password:", .want = .password },
        .{ .text = "me@studio.lan's password:", .whole = false, .want = .ssh },
        .{ .text = "Welcome\nme@studio.lan's password:", .want = .ssh },
        .{ .text = "Enter me@studio.lan's password:", .want = .ssh },
        .{ .text = "@studio.lan's password:", .want = .ssh },
        .{ .text = "me@'s password:", .want = .ssh },
        .{ .text = "studio's password:", .want = .ssh },
        .{ .text = passphrase, .want = .passphrase },
        .{ .text = passphrase, .whole = false, .want = .ssh },
        .{ .text = code, .want = .server },
        .{ .text = "(me@studio.lan) me@studio.lan's password:", .want = .server },
        .{ .text = "(me@studio.lan) " ++ host_key, .confirms = true, .want = .server },
        .{ .text = host_key, .confirms = true, .want = .host_key },
        .{ .text = host_key, .want = .ssh },
        .{ .text = host_key, .confirms = true, .whole = false, .want = .ssh },
        .{ .text = "The authenticity of host 'studio.lan' can't be established.", .confirms = true, .want = .ssh },
        .{ .text = "Enter PIN for key:", .want = .ssh },
    }, 0..) |case, i| {
        errdefer std.debug.print("asks case {d}\n", .{i});
        try testing.expectEqual(case.want, asksOf(case.confirms, case.text, case.whole));
    }
    var s: store.Store = undefined;
    s.been_up = .{};
    var h: store.Host = .{ .store = &s, .name = @constCast("studio"), .listed_id = @constCast("host:studio"), .link = undefined, .handle = @fromBackingInt(1), .conn = .connecting };
    const signs_in = "Sign in to studio as me.";
    for ([_]struct { asks: Asks, text: []const u8, why: @FieldType(store.Question, "why") = .first, address: []const u8 = me, notice: []const u8, body: []const u8, detail: []const u8 = "", pill: Pill = .sign_in, placeholder: []const u8, note: []const u8 }{
        .{ .asks = .password, .text = "me@studio.lan's password:", .notice = "Waiting for a password", .body = "Enter the password for me@studio.lan.", .placeholder = "Password", .note = signs_in },
        .{ .asks = .password, .text = "me@studio.lan's password:", .why = .wrong_answer, .notice = "That password didn\u{2019}t work.", .body = "That password didn\u{2019}t work.", .detail = "Enter the password for me@studio.lan.", .placeholder = "Password", .note = signs_in ++ "\nThat password didn\u{2019}t work." },
        .{ .asks = .password, .text = "you@192.0.2.7's password:", .address = "ssh://studio", .notice = "Waiting for a password", .body = "Enter the password for you@192.0.2.7.", .placeholder = "Password", .note = "Sign in to studio as you." },
        .{ .asks = .passphrase, .text = passphrase, .notice = "Waiting for an answer", .body = "Enter the passphrase for /home/me/.ssh/id_ed25519.", .placeholder = "Passphrase", .note = signs_in ++ "\n\n" ++ passphrase },
        .{ .asks = .passphrase, .text = passphrase, .why = .wrong_answer, .notice = "That passphrase didn\u{2019}t work.", .body = "That passphrase didn\u{2019}t work.", .detail = "Enter the passphrase for /home/me/.ssh/id_ed25519.", .placeholder = "Passphrase", .note = signs_in ++ "\nThat passphrase didn\u{2019}t work.\n\n" ++ passphrase },
        .{ .asks = .host_key, .text = host_key, .notice = "Trust its host key to keep connecting.", .body = "Trust its host key to keep connecting.", .pill = .answer, .placeholder = "This Host Is Waiting", .note = signs_in ++ "\n\n" ++ host_key },
        .{ .asks = .server, .text = code, .notice = "Waiting for an answer", .body = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = signs_in ++ "\n\nstudio asks:\n" ++ code },
        .{ .asks = .server, .text = code, .why = .wrong_answer, .notice = "That answer didn\u{2019}t work.", .body = "That answer didn\u{2019}t work.", .detail = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = signs_in ++ "\nThat answer didn\u{2019}t work.\n\nstudio asks:\n" ++ code },
        .{ .asks = .password, .text = "me@studio.lan's password:", .why = .timed_out, .notice = "The login timed out. Enter the password again.", .body = "The login timed out. Enter the password again.", .detail = "Enter the password for me@studio.lan.", .placeholder = "Password", .note = signs_in ++ "\nThe login timed out. Enter the password again." },
        .{ .asks = .passphrase, .text = passphrase, .why = .timed_out, .notice = "The login timed out. Enter the passphrase again.", .body = "The login timed out. Enter the passphrase again.", .detail = "Enter the passphrase for /home/me/.ssh/id_ed25519.", .placeholder = "Passphrase", .note = signs_in ++ "\nThe login timed out. Enter the passphrase again.\n\n" ++ passphrase },
        .{ .asks = .host_key, .text = host_key, .why = .timed_out, .notice = "The login timed out. Trust its host key again.", .body = "The login timed out. Trust its host key again.", .detail = "Trust its host key to keep connecting.", .pill = .answer, .placeholder = "This Host Is Waiting", .note = signs_in ++ "\nThe login timed out. Trust its host key again.\n\n" ++ host_key },
        .{ .asks = .server, .text = code, .why = .timed_out, .notice = "The login timed out. Answer the question again.", .body = "The login timed out. Answer the question again.", .detail = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = signs_in ++ "\nThe login timed out. Answer the question again.\n\nstudio asks:\n" ++ code },
        .{ .asks = .ssh, .text = "PIN:", .why = .timed_out, .address = "ssh://studio.lan", .notice = "The login timed out. Answer the question again.", .body = "The login timed out. Answer the question again.", .detail = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = "Sign in to studio.\nThe login timed out. Answer the question again.\n\nssh asks:\nPIN:" },
        .{ .asks = .password, .text = "me@studio.lan's password:", .why = .dropped, .notice = "The connection dropped. Enter the password again.", .body = "The connection dropped. Enter the password again.", .detail = "Enter the password for me@studio.lan.", .placeholder = "Password", .note = signs_in ++ "\nThe connection dropped. Enter the password again." },
        .{ .asks = .passphrase, .text = passphrase, .why = .dropped, .notice = "The connection dropped. Enter the passphrase again.", .body = "The connection dropped. Enter the passphrase again.", .detail = "Enter the passphrase for /home/me/.ssh/id_ed25519.", .placeholder = "Passphrase", .note = signs_in ++ "\nThe connection dropped. Enter the passphrase again.\n\n" ++ passphrase },
        .{ .asks = .host_key, .text = host_key, .why = .dropped, .notice = "The connection dropped. Trust its host key again.", .body = "The connection dropped. Trust its host key again.", .detail = "Trust its host key to keep connecting.", .pill = .answer, .placeholder = "This Host Is Waiting", .note = signs_in ++ "\nThe connection dropped. Trust its host key again.\n\n" ++ host_key },
        .{ .asks = .server, .text = code, .why = .dropped, .notice = "The connection dropped. Answer the question again.", .body = "The connection dropped. Answer the question again.", .detail = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = signs_in ++ "\nThe connection dropped. Answer the question again.\n\nstudio asks:\n" ++ code },
        .{ .asks = .ssh, .text = "PIN:", .address = "ssh://studio.lan", .notice = "Waiting for an answer", .body = "Answer the question from ssh for studio.", .placeholder = "Answer", .note = "Sign in to studio.\n\nssh asks:\nPIN:" },
    }, 0..) |case, i| {
        errdefer std.debug.print("question case {d}\n", .{i});
        h.question = .{ .serial = 1, .address = case.address, .asks = case.asks, .why = case.why, .asked_ns = 0, .text = @constCast(case.text) };
        const notice = waitNotice(&h).?;
        try testing.expectEqualStrings("studio", notice.title);
        try testing.expectEqualStrings(case.notice, notice.body);
        try testing.expectEqualStrings("Answer", notice.buttons[0].?.label);
        try testing.expectEqual(.key, notice.icon);
        try testing.expectEqual(@as(?u64, null), toasts.lifetime(notice));
        h.ever_up = false;
        const page = (try trouble(a, &h, case.address, .given)).?;
        try testing.expectEqualStrings("studio Needs Your Answer", page.page_title);
        try testing.expectEqualStrings(key_icon, page.page_icon);
        try testing.expectEqualStrings(case.body, page.body);
        try testing.expectEqualStrings(case.detail, page.detail);
        try testing.expectEqualStrings("Finish Setup\u{2026}", page.details);
        h.ever_up = true;
        try testing.expectEqualStrings(if (case.pill == .answer) "Answer\u{2026}" else "Sign In\u{2026}", (try trouble(a, &h, case.address, .given)).?.details);
        try testing.expectEqual(case.pill, pillOf(&h));
        const box = try answerBox(a, &h, &h.question.?, .asking);
        try testing.expectEqualStrings(case.placeholder, box.placeholder);
        try testing.expectEqualStrings(case.note, box.note);
        const signing_in = try answerBox(a, &h, &h.question.?, .signing_in);
        try testing.expectEqualStrings("Signing in\u{2026}", signing_in.placeholder);
        try testing.expectEqualStrings(try std.mem.replaceOwned(u8, a, case.note, case.body, if (case.why == .first) case.body else ""), signing_in.note);
    }
    h.conn = .{ .down = .{ .reason = .ssh_login, .since_wall_ms = 5, .failed = true } };
    try testing.expectEqual(.reconnecting, stage(&h));
    h.login = .{ .text = @constCast("check"), .since_ns = 0, .told = true };
    try testing.expectEqualStrings("Waiting for an answer", waitNotice(&h).?.body);
    try testing.expect(noticeDue(&h, 0));
    try testing.expect(!noticeDue(&h, 5 * std.time.ns_per_s));
    try testing.expect(h.waits());
    h.question = null;
    try testing.expectEqualStrings("check", waitNotice(&h).?.body);
    try testing.expectEqual(.none, pillOf(&h));

    const asked: store.Question = .{ .serial = 1, .address = me, .asks = .password, .why = .first, .asked_ns = 5, .text = &.{} };
    try testing.expect(!stale(&asked, 5 + 90 * std.time.ns_per_s - 1));
    try testing.expect(stale(&asked, 5 + 90 * std.time.ns_per_s));

    var link: @import("../rex/host.zig").Host = undefined;
    link.line.retries = .init(2);
    h.link = &link;
    const taken: store.Conn = .{ .down = .{ .reason = .ssh_unreachable, .since_wall_ms = 5, .retried = 2 } };
    const older: store.Conn = .{ .down = .{ .reason = .ssh_unreachable, .since_wall_ms = 5, .retried = 1 } };
    for ([_]struct { conn: store.Conn = .connecting, question: bool = false, login: bool = false, barred: bool = false, want: Awaited }{
        .{ .want = .keep },
        .{ .conn = older, .want = .keep },
        .{ .question = true, .want = .open },
        .{ .question = true, .conn = taken, .want = .open },
        .{ .question = true, .barred = true, .want = .drop },
        .{ .login = true, .want = .drop },
        .{ .conn = taken, .want = .drop },
        .{ .conn = .up, .want = .drop },
        .{ .conn = .paused, .want = .drop },
    }, 0..) |case, i| {
        errdefer std.debug.print("awaited case {d}\n", .{i});
        h.conn = case.conn;
        h.question = if (case.question) asked else null;
        h.login = if (case.login) .{ .text = @constCast("check"), .since_ns = 0 } else null;
        try testing.expectEqual(case.want, awaited(&h, case.barred));
    }

    const failed: store.Conn = .{ .down = .{ .reason = .ssh_answer_refused, .since_wall_ms = 5, .failed = true } };
    for ([_]struct { conn: store.Conn = .connecting, question: bool = false, login: ?bool = null, asking: ?u32 = null, want: BoxNext }{
        .{ .question = true, .asking = 1, .want = .keep },
        .{ .question = true, .asking = 2, .want = .lapse },
        .{ .asking = 1, .want = .lapse },
        .{ .want = .keep },
        .{ .conn = taken, .want = .keep },
        .{ .question = true, .want = .ask },
        .{ .login = false, .want = .keep },
        .{ .login = true, .want = .login },
        .{ .conn = .up, .want = .close },
        .{ .conn = failed, .want = .lapse },
        .{ .conn = .paused, .want = .lapse },
    }, 0..) |case, i| {
        errdefer std.debug.print("box case {d}\n", .{i});
        h.conn = case.conn;
        h.question = if (case.question) asked else null;
        h.login = if (case.login) |told| .{ .text = @constCast("check"), .since_ns = 0, .told = told } else null;
        try testing.expectEqual(case.want, boxNext(&h, case.asking));
    }
}
