//! What a ctrl+click on a terminal's link, or `rex open`, does: open it, ask first, hand it to transfer, or refuse; whether a block is on this computer; the toasts that say so; and the links a waiting login offers.
const std = @import("std");
const toasts = @import("toasts.zig");
const forwards = @import("forwards.zig");
const prompts = @import("prompts.zig");
const OpenApps = @import("config.zig").OpenApps;
const Trusted = @import("prefs.zig").Trusted;
const Toast = toasts.Toast;
const api = @import("../rex/api.zig");
const Item = @import("palette.zig").Item;
const scan = @import("../term/links.zig");

pub const Decision = enum {
    /// Web and mail links, and links to apps nom may open.
    open,
    /// A link that launches another app, under Ask First.
    ask,
    /// A link to another computer's own address: transfer's forward, then
    /// open, or its refusal of a port rex would refuse.
    forward,
    /// A file link from another computer: transfer's download, then open.
    download,
    /// A file link from a terminal on this computer.
    refuse_file,
    /// A link that launches another app, under Never.
    refuse_apps,
};

pub const Kind = enum { web, mail, file, app };

/// The scheme as written, or null for a path or a bare www. address.
pub fn schemeOf(url: []const u8) ?[]const u8 {
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return null;
    if (colon == 0 or !std.ascii.isAlphabetic(url[0])) return null;
    for (url[1..colon]) |b| if (!std.ascii.isAlphanumeric(b) and std.mem.indexOfScalar(u8, "+-.", b) == null) return null;
    return url[0..colon];
}

pub fn kindOf(url: []const u8) Kind {
    if (std.mem.startsWith(u8, url, "/") or std.mem.startsWith(u8, url, "~/")) return .file;
    if (std.ascii.startsWithIgnoreCase(url, "www.")) return .web;
    const scheme = schemeOf(url) orelse return .app;
    if (std.ascii.eqlIgnoreCase(scheme, "http") or std.ascii.eqlIgnoreCase(scheme, "https")) return .web;
    if (std.ascii.eqlIgnoreCase(scheme, "mailto")) return .mail;
    if (std.ascii.eqlIgnoreCase(scheme, "file")) return .file;
    return .app;
}

/// What a click on url does in a block on this computer or not, under
/// Links that open apps and the schemes Always Open trusted, which count
/// only under Ask First.
pub fn decide(url: []const u8, local: bool, policy: OpenApps, trusted: []const Trusted) Decision {
    return switch (kindOf(url)) {
        .web => if (local) .open else if (forwards.linkTarget(url)) |lt| (if (lt == null) .open else .forward) else |_| .forward,
        .mail => .open,
        .file => if (local) .refuse_file else .download,
        .app => switch (policy) {
            .always => .open,
            .never => .refuse_apps,
            .ask => if (isTrusted(trusted, schemeOf(url) orelse "")) .open else .ask,
        },
    };
}

pub const Request = struct { url: []const u8, forward: ?forwards.SignIn = null };

pub const no_terminal = "nom can't tell which terminal to download the file from. Run the command in a Rex terminal.";
pub const not_in_front = "nom isn't in front on this device, so it can't open the link.";

pub const Asking = struct {
    remote_control: bool,
    in_front: bool,
    session: ?api.SessionId,
    block: ?api.BlockId,
    terminal: bool,
    block_local: ?bool,
    host_local: bool,
    shown: ?api.SessionId,
    first: ?api.SessionId,
    host_name: []const u8,
    open_apps: OpenApps,
    trusted: []const Trusted,
};

pub const Opening = union(enum) {
    refuse: []const u8,
    never: Toast,
    open: []const u8,
    ask: []const u8,
    forward: struct { url: []const u8, session: api.SessionId },
    sign_in: struct { url: []const u8, session: api.SessionId, target: []const u8, to: forwards.SignIn },
    download: struct { url: []const u8, session: api.SessionId, block: api.BlockId },
};

