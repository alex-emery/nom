//! Where a host is dialled: rex addresses and listed endpoints as unix socket, TCP and ssh tries.
//! Building block: Endpoints.
const std = @import("std");
const testing = std.testing;

pub const max_socket_path_bytes = 108;

pub const tailnet_port: u16 = 7297;

pub const max_tries = 3;

const https_port: u16 = 443;
const http_port: u16 = 80;

pub const Tcp = struct {
    host: []const u8,
    port: u16,
    tls: bool,
};

pub const Try = union(enum) {
    unix: []const u8,
    tcp: Tcp,
    ssh: []const u8,

    /// An owned copy: the tries borrow the text they were parsed from.
    pub fn dupe(t: Try, a: std.mem.Allocator) !Try {
        return switch (t) {
            .unix => |path| .{ .unix = try a.dupe(u8, path) },
            .ssh => |address| .{ .ssh = try a.dupe(u8, address) },
            .tcp => |tcp| .{ .tcp = .{ .host = try a.dupe(u8, tcp.host), .port = tcp.port, .tls = tcp.tls } },
        };
    }

    pub fn free(t: Try, a: std.mem.Allocator) void {
        switch (t) {
            .unix, .ssh => |text| a.free(text),
            .tcp => |tcp| a.free(tcp.host),
        }
    }
};

pub const Endpoint = struct {
    buffer: [max_tries]Try,
    len: u8,

    pub fn tries(self: *const Endpoint) []const Try {
        return self.buffer[0..self.len];
    }
};

pub const ParseError = error{
    Empty,
    UnsupportedScheme,
    SocketPathEmpty,
    SocketPathRelative,
    SocketPathTooLong,
    AccountNotSupported,
    UnexpectedPath,
    InvalidPort,
    InvalidHost,
    SshPassword,
};

pub fn parse(text: []const u8) ParseError!Endpoint {
    if (text.len == 0) return error.Empty;
    if (text[0] == '/') return unixEndpoint(text);

    switch (schemeOf(text)) {
        .none => {},
        .not_dialled => return error.UnsupportedScheme,
        .known => |known| return if (known.scheme == .ssh) sshEndpoint(text) else parseScheme(known.scheme, known.rest),
    }

    if (namesRelativePath(text)) return error.SocketPathRelative;

    const authority = try parseAuthority(text, false);
    if (authority.port) |port| return hostPortTries(authority.host, port);
    return bareName(authority.host);
}

const ssh_password = "An ssh:// address can\u{2019}t carry a password.";

pub fn refusal(err: ParseError) []const u8 {
    return switch (err) {
        error.Empty => "The rex address is empty: give unix://PATH, https://HOST, http://HOST:PORT or a host name.",
        error.UnsupportedScheme => "The rex address uses a scheme nom doesn't dial: give unix://PATH, https://HOST, http://HOST:PORT, ssh://HOST or a host name.",
        error.SocketPathEmpty => "The rex address gives unix:// with no socket path: give the host's socket path, as in unix:///run/rex.sock.",
        error.SocketPathRelative => "The rex address names a relative socket path: give the socket's absolute path, as in /run/rex.sock or unix:///run/rex.sock.",
        error.SocketPathTooLong => std.fmt.comptimePrint("The rex address's unix socket path is longer than {d} bytes: put the socket in a shorter directory.", .{max_socket_path_bytes - 1}),
        error.AccountNotSupported => "The rex address selects a rex account with user@host, which nom doesn't do: drop the user@ part and give the host alone.",
        error.UnexpectedPath => "The rex address carries a path, query or fragment after the host, which nom doesn't dial: remove it.",
        error.InvalidPort => "The rex address has a port that isn't a whole number from 1 to 65535: fix it, or drop the :port to take the form's default.",
        error.InvalidHost => "The rex address has no host nom can dial: give a name, an IPv4 address, or an IPv6 address in brackets as in [fd7a::1].",
        error.SshPassword => ssh_password,
    };
}

/// Why Add Host's address, typed as it is, can't be dialled, in a sentence
/// for the person; null when a host listed with it would be. `local` is
/// whether the server that lists it is dialled over a socket on this
/// computer, whose listed sockets are then dialled too.
pub fn dialProblem(text: []const u8, local: bool) ?[]const u8 {
    _ = parse(text) catch |err| return refusal(err);
    return switch (listedDial(&.{text}, local)) {
        .tries => null,
        .none => |why| switch (why) {
            .socket_only => "A socket path works only on the computer that has it: give an address to dial.",
            .address_not_dialled => "nom can\u{2019}t dial a link-local, multicast or broadcast address.",
            else => "nom can\u{2019}t dial that address.",
        },
    };
}

pub const DialAddressError = error{
    NotAddressLiteral,
    AddressNotDialled,
};

pub fn dialAddress(host: []const u8, port: u16) DialAddressError!std.Io.net.IpAddress {
    const address = std.Io.net.IpAddress.parse(host, port) catch return error.NotAddressLiteral;
    if (!dialable(address)) return error.AddressNotDialled;
    return address;
}

pub fn dialable(address: std.Io.net.IpAddress) bool {
    switch (address) {
        .ip4 => |ip4| {
            const bytes = ip4.bytes;
            if ((bytes[0] & 0xf0) == 0xe0) return false;
            if (bytes[0] == 255 and bytes[1] == 255 and bytes[2] == 255 and bytes[3] == 255)
                return false;
        },
        .ip6 => |ip6| {
            const bytes = ip6.bytes;
            if (bytes[0] == 0xfe and (bytes[1] & 0xc0) == 0x80) return false;
            if (bytes[0] == 0xff) return false;
        },
    }
    return true;
}

pub const EntryError = ParseError || error{
    AddressNotDialled,
};

pub const max_listed = 8;

pub const NoDial = enum { no_endpoints, socket_only, empty, unsupported_scheme, socket_path_empty, socket_path_relative, socket_path_too_long, account, path, port, host, address_not_dialled, ssh_password };

pub const ListedDial = union(enum) {
    tries: struct { buf: [max_listed]Try = undefined, len: u8 = 0 },
    none: NoDial,
};

pub fn listedDial(endpoints: []const []const u8, local: bool) ListedDial {
    if (endpoints.len == 0) return .{ .none = .no_endpoints };
    var first: ?EntryError = null;
    var unix = false;
    var targets: @FieldType(ListedDial, "tries") = .{};
    for (endpoints, 0..) |text, index| {
        const entry = entryTriesOf(text) catch |err| {
            if (index == 0) first = err;
            continue;
        };
        for (entry.tries()) |t| {
            if (t == .unix and !local) {
                unix = true;
                continue;
            }
            if (targets.len == max_listed) continue;
            targets.buf[targets.len] = t;
            targets.len += 1;
        }
    }
    if (targets.len > 0) return .{ .tries = targets };
    if (unix) return .{ .none = .socket_only };
    return .{ .none = listedReason(first.?) };
}

fn listedReason(err: EntryError) NoDial {
    return switch (err) {
        error.Empty => .empty,
        error.UnsupportedScheme => .unsupported_scheme,
        error.SocketPathEmpty => .socket_path_empty,
        error.SocketPathRelative => .socket_path_relative,
        error.SocketPathTooLong => .socket_path_too_long,
        error.AccountNotSupported => .account,
        error.UnexpectedPath => .path,
        error.InvalidPort => .port,
        error.InvalidHost => .host,
        error.AddressNotDialled => .address_not_dialled,
        error.SshPassword => .ssh_password,
    };
}

pub fn listedRefusal(reason: NoDial) []const u8 {
    return switch (reason) {
        .no_endpoints => "Its entry in the host list names no address.",
        .socket_only => "An address its entry lists is a unix socket, whose path works only on the host that has it.",
        .empty => "Its entry lists an empty address.",
        .unsupported_scheme => "Its entry lists an address whose scheme or form nom doesn't dial; nom dials http://HOST, https://HOST, ws://HOST, wss://HOST, ssh://HOST, HOST:PORT and a bare host or address.",
        .socket_path_empty => "Its entry lists unix:// with no socket path.",
        .socket_path_relative => "Its entry lists a path that doesn't start with /, which nom reads as a relative socket path.",
        .socket_path_too_long => std.fmt.comptimePrint("Its entry lists a unix socket path longer than {d} bytes.", .{max_socket_path_bytes - 1}),
        .account => "Its entry lists an address with a user@ account, which nom doesn't select.",
        .path => "Its entry lists an address with a path, query or fragment after the host, which nom doesn't dial.",
        .port => "Its entry lists an address whose port isn't a whole number from 1 to 65535.",
        .host => "Its entry lists an address whose host nom can't dial; nom dials a name, an IPv4 address, or an IPv6 address in brackets with no %zone.",
        .address_not_dialled => "Its entry lists a link-local, multicast or broadcast address, which nom can't dial.",
        .ssh_password => ssh_password,
    };
}