pub fn opening(a: std.mem.Allocator, args: std.json.Value, at: Asking) Opening {
    if (!at.remote_control) return .{ .refuse = prompts.remote_off };
    if (!at.in_front) return .{ .refuse = not_in_front };
    const asked = api.parseValue(Request, a, args) catch return .{ .refuse = "no URL" };
    const url = asked.url;
    const local = at.block_local orelse at.host_local;
    const decision = decide(url, local, at.open_apps, at.trusted);
    switch (decision) {
        .ask => return .{ .ask = url },
        .refuse_apps => return .{ .never = refused(decision).? },
        .download, .refuse_file => {
            const s = at.session orelse return .{ .refuse = no_terminal };
            const b = (if (at.terminal) at.block else null) orelse return .{ .refuse = no_terminal };
            return .{ .download = .{ .url = url, .session = s, .block = b } };
        },
        .open, .forward => {},
    }
    const sign_in = if (local) null else asked.forward;
    const target = if (sign_in) |to| forwards.signInTarget(a.alloc(u8, 300) catch &.{}, to) else null;
    if (target == null and decision == .open) return .{ .open = url };
    const s = at.session orelse at.shown orelse at.first orelse return .{ .refuse = forwards.noSession(a.alloc(u8, 256) catch &.{}, at.host_name) };
    if (target) |t| return .{ .sign_in = .{ .url = url, .session = s, .target = t, .to = sign_in.? } };
    return .{ .forward = .{ .url = url, .session = s } };
}

pub fn isTrusted(trusted: []const Trusted, scheme: []const u8) bool {
    for (trusted) |t| if (std.ascii.eqlIgnoreCase(t.scheme, scheme)) return true;
    return false;
}

/// A block is on this computer when its host_id is that of a server nom
/// reaches over a unix socket; a block with none is remote.
pub fn onThisComputer(block_host_id: []const u8, unix_host_ids: []const []const u8) bool {
    if (block_host_id.len == 0) return false;
    for (unix_host_ids) |id| if (std.mem.eql(u8, id, block_host_id)) return true;
    return false;
}

/// The URI the system opens: a bare www. address is a web one.
pub fn uri(a: std.mem.Allocator, url: []const u8) error{OutOfMemory}![:0]u8 {
    if (std.ascii.startsWithIgnoreCase(url, "www.")) return std.fmt.allocPrintSentinel(a, "https://{s}", .{url}, 0);
    return a.dupeSentinel(u8, url, 0);
}

const max_offered = 3;
const max_link_bytes = 200;

fn offeredHost(url: []const u8) ?[]const u8 {
    if (url.len > max_link_bytes or schemeOf(url) == null or kindOf(url) != .web or decide(url, false, .never, &.{}) != .open) return null;
    const parsed = std.Uri.parse(url) catch return null;
    if (parsed.user != null or parsed.password != null) return null;
    return (parsed.host orelse return null).percent_encoded;
}

fn cutShort(text: []const u8, end: usize) bool {
    const next = std.mem.indexOfNonePos(u8, text, end, ".,;:!?'\")]}") orelse return false;
    return text[next] >= 0x80;
}