/// An entry's tries in the order they are dialled, TLS first where the
/// form gives both.
fn entryTriesOf(text: []const u8) EntryError!Endpoint {
    const parsed = try parse(text);
    for (parsed.tries()) |try_one| switch (try_one) {
        .unix, .ssh => {},
        .tcp => |tcp| if (dialAddress(tcp.host, tcp.port)) |_| {} else |err| switch (err) {
            error.AddressNotDialled => return error.AddressNotDialled,
            error.NotAddressLiteral => {},
        },
    };
    return parsed;
}

const Scheme = enum {
    unix,
    http,
    ws,
    https,
    wss,
    ssh,

    fn tls(scheme: Scheme) bool {
        return scheme == .https or scheme == .wss;
    }

    fn defaultPort(scheme: Scheme) u16 {
        return if (scheme.tls()) https_port else http_port;
    }
};

const scheme_words = [_]struct { word: []const u8, scheme: Scheme }{
    .{ .word = "unix", .scheme = .unix },
    .{ .word = "http", .scheme = .http },
    .{ .word = "ws", .scheme = .ws },
    .{ .word = "https", .scheme = .https },
    .{ .word = "wss", .scheme = .wss },
    .{ .word = "ssh", .scheme = .ssh },
};

const SchemeSplit = union(enum) {
    none,
    known: struct { scheme: Scheme, rest: []const u8 },
    not_dialled,
};

fn schemeOf(text: []const u8) SchemeSplit {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return .none;
    const word = text[0..colon];
    if (word.len == 0) return .none;
    const after_colon = text[colon + 1 ..];
    const has_slashes = after_colon.len >= 2 and after_colon[0] == '/' and after_colon[1] == '/';
    for (scheme_words) |entry| {
        if (std.ascii.eqlIgnoreCase(word, entry.word)) {
            if (!has_slashes) return .not_dialled;
            return .{ .known = .{ .scheme = entry.scheme, .rest = after_colon[2..] } };
        }
    }
    if (has_slashes) return .not_dialled;
    return .none;
}

fn parseScheme(scheme: Scheme, rest: []const u8) ParseError!Endpoint {
    if (scheme == .unix) {
        if (rest.len == 0) return error.SocketPathEmpty;
        if (rest[0] != '/') return error.SocketPathRelative;
        return unixEndpoint(rest);
    }
    const authority = try parseAuthority(rest, false);
    return oneTry(.{ .tcp = .{
        .host = authority.host,
        .port = authority.port orelse scheme.defaultPort(),
        .tls = scheme.tls(),
    } });
}

const ssh_characters = std.ascii.letters ++ "0123456789._-+";

fn sshEndpoint(text: []const u8) ParseError!Endpoint {
    const authority = sshLogin(text)["ssh://".len..];
    const socket_path = text["ssh://".len + authority.len ..];
    if (std.mem.indexOfScalar(u8, socket_path, '@') != null) return error.SshPassword;
    if (sshUser(text)) |user| {
        if (std.mem.indexOfScalar(u8, user, ':') != null) return error.SshPassword;
        if (user.len == 0 or user[0] == '-' or std.mem.indexOfNone(u8, user, ssh_characters) != null) return error.InvalidHost;
    }
    _ = try sshAuthority(text);
    if (std.mem.indexOfNone(u8, socket_path, ssh_characters ++ "/") != null) return error.UnexpectedPath;
    return oneTry(.{ .ssh = text });
}

fn sshAuthority(text: []const u8) ParseError!Authority {
    const authority = sshLogin(text)["ssh://".len..];
    const user_end = if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| at + 1 else 0;
    return parseAuthority(authority[user_end..], true);
}

pub fn sshHost(address: []const u8) []const u8 {
    return (sshAuthority(address) catch unreachable).host;
}

pub fn sshUser(address: []const u8) ?[]const u8 {
    const authority = sshLogin(address)["ssh://".len..];
    return authority[0 .. std.mem.lastIndexOfScalar(u8, authority, '@') orelse return null];
}

pub fn sshLogin(address: []const u8) []const u8 {
    return address[0 .. std.mem.indexOfScalarPos(u8, address, "ssh://".len, '/') orelse address.len];
}

fn unixEndpoint(path: []const u8) ParseError!Endpoint {
    if (path.len >= max_socket_path_bytes) return error.SocketPathTooLong;
    return oneTry(.{ .unix = path });
}

const Authority = struct {
    host: []const u8,
    port: ?u16,
};

fn namesRelativePath(text: []const u8) bool {
    const without_trailing = if (std.mem.endsWith(u8, text, "/"))
        text[0 .. text.len - 1]
    else
        text;
    return std.mem.indexOfScalar(u8, without_trailing, '/') != null;
}

fn parseAuthority(text: []const u8, ssh_host: bool) ParseError!Authority {
    const authority_end = std.mem.indexOfAny(u8, text, "/?#") orelse text.len;
    if (authority_end != text.len and !std.mem.eql(u8, text[authority_end..], "/"))
        return error.UnexpectedPath;
    const authority = text[0..authority_end];

    if (std.mem.indexOfScalar(u8, authority, '@') != null) return error.AccountNotSupported;

    if (authority.len != 0 and authority[0] == '[') {
        const close = std.mem.indexOfScalar(u8, authority, ']') orelse return error.InvalidHost;
        const host = authority[1..close];
        _ = std.Io.net.Ip6Address.parse(host, 0) catch return error.InvalidHost;
        if (close + 1 == authority.len) return .{ .host = host, .port = null };
        if (authority[close + 1] != ':') return error.UnexpectedPath;
        return .{ .host = host, .port = try parsePort(authority[close + 2 ..]) };
    }

    const colon = std.mem.indexOfScalar(u8, authority, ':') orelse
        return .{ .host = try validateName(authority, ssh_host), .port = null };
    const host = authority[0..colon];
    const port_text = authority[colon + 1 ..];
    if (std.mem.indexOfScalar(u8, port_text, ':') != null) return error.InvalidHost;
    return .{ .host = try validateName(host, ssh_host), .port = try parsePort(port_text) };
}

fn validateName(host: []const u8, ssh_host: bool) ParseError![]const u8 {
    if (ssh_host) {
        if (host.len == 0 or host[0] == '-' or std.mem.indexOfNone(u8, host, ssh_characters) != null) return error.InvalidHost;
        return host;
    }
    _ = std.Io.net.HostName.init(host) catch return error.InvalidHost;
    if (std.Io.net.Ip4Address.parse(host, 0)) |_| return host else |_| {}
    const name = if (std.mem.endsWith(u8, host, ".")) host[0 .. host.len - 1] else host;
    var labels = std.mem.splitScalar(u8, name, '.');
    var last: []const u8 = "";
    while (labels.next()) |label| last = label;
    if (labelIsNumeric(last)) return error.InvalidHost;
    if (std.mem.startsWith(u8, last, "0x") or std.mem.startsWith(u8, last, "0X")) return error.InvalidHost;
    return host;
}

fn labelIsNumeric(label: []const u8) bool {
    if (label.len == 0) return false;
    for (label) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}

fn parsePort(text: []const u8) ParseError!u16 {
    if (text.len == 0) return error.InvalidPort;
    for (text) |c| {
        if (c < '0' or c > '9') return error.InvalidPort;
    }
    if (text.len > 1 and text[0] == '0') return error.InvalidPort;
    const port = std.fmt.parseInt(u16, text, 10) catch return error.InvalidPort;
    if (port == 0) return error.InvalidPort;
    return port;
}

fn oneTry(try_one: Try) Endpoint {
    var endpoint: Endpoint = .{ .buffer = undefined, .len = 1 };
    endpoint.buffer[0] = try_one;
    return endpoint;
}

fn bareName(host: []const u8) Endpoint {
    var endpoint: Endpoint = .{ .buffer = undefined, .len = max_tries };
    endpoint.buffer[0] = .{ .tcp = .{ .host = host, .port = https_port, .tls = true } };
    endpoint.buffer[1] = .{ .tcp = .{ .host = host, .port = tailnet_port, .tls = true } };
    endpoint.buffer[2] = .{ .tcp = .{ .host = host, .port = tailnet_port, .tls = false } };
    return endpoint;
}