pub fn loginItems(a: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const Item {
    var found: std.ArrayList(scan.Match) = .empty;
    try scan.scan(a, text, &found);
    var items: std.ArrayList(Item) = .empty;
    each: for (found.items) |m| {
        const url = text[m.from..m.to];
        const host = offeredHost(url) orelse continue;
        if (cutShort(text, m.to)) continue;
        for (items.items) |held| if (std.mem.eql(u8, held.detail, url)) continue :each;
        const first = items.items.len == 0;
        try items.append(a, .{ .title = try std.fmt.allocPrint(a, "Open {s}", .{host}), .detail = url, .chord = if (first) "Return" else "" });
        try items.append(a, .{ .title = "Copy Link", .chord = if (first) "Ctrl+Shift+Alt+C" else "" });
        if (items.items.len == 2 * max_offered) break;
    }
    return items.items;
}

pub fn samePick(was: []const Item, picked: ?usize, now: []const Item) ?usize {
    if (was.len == 0) return 0;
    const at = picked orelse return null;
    const url = was[at - at % 2].detail;
    for (now, 0..) |item, i| if (std.mem.eql(u8, item.detail, url)) return i + at % 2;
    return null;
}

pub const LoginAct = union(enum) { open: []const u8, copy: []const u8 };

pub fn loginAct(items: []const Item, index: usize) LoginAct {
    const url = items[index - index % 2].detail;
    return if (index % 2 == 0) .{ .open = url } else .{ .copy = url };
}

/// The ask toast's buttons.
pub const always_open: u32 = 1;
pub const open_once: u32 = 2;

/// "Open link in <app>?", or "Open link?" when no app is known for the
/// scheme, the URL below, Always Open and Open.
pub fn ask(serial: u64, app: ?[]const u8, url: []const u8, buf: []u8) Toast {
    const title = if (app) |name| std.fmt.bufPrint(buf, "Open link in {s}?", .{name}) catch "Open link?" else "Open link?";
    return .{ .key = .{ .link_ask = serial }, .icon = .link, .title = title, .body = url, .buttons = .{ .{ .label = "Always Open", .id = always_open }, .{ .label = "Open", .id = open_once } } };
}

/// Why a link wasn't opened, in Rex.app's words with nom for Rex.
pub fn refused(d: Decision) ?Toast {
    const title, const body = switch (d) {
        .open, .ask, .forward, .download => return null,
        .refuse_file => .{ "Couldn't open link", "nom opens a file link only from a terminal on another computer, by downloading the file." },
        .refuse_apps => .{ "Couldn't open link", "nom is set to never open links that launch other apps." },
    };
    return .{ .key = .link_failed, .kind = .@"error", .icon = .@"error", .title = title, .body = body };
}

pub const launch_failed: Toast = .{ .key = .link_failed, .kind = .@"error", .icon = .@"error", .title = "Couldn't open link", .body = "The system couldn't open the link." };

const testing = std.testing;

test "a click's decision: web and mail open, a remote localhost link forwards, a file link downloads from another computer and is refused on this one, and other schemes follow Links that open apps and the trusted list; rex open's whole outcome: refused with its reason, or opened, asked about, forwarded, signed in or downloaded, in which session" {
    const ssh: []const Trusted = &.{ .{ .scheme = "vscode", .app = "code.desktop" }, .{ .scheme = "ssh", .app = "org.gnome.Terminal.desktop" } };
    const Row = struct { url: []const u8, local: bool = false, policy: OpenApps = .ask, trusted: []const Trusted = &.{}, want: Decision };
    const rows = [_]Row{
        .{ .url = "www.example.org", .want = .open },
        .{ .url = "mailto:me@example.org", .want = .open },
        .{ .url = "MAILTO:me@example.org", .local = true, .want = .open },
        .{ .url = "HTTP://LOCALHOST/", .want = .forward },
        .{ .url = "https://127.0.0.1:8443", .want = .forward },
        .{ .url = "http://127.1.2.3/", .want = .forward },
        .{ .url = "http://localhost:99999/", .want = .forward },
        .{ .url = "http://localhost@other.example/", .want = .open },
        .{ .url = "http://localhost.example.org/", .want = .open },
        .{ .url = "http://127.0.0.1.example/", .want = .open },
        .{ .url = "file:///etc/hosts", .want = .download },
        .{ .url = "file:///etc/hosts", .local = true, .want = .refuse_file },
        .{ .url = "/home/u/a.txt", .want = .download },
        .{ .url = "/home/u/a.txt", .local = true, .want = .refuse_file },
        .{ .url = "~/notes.txt", .want = .download },
        .{ .url = "ssh://host", .local = true, .want = .ask },
        .{ .url = "ssh://host", .trusted = ssh, .want = .open },
        .{ .url = "SSH://host", .trusted = ssh, .want = .open },
        .{ .url = "slack://open", .trusted = ssh, .want = .ask },
        .{ .url = "ssh://host", .policy = .never, .trusted = ssh, .want = .refuse_apps },
        .{ .url = "ssh://host", .policy = .always, .want = .open },
        .{ .url = "mailto:me@example.org", .policy = .never, .want = .open },
    };
    var wrong: usize = 0;
    for (rows, 0..) |row, i| {
        const got = decide(row.url, row.local, row.policy, row.trusted);
        if (got == row.want) continue;
        wrong += 1;
        std.debug.print("row {d}: {s} gave {t}, not {t}\n", .{ i, row.url, got, row.want });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const sent = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), "{\"url\":\"https://example.invalid/a\",\"forward\":{\"port\":8765,\"host\":\"localhost\",\"address\":\"127.0.0.1\",\"pid\":305130}}", .{});
    const req = try api.parseValue(Request, arena.allocator(), sent);
    try testing.expectEqualDeep(forwards.SignIn{ .port = 8765, .host = "localhost", .address = "127.0.0.1" }, req.forward.?);

    const s = api.testId(api.SessionId, 1);
    const b = api.testId(api.BlockId, 2);
    const shown = api.testId(api.SessionId, 3);
    const first = api.testId(api.SessionId, 4);
    const web = "https://example.invalid/a";
    const near = "http://localhost:3000/x";
    const file = "file:///etc/hosts";
    const port = "{\"port\":8765}";
    const Ask = struct { url: []const u8 = web, sign_in: ?[]const u8 = null, on: bool = true, front: bool = true, session: bool = true, block: bool = true, terminal: bool = true, block_local: ?bool = false, host_local: bool = false, shown: bool = true, first: bool = true, policy: OpenApps = .ask, want: Opening };
    const asks = [_]Ask{
        .{ .on = false, .want = .{ .refuse = prompts.remote_off } },
        .{ .front = false, .want = .{ .refuse = not_in_front } },
        .{ .url = "", .want = .{ .refuse = "no URL" } },
        .{ .want = .{ .open = web } },
        .{ .url = near, .want = .{ .forward = .{ .url = near, .session = s } } },
        .{ .url = near, .block_local = true, .want = .{ .open = near } },
        .{ .url = near, .session = false, .block = false, .block_local = null, .host_local = true, .want = .{ .open = near } },
        .{ .url = near, .session = false, .block = false, .block_local = null, .want = .{ .forward = .{ .url = near, .session = shown } } },
        .{ .url = near, .session = false, .block = false, .block_local = null, .shown = false, .want = .{ .forward = .{ .url = near, .session = first } } },
        .{ .url = near, .session = false, .block = false, .block_local = null, .shown = false, .first = false, .want = .{ .refuse = "Open a session on devbox to add a forward." } },
        .{ .sign_in = port, .want = .{ .sign_in = .{ .url = web, .session = s, .target = "http://localhost:8765", .to = .{ .port = 8765 } } } },
        .{ .sign_in = port, .block_local = true, .want = .{ .open = web } },
        .{ .sign_in = "{\"port\":8765,\"host\":\"example.com\"}", .want = .{ .open = web } },
        .{ .sign_in = "{\"port\":0}", .want = .{ .open = web } },
        .{ .url = near, .sign_in = "{\"port\":0}", .want = .{ .forward = .{ .url = near, .session = s } } },
        .{ .url = file, .want = .{ .download = .{ .url = file, .session = s, .block = b } } },
        .{ .url = file, .block_local = true, .want = .{ .download = .{ .url = file, .session = s, .block = b } } },
        .{ .url = file, .session = false, .want = .{ .refuse = no_terminal } },
        .{ .url = file, .block = false, .want = .{ .refuse = no_terminal } },
        .{ .url = file, .terminal = false, .want = .{ .refuse = no_terminal } },
        .{ .url = "ssh://host", .want = .{ .ask = "ssh://host" } },
        .{ .url = "ssh://host", .policy = .never, .want = .{ .never = refused(.refuse_apps).? } },
    };
    for (asks, 0..) |row, i| {
        const json = if (row.url.len == 0) "{}" else try std.fmt.allocPrint(arena.allocator(), "{{\"url\":\"{s}\"{s}{s}}}", .{ row.url, if (row.sign_in != null) ",\"forward\":" else "", row.sign_in orelse "" });
        const args = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{});
        const got = opening(arena.allocator(), args, .{ .remote_control = row.on, .in_front = row.front, .session = if (row.session) s else null, .block = if (row.block) b else null, .terminal = row.terminal, .block_local = row.block_local, .host_local = row.host_local, .shown = if (row.shown) shown else null, .first = if (row.first) first else null, .host_name = "devbox", .open_apps = row.policy, .trusted = &.{} });
        testing.expectEqualDeep(row.want, got) catch |err| {
            std.debug.print("rex open row {d}\n", .{i});
            return err;
        };
    }

    // This computer: a unix socket's server with the block's host_id; an
    // empty host_id is never one.
    try testing.expect(onThisComputer("h1", &.{ "h2", "h1" }));
    try testing.expect(!onThisComputer("h1", &.{"h2"}));
    try testing.expect(!onThisComputer("", &.{""}));
    try testing.expect(!onThisComputer("h1", &.{}));

    const www = try uri(testing.allocator, "www.example.org/x");
    defer testing.allocator.free(www);
    try testing.expectEqualStrings("https://www.example.org/x", www);
    const ssh_uri = try uri(testing.allocator, "ssh://host");
    defer testing.allocator.free(ssh_uri);
    try testing.expectEqualStrings("ssh://host", ssh_uri);
}