fn hostPortTries(host: []const u8, port: u16) Endpoint {
    var endpoint: Endpoint = .{ .buffer = undefined, .len = 2 };
    endpoint.buffer[0] = .{ .tcp = .{ .host = host, .port = port, .tls = true } };
    endpoint.buffer[1] = .{ .tcp = .{ .host = host, .port = port, .tls = false } };
    return endpoint;
}

pub const max_host_header_bytes = std.Io.net.HostName.max_len + "[]".len + ":".len + 5;

fn writeHost(w: *std.Io.Writer, host: []const u8) std.Io.Writer.Error!bool {
    const bracketed = std.mem.indexOfScalar(u8, host, ':') != null;
    if (bracketed) try w.writeByte('[');
    try w.writeAll(host);
    if (bracketed) try w.writeByte(']');
    return bracketed;
}

pub fn hostHeader(t: Try, buf: *[max_host_header_bytes]u8) []const u8 {
    switch (t) {
        .unix, .ssh => return "localhost",
        .tcp => |tcp| {
            const default_port = if (tcp.tls) https_port else http_port;
            var w: std.Io.Writer = .fixed(buf);
            const bracketed = writeHost(&w, tcp.host) catch unreachable;
            if (!bracketed and tcp.port == default_port) return tcp.host;
            if (tcp.port != default_port) w.print(":{d}", .{tcp.port}) catch unreachable;
            return w.buffered();
        },
    }
}

pub fn writeServer(w: *std.Io.Writer, t: Try) std.Io.Writer.Error!void {
    switch (t) {
        .unix => |path| try w.print("unix://{s}", .{path}),
        .ssh => |address| try w.writeAll(address),
        .tcp => |tcp| {
            try w.writeAll(if (tcp.tls) "https://" else "http://");
            _ = try writeHost(w, tcp.host);
            try w.print(":{d}", .{tcp.port});
        },
    }
}

test "endpoint the tries borrow the input text" {
    {
        var text: [64]u8 = undefined;
        const written = "unix:///run/rex.sock";
        @memcpy(text[0..written.len], written);
        const endpoint = try parse(text[0..written.len]);
        const path = endpoint.tries()[0].unix;
        try testing.expectEqual(@intFromPtr(&text) + "unix://".len, @intFromPtr(path.ptr));
        text["unix://".len] = 'X';
        try testing.expectEqualStrings("Xrun/rex.sock", path);
    }
    {
        var text: ["https://[fd7a::1]".len]u8 = undefined;
        const written = "https://[fd7a::1]";
        @memcpy(text[0..written.len], written);
        const endpoint = try parse(text[0..written.len]);
        const host = endpoint.tries()[0].tcp.host;
        try testing.expectEqual(@intFromPtr(&text) + "https://[".len, @intFromPtr(host.ptr));
        text["https://[".len] = 'F';
        try testing.expectEqualStrings("Fd7a::1", host);
    }
    {
        const text: []const u8 = "build.example.ts.net";
        const endpoint = try parse(text);
        for (endpoint.tries()) |try_one| try testing.expectEqual(@intFromPtr(text.ptr), @intFromPtr(try_one.tcp.host.ptr));
    }
}

test "endpoint dialAddress" {
    const reachable = [_][]const u8{
        "127.0.0.1",
        "100.64.0.1",
        "169.254.0.1",
        "0.0.0.0",
        "::1",
        "fd7a:115c:a1e0::1",
        "::",
        "fe7f::1",
        "fec0::1",
        "feff::1",
        "223.255.255.255",
    };
    for (reachable) |host| {
        try testing.expectEqual(@as(u16, 7297), (try dialAddress(host, 7297)).getPort());
    }
    const undiallable = [_][]const u8{
        "fe80::1",
        "febf::1",
        "ff00::1",
        "ff02::1",
        "ffff::1",
        "224.0.0.1",
        "239.255.255.255",
        "255.255.255.255",
    };
    for (undiallable) |host| try testing.expectError(error.AddressNotDialled, dialAddress(host, 0));
    const names = [_][]const u8{ "build.example.ts.net", "localhost", "" };
    for (names) |host| try testing.expectError(error.NotAddressLiteral, dialAddress(host, 0));
}

test "endpoint entryTriesOf forms: TLS first where the form gives both" {
    const tls = struct {
        fn of(host: []const u8, port: u16) Try {
            return .{ .tcp = .{ .host = host, .port = port, .tls = true } };
        }
        fn plain(host: []const u8, port: u16) Try {
            return .{ .tcp = .{ .host = host, .port = port, .tls = false } };
        }
    };
    const cases = [_]struct { text: []const u8, want: []const Try }{
        .{ .text = "unix:///tmp/rex.sock", .want = &.{.{ .unix = "/tmp/rex.sock" }} },
        .{ .text = "/tmp/rex.sock", .want = &.{.{ .unix = "/tmp/rex.sock" }} },
        .{ .text = "http://127.0.0.1:7297", .want = &.{tls.plain("127.0.0.1", 7297)} },
        .{ .text = "http://[::1]:7297", .want = &.{tls.plain("::1", 7297)} },
        .{ .text = "ws://127.0.0.1:7297", .want = &.{tls.plain("127.0.0.1", 7297)} },
        .{ .text = "http://100.64.0.1", .want = &.{tls.plain("100.64.0.1", 80)} },
        .{ .text = "http://build.example.ts.net:7297", .want = &.{tls.plain("build.example.ts.net", 7297)} },
        .{ .text = "http://build.example.ts.net", .want = &.{tls.plain("build.example.ts.net", 80)} },
        .{ .text = "ws://build.example.ts.net:7297", .want = &.{tls.plain("build.example.ts.net", 7297)} },
        .{ .text = "https://build.example.ts.net", .want = &.{tls.of("build.example.ts.net", 443)} },
        .{ .text = "wss://build.example.ts.net:8443", .want = &.{tls.of("build.example.ts.net", 8443)} },
        .{ .text = "build.example.ts.net", .want = &.{ tls.of("build.example.ts.net", 443), tls.of("build.example.ts.net", 7297), tls.plain("build.example.ts.net", 7297) } },
        .{ .text = "100.64.0.1", .want = &.{ tls.of("100.64.0.1", 443), tls.of("100.64.0.1", 7297), tls.plain("100.64.0.1", 7297) } },
        .{ .text = "[fd7a::1]", .want = &.{ tls.of("fd7a::1", 443), tls.of("fd7a::1", 7297), tls.plain("fd7a::1", 7297) } },
        .{ .text = "studio.", .want = &.{ tls.of("studio.", 443), tls.of("studio.", 7297), tls.plain("studio.", 7297) } },
        .{ .text = "studio:7297", .want = &.{ tls.of("studio", 7297), tls.plain("studio", 7297) } },
        .{ .text = "rex.sock", .want = &.{ tls.of("rex.sock", 443), tls.of("rex.sock", 7297), tls.plain("rex.sock", 7297) } },
        .{ .text = "127.0.0.1:7297", .want = &.{ tls.of("127.0.0.1", 7297), tls.plain("127.0.0.1", 7297) } },
        .{ .text = "[fd7a::1]:7297", .want = &.{ tls.of("fd7a::1", 7297), tls.plain("fd7a::1", 7297) } },
        .{ .text = "ssh://studio", .want = &.{.{ .ssh = "ssh://studio" }} },
        .{ .text = "SSH://me@studio.lan:2222/run/rex.sock", .want = &.{.{ .ssh = "SSH://me@studio.lan:2222/run/rex.sock" }} },
        .{ .text = "ssh://a.b_c-d+9@studio/run/a.b_c-d+9/rex.sock", .want = &.{.{ .ssh = "ssh://a.b_c-d+9@studio/run/a.b_c-d+9/rex.sock" }} },
        .{ .text = "ssh://me@[fd7a::1]:22", .want = &.{.{ .ssh = "ssh://me@[fd7a::1]:22" }} },
        .{ .text = "build.example.ts.net:443", .want = &.{ tls.of("build.example.ts.net", 443), tls.plain("build.example.ts.net", 443) } },
    };
    for (cases) |case| {
        const entry = try entryTriesOf(case.text);
        try testing.expectEqual(case.want.len, entry.tries().len);
        for (case.want, entry.tries()) |want, got| try testing.expectEqualDeep(want, got);
    }
}