test "the link toasts: the ask names the app and holds the URL, Always Open first; each refusal says why" {
    var buf: [64]u8 = undefined;
    const named = ask(7, "Terminal", "ssh://host", &buf);
    try testing.expectEqualStrings("Open link in Terminal?", named.title);
    try testing.expectEqualStrings("ssh://host", named.body);
    try testing.expect(named.key.eql(.{ .link_ask = 7 }));
    try testing.expectEqualStrings("Always Open", named.buttons[0].?.label);
    try testing.expectEqual(always_open, named.buttons[0].?.id);
    try testing.expectEqualStrings("Open", named.buttons[1].?.label);
    try testing.expectEqualStrings("Open link?", ask(8, null, "x-y://z", &buf).title);
    try testing.expect(refused(.open) == null and refused(.ask) == null and refused(.forward) == null and refused(.download) == null);
    try testing.expectEqualStrings("nom opens a file link only from a terminal on another computer, by downloading the file.", refused(.refuse_file).?.body);
    try testing.expectEqualStrings("nom is set to never open links that launch other apps.", refused(.refuse_apps).?.body);
    try testing.expectEqual(toasts.Kind.@"error", refused(.refuse_file).?.kind);
}

test "a waiting login's links: each web link once, three at most, its rows naming its site and its whole address, the first two with keys; a link with a user or a password, to this computer, of another scheme, cut short by a letter a link can't hold, or longer than the box shows whole isn't offered; a row opens or copies its own link; and the picked row is found again by its link and by Open or Copy" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const link = "https://login.tailscale.com/a/example";
    const longest = "https://a.example/" ++ @as([200 - 18]u8, @splat('x'));
    const cases = [_]struct { text: []const u8, want: []const []const u8 }{
        .{ .text = "# To authenticate, visit: " ++ link, .want = &.{link} },
        .{ .text = "Visit " ++ link ++ ".\nOr " ++ link ++ ", then \u{e9}", .want = &.{link} },
        .{ .text = "http://a.example/1 http://a.example/2 http://a.example/3 http://a.example/4", .want = &.{ "http://a.example/1", "http://a.example/2", "http://a.example/3" } },
        .{ .text = "Welcome to Example. Authorised use only.", .want = &.{} },
        .{ .text = longest, .want = &.{longest} },
        .{ .text = longest ++ "x", .want = &.{} },
        .{ .text = "https://login.tailscale.com@other.example/", .want = &.{} },
        .{ .text = "https://me:secret@other.example/", .want = &.{} },
        .{ .text = "http://localhost:3000/ http://127.0.0.1/ file:///etc/hosts mailto:me@example.org ssh://studio www.example.org /etc/hosts", .want = &.{} },
        .{ .text = "https://login.tailscale.com\u{e9}.example/", .want = &.{} },
        .{ .text = "https://login.tailscale.com.\u{e9}vil.example/", .want = &.{} },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("login text {d}\n", .{i});
        const items = try loginItems(a, case.text);
        try testing.expectEqual(2 * case.want.len, items.len);
        for (case.want, 0..) |url, at| {
            try testing.expectEqualStrings(url, items[2 * at].detail);
            try testing.expectEqualStrings(url, loginAct(items, 2 * at).open);
            try testing.expectEqualStrings(url, loginAct(items, 2 * at + 1).copy);
            try testing.expectEqualStrings("Copy Link", items[2 * at + 1].title);
            try testing.expectEqualStrings(if (at == 0) "Return" else "", items[2 * at].chord);
            try testing.expectEqualStrings(if (at == 0) "Ctrl+Shift+Alt+C" else "", items[2 * at + 1].chord);
        }
    }
    try testing.expectEqualStrings("Open login.tailscale.com", (try loginItems(a, link))[0].title);

    const two = try loginItems(a, link ++ " https://a.example/b");
    const swapped = try loginItems(a, "https://a.example/b " ++ link);
    try testing.expectEqual(@as(?usize, 0), samePick(&.{}, null, two));
    try testing.expectEqual(@as(?usize, 0), samePick(two, 2, swapped));
    try testing.expectEqual(@as(?usize, 3), samePick(two, 1, swapped));
    try testing.expectEqual(@as(?usize, null), samePick(two, 2, try loginItems(a, link)));
    try testing.expectEqual(@as(?usize, null), samePick(two, null, two));
}