test "endpoint dialProblem: an address Add Host takes is one a listed host dials, and the rest say why" {
    for ([_][]const u8{ "studio", "studio.lan:7297", "https://studio.tail1234.ts.net", "[fd7a::1]:7297", "ssh://me@host", "ssh://my_box", "ssh://pi.4" }) |ok| try testing.expect(dialProblem(ok, false) == null);
    try testing.expect(dialProblem("/run/rex.sock", false) != null);
    try testing.expect(dialProblem("/run/rex.sock", true) == null);
    try testing.expect(std.mem.indexOf(u8, dialProblem("npipe://host", false).?, "ssh://HOST") != null);
    const refused = [_]struct { text: []const u8, err: ParseError }{
        .{ .text = "ssh://me:x@host", .err = error.SshPassword },
        .{ .text = "ssh://me:@host", .err = error.SshPassword },
        .{ .text = "ssh://", .err = error.InvalidHost },
        .{ .text = "ssh://me@", .err = error.InvalidHost },
        .{ .text = "ssh://@host", .err = error.InvalidHost },
        .{ .text = "ssh://host:0", .err = error.InvalidPort },
        .{ .text = "ssh://host?x", .err = error.UnexpectedPath },
        .{ .text = "ssh://host/run/rex.sock#x", .err = error.UnexpectedPath },
        .{ .text = "ssh://me:22/ss@host", .err = error.SshPassword },
        .{ .text = "ssh://me%3Apw@host", .err = error.InvalidHost },
        .{ .text = "ssh://-me@host", .err = error.InvalidHost },
        .{ .text = "ssh://$(id)@host", .err = error.InvalidHost },
        .{ .text = "ssh://m e@host", .err = error.InvalidHost },
        .{ .text = "ssh://me\n@host", .err = error.InvalidHost },
        .{ .text = "ssh://me\x00@host", .err = error.InvalidHost },
        .{ .text = "ssh://me@-host", .err = error.InvalidHost },
        .{ .text = "ssh://me@$(id)", .err = error.InvalidHost },
        .{ .text = "ssh://me@[fd7a::1%$(id)]", .err = error.InvalidHost },
        .{ .text = "ssh://host/run/$(id)", .err = error.UnexpectedPath },
    };
    for (refused) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        try testing.expectError(case.err, parse(case.text));
        try testing.expectEqualStrings(refusal(case.err), dialProblem(case.text, true).?);
    }
    try testing.expectEqualStrings("ssh://me@[fd7a::1]:22", sshLogin("ssh://me@[fd7a::1]:22/run/rex.sock"));
    try testing.expectEqualStrings("fd7a::1", sshHost("ssh://me@[fd7a::1]:22/run/rex.sock"));
    try testing.expectEqualStrings(refusal(error.AccountNotSupported), dialProblem("me@host", false).?);
    try testing.expect(dialProblem("http://[fe80::1]:7297", false) != null);
}

test "endpoint hostHeader and writeServer" {
    var buf: [max_host_header_bytes]u8 = undefined;
    const long_socket = "/ssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssss";
    const cases = [_]struct { try_one: Try, want: []const u8, server: []const u8 }{
        .{ .try_one = .{ .unix = "/run/rex.sock" }, .want = "localhost", .server = "unix:///run/rex.sock" },
        .{ .try_one = .{ .unix = long_socket }, .want = "localhost", .server = "unix://" ++ long_socket },
        .{ .try_one = .{ .ssh = "ssh://me@studio:22/run/rex.sock" }, .want = "localhost", .server = "ssh://me@studio:22/run/rex.sock" },
        .{ .try_one = .{ .tcp = .{ .host = "127.0.0.1", .port = 7297, .tls = false } }, .want = "127.0.0.1:7297", .server = "http://127.0.0.1:7297" },
        .{ .try_one = .{ .tcp = .{ .host = "host", .port = 80, .tls = false } }, .want = "host", .server = "http://host:80" },
        .{ .try_one = .{ .tcp = .{ .host = "host", .port = 443, .tls = true } }, .want = "host", .server = "https://host:443" },
        .{ .try_one = .{ .tcp = .{ .host = "host", .port = 7297, .tls = true } }, .want = "host:7297", .server = "https://host:7297" },
        .{ .try_one = .{ .tcp = .{ .host = "::1", .port = 8080, .tls = false } }, .want = "[::1]:8080", .server = "http://[::1]:8080" },
        .{ .try_one = .{ .tcp = .{ .host = "fd7a::1", .port = 443, .tls = true } }, .want = "[fd7a::1]", .server = "https://[fd7a::1]:443" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case.want, hostHeader(case.try_one, &buf));
        var server: std.Io.Writer.Allocating = .init(testing.allocator);
        defer server.deinit();
        try writeServer(&server.writer, case.try_one);
        try testing.expectEqualStrings(case.server, server.written());
    }
}

test "endpoint listedDial keeps every TCP and ssh try in order, TLS ones too, or says why there are none" {
    const tries = listedDial(&.{ "studio", "https://a.invalid", "unix:///nowhere/rex.sock", "ssh://a.invalid", "studio.x.ts.net:8080", "http://b.invalid" }, false).tries;
    const want = [_]Try{
        .{ .tcp = .{ .host = "studio", .port = 443, .tls = true } },
        .{ .tcp = .{ .host = "studio", .port = tailnet_port, .tls = true } },
        .{ .tcp = .{ .host = "studio", .port = tailnet_port, .tls = false } },
        .{ .tcp = .{ .host = "a.invalid", .port = 443, .tls = true } },
        .{ .ssh = "ssh://a.invalid" },
        .{ .tcp = .{ .host = "studio.x.ts.net", .port = 8080, .tls = true } },
        .{ .tcp = .{ .host = "studio.x.ts.net", .port = 8080, .tls = false } },
        .{ .tcp = .{ .host = "b.invalid", .port = 80, .tls = false } },
    };
    try testing.expectEqual(want.len, tries.len);
    for (want, tries.buf[0..tries.len]) |w, got| try testing.expectEqualDeep(w, got);
    // The server that lists them dialled over a socket here: its listed
    // sockets are dialled, in their place among the tries.
    const local = listedDial(&.{ "unix:///nowhere/rex.sock", "https://a.invalid" }, true).tries;
    try testing.expectEqual(@as(u8, 2), local.len);
    try testing.expectEqualDeep(@as(Try, .{ .unix = "/nowhere/rex.sock" }), local.buf[0]);
    try testing.expectEqualDeep(@as(Try, .{ .tcp = .{ .host = "a.invalid", .port = 443, .tls = true } }), local.buf[1]);
    // An https-only entry, as the built-in Tailscale serve lists, is dialled.
    const https_only = listedDial(&.{ "https://a.invalid", "a.invalid:443" }, false).tries;
    try testing.expectEqual(@as(u8, 3), https_only.len);
    try testing.expect(https_only.buf[0].tcp.tls and https_only.buf[1].tcp.tls and !https_only.buf[2].tcp.tls);
    const cases = [_]struct { endpoints: []const []const u8, want: NoDial }{
        .{ .endpoints = &.{}, .want = .no_endpoints },
        .{ .endpoints = &.{"/nowhere/rex.sock"}, .want = .socket_only },
        .{ .endpoints = &.{"npipe://a.invalid"}, .want = .unsupported_scheme },
        .{ .endpoints = &.{"ssh://me:x@a.invalid"}, .want = .ssh_password },
        .{ .endpoints = &.{"http://[fe80::1]:7297"}, .want = .address_not_dialled },
        .{ .endpoints = &.{"a.invalid:0"}, .want = .port },
    };
    for (cases) |case| try testing.expectEqual(case.want, listedDial(case.endpoints, false).none);
    try testing.expectEqual(NoDial.no_endpoints, listedDial(&.{}, true).none);
    try testing.expectEqual(NoDial.unsupported_scheme, listedDial(&.{"npipe://a.invalid"}, true).none);
    try testing.expectEqualStrings(refusal(error.SshPassword), listedRefusal(.ssh_password));
    try testing.expect(std.mem.indexOf(u8, listedRefusal(.unsupported_scheme), "ssh://HOST") != null);
    // Tries past max_listed are not dialled: a bare name lists three, so the
    // third name's last is dropped and its second is the last one kept.
    const many = listedDial(&.{ "a1.x", "a2.x", "a3.x" }, false).tries;
    try testing.expectEqual(@as(u8, max_listed), many.len);
    try testing.expectEqualDeep(@as(Try, .{ .tcp = .{ .host = "a3.x", .port = tailnet_port, .tls = true } }), many.buf[max_listed - 1]);
}
